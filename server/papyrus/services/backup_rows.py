"""Translate between the portable v1 library tables and owned sync records."""

import json
from collections import defaultdict
from datetime import datetime
from graphlib import TopologicalSorter
from typing import Any
from uuid import UUID, uuid4

from papyrus.core.exceptions import ValidationError
from papyrus.schemas.sync import UPLOAD_FIELDS
from papyrus.services.goal_history import goal_period_id
from papyrus.services.library_references import REFERENCES
from papyrus.services.library_rows import MODELS, PRIMARY_KEYS
from papyrus.services.tracking_validation import TRACKING_SCHEMAS

type Row = dict[str, Any]
type Tables = dict[str, list[Row]]

FIELDS = {name: UPLOAD_FIELDS[name] | {"id"} for name in MODELS}
FIELDS["tags"] = FIELDS["tags"] - {"updated_at"}
FIELDS["removed_books"] = frozenset(
    {
        "id",
        "title",
        "author",
        "co_authors",
        "cover_image_url",
        "cover_media_id",
        "custom_metadata",
        "file_format",
        "is_physical",
        "completed_at",
        "last_read_at",
    }
)
JSON_FIELDS = {"co_authors", "custom_metadata", "location", "tags", "reader_locator", "payload"}


def portable_row(table: str, record: Any) -> Row:
    row = {}
    primary = PRIMARY_KEYS["books" if table == "removed_books" else table]
    for key in FIELDS[table]:
        value = getattr(record, primary if key == "id" else key)
        if key in {"owner_user_id", "file_media_id", "cover_media_id"}:
            value = None
        elif isinstance(value, UUID):
            value = str(value)
        elif isinstance(value, datetime):
            value = value.isoformat()
        elif isinstance(value, bool):
            value = int(value)
        row[key] = value
    return row


def _json_fields(row: Row, *, encode: bool) -> None:
    for key in JSON_FIELDS & row.keys():
        if row[key] is not None:
            row[key] = json.dumps(row[key]) if encode else json.loads(row[key])


def encode_tables(tables: Tables) -> None:
    for rows in tables.values():
        for row in rows:
            _json_fields(row, encode=True)


def _identity(value: object) -> str:
    if not isinstance(value, str) or not value:
        raise ValidationError("Invalid backup identity")
    return value


def _check_fields(table: str, row: Row) -> None:
    if row.keys() != FIELDS[table]:
        raise ValidationError("Invalid backup fields")
    if any(row.get(k) is not None for k in ("owner_user_id", "file_media_id", "cover_media_id")):
        raise ValidationError("Backup contains account references")


def _decode_rows(table: str, rows: list[Row]) -> set[str]:
    if not isinstance(rows, list):
        raise ValidationError("Invalid backup table")
    seen: set[str] = set()
    for row in rows:
        _check_fields(table, row)
        key = _identity(row["id"])
        if key in seen:
            raise ValidationError("Duplicate backup identity")
        seen.add(key)
        _json_fields(row, encode=False)
    return seen


def _order_shelves(rows: list[Row]) -> list[Row]:
    shelves = {row["id"]: row for row in rows}
    graph = TopologicalSorter[str]()
    for key, row in shelves.items():
        parent = row["parent_shelf_id"]
        graph.add(key, *([] if parent is None else [parent]))
    return [shelves[key] for key in graph.static_order()]


def _order_activities(rows: list[Row]) -> None:
    # Older local records can use the start of the session as the creation time.
    for activity in rows:
        payload = activity["payload"]
        if datetime.fromisoformat(payload["created_at"]) < datetime.fromisoformat(payload["end_time"]):
            payload["created_at"] = payload["end_time"]
    rows.sort(key=lambda row: row["payload"].get("correction_of") is not None)


def decode_tables(tables: Tables) -> None:
    if tables.keys() != FIELDS.keys():
        raise ValidationError("Incomplete backup")
    keys = {table: _decode_rows(table, rows) for table, rows in tables.items()}
    if keys["books"] & keys["removed_books"]:
        raise ValidationError("Duplicate book identity")
    if len(keys["statistics_resets"]) > 1:
        raise ValidationError("Invalid statistics reset")
    tables["shelves"] = _order_shelves(tables["shelves"])
    _order_activities(tables["reading_activities"])


class BackupIds:
    """Fresh identities avoid other profiles' files and stale writes to replaced rows."""

    def __init__(self) -> None:
        self._ids: dict[str, dict[str, str]] = defaultdict(dict)

    def references(self, table: str) -> set[str]:
        return set(self._ids[table].values())

    def reference(self, table: str, key: str) -> str:
        return self._ids[table].setdefault(_identity(key), str(uuid4()))

    def _goal(self, goal: Row) -> None:
        goal["id"] = self.reference("reading_goals", goal["id"])
        if goal.get("scope_id") is not None:
            table = "books" if goal["scope"] == "book" else "shelves"
            goal["scope_id"] = self.reference(table, goal["scope_id"])
        goal["book_ids"] = [self.reference("books", key) for key in goal.get("book_ids", [])]

    def _period(self, payload: Row) -> str:
        payload["goal_id"] = self.reference("reading_goals", payload["goal_id"])
        self._goal(payload["definition"])
        start = datetime.fromisoformat(payload["definition"]["start_date"])
        return str(goal_period_id(UUID(payload["goal_id"]), start))

    def _tracking(self, table: str, row: Row, old_id: str) -> None:
        payload = row["payload"]
        if payload["id"] != old_id:
            raise ValidationError("Tracking identity mismatch")
        if table == "reading_goals":
            self._goal(payload)
        elif table == "goal_periods":
            row["id"] = self._period(payload)
        elif table == "reading_activities":
            payload["book_id"] = self.reference("books", payload["book_id"])
            payload["shelf_ids"] = [self.reference("shelves", key) for key in payload.get("shelf_ids", [])]
            if payload.get("correction_of") is not None:
                payload["correction_of"] = self.reference(table, payload["correction_of"])
        payload["id"] = row["id"]

    def _remap_parents(self, row: Row) -> None:
        for key, target in REFERENCES.items():
            if row.get(key) is not None:
                row[key] = self.reference(target, row[key])

    def _remap_row(self, table: str, row: Row, owner: UUID) -> None:
        old_id = row["id"]
        self._remap_parents(row)
        if table == "statistics_resets":
            row["id"] = str(owner)
        elif table in {"book_tags", "book_shelves"}:
            target_id = row["tag_id"] if table == "book_tags" else row["shelf_id"]
            row["id"] = f"{row['book_id']}:{target_id}"
        else:
            row["id"] = self.reference("books" if table == "removed_books" else table, old_id)
        if table in TRACKING_SCHEMAS:
            self._tracking(table, row, old_id)

    def remap(self, tables: Tables, owner: UUID) -> None:
        for table, rows in tables.items():
            for row in rows:
                self._remap_row(table, row, owner)
