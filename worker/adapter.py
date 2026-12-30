"""Structured boundary over the pinned upstream's real protobuf and cryptography."""
import asyncio
import concurrent.futures
import contextlib
from enum import IntEnum
import hashlib
import logging
import math
import os
from pathlib import Path
import queue
import struct
import sys
import threading
import time
import uuid
import zlib

from worker.errors import WorkerError

UPSTREAM_SHA = "660be5395702ff7f1a6174f4ec4c865a57c7b527"
MAX_RESPONSE_BYTES = 4 * 1024 * 1024
_GPSOAUTH_LOCK = threading.Lock()
_logger = logging.getLogger(__name__)


class PhoneAction(IntEnum):
    """Subset of Google Nova Android phone actions permitted by TagTrail."""
    RING = 1
    LOCATE = 4
    STOP_RING = 5


ALLOWED_PHONE_ACTIONS = frozenset({
    int(PhoneAction.RING),
    int(PhoneAction.LOCATE),
    int(PhoneAction.STOP_RING),
})
_PHONE_ACTION_WIRE_PREFIX = {
    int(PhoneAction.RING): b"\x0a\x00",
    int(PhoneAction.LOCATE): b"\x22\x12\x0a\x10",
    int(PhoneAction.STOP_RING): b"\x2a\x00",
}


def _header_get(headers, name):
    if headers is None:
        return None
    value = headers.get(name)
    if value is not None:
        return value
    target = name.lower()
    if isinstance(headers, dict):
        for key, item in headers.items():
            if isinstance(key, str) and key.lower() == target:
                return item
    return None


def _decompress_gzip_bounded(data, max_bytes=MAX_RESPONSE_BYTES):
    decompressor = zlib.decompressobj(16 + zlib.MAX_WBITS)
    try:
        output = decompressor.decompress(data, max_bytes + 1)
        if len(output) > max_bytes or decompressor.unconsumed_tail or not decompressor.eof:
            raise WorkerError("protocol-error")
        output += decompressor.flush()
        if len(output) > max_bytes:
            raise WorkerError("protocol-error")
        return output
    except zlib.error:
        raise WorkerError("protocol-error") from None


def _read_varint(data, pos):
    result = 0
    shift = 0
    length = len(data)
    while pos < length and shift < 70:
        byte = data[pos]
        pos += 1
        result |= (byte & 0x7F) << shift
        if (byte & 0x80) == 0:
            return result, pos
        shift += 7
    return None, length


def _iter_wire_fields(data):
    pos = 0
    length = len(data)
    while pos < length:
        tag, pos = _read_varint(data, pos)
        if tag is None or tag == 0:
            return
        field_num = tag >> 3
        wire_type = tag & 0x07
        if wire_type == 0:
            value, pos = _read_varint(data, pos)
            if value is None:
                return
            yield field_num, wire_type, value
        elif wire_type == 1:
            if pos + 8 > length:
                return
            yield field_num, wire_type, data[pos:pos + 8]
            pos += 8
        elif wire_type == 2:
            size, pos = _read_varint(data, pos)
            if size is None or pos + size > length:
                return
            yield field_num, wire_type, data[pos:pos + size]
            pos += size
        elif wire_type == 5:
            if pos + 4 > length:
                return
            yield field_num, wire_type, data[pos:pos + 4]
            pos += 4
        else:
            return


def _has_wire_field(data, target_field_number):
    return any(field_num == target_field_number for field_num, _, _ in _iter_wire_fields(data))


def _iter_wire_fields_strict(data):
    """Parse protobuf wire fields, raising ValueError on truncation or invalid wire types."""
    if not isinstance(data, (bytes, bytearray)):
        raise ValueError("invalid-wire-bytes")
    pos = 0
    length = len(data)
    while pos < length:
        tag, next_pos = _read_varint(data, pos)
        if tag is None or tag == 0:
            raise ValueError("invalid-wire-tag")
        pos = next_pos
        field_num = tag >> 3
        wire_type = tag & 0x07
        if field_num == 0:
            raise ValueError("invalid-wire-field")
        if wire_type == 0:
            value, next_pos = _read_varint(data, pos)
            if value is None:
                raise ValueError("invalid-wire-varint")
            pos = next_pos
            yield field_num, wire_type, value
        elif wire_type == 1:
            if pos + 8 > length:
                raise ValueError("invalid-wire-fixed64")
            yield field_num, wire_type, bytes(data[pos:pos + 8])
            pos += 8
        elif wire_type == 2:
            size, next_pos = _read_varint(data, pos)
            if size is None or next_pos + size > length:
                raise ValueError("invalid-wire-length")
            pos = next_pos
            yield field_num, wire_type, bytes(data[pos:pos + size])
            pos += size
        elif wire_type == 5:
            if pos + 4 > length:
                raise ValueError("invalid-wire-fixed32")
            yield field_num, wire_type, bytes(data[pos:pos + 4])
            pos += 4
        else:
            raise ValueError("invalid-wire-type")


def _encode_varint(value):
    if isinstance(value, bool) or not isinstance(value, int) or value < 0:
        raise ValueError("invalid-varint")
    out = bytearray()
    while True:
        chunk = value & 0x7F
        value >>= 7
        if value:
            out.append(chunk | 0x80)
        else:
            out.append(chunk)
            return bytes(out)


def _encode_field_varint(field_number, value):
    return _encode_varint((field_number << 3) | 0) + _encode_varint(value)


def _encode_field_bytes(field_number, payload):
    if not isinstance(payload, bytes):
        raise ValueError("invalid-field-bytes")
    return _encode_varint((field_number << 3) | 2) + _encode_varint(len(payload)) + payload


def _encode_field_str(field_number, value):
    if not isinstance(value, str):
        raise ValueError("invalid-field-str")
    return _encode_field_bytes(field_number, value.encode("utf-8"))


def _validate_android_id(android_id):
    if isinstance(android_id, bool) or not isinstance(android_id, int) or not 0 < android_id < 2 ** 64:
        raise ValueError("invalid-phone-android-id")
    return android_id


def _parse_phone_device_id(device_id):
    if not isinstance(device_id, str) or not device_id.startswith("phone:"):
        raise ValueError("invalid-phone-device-id")
    raw_id = device_id[len("phone:"):]
    if not raw_id or not raw_id.isascii() or not raw_id.isdigit():
        raise ValueError("invalid-phone-device-id")
    android_id = _validate_android_id(int(raw_id))
    if f"phone:{android_id}" != device_id:
        raise ValueError("invalid-phone-device-id")
    return android_id


def _extract_phone_android_id(phone_info_bytes):
    if not phone_info_bytes:
        return None
    android_id = None
    for field_num, wire_type, value in _iter_wire_fields(phone_info_bytes):
        if field_num == 1 and wire_type == 0 and 0 < value < 2 ** 64:
            android_id = value
    return android_id


