# Changelog

All notable changes to TagTrail are documented in this file.

## [0.3.1] - 2026-12-31

### Fixed
- **Android Google Sign-In redirects & bridge parity:** Allowed HTTPS port 443 Google and regional auth domains (e.g., `accounts.google.co.in`, `myaccount.google.co.in`, `accounts.google.com.*`, `*.accounts.google.com`, `google.com`, `www.google.com`, `ogs.google.com`, `consent.youtube.com`) in `GoogleSignInScreen.kt` while keeping spoofed/non-HTTPS hosts blocked, and matched macOS's `window.mm` bridge origin allowlist (`accounts.google.com`, `*.accounts.google.com`, `myaccount.google.com`, `*.myaccount.google.com`).
- **Android `oauth_token` cookie capture & TLS/load error visibility:** Skipped leading empty `oauth_token=` cookies, stripped optional quotes, added path-specific `OAUTH_COOKIE_URLS` (`/EmbeddedSetup`, `/o/android/auth`), canceled TLS errors explicitly with a clear message (`onReceivedSslError`), and added host/error context in `onReceivedError`.
- **Android auth error parsing & redacted diagnostics:** `GpsOAuthClient` now reads bounded HTTP 401/403 bodies so Google's `Error=` codes (`BadAuthentication`, `NeedsBrowser`, `RateLimitExceeded`, etc.) are classified properly, and interactive sign-in failures in `TagTrailRepository` now surface safe redacted stage and error tokens (never tokens, emails, cookies, keys, or Android IDs).

## [0.3.0] - 2026-12-29

### Added
- **Survey Atlas design system & motion architecture:** Warm stone light (**Vellum & Survey Ink**), warm obsidian dark (**Obsidian Chartroom**), Maritime Cobalt accent (`#1D4E89` / `#78AEFF`), and Burnished Sienna semantic landmarks (`#8A4B24` / `#E09A6A`) synced across macOS, Android, and website — with native macOS translucency / macOS 26 Liquid Glass, critically damped springs, fixed map overlays, recency-ramped trails, real vertical timeline spine, and `Grid`/`GridRow` inspector.
- **Multi-network phone & Apple Find My support:** Google Find Hub worker now discovers and locates/rings `IDENTIFIER_ANDROID` phones (wire-locked strictly to actions `1` Ring, `4` Locate, `5` Stop Ring). New isolated Apple worker (`worker/apple_adapter.py`, `worker/apple_main.py`, `--apple` bundled flag) supports **iPhone / iPad / Mac / Watch / AirPods** via `pyicloud==2026.12.6` (MIT, 2FA + Play Sound) and official **AirTags** via `findmy==0.10.2` (MIT) using user-imported `.plist`/`.json` keyfiles (no Keychain/SIP bypass).
- **Private single-user self-host daemon (`self-host/`):** Zero-extra-dependency Python 3.12 + SQLite WAL + AES-256-GCM HTTP server (`Dockerfile`, `docker-compose.yml` bound to `127.0.0.1:8787`), Survey Atlas Web UI (canvas Web Mercator slippy map, no Node build step), token-gated `HttpOnly; SameSite=Strict` session auth, `secrets.json` / AirTag keyfile import, iCloud 2FA, optional webhook movement alerts, and formula-sanitized CSV export.
- **Play / Stop Sound cloud relay:** Added start/stop sound relay controls for supported Google Find Hub trackers directly inside the tracker workspace (cloud-only; direct BLE ringing from macOS remains out of scope).
- **Movement Alerts (`MovementDetector` & `NotificationService`):** Detects meaningful tracker displacement between sightings with accuracy-aware thresholds and cooldown pacing, delivering native local notifications without alerting during Demo Mode.
- **Standalone Android APK (`android/`, `com.tagtrail`):** Pure-Kotlin Google Find Hub client (no embedded Python or Google Maps API key) featuring Jetpack Compose Material 3 adaptive UI, MapLibre light/dark tiles with offline fallback, Room SQLite (`demo.db` / `live.db`), Android Keystore AES-256-GCM credential storage, WorkManager polling, WebView Google Sign-In (`DOCUMENT_START_SCRIPT` bridge), and cross-platform E2EE golden-vector unit tests.
- **Self-contained native Google Sign-In (`GoogleWebSignInView`):** Primary macOS **Sign in with Google** runs inside a non-persistent `WKWebView` with zero browser extension installs or localhost listeners. **`Auth/secrets.json` import** (recommended for passkey / hardware-key accounts) and optional Chromium CDP / ChromeDriver fallbacks sit cleanly under **More sign-in options**.
- **Explicit browser rejection diagnostics & UI polish:** `cdp_browser.py` and `browser.py` emit `browser-signin-rejected` before closing on `/v3/signin/rejected` (surfaced cleanly in `GoogleTrackerProvider` / `AppModel` instead of looking like a crash); cohesive Calm Cartography polish across macOS and Android (custom `HistoryWindowPicker`, `GroupingToggleButton`, inline `Map | Hybrid | Sat` switcher, `SettingsPillSelector`, `TrailDisclosure`, instrument-style inspector card, Android `MapHeroCard` + `MapHistorySheet`, and readable `>= 11pt`/`12sp` typography).
- **Direct browser Google Sign-In fallback via loopback CDP (`worker/cdp_browser.py`):** Kept under **More sign-in options → Choose browser / ChromeDriver…** alongside ChromeDriver (`mode: "chromedriver"`). Android clarifies WebView passkey limitations and promotes **Import secrets.json** for passkey/hardware-key accounts.
- **Live poll progress stages:** Worker streams non-secret `progress` events (`browser-authentication`, `exchanging-credentials`, `unlocking-keys`, `fcm-connecting`, `trail-requested`, `current-requested`, `reregistering-fcm`, `push-received`, `decrypting`) directly into the workspace and Settings.
- **Homebrew Cask & release automation:** Added top-level GNU GPLv3 `LICENSE` (matching bundled `GoogleFindMyTools`), `Casks/tagtrail.rb`, and stdlib-only `scripts/update-homebrew-cask.py` with built-in `--self-test`.
- **Dual-platform CI/CD & release publishing:** Expanded `.github/workflows/ci.yml` with Android unit tests/APK build and website/cask checks; upgraded `.github/workflows/release.yml` to build macOS + Android assets, merge `SHA256SUMS.txt`, stamp `tagtrail.rb` with the exact archive SHA-256, and attach all artifacts to the GitHub Release.
- **Calm Cartography interactive website revamp:** Rebuilt `website/` with automatic light/dark palette (`#0F766E` / `#2DD4BF` accent), copyable Homebrew install command, offline interactive demo with Play/Stop Sound ripple, Simulate Movement Alert toast, Grouped/Raw toggle, dual-platform architecture diagram, honest security/scope section, and XSS-safe GitHub Releases auto-resolution (macOS DMG/ZIP + Android APK).

