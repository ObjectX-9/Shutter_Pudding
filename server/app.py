import base64
import hashlib
import io
import json
import math
import re
import os
import secrets
import sqlite3
import threading
import time
import uuid
from typing import Literal, Any
from contextlib import contextmanager
from pathlib import Path

from fastapi import Depends, FastAPI, Header, HTTPException, Request
from fastapi.responses import FileResponse, JSONResponse
from PIL import Image, ImageOps, UnidentifiedImageError
from pwdlib import PasswordHash
from pydantic import BaseModel, Field, ConfigDict, model_validator

ROOT = Path(os.environ.get("PUDDING_DATA", "./data")).resolve()
ROOT.mkdir(parents=True, exist_ok=True)
IMAGES = ROOT / "images"
IMAGES.mkdir(exist_ok=True)
PASSWORDS = PasswordHash.recommended()
DUMMY_PASSWORD = PASSWORDS.hash(secrets.token_urlsafe(32))
Image.MAX_IMAGE_PIXELS = 40_000_000
app = FastAPI(title="快门布丁社区", docs_url=None, redoc_url=None)
_rate_lock = threading.Lock()
_rates: dict[str, list[float]] = {}


@contextmanager
def db():
    connection = sqlite3.connect(ROOT / "community.sqlite3", timeout=15)
    connection.row_factory = sqlite3.Row
    connection.execute("PRAGMA foreign_keys=ON")
    try:
        yield connection
        connection.commit()
    except Exception:
        connection.rollback()
        raise
    finally:
        connection.close()


with db() as c:
    c.executescript("""
    PRAGMA journal_mode=WAL;
    CREATE TABLE IF NOT EXISTS users(id TEXT PRIMARY KEY, name TEXT NOT NULL, login TEXT UNIQUE NOT NULL, password TEXT NOT NULL, deleted INTEGER DEFAULT 0);
    CREATE TABLE IF NOT EXISTS sessions(token TEXT PRIMARY KEY, user_id TEXT NOT NULL REFERENCES users(id), expires REAL NOT NULL);
    CREATE TABLE IF NOT EXISTS posts(id TEXT PRIMARY KEY, author_id TEXT NOT NULL REFERENCES users(id), title TEXT NOT NULL, body TEXT NOT NULL, recipe TEXT, image TEXT, tags TEXT NOT NULL, processed INTEGER NOT NULL, parameters TEXT NOT NULL, version INTEGER NOT NULL, created REAL NOT NULL, status TEXT NOT NULL DEFAULT 'pending', featured INTEGER NOT NULL DEFAULT 0);
    CREATE TABLE IF NOT EXISTS versions(post_id TEXT NOT NULL REFERENCES posts(id), version INTEGER NOT NULL, payload TEXT NOT NULL, PRIMARY KEY(post_id,version));
    CREATE TABLE IF NOT EXISTS actions(user_id TEXT NOT NULL REFERENCES users(id), post_id TEXT NOT NULL REFERENCES posts(id), kind TEXT NOT NULL, version INTEGER NOT NULL DEFAULT 0, snapshot TEXT, PRIMARY KEY(user_id,post_id,kind));
    CREATE TABLE IF NOT EXISTS follows(user_id TEXT NOT NULL REFERENCES users(id), target_id TEXT NOT NULL REFERENCES users(id), PRIMARY KEY(user_id,target_id));
    CREATE TABLE IF NOT EXISTS blocks(user_id TEXT NOT NULL REFERENCES users(id), target_id TEXT NOT NULL REFERENCES users(id), PRIMARY KEY(user_id,target_id));
    CREATE TABLE IF NOT EXISTS comments(id TEXT PRIMARY KEY, post_id TEXT NOT NULL REFERENCES posts(id), author_id TEXT NOT NULL REFERENCES users(id), body TEXT NOT NULL, created REAL NOT NULL, status TEXT NOT NULL DEFAULT 'pending');
    CREATE TABLE IF NOT EXISTS reports(id TEXT PRIMARY KEY, user_id TEXT NOT NULL REFERENCES users(id), target_id TEXT NOT NULL, kind TEXT NOT NULL, reason TEXT NOT NULL, created REAL NOT NULL, status TEXT NOT NULL DEFAULT 'open', response TEXT NOT NULL DEFAULT '');
    CREATE TABLE IF NOT EXISTS appeals(id TEXT PRIMARY KEY, user_id TEXT NOT NULL REFERENCES users(id), target_id TEXT NOT NULL, reason TEXT NOT NULL, created REAL NOT NULL, status TEXT NOT NULL DEFAULT 'open', response TEXT NOT NULL DEFAULT '');
    """)
    post_columns = {row["name"] for row in c.execute("PRAGMA table_info(posts)")}
    if "parameter_sources" not in post_columns:
        c.execute("ALTER TABLE posts ADD COLUMN parameter_sources TEXT NOT NULL DEFAULT '{}'")


@app.middleware("http")
async def bounded_requests(request: Request, call_next):
    # ASGI streaming guard also covers requests without Content-Length.
    limit = 1_000_000_000 if request.method == "POST" and request.url.path == "/me/media" else 28_000_000
    length = request.headers.get("content-length", "")
    if length and (not length.isdigit() or int(length) > limit):
        return JSONResponse({"detail": "请求过大"}, status_code=413)
    total = 0
    original_receive = request._receive
    async def limited_receive():
        nonlocal total
        message = await original_receive()
        total += len(message.get("body", b""))
        if total > limit:
            raise HTTPException(413, "请求过大")
        return message
    request._receive = limited_receive
    if request.method in {"POST", "PUT", "DELETE", "PATCH"}:
        key = (request.client.host if request.client else "unknown") + ("auth" if request.url.path.startswith("/auth/") else "write")
        now = time.time()
        with _rate_lock:
            if len(_rates) > 10000:
                for old in list(_rates):
                    if not _rates[old] or _rates[old][-1] < now - 300:
                        del _rates[old]
            attempts = [t for t in _rates.get(key, []) if t > now - 60]
            maximum = 10 if key.endswith("auth") else 90
            if len(attempts) >= maximum:
                return JSONResponse({"detail": "请求频繁，请稍后重试"}, status_code=429)
            _rates[key] = attempts + [now]
    try:
        response = await call_next(request)
    except HTTPException as error:
        return JSONResponse({"detail": error.detail}, status_code=error.status_code)
    response.headers["X-Content-Type-Options"] = "nosniff"
    response.headers["Cache-Control"] = "no-store"
    return response


