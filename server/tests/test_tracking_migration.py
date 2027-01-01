"""Tracking tables are additive and preserve an existing owned library."""

import importlib.util
from datetime import UTC, datetime
from pathlib import Path
from uuid import uuid4

import pytest
from alembic.autogenerate import compare_metadata
from alembic.migration import MigrationContext
from alembic.operations import Operations
from sqlalchemy import inspect

from papyrus.models import Base, SyncBook, User

pytestmark = pytest.mark.migration


async def test_tracking_upgrade_preserves_library_and_matches_metadata(db_session):
    path = Path(__file__).parents[1] / "alembic/versions/b5c6d7e8f901_add_reading_activity_and_goals.py"
    spec = importlib.util.spec_from_file_location("tracking_revision", path)
    revision = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(revision)

    def migrate(session, fn):
        with Operations.context(MigrationContext.configure(session.connection())):
            fn()

    await db_session.run_sync(lambda session: migrate(session, revision.downgrade))

    owner = User(
        user_id=uuid4(),
        display_name="Reader",
        primary_email="migration@example.com",
        email_verified_at=datetime.now(UTC),
        email_verification_source="papyrus_email",
        last_login_at=datetime.now(UTC),
    )

    db_session.add(owner)
    await db_session.flush()

    book = SyncBook(
        book_id=uuid4(),
        owner_user_id=owner.user_id,
        title="Preserved",
        author="Author",
        added_at=datetime.now(UTC),
        updated_at=datetime.now(UTC),
    )

    identifier = book.book_id
    db_session.add(book)
    await db_session.flush()
    await db_session.run_sync(lambda session: migrate(session, revision.upgrade))

    index_path = path.with_name("59bda682341c_index_reading_activity.py")
    index_spec = importlib.util.spec_from_file_location("activity_index", index_path)
    index_revision = importlib.util.module_from_spec(index_spec)
    index_spec.loader.exec_module(index_revision)
    from sqlalchemy import text

    activity_id = uuid4()
    await db_session.execute(
        text("""
        INSERT INTO reading_activities(id, owner_user_id, payload) VALUES
        (:id, :owner, jsonb_build_object('book_id', CAST(:book AS text), 'start_time','2026-01-01T10:00:00+02:00',
          'end_time','2026-01-01T08:01:00Z'))
        """),
        {"id": activity_id, "owner": owner.user_id, "book": str(identifier)},
    )
    await db_session.run_sync(lambda session: migrate(session, index_revision.upgrade))
    indexed = (await db_session.execute(text("SELECT id, book_id, started_at, ended_at FROM reading_activities"))).one()
    assert indexed.id == activity_id and indexed.book_id == identifier
    assert (indexed.ended_at - indexed.started_at).total_seconds() == 60

    differences = await db_session.run_sync(
        lambda session: compare_metadata(MigrationContext.configure(session.connection()), Base.metadata)
    )

    assert differences == []
    assert (await db_session.get(SyncBook, identifier)).title == "Preserved"

    for table in ("reading_goals", "reading_activities", "goal_periods"):
        assert await db_session.run_sync(lambda session, name=table: inspect(session.connection()).has_table(name))

    await db_session.commit()


async def test_history_upgrade_keeps_live_books_and_prevents_exposing_deleted_titles(db_session, auth_user):
    from sqlalchemy import text

    path = Path(__file__).parents[1] / "alembic/versions/8ee4fe8094ef_retain_reading_books.py"
    spec = importlib.util.spec_from_file_location("book_history_revision", path)
    revision = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(revision)

    def migrate(session, fn):
        with Operations.context(MigrationContext.configure(session.connection())):
            fn()

    await db_session.run_sync(lambda session: migrate(session, revision.downgrade))
    book_id = uuid4()
    await db_session.execute(
        text("INSERT INTO books (book_id, owner_user_id, title) VALUES (:id, :owner, 'Existing')"),
        {"id": book_id, "owner": auth_user["user_id"]},
    )
    await db_session.run_sync(lambda session: migrate(session, revision.upgrade))
    book = await db_session.get(SyncBook, book_id)
    assert book.title == "Existing"
    assert book.deleted_at is None
    book.deleted_at = datetime.now(UTC)
    await db_session.flush()
    with pytest.raises(RuntimeError, match="Cannot downgrade"):
        await db_session.run_sync(lambda session: migrate(session, revision.downgrade))
