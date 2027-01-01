"""Deterministic goal projections over owned activity without shared counters."""

from bisect import bisect_left
from collections import defaultdict
from dataclasses import dataclass
from datetime import UTC, date, datetime, timedelta
from typing import Any
from zoneinfo import ZoneInfo

from papyrus.schemas.tracking import Activity, GoalDefinition, GoalRule, PageCoverage


def calendar_period(goal: GoalDefinition, at: datetime) -> tuple[datetime, datetime]:
    if goal.is_archived and goal.rules:
        at = min(at, goal.rules[-1].at)

    local = at.astimezone(ZoneInfo(goal.timezone))

    day = local.replace(
        hour=0,
        minute=0,
        second=0,
        microsecond=0,
    )

    period = goal.time_period

    if period == "daily":
        start, end = day, day + timedelta(days=1)
    elif period == "weekly":
        start = day - timedelta(days=day.weekday())
        end = start + timedelta(days=7)
    elif period == "monthly":
        start = day.replace(day=1)
        end = start.replace(year=start.year + (start.month == 12), month=start.month % 12 + 1)
    elif period == "yearly":
        start = day.replace(month=1, day=1)
        end = start.replace(year=start.year + 1)
    else:
        return goal.start_date, goal.end_date

    return start.astimezone(UTC), end.astimezone(UTC)


def rule_at(goal: GoalDefinition, at: datetime) -> GoalRule:
    rule = GoalRule(
        at=goal.created_at,
        target=goal.target_value,
        title=goal.title,
        active=goal.is_active,
        archived=goal.is_archived,
    )

    for revision in goal.rules:
        if revision.at > at:
            break

        rule = revision

    return rule


def union_length(ranges: list[tuple[float, float]]) -> float:
    if not ranges:
        return 0

    ranges = sorted(ranges)
    start, end = ranges[0]
    total = 0.0

    for left, right in ranges[1:]:
        if left <= end:
            end = max(end, right)
        else:
            total += end - start
            start, end = left, right

    return total + end - start


def _book_range(extent: PageCoverage, book_key: str) -> tuple[float, float, float] | None:
    """Undo sync partitions so page count edits cannot shift previously read ranges."""
    if extent.key == book_key:
        return extent.start, extent.end, extent.pages_per_unit

    if not extent.key.startswith(f"{book_key}:"):
        return None

    parts = extent.key[len(book_key) + 1 :].split(":")
    if len(parts) != 2 or not all(part.isdecimal() for part in parts):
        return None

    units, unit = map(int, parts)
    if not 2 <= units <= 2**53 - 1 or unit >= units:
        return None

    return (unit + extent.start) / units, (unit + extent.end) / units, extent.pages_per_unit * units


def _add_coverage(ranges: list[tuple[float, float]], start: float, end: float) -> float:
    """Merge a range into a sorted union and return only the newly exposed fraction."""
    first = bisect_left(ranges, (start, end))

    if first and ranges[first - 1][1] >= start:
        first -= 1

    last = first
    previous = 0.0

    while last < len(ranges) and ranges[last][0] <= end:
        left, right = ranges[last]

        if left <= start and right >= end:
            return 0.0

        previous += right - left
        start = min(start, left)
        end = max(end, right)
        last += 1

    ranges[first:last] = [(start, end)]
    return end - start - previous


def effective_activities(ledger: list[Activity]) -> list[Activity]:
    unique = {activity.id: activity for activity in ledger}
    reversed_ids = {activity.correction_of for activity in unique.values() if activity.kind == "reversal"}
    return [activity for activity in unique.values() if activity.kind != "reversal" and activity.id not in reversed_ids]


def _credit_point(activity: Activity) -> datetime:
    if activity.kind == "reading" and activity.end_time > activity.start_time:
        return activity.end_time - timedelta(microseconds=1)
    return activity.end_time


@dataclass(frozen=True)
class _CreditWindow:
    goal: GoalDefinition
    cutoff: datetime
    end: datetime
    now: datetime

    def days(self, activity: Activity, extent: PageCoverage, point: datetime) -> set[date]:
        first = max(self.cutoff, activity.start_time)
        days: set[date] = set()
        for offset in extent.credit_offsets_us or [0]:
            instant = point - timedelta(microseconds=offset)
            if not first <= instant < self.end or instant > self.now:
                continue
            revision = rule_at(self.goal, instant)
            if revision.active and not revision.archived:
                days.add(instant.astimezone(ZoneInfo(self.goal.timezone)).date())
        return days


