"""Retain period rules when a goal definition is deleted."""

from collections.abc import Iterator
from datetime import UTC, datetime, timedelta
from uuid import NAMESPACE_URL, UUID, uuid5

from sqlalchemy.ext.asyncio import AsyncSession

from papyrus.core.exceptions import ValidationError
from papyrus.models import SyncGoalPeriod, SyncReadingGoal
from papyrus.schemas.tracking import GoalDefinition, GoalRule, PeriodRecord
from papyrus.services.goal_progress import calendar_period, rule_at
from papyrus.services.library_rows import tombstoned


async def validate_archived_period_deletion(session: AsyncSession, user_id: UUID, row: SyncGoalPeriod) -> None:
    period = PeriodRecord.model_validate(row.payload)

    if not period.definition.is_archived or not await tombstoned(session, user_id, "reading_goals", period.goal_id):
        raise ValidationError("Only archived entries of deleted goals can be removed")


def _periods_to_preserve(goal: GoalDefinition) -> Iterator[tuple[datetime, datetime, bool]]:
    now = datetime.now(UTC)
    boundary = min(now, goal.rules[-1].at) if goal.is_archived and goal.rules else now
    start, end = goal.start_date, goal.end_date

    while start < boundary:
        # Keep earlier periods, without recreating the archived entry being removed.
        if goal.is_archived and end > boundary:
            break

        yield start, min(end, boundary), end > boundary

        if not goal.is_recurring or end >= boundary:
            break

        start, end = calendar_period(goal, end)


async def preserve_goal_history(session: AsyncSession, user_id: UUID, row: SyncReadingGoal) -> None:
    goal = GoalDefinition.model_validate(row.payload)

    for start, stop, archived in _periods_to_preserve(goal):
        at = stop - timedelta(microseconds=1)
        rule = rule_at(goal, at)

        since_epoch = start - datetime(
            1970,
            1,
            1,
            tzinfo=UTC,
        )

        microseconds = (since_epoch.days * 86400 + since_epoch.seconds) * 1000000 + since_epoch.microseconds
        identifier = uuid5(NAMESPACE_URL, f"papyrus:goal-period:{goal.id}:{microseconds}")
        existing = await session.get(SyncGoalPeriod, identifier)

        if existing is None:
            revisions = [revision for revision in goal.rules if revision.at < stop]

            if archived:
                revisions.append(
                    GoalRule(
                        at=stop,
                        target=rule.target,
                        title=rule.title,
                        active=False,
                        archived=True,
                    )
                )

            definition = goal.model_copy(
                update={
                    "start_date": start,
                    "end_date": stop,
                    "target_value": rule.target,
                    "title": rule.title,
                    "is_recurring": False,
                    "is_active": False if archived else rule.active,
                    "is_archived": archived or rule.archived,
                    "rules": revisions,
                }
            )

            record = PeriodRecord(
                id=identifier,
                goal_id=goal.id,
                definition=definition,
            )

            session.add(
                SyncGoalPeriod(
                    id=identifier,
                    owner_user_id=user_id,
                    payload=record.model_dump(mode="json"),
                )
            )

            await session.flush()
