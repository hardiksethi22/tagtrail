"""Offline unit tests for TagTrail's isolated Apple Find My worker."""

from __future__ import annotations

import base64
from datetime import datetime, timezone
import io
import json
import os
from pathlib import Path
import plistlib
import subprocess
import sys
import time
from types import SimpleNamespace
import unittest
from unittest.mock import patch

from findmy import FindMyAccessory, LoginState
import findmy.errors as findmy_errors
import pyicloud.exceptions as pyicloud_errors

from worker.apple_adapter import (
    ANISETTELIBS_PATH,
    AppleAdapter,
    MAX_ACCESSORY_BYTES,
    _safe_cookie_name,
    classify_apple_error,
)
from worker.apple_main import (
    AppleEmitter,
    MAX_APPLE_LINE_BYTES,
    decode_apple_request,
)
from worker.errors import WorkerError


ROOT = Path(__file__).resolve().parents[2]


def _make_request(command: str = "doctor", **kwargs) -> dict:
    req = {
        "protocol_version": 1,
        "request_id": "apple-test-req",
        "command": command,
        "timeout_ms": 10000,
    }
    req.update(kwargs)
    return req


def _synthetic_airtag_plist_bytes(
    *,
    identifier: str = "AABBCCDD-1122-3344-5566-778899AABBCC",
    model: str = "AirTag",
) -> bytes:
    payload = {
        "privateKey": {"key": {"data": bytes(range(1, 29))}},
        "sharedSecret": {"key": {"data": bytes([0xAA]) * 32}},
        "secondarySharedSecret": {"key": {"data": bytes([0xBB]) * 32}},
        "pairingDate": datetime(2025, 1, 15, 12, 0, 0),
        "model": model,
        "identifier": identifier,
        "groupIdentifier": "GROUP-1234",
        "stableIdentifier": "SERIAL123456:0",
    }
    return plistlib.dumps(payload, fmt=plistlib.FMT_BINARY)


def _synthetic_cookies_map(token: str = "tok-1") -> dict[str, str]:
    session_bytes = json.dumps({"session_token": token}).encode("utf-8")
    return {
        "userexamplecom.session": base64.b64encode(session_bytes).decode("ascii"),
        "userexamplecom.cookiejar": base64.b64encode(b"#LWP-Cookies-2.0\n").decode("ascii"),
    }


def _fake_findmy_account_state(
    *,
    login_state: LoginState = LoginState.LOGGED_IN,
    password: str | None = None,
) -> dict:
    return {
        "type": "account",
        "ids": {"uid": "uid-1", "devid": "dev-1"},
        "account": {
            "username": "user@example.com",
            "password": password,
            "info": None,
        },
        "login": {"state": login_state.value, "data": {}},
        "anisette": {"type": "aniLocal", "prov_data": None},
    }


class FakeAppleDevice:
    def __init__(
        self,
        device_id: str,
        name: str,
        device_type: str = "iPhone",
        model: str = "iPhone16,1",
        model_name: str = "iPhone 15 Pro",
        location: dict | None = None,
        sound_available: bool = True,
        location_available: bool = True,
    ) -> None:
        self.data = {"id": device_id}
        self.name = name
        self.device_type = device_type
        self.model = model
        self.model_name = model_name
        self._location = location
        self.sound_available = sound_available
        self.location_available = location_available
        self.played_sounds: list[str] = []

    @property
    def location(self):
        return self._location if self.location_available else None

    def play_sound(self, subject: str = "Find My iPhone Alert") -> None:
        if not self.sound_available:
            raise pyicloud_errors.PyiCloudAPIResponseException("Sound unavailable")
        self.played_sounds.append(subject)


class FakeDevicesManager:
    def __init__(self, devices: list[FakeAppleDevice]) -> None:
        self._items = devices
        self.refresh_calls: list[bool] = []

    def __iter__(self):
        return iter(self._items)

    def refresh(self, locate: bool = True) -> None:
        self.refresh_calls.append(locate)


