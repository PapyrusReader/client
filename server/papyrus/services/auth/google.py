"""Google OAuth service functions."""

from __future__ import annotations

import json
import secrets
from typing import Any
from urllib.error import HTTPError, URLError
from urllib.parse import parse_qsl, urlencode, urlsplit, urlunsplit
from urllib.request import Request, urlopen
from uuid import UUID

import jwt
from sqlalchemy import select
from sqlalchemy.exc import IntegrityError, SQLAlchemyError
from sqlalchemy.ext.asyncio import AsyncSession

from papyrus.config import get_settings
from papyrus.core.exceptions import ConflictError, ForbiddenError, ValidationError, VerificationUnavailableError
from papyrus.core.security import create_state_token, decode_state_token
from papyrus.models import User, UserIdentity
from papyrus.services.auth._core import (
    _build_redirect_uri,
    _create_exchange_code,
    _default_display_name,
    _get_active_user,
    _get_user_by_email,
    _lock_credential_owner,
    _normalize_email,
    _now,
)
from papyrus.services.auth.email_flows import change_primary_email
from papyrus.services.auth.types import GOOGLE_PROVIDER, GoogleIdentity
from papyrus.services.auth.verification import (
    cancel_verification_deliveries,
    queue_verification,
    record_verification,
)

GOOGLE_AUTHORIZATION_URL = "https://accounts.google.com/o/oauth2/v2/auth"
GOOGLE_TOKEN_URL = "https://oauth2.googleapis.com/token"
GOOGLE_JWKS_URL = "https://www.googleapis.com/oauth2/v3/certs"
DESKTOP_OAUTH_REDIRECT_URI = "http://localhost:43821/auth/callback"


class GoogleOAuthClient:
    """Google OAuth helper client."""

    def __init__(self) -> None:
        self._jwk_client = jwt.PyJWKClient(GOOGLE_JWKS_URL, cache_keys=True)

    def build_authorization_url(self, callback_uri: str, state: str) -> str:
        settings = get_settings()

        if settings.google_oauth_client_id is None:
            raise ValidationError("Google OAuth is not configured")

        query = urlencode(
            {
                "client_id": settings.google_oauth_client_id,
                "redirect_uri": callback_uri,
                "response_type": "code",
                "scope": "openid email profile",
                "state": state,
            }
        )

        return f"{GOOGLE_AUTHORIZATION_URL}?{query}"

    def exchange_code_for_identity(self, code: str, callback_uri: str) -> GoogleIdentity:
        settings = get_settings()

        if settings.google_oauth_client_id is None or settings.google_oauth_client_secret is None:
            raise ValidationError("Google OAuth is not configured")

        payload = urlencode(
            {
                "code": code,
                "client_id": settings.google_oauth_client_id,
                "client_secret": settings.google_oauth_client_secret,
                "redirect_uri": callback_uri,
                "grant_type": "authorization_code",
            }
        ).encode("utf-8")

        request = Request(
            GOOGLE_TOKEN_URL,
            data=payload,
            headers={"Content-Type": "application/x-www-form-urlencoded"},
            method="POST",
        )

        try:
            with urlopen(request, timeout=10) as response:
                token_payload = json.loads(response.read().decode("utf-8"))
        except (HTTPError, URLError) as exc:
            raise ValidationError("Google OAuth exchange failed") from exc

        id_token = token_payload.get("id_token")

        if not isinstance(id_token, str):
            raise ValidationError("Google OAuth response did not include an ID token")

        signing_key = self._jwk_client.get_signing_key_from_jwt(id_token)

        claims = jwt.decode(
            id_token,
            signing_key.key,
            algorithms=["RS256"],
            audience=settings.google_oauth_client_id,
            issuer=["accounts.google.com", "https://accounts.google.com"],
            options={"require": ["sub", "exp", "iss", "aud"]},
        )

        email = claims.get("email")

        return GoogleIdentity(
            subject=str(claims["sub"]),
            email=_normalize_email(email) if isinstance(email, str) else None,
            email_verified=claims.get("email_verified") is True,
            hosted_domain=claims.get("hd") if isinstance(claims.get("hd"), str) else None,
            display_name=str(claims["name"]) if isinstance(claims.get("name"), str) else None,
            avatar_url=str(claims["picture"]) if isinstance(claims.get("picture"), str) else None,
            nonce=claims.get("nonce"),
        )


