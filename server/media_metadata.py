import json
import os
import time
import uuid
from typing import Literal
from urllib.parse import urlsplit

from fastapi import Depends, HTTPException
from pydantic import BaseModel, ConfigDict, Field, model_validator


def register_media_metadata(app, db, member, recipe_model, backup_view):
    with db() as connection:
        connection.execute("""CREATE TABLE IF NOT EXISTS private_media_versions(
            backup_id TEXT NOT NULL REFERENCES private_media(id) ON DELETE CASCADE,
            revision INTEGER NOT NULL,payload TEXT NOT NULL,created REAL NOT NULL,
            PRIMARY KEY(backup_id,revision))""")

    class EditSettings(BaseModel):
        model_config = ConfigDict(allow_inf_nan=False)
        lutID: str = Field(default="original", max_length=200)
        intensity: float = Field(default=1, ge=0, le=1)
        exposure: float = Field(default=0, ge=-3, le=3)
        film: Literal["无", "暖调负片", "清透正片", "银盐黑白"] = "无"
        paper: Literal["标准", "柔和哑光"] = "标准"
        grain: float = Field(default=0, ge=0, le=1)
        halation: float = Field(default=0, ge=0, le=1)
        border: bool = False
        watermark: str = Field(default="", max_length=100)
        outputFormat: Literal["JPEG", "HEIF", "TIFF"] = "JPEG"
        maximumDimension: int = Field(default=0, ge=0, le=30000)
        grainSeed: int = Field(default=782347, ge=0, le=18446744073709551615)
        lutName: str | None = Field(default=None, max_length=200)
        lutInput: str | None = Field(default=None, max_length=1000)
        pipelineVersion: int | None = Field(default=1, ge=1, le=10000)
        lutSignature: str | None = Field(default=None, pattern="^[0-9a-f]{64}$")

    class LUTResource(BaseModel):
        backupID: uuid.UUID
        resourceID: str = Field(min_length=1, max_length=200)
        signature: str = Field(pattern="^[0-9a-f]{64}$")
        name: str = Field(min_length=1, max_length=200)
        source: str = Field(default="用户私有备份", max_length=1000)
        input: str = Field(default="未记录", max_length=1000)

    class MediaMetadata(BaseModel):
        model_config = ConfigDict(allow_inf_nan=False)
        schemaVersion: Literal[1] = 1
        favorite: bool = False
        collection: str = Field(default="", max_length=300)
        note: str = Field(default="", max_length=30000)
        recipeVersion: str | None = Field(default=None, max_length=200)
        recipeSnapshot: recipe_model | None = None
        courseID: str | None = Field(default=None, max_length=200)
        courseTitle: str | None = Field(default=None, max_length=300)
        courseSource: str | None = Field(default=None, max_length=2048)
        camera: str | None = Field(default=None, max_length=300)
        lens: str | None = Field(default=None, max_length=300)
        focalLength: float | None = Field(default=None, gt=0, le=100000)
        capturedAt: str | None = Field(default=None, max_length=100)
        importedAt: float = Field(ge=0, le=253402300799)
        metadataSources: dict[str, str] | None = Field(default=None, max_length=12)
        originalID: uuid.UUID | None = None
        originalRevision: int | None = Field(default=None, ge=0)
        edit: EditSettings | None = None
        lutResource: LUTResource | None = None

        @model_validator(mode="after")
        def validate_links(self):
            if self.recipeSnapshot:
                version = f"{self.recipeSnapshot.id}:{self.recipeSnapshot.version}"
                if self.recipeVersion and self.recipeVersion.casefold() != version.casefold():
                    raise ValueError("配方版本与快照不一致")
            if self.originalID is None and self.originalRevision is not None:
                raise ValueError("原片版本缺少原片标识")
            if self.originalID is not None and self.originalRevision is None:
                self.originalRevision = 0
            if self.metadataSources and any(len(key) > 40 or len(value) > 100 for key, value in self.metadataSources.items()):
                raise ValueError("索引来源标记过长")
            if self.courseSource:
                origin = urlsplit(self.courseSource)
                if origin.scheme != "https" or not origin.hostname or origin.username or origin.password or origin.query or origin.fragment:
                    raise ValueError("课程来源需为无账号信息的 HTTPS 服务地址")
            if self.lutResource:
                if not self.edit or self.edit.lutID != self.lutResource.resourceID:
                    raise ValueError("LUT 资源与编辑记录不一致")
                if self.edit.lutSignature and self.edit.lutSignature != self.lutResource.signature:
                    raise ValueError("LUT 资源版本不一致")
                self.edit.lutSignature = self.lutResource.signature
            return self

    class MetadataUpdate(BaseModel):
        revision: int = Field(ge=0)
        data: MediaMetadata

    def owned(connection, identifier, current):
        row = connection.execute("SELECT * FROM private_media WHERE id=? AND user_id=?", (identifier, current["id"])).fetchone()
        if row is None:
            raise HTTPException(404, "此账号的私有文件不存在")
        return row

    def envelope(row):
        return {"revision": row["revision"], "data": json.loads(row["payload"]), "createdAt": row["created"]} if row else {"revision": 0, "data": None, "createdAt": None}

    @app.get("/me/media/{identifier}/info")
    def file_info(identifier: uuid.UUID, current=Depends(member)):
        with db() as connection:
            return backup_view(owned(connection, str(identifier), current))

    @app.get("/me/media/{identifier}/metadata")
    def metadata(identifier: uuid.UUID, revision: int | None = None, current=Depends(member)):
        with db() as connection:
            owned(connection, str(identifier), current)
            if revision == 0:
                return envelope(None)
            row = connection.execute("SELECT * FROM private_media_versions WHERE backup_id=?" + (" AND revision=?" if revision is not None else "") + " ORDER BY revision DESC LIMIT 1", (str(identifier), revision) if revision is not None else (str(identifier),)).fetchone()
            if revision is not None and row is None:
                raise HTTPException(404, "整理记录版本不存在")
            return envelope(row)

    @app.get("/me/media/{identifier}/metadata/versions")
    def metadata_versions(identifier: uuid.UUID, offset: int = 0, current=Depends(member)):
        with db() as connection:
            owned(connection, str(identifier), current)
            rows = connection.execute("SELECT * FROM private_media_versions WHERE backup_id=? ORDER BY revision DESC LIMIT 30 OFFSET ?", (str(identifier), max(0, min(offset, 100000)))).fetchall()
            return [envelope(row) for row in rows]

    @app.put("/me/media/{identifier}/metadata")
    def update_metadata(identifier: uuid.UUID, value: MetadataUpdate, current=Depends(member)):
        identifier = str(identifier)
        with db() as connection:
            connection.execute("BEGIN IMMEDIATE")
            owned(connection, identifier, current)
            previous = connection.execute("SELECT * FROM private_media_versions WHERE backup_id=? ORDER BY revision DESC LIMIT 1", (identifier,)).fetchone()
            revision = previous["revision"] if previous else 0
            if value.revision != revision:
                raise HTTPException(409, "其他设备已更新整理记录；请先读取云端版本再提交")
            data = value.data.model_dump(mode="json")
            payload = json.dumps(data, ensure_ascii=False, allow_nan=False)
            if len(payload.encode()) > 500_000:
                raise HTTPException(413, "本次素材整理记录过大")
            if previous and json.loads(previous["payload"]) == data:
                return envelope(previous)
            if value.data.lutResource:
                owned(connection, str(value.data.lutResource.backupID), current)
            parent, parent_revision = data.get("originalID"), data.get("originalRevision")
            depth = 0
            while parent:
                owned(connection, parent, current)
                if not parent_revision:
                    break
                ancestor = connection.execute("SELECT payload FROM private_media_versions WHERE backup_id=? AND revision=?", (parent, parent_revision)).fetchone()
                if not ancestor:
                    raise HTTPException(404, "关联原片的整理版本不存在")
                depth += 1
                if depth > 32:
                    raise HTTPException(422, "原片关联层级超过当前恢复范围")
                linked = json.loads(ancestor["payload"])
                parent, parent_revision = linked.get("originalID"), linked.get("originalRevision")
            used = connection.execute("SELECT COALESCE(SUM(length(CAST(v.payload AS BLOB))),0) FROM private_media_versions v JOIN private_media b ON b.id=v.backup_id WHERE b.user_id=?", (current["id"],)).fetchone()[0]
            if used + len(payload.encode()) > int(os.environ.get("PUDDING_METADATA_QUOTA_BYTES", "50000000")):
                raise HTTPException(413, "素材整理历史超过服务空间限制，旧版本均已保留")
            created = time.time()
            connection.execute("INSERT INTO private_media_versions VALUES(?,?,?,?)", (identifier, revision + 1, payload, created))
            return {"revision": revision + 1, "data": data, "createdAt": created}
