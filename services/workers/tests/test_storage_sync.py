import json
import re
import threading
from datetime import UTC, datetime, timedelta
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import unquote

import pytest

from suskii_workers.backup import cli, storage_sync
from suskii_workers.backup.storage import LocalStorage
from suskii_workers.backup.storage_sync import SupabaseStorageSource, sync_bucket, sync_buckets

KEY = "sb_secret_test"
REPO = Path(__file__).resolve().parents[3]
# Created by migrations but deliberately not mirrored. meet-inbox and meet-verify wait on the DPIA
# decision; dispute-evidence waits on OD-76, because the mirror keeps a deleted object for 120 days
# and the retention purge would not reach the copy (ADR-0058).
NOT_MIRRORED = {"dispute-evidence", "meet-inbox", "meet-verify"}


class FakeStorage:
    """In-memory stand-in for the Supabase Storage list and download endpoints."""

    def __init__(self):
        self.buckets: dict[str, dict[str, bytes]] = {}
        self.lie_about_size: set[str] = set()
        self.fail_listing: dict[str, int] = {}  # bucket -> offset whose page answers 500
        self.list_calls = 0

    def list(self, bucket: str, prefix: str, limit: int, offset: int) -> list[dict]:
        self.list_calls += 1
        files, folders = [], set()
        for path in sorted(self.buckets.get(bucket, {})):
            if not path.startswith(prefix):
                continue
            rest = path[len(prefix) :]
            if "/" in rest:
                folders.add(rest.split("/", 1)[0])
            else:
                files.append(rest)
        entries = [{"name": f, "id": None, "metadata": None} for f in sorted(folders)]
        for name in files:
            data = self.buckets[bucket][prefix + name]
            size = len(data) + (1 if prefix + name in self.lie_about_size else 0)
            etag = f'"{abs(hash(data)) % 10**12}"'
            entries.append(
                {"name": name, "id": f"id-{prefix}{name}", "metadata": {"eTag": etag, "size": size}}
            )
        entries.sort(key=lambda e: e["name"])
        return entries[offset : offset + limit]


@pytest.fixture
def fake(monkeypatch):
    state = FakeStorage()

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def _authorised(self) -> bool:
            ok = self.headers.get("apikey") == KEY and self.headers.get("Authorization") == f"Bearer {KEY}"
            if not ok:
                self.send_response(401)
                self.end_headers()
            return ok

        def _json(self, status: int, payload: object) -> None:
            body = json.dumps(payload).encode()
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            self.end_headers()
            self.wfile.write(body)

        def do_POST(self):
            if not self._authorised():
                return
            bucket = unquote(self.path.removeprefix("/storage/v1/object/list/"))
            body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            if state.fail_listing.get(bucket) == body["offset"]:
                self._json(500, {"statusCode": "500", "error": "internal"})
                return
            self._json(200, state.list(bucket, body["prefix"], body["limit"], body["offset"]))

        def do_GET(self):
            if not self._authorised():
                return
            if self.path.startswith("/storage/v1/bucket/"):
                bucket = unquote(self.path.removeprefix("/storage/v1/bucket/"))
                if bucket in state.buckets:
                    self._json(200, {"id": bucket, "name": bucket, "public": False})
                else:
                    self._json(400, {"statusCode": "404", "error": "Bucket not found"})
                return
            bucket, path = unquote(self.path.removeprefix("/storage/v1/object/")).split("/", 1)
            data = state.buckets[bucket][path]
            self.send_response(200)
            self.end_headers()
            self.wfile.write(data)

    server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    monkeypatch.setattr(storage_sync, "PAGE_SIZE", 3)
    state.source = SupabaseStorageSource(f"http://127.0.0.1:{server.server_address[1]}", KEY, timeout_s=5)
    yield state
    server.shutdown()


NOW = datetime(2026, 9, 17, 3, 15, tzinfo=UTC)


def latest_index(storage: LocalStorage, bucket: str) -> dict:
    keys = storage.list_keys(f"storage/test/{bucket}/index/")
    return json.loads(storage.get_bytes(max(keys)))


def test_first_sync_copies_every_object_across_folders_and_pages(fake, tmp_path: Path):
    fake.buckets["proofs"] = {f"jobs/{i:02d}/photo.jpg": f"img{i}".encode() for i in range(7)}
    fake.buckets["proofs"]["root.txt"] = b"root"
    storage = LocalStorage(tmp_path)

    result = sync_bucket(fake.source, storage, "test", "proofs", NOW)

    assert (result.copied, result.unchanged, result.failed) == (8, 0, [])
    index = latest_index(storage, "proofs")["objects"]
    assert set(index) == set(fake.buckets["proofs"])
    assert storage.get_bytes(index["jobs/03/photo.jpg"]["key"]) == b"img3"


