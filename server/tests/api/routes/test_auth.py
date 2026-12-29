"""Tests for authentication endpoints."""

from datetime import UTC, datetime, timedelta
from urllib.parse import parse_qs, urlparse
from uuid import UUID

import jwt
import pytest
from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric import rsa
from httpx import AsyncClient
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from papyrus.config import get_settings
from papyrus.core import security as security_module
from papyrus.core.exceptions import ServiceUnavailableError
from papyrus.core.rate_limit import limiter
from papyrus.core.security import generate_opaque_token, hash_opaque_token
from papyrus.models import AuthExchangeCode, EmailActionToken, User, UserIdentity, VerificationDelivery
from papyrus.services import auth as auth_service
from papyrus.services import email as email_service
from papyrus.services.auth.verification import deliver_pending_verifications, record_verification


@pytest.fixture
def configured_google(monkeypatch: pytest.MonkeyPatch) -> None:
    settings = get_settings()
    monkeypatch.setattr(settings, "google_oauth_client_id", "google-client-id")
    monkeypatch.setattr(settings, "google_oauth_client_secret", "google-client-secret")


@pytest.fixture
def unconfigured_google(monkeypatch: pytest.MonkeyPatch) -> None:
    settings = get_settings()
    monkeypatch.setattr(settings, "google_oauth_client_id", None)
    monkeypatch.setattr(settings, "google_oauth_client_secret", None)


@pytest.fixture
def configured_powersync(monkeypatch: pytest.MonkeyPatch) -> bytes:
    private_key = rsa.generate_private_key(public_exponent=65537, key_size=2048)

    private_pem = private_key.private_bytes(
        encoding=serialization.Encoding.PEM,
        format=serialization.PrivateFormat.PKCS8,
        encryption_algorithm=serialization.NoEncryption(),
    ).decode("utf-8")

    public_pem = private_key.public_key().public_bytes(
        encoding=serialization.Encoding.PEM,
        format=serialization.PublicFormat.SubjectPublicKeyInfo,
    )

    settings = get_settings()
    monkeypatch.setattr(settings, "powersync_jwt_private_key", private_pem)
    monkeypatch.setattr(settings, "powersync_jwt_private_key_file", None)
    monkeypatch.setattr(settings, "powersync_jwt_public_key", public_pem.decode("utf-8"))
    monkeypatch.setattr(settings, "powersync_jwt_public_key_file", None)
    monkeypatch.setattr(settings, "powersync_jwt_audience", "https://powersync.example.test")
    security_module._get_powersync_private_key.cache_clear()
    security_module._get_powersync_public_key.cache_clear()
    yield public_pem
    security_module._get_powersync_private_key.cache_clear()
    security_module._get_powersync_public_key.cache_clear()


@pytest.fixture
def unconfigured_powersync(monkeypatch: pytest.MonkeyPatch) -> None:
    settings = get_settings()
    monkeypatch.setattr(settings, "powersync_jwt_private_key", None)
    monkeypatch.setattr(settings, "powersync_jwt_private_key_file", None)
    monkeypatch.setattr(settings, "powersync_jwt_public_key", None)
    monkeypatch.setattr(settings, "powersync_jwt_public_key_file", None)
    monkeypatch.setattr(settings, "powersync_jwt_audience", None)
    security_module._get_powersync_private_key.cache_clear()
    security_module._get_powersync_public_key.cache_clear()
    yield
    security_module._get_powersync_private_key.cache_clear()
    security_module._get_powersync_public_key.cache_clear()


@pytest.fixture(autouse=True)
def configured_email_delivery(monkeypatch: pytest.MonkeyPatch) -> list[tuple[str, str, str, str | None]]:
    settings = get_settings()
    monkeypatch.setattr(settings, "email_delivery_enabled", True)
    monkeypatch.setattr(settings, "smtp_host", "smtp.example.test")
    monkeypatch.setattr(settings, "smtp_from_email", "noreply@example.test")
    monkeypatch.setattr(settings, "app_public_base_url", "http://papyrus.localhost:3000")
    sent_messages: list[tuple[str, str, str, str | None]] = []

    def fake_send_email(recipient: str, subject: str, body: str, *, html_body: str | None = None) -> None:
        sent_messages.append((recipient, subject, body, html_body))

    monkeypatch.setattr(email_service, "send_email", fake_send_email)
    return sent_messages


