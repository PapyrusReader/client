from datetime import datetime
from typing import Literal
from uuid import UUID

from pydantic import BaseModel

from papyrus.schemas.common import Pagination
from papyrus.schemas.user import AccountRole

DirectorySort = Literal[
    "display_name",
    "email",
    "role",
    "status",
    "created_at",
    "last_sign_in_at",
    "book_count",
    "used_bytes",
    "average_bytes",
]


class DirectoryUser(BaseModel):
    user_id: UUID
    display_name: str
    email: str | None
    role: AccountRole
    status: Literal["active", "unverified", "disabled", "pending_deletion"]
    created_at: datetime
    last_sign_in_at: datetime | None
    book_count: int
    used_bytes: int


class UserDirectory(BaseModel):
    users: list[DirectoryUser]
    quota_bytes: int
    pagination: Pagination


class MediaVolume(BaseModel):
    total_bytes: int
    used_bytes: int
    available_bytes: int


class BookFileTotals(BaseModel):
    count: int
    size_bytes: int


class BookFormat(BookFileTotals):
    extension: str


class BookSizeRange(BookFileTotals):
    """The lower bound is inclusive and the upper bound is exclusive."""

    min_bytes: int
    max_bytes: int | None


class ServerStorage(BaseModel):
    volume: MediaVolume | None
    by_format: list[BookFormat]
    by_size: list[BookSizeRange]
