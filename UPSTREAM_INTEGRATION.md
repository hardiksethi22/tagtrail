# GoogleFindMyTools integration

Canonical upstream: <https://github.com/leonboe1/GoogleFindMyTools>

Pinned full commit: `660be5395702ff7f1a6174f4ec4c865a57c7b527`.
The vendored checkout is retained under `vendor/GoogleFindMyTools`. Its original
[`LICENSE`](vendor/GoogleFindMyTools/LICENSE) is unchanged: GNU GPL version 3.
Original copyright headers are retained. Shipping a subprocess is not an
exemption from GPL obligations: distribute the vendored source, modifications,
worker source, build instructions and dependency lock alongside the release's
corresponding source. Review combined application distribution/license
obligations before publishing.

## Inspected source contracts

* `Auth/auth_flow.py`, `aas_token_retrieval.py`, `token_retrieval.py`,
  `username_provider.py`: EmbeddedSetup supplies `oauth_token` and
  `/encryption/unlock/android` invokes `window.mm.setVaultSharedKeys`; TagTrail's
  primary macOS sign-in uses a self-contained, non-persistent in-app `WKWebView`
  (`GoogleWebSignInView` → `web_auth`, no browser extension required), with
  `Auth/secrets.json` import (recommended for passkey accounts), experimental
  CDP (`worker/cdp_browser.py`), and ChromeDriver (`worker/browser.py`)
  available as fallbacks. `gpsoauth.exchange_token` produces the cached account
  master token; scoped Android OAuth exchanges are required. A generic access
  token is insufficient.
* `Auth/token_cache.py`: original CLI reads/writes `Auth/secrets.json`.
* `Auth/fcm_receiver.py` and `Auth/firebase_messaging/`: FCM credential/key
  material is cached; FCM must register/listen before the locate action. Original
  receiver creates two event loops, retries indefinitely, and does not join/
  close its owned listener loop. Push payloads require ECE decryption and
  `com.google.android.apps.adm.FCM_PAYLOAD` base64 decoding.
* `NovaApi/ListDevices/nbe_list_devices.py`, `NovaApi/nova_request.py`:
  SPOT DevicesListRequest protobuf, Android Nova endpoints and headers.
  Original human CLI includes prompts and custom tracker mutation; HTTP has no
  timeout and prints server error bodies.
* `NovaApi/ExecuteAction/LocateTracker/location_request.py`,
  `NovaApi/ExecuteAction/nbe_execute_action.py`: register FCM first, send action
  with UUID/registration/canonical tracker ID; correlate FCM UUID. Original
  request waits forever. TagTrail additionally correlates canonical device ID.
* `LocateTracker/decrypt_locations.py`, `ProtoDecoders/Common.proto`,
  `DeviceUpdate.proto`, generated `_pb2.py`: recent/network reports have parallel
  timestamps, semantic/geo variants and proto3 presence limitations. Original
  decryption prints results and may call `exit`, not return structured data.
* `KeyBackup/cloud_key_decryptor.py`, `shared_key_retrieval.py`,
  `shared_key_flow.py`, `response_parser.py`, Spot GetEidInfo/get_owner_key:
  shared vault key -> AES-GCM owner key -> AES-CBC (48-byte envelope) or AES-GCM
  (60-byte envelope) identity key. Owner keys/version resets can permanently
  prevent report decryption.
* `FMDNCrypto/foreign_tracker_cryptor.py`, `eid_generator.py`: SECP160r1
  ECDH/HKDF-SHA256/AES-EAX foreign reports; own reports use AES-GCM with
  SHA256(identity key); MCU trackers flip encrypted identity bits and use zero
  time offset. Unsupported/invalid cryptographic material fails closed.
* `chrome_driver.py`: original helper kills unrelated Chrome processes and
  falls back to headless operation. TagTrail **never invokes this helper**.

## Narrow upstream modifications

Minimal edits exist across three files:

### `Auth/token_cache.py` — opt-in memory backend

`configure_memory_store`, `memory_snapshot`, and an update callback introduce an
opt-in, thread-safe, deep-copying process-local backend. TagTrail enables it
before any upstream operation. `get_cached_value`/`set_cached_value` then bypass
all filesystem access, including master tokens, username, shared/owner key and
FCM state. Updates are secret-bearing NDJSON messages persisted by the parent
app's encrypted local credential store (`0600`, AES-256-GCM). Without opt-in,
upstream's standalone CLI behavior is unchanged.

### `Auth/firebase_messaging/fcmpushclient.py` — three crash/lifecycle fixes

`FcmPushClient._handle_data_message` previously assigned `decrypted_json` only
inside a `contextlib.suppress(json.JSONDecodeError, ValueError)` block, yet read
it afterwards. Any non-JSON FCM payload therefore raised `UnboundLocalError` and
killed the receive loop. The variable is now initialised to `None`, so binary
payloads are passed through as raw bytes instead of crashing.

`_reset_error_count` previously created a zeroed entry for any error type it was
asked to reset, so a connection that never errored still reported
`{ErrorType.NOTIFY: 0}`. It now only clears counters that already exist, which
keeps "no errors observed" distinguishable from "errors observed and cleared".

