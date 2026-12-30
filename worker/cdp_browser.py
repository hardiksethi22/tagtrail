"""Direct real-browser Chromium sign-in via loopback DevTools (CDP).

Launches the user's installed Chromium-family browser with a dedicated
mode-0700 ``auth-profile`` and ``--remote-debugging-port=0``, avoiding
ChromeDriver, WebDriver automation markers, TCC cookie copies, and ``alert()``
popups.
"""
import asyncio
import json
import os
from pathlib import Path
import subprocess
import sys
import threading
import time
import urllib.parse

import aiohttp
import psutil

from worker.browser import (
    AUTH_PROFILE,
    _extract_oauth_cookie_value,
    _is_google_account_origin,
    close_owned_browser,
)
from worker.errors import WorkerError

_ALLOWED_OAUTH_DOMAINS = frozenset({
    "google.com",
    ".google.com",
    "accounts.google.com",
    ".accounts.google.com",
})
_COOKIE_URLS = [
    "https://accounts.google.com",
    "https://myaccount.google.com",
    "https://google.com",
]
_EMBEDDED_SETUP_URL = "https://accounts.google.com/EmbeddedSetup"
_ACCOUNTS_HOME_URL = "https://accounts.google.com/"
_DEVTOOLS_PORT_FILENAME = "DevToolsActivePort"
_BINDING_NAME = "__tagtrailAuth"
_MAX_WS_MESSAGE_BYTES = 4 * 1024 * 1024
_CLOSE_VIEW_GRACE_SECONDS = 0.5

_MM_CDP_SHIM_SCRIPT = f"""
(function() {{
  if (window === window.top &&
      (location.origin === "https://accounts.google.com" ||
       location.origin === "https://myaccount.google.com")) {{
    window.mm = {{
      setVaultSharedKeys: function(str, vaultKeys) {{
        var serialized = typeof vaultKeys === "string" ? vaultKeys : JSON.stringify(vaultKeys);
        window.{_BINDING_NAME}(JSON.stringify({{method: "setVaultSharedKeys", vaultKeys: serialized}}));
      }},
      closeView: function() {{
        window.{_BINDING_NAME}(JSON.stringify({{method: "closeView"}}));
      }}
    }};
  }}
}})();
"""

_EMAIL_CAPTURE_SCRIPT = """
(function() {
    var selectors = [
        '[data-email]',
        '[data-identifier]',
        'input[type="email"]',
        'input[name="identifier"]',
        'input[name="Email"]'
    ];
    for (var i = 0; i < selectors.length; i++) {
        var el = document.querySelector(selectors[i]);
        if (!el) continue;
        var value = el.getAttribute('data-email') || el.getAttribute('data-identifier') || el.value || '';
        value = value.trim();
        if (value.indexOf('@') > 0 && value.indexOf(' ') === -1) return value;
    }
    var hinted = document.querySelector('[aria-label*="@"]');
    if (hinted) {
        var label = hinted.getAttribute('aria-label') || '';
        var match = label.match(/[A-Za-z0-9._%+\\-]+@[A-Za-z0-9.\\-]+\\.[A-Za-z]{2,}/);
        if (match) return match[0];
    }
    return null;
})();
"""


class _CDPCommandError(Exception):
    """Raised when a CDP command returns an error response or socket closes."""


def _is_rejection_url(url):
    return isinstance(url, str) and ("/signin/rejected" in url or "/signin/denied" in url)


def _log_cdp_diagnostic(phase, detail=None):
    message = f"TagTrailCDP: {phase}"
    if detail:
        message = f"{message} ({detail})"
    try:
        sys.stderr.write(message + "\n")
        sys.stderr.flush()
    except OSError:
        pass


def _drain_stderr_categories(pipe, categories):
    """Consume browser stderr without buffering sensitive text or blocking Chrome."""
    keywords = (
        ("singleton", "singleton-lock"),
        ("address already in use", "port-in-use"),
        ("crash", "crash"),
        ("fatal", "fatal"),
        ("sandbox", "sandbox"),
        ("machport", "mach-port"),
        ("permission denied", "permission-denied"),
    )
    try:
        for raw_line in iter(pipe.readline, b""):
            lower = raw_line[:512].decode("utf-8", errors="ignore").lower()
            for needle, tag in keywords:
                if needle in lower and tag not in categories:
                    categories.append(tag)
                    if len(categories) >= 6:
                        return
    except Exception:
        pass
    finally:
        try:
            pipe.close()
        except OSError:
            pass