@pytest.fixture
def unconfigured_email_delivery(monkeypatch: pytest.MonkeyPatch) -> None:
    settings = get_settings()
    monkeypatch.setattr(settings, "email_delivery_enabled", False)
    monkeypatch.setattr(settings, "smtp_host", None)
    monkeypatch.setattr(settings, "smtp_from_email", None)


async def test_register_user_returns_pending_verification(client: AsyncClient):
    """Test user registration endpoint."""
    response = await client.post(
        "/v1/auth/register",
        json={
            "email": "test@example.com",
            "password": "SecureP@ss123",
            "display_name": "Test User",
            "client_type": "mobile",
        },
    )

    assert response.status_code == 201
    data = response.json()
    assert data == {
        "status": "verification_required",
        "email": "test@example.com",
        "message": "Account created. You can sign in now and verify your email later.",
        "resend_after": 60,
    }
    assert response.headers["cache-control"] == "no-store"


async def test_register_duplicate_email_returns_conflict(client: AsyncClient):
    """Test duplicate registrations are rejected."""
    payload = {
        "email": "test@example.com",
        "password": "SecureP@ss123",
        "display_name": "Test User",
    }

    first_response = await client.post("/v1/auth/register", json=payload)
    assert first_response.status_code == 201
    second_response = await client.post("/v1/auth/register", json=payload)
    assert second_response.status_code == 409


async def verify_and_login(client, db_session, email="test@example.com"):
    delivery = await db_session.scalar(
        select(VerificationDelivery).join(EmailActionToken).where(EmailActionToken.email == email)
    )
    assert (await client.post("/v1/auth/verify-email", json={"token": delivery.token})).status_code == 200
    response = await client.post("/v1/auth/login", json={"email": email, "password": "SecureP@ss123"})
    assert response.status_code == 200
    return response


async def test_login_user(client: AsyncClient, db_session: AsyncSession):
    """Test user login endpoint."""
    register_response = await client.post(
        "/v1/auth/register",
        json={
            "email": "test@example.com",
            "password": "SecureP@ss123",
            "display_name": "Test User",
        },
    )

    assert register_response.status_code == 201
    register_response = await verify_and_login(client, db_session)

    response = await client.post(
        "/v1/auth/login",
        json={
            "email": "test@example.com",
            "password": "SecureP@ss123",
            "client_type": "desktop",
        },
    )

    assert response.status_code == 200
    data = response.json()
    assert "access_token" in data
    assert "refresh_token" in data
    assert data["token_type"] == "Bearer"
    assert data["expires_in"] > 0


async def test_login_user_rejects_invalid_password(client: AsyncClient):
    """Test invalid passwords are rejected."""
    register_response = await client.post(
        "/v1/auth/register",
        json={
            "email": "test@example.com",
            "password": "SecureP@ss123",
            "display_name": "Test User",
        },
    )

    assert register_response.status_code == 201

    response = await client.post(
        "/v1/auth/login",
        json={
            "email": "test@example.com",
            "password": "WrongPassword123",
        },
    )

    assert response.status_code == 401


async def test_refresh_token_rotates_and_invalidates_previous_token(client: AsyncClient, db_session: AsyncSession):
    """Test refresh token rotation endpoint."""
    register_response = await client.post(
        "/v1/auth/register",
        json={
            "email": "test@example.com",
            "password": "SecureP@ss123",
            "display_name": "Test User",
        },
    )

    assert register_response.status_code == 201
    register_response = await verify_and_login(client, db_session)
    refresh_token = register_response.json()["refresh_token"]
    refresh_response = await client.post("/v1/auth/refresh", json={"refresh_token": refresh_token})
    assert refresh_response.status_code == 200
    rotated_refresh_token = refresh_response.json()["refresh_token"]
    assert rotated_refresh_token != refresh_token
    invalidated_response = await client.post("/v1/auth/refresh", json={"refresh_token": refresh_token})
    assert invalidated_response.status_code == 401