`_listen` previously returned without calling `self._terminate()` when initial
`_connect_with_retry()` returned `False` (unlike `_reset`, which already calls
`self._terminate()`). It now calls `self._terminate()` so `run_state` moves to
`STOPPING` instead of remaining `STARTING_CONNECTION`.

`FcmPushClient._decrypt_raw_data` previously called
`urlsafe_b64decode()` without `=` padding and parsed `crypto-key` / `encryption`
with fixed offsets (`[3:]` / `[5:]`), raising `binascii.Error: Incorrect padding`
or corrupting key material when RFC 8291 webpush headers omit base64 padding or
include parameters such as `keyid=...;dh=...`. `_extract_header_param` and
`_b64url_decode` now parse semicolon-delimited header fields and normalize padding.

### `Auth/fcm_receiver.py` — base64 padding tolerance

`FcmReceiver._on_notification` now pads `com.google.android.apps.adm.FCM_PAYLOAD`
strings (with URL-safe base64 fallback) before calling `b64decode`, preventing
silent payload rejection on unpadded FCM payloads.

These are localised bug fixes with no behavioural change on valid padded inputs;
none weaken cryptography or alter encrypted local credential storage.

Other adaptations live in `worker/adapter.py` and `worker/browser.py`, rather
than modifying broad upstream call graphs. They construct actual protobufs,
call actual Google endpoints, reuse upstream crypto/generated protobuf/FCM
code, return structured sightings, bound HTTP/FCM deadlines, stream non-secret
progress stages (`fcm-connecting`, `trail-requested`, `current-requested`,
`reregistering-fcm`, `push-received`, `decrypting`), and suppress raw
diagnostics. The FCM transport uses one owned asyncio loop and explicitly
closes sockets, registrations, tasks and thread. No console parsing is used.
The local helper supports native non-persistent `WKWebView` handoff (`unlock_url`
+ `web_auth`) as well as existing visible ChromeDriver without the unsafe
upstream process-killing helper.

## Runtime subset and lock

`worker/requirements.in` selects actual upstream runtime dependencies.
`worker/requirements.lock` locks the resolved complete transitive graph with
hashes, targeting project-local Python 3.12.11. Firmware, Frida owner-lookup,
and undetected-chromedriver auto-install facilities are excluded because the
worker does not invoke them. `psutil` adds creation-time-verified cleanup of
only owned browser processes. PyInstaller is an explicit build dependency.
No invented PyPI GoogleFindMyTools package is installed.

The final one-directory bundle includes required generated protobuf modules,
upstream license/proto definitions, Python runtime, crypto extensions, CA
certificates, and gpsoauth/urllib3 metadata required at import time.
See [`worker/README.md`](worker/README.md) for exact setup, protocol and test
commands. No credentials are placed in environment variables/command arguments.

## Proven and unproven behavior

Synthetic tests prove adapter/protobuf/crypto/FCM/transport behavior without a
Google account. A native arm64 bundle is import-tested after relocation with an
empty PATH and no source checkout in its working directory. Native deployment
targets are audited for macOS 14 eligibility, not a claim of macOS 14 execution.
The host Python 3.13.3 bundle was rejected because libpython's minimum OS was
26.3; the managed Python 3.12.11 bundle targets at most macOS 11.

No real Google account, Chrome login or FCM delivery was available for live
acceptance. FCM/Nova APIs are unofficial and may change. Poll returns the first
correctly correlated update, not proof of complete historical coverage.
No reports is not a fresh sighting; absent timestamps remain unknown. Imported
owner material may be obsolete after an E2EE reset. The browser setup's disk
artifacts and forced-termination limitations are explicitly documented; it is
not advertised as disk-free. x86_64, universal packaging, notarization and
actual macOS 14 runtime compatibility remain unverified.

## Request deadline and current-location fallback

A poll must fit inside the worker's 45-second command deadline. TagTrail divides
it rather than letting one request consume it all:

* history trail (`FMDN_ALL_LOCATIONS`, with `lastHighTrafficEnablingTime`
  1732120060): `min(15 s, remaining × 0.5)`;
* current location (`FMDN_HIGH_TRAFFIC`, also with `lastHighTrafficEnablingTime`
  1732120060): `min(8 s, remaining)`.

The trail is tried first and its reply accepted as soon as it carries usable
sightings. When it times out or decrypts to nothing, the adapter issues a
current-location request instead of returning an empty result, so a tracker with
no stored history still reports where it is now. If that request also times out,
the active push client is stopped, a fresh FCM registration is obtained via
`FcmRegister.register()`, the updated credentials are persisted, and the push
client is restarted before retrying once with the fresh token; a silently stale
registration otherwise drops pushes without any error.

One callback accepts every request UUID issued during the poll; replies match on
case-insensitive request UUID or, when the reply omits UUID metadata, on the
canonical device ID. Every wait recomputes the absolute deadline and exits early
if the push client stops, so a dead connection or slow trail cannot starve the
fallback.