def _sanitize_email(raw):
    if not isinstance(raw, str):
        return None
    cleaned = raw.strip()
    if not cleaned or len(cleaned) > 254:
        return None
    if any(ch.isspace() or ord(ch) < 32 or ord(ch) == 127 for ch in cleaned):
        return None
    parts = cleaned.split("@")
    if len(parts) != 2:
        return None
    local, domain = parts
    if not local or not domain or "." not in domain:
        return None
    if domain.startswith(".") or domain.endswith("."):
        return None
    return cleaned


def _extract_oauth_token_from_cookies(cookies):
    if not isinstance(cookies, list):
        return None
    for cookie in cookies:
        if not isinstance(cookie, dict):
            continue
        if cookie.get("name") != "oauth_token":
            continue
        if cookie.get("secure") is not True:
            continue
        domain = cookie.get("domain")
        if not isinstance(domain, str) or domain.lower() not in _ALLOWED_OAUTH_DOMAINS:
            continue
        value = _extract_oauth_cookie_value(cookie)
        if value:
            return value
    return None


def _parse_devtools_active_port(raw_text):
    """Parse Chrome's DevToolsActivePort file into (port, ws_path)."""
    if not isinstance(raw_text, str):
        raise ValueError("DevToolsActivePort content must be text")
    lines = [line.strip() for line in raw_text.splitlines() if line.strip()]
    if len(lines) < 2:
        raise ValueError("Incomplete DevToolsActivePort")
    port_text, ws_path = lines[0], lines[1]
    if not port_text.isascii() or not port_text.isdigit():
        raise ValueError("Invalid DevToolsActivePort port")
    port = int(port_text)
    if not 1 <= port <= 65535:
        raise ValueError("DevToolsActivePort port out of range")
    if (
        not ws_path.startswith("/devtools/browser/")
        or len(ws_path) <= len("/devtools/browser/")
        or any(ch.isspace() or ch in "?#@\\" for ch in ws_path)
    ):
        raise ValueError("Invalid DevToolsActivePort path")
    candidate = f"ws://127.0.0.1:{port}{ws_path}"
    parsed = urllib.parse.urlsplit(candidate)
    if (
        parsed.scheme != "ws"
        or parsed.hostname != "127.0.0.1"
        or parsed.port != port
        or parsed.username is not None
        or parsed.password is not None
    ):
        raise ValueError("DevToolsActivePort URL must be loopback")
    return port, ws_path


def _devtools_ws_url(port, ws_path):
    return f"ws://127.0.0.1:{port}{ws_path}"


def _remove_file_quietly(path):
    try:
        path.unlink()
    except OSError:
        pass


def _wait_for_devtools_active_port(port_file, proc, remaining):
    while True:
        remaining()
        rc = proc.poll()
        if rc is not None:
            _log_cdp_diagnostic("browser-exited-before-port", f"rc={rc}")
            raise WorkerError("authentication-required")
        try:
            content = port_file.read_text(encoding="utf-8")
            return _parse_devtools_active_port(content)
        except (OSError, UnicodeDecodeError, ValueError):
            time.sleep(min(0.1, max(0.0, remaining())))


def _is_trusted_binding_event(ctx, event_url, top_frame_id):
    if not _is_google_account_origin(event_url):
        return False
    if not isinstance(ctx, dict):
        return False
    if not _is_google_account_origin(ctx.get("origin")):
        return False
    aux_data = ctx.get("auxData")
    if isinstance(aux_data, dict):
        aux_type = aux_data.get("type")
        if aux_type is not None and aux_type != "default":
            return False
        aux_frame_id = aux_data.get("frameId")
        if top_frame_id and aux_frame_id and aux_frame_id != top_frame_id:
            return False
    return True


def _validate_chrome_binary(config):
    raw_binary = config.get("chrome_binary", "")
    if not isinstance(raw_binary, str) or not raw_binary.strip():
        raise WorkerError("authentication-required")
    chrome_binary = Path(raw_binary)
    if (
        not chrome_binary.is_absolute()
        or not os.path.isfile(chrome_binary)
        or not os.access(chrome_binary, os.X_OK)
    ):
        raise WorkerError("authentication-required")
    return chrome_binary