async def test_logout_current_session_revokes_refresh_token(client: AsyncClient, db_session: AsyncSession):
    """Test user logout revokes the current session refresh token."""
    register_response = await client.post(
        "/v1/auth/register",
        json={
            "email": "test@example.com",
            "password": "SecureP@ss123",
            "display_name": "Test User",
        },
    )

    assert register_response.status_code == 201
    register_response = await verify_and_login(client, db_session)
    auth_payload = register_response.json()

    logout_response = await client.post(
        "/v1/auth/logout",
        headers={"Authorization": f"Bearer {auth_payload['access_token']}"},
        json={"all_devices": False},
    )

    assert logout_response.status_code == 204
    refresh_response = await client.post("/v1/auth/refresh", json={"refresh_token": auth_payload["refresh_token"]})
    assert refresh_response.status_code == 401

    protected_response = await client.get(
        "/v1/users/me",
        headers={"Authorization": f"Bearer {auth_payload['access_token']}"},
    )

    assert protected_response.status_code == 401


async def test_login_is_rate_limited(client: AsyncClient):
    """Credential endpoints enforce the configured per-IP auth limit."""
    limiter._storage.reset()

    register_response = await client.post(
        "/v1/auth/register",
        json={
            "email": "rate-limit@example.com",
            "password": "SecureP@ss123",
            "display_name": "Rate Limited",
        },
    )

    assert register_response.status_code == 201

    responses = [
        await client.post(
            "/v1/auth/login",
            json={"email": "rate-limit@example.com", "password": "SecureP@ss123"},
        )
        for _ in range(6)
    ]

    assert [response.status_code for response in responses[:5]] == [200] * 5
    assert responses[5].status_code == 429


async def test_logout_all_revokes_other_sessions(client: AsyncClient, db_session: AsyncSession):
    """Test logout-all revokes all refresh-token backed sessions."""
    register_response = await client.post(
        "/v1/auth/register",
        json={
            "email": "test@example.com",
            "password": "SecureP@ss123",
            "display_name": "Test User",
        },
    )

    assert register_response.status_code == 201
    register_response = await verify_and_login(client, db_session)
    first_auth = register_response.json()

    login_response = await client.post(
        "/v1/auth/login",
        json={"email": "test@example.com", "password": "SecureP@ss123"},
    )

    assert login_response.status_code == 200
    second_auth = login_response.json()

    logout_all_response = await client.post(
        "/v1/auth/logout-all",
        headers={"Authorization": f"Bearer {first_auth['access_token']}"},
    )

    assert logout_all_response.status_code == 204
    first_refresh_response = await client.post("/v1/auth/refresh", json={"refresh_token": first_auth["refresh_token"]})

    second_refresh_response = await client.post(
        "/v1/auth/refresh", json={"refresh_token": second_auth["refresh_token"]}
    )

    assert first_refresh_response.status_code == 401
    assert second_refresh_response.status_code == 401

    first_protected_response = await client.get(
        "/v1/users/me",
        headers={"Authorization": f"Bearer {first_auth['access_token']}"},
    )

    second_protected_response = await client.get(
        "/v1/users/me",
        headers={"Authorization": f"Bearer {second_auth['access_token']}"},
    )

    assert first_protected_response.status_code == 401
    assert second_protected_response.status_code == 401