def _extract_phone_push(raw_update):
    """Extract (android_id, [PhoneLocationEnvelope bytes]) from raw DeviceUpdate."""
    if not raw_update:
        return None, []
    android_id = None
    envelopes = []
    for f1, w1, v1 in _iter_wire_fields(raw_update):
        if f1 != 3 or w1 != 2:
            continue
        for f2, w2, v2 in _iter_wire_fields(v1):
            if f2 != 1 or w2 != 2:
                continue
            for f3, w3, v3 in _iter_wire_fields(v2):
                if f3 != 1 or w3 != 2:
                    continue
                for f4, w4, v4 in _iter_wire_fields(v3):
                    if f4 == 1 and w4 == 0 and 0 < v4 < 2 ** 64:
                        android_id = v4
                    elif f4 == 36 and w4 == 2:
                        envelopes.append(v4)
    return android_id, envelopes


def build_phone_action_request(
    android_id,
    action,
    fcm_token,
    *,
    request_uuid=None,
    fmd_client_uuid=None,
    locate_key=None,
):
    """Build an ExecuteActionRequest wire payload for a strictly allowlisted phone action."""
    _validate_android_id(android_id)
    if isinstance(action, bool) or not isinstance(action, int) or action not in ALLOWED_PHONE_ACTIONS:
        raise ValueError("forbidden-phone-action")
    if not isinstance(fcm_token, str) or not fcm_token:
        raise ValueError("invalid-fcm-token")
    if request_uuid is None:
        request_uuid = str(uuid.uuid4()).lower()
    elif not isinstance(request_uuid, str) or not request_uuid:
        raise ValueError("invalid-request-uuid")
    if fmd_client_uuid is None:
        fmd_client_uuid = str(uuid.uuid4()).lower()
    elif not isinstance(fmd_client_uuid, str) or not fmd_client_uuid:
        raise ValueError("invalid-client-uuid")

    if action == PhoneAction.RING:
        if locate_key is not None:
            raise ValueError("unexpected-locate-key")
        action_bytes = b"\x0a\x00"
    elif action == PhoneAction.LOCATE:
        if not isinstance(locate_key, bytes) or len(locate_key) != 16:
            raise ValueError("invalid-phone-key")
        action_bytes = b"\x22\x12\x0a\x10" + locate_key
    elif action == PhoneAction.STOP_RING:
        if locate_key is not None:
            raise ValueError("unexpected-locate-key")
        action_bytes = b"\x2a\x00"
    else:
        raise ValueError("forbidden-phone-action")

    # Verify exact locked serialized wire bytes for the permitted action number.
    expected_prefix = _PHONE_ACTION_WIRE_PREFIX.get(int(action))
    if expected_prefix is None or not action_bytes.startswith(expected_prefix):
        raise ValueError("forbidden-phone-action")
    expected_len = len(expected_prefix) + (16 if action == PhoneAction.LOCATE else 0)
    if len(action_bytes) != expected_len:
        raise ValueError("forbidden-phone-action")

    scope = _encode_field_bytes(1, _encode_field_varint(1, android_id)) + _encode_field_varint(2, 1)
    request_metadata = (
        _encode_field_varint(1, 1)
        + _encode_field_str(2, request_uuid)
        + _encode_field_str(3, fmd_client_uuid)
        + _encode_field_bytes(4, _encode_field_str(1, fcm_token))
        + _encode_field_varint(6, 1)
    )
    return (
        _encode_field_bytes(1, scope)
        + _encode_field_bytes(2, action_bytes)
        + _encode_field_bytes(3, request_metadata)
    )


def decrypt_phone_location(envelope_bytes, key):
    """Decrypt and validate a PhoneLocationEnvelope using AES-128-CBC + PKCS7."""
    from cryptography.hazmat.primitives import padding
    from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes

    if not isinstance(envelope_bytes, bytes) or not envelope_bytes:
        raise ValueError("invalid-phone-location")
    if not isinstance(key, bytes) or len(key) != 16:
        raise ValueError("invalid-phone-key")

    encrypted_bytes = None
    time_bytes = None
    for field_num, wire_type, value in _iter_wire_fields_strict(envelope_bytes):
        if field_num == 2 and wire_type == 2:
            encrypted_bytes = value
        elif field_num == 4 and wire_type == 2:
            time_bytes = value

    if not encrypted_bytes or not time_bytes:
        raise ValueError("invalid-phone-location")

    ciphertext = None
    iv = None
    for field_num, wire_type, value in _iter_wire_fields_strict(encrypted_bytes):
        if field_num == 1 and wire_type == 2:
            ciphertext = value
        elif field_num == 2 and wire_type == 2:
            iv = value

    if not ciphertext or len(ciphertext) % 16 != 0 or not isinstance(iv, bytes) or len(iv) != 16:
        raise ValueError("invalid-phone-location")

    seconds = None
    nanos = 0
    for field_num, wire_type, value in _iter_wire_fields_strict(time_bytes):
        if field_num == 1 and wire_type == 0:
            seconds = value
        elif field_num == 2 and wire_type == 0:
            nanos = value

    if seconds is None or seconds <= 0 or seconds >= 2 ** 63 or not (0 <= nanos < 1_000_000_000):
        raise ValueError("invalid-phone-location")

    try:
        cipher = Cipher(algorithms.AES(key), modes.CBC(iv))
        decryptor = cipher.decryptor()
        padded = decryptor.update(ciphertext) + decryptor.finalize()
        unpadder = padding.PKCS7(128).unpadder()
        plaintext = unpadder.update(padded) + unpadder.finalize()
    except Exception:
        raise ValueError("invalid-phone-location") from None

    position_bytes = None
    accuracy = None
    for field_num, wire_type, value in _iter_wire_fields_strict(plaintext):
        if field_num == 1 and wire_type == 2:
            position_bytes = value
        elif field_num == 2 and wire_type == 5:
            acc_val = struct.unpack("<f", value)[0]
            accuracy = float(acc_val) if math.isfinite(acc_val) and acc_val > 0 else None

    if not position_bytes:
        raise ValueError("invalid-phone-location")

    latitude = None
    longitude = None
    for field_num, wire_type, value in _iter_wire_fields_strict(position_bytes):
        if field_num == 1 and wire_type == 1:
            latitude = struct.unpack("<d", value)[0]
        elif field_num == 2 and wire_type == 1:
            longitude = struct.unpack("<d", value)[0]

    if (
        latitude is None
        or longitude is None
        or not math.isfinite(latitude)
        or not math.isfinite(longitude)
        or not (-90.0 <= latitude <= 90.0)
        or not (-180.0 <= longitude <= 180.0)
    ):
        raise ValueError("invalid-phone-location")

    return {
        "latitude": latitude,
        "longitude": longitude,
        "accuracy": accuracy,
        "provider_timestamp_ms": seconds * 1000 + nanos // 1_000_000,
    }


