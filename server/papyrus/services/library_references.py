"""Resolve library parents and validate shelf ancestry for queued changes."""

from collections.abc import Iterator
from typing import Any
from uuid import UUID

from sqlalchemy.ext.asyncio import AsyncSession

from papyrus.core.exceptions import ValidationError
from papyrus.models import SyncShelf
from papyrus.services.library_rows import MODELS, PRIMARY_KEYS, MutationTarget, owned_row, tombstoned

REFERENCES = {"book_id": "books", "shelf_id": "shelves", "tag_id": "tags", "parent_shelf_id": "shelves"}


async def validate_shelf_ancestry(
    session: AsyncSession,
    target: MutationTarget,
    parent: SyncShelf | None,
) -> None:
    visited = {target.row_id}

    while parent is not None:
        if parent.shelf_id in visited:
            raise ValidationError("Shelf hierarchy cannot contain cycles")

        if parent.parent_shelf_id is None:
            return

        visited.add(parent.shelf_id)
        parent = await owned_row(session, target.user_id, "shelves", parent.parent_shelf_id)


def parent_references(target: MutationTarget, values: dict[str, Any]) -> Iterator[tuple[str, str, UUID]]:
    columns = MODELS[target.table].__table__.columns

    for field, parent_table in REFERENCES.items():
        if field not in columns or field == PRIMARY_KEYS[target.table]:
            continue

        ref = values.get(field, getattr(target.row, field, None))

        if ref is not None:
            yield field, parent_table, ref


async def validate_references(
    session: AsyncSession,
    target: MutationTarget,
    values: dict[str, Any],
    *,
    allow_missing: bool = False,
) -> bool:
    """Check every reference even when another parent has a deletion marker."""
    stale = False

    for field, parent_table, ref in parent_references(target, values):
        if await tombstoned(session, target.user_id, parent_table, ref):
            stale = True
            continue

        parent = await owned_row(session, target.user_id, parent_table, ref)

        if allow_missing:
            continue

        if parent is None:
            raise ValidationError(f"{field} was not found")

        if field == "parent_shelf_id":
            await validate_shelf_ancestry(session, target, parent)

    return stale
