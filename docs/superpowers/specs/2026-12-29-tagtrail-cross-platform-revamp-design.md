# TagTrail Cross-Platform Revamp Design (macOS Native + Android APK)

**Date:** 2026-12-29
**Scope:** Complete visual & functional revamp of TagTrail across **macOS native (SwiftUI + AppKit + MapKit, SwiftPM-only)** and a new **standalone Android APK (Kotlin + Jetpack Compose + Material 3 + MapLibre)**, both strictly for **Google Find Hub trackers** (no phone-GPS logging).

## 1. Visual World: Calm Cartography (Shared Light & Dark Minimalist System)

Physical scene: checking a tracker's trail quickly at a desk (macOS) or on the move in daylight/evening (Android). Restraint, clarity, WCAG AA contrast across every surface, zero neon glows, zero purple/violet gradients, zero clutter.

| Token | Light | Dark | Role |
|---|---|---|---|
| `canvas` | `#F8F9FA` | `#0E1116` | Window / app background |
| `surface` | `#FFFFFF` | `#161B22` | Cards, panels, sheets, popovers |
| `surfaceSubtle` | `#F1F3F5` | `#1E252E` | Inputs, hover rows, pills |
| `border` | `#E2E6EA` | `#2A323D` | 1px / 1dp hairlines |
| `ink` | `#11161C` | `#F0F3F6` | Primary text |
| `inkSecondary` | `#4A5562` | `#A5B0BD` | Secondary labels (>= 7:1) |
| `inkMuted` | `#64707D` | `#828F9E` | Captions / hints (>= 4.8:1) |
| `accent` | `#0F766E` | `#2DD4BF` | Single brand accent, active trail, primary CTA |
| `onAccent` | `#FFFFFF` | `#072724` | Label on accent fill |
| `accentSoft` | `#E6F4F2` | `#132E2B` | Selection tint, active chip |
| `statusSuccess` | `#15803D` | `#4ADE80` | Fresh / connected dot |
| `statusWarning` | `#B45309` | `#FBBF24` | Cooldown / stale / warning |
| `statusError` | `#B91C1C` | `#F87171` | Auth required / error / destructive |

Typography: native SF Pro (macOS) / Roboto (Android), strict hierarchy via weight + size + leading, `tabular-nums` / `monospacedDigit()` for coordinates, timestamps, accuracy, and counts. One primary CTA per surface.

Motion: critically damped springs (`damping 1.0`, `response 0.28-0.35s`) and `150-220ms` ease-out transitions; zero `scale(0)` entrances; zero idle looping glow/blur animations; zero animation on keyboard actions; full Respect for Reduce Motion / Remove Animations.

## 2. Parallel Ownership & Shared Contracts

### macOS (`App/AppModel.swift` + `App/Views/*.swift`)
Additive `AppModel` contract shared by Core and UI:
- `enum MapStyleOption: String, CaseIterable, Identifiable { case standard, hybrid, imagery }`
- `var mapStyle: MapStyleOption` + `func setMapStyle(_ style: MapStyleOption)`
- `var isInspectorPresented: Bool` + `func toggleInspector()`
- `enum GeocodingStatus: Equatable { case idle, resolving, rateLimited, unavailable, failed(String) }` + `var geocodingStatus: GeocodingStatus`
- `var canPollNow: Bool`
- `func selectDeviceAndPoll(_ id: String)`
- Existing `AppModel` APIs stay source-compatible.
- `scripts/sdk-env.sh` pins `MacOSX26.5.sdk`; SwiftPM only (never `xcodebuild` or `xcrun mcpbridge`).

### Android (`android/`, package `com.tagtrail`)
Standalone pure-Kotlin Google Find Hub client (no Python/Chaquopy, no Google Maps API key):
- Package `com.tagtrail.core`: `AppModels.kt`, `TagTrailController.kt`, `SightingFingerprint.kt`, `Simplifier.kt`, `PollCoordinator.kt`, `CsvExporter.kt`, `Formatters.kt`.
- Package `com.tagtrail.findhub`: `ProtoWire.kt`, `FindHubProtos.kt`, `GpsOAuthClient.kt` (ALPN disabled + TLS session tickets enabled), `FcmRegisterClient.kt`, `McsPushClient.kt` (MCS v41 TCP `mtalk.google.com:5228`), `WebPushEce.kt` (draft `aesgcm`), `FindHubCrypto.kt` (owner AES-GCM, EIK 48B CBC / 60B GCM, MCU `003200` XOR `0xFF`, own AES-256-GCM, foreign SECP160r1 ECDH + `calculate_r` AES-256-ECB + HKDF-SHA256 + AES-256-EAX), `NovaClient.kt`, `SpotClient.kt`, `FindHubClient.kt`, `SecretsJsonImporter.kt`.
- Package `com.tagtrail.data`: `EncryptedCredentialStore.kt` (Android Keystore AES-256-GCM), `TagTrailDatabase.kt` (Room SQLite, isolated `demo.db` / `live.db`), `DemoProvider.kt`, `PollWorker.kt` (WorkManager), `TagTrailRepository.kt` (implements `TagTrailController`).
- Package `com.tagtrail.ui`: Material 3 adaptive shell (`NavigationBar` compact / `NavigationRail` expanded), `OnboardingScreen`, `GoogleSignInScreen` (WebView `EmbeddedSetup` + `/encryption/unlock/android` `window.mm` bridge with `DOCUMENT_START_SCRIPT`), `MapScreen` (MapLibre OSM/CARTO Positron light & Dark Matter dark + offline fallback + single Locate FAB), `HistoryScreen`, `TrackersScreen`, `SettingsScreen`, `SightingDetailSheet`, `SemanticPlaceDialog`.

## 3. Auth, Protocol & Location Logging Fixes
- Strip trailing `\n` and URL-encode `kdi=` parameter in `shared_key_request.py`.
- Pick highest `epoch` in `response_parser.py` and tolerate array or indexed-object `key`.
- Inject `window.mm` at document start in `worker/browser.py`, macOS `WKWebView`, and Android `WebView`; enforce `forMainFrameOnly`/origin validation.
- Make `authenticate_web()` atomic so partial credentials are never persisted on failure.
- Preserve `android_id` / bounded retries in FCM re-registration where possible, and handle gzip + proper `grpc-status` codes + `ownerKeyVersion` validation.
- Prevent empty-UUID misattribution during `poll()` fallback (`FMDN_ALL_LOCATIONS` -> `FMDN_HIGH_TRAFFIC` -> single FCM refresh retry).
- Isolate `PollCoordinator` and `addresses` per mode (Demo vs Live), await scheduler shutdown, guard `deleteHistory` against `nil` device ID, checkpoint/protect WAL permissions, fix `WorkerProcessClient` FileHandle close / PID reuse / Gate cancel races, use dedicated lightweight worker for `unlock_url`.

## 4. Verification Boundaries
- Local environment has Apple CLT Swift 6.4.4 (`MacOSX26.5.sdk` pinned), Python 3.12 (`worker/.venv`), OpenJDK 17, cached Gradle 8.13, Android SDK API 35 + `build-tools;35.0.0`.
- Automated verification covers: Python worker unit tests, `CoreChecks`, `AppServiceChecks`, `smoke-demo` / `self-test`, SwiftPM `TagTrail.app` bundle, Android JVM unit tests (with cross-platform golden vectors verified against `vendor/GoogleFindMyTools`), and real assembled `TagTrail-debug.apk`.
- Live Google Find Hub account credentials and physical Android hardware are not present here; live login and real-world FCM decryption remain ready for user verification (`live_account_verified: false`).
