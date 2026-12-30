import asyncio
import json
import os
from pathlib import Path
import shutil
import stat
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest.mock import Mock, patch

from aiohttp import WSMsgType, web

from worker.adapter import GoogleAdapter, load_upstream
from worker.cdp_browser import (
    _MM_CDP_SHIM_SCRIPT,
    _devtools_ws_url,
    _extract_oauth_token_from_cookies,
    _parse_devtools_active_port,
    _sanitize_email,
    authenticate_cdp_browser,
)
from worker.errors import WorkerError
from worker.protocol import decode_request
from worker.tests.fixtures import OWNER, SECRET, bundle


def _encode_request(**overrides):
    payload = {
        "protocol_version": 1,
        "request_id": "cdp-test-1",
        "command": "authenticate",
        "timeout_ms": 300_000,
    }
    payload.update(overrides)
    return (json.dumps(payload) + "\n").encode("utf-8")


class _MockCDPServer:
    """Loopback aiohttp WebSocket server mimicking Chrome DevTools Protocol."""

    def __init__(self, handler):
        self.handler = handler
        self.ws_path = "/devtools/browser/test-session-id"
        self.port = None
        self._loop = None
        self._runner = None
        self._ready = threading.Event()
        self._thread = None
        self.error = None

    def start(self):
        self._thread = threading.Thread(target=self._run, daemon=True)
        self._thread.start()
        if not self._ready.wait(timeout=5):
            raise RuntimeError("Mock CDP server failed to start")
        if self.error is not None:
            raise self.error

    def stop(self):
        if self._loop is not None:
            self._loop.call_soon_threadsafe(self._stop_event.set)
        if self._thread is not None:
            self._thread.join(timeout=5)

    def _run(self):
        try:
            asyncio.run(self._serve())
        except Exception as exc:
            self.error = exc
            self._ready.set()

    async def _serve(self):
        self._loop = asyncio.get_running_loop()
        self._stop_event = asyncio.Event()
        app = web.Application()
        app.router.add_get(self.ws_path, self.handler)
        self._runner = web.AppRunner(app)
        await self._runner.setup()
        site = web.TCPSite(self._runner, "127.0.0.1", 0)
        await site.start()
        sockets = site._server.sockets
        self.port = sockets[0].getsockname()[1]
        self._ready.set()
        await self._stop_event.wait()
        await self._runner.cleanup()


class _FakeProcess:
    def __init__(self, pid=424242, poll_sequence=None):
        self.pid = pid
        self._poll_sequence = list(poll_sequence) if poll_sequence is not None else None
        self._last_poll = None

    def poll(self):
        if self._poll_sequence is None:
            return None
        if self._poll_sequence:
            self._last_poll = self._poll_sequence.pop(0)
        return self._last_poll


class ProtocolCDPTests(unittest.TestCase):
    def test_cdp_mode_valid_without_chromedriver_path(self):
        decoded = decode_request(
            _encode_request(
                browser_helper={
                    "enabled": True,
                    "mode": "cdp",
                    "chrome_binary": "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
                    "artifact_directory": "browser-artifacts",
                }
            )
        )
        self.assertEqual(decoded["browser_helper"]["mode"], "cdp")

    def test_cdp_mode_ignores_chromedriver_path(self):
        decoded = decode_request(
            _encode_request(
                browser_helper={
                    "enabled": True,
                    "mode": "cdp",
                    "chrome_binary": "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
                    "chromedriver_path": "",
                }
            )
        )
        self.assertEqual(decoded["browser_helper"]["mode"], "cdp")

    def test_cdp_mode_requires_non_empty_chrome_binary(self):
        for bad_helper in (
            {"enabled": True, "mode": "cdp"},
            {"enabled": True, "mode": "cdp", "chrome_binary": ""},
            {"enabled": True, "mode": "cdp", "chrome_binary": "   "},
            {"enabled": True, "mode": "cdp", "chrome_binary": 123},
        ):
            with self.subTest(bad_helper=bad_helper):
                with self.assertRaises(WorkerError) as caught:
                    decode_request(_encode_request(browser_helper=bad_helper))
                self.assertEqual(caught.exception.code, "protocol-error")

    def test_invalid_mode_rejected(self):
        for bad_mode in ("playwright", "", None, 42, True):
            with self.subTest(bad_mode=bad_mode):
                with self.assertRaises(WorkerError) as caught:
                    decode_request(
                        _encode_request(
                            browser_helper={
                                "enabled": True,
                                "mode": bad_mode,
                                "chrome_binary": "/path/chrome",
                                "chromedriver_path": "/path/driver",
                            }
                        )
                    )
                self.assertEqual(caught.exception.code, "protocol-error")

    def test_omitted_mode_backward_compat_requires_chromedriver_path(self):
        with self.assertRaises(WorkerError) as caught:
            decode_request(_encode_request(browser_helper={"enabled": True}))
        self.assertEqual(caught.exception.code, "protocol-error")

        with self.assertRaises(WorkerError) as caught:
            decode_request(
                _encode_request(browser_helper={"enabled": True, "chrome_binary": "/path/chrome"})
            )
        self.assertEqual(caught.exception.code, "protocol-error")

        valid = decode_request(
            _encode_request(browser_helper={"enabled": True, "chromedriver_path": "/path/driver"})
        )
        self.assertNotIn("mode", valid["browser_helper"])

        disabled = decode_request(_encode_request(browser_helper={"enabled": False}))
        self.assertFalse(disabled["browser_helper"]["enabled"])


