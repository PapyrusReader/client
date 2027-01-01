"""Owner-scoped reads over immutable activities and their effective corrections."""

from dataclasses import dataclass
from datetime import UTC, date, datetime, time, timedelta
from uuid import UUID

from sqlalchemy import case, func, select, true
from sqlalchemy.ext.asyncio import AsyncSession
from sqlalchemy.orm import aliased
from sqlalchemy.sql import ColumnElement

from papyrus.models import SyncReadingActivity as Row
from papyrus.models import SyncStatisticsReset
from papyrus.schemas.tracking import Activity, StatisticsReset


async def reset_at(session: AsyncSession, user_id: UUID) -> datetime | None:
    reset = await session.get(SyncStatisticsReset, user_id)
    return StatisticsReset.model_validate(reset.payload).reset_at if reset else None


def visible(user_id: UUID, cutoff: datetime | None) -> list[ColumnElement[bool]]:
    # Resolve corrections globally, including a reversal outside the requested window.
    correction = aliased(Row)
    reversed_row = select(correction.id).where(
        correction.owner_user_id == user_id,
        correction.correction_of == Row.id,
        correction.kind == "reversal",
    )
    filters = [Row.owner_user_id == user_id, Row.kind != "reversal"]

    if cutoff is not None:
        reversed_row = reversed_row.where(correction.ended_at > cutoff)
        filters.append(Row.ended_at > cutoff)

    return [*filters, ~reversed_row.exists()]


def decode_activity(payload: dict[str, object], cutoff: datetime | None) -> Activity:
    activity = Activity.model_validate(payload)

    if cutoff is None or activity.start_time >= cutoff:
        return activity

    return activity.model_copy(update={"start_time": cutoff, "start_position": None})


async def activities(
    session: AsyncSession, user_id: UUID, window: tuple[datetime, datetime], books: set[UUID] | None = None
) -> list[Activity]:
    cutoff = await reset_at(session, user_id)
    start, end = window
    statement = select(Row.payload).where(*visible(user_id, cutoff), Row.ended_at >= start, Row.started_at < end)

    if books is not None:
        statement = statement.where(Row.book_id.in_(books))

    rows = await session.scalars(statement)
    return [decode_activity(row, cutoff) for row in rows]


@dataclass(frozen=True)
class SessionQuery:
    page: int
    limit: int
    book_id: UUID | None
    start_date: date | None
    end_date: date | None


def _session_dates(query: SessionQuery, cutoff: datetime | None) -> list[ColumnElement[bool]]:
    # Preserve the recorded civil date even for non-UTC uploads. Use a wider
    # indexed UTC range to discard unrelated rows before checking the payload.
    filters: list[ColumnElement[bool]] = []
    if query.start_date and query.start_date > date.min:
        lower = datetime.combine(query.start_date - timedelta(days=1), time.min, UTC)
        filters.append(Row.ended_at >= lower)
        filters.append(func.left(Row.payload["end_time"].astext, 10) >= query.start_date.isoformat())

    if query.end_date:
        if query.end_date < date.max - timedelta(days=1):
            upper = datetime.combine(query.end_date + timedelta(days=2), time.min, UTC)
            filters.append(Row.started_at < upper)
        recorded: ColumnElement[str] = func.left(Row.payload["start_time"].astext, 10)
        if cutoff:
            recorded = case((Row.started_at < cutoff, cutoff.date().isoformat()), else_=recorded)
        filters.append(recorded <= query.end_date.isoformat())
    return filters


async def session_page(session: AsyncSession, user_id: UUID, query: SessionQuery) -> tuple[list[Activity], int]:
    cutoff = await reset_at(session, user_id)
    filters = [*visible(user_id, cutoff), Row.kind == "reading"]

    if query.book_id:
        filters.append(Row.book_id == query.book_id)

    filters.extend(_session_dates(query, cutoff))

    key = func.coalesce(Row.session_id, Row.id)
    first = func.min(func.greatest(Row.started_at, cutoff) if cutoff else Row.started_at)
    groups = (
        select(Row.book_id, key.label("session_key"), first.label("first")).where(*filters).group_by(Row.book_id, key)
    )
    groups_cte = groups.cte("sessions")
    total = select(func.count()).select_from(groups_cte).cte("total")
    page = (
        select(groups_cte)
        .order_by(groups_cte.c.first.desc(), groups_cte.c.book_id, groups_cte.c.session_key)
        .limit(query.limit)
        .offset((query.page - 1) * query.limit)
        .cte("page")
    )
    # Include the count even for pages past the end, using the same snapshot.
    details = (
        select(Row.payload)
        .join(page, (page.c.book_id == Row.book_id) & (page.c.session_key == key))
        .where(*filters)
        .cte("details")
    )
    rows = (await session.execute(select(total, details).select_from(total.outerjoin(details, true())))).all()
    return [decode_activity(row[1], cutoff) for row in rows if row[1] is not None], rows[0][0]
