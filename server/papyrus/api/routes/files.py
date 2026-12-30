"""File upload and download routes."""

from datetime import UTC, datetime
from typing import Annotated
from uuid import UUID

from fastapi import APIRouter, Depends, File, Request, Response, UploadFile, status
from sqlalchemy.ext.asyncio import AsyncSession

from papyrus.api.deps import CurrentUserId
from papyrus.api.file_upload import FileUploadRoute
from papyrus.config import get_settings
from papyrus.core.database import get_db
from papyrus.core.rate_limit import get_authenticated_user_key, limiter
from papyrus.schemas.file import FileInfo
from papyrus.services import files, media

router = APIRouter()
uploads = APIRouter(route_class=FileUploadRoute)


async def available_storage(user_id: CurrentUserId, db: Annotated[AsyncSession, Depends(get_db)]) -> int:
    _, _, available = await media.usage(db, user_id)
    return available


@uploads.post(
    "/upload",
    response_model=FileInfo,
    status_code=status.HTTP_201_CREATED,
    summary="Upload a book file",
    responses={413: {"description": "Upload exceeds the storage limit"}},
)
@limiter.limit(lambda: f"{get_settings().rate_limit_upload}/minute", key_func=get_authenticated_user_key)
async def upload_file(
    request: Request,
    available: Annotated[int, Depends(available_storage)],
    file: Annotated[UploadFile, File()],
    storage_backend_id: UUID | None = None,
) -> FileInfo:
    """Upload a book file to storage."""
    return await files.inspect_book_file(available, file, storage_backend_id)


router.include_router(uploads)


@router.get(
    "/download/{file_path:path}",
    summary="Download a book file",
)
async def download_file(
    user_id: CurrentUserId,
    file_path: str,
) -> Response:
    """Download a book file from storage."""
    # In a real implementation, this would:
    # 1. Verify user has access to the file
    # 2. Retrieve the file from storage
    # 3. Stream the file to the client

    return Response(
        status_code=status.HTTP_302_FOUND,
        headers={"Location": f"https://storage.papyrus.app/{file_path}"},
    )


@router.delete(
    "/{file_path:path}",
    status_code=status.HTTP_204_NO_CONTENT,
    summary="Delete a file",
)
async def delete_file(
    user_id: CurrentUserId,
    file_path: str,
) -> Response:
    """Delete a file from storage."""
    return Response(status_code=status.HTTP_204_NO_CONTENT)


@router.get(
    "/info/{file_path:path}",
    response_model=FileInfo,
    summary="Get file information",
)
async def get_file_info(
    user_id: CurrentUserId,
    file_path: str,
) -> FileInfo:
    """Get information about a stored file."""
    return FileInfo(
        file_path=file_path,
        file_format="epub",
        file_size=1024 * 1024 * 5,  # 5 MB
        file_hash="sha256_placeholder_hash",
        uploaded_at=datetime.now(UTC),
    )