def user(authorization: str | None = Header(default=None)):
    if not authorization or not authorization.startswith("Bearer "):
        return None
    digest = hashlib.sha256(authorization[7:].encode()).hexdigest()
    with db() as c:
        row = c.execute("SELECT u.* FROM sessions s JOIN users u ON u.id=s.user_id WHERE s.token=? AND s.expires>? AND u.deleted=0", (digest, time.time())).fetchone()
    if not row:
        raise HTTPException(401, "登录已失效，请重新登录")
    return dict(row)


def member(current=Depends(user)):
    if current is None:
        raise HTTPException(401, "请先登录")
    return current


def admin(x_admin_token: str | None = Header(default=None)):
    expected = os.environ.get("PUDDING_ADMIN_TOKEN", "")
    if not expected or not x_admin_token or not secrets.compare_digest(expected, x_admin_token):
        raise HTTPException(403, "需要管理员凭据")


def identity(row):
    return {"id": row["id"], "name": row["name"]}


def session_for(row):
    token = secrets.token_urlsafe(48)
    with db() as c:
        c.execute("INSERT INTO sessions VALUES(?,?,?)", (hashlib.sha256(token.encode()).hexdigest(), row["id"], time.time() + 30 * 86400))
    return {"user": identity(row), "token": token}


class Credentials(BaseModel):
    login: str = Field(min_length=3, max_length=100)
    password: str = Field(min_length=10, max_length=256)
    name: str = Field(default="摄影爱好者", min_length=1, max_length=40)


@app.post("/auth/register")
def register(value: Credentials):
    password = PASSWORDS.hash(value.password)
    with db() as c:
        uid = str(uuid.uuid4())
        try:
            c.execute("INSERT INTO users(id,name,login,password) VALUES(?,?,?,?)", (uid, value.name.strip() or "摄影爱好者", value.login.strip().lower(), password))
        except sqlite3.IntegrityError:
            raise HTTPException(409, "该账号不可注册")
        row = dict(c.execute("SELECT * FROM users WHERE id=?", (uid,)).fetchone())
    return session_for(row)


@app.post("/auth/login")
def login(value: Credentials):
    with db() as c:
        row = c.execute("SELECT * FROM users WHERE login=? AND deleted=0", (value.login.strip().lower(),)).fetchone()
    valid = PASSWORDS.verify(value.password, row["password"] if row else DUMMY_PASSWORD)
    if not row or not valid:
        raise HTTPException(401, "账号或密码错误")
    return session_for(dict(row))


@app.post("/auth/logout")
def logout(current=Depends(member), authorization: str = Header()):
    with db() as c:
        c.execute("DELETE FROM sessions WHERE token=?", (hashlib.sha256(authorization[7:].encode()).hexdigest(),))
    return {"ok": True}


@app.get("/me")
def me(current=Depends(member)):
    return identity(current)


class Profile(BaseModel):
    name: str = Field(min_length=1, max_length=40)


@app.patch("/me")
def profile(value: Profile, current=Depends(member)):
    with db() as c:
        c.execute("UPDATE users SET name=? WHERE id=?", (value.name.strip() or "摄影爱好者", current["id"]))
    return {"id": current["id"], "name": value.name.strip() or "摄影爱好者"}


@app.get("/me/export")
def export_account(current=Depends(member)):
    with db() as c:
        return {"profile": identity(current), "posts": [dict(r) for r in c.execute("SELECT * FROM posts WHERE author_id=?", (current["id"],))],
                "comments": [dict(r) for r in c.execute("SELECT * FROM comments WHERE author_id=?", (current["id"],))],
                "actions": [dict(r) for r in c.execute("SELECT post_id,kind,version,snapshot FROM actions WHERE user_id=?", (current["id"],))],
                "reports": [dict(r) for r in c.execute("SELECT target_id,reason,status,response FROM reports WHERE user_id=?", (current["id"],))],
                "sync": [dict(r) for r in c.execute("SELECT revision,payload FROM user_sync WHERE user_id=?", (current["id"],))],
                "privateMedia": [dict(r) for r in c.execute("SELECT id,name,bytes,checksum,created FROM private_media WHERE user_id=?", (current["id"],))],
                "mediaMetadata": [dict(r) for r in c.execute("SELECT v.backup_id,v.revision,v.payload,v.created FROM private_media_versions v JOIN private_media m ON m.id=v.backup_id WHERE m.user_id=?", (current["id"],))],
                "courses": [dict(r) for r in c.execute("SELECT id,title,payload,version,status,created FROM courses WHERE author_id=?", (current["id"],))],
                "challenges": [dict(r) for r in c.execute("SELECT id,title,payload,version,status,created FROM challenges WHERE author_id=?", (current["id"],))],
                "entries": [dict(r) for r in c.execute("SELECT challenge_id,post_id,post_version,status,created FROM challenge_entries WHERE user_id=?", (current["id"],))]}


@app.delete("/me")
def delete_account(current=Depends(member)):
    with db() as c:
        course_video_ids = [r["id"] for r in c.execute("SELECT id FROM course_video WHERE owner_id=?", (current["id"],))]
        c.execute("UPDATE courses SET status='deleted',title='',body='',payload='{}',video_id=NULL,featured=0 WHERE author_id=?", (current["id"],))
        c.execute("DELETE FROM course_versions WHERE course_id IN (SELECT id FROM courses WHERE author_id=?)", (current["id"],))
        c.execute("DELETE FROM course_video WHERE owner_id=?", (current["id"],))
        c.execute("UPDATE challenges SET status='deleted',title='',body='',payload='{}',featured=0 WHERE author_id=?", (current["id"],))
        c.execute("DELETE FROM challenge_versions WHERE challenge_id IN (SELECT id FROM challenges WHERE author_id=?)", (current["id"],))
        c.execute("DELETE FROM challenge_entries WHERE user_id=?", (current["id"],))
        c.execute("DELETE FROM collaborations WHERE owner_id=? OR target_id=?", (current["id"], current["id"]))
        private_paths = [r["path"] for r in c.execute("SELECT path FROM private_media WHERE user_id=?", (current["id"],))]
        c.execute("DELETE FROM private_media WHERE user_id=?", (current["id"],))
        c.execute("DELETE FROM user_sync WHERE user_id=?", (current["id"],))
        images = [r["image"] for r in c.execute("SELECT image FROM posts WHERE author_id=?", (current["id"],)) if r["image"]]
        c.execute("UPDATE posts SET status='deleted', title='', body='', image=NULL, recipe=NULL, tags='[]', parameters='{}', parameter_sources='{}' WHERE author_id=?", (current["id"],))
        c.execute("DELETE FROM versions WHERE post_id IN (SELECT id FROM posts WHERE author_id=?)", (current["id"],))
        c.execute("UPDATE comments SET body='',status='deleted' WHERE author_id=?", (current["id"],))
        for table in ["sessions", "actions", "follows", "blocks", "reports", "appeals"]:
            c.execute(f"DELETE FROM {table} WHERE user_id=?", (current["id"],))
        c.execute("DELETE FROM follows WHERE target_id=?", (current["id"],))
        c.execute("DELETE FROM blocks WHERE target_id=?", (current["id"],))
        c.execute("UPDATE users SET name='已注销',login=?,password='',deleted=1 WHERE id=?", (str(uuid.uuid4()), current["id"]))
    for image in images:
        (IMAGES / image).unlink(missing_ok=True)
    for path in private_paths:
        (ROOT / "private" / path).unlink(missing_ok=True)
    for identifier in course_video_ids:
        (ROOT / "course-video" / (identifier + ".mp4")).unlink(missing_ok=True)
    return {"ok": True}


