import re
from pathlib import Path


def test_library_streams_filter_owners_and_setup_publishes_tables() -> None:
    root = Path(__file__).parents[1]
    config = (root / "powersync/sync-config.yaml").read_text()
    setup = (root / "scripts/setup_local_powersync.sh").read_text()

    for table in (
        "books",
        "shelves",
        "tags",
        "notes",
        "annotations",
        "bookmarks",
        "book_shelves",
        "book_tags",
        "reading_timers",
    ):
        stream = config.split(f"  {table}:\n", 1)[1].split("\n\n", 1)[0]
        assert "auto_subscribe: true" in stream
        assert "WHERE owner_user_id::text = auth.user_id()" in stream
        assert f"public.{table}" in setup

    assert "FROM books\n      WHERE owner_user_id::text = auth.user_id() AND deleted_at IS NULL" in config
    assert (
        "FROM books AS removed_books\n      WHERE owner_user_id::text = auth.user_id() AND deleted_at IS NOT NULL"
        in config
    )
    assert "  demo_items:" in config
    assert "sync_tombstones" not in config
    assert "file_path" not in config
    assert "location::text AS location" in config


def test_production_publishes_and_grants_every_synced_table() -> None:
    root = Path(__file__).parents[1]
    config = (root / "powersync/sync-config.yaml").read_text()
    bootstrap = (root / "deploy/bootstrap-powersync.sql").read_text()
    tables = set(re.findall(r"\bFROM\s+(\w+)", config))
    grants = bootstrap.split("GRANT SELECT ON TABLE ", 1)[1].split(" TO powersync_role;", 1)[0]
    publication = bootstrap.split("ALTER PUBLICATION powersync SET TABLE ", 1)[1].split(";", 1)[0]
    assert tables
    assert tables <= set(re.findall(r"public\.(\w+)", grants))
    assert tables <= set(re.findall(r"public\.(\w+)", publication))


def test_powersync_grants_and_transport_stay_scoped_to_packaged_databases() -> None:
    root = Path(__file__).parents[1]
    service = (root / "powersync/service.yaml").read_text()
    assert service.count("sslmode: verify-full") == 2
    assert service.count("cacert: !env PS_DATABASE_CA") == 2
    assert re.findall(r"^ +hostname: (.+)$", service, re.MULTILINE) == ["database", "powersync-storage"]

    for compose, bootstrap in (
        ("docker-compose.yml", "scripts/setup_local_powersync.sh"),
        ("deploy/compose.yml", "deploy/bootstrap-powersync.sql"),
    ):
        setup = (root / bootstrap).read_text()
        assert "ALTER DEFAULT PRIVILEGES IN SCHEMA public REVOKE SELECT ON TABLES" in setup
        assert "ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT" not in setup
        deployment = (root / compose).read_text()
        assert deployment.count("ssl=on") == 2
        assert deployment.count("condition: service_completed_successfully") == 2
        assert "PS_DATABASE_CA=" in deployment
        assert "database-ca:/run/database-ca:ro" in deployment
