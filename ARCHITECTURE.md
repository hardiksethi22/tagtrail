# TagTrail architecture

TagTrail records reports available from an unofficial Google Find Hub
integration across **macOS** and **Android**. It is not a continuous GPS
recorder, a guarantee of historical backfill, an Apple Find My client, or a
hosted web service.

## Repository layout

- `Sources/TagTrailCore/` — Shared macOS models, identity hashing, display
  grouping, and SQLite persistence (`Database.swift`).
- `App/` — Native macOS SwiftUI + AppKit application, `@Observable @MainActor
  AppModel`, services, and views.
- `worker/` — Isolated GPLv3 Python subprocess speaking NDJSON over private
  pipes around the pinned `vendor/GoogleFindMyTools` checkout.
- `android/` — Standalone pure-Kotlin Android app (Jetpack Compose, Material 3,
  MapLibre, Room, Android Keystore).
- `Casks/tagtrail.rb` & `scripts/update-homebrew-cask.py` — Homebrew Cask
  distribution and release SHA-256 updater.
- `website/` — Static GitHub Pages landing page with an offline synthetic demo.

## Ownership & persistence

On macOS, the native app owns all database writes through the `Database` actor
([`Sources/TagTrailCore/Database.swift`](Sources/TagTrailCore/Database.swift)).
The Python worker never opens SQLite. Migrations, sighting ingestion,
retention, geocode cache entries, and semantic place mappings execute in short
synchronous transactions inside SQLite WAL mode (three-second busy timeout,
foreign keys enabled, `0700` directory and `0600` database file).

On Android, Room SQLite ([`TagTrailDatabase.kt`](android/app/src/main/java/com/tagtrail/data/TagTrailDatabase.kt))
isolates `demo.db` and `live.db` behind `TagTrailRepository` and
`TagTrailController`.

## Observation identity and time

UTC epoch milliseconds are stored as signed 64-bit integers. A missing provider
timestamp remains null; display and retention fall back visibly to ingestion
time without pretending it is a physical detection time.

When an adapter provides a verified report identity, the fingerprint is the
SHA-256 of a JSON array containing local device identity, source, and provider
report identity. Otherwise, SHA-256 hashes sorted-key JSON containing device,
source, kind, timestamp, timestamp provenance, coordinates, altitude, accuracy,
and semantic label (omitting absent optionals, normalizing `-0.0` to `0.0`, no
spatial rounding). The first stored raw observation is preserved immutably.

## Credential boundary

- **macOS:** Uses an AES-256-GCM encrypted local credential store (`0600` file
  permissions inside the `0700` support directory) so ad-hoc signed builds do
  not trigger repeated macOS Keychain prompts. Credentials flow to the Python
  worker exclusively over private `stdin` pipes — never argv, environment
  variables, SQLite, logs, or network listeners.
- **Android:** [`EncryptedCredentialStore.kt`](android/app/src/main/java/com/tagtrail/data/EncryptedCredentialStore.kt)
  wraps the credential bundle with an Android Keystore AES-256-GCM master key
  in `noBackupFilesDir`, written atomically with `0600` permissions.

See [SECURITY.md](SECURITY.md) for the exact threat model and FileVault note.

## macOS interface layer (Calm Cartography)

Views under `App/Views/` observe one `@Observable @MainActor AppModel`
([`App/AppModel.swift`](App/AppModel.swift)) through the environment and hold
only ephemeral presentation state. They never open SQLite, credential storage,
or the worker directly.

[`TagTrailTheme.swift`](App/Views/TagTrailTheme.swift) implements the **Calm
Cartography** light/dark minimalist system: neutral `#F8F9FA` / `#0E1116`
canvases, `#FFFFFF` / `#161B22` surfaces, `#E2E6EA` / `#2A323D` hairlines, a
single `#0F766E` / `#2DD4BF` teal accent, WCAG AA contrast across every state,
`tabular-nums` / `monospacedDigit()` for coordinates and timestamps, and zero
idle looping glow/blur animations. Critically damped state transitions honor
Reduce Motion.

Interactive macOS capabilities wired through `AppModel`:

- **Play / Stop Sound:** Dispatches cloud start/stop sound relay commands to
  the worker for supported trackers, surfacing live playback state and errors in
  the workspace.
- **MovementDetector:** Compares newly ingested sighting coordinates against
  prior recorded locations per tracker, filtering noise with distance/accuracy
  checks and cooldown pacing so stationary jitter does not spam alerts.
- **NotificationService:** Delivers native macOS local user notifications when
  `MovementDetector` flags meaningful movement, honoring user preferences and
  permission state without triggering alerts in Demo Mode.