class RecipeSourceReferencePayload(BaseModel):
    server: str = Field(max_length=2000)
    postID: uuid.UUID
    postVersion: int = Field(ge=1, le=1_000_000)
    status: Literal["unchecked", "available", "unavailable", "pending"]
    checkedAt: float | None = None


class RecipeDerivationPayload(BaseModel):
    model_config = ConfigDict(allow_inf_nan=False)
    sourceRecipeID: uuid.UUID
    sourceVersion: int = Field(ge=1, le=1_000_000)
    sourceName: str = Field(max_length=100)
    sourceModels: list[str] = Field(max_length=20)
    sourceValues: dict[str, Any] = Field(max_length=32)
    sourceRequiredKeys: list[str] = Field(max_length=32)
    mappedValues: dict[str, Any] = Field(max_length=32)
    targetModel: str = Field(min_length=1, max_length=100)
    targetFirmware: str | None = Field(default=None, max_length=100)
    targetMode: str | None = Field(default=None, max_length=1000)
    createdAt: float
    differences: dict[str, str] = Field(max_length=32)
    notes: str = Field(max_length=1000)

    @model_validator(mode="after")
    def validate_mapping(self):
        if any(len(item) > 100 for item in self.sourceModels) or any(len(key) > 80 for key in self.sourceRequiredKeys):
            raise ValueError("映射来源机型或字段过长")
        if any(len(key) > 80 or len(value) > 1500 for key, value in self.differences.items()):
            raise ValueError("映射差异记录过长")
        if any(len(key) > 80 for key in (*self.sourceValues, *self.mappedValues)):
            raise ValueError("映射参数名称过长")
        try:
            encoded = json.dumps(self.model_dump(mode="json"), ensure_ascii=False, allow_nan=False)
        except (ValueError, TypeError):
            raise ValueError("映射记录包含无效数值")
        if len(encoded.encode()) > 200_000:
            raise ValueError("映射记录过大")
        return self


class RecipePayload(BaseModel):
    model_config = ConfigDict(allow_inf_nan=False)
    id: uuid.UUID
    version: int = Field(ge=1, le=1_000_000)
    name: str = Field(min_length=1, max_length=100)
    summary: str = Field(max_length=4000)
    scene: str = Field(max_length=40)
    slot: Literal["nc", "cc", "ricoh"] | None = None
    kelvin: int | None = Field(default=None, gt=0)
    exposureThirds: int | None = None
    source: str = Field(max_length=300)
    favorite: bool = False
    updatedAt: float
    lastUsedAt: float | None = None
    slotEvidence: str = Field(default="", max_length=300)
    cameraStyle: str | None = Field(default=None, max_length=80)
    additionalParameters: dict[str, Any] | None = Field(default=None, max_length=25)
    requiredParameters: list[str] | None = Field(default=None, max_length=25)
    brand: str | None = Field(default=None, max_length=80)
    cameraModels: list[str] | None = Field(default=None, max_length=20)
    colorTags: list[str] | None = Field(default=None, max_length=20)
    personalCategory: str | None = Field(default=None, max_length=80)
    minimumFirmware: str | None = Field(default=None, max_length=30)
    styleResourceName: str | None = Field(default=None, max_length=200)
    sourceReference: RecipeSourceReferencePayload | None = None
    derivation: RecipeDerivationPayload | None = None

    @model_validator(mode="after")
    def validate_recipe(self):
        if not self.name.strip() or (self.slot and self.cameraStyle):
            raise ValueError("配方名称或照片风格定义无效")
        if self.cameraModels is not None and (not self.cameraModels or any(not item.strip() or len(item) > 100 for item in self.cameraModels)):
            raise ValueError("声明机型为空或过长")
        if self.colorTags and any(not item.strip() or len(item) > 80 for item in self.colorTags):
            raise ValueError("色彩标签为空或过长")
        if self.minimumFirmware and not re.fullmatch(r"[0-9]+(?:\.[0-9]+){0,3}", self.minimumFirmware):
            raise ValueError("最低固件需为数字版本")
        parameters = self.additionalParameters or {}
        if "wbshift" in parameters:
            shift = parameters["wbshift"]
            if not isinstance(shift, dict) or set(shift) != {"ba", "mg"} or any(type(item) not in (int, float) or not math.isfinite(item) or int(item) != item for item in shift.values()):
                raise ValueError("白平衡偏移需要 ba、mg 两个整数坐标")
        if any(not key.strip() or len(key) > 80 for key in parameters):
            raise ValueError("参数名称无效")
        def valid_value(value, depth=0):
            if depth > 8:
                return False
            if isinstance(value, float):
                return math.isfinite(value)
            if isinstance(value, str):
                return bool(value.strip()) and len(value) <= 2000
            if isinstance(value, dict):
                return len(value) <= 100 and all(len(key) <= 80 and valid_value(item, depth + 1) for key, item in value.items())
            if isinstance(value, list):
                return len(value) <= 100 and all(valid_value(item, depth + 1) for item in value)
            return isinstance(value, (bool, int)) or value is None
        if not all(valid_value(value) for value in parameters.values()) or len(json.dumps(parameters, ensure_ascii=False)) > 200_000:
            raise ValueError("配方参数格式无效或过大")
        configured = set(parameters)
        base = set()
        if self.slot or self.cameraStyle:
            base.add("picturestyle")
        if self.kelvin is not None:
            base.update(("wb", "colortemperature"))
        if self.exposureThirds is not None:
            base.add("exposure")
        if configured & base:
            raise ValueError("参数存在重复定义")
        if self.requiredParameters and not set(self.requiredParameters).issubset(configured | base):
            raise ValueError("必需字段不在配方已配置的项目中")
        return self


