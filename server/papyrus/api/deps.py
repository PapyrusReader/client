"""API dependencies for dependency injection."""

from datetime import UTC, datetime
from typing import Annotated, Any
from uuid import UUID

from fastapi import Depends, HTTPException, Query, Request, status
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession
from sqlalchemy.orm import selectinload

from papyrus.core.database import get_db
from papyrus.core.exceptions import ForbiddenError
from papyrus.core.security import decode_token
from papyrus.models import AuthSession, User

security = HTTPBearer()


async def get_current_access_token_payload(
    credentials: Annotated[HTTPAuthorizationCredentials, Depends(security)],
) -> dict[str, Any]:
    """Extract and validate the current access token payload."""
    token = credentials.credentials
    payload = decode_token(token)

    if payload is None:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail={"code": "INVALID_TOKEN", "message": "Invalid or expired token"},
        )

    if payload.get("type") != "access":
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail={"code": "INVALID_TOKEN_TYPE", "message": "Not an access token"},
        )

    return payload


async def get_revocable_auth_session(
    request: Request,
    payload: Annotated[dict[str, Any], Depends(get_current_access_token_payload)],
    db: Annotated[AsyncSession, Depends(get_db)],
) -> AuthSession:
    """Validate credentials while holding the owner lock for this request.

    Safe requests share the lock. Mutations acquire it exclusively before
    reading credentials, avoiding shared-to-exclusive lock upgrade deadlocks.
    """
    user_id = payload.get("sub")
    session_id = payload.get("sid")

    if not user_id or not session_id:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail={"code": "INVALID_TOKEN", "message": "Token missing session context"},
        )

    try:
        session_uuid = UUID(str(session_id))
        user_uuid = UUID(str(user_id))
    except ValueError as exc:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail={"code": "INVALID_TOKEN", "message": "Token contains malformed identifiers"},
        ) from exc

    owner_query = select(User).where(User.user_id == user_uuid)

    if request.method in {"GET", "HEAD", "OPTIONS"}:
        owner_query = owner_query.with_for_update(read=True, key_share=True)
    else:
        owner_query = owner_query.with_for_update()

    await db.scalar(owner_query.execution_options(populate_existing=True))

    result = await db.execute(
        select(AuthSession).options(selectinload(AuthSession.user)).where(AuthSession.session_id == session_uuid)
    )

    auth_session = result.scalar_one_or_none()

    if auth_session is None or auth_session.user_id != user_uuid:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail={"code": "INVALID_SESSION", "message": "Session is invalid"},
        )

    if auth_session.revoked_at is not None or auth_session.expires_at <= datetime.now(UTC):
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail={"code": "SESSION_REVOKED", "message": "Session is expired or revoked"},
        )

    if auth_session.user.disabled_at is not None or auth_session.user.deletion_due_at is not None:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail={"code": "ACCOUNT_DISABLED", "message": "User account is disabled"},
        )

    return auth_session


RevocableAuthSession = Annotated[AuthSession, Depends(get_revocable_auth_session)]


async def get_verified_auth_session(auth_session: RevocableAuthSession) -> AuthSession:
    if not auth_session.user.email_verified:
        raise ForbiddenError("Verify your email address in Account settings to use this feature")

    return auth_session


VerifiedAuthSession = Annotated[AuthSession, Depends(get_verified_auth_session)]


async def get_current_user_id(
    request: Request,
    auth_session: RevocableAuthSession,
) -> UUID:
    """Extract the current user ID from the validated session."""
    request.state.authenticated_user_id = auth_session.user_id
    return auth_session.user_id


async def get_current_session_id(
    auth_session: RevocableAuthSession,
) -> UUID:
    """Extract the current session ID from the validated session."""
    return auth_session.session_id


CurrentUserId = Annotated[UUID, Depends(get_current_user_id)]
CurrentAccessTokenPayload = Annotated[dict[str, Any], Depends(get_current_access_token_payload)]
CurrentSessionId = Annotated[UUID, Depends(get_current_session_id)]


class PaginationParams:
    """Common pagination parameters."""

    def __init__(
        self,
        page: Annotated[int, Query(ge=1, description="Page number")] = 1,
        limit: Annotated[
            int,
            Query(
                ge=1,
                le=100,
                description="Items per page",
            ),
        ] = 20,
        sort: Annotated[
            str | None,
            Query(description="Sort field with optional - prefix for descending"),
        ] = None,
    ):
        self.page = page
        self.limit = limit
        self.sort = sort
        self.offset = (page - 1) * limit


Pagination = Annotated[PaginationParams, Depends()]
