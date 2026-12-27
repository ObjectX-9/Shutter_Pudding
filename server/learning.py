import hashlib
import json
import math
import re
import threading
import subprocess
import time
import uuid
from pathlib import Path

from fastapi import BackgroundTasks, Depends, HTTPException
from fastapi.responses import FileResponse
from pydantic import BaseModel, Field, model_validator, ConfigDict


def register_learning(app, db, user, member, admin, identity, recipe_model, post_view, visible_post, root):
    media_folder = Path(root) / "course-video"
    media_folder.mkdir(exist_ok=True)
    video_slots = threading.BoundedSemaphore(2)
    with db() as c:
        c.executescript("""
        CREATE TABLE IF NOT EXISTS courses(id TEXT PRIMARY KEY,author_id TEXT NOT NULL REFERENCES users(id),title TEXT NOT NULL,body TEXT NOT NULL,payload TEXT NOT NULL,version INTEGER NOT NULL,created REAL NOT NULL,status TEXT NOT NULL DEFAULT 'pending',featured INTEGER NOT NULL DEFAULT 0,video_id TEXT);
        CREATE TABLE IF NOT EXISTS course_versions(course_id TEXT NOT NULL REFERENCES courses(id),version INTEGER NOT NULL,payload TEXT NOT NULL,PRIMARY KEY(course_id,version));
        CREATE TABLE IF NOT EXISTS course_video(id TEXT PRIMARY KEY,owner_id TEXT NOT NULL REFERENCES users(id),backup_id TEXT NOT NULL,status TEXT NOT NULL DEFAULT 'processing',bytes INTEGER,checksum TEXT,seconds REAL,error TEXT);
        CREATE TABLE IF NOT EXISTS challenges(id TEXT PRIMARY KEY,author_id TEXT NOT NULL REFERENCES users(id),title TEXT NOT NULL,body TEXT NOT NULL,payload TEXT NOT NULL,version INTEGER NOT NULL,created REAL NOT NULL,status TEXT NOT NULL DEFAULT 'pending',featured INTEGER NOT NULL DEFAULT 0);
        CREATE TABLE IF NOT EXISTS challenge_versions(challenge_id TEXT NOT NULL REFERENCES challenges(id),version INTEGER NOT NULL,payload TEXT NOT NULL,PRIMARY KEY(challenge_id,version));
        CREATE TABLE IF NOT EXISTS challenge_entries(challenge_id TEXT NOT NULL REFERENCES challenges(id),post_id TEXT NOT NULL REFERENCES posts(id),post_version INTEGER NOT NULL,user_id TEXT NOT NULL REFERENCES users(id),created REAL NOT NULL,status TEXT NOT NULL DEFAULT 'active',PRIMARY KEY(challenge_id,post_id,post_version));
        CREATE TABLE IF NOT EXISTS collaborations(id TEXT PRIMARY KEY,challenge_id TEXT NOT NULL REFERENCES challenges(id),owner_id TEXT NOT NULL REFERENCES users(id),target_id TEXT NOT NULL REFERENCES users(id),status TEXT NOT NULL DEFAULT 'pending',created REAL NOT NULL,UNIQUE(challenge_id,target_id));
        """)
        columns = {row["name"] for row in c.execute("PRAGMA table_info(course_video)")}
        if "lease_until" not in columns:
            c.execute("ALTER TABLE course_video ADD COLUMN lease_until REAL NOT NULL DEFAULT 0")
        if "generation" not in columns:
            c.execute("ALTER TABLE course_video ADD COLUMN generation TEXT")

    def recover_video_jobs(c):
        c.execute("UPDATE course_video SET status='failed',error=? WHERE status IN ('queued','processing') AND lease_until<?", ("视频处理已中断；原始视频仍独立保存，可主动重新提交处理。", time.time()))

    def enqueue_video(c, owner, identifier=None):
        recover_video_jobs(c)
        if c.execute("SELECT count(*) FROM course_video WHERE owner_id=? AND status IN ('queued','processing')", (owner,)).fetchone()[0] >= 2:
            raise HTTPException(409, "已有课程视频在处理队列中，请完成后再提交")
        if c.execute("SELECT count(*) FROM course_video WHERE status IN ('queued','processing')").fetchone()[0] >= 4:
            raise HTTPException(409, "视频处理队列已满，请稍后主动重试")
        if identifier:
            c.execute("UPDATE course_video SET status='queued',error=NULL,lease_until=?,generation=NULL WHERE id=? AND owner_id=?", (time.time() + 3600, identifier, owner))

    def validate_captions(text):
        if not text or len(text) > 1_000_000:
            raise HTTPException(422, "视频课程必须附有有效的 VTT / SRT 时间字幕")
        text = text.lstrip("\ufeff").replace("\r\n", "\n").replace("\r", "\n")
        def seconds(value):
            match = re.fullmatch(r"(?:(\d{1,3}):)?(\d{2}):(\d{2})[.,](\d{3})", value.strip())
            if not match:
                raise ValueError("timestamp")
            hours, minutes, whole, fraction = match.groups()
            if int(minutes) >= 60 or int(whole) >= 60:
                raise ValueError("timestamp")
            return int(hours or 0) * 3600 + int(minutes) * 60 + int(whole) + int(fraction) / 1000
        count = 0
        try:
            for block in re.split(r"\n\s*\n", text):
                lines = block.strip().splitlines()
                timing = next((index for index, line in enumerate(lines) if "-->" in line), None)
                if timing is None:
                    if lines and not (lines[0].startswith("WEBVTT") or lines[0].startswith("NOTE") or lines[0] in {"STYLE", "REGION"}):
                        raise ValueError("cue")
                    continue
                start, finish = lines[timing].split("-->", 1)
                end = seconds(finish.strip().split()[0])
                if not 0 <= seconds(start) < end <= 600 or not "\n".join(lines[timing + 1:]).strip():
                    raise ValueError("cue")
                count += 1
            if not 0 < count <= 4000:
                raise ValueError("cue count")
        except (ValueError, IndexError):
            raise HTTPException(422, "字幕需包含有效时间段和正文，时间不得超过十分钟")
        return text

    def blocked(c, uid, author):
        return bool(uid and c.execute("SELECT 1 FROM blocks WHERE (user_id=? AND target_id=?) OR (user_id=? AND target_id=?)", (uid, author, author, uid)).fetchone())

    def visible(c, table, identifier, current):
        row = c.execute(f"SELECT * FROM {table} WHERE id=? AND status!='deleted'", (identifier,)).fetchone()
        uid = current["id"] if current else ""
        editor = bool(row and table == "challenges" and uid and c.execute("SELECT 1 FROM collaborations WHERE challenge_id=? AND target_id=? AND status='accepted'", (identifier, uid)).fetchone())
        if not row or (row["status"] != "approved" and row["author_id"] != uid and not editor):
            raise HTTPException(404, "内容已下架或不存在")
        if blocked(c, uid, row["author_id"]):
            raise HTTPException(404, "作者内容不可用")
        return row

    def recipe_snapshot(value, source):
        if value is None:
            return None
        result = value.model_dump(mode="json")
        result.update(source=source + "；作者自报", slotEvidence="", favorite=False, lastUsedAt=None, personalCategory=None, sourceReference=None)
        return result

    def author(c, row):
        return identity(c.execute("SELECT id,name FROM users WHERE id=?", (row["author_id"],)).fetchone())

    def video_view(c, identifier):
        recover_video_jobs(c)
        row = c.execute("SELECT * FROM course_video WHERE id=?", (identifier,)).fetchone() if identifier else None
        return {"id": row["id"], "status": row["status"], "bytes": row["bytes"], "checksum": row["checksum"], "seconds": row["seconds"], "error": row["error"]} if row else None

    def course_view(c, row):
        data = json.loads(row["payload"])
        if data.get("recipe"):
            data["recipe"]["source"] = f"创作者课程 {row['id']} V{row['version']}；作者自报"
        return {**data, "id": row["id"], "author": author(c, row), "version": row["version"], "createdAt": row["created"], "status": row["status"], "featured": bool(row["featured"]), "video": video_view(c, row["video_id"])}

    def challenge_view(c, row, current):
        data = json.loads(row["payload"])
        uid = current["id"] if current else ""
        collaborators = [identity(r) for r in c.execute("SELECT u.id,u.name FROM collaborations x JOIN users u ON u.id=x.target_id WHERE x.challenge_id=? AND x.status='accepted' AND u.deleted=0", (row["id"],))]
        count = c.execute("SELECT count(*) FROM challenge_entries e JOIN posts p ON p.id=e.post_id WHERE e.challenge_id=? AND e.status='active' AND p.status='approved'", (row["id"],)).fetchone()[0]
        joined = bool(uid and c.execute("SELECT 1 FROM challenge_entries WHERE challenge_id=? AND user_id=? AND status='active'", (row["id"], uid)).fetchone())
        return {**data, "id": row["id"], "author": author(c, row), "version": row["version"], "createdAt": row["created"], "status": row["status"], "featured": bool(row["featured"]), "collaborators": collaborators, "entryCount": count, "joined": joined}

    class Chapter(BaseModel):
        id: uuid.UUID
        title: str = Field(min_length=1, max_length=100)
        body: str = Field(min_length=1, max_length=12000)

    class CoursePayload(BaseModel):
        title: str = Field(min_length=1, max_length=100)
        summary: str = Field(min_length=1, max_length=1000)
        goal: str = Field(min_length=1, max_length=3000)
        audience: str = Field(min_length=1, max_length=1000)
        preparation: str = Field(min_length=1, max_length=3000)
        category: str = Field(default="实拍", max_length=40)
        cameraModels: list[str] = Field(default_factory=list, max_length=20)
        minutes: int = Field(ge=1, le=600)
        chapters: list[Chapter] = Field(min_length=1, max_length=30)
        practice: list[str] = Field(min_length=1, max_length=20)
        reviewChecklist: list[str] = Field(min_length=1, max_length=20)
        commonQuestions: str = Field(min_length=1, max_length=6000)
        recipe: recipe_model | None = None
        videoBackupID: uuid.UUID | None = None
        removeVideo: bool = False
        captionsVTT: str | None = Field(default=None, max_length=1_000_000)
        rightsConfirmed: bool
        version: int = Field(default=0, ge=0)

        @model_validator(mode="after")
        def validate_content(self):
            if not self.rightsConfirmed:
                raise ValueError("发布前需要确认作品与课程资源的分享权利")
            if any(not value.strip() or len(value) > 2000 for value in self.practice + self.reviewChecklist):
                raise ValueError("练习或检查项为空或过长")
            if len({item.id for item in self.chapters}) != len(self.chapters):
                raise ValueError("章节标识重复")
            return self

    class ChallengePayload(BaseModel):
        model_config = ConfigDict(allow_inf_nan=False)
        title: str = Field(min_length=1, max_length=100)
        body: str = Field(min_length=1, max_length=6000)
        category: str = Field(default="日常", max_length=40)
        startsAt: float
        endsAt: float
        rules: list[str] = Field(min_length=1, max_length=20)
        reviewChecklist: list[str] = Field(min_length=1, max_length=20)
        courseID: uuid.UUID | None = None
        courseVersion: int | None = Field(default=None, ge=1)
        recipe: recipe_model | None = None
        rightsConfirmed: bool
        version: int = Field(default=0, ge=0)

        @model_validator(mode="after")
        def validate_dates(self):
            if not self.rightsConfirmed or self.endsAt <= self.startsAt:
                raise ValueError("请确认内容权利和有效的开始、结束时间")
            if any(not value.strip() or len(value) > 2000 for value in self.rules + self.reviewChecklist):
                raise ValueError("规则或检查项为空或过长")
            return self

    def listing(c, table, current, q, scope, offset):
        uid = current["id"] if current else ""
        if scope == "mine" and table == "challenges":
            state = "(author_id=? OR EXISTS(SELECT 1 FROM collaborations x WHERE x.challenge_id=challenges.id AND x.target_id=? AND x.status='accepted')) AND status!='deleted'"
            args = [uid, uid]
        else:
            state = "author_id=? AND status!='deleted'" if scope == "mine" else "status='approved'"
            args = [uid] if scope == "mine" else []
        state += " AND NOT EXISTS(SELECT 1 FROM blocks b WHERE (b.user_id=? AND b.target_id=author_id) OR (b.target_id=? AND b.user_id=author_id))"
        args += [uid, uid]
        if q:
            state += " AND (title LIKE ? OR body LIKE ?)"
            args += ["%" + q[:200] + "%"] * 2
        return c.execute(f"SELECT * FROM {table} WHERE {state} ORDER BY featured DESC,created DESC LIMIT 30 OFFSET ?", args + [max(0, min(offset, 100000))]).fetchall()

    @app.get("/learning/courses")
    def courses(q: str = "", scope: str = "all", offset: int = 0, current=Depends(user)):
        with db() as c:
            return [course_view(c, row) for row in listing(c, "courses", current, q, scope, offset)]

    @app.get("/learning/courses/{identifier}")
    def course(identifier: uuid.UUID, version: int | None = None, current=Depends(user)):
        with db() as c:
            row = visible(c, "courses", str(identifier), current)
            if version is not None and version != row["version"]:
                old = c.execute("SELECT payload FROM course_versions WHERE course_id=? AND version=?", (str(identifier), version)).fetchone()
                if not old:
                    raise HTTPException(404, "课程版本不存在")
                return json.loads(old["payload"])
            return course_view(c, row)

    def encode_video(identifier):
        generation = str(uuid.uuid4())
        target = media_folder / (identifier + ".mp4")
        temporary = media_folder / (identifier + "-" + generation + ".part.mp4")
        acquired = video_slots.acquire(timeout=1800)
        if not acquired:
            with db() as c:
                c.execute("UPDATE course_video SET status='failed',error=? WHERE id=? AND status='queued'", ("视频处理排队超时，可主动重试。", identifier))
            return
        try:
            with db() as c:
                c.execute("BEGIN IMMEDIATE")
                recover_video_jobs(c)
                claimed = c.execute("UPDATE course_video SET status='processing',generation=?,lease_until=? WHERE id=? AND status='queued'", (generation, time.time() + 1200, identifier))
                if not claimed.rowcount:
                    return
                row = c.execute("SELECT v.*,m.path FROM course_video v JOIN private_media m ON m.id=v.backup_id AND m.user_id=v.owner_id WHERE v.id=?", (identifier,)).fetchone()
            if not row:
                raise ValueError("source missing")
            source = Path(root) / "private" / row["path"]
            probe = subprocess.run(["ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "json", str(source)], check=True, capture_output=True, timeout=30)
            seconds = float(json.loads(probe.stdout)["format"]["duration"])
            if not math.isfinite(seconds) or not 0 < seconds <= 600:
                raise ValueError("duration")
            subprocess.run(["ffmpeg", "-nostdin", "-v", "error", "-i", str(source), "-map", "0:v:0", "-map", "0:a:0?", "-vf", "scale=1280:720:force_original_aspect_ratio=decrease:force_divisible_by=2", "-c:v", "libx264", "-preset", "fast", "-crf", "23", "-c:a", "aac", "-map_metadata", "-1", "-map_metadata:s", "-1", "-map_chapters", "-1", "-movflags", "+faststart", "-y", str(temporary)], check=True, capture_output=True, timeout=900)
            size = temporary.stat().st_size
            if not 0 < size <= 300_000_000:
                raise ValueError("size")
            digest = hashlib.sha256()
            with temporary.open("rb") as handle:
                for chunk in iter(lambda: handle.read(1024 * 1024), b""):
                    digest.update(chunk)
            with db() as c:
                c.execute("BEGIN IMMEDIATE")
                if not c.execute("SELECT 1 FROM course_video v JOIN users u ON u.id=v.owner_id WHERE v.id=? AND v.status='processing' AND v.generation=? AND u.deleted=0", (identifier, generation)).fetchone():
                    return
                temporary.replace(target)
                c.execute("UPDATE course_video SET status='ready',bytes=?,checksum=?,seconds=?,error=NULL WHERE id=? AND generation=?", (size, digest.hexdigest(), seconds, identifier, generation))
        except (OSError, ValueError, KeyError, subprocess.SubprocessError):
            with db() as c:
                c.execute("UPDATE course_video SET status='failed',error=? WHERE id=? AND generation=? AND status='processing'", ("课程视频处理失败；请确认格式、十分钟时长限制与服务端转码组件。", identifier, generation))
        finally:
            temporary.unlink(missing_ok=True)
            video_slots.release()

    def save_course(identifier, value, current, background):
        video_to_encode = None
        with db() as c:
            c.execute("BEGIN IMMEDIATE")
            previous = c.execute("SELECT * FROM courses WHERE id=? AND author_id=? AND status!='deleted'", (identifier, current["id"])).fetchone() if identifier else None
            if identifier and not previous:
                raise HTTPException(404)
            if previous and previous["version"] != value.version:
                raise HTTPException(409, "课程已更新，请先刷新版本")
            pid = identifier or str(uuid.uuid4())
            version = previous["version"] + 1 if previous else 1
            video_id = previous["video_id"] if previous and not value.removeVideo else None
            if value.videoBackupID is not None:
                enqueue_video(c, current["id"])
                backup = c.execute("SELECT * FROM private_media WHERE id=? AND user_id=?", (str(value.videoBackupID), current["id"])).fetchone()
                if not backup:
                    raise HTTPException(404, "请选择本人已上传的课程视频")
                value.captionsVTT = validate_captions(value.captionsVTT)
                video_id = str(uuid.uuid4())
                c.execute("INSERT INTO course_video(id,owner_id,backup_id,status,lease_until) VALUES(?,?,?,'queued',?)", (video_id, current["id"], str(value.videoBackupID), time.time() + 3600))
                video_to_encode = video_id
            data = value.model_dump(mode="json", exclude={"version", "videoBackupID", "removeVideo"})
            data["recipe"] = recipe_snapshot(value.recipe, f"课程 {pid} V{version}")
            if video_id:
                data["captionsVTT"] = validate_captions(data.get("captionsVTT"))
            if previous:
                c.execute("INSERT OR IGNORE INTO course_versions VALUES(?,?,?)", (pid, previous["version"], json.dumps(course_view(c, previous), ensure_ascii=False)))
                c.execute("UPDATE courses SET title=?,body=?,payload=?,version=?,status='pending',featured=0,video_id=? WHERE id=?", (value.title.strip(), value.summary, json.dumps(data, ensure_ascii=False), version, video_id, pid))
            else:
                c.execute("INSERT INTO courses(id,author_id,title,body,payload,version,created,video_id) VALUES(?,?,?,?,?,?,?,?)", (pid, current["id"], value.title.strip(), value.summary, json.dumps(data, ensure_ascii=False), version, time.time(), video_id))
            result = course_view(c, c.execute("SELECT * FROM courses WHERE id=?", (pid,)).fetchone())
        if video_to_encode:
            background.add_task(encode_video, video_to_encode)
        return result

    @app.post("/learning/courses")
    def create_course(value: CoursePayload, background: BackgroundTasks, current=Depends(member)):
        return save_course(None, value, current, background)

    @app.put("/learning/courses/{identifier}")
    def update_course(identifier: uuid.UUID, value: CoursePayload, background: BackgroundTasks, current=Depends(member)):
        return save_course(str(identifier), value, current, background)

    @app.delete("/learning/courses/{identifier}")
    def delete_course(identifier: uuid.UUID, current=Depends(member)):
        with db() as c:
            result = c.execute("UPDATE courses SET status='deleted',featured=0 WHERE id=? AND author_id=?", (str(identifier), current["id"]))
            if not result.rowcount:
                raise HTTPException(404)
        return {"ok": True}

    @app.post("/learning/courses/{identifier}/retry-video")
    def retry_video(identifier: uuid.UUID, background: BackgroundTasks, current=Depends(member)):
        with db() as c:
            c.execute("BEGIN IMMEDIATE")
            recover_video_jobs(c)
            row = c.execute("SELECT video_id FROM courses WHERE id=? AND author_id=? AND status!='deleted'", (str(identifier), current["id"])).fetchone()
            video = c.execute("SELECT * FROM course_video WHERE id=? AND owner_id=?", (row[0], current["id"])).fetchone() if row and row[0] else None
            if not video or video["status"] != "failed":
                raise HTTPException(409, "当前没有可重试的失败视频")
            enqueue_video(c, current["id"], video["id"])
        background.add_task(encode_video, video["id"])
        return {"ok": True}

    @app.get("/learning/videos/{identifier}")
    def public_course_video(identifier: uuid.UUID, current=Depends(user)):
        vid = str(identifier)
        with db() as c:
            rows = c.execute("SELECT * FROM courses WHERE status='approved' AND (video_id=? OR EXISTS(SELECT 1 FROM course_versions v WHERE v.course_id=courses.id AND json_extract(v.payload,'$.video.id')=?))", (vid, vid)).fetchall()
            allowed = any(not blocked(c, current["id"] if current else "", row["author_id"]) for row in rows)
            video = c.execute("SELECT * FROM course_video WHERE id=? AND status='ready'", (vid,)).fetchone()
        target = media_folder / (vid + ".mp4")
        if not allowed or not video or not target.is_file():
            raise HTTPException(404, "课程视频尚不可用或已下架")
        return FileResponse(target, media_type="video/mp4")

    @app.get("/challenges")
    def challenges(q: str = "", scope: str = "all", offset: int = 0, current=Depends(user)):
        with db() as c:
            return [challenge_view(c, row, current) for row in listing(c, "challenges", current, q, scope, offset)]

    @app.get("/challenges/{identifier}")
    def challenge(identifier: uuid.UUID, current=Depends(user)):
        with db() as c:
            return challenge_view(c, visible(c, "challenges", str(identifier), current), current)

    def save_challenge(identifier, value, current):
        with db() as c:
            c.execute("BEGIN IMMEDIATE")
            previous = c.execute("SELECT * FROM challenges WHERE id=? AND status!='deleted'", (identifier,)).fetchone() if identifier else None
            editor = previous and (previous["author_id"] == current["id"] or c.execute("SELECT 1 FROM collaborations WHERE challenge_id=? AND target_id=? AND status='accepted'", (identifier, current["id"])).fetchone())
            if identifier and not editor:
                raise HTTPException(404)
            if previous and previous["version"] != value.version:
                raise HTTPException(409, "专题已更新，请刷新后编辑")
            if value.courseID:
                linked = visible(c, "courses", str(value.courseID), current)
                value.courseVersion = value.courseVersion or linked["version"]
                if value.courseVersion != linked["version"] and not c.execute("SELECT 1 FROM course_versions WHERE course_id=? AND version=?", (str(value.courseID), value.courseVersion)).fetchone():
                    raise HTTPException(404, "关联的课程版本不存在")
            else:
                value.courseVersion = None
            pid = identifier or str(uuid.uuid4())
            version = previous["version"] + 1 if previous else 1
            data = value.model_dump(mode="json", exclude={"version"})
            data["recipe"] = recipe_snapshot(value.recipe, f"专题 {pid} V{version}")
            if previous:
                c.execute("INSERT OR IGNORE INTO challenge_versions VALUES(?,?,?)", (pid, previous["version"], json.dumps(challenge_view(c, previous, current), ensure_ascii=False)))
                c.execute("UPDATE challenges SET title=?,body=?,payload=?,version=?,status='pending',featured=0 WHERE id=?", (value.title.strip(), value.body, json.dumps(data, ensure_ascii=False), version, pid))
            else:
                c.execute("INSERT INTO challenges(id,author_id,title,body,payload,version,created) VALUES(?,?,?,?,?,?,?)", (pid, current["id"], value.title.strip(), value.body, json.dumps(data, ensure_ascii=False), version, time.time()))
            return challenge_view(c, c.execute("SELECT * FROM challenges WHERE id=?", (pid,)).fetchone(), current)

    @app.post("/challenges")
    def create_challenge(value: ChallengePayload, current=Depends(member)):
        return save_challenge(None, value, current)

    @app.put("/challenges/{identifier}")
    def update_challenge(identifier: uuid.UUID, value: ChallengePayload, current=Depends(member)):
        return save_challenge(str(identifier), value, current)

    @app.delete("/challenges/{identifier}")
    def delete_challenge(identifier: uuid.UUID, current=Depends(member)):
        with db() as c:
            result = c.execute("UPDATE challenges SET status='deleted',featured=0 WHERE id=? AND author_id=?", (str(identifier), current["id"]))
            if not result.rowcount:
                raise HTTPException(404)
        return {"ok": True}

    class Entry(BaseModel):
        postID: uuid.UUID
        postVersion: int = Field(ge=1)

    @app.post("/challenges/{identifier}/entries")
    def submit_entry(identifier: uuid.UUID, value: Entry, current=Depends(member)):
        with db() as c:
            event = visible(c, "challenges", str(identifier), current)
            data = json.loads(event["payload"])
            if event["status"] != "approved":
                raise HTTPException(409, "专题审核通过后才能征集作品")
            if not data["startsAt"] <= time.time() <= data["endsAt"]:
                raise HTTPException(409, "当前不在作品征集时间内")
            post = visible_post(c, str(value.postID), current)
            if post["author_id"] != current["id"]:
                raise HTTPException(403, "只能提交自己的作品")
            if post["version"] != value.postVersion:
                raise HTTPException(409, "请刷新作品后选择当前版本")
            c.execute("INSERT INTO challenge_entries VALUES(?,?,?,?,?,'active') ON CONFLICT(challenge_id,post_id,post_version) DO UPDATE SET status='active'", (str(identifier), str(value.postID), value.postVersion, current["id"], time.time()))
        return {"ok": True}

    @app.get("/challenges/{identifier}/entries")
    def entries(identifier: uuid.UUID, offset: int = 0, current=Depends(user)):
        with db() as c:
            visible(c, "challenges", str(identifier), current)
            uid = current["id"] if current else ""
            rows = c.execute("SELECT e.* FROM challenge_entries e JOIN posts p ON p.id=e.post_id WHERE e.challenge_id=? AND e.status='active' AND (p.status='approved' OR (p.status='pending' AND p.author_id=?)) AND NOT EXISTS(SELECT 1 FROM blocks b WHERE (b.user_id=? AND b.target_id=p.author_id) OR (b.target_id=? AND b.user_id=p.author_id)) ORDER BY e.created DESC LIMIT 30 OFFSET ?", (str(identifier), uid, uid, uid, max(0, min(offset, 100000)))).fetchall()
            result = []
            for row in rows:
                post = visible_post(c, row["post_id"], current)
                if row["post_version"] == post["version"]:
                    snapshot = post_view(c, post, current)
                else:
                    old = c.execute("SELECT payload FROM versions WHERE post_id=? AND version=?", (row["post_id"], row["post_version"])).fetchone()
                    if not old:
                        continue
                    snapshot = json.loads(old["payload"])
                result.append({"id": f"{row['post_id']}:{row['post_version']}", "post": snapshot, "submittedAt": row["created"], "canWithdraw": uid == row["user_id"]})
            return result

    @app.delete("/challenges/{identifier}/entries/{post_id}/{version}")
    def withdraw(identifier: uuid.UUID, post_id: uuid.UUID, version: int, current=Depends(member)):
        with db() as c:
            c.execute("UPDATE challenge_entries SET status='withdrawn' WHERE challenge_id=? AND post_id=? AND post_version=? AND user_id=?", (str(identifier), str(post_id), version, current["id"]))
        return {"ok": True}

    class Invitation(BaseModel):
        targetID: uuid.UUID

    @app.get("/creators")
    def creators(q: str, current=Depends(member)):
        if len(q.strip()) < 2:
            return []
        with db() as c:
            rows = c.execute("SELECT id,name FROM users WHERE deleted=0 AND id!=? AND name LIKE ? LIMIT 30", (current["id"], "%" + q[:80] + "%")).fetchall()
            return [identity(row) for row in rows if not blocked(c, current["id"], row["id"])]

    @app.post("/challenges/{identifier}/collaborators")
    def invite(identifier: uuid.UUID, value: Invitation, current=Depends(member)):
        with db() as c:
            event = c.execute("SELECT * FROM challenges WHERE id=? AND author_id=? AND status!='deleted'", (str(identifier), current["id"])).fetchone()
            target = c.execute("SELECT * FROM users WHERE id=? AND deleted=0", (str(value.targetID),)).fetchone()
            if not event or not target or target["id"] == current["id"] or blocked(c, current["id"], target["id"]):
                raise HTTPException(404, "无法邀请该创作者")
            c.execute("INSERT INTO collaborations VALUES(?,?,?,?,'pending',?) ON CONFLICT(challenge_id,target_id) DO UPDATE SET status='pending',created=excluded.created", (str(uuid.uuid4()), str(identifier), current["id"], target["id"], time.time()))
        return {"ok": True}

    @app.get("/me/collaborations")
    def invitations(current=Depends(member)):
        with db() as c:
            rows = c.execute("SELECT x.*,t.title FROM collaborations x JOIN challenges t ON t.id=x.challenge_id WHERE (x.target_id=? OR x.owner_id=?) AND t.status!='deleted' ORDER BY x.created DESC LIMIT 200", (current["id"], current["id"])).fetchall()
            return [{"id": r["id"], "challengeID": r["challenge_id"], "title": r["title"], "status": r["status"], "ownerID": r["owner_id"], "targetID": r["target_id"], "canRespond": r["target_id"] == current["id"]} for r in rows]

    class InvitationResponse(BaseModel):
        accepted: bool

    @app.put("/me/collaborations/{identifier}")
    def respond(identifier: uuid.UUID, value: InvitationResponse, current=Depends(member)):
        with db() as c:
            row = c.execute("SELECT * FROM collaborations WHERE id=? AND target_id=?", (str(identifier), current["id"])).fetchone()
            if not row or blocked(c, row["owner_id"], current["id"]):
                raise HTTPException(404)
            c.execute("UPDATE collaborations SET status=? WHERE id=?", ("accepted" if value.accepted else "declined", str(identifier)))
        return {"ok": True}

    return {"course_view": course_view, "challenge_view": challenge_view}