def test_second_sync_copies_only_changes_and_keeps_history(fake, tmp_path: Path):
    fake.buckets["receipts"] = {"a.jpg": b"one", "b.jpg": b"two"}
    storage = LocalStorage(tmp_path)
    sync_bucket(fake.source, storage, "test", "receipts", NOW)
    first_key = latest_index(storage, "receipts")["objects"]["a.jpg"]["key"]

    fake.buckets["receipts"]["a.jpg"] = b"one, edited"
    result = sync_bucket(fake.source, storage, "test", "receipts", NOW + timedelta(days=1))

    assert (result.copied, result.unchanged) == (1, 1)
    new_key = latest_index(storage, "receipts")["objects"]["a.jpg"]["key"]
    assert new_key != first_key
    assert storage.get_bytes(first_key) == b"one"
    assert storage.get_bytes(new_key) == b"one, edited"


def test_objects_deleted_at_source_are_marked_not_removed(fake, tmp_path: Path):
    fake.buckets["chat-media"] = {"x.png": b"x", "y.png": b"y"}
    storage = LocalStorage(tmp_path)
    sync_bucket(fake.source, storage, "test", "chat-media", NOW)

    del fake.buckets["chat-media"]["x.png"]
    result = sync_bucket(fake.source, storage, "test", "chat-media", NOW + timedelta(days=1))
    again = sync_bucket(fake.source, storage, "test", "chat-media", NOW + timedelta(days=2))

    assert result.deleted_in_source == 1
    assert again.deleted_in_source == 0
    entry = latest_index(storage, "chat-media")["objects"]["x.png"]
    assert entry["deleted_at"] == (NOW + timedelta(days=1)).isoformat()
    assert storage.get_bytes(entry["key"]) == b"x"


def test_a_size_mismatch_fails_that_object_and_keeps_the_previous_copy(fake, tmp_path: Path):
    fake.buckets["avatars"] = {"u1.png": b"face"}
    storage = LocalStorage(tmp_path)
    sync_bucket(fake.source, storage, "test", "avatars", NOW)

    fake.buckets["avatars"]["u1.png"] = b"new face"
    fake.lie_about_size.add("u1.png")
    result = sync_bucket(fake.source, storage, "test", "avatars", NOW + timedelta(days=1))

    assert not result.ok
    assert result.failed == ["u1.png: ValueError"]
    assert storage.get_bytes(latest_index(storage, "avatars")["objects"]["u1.png"]["key"]) == b"face"


def test_kyc_documents_never_go_to_the_general_backup_bucket(fake, tmp_path: Path):
    fake.buckets["kyc-docs"] = {"u1/id.jpg": b"id"}
    general = LocalStorage(tmp_path / "general")
    with pytest.raises(ValueError, match="kyc-docs requires its own destination"):
        sync_buckets(fake.source, general, None, "test", ["kyc-docs"], NOW)

    kyc = LocalStorage(tmp_path / "kyc")
    sync_buckets(fake.source, general, kyc, "test", ["kyc-docs"], NOW)
    assert general.list_keys("") == []
    copies = kyc.list_keys("storage/test/kyc-docs/objects/")
    assert len(copies) == 1 and copies[0].startswith("storage/test/kyc-docs/objects/u1/id.jpg@")


def test_an_object_restored_with_identical_content_reuses_its_existing_copy(fake, tmp_path: Path):
    fake.buckets["proofs"] = {"p.jpg": b"same"}
    storage = LocalStorage(tmp_path)
    sync_bucket(fake.source, storage, "test", "proofs", NOW)
    del fake.buckets["proofs"]["p.jpg"]
    sync_bucket(fake.source, storage, "test", "proofs", NOW + timedelta(days=1))

    fake.buckets["proofs"]["p.jpg"] = b"same"
    written: list[str] = []
    original_put = storage.put_file
    storage.put_file = lambda local, key: (written.append(key), original_put(local, key))
    result = sync_bucket(fake.source, storage, "test", "proofs", NOW + timedelta(days=2))

    assert (result.copied, result.failed, written) == (1, [], [])
    assert "deleted_at" not in latest_index(storage, "proofs")["objects"]["p.jpg"]


def test_requests_carry_the_api_key_headers(fake, tmp_path: Path):
    fake.buckets["proofs"] = {"a": b"a"}
    wrong = SupabaseStorageSource(fake.source._base.removesuffix("/storage/v1"), "wrong-key", timeout_s=5)
    with pytest.raises(Exception, match="401"):
        list(wrong.list_objects("proofs"))


def test_a_missing_bucket_fails_alone_and_the_others_still_sync(fake, tmp_path: Path):
    fake.buckets["avatars"] = {"u1.png": b"face"}
    fake.buckets["receipts"] = {"r.jpg": b"receipt"}
    storage = LocalStorage(tmp_path)

    results = sync_buckets(fake.source, storage, None, "test", ["avatars", "proofs", "receipts"], NOW)

    assert [r.bucket for r in results] == ["avatars", "proofs", "receipts"]
    avatars, missing, receipts = results
    assert avatars.ok and receipts.ok and receipts.copied == 1
    assert missing.failed == ["<bucket>: HTTPError 400"]
    assert not missing.ok and not missing.listing_complete
    assert storage.list_keys("storage/test/proofs/") == []