@pytest.mark.parametrize(
    ("redirect_uri", "client_type"),
    [
        ("papyrus://auth/callback", "mobile"),
        ("http://localhost:43821/auth/callback", "desktop"),
        ("https://app.example.test/auth/callback", "web"),
    ],
)
async def test_google_oauth_flow_creates_user_and_exchanges_code(
    client: AsyncClient,
    monkeypatch: pytest.MonkeyPatch,
    configured_google: None,
    redirect_uri: str,
    client_type: str,
):
    """Production redirects complete login without development host allowances."""
    settings = get_settings()
    monkeypatch.setattr(settings, "debug", False)
    monkeypatch.setattr(settings, "public_base_url", "https://api.example.test")
    monkeypatch.setattr(settings, "app_public_base_url", "https://app.example.test")
    monkeypatch.setattr(settings, "oauth_allowed_redirect_hosts", ["app.example.test"])

    monkeypatch.setattr(
        auth_service.google_oauth_client,
        "exchange_code_for_identity",
        lambda code, callback_uri: auth_service.GoogleIdentity(
            subject="google-sub-1",
            email="google_user@example.com",
            email_verified=True,
            hosted_domain="example.com",
            display_name="Google User",
            avatar_url="https://example.com/avatar.png",
        ),
    )

    start_response = await client.get(
        "/v1/auth/oauth/google/start",
        params={"redirect_uri": redirect_uri},
        follow_redirects=False,
    )

    assert start_response.status_code == 302
    start_location = start_response.headers["location"]
    assert parse_qs(urlparse(start_location).query)["redirect_uri"] == [
        "https://api.example.test/v1/auth/oauth/google/callback"
    ]

    state = parse_qs(urlparse(start_location).query)["state"][0]

    callback_response = await client.get(
        "/v1/auth/oauth/google/callback",
        params={"code": "google-auth-code", "state": state},
        follow_redirects=False,
    )

    assert callback_response.status_code == 302
    redirect_location = callback_response.headers["location"]
    assert redirect_location.split("?", 1)[0] == redirect_uri
    exchange_code = parse_qs(urlparse(redirect_location).query)["code"][0]

    exchange_response = await client.post(
        "/v1/auth/exchange-code",
        json={"code": exchange_code, "client_type": client_type},
    )

    assert exchange_response.status_code == 200
    data = exchange_response.json()
    assert data["user"]["email"] == "google_user@example.com"
    assert data["user"]["connected_providers"] == ["google"]
    assert data["user"]["display_name"] == "Google User"


async def test_google_oauth_does_not_auto_link_existing_email(
    client: AsyncClient,
    monkeypatch: pytest.MonkeyPatch,
    configured_google: None,
):
    """Test Google login does not auto-link to an existing email/password account."""
    register_response = await client.post(
        "/v1/auth/register",
        json={
            "email": "test@example.com",
            "password": "SecureP@ss123",
            "display_name": "Test User",
        },
    )

    assert register_response.status_code == 201

    monkeypatch.setattr(
        auth_service.google_oauth_client,
        "exchange_code_for_identity",
        lambda code, callback_uri: auth_service.GoogleIdentity(
            subject="google-sub-2",
            email="test@example.com",
            email_verified=True,
            display_name="Google User",
            avatar_url=None,
        ),
    )

    start_response = await client.get(
        "/v1/auth/oauth/google/start",
        params={"redirect_uri": "papyrus://auth/callback"},
        follow_redirects=False,
    )

    state = parse_qs(urlparse(start_response.headers["location"]).query)["state"][0]

    callback_response = await client.get(
        "/v1/auth/oauth/google/callback",
        params={"code": "google-auth-code", "state": state},
        follow_redirects=False,
    )

    assert callback_response.status_code == 302
    redirect_location = callback_response.headers["location"]
    assert parse_qs(urlparse(redirect_location).query)["error"][0] == "account_exists"


async def test_google_oauth_start_requires_configuration(
    client: AsyncClient,
    unconfigured_google: None,
):
    """Test Google OAuth start returns a controlled error when not configured."""
    response = await client.get(
        "/v1/auth/oauth/google/start",
        params={"redirect_uri": "papyrus://auth/callback"},
        follow_redirects=False,
    )

    assert response.status_code == 400
    assert response.json()["error"]["code"] == "VALIDATION_ERROR"


@pytest.mark.parametrize(
    "redirect_uri",
    [
        "https://evil.example.test/auth/callback",
        "http://localhost:43822/auth/callback",
        "http://localhost:43821/other",
        "http://localhost:43821/auth/callback?next=https://evil.example.test",
        "http://localhost:43821/auth/callback#fragment",
        "http://user@localhost:43821/auth/callback",
        "http://localhost.evil.example.test:43821/auth/callback",
        "http://localhost:43821@evil.example.test/auth/callback",
        "http://127.0.0.1:43821/auth/callback",
    ],
)
async def test_google_oauth_start_rejects_unallowed_redirect_uri(
    client: AsyncClient,
    monkeypatch: pytest.MonkeyPatch,
    configured_google: None,
    redirect_uri: str,
):
    """Test Google OAuth cannot redirect exchange codes to arbitrary origins."""
    settings = get_settings()
    monkeypatch.setattr(settings, "debug", False)
    monkeypatch.setattr(settings, "public_base_url", "https://api.example.test")
    monkeypatch.setattr(settings, "app_public_base_url", "https://app.example.test")
    monkeypatch.setattr(settings, "oauth_allowed_redirect_hosts", ["app.example.test"])

    response = await client.get(
        "/v1/auth/oauth/google/start",
        params={"redirect_uri": redirect_uri},
        follow_redirects=False,
    )

    assert response.status_code == 400
    assert response.json()["error"]["code"] == "VALIDATION_ERROR"


