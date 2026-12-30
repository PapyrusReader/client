import asyncio
import shutil

from sqlalchemy import case, func, select
from sqlalchemy.ext.asyncio import AsyncSession

from papyrus.models import MediaAsset, SyncBook
from papyrus.schemas.admin import BookFormat, BookSizeRange, MediaVolume, ServerStorage
from papyrus.services.media import media_root

SIZE_LIMITS = tuple(mib * 1024**2 for mib in (1, 5, 10, 50, 100))


def _media_volume() -> MediaVolume | None:
    """Use the upload volume's available blocks, excluding reserved space."""
    try:
        usage = shutil.disk_usage(media_root())
    except OSError:
        return None

    return MediaVolume(total_bytes=usage.total, used_bytes=usage.used, available_bytes=usage.free)


async def server_storage(session: AsyncSession) -> ServerStorage:
    volume = await asyncio.to_thread(_media_volume)
    size_group = case(
        *((MediaAsset.size_bytes < limit, index) for index, limit in enumerate(SIZE_LIMITS)),
        else_=len(SIZE_LIMITS),
    )

    rows = await session.execute(
        select(MediaAsset.extension, size_group, func.count(), func.sum(MediaAsset.size_bytes))
        .join(SyncBook, SyncBook.book_id == MediaAsset.book_id)
        .where(MediaAsset.kind == "book_file", SyncBook.deleted_at.is_(None))
        .group_by(MediaAsset.extension, size_group)
    )

    formats: dict[str, BookFormat] = {}
    ranges = [
        BookSizeRange(min_bytes=lower, max_bytes=upper, count=0, size_bytes=0)
        for lower, upper in zip((0, *SIZE_LIMITS), (*SIZE_LIMITS, None), strict=True)
    ]

    for extension, index, count, size in rows:
        book_format = formats.setdefault(extension, BookFormat(extension=extension, count=0, size_bytes=0))

        for group in (book_format, ranges[index]):
            group.count += count
            group.size_bytes += size

    return ServerStorage(
        volume=volume,
        by_format=sorted(formats.values(), key=lambda group: (-group.count, group.extension)),
        by_size=ranges,
    )