def _location_report_has_accuracy(report_bytes):
    found = False
    for field_num, wire_type, value in _iter_wire_fields(report_bytes):
        if field_num == 10 and wire_type == 2 and _has_wire_field(value, 3):
            found = True
    return found


def _extract_geo_accuracy_presence(raw_update):
    if not raw_update:
        return [], False
    network_presence = []
    recent_chunks = []
    for f1, w1, v1 in _iter_wire_fields(raw_update):
        if f1 != 3 or w1 != 2:
            continue
        for f2, w2, v2 in _iter_wire_fields(v1):
            if f2 != 4 or w2 != 2:
                continue
            for f3, w3, v3 in _iter_wire_fields(v2):
                if f3 != 2 or w3 != 2:
                    continue
                for f4, w4, v4 in _iter_wire_fields(v3):
                    if f4 != 3 or w4 != 2:
                        continue
                    for f5, w5, v5 in _iter_wire_fields(v4):
                        if f5 != 4 or w5 != 2:
                            continue
                        for f6, w6, v6 in _iter_wire_fields(v5):
                            if f6 == 5 and w6 == 2:
                                network_presence.append(_location_report_has_accuracy(v6))
                            elif f6 == 1 and w6 == 2:
                                recent_chunks.append(v6)
    recent_present = any(_location_report_has_accuracy(chunk) for chunk in recent_chunks)
    return network_presence, recent_present


def _raise_gpsoauth_error(response):
    error = str(response.get("Error") or "").strip().lower()
    if any(
        marker in error
        for marker in ("ratelimit", "rate_limit", "quota", "too_many", "toomany", "limitexceeded")
    ):
        raise WorkerError("rate-limited")
    if error in ("serviceunavailable", "servererror", "internalerror", "networkerror", "temporarily_unavailable"):
        raise WorkerError("network-unavailable")
    raise WorkerError("authentication-required")


def load_upstream():
    root = Path(getattr(sys, "_MEIPASS", Path(__file__).resolve().parents[1]))
    vendor = root / "vendor" / "GoogleFindMyTools"
    if str(vendor) not in sys.path:
        sys.path.insert(0, str(vendor))
    from ProtoDecoders import Common_pb2, DeviceUpdate_pb2
    from Auth import token_cache
    return Common_pb2, DeviceUpdate_pb2, token_cache


def validate_bundle(bundle, complete=True):
    import base64
    from cryptography.exceptions import UnsupportedAlgorithm
    from cryptography.hazmat.primitives import serialization
    from cryptography.hazmat.primitives.asymmetric import ec
    if not isinstance(bundle, dict):
        raise WorkerError("authentication-required")
    if not all(isinstance(bundle.get(k), str) and bundle[k] for k in ("username", "aas_token")):
        raise WorkerError("authentication-required")
    try:
        creds = bundle["fcm_credentials"]
        gcm = creds["gcm"]
        if any(not isinstance(gcm[key], str) or not gcm[key].isdigit()
               for key in ("android_id", "security_token")):
            raise ValueError()
        # AndroidCheckinRequest.id is protobuf int64 (< 2^63);
        # security_token is protobuf fixed64 (< 2^64).
        if not 0 < int(gcm["android_id"]) < 2 ** 63:
            raise ValueError()
        if not 0 < int(gcm["security_token"]) < 2 ** 64:
            raise ValueError()
        for key in ("app_id", "token"):
            if not isinstance(gcm[key], str) or not gcm[key]:
                raise ValueError()
        if not isinstance(creds["fcm"]["registration"]["token"], str) or not creds["fcm"]["registration"]["token"]:
            raise ValueError()
        for key in ("private", "public", "secret"):
            if not isinstance(creds["keys"][key], str) or not creds["keys"][key]:
                raise ValueError()
        def decode_key(value):
            return base64.b64decode(value + "=" * (-len(value) % 4),
                                    altchars=b"-_", validate=True)
        private = serialization.load_der_private_key(decode_key(creds["keys"]["private"]), password=None)
        if not isinstance(private, ec.EllipticCurvePrivateKey) or not isinstance(private.curve, ec.SECP256R1):
            raise ValueError()
        public = private.public_key().public_bytes(serialization.Encoding.X962,
                                                  serialization.PublicFormat.UncompressedPoint)
        if decode_key(creds["keys"]["public"]) != public or len(decode_key(creds["keys"]["secret"])) != 16:
            raise ValueError()
        installation = creds["fcm"]["installation"]
        for key in ("token", "refresh_token"):
            if not isinstance(installation[key], str) or not installation[key]:
                raise ValueError()
        if "fid" in installation and (not isinstance(installation["fid"], str) or not installation["fid"].strip()):
            raise ValueError()
        if complete and not ("owner_key" in bundle or "shared_key" in bundle):
            raise ValueError()
        for key in ("owner_key", "shared_key"):
            if key in bundle and (
                not isinstance(bundle[key], str)
                or any(ch.isspace() for ch in bundle[key])
                or len(bytes.fromhex(bundle[key])) not in (16, 24, 32)
            ):
                raise ValueError()
    except (KeyError, ValueError, TypeError, UnsupportedAlgorithm):
        raise WorkerError("authentication-required") from None
    return bundle


def device_ids(metadata):
    common, proto, _ = load_upstream()
    identifier = metadata.identifierInformation
    if identifier.type == proto.IDENTIFIER_ANDROID:
        return [item.id for item in identifier.phoneInformation.canonicIds.canonicId]
    return [item.id for item in identifier.canonicIds.canonicId]