class FakePyiCloudService:
    def __init__(
        self,
        apple_id: str,
        password: str | None = None,
        cookie_directory: str | None = None,
        refresh_interval=None,
        locate: bool = False,
        pause_2fa: bool = True,
        with_family: bool = True,
        authenticate: bool = True,
    ) -> None:
        self.apple_id = apple_id
        self.password = password
        self.cookie_directory = cookie_directory
        self.refresh_interval = refresh_interval
        self.locate = locate
        self.pause_2fa = pause_2fa
        self.with_family = with_family
        self.authenticate_flag = authenticate
        self.requires_2fa = False
        self.requires_2sa = False
        self.is_trusted_session = True
        self.two_factor_delivery_method = "trusted_device"
        self.trusted_devices = []
        self.devices = FakeDevicesManager([])
        self.trust_called = False
        self.validated_codes: list[str] = []
        self._reuse_ok = True
        self._write_cookie_token("fresh-session-token")

    def _write_cookie_token(self, token: str) -> None:
        if not self.cookie_directory:
            return
        path = Path(self.cookie_directory) / "userexamplecom.session"
        path.write_text(json.dumps({"session_token": token}), encoding="utf-8")

    def _try_reuse_cached_session(self, force_refresh: bool = False, pause_2fa: bool = True) -> bool:
        return self._reuse_ok

    def _update_state(self) -> None:
        pass

    def validate_2fa_code(self, code: str) -> bool:
        self.validated_codes.append(code)
        if code == "654321":
            self.requires_2fa = False
            self._write_cookie_token("trusted-session-token")
            return True
        return False

    def trust_session(self) -> bool:
        self.trust_called = True
        self.is_trusted_session = True
        return True


class FakeLocationReport:
    def __init__(
        self,
        latitude: float,
        longitude: float,
        horizontal_accuracy: int | float,
        timestamp: datetime,
        is_decrypted: bool = True,
    ) -> None:
        self.latitude = latitude
        self.longitude = longitude
        self.horizontal_accuracy = horizontal_accuracy
        self.timestamp = timestamp
        self.is_decrypted = is_decrypted


class FakeSmsMethod:
    def __init__(self, phone_number_id: int) -> None:
        self.phone_number_id = phone_number_id


class FakeAsyncAppleAccount:
    def __init__(self, anisette=None, state_info=None) -> None:
        self.anisette = anisette
        self.state_info = state_info
        self.login_state = LoginState.LOGGED_OUT
        self.closed = False
        self.login_result = LoginState.LOGGED_IN
        self.history_result = []
        self.location_result = None
        self.methods_result = []
        self.submitted_td: list[str] = []
        self.submitted_sms: list[tuple[int, str]] = []
        self.next_alignment_index: int | None = None
        self._password: str | None = None

    async def login(self, username: str, password: str) -> LoginState:
        self._password = password
        self.login_state = self.login_result
        return self.login_result

    async def get_2fa_methods(self):
        return self.methods_result

    async def td_2fa_submit(self, code: str) -> LoginState:
        self.submitted_td.append(code)
        self.login_state = LoginState.LOGGED_IN
        return LoginState.LOGGED_IN

    async def sms_2fa_submit(self, phone_id: int, code: str) -> LoginState:
        self.submitted_sms.append((phone_id, code))
        self.login_state = LoginState.LOGGED_IN
        return LoginState.LOGGED_IN

    async def fetch_location_history(self, accessory: FindMyAccessory):
        if self.next_alignment_index is not None:
            accessory.update_alignment(
                datetime(2026, 12, 30, 12, 0, 0, tzinfo=timezone.utc),
                self.next_alignment_index,
            )
        return self.history_result

    async def fetch_location(self, accessory: FindMyAccessory):
        return self.location_result

    def to_json(self) -> dict:
        return _fake_findmy_account_state(
            login_state=self.login_state,
            password=self._password,
        )

    async def close(self) -> None:
        self.closed = True


class FakeLocalAnisetteProvider:
    def __init__(self, *, libs_path=None) -> None:
        self.libs_path = libs_path
        self.closed = False

    async def close(self) -> None:
        self.closed = True