def _prepare_profile(config):
    artifact_root = Path(config.get("artifact_directory", "worker/.browser-state"))
    if artifact_root.is_absolute() or ".." in artifact_root.parts:
        raise WorkerError("protocol-error")
    if not artifact_root.resolve().is_relative_to(Path.cwd().resolve()):
        raise WorkerError("protocol-error")
    artifact_root.mkdir(mode=0o700, parents=True, exist_ok=True)
    artifact_root.chmod(0o700)
    profile = artifact_root / AUTH_PROFILE
    profile.mkdir(mode=0o700, exist_ok=True)
    profile.chmod(0o700)
    return profile


def _process_alive(proc, phase="browser-exited"):
    rc = proc.poll()
    if rc is not None:
        _log_cdp_diagnostic(phase, f"rc={rc}")
        raise WorkerError("authentication-required")


class _CDPSession:
    """Minimal asyncio client over Chrome's loopback DevTools WebSocket."""

    def __init__(self, ws, remaining):
        self.ws = ws
        self.remaining = remaining
        self._next_id = 1
        self._pending = {}
        self._reader_task = None
        self.closed = False
        self.target_infos = {}
        self.active_target_id = None
        self.active_session_id = None
        self.current_url = ""
        self.top_frame_id = None
        self.contexts = {}
        self.binding_events = asyncio.Queue()

    def start(self):
        self._reader_task = asyncio.create_task(self._reader_loop())

    async def close(self):
        self.closed = True
        if self._reader_task is not None:
            self._reader_task.cancel()
            try:
                await self._reader_task
            except (asyncio.CancelledError, Exception):
                pass
            self._reader_task = None
        self._fail_pending()

    def _fail_pending(self):
        pending = list(self._pending.values())
        self._pending.clear()
        for future in pending:
            if not future.done():
                future.set_exception(_CDPCommandError("CDP connection closed"))

    async def _reader_loop(self):
        try:
            async for message in self.ws:
                if message.type == aiohttp.WSMsgType.TEXT:
                    try:
                        payload = json.loads(message.data)
                    except (ValueError, TypeError):
                        continue
                    if not isinstance(payload, dict):
                        continue
                    if "id" in payload:
                        future = self._pending.pop(payload["id"], None)
                        if future is not None and not future.done():
                            if "error" in payload:
                                future.set_exception(_CDPCommandError("CDP command error"))
                            else:
                                result = payload.get("result")
                                future.set_result(result if isinstance(result, dict) else {})
                    elif "method" in payload:
                        self._handle_event(payload)
                elif message.type in (aiohttp.WSMsgType.CLOSE, aiohttp.WSMsgType.CLOSED, aiohttp.WSMsgType.ERROR):
                    break
        except asyncio.CancelledError:
            raise
        except Exception:
            pass
        finally:
            self.closed = True
            self._fail_pending()

    def _handle_event(self, payload):
        method = payload.get("method")
        params = payload.get("params")
        if not isinstance(params, dict):
            return
        session_id = payload.get("sessionId")

        if method in ("Target.targetCreated", "Target.targetInfoChanged"):
            info = params.get("targetInfo")
            if isinstance(info, dict) and isinstance(info.get("targetId"), str):
                target_id = info["targetId"]
                self.target_infos[target_id] = info
                if target_id == self.active_target_id and isinstance(info.get("url"), str):
                    self.current_url = info["url"]
            return
        if method == "Target.targetDestroyed":
            target_id = params.get("targetId")
            self.target_infos.pop(target_id, None)
            if target_id == self.active_target_id:
                self._clear_active_target()
            return
        if method == "Target.detachedFromTarget":
            if params.get("sessionId") == self.active_session_id:
                self._clear_active_target()
            return

        if session_id != self.active_session_id:
            return
        if method == "Page.frameNavigated":
            frame = params.get("frame")
            if isinstance(frame, dict) and not frame.get("parentId"):
                frame_id = frame.get("id")
                if isinstance(frame_id, str) and frame_id:
                    self.top_frame_id = frame_id
                if isinstance(frame.get("url"), str):
                    self.current_url = frame["url"]
        elif method == "Runtime.executionContextCreated":
            ctx = params.get("context")
            if isinstance(ctx, dict) and isinstance(ctx.get("id"), int):
                self.contexts[ctx["id"]] = ctx
        elif method == "Runtime.executionContextDestroyed":
            ctx_id = params.get("executionContextId")
            if isinstance(ctx_id, int):
                self.contexts.pop(ctx_id, None)
        elif method == "Runtime.executionContextsCleared":
            self.contexts.clear()
        elif method == "Runtime.bindingCalled":
            if params.get("name") == _BINDING_NAME:
                ctx = self.contexts.get(params.get("executionContextId"))
                ctx_snapshot = dict(ctx) if isinstance(ctx, dict) else None
                self.binding_events.put_nowait(
                    (params, ctx_snapshot, self.current_url, self.top_frame_id)
                )

    def _clear_active_target(self):
        self.active_target_id = None
        self.active_session_id = None
        self.top_frame_id = None
        self.contexts.clear()

    async def send(self, method, params=None, *, session_id=None, timeout=10.0):
        if self.closed:
            raise _CDPCommandError("CDP connection closed")
        command_id = self._next_id
        self._next_id += 1
        message = {"id": command_id, "method": method}
        if params is not None:
            message["params"] = params
        if session_id is not None:
            message["sessionId"] = session_id
        loop = asyncio.get_running_loop()
        future = loop.create_future()
        self._pending[command_id] = future
        try:
            await self.ws.send_json(message)
            wait_s = min(timeout, self.remaining())
            return await asyncio.wait_for(future, timeout=wait_s)
        except asyncio.TimeoutError:
            self._pending.pop(command_id, None)
            if self.remaining() <= 0:
                raise WorkerError("timeout") from None
            raise _CDPCommandError("CDP command timed out") from None
        except _CDPCommandError:
            raise
        except Exception:
            self._pending.pop(command_id, None)
            raise _CDPCommandError("CDP send failed") from None

    async def attach_page_target(self, proc, *, install_unlock_shim=False):
        while True:
            self.remaining()
            _process_alive(proc)
            if self.closed:
                raise WorkerError("authentication-required")
            try:
                result = await self.send("Target.getTargets")
            except _CDPCommandError:
                _process_alive(proc)
                if self.closed:
                    raise WorkerError("authentication-required")
                await asyncio.sleep(min(0.1, self.remaining()))
                continue
            infos = result.get("targetInfos")
            if isinstance(infos, list):
                for info in infos:
                    if isinstance(info, dict) and isinstance(info.get("targetId"), str):
                        self.target_infos[info["targetId"]] = info
            pages = [
                info for info in self.target_infos.values()
                if info.get("type") == "page" and isinstance(info.get("targetId"), str)
            ]
            if not pages:
                await asyncio.sleep(min(0.1, self.remaining()))
                continue
            chosen = next(
                (page for page in pages if _is_google_account_origin(page.get("url", ""))),
                pages[0],
            )
            target_id = chosen["targetId"]
            try:
                attached = await self.send(
                    "Target.attachToTarget",
                    {"targetId": target_id, "flatten": True},
                )
            except _CDPCommandError:
                self.target_infos.pop(target_id, None)
                continue
            session_id = attached.get("sessionId")
            if not isinstance(session_id, str) or not session_id:
                self.target_infos.pop(target_id, None)
                continue
            self.active_target_id = target_id
            self.active_session_id = session_id
            self.current_url = chosen.get("url", "") if isinstance(chosen.get("url"), str) else ""
            self.top_frame_id = None
            self.contexts.clear()
            try:
                # `Network.getCookies` does not require `Network.enable`; skipping it avoids
                # flooding the DevTools socket with every page asset event during Google login.
                await self.send("Page.enable", session_id=session_id)
                await self.send("Runtime.enable", session_id=session_id)
                try:
                    tree = await self.send("Page.getFrameTree", session_id=session_id, timeout=5.0)
                    frame = tree.get("frameTree", {}).get("frame", {})
                    if isinstance(frame, dict):
                        if isinstance(frame.get("id"), str) and frame["id"]:
                            self.top_frame_id = frame["id"]
                        if isinstance(frame.get("url"), str) and frame["url"]:
                            self.current_url = frame["url"]
                except _CDPCommandError:
                    pass
                if install_unlock_shim:
                    await self.install_unlock_shim()
            except _CDPCommandError:
                self._clear_active_target()
                self.target_infos.pop(target_id, None)
                await asyncio.sleep(min(0.1, self.remaining()))
                continue
            return

    async def install_unlock_shim(self):
        session_id = self.active_session_id
        if not session_id:
            raise _CDPCommandError("No active target session")
        await self.send(
            "Runtime.addBinding",
            {"name": _BINDING_NAME},
            session_id=session_id,
        )
        await self.send(
            "Page.addScriptToEvaluateOnNewDocument",
            {"source": _MM_CDP_SHIM_SCRIPT},
            session_id=session_id,
        )

    def any_rejection_url(self):
        return _is_rejection_url(self.current_url)


