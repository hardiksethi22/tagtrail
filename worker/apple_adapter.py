"""Isolated adapter over pyicloud (Apple devices) and findmy (imported AirTags).

Security guarantees:
- Never calls findmy keychain-dumping helpers or reads BeaconStore.
- Never persists plaintext pyicloud cookie files; cookies live only inside an
  ephemeral 0700 TemporaryDirectory and are serialized back into the in-memory
  credential bundle.
- Never stores a plaintext Apple ID password at the top level of
  credential_bundle, and always strips findmy's account.password once login
  completes (or fails/exits 2FA).
- Never logs credentials, 2FA codes, cookies, private keys, or coordinates.
"""

from __future__ import annotations

import asyncio
import base64
import binascii
import copy
from datetime import datetime, timezone
import hashlib
import importlib
import json
import math
import os
from pathlib import Path
import tempfile
import time
from typing import Any, Callable

from worker.errors import WorkerError

MAX_ACCESSORY_BYTES = 1024 * 1024
MAX_COOKIE_TOTAL_BYTES = 2 * 1024 * 1024
MAX_COOKIE_FILES = 64
DEFAULT_HTTP_TIMEOUT_S = 15.0
ANISETTELIBS_PATH = (
    Path.home() / "Library" / "Application Support" / "TagTrail" / "apple-anisette.bin"
)
_BUNDLE_KEYS = frozenset({
    "apple_id",
    "icloud_cookies",
    "findmy_state",
    "findmy_status",
    "findmy_phone_id",
    "accessories",
})
_PLAY_SOUND_SUBJECT = "TagTrail Alert"


def _is_real_number(value: Any) -> bool:
    return isinstance(value, (int, float)) and not isinstance(value, bool)


def _safe_cookie_name(name: Any) -> bool:
    return (
        isinstance(name, str)
        and 1 <= len(name) <= 255
        and name not in (".", "..")
        and "/" not in name
        and "\\" not in name
        and "\x00" not in name
        and Path(name).name == name
    )


def _ensure_private_dir(path: Path) -> None:
    path.mkdir(parents=True, exist_ok=True, mode=0o700)
    try:
        os.chmod(path, 0o700)
    except OSError:
        pass


def _ensure_private_file_mode(path: Path) -> None:
    if path.exists() and not path.is_symlink():
        try:
            os.chmod(path, 0o600)
        except OSError:
            pass


def _prepare_anisette_libs_path() -> Path:
    _ensure_private_dir(ANISETTELIBS_PATH.parent)
    _ensure_private_file_mode(ANISETTELIBS_PATH)
    return ANISETTELIBS_PATH


def _restore_cookie_dir(tmp_dir: str, cookies_map: Any) -> None:
    _ensure_private_dir(Path(tmp_dir))
    if not isinstance(cookies_map, dict):
        return
    if len(cookies_map) > MAX_COOKIE_FILES:
        raise WorkerError("protocol-error")
    total = 0
    for name, encoded in cookies_map.items():
        if not _safe_cookie_name(name) or not isinstance(encoded, str):
            raise WorkerError("protocol-error")
        try:
            raw = base64.b64decode(encoded.encode("ascii"), validate=True)
        except (ValueError, UnicodeEncodeError):
            raise WorkerError("protocol-error") from None
        total += len(raw)
        if total > MAX_COOKIE_TOTAL_BYTES:
            raise WorkerError("protocol-error")
        target = Path(tmp_dir) / name
        flags = os.O_WRONLY | os.O_CREAT | os.O_TRUNC
        fd = os.open(target, flags, 0o600)
        try:
            with os.fdopen(fd, "wb") as handle:
                handle.write(raw)
        except BaseException:
            raise
        _ensure_private_file_mode(target)


def _serialize_cookie_dir(tmp_dir: str) -> dict[str, str]:
    root = Path(tmp_dir)
    result: dict[str, str] = {}
    total = 0
    for entry in sorted(root.iterdir(), key=lambda p: p.name):
        if not _safe_cookie_name(entry.name) or entry.is_symlink() or not entry.is_file():
            continue
        if len(result) >= MAX_COOKIE_FILES:
            raise WorkerError("protocol-error")
        raw = entry.read_bytes()
        total += len(raw)
        if total > MAX_COOKIE_TOTAL_BYTES:
            raise WorkerError("protocol-error")
        result[entry.name] = base64.b64encode(raw).decode("ascii")
    return result


def _strip_findmy_password(state: dict[str, Any]) -> dict[str, Any]:
    cleaned = copy.deepcopy(state)
    account = cleaned.get("account")
    if isinstance(account, dict) and "password" in account:
        account["password"] = None
    return cleaned


