"""Retain only the book metadata needed to display reading history."""

import asyncio
import base64
import hashlib
from dataclasses import dataclass, field
from datetime import UTC, datetime
from io import BytesIO
from pathlib import Path
from uuid import UUID, uuid4

from PIL import Image, ImageOps
from sqlalchemy import DateTime, cast, delete, select, update
from sqlalchemy.ext.asyncio import AsyncSession

from papyrus.models import (
    AcquisitionJob,
    MediaAsset,
    SyncBook,
    SyncBookShelf,
    SyncBookTag,
    SyncReadingActivity,
    SyncStatisticsReset,
)
from papyrus.schemas.sync import PowerSyncCrudMutation
from papyrus.schemas.tracking import StatisticsReset
from papyrus.services import media


def _pending_read_time(value: object, deleted_at: datetime) -> datetime | None:
    # A disconnected client may have staged the activity for a later upload.
    if not isinstance(value, str):
        return None

    try:
        ended = datetime.fromisoformat(value)
    except ValueError:
        return None

    return min(ended, deleted_at) if ended.tzinfo is not None else None


async def retire_book(session: AsyncSession, book: SyncBook, last_read: object) -> None:
    for membership in (SyncBookShelf, SyncBookTag):
        await session.execute(delete(membership).where(membership.book_id == book.book_id))

    await session.execute(update(AcquisitionJob).where(AcquisitionJob.book_id == book.book_id).values(book_id=None))

    book.deleted_at = book.updated_at = datetime.now(UTC)
    book.last_read_at = _pending_read_time(last_read, book.deleted_at)
    genre = (book.custom_metadata or {}).get("genre")
    book.custom_metadata = {"genre": genre} if isinstance(genre, str) else None
    book.file_media_id = None
    book.file_hash = None
    book.file_size = None
    book.physical_location = None
    book.lent_to = None
    book.lent_at = None
    book.current_cfi = None
    book.current_position = None
    book.current_page = None
    book.reading_status = None
    book.started_at = None
    book.subtitle = None
    book.isbn = None
    book.isbn13 = None
    book.publisher = None
    book.publication_date = None
    book.series_id = None
    book.series_name = None
    book.series_number = None
    book.page_count = None
    book.language = None
    book.description = None
    book.rating = None
    book.is_favorite = False


def _inline_thumbnail(value: object) -> BytesIO | None:
    prefix = "data:image/jpeg;base64,"
    if not isinstance(value, str) or len(value) > 32768:
        return None

    if not value.startswith(prefix):
        return None

    try:
        return BytesIO(base64.b64decode(value[len(prefix) :], validate=True))
    except ValueError:
        return None


def _thumbnail(source: Path | BytesIO | None) -> bytes | None:
    try:
        if source is None:
            return None

        with Image.open(source, formats=("JPEG", "PNG", "GIF", "WEBP")) as image:
            if image.width * image.height > 25_000_000:
                return None

            preview = ImageOps.exif_transpose(image)
            preview.thumbnail((108, 162))
            output = BytesIO()
            preview.convert("RGB").save(output, "JPEG", quality=82)
            return output.getvalue()
    except (OSError, ValueError, SyntaxError, Image.DecompressionBombError):
        # A corrupt or missing cover must not block removal of the book.
        return None