def _exchange_credentials(adapter, cached_username, captured_email, oauth_token):
    from worker.adapter import FCMTransport

    resolved_username = _sanitize_email(cached_username) or captured_email or ""
    adapter.fcm = FCMTransport(adapter.remaining)
    try:
        adapter.fcm.register()
    finally:
        adapter.close()
    fcm_credentials = adapter.cache.get_cached_value("fcm_credentials")
    if not isinstance(fcm_credentials, dict):
        raise WorkerError("authentication-required")
    try:
        android_id = str(fcm_credentials["gcm"]["android_id"])
    except (KeyError, TypeError):
        raise WorkerError("authentication-required") from None
    exchanged = adapter.exchange_oauth_token(resolved_username, oauth_token, android_id)
    raw_email = exchanged.get("Email")
    resolved_email = (
        raw_email.strip()
        if isinstance(raw_email, str) and raw_email.strip()
        else resolved_username.strip()
    )
    if not resolved_email:
        raise WorkerError("authentication-required")
    return exchanged["Token"], resolved_email


def _process_binding_payload(params, ctx, event_url, top_frame_id, get_fmdn_shared_key):
    """Return ('shared_key', hex_str), ('closeView', None), or ('ignored', None)."""
    if not _is_trusted_binding_event(ctx, event_url, top_frame_id):
        return "ignored", None
    raw_payload = params.get("payload")
    try:
        data = json.loads(raw_payload)
    except (ValueError, TypeError):
        raise WorkerError("decryption-error") from None
    if not isinstance(data, dict):
        raise WorkerError("decryption-error")
    method = data.get("method")
    if method == "setVaultSharedKeys":
        vault_keys = data.get("vaultKeys")
        if "vaultKeys" not in data or not isinstance(vault_keys, str):
            raise WorkerError("decryption-error")
        try:
            shared = get_fmdn_shared_key(vault_keys)
        except Exception:
            raise WorkerError("decryption-error") from None
        if not shared:
            raise WorkerError("decryption-error")
        return "shared_key", shared.hex()
    if method == "closeView":
        return "closeView", None
    return "ignored", None