google_oauth_client = GoogleOAuthClient()


def _configured_base_hosts() -> set[str]:
    settings = get_settings()
    hosts: set[str] = set()

    for base_url in (settings.public_base_url, settings.app_public_base_url):
        if base_url is None:
            continue

        hostname = urlsplit(base_url).hostname

        if hostname is not None:
            hosts.add(hostname.lower())

    return hosts


def _is_allowed_oauth_redirect_uri(redirect_uri: str) -> bool:
    """Allow the fixed desktop callback without opening every loopback URL."""
    if redirect_uri == DESKTOP_OAUTH_REDIRECT_URI:
        return True

    settings = get_settings()
    parsed = urlsplit(redirect_uri)
    scheme = parsed.scheme.lower()

    if scheme in settings.oauth_allowed_redirect_schemes:
        return True

    if scheme not in {"http", "https"}:
        return False

    hostname = parsed.hostname.lower() if parsed.hostname is not None else None

    if hostname is None:
        return False

    allowed_hosts = set(settings.oauth_allowed_redirect_hosts)
    allowed_hosts.update(_configured_base_hosts())

    if settings.debug:
        allowed_hosts.update({"localhost", "127.0.0.1", "test"})

    return hostname in allowed_hosts


def _validate_oauth_redirect_uri(redirect_uri: str) -> None:
    if not _is_allowed_oauth_redirect_uri(redirect_uri):
        raise ValidationError("OAuth redirect URI is not allowed")


def _build_google_state(redirect_uri: str, mode: str, user_id: UUID | None = None) -> str:
    payload: dict[str, str] = {"redirect_uri": redirect_uri, "mode": mode}

    if user_id is not None:
        payload["user_id"] = str(user_id)

    return create_state_token(payload)


def build_google_login_authorization_url(redirect_uri: str, callback_uri: str) -> str:
    _validate_oauth_redirect_uri(redirect_uri)
    state = _build_google_state(redirect_uri, mode="login")
    return google_oauth_client.build_authorization_url(callback_uri, state)


def build_google_security_url(redirect_uri: str, callback_uri: str, owner: UUID, session_id: UUID) -> str:
    _validate_oauth_redirect_uri(redirect_uri)
    challenge = secrets.token_urlsafe(32)

    state = create_state_token(
        {
            "mode": "google_security",
            "challenge": challenge,
            "redirect_uri": redirect_uri,
            "user_id": str(owner),
            "session_id": str(session_id),
        }
    )
    url = urlsplit(google_oauth_client.build_authorization_url(callback_uri, state))
    query = dict(parse_qsl(url.query))
    query.update({"prompt": "select_account consent", "nonce": challenge})
    return urlunsplit((url.scheme, url.netloc, url.path, urlencode(query), url.fragment))


def build_google_account_authorization_url(
    redirect_uri: str,
    callback_uri: str,
    challenge: str,
    expected_user_id: UUID | None = None,
) -> str:
    _validate_oauth_redirect_uri(redirect_uri)

    state = create_state_token(
        {
            "redirect_uri": redirect_uri,
            "mode": "account_deletion",
            "challenge": challenge,
            "user_id": str(expected_user_id) if expected_user_id is not None else None,
        }
    )

    url = urlsplit(google_oauth_client.build_authorization_url(callback_uri, state))
    query = dict(parse_qsl(url.query))
    query.update({"prompt": "select_account consent", "nonce": challenge})
    return urlunsplit((url.scheme, url.netloc, url.path, urlencode(query), url.fragment))


async def build_google_link_authorization_url(user_id: UUID, redirect_uri: str, callback_uri: str) -> str:
    _validate_oauth_redirect_uri(redirect_uri)

    return google_oauth_client.build_authorization_url(
        callback_uri,
        _build_google_state(redirect_uri, mode="link", user_id=user_id),
    )


