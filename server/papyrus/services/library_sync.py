"""Route queued library mutations and coordinate entity validation before writing."""

from typing import Any
from uuid import UUID

from sqlalchemy.ext.asyncio import AsyncSession

from papyrus.core.exceptions import ValidationError
from papyrus.schemas.sync import PowerSyncCrudMutation
from papyrus.services import media as media_service
from papyrus.services.library_deletions import delete_entity
from papyrus.services.library_memberships import MEMBERSHIPS, apply_membership_mutation
from papyrus.services.library_references import validate_references
from papyrus.services.library_rows import MutationTarget, converted_values, owned_row, persist_library_row, tombstoned
from papyrus.services.library_validation import uuid_value
from papyrus.services.tracking_validation import TRACKING_SCHEMAS, validate_tracking_mutation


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


async def validate_and_write_row(session: AsyncSession, target: MutationTarget, payload: dict[str, Any]) -> int:
    if target.table in TRACKING_SCHEMAS:
        validated = await validate_tracking_mutation(session, target, payload)
        if validated is None:
            return 0
        payload = validated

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