async def test_google_oauth_start_allows_configured_web_redirect_host(
    client: AsyncClient,
    monkeypatch: pytest.MonkeyPatch,
    configured_google: None,
):
    """Test configured Flutter web callback hosts are allowed."""
    settings = get_settings()
    monkeypatch.setattr(settings, "oauth_allowed_redirect_hosts", ["app.example.test"])

    response = await client.get(
        "/v1/auth/oauth/google/start",
        params={"redirect_uri": "https://app.example.test/auth/callback"},
        follow_redirects=False,
    )

    assert response.status_code == 302


async def test_google_link_flow_links_identity_to_existing_user(
    client: AsyncClient,
    auth_headers: dict[str, str],
    auth_user: dict[str, str],
    monkeypatch: pytest.MonkeyPatch,
    configured_google: None,
    db_session: AsyncSession,
):
    """Test explicit Google account linking for an authenticated user."""
    monkeypatch.setattr(
        auth_service.google_oauth_client,
        "exchange_code_for_identity",
        lambda code, callback_uri: auth_service.GoogleIdentity(
            subject="google-sub-link",
            email="linked@example.com",
            email_verified=True,
            display_name="Linked Google User",
            avatar_url="https://example.com/linked.png",
        ),
    )

    start_response = await client.post(
        "/v1/auth/link/google/start",
        headers=auth_headers,
        json={"redirect_uri": "papyrus://auth/callback"},
    )

    assert start_response.status_code == 200
    authorization_url = start_response.json()["authorization_url"]
    state = parse_qs(urlparse(authorization_url).query)["state"][0]

    callback_response = await client.get(
        "/v1/auth/oauth/google/callback",
        params={"code": "google-link-code", "state": state},
        follow_redirects=False,
    )

    assert callback_response.status_code == 302
    exchange_code = parse_qs(urlparse(callback_response.headers["location"]).query)["code"][0]

    complete_response = await client.post(
        "/v1/auth/link/google/complete",
        headers=auth_headers,
        json={"code": exchange_code},
    )

    assert complete_response.status_code == 200
    assert complete_response.json()["connected_providers"] == ["google"]

    identity_result = await db_session.execute(
        select(UserIdentity).where(UserIdentity.provider_subject == "google-sub-link")
    )

    identity = identity_result.scalar_one()
    assert str(identity.user_id) == auth_user["user_id"]


async def test_powersync_token_contains_expected_claims(
    client: AsyncClient,
    auth_headers: dict[str, str],
    auth_user: dict[str, str],
    configured_powersync: bytes,
):
    """Test PowerSync token minting."""
    response = await client.post("/v1/auth/powersync-token", headers=auth_headers)
    assert response.status_code == 200
    token = response.json()["token"]

    payload = jwt.decode(
        token,
        configured_powersync,
        algorithms=["RS256"],
        audience="https://powersync.example.test",
    )

    assert payload["sub"] == auth_user["user_id"]
    assert payload["type"] == "powersync"


async def test_powersync_jwks_returns_signing_key(
    client: AsyncClient,
    configured_powersync: bytes,
):
    """Test the PowerSync JWKS endpoint."""
    response = await client.get("/v1/auth/jwks")
    assert response.status_code == 200
    body = response.json()
    assert "keys" in body
    assert len(body["keys"]) == 1


async def test_powersync_token_requires_signing_configuration(
    client: AsyncClient,
    auth_headers: dict[str, str],
    unconfigured_powersync: None,
):
    """Test PowerSync token minting fails cleanly without signing config."""
    response = await client.post("/v1/auth/powersync-token", headers=auth_headers)
    assert response.status_code == 400
    assert response.json()["error"]["code"] == "VALIDATION_ERROR"


