"""Portable backups replace only the authenticated library, including private files."""

import json
from io import BytesIO
from pathlib import Path
from uuid import UUID, uuid4
from zipfile import ZipFile

import pytest
from httpx import AsyncClient
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from papyrus.models import MediaAsset, SyncBook, SyncTombstone
from papyrus.services.media import asset_path


def test_cleanup_continues_after_a_file_error(tmp_path: Path) -> None:
    from papyrus.services.library_backup import _cleanup_files

    obsolete = tmp_path / "obsolete.epub"
    obsolete.touch()
    _cleanup_files([tmp_path, obsolete])
    assert not obsolete.exists()


@pytest.fixture
def backup_storage(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, client: AsyncClient, auth_headers: dict[str, str]
) -> Path:
    client.headers.update(auth_headers)
    monkeypatch.setattr("papyrus.main.settings.media_storage_root", str(tmp_path))
    return tmp_path


@pytest.fixture
async def exported_backup(
    client: AsyncClient,
    db_session: AsyncSession,
    backup_storage: Path,
    auth_user: dict[str, str],
) -> tuple[UUID, UUID, bytes]:
    owner = UUID(auth_user["user_id"])
    path = f"/v1/sync/backup/{owner}"
    original = uuid4()
    db_session.add(SyncBook(book_id=original, owner_user_id=owner, title="Example", current_position=0.25))
    await db_session.commit()
    assert (await client.get(path)).status_code == 409
    for kind, filename, content in (("book_file", "book.epub", b"book"), ("cover_image", "cover.png", b"\x89PNG")):
        upload = await client.post(
            "/v1/media",
            data={"book_id": str(original), "kind": kind},
            files={"file": (filename, content)},
        )
        assert upload.status_code == 201
    # Editing an ebook to mark it physical must not discard the attachment.
    book_row = await db_session.get(SyncBook, original)
    assert book_row is not None
    book_row.is_physical = True
    await db_session.commit()
    response = await client.get(path)
    assert response.status_code == 200
    with ZipFile(BytesIO(response.content)) as archive:
        manifest = json.loads(archive.read("papyrus.json"))
        (book,) = manifest["tables"]["books"]
        assert book["owner_user_id"] is book["file_media_id"] is book["cover_media_id"] is None
        assert book["id"] != str(original)
        assert archive.read(f"books/{book['id']}.epub") == b"book"
        assert archive.read(f"covers/{book['id']}") == b"\x89PNG"

    return owner, original, response.content


def _invalid_title(content: bytes) -> bytes:
    broken = BytesIO()
    with ZipFile(broken, "w") as archive, ZipFile(BytesIO(content)) as source:
        for name in source.namelist():
            archive.writestr(name, source.read(name).replace(b'"title": "Example"', b'"title": null'))
    return broken.getvalue()