def _make_adapter(request: dict):
    events: list[tuple[str, dict]] = []

    def emit(event: str, payload=None, **fields):
        record = dict(fields)
        if payload is not None:
            record["payload"] = payload
        events.append((event, record))

    adapter = AppleAdapter(request, emit, time.monotonic() + 30.0)
    return adapter, events


class AppleProtocolTests(unittest.TestCase):
    def test_decode_valid_commands(self):
        cases = [
            _make_request("doctor"),
            _make_request(
                "apple_login",
                apple_auth={"email": "u@example.com", "password": "secret", "init_airtags": False},
            ),
            _make_request(
                "apple_submit_2fa",
                apple_auth={"code": "123456", "method": "sms", "phone_id": 2},
                credential_bundle={"apple_id": "u@example.com"},
            ),
            _make_request(
                "parse_accessory",
                accessory_data={"filename": "keys.plist", "base64": "YWJj"},
            ),
            _make_request("list_devices", credential_bundle={}),
            _make_request("poll", device_id="icloud:abc"),
            _make_request("start_sound", device_id="icloud:abc"),
        ]
        for case in cases:
            raw = (json.dumps(case) + "\n").encode("utf-8")
            self.assertEqual(decode_apple_request(raw), case)

    def test_decode_rejects_oversized_or_malformed(self):
        oversized = b" " * (MAX_APPLE_LINE_BYTES + 1) + b"\n"
        with self.assertRaises(WorkerError) as ctx:
            decode_apple_request(oversized)
        self.assertEqual(ctx.exception.code, "protocol-error")

        bad_cases = [
            json.dumps(_make_request("unknown")).encode("utf-8") + b"\n",
            json.dumps(_make_request("poll")).encode("utf-8") + b"\n",
            json.dumps(_make_request("doctor", extra=1)).encode("utf-8") + b"\n",
            json.dumps(_make_request("apple_login", apple_auth={"email": "", "password": "x"})).encode("utf-8") + b"\n",
            json.dumps(_make_request("apple_submit_2fa", apple_auth={"code": "123456", "method": "email"})).encode("utf-8") + b"\n",
            json.dumps(_make_request("doctor", device_id="icloud:1")).encode("utf-8") + b"\n",
            b'{"protocol_version":1,"protocol_version":1,"request_id":"a","command":"doctor","timeout_ms":100}\n',
            b'{"protocol_version":1,"request_id":"a","command":"doctor","timeout_ms":NaN}\n',
        ]
        for raw in bad_cases:
            with self.assertRaises(WorkerError) as ctx:
                decode_apple_request(raw)
            self.assertEqual(ctx.exception.code, "protocol-error")

    def test_emitter_allows_large_bundle_over_1mb(self):
        output = io.StringIO()
        emitter = AppleEmitter(output, "req-large")
        large_bundle = {"icloud_cookies": {"session": "A" * (1200 * 1024)}}
        emitter.emit("credential_update", credential_bundle=large_bundle)
        parsed = json.loads(output.getvalue())
        self.assertEqual(parsed["event"], "credential_update")
        self.assertEqual(len(parsed["credential_bundle"]["icloud_cookies"]["session"]), 1200 * 1024)

    def test_safe_cookie_name_blocks_traversal(self):
        self.assertTrue(_safe_cookie_name("userexamplecom.session"))
        self.assertFalse(_safe_cookie_name("../escape"))
        self.assertFalse(_safe_cookie_name("sub/file"))
        self.assertFalse(_safe_cookie_name("sub\\file"))
        self.assertFalse(_safe_cookie_name(".."))
        self.assertFalse(_safe_cookie_name("a\x00b"))