async def test_verify_email(client: AsyncClient, db_session: AsyncSession):
    """Test email verification endpoint."""
    user = User(display_name="Needs Verification", primary_email="verify@example.com")
    db_session.add(user)
    await db_session.flush()
    plain_token = generate_opaque_token()

    db_session.add(
        EmailActionToken(
            user_id=user.user_id,
            action_type=auth_service.EMAIL_VERIFICATION_ACTION,
            email=user.primary_email,
            token_hash=hash_opaque_token(plain_token),
            expires_at=datetime.now(UTC) + timedelta(hours=1),
        )
    )

    await db_session.commit()
    response = await client.post("/v1/auth/verify-email", json={"token": plain_token})
    assert response.status_code == 200
    assert response.json()["message"] == "Email verified successfully"


async def test_verify_email_rejects_expired_token(client: AsyncClient, db_session: AsyncSession):
    """Test email verification rejects expired tokens."""
    user = User(display_name="Needs Verification", primary_email="verify@example.com")
    db_session.add(user)
    await db_session.flush()
    plain_token = generate_opaque_token()

    db_session.add(
        EmailActionToken(
            user_id=user.user_id,
            action_type=auth_service.EMAIL_VERIFICATION_ACTION,
            email=user.primary_email,
            token_hash=hash_opaque_token(plain_token),
            expires_at=datetime.now(UTC) - timedelta(minutes=1),
        )
    )

    await db_session.commit()
    response = await client.post("/v1/auth/verify-email", json={"token": plain_token})
    assert response.status_code == 400
    assert response.json()["error"]["code"] == "VERIFICATION_TOKEN_INVALID"


async def test_resend_verification_sends_email_when_configured(
    client: AsyncClient,
    db_session: AsyncSession,
    configured_email_delivery: list[tuple[str, str, str, str | None]],
):
    """Test resend verification sends an email when SMTP is configured."""
    register_response = await client.post(
        "/v1/auth/register",
        json={
            "email": "test@example.com",
            "password": "SecureP@ss123",
            "display_name": "Test User",
        },
    )

    assert register_response.status_code == 201

    response = await client.post(
        "/v1/auth/resend-verification",
        json={"email": "test@example.com"},
    )

    assert response.status_code == 200
    assert response.json()["message"] == "If the email is registered, a verification link has been sent"
    assert configured_email_delivery == []
    assert await deliver_pending_verifications(db_session) == 1
    assert len(configured_email_delivery) == 1
    recipient, subject, body, html = configured_email_delivery[0]
    assert recipient == "test@example.com"
    assert subject == "Verify your Papyrus email address"
    url = next(line for line in body.splitlines() if "/verify-email?token=" in line)
    assert html is not None
    assert "<!doctype html>" in html
    assert "This is an automatic account notification from Papyrus." in html
    assert f'href="{url}"' in html
    assert "Verify email</a>" in html
    assert "24 hours after it was requested" in body
    assert "24 hours after it was requested" in html
    token = parse_qs(urlparse(url).query)["token"][0]
    verified = await client.post("/v1/auth/verify-email", json={"token": token})
    assert verified.status_code == 200


async def test_forgot_password_hides_account_existence_when_unconfigured(
    client: AsyncClient,
    unconfigured_email_delivery: None,
    auth_user: dict[str, str],
):
    """Test forgot password endpoint without SMTP configuration."""
    response = await client.post(
        "/v1/auth/forgot-password",
        json={"email": "user@example.com"},
    )

    assert response.status_code == 200
    unknown = await client.post("/v1/auth/forgot-password", json={"email": "missing@example.com"})
    assert unknown.status_code == 200
    assert unknown.json() == response.json() == {"message": "If the email is registered, a reset link has been sent"}


