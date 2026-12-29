"""Account security and authenticator enrollment."""

from typing import Annotated

from fastapi import APIRouter, Depends, Request
from sqlalchemy.ext.asyncio import AsyncSession

from papyrus.api.deps import RevocableAuthSession
from papyrus.api.routes.auth import _auth_rate_limit, _auth_tokens_response, _public_callback_url
from papyrus.core.database import get_db
from papyrus.core.rate_limit import limiter
from papyrus.schemas.auth import AuthorizationUrlResponse, AuthTokens, OAuthStartRequest
from papyrus.schemas.common import MessageResponse
from papyrus.schemas.security import (
    EndSessions,
    FactorProof,
    LoginProof,
    Pairing,
    PendingSetup,
    RecoverySet,
    SecurityStatus,
    StartSetup,
    VerifySetup,
)
from papyrus.services.auth import account_security, factor_setup, two_factor
from papyrus.services.auth.google import build_google_security_url

router = APIRouter()
DBSession = Annotated[AsyncSession, Depends(get_db)]


@router.get("/security")
async def security_status(db: DBSession, auth: RevocableAuthSession) -> SecurityStatus:
    return await account_security.security_status(db, auth)


@router.post("/sessions/revoke")
async def revoke_sessions(db: DBSession, auth: RevocableAuthSession, payload: EndSessions) -> MessageResponse:
    await account_security.end_sessions(db, auth, payload)
    return MessageResponse(message="Logged out")


@router.post("/two-factor/login")
@limiter.limit(_auth_rate_limit)
async def verify_login(request: Request, db: DBSession, payload: LoginProof) -> AuthTokens:
    result = await two_factor.complete_login(db, payload, request.headers.get("user-agent"))
    return await _auth_tokens_response(db, result)


@router.post("/two-factor/google")
@limiter.limit(_auth_rate_limit)
async def confirm_google(
    request: Request, auth: RevocableAuthSession, payload: OAuthStartRequest
) -> AuthorizationUrlResponse:
    url = build_google_security_url(
        payload.redirect_uri,
        _public_callback_url(request, "google_oauth_callback"),
        auth.user_id,
        auth.session_id,
    )
    return AuthorizationUrlResponse(authorization_url=url)


@router.post("/two-factor/start")
@limiter.limit(_auth_rate_limit)
async def start(request: Request, db: DBSession, auth: RevocableAuthSession, payload: StartSetup) -> Pairing:
    return await factor_setup.start(db, auth, payload)


@router.post("/two-factor/verify")
@limiter.limit(_auth_rate_limit)
async def verify(
    request: Request, db: DBSession, auth: RevocableAuthSession, payload: VerifySetup
) -> RecoverySet | MessageResponse:
    codes = await factor_setup.verify_setup(db, auth, payload)
    return codes or MessageResponse(message="Authenticator changed")


@router.post("/two-factor/regenerate")
@limiter.limit(_auth_rate_limit)
async def regenerate(request: Request, db: DBSession, auth: RevocableAuthSession, payload: FactorProof) -> RecoverySet:
    return await factor_setup.regenerate(db, auth, payload.code)


@router.post("/two-factor/confirm")
async def confirm(db: DBSession, auth: RevocableAuthSession, payload: PendingSetup) -> MessageResponse:
    await factor_setup.confirm(db, auth, payload.ticket)
    return MessageResponse(message="Recovery codes saved")


@router.post("/two-factor/disable")
@limiter.limit(_auth_rate_limit)
async def disable(request: Request, db: DBSession, auth: RevocableAuthSession, payload: FactorProof) -> MessageResponse:
    await factor_setup.disable(db, auth, payload.code)
    return MessageResponse(message="Two-factor authentication turned off")
