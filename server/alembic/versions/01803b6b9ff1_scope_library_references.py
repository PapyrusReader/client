"""Scope library relationships and deletion markers to their owner."""

from alembic import op

revision = "01803b6b9ff1"
down_revision = "8ee4fe8094ef"
branch_labels = None
depends_on = None

PARENTS = {"books": "book_id", "shelves": "shelf_id", "tags": "tag_id"}

REFERENCES = (
    ("annotations", "book_id", "books"),
    ("bookmarks", "book_id", "books"),
    ("media_assets", "book_id", "books"),
    ("notes", "book_id", "books"),
    ("book_shelves", "book_id", "books"),
    ("book_shelves", "shelf_id", "shelves"),
    ("book_tags", "book_id", "books"),
    ("book_tags", "tag_id", "tags"),
    ("shelves", "parent_shelf_id", "shelves"),
)


def upgrade() -> None:
    """Validate existing references in the DDL transaction. Never reassign mismatched data."""
    for table, key in PARENTS.items():
        op.create_unique_constraint(f"{table}_{key}_owner_user_id_key", table, [key, "owner_user_id"])

    for table, column, parent in REFERENCES:
        op.create_foreign_key(
            f"{table}_{column}_owner_user_id_fkey",
            table,
            parent,
            [column, "owner_user_id"],
            [PARENTS[parent], "owner_user_id"],
            ondelete="SET NULL (parent_shelf_id)" if column == "parent_shelf_id" else "CASCADE",
        )

        op.drop_constraint(f"{table}_{column}_fkey", table, type_="foreignkey")

    op.drop_constraint("sync_tombstones_pkey", "sync_tombstones", type_="primary")
    op.create_primary_key("sync_tombstones_pkey", "sync_tombstones", ["owner_user_id", "table_name", "entity_id"])


def downgrade() -> None:
    """The legacy primary key rejects any overlapping markers instead of deleting one."""
    op.drop_constraint("sync_tombstones_pkey", "sync_tombstones", type_="primary")
    op.create_primary_key("sync_tombstones_pkey", "sync_tombstones", ["table_name", "entity_id"])

    for table, column, parent in REFERENCES:
        op.create_foreign_key(
            f"{table}_{column}_fkey",
            table,
            parent,
            [column],
            [PARENTS[parent]],
            ondelete="SET NULL" if column == "parent_shelf_id" else "CASCADE",
        )

        op.drop_constraint(f"{table}_{column}_owner_user_id_fkey", table, type_="foreignkey")

    for table, key in PARENTS.items():
        op.drop_constraint(f"{table}_{key}_owner_user_id_key", table, type_="unique")