def project_goal(goal: GoalDefinition, ledger: list[Activity], now: datetime) -> dict[str, Any]:
    start, end = (
        calendar_period(goal, now) if goal.is_recurring and now >= goal.start_date else (goal.start_date, goal.end_date)
    )

    cutoff, limit = max(start, goal.created_at), min(end, now)
    credits = _CreditWindow(goal, cutoff, end, now)
    rules = [revision.at for revision in goal.rules if cutoff < revision.at < limit]
    zone = ZoneInfo(goal.timezone)
    times: dict[datetime, list[tuple[float, float]]] = defaultdict(list)
    coverage: dict[tuple[object, ...], list[tuple[float, float]]] = defaultdict(list)
    scales: dict[tuple[object, ...], float] = {}
    finished = set()
    pages = 0.0
    estimated = False
    counted = []

    for activity in sorted(effective_activities(ledger), key=lambda activity: (activity.end_time, str(activity.id))):
        if goal.scope == "book" and activity.book_id not in goal.selected_book_ids:
            continue

        if goal.scope == "shelf" and goal.scope_id not in activity.shelf_ids:
            continue

        contributed = False

        point = _credit_point(activity)
        point_rule = rule_at(goal, point)

        if cutoff <= point < end and point <= now and point_rule.active and not point_rule.archived:
            if activity.kind == "completion":
                finished.add(activity.book_id)
                contributed = True
            elif activity.kind == "reading":
                pages += activity.pages
                contributed = bool(activity.pages)

        for extent in activity.coverage:
            book_range = _book_range(extent, f"{activity.book_id}:epub:book")
            for day in credits.days(activity, extent, point):
                contributed = True

                if book_range is None:
                    key = (day, activity.book_id, extent.key)
                    start_at, end_at = extent.start, extent.end
                    scale = scales.setdefault(key, extent.pages_per_unit)
                else:
                    key = (day, activity.book_id, f"{activity.book_id}:epub:book")
                    start_at, end_at, scale = book_range

                pages += _add_coverage(coverage[key], start_at, end_at) * scale
                estimated |= extent.estimated

        if activity.kind == "reading":
            cursor = max(activity.start_time, cutoff)
            stop_at = min(activity.end_time, limit)

            while cursor < stop_at:
                local = cursor.astimezone(zone)

                midnight = local.replace(
                    hour=0,
                    minute=0,
                    second=0,
                    microsecond=0,
                )

                stop = min((midnight + timedelta(days=1)).astimezone(UTC), stop_at)
                stop = min([stop, *(boundary for boundary in rules if cursor < boundary < stop)])
                active = rule_at(goal, cursor)

                if active.active and not active.archived:
                    times[midnight.astimezone(UTC)].append((cursor.timestamp(), stop.timestamp()))
                    contributed = True

                cursor = stop

        if contributed:
            counted.append(str(activity.id))

    daily_seconds = {day: union_length(intervals) for day, intervals in times.items()}
    qualified = {day for day, seconds in daily_seconds.items() if seconds >= goal.minimum_minutes * 60}

    # Match the client when scaling a normalized range leaves a whole page just below an integer.
    whole_pages = round(pages)
    if abs(pages - whole_pages) < 1e-9:
        pages = float(whole_pages)

    seconds = int(sum(daily_seconds.values()))
    rule = rule_at(goal, end - timedelta(microseconds=1) if end <= now else now)

    value = {
        "books_count": len(finished),
        "pages_count": int(pages),
        "reading_time": seconds // 60,
        "reading_days": len(qualified),
    }[goal.goal_type]

    if goal.goal_type == "reading_time":
        fractional = seconds / 60
    elif goal.goal_type == "pages_count":
        fractional = pages
    else:
        fractional = value

    return {
        "current_value": min(value, rule.target),
        "progress_percentage": min(100, fractional / rule.target * 100),
        "target_value": rule.target,
        "title": rule.title,
        "start_date": start,
        "end_date": end,
        "seconds": seconds,
        "pages": pages,
        "finished_books": len(finished),
        "days": len(qualified),
        "estimated": estimated,
        "activity_ids": counted,
    }
