"""Index reading activity by owner period book session and correction

Revision ID: 59bda682341c
Revises: 8e7783f6f470
Create Date: 2027-01-01 17:27:12.055088

"""

from collections.abc import Sequence

import sqlalchemy as sa

from alembic import op

# revision identifiers, used by Alembic.
revision: str = "59bda682341c"
down_revision: str | Sequence[str] | None = "8e7783f6f470"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None


def upgrade() -> None:
    """Upgrade schema."""
    op.add_column("reading_activities", sa.Column("book_id", sa.Uuid(), nullable=True))
    op.add_column("reading_activities", sa.Column("session_id", sa.Uuid(), nullable=True))
    op.add_column("reading_activities", sa.Column("correction_of", sa.Uuid(), nullable=True))
    op.add_column("reading_activities", sa.Column("started_at", sa.DateTime(timezone=True), nullable=True))
    op.add_column("reading_activities", sa.Column("ended_at", sa.DateTime(timezone=True), nullable=True))
    op.add_column("reading_activities", sa.Column("kind", sa.String(), nullable=True))
    # During a rolling upgrade the previous server writes only the payload.
    # Preserve IDs and payloads, including references from offline corrections.
    op.execute("""
        CREATE OR REPLACE FUNCTION papyrus_activity_fields() RETURNS trigger LANGUAGE plpgsql AS $$
        BEGIN
          NEW.book_id := (NEW.payload->>'book_id')::uuid;
          NEW.session_id := (NEW.payload->>'session_id')::uuid;
          NEW.correction_of := (NEW.payload->>'correction_of')::uuid;
          NEW.started_at := (NEW.payload->>'start_time')::timestamptz;
          NEW.ended_at := (NEW.payload->>'end_time')::timestamptz;
          NEW.kind := coalesce(NEW.payload->>'kind','reading');
          RETURN NEW;
        END $$""")
    op.execute("""
        CREATE TRIGGER activity_fields BEFORE INSERT OR UPDATE OF payload ON reading_activities
        FOR EACH ROW EXECUTE FUNCTION papyrus_activity_fields()
    """)
    op.execute("""
        DO $$
        DECLARE cursor_id uuid;
        BEGIN
          LOOP
            WITH batch AS (
              SELECT id FROM reading_activities
              WHERE cursor_id IS NULL OR id > cursor_id ORDER BY id LIMIT 5000
            ), projected AS (
              UPDATE reading_activities a SET payload = a.payload
              FROM batch WHERE a.id = batch.id RETURNING a.id
            )
            SELECT id INTO cursor_id FROM projected ORDER BY id DESC LIMIT 1;
            EXIT WHEN cursor_id IS NULL;
          END LOOP;
        END $$""")

    op.create_index("ix_activity_book", "reading_activities", ["owner_user_id", "book_id", "ended_at"], unique=False)
    op.create_index(
        "ix_activity_correction",
        "reading_activities",
        ["owner_user_id", "correction_of"],
        unique=False,
        postgresql_where="correction_of IS NOT NULL",
    )
    op.create_index("ix_activity_kind", "reading_activities", ["owner_user_id", "kind", "ended_at"], unique=False)
    op.create_index(
        "ix_activity_session", "reading_activities", ["owner_user_id", "session_id", "started_at"], unique=False
    )
    op.create_index("ix_activity_time", "reading_activities", ["owner_user_id", "ended_at", "id"], unique=False)


def downgrade() -> None:
    """Downgrade schema."""
    op.execute("DROP TRIGGER activity_fields ON reading_activities")
    op.execute("DROP FUNCTION papyrus_activity_fields()")
    op.drop_index("ix_activity_time", table_name="reading_activities")
    op.drop_index("ix_activity_session", table_name="reading_activities")
    op.drop_index("ix_activity_kind", table_name="reading_activities")
    op.drop_index(
        "ix_activity_correction", table_name="reading_activities", postgresql_where="correction_of IS NOT NULL"
    )
    op.drop_index("ix_activity_book", table_name="reading_activities")
    op.drop_column("reading_activities", "kind")
    op.drop_column("reading_activities", "ended_at")
    op.drop_column("reading_activities", "started_at")
    op.drop_column("reading_activities", "correction_of")
    op.drop_column("reading_activities", "session_id")
    op.drop_column("reading_activities", "book_id")
