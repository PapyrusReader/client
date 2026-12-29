"""PowerSync upload routes."""

from pathlib import Path
from tempfile import NamedTemporaryFile
from typing import Annotated
from uuid import UUID, uuid4

from fastapi import APIRouter, Depends, Request, UploadFile
from fastapi.responses import FileResponse
from sqlalchemy.ext.asyncio import AsyncSession
from starlette.types import Receive, Scope, Send

from papyrus.api.deps import CurrentUserId
from papyrus.config import get_settings
from papyrus.core.database import get_db
from papyrus.core.exceptions import ForbiddenError
from papyrus.core.rate_limit import get_authenticated_user_key, limiter
from papyrus.schemas.sync import (
    DataSyncSettingsResponse,
    FileStorageSettings,
    PowerSyncUploadRequest,
    PowerSyncUploadResponse,
)
from papyrus.services import library_backup
from papyrus.services import sync as sync_service

router = APIRouter()
DBSession = Annotated[AsyncSession, Depends(get_db)]


@router.get(
    "/settings",
    response_model=DataSyncSettingsResponse,
    summary="Get public data sync settings",
)
async def get_data_sync_settings() -> DataSyncSettingsResponse:
    """Return public sync capabilities for client custom-server setup."""
    settings = get_settings()

    return DataSyncSettingsResponse(
        data_sync_url=settings.powersync_service_url,
        file_storage=FileStorageSettings(
            supported=True,
            quota_bytes=settings.file_storage_quota_bytes,
        ),
    )


@router.post(
    "/powersync-upload",
    response_model=PowerSyncUploadResponse,
    summary="Upload PowerSync client-side mutations",
)
@limiter.limit(lambda: f"{get_settings().rate_limit_batch}/minute", key_func=get_authenticated_user_key)
async def upload_powersync_changes(
    request: Request,
    user_id: CurrentUserId,
    payload: PowerSyncUploadRequest,
    db: DBSession,
) -> PowerSyncUploadResponse:
    """Apply one PowerSync CRUD transaction atomically."""
    applied_count = await sync_service.apply_powersync_upload_batch(db, user_id, payload.batch)
    return PowerSyncUploadResponse(applied_count=applied_count)


async def _backup_owner(owner: UUID, user_id: CurrentUserId) -> UUID:
    if owner != user_id:
        raise ForbiddenError("The active account changed.")
    return user_id


BackupOwner = Annotated[UUID, Depends(_backup_owner)]


class _BackupDownload(FileResponse):
    async def __call__(self, scope: Scope, receive: Receive, send: Send) -> None:
        try:
            await super().__call__(scope, receive, send)
        finally:
            Path(self.path).unlink(missing_ok=True)


@router.get("/backup/{owner}", response_class=FileResponse, summary="Export a portable library backup")
@limiter.limit(lambda: f"{get_settings().rate_limit_upload}/minute", key_func=get_authenticated_user_key)
async def export_backup(request: Request, user_id: BackupOwner, db: DBSession) -> FileResponse:
    with NamedTemporaryFile(delete=False, suffix=".zip") as output:
        path = Path(output.name)
    try:
        await library_backup.export_backup(db, user_id, path)
        return _BackupDownload(
            path,
            filename="papyrus.zip",
            media_type="application/zip",
            headers={"Cache-Control": "no-store"},
        )
    except BaseException:
        path.unlink(missing_ok=True)
        raise


async def _restore_target(user_id: BackupOwner, attempt: UUID | None = None) -> tuple[UUID, UUID]:
    return user_id, attempt or uuid4()


@router.post("/backup/{owner}", summary="Replace the signed-in library with a verified backup", status_code=204)
@limiter.limit(lambda: f"{get_settings().rate_limit_upload}/minute", key_func=get_authenticated_user_key)
async def restore_backup(
    request: Request, target: Annotated[tuple[UUID, UUID], Depends(_restore_target)], db: DBSession, file: UploadFile
) -> None:
    user_id, attempt = target
    await library_backup.restore_backup(db, user_id, file.file, attempt)


@router.post("/backup/{owner}/resolve/{attempt}", summary="Confirm a restore or cancel its pending upload")
@limiter.limit(lambda: f"{get_settings().rate_limit_upload}/minute", key_func=get_authenticated_user_key)
async def resolve_restore(request: Request, user_id: BackupOwner, db: DBSession, attempt: UUID) -> dict[str, bool]:
    return {"committed": await library_backup.resolve_restore(db, user_id, attempt)}
