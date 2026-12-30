"""FastAPI application factory and configuration."""

import asyncio
import logging
from collections.abc import AsyncGenerator
from contextlib import asynccontextmanager, suppress
from pathlib import Path

import structlog
from fastapi import FastAPI, Request, status
from fastapi.exceptions import HTTPException as FastAPIHTTPException
from fastapi.exceptions import RequestValidationError
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import JSONResponse
from fastapi.staticfiles import StaticFiles
from slowapi.errors import RateLimitExceeded
from starlette.middleware.base import RequestResponseEndpoint
from starlette.responses import Response

from papyrus import __version__
from papyrus.api.routes import api_router, include_debug_routers
from papyrus.config import get_settings
from papyrus.core.database import async_session_maker
from papyrus.core.dev_pages import DEV_PAGES_DIST_DIR, DEV_PAGES_STATIC_URL
from papyrus.core.exceptions import AppError
from papyrus.core.rate_limit import limiter, rate_limit_exceeded_handler
from papyrus.services import account_deletion, acquisition_monitor
from papyrus.services.auth import verification

settings = get_settings()


class AuthQueryFilter(logging.Filter):
    """Keep OAuth state, codes and any token query parameters out of access logs."""

    def filter(self, record: logging.LogRecord) -> bool:
        arguments = record.args

        if isinstance(arguments, tuple) and len(arguments) == 5:
            client, method, path, version, status_code = arguments

            if isinstance(path, str) and ("/auth/" in path or "/account-deletion" in path):
                record.args = (client, method, path.split("?", 1)[0], version, status_code)

        return True


def configure_logging() -> None:
    access_logger = logging.getLogger("uvicorn.access")

    if not any(isinstance(item, AuthQueryFilter) for item in access_logger.filters):
        access_logger.addFilter(AuthQueryFilter())

    structlog.configure(
        processors=[
            structlog.contextvars.merge_contextvars,
            structlog.processors.add_log_level,
            structlog.processors.TimeStamper(fmt="iso"),
            structlog.processors.JSONRenderer(),
        ],
        wrapper_class=structlog.make_filtering_bound_logger(logging.INFO),
        context_class=dict,
        logger_factory=structlog.PrintLoggerFactory(),
    )


@asynccontextmanager
async def lifespan(app: FastAPI) -> AsyncGenerator[None, None]:
    """Application lifespan events."""
    cleanup_task = asyncio.create_task(
        account_deletion.run_cleanup(async_session_maker), name="account-deletion-cleanup"
    )

    verification_task = asyncio.create_task(
        verification.run_delivery(async_session_maker), name="verification-delivery"
    )

    monitor_task: asyncio.Task[None] | None = None

    if settings.acquisition_enabled and settings.acquisition_import_root is not None:
        monitor_task = asyncio.create_task(
            acquisition_monitor.run_monitor(
                async_session_maker,
                import_root=Path(settings.acquisition_import_root),
            ),
            name="acquisition-monitor",
        )

    try:
        yield
    finally:
        verification_task.cancel()

        with suppress(asyncio.CancelledError):
            await verification_task

        cleanup_task.cancel()

        with suppress(asyncio.CancelledError):
            await cleanup_task

        if monitor_task is not None:
            monitor_task.cancel()

            with suppress(asyncio.CancelledError):
                await monitor_task


