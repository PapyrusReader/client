"""Account snapshots and transactional replacement of one synced library."""

import logging
from datetime import UTC, datetime
from pathlib import Path
from typing import BinaryIO
from uuid import UUID

from anyio import to_thread
from sqlalchemy import delete, literal, select
from sqlalchemy.dialects.postgresql import insert
from sqlalchemy.ext.asyncio import AsyncSession

from papyrus.core.exceptions import ConflictError, ValidationError
from papyrus.models import MediaAsset, SyncBook, SyncReadingTimer, SyncTombstone
from papyrus.schemas.sync import PowerSyncCrudMutation
from papyrus.services import media
from papyrus.services.backup_archive import RestoredLibrary, read_archive, write_archive
from papyrus.services.backup_rows import FIELDS, Tables, portable_row
from papyrus.services.library_memberships import MEMBERSHIPS
from papyrus.services.library_rows import (
    MODELS,
    PRIMARY_KEYS,
    MutationTarget,
    converted_values,
    new_library_row,
    tombstoned,
)
from papyrus.services.library_sync import apply_library_mutation
from papyrus.services.sync import lock_owner_mutations

logger = logging.getLogger(__name__)


async def _check_timer(session: AsyncSession, user_id: UUID) -> None:
    active = await session.scalar(
        select(SyncReadingTimer.id).where(
            SyncReadingTimer.owner_user_id == user_id, SyncReadingTimer.status == "active"
        )
    )
    if active:
        raise ConflictError("Finish your reading timer before backing up or restoring your library.")


async def export_backup(session: AsyncSession, user_id: UUID, path: Path) -> None:
    # GET authentication holds a shared owner lock until commit. Upgrading it
    # to an exclusive lock here could deadlock two concurrent exports.
    await _check_timer(session, user_id)
    tables: Tables = {table: [] for table in FIELDS}
    for table, model in MODELS.items():
        records = await session.scalars(select(model).where(model.owner_user_id == user_id))
        for record in records:
            name = "removed_books" if table == "books" and record.deleted_at else table
            tables[name].append(portable_row(name, record))
    files = await _owned_media(session, user_id)
    await to_thread.run_sync(write_archive, path, tables, files)
    await session.commit()


async def _owned_media(session: AsyncSession, user_id: UUID) -> dict[tuple[str, str], MediaAsset]:
    assets = await session.scalars(select(MediaAsset).where(MediaAsset.owner_user_id == user_id))
    return {(str(asset.book_id), asset.kind): asset for asset in assets}


def _mutation(table: str, row: dict[str, object]) -> PowerSyncCrudMutation:
    data = row.copy()
    key = data.pop("id")
    if data.get("created_at") is None:
        data.pop("created_at", None)
    return PowerSyncCrudMutation.model_validate({"type": table, "op": "PUT", "id": key, "data": data})


async def _remove_previous(session: AsyncSession, user_id: UUID) -> list[Path]:
    assets = await _owned_media(session, user_id)
    paths = list(map(media.asset_path, assets.values()))
    await _retire_identities(session, user_id)
    for model in reversed(MODELS.values()):
        await session.execute(delete(model).where(model.owner_user_id == user_id))
    return paths


async def _retire_identities(session: AsyncSession, user_id: UUID) -> None:
    # Mark old identities before cascades so an offline device cannot recreate them.
    for table, model in MODELS.items():
        if table in MEMBERSHIPS or table == "statistics_resets":
            continue
        keys = select(model.owner_user_id, literal(table), getattr(model, PRIMARY_KEYS[table])).where(
            model.owner_user_id == user_id
        )
        await session.execute(
            insert(SyncTombstone)
            .from_select(["owner_user_id", "table_name", "entity_id"], keys)
            .on_conflict_do_nothing()
        )


async def _restore_history(session: AsyncSession, owner: UUID, backup: RestoredLibrary) -> None:
    # Historical goal scopes and activity references can outlive their parents.
    for table in ("books", "shelves", "reading_goals"):
        live = {row["id"] for row in backup.tables[table]}
        for key in backup.ids.references(table) - live:
            session.add(SyncTombstone(owner_user_id=owner, table_name=table, entity_id=UUID(key)))
    for row in backup.tables["removed_books"]:
        target = MutationTarget(owner, "books", UUID(row["id"]), None)
        values = converted_values("books", {k: v for k, v in row.items() if k != "id"})
        book = new_library_row(target, values)
        book.deleted_at = datetime.now(UTC)
        session.add(book)
    await session.flush()


async def _insert_library(session: AsyncSession, owner: UUID, backup: RestoredLibrary) -> None:
    await _restore_history(session, owner, backup)
    for table in (
        "books",
        "shelves",
        "tags",
        "book_shelves",
        "book_tags",
        "notes",
        "annotations",
        "bookmarks",
        "reading_goals",
        "reading_activities",
        "goal_periods",
        "statistics_resets",
    ):
        for row in backup.tables[table]:
            mutation = _mutation(table, row)
            if not await apply_library_mutation(session, owner, mutation):
                raise ValidationError("Invalid reference in backup")
    await _attach_media(session, owner, backup)


async def _attach_media(session: AsyncSession, owner: UUID, backup: RestoredLibrary) -> None:
    for asset in backup.assets:
        book = await session.get(SyncBook, asset.book_id)
        if book is None or book.owner_user_id != owner:
            raise ValidationError("Invalid media reference")
        session.add(asset)
        if asset.kind == "book_file":
            book.file_media_id = asset.asset_id
        else:
            book.cover_media_id = asset.asset_id


def _cleanup_files(paths: list[Path]) -> None:
    # Cleanup must not mask a rollback or report a committed restore as failed.
    for path in paths:
        try:
            path.unlink(missing_ok=True)
        except OSError:
            logger.exception("Could not remove a discarded library file")


async def resolve_restore(session: AsyncSession, user_id: UUID, attempt: UUID) -> bool:
    """Resolve a lost response and fence off a late upload under the same owner lock."""
    await lock_owner_mutations(session, user_id)
    committed = await tombstoned(session, user_id, "completed_restores", attempt)
    if not committed and not await tombstoned(session, user_id, "cancelled_restores", attempt):
        session.add(SyncTombstone(owner_user_id=user_id, table_name="cancelled_restores", entity_id=attempt))
    await session.commit()
    return committed


async def restore_backup(session: AsyncSession, user_id: UUID, file: BinaryIO, attempt: UUID) -> None:
    created: list[Path] = []
    try:
        await lock_owner_mutations(session, user_id)
        if await tombstoned(session, user_id, "cancelled_restores", attempt):
            raise ConflictError("This restore was cancelled.")
        if await tombstoned(session, user_id, "completed_restores", attempt):
            await session.commit()
            return
        await _check_timer(session, user_id)
        backup = await to_thread.run_sync(read_archive, file, user_id, created)
        previous = await _remove_previous(session, user_id)
        await _insert_library(session, user_id, backup)
        session.add(SyncTombstone(owner_user_id=user_id, table_name="completed_restores", entity_id=attempt))
        await session.flush()
    except BaseException:
        await session.rollback()
        await to_thread.run_sync(_cleanup_files, created)
        raise
    # A failed COMMIT acknowledgement can still mean PostgreSQL committed.
    # Retain both sets of files until the outcome is known.
    await session.commit()
    await to_thread.run_sync(_cleanup_files, previous)
