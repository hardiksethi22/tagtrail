"""Offline unit tests for TagTrail self-hosted server."""
from __future__ import annotations

import base64
import importlib.util
import json
import os
import tempfile
import threading
import unittest
import urllib.error
import urllib.request
from http.server import ThreadingHTTPServer
from pathlib import Path
from unittest.mock import patch

SERVER_PATH = Path(__file__).resolve().parent.parent / "server.py"
SPEC = importlib.util.spec_from_file_location("tagtrail_selfhost_server", SERVER_PATH)
assert SPEC and SPEC.loader
selfhost = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(selfhost)


class SelfHostTests(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.data_dir = Path(self._tmp.name)
        self.service = selfhost.TagTrailService(
            data_dir=self.data_dir,
            access_token="secret-test-token",
            poll_interval_seconds=0,
        )
        self.server = ThreadingHTTPServer(("127.0.0.1", 0), selfhost.make_handler(self.service))
        self.port = self.server.server_address[1]
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()

    def tearDown(self):
        self.server.shutdown()
        self.server.server_close()
        self.thread.join(timeout=2)
        self.service.close()
        self._tmp.cleanup()

    def _req(self, method: str, path: str, body=None, headers=None):
        data = json.dumps(body).encode("utf-8") if body is not None else None
        hdrs = {"Content-Type": "application/json"}
        if headers:
            hdrs.update(headers)
        req = urllib.request.Request(f"http://127.0.0.1:{self.port}{path}", data=data, headers=hdrs, method=method)
        try:
            with urllib.request.urlopen(req, timeout=5) as resp:
                return resp.status, dict(resp.headers), resp.read()
        except urllib.error.HTTPError as err:
            return err.code, dict(err.headers), err.read()

    def test_encrypted_store_permissions_and_roundtrip(self):
        self.service.store.save_json("google", {"username": "u@example.com", "aas_token": "tok"})
        key_mode = os.stat(self.data_dir / ".credential-key").st_mode & 0o777
        enc_mode = os.stat(self.data_dir / "google.enc").st_mode & 0o777
        self.assertEqual(key_mode, 0o600)
        self.assertEqual(enc_mode, 0o600)
        self.assertEqual(self.service.store.load_json("google")["username"], "u@example.com")

    def test_auth_gate_and_session_cookie_login(self):
        code, _, _ = self._req("GET", "/healthz")
        self.assertEqual(code, 200)

        code, _, _ = self._req("GET", "/api/status")
        self.assertEqual(code, 401)

        code, _, _ = self._req("POST", "/api/login", {"token": "wrong"})
        self.assertEqual(code, 401)

        code, headers, _ = self._req("POST", "/api/login", {"token": "secret-test-token"})
        self.assertEqual(code, 200)
        cookie = headers.get("Set-Cookie", "")
        self.assertIn("HttpOnly", cookie)
        self.assertIn("SameSite=Strict", cookie)
        session_pair = cookie.split(";")[0]

        code, _, raw = self._req("GET", "/api/status", headers={"Cookie": session_pair})
        self.assertEqual(code, 200)
        payload = json.loads(raw)
        self.assertFalse(payload["google_connected"])
        self.assertFalse(payload["apple_connected"])

    def test_devices_sightings_dedup_and_csv_sanitization(self):
        self.service.db.upsert_devices("google-profile", [
            {"id": "phone:123", "name": "=CMD|calc", "network": "google", "kind": "phone"},
        ])
        now_ms = 1_760_000_000_000
        inserted1, prev1 = self.service.db.insert_sightings("phone:123", [{
            "kind": "geographic", "latitude": 37.7749, "longitude": -122.4194,
            "accuracy": 12.0, "provider_timestamp_ms": now_ms,
            "timestamp_provenance": "provider", "source": "google-find-my",
        }], now_ms)
        inserted2, prev2 = self.service.db.insert_sightings("phone:123", [{
            "kind": "geographic", "latitude": 37.7749, "longitude": -122.4194,
            "accuracy": 12.0, "provider_timestamp_ms": now_ms,
            "timestamp_provenance": "provider", "source": "google-find-my",
        }], now_ms)
        self.assertEqual(inserted1, 1)
        self.assertIsNone(prev1)
        self.assertEqual(inserted2, 0)
        self.assertIsNotNone(prev2)

        csv_text = self.service.db.export_csv("phone:123")
        self.assertIn("'=CMD|calc", csv_text)

        code, _, raw = self._req("GET", "/api/export.csv?device_id=phone:123", headers={"Authorization": "Bearer secret-test-token"})
        self.assertEqual(code, 200)
        self.assertIn(b"'=CMD|calc", raw)

    def test_poll_routes_apple_and_google_and_triggers_webhook(self):
        self.service.webhook_url = "https://example.invalid/hook"
        self.service.db.upsert_devices("apple-profile", [
            {"id": "icloud:abc", "name": "iPhone", "network": "apple", "kind": "phone"},
        ])
        # Seed prior sighting far away to verify movement webhook triggers
        self.service.db.insert_sightings("icloud:abc", [{
            "kind": "geographic", "latitude": 37.7749, "longitude": -122.4194,
            "accuracy": 10.0, "provider_timestamp_ms": 1_760_000_000_000,
            "timestamp_provenance": "provider", "source": "apple-find-my",
        }], 1_760_000_000_000)

        mock_apple = {
            "sightings": [{
                "kind": "geographic", "latitude": 37.7849, "longitude": -122.4194,
                "accuracy": 10.0, "provider_timestamp_ms": 1_760_000_060_000,
                "timestamp_provenance": "provider", "source": "apple-find-my",
            }],
            "rejected_count": 0,
        }
        with patch.object(self.service, "_run_apple_adapter", return_value=mock_apple), \
             patch("urllib.request.urlopen") as mock_open:
            result = self.service.poll_device("icloud:abc")
        self.assertEqual(result["inserted"], 1)
        mock_open.assert_called_once()
        sent_req = mock_open.call_args[0][0]
        self.assertEqual(sent_req.full_url, "https://example.invalid/hook")
        self.assertIn(b"movement_detected", sent_req.data)

    def test_import_apple_accessory_and_static_traversal_block(self):
        mock_res = {
            "id": "airtag:demo123",
            "name": "Backpack AirTag",
            "model": "AirTag",
            "accessory": {"master_key": "aa"},
        }
        with patch.object(self.service, "_run_apple_adapter", return_value=mock_res):
            code, _, raw = self._req(
                "POST", "/api/apple/accessory",
                {"filename": "tag.plist", "base64": base64.b64encode(b"plist").decode()},
                headers={"X-TagTrail-Token": "secret-test-token"},
            )
        self.assertEqual(code, 200)
        self.assertEqual(json.loads(raw)["id"], "airtag:demo123")
        self.assertEqual(len(self.service.db.list_devices()), 1)

        code, _, _ = self._req("GET", "/../../etc/passwd")
        self.assertEqual(code, 404)

    def test_static_prefix_traversal_blocked(self):
        sibling = self.data_dir / "static-secret"
        sibling.mkdir(exist_ok=True)
        (sibling / "secret.txt").write_text("top-secret", encoding="utf-8")
        with patch.object(selfhost, "STATIC_DIR", self.data_dir / "static"):
            (self.data_dir / "static").mkdir(exist_ok=True)
            code, _, _ = self._req("GET", "/../static-secret/secret.txt")
        self.assertEqual(code, 404)

    def test_devices_expose_latest_provider_timestamp_and_webhook_ingested_fallback(self):
        self.service.db.upsert_devices("apple-profile", [
            {"id": "icloud:p1", "name": "Phone", "network": "apple", "kind": "phone"},
            {"id": "icloud:p2", "name": "Keys", "network": "apple", "kind": "tracker"},
        ])
        self.service.db.insert_sightings("icloud:p1", [{
            "kind": "geographic", "latitude": 37.7749, "longitude": -122.4194,
            "accuracy": 10.0, "provider_timestamp_ms": None,
            "timestamp_provenance": "unknown", "source": "apple-find-my",
        }], 1_760_000_000_000)
        self.service.db.insert_sightings("icloud:p2", [{
            "kind": "geographic", "latitude": 37.7749, "longitude": -122.4194,
            "accuracy": 10.0, "provider_timestamp_ms": 1_760_000_005_000,
            "timestamp_provenance": "provider", "source": "apple-find-my",
        }], 1_760_000_006_000)

        code, _, raw = self._req("GET", "/api/devices", headers={"Authorization": "Bearer secret-test-token"})
        self.assertEqual(code, 200)
        by_id = {d["id"]: d for d in json.loads(raw)["devices"]}
        self.assertIsNone(by_id["icloud:p1"]["latest_provider_timestamp_ms"])
        self.assertEqual(by_id["icloud:p1"]["latest_time_ms"], 1_760_000_000_000)
        self.assertEqual(by_id["icloud:p2"]["latest_provider_timestamp_ms"], 1_760_000_005_000)

        self.service.webhook_url = "https://example.invalid/hook"
        mock_sightings = [
            {
                "kind": "geographic", "latitude": 37.7749, "longitude": -122.4194,
                "accuracy": 10.0, "provider_timestamp_ms": None, "ingested_at_ms": 1_760_000_010_000,
            },
            {
                "kind": "geographic", "latitude": 37.7900, "longitude": -122.4194,
                "accuracy": 10.0, "provider_timestamp_ms": None, "ingested_at_ms": 1_760_000_020_000,
            },
        ]
        with patch("urllib.request.urlopen") as mock_open:
            self.service._maybe_notify_movement(
                by_id["icloud:p1"],
                {"latitude": 37.7749, "longitude": -122.4194},
                mock_sightings,
            )
        mock_open.assert_called_once()
        payload = json.loads(mock_open.call_args[0][0].data.decode("utf-8"))
        self.assertGreater(payload["distance_meters"], 1000.0)

    def test_settings_persistence_validation_and_retention(self):
        auth = {"Authorization": "Bearer secret-test-token"}
        code, _, raw = self._req("GET", "/api/settings", headers=auth)
        self.assertEqual(code, 200)
        defaults = json.loads(raw)
        self.assertFalse(defaults["reverse_geocoding_enabled"])
        self.assertEqual(defaults["map_style"], "standard")
        self.assertTrue(defaults["grouped_sightings"])

        code, _, _ = self._req("POST", "/api/settings", {"poll_interval_seconds": 15}, headers=auth)
        self.assertEqual(code, 400)
        code, _, _ = self._req("POST", "/api/settings", {"map_style": "terrain"}, headers=auth)
        self.assertEqual(code, 400)

        self.service.db.upsert_devices("google-profile", [
            {"id": "d1", "name": "Keys", "network": "google", "kind": "tracker"},
        ])
        import time
        old_ms = int(time.time() * 1000) - 40 * 86_400_000
        new_ms = int(time.time() * 1000) - 1000
        self.service.db.insert_sightings("d1", [
            {"kind": "geographic", "latitude": 1.0, "longitude": 1.0, "accuracy": 5.0, "provider_timestamp_ms": old_ms, "timestamp_provenance": "provider", "source": "google-find-my"},
            {"kind": "geographic", "latitude": 2.0, "longitude": 2.0, "accuracy": 5.0, "provider_timestamp_ms": new_ms, "timestamp_provenance": "provider", "source": "google-find-my"},
        ], new_ms)

        code, _, raw = self._req("POST", "/api/settings", {
            "poll_interval_seconds": 300,
            "movement_threshold_meters": 250,
            "retention_days": 30,
            "reverse_geocoding_enabled": True,
            "map_style": "hybrid",
            "grouped_sightings": False,
        }, headers=auth)
        self.assertEqual(code, 200)
        saved = json.loads(raw)
        self.assertEqual(saved["poll_interval_seconds"], 300)
        self.assertEqual(saved["map_style"], "hybrid")
        self.assertFalse(saved["grouped_sightings"])
        self.assertTrue(saved["reverse_geocoding_enabled"])
        self.assertEqual(len(self.service.db.query_sightings("d1", window="all")), 1)

    def test_device_tracking_toggle(self):
        auth = {"Authorization": "Bearer secret-test-token"}
        code, _, _ = self._req("POST", "/api/device/tracking", {"device_id": "missing", "tracking_enabled": False}, headers=auth)
        self.assertEqual(code, 404)

        self.service.db.upsert_devices("google-profile", [
            {"id": "d1", "name": "Keys", "network": "google", "kind": "tracker"},
        ])
        code, _, raw = self._req("POST", "/api/device/tracking", {"device_id": "d1", "tracking_enabled": False}, headers=auth)
        self.assertEqual(code, 200)
        self.assertEqual(json.loads(raw)["tracking_enabled"], 0)
        self.assertEqual(self.service.db.get_device("d1")["tracking_enabled"], 0)

    def test_reverse_geocode_opt_in_and_cached(self):
        auth = {"Authorization": "Bearer secret-test-token"}
        code, _, raw = self._req("GET", "/api/geocode?lat=37.7749&lon=-122.4194", headers=auth)
        self.assertEqual(code, 200)
        self.assertTrue(json.loads(raw)["disabled"])

        self.service.update_settings({"reverse_geocoding_enabled": True})
        fake_resp_bytes = json.dumps({"address": {"road": "Market St", "city": "San Francisco"}}).encode("utf-8")

        class _FakeResp:
            def read(self):
                return fake_resp_bytes
            def __enter__(self):
                return self
            def __exit__(self, *_):
                return False

        with patch("urllib.request.urlopen", return_value=_FakeResp()) as mock_open:
            r1 = self.service.reverse_geocode(37.77491, -122.41941)
            self.assertEqual(r1, {"label": "Market St, San Francisco", "cached": False})
            r2 = self.service.reverse_geocode(37.77494, -122.41944)
            self.assertEqual(r2, {"label": "Market St, San Francisco", "cached": True})
            self.assertEqual(mock_open.call_count, 1)
        code, _, raw = self._req("GET", "/api/geocode?lat=37.77491&lon=-122.41941", headers=auth)
        self.assertEqual(code, 200)
        self.assertEqual(json.loads(raw), {"label": "Market St, San Francisco", "cached": True})

    def test_poll_stream_emits_ndjson_progress_and_result(self):
        auth = {"Authorization": "Bearer secret-test-token"}
        self.service.db.upsert_devices("apple-profile", [
            {"id": "icloud:s1", "name": "iPhone", "network": "apple", "kind": "phone"},
        ])

        def fake_adapter(req, on_progress=None):
            if on_progress:
                on_progress("fcm-connecting")
                on_progress("push-received")
            return {
                "sightings": [{
                    "kind": "geographic", "latitude": 37.7749, "longitude": -122.4194,
                    "accuracy": 10.0, "provider_timestamp_ms": 1_760_000_000_000,
                    "timestamp_provenance": "provider", "source": "apple-find-my",
                }],
                "rejected_count": 0,
            }

        with patch.object(self.service, "_run_apple_adapter", side_effect=fake_adapter):
            code, headers, raw = self._req("POST", "/api/poll/stream", {"device_id": "icloud:s1"}, headers=auth)
        self.assertEqual(code, 200)
        self.assertIn("application/x-ndjson", headers.get("Content-Type", ""))
        events = [json.loads(line) for line in raw.decode("utf-8").splitlines() if line.strip()]
        self.assertEqual(events[0], {"event": "progress", "stage": "fcm-connecting"})
        self.assertEqual(events[1], {"event": "progress", "stage": "push-received"})
        self.assertEqual(events[2], {"event": "result", "inserted": 1, "rejected_count": 0})
        dev = self.service.db.get_device("icloud:s1")
        self.assertIsNotNone(dev["last_success_ms"])
        self.assertIsNone(dev["last_error"])

    def test_session_persists_across_service_restart_and_logout_revokes(self):
        code, headers, _ = self._req("POST", "/api/login", {"token": "secret-test-token"})
        self.assertEqual(code, 200)
        cookie = headers.get("Set-Cookie", "")
        self.assertIn("Max-Age=2592000", cookie)
        session_pair = cookie.split(";")[0]

        restarted = selfhost.TagTrailService(
            data_dir=self.data_dir,
            access_token="secret-test-token",
            poll_interval_seconds=0,
        )
        try:
            sid = session_pair.split("=", 1)[1]
            self.assertTrue(restarted.verify_session(sid))
            restarted.clear_session(sid)
            self.assertFalse(restarted.verify_session(sid))
        finally:
            restarted.close()


if __name__ == "__main__":
    unittest.main()
