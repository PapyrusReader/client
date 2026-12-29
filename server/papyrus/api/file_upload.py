"""Limit concurrent multipart parsers and incoming bytes before files are spooled."""

from asyncio import Semaphore
from collections.abc import AsyncGenerator, Callable, Coroutine
from typing import Any

from fastapi import HTTPException, Request, Response
from fastapi.routing import APIRoute
from starlette.exceptions import HTTPException as StarletteHTTPException
from starlette.formparsers import MultiPartException

from papyrus.config import get_settings

MULTIPART_OVERHEAD = 64 * 1024
UPLOAD_SLOTS = Semaphore(4)


class LimitedUploadRequest(Request):
    exceeded = False

    def validate_length(self) -> None:
        size = int(self.headers.get("content-length", "0"))

        if size < 0:
            raise HTTPException(400, "Invalid upload length")

        if size > get_settings().file_storage_quota_bytes + MULTIPART_OVERHEAD:
            raise HTTPException(413, "Upload too large")

    async def parse_upload(self) -> None:
        try:
            self.validate_length()
            await self.form(max_files=1, max_fields=0)
        except ValueError as error:
            raise HTTPException(400, "Invalid upload request") from error
        except StarletteHTTPException as error:
            if self.exceeded:
                raise HTTPException(413, "Upload too large") from error

            raise

    async def stream(self) -> AsyncGenerator[bytes, None]:
        """Raise the parser's own exception so it closes incomplete temporary files."""
        remaining = get_settings().file_storage_quota_bytes + MULTIPART_OVERHEAD

        async for chunk in super().stream():
            remaining -= len(chunk)

            if remaining < 0:
                self.exceeded = True
                raise MultiPartException("Upload too large")

            yield chunk


class FileUploadRoute(APIRoute):
    def get_route_handler(self) -> Callable[[Request], Coroutine[Any, Any, Response]]:
        handler = super().get_route_handler()

        async def limited(request: Request) -> Response:
            if UPLOAD_SLOTS.locked():
                raise HTTPException(429, "Too many concurrent uploads", headers={"Retry-After": "1"})

            upload = LimitedUploadRequest(request.scope, request.receive)

            async with UPLOAD_SLOTS:
                await upload.parse_upload()
                return await handler(upload)

        return limited