def normalize_update(update, device_id, owner_key, *, owner_key_version=None, raw_update=None):
    common, proto, _ = load_upstream()
    from KeyBackup.cloud_key_decryptor import decrypt_aes_gcm, decrypt_eik
    from FMDNCrypto.foreign_tracker_cryptor import decrypt
    from SpotApi.CreateBleDevice.config import mcu_fast_pair_model_id
    from SpotApi.CreateBleDevice.util import flip_bits

    registration = update.deviceMetadata.information.deviceRegistration
    reports = update.deviceMetadata.information.locationInformation.reports.recentLocationAndNetworkLocations
    is_mcu = registration.fastPairModelId == mcu_fast_pair_model_id
    locations = list(reports.networkLocations)
    times = list(reports.networkLocationTimestamps)
    network_acc_present, recent_acc_present = _extract_geo_accuracy_presence(raw_update)
    pairs = [
        (
            loc,
            times[i] if i < len(times) else None,
            network_acc_present[i] if i < len(network_acc_present) else False,
        )
        for i, loc in enumerate(locations)
    ]
    rejected = max(0, len(times) - len(locations))
    if reports.HasField("recentLocation"):
        pairs.append((
            reports.recentLocation,
            reports.recentLocationTimestamp if reports.HasField("recentLocationTimestamp") else None,
            recent_acc_present,
        ))
    identity = None
    version_mismatch = False
    tracker_secrets = registration.encryptedUserSecrets
    tracker_owner_version = (
        tracker_secrets.ownerKeyVersion
        if tracker_secrets.encryptedIdentityKey
        else None
    )
    sightings = []
    for loc, provider_time, raw_accuracy_present in pairs:
        try:
            sighting = {"device_id": device_id, "source": "google-find-my",
                        "timestamp_provenance": "unknown"}
            if provider_time is not None and (provider_time.seconds or provider_time.nanos):
                if provider_time.nanos >= 1_000_000_000:
                    raise ValueError()
                sighting["provider_timestamp_ms"] = provider_time.seconds * 1000 + provider_time.nanos // 1_000_000
                sighting["timestamp_provenance"] = "provider"
            if loc.status == common.SEMANTIC and loc.HasField("semanticLocation"):
                if not loc.semanticLocation.locationName:
                    raise ValueError()
                sighting.update(kind="semantic", semantic_label=loc.semanticLocation.locationName)
            else:
                if loc.status not in (common.LAST_KNOWN, common.CROWDSOURCED, common.AGGREGATED) or not loc.HasField("geoLocation"):
                    raise ValueError()
                if identity is None:
                    try:
                        identity = decrypt_eik(owner_key, flip_bits(
                            tracker_secrets.encryptedIdentityKey, is_mcu))
                    except Exception:
                        if (
                            owner_key_version is not None
                            and tracker_owner_version is not None
                            and tracker_owner_version != owner_key_version
                        ):
                            version_mismatch = True
                        raise
                encrypted = loc.geoLocation.encryptedReport
                if not encrypted.encryptedLocation:
                    raise ValueError()
                if encrypted.publicKeyRandom:
                    if len(encrypted.publicKeyRandom) != 20:
                        raise ValueError()
                    plaintext = decrypt(identity, encrypted.encryptedLocation,
                                        encrypted.publicKeyRandom,
                                        0 if is_mcu else loc.geoLocation.deviceTimeOffset)
                else:
                    plaintext = decrypt_aes_gcm(hashlib.sha256(identity).digest(), encrypted.encryptedLocation)
                location = proto.Location.FromString(plaintext)
                # Preserve legitimate zero altitude/accuracy only when explicitly present on the wire.
                latitude, longitude = location.latitude / 1e7, location.longitude / 1e7
                accuracy = loc.geoLocation.accuracy
                if not (-90 <= latitude <= 90 and -180 <= longitude <= 180) or not math.isfinite(accuracy) or accuracy < 0:
                    raise ValueError()
                altitude_present = (
                    any(field.name == "altitude" for field, _ in location.ListFields())
                    or _has_wire_field(plaintext, 3)
                )
                accuracy_present = (
                    any(field.name == "accuracy" for field, _ in loc.geoLocation.ListFields())
                    or raw_accuracy_present
                )
                sighting.update(kind="geographic", latitude=latitude, longitude=longitude,
                                altitude=location.altitude if altitude_present else None,
                                accuracy=accuracy if accuracy_present else None)
            sightings.append(sighting)
        except Exception:
            rejected += 1
    if pairs and not sightings and rejected:
        error = WorkerError("decryption-error")
        if version_mismatch:
            _logger.warning(
                "Owner key version mismatch: cached=%s tracker=%s",
                owner_key_version,
                tracker_owner_version,
            )
            error.detail = "owner-key-version-mismatch"
        raise error
    return {"sightings": sightings, "rejected_count": rejected}


class FCMTransport:
    """Run registration, callbacks and shutdown on one owned asyncio loop."""
    def __init__(self, remaining):
        from Auth.fcm_receiver import FcmReceiver
        receiver = object.__new__(FcmReceiver)
        receiver.__init__()
        receiver._max_register_attempts = 1
        self.receiver = receiver
        self.loop = asyncio.new_event_loop()
        self.remaining = remaining
        self.thread = threading.Thread(target=self.loop.run_forever, daemon=True)
        self.thread.start()
        self.closed = False

    def run(self, coroutine):
        future = asyncio.run_coroutine_threadsafe(coroutine, self.loop)
        try:
            return future.result(timeout=self.remaining())
        except concurrent.futures.TimeoutError:
            future.cancel()
            raise WorkerError("timeout") from None

    async def _wait_until_started(self):
        from Auth.firebase_messaging.fcmpushclient import FcmPushClientRunState
        # Upstream start schedules tasks and never surfaces connection
        # failure, so a stopped client would otherwise stall until the
        # caller's deadline. Fail fast with a retryable error instead.
        while not self.receiver.pc.is_started():
            if self.receiver.pc.run_state in (
                FcmPushClientRunState.STOPPING,
                FcmPushClientRunState.STOPPED,
            ):
                raise WorkerError("network-unavailable")
            await asyncio.sleep(0.05)

    def start(self, callback):
        self.receiver.location_update_callbacks.append(callback)
        async def register_and_start():
            token = await self.receiver.pc.checkin_or_register()
            await self.receiver.pc.start()
            await self._wait_until_started()
            return token
        return self.run(register_and_start())

    def register(self):
        return self.run(self.receiver.pc.checkin_or_register())

    def reregister(self):
        """Force a fresh FCM registration and reconnect MCS after a missed push."""
        from Auth.firebase_messaging.fcmregister import FcmRegister
        async def refresh():
            pc = self.receiver.pc
            if pc.stopping_lock is not None:
                await pc.stop()
            await pc._do_writer_close()
            for task in list(pc.tasks):
                if not task.done():
                    task.cancel()
            if pc.tasks:
                await asyncio.gather(*pc.tasks, return_exceptions=True)
            pc.tasks = []

            from aiohttp import ClientTimeout
            timeout_s = min(15.0, self.remaining())
            reg = FcmRegister(
                pc.fcm_config,
                pc.credentials,
                pc.credentials_updated_callback,
                http_client_session=pc._http_client_session,
                client_timeout=ClientTimeout(total=timeout_s),
                max_retries=2,
            )
            try:
                creds = await reg.register()
            finally:
                await reg.close()
            pc.credentials = creds
            self.receiver.credentials = creds
            if pc.credentials_updated_callback:
                pc.credentials_updated_callback(creds)
            await pc.start()
            await self._wait_until_started()
            return creds["fcm"]["registration"]["token"]
        return self.run(refresh())

    def close(self):
        if self.closed:
            return
        self.closed = True
        async def shutdown():
            pc = self.receiver.pc
            if pc.stopping_lock is not None:
                await pc.stop()
            await pc._do_writer_close()
            if getattr(pc, "register", None):
                await pc.register.close()
            pending = [task for task in asyncio.all_tasks()
                       if task is not asyncio.current_task()]
            for task in pending:
                task.cancel()
            await asyncio.gather(*pending, return_exceptions=True)
        future = asyncio.run_coroutine_threadsafe(shutdown(), self.loop)
        try:
            future.result(timeout=2)
        except Exception:
            future.cancel()
        finally:
            self.loop.call_soon_threadsafe(self.loop.stop)
            self.thread.join(timeout=2)
            if not self.thread.is_alive():
                self.loop.close()
            self.receiver.location_update_callbacks.clear()


