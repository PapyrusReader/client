"""Atomic PowerSync uploads for the user's owned library."""

from pathlib import Path
from uuid import UUID

from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from papyrus.core.exceptions import ForbiddenError
from papyrus.models import User
from papyrus.schemas.sync import PowerSyncCrudMutation
from papyrus.services import media as media_service
from papyrus.services.book_history import finalize_book_history
from papyrus.services.library_sync import apply_library_mutation
from papyrus.services.reading_timer_sync import apply_timer_transaction


async def lock_owner_mutations(session: AsyncSession, user_id: UUID) -> None:
    """Hold the owner's mutation lock until the surrounding transaction ends."""
    user = await session.scalar(
        select(User).where(User.user_id == user_id).with_for_update().execution_options(populate_existing=True)
    )

    if user is None or user.disabled_at is not None:
        raise ForbiddenError("User account is unavailable")


async def apply_powersync_upload_batch(
    session: AsyncSession,
    user_id: UUID,
    batch: list[PowerSyncCrudMutation],
) -> int:
    """Serialize each owner's queue transactions and commit mixed batches atomically."""
    applied_count = 0
    thumbnails: list[Path] = []

    try:
        await lock_owner_mutations(session, user_id)

        if any(mutation.table == "reading_timers" for mutation in batch):
            if not await apply_timer_transaction(session, user_id, batch):
                await session.commit()
                return 0

            applied_count += 1

        count, media_paths_to_delete = await _apply_library_batch(session, user_id, batch, thumbnails)
        applied_count += count
        await session.commit()
    except Exception:
        await session.rollback()
        media_service.delete_physical_paths(thumbnails)
        raise

    media_service.delete_physical_paths(media_paths_to_delete)
    return applied_count


async def _apply_library_batch(
    session: AsyncSession,
    user_id: UUID,
    batch: list[PowerSyncCrudMutation],
    thumbnails: list[Path],
) -> tuple[int, list[Path]]:
    applied_count = 0
    deleted_books: dict[UUID, PowerSyncCrudMutation] = {}
    reset = False
    for mutation in batch:
        if mutation.table == "reading_timers":
            continue

        applied = await apply_library_mutation(session, user_id, mutation)
        applied_count += applied
        if not applied:
            continue

        if mutation.table == "books" and mutation.op.upper() == "DELETE":
            deleted_books[UUID(mutation.id)] = mutation
        elif mutation.table == "statistics_resets":
            reset = True

    media_paths_to_delete = await finalize_book_history(session, user_id, deleted_books, thumbnails, reset=reset)

    return applied_count, media_paths_to_delete
