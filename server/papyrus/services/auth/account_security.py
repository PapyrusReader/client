"""Account-scoped session visibility and revocation."""

from uuid import UUID

from sqlalchemy import select, update
from sqlalchemy.ext.asyncio import AsyncSession

from papyrus.core.exceptions import UnauthorizedError, ValidationError
from papyrus.models import AuthExchangeCode, AuthSession, EmailActionToken, PasswordCredential, TwoFactorCredential
from papyrus.schemas.security import EndSessions, SecurityStatus, SessionInfo
from papyrus.services.auth._core import _lock_credential_owner, _now
from papyrus.services.auth.types import PASSWORD_RESET_ACTION


async def lock_session(db: AsyncSession, user_id: UUID, session_id: UUID) -> None:
    """Recheck the caller after waiting for concurrent credential changes."""
    await _lock_credential_owner(db, user_id)

    active = await db.scalar(
        select(AuthSession.session_id).where(
            AuthSession.user_id == user_id,
            AuthSession.session_id == session_id,
            AuthSession.revoked_at.is_(None),
            AuthSession.expires_at > _now(),
        )
    )

    if active is None:
        raise UnauthorizedError("Session expired. Sign in again.")


async def recovery_grant(db: AsyncSession, auth: AuthSession) -> AuthExchangeCode | None:
    """Let a reader who used their last recovery code immediately replace the lost authenticator."""
    grant: AuthExchangeCode | None = await db.scalar(
        select(AuthExchangeCode).where(
            AuthExchangeCode.user_id == auth.user_id,
            AuthExchangeCode.purpose == "recovered_session",
            AuthExchangeCode.code_challenge == str(auth.session_id),
            AuthExchangeCode.expires_at > _now(),
            AuthExchangeCode.used_at.is_(None),
        )
    )

    return grant


async def security_status(db: AsyncSession, auth: AuthSession) -> SecurityStatus:
    sessions = await db.scalars(
        select(AuthSession)
        .where(
            AuthSession.user_id == auth.user_id,
            AuthSession.revoked_at.is_(None),
            AuthSession.expires_at > _now(),
        )
        .order_by(
            (AuthSession.session_id == auth.session_id).desc(),
            AuthSession.last_seen_at.desc().nulls_last(),
            AuthSession.created_at.desc(),
        )
    )

    factor = await db.get(TwoFactorCredential, auth.user_id)

    return SecurityStatus(
        has_password=await db.get(PasswordCredential, auth.user_id) is not None,
        two_factor=factor is not None,
        can_replace_after_recovery=factor is not None and await recovery_grant(db, auth) is not None,
        recovery_codes_left=len(factor.recovery_hashes) if factor else 0,
        sessions=[
            SessionInfo(
                session_id=item.session_id,
                current=item.session_id == auth.session_id,
                client_type=item.client_type,
                device_label=item.device_label,
                created_at=item.created_at,
                last_seen_at=item.last_seen_at,
            )
            for item in sessions
        ],
    )


async def revoke_others(db: AsyncSession, owner: UUID, current: UUID, target: UUID | None = None) -> None:
    query = update(AuthSession).where(
        AuthSession.user_id == owner, AuthSession.session_id != current, AuthSession.revoked_at.is_(None)
    )

    if target is not None:
        query = query.where(AuthSession.session_id == target)

    await db.execute(query.values(revoked_at=_now()))


async def end_sessions(db: AsyncSession, auth: AuthSession, request: EndSessions) -> None:
    await lock_session(db, auth.user_id, auth.session_id)

    if request.target == auth.session_id:
        raise ValidationError("Use Log out in Settings for this session.")

    target = request.target if isinstance(request.target, UUID) else None
    await revoke_others(db, auth.user_id, auth.session_id, target)
    await db.commit()


async def invalidate_proofs(db: AsyncSession, owner: UUID) -> None:
    await db.execute(
        update(AuthExchangeCode)
        .where(AuthExchangeCode.user_id == owner, AuthExchangeCode.used_at.is_(None))
        .values(used_at=_now())
    )


async def invalidate_password_proofs(session: AsyncSession, user_id: UUID) -> None:
    await invalidate_proofs(session, user_id)

    await session.execute(
        update(EmailActionToken)
        .where(
            EmailActionToken.user_id == user_id,
            EmailActionToken.action_type == PASSWORD_RESET_ACTION,
            EmailActionToken.used_at.is_(None),
        )
        .values(used_at=_now())
    )
