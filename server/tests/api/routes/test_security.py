"""Account security flows across existing and newly issued sessions."""

from datetime import UTC, datetime
from urllib.parse import parse_qs, urlsplit
from uuid import UUID

import pytest
from httpx import AsyncClient
from sqlalchemy import delete
from sqlalchemy.ext.asyncio import AsyncSession

from papyrus.config import get_settings
from papyrus.core.security import encrypt_secret_payload, hash_opaque_token
from papyrus.models import PasswordCredential, TwoFactorCredential, UserIdentity
from papyrus.services import auth
from papyrus.services.auth.two_factor import authenticator


async def test_enrollment_and_login(
    client: AsyncClient, auth_headers: dict[str, str], auth_user: dict[str, str]
) -> None:
    base = "/v1/auth/two-factor"
    credentials = {"password": auth_user["password"], "email": "user@example.com"}
    pair = await client.post(f"{base}/start", headers=auth_headers, json=credentials)
    assert pair.status_code == 200
    key = pair.json()["key"]
    assert key in pair.json()["uri"]
    rejected = await client.post(
        f"{base}/verify", headers=auth_headers, json={"ticket": pair.json()["ticket"], "code": "12345"}
    )
    assert rejected.status_code == 400
    assert rejected.json()["error"]["code"] == "INVALID_AUTHENTICATOR_CODE"

    code = authenticator(key).generate(int(datetime.now(UTC).timestamp())).decode()
    proof = {"ticket": pair.json()["ticket"], "code": code}

    verify = await client.post(f"{base}/verify", headers=auth_headers, json=proof)
    assert verify.status_code == 200
    assert not (await client.get("/v1/auth/security", headers=auth_headers)).json()["two_factor"]
    ticket = {"ticket": verify.json()["ticket"]}
    codes = verify.json()["codes"]
    confirmed = await client.post(f"{base}/confirm", headers=auth_headers, json=ticket)
    assert confirmed.status_code == 200
    assert (await client.post(f"{base}/confirm", headers=auth_headers, json=ticket)).status_code == 400
    assert (await client.post(f"{base}/disable", headers=auth_headers, json={"code": code})).status_code == 400

    login = await client.post("/v1/auth/login", json=credentials)
    assert login.status_code == 403
    assert "access_token" not in login.json()
    challenge = login.json()["error"]["details"]["challenge"]
    for invalid, reason in [(code, "INVALID_AUTHENTICATOR_CODE"), ("unused", "INVALID_RECOVERY_CODE")]:
        rejected = await client.post(f"{base}/login", json={"challenge": challenge, "code": invalid})
        assert rejected.status_code == 400
        assert rejected.json()["error"]["code"] == reason

    response = await client.post(f"{base}/login", json={"challenge": challenge, "code": codes[0]})
    assert response.status_code == 200
    recovered = {"Authorization": f"Bearer {response.json()['access_token']}"}
    assert (await client.post(f"{base}/start", headers=auth_headers, json={})).status_code == 400
    assert (await client.post(f"{base}/start", headers=recovered, json={})).status_code == 200
    retry = await client.post(f"{base}/start", headers=recovered, json={})
    assert retry.status_code == 200
    replacement = authenticator(retry.json()["key"]).generate(int(datetime.now(UTC).timestamp())).decode()
    replaced = await client.post(
        f"{base}/verify", headers=recovered, json={"ticket": retry.json()["ticket"], "code": replacement}
    )
    assert replaced.status_code == 200
    assert (await client.post(f"{base}/start", headers=recovered, json={})).status_code == 400
    assert (await client.post(f"{base}/login", json={"challenge": challenge, "code": codes[1]})).status_code == 401
    assert (await client.post(f"{base}/disable", headers=auth_headers, json={"code": codes[0]})).status_code == 400
    assert (await client.post(f"{base}/disable", headers=auth_headers, json={"code": codes[1]})).status_code == 200