def test_a_listing_that_breaks_part_way_marks_nothing_deleted(fake, tmp_path: Path):
    fake.buckets["chat-media"] = {f"m{i}.png": f"m{i}".encode() for i in range(7)}
    storage = LocalStorage(tmp_path)
    sync_bucket(fake.source, storage, "test", "chat-media", NOW)

    fake.buckets["chat-media"]["m0.png"] = b"m0, edited"
    fake.fail_listing["chat-media"] = 3  # the second page of three
    broken = sync_bucket(fake.source, storage, "test", "chat-media", NOW + timedelta(days=1))

    assert broken.failed == ["<listing>: HTTPError 500"]
    assert not broken.ok and not broken.listing_complete
    assert (broken.copied, broken.unchanged, broken.deleted_in_source) == (1, 2, 0)
    index = latest_index(storage, "chat-media")
    assert index["listing_complete"] is False
    assert set(index["objects"]) == set(fake.buckets["chat-media"])
    assert not any(entry.get("deleted_at") for entry in index["objects"].values())
    assert storage.get_bytes(index["objects"]["m0.png"]["key"]) == b"m0, edited"

    del fake.fail_listing["chat-media"]
    again = sync_bucket(fake.source, storage, "test", "chat-media", NOW + timedelta(days=2))
    assert again.ok and again.listing_complete
    assert (again.copied, again.unchanged, again.deleted_in_source) == (0, 7, 0)


def test_a_destination_error_in_one_bucket_does_not_stop_the_others(fake, tmp_path: Path):
    fake.buckets["avatars"] = {"u1.png": b"face"}
    fake.buckets["receipts"] = {"r.jpg": b"receipt"}
    storage = LocalStorage(tmp_path)
    original = storage.put_bytes

    def refuse_avatars(data: bytes, key: str, content_type: str) -> None:
        if key.startswith("storage/test/avatars/"):
            raise RuntimeError("destination refused the write")
        original(data, key, content_type)

    storage.put_bytes = refuse_avatars
    avatars, receipts = sync_buckets(fake.source, storage, None, "test", ["avatars", "receipts"], NOW)

    assert avatars.failed == ["<bucket>: RuntimeError"] and not avatars.listing_complete
    assert receipts.ok and receipts.copied == 1


def test_cli_records_a_failed_bucket_and_exits_non_zero(fake, tmp_path: Path, monkeypatch, capsys):
    fake.buckets["avatars"] = {"u1.png": b"face"}
    recorded: list[tuple] = []
    monkeypatch.setattr(
        cli, "_record_health", lambda url, key, ok, detail: recorded.append((key, ok, detail))
    )
    monkeypatch.setenv("SUSKII_ENV", "test")
    monkeypatch.setenv("BACKUP_STORAGE_URL", (tmp_path / "backup").as_uri())
    monkeypatch.setenv("SUPABASE_URL", fake.source._base.removesuffix("/storage/v1"))
    monkeypatch.setenv("SUPABASE_SECRET_KEY", KEY)
    monkeypatch.setenv("STORAGE_SYNC_BUCKETS", "proofs,avatars")

    assert cli.main(["storage-sync"]) == 1

    ((key, ok, detail),) = recorded
    assert (key, ok) == ("storage_sync", False)
    assert detail["buckets"]["proofs"]["listing_complete"] is False
    assert detail["buckets"]["proofs"]["failed"] == ["<bucket>: HTTPError 400"]
    assert detail["buckets"]["avatars"]["copied"] == 1
    assert detail["buckets"]["avatars"]["listing_complete"] is True
    logged = json.loads(capsys.readouterr().out.strip().splitlines()[-1])
    assert (logged["level"], logged["ok"]) == ("error", False)


def test_the_default_bucket_list_matches_the_buckets_the_migrations_create():
    created: set[str] = set()
    for migration in (REPO / "supabase" / "migrations").glob("*.sql"):
        text = migration.read_text(encoding="utf-8")
        for insert in re.findall(r"INSERT INTO storage\.buckets[^;]*;", text, flags=re.IGNORECASE):
            created |= set(re.findall(r"\(\s*'([a-z0-9-]+)'", insert))
    variables = (REPO / "infra" / "terraform" / "modules" / "environment" / "variables.tf").read_text(
        encoding="utf-8"
    )
    default = re.search(r'variable "storage_sync_buckets" \{.*?default\s*=\s*\[(.*?)\]', variables, re.S)
    assert default, "storage_sync_buckets has no default list"
    listed = set(re.findall(r'"([a-z0-9-]+)"', default.group(1)))

    assert "job-proofs" in created and len(created) >= 9
    assert listed <= created, f"listed but no migration creates them: {sorted(listed - created)}"
    assert created - listed == NOT_MIRRORED, f"created but not mirrored: {sorted(created - listed)}"