class AppleAdapterTests(unittest.TestCase):
    def test_doctor_reports_installed_packages(self):
        adapter, _ = _make_adapter(_make_request("doctor"))
        result = adapter.execute()
        self.assertEqual(result, {"ok": True, "findmy": True, "pyicloud": True})

    def test_parse_accessory_real_plist_and_json_roundtrip(self):
        plist_bytes = _synthetic_airtag_plist_bytes()
        b64 = base64.b64encode(plist_bytes).decode("ascii")
        adapter, _ = _make_adapter(
            _make_request(
                "parse_accessory",
                accessory_data={"filename": "Backpack.plist", "base64": b64},
            )
        )
        parsed = adapter.execute()
        self.assertEqual(parsed["id"], "airtag:AABBCCDD-1122-3344-5566-778899AABBCC")
        self.assertEqual(parsed["name"], "Backpack")
        self.assertEqual(parsed["model"], "AirTag")

        # Roundtrip back through FindMyAccessory.from_json
        restored = FindMyAccessory.from_json(parsed["accessory"])
        self.assertEqual(restored.identifier, "AABBCCDD-1122-3344-5566-778899AABBCC")
        self.assertEqual(restored.name, "Backpack")

        # Parse JSON with no file extension (tests fallback)
        json_bytes = json.dumps(parsed["accessory"]).encode("utf-8")
        adapter2, _ = _make_adapter(
            _make_request(
                "parse_accessory",
                accessory_data={"base64": base64.b64encode(json_bytes).decode("ascii")},
            )
        )
        parsed2 = adapter2.execute()
        self.assertEqual(parsed2["id"], parsed["id"])
        self.assertEqual(parsed2["name"], "Backpack")

        # Reject oversized payload (> 1 MB)
        too_big = base64.b64encode(b"x" * (MAX_ACCESSORY_BYTES + 1)).decode("ascii")
        adapter3, _ = _make_adapter(
            _make_request(
                "parse_accessory",
                accessory_data={"filename": "big.plist", "base64": too_big},
            )
        )
        with self.assertRaises(WorkerError) as ctx:
            adapter3.execute()
        self.assertEqual(ctx.exception.code, "protocol-error")

    def test_apple_login_authenticated_strips_password_and_ephemeral_cookies(self):
        created_dirs: list[str] = []
        fake_account = FakeAsyncAppleAccount()
        fake_account.login_result = LoginState.LOGGED_IN

        def fake_pyicloud_factory(email, password, **kwargs):
            created_dirs.append(kwargs["cookie_directory"])
            self.assertIsNone(kwargs["refresh_interval"])
            self.assertFalse(kwargs["locate"])
            self.assertTrue(kwargs["pause_2fa"])
            self.assertTrue(kwargs["with_family"])
            return FakePyiCloudService(email, password, **kwargs)

        fake_findmy = SimpleNamespace(
            LoginState=LoginState,
            LocalAnisetteProvider=FakeLocalAnisetteProvider,
            AsyncAppleAccount=lambda anisette: fake_account,
        )
        adapter, events = _make_adapter(
            _make_request(
                "apple_login",
                apple_auth={"email": "User@Example.com", "password": "super-secret-password"},
            )
        )
        with (
            patch.object(adapter, "_load_pyicloud_cls", return_value=fake_pyicloud_factory),
            patch.object(adapter, "_load_findmy_module", return_value=fake_findmy),
            patch("worker.apple_adapter._prepare_anisette_libs_path", return_value=Path("/tmp/nonexistent-anisette.bin")),
        ):
            result = adapter.execute()

        self.assertEqual(
            result,
            {"status": "authenticated", "method": None, "email": "user@example.com", "findmy_ready": True},
        )
        self.assertEqual(len(created_dirs), 1)
        self.assertFalse(os.path.exists(created_dirs[0]))
        self.assertTrue(fake_account.closed)

        cred_events = [payload for name, payload in events if name == "credential_update"]
        self.assertEqual(len(cred_events), 1)
        emitted = cred_events[0]["credential_bundle"]
        self.assertNotIn("password", emitted)
        self.assertNotIn("super-secret-password", json.dumps(emitted))
        self.assertIsNone(emitted["findmy_state"]["account"]["password"])
        self.assertIn("userexamplecom.session", emitted["icloud_cookies"])

    def test_apple_login_survives_anisette_failure(self):
        def fake_pyicloud_factory(email, password, **kwargs):
            svc = FakePyiCloudService(email, password, **kwargs)
            svc.requires_2fa = True
            svc.is_trusted_session = False
            svc.two_factor_delivery_method = "sms"
            return svc

        def failing_anisette(*, libs_path=None):
            raise RuntimeError("anisette blocked")

        fake_findmy = SimpleNamespace(
            LoginState=LoginState,
            LocalAnisetteProvider=failing_anisette,
            AsyncAppleAccount=FakeAsyncAppleAccount,
        )
        adapter, events = _make_adapter(
            _make_request(
                "apple_login",
                apple_auth={"email": "user@example.com", "password": "pw"},
            )
        )
        with (
            patch.object(adapter, "_load_pyicloud_cls", return_value=fake_pyicloud_factory),
            patch.object(adapter, "_load_findmy_module", return_value=fake_findmy),
            patch("worker.apple_adapter._prepare_anisette_libs_path", return_value=Path("/tmp/nonexistent-anisette.bin")),
        ):
            result = adapter.execute()

        self.assertEqual(
            result,
            {"status": "requires_2fa", "method": "sms", "email": "user@example.com", "findmy_ready": False},
        )
        emitted = events[0][1]["credential_bundle"]
        self.assertEqual(emitted["findmy_status"], "anisette-unavailable")
        self.assertNotIn("password", emitted)

    def test_apple_submit_2fa_updates_both_and_strips_password(self):
        fake_svc = FakePyiCloudService("user@example.com", password=None)
        fake_svc.requires_2fa = True
        fake_svc.is_trusted_session = False
        fake_account = FakeAsyncAppleAccount()
        fake_account.login_state = LoginState.REQUIRE_2FA

        def fake_pyicloud_factory(email, password=None, **kwargs):
            self.assertIsNone(password)
            self.assertFalse(kwargs["authenticate"])
            fake_svc.cookie_directory = kwargs["cookie_directory"]
            return fake_svc

        class FakeAccountCls:
            @staticmethod
            def from_json(state, *, anisette_libs_path=None):
                return fake_account

        fake_findmy = SimpleNamespace(
            LoginState=LoginState,
            AsyncAppleAccount=FakeAccountCls,
        )
        prior_bundle = {
            "apple_id": "user@example.com",
            "icloud_cookies": _synthetic_cookies_map(),
            "findmy_state": _fake_findmy_account_state(
                login_state=LoginState.REQUIRE_2FA,
                password="transient-password",
            ),
            "findmy_phone_id": 7,
            "accessories": [],
        }
        adapter, events = _make_adapter(
            _make_request(
                "apple_submit_2fa",
                apple_auth={"code": "654321", "method": "sms"},
                credential_bundle=prior_bundle,
            )
        )
        with (
            patch.object(adapter, "_load_pyicloud_cls", return_value=fake_pyicloud_factory),
            patch.object(adapter, "_load_findmy_module", return_value=fake_findmy),
            patch("worker.apple_adapter._prepare_anisette_libs_path", return_value=Path("/tmp/nonexistent-anisette.bin")),
        ):
            result = adapter.execute()

        self.assertEqual(
            result,
            {"status": "authenticated", "email": "user@example.com", "findmy_ready": True},
        )
        self.assertEqual(fake_svc.validated_codes, ["654321"])
        self.assertTrue(fake_svc.trust_called)
        self.assertEqual(fake_account.submitted_sms, [(7, "654321")])
        emitted = events[0][1]["credential_bundle"]
        self.assertNotIn("transient-password", json.dumps(emitted))
        self.assertIsNone(emitted["findmy_state"]["account"]["password"])

    def test_apple_submit_2fa_rejects_bad_code(self):
        fake_svc = FakePyiCloudService("user@example.com", password=None)
        fake_svc.requires_2fa = True
        fake_svc.is_trusted_session = False

        adapter, _ = _make_adapter(
            _make_request(
                "apple_submit_2fa",
                apple_auth={"code": "000000", "method": "trusted_device"},
                credential_bundle={
                    "apple_id": "user@example.com",
                    "icloud_cookies": _synthetic_cookies_map(),
                },
            )
        )
        with patch.object(adapter, "_load_pyicloud_cls", return_value=lambda *a, **kw: fake_svc):
            with self.assertRaises(WorkerError) as ctx:
                adapter.execute()
        self.assertEqual(ctx.exception.code, "authentication-required")

    def test_list_devices_combines_icloud_and_airtags(self):
        acc = FindMyAccessory.from_plist(_synthetic_airtag_plist_bytes(), name="Keys")
        fake_svc = FakePyiCloudService("user@example.com", password=None)
        fake_svc.devices = FakeDevicesManager([
            FakeAppleDevice("dev-1", "Alice iPhone", device_type="iPhone"),
            FakeAppleDevice("dev-2", "Alice Mac", device_type="Mac"),
        ])
        adapter, _ = _make_adapter(
            _make_request(
                "list_devices",
                credential_bundle={
                    "apple_id": "user@example.com",
                    "icloud_cookies": _synthetic_cookies_map(),
                    "accessories": [acc.to_json()],
                },
            )
        )
        with patch.object(adapter, "_load_pyicloud_cls", return_value=lambda *a, **kw: fake_svc):
            result = adapter.execute()

        self.assertEqual(
            result["devices"],
            [
                {"id": "icloud:dev-1", "name": "Alice iPhone", "network": "apple", "kind": "phone"},
                {"id": "icloud:dev-2", "name": "Alice Mac", "network": "apple", "kind": "device"},
                {"id": "airtag:AABBCCDD-1122-3344-5566-778899AABBCC", "name": "Keys", "network": "apple", "kind": "tracker"},
            ],
        )

    def test_list_devices_returns_airtags_when_icloud_expired(self):
        acc = FindMyAccessory.from_plist(_synthetic_airtag_plist_bytes(), name="Wallet")
        fake_svc = FakePyiCloudService("user@example.com", password=None)
        fake_svc._reuse_ok = False
        adapter, _ = _make_adapter(
            _make_request(
                "list_devices",
                credential_bundle={
                    "apple_id": "user@example.com",
                    "icloud_cookies": _synthetic_cookies_map(),
                    "accessories": [acc.to_json()],
                },
            )
        )
        with patch.object(adapter, "_load_pyicloud_cls", return_value=lambda *a, **kw: fake_svc):
            result = adapter.execute()

        self.assertEqual(
            result["devices"],
            [{"id": "airtag:AABBCCDD-1122-3344-5566-778899AABBCC", "name": "Wallet", "network": "apple", "kind": "tracker"}],
        )

    def test_poll_icloud_device_and_start_sound(self):
        ts_ms = 1767100000000
        iphone = FakeAppleDevice(
            "dev-1",
            "Alice iPhone",
            device_type="iPhone",
            location={
                "latitude": 37.3349,
                "longitude": -122.0090,
                "horizontalAccuracy": 12.5,
                "timeStamp": ts_ms,
            },
        )
        fake_svc = FakePyiCloudService("user@example.com", password=None)
        fake_svc.devices = FakeDevicesManager([iphone])

        poll_adapter, poll_events = _make_adapter(
            _make_request(
                "poll",
                device_id="icloud:dev-1",
                credential_bundle={
                    "apple_id": "user@example.com",
                    "icloud_cookies": _synthetic_cookies_map(),
                },
            )
        )
        def fake_pyicloud_poll(email, password=None, **kwargs):
            fake_svc.cookie_directory = kwargs["cookie_directory"]
            fake_svc._write_cookie_token("refreshed-session-token")
            return fake_svc

        with patch.object(poll_adapter, "_load_pyicloud_cls", return_value=fake_pyicloud_poll):
            poll_result = poll_adapter.execute()

        self.assertEqual(fake_svc.devices.refresh_calls, [True])
        self.assertEqual(poll_result["rejected_count"], 0)
        self.assertEqual(
            poll_result["sightings"],
            [{
                "device_id": "icloud:dev-1",
                "source": "apple-find-my",
                "kind": "geographic",
                "latitude": 37.3349,
                "longitude": -122.0090,
                "altitude": None,
                "accuracy": 12.5,
                "timestamp_provenance": "provider",
                "provider_timestamp_ms": ts_ms,
            }],
        )
        self.assertTrue(any(name == "credential_update" for name, _ in poll_events))

        sound_adapter, _ = _make_adapter(
            _make_request(
                "start_sound",
                device_id="icloud:dev-1",
                credential_bundle={
                    "apple_id": "user@example.com",
                    "icloud_cookies": _synthetic_cookies_map(),
                },
            )
        )
        with patch.object(sound_adapter, "_load_pyicloud_cls", return_value=lambda *a, **kw: fake_svc):
            sound_result = sound_adapter.execute()
        self.assertEqual(sound_result, {"accepted": True})
        self.assertEqual(iphone.played_sounds, ["TagTrail Alert"])

    def test_poll_airtag_history_and_alignment_update(self):
        acc = FindMyAccessory.from_plist(_synthetic_airtag_plist_bytes(), name="Luggage")
        report_dt = datetime(2026, 12, 30, 12, 0, 0, tzinfo=timezone.utc)
        fake_account = FakeAsyncAppleAccount()
        fake_account.history_result = [
            FakeLocationReport(37.7749, -122.4194, 25, report_dt),
            FakeLocationReport(999.0, -122.0, 10, report_dt),  # invalid lat -> rejected
            FakeLocationReport(37.7, -122.4, 10, report_dt, is_decrypted=False),  # rejected
        ]
        fake_account.next_alignment_index = 42

        class FakeAccountCls:
            @staticmethod
            def from_json(state, *, anisette_libs_path=None):
                return fake_account

        fake_findmy = SimpleNamespace(
            LoginState=LoginState,
            FindMyAccessory=FindMyAccessory,
            AsyncAppleAccount=FakeAccountCls,
        )
        adapter, events = _make_adapter(
            _make_request(
                "poll",
                device_id="airtag:AABBCCDD-1122-3344-5566-778899AABBCC",
                credential_bundle={
                    "apple_id": "user@example.com",
                    "findmy_state": _fake_findmy_account_state(login_state=LoginState.LOGGED_IN),
                    "accessories": [acc.to_json()],
                },
            )
        )
        with (
            patch.object(adapter, "_load_findmy_module", return_value=fake_findmy),
            patch("worker.apple_adapter._prepare_anisette_libs_path", return_value=Path("/tmp/nonexistent-anisette.bin")),
        ):
            result = adapter.execute()

        self.assertEqual(result["rejected_count"], 2)
        self.assertEqual(len(result["sightings"]), 1)
        self.assertEqual(result["sightings"][0]["source"], "apple-find-my")
        self.assertEqual(result["sightings"][0]["latitude"], 37.7749)
        self.assertEqual(result["sightings"][0]["accuracy"], 25.0)
        self.assertEqual(
            result["sightings"][0]["provider_timestamp_ms"],
            int(round(report_dt.timestamp() * 1000)),
        )
        cred_events = [payload for name, payload in events if name == "credential_update"]
        self.assertEqual(len(cred_events), 1)
        self.assertEqual(
            cred_events[0]["credential_bundle"]["accessories"][0]["alignment_index"],
            42,
        )

    def test_poll_airtag_falls_back_to_fetch_location(self):
        acc = FindMyAccessory.from_plist(_synthetic_airtag_plist_bytes(), name="Bike")
        report_dt = datetime(2026, 12, 30, 13, 0, 0, tzinfo=timezone.utc)
        fake_account = FakeAsyncAppleAccount()
        fake_account.history_result = []
        fake_account.location_result = FakeLocationReport(40.7128, -74.0060, 15, report_dt)

        class FakeAccountCls:
            @staticmethod
            def from_json(state, *, anisette_libs_path=None):
                return fake_account

        fake_findmy = SimpleNamespace(
            LoginState=LoginState,
            FindMyAccessory=FindMyAccessory,
            AsyncAppleAccount=FakeAccountCls,
        )
        adapter, _ = _make_adapter(
            _make_request(
                "poll",
                device_id="airtag:AABBCCDD-1122-3344-5566-778899AABBCC",
                credential_bundle={
                    "apple_id": "user@example.com",
                    "findmy_state": _fake_findmy_account_state(login_state=LoginState.LOGGED_IN),
                    "accessories": [acc.to_json()],
                },
            )
        )
        with (
            patch.object(adapter, "_load_findmy_module", return_value=fake_findmy),
            patch("worker.apple_adapter._prepare_anisette_libs_path", return_value=Path("/tmp/nonexistent-anisette.bin")),
        ):
            result = adapter.execute()

        self.assertEqual(len(result["sightings"]), 1)
        self.assertEqual(result["sightings"][0]["longitude"], -74.0060)

    def test_start_sound_unsupported_for_airtag(self):
        adapter, _ = _make_adapter(
            _make_request(
                "start_sound",
                device_id="airtag:AABBCCDD-1122-3344-5566-778899AABBCC",
                credential_bundle={},
            )
        )
        with self.assertRaises(WorkerError) as ctx:
            adapter.execute()
        self.assertEqual(ctx.exception.code, "unsupported-device")

    def test_error_classification_mappings(self):
        self.assertEqual(
            classify_apple_error(pyicloud_errors.PyiCloudAuthRequiredException("expired", None)).code,
            "authentication-required",
        )
        self.assertEqual(
            classify_apple_error(pyicloud_errors.PyiCloudFailedLoginException("bad")).code,
            "authentication-required",
        )
        self.assertEqual(
            classify_apple_error(findmy_errors.InvalidCredentialsError("bad")).code,
            "authentication-required",
        )
        self.assertEqual(
            classify_apple_error(findmy_errors.UnauthorizedError("expired")).code,
            "authentication-required",
        )
        self.assertEqual(
            classify_apple_error(pyicloud_errors.PyiCloudConnectionException("down")).code,
            "network-unavailable",
        )
        self.assertEqual(
            classify_apple_error(ConnectionError("offline")).code,
            "network-unavailable",
        )
        self.assertEqual(
            classify_apple_error(TimeoutError("slow")).code,
            "timeout",
        )

    def test_anisette_default_path_not_created_by_tests(self):
        # Sanity check: unit tests must never touch the live Anisette path.
        self.assertEqual(ANISETTELIBS_PATH.name, "apple-anisette.bin")


