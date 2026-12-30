"""Isolated NDJSON entrypoint for TagTrail's Apple Find My worker."""

from __future__ import annotations

import contextlib
import io
import json
import logging
import signal
import sys
import threading
import time
from typing import Any

from worker.errors import WorkerError
from worker.protocol import Emitter

PROTOCOL_VERSION = 1
MAX_APPLE_LINE_BYTES = 4 * 1024 * 1024
MAX_APPLE_BUNDLE_BYTES = 3 * 1024 * 1024
MAX_ACCESSORY_BASE64_BYTES = 2 * 1024 * 1024
APPLE_COMMANDS = frozenset({
    "doctor",
    "apple_login",
    "apple_submit_2fa",
    "parse_accessory",
    "list_devices",
    "poll",
    "start_sound",
})
_ALLOWED_REQUEST_KEYS = frozenset({
    "protocol_version",
    "request_id",
    "command",
    "timeout_ms",
    "credential_bundle",
    "device_id",
    "apple_auth",
    "accessory_data",
})
_AUTH_COMMANDS = frozenset({"apple_login", "apple_submit_2fa"})


class DiagnosticSink(io.TextIOBase):
    """Discard third-party diagnostics so secrets never reach protocol streams."""

    def write(self, text: str) -> int:
        return len(text)

    def flush(self) -> None:
        pass


class AppleEmitter(Emitter):
    """Emitter subclass allowing up to MAX_APPLE_LINE_BYTES per NDJSON message."""

    def emit(self, event: str, payload: Any = None, **fields: Any) -> None:
        on_main = threading.get_ident() == self._main_thread_id
        raise_deferred = False
        if on_main:
            self._main_emitting = True
        try:
            with self.lock:
                if self.terminal:
                    return
                message: dict[str, Any] = {
                    "protocol_version": PROTOCOL_VERSION,
                    "request_id": self.request_id,
                    "event": event,
                }
                if payload is not None:
                    message["payload"] = payload
                message.update(fields)
                encoded = (
                    json.dumps(
                        message,
                        ensure_ascii=False,
                        allow_nan=False,
                        separators=(",", ":"),
                    )
                    + "\n"
                )
                size = len(encoded.encode("utf-8"))
                budget = 8 * MAX_APPLE_LINE_BYTES - (0 if event in {"result", "error"} else 1024)
                if size > MAX_APPLE_LINE_BYTES or self.total + size > budget:
                    raise WorkerError("protocol-error")
                self.output.write(encoded)
                self.output.flush()
                self.total += size
                if event in {"result", "error"}:
                    self.terminal = True
        finally:
            if on_main:
                self._main_emitting = False
                if self._deferred_timeout:
                    self._deferred_timeout = False
                    if not self.terminal:
                        raise_deferred = True
        if raise_deferred:
            raise WorkerError("timeout")


def _unique_object_pairs(pairs: list[tuple[str, Any]]) -> dict[str, Any]:
    result: dict[str, Any] = {}
    for key, value in pairs:
        if key in result:
            raise ValueError("duplicate key")
        result[key] = value
    return result


def _reject_constant(_: str) -> Any:
    raise ValueError("non-standard JSON constant")


def decode_apple_request(line: bytes) -> dict[str, Any]:
    try:
        if not isinstance(line, (bytes, bytearray)):
            raise ValueError()
        if len(line) > MAX_APPLE_LINE_BYTES or not line.endswith(b"\n"):
            raise ValueError()
        request = json.loads(
            line.decode("utf-8"),
            object_pairs_hook=_unique_object_pairs,
            parse_constant=_reject_constant,
        )
        if not isinstance(request, dict):
            raise ValueError()
        if set(request) - _ALLOWED_REQUEST_KEYS:
            raise ValueError()
        if type(request["protocol_version"]) is not int or request["protocol_version"] != PROTOCOL_VERSION:
            raise ValueError()
        if not isinstance(request["request_id"], str) or not 1 <= len(request["request_id"]) <= 128:
            raise ValueError()
        command = request["command"]
        if command not in APPLE_COMMANDS:
            raise ValueError()
        if type(request["timeout_ms"]) is not int or not 0 < request["timeout_ms"] <= 300_000:
            raise ValueError()

        if command in {"poll", "start_sound"}:
            device_id = request.get("device_id")
            if not isinstance(device_id, str) or not 1 <= len(device_id) <= 1024:
                raise ValueError()
        elif "device_id" in request:
            raise ValueError()

        if "credential_bundle" in request:
            bundle = request["credential_bundle"]
            if (
                not isinstance(bundle, dict)
                or len(json.dumps(bundle).encode("utf-8")) > MAX_APPLE_BUNDLE_BYTES
            ):
                raise ValueError()

        if "apple_auth" in request:
            if command not in _AUTH_COMMANDS or not isinstance(request["apple_auth"], dict):
                raise ValueError()
            auth = request["apple_auth"]
            if command == "apple_login":
                if set(auth) - {"email", "password", "init_airtags"}:
                    raise ValueError()
                if not isinstance(auth.get("email"), str) or not 1 <= len(auth["email"].strip()) <= 320:
                    raise ValueError()
                if not isinstance(auth.get("password"), str) or not 1 <= len(auth["password"]) <= 1024:
                    raise ValueError()
                if "init_airtags" in auth and type(auth["init_airtags"]) is not bool:
                    raise ValueError()
            else:
                if set(auth) - {"code", "method", "phone_id"}:
                    raise ValueError()
                if not isinstance(auth.get("code"), str) or not 1 <= len(auth["code"].strip()) <= 32:
                    raise ValueError()
                if "method" in auth and auth["method"] not in {"trusted_device", "sms"}:
                    raise ValueError()
                if "phone_id" in auth and (type(auth["phone_id"]) is not int or auth["phone_id"] < 0):
                    raise ValueError()
        elif command in _AUTH_COMMANDS:
            raise ValueError()

        if "accessory_data" in request:
            if command != "parse_accessory" or not isinstance(request["accessory_data"], dict):
                raise ValueError()
            acc = request["accessory_data"]
            if set(acc) - {"filename", "base64"}:
                raise ValueError()
            if "filename" in acc and (not isinstance(acc["filename"], str) or len(acc["filename"]) > 512):
                raise ValueError()
            if (
                not isinstance(acc.get("base64"), str)
                or not 1 <= len(acc["base64"]) <= MAX_ACCESSORY_BASE64_BYTES
            ):
                raise ValueError()
        elif command == "parse_accessory":
            raise ValueError()

        return request
    except (KeyError, ValueError, TypeError, UnicodeError, RecursionError):
        raise WorkerError("protocol-error") from None


