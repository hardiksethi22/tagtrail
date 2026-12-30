# Verification Report

This report records only verified execution output and explicitly separates unverified environments and live provider paths.

## 1. Environment & Toolchain

- **Local verification host:** Apple Silicon (`arm64`) macOS with Apple Command Line Tools (`/Library/Developer/CommandLineTools`, full Xcode not installed), `MacOSX26.5.sdk` pinned via `scripts/sdk-env.sh`.
- **Bundle version:** `0.2.0` (`CFBundleVersion` `2`), minimum deployment target macOS `14.0`.

## 2. Automated Test & Build Results

### Project generation & build
- `make project && make build`: generated `TagTrail.xcodeproj` cleanly and built `.build/TagTrail.app` (release) and `.build/TagTrail-Dev.app` (debug) cleanly (`exit 0`, zero compiler warnings in TagTrail source files).

### `make test` (`scripts/test-all.sh`)
`XCTest` is unavailable under standalone Command Line Tools (`note: XCTest is unavailable in this toolchain; running CoreChecks instead. XCTest has not passed.`), so the portable runners executed:
- **`CoreChecks`:** `PASS core database/validity/identity/display/CSV/settings/geocode/mapping/retention`
  - Benchmark: `PERFORMANCE 10000 ingestion=0.906089209 seconds indexed100=0.000824542 seconds`
- **`scripts/test-app-services.sh` (`AppServiceChecks`):** `PASS TagTrail AppServiceChecks: 28 service tests`, including all prior 26 tests plus:
  - `web_auth` and `unlock_url` NDJSON contract validation + live `progress` stage callback streaming via `WorkerProcessClient.request(..., onProgress:)`
  - `AppModel` per-device latest sighting & label summaries (`deviceLatestSightings`, `deviceLatestLabels`), poll stage label formatting (`stageDescription`), and initial reverse-geocoding opt-in persistence (`setInitialGeocodingPreference`)
- **Native binary smoke harness (`scripts/smoke_app.py`):**
  - `PASS TagTrail self-test`
  - `PASS TagTrail smoke-demo`
- **Python worker suite (`scripts/test-worker.sh`):**
  - `Ran 41 tests in 11.005s` — `OK` (`test_browser.py`, `test_packaging.py`, `test_worker.py`).
  - Covers current-location fallback (`FMDN_HIGH_TRAFFIC` with `lastHighTrafficEnablingTime` populated), empty/mixed-case `requestUuid` fallback matching on canonical `device_id`, stale FCM re-registration (`FcmRegister.register()`), early `await_response()` exit when `FcmPushClient` stops, `unlock_url` + `web_auth` in-memory OAuth exchange, and live `progress` stage emissions.
  - Covers vendored FCM fixes: unpadded RFC 8291 webpush `crypto-key`/`encryption` header extraction + base64url padding in `fcmpushclient.py`, unpadded base64/urlsafe fallback on `FCM_PAYLOAD` in `fcm_receiver.py`, binary non-JSON payload handling without `UnboundLocalError`, existing-key-only `_reset_error_count`, and `_listen()` calling `_terminate()`.

### Standalone Packaging & Release Assets (`make package && make smoke-packaged && make release-assets`)
- **Mach-O deployment target check (`scripts/check-macos-minimum.py`):** `Verified 59 Mach-O files require no newer than macOS 14.0.`
- **App bundle contents:** Ad-hoc signed `dist/TagTrail-arm64/TagTrail.app` including `Contents/Resources/TagTrail.icns`.
- **Relocated bundle smoke (`scripts/smoke-packaged.sh`):**
  - `PASS relocated worker doctor: {'status': 'ok', 'protocol_version': 1, 'upstream_commit': '660be5395702ff7f1a6174f4ec4c865a57c7b527', 'python': '3.12.16', 'cryptography': '50.0.2', 'protobuf': '6.33.6', 'live_account_verified': False}`
  - `PASS empty credential bundle rejected as authentication-required`
  - `PASS TagTrail self-test`
  - `PASS TagTrail smoke-demo`
  - `PASS app launch ps` (isolated `HOME`, `-TagTrail.demoMode YES`)
  - `PASS relocated app path with spaces`
- **Generated distribution artifacts (`dist/`):**
  - `TagTrail-0.2.0-macos-arm64.dmg` (SHA-256 `8cce5d7e8f931a92bfbf205701b5fa4312417487cc3d2dbb86699ee17b64590b`)
  - `TagTrail-0.2.0-macos-arm64.zip` (SHA-256 `bff5878cd9f2e0727f6b33a6d01fd88df58b687c2bf3ec93188608ee64cacd3d`)
  - `SHA256SUMS.txt`

### Desktop GUI Window Layout Audit
- **Off-screen `NSWindow` AppKit view-hierarchy audit:** Audited 7 screens/sizes (`OnboardingView`, `GoogleWebSignInView`, `BrowserSetupView`, `MainWorkspaceView`, `SettingsView`) at default and minimum window dimensions, verifying fitting sizes fit comfortably and zero rendered AppKit subviews overflow window bounds (`convert(_:to: root)` with 6 pt focus-ring/bezel tolerance, ignoring internal `MK`/`WK`/`Backdrop`/`KeyViewProxy` layers):
  - `onboarding-1000x700`: `bounds=(1000.0, 700.0)`, `fitting=(851.0, 402.0)`
  - `onboarding-min-880x580`: `bounds=(880.0, 580.0)`, `fitting=(851.0, 402.0)`
  - `google-web-signin-560x690`: `bounds=(560.0, 690.0)`, `fitting=(560.0, 690.0)`
  - `browser-setup-560x570`: `bounds=(560.0, 570.0)`, `fitting=(560.0, 570.0)`
  - `workspace-1180x760`: `bounds=(1180.0, 740.0)`, `fitting=(428.0, 241.5)`
  - `workspace-min-880x580`: `bounds=(880.0, 612.0)`, `fitting=(862.0, 340.0)`
  - `settings-600x560`: `bounds=(600.0, 560.0)`, `fitting=(600.0, 560.0)`
  - Output: `PASS layout-audit: all 7 screens/sizes passed`.

## 3. Known Unverified Areas

- **Visual inspection via screenshots:** Screen capture (`screencapture`) and GUI Accessibility scripting remain unverified from CLI on this host; layout hierarchy and fitting sizes are verified programmatically, while live visual appearance is tested interactively on desktop.
- **Full Xcode `XCTest` execution:** Not run locally because only Command Line Tools are installed (configured in `.github/workflows/ci.yml` on `macos-15`).
- **macOS 14 runtime & Intel (`x86_64`) execution:** Deployment targets are verified statically (`59` Mach-O binaries `<= 14.0`), while live macOS 14 hardware and Intel execution remain unverified locally.
- **Developer ID signing & notarization:** Release artifacts are ad-hoc signed (`CODE_SIGN_IDENTITY = "-"`).
- **Live Google Find Hub end-to-end execution:** Live Google `WKWebView` sign-in (`EmbeddedSetup` + `/encryption/unlock/android` `window.mm`), real FCM push delivery, and Google backend sighting decryption have not been executed against a live Google account in CI (`live_account_verified: False`); all fixes are verified locally with synthetic/mocked FCM & protocol fixtures and ready for live desktop verification.
