# TagTrail

TagTrail is a native macOS 14+ desktop app that polls available sightings from your authorized Google Find Hub trackers and records them into an encrypted-keychain / local-SQLite breadcrumb timeline.

## Download & Install (macOS arm64)

1. Download `TagTrail-0.2.0-macos-arm64.dmg` (or `.zip`) from the [GitHub Releases](https://github.com/hardiksethi22/tagtrail/releases/latest) page or [project website](https://hardiksethi22.github.io/tagtrail/).
2. Drag **TagTrail.app** into `/Applications`.
3. Because public builds are **ad-hoc signed** (not notarized with an Apple Developer ID), macOS Gatekeeper flags the first launch. Right-click **TagTrail.app** in `/Applications` and choose **Open** (or allow it in **System Settings → Privacy & Security**), or run:

```sh
xattr -dr com.apple.quarantine /Applications/TagTrail.app
```

4. Launch **TagTrail** from Applications or Spotlight:
   - Choose **Try Demo Workspace** to explore synthetic tracker sightings immediately with no account required.
   - Or choose **Connect Google Find Hub** to sign in via browser setup or import an existing `GoogleFindMyTools` `Auth/secrets.json` bundle.

## Features

- **Native windowed macOS workspace:** Three-column `NavigationSplitView` + inspector with interactive MapKit breadcrumb trails, accuracy overlays, time-window filters (`1h`, `24h`, `7d`, `All`), search, grouped vs. raw timeline views, semantic place labels, and native **Settings** (`⌘,`).
- **Evidence-preserving SQLite history:** Stores unique sightings locally in `~/Library/Application Support/TagTrail/tagtrail.sqlite` (`0600`), keeping provider coordinates, ingestion timestamps, and unknown timestamps unfabricated. Semantic place labels and optional reverse-geocoded addresses stay separate from raw sighting evidence.
- **Strict Keychain credential boundary:** Account tokens, FCM state, and decryption keys live in macOS Keychain and are delivered to the isolated Python worker exclusively over stdin pipes (`vendor/GoogleFindMyTools/Auth/token_cache.py` runs memory-only inside TagTrail worker invocations).
- **Controlled polling:** Enforces a shared 60-second account cooldown across manual and scheduled polls while awake and connected.
- **Raw CSV export (`⇧⌘E`):** Streams all unique observations for a tracker directly from SQLite with ISO-8601 UTC timestamps and spreadsheet formula sanitization.

## Browser & ChromeDriver Setup (Optional Live Sign-In)

If you sign in interactively rather than importing `Auth/secrets.json`, TagTrail checks for a supported Chromium browser (Chrome, Brave, Chromium, Canary, or Edge) and a matching `chromedriver` executable (via `PATH` or common `/opt/homebrew/bin`, `/usr/local/bin`, `~/.local/bin` locations):

```sh
brew install --cask chromedriver
xattr -d com.apple.quarantine "$(command -v chromedriver)"
```

Ensure `chromedriver --version` matches the major version of your browser (`Settings` / `Browser Setup` surfaces any version mismatch directly).

## Build from Source

TagTrail builds with Xcode or standalone Apple Command Line Tools (`Swift 6+`, `xcodegen >= 2.46.0`, `uv >= 0.13.0`):

```sh
make bootstrap        # Check tools, generate Xcode project, create worker/.venv
make test             # Run Swift checks, 20 app-service checks, smoke runs, and 31 worker tests
make run-demo         # Launch windowed app in isolated synthetic Demo Mode
make run              # Build and launch local desktop app bundle
make package          # Build standalone ad-hoc-signed TagTrail.app in dist/TagTrail-arm64/
make smoke-packaged   # Verify relocated bundle in paths with Unicode and spaces
make release-assets   # Build .dmg, .zip, and SHA256SUMS.txt in dist/
```

When using standalone Command Line Tools without Xcode installed, `Makefile` and `scripts/sdk-env.sh` select `MacOSX26.5.sdk` (or a non-`StateMacro` SDK) when available and pass `--disable-sandbox` to SwiftPM builds.

## Documentation & Scope

- [ARCHITECTURE.md](ARCHITECTURE.md) — Data model, SQLite schema, Keychain boundary, and Demo Mode isolation.
- [SECURITY.md](SECURITY.md) — Threat boundaries and credential redaction rules.
- [KNOWN_LIMITATIONS.md](KNOWN_LIMITATIONS.md) — Current scope boundaries (experimental live Google account verification, Apple Silicon binaries, ad-hoc signing).
- [UPSTREAM_INTEGRATION.md](UPSTREAM_INTEGRATION.md) — Pinned `GoogleFindMyTools` commit (`660be5395702ff7f1a6174f4ec4c865a57c7b527`) and GNU GPLv3 notices.
- [VERIFICATION.md](VERIFICATION.md) — Recorded verification runs and exact toolchain coverage.
- [CHANGELOG.md](CHANGELOG.md) — Release history.