def _findmy_login_state_value(state: Any) -> int | None:
    if not isinstance(state, dict):
        return None
    login = state.get("login")
    if not isinstance(login, dict):
        return None
    value = login.get("state")
    if isinstance(value, int) and not isinstance(value, bool):
        return value
    return None


def _require_2fa_value() -> int:
    try:
        from findmy import LoginState
        return int(LoginState.REQUIRE_2FA.value)
    except Exception:
        return 1


def _logged_in_value() -> int:
    try:
        from findmy import LoginState
        return int(LoginState.LOGGED_IN.value)
    except Exception:
        return 3


def _sanitize_bundle(
    bundle: dict[str, Any],
    *,
    keep_findmy_2fa_password: bool = False,
) -> dict[str, Any]:
    sanitized: dict[str, Any] = {}
    for key in _BUNDLE_KEYS:
        if key not in bundle or bundle[key] is None:
            continue
        value = bundle[key]
        if key == "findmy_state" and isinstance(value, dict):
            is_2fa = _findmy_login_state_value(value) == _require_2fa_value()
            if keep_findmy_2fa_password and is_2fa:
                sanitized[key] = copy.deepcopy(value)
            else:
                sanitized[key] = _strip_findmy_password(value)
        elif key == "accessories" and isinstance(value, list):
            sanitized[key] = copy.deepcopy(value)
        elif key == "icloud_cookies" and isinstance(value, dict):
            sanitized[key] = dict(value)
        else:
            sanitized[key] = value
    return sanitized


def _normalize_device_id(prefix: str, raw_id: str) -> str:
    cleaned = raw_id.strip()
    if cleaned.startswith(prefix):
        return cleaned
    return f"{prefix}{cleaned}"


def _stable_airtag_id(mapping: dict[str, Any]) -> str:
    identifier = mapping.get("identifier")
    if isinstance(identifier, str) and identifier.strip():
        return _normalize_device_id("airtag:", identifier)
    material = json.dumps(
        {
            "master_key": mapping.get("master_key"),
            "skn": mapping.get("skn"),
            "sks": mapping.get("sks"),
            "paired_at": mapping.get("paired_at"),
        },
        sort_keys=True,
        separators=(",", ":"),
    ).encode("utf-8")
    return f"airtag:{hashlib.sha256(material).hexdigest()[:16]}"


def _validate_coords(
    latitude: Any,
    longitude: Any,
    accuracy: Any,
) -> tuple[float, float, float | None]:
    if not _is_real_number(latitude) or not _is_real_number(longitude):
        raise ValueError("invalid coordinates")
    lat = float(latitude)
    lon = float(longitude)
    if not (math.isfinite(lat) and math.isfinite(lon)):
        raise ValueError("non-finite coordinates")
    if not (-90.0 <= lat <= 90.0 and -180.0 <= lon <= 180.0):
        raise ValueError("out-of-range coordinates")
    if accuracy is None:
        return lat, lon, None
    if not _is_real_number(accuracy):
        raise ValueError("invalid accuracy")
    acc = float(accuracy)
    if not math.isfinite(acc) or acc < 0.0:
        raise ValueError("out-of-range accuracy")
    return lat, lon, acc


def _parse_epoch_ms(value: Any) -> int | None:
    if value is None:
        return None
    if not _is_real_number(value):
        raise ValueError("invalid timestamp")
    numeric = float(value)
    if not math.isfinite(numeric) or numeric <= 0:
        raise ValueError("out-of-range timestamp")
    return int(round(numeric))


def _parse_datetime_ms(value: Any) -> int | None:
    if value is None:
        return None
    if not isinstance(value, datetime):
        raise ValueError("invalid datetime")
    dt = value if value.tzinfo is not None else value.replace(tzinfo=timezone.utc)
    ms = dt.timestamp() * 1000.0
    if not math.isfinite(ms) or ms <= 0:
        raise ValueError("out-of-range datetime")
    return int(round(ms))


def _normalize_2fa_code(raw_code: Any) -> str:
    if not isinstance(raw_code, str):
        raise WorkerError("protocol-error")
    compact = raw_code.replace(" ", "").replace("-", "").strip()
    if len(compact) != 6 or not (compact.isascii() and compact.isdigit()):
        raise WorkerError("protocol-error")
    return compact


def _extract_response_status(exc: Exception) -> int | None:
    code = getattr(exc, "code", None)
    if isinstance(code, int) and 100 <= code <= 599:
        return code
    response = getattr(exc, "response", None)
    status = getattr(response, "status_code", None)
    if isinstance(status, int) and 100 <= status <= 599:
        return status
    return None


