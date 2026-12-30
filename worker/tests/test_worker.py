import asyncio
import base64
import io
import json
import signal
from pathlib import Path
import subprocess
import sys
import threading
import time
import unittest
from unittest.mock import patch, Mock

from worker.adapter import (
    ALLOWED_PHONE_ACTIONS,
    FCMTransport,
    GoogleAdapter,
    PhoneAction,
    _encode_field_bytes,
    _encode_field_str,
    _encode_field_varint,
    _iter_wire_fields_strict,
    build_phone_action_request,
    check_http,
    decrypt_phone_location,
    load_upstream,
    normalize_update,
    validate_bundle,
)
from worker.errors import ERROR_CODES, WorkerError
from worker.protocol import decode_request, Emitter, MAX_LINE_BYTES
from worker.tests.fixtures import bundle, device_list, update, OWNER, SECRET

ROOT = Path(__file__).resolve().parents[2]


def request(command="doctor", **kwargs):
    result = dict(protocol_version=1, request_id="synthetic-request", command=command,
                  timeout_ms=10000)
    result.update(kwargs)
    return result


class ProtocolTests(unittest.TestCase):
    def test_shared_protocol_v1_fixtures(self):
        examples = json.loads((ROOT / "worker/fixtures/protocol-v1.json").read_text())
        self.assertEqual(examples["protocol_version"], 1)
        for example in examples["request_examples"]:
            self.assertEqual(decode_request((json.dumps(example) + "\n").encode()), example)
        for example in examples["event_examples"]:
            output = io.StringIO()
            emitter = Emitter(output, example["request_id"])
            fields = {key: value for key, value in example.items()
                      if key not in {"protocol_version", "request_id", "event"}}
            emitter.emit(example["event"], **fields)
            self.assertEqual(json.loads(output.getvalue()), example)
        fixture = json.loads((ROOT / "AppTests/protocol-v1.json").read_text())
        request_example = fixture["request"]
        self.assertEqual(decode_request((json.dumps(request_example) + "\n").encode()), request_example)
        output = io.StringIO()
        emitter = Emitter(output, request_example["request_id"])
        for example in fixture["success_events"]:
            fields = {key: value for key, value in example.items()
                      if key not in {"protocol_version", "request_id", "event"}}
            emitter.emit(example["event"], **fields)
        self.assertEqual([json.loads(line) for line in output.getvalue().splitlines()],
                         fixture["success_events"])
        self.assertTrue(emitter.terminal)
        error = fixture["error_event"]
        output = io.StringIO()
        emitter = Emitter(output, request_example["request_id"])
        emitter.emit("error", code=error["code"], retry_after_ms=error["retry_after_ms"])
        self.assertEqual(json.loads(output.getvalue()), error)
        self.assertIn(error["code"], ERROR_CODES)

    def run_worker(self, data):
        return subprocess.run([sys.executable, "-m", "worker"], input=data,
                              cwd=ROOT, capture_output=True, timeout=15)

    def test_doctor_actual_transport(self):
        result = self.run_worker((json.dumps(request()) + "\n").encode())
        self.assertEqual(result.returncode, 0, result.stderr)
        events = [json.loads(line) for line in result.stdout.splitlines()]
        self.assertEqual(events[0]["event"], "ready")
        self.assertEqual(events[-1]["event"], "result")
        self.assertEqual(events[-1]["payload"]["status"], "ok")
        self.assertEqual(events[-1]["payload"]["upstream_commit"],
                         "660be5395702ff7f1a6174f4ec4c865a57c7b527")

    def test_split_utf8_input(self):
        process = subprocess.Popen([sys.executable, "-m", "worker"], cwd=ROOT,
                                   stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                   stderr=subprocess.PIPE)
        data = (json.dumps(request(request_id="Unicode合成"), ensure_ascii=False) + "\n").encode()
        for byte in data:
            process.stdin.write(bytes([byte]))
            process.stdin.flush()
        process.stdin.close()
        process.stdin = None
        stdout, stderr = process.communicate(timeout=15)
        self.assertEqual(process.returncode, 0, stderr)
        self.assertEqual(json.loads(stdout.splitlines()[-1])["request_id"], "Unicode合成")

    def test_invalid_and_eof_one_terminal_redacted(self):
        cases = [b"", b"{malformed\n", b'{"protocol_version":2,"request_id":"id"}\n',
                 b"x" * (MAX_LINE_BYTES + 1) + b"\n",
                 (json.dumps(request(command="authenticate",
                                     credential_bundle={"username": SECRET, "aas_token": SECRET})) + "\n").encode()]
        for data in cases:
            with self.subTest(size=len(data)):
                result = self.run_worker(data)
                events = [json.loads(line) for line in result.stdout.splitlines()]
                self.assertEqual(sum(e["event"] in {"result", "error"} for e in events), 1)
                self.assertEqual(events[-1]["event"], "error")
                self.assertNotIn(SECRET.encode(), result.stdout + result.stderr)
                self.assertNotIn(b"Traceback", result.stderr)

    def test_protocol_rejects_duplicates_boolean_nan_unknown(self):
        for change in [dict(protocol_version=True), dict(timeout_ms=True),
                       dict(timeout_ms=0), dict(extra="x")]:
            candidate = request()
            candidate.update(change)
            with self.assertRaises(WorkerError):
                decode_request((json.dumps(candidate) + "\n").encode())
        with self.assertRaises(WorkerError):
            decode_request(b'{"request_id":"a","request_id":"b"}\n')
        with self.assertRaises(WorkerError):
            decode_request(b'{"protocol_version":NaN}\n')

    def test_protocol_sound_commands_validation(self):
        for command in ("start_sound", "stop_sound"):
            with self.subTest(command=command):
                valid = request(command=command, device_id="tracker-123")
                self.assertEqual(decode_request((json.dumps(valid) + "\n").encode()), valid)
                for bad_extra in ({}, {"device_id": ""}, {"device_id": "x" * 1025}, {"device_id": 123}):
                    candidate = request(command=command, **bad_extra)
                    with self.assertRaises(WorkerError) as caught:
                        decode_request((json.dumps(candidate) + "\n").encode())
                    self.assertEqual(caught.exception.code, "protocol-error")
        with self.assertRaises(WorkerError) as caught:
            decode_request((json.dumps(request(command="ring_device", device_id="tracker-123")) + "\n").encode())
        self.assertEqual(caught.exception.code, "protocol-error")

    def test_actual_request_deadline_and_sigterm_cleanup(self):
        script = """
import time
from worker.adapter import GoogleAdapter
from worker.__main__ import main
GoogleAdapter.execute = lambda self: time.sleep(20)
GoogleAdapter.close = lambda self: self.emit('progress', payload={'stage':'cleaned-up'})
raise SystemExit(main())
"""
        short = request(timeout_ms=100)
        started = time.monotonic()
        result = subprocess.run([sys.executable, "-c", script], cwd=ROOT,
                                input=(json.dumps(short) + "\n").encode(),
                                capture_output=True, timeout=5)
        self.assertLess(time.monotonic() - started, 3)
        events = [json.loads(line) for line in result.stdout.splitlines()]
        self.assertEqual(events[-1]["code"], "timeout")
        self.assertEqual(events[-2]["payload"]["stage"], "cleaned-up")
        process = subprocess.Popen([sys.executable, "-c", script], cwd=ROOT,
                                   stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                   stderr=subprocess.PIPE)
        try:
            process.stdin.write((json.dumps(request()) + "\n").encode())
            process.stdin.flush()
            first = json.loads(process.stdout.readline())
            self.assertEqual(first["event"], "ready")
            time.sleep(0.1)
            process.send_signal(signal.SIGTERM)
            process.stdin.close()
            process.stdin = None
            output, stderr = process.communicate(timeout=5)
            self.assertNotEqual(process.returncode, 0)
            self.assertEqual(json.loads(output.splitlines()[-1])["code"], "timeout")
        finally:
            if process.poll() is None:
                process.kill()
                process.wait(timeout=3)

    def test_large_third_party_diagnostics_never_escape(self):
        script = """
import sys
from worker.adapter import GoogleAdapter
from worker.__main__ import main
def execute(self):
    print('PLANTED_SECRET_DO_NOT_LOG' * 100000, file=sys.stderr)
    print('PLANTED_SECRET_DO_NOT_LOG' * 100000)
    return {'status':'ok'}
GoogleAdapter.execute = execute
raise SystemExit(main())
"""
        result = subprocess.run([sys.executable, "-c", script], cwd=ROOT,
                                input=(json.dumps(request()) + "\n").encode(),
                                capture_output=True, timeout=10)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertNotIn(SECRET.encode(), result.stdout + result.stderr)
        self.assertEqual(result.stderr, b"")

    def test_runtime_credential_refresh_uses_only_secret_event(self):
        script = """
from worker.adapter import GoogleAdapter
from worker.__main__ import main
def execute(self):
    self.cache.set_cached_value('aas_token','PLANTED_SECRET_DO_NOT_LOG')
    return {'status':'ok'}
GoogleAdapter.execute = execute
raise SystemExit(main())
"""
        result = subprocess.run([sys.executable, "-c", script], cwd=ROOT,
                                input=(json.dumps(request()) + "\n").encode(),
                                capture_output=True, timeout=10)
        events = [json.loads(line) for line in result.stdout.splitlines()]
        self.assertEqual([event["event"] for event in events], ["ready", "credential_update", "result"])
        self.assertEqual(events[1]["credential_bundle"]["aas_token"], SECRET)
        self.assertNotIn(SECRET.encode(), result.stderr)

    def test_emitter_credential_update_is_explicit(self):
        output = io.StringIO()
        emitter = Emitter(output, "id")
        emitter.emit("credential_update", credential_bundle=bundle())
        emitter.emit("result", payload={})
        emitter.emit("error", code="internal-error")
        events = [json.loads(line) for line in output.getvalue().splitlines()]
        self.assertEqual(len(events), 2)
        self.assertEqual(events[0]["credential_bundle"]["aas_token"], SECRET)