def _google_is_authoritative(identity: GoogleIdentity) -> bool:
    if identity.email is None:
        return False

    return identity.email.endswith("@gmail.com") or (
        identity.email_verified and bool(identity.hosted_domain and identity.hosted_domain.strip())
    )


async def _resolve_google_login_user(session: AsyncSession, identity: GoogleIdentity) -> tuple[User | None, str | None]:
    if identity.email is not None:
        identity.email = _normalize_email(identity.email)

    existing_identity = await session.scalar(
        select(UserIdentity).where(
            UserIdentity.provider == GOOGLE_PROVIDER,
            UserIdentity.provider_subject == identity.subject,
        ),
    )

    new_account = existing_identity is None

    if existing_identity is not None:
        await _lock_credential_owner(session, existing_identity.user_id)
        user = await session.get(User, existing_identity.user_id)

        if user is None or (user.disabled_at is not None and user.deletion_due_at is None):
            return None, "account_disabled"

        if user.deletion_due_at is not None and user.deletion_due_at <= _now():
            return None, "account_disabled"

        if user.primary_email is None:
            if identity.email is None:
                return None, "email_required"

            if await _get_user_by_email(session, identity.email) is not None:
                return None, "account_exists"

            user = await change_primary_email(session, user.user_id, identity.email)

        existing_identity.last_used_at = _now()
        existing_identity.email_at_provider = identity.email
        existing_identity.email_verified_at_provider = _now() if identity.email_verified else None
        existing_identity.hosted_domain = identity.hosted_domain
    else:
        if identity.email is None:
            return None, "email_required"

        if await _get_user_by_email(session, identity.email) is not None:
            return None, "account_exists"

        user = User(
            display_name=_default_display_name(identity, identity.email),
            avatar_url=identity.avatar_url,
            primary_email=identity.email,
        )

        session.add(user)
        await session.flush()

        session.add(
            UserIdentity(
                user_id=user.user_id,
                provider=GOOGLE_PROVIDER,
                provider_subject=identity.subject,
                email_at_provider=identity.email,
                email_verified_at_provider=_now() if identity.email_verified else None,
                hosted_domain=identity.hosted_domain,
                last_used_at=_now(),
            ),
        )

    if identity.email == user.primary_email and _google_is_authoritative(identity) and not user.email_verified:
        record_verification(user, "google")
        await cancel_verification_deliveries(session, user)

    if not user.email_verified:
        queued = await queue_verification(session, user)

        if new_account and not queued:
            raise VerificationUnavailableError()

    await session.flush()
    return user, None


async def _confirm_google_identity(
    session: AsyncSession,
    identity: GoogleIdentity,
    state: dict[str, Any],
) -> str:
    redirect_uri = state["redirect_uri"]
    security = state["mode"] == "google_security"
    challenge = state.get("challenge")

    if not isinstance(challenge, str) or identity.nonce != challenge:
        raise ValidationError("Google authorization does not match this request")

    linked_account = select(UserIdentity.user_id).where(
        UserIdentity.provider == GOOGLE_PROVIDER,
        UserIdentity.provider_subject == identity.subject,
    )

    if (expected_user_id := state.get("user_id")) is not None:
        linked_account = linked_account.where(UserIdentity.user_id == UUID(expected_user_id))

    user_id = await session.scalar(linked_account)

    if user_id is None:
        return _build_redirect_uri(redirect_uri, {"error": "Use the Google account linked to your Papyrus account"})

    from papyrus.services.account_deletion import GOOGLE_HANDOFF_PURPOSE, _lock_user

    await _lock_user(session, user_id)

    exchange_code = await _create_exchange_code(
        session,
        purpose="google_security" if security else GOOGLE_HANDOFF_PURPOSE,
        redirect_uri=redirect_uri,
        user_id=user_id,
        code_challenge=state["session_id"] if security else challenge,
    )

    await session.commit()
    return _build_redirect_uri(redirect_uri, {"code": exchange_code})