def classify_apple_error(exc: BaseException) -> WorkerError:
    if isinstance(exc, WorkerError):
        return exc
    if isinstance(exc, (TimeoutError, asyncio.TimeoutError)):
        return WorkerError("timeout")

    try:
        import requests
        if isinstance(exc, requests.Timeout):
            return WorkerError("timeout")
        if isinstance(exc, requests.RequestException):
            return WorkerError("network-unavailable")
    except ImportError:
        pass

    try:
        import aiohttp
        if isinstance(exc, aiohttp.ClientError):
            return WorkerError("network-unavailable")
    except ImportError:
        pass

    try:
        import pyicloud.exceptions as pe
        auth_errors = tuple(
            getattr(pe, name)
            for name in (
                "PyiCloudAuthRequiredException",
                "PyiCloudFailedLoginException",
                "PyiCloud2FARequiredException",
                "PyiCloud2SARequiredException",
                "PyiCloudPasswordException",
                "PyiCloudNoStoredPasswordAvailableException",
                "PyiCloudAccountLockedException",
                "PyiCloudAcceptTermsException",
                "PyiCloudTrustedDeviceChallengeRequiredException",
                "PyiCloudTrustedDevicePromptException",
                "PyiCloudTrustedDeviceVerificationException",
                "PyiCloudSecurityKeyException",
                "PyiCloudSecurityKeyTimeoutException",
                "TokenException",
            )
            if hasattr(pe, name)
        )
        if isinstance(exc, auth_errors):
            return WorkerError("authentication-required")
        network_errors = tuple(
            getattr(pe, name)
            for name in ("PyiCloudConnectionException", "PyiCloudPCSTimeoutException")
            if hasattr(pe, name)
        )
        if isinstance(exc, network_errors):
            return WorkerError("network-unavailable")
        unsupported_errors = tuple(
            getattr(pe, name)
            for name in (
                "PyiCloudNoDevicesException",
                "PyiCloudServiceNotActivatedException",
                "PyiCloudEndpointGoneException",
            )
            if hasattr(pe, name)
        )
        if isinstance(exc, unsupported_errors):
            return WorkerError("unsupported-device")
        api_error = getattr(pe, "PyiCloudAPIResponseException", None)
        if api_error is not None and isinstance(exc, api_error):
            status = _extract_response_status(exc)
            if status in (401, 403, 421):
                return WorkerError("authentication-required")
            if status == 429:
                return WorkerError("rate-limited")
            if status is not None and 500 <= status <= 599:
                return WorkerError("network-unavailable")
            return WorkerError("internal-error")
    except ImportError:
        pass

    try:
        import findmy.errors as fe
        auth_errors = tuple(
            getattr(fe, name)
            for name in ("InvalidCredentialsError", "UnauthorizedError", "InvalidStateError")
            if hasattr(fe, name)
        )
        if isinstance(exc, auth_errors):
            return WorkerError("authentication-required")
        proto_error = getattr(fe, "UnhandledProtocolError", None)
        if proto_error is not None and isinstance(exc, proto_error):
            return WorkerError("protocol-error")
    except ImportError:
        pass

    if isinstance(exc, (ConnectionError, OSError)):
        return WorkerError("network-unavailable")
    return WorkerError("internal-error")


def _findmy_failure_status(exc: Exception) -> str:
    err = classify_apple_error(exc)
    if err.code == "authentication-required":
        return "auth-failed"
    if err.code == "network-unavailable":
        return "network-unavailable"
    if err.code == "timeout":
        return "timeout"
    return "anisette-unavailable"