async def test_forgot_password_requires_app_public_base_url(
    client: AsyncClient,
    monkeypatch: pytest.MonkeyPatch,
    configured_email_delivery: list[tuple[str, str, str, str | None]],
):
    """Test forgot password does not send linkless email when app URL is missing."""
    register_response = await client.post(
        "/v1/auth/register",
        json={
            "email": "test@example.com",
            "password": "SecureP@ss123",
            "display_name": "Test User",
        },
    )

    assert register_response.status_code == 201
    settings = get_settings()
    monkeypatch.setattr(settings, "app_public_base_url", None)

    response = await client.post(
        "/v1/auth/forgot-password",
        json={"email": "test@example.com"},
    )

    assert response.status_code == 200
    unknown = await client.post("/v1/auth/forgot-password", json={"email": "missing@example.com"})
    assert unknown.status_code == 200
    assert unknown.json() == response.json() == {"message": "If the email is registered, a reset link has been sent"}
    assert configured_email_delivery == []


async def test_forgot_password_sends_email_when_configured(
    client: AsyncClient,
    configured_email_delivery: list[tuple[str, str, str, str | None]],
):
    """Test forgot password issues a token and sends an email when SMTP is configured."""
    register_response = await client.post(
        "/v1/auth/register",
        json={
            "email": "test@example.com",
            "password": "SecureP@ss123",
            "display_name": '<script>alert("name")</script>',
        },
    )

    assert register_response.status_code == 201

    response = await client.post(
        "/v1/auth/forgot-password",
        json={"email": "test@example.com"},
    )

    assert response.status_code == 200
    assert response.json()["message"] == "If the email is registered, a reset link has been sent"
    assert len(configured_email_delivery) == 1
    recipient, subject, body, html = configured_email_delivery[0]
    assert recipient == "test@example.com"
    assert subject == "Reset your Papyrus password"
    assert "http://papyrus.localhost:3000/reset-password?token=" in body
    assert "This link expires in 60 minutes." in body
    assert "Reset token:" not in body
    assert "/v1/auth/reset-password" not in body
    assert html is not None
    assert "Reset your password" in html
    assert "This link expires in 60 minutes and can only be used once." in html
    assert "If you didn&#x27;t request this" in html
    assert "<script>" not in html
    assert "&lt;script&gt;" in html
    reset_url = next(line for line in body.splitlines() if line.startswith("http://"))
    assert f'href="{reset_url}"' in html
    assert ">Reset password</a>" in html
    token = parse_qs(urlparse(reset_url).query)["token"][0]
    payload = {"token": token, "password": "NewSecureP@ss456"}
    assert (await client.post("/v1/auth/reset-password", json=payload)).status_code == 200
    assert (await client.post("/v1/auth/reset-password", json=payload)).status_code == 400


async def test_forgot_password_send_failure_hides_account_existence(
    client: AsyncClient,
    monkeypatch: pytest.MonkeyPatch,
):
    """SMTP failures must not identify a registered address."""
    register_response = await client.post(
        "/v1/auth/register",
        json={
            "email": "test@example.com",
            "password": "SecureP@ss123",
            "display_name": "Test User",
        },
    )

    assert register_response.status_code == 201
    settings = get_settings()
    monkeypatch.setattr(settings, "app_public_base_url", "https://example.test")
    monkeypatch.setattr(settings, "email_delivery_enabled", True)
    monkeypatch.setattr(settings, "smtp_host", "smtp.example.test")
    monkeypatch.setattr(settings, "smtp_from_email", "noreply@example.test")

    monkeypatch.setattr(
        email_service,
        "send_email",
        lambda *args, **kwargs: (_ for _ in ()).throw(ServiceUnavailableError("Email delivery failed")),
    )

    response = await client.post(
        "/v1/auth/forgot-password",
        json={"email": "test@example.com"},
    )

    assert response.status_code == 200
    assert response.json()["message"] == "If the email is registered, a reset link has been sent"


async def test_reset_password_for_unverified_account(
    client: AsyncClient,
    db_session: AsyncSession,
    configured_powersync: bytes,
):
    user = User(display_name="Resettable User", primary_email="reset@example.com")
    db_session.add(user)
    await db_session.flush()
    plain_token = generate_opaque_token()

    db_session.add(
        EmailActionToken(
            user_id=user.user_id,
            action_type=auth_service.PASSWORD_RESET_ACTION,
            token_hash=hash_opaque_token(plain_token),
            expires_at=datetime.now(UTC) + timedelta(hours=1),
        )
    )

    await db_session.commit()

    response = await client.post(
        "/v1/auth/reset-password",
        json={
            "token": plain_token,
            "password": "NewSecureP@ss123",
        },
    )

    assert response.status_code == 200
    assert response.json()["message"] == "Password has been reset successfully"

    login_response = await client.post(
        "/v1/auth/login",
        json={
            "email": "reset@example.com",
            "password": "NewSecureP@ss123",
        },
    )

    assert login_response.status_code == 200
    tokens = login_response.json()
    assert tokens["user"]["email_verified"] is False
    headers = {"Authorization": f"Bearer {tokens['access_token']}"}
    assert (await client.post("/v1/auth/powersync-token", headers=headers)).status_code == 200


