"""Owned tracking records survive library entity deletion."""

from datetime import datetime
from uuid import UUID, uuid4

from sqlalchemy import DateTime, Index, Uuid
from sqlalchemy.dialects.postgresql import JSONB
from sqlalchemy.orm import Mapped, mapped_column, validates

from papyrus.core.database import Base
from papyrus.models.library import LibraryEntity


class TrackingRecord(LibraryEntity):
    id: Mapped[UUID] = mapped_column(Uuid, primary_key=True, default=uuid4)
    payload: Mapped[dict[str, object]] = mapped_column(JSONB)


class SyncReadingGoal(TrackingRecord, Base):
    __tablename__ = "reading_goals"


class SyncReadingActivity(TrackingRecord, Base):
    __tablename__ = "reading_activities"
    __table_args__ = (
        Index("ix_activity_time", "owner_user_id", "ended_at", "id"),
        Index("ix_activity_book", "owner_user_id", "book_id", "ended_at"),
        Index("ix_activity_session", "owner_user_id", "session_id", "started_at"),
        Index("ix_activity_correction", "owner_user_id", "correction_of", postgresql_where="correction_of IS NOT NULL"),
        Index("ix_activity_kind", "owner_user_id", "kind", "ended_at"),
    )

    book_id: Mapped[UUID | None] = mapped_column(Uuid)
    session_id: Mapped[UUID | None] = mapped_column(Uuid)
    correction_of: Mapped[UUID | None] = mapped_column(Uuid)
    started_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    ended_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    kind: Mapped[str | None]

    @validates("payload")
    def index_payload(self, key: str, payload: dict[str, object]) -> dict[str, object]:
        """Project the validated wire record on both uploads and backup restores."""
        self.book_id = UUID(str(payload["book_id"]))
        self.session_id = UUID(str(payload["session_id"])) if payload.get("session_id") else None
        self.correction_of = UUID(str(payload["correction_of"])) if payload.get("correction_of") else None
        self.kind = str(payload.get("kind", "reading"))
        self.started_at = datetime.fromisoformat(str(payload["start_time"])) if payload.get("start_time") else None
        self.ended_at = datetime.fromisoformat(str(payload["end_time"])) if payload.get("end_time") else None
        return payload


class SyncGoalPeriod(TrackingRecord, Base):
    __tablename__ = "goal_periods"


class SyncStatisticsReset(TrackingRecord, Base):
    __tablename__ = "statistics_resets"
