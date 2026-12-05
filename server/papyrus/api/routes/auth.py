"""Authentication routes."""

from __future__ import annotations

from typing import Annotated
from urllib.parse import urlsplit, urlunsplit

from fastapi import APIRouter, Depends, Query, Request, Response, status
from fastapi.responses import RedirectResponse
from sqlalchemy.ext.asyncio import AsyncSession

from papyrus.api.deps import CurrentUserId, RevocableAuthSession, VerifiedAuthSession
from papyrus.config import get_settings
from papyrus.core.database import get_db
from papyrus.core.rate_limit import limiter
from papyrus.schemas.auth import (
    AuthorizationUrlResponse,
    AuthTokens,
    ForgotPasswordRequest,
    LoginRequest,
    LogoutRequest,
    OAuthExchangeRequest,
    OAuthLinkCompleteRequest,
    OAuthStartRequest,
    PendingVerificationResponse,
    PowerSyncTokenResponse,
    RefreshTokenRequest,
    RegisterRequest,
    ResendVerificationRequest,
    ResendVerificationResponse,
    ResetPasswordRequest,
    VerifyEmailRequest,
)
from papyrus.schemas.common import Error, MessageResponse
from papyrus.schemas.user import User
from papyrus.services import auth as auth_service
from papyrus.services.users import user_response

router = APIRouter(
    responses={
        400: {"model": Error, "description": "Invalid request or VERIFICATION_TOKEN_INVALID."},
        401: {"model": Error, "description": "Invalid, expired or revoked credentials."},
        403: {"model": Error, "description": "Account disabled or access to the requested action denied."},
        429: {"model": Error, "description": "RATE_LIMIT_EXCEEDED with Retry-After and details.retry_after seconds."},
        503: {
            "model": Error,
            "description": "VERIFICATION_UNAVAILABLE with Retry-After: 60. Retry sign-in or resend after an uncertain registration outcome.",
        },
    },
)
DBSession = Annotated[AsyncSession, Depends(get_db)]


def _auth_rate_limit() -> str:
    return f"{min(5, get_settings().rate_limit_auth)}/minute"


async def _auth_tokens_response(db: AsyncSession, result: auth_service.AuthResult) -> AuthTokens:
    return AuthTokens(
        access_token=result.access_token,
        refresh_token=result.refresh_token,
        token_type="Bearer",
        expires_in=result.expires_in,
        user=await user_response(db, result.user),
    )


def _public_callback_url(request: Request, route_name: str) -> str:
    route_url = str(request.url_for(route_name))
    public_base_url = get_settings().public_base_url

    if public_base_url is None:
        return route_url

    route_parts = urlsplit(route_url)
    public_parts = urlsplit(public_base_url.rstrip("/"))

    return urlunsplit(
        (
            public_parts.scheme,
            public_parts.netloc,
            route_parts.path,
            route_parts.query,
            route_parts.fragment,
        )
    )


@router.post(
    "/register",
    response_model=PendingVerificationResponse,
    status_code=status.HTTP_201_CREATED,
    summary="Register a new user account",
)
@limiter.limit(_auth_rate_limit)
async def register_user(
    request: Request,
    payload: RegisterRequest,
    db: DBSession,
) -> PendingVerificationResponse:
    """Create a new user account with email and password."""
    return await auth_service.register_user(db, payload, request.headers.get("user-agent"))


@router.post(
    "/login",
    response_model=AuthTokens,
    summary="Login with email and password",
)
@limiter.limit(_auth_rate_limit)
async def login_user(
    request: Request,
    payload: LoginRequest,
    db: DBSession,
) -> AuthTokens:
    """Sign in with a valid password even when the primary email is awaiting verification."""
    result = await auth_service.login_user(db, payload, request.headers.get("user-agent"))
    return await _auth_tokens_response(db, result)


@router.get(
    "/oauth/google/start",
    summary="Start Google OAuth login flow",
)
@limiter.limit(_auth_rate_limit)
async def google_oauth_start(
    request: Request,
    redirect_uri: str = Query(..., description="App callback URI for the browser flow"),
) -> RedirectResponse:
    """Redirect the user to Google for login."""
    authorization_url = auth_service.build_google_login_authorization_url(
        redirect_uri=redirect_uri,
        callback_uri=_public_callback_url(request, "google_oauth_callback"),
    )

    return RedirectResponse(url=authorization_url, status_code=status.HTTP_302_FOUND)


@router.get(
    "/oauth/google/callback",
    name="google_oauth_callback",
    summary="Complete the Google OAuth browser callback",
)
@limiter.limit(_auth_rate_limit)
async def google_oauth_callback(
    request: Request,
    db: DBSession,
    code: str | None = Query(default=None),
    state: str | None = Query(default=None),
    error: str | None = Query(default=None),
) -> RedirectResponse:
    """Handle the Google OAuth callback and redirect back to the app."""
    redirect_url = await auth_service.handle_google_callback(
        db,
        callback_uri=_public_callback_url(request, "google_oauth_callback"),
        code=code,
        state_token=state,
        error=error,
    )

    return RedirectResponse(url=redirect_url, status_code=status.HTTP_302_FOUND)


