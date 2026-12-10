# TagTrail Desktop App & GitHub Release Design

**Date:** 2026-12-10
**Repository:** `https://github.com/hardiksethi22/tagtrail`
**Status:** Approved (proceeding to implementation & deployment)

---

## 1. Intent and Why

TagTrail was originally built as a menu-bar-only (`LSUIElement`) utility with a secondary `Full Map` window and `Settings` window. Because of that accessory architecture, core flows break or feel cramped: opening windows from the menu bar can leave them behind other apps, onboarding sheets and file pickers inside the 440×610 popover get clipped or dismissed when focus shifts, the full-map split view regressed without a scroll container in uncommitted edits, selecting sightings resets the map camera zoom, the cooldown indicator refreshes only every 30 seconds, cached reverse-geocoded addresses are omitted from the feed, and freshly connected live devices default to `trackingEnabled = false`.

At the repository and distribution level, `vendor/GoogleFindMyTools` was pushed to GitHub as an empty gitlink without `.gitmodules` (omitting both upstream source and TagTrail's patched `Auth/token_cache.py`), `bootstrap.sh` and `generate-project.sh` hard-fail on newer Homebrew versions of `xcodegen` (`2.49.0`) and `uv` (`0.13.13`), and there is no CI workflow, packaged GitHub Release, or GitHub Pages landing site.

This project converts TagTrail into a **pure windowed macOS desktop application** (standard Dock icon, primary multi-pane workspace, native `Settings` scene, zero menu-bar icon), completes and hardens its UI/UX and core app functionality, fixes repository and build portability, and deploys CI, downloadable `.dmg`/`.zip` releases, and a GitHub Pages landing site on `hardiksethi22/tagtrail`.

---

## 2. Goals, Non-Goals, and Anti-Goals

### Goals
- **Pure windowed macOS app:** Remove `LSUIElement` and `MenuBarExtra`; use `NSApplication.shared.setActivationPolicy(.regular)`, a primary `WindowGroup` workspace, a native `Settings` scene (`⌘,`), `About TagTrail`, and standard macOS menu bar commands and shortcuts (`⌘R`, `⌘F`, `⌘E`, `⌘0`).
- **Revamped UI/UX:**
  - Full-window onboarding flow (*Try Demo*, *Sign in with Google*, *Import existing credentials…*) with clean modal/sheet presentation and real browser/ChromeDriver major-version matching.
  - Three-pane desktop workspace (`NavigationSplitView` + inspector): tracker sidebar with connection health, MapKit trail canvas with non-destructive camera behavior and style controls, and searchable/filterable sightings timeline + selected-sighting inspector.
  - Native tabbed `Settings` window covering Connection, Trackers, Polling & History, Privacy & Geocoding, Semantic Place Mappings, and Data Management.
- **Complete, reliable functionality:**
  - Migrate `AppModel` to `@Observable` (`@MainActor`, macOS 14+).
  - Enable the first discovered live tracker automatically on initial live onboarding (when no prior devices exist in `live.sqlite`, matching demo behavior and `README.md`).
  - Run a 1-second cooldown countdown only while `cooldownRemainingSeconds > 0`.
  - Preload cached SQLite geocodes into the feed/readout/inspector and surface resolved addresses in feed rows.
  - Cancel stale `selectDevice` load tasks; clearly distinguish fallback latest sightings when the selected time filter has zero matches in range.
  - Add one-click semantic place mapping prefilled from a selected semantic sighting, plus coordinate copy and map focus actions.
- **Clean repo, CI, Release & GitHub Pages deployment:**
  - Commit tracked `vendor/GoogleFindMyTools` source (retaining GPLv3 `LICENSE` and patched `Auth/token_cache.py`, removing nested `.git`) and remove untracked/scratch clutter.
  - Relax exact tool version pins in `bootstrap.sh` / `generate-project.sh` to minimum compatible versions (`>=`).
  - Fix macOS `.icns` rendering from `Assets/tagtrail-logo.jpg` so the rounded squircle icon has clean transparent edges without an extra dark outer square.
  - Add `.dmg` + `.zip` release packaging (ad-hoc signed `arm64` native build with SHA-256 checksums and Gatekeeper install instructions) and GitHub Actions workflows for CI, tagged Releases, and GitHub Pages (`website/`).
  - Publish to `origin/master`, create a tagged GitHub Release (`v0.2.0`), and deploy the GitHub Pages site.

### Non-Goals
- Keeping or providing an optional menu-bar status icon (`MenuBarExtra` is removed completely).
- Apple Developer ID code signing or notarization (no signing identity/notary credentials exist; ad-hoc signing with documented Gatekeeper steps is used).
- Modifying `TagTrailCore` SQLite v2 schema, `protocol-v1` worker NDJSON contract, or `worker/` cryptography beyond preserving compatibility.
- Live Google account / hardware verification (no real account credentials are available; live-verified claims remain explicitly bounded per `KNOWN_LIMITATIONS.md`).

### Anti-Goals
- Never fabricate coordinates or provider timestamps for semantic or undated reports.
- Never silently show out-of-window fallback sightings labeled as matching the selected time filter (e.g., showing `"1 group in 1h"` for a 5-day-old point).
- Never store credentials in SQLite, logs, or CLI arguments.
- Never break Command Line Tools (`swift build --disable-sandbox` + `scripts/sdk-env.sh`) or `--self-test` / `--smoke-demo`.

---

## 3. Constraints

- **Toolchain & Target:** Native macOS 14.0+ (`SwiftUI` + `AppKit` + `MapKit`, never `UIKit`), SwiftPM (`Package.swift`) + XcodeGen (`project.yml`) kept compatible with Apple Command Line Tools (`MacOSX26.5.sdk` via `scripts/sdk-env.sh`) as well as Xcode/CI runners.
- **Data Integrity & Privacy:** `TagTrailCore.Database` owns all SQLite writes (`demo.sqlite` and `live.sqlite` remain strictly isolated). `KeychainCredentialStore` owns credentials. CSV exports always export raw observations in `ObservationHistory`.
- **License Compliance:** `vendor/GoogleFindMyTools` is GPLv3; its `LICENSE`, headers, `UPSTREAM_INTEGRATION.md`, and `THIRD_PARTY_NOTICES.txt` must stay intact in both the repository and packaged `.app` bundles.

---

## 4. Approaches Considered

1. **Approach 1 (Chosen): Native SwiftUI `NavigationSplitView` Desktop App (`@Observable`) + Full GitHub CI, Releases & Pages**
   - Full architectural upgrade to `@Observable`, `WindowGroup` + `Settings` scenes, 3-pane workspace with sidebar/map/timeline+inspector, modular view files, and automated CI/Release/Pages pipelines.
   - Chosen because it delivers a true native macOS desktop app rather than a stretched menu-bar popover, cleanly solves modal/file-picker focus bugs, and satisfies all GitHub deployment goals.
2. **Approach 2: Minimal Patch Over Existing `FullMapWindow` (`ObservableObject`)**
   - Promotes `FullMapWindow` as-is while keeping `ObservableObject` and fixing individual bugs.
   - Rejected because coarse `ObservableObject` updates, missing sidebar/inspector hierarchy, and awkward settings/onboarding plumbing keep the experience feeling like an accessory utility.
3. **Approach 3: Cross-Platform / Web Shell (Electron/Tauri)**
   - Rejected because TagTrail already has native SwiftUI/MapKit/SQLite/Keychain modules and must remain native macOS.

---

## 5. Architecture & Component Design

### 5.1 App Lifecycle & Scenes (`Info.plist`, `App/TagTrailApp.swift`)
- Remove `LSUIElement` from `Info.plist` (or set `false`) and update `CFBundleShortVersionString` to `0.2.0` (`CFBundleVersion` `2`).
- In `TagTrailAppDelegate.applicationDidFinishLaunching`, set `NSApplication.shared.setActivationPolicy(.regular)` when running normally (CLI `--self-test` and `--smoke-demo` continue exiting before window creation).
- Implement `applicationShouldTerminateAfterLastWindowClosed(_:)` as `false` (standard macOS multi-window/Map utility behavior; `Window -> Main Window` or Dock click reopens the primary window so background polling isn't unexpectedly killed if the user closes a window, or clicking Dock icon brings/reopens the main window).
- Replace `MenuBarExtra` with:
  - `WindowGroup("TagTrail", id: "main")` hosting `RootContentView` (switching between `OnboardingView` and `MainWorkspaceView`).
  - Native `Settings` scene hosting `SettingsView` (`⌘,`).
  - Standard macOS `.commands` (keep default About `TagTrail` info, add `File -> Export CSV… (⌘E)`, `View -> Poll Now (⌘R)`, `View -> Fit Trail to Sightings (⌘0)`, `View -> Focus Selected Sighting`, `Window -> TagTrail Workspace`).
  - Ensure `AppModel` is instantiated once via `@State private var model = AppModel()` (using `@Observable`) and injected via `.environment(model)`.

### 5.2 Model & Functional Fixes (`App/AppModel.swift`, `App/Services/TrackerProvider.swift`)
- **Migrate `AppModel` to `@Observable @MainActor final class AppModel`:**
  - Keep existing service dependencies (`Database`, `PollCoordinator`, `WorkerProcessClient`, `KeychainCredentialStore`, `GeocodingService`, `ConnectivityMonitor`, `TagTrailClock`) and testability.
  - Keep existing public methods/state used by `AppSmokeRunner` and `AppTests` intact or cleanly compatible (`test-app-services.sh` compiles `App/AppModel.swift` without `App/Views/`, so `AppModel` must not reference view types).
- **Live initial tracker enabling:**
  - In `activateGoogle(discover:)`, when `prior` devices in `live.sqlite` is empty (or none have `trackingEnabled == true` on initial setup—specifically `let hasExistingPrior = !prior.isEmpty`), default the first discovered tracker (`item.canonicID == found.first?.canonicID`) to `trackingEnabled: true` so scheduled polling works immediately after onboarding, matching demo mode and `README.md`.
- **1-second cooldown ticker:**
  - Run a lightweight `cooldownTask` only while `cooldownRemainingSeconds > 0` that decrements/recomputes from `coordinator.remainingCooldownMS()` once per second until 0, then cancels itself so idle CPU remains 0%.
- **Device selection cancellation & stale-task safety:**
  - Store `deviceSelectionTask: Task<Void, Never>?` in `selectDevice(_:)` and cancel it before starting a new device load; capture `requestedID` and verify `selectedDeviceID == requestedID` before applying `devices`, `observations`, `semanticPlace`, and `addresses`.
- **Window & fallback observation clarity:**
  - Keep `observations` strictly scoped to sightings matching the selected `historyWindow`, and track `latestObservation` separately across all history. When `observations.isEmpty` and `latestObservation != nil`, display an explicit empty-window state (*"No sightings in this window — last seen X ago"*) with one-click **"Show 24h"** / **"Show All"** recovery, while allowing `MapCanvasView` to render a dimmed, distinctly labeled *"Last known (outside filter)"* marker (`latestObservation`) so the user never loses sight of where the tracker last was without falsifying `"N sightings in 1h"`.
- **Multiple semantic place mappings per device:**
  - Expose `semanticPlaces: [SemanticPlace] = []` on `AppModel` (retaining computed `var semanticPlace: SemanticPlace? { semanticPlaces.first }` if needed), storing mappings keyed by `"app-place-\(device.id)-\(slug)"` while reading/updating legacy `"app-place-\(device.id)"` entries so users can map multiple semantic labels (Home, Office, School) per tracker without overwriting prior mappings.
- **Inline cached geocode loading & batch lookup:**
  - During `refreshObservations()`, look up cached `database.geocode(key:locale:)` entries for loaded geographic sightings (no network calls!) so `addresses` is populated immediately from SQLite for both the feed rows and inspector.
  - Keep live Apple `CLGeocoder` requests strictly opt-in (`isGeocodingEnabled`) and rate-paced (`GeocodingService` 60s spacing) for the currently selected sighting.
- **Browser & ChromeDriver diagnostics (`BrowserLocator`):**
  - Extend `BrowserLocator` to compute `browserMajorVersion(for browserURL: URL?)` for the *chosen* browser binary (not just the first auto-detected browser), detect `chromedriver --version` major version, expand `driverCandidates` to include PATH lookup (`/usr/bin/env which` or common Homebrew/user paths), and surface a clear match/mismatch badge in `BrowserSetupView`.
- **Mode switching & status notifications:**
  - Provide `dismissStatus()` and automatically clear transient success banners (e.g. `"CSV exported."`) after a few seconds or when starting a new action, while keeping actionable errors (authentication required, rate-limited, Keychain locked) visible with an inline recovery button (*Reconnect…*, *Open Settings*).

### 5.3 Revamped Desktop UI (`App/Views/`)
Split `App/Views/TagTrailViews.swift` into focused, clean view files under `App/Views/` (automatically picked up by `Package.swift` and `project.yml`, excluded from `test-app-services.sh` just like before):
- **`OnboardingView.swift`**:
  - Clean centered macOS welcome card inside the main window: TagTrail brand mark, crisp explanation of local SQLite + Keychain storage and unofficial Google Find Hub scope, primary CTA (**Try Demo**), secondary actions (**Sign in with Google…**, **Import `secrets.json`…**), inline error banner, and collapsible privacy/limitations disclosure.
  - Presents `BrowserSetupView` as a roomy sheet on the main window (`560×580`) and `.fileImporter` on the main window so macOS never clips or auto-dismisses the open panel.
- **`MainWorkspaceView.swift`** (3-pane `NavigationSplitView` + `.inspector` or `HSplitView` layout):
  - **Sidebar (`SidebarView.swift`)**:
    - Mode badge (`Demo Mode` with quick *Exit Demo* / *Connect Google* action, or `Google Find Hub` with connection dot + status).
    - Trackers list (`List(selection:)`): device name, network, active/paused toggle, relative last-report time, and count indicator.
    - Connection & Polling footer card: current state (`Ready`, `Polling…`, `No new data`, `Cooldown 42s`, `Offline`, `Auth Required`), next scheduled poll interval picker (`Off / 5m / 15m / 30m / 60m`), and `Poll Now` button.
  - **Center Map Canvas (`MapCanvasView.swift`)**:
    - MapKit `Map` with `.standard`, `.hybrid`, and `.imagery` (Satellite) style toggle.
    - Smooth camera handling: only auto-fits on initial device load, history-window change, or explicit **Fit Trail (`⌘0`)** / **Focus Selected** actions—never resetting the user's pan/zoom just because a row or pin was clicked! Double-clicking a sighting row or pressing "Focus" centers smoothly on that point.
    - Renders segmented dotted polylines (`Simplifier.segments`), historical pins, glowing/highlighted latest & selected pins, accuracy radius circle on the latest/selected geographic point, and user-mapped approximate semantic pins across `model.semanticPlaces`.
    - Floating top/bottom subtle HUD pills: non-intrusive trail legend, out-of-window notice (if active), and dismissible status/error toast.
  - **Right Timeline & Inspector (`SightingTimelineView.swift` & `SightingInspectorView.swift`)**:
    - Top bar: History window segmented control (`1h | 24h | 7d | All`), search field (`Search address, label, coordinates…` — scoped to the timeline list so polyline segment continuity on the map isn't distorted), and Simplified vs. Raw toggle.
    - Scrollable day-grouped `ScrollView` + `LazyVStack` sighting list displaying resolved/cached addresses inline, relative + absolute timestamps, accuracy badges, grouped count pills (`×N`), and semantic report badges.
    - Bottom **Selected Sighting Inspector**: full address or semantic label, copyable latitude/longitude coordinates (`NSPasteboard`), accuracy (`±N m`), altitude (if present), timestamp provenance (`provider` vs `unknown` fallback to ingestion time), and for `.semantic` sightings without a mapped coordinate, a one-click **"Map Approximate Location…"** trigger that opens Settings or an inline popover pre-filled with that semantic label.
- **`SettingsView.swift`** (Native macOS `TabView` Preferences window, `580×520`):
  - **Connection**: Live vs Demo status, Reconnect, Sign in with Google…, Import Credential Export…, Disconnect Google (confirmed), Exit Demo.
  - **Trackers**: Toggle tracking per device, view last attempt / last sync / last ingestion timestamps.
  - **Polling & Retention**: Automatic polling interval (`Off / 5 / 15 / 30 / 60 min`), History retention (`30d / 90d / 365d / Forever` with confirmation when shortening/changing), Simplified display toggle, Delete selected tracker history (confirmed).
  - **Privacy & Places**: Opt-in Apple reverse geocoding toggle with clear disclosure, Keychain/SQLite security notes, and Semantic Place Mappings list + add/edit/remove form supporting multiple labels per tracker.
- **`BrowserSetupView.swift`**:
  - Email validation, Chromium browser selector & auto-detection, ChromeDriver selector & auto-detection, **real Chromium major-version vs ChromeDriver major-version comparison** (e.g. `"Chrome 134 ↔ ChromeDriver 134 (Matched)"` or clear mismatch warning), and "What this does" disclosure.

### 5.4 Icon, Build Scripts, Vendor Source & Packaging
- **Icon (`scripts/make-icon.swift` + `Assets/TagTrail.icns`)**:
  - Update `make-icon.swift` (or inspect crop bounds of `Assets/tagtrail-logo.jpg`) so the inner squircle artwork fills the macOS squircle silhouette cleanly without an ugly dark outer border frame in the Dock/Finder.
- **Vendor source (`vendor/GoogleFindMyTools`)**:
  - Remove nested `vendor/GoogleFindMyTools/.git` and replace the broken gitlink index entry with tracked source files in git (keeping `vendor/GoogleFindMyTools/LICENSE`, `Auth/token_cache.py` TagTrail modification, and `UPSTREAM_INTEGRATION.md` exact commit reference `660be5395702ff7f1a6174f4ec4c865a57c7b527`).
- **Build & Bootstrap portability (`scripts/bootstrap.sh`, `scripts/generate-project.sh`, `scripts/build-app.sh`, `scripts/test-app-services.sh`)**:
  - Update `bootstrap.sh` and `generate-project.sh` from exact version equality (`==`) to minimum-version checks (`swift >= 6.0`, `xcodegen >= 2.46.0`, `uv >= 0.13.0`), using `sort -V`.
  - Cleanly commit the CLT `--disable-sandbox` fixes in `scripts/build-app.sh` and `scripts/test-app-services.sh` while keeping full-Xcode and CI compatibility.
  - Update `scripts/smoke_launch.py` and `AppSmokeRunner.swift` to reflect the `.regular` windowed app (still verifying `ps` process launch, `--self-test`, `--smoke-demo`, and new `AppModel` behaviors like initial live tracking and geocode cache preloading).
- **Release Packaging (`scripts/package.sh`, `scripts/package-release.sh` & `Makefile`)**:
  - Fix `scripts/package.sh` to copy `Assets/TagTrail.icns` into `$APP/Contents/Resources/TagTrail.icns` (matching `scripts/build-app.sh`).
  - After `make package` builds `dist/TagTrail-<arch>/TagTrail.app`, add `make release-assets` (`scripts/package-release.sh`) to produce:
    - `dist/TagTrail-<version>-macos-<arch>.zip` (via `ditto -c -k --keepParent`)
    - `dist/TagTrail-<version>-macos-<arch>.dmg` (via `hdiutil create` with Applications symlink inside a clean staging folder)
    - `dist/SHA256SUMS.txt`

### 5.5 GitHub CI, Releases & GitHub Pages (`hardiksethi22/tagtrail`)
- **Repository hygiene:**
  - Update `.gitignore` to ignore `.opencode/`, `browser-artifacts/`, `.superpowers/`, and local IDE clutter (untrack `.idea/` from git index, fold useful setup notes from `RUN.md` into `README.md` and remove duplicate `RUN.md`).
  - Refresh `README.md`, `VERIFICATION.md`, and `CHANGELOG.md` so all build/install/Gatekeeper steps and architecture match the new desktop app.
- **GitHub Actions (`.github/workflows/`):**
  - `ci.yml`: Runs on `push` / `pull_request` on `macos-15` (Apple Silicon `arm64`): runs `make bootstrap`, `make test`, `make package`, and `make smoke-packaged`.
  - `release.yml`: Triggers on `v*` tags (and `workflow_dispatch`): runs tests, packages `TagTrail.app`, creates `.dmg`, `.zip`, and `SHA256SUMS.txt`, and publishes them to the GitHub Release via `softprops/action-gh-release`.
  - `pages.yml`: Deploys `website/` (keeping internal `docs/superpowers/` specs/plans excluded) to GitHub Pages on push to `master` via `actions/upload-pages-artifact` + `actions/deploy-pages`.
- **GitHub Pages Site (`website/`):**
  - Static HTML/CSS/JS showcase & download site matching TagTrail's dark slate + luminous teal-to-indigo visual world (`Assets/tagtrail-logo.jpg`), adhering to `impeccable` Persuade standards:
    - Real interactive desktop preview showcasing the 3-pane MapKit workspace (clearly labeled synthetic demo data, no fake promises).
    - Direct download button fetching the latest GitHub Release `.dmg`/`.zip` dynamically via GitHub Releases API (with clean fallback to `https://github.com/hardiksethi22/tagtrail/releases/latest`).
    - Clear macOS Apple Silicon (`arm64`) installation & ad-hoc Gatekeeper instructions (`Open Anyway` / `xattr -dr com.apple.quarantine`), privacy guarantees (local SQLite, Keychain, zero telemetry), upstream GPLv3 attribution, and honest compatibility/limitations scope.

---

## 6. Left to the Builder

- Exact SwiftUI spacing, split-pane min/ideal widths, typography hierarchy, SF Symbol choices, and reduced-motion transitions.
- Adding tests in `AppTests/ServiceTests.swift` / `NativeServiceChecks.swift` / `AppSmokeRunner.swift` for any new `AppModel` helper methods (cooldown timer state, fallback window flag, geocode preload, `BrowserLocator` version parsing, initial live tracker selection).
- Capturing live rendered app screenshots during verification (`screencapture` or window launch check) and visual/browser inspection of `website/` before pushing and publishing the `v0.2.0` release.
