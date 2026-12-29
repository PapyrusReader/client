"""Ownership, references, and offline deletion semantics for library mutations."""

from collections.abc import Iterator
from datetime import UTC, datetime
from typing import Any
from uuid import UUID

from sqlalchemy import delete, select, update
from sqlalchemy.ext.asyncio import AsyncSession

from papyrus.core.exceptions import ValidationError
from papyrus.models import SyncShelf, SyncTombstone
from papyrus.schemas.sync import PowerSyncCrudMutation
from papyrus.services import media as media_service
from papyrus.services.book_history import retire_book
from papyrus.services.goal_history import preserve_goal_history, validate_archived_period_deletion
from papyrus.services.library_rows import MODELS, PRIMARY_KEYS, MutationTarget, owned_row, tombstoned
from papyrus.services.library_validation import convert_value, uuid_value
from papyrus.services.tracking_validation import TRACKING_SCHEMAS, validate_tracking_mutation

REFERENCES = {"book_id": "books", "shelf_id": "shelves", "tag_id": "tags", "parent_shelf_id": "shelves"}
MEMBERSHIPS = {"book_shelves", "book_tags"}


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


def membership_keys(table: str, raw_id: str) -> dict[str, UUID]:
    parts = raw_id.split(":")

    if len(parts) != 2:
        raise ValidationError("Membership id must be '<book_uuid>:<target_uuid>'")

    book_id, target_id = (uuid_value(part, "id") for part in parts)

    if raw_id != f"{book_id}:{target_id}":
        raise ValidationError("Membership id must use canonical UUIDs")

    target_key = "shelf_id" if table == "book_shelves" else "tag_id"
    return {"book_id": book_id, target_key: target_id}


def bind_membership_keys(mutation: PowerSyncCrudMutation, payload: dict[str, Any]) -> None:
    pair = membership_keys(mutation.table, mutation.id)

    for key, expected in pair.items():
        if key in payload and uuid_value(payload[key], key) != expected:
            raise ValidationError("Membership fields must match its deterministic id")

    payload.update(pair)


async def apply_membership_mutation(
    session: AsyncSession,
    user_id: UUID,
    mutation: PowerSyncCrudMutation,
    payload: dict[str, Any],
) -> int:
    """A membership is identified by its parents, and may be added again after removal."""
    bind_membership_keys(mutation, payload)
    operation = mutation.op.upper()
    pair = MutationTarget(user_id, mutation.table, mutation.id, None)

    if await validate_references(session, pair, payload, allow_missing=operation != "PUT"):
        return 0

    row = await owned_row(session, user_id, mutation.table, mutation.id)

    if row is None and operation != "PUT":
        return 0

    if operation == "DELETE":
        model = MODELS[mutation.table]
        await session.execute(delete(model).where(model.id == mutation.id))
    else:
        target = MutationTarget(user_id, mutation.table, mutation.id, row)
        await persist_library_row(session, target, converted_values(mutation.table, payload))

    return 1


async def validate_book_media(session: AsyncSession, target: MutationTarget, values: dict[str, Any]) -> None:
    for key, kind in (("file_media_id", "book_file"), ("cover_media_id", "cover_image")):
        if key in values:
            values[key] = await media_service.validate_media_reference(
                session,
                target.user_id,
                uuid_value(target.row_id, "id"),
                values[key],
                field_name=key,
                expected_kind=kind,
            )


def validate_entity_fields(table: str, values: dict[str, Any]) -> None:
    if table == "bookmarks" and not 0 <= values.get("position", 0) <= 1:
        raise ValidationError("position must be between 0 and 1")

    if table == "annotations" and values.get("color", "yellow") not in {
        "yellow",
        "green",
        "blue",
        "pink",
        "purple",
        "orange",
    }:
        raise ValidationError("Unsupported annotation color")


def requires_upload_value(column: Any) -> bool:
    if column.primary_key or column.name == "owner_user_id":
        return False

    return not column.nullable and column.default is None and column.server_default is None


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


async def validate_and_write_row(session: AsyncSession, target: MutationTarget, payload: dict[str, Any]) -> int:
    if target.table in TRACKING_SCHEMAS:
        payload = await validate_tracking_mutation(session, target, payload)

    values = converted_values(target.table, payload)

    if await validate_references(session, target, values):
        return 0

    validate_entity_fields(target.table, values)

    if target.table == "books":
        await validate_book_media(session, target, values)

    await persist_library_row(session, target, values)
    return 1


async def resolve_entity(
    session: AsyncSession,
    user_id: UUID,
    mutation: PowerSyncCrudMutation,
) -> MutationTarget | None:
    """The owner may have deleted this ID before another account reused it."""
    table = mutation.table
    row_id = uuid_value(mutation.id, "id")

    if await tombstoned(session, user_id, table, row_id):
        return None

    row = await owned_row(session, user_id, table, row_id)
    operation = mutation.op.upper()

    if table == "statistics_resets":
        if row_id != user_id or operation == "DELETE":
            raise ValidationError("A statistics reset must advance the current user's cutoff")
    elif operation == "PATCH" and row is None:
        return None

    return MutationTarget(user_id, table, row_id, row)


async def apply_library_mutation(
    session: AsyncSession,
    user_id: UUID,
    mutation: PowerSyncCrudMutation,
) -> int:
    payload = {
        key: value for key, value in (mutation.op_data or {}).items() if key not in {"owner_user_id", "updated_at"}
    }

    if mutation.table in MEMBERSHIPS:
        return await apply_membership_mutation(session, user_id, mutation, payload)

    target = await resolve_entity(session, user_id, mutation)

    if target is None:
        return 0

    if mutation.op.upper() == "DELETE":
        # A missing period has no definition to verify as archived.
        if target.table == "goal_periods" and target.row is None:
            return 0

        await delete_entity(session, target, payload)
        return int(target.row is not None)

    return await validate_and_write_row(session, target, payload)