def create_app() -> FastAPI:
    """Create and configure the FastAPI application."""
    configure_logging()
    auth_base_path = f"{settings.api_prefix}/auth" if settings.api_prefix else "/auth"

    app = FastAPI(
        title="Papyrus Server API",
        version=__version__,
        description=f"""
REST API for Papyrus - a cross-platform book management application.

## Overview

The Papyrus Server handles metadata storage and synchronization for the Papyrus
e-book reader application. It provides endpoints for:

- **Authentication**: User registration, login, OAuth, and session management
- **Books**: CRUD operations for book metadata and file references
- **Organization**: Shelves, tags, and series management
- **Annotations**: Highlights, notes, and bookmarks
- **Progress**: Reading sessions and statistics
- **Goals**: Reading goal tracking
- **Sync**: Cross-device synchronization
- **Storage**: File storage backend configuration
- **Files**: File upload/download (when server is file backend)

## Authentication

Sign in via `{auth_base_path}/login` or `{auth_base_path}/oauth/google/start`.
For `TWO_FACTOR_REQUIRED`, submit the challenge and an authenticator or recovery code to
`{auth_base_path}/two-factor/login` to obtain bearer tokens.

```
Authorization: Bearer <access_token>
```

Access tokens expire after `{settings.access_token_expire_minutes}` minutes.
Use the refresh token to obtain new access tokens via `{auth_base_path}/refresh`.

## Rate Limiting

Sync and file-upload limits are enforced per authenticated user, across sessions.
Authentication and OPDS relay limits are enforced per client IP. Limits are configurable:

| Endpoint Category | Limit |
|-------------------|-------|
| Authentication | 5 requests/minute |
| OPDS relay | 100 requests/minute |
| File uploads | 60 requests/minute |
| Sync transactions | 300 requests/minute |
""",
        contact={
            "name": "Papyrus Support",
            "url": "https://github.com/PapyrusReader/client",
        },
        license_info={
            "name": "AGPL-3.0",
            "url": "https://www.gnu.org/licenses/agpl-3.0.html",
        },
        lifespan=lifespan,
    )

    app.state.limiter = limiter
    app.add_exception_handler(RateLimitExceeded, rate_limit_exceeded_handler)

    app.mount(
        DEV_PAGES_STATIC_URL,
        StaticFiles(directory=str(DEV_PAGES_DIST_DIR), check_dir=False),
        name="dev_pages_static",
    )

    app.add_middleware(
        CORSMiddleware,
        allow_origins=settings.cors_origins,
        allow_credentials=True,
        allow_methods=["*"],
        allow_headers=["*"],
        expose_headers=["X-OPDS-URL", "Retry-After"],
    )

    @app.middleware("http")
    async def no_store_auth(request: Request, call_next: RequestResponseEndpoint) -> Response:
        response = await call_next(request)

        if request.url.path.startswith(
            (auth_base_path + "/", f"{settings.api_prefix}/account-deletion")
        ) or response.status_code in {401, 403}:
            response.headers["Cache-Control"] = "no-store"

        return response

    @app.exception_handler(AppError)
    async def app_exception_handler(request: Request, exc: AppError) -> JSONResponse:
        return JSONResponse(
            status_code=exc.status_code,
            headers={"Retry-After": "60"} if exc.code == "VERIFICATION_UNAVAILABLE" else None,
            content={
                "error": {
                    "code": exc.code,
                    "message": exc.message,
                    "details": exc.details,
                }
            },
        )

    @app.exception_handler(Exception)
    async def general_exception_handler(request: Request, exc: Exception) -> JSONResponse:
        if isinstance(exc, (FastAPIHTTPException, RequestValidationError)):
            raise exc

        return JSONResponse(
            status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
            headers={"Cache-Control": "no-store"},
            content={
                "error": {
                    "code": "INTERNAL_ERROR",
                    "message": "An unexpected error occurred",
                }
            },
        )

    app.include_router(api_router, prefix=settings.api_prefix)

    if settings.debug:
        include_debug_routers(app)

    @app.get("/", tags=["Index"])
    async def index(request: Request) -> dict[str, object]:
        """Return the available page-style endpoints for this server."""
        pages: list[dict[str, str]] = []

        if app.docs_url is not None:
            pages.append({"name": "docs", "path": f"{settings.public_base_url}{app.docs_url}"})

        if app.redoc_url is not None:
            pages.append({"name": "redoc", "path": f"{settings.public_base_url}{app.redoc_url}"})

        if app.openapi_url is not None:
            pages.append({"name": "openapi", "path": f"{settings.public_base_url}{app.openapi_url}"})

        if any(route.path == "/__dev/auth-sandbox" for route in request.app.routes):
            pages.append({"name": "auth_sandbox", "path": f"{settings.public_base_url}/__dev/auth-sandbox"})

        if any(route.path == "/__dev/powersync-sandbox" for route in request.app.routes):
            pages.append({"name": "powersync_sandbox", "path": f"{settings.public_base_url}/__dev/powersync-sandbox"})

        return {
            "name": "Papyrus Server API",
            "pages": pages,
        }

    @app.get("/health", tags=["Health"])
    async def health_check() -> dict[str, str]:
        """Check API health status."""
        return {"status": "healthy"}

    return app


app = create_app()


def run() -> None:
    import uvicorn

    uvicorn.run(
        "papyrus.main:app",
        host=settings.host,
        port=settings.port,
        forwarded_allow_ips=settings.forwarded_allow_ips,
        reload=settings.debug,
    )


if __name__ == "__main__":
    run()
