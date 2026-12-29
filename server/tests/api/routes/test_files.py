"""Resource bounds for the multipart file endpoint."""

import hashlib

from papyrus.config import get_settings


async def test_file_upload_hashes_within_quota_and_rejects_larger_files(client, auth_headers, monkeypatch):
    monkeypatch.setattr(get_settings(), "file_storage_quota_bytes", 4)

    async def upload(content):
        return await client.post("/v1/files/upload", headers=auth_headers, files={"file": ("sample.epub", content)})

    accepted = await upload(b"book")
    assert accepted.status_code == 201
    assert accepted.json()["file_hash"] == hashlib.sha256(b"book").hexdigest()
    assert accepted.json()["file_size"] == 4
    assert (await upload(b"books")).status_code == 413


async def test_file_upload_bounds_multipart_body_without_content_length(client, auth_headers, monkeypatch):
    monkeypatch.setattr(get_settings(), "file_storage_quota_bytes", 4)

    async def body():
        yield b'--test\r\nContent-Disposition: form-data; name="file"; filename="book.txt"\r\n\r\n'
        yield bytes(65536)
        yield b"\r\n--test--\r\n"

    response = await client.post(
        "/v1/files/upload",
        headers={**auth_headers, "Content-Type": "multipart/form-data; boundary=test"},
        content=body(),
    )

    assert response.status_code == 413


async def test_file_upload_rejects_malformed_length_before_parsing(client, auth_headers):
    response = await client.post(
        "/v1/files/upload",
        headers={**auth_headers, "Content-Length": "invalid"},
        files={"file": ("sample.epub", b"book")},
    )

    assert response.status_code == 400
