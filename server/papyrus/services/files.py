"""Validate and describe book uploads to the file endpoint."""

import hashlib
from datetime import UTC, datetime
from pathlib import Path
from uuid import UUID, uuid4

from fastapi import UploadFile

from papyrus.core.exceptions import AppError, ValidationError
from papyrus.schemas.file import FileInfo
from papyrus.services.media import BOOK_EXTENSIONS, UPLOAD_CHUNK_SIZE


async def inspect_book_file(
    available: int,
    file: UploadFile,
    storage_backend_id: UUID | None,
) -> FileInfo:
    """Inspect an upload without retaining a second copy of the spooled file."""
    filename = Path(file.filename or "").name
    extension = Path(filename).suffix.lower().lstrip(".")

    if extension not in BOOK_EXTENSIONS:
        raise ValidationError("Unsupported book file type")

    size, digest = await hash_upload(file, available)

    return FileInfo(
        file_path=f"books/{uuid4()}/{filename}",
        file_format=extension,
        file_size=size,
        file_hash=digest,
        storage_backend_id=storage_backend_id,
        uploaded_at=datetime.now(UTC),
    )


async def hash_upload(file: UploadFile, available: int) -> tuple[int, str]:
    digest = hashlib.sha256()
    size = 0

    while chunk := await file.read(UPLOAD_CHUNK_SIZE):
        size += len(chunk)

        if size > available:
            raise AppError("Upload exceeds available storage", code="UPLOAD_TOO_LARGE", status_code=413)

        digest.update(chunk)

    if not size:
        raise ValidationError("Uploaded file is empty")

    return size, digest.hexdigest()