class GoogleAdapter:
    def __init__(self, request, emit, deadline):
        self.request = request
        self.emit = emit
        self.deadline = deadline
        self.fcm = None
        self._owner_key_version = None
        self._credential_buffer_depth = 0
        self._buffered_credential_bundle = None
        _, _, self.cache = load_upstream()
        self.cache.configure_memory_store(request.get("credential_bundle", {}),
                                          self._handle_credential_update)

    def _handle_credential_update(self, bundle):
        if self._credential_buffer_depth > 0:
            self._buffered_credential_bundle = bundle
        else:
            self.emit("credential_update", credential_bundle=bundle)

    @contextlib.contextmanager
    def _atomic_credentials(self):
        prior = self.cache.memory_snapshot()
        self._credential_buffer_depth += 1
        try:
            yield
        except BaseException:
            self._credential_buffer_depth -= 1
            if self._credential_buffer_depth == 0:
                self._buffered_credential_bundle = None
                self.cache.configure_memory_store(prior, self._handle_credential_update)
            raise
        else:
            self._credential_buffer_depth -= 1
            if self._credential_buffer_depth == 0 and self._buffered_credential_bundle is not None:
                snapshot = self._buffered_credential_bundle
                self._buffered_credential_bundle = None
                self.emit("credential_update", credential_bundle=snapshot)

    def remaining(self):
        duration = self.deadline - time.monotonic()
        if duration <= 0:
            raise WorkerError("timeout")
        return duration

    def _call_gpsoauth(self, action, *, omit_empty_email=False):
        import gpsoauth
        import requests
        with _GPSOAUTH_LOCK:
            original = gpsoauth._perform_auth_request
            def bounded(data, proxies=None):
                if omit_empty_email and isinstance(data, dict) and not str(data.get("Email") or "").strip():
                    data = {key: value for key, value in data.items() if key != "Email"}
                with requests.Session() as session:
                    session.mount(gpsoauth.AUTH_URL, gpsoauth.AuthHTTPAdapter())
                    if proxies:
                        session.proxies = proxies
                    session.headers.update({"Accept-Encoding": "identity",
                                            "Content-type": "application/x-www-form-urlencoded",
                                            "User-Agent": gpsoauth.USER_AGENT})
                    response = session.post(gpsoauth.AUTH_URL, data=data, verify=True,
                                            timeout=min(15, self.remaining()))
                    check_http(response)
                    return gpsoauth.google.parse_auth_response(response.text)
            gpsoauth._perform_auth_request = bounded
            try:
                return action(gpsoauth)
            finally:
                gpsoauth._perform_auth_request = original

    def exchange_oauth_token(self, username, oauth_token, android_id):
        clean_username = username.strip() if isinstance(username, str) else ""
        exchanged = self._call_gpsoauth(
            lambda gpsoauth: gpsoauth.exchange_token(clean_username, oauth_token, str(android_id)),
            omit_empty_email=not clean_username,
        )
        token = exchanged.get("Token")
        if not isinstance(token, str) or not token.strip():
            _raise_gpsoauth_error(exchanged)
        return exchanged

    def authenticate_web(self):
        from KeyBackup.response_parser import get_fmdn_shared_key
        config = self.request["web_auth"]
        oauth_token = config["oauth_token"]
        vault_keys = config["vault_keys"]
        if not isinstance(oauth_token, str) or not oauth_token.strip():
            raise WorkerError("authentication-required")
        if not isinstance(vault_keys, str) or not vault_keys.strip():
            raise WorkerError("decryption-error")
        try:
            shared = get_fmdn_shared_key(vault_keys)
        except Exception:
            raise WorkerError("decryption-error") from None
        if not shared:
            raise WorkerError("decryption-error")
        username = config.get("username")
        if not username:
            username = self.cache.get_cached_value("username")
        if not isinstance(username, str):
            username = ""

        with self._atomic_credentials():
            self.emit("progress", payload={"stage": "registering-push"})
            self.fcm = FCMTransport(self.remaining)
            try:
                self.fcm.register()
            finally:
                self.close()
            fcm_credentials = self.cache.get_cached_value("fcm_credentials")
            if not isinstance(fcm_credentials, dict):
                raise WorkerError("authentication-required")
            try:
                android_id = str(fcm_credentials["gcm"]["android_id"])
            except (KeyError, TypeError):
                raise WorkerError("authentication-required") from None

            self.emit("progress", payload={"stage": "exchanging-token"})
            exchanged = self.exchange_oauth_token(username, oauth_token.strip(), android_id)
            self.cache.set_cached_value("aas_token", exchanged["Token"])
            raw_email = exchanged.get("Email")
            resolved_email = (
                raw_email.strip()
                if isinstance(raw_email, str) and raw_email.strip()
                else username.strip()
            )
            if not resolved_email:
                raise WorkerError("authentication-required")
            self.cache.set_cached_value("username", resolved_email)

            self.emit("progress", payload={"stage": "unlocking-keys"})
            self.cache.set_cached_value("shared_key", shared.hex())
            validate_bundle(self.cache.memory_snapshot())

    def oauth(self, scope="android_device_manager", play_services=False):
        bundle = validate_bundle(self.cache.memory_snapshot())
        # gpsoauth lacks timeout/session injection. Serialize swapping its
        # transport hook so concurrent callers stay isolated while keeping its
        # exact Android auth encoding/adapter and bounding every HTTP request.
        response = self._call_gpsoauth(
            lambda gpsoauth: gpsoauth.perform_oauth(
                bundle["username"], bundle["aas_token"],
                str(bundle["fcm_credentials"]["gcm"]["android_id"]),
                service="oauth2:https://www.googleapis.com/auth/" + scope,
                app="com.google.android.gms" if play_services else "com.google.android.apps.adm",
                client_sig="38918a453d07199354f8b19af05ec6562ced5788")
        )
        auth = response.get("Auth")
        if not isinstance(auth, str) or not auth.strip():
            _raise_gpsoauth_error(response)
        return auth

    def nova(self, scope, payload):
        import requests
        token = self.oauth()
        response = requests.post(
            "https://android.googleapis.com/nova/" + scope,
            headers={"Content-Type": "application/x-www-form-urlencoded; charset=UTF-8",
                     "Authorization": "Bearer " + token, "Accept-Language": "en-US",
                     "User-Agent": "fmd/20006320; gzip"},
            data=payload, timeout=min(15, self.remaining()))
        check_http(response)
        if len(response.content) > MAX_RESPONSE_BYTES:
            raise WorkerError("protocol-error")
        return response.content

    def list_devices(self):
        common, proto, _ = load_upstream()
        query = proto.DevicesListRequest()
        query.deviceListRequestPayload.type = proto.SPOT_DEVICE
        query.deviceListRequestPayload.id = str(uuid.uuid4())
        devices = proto.DevicesList.FromString(self.nova("nbe_list_devices", query.SerializeToString()))
        result = []
        seen = set()
        for metadata in devices.deviceMetadata:
            id_type = metadata.identifierInformation.type
            if id_type == proto.IDENTIFIER_ANDROID:
                phone_id = _extract_phone_android_id(
                    metadata.identifierInformation.phoneInformation.SerializeToString()
                )
                name = metadata.userDefinedDeviceName or "Android Phone"
                if phone_id is not None:
                    device_id = f"phone:{phone_id}"
                    if device_id not in seen:
                        result.append({"id": device_id, "name": name,
                                       "network": "google", "kind": "phone"})
                        seen.add(device_id)
                else:
                    for device_id in device_ids(metadata):
                        if device_id and device_id not in seen:
                            result.append({"id": device_id, "name": name,
                                           "network": "google", "kind": "phone"})
                            seen.add(device_id)
                continue
            if id_type != proto.IDENTIFIER_SPOT:
                continue
            for device_id in device_ids(metadata):
                if device_id and device_id not in seen:
                    result.append({"id": device_id, "name": metadata.userDefinedDeviceName,
                                   "network": "google"})
                    seen.add(device_id)
        return {"devices": result}

    def owner_key(self):
        from KeyBackup.cloud_key_decryptor import decrypt_owner_key
        common, proto, _ = load_upstream()
        bundle = self.cache.memory_snapshot()
        if bundle.get("owner_key"):
            return bytes.fromhex(bundle["owner_key"])
        import httpx
        from SpotApi.grpc_parser import GrpcParser
        token = self.oauth("spot", True)
        query = common.GetEidInfoForE2eeDevicesRequest()
        query.ownerKeyVersion = -1
        query.hasOwnerKeyVersion = True
        with httpx.Client(http2=True, timeout=min(15, self.remaining())) as client:
            response = client.post(
                "https://spot-pa.googleapis.com/google.internal.spot.v1.SpotService/GetEidInfoForE2eeDevices",
                headers={"User-Agent": "com.google.android.gms/244433022 grpc-java-cronet/1.69.0-SNAPSHOT",
                         "Content-Type": "application/grpc", "Te": "trailers",
                         "Authorization": "Bearer " + token, "Grpc-Accept-Encoding": "gzip"},
                content=GrpcParser.construct_grpc(query.SerializeToString()))
        check_http(response)
        grpc_status = _header_get(response.headers, "grpc-status")
        if grpc_status is not None and grpc_status.strip() != "0":
            status_code = grpc_status.strip()
            if status_code in ("16", "7"):
                raise WorkerError("authentication-required")
            if status_code == "8":
                raise WorkerError("rate-limited")
            if status_code in ("14", "4", "13"):
                raise WorkerError("network-unavailable")
            raise WorkerError("protocol-error")
        if len(response.content) > MAX_RESPONSE_BYTES or len(response.content) < 5:
            raise WorkerError("protocol-error")
        compressed_flag = response.content[0]
        if compressed_flag not in (0, 1):
            raise WorkerError("protocol-error")
        try:
            payload = GrpcParser.extract_grpc_payload(response.content)
        except ValueError:
            raise WorkerError("protocol-error") from None
        if compressed_flag == 1:
            encoding = (_header_get(response.headers, "grpc-encoding") or "").strip().lower()
            if encoding != "gzip":
                raise WorkerError("protocol-error")
            payload = _decompress_gzip_bounded(payload, MAX_RESPONSE_BYTES)
        try:
            eid = proto.GetEidInfoForE2eeDevicesResponse.FromString(payload)
        except Exception:
            raise WorkerError("protocol-error") from None
        owner_meta = eid.encryptedOwnerKeyAndMetadata
        try:
            key = decrypt_owner_key(bytes.fromhex(bundle["shared_key"]),
                                    owner_meta.encryptedOwnerKey)
        except Exception:
            raise WorkerError("decryption-error") from None
        self._owner_key_version = owner_meta.ownerKeyVersion
        self.cache.set_cached_value("owner_key", key.hex())
        return key

    def _trail_wait_budget(self):
        """Time to wait for a history trail before trying current location."""
        return max(0.0, min(15.0, self.remaining() * 0.5))

    def _current_wait_budget(self):
        """Time to wait for one current-location push."""
        return max(0.0, min(8.0, self.remaining()))

    def _poll_phone(self, device_id):
        _, proto, _ = load_upstream()
        from Auth.firebase_messaging.fcmpushclient import FcmPushClientRunState
        from NovaApi.ExecuteAction import nbe_execute_action

        try:
            android_id = _parse_phone_device_id(device_id)
        except ValueError:
            raise WorkerError("unsupported-device") from None

        request_uuid = str(uuid.uuid4()).lower()
        locate_key = os.urandom(16)
        responses = queue.Queue(maxsize=32)

        def callback(hex_payload):
            try:
                raw_payload = bytes.fromhex(hex_payload)
                update = proto.DeviceUpdate.FromString(raw_payload)
                raw_uuid = update.fcmMetadata.requestUuid
                normalized_uuid = raw_uuid.lower() if raw_uuid else ""
                if normalized_uuid and normalized_uuid != request_uuid:
                    return
                push_android_id, envelopes = _extract_phone_push(raw_payload)
                if push_android_id != android_id:
                    return
                if not normalized_uuid and not envelopes:
                    return
                self.emit("progress", payload={"stage": "push-received"})
                item = (normalized_uuid or None, envelopes)
                try:
                    responses.put_nowait(item)
                except queue.Full:
                    try:
                        responses.get_nowait()
                    except queue.Empty:
                        pass
                    try:
                        responses.put_nowait(item)
                    except queue.Full:
                        _logger.debug("Dropped FCM response because queue remained full")
            except WorkerError:
                raise
            except Exception:
                pass

        def fcm_client_stopped():
            pc = getattr(getattr(self.fcm, "receiver", None), "pc", None)
            state = getattr(pc, "run_state", None)
            return state in (FcmPushClientRunState.STOPPING, FcmPushClientRunState.STOPPED)

        self.emit("progress", payload={"stage": "fcm-connecting"})
        self.fcm = FCMTransport(self.remaining)
        try:
            registration = self.fcm.start(callback)
            payload = build_phone_action_request(
                android_id,
                PhoneAction.LOCATE,
                registration,
                request_uuid=request_uuid,
                fmd_client_uuid=nbe_execute_action.client_id,
                locate_key=locate_key,
            )
            self.emit("progress", payload={"stage": "current-requested"})
            self.nova("nbe_execute_action", payload)

            limit = time.monotonic() + max(0.0, min(15.0, self.remaining()))
            fallback_envelopes = None
            envelopes = None
            while True:
                remaining_wait = limit - time.monotonic()
                if remaining_wait <= 0:
                    if fallback_envelopes:
                        envelopes = fallback_envelopes
                        break
                    raise WorkerError("timeout")
                if fcm_client_stopped():
                    raise WorkerError("network-unavailable")
                try:
                    received_uuid, candidate_envelopes = responses.get(
                        timeout=min(0.25, remaining_wait)
                    )
                except queue.Empty:
                    continue
                if not candidate_envelopes:
                    continue
                if received_uuid == request_uuid:
                    envelopes = candidate_envelopes
                    break
                fallback_envelopes = candidate_envelopes

            self.emit("progress", payload={"stage": "decrypting"})
            sightings = []
            rejected = 0
            for envelope in envelopes:
                try:
                    loc = decrypt_phone_location(envelope, locate_key)
                except ValueError:
                    rejected += 1
                    continue
                sightings.append({
                    "device_id": device_id,
                    "kind": "geographic",
                    "latitude": loc["latitude"],
                    "longitude": loc["longitude"],
                    "accuracy": loc["accuracy"],
                    "provider_timestamp_ms": loc["provider_timestamp_ms"],
                    "timestamp_provenance": "provider",
                    "source": "google-find-my",
                })
            if not sightings and rejected:
                raise WorkerError("decryption-error")
            return {"sightings": sightings, "rejected_count": rejected}
        finally:
            self.close()

    def poll(self):
        _, proto, _ = load_upstream()
        from Auth.firebase_messaging.fcmpushclient import FcmPushClientRunState
        from NovaApi.ExecuteAction.nbe_execute_action import create_action_request
        device_id = self.request["device_id"]
        if device_id not in {device["id"] for device in self.list_devices()["devices"]}:
            raise WorkerError("unsupported-device")
        if device_id.startswith("phone:"):
            return self._poll_phone(device_id)
        # One callback accepts every request UUID issued below so the
        # current-location fallback can reuse the same FCM connection.
        request_uuids = set()
        request_kinds = {}
        responses = queue.Queue(maxsize=32)

        def has_location_reports(device_update):
            reports = device_update.deviceMetadata.information.locationInformation.reports.recentLocationAndNetworkLocations
            return bool(reports.networkLocations or reports.HasField("recentLocation"))

        def enqueue_response(item):
            try:
                responses.put_nowait(item)
            except queue.Full:
                try:
                    responses.get_nowait()
                except queue.Empty:
                    pass
                try:
                    responses.put_nowait(item)
                except queue.Full:
                    _logger.debug("Dropped FCM response because queue remained full")

        def callback(hex_payload):
            try:
                raw_payload = bytes.fromhex(hex_payload)
                update = proto.DeviceUpdate.FromString(raw_payload)
                raw_uuid = update.fcmMetadata.requestUuid
                normalized_uuid = raw_uuid.lower() if raw_uuid else ""
                if normalized_uuid and normalized_uuid not in request_uuids:
                    return
                metadata_ids = device_ids(update.deviceMetadata)
                # FCM occasionally delivers the update without identifier
                # metadata; the per-request UUID then identifies the reply.
                if metadata_ids and device_id not in metadata_ids:
                    return
                matched_uuid = normalized_uuid
                matched_kind = request_kinds.get(normalized_uuid) if normalized_uuid else None
                if not matched_uuid:
                    if device_id not in metadata_ids:
                        return
                    if len(request_uuids) == 1:
                        matched_uuid = next(iter(request_uuids))
                        matched_kind = request_kinds.get(matched_uuid)
                    elif len(request_uuids) > 1:
                        # Multiple requests have been issued: ignore empty-UUID
                        # replies without reports and avoid misattributing
                        # delayed replies to the latest request kind.
                        if not has_location_reports(update):
                            return
                        matched_uuid = None
                        matched_kind = None
                    else:
                        return
                self.emit("progress", payload={"stage": "push-received"})
                enqueue_response((matched_uuid, matched_kind, update, raw_payload))
            except WorkerError:
                raise
            except Exception:
                pass

        self.emit("progress", payload={"stage": "fcm-connecting"})
        self.fcm = FCMTransport(self.remaining)
        registration = self.fcm.start(callback)

        def locate(contributor_type, token, budget, stage):
            request_uuid = str(uuid.uuid4()).lower()
            request_uuids.add(request_uuid)
            request_kinds[request_uuid] = contributor_type
            action = create_action_request(device_id, token, request_uuid=request_uuid)
            # Always populate a non-zero reference time; passing 0 on
            # FMDN_HIGH_TRAFFIC can cause the backend to drop locate requests.
            action.action.locateTracker.lastHighTrafficEnablingTime.seconds = 1732120060
            action.action.locateTracker.contributorType = contributor_type
            self.emit("progress", payload={"stage": stage})
            self.nova("nbe_execute_action", action.SerializeToString())
            return request_uuid, budget

        def fcm_client_stopped():
            pc = getattr(getattr(self.fcm, "receiver", None), "pc", None)
            state = getattr(pc, "run_state", None)
            return state in (FcmPushClientRunState.STOPPING, FcmPushClientRunState.STOPPED)

        def can_reregister():
            try:
                return self.remaining() >= 10.0
            except WorkerError:
                return False

        def await_response(request_uuid, budget):
            limit = time.monotonic() + max(0.0, min(budget, self.remaining()))
            fallback_candidate = None
            while True:
                remaining_wait = limit - time.monotonic()
                if remaining_wait <= 0:
                    if fallback_candidate is not None:
                        return fallback_candidate
                    raise WorkerError("timeout")
                if fcm_client_stopped():
                    raise WorkerError("network-unavailable")
                try:
                    received_uuid, _received_kind, update, raw_payload = responses.get(
                        timeout=min(0.25, remaining_wait)
                    )
                except queue.Empty:
                    continue
                if received_uuid == request_uuid:
                    return update, raw_payload
                # Keep waiting for the exact request UUID when an ambiguous
                # empty-UUID reply arrives during fallback so a delayed trail
                # push cannot terminate the current-location wait prematurely.
                if received_uuid is None and has_location_reports(update):
                    fallback_candidate = (update, raw_payload)

        trail_uuid, budget = locate(proto.FMDN_ALL_LOCATIONS, registration,
                                    self._trail_wait_budget(), "trail-requested")
        trail_result = None
        trail_error = None
        try:
            trail_update, trail_raw = await_response(trail_uuid, budget)
            trail_result = normalize_update(trail_update, device_id, self.owner_key(),
                                            owner_key_version=self._owner_key_version,
                                            raw_update=trail_raw)
        except WorkerError as error:
            if error.code not in ("timeout", "decryption-error", "network-unavailable"):
                raise
            if error.code == "decryption-error":
                trail_error = error
        if trail_result is not None and trail_result["sightings"]:
            return trail_result

        empty_trail = (trail_result is not None
                       and not trail_result["sightings"]
                       and trail_result["rejected_count"] == 0)

        # No usable trail: ask for the tracker's current location so the app
        # still shows where it is right now. A stale registration or dropped
        # MCS socket drops the push silently, so refresh once and retry.
        try:
            if fcm_client_stopped():
                if not can_reregister():
                    raise WorkerError("network-unavailable")
                self.emit("progress", payload={"stage": "reregistering-fcm"})
                registration = self.fcm.reregister()
            current_uuid, budget = locate(proto.FMDN_HIGH_TRAFFIC, registration,
                                          self._current_wait_budget(), "current-requested")
            try:
                update, raw_payload = await_response(current_uuid, budget)
            except WorkerError as error:
                if error.code not in ("timeout", "network-unavailable"):
                    raise
                if not can_reregister():
                    raise
                self.emit("progress", payload={"stage": "reregistering-fcm"})
                registration = self.fcm.reregister()
                current_uuid, budget = locate(proto.FMDN_HIGH_TRAFFIC, registration,
                                              self._current_wait_budget(), "current-requested")
                update, raw_payload = await_response(current_uuid, budget)
        except WorkerError as error:
            if empty_trail and error.code in ("timeout", "network-unavailable"):
                return trail_result
            if trail_error is not None and error.code in ("timeout", "network-unavailable"):
                raise trail_error
            raise
        self.emit("progress", payload={"stage": "decrypting"})
        return normalize_update(update, device_id, self.owner_key(),
                                owner_key_version=self._owner_key_version,
                                raw_update=raw_payload)

    def play_sound(self, should_start: bool):
        _, proto, _ = load_upstream()
        from NovaApi.ExecuteAction import nbe_execute_action
        from NovaApi.ExecuteAction.nbe_execute_action import create_action_request
        device_id = self.request["device_id"]
        if device_id not in {device["id"] for device in self.list_devices()["devices"]}:
            raise WorkerError("unsupported-device")
        is_phone = device_id.startswith("phone:")
        android_id = None
        if is_phone:
            try:
                android_id = _parse_phone_device_id(device_id)
            except ValueError:
                raise WorkerError("unsupported-device") from None
        request_uuid = str(uuid.uuid4()).lower()
        ack_event = threading.Event()

        def callback(hex_payload):
            try:
                raw_payload = bytes.fromhex(hex_payload)
                update = proto.DeviceUpdate.FromString(raw_payload)
                raw_uuid = update.fcmMetadata.requestUuid
                if not raw_uuid or raw_uuid.lower() != request_uuid:
                    return
                if is_phone:
                    push_android_id, _ = _extract_phone_push(raw_payload)
                    if push_android_id is not None and push_android_id != android_id:
                        return
                else:
                    metadata_ids = device_ids(update.deviceMetadata)
                    if metadata_ids and device_id not in metadata_ids:
                        return
                ack_event.set()
            except Exception:
                pass

        self.emit("progress", payload={"stage": "fcm-connecting"})
        self.fcm = FCMTransport(self.remaining)
        try:
            registration = self.fcm.start(callback)
            if is_phone:
                phone_action = PhoneAction.RING if should_start else PhoneAction.STOP_RING
                stage = "sound-requested" if should_start else "stop-sound-requested"
                action_name = "start_sound" if should_start else "stop_sound"
                payload = build_phone_action_request(
                    android_id,
                    phone_action,
                    registration,
                    request_uuid=request_uuid,
                    fmd_client_uuid=nbe_execute_action.client_id,
                )
            else:
                action = create_action_request(device_id, registration, request_uuid=request_uuid)
                if should_start:
                    action.action.startSound.component = proto.DeviceComponent.DEVICE_COMPONENT_UNSPECIFIED
                    stage = "sound-requested"
                    action_name = "start_sound"
                else:
                    action.action.stopSound.component = proto.DeviceComponent.DEVICE_COMPONENT_UNSPECIFIED
                    stage = "stop-sound-requested"
                    action_name = "stop_sound"
                payload = action.SerializeToString()
            self.emit("progress", payload={"stage": stage})
            self.nova("nbe_execute_action", payload)
            try:
                wait_s = min(3.0, self.remaining())
            except WorkerError:
                wait_s = 0.0
            acknowledged = ack_event.wait(timeout=wait_s) if wait_s > 0 else ack_event.is_set()
            return {"status": "sent", "action": action_name, "acknowledged": acknowledged}
        finally:
            self.close()

    def execute(self):
        command = self.request["command"]
        if command == "doctor":
            self.emit("progress", payload={"stage": "checking-dependencies"})
            import cryptography, google.protobuf, gpsoauth
            self.emit("progress", payload={"stage": "checking-fcm"})
            from Auth.fcm_receiver import FcmReceiver
            self.emit("progress", payload={"stage": "checking-crypto"})
            from FMDNCrypto.foreign_tracker_cryptor import decrypt
            from KeyBackup.cloud_key_decryptor import decrypt_eik
            return {"status": "ok", "protocol_version": 1, "upstream_commit": UPSTREAM_SHA,
                    "python": ".".join(map(str, sys.version_info[:3])),
                    "cryptography": cryptography.__version__,
                    "protobuf": google.protobuf.__version__,
                    "live_account_verified": False}
        if command == "unlock_url":
            load_upstream()
            from KeyBackup.shared_key_request import get_security_domain_request_url
            return {"url": get_security_domain_request_url()}
        if command == "authenticate":
            with self._atomic_credentials():
                if self.request.get("browser_helper"):
                    if self.request["browser_helper"].get("mode") == "cdp":
                        from worker.cdp_browser import authenticate_cdp_browser
                        authenticate_cdp_browser(self)
                    else:
                        from worker.browser import authenticate_browser
                        authenticate_browser(self)
                elif self.request.get("web_auth"):
                    self.authenticate_web()
                validate_bundle(self.cache.memory_snapshot())
                self.oauth()
                self.owner_key()
            return {"status": "authenticated", "credential_storage": "parent-local-encrypted"}
        validate_bundle(self.cache.memory_snapshot())
        if command == "list_devices":
            return self.list_devices()
        if command == "start_sound":
            return self.play_sound(True)
        if command == "stop_sound":
            return self.play_sound(False)
        return self.poll()

    def close(self):
        if self.fcm:
            fcm = self.fcm
            self.fcm = None
            fcm.close()


def check_http(response):
    status = response.status_code
    if status == 429:
        raw_retry = _header_get(response.headers, "Retry-After")
        retry = raw_retry.strip() if isinstance(raw_retry, str) else ""
        delay = min(int(retry), 86400) * 1000 if retry.isascii() and retry.isdigit() else None
        raise WorkerError("rate-limited", delay)
    if status in (401, 403):
        raise WorkerError("authentication-required")
    if status >= 500:
        raise WorkerError("network-unavailable")
    if status != 200:
        raise WorkerError("protocol-error")
