"""Email verification and password reset service functions."""

from __future__ import annotations

import logging
from uuid import UUID

from sqlalchemy import select
from sqlalchemy.exc import SQLAlchemyError
from sqlalchemy.ext.asyncio import AsyncSession

from papyrus.config import get_settings
from papyrus.core.exceptions import (
    NotFoundError,
    ServiceUnavailableError,
    ValidationError,
    VerificationTokenInvalidError,
    VerificationUnavailableError,
)
from papyrus.core.security import hash_password
from papyrus.models import PasswordCredential, User
from papyrus.services import email as email_service
from papyrus.services.auth._core import (
    _consume_email_action_token,
    _get_user_by_email,
    _issue_email_action_token,
    _lock_credential_owner,
    _normalize_email,
    _now,
    _password_reset_email_body,
    _password_reset_email_html,
    _revoke_credentials,
    _revoke_user_sessions,
)
from papyrus.services.auth.account_security import invalidate_password_proofs
from papyrus.services.auth.types import EMAIL_VERIFICATION_ACTION, PASSWORD_RESET_ACTION
from papyrus.services.auth.verification import (
    accepts_verification,
    cancel_verification_deliveries,
    queue_verification,
    record_verification,
    require_delivery_configuration,
)


async def change_primary_email(session: AsyncSession, user_id: UUID, email: str | None) -> User:
    """Change an existing address and invalidate its evidence and credentials atomically.

    The caller commits the transaction. Initial account creation may assign the
    address directly because it has no prior evidence or credentials to invalidate.
    """
    await _lock_credential_owner(session, user_id)
    user = await session.get(User, user_id)

    if user is None:
        raise NotFoundError("User not found")

    normalized_email = _normalize_email(email) if email is not None else None

    if user.primary_email == normalized_email:
        return user

    user.primary_email = normalized_email
    user.email_verified_at = None
    user.email_verification_source = None
    await _revoke_credentials(session, user.user_id)
    await session.flush()
    return user


async def resend_verification_email(session: AsyncSession, email: str) -> str:
    require_delivery_configuration()

    try:
        user = await session.scalar(
            select(User)
            .where(User.primary_email == _normalize_email(email))
            .with_for_update()
            .execution_options(populate_existing=True),
        )

        if user is not None:
            await queue_verification(session, user)

        await session.commit()
    except SQLAlchemyError as error:
        await session.rollback()
        raise VerificationUnavailableError() from error

    return "If the email is registered, a verification link has been sent"


async def verify_email_token(session: AsyncSession, token: str) -> str:
    try:
        email_token = await _consume_email_action_token(session, token, EMAIL_VERIFICATION_ACTION)
    except ValidationError as error:
        raise VerificationTokenInvalidError() from error

    user = await session.get(User, email_token.user_id)

    if user is None or not accepts_verification(user) or email_token.email != user.primary_email:
        await session.rollback()
        raise VerificationTokenInvalidError()

    record_verification(user, "papyrus_email")
    await cancel_verification_deliveries(session, user)
    await session.commit()
    return "Email verified successfully"


async def begin_password_reset(session: AsyncSession, email: str) -> str:
    message = "If the email is registered, a reset link has been sent"
    settings = get_settings()

    if not email_service.is_email_delivery_configured() or not settings.app_public_base_url:
        logging.getLogger(__name__).warning("Password reset delivery is not configured")
        return message

    normalized_email = _normalize_email(email)
    user = await _get_user_by_email(session, normalized_email)

    if user is None:
        return message

    token = await _issue_email_action_token(
        session,
        user.user_id,
        PASSWORD_RESET_ACTION,
        settings.password_reset_token_expire_minutes,
    )

    try:
        email_service.send_email(
            normalized_email,
            "Reset your Papyrus password",
            _password_reset_email_body(token),
            html_body=_password_reset_email_html(token, user.display_name),
        )
    except ServiceUnavailableError:
        await session.rollback()
        logging.getLogger(__name__).warning("Password reset email delivery failed")
        return message

    await session.commit()
    return message


async def reset_password(session: AsyncSession, token: str, new_password: str) -> str:
    """Restore password access during the grace period without cancelling deletion or signing in."""
    from papyrus.services.account_deletion import _lock_user

    email_token = await _consume_email_action_token(session, token, PASSWORD_RESET_ACTION)
    user = await _lock_user(session, email_token.user_id)

    credential_result = await session.execute(
        select(PasswordCredential).where(PasswordCredential.user_id == user.user_id)
    )

    credential = credential_result.scalar_one_or_none()

    if credential is None:
        credential = PasswordCredential(user_id=user.user_id, password_hash=hash_password(new_password))
        session.add(credential)
    else:
        credential.password_hash = hash_password(new_password)
        credential.password_changed_at = _now()

    await _revoke_user_sessions(session, user.user_id)
    await invalidate_password_proofs(session, user.user_id)
    await session.commit()
    return "Password has been reset successfully"
