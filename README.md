# TagTrail

[![CI](https://github.com/hardiksethi22/tagtrail/actions/workflows/ci.yml/badge.svg)](https://github.com/hardiksethi22/tagtrail/actions/workflows/ci.yml)
[![License: GPL v3](https://img.shields.io/badge/license-GPLv3-0f766e.svg)](LICENSE)

Local-first **macOS**, **Android**, and **self-hosted** apps for authorized **Google Find Hub trackers**, **Android phones**, **iPhones**, and **official AirTags** — recording evidence-preserving trails, relaying Play/Stop Sound commands, and sending movement alerts with zero hosted backend.

**[Live Interactive Demo](https://hardiksethi22.github.io/tagtrail/)** · **[Latest Release (v0.3.1)](https://github.com/hardiksethi22/tagtrail/releases/tag/v0.3.1)** · **[Self-Host Guide](self-host/README.md)** · **[Security](SECURITY.md)**

## Screenshots

| Survey Atlas Demo (Light) | Survey Atlas Demo (Dark) |
| :---: | :---: |
| ![TagTrail Survey Atlas interactive demo in light mode](docs/screenshots/demo-site-light.png) | ![TagTrail Survey Atlas interactive demo in dark mode](docs/screenshots/demo-site-dark.png) |

**Self-hosted multi-network web UI (Google trackers, Android phones, iPhones & AirTags):**

![TagTrail self-hosted Survey Atlas dashboard showing AirTag, iPhone, Pixel, and tracker](docs/screenshots/self-host-dashboard.png)

## Engineering Highlights

- **Cross-platform E2EE client architecture:** Native macOS SwiftUI app backed by an isolated GPLv3 Python worker ([`worker/adapter.py`](worker/adapter.py)) over private `stdin`/`stdout` NDJSON pipes, paired with a standalone pure-Kotlin Android client ([`FindHubClient.kt`](android/app/src/main/java/com/tagtrail/findhub/FindHubClient.kt), [`FindHubCrypto.kt`](android/app/src/main/java/com/tagtrail/findhub/FindHubCrypto.kt), [`McsPushClient.kt`](android/app/src/main/java/com/tagtrail/findhub/McsPushClient.kt)) with zero Python runtime or Google Maps API key on Android.
- **Zero-prompt encrypted local credentials:** macOS stores credentials in an AES-256-GCM encrypted file with `0600` permissions (eliminating repeated Keychain prompts across ad-hoc signed builds), while Android seals credentials with Android Keystore ([`EncryptedCredentialStore.kt`](android/app/src/main/java/com/tagtrail/data/EncryptedCredentialStore.kt)).
- **Evidence-preserving SQLite & Room persistence:** Raw sightings remain immutable in [`Database.swift`](Sources/TagTrailCore/Database.swift) and [`TagTrailDatabase.kt`](android/app/src/main/java/com/tagtrail/data/TagTrailDatabase.kt) — missing provider timestamps are never fabricated, grouping never alters stored rows, and CSV export streams raw observations with formula sanitization.
- **Survey Atlas design system:** Shared light and dark adaptive palette (`#1D4E89` / `#78AEFF` Maritime Cobalt accent, `#8A4B24` / `#E09A6A` Burnished Sienna landmarks, warm stone/obsidian neutrals, `tabular-nums`, WCAG AA contrast, zero idle animation) implemented in [`TagTrailTheme.swift`](App/Views/TagTrailTheme.swift), Jetpack Compose Material 3, the [`self-host/`](self-host/README.md) web UI, and the offline [interactive web demo](https://hardiksethi22.github.io/tagtrail/).
- **Automated release engineering:** GitHub Actions verifies macOS SwiftPM builds, Python worker tests, Android JVM golden-vector tests, debug/release APK assembly, [`Casks/tagtrail.rb`](Casks/tagtrail.rb) syntax, [`scripts/update-homebrew-cask.py`](scripts/update-homebrew-cask.py) self-tests, and website JS syntax on every push and release tag.

## Architecture

```mermaid
flowchart LR
    subgraph macOS["macOS Desktop (arm64)"]
        MUI["SwiftUI + AppKit + MapKit"]
        MStore["Encrypted Local Store (0600, AES-256-GCM)"]
        MDB["SQLite (WAL, 0600)"]
        MWorker["Python Worker (GPLv3, GoogleFindMyTools)"]
        MUI --> MStore
        MUI --> MDB
        MUI -->|"Private stdin NDJSON pipe"| MWorker
    end

    subgraph Android["Android Mobile (API 26+)"]
        AUI["Jetpack Compose + Material 3 + MapLibre"]
        AStore["Android Keystore (AES-256-GCM)"]
        ADB["Room SQLite (isolated demo/live)"]
        AClient["Pure Kotlin FindHub Client (MCS v41 + WebPush ECE)"]
        AUI --> AStore
        AUI --> ADB
        AUI --> AClient
    end

    MWorker -->|"Direct HTTPS / MCS"| GFH["Google Find Hub Endpoints"]
    AClient -->|"Direct HTTPS / TCP 5228"| GFH
```

## Features

- **Minimal Calm Cartography workspace:** Light and dark adaptive map UI on macOS (MapKit) and Android (MapLibre) with tracker sidebar/rail, accuracy radius rings, live locating pulses, map style switching, and collapsible time-windowed timeline/inspector (`1h`, `24h`, `7d`, `All`, search `⌘F`, grouped vs. raw sightings).
- **Play / Stop Sound cloud relay:** Sends start/stop sound commands through the Find Hub relay for supported trackers (cloud-only — macOS does not send direct BLE ringing packets).
- **Movement Alerts:** `MovementDetector` evaluates incoming coordinates against prior sighting state with calm cooldown pacing, and `NotificationService` delivers local alerts without noisy repeats at rest.
- **Self-contained Google Sign-In (zero browser extensions):** On macOS, clicking **Sign in with Google** opens a non-persistent in-app `WKWebView` sheet ([`GoogleWebSignInView.swift`](App/Views/GoogleWebSignInView.swift)) supporting password & 2FA with zero external installs; **`Auth/secrets.json` import** (recommended for passkey / hardware-key accounts) and optional Chromium CDP / ChromeDriver fallbacks sit under **More sign-in options**. On Android, the embedded WebView handles password/2FA while **Import secrets.json** supports passkey accounts.
- **Current location & live progress stages:** Polls `FMDN_ALL_LOCATIONS` and falls back to `FMDN_HIGH_TRAFFIC` with bounded deadlines, stale-FCM auto-reregistration, shared 60-second pacing ([`PollCoordinator.swift`](App/Services/PollCoordinator.swift)), and live stage indicators.
- **Raw CSV export (`⌘E`):** Streams unique observations directly from local storage with ISO-8601 UTC timestamps and spreadsheet formula sanitization.
- **Instant Demo Mode:** Try the full workspace offline on macOS, Android, or in the browser on the [project website](https://hardiksethi22.github.io/tagtrail/) with synthetic data and zero account setup.
- **Multi-network phones, Apple Find My & AirTags (macOS & self-host):** Tracks Google Find Hub trackers + Android phones (`IDENTIFIER_ANDROID`, strictly locked to Ring/Locate/Stop Ring), Apple iPhone/iPad/Mac/Watch/AirPods via `pyicloud` (MIT, 2FA + Play Sound), and official AirTags via `findmy` (MIT) using user-imported `.plist`/`.json` keyfiles (no Keychain or SIP bypass).
- **Optional self-hosted daemon ([`self-host/`](self-host/README.md)):** Single-user Docker / Python 3.12 server (default `127.0.0.1:8787` for Tailscale/WireGuard) with SQLite WAL history, `0600` AES-256-GCM credentials, Survey Atlas web UI, webhook movement alerts, and CSV export.

## Why no hosted web app?

Google Find Hub push delivery runs over raw TCP MCS (`mtalk.google.com:5228`) and non-CORS endpoints that browsers cannot reach directly. Hosting a web app would require relaying user OAuth tokens and E2EE decryption keys through a third-party server. Keeping TagTrail local-first avoids that trust boundary entirely — the GitHub Pages site only runs a static, synthetic interactive demo.

## Install

### macOS via Homebrew Cask (Apple Silicon, macOS 14+)

```sh
brew tap hardiksethi22/tagtrail https://github.com/hardiksethi22/tagtrail
brew install --cask tagtrail
```

### macOS direct DMG / ZIP

1. Download `TagTrail-0.3.1-macos-arm64.dmg` (or `.zip`) from [GitHub Releases](https://github.com/hardiksethi22/tagtrail/releases/latest) or the [project website](https://hardiksethi22.github.io/tagtrail/).
2. Drag **TagTrail.app** into `/Applications`.
3. Because public builds are **ad-hoc signed** without an Apple Developer ID, allow the first launch by right-clicking **TagTrail.app** → **Open** (or in **System Settings → Privacy & Security**), or run:

```sh
xattr -dr com.apple.quarantine "/Applications/TagTrail.app"
```

### Android APK (Android 8.0+, API 26+)

1. Download `TagTrail-0.3.1-android.apk` from [GitHub Releases](https://github.com/hardiksethi22/tagtrail/releases/latest).
2. Open the APK on your device and approve unknown-apps installation when prompted. Release notes indicate whether the build is signed with a release keystore or debug-signed.
3. Verify any downloaded asset against the `SHA256SUMS.txt` attached to the release.

## Build & Test from Source

### macOS & Python worker

Requires Apple Command Line Tools (`Swift 6+`, SwiftPM), `xcodegen`, and `uv` (`Makefile` selects `MacOSX26.5.sdk` automatically when full Xcode is absent):

```sh
make bootstrap        # Check tools, generate project metadata, create worker/.venv
make test             # Run Swift Core & AppService tests, smoke runs, and worker tests
make run-demo         # Launch windowed app in isolated synthetic Demo Mode
make run              # Build and launch local desktop app bundle
make package          # Build standalone ad-hoc-signed TagTrail.app in dist/TagTrail-arm64/
make smoke-packaged   # Verify relocated bundle in paths with Unicode and spaces
make release-assets   # Build .dmg, .zip, and SHA256SUMS.txt in dist/
```

### Android

Requires JDK 17 and Android SDK API 35 (Gradle 8.13 wrapper is included):

```sh
cd android
./gradlew --no-daemon testDebugUnitTest assembleDebug
```

### Homebrew Cask & website checks

```sh
python3 scripts/update-homebrew-cask.py --self-test
node --check website/app.js
ruby -c Casks/tagtrail.rb
```

### Optional ChromeDriver fallback (macOS)

If you use the optional external ChromeDriver flow instead of the built-in sign-in sheet or `Auth/secrets.json`:

```sh
brew install --cask chromedriver
xattr -d com.apple.quarantine "$(command -v chromedriver)"
```

## License & Documentation

TagTrail is licensed under the **GNU General Public License v3.0** — see [LICENSE](LICENSE), matching the bundled [`GoogleFindMyTools`](https://github.com/leonboe1/GoogleFindMyTools) upstream worker.

- [ARCHITECTURE.md](ARCHITECTURE.md) — Data model, Calm Cartography UI, credential store, Sound/Movement components, and Android client overview.
- [SECURITY.md](SECURITY.md) — Honest threat model for `0600` AES-256-GCM storage, Android Keystore, network disclosures, and redaction rules.
- [KNOWN_LIMITATIONS.md](KNOWN_LIMITATIONS.md) — Cloud-only sound relay, live hardware verification status, and toolchain boundaries.
- [UPSTREAM_INTEGRATION.md](UPSTREAM_INTEGRATION.md) — Pinned `GoogleFindMyTools` commit (`660be5395702ff7f1a6174f4ec4c865a57c7b527`) and GPLv3 notices.
- [VERIFICATION.md](VERIFICATION.md) — Recorded verification runs and toolchain coverage.
- [CHANGELOG.md](CHANGELOG.md) — Release history.