class PostPayload(BaseModel):
    title: str = Field(min_length=1, max_length=100)
    body: str = Field(min_length=1, max_length=8000)
    recipe: RecipePayload | None = None
    imageData: str | None = Field(default=None, max_length=27_000_000)
    tags: list[str] = Field(default_factory=list, max_length=12)
    processed: bool = False
    parameters: dict[str, str] = Field(default_factory=dict, max_length=12)
    parameterSources: dict[str, str] = Field(default_factory=dict, max_length=12)
    removeImage: bool = False
    version: int = Field(default=0, ge=0)


def image_file(encoded):
    if not encoded:
        return None
    try:
        raw = base64.b64decode(encoded, validate=True)
        if len(raw) > 20_000_000:
            raise ValueError()
        with Image.open(io.BytesIO(raw)) as image:
            image.load()
            clean = ImageOps.exif_transpose(image).convert("RGB")
            clean.thumbnail((4096, 4096))
            name = str(uuid.uuid4()) + ".jpg"
            clean.save(IMAGES / name, "JPEG", quality=92, exif=b"")
            return name
    except (ValueError, OSError, UnidentifiedImageError, Image.DecompressionBombError):
        raise HTTPException(422, "样片无法解码，或文件过大")


def post_view(c, row, current):
    uid = current["id"] if current else ""
    author = c.execute("SELECT id,name FROM users WHERE id=?", (row["author_id"],)).fetchone()
    recipe = json.loads(row["recipe"]) if row["recipe"] else None
    if recipe:
        recipe.pop("sourceReference", None)
        recipe["source"] = "社区作品 " + row["id"] + " V" + str(row["version"]) + "；作者自报"
    active = [r["kind"] for r in c.execute("SELECT kind FROM actions WHERE user_id=? AND post_id=?", (uid, row["id"]))]
    return {"id": row["id"], "title": row["title"], "body": row["body"], "author": identity(author),
            "createdAt": row["created"], "recipe": recipe,
            "imageURL": "/images/" + row["image"] if row["image"] else None, "tags": json.loads(row["tags"]),
            "processed": bool(row["processed"]), "parameters": json.loads(row["parameters"]), "parameterSources": json.loads(row["parameter_sources"]), "version": row["version"],
            "likes": c.execute("SELECT count(*) FROM actions WHERE post_id=? AND kind='like'", (row["id"],)).fetchone()[0],
            "liked": "like" in active, "saved": "save" in active, "status": row["status"],
            "following": bool(c.execute("SELECT 1 FROM follows WHERE user_id=? AND target_id=?", (uid, row["author_id"])).fetchone())}


def visible_post(c, post_id, current):
    row = c.execute("SELECT * FROM posts WHERE id=? AND status!='deleted'", (post_id,)).fetchone()
    if not row or (row["status"] != "approved" and (not current or row["author_id"] != current["id"])):
        raise HTTPException(404, "内容已下架或不存在")
    if current and c.execute("SELECT 1 FROM blocks WHERE (user_id=? AND target_id=?) OR (user_id=? AND target_id=?)", (current["id"], row["author_id"], row["author_id"], current["id"])).fetchone():
        raise HTTPException(404, "内容不可用")
    return row


def post_listing_parts(scope, current):
    uid = current["id"] if current else ""
    source = "posts p"
    args = []
    content = {key: "p." + key for key in ("title", "body", "recipe", "tags")}
    if scope == "saved":
        source += " JOIN actions s ON s.post_id=p.id AND s.user_id=? AND s.kind='save'"
        args.append(uid)
        content = {key: f"CASE WHEN s.snapshot IS NOT NULL THEN json_extract(s.snapshot,'$.{key}') ELSE p.{key} END" for key in content}
    conditions = ["p.author_id=? AND p.status!='deleted'" if scope == "mine" else "p.status='approved'"]
    if scope == "mine":
        args.append(uid)
    conditions.append("NOT EXISTS(SELECT 1 FROM blocks b WHERE (b.user_id=? AND b.target_id=p.author_id) OR (b.target_id=? AND b.user_id=p.author_id))")
    args += [uid, uid]
    if scope == "following":
        conditions.append("EXISTS(SELECT 1 FROM follows f WHERE f.user_id=? AND f.target_id=p.author_id)")
        args.append(uid)
    return source, content, conditions, args


@app.get("/posts")
def posts(q: str = "", tag: str = "", order: str = "latest", scope: str = "all", offset: int = 0,
          scene: str = "", color: str = "", brand: str = "", model: str = "", current=Depends(user)):
    source, content, conditions, args = post_listing_parts(scope, current)
    recipe = "(" + content["recipe"] + ")"
    if q:
        conditions.append(f"(({content['title']}) LIKE ? OR ({content['body']}) LIKE ? OR {recipe} LIKE ?)")
        args += ["%" + q[:200] + "%"] * 3
    if tag:
        conditions.append(f"EXISTS(SELECT 1 FROM json_each(({content['tags']})) WHERE value=?)")
        args.append(tag[:40])
    for value, key in ((scene, "scene"), (brand, "brand")):
        if value:
            expression = f"json_extract({recipe},'$.{key}')"
            if key == "brand":
                expression = f"CASE WHEN {recipe} IS NOT NULL THEN COALESCE({expression},'佳能') END"
            conditions.append(expression + "=?")
            args.append(value[:100])
    if model:
        conditions.append(f"EXISTS(SELECT 1 FROM json_each(COALESCE(json_extract({recipe},'$.cameraModels'),'[\"EOS R6 Mark II\"]')) WHERE value=?) AND {recipe} IS NOT NULL")
        args.append(model[:100])
    if color:
        conditions.append(f"EXISTS(SELECT 1 FROM json_each(json_extract({recipe},'$.colorTags')) WHERE value=?)")
        args.append(color[:80])
    order_by = "p.featured DESC,p.created DESC" if order == "featured" else "p.created DESC"
    with db() as c:
        rows = c.execute("SELECT p.*" + (",s.snapshot AS saved_snapshot" if scope == "saved" else "") + " FROM " + source + " WHERE " + " AND ".join(conditions) + " ORDER BY " + order_by + " LIMIT 30 OFFSET ?", args + [max(0, min(offset, 100000))]).fetchall()
        result = []
        for row in rows:
            if scope == "saved" and row["saved_snapshot"]:
                original = json.loads(row["saved_snapshot"])
                original["saved"] = True
                result.append(original)
            else:
                result.append(post_view(c, row, current))
        return result


