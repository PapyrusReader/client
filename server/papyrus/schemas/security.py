"""Private account security contracts."""

from datetime import datetime
from typing import Literal
from uuid import UUID

from pydantic import BaseModel, Field

from papyrus.schemas.auth import ClientType


class SessionInfo(BaseModel):
    session_id: UUID
    current: bool
    client_type: str
    device_label: str | None
    created_at: datetime
    last_seen_at: datetime | None


class SecurityStatus(BaseModel):
    has_password: bool
    two_factor: bool
    recovery_codes_left: int
    can_replace_after_recovery: bool
    sessions: list[SessionInfo]


class EndSessions(BaseModel):
    target: UUID | Literal["others"]


class FactorProof(BaseModel):
    code: str = Field(max_length=64)


class LoginProof(FactorProof):
    challenge: str = Field(max_length=256)
    client_type: ClientType = "unknown"
    device_label: str | None = Field(default=None, max_length=255)


class StartSetup(BaseModel):
    password: str | None = None
    google_code: str | None = None
    code: str | None = Field(default=None, max_length=64)


class PendingSetup(BaseModel):
    ticket: str = Field(max_length=4096)


class VerifySetup(PendingSetup, FactorProof):
    pass


class Pairing(PendingSetup):
    key: str
    uri: str


class RecoverySet(PendingSetup):
    codes: list[str]
