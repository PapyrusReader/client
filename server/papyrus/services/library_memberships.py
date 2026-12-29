"""Validate and apply book-to-shelf and book-to-tag membership changes."""

from typing import Any
from uuid import UUID

from sqlalchemy import delete
from sqlalchemy.ext.asyncio import AsyncSession

from papyrus.core.exceptions import ValidationError
from papyrus.schemas.sync import PowerSyncCrudMutation
from papyrus.services.library_references import validate_references
from papyrus.services.library_rows import MODELS, MutationTarget, converted_values, owned_row, persist_library_row
from papyrus.services.library_validation import uuid_value

MEMBERSHIPS = {"book_shelves", "book_tags"}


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