@app.get("/posts/filters")
def post_filters(scope: str = "all", current=Depends(user)):
    source, content, conditions, args = post_listing_parts(scope, current)
    recipe = "(" + content["recipe"] + ")"
    base = "SELECT " + recipe + " AS recipe FROM " + source + " WHERE " + " AND ".join(conditions) + " AND " + recipe + " IS NOT NULL"
    result = {}
    with db() as c:
        for name, path in (("scenes", "scene"), ("brands", "brand")):
            value = "COALESCE(json_extract(recipe,'$.brand'),'佳能')" if path == "brand" else "json_extract(recipe,'$.scene')"
            rows = c.execute(f"SELECT DISTINCT {value} AS value FROM ({base}) WHERE {value} IS NOT NULL AND {value}!='' ORDER BY value LIMIT 200", args).fetchall()
            result[name] = [row["value"] for row in rows]
        for name, path in (("models", "cameraModels"), ("colors", "colorTags")):
            value = f"json_extract(recipe,'$.{path}')"
            if path == "cameraModels":
                value = f"COALESCE({value},'[\"EOS R6 Mark II\"]')"
            rows = c.execute(f"SELECT DISTINCT j.value AS value FROM ({base}) r,json_each({value}) j WHERE j.type='text' AND j.value!='' ORDER BY value LIMIT 200", args).fetchall()
            result[name] = [row["value"] for row in rows]
    return result


@app.get("/posts/{post_id}")
def post(post_id: uuid.UUID, version: int | None = None, current=Depends(user)):
    with db() as c:
        row = visible_post(c, str(post_id), current)
        if version is not None and version != row["version"]:
            old = c.execute("SELECT payload FROM versions WHERE post_id=? AND version=?", (str(post_id), version)).fetchone()
            if not old:
                raise HTTPException(404, "此历史版本不存在")
            result = json.loads(old["payload"])
            result["saved"] = bool(current and c.execute("SELECT 1 FROM actions WHERE user_id=? AND post_id=? AND kind='save' AND version=?", (current["id"], str(post_id), version)).fetchone())
            return result
        return post_view(c, row, current)


@app.post("/posts")
def create_post(value: PostPayload, current=Depends(member)):
    return write_post(None, value, current)


@app.put("/posts/{post_id}")
def edit_post(post_id: uuid.UUID, value: PostPayload, current=Depends(member)):
    return write_post(str(post_id), value, current)


def write_post(post_id, value, current):
    if value.recipe and value.recipe.slot not in {None, "nc", "cc", "ricoh"}:
        raise HTTPException(422, "无效的槽位")
    if any(len(t) > 40 for t in value.tags):
        raise HTTPException(422, "标签过长")
    parameters = {k: str(v)[:100] for k, v in value.parameters.items() if k in {"机型", "镜头", "焦距", "光圈", "快门", "ISO", "曝光补偿", "白平衡", "光线", "场景"}}
    parameter_sources = {key: value.parameterSources.get(key, "手动填写") if value.parameterSources.get(key) in {"原文件读取", "手动填写", "App 记录"} else "手动填写" for key in parameters}
    new_image = None
    try:
        with db() as c:
            c.execute("BEGIN IMMEDIATE")
            previous = c.execute("SELECT * FROM posts WHERE id=? AND author_id=? AND status!='deleted'", (post_id, current["id"])).fetchone() if post_id else None
            if post_id and not previous:
                raise HTTPException(404, "作品不存在")
            if previous and value.version != previous["version"]:
                raise HTTPException(409, "作品已更新，请刷新后编辑")
            new_image = image_file(value.imageData)
            image = new_image or (previous["image"] if previous and not value.removeImage else None)
            pid = post_id or str(uuid.uuid4())
            version = previous["version"] + 1 if previous else 1
            recipe = value.recipe.model_dump(mode="json") if value.recipe else None
            # Version the supplied immutable recipe snapshot with every public edit.
            if recipe:
                recipe.update(source="作者自报；未经官方机身验证", slotEvidence="", favorite=False, lastUsedAt=None, personalCategory=None, sourceReference=None)
            if previous:
                c.execute("INSERT OR IGNORE INTO versions VALUES(?,?,?)", (pid, previous["version"], json.dumps(post_view(c, previous, current), ensure_ascii=False)))
                c.execute("UPDATE posts SET title=?,body=?,recipe=?,image=?,tags=?,processed=?,parameters=?,parameter_sources=?,version=?,status='pending',featured=0 WHERE id=?", (value.title.strip(), value.body, json.dumps(recipe) if recipe else None, image, json.dumps(value.tags), int(value.processed), json.dumps(parameters), json.dumps(parameter_sources), version, pid))
            else:
                c.execute("INSERT INTO posts(id,author_id,title,body,recipe,image,tags,processed,parameters,parameter_sources,version,created) VALUES(?,?,?,?,?,?,?,?,?,?,?,?)", (pid, current["id"], value.title.strip(), value.body, json.dumps(recipe) if recipe else None, image, json.dumps(value.tags), int(value.processed), json.dumps(parameters), json.dumps(parameter_sources), version, time.time()))
            return post_view(c, c.execute("SELECT * FROM posts WHERE id=?", (pid,)).fetchone(), current)
    except Exception:
        if new_image:
            (IMAGES / new_image).unlink(missing_ok=True)
        raise


@app.delete("/posts/{post_id}")
def delete_post(post_id: uuid.UUID, current=Depends(member)):
    with db() as c:
        result = c.execute("UPDATE posts SET status='deleted',featured=0 WHERE id=? AND author_id=?", (str(post_id), current["id"]))
        if result.rowcount != 1:
            raise HTTPException(404, "作品不存在")
    return {"ok": True}


@app.get("/images/{name}")
def image(name: str):
    if not name.endswith(".jpg"):
        raise HTTPException(404)
    try:
        uuid.UUID(name[:-4])
    except ValueError:
        raise HTTPException(404)
    with db() as c:
        row = c.execute("SELECT 1 FROM posts WHERE image=? AND status='approved'", (name,)).fetchone()
    if not row or not (IMAGES / name).is_file():
        raise HTTPException(404)
    return FileResponse(IMAGES / name, media_type="image/jpeg")


class Switch(BaseModel):
    enabled: bool
    version: int | None = None


