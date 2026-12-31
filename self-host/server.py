"""Single-user self-hosted TagTrail server (stdlib HTTP + SQLite WAL + AES-256-GCM)."""
from __future__ import annotations

import base64
import csv
import hashlib
import hmac
import http.cookies
import io
import json
import logging
import math
import mimetypes
import os
import secrets
import sqlite3
import sys
import threading
import time
import urllib.parse
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any

from cryptography.hazmat.primitives.ciphers.aead import AESGCM

REPO_ROOT = Path(__file__).resolve().parent.parent
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

STATIC_DIR = Path(__file__).resolve().parent / "static"
MAX_BODY_BYTES = 4 * 1024 * 1024
SESSION_COOKIE_NAME = "tagtrail_session"
_logger = logging.getLogger("tagtrail.selfhost")


def _atomic_write_private(path: Path, data: bytes) -> None:
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    try:
        os.chmod(path.parent, 0o700)
    except OSError:
        pass
    tmp = path.with_name(f".{path.name}.tmp.{secrets.token_hex(6)}")
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    try:
        with os.fdopen(fd, "wb") as handle:
            handle.write(data)
            handle.flush()
            os.fsync(handle.fileno())
        os.chmod(tmp, 0o600)
        os.replace(tmp, path)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


def sanitize_csv_cell(value: Any) -> str:
    text = "" if value is None else str(value)
    if text and text[0] in ("=", "+", "-", "@", "\t", "\r"):
        return "'" + text
    return text