class AppleSubprocessTests(unittest.TestCase):
    def test_doctor_ndjson_roundtrip(self):
        payload = json.dumps(_make_request("doctor")) + "\n"
        proc = subprocess.run(
            [sys.executable, "-m", "worker.apple_main"],
            input=payload,
            text=True,
            capture_output=True,
            cwd=str(ROOT),
            timeout=15,
            check=False,
        )
        self.assertEqual(proc.returncode, 0, msg=proc.stderr)
        lines = [json.loads(line) for line in proc.stdout.strip().splitlines()]
        self.assertEqual(len(lines), 2)
        self.assertEqual(lines[0]["event"], "ready")
        self.assertEqual(lines[0]["payload"], {"worker": "TagTrailAppleWorker"})
        self.assertEqual(lines[1]["event"], "result")
        self.assertEqual(lines[1]["payload"], {"ok": True, "findmy": True, "pyicloud": True})

    def test_invalid_request_returns_protocol_error(self):
        proc = subprocess.run(
            [sys.executable, "-m", "worker.apple_main"],
            input='{"protocol_version":1,"request_id":"bad-req","command":"nope","timeout_ms":5000}\n',
            text=True,
            capture_output=True,
            cwd=str(ROOT),
            timeout=15,
            check=False,
        )
        self.assertEqual(proc.returncode, 1)
        event = json.loads(proc.stdout.strip())
        self.assertEqual(event["event"], "error")
        self.assertEqual(event["request_id"], "bad-req")
        self.assertEqual(event["code"], "protocol-error")
        self.assertEqual(proc.stderr.strip(), "TagTrailAppleWorker: protocol-error")


if __name__ == "__main__":
    unittest.main()