@router.post(
    "/exchange-code",
    response_model=AuthTokens,
    summary="Exchange an OAuth browser code for Papyrus tokens",
    responses={
        403: {
            "model": Error,
            "description": "Account disabled or EMAIL_VERIFICATION_REQUIRED with email and resend_after.",
        },
    },
)
@limiter.limit(_auth_rate_limit)
async def exchange_code(
    request: Request,
    payload: OAuthExchangeRequest,
    db: DBSession,
) -> AuthTokens:
    """Exchange a one-time OAuth handoff code for Papyrus tokens."""
    result = await auth_service.exchange_login_code(db, payload, request.headers.get("user-agent"))
    return await _auth_tokens_response(db, result)


@router.post(
    "/refresh",
    response_model=AuthTokens,
    summary="Refresh access token",
)
@limiter.limit(_auth_rate_limit)
async def refresh_token(
    request: Request,
    payload: RefreshTokenRequest,
    db: DBSession,
) -> AuthTokens:
    """Exchange a valid refresh token for a new access token."""
    result = await auth_service.refresh_tokens(db, payload)
    return await _auth_tokens_response(db, result)


@router.post(
    "/logout",
    status_code=status.HTTP_204_NO_CONTENT,
    summary="Logout and invalidate the current session",
)
async def logout_user(
    auth_session: RevocableAuthSession,
    db: DBSession,
    request: LogoutRequest | None = None,
) -> Response:
    """Invalidate the current session or all sessions if requested."""
    if request is not None and request.all_devices:
        await auth_service.logout_all_sessions(db, auth_session.user_id)
    else:
        await auth_service.logout_current_session(db, auth_session.user_id, auth_session.session_id)

    return Response(status_code=status.HTTP_204_NO_CONTENT)


@router.post(
    "/logout-all",
    status_code=status.HTTP_204_NO_CONTENT,
    summary="Logout from all sessions",
)
async def logout_all(
    auth_session: RevocableAuthSession,
    db: DBSession,
) -> Response:
    """Invalidate all refresh-token backed sessions for the user."""
    await auth_service.logout_all_sessions(db, auth_session.user_id)
    return Response(status_code=status.HTTP_204_NO_CONTENT)


@router.post(
    "/link/google/start",
    response_model=AuthorizationUrlResponse,
    summary="Start Google account linking flow",
)
async def start_google_link(
    request: OAuthStartRequest,
    auth_session: VerifiedAuthSession,
    http_request: Request,
) -> AuthorizationUrlResponse:
    """Return the Google authorization URL for linking an account."""
    authorization_url = await auth_service.build_google_link_authorization_url(
        user_id=auth_session.user_id,
        redirect_uri=request.redirect_uri,
        callback_uri=_public_callback_url(http_request, "google_oauth_callback"),
    )

    return AuthorizationUrlResponse(authorization_url=authorization_url)


@router.post(
    "/link/google/complete",
    response_model=User,
    summary="Complete Google account linking",
)
async def complete_google_link(
    request: OAuthLinkCompleteRequest,
    auth_session: VerifiedAuthSession,
    db: DBSession,
) -> User:
    """Consume a one-time code and link the Google identity to the authenticated user."""
    user = await auth_service.complete_google_link(db, auth_session.user_id, request.code)
    return await user_response(db, user)


@router.post(
    "/powersync-token",
    response_model=PowerSyncTokenResponse,
    summary="Mint a short-lived PowerSync token",
)
async def powersync_token(user_id: CurrentUserId) -> PowerSyncTokenResponse:
    """Mint a short-lived PowerSync JWT for the authenticated user."""
    token, expires_in = await auth_service.create_powersync_credentials(user_id)
    return PowerSyncTokenResponse(token=token, expires_in=expires_in)


@router.get(
    "/jwks",
    summary="Return the PowerSync signing JWKS",
)
async def powersync_jwks() -> dict[str, list[dict[str, object]]]:
    """Expose the PowerSync public signing keys."""
    return auth_service.get_powersync_jwks_payload()


@router.post(
    "/verify-email",
    response_model=MessageResponse,
    summary="Verify email address",
)
@limiter.limit(_auth_rate_limit)
async def verify_email(
    request: Request,
    payload: VerifyEmailRequest,
    db: DBSession,
) -> MessageResponse:
    """Verify the user's email address using a one-time token."""
    message = await auth_service.verify_email_token(db, payload.token)
    return MessageResponse(message=message)


@router.post(
    "/resend-verification",
    response_model=ResendVerificationResponse,
    summary="Resend verification email",
)
@limiter.limit(_auth_rate_limit)
async def resend_verification(
    request: Request,
    payload: ResendVerificationRequest,
    db: DBSession,
) -> ResendVerificationResponse:
    """Issue a new verification token when email delivery is enabled."""
    message = await auth_service.resend_verification_email(db, payload.email)
    return ResendVerificationResponse(message=message)


@router.post(
    "/forgot-password",
    response_model=MessageResponse,
    summary="Request password reset",
)
@limiter.limit(_auth_rate_limit)
async def forgot_password(
    request: Request,
    payload: ForgotPasswordRequest,
    db: DBSession,
) -> MessageResponse:
    """Issue a password reset token when email delivery is enabled."""
    message = await auth_service.begin_password_reset(db, payload.email)
    return MessageResponse(message=message)


@router.post(
    "/reset-password",
    response_model=MessageResponse,
    summary="Reset password with token",
)
@limiter.limit(_auth_rate_limit)
async def reset_password(
    request: Request,
    payload: ResetPasswordRequest,
    db: DBSession,
) -> MessageResponse:
    """Reset the user's password using a one-time token."""
    message = await auth_service.reset_password(db, payload.token, payload.password)
    return MessageResponse(message=message)