class CDPHelperTests(unittest.TestCase):
    def test_parse_devtools_active_port_valid_and_invalid(self):
        port, ws_path = _parse_devtools_active_port("9222\n/devtools/browser/abc-123\n")
        self.assertEqual(port, 9222)
        self.assertEqual(ws_path, "/devtools/browser/abc-123")
        self.assertEqual(_devtools_ws_url(port, ws_path), "ws://127.0.0.1:9222/devtools/browser/abc-123")

        for bad in (
            "",
            "9222\n",
            "0\n/devtools/browser/abc\n",
            "65536\n/devtools/browser/abc\n",
            "99999\n/devtools/browser/abc\n",
            "-1\n/devtools/browser/abc\n",
            "notaport\n/devtools/browser/abc\n",
            "9222\n/devtools/page/abc\n",
            "9222\n/devtools/browser/\n",
            "9222\nws://evil.example/devtools/browser/abc\n",
            "9222\n/devtools/browser/abc?token=x\n",
            "9222\n/devtools/browser/abc#frag\n",
            "9222\n/devtools/browser/a b\n",
            "9222\n/devtools/browser/a\\b\n",
            "9222\n/devtools/browser/@evil\n",
        ):
            with self.subTest(bad=bad):
                with self.assertRaises(ValueError):
                    _parse_devtools_active_port(bad)

    def test_extract_oauth_token_from_cookies(self):
        for domain in ("google.com", ".google.com", "accounts.google.com", ".accounts.google.com"):
            with self.subTest(domain=domain):
                token = _extract_oauth_token_from_cookies(
                    [{"name": "oauth_token", "value": "  tok-123  ", "domain": domain, "secure": True}]
                )
                self.assertEqual(token, "tok-123")

        for cookies in (
            None,
            [],
            [{"name": "oauth_token", "value": "tok", "domain": ".google.com", "secure": False}],
            [{"name": "oauth_token", "value": "tok", "domain": ".google.com"}],
            [{"name": "oauth_token", "value": "   ", "domain": ".google.com", "secure": True}],
            [{"name": "SID", "value": "tok", "domain": ".google.com", "secure": True}],
            [{"name": "oauth_token", "value": "tok", "domain": "mail.google.com", "secure": True}],
            [{"name": "oauth_token", "value": "tok", "domain": "notgoogle.com", "secure": True}],
            [{"name": "oauth_token", "value": "tok", "domain": "evil.example", "secure": True}],
        ):
            with self.subTest(cookies=cookies):
                self.assertIsNone(_extract_oauth_token_from_cookies(cookies))

    def test_sanitize_email(self):
        self.assertEqual(_sanitize_email("  user@example.com  "), "user@example.com")
        for bad in (
            None,
            123,
            "",
            "   ",
            "no-at-sign.example.com",
            "a@b@example.com",
            "@example.com",
            "user@",
            "user@localhost",
            "user@.example.com",
            "user@example.com.",
            "user name@example.com",
            "user@example.com\nX-Injected: 1",
            "a" * 245 + "@example.com",
        ):
            with self.subTest(bad=bad):
                self.assertIsNone(_sanitize_email(bad))

    def test_mm_cdp_shim_guards_origin_and_avoids_alert(self):
        self.assertIn("window === window.top", _MM_CDP_SHIM_SCRIPT)
        self.assertIn('location.origin === "https://accounts.google.com"', _MM_CDP_SHIM_SCRIPT)
        self.assertIn('location.origin === "https://myaccount.google.com"', _MM_CDP_SHIM_SCRIPT)
        self.assertIn("__tagtrailAuth", _MM_CDP_SHIM_SCRIPT)
        self.assertNotIn("alert(", _MM_CDP_SHIM_SCRIPT)

    def test_validation_rejects_disabled_bad_binary_and_bad_artifact_dir(self):
        disabled_request = {
            "command": "authenticate",
            "credential_bundle": {},
            "browser_helper": {"enabled": False, "mode": "cdp", "chrome_binary": sys.executable},
        }
        adapter = GoogleAdapter(disabled_request, lambda *a, **kw: None, time.monotonic() + 5)
        with patch.object(subprocess, "Popen") as popen, self.assertRaises(WorkerError) as caught:
            authenticate_cdp_browser(adapter)
        self.assertEqual(caught.exception.code, "authentication-required")
        popen.assert_not_called()

        with tempfile.NamedTemporaryFile(delete=False) as non_exec:
            non_exec_path = non_exec.name
        try:
            os.chmod(non_exec_path, 0o600)
            for bad_binary in ("relative/chrome", "/does/not/exist/chrome", non_exec_path):
                with self.subTest(bad_binary=bad_binary):
                    req = {
                        "command": "authenticate",
                        "credential_bundle": {},
                        "browser_helper": {
                            "enabled": True,
                            "mode": "cdp",
                            "chrome_binary": bad_binary,
                            "artifact_directory": "worker/cdp-test-artifacts",
                        },
                    }
                    adapter = GoogleAdapter(req, lambda *a, **kw: None, time.monotonic() + 5)
                    with patch.object(subprocess, "Popen") as popen, self.assertRaises(WorkerError) as caught:
                        authenticate_cdp_browser(adapter)
                    self.assertEqual(caught.exception.code, "authentication-required")
                    popen.assert_not_called()
        finally:
            os.unlink(non_exec_path)

        for bad_dir in ("/tmp/outside", "../escape"):
            with self.subTest(bad_dir=bad_dir):
                req = {
                    "command": "authenticate",
                    "credential_bundle": {},
                    "browser_helper": {
                        "enabled": True,
                        "mode": "cdp",
                        "chrome_binary": sys.executable,
                        "artifact_directory": bad_dir,
                    },
                }
                adapter = GoogleAdapter(req, lambda *a, **kw: None, time.monotonic() + 5)
                with patch.object(subprocess, "Popen") as popen, self.assertRaises(WorkerError) as caught:
                    authenticate_cdp_browser(adapter)
                self.assertEqual(caught.exception.code, "protocol-error")
                popen.assert_not_called()