class AdapterTests(unittest.TestCase):
    def setUp(self):
        self.events = []
        self.adapter = GoogleAdapter(request("list_devices", credential_bundle=bundle()),
                                     lambda event, **fields: self.events.append((event, fields)),
                                     time.monotonic() + 10)

    def tearDown(self):
        self.adapter.close()

    def test_cache_never_accesses_plaintext_files(self):
        _, _, cache = load_upstream()
        with patch("builtins.open", side_effect=AssertionError("Disk access forbidden")):
            cache.set_cached_value("owner_key", OWNER.hex())
            self.assertEqual(cache.get_cached_value("owner_key"), OWNER.hex())
            snapshot = cache.memory_snapshot()
            snapshot["aas_token"] = "changed"
            self.assertEqual(cache.get_cached_value("aas_token"), SECRET)
        self.assertEqual(self.events[-1][0], "credential_update")

    def test_import_completeness(self):
        validate_bundle(bundle())
        for path in ("username", "aas_token", "fcm_credentials", "owner_key"):
            candidate = bundle()
            del candidate[path]
            with self.assertRaises(WorkerError):
                validate_bundle(candidate)
        candidate = bundle()
        candidate["fcm_credentials"]["keys"]["private"] = SECRET
        with self.assertRaises(WorkerError):
            validate_bundle(candidate)
        candidate = bundle()
        candidate["fcm_credentials"]["keys"]["public"] = "invalid"
        with self.assertRaises(WorkerError):
            validate_bundle(candidate)

    def test_actual_discovery_request_and_no_tracker_mutation(self):
        import requests
        response = Mock(status_code=200, content=device_list().SerializeToString())
        with patch.object(self.adapter, "oauth", return_value=SECRET), patch.object(requests, "post", return_value=response) as post:
            result = self.adapter.list_devices()
        self.assertEqual(result["devices"], [{"id": "synthetic-tracker", "name": "合成 Tracker", "network": "google"}])
        _, proto, _ = load_upstream()
        query = proto.DevicesListRequest.FromString(post.call_args.kwargs["data"])
        self.assertEqual(query.deviceListRequestPayload.type, proto.SPOT_DEVICE)
        self.assertLessEqual(post.call_args.kwargs["timeout"], 10)

    def test_real_oauth_encoding_session_timeout_and_auth_error(self):
        import gpsoauth
        import requests
        original = gpsoauth._perform_auth_request
        session = Mock()
        session.__enter__ = Mock(return_value=session)
        session.__exit__ = Mock(return_value=False)
        session.post.return_value = Mock(status_code=200, text="Auth=synthetic-scoped-token\n")
        with patch.object(requests, "Session", return_value=session):
            self.assertEqual(self.adapter.oauth(), "synthetic-scoped-token")
        self.assertIs(gpsoauth._perform_auth_request, original)
        self.assertEqual(session.post.call_args.kwargs["data"]["Email"], "planted@example.invalid")
        self.assertGreater(session.post.call_args.kwargs["timeout"], 0)
        session.post.return_value.text = "Error=BadAuthentication\n"
        with patch.object(requests, "Session", return_value=session), self.assertRaises(WorkerError) as caught:
            self.adapter.oauth()
        self.assertEqual(caught.exception.code, "authentication-required")

    def test_real_crypto_formats_semantic_and_zero_coordinate(self):
        for mode in ("gcm", "cbc", "foreign"):
            with self.subTest(mode=mode):
                result = normalize_update(update(mode), "synthetic-tracker", OWNER)
                self.assertEqual(result["rejected_count"], 0)
                self.assertEqual(result["sightings"][0]["latitude"], 0)
                self.assertEqual(result["sightings"][0]["provider_timestamp_ms"], 1732120000123)
                self.assertEqual(result["sightings"][1]["kind"], "semantic")
                self.assertNotIn("latitude", result["sightings"][1])
                self.assertNotIn("report_id", result["sightings"][0])

    def test_corrupt_ciphertext_is_rejected_without_dumping_keys(self):
        fixture = update()
        reports = fixture.deviceMetadata.information.locationInformation.reports.recentLocationAndNetworkLocations
        reports.networkLocations[0].geoLocation.encryptedReport.encryptedLocation = b"corrupt"
        result = normalize_update(fixture, "synthetic-tracker", OWNER)
        self.assertEqual(result["rejected_count"], 1)
        self.assertEqual(len(result["sightings"]), 1)
        del reports.networkLocations[1]
        del reports.networkLocationTimestamps[1]
        with self.assertRaises(WorkerError) as error:
            normalize_update(fixture, "synthetic-tracker", OWNER)
        self.assertEqual(str(error.exception), "decryption-error")

    def test_absent_timestamps_and_empty_results(self):
        fixture = update()
        reports = fixture.deviceMetadata.information.locationInformation.reports.recentLocationAndNetworkLocations
        del reports.networkLocationTimestamps[:]
        result = normalize_update(fixture, "synthetic-tracker", OWNER)
        self.assertEqual(result["sightings"][0]["timestamp_provenance"], "unknown")
        self.assertNotIn("provider_timestamp_ms", result["sightings"][0])
        _, proto, _ = load_upstream()
        self.assertEqual(normalize_update(proto.DeviceUpdate(), "id", OWNER),
                         {"sightings": [], "rejected_count": 0})

    def test_owner_key_real_spot_request_and_refresh(self):
        from cryptography.hazmat.primitives.ciphers.aead import AESGCM
        import httpx
        from SpotApi.grpc_parser import GrpcParser
        common, proto, cache = load_upstream()
        candidate = bundle()
        del candidate["owner_key"]
        candidate["shared_key"] = OWNER.hex()
        cache.configure_memory_store(candidate, lambda value: self.events.append(("refresh", value)))
        eid = proto.GetEidInfoForE2eeDevicesResponse()
        iv = bytes(range(12))
        eid.encryptedOwnerKeyAndMetadata.encryptedOwnerKey = iv + AESGCM(OWNER).encrypt(iv, OWNER, None)
        client = Mock()
        client.__enter__ = Mock(return_value=client)
        client.__exit__ = Mock(return_value=False)
        client.post.return_value = Mock(status_code=200, headers={},
                                        content=GrpcParser.construct_grpc(eid.SerializeToString()))
        with patch.object(self.adapter, "oauth", return_value=SECRET), patch.object(httpx, "Client", return_value=client):
            self.assertEqual(self.adapter.owner_key(), OWNER)
        encoded = client.post.call_args.kwargs["content"]
        query = common.GetEidInfoForE2eeDevicesRequest.FromString(GrpcParser.extract_grpc_payload(encoded))
        self.assertEqual(query.ownerKeyVersion, -1)
        self.assertTrue(query.hasOwnerKeyVersion)
        self.assertEqual(cache.get_cached_value("owner_key"), OWNER.hex())

    def test_poll_correlates_device_and_uuid_after_registration(self):
        self.adapter.request["device_id"] = "synthetic-tracker"
        tracker = Mock()
        callback_holder = {}
        tracker.start.side_effect = lambda callback: callback_holder.update(callback=callback) or "registration"
        sent = []
        def nova(scope, encoded):
            _, proto, _ = load_upstream()
            action = proto.ExecuteActionRequest.FromString(encoded)
            sent.append(action)
            fixture = update()
            fixture.fcmMetadata.requestUuid = "wrong"
            callback_holder["callback"](fixture.SerializeToString().hex())
            fixture.fcmMetadata.requestUuid = action.requestMetadata.requestUuid
            fixture.deviceMetadata.identifierInformation.canonicIds.canonicId[0].id = "wrong-device"
            callback_holder["callback"](fixture.SerializeToString().hex())
            fixture.deviceMetadata.identifierInformation.canonicIds.canonicId[0].id = "synthetic-tracker"
            callback_holder["callback"](fixture.SerializeToString().hex())
            return b""
        with patch.object(self.adapter, "list_devices", return_value={"devices": [{"id": "synthetic-tracker"}]}), patch("worker.adapter.FCMTransport", return_value=tracker), patch.object(self.adapter, "nova", side_effect=nova):
            result = self.adapter.poll()
        self.assertEqual(len(result["sightings"]), 2)
        _, proto, _ = load_upstream()
        self.assertEqual(len(sent), 1)
        self.assertEqual(sent[0].action.locateTracker.contributorType, proto.FMDN_ALL_LOCATIONS)
        self.assertEqual(sent[0].action.locateTracker.lastHighTrafficEnablingTime.seconds, 1732120060)
        tracker.start.assert_called_once()
        self.adapter.close()
        tracker.close.assert_called()

    def test_poll_falls_back_to_current_location_when_trail_is_empty(self):
        self.adapter.request["device_id"] = "synthetic-tracker"
        tracker = Mock()
        callback_holder = {}
        tracker.start.side_effect = lambda callback: callback_holder.update(callback=callback) or "registration"
        sent = []
        def nova(scope, encoded):
            _, proto, _ = load_upstream()
            action = proto.ExecuteActionRequest.FromString(encoded)
            sent.append(action)
            if len(sent) == 1:
                # Trail response: no location information at all.
                response = proto.DeviceUpdate()
                response.deviceMetadata.CopyFrom(device_list().deviceMetadata[0])
            else:
                # Current-location response.
                response = update()
            response.fcmMetadata.requestUuid = action.requestMetadata.requestUuid
            callback_holder["callback"](response.SerializeToString().hex())
            return b""
        with patch.object(self.adapter, "list_devices", return_value={"devices": [{"id": "synthetic-tracker"}]}), patch("worker.adapter.FCMTransport", return_value=tracker), patch.object(self.adapter, "nova", side_effect=nova):
            result = self.adapter.poll()
        self.assertEqual(len(result["sightings"]), 2)
        _, proto, _ = load_upstream()
        self.assertEqual(len(sent), 2)
        self.assertEqual(sent[0].action.locateTracker.contributorType, proto.FMDN_ALL_LOCATIONS)
        self.assertEqual(sent[1].action.locateTracker.contributorType, proto.FMDN_HIGH_TRAFFIC)
        self.assertNotEqual(sent[0].requestMetadata.requestUuid, sent[1].requestMetadata.requestUuid)
        tracker.start.assert_called_once()
        self.adapter.close()
        tracker.close.assert_called()

    def test_poll_falls_back_to_current_location_when_trail_undecryptable(self):
        self.adapter.request["device_id"] = "synthetic-tracker"
        tracker = Mock()
        callback_holder = {}
        tracker.start.side_effect = lambda callback: callback_holder.update(callback=callback) or "registration"
        sent = []
        def nova(scope, encoded):
            _, proto, _ = load_upstream()
            action = proto.ExecuteActionRequest.FromString(encoded)
            sent.append(action)
            if len(sent) == 1:
                # Trail response whose reports all fail decryption.
                response = update()
                reports = response.deviceMetadata.information.locationInformation.reports.recentLocationAndNetworkLocations
                reports.networkLocations[0].geoLocation.encryptedReport.encryptedLocation = b"corrupt"
                del reports.networkLocations[1]
                del reports.networkLocationTimestamps[1]
            else:
                response = update()
            response.fcmMetadata.requestUuid = action.requestMetadata.requestUuid
            callback_holder["callback"](response.SerializeToString().hex())
            return b""
        with patch.object(self.adapter, "list_devices", return_value={"devices": [{"id": "synthetic-tracker"}]}), patch("worker.adapter.FCMTransport", return_value=tracker), patch.object(self.adapter, "nova", side_effect=nova):
            result = self.adapter.poll()
        self.assertEqual(len(result["sightings"]), 2)
        _, proto, _ = load_upstream()
        self.assertEqual(len(sent), 2)
        self.assertEqual(sent[0].action.locateTracker.contributorType, proto.FMDN_ALL_LOCATIONS)
        self.assertEqual(sent[1].action.locateTracker.contributorType, proto.FMDN_HIGH_TRAFFIC)
        tracker.start.assert_called_once()
        self.adapter.close()
        tracker.close.assert_called()

    def test_http_categories(self):
        for status, code in ((401, "authentication-required"), (403, "authentication-required"),
                             (429, "rate-limited"), (503, "network-unavailable"), (400, "protocol-error")):
            with self.assertRaises(WorkerError) as error:
                check_http(Mock(status_code=status, headers={"Retry-After": "60"}))
            self.assertEqual(error.exception.code, code)
            if status == 429:
                self.assertEqual(error.exception.retry_after_ms, 60000)

    def test_fcm_actual_receiver_notification_and_owned_loop_cleanup(self):
        from Auth.fcm_receiver import FcmReceiver
        transport = FCMTransport(lambda: 2)
        pc = transport.receiver.pc
        async def checkin():
            return "registration"
        async def start():
            pc.stopping_lock = asyncio.Lock()
            pc.tasks = [asyncio.create_task(asyncio.sleep(100))]
        with patch.object(pc, "checkin_or_register", side_effect=checkin), patch.object(pc, "start", side_effect=start), patch.object(pc, "is_started", return_value=True):
            received = []
            self.assertEqual(transport.start(received.append), "registration")
            transport.receiver._on_notification(
                {"data": {"com.google.android.apps.adm.FCM_PAYLOAD": base64.b64encode(b"fixture").decode()}}, None, None)
            self.assertEqual(received, [b"fixture".hex()])
        transport.close()
        transport.close()
        self.assertFalse(transport.thread.is_alive())
        self.assertTrue(transport.loop.is_closed())
        self.assertEqual(transport.receiver.location_update_callbacks, [])

    def test_fcm_registration_deadline_cancels_and_closes_loop(self):
        transport = FCMTransport(lambda: 0.05)
        async def blocked_registration():
            await asyncio.sleep(100)
        try:
            with patch.object(transport.receiver.pc, "checkin_or_register", side_effect=blocked_registration):
                with self.assertRaises(WorkerError) as error:
                    transport.start(lambda value: None)
            self.assertEqual(error.exception.code, "timeout")
        finally:
            transport.close()
        self.assertFalse(transport.thread.is_alive())
        self.assertTrue(transport.loop.is_closed())

    def test_absent_accuracy_remains_unknown(self):
        fixture = update()
        reports = fixture.deviceMetadata.information.locationInformation.reports.recentLocationAndNetworkLocations
        reports.networkLocations[0].geoLocation.ClearField("accuracy")
        result = normalize_update(fixture, "synthetic-tracker", OWNER)
        self.assertIsNone(result["sightings"][0]["accuracy"])

    def test_diagnostic_sink_drops_all_sensitive_content(self):
        from worker.__main__ import DiagnosticSink, classify
        sink = DiagnosticSink()
        text = SECRET + " planted@example.invalid 12.3456"
        self.assertEqual(sink.write(text), len(text))
        self.assertEqual(classify(RuntimeError(SECRET)).code, "internal-error")

    def test_poll_falls_back_to_current_location_when_trail_times_out(self):
        self.adapter.request["device_id"] = "synthetic-tracker"
        tracker = Mock()
        callback_holder = {}
        tracker.start.side_effect = lambda callback: callback_holder.update(callback=callback) or "registration"
        sent = []

        def nova(scope, encoded):
            _, proto, _ = load_upstream()
            action = proto.ExecuteActionRequest.FromString(encoded)
            sent.append(action)
            if len(sent) == 2:
                response = update()
                response.fcmMetadata.requestUuid = action.requestMetadata.requestUuid
                callback_holder["callback"](response.SerializeToString().hex())
            return b""

        orig_deadline = self.adapter.deadline
        self.adapter.deadline = time.monotonic() + 25.0
        try:
            with patch.object(self.adapter, "list_devices", return_value={"devices": [{"id": "synthetic-tracker"}]}), \
                 patch("worker.adapter.FCMTransport", return_value=tracker), \
                 patch.object(self.adapter, "nova", side_effect=nova), \
                 patch.object(self.adapter, "_trail_wait_budget", return_value=0.05):
                result = self.adapter.poll()
        finally:
            self.adapter.deadline = orig_deadline
        _, proto, _ = load_upstream()
        self.assertEqual(len(result["sightings"]), 2)
        self.assertEqual(len(sent), 2)
        self.assertEqual(sent[0].action.locateTracker.contributorType, proto.FMDN_ALL_LOCATIONS)
        self.assertEqual(sent[1].action.locateTracker.contributorType, proto.FMDN_HIGH_TRAFFIC)

    def test_poll_reregisters_fcm_and_retries_current_when_initial_current_times_out(self):
        self.adapter.request["device_id"] = "synthetic-tracker"
        tracker = Mock()
        callback_holder = {}
        tracker.start.side_effect = lambda callback: callback_holder.update(callback=callback) or "stale-fcm-token"
        tracker.reregister.return_value = "fresh-fcm-token"
        sent = []

        def nova(scope, encoded):
            _, proto, _ = load_upstream()
            action = proto.ExecuteActionRequest.FromString(encoded)
            sent.append(action)
            if action.requestMetadata.gcmRegistrationId.id == "fresh-fcm-token":
                response = update()
                response.fcmMetadata.requestUuid = action.requestMetadata.requestUuid
                callback_holder["callback"](response.SerializeToString().hex())
            return b""

        orig_deadline = self.adapter.deadline
        self.adapter.deadline = time.monotonic() + 25.0
        try:
            with patch.object(self.adapter, "list_devices", return_value={"devices": [{"id": "synthetic-tracker"}]}), \
                 patch("worker.adapter.FCMTransport", return_value=tracker), \
                 patch.object(self.adapter, "nova", side_effect=nova), \
                 patch.object(self.adapter, "_trail_wait_budget", return_value=0.04), \
                 patch.object(self.adapter, "_current_wait_budget", return_value=0.04):
                result = self.adapter.poll()
        finally:
            self.adapter.deadline = orig_deadline
        self.assertEqual(len(result["sightings"]), 2)
        self.assertEqual(len(sent), 3)
        tracker.reregister.assert_called_once()
        self.assertEqual(sent[2].requestMetadata.gcmRegistrationId.id, "fresh-fcm-token")

    def test_poll_accepts_request_uuid_when_device_metadata_has_no_canonic_ids(self):
        self.adapter.request["device_id"] = "synthetic-tracker"
        tracker = Mock()
        callback_holder = {}
        tracker.start.side_effect = lambda callback: callback_holder.update(callback=callback) or "registration"

        def nova(scope, encoded):
            _, proto, _ = load_upstream()
            action = proto.ExecuteActionRequest.FromString(encoded)
            response = update()
            response.fcmMetadata.requestUuid = action.requestMetadata.requestUuid
            response.deviceMetadata.identifierInformation.Clear()
            callback_holder["callback"](response.SerializeToString().hex())
            return b""

        with patch.object(self.adapter, "list_devices", return_value={"devices": [{"id": "synthetic-tracker"}]}), \
             patch("worker.adapter.FCMTransport", return_value=tracker), \
             patch.object(self.adapter, "nova", side_effect=nova):
            result = self.adapter.poll()
        self.assertEqual(len(result["sightings"]), 2)

    def test_fcm_start_fails_fast_when_push_client_stops(self):
        from Auth.firebase_messaging.fcmpushclient import FcmPushClientRunState
        transport = FCMTransport(lambda: 5.0)
        pc = transport.receiver.pc
        async def checkin():
            return "registration"
        async def stopped_start():
            pc.run_state = FcmPushClientRunState.STOPPED
            pc.stopping_lock = asyncio.Lock()
            pc.tasks = []
        try:
            with patch.object(pc, "checkin_or_register", side_effect=checkin), \
                 patch.object(pc, "start", side_effect=stopped_start):
                started = time.monotonic()
                with self.assertRaises(WorkerError) as error:
                    transport.start(lambda _: None)
                self.assertEqual(error.exception.code, "network-unavailable")
                self.assertLess(time.monotonic() - started, 1.5)
        finally:
            transport.close()

    def test_fcm_binary_payload_does_not_raise_unbound_local_error(self):
        load_upstream()
        from Auth.firebase_messaging.fcmpushclient import FcmPushClient, FcmPushClientRunState, FcmRegisterConfig
        from Auth.firebase_messaging.proto.mcs_pb2 import DataMessageStanza
        received = []
        cfg = FcmRegisterConfig("p", "a", "k", "m", "com.google.android.apps.adm")
        creds = {"gcm": {"app_id": "com.google.android.apps.adm"}}
        pc = FcmPushClient(lambda val, pid, ctx: received.append(val), cfg, creds)
        msg = DataMessageStanza()
        msg.persistent_id = "1"
        msg.app_data.add(key="crypto-key", value="dh=x")
        msg.app_data.add(key="encryption", value="salt=y")
        msg.app_data.add(key="subtype", value="com.google.android.apps.adm")
        raw_binary = b"\xff\x00\xfe\x01"
        with patch.object(FcmPushClient, "_decrypt_raw_data", return_value=raw_binary):
            pc._handle_data_message(msg)
        self.assertEqual(received, [raw_binary])
        self.assertEqual(pc.sequential_error_counters, {})

    def test_fcm_reregister_forces_fresh_token_and_restarts_listener(self):
        load_upstream()
        from Auth.firebase_messaging.fcmregister import FcmRegister
        transport = FCMTransport(lambda: 5.0)
        pc = transport.receiver.pc
        pc.credentials = {"fcm": {"registration": {"token": "stale-token"}},
                          "gcm": {"android_id": "1", "security_token": "2"}}
        fresh_creds = {"fcm": {"registration": {"token": "fresh-token"}},
                       "gcm": {"android_id": "99", "security_token": "88"}}
        calls = []

        async def fake_stop():
            calls.append("stop")
            pc.run_state = pc.run_state.STOPPED

        async def fake_writer_close():
            calls.append("writer_close")

        async def fake_register(self_reg):
            calls.append("register")
            return fresh_creds

        async def fake_register_close(self_reg):
            calls.append("reg_close")

        async def fake_start():
            calls.append("start")
            pc.run_state = pc.run_state.STARTED
            pc.stopping_lock = asyncio.Lock()
            pc.tasks = [asyncio.create_task(asyncio.sleep(100))]

        try:
            with patch.object(pc, "stop", side_effect=fake_stop), \
                 patch.object(pc, "_do_writer_close", side_effect=fake_writer_close), \
                 patch.object(pc, "start", side_effect=fake_start), \
                 patch.object(FcmRegister, "register", new=fake_register), \
                 patch.object(FcmRegister, "close", new=fake_register_close):
                pc.stopping_lock = asyncio.Lock()
                token = transport.reregister()
            self.assertEqual(token, "fresh-token")
            self.assertEqual(transport.receiver.credentials, fresh_creds)
            self.assertEqual(pc.credentials, fresh_creds)
            self.assertEqual(calls, ["stop", "writer_close", "register", "reg_close", "start"])
            self.assertTrue(any(e[0] == "credential_update" for e in self.events))
        finally:
            transport.close()

    def test_fcm_listen_terminates_when_connect_with_retry_fails(self):
        load_upstream()
        from Auth.firebase_messaging.fcmpushclient import FcmPushClient, FcmPushClientRunState, FcmRegisterConfig
        cfg = FcmRegisterConfig("p", "a", "k", "m", "com.google.android.apps.adm")
        pc = FcmPushClient(lambda val, pid, ctx: None, cfg, {"gcm": {"app_id": "com.google.android.apps.adm"}})
        async def fail_connect():
            return False
        async def run():
            pc.do_listen = True
            with patch.object(pc, "_connect_with_retry", side_effect=fail_connect):
                await pc._listen()
        asyncio.run(run())
        self.assertEqual(pc.run_state, FcmPushClientRunState.STOPPING)
        self.assertFalse(pc.do_listen)

    def test_fcm_unpadded_webpush_headers_and_payload_decode_cleanly(self):
        load_upstream()
        from Auth.fcm_receiver import FcmReceiver
        from Auth.firebase_messaging.fcmpushclient import FcmPushClient, FcmRegisterConfig
        from Auth.firebase_messaging.proto.mcs_pb2 import DataMessageStanza
        received = []
        cfg = FcmRegisterConfig("p", "a", "k", "m", "com.google.android.apps.adm")
        creds = {
            "gcm": {"app_id": "com.google.android.apps.adm"},
            "keys": {"private": "AAAA", "secret": "AAAA"},
        }
        pc = FcmPushClient(lambda val, pid, ctx: received.append(val), cfg, creds)
        msg = DataMessageStanza()
        msg.persistent_id = "1"
        # Unpadded base64url strings (len % 4 != 0) + keyid prefix
        msg.app_data.add(key="crypto-key", value="keyid=p256dh;dh=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA")
        msg.app_data.add(key="encryption", value="salt=AAAAAAAAAAAAAAAAAAAAAA")
        msg.app_data.add(key="subtype", value="com.google.android.apps.adm")
        unpadded_fcm_payload = base64.b64encode(b"hello-tag").decode("ascii").rstrip("=")
        decrypted_json = json.dumps({"data": {"com.google.android.apps.adm.FCM_PAYLOAD": unpadded_fcm_payload}}).encode("utf-8")
        with patch("Auth.firebase_messaging.fcmpushclient.load_der_private_key", return_value="priv"), \
             patch("Auth.firebase_messaging.fcmpushclient.http_decrypt", return_value=decrypted_json):
            pc._handle_data_message(msg)
        self.assertEqual(len(received), 1)
        FcmReceiver._instance = None
        previous_instance = None
        try:
            receiver = FcmReceiver()
            hex_updates = []
            receiver.location_update_callbacks.append(hex_updates.append)
            receiver._on_notification(received[0], None, None)
            self.assertEqual(hex_updates, [b"hello-tag".hex()])
        finally:
            FcmReceiver._instance = previous_instance

    def test_unlock_url_and_web_auth_authenticate(self):
        from cryptography.hazmat.primitives.ciphers.aead import AESGCM
        import httpx
        from SpotApi.grpc_parser import GrpcParser

        url_adapter = GoogleAdapter(request("unlock_url"), lambda *a, **k: None, time.monotonic() + 10)
        try:
            url_result = url_adapter.execute()
            self.assertTrue(url_result["url"].startswith("https://accounts.google.com/encryption/unlock/android?kdi="))
        finally:
            url_adapter.close()

        vault_keys = json.dumps({"finder_hw": [{"epoch": 1, "key": {str(i): OWNER[i] for i in range(len(OWNER))}}]})
        web_req = request(
            "authenticate",
            credential_bundle={},
            web_auth={"oauth_token": "oauth-tok", "vault_keys": vault_keys, "username": ""},
        )
        events = []
        adapter = GoogleAdapter(web_req, lambda ev, **kw: events.append((ev, kw)), time.monotonic() + 15)
        _, proto, _ = load_upstream()
        eid_resp = proto.GetEidInfoForE2eeDevicesResponse()
        iv = bytes(range(12))
        eid_resp.encryptedOwnerKeyAndMetadata.encryptedOwnerKey = iv + AESGCM(OWNER).encrypt(iv, OWNER, None)
        client = Mock()
        client.__enter__ = Mock(return_value=client)
        client.__exit__ = Mock(return_value=False)
        client.post.return_value = Mock(status_code=200, headers={},
                                        content=GrpcParser.construct_grpc(eid_resp.SerializeToString()))

        def fake_register(transport_self):
            adapter.cache.set_cached_value("fcm_credentials", bundle()["fcm_credentials"])
            return "reg-token"

        try:
            with patch("worker.adapter.FCMTransport.register", fake_register), \
                 patch.object(adapter, "exchange_oauth_token", return_value={"Token": "aas-123", "Email": "user@example.invalid"}), \
                 patch.object(adapter, "oauth", return_value="spot-token"), \
                 patch.object(httpx, "Client", return_value=client):
                res = adapter.execute()
            self.assertEqual(res["status"], "authenticated")
            self.assertEqual(res["credential_storage"], "parent-local-encrypted")
            snapshot = adapter.cache.memory_snapshot()
            self.assertEqual(snapshot["username"], "user@example.invalid")
            self.assertEqual(snapshot["aas_token"], "aas-123")
            self.assertEqual(snapshot["shared_key"], OWNER.hex())
            self.assertEqual(snapshot["owner_key"], OWNER.hex())
        finally:
            adapter.close()

    def test_poll_sets_high_traffic_time_and_matches_empty_uuid_by_device_id(self):
        self.adapter.request["device_id"] = "synthetic-tracker"
        tracker = Mock()
        callback_holder = {}
        tracker.start.side_effect = lambda callback: callback_holder.update(callback=callback) or "registration"
        sent = []

        def nova(scope, encoded):
            _, proto, _ = load_upstream()
            action = proto.ExecuteActionRequest.FromString(encoded)
            sent.append(action)
            if len(sent) == 2:
                response = update()
                # Empty requestUuid, matched via deviceMetadata canonicId
                response.fcmMetadata.requestUuid = ""
                callback_holder["callback"](response.SerializeToString().hex())
            return b""

        orig_deadline = self.adapter.deadline
        self.adapter.deadline = time.monotonic() + 25.0
        try:
            with patch.object(self.adapter, "list_devices", return_value={"devices": [{"id": "synthetic-tracker"}]}), \
                 patch("worker.adapter.FCMTransport", return_value=tracker), \
                 patch.object(self.adapter, "nova", side_effect=nova), \
                 patch.object(self.adapter, "_trail_wait_budget", return_value=0.04), \
                 patch.object(self.adapter, "_current_wait_budget", return_value=0.04):
                result = self.adapter.poll()
        finally:
            self.adapter.deadline = orig_deadline
        self.assertEqual(len(result["sightings"]), 2)
        self.assertEqual(len(sent), 2)
        self.assertGreater(sent[1].action.locateTracker.lastHighTrafficEnablingTime.seconds, 0)

    def test_poll_rejects_empty_uuid_when_metadata_ids_empty(self):
        self.adapter.request["device_id"] = "synthetic-tracker"
        tracker = Mock()
        callback_holder = {}
        tracker.start.side_effect = lambda callback: callback_holder.update(callback=callback) or "registration"

        def nova(scope, encoded):
            response = update()
            response.fcmMetadata.requestUuid = ""
            response.deviceMetadata.identifierInformation.Clear()
            callback_holder["callback"](response.SerializeToString().hex())
            return b""

        orig_deadline = self.adapter.deadline
        self.adapter.deadline = time.monotonic() + 5.0
        try:
            with patch.object(self.adapter, "list_devices", return_value={"devices": [{"id": "synthetic-tracker"}]}), \
                 patch("worker.adapter.FCMTransport", return_value=tracker), \
                 patch.object(self.adapter, "nova", side_effect=nova), \
                 patch.object(self.adapter, "_trail_wait_budget", return_value=0.04), \
                 patch.object(self.adapter, "_current_wait_budget", return_value=0.04):
                with self.assertRaises(WorkerError) as error:
                    self.adapter.poll()
        finally:
            self.adapter.deadline = orig_deadline
        self.assertEqual(error.exception.code, "timeout")
        tracker.reregister.assert_not_called()

    def test_poll_ignores_delayed_empty_uuid_reply_during_fallback(self):
        self.adapter.request["device_id"] = "synthetic-tracker"
        tracker = Mock()
        callback_holder = {}
        tracker.start.side_effect = lambda callback: callback_holder.update(callback=callback) or "registration"
        sent = []
        timers = []

        def nova(scope, encoded):
            _, proto, _ = load_upstream()
            action = proto.ExecuteActionRequest.FromString(encoded)
            sent.append(action)
            if len(sent) == 2:
                # 1) Delayed empty-UUID reply without reports (must be ignored)
                empty_reply = proto.DeviceUpdate()
                empty_reply.deviceMetadata.CopyFrom(device_list().deviceMetadata[0])
                empty_reply.fcmMetadata.requestUuid = ""
                callback_holder["callback"](empty_reply.SerializeToString().hex())

                # 2) Delayed empty-UUID reply with stale reports (must not end wait early)
                stale_reply = update()
                stale_reply.fcmMetadata.requestUuid = ""
                reports = stale_reply.deviceMetadata.information.locationInformation.reports.recentLocationAndNetworkLocations
                del reports.networkLocations[1]
                del reports.networkLocationTimestamps[1]
                callback_holder["callback"](stale_reply.SerializeToString().hex())

                # 3) Real exact-UUID current-location reply arrives shortly afterward
                real_reply = update()
                real_reply.fcmMetadata.requestUuid = action.requestMetadata.requestUuid
                timer = threading.Timer(
                    0.05,
                    lambda: callback_holder["callback"](real_reply.SerializeToString().hex()),
                )
                timers.append(timer)
                timer.start()
            return b""

        orig_deadline = self.adapter.deadline
        self.adapter.deadline = time.monotonic() + 5.0
        try:
            with patch.object(self.adapter, "list_devices", return_value={"devices": [{"id": "synthetic-tracker"}]}), \
                 patch("worker.adapter.FCMTransport", return_value=tracker), \
                 patch.object(self.adapter, "nova", side_effect=nova), \
                 patch.object(self.adapter, "_trail_wait_budget", return_value=0.04), \
                 patch.object(self.adapter, "_current_wait_budget", return_value=0.5):
                result = self.adapter.poll()
        finally:
            for timer in timers:
                timer.join(timeout=1)
            self.adapter.deadline = orig_deadline
        self.assertEqual(len(sent), 2)
        self.assertEqual(len(result["sightings"]), 2)

    def test_poll_preserves_trail_decryption_error_on_fallback_timeout(self):
        self.adapter.request["device_id"] = "synthetic-tracker"
        tracker = Mock()
        callback_holder = {}
        tracker.start.side_effect = lambda callback: callback_holder.update(callback=callback) or "registration"
        sent = []

        def nova(scope, encoded):
            _, proto, _ = load_upstream()
            action = proto.ExecuteActionRequest.FromString(encoded)
            sent.append(action)
            if len(sent) == 1:
                response = update()
                reports = response.deviceMetadata.information.locationInformation.reports.recentLocationAndNetworkLocations
                reports.networkLocations[0].geoLocation.encryptedReport.encryptedLocation = b"corrupt"
                del reports.networkLocations[1]
                del reports.networkLocationTimestamps[1]
                response.fcmMetadata.requestUuid = action.requestMetadata.requestUuid
                callback_holder["callback"](response.SerializeToString().hex())
            return b""

        orig_deadline = self.adapter.deadline
        self.adapter.deadline = time.monotonic() + 5.0
        try:
            with patch.object(self.adapter, "list_devices", return_value={"devices": [{"id": "synthetic-tracker"}]}), \
                 patch("worker.adapter.FCMTransport", return_value=tracker), \
                 patch.object(self.adapter, "nova", side_effect=nova), \
                 patch.object(self.adapter, "_trail_wait_budget", return_value=0.05), \
                 patch.object(self.adapter, "_current_wait_budget", return_value=0.05):
                with self.assertRaises(WorkerError) as error:
                    self.adapter.poll()
        finally:
            self.adapter.deadline = orig_deadline
        self.assertEqual(error.exception.code, "decryption-error")
        tracker.reregister.assert_not_called()

    def test_response_parser_multi_epoch_skips_malformed_and_bad_length(self):
        load_upstream()
        from KeyBackup.response_parser import get_fmdn_shared_key
        key_epoch_1 = bytes([1] * 32)
        key_epoch_3 = bytes([3] * 32)
        payload = json.dumps({
            "finder_hw": [
                {"epoch": 1, "key": list(key_epoch_1)},
                {"epoch": 9, "key": {"0": 1, "2": 3}},  # missing index 1
                {"epoch": 8, "key": [2] * 15},  # invalid AES key length
                {"epoch": 3, "key": {str(i): byte for i, byte in enumerate(key_epoch_3)}},
                {"key": [4] * 32},  # no epoch
            ]
        })
        self.assertEqual(bytes(get_fmdn_shared_key(payload)), key_epoch_3)

        only_bad = json.dumps({"finder_hw": [{"epoch": 1, "key": [1] * 10}]})
        with self.assertRaises(Exception):
            get_fmdn_shared_key(only_bad)

    def test_unlock_url_encodes_plus_slash_equals(self):
        import urllib.parse
        load_upstream()
        from KeyBackup import shared_key_request
        with patch.object(shared_key_request, "generate_random_uuid", return_value="fixed-session-id"):
            with patch.object(shared_key_request.binascii, "b2a_base64", return_value=b"ab+cd/ef=="):
                url = shared_key_request.get_security_domain_request_url()
        query = url.split("?kdi=", 1)[1]
        self.assertEqual(query, "ab%2Bcd%2Fef%3D%3D")
        self.assertEqual(urllib.parse.unquote(query), "ab+cd/ef==")

    def test_extract_geo_accuracy_presence(self):
        from worker.adapter import _extract_geo_accuracy_presence
        _, proto, _ = load_upstream()
        fixture = update()
        reports = fixture.deviceMetadata.information.locationInformation.reports.recentLocationAndNetworkLocations
        reports.networkLocations[0].geoLocation.accuracy = 12.5
        reports.recentLocation.CopyFrom(reports.networkLocations[0])
        network_present, recent_present = _extract_geo_accuracy_presence(fixture.SerializeToString())
        self.assertEqual(network_present, [True, False])
        self.assertTrue(recent_present)

        # Also verify explicit zero float32 (tag=3, wire_type=5) encoded on the wire is detected.
        reports.networkLocations[0].geoLocation.ClearField("accuracy")
        reports.recentLocation.geoLocation.ClearField("accuracy")
        geo_bytes = reports.networkLocations[0].geoLocation.SerializeToString() + b"\x1d\x00\x00\x00\x00"
        loc_bytes = b"\x52" + bytes([len(geo_bytes)]) + geo_bytes
        recent_bytes = b"\x0a" + bytes([len(loc_bytes)]) + loc_bytes
        reports_bytes = b"\x22" + bytes([len(recent_bytes)]) + recent_bytes
        loc_info_bytes = b"\x1a" + bytes([len(reports_bytes)]) + reports_bytes
        dev_info_bytes = b"\x12" + bytes([len(loc_info_bytes)]) + loc_info_bytes
        dev_meta_bytes = b"\x22" + bytes([len(dev_info_bytes)]) + dev_info_bytes
        raw_zero = b"\x1a" + bytes([len(dev_meta_bytes)]) + dev_meta_bytes
        self.assertEqual(_extract_geo_accuracy_presence(raw_zero), ([], True))

        network_absent, recent_absent = _extract_geo_accuracy_presence(fixture.SerializeToString())
        self.assertEqual(network_absent, [False, False])
        self.assertFalse(recent_absent)
        self.assertEqual(_extract_geo_accuracy_presence(b""), ([], False))

    def test_validate_bundle_int64_whitespace_fid_and_owner_without_shared(self):
        # android_id must fit in protobuf int64 (< 2^63)
        overflow_id = bundle()
        overflow_id["fcm_credentials"]["gcm"]["android_id"] = str(2 ** 63)
        with self.assertRaises(WorkerError):
            validate_bundle(overflow_id)

        # security_token is protobuf fixed64 (< 2^64)
        high_bit_token = bundle()
        high_bit_token["fcm_credentials"]["gcm"]["security_token"] = str(2 ** 63)
        validate_bundle(high_bit_token)
        overflow_token = bundle()
        overflow_token["fcm_credentials"]["gcm"]["security_token"] = str(2 ** 64)
        with self.assertRaises(WorkerError):
            validate_bundle(overflow_token)

        # Whitespace inside hex keys is rejected
        for key in ("owner_key", "shared_key"):
            candidate = bundle()
            candidate[key] = " ".join(OWNER.hex()[i:i + 2] for i in range(0, len(OWNER.hex()), 2))
            with self.assertRaises(WorkerError):
                validate_bundle(candidate)

        # Invalid fid when present is rejected
        bad_fid = bundle()
        bad_fid["fcm_credentials"]["fcm"]["installation"]["fid"] = "   "
        with self.assertRaises(WorkerError):
            validate_bundle(bad_fid)

        # owner_key without shared_key matches existing KeychainCredentialStore & fixtures contract
        owner_only = bundle()
        owner_only.pop("shared_key", None)
        validate_bundle(owner_only)

    def test_owner_key_version_default_zero_mismatch_logging(self):
        fixture = update()
        reports = fixture.deviceMetadata.information.locationInformation.reports.recentLocationAndNetworkLocations
        reports.networkLocations[0].geoLocation.encryptedReport.encryptedLocation = b"corrupt"
        del reports.networkLocations[1]
        del reports.networkLocationTimestamps[1]
        fixture.deviceMetadata.information.deviceRegistration.encryptedUserSecrets.ownerKeyVersion = 0
        wrong_owner = bytes([0xAA] * 32)
        with self.assertLogs("worker.adapter", level="WARNING") as logs:
            with self.assertRaises(WorkerError) as caught:
                normalize_update(fixture, "synthetic-tracker", wrong_owner, owner_key_version=1)
        self.assertEqual(caught.exception.code, "decryption-error")
        self.assertEqual(getattr(caught.exception, "detail", None), "owner-key-version-mismatch")
        self.assertTrue(any("cached=1 tracker=0" in msg for msg in logs.output))

    def test_exchange_oauth_token_omits_blank_email(self):
        import requests
        session = Mock()
        session.__enter__ = Mock(return_value=session)
        session.__exit__ = Mock(return_value=False)
        session.post.return_value = Mock(status_code=200, text="Token=aas-123\nEmail=user@example.invalid\n")
        with patch.object(requests, "Session", return_value=session):
            exchanged = self.adapter.exchange_oauth_token("   ", "oauth-tok", "123456")
        self.assertEqual(exchanged["Token"], "aas-123")
        self.assertNotIn("Email", session.post.call_args.kwargs["data"])

    def test_authenticate_rolls_back_credentials_when_owner_key_fails(self):
        vault_keys = json.dumps({"finder_hw": [{"epoch": 1, "key": list(OWNER)}]})
        web_req = request(
            "authenticate",
            credential_bundle={},
            web_auth={"oauth_token": "oauth-tok", "vault_keys": vault_keys, "username": ""},
        )
        events = []
        adapter = GoogleAdapter(web_req, lambda ev, **kw: events.append((ev, kw)), time.monotonic() + 15)

        def fake_register(transport_self):
            adapter.cache.set_cached_value("fcm_credentials", bundle()["fcm_credentials"])
            return "reg-token"

        try:
            with patch("worker.adapter.FCMTransport.register", fake_register), \
                 patch.object(adapter, "exchange_oauth_token", return_value={"Token": "aas-123", "Email": "user@example.invalid"}), \
                 patch.object(adapter, "oauth", return_value="spot-token"), \
                 patch.object(adapter, "owner_key", side_effect=WorkerError("decryption-error")):
                with self.assertRaises(WorkerError) as caught:
                    adapter.execute()
            self.assertEqual(caught.exception.code, "decryption-error")
            self.assertFalse(any(ev == "credential_update" for ev, _ in events))
            self.assertEqual(adapter.cache.memory_snapshot(), {})
        finally:
            adapter.close()

    def test_emitter_defers_signal_without_deadlock_or_torn_json(self):
        output = io.StringIO()
        emitter = Emitter(output, "req-1")
        original_write = output.write

        def write_with_signal(chunk):
            self.assertTrue(emitter.defer_signal())
            return original_write(chunk)

        output.write = write_with_signal
        with self.assertRaises(WorkerError) as caught:
            emitter.emit("progress", payload={"stage": "mid-write"})
        self.assertEqual(caught.exception.code, "timeout")
        parsed = json.loads(output.getvalue())
        self.assertEqual(parsed["event"], "progress")
        self.assertEqual(parsed["payload"]["stage"], "mid-write")
        self.assertFalse(emitter.lock.locked())

    def test_fcmregister_failure_fid_and_fractional_expires_in(self):
        load_upstream()
        from Auth.firebase_messaging.fcmregister import FcmRegister, FcmRegisterConfig, _parse_expires_in
        self.assertAlmostEqual(_parse_expires_in("604800.5s"), 604800.5)
        self.assertAlmostEqual(_parse_expires_in("3600s"), 3600.0)

        cfg = FcmRegisterConfig("p", "a", "k", "m")
        reg = FcmRegister(cfg)
        captured_fid = {}

        class FakeResp:
            def __init__(self, status, body):
                self.status = status
                self._body = body

            async def __aenter__(self):
                return self

            async def __aexit__(self, *args):
                return False

            async def json(self):
                return self._body

            async def text(self):
                return json.dumps(self._body)

        class FakeSession:
            def post(self, url, headers=None, data=None, timeout=None):
                payload = json.loads(data)
                captured_fid["value"] = payload["fid"]
                return FakeResp(200, {
                    "authToken": {"token": "tok", "expiresIn": "604800.25s"},
                    "refreshToken": "ref",
                    "fid": payload["fid"],
                })

        async def run():
            reg._local_session = FakeSession()
            install = await reg.fcm_install()
            self.assertTrue(captured_fid["value"])
            self.assertEqual(len(captured_fid["value"]), 23)
            self.assertNotIn("=", captured_fid["value"])
            self.assertNotIn("+", captured_fid["value"])
            self.assertNotIn("/", captured_fid["value"])
            self.assertAlmostEqual(install["expires_in"], 604800.25)
            with patch.object(reg, "fcm_register", return_value=None):
                self.assertIsNone(await reg.fcm_install_and_register({"token": "t"}, {}))

        asyncio.run(run())

    def test_fcmpushclient_caps_frame_size_and_survives_malformed_push_and_login_error(self):
        load_upstream()
        from Auth.firebase_messaging.fcmpushclient import (
            FcmPushClient,
            FcmPushClientRunState,
            FcmRegisterConfig,
            MAX_MCS_MESSAGE_BYTES,
        )
        from Auth.firebase_messaging.proto.mcs_pb2 import DataMessageStanza, LoginResponse

        cfg = FcmRegisterConfig("p", "a", "k", "m", "com.google.android.apps.adm")
        pc = FcmPushClient(lambda *a: None, cfg, {"gcm": {"app_id": "com.google.android.apps.adm"}})
        pc.first_message = False
        async def run():
            oversized = bytes([8]) + FcmPushClient._encode_varint32(MAX_MCS_MESSAGE_BYTES + 1)
            reader = asyncio.StreamReader()
            reader.feed_data(oversized)
            pc.reader = reader
            with self.assertRaises(ConnectionError):
                await pc._receive_msg()

            msg = DataMessageStanza(persistent_id="bad-1")
            with patch.object(pc, "_handle_data_message", side_effect=RuntimeError("bad push")), \
                 patch.object(pc, "_send_selective_ack") as ack:
                await pc._handle_message(msg)
                ack.assert_awaited_once_with("bad-1")

            ok_login = LoginResponse()
            await pc._handle_message(ok_login)
            self.assertEqual(pc.run_state, FcmPushClientRunState.STARTED)

            err_login = LoginResponse()
            err_login.error.code = 401
            with patch.object(pc, "_reset") as reset:
                await pc._handle_message(err_login)
                reset.assert_awaited_once()

        asyncio.run(run())

    def test_fcm_receiver_ignores_invalid_or_empty_base64_and_no_stdout_leak(self):
        load_upstream()
        from Auth.fcm_receiver import FcmReceiver
        prev = FcmReceiver._instance
        FcmReceiver._instance = None
        try:
            receiver = FcmReceiver()
            received = []
            receiver.location_update_callbacks.append(received.append)
            buf = io.StringIO()
            with patch("sys.stdout", buf):
                for bad in ("", "   ", "!!!", "!-_!", 123, "a-b+c"):
                    receiver._on_notification(
                        {"data": {"com.google.android.apps.adm.FCM_PAYLOAD": bad}},
                        None,
                        None,
                    )
                receiver._on_credentials_updated(bundle()["fcm_credentials"])
            self.assertEqual(received, [])
            self.assertEqual(buf.getvalue(), "")
        finally:
            FcmReceiver._instance = prev

    def test_sound_commands_with_ack_and_protobuf_fields(self):
        _, proto, _ = load_upstream()
        for command, expected_field, expected_stage in (
            ("start_sound", "startSound", "sound-requested"),
            ("stop_sound", "stopSound", "stop-sound-requested"),
        ):
            with self.subTest(command=command):
                events = []
                adapter = GoogleAdapter(
                    request(command, credential_bundle=bundle(), device_id="synthetic-tracker"),
                    lambda event, **fields: events.append((event, fields)),
                    time.monotonic() + 10,
                )
                tracker = Mock()
                callback_holder = {}
                tracker.start.side_effect = (
                    lambda callback: callback_holder.update(callback=callback) or "registration"
                )
                sent = []

                def nova(scope, encoded):
                    self.assertEqual(scope, "nbe_execute_action")
                    action = proto.ExecuteActionRequest.FromString(encoded)
                    sent.append(action)
                    wrong_uuid = proto.DeviceUpdate()
                    wrong_uuid.fcmMetadata.requestUuid = "00000000-0000-0000-0000-000000000000"
                    callback_holder["callback"](wrong_uuid.SerializeToString().hex())
                    wrong_device = proto.DeviceUpdate()
                    wrong_device.fcmMetadata.requestUuid = action.requestMetadata.requestUuid
                    wrong_device.deviceMetadata.CopyFrom(device_list().deviceMetadata[0])
                    wrong_device.deviceMetadata.identifierInformation.canonicIds.canonicId[0].id = "other-tracker"
                    callback_holder["callback"](wrong_device.SerializeToString().hex())
                    ack = proto.DeviceUpdate()
                    ack.fcmMetadata.requestUuid = action.requestMetadata.requestUuid
                    ack.deviceMetadata.CopyFrom(device_list().deviceMetadata[0])
                    callback_holder["callback"](ack.SerializeToString().hex())
                    return b""

                try:
                    with patch.object(adapter, "list_devices", return_value={"devices": [{"id": "synthetic-tracker"}]}), \
                         patch("worker.adapter.FCMTransport", return_value=tracker), \
                         patch.object(adapter, "nova", side_effect=nova):
                        result = adapter.execute()
                finally:
                    adapter.close()

                self.assertEqual(result, {"status": "sent", "action": command, "acknowledged": True})
                stages = [fields["payload"]["stage"] for ev, fields in events if ev == "progress"]
                self.assertEqual(stages, ["fcm-connecting", expected_stage])
                self.assertEqual(len(sent), 1)
                other_field = "stopSound" if expected_field == "startSound" else "startSound"
                self.assertTrue(sent[0].action.HasField(expected_field))
                self.assertFalse(sent[0].action.HasField(other_field))
                self.assertEqual(
                    getattr(sent[0].action, expected_field).component,
                    proto.DeviceComponent.DEVICE_COMPONENT_UNSPECIFIED,
                )
                tracker.close.assert_called_once()

    def test_sound_command_without_ack_returns_unacknowledged_and_closes(self):
        events = []
        adapter = GoogleAdapter(
            request("start_sound", credential_bundle=bundle(), device_id="synthetic-tracker"),
            lambda event, **fields: events.append((event, fields)),
            time.monotonic() + 0.15,
        )
        tracker = Mock()
        tracker.start.return_value = "registration"
        try:
            with patch.object(adapter, "list_devices", return_value={"devices": [{"id": "synthetic-tracker"}]}), \
                 patch("worker.adapter.FCMTransport", return_value=tracker), \
                 patch.object(adapter, "nova", return_value=b""):
                result = adapter.play_sound(True)
        finally:
            adapter.close()
        self.assertEqual(result, {"status": "sent", "action": "start_sound", "acknowledged": False})
        stages = [fields["payload"]["stage"] for ev, fields in events if ev == "progress"]
        self.assertEqual(stages, ["fcm-connecting", "sound-requested"])
        tracker.close.assert_called_once()

    def test_sound_command_rejects_unsupported_device(self):
        adapter = GoogleAdapter(
            request("start_sound", credential_bundle=bundle(), device_id="missing-tracker"),
            lambda event, **fields: None,
            time.monotonic() + 10,
        )
        try:
            with patch.object(adapter, "list_devices", return_value={"devices": [{"id": "synthetic-tracker"}]}), \
                 patch("worker.adapter.FCMTransport") as transport_cls:
                with self.assertRaises(WorkerError) as caught:
                    adapter.play_sound(True)
        finally:
            adapter.close()
        self.assertEqual(caught.exception.code, "unsupported-device")
        transport_cls.assert_not_called()

    def test_sound_command_maps_http_429_and_closes_fcm(self):
        import requests
        adapter = GoogleAdapter(
            request("stop_sound", credential_bundle=bundle(), device_id="synthetic-tracker"),
            lambda event, **fields: None,
            time.monotonic() + 10,
        )
        tracker = Mock()
        tracker.start.return_value = "registration"
        rate_limited = Mock(status_code=429, headers={"retry-after": " 60 "}, content=b"")
        try:
            with patch.object(adapter, "list_devices", return_value={"devices": [{"id": "synthetic-tracker"}]}), \
                 patch("worker.adapter.FCMTransport", return_value=tracker), \
                 patch.object(adapter, "oauth", return_value=SECRET), \
                 patch.object(requests, "post", return_value=rate_limited):
                with self.assertRaises(WorkerError) as caught:
                    adapter.play_sound(False)
        finally:
            adapter.close()
        self.assertEqual(caught.exception.code, "rate-limited")
        self.assertEqual(caught.exception.retry_after_ms, 60000)
        tracker.close.assert_called_once()

    def test_authenticate_web_hardening(self):
        # Blank oauth_token fails before FCM registration
        blank_req = request(
            "authenticate",
            credential_bundle={},
            web_auth={"oauth_token": "   ", "vault_keys": json.dumps({"finder_hw": [{"epoch": 1, "key": list(OWNER)}]})},
        )
        adapter = GoogleAdapter(blank_req, lambda *a, **k: None, time.monotonic() + 10)
        try:
            with patch("worker.adapter.FCMTransport") as transport_cls:
                with self.assertRaises(WorkerError) as caught:
                    adapter.authenticate_web()
            self.assertEqual(caught.exception.code, "authentication-required")
            transport_cls.assert_not_called()
        finally:
            adapter.close()

        # Bad vault_keys fails fast with decryption-error before FCM registration
        bad_keys_req = request(
            "authenticate",
            credential_bundle={},
            web_auth={"oauth_token": "oauth-tok", "vault_keys": "{not-json"},
        )
        adapter = GoogleAdapter(bad_keys_req, lambda *a, **k: None, time.monotonic() + 10)
        try:
            with patch("worker.adapter.FCMTransport") as transport_cls:
                with self.assertRaises(WorkerError) as caught:
                    adapter.authenticate_web()
            self.assertEqual(caught.exception.code, "decryption-error")
            transport_cls.assert_not_called()
        finally:
            adapter.close()

        # Whitespace-only Email from exchange falls back to supplied username
        valid_keys = json.dumps({"finder_hw": [{"epoch": 1, "key": list(OWNER)}]})
        fallback_req = request(
            "authenticate",
            credential_bundle={},
            web_auth={"oauth_token": "oauth-tok", "vault_keys": valid_keys, "username": " fallback@example.invalid "},
        )
        adapter = GoogleAdapter(fallback_req, lambda *a, **k: None, time.monotonic() + 10)

        def fake_register(transport_self):
            adapter.cache.set_cached_value("fcm_credentials", bundle()["fcm_credentials"])
            return "reg-token"

        try:
            with patch("worker.adapter.FCMTransport.register", fake_register), \
                 patch.object(adapter, "exchange_oauth_token", return_value={"Token": "aas-123", "Email": "   "}):
                adapter.authenticate_web()
            self.assertEqual(adapter.cache.get_cached_value("username"), "fallback@example.invalid")
        finally:
            adapter.close()


