"""User service layer."""

from __future__ import annotations

from datetime import UTC, datetime
from uuid import UUID

from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from papyrus.core.exceptions import AppError, ForbiddenError, NotFoundError, ValidationError
from papyrus.core.security import hash_password, verify_password
from papyrus.models import PasswordCredential, User, UserIdentity
from papyrus.schemas.auth import ChangePasswordRequest
from papyrus.schemas.user import UpdateUserRequest
from papyrus.schemas.user import User as UserResponse
from papyrus.services import avatars
from papyrus.services.auth._core import grant_authenticator_replacement
from papyrus.services.auth.account_security import invalidate_password_proofs, lock_session, revoke_others
from papyrus.services.auth.two_factor import require_factor


def _now() -> datetime:
    return datetime.now(UTC)


async def _get_active_user(session: AsyncSession, user_id: UUID) -> User:
    user = await session.get(User, user_id)

    if user is None:
        raise NotFoundError("User not found")

    if user.disabled_at is not None:
        raise ForbiddenError("User account is disabled")

    return user


async def get_user_profile(session: AsyncSession, user_id: UUID) -> User:
    return await _get_active_user(session, user_id)


async def update_user_profile(session: AsyncSession, user_id: UUID, request: UpdateUserRequest) -> User:
    user = await avatars.lock_user(session, user_id)
    previous_avatar = user.avatar_url

    if request.avatar_url is not None:
        avatar_url = str(request.avatar_url)

        if avatar_url.startswith(avatars.AVATAR_PREFIX) and avatar_url != previous_avatar:
            raise ValidationError("Upload a photo before using it in your profile")

        user.avatar_url = avatar_url or None

    if request.display_name is not None:
        user.display_name = request.display_name

    await session.commit()

    if user.avatar_url != previous_avatar:
        avatars.delete_previous_avatar(user_id, previous_avatar)

    await session.refresh(user)
    return user


async def change_user_password(
    session: AsyncSession,
    user_id: UUID,
    session_id: UUID,
    request: ChangePasswordRequest,
) -> None:
    await lock_session(session, user_id, session_id)
    user = await _get_active_user(session, user_id)
    credential = await session.get(PasswordCredential, user.user_id)

    if credential is None:
        raise ValidationError("Password authentication is not enabled for this user")

    if not verify_password(request.current_password, credential.password_hash):
        raise AppError("Incorrect password. Try again.", code="INCORRECT_PASSWORD", status_code=400)

    recovered = await require_factor(session, user_id, request.code)
    credential.password_hash = hash_password(request.new_password)
    credential.password_changed_at = _now()
    await revoke_others(session, user_id, session_id)
    await invalidate_password_proofs(session, user_id)
    if recovered:
        await grant_authenticator_replacement(session, user_id, session_id)

    await session.commit()


async def user_response(session: AsyncSession, user: User) -> UserResponse:
    providers = await session.scalars(select(UserIdentity.provider).where(UserIdentity.user_id == user.user_id))
    response = UserResponse.model_validate(user)
    response.connected_providers = sorted(set(providers))
    return response