def _drain_binding_events_for_key(session, get_fmdn_shared_key):
    while not session.binding_events.empty():
        params, ctx, event_url, top_frame_id = session.binding_events.get_nowait()
        kind, value = _process_binding_payload(
            params, ctx, event_url, top_frame_id, get_fmdn_shared_key
        )
        if kind == "shared_key":
            return value
    return None


async def _run_cdp_flow(adapter, proc, ws_url, cached_username, unlock_url, get_fmdn_shared_key):
    timeout = aiohttp.ClientTimeout(total=None, sock_connect=min(10.0, adapter.remaining()))
    async with aiohttp.ClientSession(trust_env=False, timeout=timeout) as http_session:
        try:
            ws_timeout = min(10.0, adapter.remaining())
            ws = await asyncio.wait_for(
                http_session.ws_connect(
                    ws_url,
                    max_msg_size=_MAX_WS_MESSAGE_BYTES,
                    timeout=aiohttp.ClientWSTimeout(ws_close=ws_timeout),
                ),
                timeout=ws_timeout,
            )
        except asyncio.TimeoutError:
            if adapter.remaining() <= 0:
                raise WorkerError("timeout") from None
            _process_alive(proc)
            raise WorkerError("authentication-required") from None
        except aiohttp.ClientError:
            _process_alive(proc)
            raise WorkerError("authentication-required") from None
        cdp = _CDPSession(ws, adapter.remaining)
        cdp.start()
        try:
            try:
                await cdp.send("Target.setDiscoverTargets", {"discover": True})
            except _CDPCommandError:
                pass
            await cdp.attach_page_target(proc)

            # Step 1: Wait for secure oauth_token cookie and best-effort email capture.
            oauth_token = None
            captured_email = None
            while oauth_token is None:
                adapter.remaining()
                _process_alive(proc, "browser-exited-before-oauth")
                if cdp.any_rejection_url():
                    _log_cdp_diagnostic("signin-rejected")
                    adapter.emit("progress", payload={"stage": "browser-signin-rejected"})
                    raise WorkerError("authentication-required")
                if cdp.closed:
                    _log_cdp_diagnostic("cdp-closed-before-oauth")
                    raise WorkerError("authentication-required")
                if cdp.active_session_id is None:
                    await cdp.attach_page_target(proc)
                session_id = cdp.active_session_id
                try:
                    cookie_reply = await cdp.send(
                        "Network.getCookies",
                        {"urls": _COOKIE_URLS},
                        session_id=session_id,
                    )
                    oauth_token = _extract_oauth_token_from_cookies(cookie_reply.get("cookies"))
                except _CDPCommandError:
                    _process_alive(proc)
                    if cdp.closed:
                        raise WorkerError("authentication-required")
                    await asyncio.sleep(min(0.2, adapter.remaining()))
                    continue
                if captured_email is None and _is_google_account_origin(cdp.current_url):
                    try:
                        eval_reply = await cdp.send(
                            "Runtime.evaluate",
                            {"expression": _EMAIL_CAPTURE_SCRIPT, "returnByValue": True},
                            session_id=session_id,
                            timeout=2.0,
                        )
                        raw_value = eval_reply.get("result", {}).get("value")
                        captured_email = _sanitize_email(raw_value)
                    except _CDPCommandError:
                        pass
                if oauth_token is None:
                    await asyncio.sleep(min(0.2, adapter.remaining()))

            # Step 2: Register FCM and exchange oauth_token off the event loop.
            adapter.emit("progress", payload={"stage": "exchanging-credentials"})
            try:
                aas_token, resolved_email = await asyncio.to_thread(
                    _exchange_credentials, adapter, cached_username, captured_email, oauth_token
                )
            except Exception as exc:
                _log_cdp_diagnostic("exchange-failed", getattr(exc, "code", type(exc).__name__))
                raise
            adapter.cache.set_cached_value("aas_token", aas_token)
            adapter.cache.set_cached_value("username", resolved_email)

            # Step 3: Navigate to myaccount.google.com, inject origin-guarded window.mm
            # binding (no alert() popups), then unlock the security domain.
            adapter.emit("progress", payload={"stage": "unlocking-keys"})
            if cdp.active_session_id is None:
                await cdp.attach_page_target(proc)
            nav_to_accounts_sent = False
            while not _is_google_account_origin(cdp.current_url, myaccount_only=True):
                adapter.remaining()
                _process_alive(proc, "browser-exited-before-myaccount")
                if cdp.any_rejection_url():
                    _log_cdp_diagnostic("signin-rejected")
                    adapter.emit("progress", payload={"stage": "browser-signin-rejected"})
                    raise WorkerError("authentication-required")
                if cdp.closed:
                    _log_cdp_diagnostic("cdp-closed-before-myaccount")
                    raise WorkerError("authentication-required")
                if cdp.active_session_id is None:
                    await cdp.attach_page_target(proc)
                    nav_to_accounts_sent = False
                if not nav_to_accounts_sent:
                    try:
                        await cdp.send(
                            "Page.navigate",
                            {"url": _ACCOUNTS_HOME_URL},
                            session_id=cdp.active_session_id,
                        )
                        nav_to_accounts_sent = True
                    except _CDPCommandError:
                        _process_alive(proc, "browser-exited-during-myaccount-nav")
                        cdp._clear_active_target()
                        await asyncio.sleep(min(0.2, adapter.remaining()))
                        continue
                await asyncio.sleep(min(0.2, adapter.remaining()))

            unlock_navigated = False
            while not unlock_navigated:
                adapter.remaining()
                _process_alive(proc, "browser-exited-before-unlock")
                if cdp.closed:
                    _log_cdp_diagnostic("cdp-closed-before-unlock")
                    raise WorkerError("authentication-required")
                if cdp.active_session_id is None:
                    await cdp.attach_page_target(proc)
                try:
                    await cdp.install_unlock_shim()
                    await cdp.send(
                        "Page.navigate",
                        {"url": unlock_url},
                        session_id=cdp.active_session_id,
                    )
                    unlock_navigated = True
                except _CDPCommandError:
                    _process_alive(proc, "browser-exited-during-unlock-nav")
                    cdp._clear_active_target()
                    await asyncio.sleep(min(0.2, adapter.remaining()))

            close_deadline = None
            while True:
                adapter.remaining()
                if not cdp.binding_events.empty():
                    params, ctx, event_url, top_frame_id = cdp.binding_events.get_nowait()
                    kind, value = _process_binding_payload(
                        params, ctx, event_url, top_frame_id, get_fmdn_shared_key
                    )
                    if kind == "shared_key":
                        return value
                    if kind == "closeView" and close_deadline is None:
                        close_deadline = time.monotonic() + _CLOSE_VIEW_GRACE_SECONDS
                    continue
                if close_deadline is not None and time.monotonic() >= close_deadline:
                    raise WorkerError("authentication-required")
                if proc.poll() is not None or cdp.closed:
                    recovered = _drain_binding_events_for_key(cdp, get_fmdn_shared_key)
                    if recovered is not None:
                        return recovered
                    raise WorkerError("authentication-required")
                if cdp.any_rejection_url():
                    _log_cdp_diagnostic("signin-rejected")
                    adapter.emit("progress", payload={"stage": "browser-signin-rejected"})
                    raise WorkerError("authentication-required")
                if cdp.active_session_id is None:
                    await cdp.attach_page_target(proc, install_unlock_shim=True)
                wait_limit = min(0.2, adapter.remaining())
                if close_deadline is not None:
                    wait_limit = min(wait_limit, max(0.0, close_deadline - time.monotonic()))
                try:
                    item = await asyncio.wait_for(cdp.binding_events.get(), timeout=wait_limit)
                    cdp.binding_events.put_nowait(item)
                except asyncio.TimeoutError:
                    pass
        finally:
            await cdp.close()
            if not ws.closed:
                await ws.close()