def _wire_field_fixed64(field_number, fmt, value):
    import struct
    return bytes([(field_number << 3) | 1]) + struct.pack(fmt, value)


def _wire_field_fixed32(field_number, fmt, value):
    import struct
    return bytes([(field_number << 3) | 5]) + struct.pack(fmt, value)


def _build_phone_location_envelope(
    key,
    *,
    latitude=37.7749,
    longitude=-122.4194,
    accuracy=12.5,
    include_accuracy=True,
    include_lat=True,
    include_lon=True,
    include_position=True,
    seconds=1732120000,
    nanos=456_000_000,
    include_time=True,
    iv=None,
    override_iv=None,
    override_ciphertext=None,
):
    from cryptography.hazmat.primitives import padding
    from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes

    pos_bytes = b""
    if include_lat:
        pos_bytes += _wire_field_fixed64(1, "<d", latitude)
    if include_lon:
        pos_bytes += _wire_field_fixed64(2, "<d", longitude)
    plaintext = _encode_field_bytes(1, pos_bytes) if include_position else b""
    if include_accuracy:
        plaintext += _wire_field_fixed32(2, "<f", accuracy)

    actual_iv = bytes(range(16)) if iv is None else iv
    padder = padding.PKCS7(128).padder()
    padded = padder.update(plaintext) + padder.finalize()
    cipher = Cipher(algorithms.AES(key), modes.CBC(actual_iv))
    encryptor = cipher.encryptor()
    ciphertext = encryptor.update(padded) + encryptor.finalize()

    cipher_msg = _encode_field_bytes(
        1, ciphertext if override_ciphertext is None else override_ciphertext
    ) + _encode_field_bytes(
        2, actual_iv if override_iv is None else override_iv
    )
    envelope = _encode_field_bytes(2, cipher_msg)
    if include_time:
        time_msg = _encode_field_varint(1, seconds)
        if nanos is not None:
            time_msg += _encode_field_varint(2, nanos)
        envelope += _encode_field_bytes(4, time_msg)
    return envelope