- **MapKit canvas & Inspector:** Supports `standard`, `hybrid`, and `imagery`
  map styles, safe annotation updates, smart device icons, collapsible sighting
  timeline/inspector (`1h`, `24h`, `7d`, `All`), search (`⌘F`), opt-in reverse
  geocoding, and raw CSV export (`⌘E`).

## Polling and the worker contract

[`PollCoordinator.swift`](App/Services/PollCoordinator.swift) serializes polls
and owns pacing: a 60-second per-account floor persisted as
`account.not_before_ms`, plus exponential backoff with jitter on failure and
distinct pause states for auth, credential, device, and rate-limit errors.

The worker ([`worker/adapter.py`](worker/adapter.py)) speaks NDJSON with live
`progress` stage events (`browser-authentication`, `exchanging-credentials`,
`unlocking-keys`, `fcm-connecting`, `trail-requested`, `current-requested`,
`reregistering-fcm`, `push-received`, `decrypting`).
For macOS authentication, `browser_helper.mode = "cdp"`
([`worker/cdp_browser.py`](worker/cdp_browser.py)) launches the user's installed
Chromium-family browser via loopback WebSocket CDP (`127.0.0.1`,
`trust_env=False`), capturing `oauth_token` cookies, DOM email hints, and
origin/frame-guarded `window.mm` vault keys without `chromedriver` or WebDriver
flags so native passkeys and Touch ID work. Legacy `mode = "chromedriver"`
(`worker/browser.py`) and non-persistent `WKWebView` (`web_auth`) remain
available as fallbacks. Each `poll` runs within a 45-second deadline (300 s for
`authenticate`): the history trail (`FMDN_ALL_LOCATIONS`) gets `min(15 s,
remaining × 0.5)`, current location (`FMDN_HIGH_TRAFFIC`) gets `min(8 s,
remaining)`, and a timed-out current-location request retries once after
re-registering FCM. Replies are matched by request UUID with canonical device
ID verification to prevent cross-tracker misattribution.

## Android architecture overview

The Android app (`com.tagtrail`) is a standalone pure-Kotlin implementation
requiring no embedded Python runtime or Google Maps API key:

- **`com.tagtrail.core`:** Domain models, `SightingFingerprint`, `Simplifier`,
  `PollCoordinator`, `CsvExporter`, and `TagTrailController`.
- **`com.tagtrail.findhub`:** Wire-level protobuf codec (`ProtoWire.kt`,
  `FindHubProtos.kt`), `GpsOAuthClient` (ALPN disabled, TLS session tickets
  enabled), `FcmRegisterClient`, `McsPushClient` (MCS v41 over TCP
  `mtalk.google.com:5228`), `WebPushEce` (draft `aesgcm`), `FindHubCrypto`
  (owner AES-GCM, EIK 48B CBC / 60B GCM, MCU `003200` XOR `0xFF`, own
  AES-256-GCM, foreign SECP160r1 ECDH + HKDF-SHA256 + AES-256-EAX),
  `NovaClient`, `SpotClient`, [`FindHubClient.kt`](android/app/src/main/java/com/tagtrail/findhub/FindHubClient.kt),
  and `SecretsJsonImporter`.
- **`com.tagtrail.data`:** `EncryptedCredentialStore`, `TagTrailDatabase`
  (Room), `DemoProvider`, `PollWorker` (WorkManager), `GeocodingService`,
  `ConnectivityMonitor`, and `TagTrailRepository`.
- **`com.tagtrail.ui`:** Adaptive Material 3 shell ([`TagTrailAppShell.kt`](android/app/src/main/java/com/tagtrail/ui/shell/TagTrailAppShell.kt))
  switching between `NavigationBar` and `NavigationRail`, MapLibre map screen
  (light Positron / dark Dark Matter tiles with offline fallback), onboarding,
  WebView Google Sign-In (`DOCUMENT_START_SCRIPT` bridge), history, trackers,
  and settings.

## Raw versus displayed evidence

All valid unique observations remain intact in SQLite/Room. Simplification
groups only consecutive geographic records with known accuracy within 30
minutes using Haversine distance (`6,371,000 m` radius) and threshold
`max(10, min(50, max(accuracyA, accuracyB)))` meters. Unknown accuracy prevents
grouping. Polyline segments break at semantic reports or gaps over 60 minutes;
connectors reflect observation order, not traveled roads or dwell time.

## Modes and distribution

Demo and live data use isolated databases and credential namespaces. Demo
fixtures are relative to an injected clock and never trigger Google requests or
reverse geocoding. Distributed macOS apps bundle a PyInstaller one-directory
worker inside `TagTrail.app` with no shell wrapper or external Python needed.