async def test_reset_password_revokes_existing_access_token(
    client: AsyncClient,
    auth_headers: dict[str, str],
    auth_user: dict[str, str],
    db_session: AsyncSession,
):
    """Test password reset revokes any existing authenticated session."""
    plain_token = generate_opaque_token()

    db_session.add(
        EmailActionToken(
            user_id=UUID(auth_user["user_id"]),
            action_type=auth_service.PASSWORD_RESET_ACTION,
            token_hash=hash_opaque_token(plain_token),
            expires_at=datetime.now(UTC) + timedelta(hours=1),
        )
    )

    await db_session.commit()

    response = await client.post(
        "/v1/auth/reset-password",
        json={
            "token": plain_token,
            "password": "NewSecureP@ss123",
        },
    )

    assert response.status_code == 200
    protected_response = await client.get("/v1/users/me", headers=auth_headers)
    assert protected_response.status_code == 401


async def test_reset_password_rejects_expired_token(client: AsyncClient, db_session: AsyncSession):
    """Test password reset rejects expired tokens."""
    user = User(display_name="Resettable User", primary_email="reset@example.com")
    record_verification(user, "papyrus_email")
    db_session.add(user)
    await db_session.flush()
    plain_token = generate_opaque_token()

    db_session.add(
        EmailActionToken(
            user_id=user.user_id,
            action_type=auth_service.PASSWORD_RESET_ACTION,
            token_hash=hash_opaque_token(plain_token),
            expires_at=datetime.now(UTC) - timedelta(minutes=1),
        )
    )

    await db_session.commit()

    response = await client.post(
        "/v1/auth/reset-password",
        json={
            "token": plain_token,
            "password": "NewSecureP@ss123",
        },
    )

    assert response.status_code == 400
    assert response.json()["error"]["code"] == "VALIDATION_ERROR"


async def test_exchange_code_rejects_expired_code(client: AsyncClient, db_session: AsyncSession):
    """Test OAuth exchange rejects expired codes."""
    user = User(display_name="OAuth User", primary_email="oauth@example.com")
    db_session.add(user)
    await db_session.flush()
    plain_code = generate_opaque_token()

    db_session.add(
        AuthExchangeCode(
            code_hash=hash_opaque_token(plain_code),
            purpose="login",
            user_id=user.user_id,
            provider="google",
            redirect_uri="papyrus://auth/callback",
            expires_at=datetime.now(UTC) - timedelta(minutes=1),
        )
    )

    await db_session.commit()

    response = await client.post(
        "/v1/auth/exchange-code",
        json={"code": plain_code, "client_type": "web"},
    )

    assert response.status_code == 401
    assert response.json()["error"]["code"] == "UNAUTHORIZED"


async def test_exchange_code_rejects_reused_code(client: AsyncClient, db_session: AsyncSession):
    """Test OAuth exchange rejects a code after it has been consumed."""
    user = User(display_name="OAuth User", primary_email="oauth@example.com")
    db_session.add(user)
    await db_session.flush()
    plain_code = generate_opaque_token()

    db_session.add(
        AuthExchangeCode(
            code_hash=hash_opaque_token(plain_code),
            purpose="login",
            user_id=user.user_id,
            provider="google",
            redirect_uri="papyrus://auth/callback",
            expires_at=datetime.now(UTC) + timedelta(minutes=5),
            used_at=datetime.now(UTC),
        )
    )

    await db_session.commit()

    response = await client.post(
        "/v1/auth/exchange-code",
        json={"code": plain_code, "client_type": "web"},
    )

    assert response.status_code == 401
    assert response.json()["error"]["code"] == "UNAUTHORIZED"
