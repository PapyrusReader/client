"""Authentication-related database models."""

from __future__ import annotations

from datetime import datetime
from uuid import UUID, uuid4

from sqlalchemy import JSON, DateTime, ForeignKey, Integer, String, Text, Uuid, func, text
from sqlalchemy.orm import Mapped, mapped_column

from papyrus.core.database import Base


class AuthExchangeCode(Base):
    """One-time exchange code for browser-to-app OAuth handoff."""

    __tablename__ = "auth_exchange_codes"

    code_id: Mapped[UUID] = mapped_column(Uuid, primary_key=True, default=uuid4)
    code_hash: Mapped[str] = mapped_column(String(64), nullable=False, unique=True)
    purpose: Mapped[str] = mapped_column(String(32), nullable=False)

    user_id: Mapped[UUID | None] = mapped_column(
        ForeignKey("users.user_id", ondelete="CASCADE"),
        nullable=True,
        index=True,
    )

    provider: Mapped[str | None] = mapped_column(String(32), nullable=True)
    provider_subject: Mapped[str | None] = mapped_column(String(255), nullable=True)
    email_at_provider: Mapped[str | None] = mapped_column(String(255), nullable=True)
    hosted_domain: Mapped[str | None] = mapped_column(String(255), nullable=True)
    email_verified_at_provider: Mapped[datetime | None] = mapped_column(DateTime(timezone=True), nullable=True)
    display_name: Mapped[str | None] = mapped_column(String(255), nullable=True)
    avatar_url: Mapped[str | None] = mapped_column(String(2048), nullable=True)
    code_challenge: Mapped[str | None] = mapped_column(String(64), nullable=True)
    redirect_uri: Mapped[str] = mapped_column(Text, nullable=False)
    expires_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), nullable=False)
    used_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True), nullable=True)
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), nullable=False, server_default=func.now())


class EmailActionToken(Base):
    """One-time token for email verification and password reset flows."""

    __tablename__ = "email_action_tokens"

    token_id: Mapped[UUID] = mapped_column(Uuid, primary_key=True, default=uuid4)
    user_id: Mapped[UUID] = mapped_column(ForeignKey("users.user_id", ondelete="CASCADE"), nullable=False, index=True)
    email: Mapped[str | None] = mapped_column(String(255), nullable=True)
    action_type: Mapped[str] = mapped_column(String(32), nullable=False)
    token_hash: Mapped[str] = mapped_column(String(64), nullable=False, unique=True)
    expires_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), nullable=False)
    used_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True), nullable=True)
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), nullable=False, server_default=func.now())


class AccountNotification(Base):
    """Pending notices are removed after delivery, expiry, or permanent account deletion."""

    __tablename__ = "account_notifications"

    notification_id: Mapped[UUID] = mapped_column(Uuid, primary_key=True, default=uuid4)
    user_id: Mapped[UUID] = mapped_column(ForeignKey("users.user_id", ondelete="CASCADE"), nullable=False, index=True)
    recipient: Mapped[str] = mapped_column(String(255), nullable=False)
    subject: Mapped[str] = mapped_column(String(255), nullable=False)
    text_body: Mapped[str] = mapped_column(Text, nullable=False)
    html_body: Mapped[str] = mapped_column(Text, nullable=False)
    attempts: Mapped[int] = mapped_column(Integer, nullable=False, default=0, server_default=text("0"))
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), nullable=False, server_default=func.now())
    next_attempt_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), nullable=False, index=True)
    expires_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), nullable=False)


class VerificationRecipient(Base):
    """Persist the normalized recipient cooldown across workers and account transitions."""

    __tablename__ = "verification_recipients"

    email: Mapped[str] = mapped_column(String(255), primary_key=True)
    last_queued_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), nullable=False)


class VerificationDelivery(Base):
    """Restricted outbox containing deliverable secrets only until delivery or invalidation."""

    __tablename__ = "verification_deliveries"

    token_id: Mapped[UUID] = mapped_column(
        ForeignKey("email_action_tokens.token_id", ondelete="CASCADE"),
        primary_key=True,
    )

    token: Mapped[str] = mapped_column(Text, nullable=False)
    attempts: Mapped[int] = mapped_column(Integer, nullable=False, default=0, server_default=text("0"))
    next_attempt_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), nullable=False, index=True)


class TwoFactorCredential(Base):
    """Confirmed authenticator and the remaining single-use recovery code digests."""

    __tablename__ = "two_factor_credentials"

    user_id: Mapped[UUID] = mapped_column(ForeignKey("users.user_id", ondelete="CASCADE"), primary_key=True)
    encrypted_secret: Mapped[str] = mapped_column(Text, nullable=False)
    recovery_hashes: Mapped[list[str]] = mapped_column(JSON, nullable=False)
    last_step: Mapped[int] = mapped_column(Integer, nullable=False)
