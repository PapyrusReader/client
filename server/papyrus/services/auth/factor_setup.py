"""Session-bound, expiring two-factor setup. Only the final confirmation activates a new code set."""

import asyncio
import base64
import logging
import secrets

from sqlalchemy.ext.asyncio import AsyncSession

from papyrus.core.exceptions import AppError, UnauthorizedError, ValidationError
from papyrus.core.security import decrypt_secret_payload, encrypt_secret_payload, hash_opaque_token, verify_password
from papyrus.models import AuthSession, PasswordCredential, TwoFactorCredential
from papyrus.schemas.security import Pairing, RecoverySet, StartSetup, VerifySetup
from papyrus.services import email
from papyrus.services.auth._core import _consume_exchange_code, _create_exchange_code, grant_authenticator_replacement
from papyrus.services.auth.account_security import invalidate_proofs, lock_session, recovery_grant
from papyrus.services.auth.two_factor import authenticator, is_recovery_code, verified_step, verify_factor


async def _change_complete(db: AsyncSession, auth: AuthSession, message: str) -> None:
    await invalidate_proofs(db, auth.user_id)
    recipient = auth.user.primary_email
    await db.commit()

    if recipient and email.is_email_delivery_configured():
        try:
            await asyncio.to_thread(email.send_email, recipient, "Papyrus account security", message)
        except (AppError, OSError):
            logging.getLogger(__name__).warning("Could not send security notification")


async def _ticket(db: AsyncSession, auth: AuthSession, purpose: str, **data: str) -> str:
    nonce = await _create_exchange_code(db, purpose=purpose, redirect_uri="", user_id=auth.user_id)
    ticket = encrypt_secret_payload({"nonce": nonce, "session": str(auth.session_id), **data})
    await db.commit()
    return ticket


async def _open(db: AsyncSession, auth: AuthSession, ticket: str, purpose: str) -> dict[str, str]:
    await lock_session(db, auth.user_id, auth.session_id)

    try:
        data = decrypt_secret_payload(ticket)

        if data.get("session") != str(auth.session_id):
            raise ValueError

        exchange = await _consume_exchange_code(db, data["nonce"], purpose)

        if exchange.user_id != auth.user_id:
            raise ValueError
    except (ValueError, KeyError, UnauthorizedError) as error:
        raise ValidationError("Setup expired. Start again.") from error

    return data


async def _verify_identity(db: AsyncSession, auth: AuthSession, proof: StartSetup) -> None:
    credential = await db.get(PasswordCredential, auth.user_id)

    if credential is not None:
        if not proof.password or not verify_password(proof.password, credential.password_hash):
            raise ValidationError("Incorrect password. Try again.")

        return

    await _verify_google(db, auth, proof.google_code)


async def _verify_google(db: AsyncSession, auth: AuthSession, google_code: str | None) -> None:
    try:
        exchange = await _consume_exchange_code(db, google_code or "", "google_security")
    except UnauthorizedError as error:
        raise ValidationError("Confirm your Google account again.") from error

    if exchange.user_id != auth.user_id or exchange.code_challenge != str(auth.session_id):
        raise ValidationError("Use the Google account linked to this account.")


async def _verify_for_setup(db: AsyncSession, auth: AuthSession, code: str | None) -> None:
    await verify_factor(db, auth.user_id, code)
    if code and is_recovery_code(code):
        await grant_authenticator_replacement(db, auth.user_id, auth.session_id)


async def start(db: AsyncSession, auth: AuthSession, proof: StartSetup) -> Pairing:
    await lock_session(db, auth.user_id, auth.session_id)

    if await db.get(TwoFactorCredential, auth.user_id) is None:
        await _verify_identity(db, auth, proof)
    elif proof.code is not None or await recovery_grant(db, auth) is None:
        await _verify_for_setup(db, auth, proof.code)

    key = base64.b32encode(secrets.token_bytes(20)).decode()
    account = auth.user.primary_email or str(auth.user_id)
    uri = authenticator(key).get_provisioning_uri(account, "Papyrus")
    ticket = await _ticket(db, auth, "pair_authenticator", key=key)
    return Pairing(ticket=ticket, key=key, uri=uri)


async def _new_codes(db: AsyncSession, auth: AuthSession, **data: str) -> RecoverySet:
    raw_codes = [secrets.token_hex(8) for _ in range(8)]
    codes = ["-".join(code[i : i + 4] for i in range(0, len(code), 4)) for code in raw_codes]
    hashes = ",".join(hash_opaque_token(code) for code in raw_codes)
    ticket = await _ticket(db, auth, "confirm_recovery", hashes=hashes, **data)
    return RecoverySet(ticket=ticket, codes=codes)


async def verify_setup(db: AsyncSession, auth: AuthSession, proof: VerifySetup) -> RecoverySet | None:
    data = await _open(db, auth, proof.ticket, "pair_authenticator")

    try:
        step = verified_step(data["key"], proof.code.strip().replace(" ", ""))
    except ValidationError as error:
        raise AppError("Invalid code. Try again.", code="INVALID_AUTHENTICATOR_CODE", status_code=400) from error

    credential = await db.get(TwoFactorCredential, auth.user_id)

    if credential is None:
        return await _new_codes(db, auth, key=data["key"], step=str(step))

    credential.encrypted_secret = encrypt_secret_payload({"key": data["key"]})
    credential.last_step = step
    await _change_complete(db, auth, "Your Papyrus authenticator app was changed.")
    return None


async def regenerate(db: AsyncSession, auth: AuthSession, code: str) -> RecoverySet:
    await lock_session(db, auth.user_id, auth.session_id)
    await _verify_for_setup(db, auth, code)
    return await _new_codes(db, auth)


async def confirm(db: AsyncSession, auth: AuthSession, ticket: str) -> None:
    data = await _open(db, auth, ticket, "confirm_recovery")
    credential = await db.get(TwoFactorCredential, auth.user_id)

    if credential is None:
        credential = TwoFactorCredential(
            user_id=auth.user_id,
            encrypted_secret=encrypt_secret_payload({"key": data["key"]}),
            last_step=int(data["step"]),
        )

        db.add(credential)

    credential.recovery_hashes = data["hashes"].split(",")
    await _change_complete(db, auth, "Two-factor authentication is on. A new set of recovery codes was issued.")


async def disable(db: AsyncSession, auth: AuthSession, code: str) -> None:
    await lock_session(db, auth.user_id, auth.session_id)
    credential = await verify_factor(db, auth.user_id, code)
    await db.delete(credential)
    await _change_complete(db, auth, "Two-factor authentication was turned off for your Papyrus account.")