class AppleAdapter:
    """Executes Apple Find My worker commands using pyicloud and findmy."""

    def __init__(
        self,
        request: dict[str, Any],
        emit: Callable[..., None],
        deadline: float,
    ) -> None:
        self.request = request
        self.emit = emit
        self.deadline = deadline
        self._closed = False

    def close(self) -> None:
        self._closed = True

    def remaining(self) -> float:
        duration = self.deadline - time.monotonic()
        if duration <= 0:
            raise WorkerError("timeout")
        return duration

    def _run_async(self, coro: Any) -> Any:
        timeout = self.remaining()
        async def _bounded() -> Any:
            return await asyncio.wait_for(coro, timeout=timeout)
        try:
            return asyncio.run(_bounded())
        except (TimeoutError, asyncio.TimeoutError):
            raise WorkerError("timeout") from None

    def _emit_bundle(
        self,
        bundle: dict[str, Any],
        *,
        keep_findmy_2fa_password: bool = False,
    ) -> dict[str, Any]:
        sanitized = _sanitize_bundle(
            bundle,
            keep_findmy_2fa_password=keep_findmy_2fa_password,
        )
        self.emit("credential_update", credential_bundle=sanitized)
        return sanitized

    def _load_pyicloud_cls(self) -> Any:
        import pyicloud
        return pyicloud.PyiCloudService

    def _load_findmy_module(self) -> Any:
        import findmy
        return findmy

    def _bound_session_timeouts(self, service: Any) -> None:
        session = getattr(service, "session", None)
        orig_request = getattr(session, "request", None)
        if not callable(orig_request):
            return
        adapter = self

        def bounded_request(method: Any, url: Any, *args: Any, **kwargs: Any) -> Any:
            limit = min(DEFAULT_HTTP_TIMEOUT_S, adapter.remaining())
            if kwargs.get("timeout") is None:
                kwargs["timeout"] = limit
            return orig_request(method, url, *args, **kwargs)

        try:
            session.request = bounded_request
        except (AttributeError, TypeError):
            pass

    def _open_existing_icloud(
        self,
        email: str,
        tmp_dir: str,
        cookies: Any,
    ) -> Any:
        if not email or not isinstance(cookies, dict) or not cookies:
            raise WorkerError("authentication-required")
        _restore_cookie_dir(tmp_dir, cookies)
        cls = self._load_pyicloud_cls()
        service = cls(
            email,
            password=None,
            cookie_directory=tmp_dir,
            refresh_interval=None,
            locate=False,
            pause_2fa=True,
            with_family=True,
            authenticate=False,
        )
        self._bound_session_timeouts(service)
        reused = service._try_reuse_cached_session(force_refresh=False, pause_2fa=True)
        if not reused:
            raise WorkerError("authentication-required")
        service._update_state()
        return service

    def _iter_icloud_devices(self, service: Any) -> list[Any]:
        devices_obj = service.devices
        if isinstance(devices_obj, dict):
            return list(devices_obj.values())
        return list(devices_obj)

    def _detect_2fa_method(self, service: Any) -> str:
        delivery = getattr(service, "two_factor_delivery_method", None)
        if delivery == "sms":
            return "sms"
        if delivery == "trusted_device":
            return "trusted_device"
        return "trusted_device"

    def _accessories_from_bundle(self, bundle: dict[str, Any]) -> list[dict[str, Any]]:
        raw = bundle.get("accessories")
        if not isinstance(raw, list):
            return []
        return [item for item in raw if isinstance(item, dict)]

    def execute(self) -> dict[str, Any]:
        command = self.request["command"]
        if command == "doctor":
            return self.doctor()
        if command == "apple_login":
            return self.apple_login()
        if command == "apple_submit_2fa":
            return self.apple_submit_2fa()
        if command == "parse_accessory":
            return self.parse_accessory()
        if command == "list_devices":
            return self.list_devices()
        if command == "poll":
            return self.poll()
        if command == "start_sound":
            return self.start_sound()
        raise WorkerError("protocol-error")

    def doctor(self) -> dict[str, Any]:
        has_findmy = False
        has_pyicloud = False
        try:
            importlib.import_module("findmy")
            has_findmy = True
        except Exception:
            has_findmy = False
        try:
            importlib.import_module("pyicloud")
            has_pyicloud = True
        except Exception:
            has_pyicloud = False
        return {
            "ok": has_findmy and has_pyicloud,
            "findmy": has_findmy,
            "pyicloud": has_pyicloud,
        }

    def apple_login(self) -> dict[str, Any]:
        auth = self.request["apple_auth"]
        email = auth["email"].strip().lower()
        password = auth["password"]
        init_airtags = auth.get("init_airtags", True)
        if not email or not password:
            raise WorkerError("authentication-required")

        prior = self.request.get("credential_bundle") or {}
        prior_email = str(prior.get("apple_id") or "").strip().lower()
        accessories = (
            self._accessories_from_bundle(prior)
            if (not prior_email or prior_email == email)
            else []
        )

        with tempfile.TemporaryDirectory(prefix="tagtrail-icloud-") as tmp_dir:
            _ensure_private_dir(Path(tmp_dir))
            if prior_email == email and isinstance(prior.get("icloud_cookies"), dict):
                _restore_cookie_dir(tmp_dir, prior["icloud_cookies"])
            cls = self._load_pyicloud_cls()
            try:
                service = cls(
                    email,
                    password,
                    cookie_directory=tmp_dir,
                    refresh_interval=None,
                    locate=False,
                    pause_2fa=True,
                    with_family=True,
                )
            except Exception as exc:
                raise classify_apple_error(exc) from None
            self._bound_session_timeouts(service)
            requires_2fa = bool(
                getattr(service, "requires_2fa", False)
                or getattr(service, "requires_2sa", False)
                or not getattr(service, "is_trusted_session", True)
            )
            method = self._detect_2fa_method(service) if requires_2fa else None
            icloud_cookies = _serialize_cookie_dir(tmp_dir)

        bundle: dict[str, Any] = {
            "apple_id": email,
            "icloud_cookies": icloud_cookies,
            "accessories": accessories,
        }

        findmy_ready = False
        keep_findmy_2fa_password = False
        if init_airtags:
            try:
                fm_result = self._login_findmy(email, password, preferred_method=method)
                findmy_ready = fm_result["ready"]
                bundle["findmy_status"] = fm_result["status"]
                if fm_result.get("state") is not None:
                    bundle["findmy_state"] = fm_result["state"]
                if fm_result.get("phone_id") is not None:
                    bundle["findmy_phone_id"] = fm_result["phone_id"]
                keep_findmy_2fa_password = fm_result["status"] == "requires_2fa"
            except WorkerError as exc:
                if exc.code == "timeout":
                    raise
                bundle["findmy_status"] = "anisette-unavailable"
                findmy_ready = False
            except Exception as exc:
                bundle["findmy_status"] = _findmy_failure_status(exc)
                findmy_ready = False
        else:
            bundle["findmy_status"] = "skipped"

        self._emit_bundle(bundle, keep_findmy_2fa_password=keep_findmy_2fa_password)
        return {
            "status": "requires_2fa" if requires_2fa else "authenticated",
            "method": method,
            "email": email,
            "findmy_ready": findmy_ready,
        }

    def _login_findmy(
        self,
        email: str,
        password: str,
        *,
        preferred_method: str | None,
    ) -> dict[str, Any]:
        findmy = self._load_findmy_module()
        login_state_enum = findmy.LoginState

        async def _flow() -> dict[str, Any]:
            libs_path = _prepare_anisette_libs_path()
            anisette = None
            account = None
            try:
                anisette = findmy.LocalAnisetteProvider(libs_path=libs_path)
                account = findmy.AsyncAppleAccount(anisette=anisette)
                state = await account.login(email, password)
                if state == login_state_enum.LOGGED_IN:
                    return {
                        "ready": True,
                        "status": "authenticated",
                        "state": _strip_findmy_password(account.to_json()),
                        "phone_id": None,
                    }
                if state == login_state_enum.REQUIRE_2FA:
                    phone_id = None
                    try:
                        methods = await account.get_2fa_methods()
                        for entry in methods:
                            if hasattr(entry, "phone_number_id"):
                                phone_id = int(entry.phone_number_id)
                                if preferred_method == "sms":
                                    break
                    except Exception:
                        phone_id = None
                    return {
                        "ready": False,
                        "status": "requires_2fa",
                        "state": account.to_json(),
                        "phone_id": phone_id,
                    }
                return {
                    "ready": False,
                    "status": "logged-out",
                    "state": None,
                    "phone_id": None,
                }
            finally:
                if account is not None:
                    try:
                        await account.close()
                    except Exception:
                        pass
                if anisette is not None:
                    try:
                        await anisette.close()
                    except Exception:
                        pass
                _ensure_private_file_mode(libs_path)

        return self._run_async(_flow())

    def apple_submit_2fa(self) -> dict[str, Any]:
        auth = self.request["apple_auth"]
        code = _normalize_2fa_code(auth.get("code"))
        method = auth.get("method", "trusted_device")
        prior = self.request.get("credential_bundle") or {}
        email = str(prior.get("apple_id") or "").strip().lower()
        cookies = prior.get("icloud_cookies")

        with tempfile.TemporaryDirectory(prefix="tagtrail-icloud-") as tmp_dir:
            _ensure_private_dir(Path(tmp_dir))
            try:
                service = self._open_existing_icloud(email, tmp_dir, cookies)
                valid = bool(service.validate_2fa_code(code))
                if not valid:
                    raise WorkerError("authentication-required")
                if not getattr(service, "is_trusted_session", False):
                    service.trust_session()
            except Exception as exc:
                raise classify_apple_error(exc) from None
            updated_cookies = _serialize_cookie_dir(tmp_dir)

        bundle: dict[str, Any] = {
            "apple_id": email,
            "icloud_cookies": updated_cookies,
            "accessories": self._accessories_from_bundle(prior),
        }

        findmy_state = prior.get("findmy_state")
        findmy_ready = False
        phone_id = auth.get("phone_id")
        if phone_id is None:
            phone_id = prior.get("findmy_phone_id")

        if isinstance(findmy_state, dict):
            fm_login_state = _findmy_login_state_value(findmy_state)
            if fm_login_state == _require_2fa_value():
                try:
                    new_state = self._submit_findmy_2fa(
                        findmy_state,
                        code,
                        method=method,
                        phone_id=phone_id,
                    )
                    bundle["findmy_state"] = _strip_findmy_password(new_state)
                    bundle["findmy_status"] = "authenticated"
                    findmy_ready = True
                except WorkerError as exc:
                    if exc.code == "timeout":
                        raise
                    bundle["findmy_status"] = "error"
                    findmy_ready = False
                except Exception:
                    bundle["findmy_status"] = "error"
                    findmy_ready = False
            elif fm_login_state == _logged_in_value():
                bundle["findmy_state"] = _strip_findmy_password(findmy_state)
                bundle["findmy_status"] = "authenticated"
                findmy_ready = True
            else:
                bundle["findmy_status"] = prior.get("findmy_status", "error")
        elif "findmy_status" in prior:
            bundle["findmy_status"] = prior["findmy_status"]

        self._emit_bundle(bundle, keep_findmy_2fa_password=False)
        return {
            "status": "authenticated",
            "email": email,
            "findmy_ready": findmy_ready,
        }

    def _submit_findmy_2fa(
        self,
        findmy_state: dict[str, Any],
        code: str,
        *,
        method: str,
        phone_id: int | None,
    ) -> dict[str, Any]:
        findmy = self._load_findmy_module()
        login_state_enum = findmy.LoginState

        async def _flow() -> dict[str, Any]:
            libs_path = _prepare_anisette_libs_path()
            account = None
            try:
                account = findmy.AsyncAppleAccount.from_json(
                    findmy_state,
                    anisette_libs_path=libs_path,
                )
                if method == "sms":
                    resolved_phone_id = phone_id
                    if resolved_phone_id is None:
                        methods = await account.get_2fa_methods()
                        for entry in methods:
                            if hasattr(entry, "phone_number_id"):
                                resolved_phone_id = int(entry.phone_number_id)
                                break
                    if resolved_phone_id is None:
                        raise WorkerError("authentication-required")
                    new_state = await account.sms_2fa_submit(resolved_phone_id, code)
                else:
                    new_state = await account.td_2fa_submit(code)
                if new_state != login_state_enum.LOGGED_IN:
                    raise WorkerError("authentication-required")
                return _strip_findmy_password(account.to_json())
            finally:
                if account is not None:
                    try:
                        await account.close()
                    except Exception:
                        pass
                _ensure_private_file_mode(libs_path)

        return self._run_async(_flow())

    def parse_accessory(self) -> dict[str, Any]:
        data = self.request["accessory_data"]
        filename = (data.get("filename") or "").strip()
        encoded = data["base64"]
        try:
            raw = base64.b64decode(encoded.encode("ascii"), validate=True)
        except (ValueError, UnicodeEncodeError, binascii.Error):
            raise WorkerError("protocol-error") from None
        if not raw or len(raw) > MAX_ACCESSORY_BYTES:
            raise WorkerError("protocol-error")

        findmy = self._load_findmy_module()
        accessory_cls = findmy.FindMyAccessory
        suffix = Path(filename).suffix.lower()
        stem = Path(filename).stem.strip() or None

        accessory = None
        if suffix == ".plist":
            try:
                accessory = accessory_cls.from_plist(raw, name=stem)
            except Exception:
                raise WorkerError("protocol-error") from None
        elif suffix == ".json":
            try:
                parsed_json = json.loads(raw.decode("utf-8"))
                if not isinstance(parsed_json, dict):
                    raise ValueError()
                accessory = accessory_cls.from_json(parsed_json)
            except Exception:
                raise WorkerError("protocol-error") from None
        else:
            # Extension omitted or generic: try plist first, then json.
            try:
                accessory = accessory_cls.from_plist(raw, name=stem)
            except Exception:
                try:
                    parsed_json = json.loads(raw.decode("utf-8"))
                    if not isinstance(parsed_json, dict):
                        raise ValueError()
                    accessory = accessory_cls.from_json(parsed_json)
                except Exception:
                    raise WorkerError("protocol-error") from None

        mapping = dict(accessory.to_json())
        display_name = (
            (mapping.get("name") or "").strip()
            or stem
            or (mapping.get("model") or "").strip()
            or "AirTag"
        )
        mapping["name"] = display_name
        stable_id = _stable_airtag_id(mapping)
        model_name = (mapping.get("model") or "AirTag").strip() or "AirTag"
        return {
            "accessory": mapping,
            "id": stable_id,
            "name": display_name,
            "model": model_name,
        }

    def list_devices(self) -> dict[str, Any]:
        bundle = self.request.get("credential_bundle") or {}
        devices: list[dict[str, Any]] = []
        icloud_ok = False
        icloud_error: WorkerError | None = None

        email = str(bundle.get("apple_id") or "").strip().lower()
        cookies = bundle.get("icloud_cookies")
        if email and isinstance(cookies, dict) and cookies:
            try:
                with tempfile.TemporaryDirectory(prefix="tagtrail-icloud-") as tmp_dir:
                    _ensure_private_dir(Path(tmp_dir))
                    service = self._open_existing_icloud(email, tmp_dir, cookies)
                    if not getattr(service, "is_trusted_session", False):
                        raise WorkerError("authentication-required")
                    for device in self._iter_icloud_devices(service):
                        data = getattr(device, "data", None) or {}
                        raw_id = data.get("id")
                        if not raw_id:
                            continue
                        device_id = _normalize_device_id("icloud:", str(raw_id))
                        dtype = str(getattr(device, "device_type", "") or "").lower()
                        kind = "phone" if dtype == "iphone" else "device"
                        name = (
                            str(getattr(device, "name", "") or "").strip()
                            or str(getattr(device, "model_name", "") or "").strip()
                            or str(getattr(device, "model", "") or "").strip()
                            or "Apple Device"
                        )
                        devices.append({
                            "id": device_id,
                            "name": name,
                            "network": "apple",
                            "kind": kind,
                        })
                    updated_cookies = _serialize_cookie_dir(tmp_dir)
                    if updated_cookies != cookies:
                        updated = dict(bundle)
                        updated["icloud_cookies"] = updated_cookies
                        self._emit_bundle(updated, keep_findmy_2fa_password=False)
                icloud_ok = True
            except Exception as exc:
                icloud_error = classify_apple_error(exc)
                if icloud_error.code == "timeout":
                    raise icloud_error from None

        airtag_count = 0
        for mapping in self._accessories_from_bundle(bundle):
            acc_id = _stable_airtag_id(mapping)
            name = (
                str(mapping.get("name") or "").strip()
                or str(mapping.get("model") or "").strip()
                or "AirTag"
            )
            devices.append({
                "id": acc_id,
                "name": name,
                "network": "apple",
                "kind": "tracker",
            })
            airtag_count += 1

        if not icloud_ok and airtag_count == 0:
            raise icloud_error or WorkerError("authentication-required")
        return {"devices": devices}

    def poll(self) -> dict[str, Any]:
        device_id = self.request["device_id"]
        if device_id.startswith("icloud:"):
            return self._poll_icloud_device(device_id)
        if device_id.startswith("airtag:"):
            return self._poll_airtag(device_id)
        raise WorkerError("unsupported-device")

    def _poll_icloud_device(self, device_id: str) -> dict[str, Any]:
        bundle = self.request.get("credential_bundle") or {}
        email = str(bundle.get("apple_id") or "").strip().lower()
        cookies = bundle.get("icloud_cookies")

        with tempfile.TemporaryDirectory(prefix="tagtrail-icloud-") as tmp_dir:
            _ensure_private_dir(Path(tmp_dir))
            try:
                service = self._open_existing_icloud(email, tmp_dir, cookies)
                if not getattr(service, "is_trusted_session", False):
                    raise WorkerError("authentication-required")
                service.devices.refresh(locate=True)
                target = None
                for device in self._iter_icloud_devices(service):
                    data = getattr(device, "data", None) or {}
                    raw_id = data.get("id")
                    if raw_id and _normalize_device_id("icloud:", str(raw_id)) == device_id:
                        target = device
                        break
                if target is None:
                    raise WorkerError("unsupported-device")
                location = target.location
            except Exception as exc:
                raise classify_apple_error(exc) from None
            updated_cookies = _serialize_cookie_dir(tmp_dir)

        if updated_cookies != cookies:
            updated = dict(bundle)
            updated["icloud_cookies"] = updated_cookies
            self._emit_bundle(updated, keep_findmy_2fa_password=False)

        if location is None:
            return {"sightings": [], "rejected_count": 0}
        if not isinstance(location, dict):
            return {"sightings": [], "rejected_count": 1}

        try:
            lat, lon, accuracy = _validate_coords(
                location.get("latitude"),
                location.get("longitude"),
                location.get("horizontalAccuracy"),
            )
            ts_ms = _parse_epoch_ms(location.get("timeStamp"))
        except ValueError:
            return {"sightings": [], "rejected_count": 1}

        sighting: dict[str, Any] = {
            "device_id": device_id,
            "source": "apple-find-my",
            "kind": "geographic",
            "latitude": lat,
            "longitude": lon,
            "altitude": None,
            "accuracy": accuracy,
            "timestamp_provenance": "provider" if ts_ms is not None else "unknown",
        }
        if ts_ms is not None:
            sighting["provider_timestamp_ms"] = ts_ms
        return {"sightings": [sighting], "rejected_count": 0}

    def _poll_airtag(self, device_id: str) -> dict[str, Any]:
        bundle = self.request.get("credential_bundle") or {}
        accessories = self._accessories_from_bundle(bundle)
        match_index = None
        matched_dict = None
        for idx, item in enumerate(accessories):
            if _stable_airtag_id(item) == device_id:
                match_index = idx
                matched_dict = item
                break
        if match_index is None or matched_dict is None:
            raise WorkerError("unsupported-device")

        findmy_state = bundle.get("findmy_state")
        if (
            not isinstance(findmy_state, dict)
            or _findmy_login_state_value(findmy_state) != _logged_in_value()
        ):
            raise WorkerError("authentication-required")

        findmy = self._load_findmy_module()
        try:
            accessory = findmy.FindMyAccessory.from_json(matched_dict)
        except Exception:
            raise WorkerError("protocol-error") from None
        original_name = matched_dict.get("name")

        async def _flow() -> tuple[list[Any], dict[str, Any]]:
            libs_path = _prepare_anisette_libs_path()
            account = None
            try:
                account = findmy.AsyncAppleAccount.from_json(
                    findmy_state,
                    anisette_libs_path=libs_path,
                )
                history = await account.fetch_location_history(accessory)
                if isinstance(history, dict):
                    reports = list(history.get(accessory, []))
                elif history is None:
                    reports = []
                else:
                    reports = list(history)
                if not reports:
                    single = await account.fetch_location(accessory)
                    if isinstance(single, dict):
                        single = single.get(accessory)
                    if single is not None:
                        reports = [single]
                updated_mapping = dict(accessory.to_json())
                if not updated_mapping.get("name") and original_name:
                    updated_mapping["name"] = original_name
                return reports, updated_mapping
            finally:
                if account is not None:
                    try:
                        await account.close()
                    except Exception:
                        pass
                _ensure_private_file_mode(libs_path)

        try:
            reports, updated_mapping = self._run_async(_flow())
        except Exception as exc:
            raise classify_apple_error(exc) from None

        sightings: list[dict[str, Any]] = []
        rejected = 0
        for report in reports:
            try:
                if getattr(report, "is_decrypted", True) is False:
                    raise ValueError("undecrypted report")
                lat, lon, accuracy = _validate_coords(
                    report.latitude,
                    report.longitude,
                    report.horizontal_accuracy,
                )
                ts_ms = _parse_datetime_ms(report.timestamp)
            except (ValueError, TypeError, RuntimeError, AttributeError):
                rejected += 1
                continue
            sighting: dict[str, Any] = {
                "device_id": device_id,
                "source": "apple-find-my",
                "kind": "geographic",
                "latitude": lat,
                "longitude": lon,
                "altitude": None,
                "accuracy": accuracy,
                "timestamp_provenance": "provider" if ts_ms is not None else "unknown",
            }
            if ts_ms is not None:
                sighting["provider_timestamp_ms"] = ts_ms
            sightings.append(sighting)

        if updated_mapping != matched_dict:
            updated_bundle = dict(bundle)
            new_accessories = list(accessories)
            new_accessories[match_index] = updated_mapping
            updated_bundle["accessories"] = new_accessories
            self._emit_bundle(updated_bundle, keep_findmy_2fa_password=False)

        return {"sightings": sightings, "rejected_count": rejected}

    def start_sound(self) -> dict[str, Any]:
        device_id = self.request["device_id"]
        if device_id.startswith("airtag:") or not device_id.startswith("icloud:"):
            raise WorkerError("unsupported-device")

        bundle = self.request.get("credential_bundle") or {}
        email = str(bundle.get("apple_id") or "").strip().lower()
        cookies = bundle.get("icloud_cookies")

        with tempfile.TemporaryDirectory(prefix="tagtrail-icloud-") as tmp_dir:
            _ensure_private_dir(Path(tmp_dir))
            try:
                service = self._open_existing_icloud(email, tmp_dir, cookies)
                if not getattr(service, "is_trusted_session", False):
                    raise WorkerError("authentication-required")
                target = None
                for device in self._iter_icloud_devices(service):
                    data = getattr(device, "data", None) or {}
                    raw_id = data.get("id")
                    if raw_id and _normalize_device_id("icloud:", str(raw_id)) == device_id:
                        target = device
                        break
                if target is None:
                    raise WorkerError("unsupported-device")
                if getattr(target, "sound_available", True) is False:
                    raise WorkerError("unsupported-device")
                target.play_sound(subject=_PLAY_SOUND_SUBJECT)
            except Exception as exc:
                raise classify_apple_error(exc) from None
            updated_cookies = _serialize_cookie_dir(tmp_dir)

        if updated_cookies != cookies:
            updated = dict(bundle)
            updated["icloud_cookies"] = updated_cookies
            self._emit_bundle(updated, keep_findmy_2fa_password=False)

        return {"accepted": True}
