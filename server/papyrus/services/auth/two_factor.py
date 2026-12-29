"""Authenticator sign-in and single-use recovery codes."""

import base64
from uuid import UUID

from cryptography.hazmat.primitives.hashes import SHA1
from cryptography.hazmat.primitives.twofactor import InvalidToken
from cryptography.hazmat.primitives.twofactor.totp import TOTP
from sqlalchemy.ext.asyncio import AsyncSession

from papyrus.core.exceptions import AppError, UnauthorizedError, ValidationError
from papyrus.core.security import decrypt_secret_payload, hash_opaque_token
from papyrus.models import TwoFactorCredential
from papyrus.schemas.security import LoginProof
from papyrus.services.auth._core import (
    _consume_exchange_code,
    _create_exchange_code,
    _create_session_for_user,
    _get_active_user,
    _now,
)
from papyrus.services.auth.types import AuthResult, SessionClient

PERIOD = 30


def authenticator(key: str) -> TOTP:
    return TOTP(base64.b32decode(key), 6, SHA1(), PERIOD)


def verified_step(key: str, code: str, last_step: int = -1) -> int:
    totp = authenticator(key)
    current = int(_now().timestamp()) // PERIOD

    for step in (current, current - 1, current + 1):
        if step <= last_step:
            continue

        try:
            totp.verify(code.encode(), step * PERIOD)
        except InvalidToken:
            continue

        return step

    raise AppError("Enter a new code from your authenticator app.", code="INVALID_AUTHENTICATOR_CODE", status_code=400)


def is_recovery_code(code: str) -> bool:
    value = code.strip().replace(" ", "")
    return len(value) != 6 or not value.isdigit()


async def verify_factor(db: AsyncSession, user_id: UUID, code: str | None) -> TwoFactorCredential:
    """The owner lock serializes code use. A rollback preserves the code on failure."""
    credential = await db.get(TwoFactorCredential, user_id)

    if credential is None:
        raise ValidationError("Two-factor authentication is off.")

    value = (code or "").strip().replace(" ", "")

    if not is_recovery_code(value):
        key = decrypt_secret_payload(credential.encrypted_secret)["key"]
        credential.last_step = verified_step(key, value, credential.last_step)
        return credential

    digest = hash_opaque_token(value.lower().replace("-", ""))

    if digest not in credential.recovery_hashes:
        raise AppError(
            "Enter a valid authenticator or unused recovery code.", code="INVALID_RECOVERY_CODE", status_code=400
        )

    credential.recovery_hashes = [item for item in credential.recovery_hashes if item != digest]
    return credential


async def require_factor(db: AsyncSession, user_id: UUID, code: str | None) -> bool:
    """Verify enrolled accounts and report whether a recovery code was consumed."""
    if await db.get(TwoFactorCredential, user_id) is None:
        return False

    await verify_factor(db, user_id, code)
    return bool(code and is_recovery_code(code))


async def challenge_login(db: AsyncSession, user_id: UUID) -> None:
    if await db.get(TwoFactorCredential, user_id) is None:
        return

    challenge = await _create_exchange_code(db, purpose="two_factor_login", redirect_uri="", user_id=user_id)
    await db.commit()

    raise AppError(
        "Enter your authenticator code.",
        code="TWO_FACTOR_REQUIRED",
        status_code=403,
        details={"challenge": challenge},
    )


async def complete_login(db: AsyncSession, proof: LoginProof, user_agent: str | None) -> AuthResult:
    exchange = await _consume_exchange_code(db, proof.challenge, "two_factor_login")

    if exchange.user_id is None:
        raise UnauthorizedError("Sign in again.")

    user = await _get_active_user(db, exchange.user_id)
    await verify_factor(db, user.user_id, proof.code)
    result = await _create_session_for_user(
        db,
        user,
        SessionClient(proof.client_type, proof.device_label, user_agent),
        recovered=is_recovery_code(proof.code),
    )
    await db.commit()
    return result
