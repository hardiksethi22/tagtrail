# Verification Report

This report records only verified execution output and explicitly separates unverified environments and live provider paths.

## 1. Environment & Toolchain

- **Local verification host:** macOS on Apple Silicon (`arm64`), Apple Command Line Tools (`/Library/Developer/CommandLineTools`, full Xcode not installed), `Swift 6.4.2`, `xcodegen 2.49.0`, `uv 0.13.13`, `MacOSX26.5.sdk`.
- **Bundle version:** `0.2.0` (`CFBundleVersion` `2`), minimum deployment target macOS `14.0`.

## 2. Automated Test & Build Results

### Project generation & build
- `make bootstrap`: exited `0`.
- `make project && make build`: generated `TagTrail.xcodeproj` and built both `.build/TagTrail.app` (release) and `.build/TagTrail-Dev.app` (debug) cleanly (`exit 0`).

### `make test` (`scripts/test-all.sh`)
`XCTest` is unavailable under standalone Command Line Tools (`note: XCTest is unavailable in this toolchain; running CoreChecks instead. XCTest has not passed.`), so the portable runners executed:
- **`CoreChecks`:** `PASS core database/validity/identity/display/CSV/settings/geocode/mapping/retention`
  - Benchmark: `PERFORMANCE 10000 ingestion=0.351834333 seconds indexed100=0.000368208 seconds`
- **`scripts/test-app-services.sh` (`AppServiceChecks`):** `PASS TagTrail AppServiceChecks: 24 service tests`, including:
  - Demo clock anchoring and SQLite isolation from live profiles
  - Persistent 60s account poll cooldown across coordinator restarts
  - Credential-lock pause and per-device unsupported scoping
  - Offline geocode label resolution, grid/locale cache lookup, negative cache backoff, and preloaded cache hydration
  - Credential validation, Keychain/stdin pipe secret boundaries, worker NDJSON contract, EOF/timeout/cancellation bounds
  - Multiple semantic place mappings per tracker, search filtering, initial live-device auto-tracking selection, ChromeDriver major-version compatibility parsing, `.app` bundle/directory validation, Demo-to-Google sign-in cancel/error workspace preservation, rapid history window switching, retention confirmation predicate, and empty-window `latestObservation` preservation
- **Native binary smoke harness (`scripts/smoke_app.py`):**
  - `PASS TagTrail self-test`
  - `PASS TagTrail smoke-demo`
- **Python worker suite (`scripts/test-worker.sh`):**
  - `Ran 31 tests in 3.825s` — `OK` (`test_browser.py`, `test_packaging.py`, `test_worker.py`).

### Standalone Packaging & Release Assets (`make package && make smoke-packaged && make release-assets`)
- **Mach-O deployment target check (`scripts/check-macos-minimum.py`):** `Verified 59 Mach-O files require no newer than macOS 14.0.`
- **App bundle contents:** Ad-hoc signed `dist/TagTrail-arm64/TagTrail.app` including `Contents/Resources/TagTrail.icns`.
- **Relocated bundle smoke (`scripts/smoke-packaged.sh`):**
  - `PASS relocated worker doctor: {'status': 'ok', 'protocol_version': 1, 'upstream_commit': '660be5395702ff7f1a6174f4ec4c865a57c7b527', 'python': '3.12.16', 'cryptography': '50.0.2', 'protobuf': '6.33.6', 'live_account_verified': False}`
  - `PASS empty credential bundle rejected as authentication-required`
  - `PASS TagTrail self-test`
  - `PASS TagTrail smoke-demo`
  - `PASS relocated app path with spaces`
- **Generated distribution artifacts (`dist/`):**
  - `TagTrail-0.2.0-macos-arm64.dmg` (SHA-256 `ca93ea53a310258ddf70d1f1de8d0953469926d2f0407e9c4ef2f4afd6cd17e2`)
  - `TagTrail-0.2.0-macos-arm64.zip` (SHA-256 `d39fcd2767d979d7c7c98c94db16c890117e614997bcce3db4921deeb383e956`)
  - `SHA256SUMS.txt`

### Desktop GUI Window & Website Checks
- **Live GUI window check:** Launched `.build/TagTrail-Dev.app` (both normal onboarding launch and `-TagTrail.demoMode YES`) and packaged `dist/TagTrail-arm64/TagTrail.app` in isolated temporary `HOME` directories. Queried WindowServer via `CGWindowListCopyWindowInfo`: confirmed `layer=0 onscreen=1` main window (`1180x760`) and zero `layer=25` status-bar windows. (`screencapture -l` did not capture window pixels in this CLI session without interactive Screen Recording permission.)
- **Website (`website/`):**
  - `node --check website/app.js` exited `0`.
  - Verified `390x844` mobile layout (`innerWidth: 390, scrollWidth: 390`, zero horizontal viewport overflow), interactive demo state transitions, and desktop layout (`1440x960`).

## 3. Known Unverified Areas

- **Full Xcode `XCTest` execution:** Not run locally because only Command Line Tools are installed (configured in `.github/workflows/ci.yml` on `macos-15`).
- **macOS 14 runtime & Intel (`x86_64`) execution:** Deployment targets are verified statically (`59` Mach-O binaries `<= 14.0`), while live macOS 14 hardware and Intel execution remain unverified locally.
- **Developer ID signing & notarization:** Release artifacts are ad-hoc signed (`CODE_SIGN_IDENTITY = "-"`).
- **Live Google Find Hub network calls:** Live account OAuth/AAS exchange, FCM push delivery, tracker discovery, and end-to-end location decryption against Google servers have not been run against a live Google account (`live_account_verified: False`).
