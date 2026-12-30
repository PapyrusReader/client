"""Read and write stored ZIP entries without extracting user-supplied paths."""

import base64
import hashlib
import json
import mimetypes
from dataclasses import dataclass
from io import BytesIO
from pathlib import Path
from typing import IO
from uuid import UUID, uuid4
from zipfile import ZIP_STORED, BadZipFile, ZipFile, ZipInfo

from papyrus.config import get_settings
from papyrus.core.exceptions import ConflictError, ValidationError
from papyrus.models import MediaAsset
from papyrus.services import media
from papyrus.services.backup_rows import BackupIds, Row, Tables, decode_tables, encode_tables

MANIFEST = "papyrus.json"
THUMBNAIL = "data:image/jpeg;base64,"
MAX_MANIFEST = 64 * 1024 * 1024


def _copy(source: IO[bytes], destination: IO[bytes]) -> tuple[int, str]:
    digest = hashlib.sha256()
    size = 0
    while chunk := source.read(media.UPLOAD_CHUNK_SIZE):
        digest.update(chunk)
        destination.write(chunk)
        size += len(chunk)
    return size, digest.hexdigest()


def _copy_asset(asset: MediaAsset, destination: IO[bytes]) -> None:
    with media.asset_path(asset).open("rb") as source:
        if not asset.size_bytes or _copy(source, destination) != (asset.size_bytes, asset.sha256):
            raise ConflictError("Stored file is damaged")


def _write_asset(archive: ZipFile, name: str, asset: MediaAsset) -> None:
    with archive.open(name, "w") as entry:
        _copy_asset(asset, entry)


def _thumbnail(asset: MediaAsset) -> str:
    output = BytesIO()
    _copy_asset(asset, output)
    return THUMBNAIL + base64.b64encode(output.getvalue()).decode()


def _has_attachment(book: Row) -> bool:
    return not book["is_physical"] or book["file_format"] is not None or book["file_hash"] is not None


def _write_books(
    archive: ZipFile, tables: Tables, assets: dict[tuple[str, str], MediaAsset], ids: BackupIds
) -> list[str]:
    covers = []
    for book in tables["books"]:
        key = book["id"]
        portable = ids.reference("books", key)
        asset = assets.get((key, "book_file"))
        if asset is None and _has_attachment(book):
            raise ConflictError("Finish uploading your book files before exporting a backup.")
        if asset:
            book["file_format"] = asset.extension
            book["file_size"] = asset.size_bytes
            book["file_hash"] = asset.sha256
            _write_asset(archive, f"books/{portable}.{asset.extension}", asset)
        if cover := assets.get((key, "cover_image")):
            covers.append(portable)
            _write_asset(archive, f"covers/{portable}", cover)

    return covers


def write_archive(path: Path, tables: Tables, assets: dict[tuple[str, str], MediaAsset]) -> None:
    ids = BackupIds()
    with ZipFile(path, "w") as archive:
        covers = _write_books(archive, tables, assets, ids)

        for book in tables["removed_books"]:
            if cover := assets.get((book["id"], "cover_image")):
                book["cover_image_url"] = _thumbnail(cover)

        ids.remap(tables, UUID(int=0))
        encode_tables(tables)
        manifest = json.dumps({"version": 1, "tables": tables, "covers": covers}).encode()
        if len(manifest) > MAX_MANIFEST:
            raise ValidationError("Backup metadata is too large")
        archive.writestr(MANIFEST, manifest)


def _cover_extension(source: IO[bytes]) -> str:
    header = source.read(12)
    source.seek(0)
    if header.startswith(b"\x89PNG"):
        return "png"
    if header.startswith(b"GIF8"):
        return "gif"
    if header[8:] == b"WEBP":
        return "webp"
    return "jpg"


@dataclass
class RestoredLibrary:
    tables: Tables
    ids: BackupIds
    assets: list[MediaAsset]