@pytest.mark.parametrize("action", ["start", "regenerate"])
async def test_last_recovery_code_can_resume_setup(
    client: AsyncClient, auth_user: dict[str, str], db_session: AsyncSession, action: str
) -> None:
    code = "1234-5678-abcd-efab"
    db_session.add(
        TwoFactorCredential(
            user_id=UUID(auth_user["user_id"]),
            encrypted_secret=encrypt_secret_payload({"key": "JBSWY3DPEHPK3PXP"}),
            recovery_hashes=[hash_opaque_token(code.replace("-", ""))],
            last_step=-1,
        )
    )
    await db_session.commit()
    preview = await client.post(
        "/v1/account-deletion/password", json={"email": "user@example.com", "password": auth_user["password"]}
    )
    scheduled = await client.post(
        "/v1/account-deletion/schedule",
        json={"authorization_token": preview.json()["authorization_token"], "code": code},
    )
    assert scheduled.status_code == 400
    headers = {"Authorization": f"Bearer {auth_user['access_token']}"}
    base = "/v1/auth/two-factor"
    response = await client.post(f"{base}/{action}", headers=headers, json={"code": code})
    assert response.status_code == 200
    assert (await client.post(f"{base}/start", headers=headers, json={})).status_code == 200
    assert (await client.post(f"{base}/start", headers=headers, json={"code": code})).status_code == 400


async def test_remote_logout(client: AsyncClient, auth_headers: dict[str, str], auth_user: dict[str, str]) -> None:
    for label in ("flutter-web", "flutter-android"):
        login = await client.post(
            "/v1/auth/login",
            json={"email": "user@example.com", "password": auth_user["password"], "device_label": label},
        )
        assert login.status_code == 200

    status = (await client.get("/v1/auth/security", headers=auth_headers)).json()
    current, other, remaining = status["sessions"]
    assert current["current"]
    assert current["session_id"] == auth_user["session_id"]
    assert "refresh_token_hash" not in current
    url = "/v1/auth/sessions/revoke"
    assert (await client.post(url, headers=auth_headers, json={"target": current["session_id"]})).status_code == 400
    assert (await client.post(url, headers=auth_headers, json={"target": other["session_id"]})).status_code == 200
    assert (await client.get("/v1/auth/security", headers=auth_headers)).json()["sessions"] == [current, remaining]
    assert (await client.post(url, headers=auth_headers, json={"target": "others"})).status_code == 200
    assert (await client.get("/v1/auth/security", headers=auth_headers)).json()["sessions"] == [current]


async def test_google_only_pairing_and_login(
    client: AsyncClient,
    auth_user: dict[str, str],
    db_session: AsyncSession,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    monkeypatch.setattr(get_settings(), "google_oauth_client_id", "test-client")
    auth_headers = {"Authorization": f"Bearer {auth_user['access_token']}"}
    owner = UUID(auth_user["user_id"])
    db_session.add(UserIdentity(user_id=owner, provider="google", provider_subject="linked"))
    await db_session.execute(delete(PasswordCredential).where(PasswordCredential.user_id == owner))
    await db_session.commit()
    assert not (await client.get("/v1/auth/security", headers=auth_headers)).json()["has_password"]
    redirect = "papyrus://auth/callback"
    start = await client.post("/v1/auth/two-factor/google", headers=auth_headers, json={"redirect_uri": redirect})
    query = parse_qs(urlsplit(start.json()["authorization_url"]).query)

    monkeypatch.setattr(
        auth.google_oauth_client,
        "exchange_code_for_identity",
        lambda *_: auth.GoogleIdentity(
            subject="linked",
            email="user@example.com",
            email_verified=True,
            display_name=None,
            avatar_url=None,
            nonce=query["nonce"][0],
        ),
    )

    callback = await client.get("/v1/auth/oauth/google/callback", params={"state": query["state"][0], "code": "test"})
    proof = parse_qs(urlsplit(callback.headers["location"]).query)["code"][0]
    pairing = await client.post("/v1/auth/two-factor/start", headers=auth_headers, json={"google_code": proof})
    assert pairing.status_code == 200
    code = authenticator(pairing.json()["key"]).generate(int(datetime.now(UTC).timestamp())).decode()

    verified = await client.post(
        "/v1/auth/two-factor/verify", headers=auth_headers, json={"ticket": pairing.json()["ticket"], "code": code}
    )
    confirmed = await client.post(
        "/v1/auth/two-factor/confirm", headers=auth_headers, json={"ticket": verified.json()["ticket"]}
    )
    assert confirmed.status_code == 200

    login = await client.get("/v1/auth/oauth/google/start", params={"redirect_uri": redirect})
    state = parse_qs(urlsplit(login.headers["location"]).query)["state"][0]
    callback = await client.get("/v1/auth/oauth/google/callback", params={"state": state, "code": "test"})
    handoff = parse_qs(urlsplit(callback.headers["location"]).query)["code"][0]
    response = await client.post("/v1/auth/exchange-code", json={"code": handoff})
    assert response.status_code == 403
    assert response.json()["error"]["code"] == "TWO_FACTOR_REQUIRED"