def classify(exc: BaseException) -> WorkerError:
    from worker.apple_adapter import classify_apple_error
    return classify_apple_error(exc)


def main() -> int:
    stdout, stderr = sys.stdout, sys.stderr
    sys.stdout, sys.stderr = DiagnosticSink(), DiagnosticSink()
    emitter = AppleEmitter(stdout, "invalid")
    adapter = None
    logging.disable(logging.CRITICAL)

    def deadline_expired(signum: int, frame: Any) -> None:
        if emitter.defer_signal():
            return
        raise WorkerError("timeout")

    signal.signal(signal.SIGALRM, deadline_expired)
    signal.signal(signal.SIGTERM, deadline_expired)
    signal.signal(signal.SIGINT, deadline_expired)
    signal.setitimer(signal.ITIMER_REAL, 5)
    try:
        line = sys.stdin.buffer.readline(MAX_APPLE_LINE_BYTES + 1)
        try:
            raw = json.loads(line)
            if (
                isinstance(raw, dict)
                and isinstance(raw.get("request_id"), str)
                and 1 <= len(raw["request_id"]) <= 128
            ):
                emitter.request_id = raw["request_id"]
        except (ValueError, UnicodeError, RecursionError):
            pass
        request = decode_apple_request(line)
        emitter.request_id = request["request_id"]
        limit = 120 if request["command"] in _AUTH_COMMANDS else 45
        timeout = min(request["timeout_ms"] / 1000.0, limit)
        deadline = time.monotonic() + timeout
        signal.setitimer(signal.ITIMER_REAL, timeout)
        emitter.emit("ready", payload={"worker": "TagTrailAppleWorker"})
        with contextlib.redirect_stdout(DiagnosticSink()), contextlib.redirect_stderr(DiagnosticSink()):
            from worker.apple_adapter import AppleAdapter
            adapter = AppleAdapter(request, emitter.emit, deadline)
            result = adapter.execute()
            adapter.close()
            adapter = None
        signal.setitimer(signal.ITIMER_REAL, 0)
        emitter.emit("result", payload=result)
        return 0
    except BaseException as exc:
        signal.setitimer(signal.ITIMER_REAL, 0)
        with contextlib.redirect_stdout(DiagnosticSink()), contextlib.redirect_stderr(DiagnosticSink()):
            if adapter is not None:
                try:
                    adapter.close()
                except BaseException:
                    pass
                adapter = None
            try:
                error = classify(exc)
            except Exception:
                error = WorkerError("internal-error")
        fields: dict[str, Any] = {"code": error.code}
        if error.retry_after_ms is not None:
            fields["retry_after_ms"] = error.retry_after_ms
        if not emitter.terminal:
            emitter.emit("error", **fields)
            stderr.write("TagTrailAppleWorker: " + error.code + "\n")
            stderr.flush()
            return 1
        return 0
    finally:
        signal.setitimer(signal.ITIMER_REAL, 0)
        if adapter is not None:
            with contextlib.redirect_stdout(DiagnosticSink()), contextlib.redirect_stderr(DiagnosticSink()):
                try:
                    adapter.close()
                except BaseException:
                    pass


if __name__ == "__main__":
    raise SystemExit(main())