class _RestoreMedia:
    def __init__(self, owner: UUID, created: list[Path]):
        self.owner = owner
        self.ids = BackupIds()
        self.created = created
        self.assets: list[MediaAsset] = []
        self.remaining = get_settings().file_storage_quota_bytes

    def load_books(self, archive: ZipFile, tables: Tables, covers: set[str]) -> None:
        for book in tables["books"]:
            key = book["id"]
            new_id = self.ids.reference("books", key)
            self._load_file(archive, book, new_id)
            if key in covers:
                covers.remove(key)
                with archive.open(f"covers/{key}") as source:
                    self.add(source, book, new_id)
        if covers or len(self.assets) + 1 != len(archive.infolist()):
            raise ValidationError("Unexpected backup files")

    def _load_file(self, archive: ZipFile, book: Row, new_id: str) -> None:
        extension = book["file_format"]
        path = f"books/{book['id']}.{extension}"
        if not _has_attachment(book):
            return
        if extension not in media.BOOK_EXTENSIONS:
            raise ValidationError("Unsupported book format")
        with archive.open(path) as source:
            self.add(source, book, new_id, extension)

    def _validate_size(self, size: int) -> None:
        self.remaining -= size
        if self.remaining < 0:
            raise ConflictError("This backup exceeds your file storage quota.")
        if not size:
            raise ValidationError("Empty file in backup")

    def add(self, source: IO[bytes], book: Row, new_id: str, extension: str | None = None) -> None:
        kind = "book_file" if extension else "cover_image"
        extension = extension or _cover_extension(source)
        asset_id = uuid4()
        relative = f"{self.owner}/{new_id}/{asset_id}.{extension}"
        path = media.media_root() / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        with path.open("xb") as output:
            self.created.append(path)
            size, digest = _copy(source, output)
        self._validate_size(size)
        if kind == "book_file":
            _check_book(book, size, digest)
        filename = f"{new_id}.{extension}"
        self.assets.append(
            MediaAsset(
                asset_id=asset_id,
                owner_user_id=self.owner,
                book_id=UUID(new_id),
                kind=kind,
                original_filename=filename,
                extension=extension,
                size_bytes=size,
                sha256=digest,
                storage_path=relative,
                content_type=mimetypes.guess_type(filename)[0] or "application/octet-stream",
            )
        )


def _check_book(book: Row, size: int, digest: str) -> None:
    if book["file_size"] not in (None, size) or book["file_hash"] not in (None, "", digest):
        raise ValidationError("Book file does not match the backup")
    book.update(file_size=size, file_hash=digest)


def _stored(info: ZipInfo) -> bool:
    return info.compress_type == ZIP_STORED and not info.flag_bits & 1 and info.file_size == info.compress_size


def _check_entries(archive: ZipFile) -> None:
    entries = archive.infolist()
    if not all(map(_stored, entries)):
        raise ValidationError("Unsupported backup encoding")
    if len(set(archive.namelist())) != len(entries) or archive.getinfo(MANIFEST).file_size > MAX_MANIFEST:
        raise ValidationError("Invalid archive")
    _check_quota(entries, archive.getinfo(MANIFEST).file_size)


def _check_quota(entries: list[ZipInfo], manifest_size: int) -> None:
    total = sum(info.file_size for info in entries) - manifest_size
    if total > get_settings().file_storage_quota_bytes:
        raise ConflictError("This backup exceeds your file storage quota.")


def _read_manifest(archive: ZipFile) -> tuple[Tables, set[str]]:
    _check_entries(archive)
    manifest = json.loads(archive.read(MANIFEST))
    if manifest["version"] != 1 or not isinstance(manifest["covers"], list):
        raise ValidationError("Unsupported backup format")
    tables = manifest["tables"]
    decode_tables(tables)
    return tables, set(manifest["covers"])


def read_archive(file: IO[bytes], owner: UUID, created: list[Path]) -> RestoredLibrary:
    uploads = _RestoreMedia(owner, created)
    ids = uploads.ids
    try:
        with ZipFile(file) as archive:
            tables, covers = _read_manifest(archive)
            uploads.load_books(archive, tables, covers)
            for book in tables["removed_books"]:
                url = book["cover_image_url"] or ""
                if url.startswith(THUMBNAIL):
                    source_bytes = base64.b64decode(url[len(THUMBNAIL) :], validate=True)
                    uploads.add(BytesIO(source_bytes), book, ids.reference("books", book["id"]))
                    book["cover_image_url"] = None
            ids.remap(tables, owner)
            return RestoredLibrary(tables, ids, uploads.assets)
    except (AttributeError, BadZipFile, EOFError, KeyError, TypeError, ValueError, RecursionError) as exc:
        raise ValidationError("Invalid or damaged backup") from exc
