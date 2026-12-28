"""Access to library rows and deletion markers scoped to one owner."""

from dataclasses import dataclass
from typing import Any
from uuid import UUID

from sqlalchemy.ext.asyncio import AsyncSession

from papyrus.core.exceptions import ForbiddenError
from papyrus.models import (
    SyncAnnotation,
    SyncBook,
    SyncBookmark,
    SyncBookShelf,
    SyncBookTag,
    SyncGoalPeriod,
    SyncNote,
    SyncReadingActivity,
    SyncReadingGoal,
    SyncShelf,
    SyncStatisticsReset,
    SyncTag,
    SyncTombstone,
)

MODELS: dict[str, Any] = {
    "reading_goals": SyncReadingGoal,
    "reading_activities": SyncReadingActivity,
    "goal_periods": SyncGoalPeriod,
    "statistics_resets": SyncStatisticsReset,
    "books": SyncBook,
    "shelves": SyncShelf,
    "tags": SyncTag,
    "notes": SyncNote,
    "annotations": SyncAnnotation,
    "bookmarks": SyncBookmark,
    "book_shelves": SyncBookShelf,
    "book_tags": SyncBookTag,
}

PRIMARY_KEYS = {
    "reading_goals": "id",
    "reading_activities": "id",
    "goal_periods": "id",
    "statistics_resets": "id",
    "books": "book_id",
    "shelves": "shelf_id",
    "tags": "tag_id",
    "notes": "note_id",
    "annotations": "annotation_id",
    "bookmarks": "bookmark_id",
    "book_shelves": "id",
    "book_tags": "id",
}


@dataclass(frozen=True)
class MutationTarget:
    """The owner and row identity of a queued write, including its current state if present."""

    user_id: UUID
    table: str
    row_id: UUID | str
    row: Any


async def owned_row(session: AsyncSession, user_id: UUID, table: str, row_id: UUID | str) -> Any:
    row = await session.get(MODELS[table], row_id)

    if row is not None and row.owner_user_id != user_id:
        raise ForbiddenError(f"Cannot access another user's {table} row")

    if isinstance(row, SyncBook) and row.deleted_at is not None:
        return None

    return row


async def tombstoned(session: AsyncSession, user_id: UUID, table: str, row_id: UUID) -> bool:
    marker = await session.get(SyncTombstone, (table, row_id))

    if marker is not None and marker.owner_user_id != user_id:
        raise ForbiddenError("Cannot access another user's deleted entity")

    return marker is not None
