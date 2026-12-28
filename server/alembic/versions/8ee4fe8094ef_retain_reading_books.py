"""Keep removed books with reading history outside the active library."""

from collections.abc import Sequence

import sqlalchemy as sa

from alembic import op

revision: str = "8ee4fe8094ef"
down_revision: str | Sequence[str] | None = "f102635bd9a8"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None


def upgrade() -> None:
    op.add_column("books", sa.Column("deleted_at", sa.DateTime(timezone=True), nullable=True))


def downgrade() -> None:
    # An older library would expose these records as active books.
    if op.get_bind().scalar(sa.text("SELECT EXISTS (SELECT 1 FROM books WHERE deleted_at IS NOT NULL)")):
        raise RuntimeError("Cannot downgrade while removed books have reading history")

    op.drop_column("books", "deleted_at")