### Changed
- **Survey Atlas minimal UI revamp:** Redesigned macOS, Android, and website around warm neutral light/dark canvases, Maritime Cobalt primary accent, Burnished Sienna semantic landmarks, `tabular-nums` data typography, WCAG AA contrast, zero idle glow/blur animations, and full Reduce Motion support.
- **Encrypted `0600` local credential store (no Keychain prompts):** Replaced macOS Keychain persistence with an AES-256-GCM encrypted local file (`0600` permissions) to eliminate repeated Keychain password prompts across ad-hoc signed builds while documenting FileVault as the full-disk encryption boundary.
- **Documentation overhaul:** Updated `README.md`, `SECURITY.md`, `ARCHITECTURE.md`, and `KNOWN_LIMITATIONS.md` with Mermaid architecture diagram, honest threat model, Homebrew/APK install paths, and "why no hosted web app?" rationale.

### Fixed
- **MapKit crash fix:** Resolved MapKit runtime crash when updating map annotations/state across tracker and style transitions.
- **FCM webpush decryption & payload padding:** Fixed `binascii.Error: Incorrect padding` and header parsing in vendored `fcmpushclient.py` `_decrypt_raw_data` plus base64 padding tolerance in `fcm_receiver.py`.
- **Current location & UUID matching:** Populated `lastHighTrafficEnablingTime.seconds` on `FMDN_HIGH_TRAFFIC`, exited `await_response()` promptly when `FcmPushClient` stops, guarded against empty-UUID cross-tracker misattribution, and bounded trail (`min(15 s, remaining × 0.5)`) and current-location (`min(8 s, remaining)`) requests with single FCM reregistration retry.
- **Non-JSON FCM payloads & offline relaunch:** Fixed error counter resets, `_listen()` termination, and fast-fail detection in `FCMTransport.start()`, while keeping retained `live.sqlite` history accessible offline.

## [0.2.0] - 2026-12-10

### Changed
- Converted TagTrail from a menu-bar applet (`MenuBarExtra` / `LSUIElement`) into a standalone native macOS desktop app (`WindowGroup` + `Settings`, Dock icon via `NSApplication.ActivationPolicy.regular`).
- Migrated `AppModel` to `@Observable` (`@MainActor`) and decomposed the interface into focused SwiftUI modules under `App/Views/` (`RootContentView`, `OnboardingView`, `BrowserSetupView`, `MainWorkspaceView`, `SidebarView`, `MapCanvasView`, `SightingTimelineView`, `SightingInspectorView`, `SettingsView`, `TagTrailTheme`).
- Kept `observations` strictly scoped to the selected history window while preserving `latestObservation` cleanly for empty-window recovery ("Jump to latest sighting").
- Allowed multiple named semantic place labels per tracker (`semanticPlaceID`) alongside search filtering (`searchQuery`) across timelines.
- Preloaded cached SQLite reverse-geocode labels when refreshing observations without issuing network requests.
- Upgraded `BrowserLocator` with `PATH` ChromeDriver lookup and major-version compatibility checking against detected Chromium browsers.
- Bundled upstream `vendor/GoogleFindMyTools` source directly in git (preserving the `Auth/token_cache.py` memory-only token patch and GPLv3 `LICENSE`) and added `Assets/TagTrail.icns`.

### Added
- Native macOS **Tracker** and **Export** menu bar commands (`⌘R`, `⌘E`, `⌘0`, `⌘L`, `⌘,`).
- Standalone release packaging target (`make release-assets`) producing `.dmg`, `.zip`, and `SHA256SUMS.txt`.
- Static landing & download site (`website/`) and GitHub Actions workflows for CI, tagged releases, and GitHub Pages.
- Portable app service tests for initial live tracking selection, ChromeDriver version mismatch detection, preloaded geocode caching, multi-place semantic labels/search filtering, and empty-window recovery (`20` tests total).

## [0.1.0] - 2025-11-03

- Initial SwiftUI menu-bar utility (`TagTrailCore`, SQLite persistence, macOS Keychain storage, isolated Python worker, Demo Mode, and CSV export).
