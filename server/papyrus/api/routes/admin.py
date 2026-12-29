from typing import Annotated

from fastapi import APIRouter, Depends, HTTPException, Query, Response
from sqlalchemy.ext.asyncio import AsyncSession

from papyrus.api.deps import VerifiedAuthSession
from papyrus.core.database import get_db
from papyrus.schemas.admin import DirectorySort, ServerStorage, UserDirectory
from papyrus.services import admin, admin_storage


async def require_admin(auth_session: VerifiedAuthSession) -> None:
    if auth_session.user.role != "admin":
        raise HTTPException(
            status_code=403, detail={"code": "ADMIN_REQUIRED", "message": "Administrator role required"}
        )


router = APIRouter(dependencies=[Depends(require_admin)])


@router.get("/users", summary="Inspect accounts and server library storage")
async def list_users(
    response: Response,
    db: Annotated[AsyncSession, Depends(get_db)],
    page: Annotated[int, Query(ge=1)] = 1,
    limit: Annotated[int, Query(ge=1, le=100)] = 20,
    sort_by: DirectorySort = "display_name",
    descending: bool = False,
) -> UserDirectory:
    response.headers["Cache-Control"] = "private, no-store"
    return await admin.list_users(db, page, limit, sort_by, descending)


@router.get("/storage", summary="Inspect media volume capacity and uploaded book files across accounts")
async def storage(response: Response, db: Annotated[AsyncSession, Depends(get_db)]) -> ServerStorage:
    response.headers["Cache-Control"] = "private, no-store"
    return await admin_storage.server_storage(db)