class CDPFlowIntegrationTests(unittest.TestCase):
    def setUp(self):
        self.artifact_rel = "worker/cdp-test-artifacts"
        self.artifact_path = Path(self.artifact_rel)
        shutil.rmtree(self.artifact_path, ignore_errors=True)

    def tearDown(self):
        shutil.rmtree(self.artifact_path, ignore_errors=True)

    def _make_adapter(self, events, credential_bundle=None, timeout=10):
        request = {
            "command": "authenticate",
            "credential_bundle": credential_bundle or {},
            "browser_helper": {
                "enabled": True,
                "mode": "cdp",
                "chrome_binary": sys.executable,
                "artifact_directory": self.artifact_rel,
            },
        }
        return GoogleAdapter(
            request,
            lambda event, payload=None, **fields: events.append((event, payload, fields)),
            time.monotonic() + timeout,
        )

    def _write_port_file_on_popen(self, server, proc):
        def fake_popen(cmd, **kwargs):
            profile_arg = next(arg for arg in cmd if arg.startswith("--user-data-dir="))
            profile_dir = Path(profile_arg.split("=", 1)[1])
            (profile_dir / "DevToolsActivePort").write_text(
                f"{server.port}\n{server.ws_path}\n", encoding="utf-8"
            )
            return proc
        return fake_popen

    def test_full_cdp_handshake_rejects_spoofed_origins_and_persists_credentials(self):
        _, _, cache = load_upstream()
        events = []
        recorded_commands = []
        recorded_calls = []
        cookie_attempts = 0
        vault_keys = json.dumps(
            {"finder_hw": [{"epoch": 1, "key": {str(i): byte for i, byte in enumerate(OWNER)}}]}
        )

        async def ws_handler(request):
            nonlocal cookie_attempts
            ws = web.WebSocketResponse()
            await ws.prepare(request)
            session_id = "sess-1"
            async for msg in ws:
                if msg.type != WSMsgType.TEXT:
                    continue
                req = json.loads(msg.data)
                cmd_id = req["id"]
                method = req["method"]
                params = req.get("params", {})
                recorded_calls.append((method, params))

                if method == "Target.setDiscoverTargets":
                    await ws.send_json({"id": cmd_id, "result": {}})
                elif method == "Target.getTargets":
                    await ws.send_json(
                        {
                            "id": cmd_id,
                            "result": {
                                "targetInfos": [
                                    {
                                        "targetId": "target-1",
                                        "type": "page",
                                        "url": "https://accounts.google.com/EmbeddedSetup",
                                    }
                                ]
                            },
                        }
                    )
                elif method == "Target.attachToTarget":
                    await ws.send_json({"id": cmd_id, "result": {"sessionId": session_id}})
                elif method in ("Network.enable", "Page.enable", "Runtime.enable"):
                    await ws.send_json({"id": cmd_id, "result": {}})
                elif method == "Page.getFrameTree":
                    await ws.send_json(
                        {
                            "id": cmd_id,
                            "result": {
                                "frameTree": {
                                    "frame": {
                                        "id": "main-frame",
                                        "url": "https://accounts.google.com/EmbeddedSetup",
                                    }
                                }
                            },
                        }
                    )
                elif method == "Network.getCookies":
                    cookie_attempts += 1
                    if cookie_attempts == 1:
                        cookies = [
                            {
                                "name": "oauth_token",
                                "value": "insecure-ignored",
                                "domain": ".google.com",
                                "secure": False,
                            }
                        ]
                    else:
                        cookies = [
                            {
                                "name": "oauth_token",
                                "value": SECRET,
                                "domain": ".accounts.google.com",
                                "secure": True,
                            }
                        ]
                    await ws.send_json({"id": cmd_id, "result": {"cookies": cookies}})
                elif method == "Runtime.evaluate":
                    await ws.send_json(
                        {
                            "id": cmd_id,
                            "result": {"result": {"type": "string", "value": "dom.user@example.invalid"}},
                        }
                    )
                elif method == "Runtime.addBinding":
                    await ws.send_json({"id": cmd_id, "result": {}})
                elif method == "Page.addScriptToEvaluateOnNewDocument":
                    await ws.send_json({"id": cmd_id, "result": {"identifier": "1"}})
                elif method == "Page.navigate":
                    url = params.get("url", "")
                    await ws.send_json({"id": cmd_id, "result": {"frameId": "main-frame"}})
                    if url == "https://accounts.google.com/":
                        # Spoofed prefix must NOT trigger myaccount_only completion.
                        await ws.send_json(
                            {
                                "method": "Page.frameNavigated",
                                "sessionId": session_id,
                                "params": {
                                    "frame": {
                                        "id": "main-frame",
                                        "url": "https://myaccount.google.com.evil.example/security",
                                    }
                                },
                            }
                        )
                        await asyncio.sleep(0.05)
                        await ws.send_json(
                            {
                                "method": "Page.frameNavigated",
                                "sessionId": session_id,
                                "params": {
                                    "frame": {
                                        "id": "main-frame",
                                        "url": "https://myaccount.google.com/security",
                                    }
                                },
                            }
                        )
                    else:
                        await ws.send_json(
                            {
                                "method": "Page.frameNavigated",
                                "sessionId": session_id,
                                "params": {
                                    "frame": {
                                        "id": "main-frame",
                                        "url": "https://accounts.google.com/encryption/unlock/android",
                                    }
                                },
                            }
                        )
                        # Execution contexts: spoofed origin, isolated world, subframe, and legitimate top frame.
                        for ctx in (
                            {
                                "id": 10,
                                "origin": "https://evil.example",
                                "auxData": {"isDefault": True, "type": "default", "frameId": "main-frame"},
                            },
                            {
                                "id": 11,
                                "origin": "https://accounts.google.com",
                                "auxData": {"isDefault": False, "type": "isolated", "frameId": "main-frame"},
                            },
                            {
                                "id": 12,
                                "origin": "https://accounts.google.com",
                                "auxData": {"isDefault": True, "type": "default", "frameId": "sub-frame"},
                            },
                            {
                                "id": 13,
                                "origin": "https://accounts.google.com",
                                "auxData": {"isDefault": True, "type": "default", "frameId": "main-frame"},
                            },
                        ):
                            await ws.send_json(
                                {
                                    "method": "Runtime.executionContextCreated",
                                    "sessionId": session_id,
                                    "params": {"context": ctx},
                                }
                            )
                        # All three spoofed contexts send bad vaultKeys / closeView; all must be ignored.
                        for spoof_id in (10, 11, 12):
                            await ws.send_json(
                                {
                                    "method": "Runtime.bindingCalled",
                                    "sessionId": session_id,
                                    "params": {
                                        "name": "__tagtrailAuth",
                                        "executionContextId": spoof_id,
                                        "payload": json.dumps({"method": "setVaultSharedKeys", "vaultKeys": "{bad"}),
                                    },
                                }
                            )
                        # Legitimate top-frame Google origin delivers real keys.
                        await ws.send_json(
                            {
                                "method": "Runtime.bindingCalled",
                                "sessionId": session_id,
                                "params": {
                                    "name": "__tagtrailAuth",
                                    "executionContextId": 13,
                                    "payload": json.dumps({"method": "setVaultSharedKeys", "vaultKeys": vault_keys}),
                                },
                            }
                        )
            return ws

        server = _MockCDPServer(ws_handler)
        server.start()
        proc = _FakeProcess()
        transport = Mock()
        transport.register.side_effect = lambda: cache.set_cached_value("fcm_credentials", bundle()["fcm_credentials"])
        adapter = self._make_adapter(events)

        try:
            with patch.object(subprocess, "Popen", side_effect=lambda cmd, **kw: (recorded_commands.append(cmd), self._write_port_file_on_popen(server, proc)(cmd, **kw))[1]), \
                 patch("worker.cdp_browser.close_owned_browser") as cleanup, \
                 patch("worker.cdp_browser.psutil.Process", return_value=Mock(pid=proc.pid, create_time=Mock(return_value=123.0))), \
                 patch("worker.adapter.FCMTransport", return_value=transport), \
                 patch("gpsoauth.exchange_token", return_value={"Token": SECRET, "Email": "resolved@example.invalid"}) as exchange:
                authenticate_cdp_browser(adapter)
        finally:
            server.stop()

        self.assertEqual(len(recorded_commands), 1)
        cmd = recorded_commands[0]
        self.assertIn("--remote-debugging-port=0", cmd)
        self.assertIn("--no-first-run", cmd)
        self.assertIn("--no-default-browser-check", cmd)
        self.assertIn("https://accounts.google.com/EmbeddedSetup", cmd)
        self.assertTrue(any(arg.startswith("--user-data-dir=") and arg.endswith("/auth-profile") for arg in cmd))
        self.assertFalse(any("AutomationControlled" in arg for arg in cmd))
        self.assertFalse(any("webdriver" in arg.lower() for arg in cmd))

        profile_dir = self.artifact_path / "auth-profile"
        self.assertTrue(profile_dir.is_dir())
        self.assertEqual(stat.S_IMODE(profile_dir.stat().st_mode), 0o700)
        self.assertFalse((profile_dir / "DevToolsActivePort").exists())

        exchange.assert_called_once_with("dom.user@example.invalid", SECRET, "123456")
        transport.close.assert_called_once()
        cleanup.assert_called_once_with(None, [(proc.pid, 123.0)])

        self.assertEqual(cache.get_cached_value("aas_token"), SECRET)
        self.assertEqual(cache.get_cached_value("username"), "resolved@example.invalid")
        self.assertEqual(cache.get_cached_value("shared_key"), OWNER.hex())

        stages = [payload["stage"] for event, payload, _ in events if event == "progress"]
        self.assertEqual(stages, ["browser-authentication", "exchanging-credentials", "unlocking-keys"])
        cred_updates = [fields["credential_bundle"] for event, _, fields in events if event == "credential_update"]
        self.assertEqual(len(cred_updates), 1)
        self.assertEqual(cred_updates[0]["shared_key"], OWNER.hex())

        methods = [method for method, _ in recorded_calls]
        add_binding_idx = methods.index("Runtime.addBinding")
        add_script_idx = methods.index("Page.addScriptToEvaluateOnNewDocument")
        nav_indices = [i for i, (m, p) in enumerate(recorded_calls) if m == "Page.navigate"]
        self.assertGreaterEqual(len(nav_indices), 2)
        unlock_nav_idx = nav_indices[-1]
        self.assertLess(add_binding_idx, unlock_nav_idx)
        self.assertLess(add_script_idx, unlock_nav_idx)
        self.assertEqual(recorded_calls[add_binding_idx][1], {"name": "__tagtrailAuth"})
        self.assertNotIn("alert(", recorded_calls[add_script_idx][1]["source"])
        cookie_call = next(p for m, p in recorded_calls if m == "Network.getCookies")
        self.assertEqual(
            cookie_call["urls"],
            ["https://accounts.google.com", "https://myaccount.google.com", "https://google.com"],
        )

    def test_close_view_grace_period_allows_late_keys_and_fails_without_keys(self):
        _, _, cache = load_upstream()
        vault_keys = json.dumps(
            {"finder_hw": [{"epoch": 1, "key": {str(i): byte for i, byte in enumerate(OWNER)}}]}
        )

        for send_keys_after_close in (True, False):
            with self.subTest(send_keys_after_close=send_keys_after_close):
                async def ws_handler(request):
                    ws = web.WebSocketResponse()
                    await ws.prepare(request)
                    session_id = "sess-close"
                    async for msg in ws:
                        req = json.loads(msg.data)
                        cmd_id = req["id"]
                        method = req["method"]
                        params = req.get("params", {})
                        if method == "Target.getTargets":
                            await ws.send_json(
                                {
                                    "id": cmd_id,
                                    "result": {
                                        "targetInfos": [
                                            {"targetId": "t1", "type": "page", "url": "https://myaccount.google.com/"}
                                        ]
                                    },
                                }
                            )
                        elif method == "Target.attachToTarget":
                            await ws.send_json({"id": cmd_id, "result": {"sessionId": session_id}})
                        elif method == "Page.getFrameTree":
                            await ws.send_json(
                                {
                                    "id": cmd_id,
                                    "result": {"frameTree": {"frame": {"id": "f1", "url": "https://myaccount.google.com/"}}},
                                }
                            )
                        elif method == "Network.getCookies":
                            await ws.send_json(
                                {
                                    "id": cmd_id,
                                    "result": {
                                        "cookies": [
                                            {"name": "oauth_token", "value": SECRET, "domain": "google.com", "secure": True}
                                        ]
                                    },
                                }
                            )
                        elif method == "Page.navigate":
                            await ws.send_json({"id": cmd_id, "result": {"frameId": "f1"}})
                            await ws.send_json(
                                {
                                    "method": "Runtime.executionContextCreated",
                                    "sessionId": session_id,
                                    "params": {
                                        "context": {
                                            "id": 1,
                                            "origin": "https://myaccount.google.com",
                                            "auxData": {"isDefault": True, "type": "default", "frameId": "f1"},
                                        }
                                    },
                                }
                            )
                            await ws.send_json(
                                {
                                    "method": "Runtime.bindingCalled",
                                    "sessionId": session_id,
                                    "params": {
                                        "name": "__tagtrailAuth",
                                        "executionContextId": 1,
                                        "payload": json.dumps({"method": "closeView"}),
                                    },
                                }
                            )
                            if send_keys_after_close:
                                await asyncio.sleep(0.1)
                                await ws.send_json(
                                    {
                                        "method": "Runtime.bindingCalled",
                                        "sessionId": session_id,
                                        "params": {
                                            "name": "__tagtrailAuth",
                                            "executionContextId": 1,
                                            "payload": json.dumps({"method": "setVaultSharedKeys", "vaultKeys": vault_keys}),
                                        },
                                    }
                                )
                        else:
                            await ws.send_json({"id": cmd_id, "result": {}})
                    return ws

                server = _MockCDPServer(ws_handler)
                server.start()
                proc = _FakeProcess()
                transport = Mock()
                transport.register.side_effect = lambda: cache.set_cached_value(
                    "fcm_credentials", bundle()["fcm_credentials"]
                )
                adapter = self._make_adapter([], credential_bundle={"username": "cached@example.invalid"})
                try:
                    with patch.object(subprocess, "Popen", side_effect=self._write_port_file_on_popen(server, proc)), \
                         patch("worker.cdp_browser.close_owned_browser"), \
                         patch("worker.cdp_browser.psutil.Process", return_value=Mock(pid=proc.pid, create_time=Mock(return_value=1.0))), \
                         patch("worker.adapter.FCMTransport", return_value=transport), \
                         patch("gpsoauth.exchange_token", return_value={"Token": SECRET}):
                        if send_keys_after_close:
                            authenticate_cdp_browser(adapter)
                            self.assertEqual(cache.get_cached_value("shared_key"), OWNER.hex())
                        else:
                            with self.assertRaises(WorkerError) as caught:
                                authenticate_cdp_browser(adapter)
                            self.assertEqual(caught.exception.code, "authentication-required")
                finally:
                    server.stop()

    def test_proc_exit_before_port_and_during_cookie_wait_and_rejection_and_malformed(self):
        # 1. Process exits before writing DevToolsActivePort.
        adapter = self._make_adapter([])
        exited = _FakeProcess(poll_sequence=[1])
        with patch.object(subprocess, "Popen", return_value=exited), \
             patch("worker.cdp_browser.close_owned_browser"), \
             patch("worker.cdp_browser.psutil.Process", return_value=Mock(pid=exited.pid, create_time=Mock(return_value=1.0))):
            with self.assertRaises(WorkerError) as caught:
                authenticate_cdp_browser(adapter)
        self.assertEqual(caught.exception.code, "authentication-required")

        # 2. Process exits while waiting for oauth_token cookie.
        async def cookie_exit_handler(request):
            ws = web.WebSocketResponse()
            await ws.prepare(request)
            async for msg in ws:
                req = json.loads(msg.data)
                method = req["method"]
                if method == "Target.getTargets":
                    await ws.send_json(
                        {
                            "id": req["id"],
                            "result": {
                                "targetInfos": [
                                    {"targetId": "t1", "type": "page", "url": "https://accounts.google.com/EmbeddedSetup"}
                                ]
                            },
                        }
                    )
                elif method == "Target.attachToTarget":
                    await ws.send_json({"id": req["id"], "result": {"sessionId": "s1"}})
                elif method == "Network.getCookies":
                    await ws.send_json({"id": req["id"], "result": {"cookies": []}})
                else:
                    await ws.send_json({"id": req["id"], "result": {}})
            return ws

        server = _MockCDPServer(cookie_exit_handler)
        server.start()
        closing_proc = _FakeProcess(poll_sequence=[None, None, None, 0])
        adapter = self._make_adapter([])
        try:
            with patch.object(subprocess, "Popen", side_effect=self._write_port_file_on_popen(server, closing_proc)), \
                 patch("worker.cdp_browser.close_owned_browser"), \
                 patch("worker.cdp_browser.psutil.Process", return_value=Mock(pid=closing_proc.pid, create_time=Mock(return_value=1.0))):
                with self.assertRaises(WorkerError) as caught:
                    authenticate_cdp_browser(adapter)
            self.assertEqual(caught.exception.code, "authentication-required")
            self.assertFalse((self.artifact_path / "auth-profile" / "DevToolsActivePort").exists())
        finally:
            server.stop()

        # 3. Rejection URL aborts immediately with authentication-required.
        async def reject_handler(request):
            ws = web.WebSocketResponse()
            await ws.prepare(request)
            async for msg in ws:
                req = json.loads(msg.data)
                method = req["method"]
                if method == "Target.getTargets":
                    await ws.send_json(
                        {
                            "id": req["id"],
                            "result": {
                                "targetInfos": [
                                    {"targetId": "t1", "type": "page", "url": "https://accounts.google.com/v3/signin/rejected"}
                                ]
                            },
                        }
                    )
                elif method == "Target.attachToTarget":
                    await ws.send_json({"id": req["id"], "result": {"sessionId": "s1"}})
                else:
                    await ws.send_json({"id": req["id"], "result": {}})
            return ws

        server = _MockCDPServer(reject_handler)
        server.start()
        proc = _FakeProcess()
        reject_events = []
        adapter = self._make_adapter(reject_events)
        try:
            with patch.object(subprocess, "Popen", side_effect=self._write_port_file_on_popen(server, proc)), \
                 patch("worker.cdp_browser.close_owned_browser"), \
                 patch("worker.cdp_browser.psutil.Process", return_value=Mock(pid=proc.pid, create_time=Mock(return_value=1.0))):
                with self.assertRaises(WorkerError) as caught:
                    authenticate_cdp_browser(adapter)
            self.assertEqual(caught.exception.code, "authentication-required")
            self.assertIn(("progress", {"stage": "browser-signin-rejected"}, {}), reject_events)
        finally:
            server.stop()

        # 4. Malformed payload from trusted Google origin returns decryption-error.
        _, _, cache = load_upstream()

        async def malformed_handler(request):
            ws = web.WebSocketResponse()
            await ws.prepare(request)
            async for msg in ws:
                req = json.loads(msg.data)
                method = req["method"]
                if method == "Target.getTargets":
                    await ws.send_json(
                        {
                            "id": req["id"],
                            "result": {"targetInfos": [{"targetId": "t1", "type": "page", "url": "https://myaccount.google.com/"}]},
                        }
                    )
                elif method == "Target.attachToTarget":
                    await ws.send_json({"id": req["id"], "result": {"sessionId": "s1"}})
                elif method == "Page.getFrameTree":
                    await ws.send_json(
                        {"id": req["id"], "result": {"frameTree": {"frame": {"id": "f1", "url": "https://myaccount.google.com/"}}}}
                    )
                elif method == "Network.getCookies":
                    await ws.send_json(
                        {
                            "id": req["id"],
                            "result": {
                                "cookies": [{"name": "oauth_token", "value": SECRET, "domain": ".google.com", "secure": True}]
                            },
                        }
                    )
                elif method == "Page.navigate":
                    await ws.send_json({"id": req["id"], "result": {"frameId": "f1"}})
                    await ws.send_json(
                        {
                            "method": "Runtime.executionContextCreated",
                            "sessionId": "s1",
                            "params": {
                                "context": {
                                    "id": 1,
                                    "origin": "https://accounts.google.com",
                                    "auxData": {"isDefault": True, "type": "default", "frameId": "f1"},
                                }
                            },
                        }
                    )
                    await ws.send_json(
                        {
                            "method": "Runtime.bindingCalled",
                            "sessionId": "s1",
                            "params": {"name": "__tagtrailAuth", "executionContextId": 1, "payload": "not-json"},
                        }
                    )
                else:
                    await ws.send_json({"id": req["id"], "result": {}})
            return ws

        server = _MockCDPServer(malformed_handler)
        server.start()
        proc = _FakeProcess()
        transport = Mock()
        transport.register.side_effect = lambda: cache.set_cached_value("fcm_credentials", bundle()["fcm_credentials"])
        adapter = self._make_adapter([], credential_bundle={"username": "cached@example.invalid"})
        try:
            with patch.object(subprocess, "Popen", side_effect=self._write_port_file_on_popen(server, proc)), \
                 patch("worker.cdp_browser.close_owned_browser"), \
                 patch("worker.cdp_browser.psutil.Process", return_value=Mock(pid=proc.pid, create_time=Mock(return_value=1.0))), \
                 patch("worker.adapter.FCMTransport", return_value=transport), \
                 patch("gpsoauth.exchange_token", return_value={"Token": SECRET}):
                with self.assertRaises(WorkerError) as caught:
                    authenticate_cdp_browser(adapter)
            self.assertEqual(caught.exception.code, "decryption-error")
        finally:
            server.stop()

    def test_adapter_routes_cdp_and_default_chromedriver(self):
        cdp_request = {
            "command": "authenticate",
            "credential_bundle": bundle(),
            "browser_helper": {"enabled": True, "mode": "cdp", "chrome_binary": sys.executable},
        }
        cdp_adapter = GoogleAdapter(cdp_request, lambda *a, **kw: None, time.monotonic() + 5)
        with patch("worker.cdp_browser.authenticate_cdp_browser") as cdp_auth, \
             patch("worker.browser.authenticate_browser") as driver_auth, \
             patch.object(cdp_adapter, "oauth", return_value="tok"), \
             patch.object(cdp_adapter, "owner_key", return_value=OWNER):
            result = cdp_adapter.execute()
        cdp_auth.assert_called_once_with(cdp_adapter)
        driver_auth.assert_not_called()
        self.assertEqual(result["status"], "authenticated")

        legacy_request = {
            "command": "authenticate",
            "credential_bundle": bundle(),
            "browser_helper": {"enabled": True, "chromedriver_path": sys.executable},
        }
        legacy_adapter = GoogleAdapter(legacy_request, lambda *a, **kw: None, time.monotonic() + 5)
        with patch("worker.cdp_browser.authenticate_cdp_browser") as cdp_auth, \
             patch("worker.browser.authenticate_browser") as driver_auth, \
             patch.object(legacy_adapter, "oauth", return_value="tok"), \
             patch.object(legacy_adapter, "owner_key", return_value=OWNER):
            result = legacy_adapter.execute()
        driver_auth.assert_called_once_with(legacy_adapter)
        cdp_auth.assert_not_called()
        self.assertEqual(result["status"], "authenticated")


if __name__ == "__main__":
    unittest.main()