@app.put("/posts/{post_id}/actions/{kind}")
def action(post_id: uuid.UUID, kind: str, value: Switch, current=Depends(member)):
    if kind not in {"like", "save"}:
        raise HTTPException(404)
    with db() as c:
        row = visible_post(c, str(post_id), current)
        if value.enabled:
            snapshot = post_view(c, row, current)
            version = value.version or row["version"]
            if version != row["version"]:
                old = c.execute("SELECT payload FROM versions WHERE post_id=? AND version=?", (str(post_id), version)).fetchone()
                if not old:
                    raise HTTPException(404, "历史版本不存在")
                snapshot = json.loads(old["payload"])
            c.execute("INSERT OR REPLACE INTO actions VALUES(?,?,?,?,?)", (current["id"], str(post_id), kind, version, json.dumps(snapshot, ensure_ascii=False)))
        else:
            c.execute("DELETE FROM actions WHERE user_id=? AND post_id=? AND kind=?", (current["id"], str(post_id), kind))
        result = post_view(c, row, current)
        if value.version is not None and value.version != row["version"]:
            old = c.execute("SELECT payload FROM versions WHERE post_id=? AND version=?", (str(post_id), value.version)).fetchone()
            if old:
                original = json.loads(old["payload"])
                for field in ["likes", "liked", "following"]:
                    original[field] = result[field]
                original["saved"] = bool(c.execute("SELECT 1 FROM actions WHERE user_id=? AND post_id=? AND kind='save' AND version=?", (current["id"], str(post_id), value.version)).fetchone())
                return original
        return result


class CommentPayload(BaseModel):
    body: str = Field(min_length=1, max_length=2000)


@app.get("/posts/{post_id}/comments")
def comments(post_id: uuid.UUID, current=Depends(user)):
    with db() as c:
        visible_post(c, str(post_id), current)
        uid = current["id"] if current else ""
        rows = c.execute("SELECT c.*,u.name FROM comments c JOIN users u ON c.author_id=u.id WHERE c.post_id=? AND (c.status='approved' OR (c.author_id=? AND c.status='pending')) AND NOT EXISTS(SELECT 1 FROM blocks b WHERE (b.user_id=? AND b.target_id=c.author_id) OR (b.target_id=? AND b.user_id=c.author_id)) ORDER BY c.created LIMIT 200", (str(post_id), uid, uid, uid)).fetchall()
        return [{"id": r["id"], "body": r["body"], "author": {"id": r["author_id"], "name": r["name"]}, "createdAt": r["created"], "status": r["status"]} for r in rows]


@app.post("/posts/{post_id}/comments")
def comment(post_id: uuid.UUID, value: CommentPayload, current=Depends(member)):
    with db() as c:
        visible_post(c, str(post_id), current)
        cid, now = str(uuid.uuid4()), time.time()
        c.execute("INSERT INTO comments(id,post_id,author_id,body,created) VALUES(?,?,?,?,?)", (cid, str(post_id), current["id"], value.body.strip(), now))
    return {"id": cid, "body": value.body.strip(), "author": identity(current), "createdAt": now, "status": "pending"}


@app.delete("/comments/{comment_id}")
def delete_comment(comment_id: uuid.UUID, current=Depends(member)):
    with db() as c:
        c.execute("UPDATE comments SET status='deleted',body='' WHERE id=? AND author_id=?", (str(comment_id), current["id"]))
    return {"ok": True}


@app.put("/users/{target}/follow")
def follow(target: uuid.UUID, value: Switch, current=Depends(member)):
    return user_relation("follows", str(target), value.enabled, current)


@app.put("/users/{target}/block")
def block(target: uuid.UUID, value: Switch, current=Depends(member)):
    return user_relation("blocks", str(target), value.enabled, current)


def user_relation(table, target, enabled, current):
    if target == current["id"]:
        raise HTTPException(422, "不能操作自己")
    with db() as c:
        if not c.execute("SELECT 1 FROM users WHERE id=? AND deleted=0", (target,)).fetchone():
            raise HTTPException(404)
        if enabled:
            c.execute(f"INSERT OR IGNORE INTO {table} VALUES(?,?)", (current["id"], target))
            if table == "blocks":
                c.execute("DELETE FROM follows WHERE (user_id=? AND target_id=?) OR (user_id=? AND target_id=?)", (current["id"], target, target, current["id"]))
        else:
            c.execute(f"DELETE FROM {table} WHERE user_id=? AND target_id=?", (current["id"], target))
    return {"ok": True}


@app.get("/me/blocks")
def blocked_users(current=Depends(member)):
    with db() as c:
        return [identity(r) for r in c.execute("SELECT u.id,u.name FROM blocks b JOIN users u ON u.id=b.target_id WHERE b.user_id=?", (current["id"],))]


class Complaint(BaseModel):
    targetID: str = Field(max_length=40)
    kind: str = Field(default="post", pattern="^(post|comment|user|course|challenge)$")
    reason: str = Field(min_length=1, max_length=2000)


@app.post("/reports")
def report(value: Complaint, current=Depends(member)):
    return complaint("reports", value, current)


@app.post("/appeals")
def appeal(value: Complaint, current=Depends(member)):
    with db() as c:
        post = c.execute("SELECT 1 FROM posts WHERE id=? AND author_id=?", (value.targetID, current["id"])).fetchone()
        comment = c.execute("SELECT 1 FROM comments WHERE id=? AND author_id=?", (value.targetID, current["id"])).fetchone()
        course = c.execute("SELECT 1 FROM courses WHERE id=? AND author_id=?", (value.targetID, current["id"])).fetchone()
        challenge = c.execute("SELECT 1 FROM challenges WHERE id=? AND author_id=?", (value.targetID, current["id"])).fetchone()
        if not post and not comment and not course and not challenge:
            raise HTTPException(404)
    return complaint("appeals", value, current)


def complaint(table, value, current):
    identifier = str(uuid.uuid4())
    with db() as c:
        if table == "reports":
            c.execute("INSERT INTO reports(id,user_id,target_id,kind,reason,created) VALUES(?,?,?,?,?,?)", (identifier, current["id"], value.targetID, value.kind, value.reason, time.time()))
        else:
            c.execute("INSERT INTO appeals(id,user_id,target_id,reason,created) VALUES(?,?,?,?,?)", (identifier, current["id"], value.targetID, value.reason, time.time()))
    return {"ok": True, "id": identifier}


@app.get("/me/requests")
def my_requests(current=Depends(member)):
    with db() as c:
        return [{"id": r["id"], "kind": table, "reason": r["reason"], "status": r["status"], "response": r["response"], "targetID": r["target_id"]} for table in ["reports", "appeals"] for r in c.execute(f"SELECT * FROM {table} WHERE user_id=? ORDER BY created DESC", (current["id"],))]


