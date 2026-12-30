"""Tracking ownership, immutable activity, and rule-history validation."""

from datetime import UTC, datetime, timedelta
from typing import Any
from uuid import UUID

from pydantic import ValidationError as PayloadError
from sqlalchemy.ext.asyncio import AsyncSession

from papyrus.core.exceptions import ValidationError
from papyrus.models import SyncReadingGoal, SyncStatisticsReset
from papyrus.schemas.tracking import Activity, GoalDefinition, GoalRule, PeriodRecord, StatisticsReset
from papyrus.services.library_rows import MutationTarget, owned_row, tombstoned

type TrackingEntry = GoalDefinition | Activity | PeriodRecord | StatisticsReset

TRACKING_SCHEMAS: dict[str, type[TrackingEntry]] = {
    "reading_goals": GoalDefinition,
    "reading_activities": Activity,
    "goal_periods": PeriodRecord,
    "statistics_resets": StatisticsReset,
}


def parse_tracking_entry(target: MutationTarget, values: dict[str, Any]) -> TrackingEntry:
    schema = TRACKING_SCHEMAS[target.table]
    raw = values.get("payload", target.row.payload if target.row is not None else None)

    try:
        parsed = schema.model_validate(raw)
    except PayloadError as exc:
        raise ValidationError(str(exc)) from exc

    if parsed.id != target.row_id:
        raise ValidationError("Payload id must match row id")

    if (
        isinstance(parsed, Activity | PeriodRecord)
        and target.row is not None
        and schema.model_validate(target.row.payload) != parsed
    ):
        raise ValidationError("Activity and period history are immutable; append a correction")

    return parsed


async def validate_tracking_mutation(
    session: AsyncSession,
    target: MutationTarget,
    values: dict[str, Any],
) -> dict[str, Any] | None:
    parsed = parse_tracking_entry(target, values)

    if isinstance(parsed, Activity) and await _is_stale_correction(session, target.user_id, parsed):
        return None

    if isinstance(parsed, StatisticsReset):
        if not advances_reset(parsed, target.row):
            return {"payload": target.row.payload}
    elif isinstance(parsed, GoalDefinition):
        await validate_goal(session, target.user_id, parsed, target.row)
    elif isinstance(parsed, Activity):
        await validate_activity(session, target.user_id, parsed)
    else:
        await validate_period(session, target.user_id, parsed)

    return {**values, "payload": parsed.model_dump(mode="json")}


def advances_reset(reset: StatisticsReset, previous: SyncStatisticsReset | None) -> bool:
    if reset.reset_at > datetime.now(UTC) + timedelta(minutes=5):
        raise ValidationError("Statistics reset cannot be in the future")

    return previous is None or StatisticsReset.model_validate(previous.payload).reset_at < reset.reset_at


def merge_goal_history(goal: GoalDefinition, previous: GoalDefinition) -> None:
    fixed = (
        "goal_type",
        "time_period",
        "scope",
        "scope_id",
        "book_ids",
        "timezone",
        "created_at",
        "start_date",
        "end_date",
        "is_recurring",
        "minimum_minutes",
    )

    if any(getattr(previous, field) != getattr(goal, field) for field in fixed):
        raise ValidationError("Create a replacement to change goal metric, schedule, or scope")

    revisions = {revision.at: revision for revision in previous.rules}

    for revision in goal.rules:
        if revision.at in revisions and revisions[revision.at] != revision:
            raise ValidationError("Existing rule history cannot be rewritten")

        revisions[revision.at] = revision

    goal.rules = sorted(revisions.values(), key=lambda revision: revision.at)
    latest = goal.rules[-1]
    goal.title = latest.title
    goal.target_value = latest.target
    goal.is_active = latest.active
    goal.is_archived = latest.archived


def validate_book_target(goal: GoalDefinition, previous: SyncReadingGoal | None) -> None:
    """Allow an unchanged legacy target when a single book was stored only as scope_id."""
    if goal.scope != "book" or goal.goal_type.value != "books_count":
        return

    old_target = previous.payload["target_value"] if previous is not None else None

    if goal.target_value > len(goal.selected_book_ids) and goal.target_value != old_target:
        raise ValidationError("Target cannot exceed the number of selected books")


def validate_goal_rules(goal: GoalDefinition, previous: SyncReadingGoal | None) -> None:
    if not goal.rules:
        goal.rules = [
            GoalRule(
                at=goal.created_at,
                target=goal.target_value,
                title=goal.title,
                active=goal.is_active,
                archived=goal.is_archived,
            )
        ]

    if goal.created_at > datetime.now(UTC) + timedelta(minutes=5):
        raise ValidationError("Goal creation cannot be in the future")

    validate_book_target(goal, previous)

    if previous is not None:
        merge_goal_history(goal, GoalDefinition.model_validate(previous.payload))


async def validate_goal(
    session: AsyncSession,
    user_id: UUID,
    goal: GoalDefinition,
    previous: SyncReadingGoal | None,
) -> None:
    validate_goal_rules(goal, previous)

    if goal.scope == "book":
        for book_id in goal.selected_book_ids:
            await check_reference(session, user_id, "books", book_id)
    elif goal.scope_id is not None:
        await check_reference(session, user_id, "shelves", goal.scope_id)


async def _is_stale_correction(session: AsyncSession, user_id: UUID, activity: Activity) -> bool:
    # A restore can retire the original while another client is offline.
    if activity.correction_of is None:
        return False
    return await tombstoned(session, user_id, "reading_activities", activity.correction_of)


async def validate_activity(session: AsyncSession, user_id: UUID, activity: Activity) -> None:
    if activity.created_at > datetime.now(UTC) + timedelta(minutes=5):
        raise ValidationError("Activity creation cannot be in the future")

    await check_reference(session, user_id, "books", activity.book_id)

    for shelf_id in activity.shelf_ids:
        await check_reference(session, user_id, "shelves", shelf_id)

    if activity.correction_of is None:
        return

    original = await owned_row(session, user_id, "reading_activities", activity.correction_of)

    if (
        original is None
        or original.payload["kind"] == "reversal"
        or str(activity.book_id) != original.payload["book_id"]
    ):
        raise ValidationError("Correction must reference an owned original activity for the same book")


async def validate_period(session: AsyncSession, user_id: UUID, period: PeriodRecord) -> None:
    await check_reference(session, user_id, "reading_goals", period.goal_id)

    for book_id in period.definition.selected_book_ids:
        await check_reference(session, user_id, "books", book_id)


async def check_reference(session: AsyncSession, user_id: UUID, table: str, row_id: UUID) -> None:
    if await tombstoned(session, user_id, table, row_id):
        return

    if await owned_row(session, user_id, table, row_id) is None:
        raise ValidationError(f"Tracking reference {table} was not found")