async def handle_google_callback(
    session: AsyncSession,
    *,
    callback_uri: str,
    code: str | None,
    state_token: str | None,
    error: str | None,
) -> str:
    state = decode_state_token(state_token or "")

    if state is None:
        raise ValidationError("OAuth state is invalid or expired")

    redirect_uri = state["redirect_uri"]

    if error is not None:
        return _build_redirect_uri(redirect_uri, {"error": error})

    if code is None:
        return _build_redirect_uri(redirect_uri, {"error": "missing_code"})

    identity = google_oauth_client.exchange_code_for_identity(code, callback_uri)
    mode = state.get("mode")

    if mode in ("account_deletion", "google_security"):
        return await _confirm_google_identity(session, identity, state)

    if mode == "login":
        try:
            user, callback_error = await _resolve_google_login_user(session, identity)

            if callback_error is not None or user is None:
                await session.rollback()
                return _build_redirect_uri(redirect_uri, {"error": callback_error or "oauth_failed"})

            purpose = "login" if user.email_verified else "login_pending_verification"

            exchange_code = await _create_exchange_code(
                session,
                purpose=purpose,
                redirect_uri=redirect_uri,
                user_id=user.user_id,
            )

            await session.commit()
        except IntegrityError:
            await session.rollback()
            return _build_redirect_uri(redirect_uri, {"error": "account_exists"})
        except (VerificationUnavailableError, SQLAlchemyError):
            await session.rollback()
            return _build_redirect_uri(redirect_uri, {"error": "verification_unavailable"})

        return _build_redirect_uri(redirect_uri, {"code": exchange_code})

    if mode == "link":
        raw_user_id = state.get("user_id")

        if raw_user_id is None:
            raise ValidationError("OAuth state is missing link context")

        exchange_code = await _create_exchange_code(
            session,
            purpose="link_google",
            redirect_uri=redirect_uri,
            user_id=UUID(raw_user_id),
            provider=GOOGLE_PROVIDER,
            provider_subject=identity.subject,
            email_at_provider=identity.email,
            hosted_domain=identity.hosted_domain,
            email_verified_at_provider=_now() if identity.email_verified else None,
            display_name=identity.display_name,
            avatar_url=identity.avatar_url,
        )

        await session.commit()
        return _build_redirect_uri(redirect_uri, {"code": exchange_code})

    raise ValidationError("OAuth flow mode is not supported")


async def complete_google_link(session: AsyncSession, user_id: UUID, code: str) -> User:
    from papyrus.services.auth._core import _consume_exchange_code

    exchange_code = await _consume_exchange_code(session, code, purpose="link_google")

    if exchange_code.user_id != user_id:
        raise ForbiddenError("Exchange code does not belong to the authenticated user")

    if exchange_code.provider_subject is None:
        raise ValidationError("Exchange code is missing provider identity details")

    user = await _get_active_user(session, user_id)

    identity_result = await session.execute(
        select(UserIdentity).where(
            UserIdentity.provider == GOOGLE_PROVIDER,
            UserIdentity.provider_subject == exchange_code.provider_subject,
        )
    )

    existing_identity = identity_result.scalar_one_or_none()

    if existing_identity is not None:
        if existing_identity.user_id == user_id:
            return user

        raise ConflictError("This Google account is already linked to another user")

    session.add(
        UserIdentity(
            user_id=user.user_id,
            provider=GOOGLE_PROVIDER,
            provider_subject=exchange_code.provider_subject,
            email_at_provider=exchange_code.email_at_provider,
            hosted_domain=exchange_code.hosted_domain,
            email_verified_at_provider=exchange_code.email_verified_at_provider,
            last_used_at=_now(),
        )
    )

    if user.primary_email is None and exchange_code.email_at_provider is not None:
        user = await change_primary_email(session, user.user_id, exchange_code.email_at_provider)

    if user.avatar_url is None and exchange_code.avatar_url is not None:
        user.avatar_url = exchange_code.avatar_url

    await session.commit()
    await session.refresh(user)
    return user
