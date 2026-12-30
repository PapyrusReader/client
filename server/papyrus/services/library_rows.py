"""Access to library rows and deletion markers scoped to one owner."""

from dataclasses import dataclass
from datetime import UTC, datetime
from typing import Any
from uuid import UUID

from sqlalchemy.ext.asyncio import AsyncSession

from papyrus.core.exceptions import ForbiddenError, ValidationError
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
from papyrus.services.library_validation import convert_value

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
    return await session.get(SyncTombstone, (user_id, table, row_id)) is not None


def requires_upload_value(column: Any) -> bool:
    return not any(
        (
            column.primary_key,
            column.name == "owner_user_id",
            column.nullable,
            column.default is not None,
            column.server_default is not None,
        )
    )


def new_library_row(target: MutationTarget, values: dict[str, Any]) -> Any:
    model = MODELS[target.table]

    if target.table == "books":
        values.setdefault("title", "Untitled Book")

    for column in model.__table__.columns:
        if column.name not in values and requires_upload_value(column):
            raise ValidationError(f"{column.name} is required")

    return model(**{PRIMARY_KEYS[target.table]: target.row_id, "owner_user_id": target.user_id}, **values)


async def persist_library_row(session: AsyncSession, target: MutationTarget, values: dict[str, Any]) -> None:
    row = target.row

    if row is None:
        row = new_library_row(target, values)
        session.add(row)
    else:
        for key, value in values.items():
            setattr(row, key, value)

    if "updated_at" in MODELS[target.table].__table__.columns:
        row.updated_at = datetime.now(UTC)

    await session.flush()


def converted_values(table: str, payload: dict[str, Any]) -> dict[str, Any]:
    columns = MODELS[table].__table__.columns
    return {key: convert_value(columns[key], value) for key, value in payload.items()}