async def test_account_backup(
    client: AsyncClient,
    db_session: AsyncSession,
    exported_backup: tuple[UUID, UUID, bytes],
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    from papyrus.services.media import media_root

    owner, original, content = exported_backup
    path = f"/v1/sync/backup/{owner}"
    old_files = [asset_path(asset) for asset in await db_session.scalars(select(MediaAsset))]

    async def restore(data: bytes, url: str = path) -> int:
        result = await client.post(url, files={"file": ("backup.zip", data)})
        return result.status_code

    assert await restore(content, f"/v1/sync/backup/{uuid4()}") == 403
    assert await restore(content.replace(b"bookPK", b"oopsPK", 1)) == 400
    monkeypatch.setattr("papyrus.main.settings.file_storage_quota_bytes", 7)
    assert await restore(content) == 409
    monkeypatch.setattr("papyrus.main.settings.file_storage_quota_bytes", 8)
    assert await restore(_invalid_title(content)) == 400
    assert {p for p in media_root().rglob("*") if p.is_file()} == set(old_files)
    assert await db_session.scalar(select(SyncBook.book_id)) == original
    assert await restore(content) == 204
    assert not any(p.exists() for p in old_files)
    assert await db_session.get(SyncTombstone, (owner, "books", original))
    (restored,) = await db_session.scalars(select(SyncBook))
    assert restored.book_id != original and restored.current_position == 0.25
    assert restored.is_physical and restored.title == "Example" and restored.owner_user_id == owner
    assert {asset_path(asset).read_bytes() for asset in await db_session.scalars(select(MediaAsset))} == {
        b"book",
        b"\x89PNG",
    }


async def test_portable_history_is_bound_to_the_new_library(
    client: AsyncClient, auth_headers: dict[str, str], auth_user: dict[str, str], db_session: AsyncSession
) -> None:
    from papyrus.models import SyncReadingActivity, SyncStatisticsReset, User

    owner = UUID(auth_user["user_id"])
    path = f"/v1/sync/backup/{owner}"
    other = User(display_name="Other")
    db_session.add(other)
    await db_session.flush()
    other_id = other.user_id
    db_session.add(SyncBook(owner_user_id=other_id, title="Private", is_physical=True))
    book_id, activity_id = uuid4(), uuid4()
    started = "2024-01-15T12:00:00Z"
    ended = "2024-01-15T12:15:00Z"
    db_session.add(SyncBook(book_id=book_id, owner_user_id=owner, title="Paper", is_physical=True))
    db_session.add(
        SyncReadingActivity(
            id=activity_id,
            owner_user_id=owner,
            payload={
                "id": str(activity_id),
                "book_id": str(book_id),
                "book_title": "Paper",
                "start_time": started,
                "end_time": ended,
                "created_at": ended,
                "shelf_ids": [str(uuid4())],
            },
        )
    )
    db_session.add(SyncStatisticsReset(id=owner, owner_user_id=owner, payload={"id": str(owner), "reset_at": started}))
    await db_session.commit()
    archive = await client.get(path, headers=auth_headers)
    assert archive.status_code == 200
    assert b"Private" not in archive.content and str(owner).encode() not in archive.content
    restored = await client.post(path, headers=auth_headers, files={"file": ("backup.zip", archive.content)})
    assert restored.status_code == 204
    new_id = await db_session.scalar(select(SyncBook.book_id).where(SyncBook.owner_user_id == owner))
    assert new_id and new_id != book_id
    assert await db_session.scalar(select(SyncBook.title).where(SyncBook.owner_user_id == other_id)) == "Private"
    activity = await db_session.scalar(select(SyncReadingActivity).where(SyncReadingActivity.owner_user_id == owner))
    assert activity and activity.id != activity_id and activity.payload["book_id"] == str(new_id)
    reset = await db_session.get(SyncStatisticsReset, owner, populate_existing=True)
    assert reset and reset.payload["id"] == str(owner)

    # A correction from an offline client must not block later uploads after a restore.
    correction = {
        "id": str(uuid4()),
        "book_id": str(book_id),
        "book_title": "Paper",
        "start_time": ended,
        "end_time": ended,
        "created_at": ended,
        "kind": "reversal",
        "correction_of": str(activity_id),
    }
    batch = [
        {"type": "reading_activities", "op": "PUT", "id": correction["id"], "data": {"payload": correction}},
        {"type": "books", "op": "PATCH", "id": str(new_id), "data": {"title": "Edited"}},
    ]
    retry = await client.post("/v1/sync/powersync-upload", headers=auth_headers, json={"batch": batch})
    assert retry.json() == {"applied_count": 1}


def test_period_follows_remapped_goal() -> None:
    from datetime import UTC, datetime

    from papyrus.services.backup_rows import BackupIds
    from papyrus.services.goal_history import goal_period_id

    start = datetime(2024, 1, 1, tzinfo=UTC)
    row = {
        "id": "period",
        "payload": {"id": "period", "goal_id": "old", "definition": {"id": "old", "start_date": start.isoformat()}},
    }
    tables = {"goal_periods": [row]}
    BackupIds().remap(tables, uuid4())
    payload = row["payload"]
    assert isinstance(payload, dict)
    expected = goal_period_id(UUID(payload["goal_id"]), start)
    assert row["id"] == payload["id"] == str(expected)


async def test_failed_download_removes_temporary_zip(tmp_path: Path) -> None:
    from starlette.types import Message

    from papyrus.api.routes.sync import _BackupDownload

    path = tmp_path / "library.zip"
    path.write_bytes(b"private")

    async def send(message: Message) -> None:
        raise OSError("Disconnected")

    async def receive() -> Message:
        return {"type": "http.disconnect"}

    with pytest.raises(OSError):
        await _BackupDownload(path)({"type": "http", "method": "GET", "headers": []}, receive, send)
    assert not path.exists()


async def test_lost_restore_response(
    client: AsyncClient, db_session: AsyncSession, exported_backup: tuple[UUID, UUID, bytes]
) -> None:
    owner, original, content = exported_backup
    path = f"/v1/sync/backup/{owner}"
    files = {"file": ("backup.zip", content)}
    cancelled, committed = uuid4(), uuid4()
    assert (await client.post(f"{path}/resolve/{cancelled}")).json() == {"committed": False}
    assert (await client.post(f"{path}?attempt={cancelled}", files=files)).status_code == 409
    assert await db_session.scalar(select(SyncBook.book_id)) == original
    assert (await client.post(f"{path}?attempt={committed}", files=files)).status_code == 204
    restored = await db_session.scalar(select(SyncBook.book_id))
    assert restored != original
    assert (await client.post(f"{path}/resolve/{committed}")).json() == {"committed": True}
    assert (await client.post(f"{path}?attempt={committed}", files=files)).status_code == 204
    assert await db_session.scalar(select(SyncBook.book_id)) == restored