def _build_phone_device_update(android_id, request_uuid="", envelopes=()):
    phone_info = _encode_field_varint(1, android_id) if android_id is not None else b""
    for envelope in envelopes:
        phone_info += _encode_field_bytes(36, envelope)
    ident_info = _encode_field_bytes(1, phone_info) + _encode_field_varint(2, 1)
    dev_metadata = _encode_field_bytes(1, ident_info)
    fcm_metadata = _encode_field_str(2, request_uuid) if request_uuid else b""
    return _encode_field_bytes(1, fcm_metadata) + _encode_field_bytes(3, dev_metadata)


class AndroidPhoneTrackingTests(unittest.TestCase):
    def setUp(self):
        self.events = []
        self.adapter = GoogleAdapter(
            request("list_devices", credential_bundle=bundle()),
            lambda event, **fields: self.events.append((event, fields)),
            time.monotonic() + 10,
        )

    def tearDown(self):
        self.adapter.close()

    def test_list_devices_returns_spot_trackers_and_android_phones(self):
        import requests
        _, proto, _ = load_upstream()
        android_id = 5123456789012345678
        spot_meta = device_list().deviceMetadata[0].SerializeToString()

        phone_info = _encode_field_varint(1, android_id)
        phone_ident = _encode_field_bytes(1, phone_info) + _encode_field_varint(2, proto.IDENTIFIER_ANDROID)
        phone_meta = _encode_field_bytes(1, phone_ident) + _encode_field_str(5, "Pixel Test")

        unnamed_phone_info = _encode_field_varint(1, android_id + 1)
        unnamed_ident = _encode_field_bytes(1, unnamed_phone_info) + _encode_field_varint(2, proto.IDENTIFIER_ANDROID)
        unnamed_meta = _encode_field_bytes(1, unnamed_ident)

        # Fallback phone without android_id uses phoneInformation.canonicIds.
        fallback_canonic = _encode_field_bytes(1, _encode_field_str(1, "fallback-phone-cid"))
        fallback_phone_info = _encode_field_bytes(2, fallback_canonic)
        fallback_ident = _encode_field_bytes(1, fallback_phone_info) + _encode_field_varint(2, proto.IDENTIFIER_ANDROID)
        fallback_meta = _encode_field_bytes(1, fallback_ident) + _encode_field_str(5, "Fallback Phone")

        # Duplicate android_id must be deduplicated.
        raw_list = (
            _encode_field_bytes(2, spot_meta)
            + _encode_field_bytes(2, phone_meta)
            + _encode_field_bytes(2, phone_meta)
            + _encode_field_bytes(2, unnamed_meta)
            + _encode_field_bytes(2, fallback_meta)
        )
        response = Mock(status_code=200, content=raw_list)
        with patch.object(self.adapter, "oauth", return_value=SECRET), \
             patch.object(requests, "post", return_value=response) as post:
            result = self.adapter.list_devices()

        query = proto.DevicesListRequest.FromString(post.call_args.kwargs["data"])
        self.assertEqual(query.deviceListRequestPayload.type, proto.SPOT_DEVICE)
        self.assertEqual(
            result["devices"],
            [
                {"id": "synthetic-tracker", "name": "合成 Tracker", "network": "google"},
                {"id": f"phone:{android_id}", "name": "Pixel Test", "network": "google", "kind": "phone"},
                {"id": f"phone:{android_id + 1}", "name": "Android Phone", "network": "google", "kind": "phone"},
                {"id": "fallback-phone-cid", "name": "Fallback Phone", "network": "google", "kind": "phone"},
            ],
        )

    def test_build_phone_action_request_safety_lock_and_exact_wire_bytes(self):
        self.assertEqual(ALLOWED_PHONE_ACTIONS, frozenset({1, 4, 5}))
        android_id = 9876543210123456789
        locate_key = bytes(range(16, 32))
        req_uuid = "11111111-2222-3333-4444-555555555555"
        client_uuid = "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"
        fcm_token = "fcm-tok-1"

        expected_scope = _encode_field_bytes(1, _encode_field_varint(1, android_id)) + _encode_field_varint(2, 1)
        expected_meta = (
            _encode_field_varint(1, 1)
            + _encode_field_str(2, req_uuid)
            + _encode_field_str(3, client_uuid)
            + _encode_field_bytes(4, _encode_field_str(1, fcm_token))
            + _encode_field_varint(6, 1)
        )
        for action, key_arg, expected_action in (
            (PhoneAction.RING, None, b"\x0a\x00"),
            (PhoneAction.LOCATE, locate_key, b"\x22\x12\x0a\x10" + locate_key),
            (PhoneAction.STOP_RING, None, b"\x2a\x00"),
        ):
            with self.subTest(action=action):
                raw = build_phone_action_request(
                    android_id,
                    int(action),
                    fcm_token,
                    request_uuid=req_uuid,
                    fmd_client_uuid=client_uuid,
                    locate_key=key_arg,
                )
                fields = list(_iter_wire_fields_strict(raw))
                self.assertEqual(fields, [(1, 2, expected_scope), (2, 2, expected_action), (3, 2, expected_meta)])

        # Reject every action outside {1, 4, 5}.
        for forbidden in (-1, 0, 2, 3, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 30, 31, 32, True, "1", None):
            with self.subTest(forbidden=forbidden):
                with self.assertRaises(ValueError):
                    build_phone_action_request(android_id, forbidden, fcm_token, locate_key=locate_key)

        # Reject bad android_ids.
        for bad_id in (0, -1, 2 ** 64, True, "123", None):
            with self.subTest(bad_id=bad_id):
                with self.assertRaises(ValueError):
                    build_phone_action_request(bad_id, PhoneAction.RING, fcm_token)

        # Reject bad or unexpected keys.
        for bad_key in (None, b"", b"\x00" * 15, b"\x00" * 17, bytearray(16), "00" * 16):
            with self.subTest(bad_key=bad_key):
                with self.assertRaises(ValueError):
                    build_phone_action_request(android_id, PhoneAction.LOCATE, fcm_token, locate_key=bad_key)
        for non_locate in (PhoneAction.RING, PhoneAction.STOP_RING):
            with self.assertRaises(ValueError):
                build_phone_action_request(android_id, non_locate, fcm_token, locate_key=locate_key)

    def test_decrypt_phone_location_round_trip_and_rejections(self):
        key = bytes(range(16))
        envelope = _build_phone_location_envelope(
            key,
            latitude=37.7749,
            longitude=-122.4194,
            accuracy=14.25,
            seconds=1732120000,
            nanos=456_789_000,
        )
        decoded = decrypt_phone_location(envelope, key)
        self.assertAlmostEqual(decoded["latitude"], 37.7749)
        self.assertAlmostEqual(decoded["longitude"], -122.4194)
        self.assertAlmostEqual(decoded["accuracy"], 14.25)
        self.assertEqual(decoded["provider_timestamp_ms"], 1732120000456)

        # Non-positive / NaN / Inf / absent accuracy normalize to None.
        for bad_acc in (0.0, -5.0, float("nan"), float("inf")):
            env = _build_phone_location_envelope(key, accuracy=bad_acc)
            self.assertIsNone(decrypt_phone_location(env, key)["accuracy"])
        self.assertIsNone(
            decrypt_phone_location(_build_phone_location_envelope(key, include_accuracy=False), key)["accuracy"]
        )

        # Reject wrong key and invalid key sizes.
        with self.assertRaises(ValueError):
            decrypt_phone_location(envelope, bytes([0xFF] * 16))
        for bad_key in (b"", b"\x00" * 15, b"\x00" * 17, b"\x00" * 32, "00" * 16):
            with self.assertRaises(ValueError):
                decrypt_phone_location(envelope, bad_key)

        # Reject bad IV lengths and invalid ciphertext lengths.
        for bad_iv in (b"", b"\x00" * 12, b"\x00" * 15, b"\x00" * 17):
            with self.assertRaises(ValueError):
                decrypt_phone_location(_build_phone_location_envelope(key, override_iv=bad_iv), key)
        for bad_ct in (b"", b"\x01" * 15):
            with self.assertRaises(ValueError):
                decrypt_phone_location(_build_phone_location_envelope(key, override_ciphertext=bad_ct), key)

        # Reject out-of-range coordinates, NaN/Inf, missing coords, missing/bad timestamps, trailing garbage.
        bad_envelopes = [
            _build_phone_location_envelope(key, latitude=90.1),
            _build_phone_location_envelope(key, latitude=-90.1),
            _build_phone_location_envelope(key, longitude=180.1),
            _build_phone_location_envelope(key, longitude=-180.1),
            _build_phone_location_envelope(key, latitude=float("nan")),
            _build_phone_location_envelope(key, longitude=float("inf")),
            _build_phone_location_envelope(key, include_position=False),
            _build_phone_location_envelope(key, include_lat=False),
            _build_phone_location_envelope(key, include_lon=False),
            _build_phone_location_envelope(key, include_time=False),
            _build_phone_location_envelope(key, seconds=0),
            _build_phone_location_envelope(key, nanos=1_000_000_000),
            envelope + b"\x0a",
        ]
        for idx, bad_env in enumerate(bad_envelopes):
            with self.subTest(case=idx):
                with self.assertRaises(ValueError):
                    decrypt_phone_location(bad_env, key)

    def test_poll_phone_requests_locate_and_decrypts_matching_push(self):
        android_id = 4242424242424242
        device_id = f"phone:{android_id}"
        self.adapter.request["device_id"] = device_id
        tracker = Mock()
        tracker.receiver.pc.run_state = None
        callback_holder = {}
        tracker.start.side_effect = (
            lambda callback: callback_holder.update(callback=callback) or "fcm-reg-token"
        )
        sent = []

        def nova(scope, encoded):
            self.assertEqual(scope, "nbe_execute_action")
            fields = dict((f, v) for f, _, v in _iter_wire_fields_strict(encoded))
            action_bytes = fields[2]
            self.assertTrue(action_bytes.startswith(b"\x22\x12\x0a\x10"))
            self.assertEqual(len(action_bytes), 20)
            locate_key = action_bytes[4:]
            meta_fields = dict((f, v) for f, _, v in _iter_wire_fields_strict(fields[3]))
            req_uuid = meta_fields[2].decode("utf-8")
            sent.append((fields[1], action_bytes, req_uuid))

            env = _build_phone_location_envelope(
                locate_key, latitude=48.8566, longitude=2.3522, accuracy=9.5, seconds=1732120010, nanos=250_000_000
            )
            # Wrong request UUID must be ignored.
            callback_holder["callback"](_build_phone_device_update(android_id, "wrong-uuid", [env]).hex())
            # Wrong android_id must be ignored.
            callback_holder["callback"](_build_phone_device_update(android_id + 1, req_uuid, [env]).hex())
            # Missing android_id must be ignored.
            callback_holder["callback"](_build_phone_device_update(None, req_uuid, [env]).hex())
            # Ack-only push with matching UUID/id must not end wait early.
            callback_holder["callback"](_build_phone_device_update(android_id, req_uuid, []).hex())
            # Matching push with encrypted envelope.
            callback_holder["callback"](_build_phone_device_update(android_id, req_uuid, [env]).hex())
            return b""

        with patch.object(self.adapter, "list_devices", return_value={"devices": [{"id": device_id, "kind": "phone"}]}), \
             patch("worker.adapter.FCMTransport", return_value=tracker), \
             patch.object(self.adapter, "nova", side_effect=nova):
            result = self.adapter.poll()

        self.assertEqual(len(sent), 1)
        self.assertEqual(
            sent[0][0],
            _encode_field_bytes(1, _encode_field_varint(1, android_id)) + _encode_field_varint(2, 1),
        )
        self.assertEqual(result["rejected_count"], 0)
        self.assertEqual(len(result["sightings"]), 1)
        sighting = result["sightings"][0]
        self.assertEqual(sighting["device_id"], device_id)
        self.assertEqual(sighting["kind"], "geographic")
        self.assertAlmostEqual(sighting["latitude"], 48.8566)
        self.assertAlmostEqual(sighting["longitude"], 2.3522)
        self.assertAlmostEqual(sighting["accuracy"], 9.5)
        self.assertEqual(sighting["provider_timestamp_ms"], 1732120010250)
        self.assertEqual(sighting["timestamp_provenance"], "provider")
        self.assertEqual(sighting["source"], "google-find-my")
        tracker.close.assert_called_once()

    def test_poll_phone_raises_decryption_error_on_corrupt_envelope(self):
        android_id = 4242424242424243
        device_id = f"phone:{android_id}"
        self.adapter.request["device_id"] = device_id
        tracker = Mock()
        tracker.receiver.pc.run_state = None
        callback_holder = {}
        tracker.start.side_effect = (
            lambda callback: callback_holder.update(callback=callback) or "fcm-reg-token"
        )

        def nova(scope, encoded):
            fields = dict((f, v) for f, _, v in _iter_wire_fields_strict(encoded))
            meta_fields = dict((f, v) for f, _, v in _iter_wire_fields_strict(fields[3]))
            req_uuid = meta_fields[2].decode("utf-8")
            bad_env = _build_phone_location_envelope(bytes([0xAA] * 16))
            callback_holder["callback"](_build_phone_device_update(android_id, req_uuid, [bad_env]).hex())
            return b""

        with patch.object(self.adapter, "list_devices", return_value={"devices": [{"id": device_id, "kind": "phone"}]}), \
             patch("worker.adapter.FCMTransport", return_value=tracker), \
             patch.object(self.adapter, "nova", side_effect=nova):
            with self.assertRaises(WorkerError) as caught:
                self.adapter.poll()
        self.assertEqual(caught.exception.code, "decryption-error")
        tracker.close.assert_called_once()

    def test_phone_sound_commands_send_exact_actions_and_ack(self):
        android_id = 135792468013579
        device_id = f"phone:{android_id}"
        for command, expected_action, expected_stage in (
            ("start_sound", b"\x0a\x00", "sound-requested"),
            ("stop_sound", b"\x2a\x00", "stop-sound-requested"),
        ):
            with self.subTest(command=command):
                events = []
                adapter = GoogleAdapter(
                    request(command, credential_bundle=bundle(), device_id=device_id),
                    lambda event, **fields: events.append((event, fields)),
                    time.monotonic() + 10,
                )
                tracker = Mock()
                callback_holder = {}
                tracker.start.side_effect = (
                    lambda callback: callback_holder.update(callback=callback) or "fcm-reg-token"
                )
                sent = []

                def nova(scope, encoded):
                    self.assertEqual(scope, "nbe_execute_action")
                    fields = dict((f, v) for f, _, v in _iter_wire_fields_strict(encoded))
                    sent.append(fields)
                    meta_fields = dict((f, v) for f, _, v in _iter_wire_fields_strict(fields[3]))
                    req_uuid = meta_fields[2].decode("utf-8")
                    # Wrong UUID and wrong android_id ignored.
                    callback_holder["callback"](_build_phone_device_update(android_id, "wrong-uuid").hex())
                    callback_holder["callback"](_build_phone_device_update(android_id + 1, req_uuid).hex())
                    callback_holder["callback"](_build_phone_device_update(android_id, req_uuid).hex())
                    return b""

                try:
                    with patch.object(adapter, "list_devices", return_value={"devices": [{"id": device_id, "kind": "phone"}]}), \
                         patch("worker.adapter.FCMTransport", return_value=tracker), \
                         patch.object(adapter, "nova", side_effect=nova):
                        result = adapter.execute()
                finally:
                    adapter.close()

                self.assertEqual(result, {"status": "sent", "action": command, "acknowledged": True})
                stages = [fields["payload"]["stage"] for ev, fields in events if ev == "progress"]
                self.assertEqual(stages, ["fcm-connecting", expected_stage])
                self.assertEqual(len(sent), 1)
                self.assertEqual(sent[0][2], expected_action)
                self.assertEqual(
                    sent[0][1],
                    _encode_field_bytes(1, _encode_field_varint(1, android_id)) + _encode_field_varint(2, 1),
                )
                tracker.close.assert_called_once()

    def test_phone_commands_reject_invalid_or_unlisted_phone_id(self):
        for bad_id in ("phone:00123", "phone:999999"):
            with self.subTest(bad_id=bad_id):
                adapter = GoogleAdapter(
                    request("start_sound", credential_bundle=bundle(), device_id=bad_id),
                    lambda event, **fields: None,
                    time.monotonic() + 10,
                )
                try:
                    with patch.object(adapter, "list_devices", return_value={"devices": [{"id": "phone:00123", "kind": "phone"}]}), \
                         patch("worker.adapter.FCMTransport") as transport_cls:
                        with self.assertRaises(WorkerError) as caught:
                            adapter.play_sound(True)
                        self.assertEqual(caught.exception.code, "unsupported-device")
                        with self.assertRaises(WorkerError) as caught_poll:
                            adapter.poll()
                        self.assertEqual(caught_poll.exception.code, "unsupported-device")
                        transport_cls.assert_not_called()
                finally:
                    adapter.close()


if __name__ == "__main__":
    unittest.main()