@app.get("/moderation", dependencies=[Depends(admin)])
def moderation():
    with db() as c:
        result = []
        for table in ["posts", "comments", "courses", "challenges", "reports", "appeals"]:
            pending = "pending" if table in {"posts", "comments", "courses", "challenges"} else "open"
            for row in c.execute(f"SELECT * FROM {table} WHERE status=? LIMIT 100", (pending,)):
                r = dict(row)
                result.append({"id": r["id"], "kind": table, "text": r.get("title", "") + "\n" + r.get("body", r.get("reason", "")) + ("\n" + r.get("payload", "") if table in {"courses", "challenges"} else ""), "targetID": r.get("target_id", r["id"]), "targetKind": r.get("kind"), "status": r["status"]})
        return result


class Decision(BaseModel):
    kind: str = Field(pattern="^(posts|comments|courses|challenges|reports|appeals)$")
    status: str = Field(pattern="^(approved|hidden|resolved|rejected)$")
    response: str = Field(default="", max_length=2000)
    featured: bool = False


@app.put("/moderation/{identifier}", dependencies=[Depends(admin)])
def moderate(identifier: uuid.UUID, value: Decision):
    with db() as c:
        if value.status in {"hidden", "resolved", "rejected"} and not value.response.strip():
            raise HTTPException(422, "请填写处置原因或申诉答复")
        if value.kind in {"posts", "comments", "courses", "challenges"}:
            if value.status not in {"approved", "hidden"}:
                raise HTTPException(422)
            if value.kind == "courses" and value.status == "approved":
                course = c.execute("SELECT video_id FROM courses WHERE id=? AND status!='deleted'", (str(identifier),)).fetchone()
                if course and course[0] and not c.execute("SELECT 1 FROM course_video WHERE id=? AND status='ready'", (course[0],)).fetchone():
                    raise HTTPException(409, "课程视频尚未处理完成，请先核对视频和时间字幕")
            updated = c.execute(f"UPDATE {value.kind} SET status=? WHERE id=? AND status!='deleted'", (value.status, str(identifier)))
            if not updated.rowcount:
                raise HTTPException(404, "待处置内容不存在或已删除")
            if value.kind in {"posts", "courses", "challenges"}:
                c.execute(f"UPDATE {value.kind} SET featured=? WHERE id=?", (int(value.featured and value.status == "approved"), str(identifier)))
        else:
            if value.status not in {"resolved", "rejected"}:
                raise HTTPException(422)
            updated = c.execute(f"UPDATE {value.kind} SET status=?,response=? WHERE id=?", (value.status, value.response, str(identifier)))
            if not updated.rowcount:
                raise HTTPException(404, "请求已不存在")
        c.execute("INSERT INTO moderation_events VALUES(?,?,?,?,?,?,?)", (str(uuid.uuid4()), value.kind, str(identifier), value.status, value.response.strip(), time.time(), os.environ.get("PUDDING_MODERATOR_NAME", "内容管理员")))
    return {"ok": True}

# Personal synchronization is explicit and independent of public posts.
with db() as c:
    c.executescript("""
    CREATE TABLE IF NOT EXISTS user_sync(user_id TEXT PRIMARY KEY REFERENCES users(id), revision INTEGER NOT NULL, payload TEXT NOT NULL);
    CREATE TABLE IF NOT EXISTS private_media(id TEXT PRIMARY KEY, user_id TEXT NOT NULL REFERENCES users(id), name TEXT NOT NULL, path TEXT NOT NULL, bytes INTEGER NOT NULL, checksum TEXT NOT NULL, created REAL NOT NULL, UNIQUE(user_id,checksum));
    """)
PRIVATE_MEDIA = ROOT / "private"
PRIVATE_MEDIA.mkdir(exist_ok=True)


class SyncData(BaseModel):
    recipes: list[RecipePayload] = Field(default_factory=list, max_length=5000)
    versions: list[RecipePayload] = Field(default_factory=list, max_length=10000)
    favorites: list[RecipePayload] = Field(default_factory=list, max_length=5000)
    completed: list[str] = Field(default_factory=list, max_length=10000)
    practice: list[str] = Field(default_factory=list, max_length=50000)
    notes: dict[str, str] = Field(default_factory=dict)


class SyncPayload(BaseModel):
    revision: int = Field(ge=0)
    data: SyncData


@app.get("/me/sync")
def get_sync(current=Depends(member)):
    with db() as c:
        row = c.execute("SELECT * FROM user_sync WHERE user_id=?", (current["id"],)).fetchone()
        return {"revision": row["revision"], "data": json.loads(row["payload"])} if row else {"revision": 0, "data": {"recipes": [], "versions": [], "favorites": [], "completed": [], "practice": [], "notes": {}}}


@app.put("/me/sync")
def put_sync(value: SyncPayload, current=Depends(member)):
    data = value.data.model_dump(mode="json")
    if any(len(k) > 200 or len(v) > 30000 for k, v in data["notes"].items()):
        raise HTTPException(422, "笔记或课程标识过长")
    payload = json.dumps(data, ensure_ascii=False, allow_nan=False)
    if len(payload.encode()) > 5_000_000:
        raise HTTPException(413, "个人设置超过同步大小限制")
    with db() as c:
        c.execute("BEGIN IMMEDIATE")
        row = c.execute("SELECT revision FROM user_sync WHERE user_id=?", (current["id"],)).fetchone()
        revision = row[0] if row else 0
        if revision != value.revision:
            raise HTTPException(409, "其他设备已更新，请先读取云端并合并")
        c.execute("INSERT OR REPLACE INTO user_sync VALUES(?,?,?)", (current["id"], revision + 1, payload))
        return {"revision": revision + 1, "data": data}


def backup_view(row):
    return {"id": row["id"], "name": row["name"], "bytes": row["bytes"], "checksum": row["checksum"], "createdAt": row["created"]}


@app.get("/me/media")
def private_files(offset: int = 0, limit: int = 1000, current=Depends(member)):
    with db() as c:
        return [backup_view(r) for r in c.execute("SELECT * FROM private_media WHERE user_id=? ORDER BY created DESC LIMIT ? OFFSET ?", (current["id"], max(1, min(limit, 1000)), max(0, min(offset, 100000))))]