def haversine_meters(lat1: float, lon1: float, lat2: float, lon2: float) -> float:
    r = 6_371_000.0
    p1, p2 = math.radians(lat1), math.radians(lat2)
    dp = math.radians(lat2 - lat1)
    dl = math.radians(lon2 - lon1)
    a = math.sin(dp / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(dl / 2) ** 2
    return 2 * r * math.asin(min(1.0, math.sqrt(a)))


class EncryptedStore:
    """0600 AES-256-GCM credential & token store inside a 0700 data directory."""

    def __init__(self, data_dir: Path):
        self.data_dir = data_dir
        self.data_dir.mkdir(parents=True, exist_ok=True, mode=0o700)
        try:
            os.chmod(self.data_dir, 0o700)
        except OSError:
            pass
        self._key_path = data_dir / ".credential-key"
        self._lock = threading.Lock()

    def _load_or_create_key(self) -> bytes:
        if self._key_path.is_file():
            raw = self._key_path.read_bytes()
            if len(raw) != 32:
                raise RuntimeError("Invalid local encryption key length.")
            return raw
        key = os.urandom(32)
        _atomic_write_private(self._key_path, key)
        return key

    def _path(self, name: str) -> Path:
        safe = "".join(c for c in name if c.isalnum() or c in ("-", "_"))
        if not safe:
            raise ValueError("Invalid credential store slot name.")
        return self.data_dir / f"{safe}.enc"

    def save_json(self, name: str, payload: dict[str, Any] | list[Any]) -> None:
        raw = json.dumps(payload, separators=(",", ":")).encode("utf-8")
        if len(raw) > MAX_BODY_BYTES:
            raise ValueError("Credential payload exceeds 4 MB limit.")
        with self._lock:
            key = self._load_or_create_key()
            nonce = os.urandom(12)
            ct = AESGCM(key).encrypt(nonce, raw, None)
            _atomic_write_private(self._path(name), nonce + ct)

    def load_json(self, name: str) -> dict[str, Any] | list[Any] | None:
        target = self._path(name)
        with self._lock:
            if not target.is_file():
                return None
            blob = target.read_bytes()
            if len(blob) < 28:
                raise RuntimeError("Corrupt encrypted credential file.")
            key = self._load_or_create_key()
            plaintext = AESGCM(key).decrypt(blob[:12], blob[12:], None)
            return json.loads(plaintext.decode("utf-8"))

    def delete(self, name: str) -> None:
        target = self._path(name)
        with self._lock:
            if target.is_file():
                target.unlink()

    def exists(self, name: str) -> bool:
        return self._path(name).is_file()


class TrailDatabase:
    """SQLite WAL database preserving immutable sightings per device."""

    def __init__(self, db_path: Path):
        self.db_path = db_path
        db_path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
        self._lock = threading.Lock()
        self._conn = sqlite3.connect(str(db_path), check_same_thread=False)
        self._conn.row_factory = sqlite3.Row
        with self._lock:
            self._conn.execute("PRAGMA journal_mode=WAL")
            self._conn.execute("PRAGMA foreign_keys=ON")
            self._conn.executescript(
                """
                CREATE TABLE IF NOT EXISTS devices (
                    id TEXT PRIMARY KEY,
                    profile_id TEXT NOT NULL,
                    name TEXT NOT NULL,
                    network TEXT NOT NULL,
                    kind TEXT NOT NULL DEFAULT 'tracker',
                    tracking_enabled INTEGER NOT NULL DEFAULT 1,
                    last_polled_ms INTEGER,
                    last_success_ms INTEGER,
                    last_error TEXT
                );
                CREATE TABLE IF NOT EXISTS sightings (
                    id TEXT PRIMARY KEY,
                    device_id TEXT NOT NULL REFERENCES devices(id) ON DELETE CASCADE,
                    kind TEXT NOT NULL,
                    latitude REAL,
                    longitude REAL,
                    altitude REAL,
                    accuracy REAL,
                    semantic_label TEXT,
                    provider_timestamp_ms INTEGER,
                    timestamp_provenance TEXT NOT NULL,
                    ingested_at_ms INTEGER NOT NULL,
                    source TEXT NOT NULL
                );
                CREATE INDEX IF NOT EXISTS idx_sightings_device_time
                    ON sightings(device_id, COALESCE(provider_timestamp_ms, ingested_at_ms));
                CREATE TABLE IF NOT EXISTS settings (
                    key TEXT PRIMARY KEY,
                    value TEXT NOT NULL
                );
                CREATE TABLE IF NOT EXISTS geocode_cache (
                    cache_key TEXT PRIMARY KEY,
                    label TEXT NOT NULL,
                    fetched_at_ms INTEGER NOT NULL
                );
                CREATE TABLE IF NOT EXISTS sessions (
                    token_hash TEXT PRIMARY KEY,
                    expires_at REAL NOT NULL
                );
                """
            )
            cols = {row["name"] for row in self._conn.execute("PRAGMA table_info(devices)").fetchall()}
            if "last_success_ms" not in cols:
                self._conn.execute("ALTER TABLE devices ADD COLUMN last_success_ms INTEGER")
            if "last_error" not in cols:
                self._conn.execute("ALTER TABLE devices ADD COLUMN last_error TEXT")
            self._conn.commit()
        try:
            os.chmod(db_path, 0o600)
        except OSError:
            pass

    def close(self) -> None:
        with self._lock:
            self._conn.close()

    def upsert_devices(self, profile_id: str, items: list[dict[str, Any]]) -> None:
        with self._lock:
            for item in items:
                device_id = str(item["id"])
                name = str(item.get("name") or device_id)
                network = str(item.get("network") or "google")
                kind = str(item.get("kind") or ("phone" if device_id.startswith("phone:") else "tracker"))
                self._conn.execute(
                    """
                    INSERT INTO devices(id, profile_id, name, network, kind)
                    VALUES (?, ?, ?, ?, ?)
                    ON CONFLICT(id) DO UPDATE SET
                        name = excluded.name,
                        network = excluded.network,
                        kind = excluded.kind
                    """,
                    (device_id, profile_id, name, network, kind),
                )
            self._conn.commit()

    def delete_profile_devices(self, profile_id: str) -> None:
        with self._lock:
            self._conn.execute("DELETE FROM devices WHERE profile_id = ?", (profile_id,))
            self._conn.commit()

    def list_devices(self) -> list[dict[str, Any]]:
        with self._lock:
            rows = self._conn.execute(
                """
                SELECT d.id, d.profile_id, d.name, d.network, d.kind, d.tracking_enabled,
                       d.last_polled_ms, d.last_success_ms, d.last_error,
                       s.latitude, s.longitude, s.accuracy, s.semantic_label,
                       COALESCE(s.provider_timestamp_ms, s.ingested_at_ms) AS latest_time_ms,
                       s.provider_timestamp_ms AS latest_provider_timestamp_ms,
                       s.kind AS latest_kind
                FROM devices d
                LEFT JOIN sightings s ON s.id = (
                    SELECT s2.id FROM sightings s2
                    WHERE s2.device_id = d.id
                    ORDER BY COALESCE(s2.provider_timestamp_ms, s2.ingested_at_ms) DESC, s2.id DESC
                    LIMIT 1
                )
                ORDER BY d.network ASC, d.name COLLATE NOCASE ASC
                """
            ).fetchall()
        return [dict(row) for row in rows]

    def get_device(self, device_id: str) -> dict[str, Any] | None:
        with self._lock:
            row = self._conn.execute("SELECT * FROM devices WHERE id = ?", (device_id,)).fetchone()
        return dict(row) if row else None

    def mark_polled(self, device_id: str, now_ms: int, *, success: bool = True, error: str | None = None) -> None:
        with self._lock:
            if success:
                self._conn.execute(
                    "UPDATE devices SET last_polled_ms = ?, last_success_ms = ?, last_error = NULL WHERE id = ?",
                    (now_ms, now_ms, device_id),
                )
            else:
                self._conn.execute(
                    "UPDATE devices SET last_polled_ms = ?, last_error = ? WHERE id = ?",
                    (now_ms, (error or "poll-failed")[:120], device_id),
                )
            self._conn.commit()

    def set_device_tracking(self, device_id: str, enabled: bool) -> bool:
        with self._lock:
            cur = self._conn.execute(
                "UPDATE devices SET tracking_enabled = ? WHERE id = ?",
                (1 if enabled else 0, device_id),
            )
            self._conn.commit()
            return cur.rowcount > 0

    def get_settings_raw(self) -> dict[str, Any]:
        with self._lock:
            rows = self._conn.execute("SELECT key, value FROM settings").fetchall()
        out: dict[str, Any] = {}
        for row in rows:
            try:
                out[row["key"]] = json.loads(row["value"])
            except Exception:
                pass
        return out

    def save_settings_raw(self, values: dict[str, Any]) -> None:
        with self._lock:
            for k, v in values.items():
                self._conn.execute(
                    "INSERT INTO settings(key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
                    (k, json.dumps(v)),
                )
            self._conn.commit()

    def get_geocode_cache(self, cache_key: str) -> str | None:
        with self._lock:
            row = self._conn.execute(
                "SELECT label FROM geocode_cache WHERE cache_key = ?",
                (cache_key,),
            ).fetchone()
        return str(row["label"]) if row else None

    def set_geocode_cache(self, cache_key: str, label: str, now_ms: int) -> None:
        with self._lock:
            self._conn.execute(
                """
                INSERT INTO geocode_cache(cache_key, label, fetched_at_ms)
                VALUES (?, ?, ?)
                ON CONFLICT(cache_key) DO UPDATE SET label = excluded.label, fetched_at_ms = excluded.fetched_at_ms
                """,
                (cache_key, label, now_ms),
            )
            self._conn.commit()

    def put_session(self, token_hash: str, expires_at: float, now_ts: float) -> None:
        with self._lock:
            self._conn.execute("DELETE FROM sessions WHERE expires_at < ?", (now_ts,))
            self._conn.execute(
                "INSERT OR REPLACE INTO sessions(token_hash, expires_at) VALUES (?, ?)",
                (token_hash, expires_at),
            )
            self._conn.commit()

    def get_session_expiry(self, token_hash: str) -> float | None:
        with self._lock:
            row = self._conn.execute(
                "SELECT expires_at FROM sessions WHERE token_hash = ?",
                (token_hash,),
            ).fetchone()
        return float(row["expires_at"]) if row else None

    def delete_session(self, token_hash: str) -> None:
        with self._lock:
            self._conn.execute("DELETE FROM sessions WHERE token_hash = ?", (token_hash,))
            self._conn.commit()

    def prune_sightings_older_than(self, cutoff_ms: int) -> int:
        with self._lock:
            cur = self._conn.execute(
                "DELETE FROM sightings WHERE COALESCE(provider_timestamp_ms, ingested_at_ms) < ?",
                (cutoff_ms,),
            )
            self._conn.commit()
            return cur.rowcount

    def _sighting_id(self, device_id: str, sighting: dict[str, Any]) -> str:
        parts = [
            device_id,
            str(sighting.get("kind", "")),
            f"{sighting.get('latitude'):.6f}" if isinstance(sighting.get("latitude"), (int, float)) else "",
            f"{sighting.get('longitude'):.6f}" if isinstance(sighting.get("longitude"), (int, float)) else "",
            str(sighting.get("semantic_label") or ""),
            str(sighting.get("provider_timestamp_ms") or ""),
            str(sighting.get("source") or ""),
        ]
        return hashlib.sha256("|".join(parts).encode("utf-8")).hexdigest()[:32]

    def insert_sightings(self, device_id: str, sightings: list[dict[str, Any]], now_ms: int) -> tuple[int, dict[str, Any] | None]:
        """Insert deduplicated sightings and return (inserted_count, previous_geo_sighting)."""
        inserted = 0
        with self._lock:
            prev_row = self._conn.execute(
                """
                SELECT latitude, longitude, accuracy, COALESCE(provider_timestamp_ms, ingested_at_ms) AS t
                FROM sightings
                WHERE device_id = ? AND kind = 'geographic' AND latitude IS NOT NULL AND longitude IS NOT NULL
                ORDER BY COALESCE(provider_timestamp_ms, ingested_at_ms) DESC, id DESC
                LIMIT 1
                """,
                (device_id,),
            ).fetchone()
            previous_geo = dict(prev_row) if prev_row else None
            for item in sightings:
                kind = item.get("kind")
                if kind == "geographic":
                    lat, lon = item.get("latitude"), item.get("longitude")
                    if not (isinstance(lat, (int, float)) and isinstance(lon, (int, float))):
                        continue
                    if not (math.isfinite(lat) and math.isfinite(lon) and -90 <= lat <= 90 and -180 <= lon <= 180):
                        continue
                elif kind == "semantic":
                    if not item.get("semantic_label"):
                        continue
                else:
                    continue
                sid = self._sighting_id(device_id, item)
                cur = self._conn.execute(
                    """
                    INSERT OR IGNORE INTO sightings(
                        id, device_id, kind, latitude, longitude, altitude, accuracy,
                        semantic_label, provider_timestamp_ms, timestamp_provenance,
                        ingested_at_ms, source
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    (
                        sid,
                        device_id,
                        kind,
                        item.get("latitude"),
                        item.get("longitude"),
                        item.get("altitude"),
                        item.get("accuracy"),
                        item.get("semantic_label"),
                        item.get("provider_timestamp_ms"),
                        str(item.get("timestamp_provenance") or "unknown"),
                        now_ms,
                        str(item.get("source") or "unknown"),
                    ),
                )
                if cur.rowcount == 1:
                    inserted += 1
            self._conn.commit()
        return inserted, previous_geo

    def query_sightings(self, device_id: str, window: str = "24h", limit: int = 500) -> list[dict[str, Any]]:
        now_ms = int(time.time() * 1000)
        window_ms = {"1h": 3_600_000, "24h": 86_400_000, "7d": 7 * 86_400_000}.get(window)
        params: list[Any] = [device_id]
        clause = ""
        if window_ms is not None:
            clause = "AND COALESCE(provider_timestamp_ms, ingested_at_ms) >= ?"
            params.append(now_ms - window_ms)
        params.append(max(1, min(limit, 5000)))
        with self._lock:
            rows = self._conn.execute(
                f"""
                SELECT * FROM sightings
                WHERE device_id = ? {clause}
                ORDER BY COALESCE(provider_timestamp_ms, ingested_at_ms) DESC, id DESC
                LIMIT ?
                """,
                params,
            ).fetchall()
        return [dict(row) for row in rows]

    def export_csv(self, device_id: str | None = None) -> str:
        with self._lock:
            if device_id:
                rows = self._conn.execute(
                    """
                    SELECT s.device_id, d.name, d.network, s.kind, s.latitude, s.longitude,
                           s.altitude, s.accuracy, s.semantic_label, s.provider_timestamp_ms,
                           s.timestamp_provenance, s.ingested_at_ms, s.source
                    FROM sightings s JOIN devices d ON d.id = s.device_id
                    WHERE s.device_id = ?
                    ORDER BY COALESCE(s.provider_timestamp_ms, s.ingested_at_ms) ASC
                    """,
                    (device_id,),
                ).fetchall()
            else:
                rows = self._conn.execute(
                    """
                    SELECT s.device_id, d.name, d.network, s.kind, s.latitude, s.longitude,
                           s.altitude, s.accuracy, s.semantic_label, s.provider_timestamp_ms,
                           s.timestamp_provenance, s.ingested_at_ms, s.source
                    FROM sightings s JOIN devices d ON d.id = s.device_id
                    ORDER BY COALESCE(s.provider_timestamp_ms, s.ingested_at_ms) ASC
                    """
                ).fetchall()
        buf = io.StringIO()
        writer = csv.writer(buf)
        writer.writerow([
            "device_id", "device_name", "network", "kind", "latitude", "longitude",
            "altitude", "accuracy", "semantic_label", "provider_timestamp_ms",
            "timestamp_provenance", "ingested_at_ms", "source",
        ])
        for row in rows:
            writer.writerow([sanitize_csv_cell(row[col]) for col in row.keys()])
        return buf.getvalue()


class TagTrailService:
    """Orchestrates Google + Apple workers, credentials, SQLite storage, and alerts."""

    def __init__(
        self,
        data_dir: Path,
        access_token: str | None = None,
        poll_interval_seconds: int = 0,
        webhook_url: str | None = None,
        movement_threshold_m: float = 150.0,
    ):
        self.data_dir = data_dir
        self.store = EncryptedStore(data_dir)
        self.db = TrailDatabase(data_dir / "tagtrail.sqlite")
        self.access_token = self._resolve_access_token(access_token)
        self.poll_interval_seconds = max(0, poll_interval_seconds)
        self.webhook_url = (webhook_url or "").strip() or None
        self.movement_threshold_m = max(20.0, movement_threshold_m)
        saved = self.db.get_settings_raw()
        if "poll_interval_seconds" in saved:
            self.poll_interval_seconds = max(0, int(saved["poll_interval_seconds"]))
        if "movement_threshold_meters" in saved:
            self.movement_threshold_m = max(20.0, float(saved["movement_threshold_meters"]))
        self.retention_days = max(0, int(saved.get("retention_days") or 0))
        self.reverse_geocoding_enabled = bool(saved.get("reverse_geocoding_enabled", False))
        raw_style = str(saved.get("map_style") or "standard")
        self.map_style = raw_style if raw_style in ("standard", "imagery", "hybrid") else "standard"
        self.grouped_sightings = bool(saved.get("grouped_sightings", True))
        self._session_lock = threading.Lock()
        self._poll_lock = threading.Lock()
        self._geocode_lock = threading.Lock()
        self._last_geocode_ts = 0.0
        self._stop_event = threading.Event()
        self._wake_event = threading.Event()
        self._scheduler_thread: threading.Thread | None = None
        if self.poll_interval_seconds > 0:
            self._ensure_scheduler_running()

    def _resolve_access_token(self, explicit: str | None) -> str:
        if explicit and explicit.strip():
            return explicit.strip()
        token_file = self.data_dir / ".access-token"
        if token_file.is_file():
            existing = token_file.read_text(encoding="utf-8").strip()
            if existing:
                return existing
        generated = secrets.token_urlsafe(24)
        _atomic_write_private(token_file, (generated + "\n").encode("utf-8"))
        _logger.warning("Generated self-host access token stored in %s (0600).", token_file)
        return generated

    def _ensure_scheduler_running(self) -> None:
        if self._scheduler_thread and self._scheduler_thread.is_alive():
            return
        self._scheduler_thread = threading.Thread(target=self._scheduler_loop, daemon=True)
        self._scheduler_thread.start()

    def get_settings(self) -> dict[str, Any]:
        return {
            "poll_interval_seconds": self.poll_interval_seconds,
            "movement_threshold_meters": self.movement_threshold_m,
            "retention_days": self.retention_days,
            "reverse_geocoding_enabled": self.reverse_geocoding_enabled,
            "map_style": self.map_style,
            "grouped_sightings": self.grouped_sightings,
            "webhook_configured": bool(self.webhook_url),
        }

    def update_settings(self, patch: dict[str, Any]) -> dict[str, Any]:
        updates: dict[str, Any] = {}
        if "poll_interval_seconds" in patch:
            val = int(patch["poll_interval_seconds"])
            if val != 0 and not (60 <= val <= 86400):
                raise ValueError("Poll interval must be 0 (off) or between 60 and 86400 seconds.")
            self.poll_interval_seconds = val
            updates["poll_interval_seconds"] = val
        if "movement_threshold_meters" in patch:
            val_f = float(patch["movement_threshold_meters"])
            if not (math.isfinite(val_f) and 20.0 <= val_f <= 10000.0):
                raise ValueError("Movement threshold must be between 20 and 10000 meters.")
            self.movement_threshold_m = val_f
            updates["movement_threshold_meters"] = val_f
        if "retention_days" in patch:
            val_r = int(patch["retention_days"])
            if not (0 <= val_r <= 3650):
                raise ValueError("Retention days must be 0 (keep forever) or between 1 and 3650.")
            self.retention_days = val_r
            updates["retention_days"] = val_r
        if "reverse_geocoding_enabled" in patch:
            self.reverse_geocoding_enabled = bool(patch["reverse_geocoding_enabled"])
            updates["reverse_geocoding_enabled"] = self.reverse_geocoding_enabled
        if "map_style" in patch:
            style = str(patch["map_style"])
            if style not in ("standard", "imagery", "hybrid"):
                raise ValueError("Map style must be standard, imagery, or hybrid.")
            self.map_style = style
            updates["map_style"] = style
        if "grouped_sightings" in patch:
            self.grouped_sightings = bool(patch["grouped_sightings"])
            updates["grouped_sightings"] = self.grouped_sightings
        if updates:
            self.db.save_settings_raw(updates)
        if self.retention_days > 0:
            cutoff_ms = int(time.time() * 1000) - self.retention_days * 86_400_000
            self.db.prune_sightings_older_than(cutoff_ms)
        if self.poll_interval_seconds > 0:
            self._ensure_scheduler_running()
        self._wake_event.set()
        return self.get_settings()

    def set_device_tracking(self, device_id: str, enabled: bool) -> dict[str, Any]:
        if not device_id:
            raise ValueError("Missing device_id.")
        if not self.db.set_device_tracking(device_id, enabled):
            raise KeyError("Device not found.")
        return {"ok": True, "device_id": device_id, "tracking_enabled": 1 if enabled else 0}

    def reverse_geocode(self, lat: float, lon: float) -> dict[str, Any]:
        if not self.reverse_geocoding_enabled:
            return {"disabled": True, "label": None}
        if not (math.isfinite(lat) and math.isfinite(lon) and -90.0 <= lat <= 90.0 and -180.0 <= lon <= 180.0):
            raise ValueError("Invalid coordinates.")
        cache_key = f"{lat:.4f},{lon:.4f}"
        cached = self.db.get_geocode_cache(cache_key)
        if cached is not None:
            return {"label": cached, "cached": True}
        with self._geocode_lock:
            cached = self.db.get_geocode_cache(cache_key)
            if cached is not None:
                return {"label": cached, "cached": True}
            wait = 1.1 - (time.monotonic() - self._last_geocode_ts)
            if wait > 0:
                time.sleep(wait)
            self._last_geocode_ts = time.monotonic()
            qs = urllib.parse.urlencode({
                "format": "jsonv2",
                "lat": f"{lat:.4f}",
                "lon": f"{lon:.4f}",
                "zoom": "17",
                "addressdetails": "1",
            })
            req = urllib.request.Request(
                f"https://nominatim.openstreetmap.org/reverse?{qs}",
                headers={"User-Agent": "TagTrail-SelfHost/0.3.1 (personal tracker)"},
            )
            with urllib.request.urlopen(req, timeout=8) as resp:
                data = json.loads(resp.read().decode("utf-8"))
        addr = data.get("address") if isinstance(data, dict) else None
        label = ""
        if isinstance(addr, dict):
            parts = [
                addr.get("road") or addr.get("pedestrian") or addr.get("amenity") or addr.get("neighbourhood"),
                addr.get("suburb") or addr.get("city_district") or addr.get("city") or addr.get("town") or addr.get("village"),
            ]
            label = ", ".join(p for p in parts if isinstance(p, str) and p.strip())
        if not label and isinstance(data, dict):
            raw = str(data.get("display_name") or "").strip()
            label = ", ".join(part.strip() for part in raw.split(",")[:3] if part.strip())
        if not label:
            label = cache_key
        self.db.set_geocode_cache(cache_key, label, int(time.time() * 1000))
        return {"label": label, "cached": False}

    def close(self) -> None:
        self._stop_event.set()
        self._wake_event.set()
        if self._scheduler_thread:
            self._scheduler_thread.join(timeout=2)
        self.db.close()

    def verify_token(self, candidate: str | None) -> bool:
        if not candidate:
            return False
        return hmac.compare_digest(candidate.encode("utf-8"), self.access_token.encode("utf-8"))

    def _session_hash(self, sid: str) -> str:
        return hashlib.sha256(sid.encode("utf-8")).hexdigest()

    def create_session(self) -> str:
        sid = secrets.token_urlsafe(32)
        now = time.time()
        with self._session_lock:
            self.db.put_session(self._session_hash(sid), now + 30 * 86400, now)
        return sid

    def verify_session(self, sid: str | None) -> bool:
        if not sid:
            return False
        now = time.time()
        token_hash = self._session_hash(sid)
        with self._session_lock:
            exp = self.db.get_session_expiry(token_hash)
            if exp is None:
                return False
            if exp < now:
                self.db.delete_session(token_hash)
                return False
            return True

    def clear_session(self, sid: str | None) -> None:
        if not sid:
            return
        with self._session_lock:
            self.db.delete_session(self._session_hash(sid))

    def status_summary(self) -> dict[str, Any]:
        apple_session = self.store.load_json("apple_session") or {}
        accessories = self.store.load_json("apple_accessories") or []
        google_bundle = self.store.load_json("google")
        return {
            "google_connected": isinstance(google_bundle, dict) and bool(google_bundle.get("aas_token")),
            "google_email": google_bundle.get("username", "") if isinstance(google_bundle, dict) else "",
            "apple_connected": isinstance(apple_session, dict) and bool(apple_session.get("icloud_cookies")),
            "apple_email": apple_session.get("apple_id", "") if isinstance(apple_session, dict) else "",
            "apple_accessories": [
                {"id": a.get("id", ""), "name": a.get("name", "AirTag"), "model": a.get("model", "AirTag")}
                for a in accessories
                if isinstance(a, dict)
            ],
            "poll_interval_seconds": self.poll_interval_seconds,
            "webhook_configured": bool(self.webhook_url),
            "settings": self.get_settings(),
        }

    def _run_google_adapter(self, request: dict[str, Any], on_progress: Any = None) -> dict[str, Any]:
        from worker.adapter import GoogleAdapter
        updated: dict[str, Any] = {}

        def emit(event: str, payload: Any = None, **fields: Any) -> None:
            if event == "credential_update" and "credential_bundle" in fields:
                updated["bundle"] = fields["credential_bundle"]
            elif event == "progress" and callable(on_progress):
                stage = payload.get("stage") if isinstance(payload, dict) else None
                if isinstance(stage, str) and stage:
                    on_progress(stage)

        adapter = GoogleAdapter(request, emit, time.monotonic() + 45)
        try:
            result = adapter.execute()
        finally:
            adapter.close()
        if "bundle" in updated:
            self.store.save_json("google", updated["bundle"])
        return result

    def _apple_bundle(self) -> dict[str, Any]:
        session = self.store.load_json("apple_session") or {}
        accessories = self.store.load_json("apple_accessories") or []
        bundle = dict(session) if isinstance(session, dict) else {}
        bundle["accessories"] = list(accessories) if isinstance(accessories, list) else []
        return bundle

    def _save_apple_update(self, updated: dict[str, Any]) -> None:
        if "accessories" in updated and isinstance(updated["accessories"], list):
            self.store.save_json("apple_accessories", updated["accessories"])
        session_only = {k: v for k, v in updated.items() if k != "accessories"}
        if session_only:
            self.store.save_json("apple_session", session_only)

    def _run_apple_adapter(self, request: dict[str, Any], on_progress: Any = None) -> dict[str, Any]:
        from worker.apple_adapter import AppleAdapter
        updated: dict[str, Any] = {}

        def emit(event: str, payload: Any = None, **fields: Any) -> None:
            if event == "credential_update" and "credential_bundle" in fields:
                updated["bundle"] = fields["credential_bundle"]
            elif event == "progress" and callable(on_progress):
                stage = payload.get("stage") if isinstance(payload, dict) else None
                if isinstance(stage, str) and stage:
                    on_progress(stage)

        anisette_path = self.data_dir / "apple-anisette.bin"
        adapter = AppleAdapter(request, emit, time.monotonic() + 60, anisette_libs_path=anisette_path)
        try:
            result = adapter.execute()
        finally:
            adapter.close()
        if "bundle" in updated and isinstance(updated["bundle"], dict):
            self._save_apple_update(updated["bundle"])
        return result

    def import_google_secrets(self, bundle: dict[str, Any]) -> dict[str, Any]:
        from worker.adapter import validate_bundle
        validate_bundle(bundle, complete=True)
        self.store.save_json("google", bundle)
        devices = self.refresh_google_devices()
        return {"ok": True, "devices": devices}

    def disconnect_google(self) -> None:
        self.store.delete("google")
        self.db.delete_profile_devices("google-profile")

    def refresh_google_devices(self) -> list[dict[str, Any]]:
        bundle = self.store.load_json("google")
        if not isinstance(bundle, dict):
            return []
        res = self._run_google_adapter({"command": "list_devices", "credential_bundle": bundle})
        items = res.get("devices") or []
        self.db.upsert_devices("google-profile", items)
        return items

    def apple_login(self, email: str, password: str) -> dict[str, Any]:
        return self._run_apple_adapter({
            "command": "apple_login",
            "credential_bundle": self._apple_bundle(),
            "apple_auth": {"email": email, "password": password, "init_airtags": True},
        })

    def apple_submit_2fa(self, code: str, method: str = "trusted_device") -> dict[str, Any]:
        result = self._run_apple_adapter({
            "command": "apple_submit_2fa",
            "credential_bundle": self._apple_bundle(),
            "apple_auth": {"code": code, "method": method},
        })
        try:
            self.refresh_apple_devices()
        except Exception:
            pass
        return result

    def import_apple_accessory(self, filename: str, raw_bytes: bytes) -> dict[str, Any]:
        if len(raw_bytes) > 1024 * 1024:
            raise ValueError("Accessory keyfile exceeds 1 MB limit.")
        encoded = base64.b64encode(raw_bytes).decode("ascii")
        res = self._run_apple_adapter({
            "command": "parse_accessory",
            "accessory_data": {"filename": filename, "base64": encoded},
        })
        existing = self.store.load_json("apple_accessories") or []
        if not isinstance(existing, list):
            existing = []
        acc_id = str(res["id"])
        entry = {
            "id": acc_id,
            "name": str(res.get("name") or "AirTag"),
            "model": str(res.get("model") or "AirTag"),
            "mapping": res["accessory"],
        }
        updated = [item for item in existing if isinstance(item, dict) and item.get("id") != acc_id]
        updated.append(entry)
        self.store.save_json("apple_accessories", updated)
        self.db.upsert_devices("apple-profile", [
            {"id": acc_id, "name": entry["name"], "network": "apple", "kind": "tracker"}
        ])
        return {"id": entry["id"], "name": entry["name"], "model": entry["model"]}

    def remove_apple_accessory(self, acc_id: str) -> None:
        existing = self.store.load_json("apple_accessories") or []
        if isinstance(existing, list):
            updated = [item for item in existing if isinstance(item, dict) and item.get("id") != acc_id]
            self.store.save_json("apple_accessories", updated)
        self.db.delete_profile_devices("apple-profile")
        if self.store.exists("apple_session") or self.store.exists("apple_accessories"):
            try:
                self.refresh_apple_devices()
            except Exception:
                pass

    def disconnect_apple(self) -> None:
        self.store.delete("apple_session")
        self.store.delete("apple_accessories")
        self.db.delete_profile_devices("apple-profile")

    def refresh_apple_devices(self) -> list[dict[str, Any]]:
        bundle = self._apple_bundle()
        if not bundle.get("icloud_cookies") and not bundle.get("accessories"):
            return []
        res = self._run_apple_adapter({"command": "list_devices", "credential_bundle": bundle})
        items = res.get("devices") or []
        self.db.upsert_devices("apple-profile", items)
        return items

    def poll_device(self, device_id: str, on_progress: Any = None) -> dict[str, Any]:
        device = self.db.get_device(device_id)
        if not device:
            raise KeyError("Device not found.")
        with self._poll_lock:
            now_ms = int(time.time() * 1000)
            try:
                if device["profile_id"] == "apple-profile":
                    req = {
                        "command": "poll",
                        "device_id": device_id,
                        "credential_bundle": self._apple_bundle(),
                    }
                    res = (
                        self._run_apple_adapter(req, on_progress=on_progress)
                        if on_progress is not None
                        else self._run_apple_adapter(req)
                    )
                else:
                    bundle = self.store.load_json("google")
                    if not isinstance(bundle, dict):
                        raise RuntimeError("Google account not connected.")
                    req = {
                        "command": "poll",
                        "device_id": device_id,
                        "credential_bundle": bundle,
                    }
                    res = (
                        self._run_google_adapter(req, on_progress=on_progress)
                        if on_progress is not None
                        else self._run_google_adapter(req)
                    )
            except Exception as exc:
                code = getattr(exc, "code", type(exc).__name__)
                self.db.mark_polled(device_id, now_ms, success=False, error=str(code))
                raise
            sightings = res.get("sightings") or []
            inserted, prev_geo = self.db.insert_sightings(device_id, sightings, now_ms)
            self.db.mark_polled(device_id, now_ms, success=True)
            if self.retention_days > 0:
                cutoff_ms = now_ms - self.retention_days * 86_400_000
                self.db.prune_sightings_older_than(cutoff_ms)
            if inserted > 0 and prev_geo and self.webhook_url:
                self._maybe_notify_movement(device, prev_geo, sightings)
            return {"inserted": inserted, "rejected_count": int(res.get("rejected_count") or 0)}

    def start_sound(self, device_id: str) -> dict[str, Any]:
        device = self.db.get_device(device_id)
        if not device:
            raise KeyError("Device not found.")
        if device["profile_id"] == "apple-profile":
            return self._run_apple_adapter({
                "command": "start_sound",
                "device_id": device_id,
                "credential_bundle": self._apple_bundle(),
            })
        bundle = self.store.load_json("google")
        if not isinstance(bundle, dict):
            raise RuntimeError("Google account not connected.")
        return self._run_google_adapter({
            "command": "start_sound",
            "device_id": device_id,
            "credential_bundle": bundle,
        })

    def stop_sound(self, device_id: str) -> dict[str, Any]:
        device = self.db.get_device(device_id)
        if not device:
            raise KeyError("Device not found.")
        if device["profile_id"] == "apple-profile":
            raise RuntimeError("Stop sound is not supported for Apple Find My devices.")
        bundle = self.store.load_json("google")
        if not isinstance(bundle, dict):
            raise RuntimeError("Google account not connected.")
        return self._run_google_adapter({
            "command": "stop_sound",
            "device_id": device_id,
            "credential_bundle": bundle,
        })

    def _maybe_notify_movement(
        self,
        device: dict[str, Any],
        prev_geo: dict[str, Any],
        sightings: list[dict[str, Any]],
    ) -> None:
        if not self.webhook_url:
            return
        geo = [s for s in sightings if s.get("kind") == "geographic" and s.get("latitude") is not None and s.get("longitude") is not None]
        if not geo:
            return
        newest = max(
            geo,
            key=lambda s: int(
                s["provider_timestamp_ms"]
                if s.get("provider_timestamp_ms") is not None
                else (s.get("ingested_at_ms") or 0)
            ),
        )
        distance = haversine_meters(
            float(prev_geo["latitude"]), float(prev_geo["longitude"]),
            float(newest["latitude"]), float(newest["longitude"]),
        )
        accuracy = float(newest.get("accuracy") or 0.0)
        if distance < max(self.movement_threshold_m, accuracy * 1.5):
            return
        body = json.dumps({
            "event": "movement_detected",
            "device_id": device["id"],
            "device_name": device["name"],
            "network": device["network"],
            "distance_meters": round(distance, 1),
        }).encode("utf-8")
        try:
            req = urllib.request.Request(
                self.webhook_url,
                data=body,
                headers={"Content-Type": "application/json", "User-Agent": "TagTrail-SelfHost/0.3.0"},
                method="POST",
            )
            with urllib.request.urlopen(req, timeout=8):
                pass
        except Exception as exc:
            _logger.warning("Movement webhook failed: %s", type(exc).__name__)

    def _scheduler_loop(self) -> None:
        while not self._stop_event.is_set():
            interval = self.poll_interval_seconds
            if interval <= 0:
                self._wake_event.wait(timeout=30)
                self._wake_event.clear()
                continue
            woke = self._wake_event.wait(timeout=interval)
            self._wake_event.clear()
            if woke or self._stop_event.is_set() or self.poll_interval_seconds <= 0:
                continue
            for dev in self.db.list_devices():
                if self._stop_event.is_set() or self.poll_interval_seconds <= 0:
                    break
                if not dev.get("tracking_enabled"):
                    continue
                try:
                    self.poll_device(dev["id"])
                except Exception as exc:
                    _logger.warning("Scheduled poll skipped for %s: %s", dev["id"], type(exc).__name__)


def make_handler(service: TagTrailService) -> type[BaseHTTPRequestHandler]:
    class Handler(BaseHTTPRequestHandler):
        def log_message(self, fmt: str, *args: Any) -> None:
            _logger.info("%s %s", self.address_string(), fmt % args)

        def _send_json(self, code: int, payload: dict[str, Any] | list[Any], *, extra_headers: dict[str, str] | None = None) -> None:
            body = json.dumps(payload, separators=(",", ":")).encode("utf-8")
            self.send_response(code)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-store")
            self.send_header("X-Content-Type-Options", "nosniff")
            self.send_header("X-Frame-Options", "DENY")
            if extra_headers:
                for k, v in extra_headers.items():
                    self.send_header(k, v)
            self.end_headers()
            self.wfile.write(body)

        def _read_json(self) -> dict[str, Any]:
            length = int(self.headers.get("Content-Length") or "0")
            if length < 0 or length > MAX_BODY_BYTES:
                raise ValueError("Payload too large.")
            if length == 0:
                return {}
            data = json.loads(self.rfile.read(length).decode("utf-8"))
            if not isinstance(data, dict):
                raise ValueError("Expected JSON object.")
            return data

        def _session_cookie(self) -> str | None:
            raw = self.headers.get("Cookie")
            if not raw:
                return None
            jar = http.cookies.SimpleCookie()
            try:
                jar.load(raw)
            except http.cookies.CookieError:
                return None
            morsel = jar.get(SESSION_COOKIE_NAME)
            return morsel.value if morsel else None

        def _is_authenticated(self) -> bool:
            header_token = self.headers.get("X-TagTrail-Token")
            if header_token and service.verify_token(header_token):
                return True
            auth = self.headers.get("Authorization") or ""
            if auth.startswith("Bearer ") and service.verify_token(auth[7:].strip()):
                return True
            return service.verify_session(self._session_cookie())

        def _require_auth(self) -> bool:
            if self._is_authenticated():
                return True
            self._send_json(401, {"error": "authentication-required"})
            return False

        def _serve_static(self, rel_path: str) -> None:
            clean = "index.html" if rel_path in ("", "/") else rel_path.lstrip("/")
            static_root = STATIC_DIR.resolve()
            candidate = (static_root / clean).resolve()
            if not candidate.is_relative_to(static_root) or not candidate.is_file():
                self._send_json(404, {"error": "not-found"})
                return
            mime, _ = mimetypes.guess_type(str(candidate))
            body = candidate.read_bytes()
            self.send_response(200)
            self.send_header("Content-Type", f"{mime or 'application/octet-stream'}; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.send_header("X-Content-Type-Options", "nosniff")
            self.send_header("X-Frame-Options", "DENY")
            self.end_headers()
            self.wfile.write(body)

        def do_GET(self) -> None:
            parsed = urllib.parse.urlparse(self.path)
            path = parsed.path
            qs = urllib.parse.parse_qs(parsed.query)

            if path == "/healthz":
                self._send_json(200, {"ok": True})
                return
            if path.startswith("/api/"):
                if not self._require_auth():
                    return
                if path == "/api/status":
                    self._send_json(200, service.status_summary())
                    return
                if path == "/api/settings":
                    self._send_json(200, service.get_settings())
                    return
                if path == "/api/geocode":
                    raw_lat = (qs.get("lat") or [""])[0]
                    raw_lon = (qs.get("lon") or [""])[0]
                    try:
                        lat, lon = float(raw_lat), float(raw_lon)
                        result = service.reverse_geocode(lat, lon)
                        self._send_json(200, result)
                    except ValueError as exc:
                        self._send_json(400, {"error": str(exc)})
                    except Exception:
                        self._send_json(502, {"error": "geocode-unavailable"})
                    return
                if path == "/api/devices":
                    self._send_json(200, {"devices": service.db.list_devices()})
                    return
                if path == "/api/sightings":
                    device_id = (qs.get("device_id") or [""])[0]
                    window = (qs.get("window") or ["24h"])[0]
                    if not device_id:
                        self._send_json(400, {"error": "missing-device-id"})
                        return
                    self._send_json(200, {"sightings": service.db.query_sightings(device_id, window=window)})
                    return
                if path == "/api/export.csv":
                    device_id = (qs.get("device_id") or [None])[0]
                    csv_bytes = service.db.export_csv(device_id).encode("utf-8")
                    self.send_response(200)
                    self.send_header("Content-Type", "text/csv; charset=utf-8")
                    self.send_header("Content-Disposition", 'attachment; filename="tagtrail-sightings.csv"')
                    self.send_header("Content-Length", str(len(csv_bytes)))
                    self.send_header("X-Content-Type-Options", "nosniff")
                    self.end_headers()
                    self.wfile.write(csv_bytes)
                    return
                self._send_json(404, {"error": "not-found"})
                return
            self._serve_static(path)

        def do_POST(self) -> None:
            parsed = urllib.parse.urlparse(self.path)
            path = parsed.path
            try:
                body = self._read_json()
            except ValueError as exc:
                self._send_json(400, {"error": str(exc)})
                return

            if path == "/api/login":
                token = str(body.get("token") or "")
                if not service.verify_token(token):
                    self._send_json(401, {"error": "invalid-token"})
                    return
                sid = service.create_session()
                cookie = f"{SESSION_COOKIE_NAME}={sid}; Path=/; HttpOnly; SameSite=Strict; Max-Age=2592000"
                self._send_json(200, {"ok": True}, extra_headers={"Set-Cookie": cookie})
                return
            if path == "/api/logout":
                service.clear_session(self._session_cookie())
                cookie = f"{SESSION_COOKIE_NAME}=; Path=/; HttpOnly; SameSite=Strict; Max-Age=0"
                self._send_json(200, {"ok": True}, extra_headers={"Set-Cookie": cookie})
                return

            if not self._require_auth():
                return

            try:
                if path == "/api/google/import":
                    bundle = body.get("bundle")
                    if not isinstance(bundle, dict):
                        self._send_json(400, {"error": "invalid-bundle"})
                        return
                    self._send_json(200, service.import_google_secrets(bundle))
                elif path == "/api/google/disconnect":
                    service.disconnect_google()
                    self._send_json(200, {"ok": True})
                elif path == "/api/google/refresh":
                    self._send_json(200, {"devices": service.refresh_google_devices()})
                elif path == "/api/apple/login":
                    self._send_json(200, service.apple_login(str(body.get("email") or ""), str(body.get("password") or "")))
                elif path == "/api/apple/2fa":
                    self._send_json(200, service.apple_submit_2fa(str(body.get("code") or ""), str(body.get("method") or "trusted_device")))
                elif path == "/api/apple/accessory":
                    filename = str(body.get("filename") or "accessory.plist")
                    raw = base64.b64decode(str(body.get("base64") or ""), validate=True)
                    self._send_json(200, service.import_apple_accessory(filename, raw))
                elif path == "/api/apple/accessory/remove":
                    service.remove_apple_accessory(str(body.get("id") or ""))
                    self._send_json(200, {"ok": True})
                elif path == "/api/apple/refresh":
                    self._send_json(200, {"devices": service.refresh_apple_devices()})
                elif path == "/api/apple/disconnect":
                    service.disconnect_apple()
                    self._send_json(200, {"ok": True})
                elif path == "/api/poll":
                    self._send_json(200, service.poll_device(str(body.get("device_id") or "")))
                elif path == "/api/poll/stream":
                    device_id = str(body.get("device_id") or "")
                    if not service.db.get_device(device_id):
                        self._send_json(404, {"error": "device-not-found"})
                        return
                    self.send_response(200)
                    self.send_header("Content-Type", "application/x-ndjson; charset=utf-8")
                    self.send_header("Cache-Control", "no-store")
                    self.send_header("X-Content-Type-Options", "nosniff")
                    self.send_header("X-Accel-Buffering", "no")
                    self.end_headers()

                    def write_event(obj: dict[str, Any]) -> None:
                        line = (json.dumps(obj, separators=(",", ":")) + "\n").encode("utf-8")
                        self.wfile.write(line)
                        self.wfile.flush()

                    try:
                        result = service.poll_device(
                            device_id,
                            on_progress=lambda stage: write_event({"event": "progress", "stage": stage}),
                        )
                        write_event({"event": "result", **result})
                    except Exception as exc:
                        code = getattr(exc, "code", type(exc).__name__)
                        try:
                            write_event({"event": "error", "error": str(code)})
                        except OSError:
                            pass
                elif path == "/api/settings":
                    self._send_json(200, service.update_settings(body))
                elif path == "/api/device/tracking":
                    self._send_json(
                        200,
                        service.set_device_tracking(
                            str(body.get("device_id") or ""),
                            bool(body.get("tracking_enabled", True)),
                        ),
                    )
                elif path == "/api/sound/start":
                    self._send_json(200, service.start_sound(str(body.get("device_id") or "")))
                elif path == "/api/sound/stop":
                    self._send_json(200, service.stop_sound(str(body.get("device_id") or "")))
                else:
                    self._send_json(404, {"error": "not-found"})
            except KeyError:
                self._send_json(404, {"error": "device-not-found"})
            except ValueError as exc:
                self._send_json(400, {"error": str(exc)})
            except Exception as exc:
                code = getattr(exc, "code", type(exc).__name__)
                self._send_json(502, {"error": str(code)})

    return Handler


def main() -> None:
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s: %(message)s")
    host = os.environ.get("TAGTRAIL_HOST", "127.0.0.1")
    port = int(os.environ.get("TAGTRAIL_PORT", "8787"))
    data_dir = Path(os.environ.get("TAGTRAIL_DATA_DIR", "/data" if Path("/data").exists() else str(Path.cwd() / "tagtrail-data")))
    poll_interval = int(os.environ.get("TAGTRAIL_POLL_INTERVAL_SECONDS", "0"))
    webhook_url = os.environ.get("TAGTRAIL_WEBHOOK_URL")
    threshold = float(os.environ.get("TAGTRAIL_MOVEMENT_THRESHOLD_METERS", "150"))

    service = TagTrailService(
        data_dir=data_dir,
        access_token=os.environ.get("TAGTRAIL_ACCESS_TOKEN"),
        poll_interval_seconds=poll_interval,
        webhook_url=webhook_url,
        movement_threshold_m=threshold,
    )
    server = ThreadingHTTPServer((host, port), make_handler(service))
    _logger.info("TagTrail self-host listening on http://%s:%d (data=%s)", host, port, data_dir)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()
        service.close()


if __name__ == "__main__":
    main()