async def _save_thumbnail(session: AsyncSession, book: SyncBook, data: bytes, created: list[Path]) -> None:
    _, _, available = await media.usage(session, book.owner_user_id)
    if len(data) > available:
        return

    asset_id = uuid4()
    relative = f"{book.owner_user_id}/{book.book_id}/{asset_id}.jpg"
    path = media.media_root() / relative
    created.append(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    await asyncio.to_thread(path.write_bytes, data)
    session.add(
        MediaAsset(
            asset_id=asset_id,
            owner_user_id=book.owner_user_id,
            book_id=book.book_id,
            kind="cover_image",
            original_filename="thumbnail.jpg",
            content_type="image/jpeg",
            extension="jpg",
            size_bytes=len(data),
            sha256=hashlib.sha256(data).hexdigest(),
            storage_path=relative,
        )
    )
    book.cover_media_id = asset_id
    book.cover_image_url = None


async def _stored_cover_path(session: AsyncSession, book: SyncBook) -> Path | None:
    if book.cover_media_id is None:
        return None

    asset = await session.scalar(
        select(MediaAsset).where(
            MediaAsset.asset_id == book.cover_media_id,
            MediaAsset.owner_user_id == book.owner_user_id,
            MediaAsset.book_id == book.book_id,
            MediaAsset.kind == "cover_image",
        )
    )
    return media.asset_path(asset) if asset else None


async def _cover(session: AsyncSession, book: SyncBook, mutation: PowerSyncCrudMutation) -> bytes | None:
    # A pending replacement may only exist on the device that removed the book.
    inline = _inline_thumbnail((mutation.op_data or {}).get("cover_image_url"))
    if inline is not None:
        preview = await asyncio.to_thread(_thumbnail, inline)
        if preview:
            return preview

    path = await _stored_cover_path(session, book)
    return await asyncio.to_thread(_thumbnail, path)


def _has_history(book: SyncBook, referenced: set[str], since: datetime | None) -> bool:
    if str(book.book_id) in referenced:
        return True

    # A pending offline session or a completion recorded before activity tracking.
    dates = (book.last_read_at, book.completed_at)
    return any(at is not None and (since is None or at > since) for at in dates)


@dataclass
class BookHistoryChanges:
    """Applied mutations that affect which books need to be retained."""

    deleted: dict[UUID, PowerSyncCrudMutation] = field(default_factory=dict)
    reset: bool = False

    def record(self, mutation: PowerSyncCrudMutation) -> None:
        if mutation.table == "books" and mutation.op.upper() == "DELETE":
            self.deleted[UUID(mutation.id)] = mutation
        elif mutation.table == "statistics_resets":
            self.reset = True


async def _remove_obsolete_books(session: AsyncSession, user_id: UUID, books: list[SyncBook]) -> list[Path]:
    if not books:
        return []

    ids = [book.book_id for book in books]
    assets = select(MediaAsset).where(MediaAsset.owner_user_id == user_id, MediaAsset.book_id.in_(ids))
    paths = [media.asset_path(asset) for asset in await session.scalars(assets)]

    for book in books:
        await session.delete(book)

    return paths


async def _reading_references(
    session: AsyncSession, user_id: UUID, changes: BookHistoryChanges
) -> tuple[set[str], datetime | None]:
    cutoff = await session.get(SyncStatisticsReset, user_id)
    activity = SyncReadingActivity.payload
    history = select(activity["book_id"].astext).where(
        SyncReadingActivity.owner_user_id == user_id,
        activity["kind"].astext.is_distinct_from("reversal"),
    )

    if not changes.reset:
        history = history.where(activity["book_id"].astext.in_([str(key) for key in changes.deleted]))

    since = StatisticsReset.model_validate(cutoff.payload).reset_at if cutoff else None
    if since is not None:
        history = history.where(cast(activity["end_time"].astext, DateTime(timezone=True)) > since)

    return set(await session.scalars(history.distinct())), since


async def _replace_with_thumbnail(
    session: AsyncSession, book: SyncBook, mutation: PowerSyncCrudMutation, created: list[Path]
) -> list[Path]:
    thumbnail = await _cover(session, book, mutation)
    paths = await media.delete_book_media(session, book.owner_user_id, book.book_id)
    book.cover_media_id = None

    if thumbnail:
        await session.flush()
        await _save_thumbnail(session, book, thumbnail, created)

    return paths


async def finalize_book_history(
    session: AsyncSession,
    user_id: UUID,
    changes: BookHistoryChanges,
    created: list[Path],
) -> list[Path]:
    """Evaluate the final ledger once, including sessions submitted in the same transaction."""
    if not changes.deleted and not changes.reset:
        return []

    candidates = select(SyncBook).where(SyncBook.owner_user_id == user_id, SyncBook.deleted_at.is_not(None))

    if not changes.reset:
        candidates = candidates.where(SyncBook.book_id.in_(list(changes.deleted)))

    referenced, since = await _reading_references(session, user_id, changes)
    paths: list[Path] = []
    obsolete: list[SyncBook] = []

    for book in await session.scalars(candidates):
        if not _has_history(book, referenced, since):
            obsolete.append(book)
            continue

        mutation = changes.deleted.get(book.book_id)
        if mutation is None:
            continue

        paths.extend(await _replace_with_thumbnail(session, book, mutation, created))

    paths.extend(await _remove_obsolete_books(session, user_id, obsolete))
    return paths