def authenticate_cdp_browser(adapter):
    from KeyBackup.response_parser import get_fmdn_shared_key
    from KeyBackup.shared_key_request import get_security_domain_request_url

    config = adapter.request["browser_helper"]
    if config.get("enabled") is not True:
        raise WorkerError("authentication-required")
    chrome_binary = _validate_chrome_binary(config)
    profile = _prepare_profile(config)
    username = adapter.cache.get_cached_value("username")
    if username is None:
        username = ""
    if not isinstance(username, str):
        raise WorkerError("authentication-required")

    port_file = profile / _DEVTOOLS_PORT_FILENAME
    _remove_file_quietly(port_file)
    command = [
        str(chrome_binary),
        f"--user-data-dir={profile.resolve()}",
        "--remote-debugging-port=0",
        "--no-first-run",
        "--no-default-browser-check",
        _EMBEDDED_SETUP_URL,
    ]
    proc = None
    owned = []
    stderr_categories = []
    stderr_thread = None
    try:
        adapter.emit("progress", payload={"stage": "browser-authentication"})
        proc = subprocess.Popen(
            command,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.PIPE,
            close_fds=True,
        )
        stderr_pipe = getattr(proc, "stderr", None)
        if stderr_pipe is not None:
            stderr_thread = threading.Thread(
                target=_drain_stderr_categories,
                args=(stderr_pipe, stderr_categories),
                daemon=True,
            )
            stderr_thread.start()
        try:
            process = psutil.Process(proc.pid)
            owned = [(process.pid, process.create_time())]
        except psutil.Error:
            owned = []
        port, ws_path = _wait_for_devtools_active_port(port_file, proc, adapter.remaining)
        ws_url = _devtools_ws_url(port, ws_path)
        unlock_url = get_security_domain_request_url()
        with adapter._atomic_credentials():
            shared_key_hex = asyncio.run(
                _run_cdp_flow(
                    adapter,
                    proc,
                    ws_url,
                    username,
                    unlock_url,
                    get_fmdn_shared_key,
                )
            )
            adapter.cache.set_cached_value("shared_key", shared_key_hex)
    except Exception:
        if stderr_categories:
            _log_cdp_diagnostic("browser-stderr", ",".join(stderr_categories))
        raise
    finally:
        if owned:
            close_owned_browser(None, owned)
        elif proc is not None and proc.poll() is None:
            try:
                process = psutil.Process(proc.pid)
                close_owned_browser(None, [(process.pid, process.create_time())])
            except psutil.Error:
                pass
        if stderr_thread is not None:
            stderr_thread.join(timeout=0.5)
        _remove_file_quietly(port_file)
