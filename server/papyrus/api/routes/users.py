"""User routes."""

from typing import Annotated
from uuid import UUID

from fastapi import APIRouter, Depends, File, Form, Request, Response, UploadFile
from sqlalchemy.ext.asyncio import AsyncSession

from papyrus.api.deps import CurrentUserId, RevocableAuthSession
from papyrus.config import get_settings
from papyrus.core.database import get_db
from papyrus.core.rate_limit import get_authenticated_user_key, limiter
from papyrus.schemas.auth import ChangePasswordRequest
from papyrus.schemas.common import MessageResponse
from papyrus.schemas.user import UpdateUserRequest, User, UserPreferences
from papyrus.services import avatars
from papyrus.services import users as user_service

router = APIRouter()
DBSession = Annotated[AsyncSession, Depends(get_db)]


@router.post("/me/avatar", response_model=User, summary="Save profile with private photo")
@limiter.limit(lambda: f"{get_settings().rate_limit_upload}/minute", key_func=get_authenticated_user_key)
async def upload_avatar(
    request: Request,
    user_id: CurrentUserId,
    db: DBSession,
    file: Annotated[UploadFile, File()],
    display_name: Annotated[str, Form(min_length=1, max_length=100)],
) -> User:
    user = await avatars.upload_avatar(db, user_id, file=file, display_name=display_name)
    return await user_service.user_response(db, user)


@router.get("/me/avatar/{avatar_id}", summary="Download current private profile photo")
async def download_avatar(user_id: CurrentUserId, db: DBSession, avatar_id: UUID) -> Response:
    contents, content_type = await avatars.download_avatar(db, user_id, avatar_id)

    return Response(
        content=contents,
        media_type=content_type,
        headers={"Cache-Control": "private, no-store", "X-Content-Type-Options": "nosniff"},
    )


@router.get(
    "/me",
    response_model=User,
    summary="Get current user profile",
)
async def get_current_user(user_id: CurrentUserId, db: DBSession) -> User:
    """Return the authenticated user's profile information."""
    user = await user_service.get_user_profile(db, user_id)
    return await user_service.user_response(db, user)


@router.patch(
    "/me",
    response_model=User,
    summary="Update current user profile",
)
async def update_current_user(
    user_id: CurrentUserId,
    request: UpdateUserRequest,
    db: DBSession,
) -> User:
    """Update the authenticated user's profile information."""
    user = await user_service.update_user_profile(db, user_id, request)
    return await user_service.user_response(db, user)


@router.get(
    "/me/preferences",
    response_model=UserPreferences,
    summary="Get user preferences",
)
async def get_user_preferences(user_id: CurrentUserId) -> UserPreferences:
    """Return the user's application preferences."""
    return UserPreferences(
        theme="dark",
        notifications_enabled=True,
        default_shelf="Currently Reading",
        sync_wifi_only=False,
    )


@router.put(
    "/me/preferences",
    response_model=UserPreferences,
    summary="Update user preferences",
)
async def update_user_preferences(
    user_id: CurrentUserId,
    request: UserPreferences,
) -> UserPreferences:
    """Update the user's application preferences."""
    return request


@router.post(
    "/me/change-password",
    response_model=MessageResponse,
    summary="Change password",
)
@limiter.limit("5/minute")
async def change_password(
    request: Request,
    auth: RevocableAuthSession,
    payload: ChangePasswordRequest,
    db: DBSession,
) -> MessageResponse:
    """Change the user's password and revoke other sessions."""
    await user_service.change_user_password(db, auth.user_id, auth.session_id, payload)

    return MessageResponse(message="Password changed successfully")
