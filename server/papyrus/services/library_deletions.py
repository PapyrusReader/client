"""Apply deletion markers, cascades and retained history in the upload transaction."""

from datetime import UTC, datetime
from typing import Any
from uuid import UUID

from sqlalchemy import select, update
from sqlalchemy.ext.asyncio import AsyncSession

from papyrus.core.exceptions import ValidationError
from papyrus.models import SyncShelf, SyncTombstone
from papyrus.services.book_history import retire_book
from papyrus.services.goal_history import preserve_goal_history, validate_archived_period_deletion
from papyrus.services.library_rows import MODELS, PRIMARY_KEYS, MutationTarget, tombstoned
from papyrus.services.library_validation import uuid_value


async def mark_deleted(session: AsyncSession, user_id: UUID, table: str, row_id: UUID) -> None:
    if await tombstoned(session, user_id, table, row_id):
        return

    session.add(
        SyncTombstone(
            table_name=table,
            entity_id=row_id,
            owner_user_id=user_id,
        )
    )

    await session.flush()


async def mark_book_children_deleted(session: AsyncSession, user_id: UUID, book_id: UUID) -> None:
    for child_table in ("notes", "annotations", "bookmarks"):
        model = MODELS[child_table]
        result = await session.execute(select(model).where(model.book_id == book_id))

        for child in result.scalars():
            await mark_deleted(
                session,
                user_id,
                child_table,
                getattr(child, PRIMARY_KEYS[child_table]),
            )
            await session.delete(child)


async def prepare_goal_deletion(session: AsyncSession, target: MutationTarget) -> None:
    if target.row is None:
        return

    if target.table == "goal_periods":
        await validate_archived_period_deletion(session, target.user_id, target.row)
    else:
        await preserve_goal_history(session, target.user_id, target.row)


async def delete_entity(session: AsyncSession, target: MutationTarget, payload: dict[str, Any]) -> None:
    """Record deletion before cascading so delayed entity writes cannot revive it."""
    user_id = target.user_id
    table = target.table
    row_id = uuid_value(target.row_id, "id")
    row = target.row

    if table == "reading_activities":
        raise ValidationError("Retain history and append an activity correction instead")

    if table in {"reading_goals", "goal_periods"}:
        await prepare_goal_deletion(session, target)

    await mark_deleted(session, user_id, table, row_id)

    if row is None:
        return

    if table == "books":
        await mark_book_children_deleted(session, user_id, row_id)
        await retire_book(session, row, payload.get("last_read_at"))
        await session.flush()
        return

    if table == "shelves":
        await session.execute(
            update(SyncShelf)
            .where(SyncShelf.parent_shelf_id == row_id)
            .values(parent_shelf_id=None, updated_at=datetime.now(UTC))
        )

    await session.delete(row)
    await session.flush()