@app.post("/me/media")
async def upload_private_file(request: Request, current=Depends(member), x_file_name: str = Header(default="原文件"), x_file_checksum: str = Header(default="")):
    if len(x_file_checksum) != 64 or any(ch not in "0123456789abcdef" for ch in x_file_checksum):
        raise HTTPException(422, "缺少有效的文件校验值")
    identifier = str(uuid.uuid4())
    temporary = PRIVATE_MEDIA / (identifier + ".part")
    target = PRIVATE_MEDIA / identifier
    digest, size = hashlib.sha256(), 0
    try:
        with temporary.open("xb") as handle:
            async for chunk in request.stream():
                size += len(chunk)
                if size > 1_000_000_000:
                    raise HTTPException(413, "单文件限制为 1 GB")
                handle.write(chunk)
                digest.update(chunk)
        if size == 0 or digest.hexdigest() != x_file_checksum:
            raise HTTPException(422, "文件完整性校验不一致，未保存为完成备份")
        with db() as c:
            c.execute("BEGIN IMMEDIATE")
            existing = c.execute("SELECT * FROM private_media WHERE user_id=? AND checksum=?", (current["id"], x_file_checksum)).fetchone()
            if existing:
                return backup_view(existing)
            if not c.execute("SELECT 1 FROM users WHERE id=? AND deleted=0", (current["id"],)).fetchone():
                raise HTTPException(401)
            used = c.execute("SELECT COALESCE(SUM(bytes),0) FROM private_media WHERE user_id=?", (current["id"],)).fetchone()[0]
            if used + size > int(os.environ.get("PUDDING_USER_QUOTA_BYTES", "5000000000")):
                raise HTTPException(413, "私有备份空间不足")
            temporary.replace(target)
            # Names are user-facing metadata only; filesystem paths are generated IDs.
            from urllib.parse import unquote
            name = unquote(x_file_name).replace("/", "_").replace("\\", "_")[:255]
            c.execute("INSERT INTO private_media VALUES(?,?,?,?,?,?,?)", (identifier, current["id"], name or "原文件", identifier, size, digest.hexdigest(), time.time()))
            return backup_view(c.execute("SELECT * FROM private_media WHERE id=?", (identifier,)).fetchone())
    except Exception:
        target.unlink(missing_ok=True)
        raise
    finally:
        temporary.unlink(missing_ok=True)


@app.get("/me/media/{identifier}")
def download_private_file(identifier: uuid.UUID, current=Depends(member)):
    with db() as c:
        row = c.execute("SELECT * FROM private_media WHERE id=? AND user_id=?", (str(identifier), current["id"])).fetchone()
    if not row or not (PRIVATE_MEDIA / row["path"]).is_file():
        raise HTTPException(404, "私有备份不存在")
    return FileResponse(PRIVATE_MEDIA / row["path"], media_type="application/octet-stream", filename=row["name"])


@app.delete("/me/media/{identifier}")
def delete_private_file(identifier: uuid.UUID, current=Depends(member)):
    with db() as c:
        c.execute("BEGIN IMMEDIATE")
        row = c.execute("SELECT * FROM private_media WHERE id=? AND user_id=?", (str(identifier), current["id"])).fetchone()
        if not row:
            raise HTTPException(404)
        linked = c.execute("SELECT 1 FROM private_media_versions v JOIN private_media b ON b.id=v.backup_id WHERE b.user_id=? AND (json_extract(v.payload,'$.originalID')=? OR json_extract(v.payload,'$.lutResource.backupID')=?) AND b.id!=? LIMIT 1", (current["id"], str(identifier), str(identifier), str(identifier))).fetchone()
        processing = c.execute("SELECT 1 FROM course_video WHERE backup_id=? AND owner_id=? AND status IN ('queued','processing')", (str(identifier), current["id"])).fetchone()
        if linked or processing:
            raise HTTPException(409, "文件仍被其他素材的整理历史或视频任务引用，请先处理关联记录")
        c.execute("DELETE FROM private_media WHERE id=?", (str(identifier),))
    (PRIVATE_MEDIA / row["path"]).unlink(missing_ok=True)
    return {"ok": True}

from learning import register_learning
learning_features = register_learning(app, db, user, member, admin, identity, RecipePayload, post_view, visible_post, ROOT)

with db() as c:
    c.execute("CREATE TABLE IF NOT EXISTS moderation_events(id TEXT PRIMARY KEY,kind TEXT NOT NULL,target_id TEXT NOT NULL,status TEXT NOT NULL,response TEXT NOT NULL,created REAL NOT NULL,moderator TEXT NOT NULL)")


@app.get("/moderation/courses/{identifier}", dependencies=[Depends(admin)])
def review_course(identifier: uuid.UUID):
    with db() as c:
        row = c.execute("SELECT * FROM courses WHERE id=? AND status!='deleted'", (str(identifier),)).fetchone()
        if not row:
            raise HTTPException(404)
        return learning_features["course_view"](c, row)


@app.get("/moderation/challenges/{identifier}", dependencies=[Depends(admin)])
def review_challenge(identifier: uuid.UUID):
    with db() as c:
        row = c.execute("SELECT * FROM challenges WHERE id=? AND status!='deleted'", (str(identifier),)).fetchone()
        if not row:
            raise HTTPException(404)
        return learning_features["challenge_view"](c, row, None)


@app.get("/moderation/videos/{identifier}", dependencies=[Depends(admin)])
def review_course_video(identifier: uuid.UUID):
    with db() as c:
        row = c.execute("SELECT 1 FROM course_video WHERE id=? AND status='ready'", (str(identifier),)).fetchone()
    file = ROOT / "course-video" / (str(identifier) + ".mp4")
    if not row or not file.is_file():
        raise HTTPException(404, "审核视频尚未完成处理")
    return FileResponse(file, media_type="video/mp4")


@app.get("/me/moderation")
def my_moderation_decisions(current=Depends(member)):
    with db() as c:
        result = []
        for kind in ["posts", "comments", "courses", "challenges"]:
            rows = c.execute(f"SELECT m.*,t.{'body' if kind == 'comments' else 'title'} AS title FROM moderation_events m JOIN {kind} t ON t.id=m.target_id WHERE m.kind=? AND t.author_id=? ORDER BY m.created DESC LIMIT 100", (kind, current["id"])).fetchall()
            result += [{"id": r["id"], "kind": r["kind"], "title": r["title"], "status": r["status"], "response": r["response"], "createdAt": r["created"], "moderator": r["moderator"]} for r in rows]
        return sorted(result, key=lambda r: r["createdAt"], reverse=True)[:200]


from media_metadata import register_media_metadata
register_media_metadata(app, db, member, RecipePayload, backup_view)
