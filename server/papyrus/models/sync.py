"""Persisted books synced through PowerSync."""

from __future__ import annotations

from datetime import datetime
from uuid import UUID, uuid4

from sqlalchemy import (
    BigInteger,
    Boolean,
    DateTime,
    Float,
    ForeignKey,
    Integer,
    String,
    Text,
    UniqueConstraint,
    Uuid,
    func,
)
from sqlalchemy.dialects.postgresql import JSONB
from sqlalchemy.orm import Mapped, mapped_column

from papyrus.core.database import Base


class SyncBook(Base):
    """Book source row synchronized to the owning user's clients."""

    __tablename__ = "books"
    __table_args__ = (UniqueConstraint("book_id", "owner_user_id"),)

    book_id: Mapped[UUID] = mapped_column(Uuid, primary_key=True, default=uuid4)

    owner_user_id: Mapped[UUID] = mapped_column(
        ForeignKey("users.user_id", ondelete="CASCADE"),
        nullable=False,
        index=True,
    )

    deleted_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    title: Mapped[str] = mapped_column(String(500), nullable=False)
    subtitle: Mapped[str | None] = mapped_column(String(500), nullable=True)
    author: Mapped[str | None] = mapped_column(String(255), nullable=True)
    co_authors: Mapped[list[str] | None] = mapped_column(JSONB, nullable=True)
    isbn: Mapped[str | None] = mapped_column(String(32), nullable=True)
    isbn13: Mapped[str | None] = mapped_column(String(32), nullable=True)
    publisher: Mapped[str | None] = mapped_column(String(255), nullable=True)
    language: Mapped[str | None] = mapped_column(String(16), nullable=True)
    page_count: Mapped[int | None] = mapped_column(Integer, nullable=True)
    description: Mapped[str | None] = mapped_column(Text, nullable=True)
    cover_image_url: Mapped[str | None] = mapped_column(String(2048), nullable=True)
    file_media_id: Mapped[UUID | None] = mapped_column(Uuid, nullable=True)
    cover_media_id: Mapped[UUID | None] = mapped_column(Uuid, nullable=True)
    reading_status: Mapped[str | None] = mapped_column(String(32), nullable=True)
    current_page: Mapped[int | None] = mapped_column(Integer, nullable=True)
    current_position: Mapped[float | None] = mapped_column(Float, nullable=True)
    current_cfi: Mapped[str | None] = mapped_column(Text, nullable=True)

    is_favorite: Mapped[bool] = mapped_column(
        Boolean,
        nullable=False,
        default=False,
        server_default="false",
    )

    rating: Mapped[int | None] = mapped_column(Integer, nullable=True)
    custom_metadata: Mapped[dict[str, object] | None] = mapped_column(JSONB, nullable=True)
    added_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), nullable=False, server_default=func.now())
    updated_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), nullable=False, server_default=func.now())
    publication_date: Mapped[datetime | None] = mapped_column(DateTime(timezone=True), nullable=True)
    file_format: Mapped[str | None] = mapped_column(Text, nullable=True)
    file_size: Mapped[int | None] = mapped_column(BigInteger, nullable=True)
    file_hash: Mapped[str | None] = mapped_column(Text, nullable=True)

    is_physical: Mapped[bool] = mapped_column(
        Boolean,
        nullable=False,
        default=False,
        server_default="false",
    )

    physical_location: Mapped[str | None] = mapped_column(Text, nullable=True)
    lent_to: Mapped[str | None] = mapped_column(Text, nullable=True)
    lent_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True), nullable=True)
    series_id: Mapped[str | None] = mapped_column(Text, nullable=True)
    series_name: Mapped[str | None] = mapped_column(Text, nullable=True)
    series_number: Mapped[float | None] = mapped_column(Float, nullable=True)
    started_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True), nullable=True)
    completed_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True), nullable=True)
    last_read_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True), nullable=True)
