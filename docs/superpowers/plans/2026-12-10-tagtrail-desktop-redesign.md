# TagTrail Desktop App & GitHub Release Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Convert TagTrail from a menu-bar-only applet into a polished pure-windowed macOS 14+ desktop app (`@Observable`, `NavigationSplitView`, native `Settings` scene), fix functional/repository/packaging bugs, and deploy CI, `.dmg`/`.zip` GitHub Releases (`v0.2.0`), and a GitHub Pages site (`website/`) on `hardiksethi22/tagtrail`.

**Architecture:** `TagTrailApp` drops `MenuBarExtra` and `LSUIElement` for `NSApplication.ActivationPolicy.regular`, hosting `RootContentView` (`OnboardingView` → `MainWorkspaceView`) inside `WindowGroup` and `SettingsView` inside a native `Settings` scene. `AppModel` migrates to `@Observable @MainActor` while keeping `TagTrailCore` and `worker/` protocol v1 unchanged, fixing device selection races, 1s cooldown ticks, geocode cache preloading, multi-label semantic mappings, honest empty-window filtering, and initial live tracker activation.

**Tech Stack:** Swift 6.4.2 (SwiftPM + XcodeGen), SwiftUI + AppKit + MapKit (`macOS 14.0+`), SQLite (`CSQLite`), Keychain, Python 3.12 (`worker/` + PyInstaller), GitHub Actions, GitHub Pages (`website/`).

**Spec:** `docs/superpowers/specs/2026-12-10-tagtrail-desktop-design.md`

## Global Constraints

- Target platform: native macOS `14.0+` (`AppKit` + `SwiftUI` + `MapKit`, never `UIKit`).
- Build toolchain: Command Line Tools (`/Library/Developer/CommandLineTools`) using SwiftPM (`--disable-sandbox` under CLT via `scripts/sdk-env.sh` `MacOSX26.5.sdk`), while keeping full Xcode / CI compatibility.
- Data & security invariants: `TagTrailCore.Database` owns SQLite writes (`demo.sqlite` and `live.sqlite` isolated); credentials stored only in Keychain; raw observations preserved and CSV exports always export raw observations; never fabricate coordinates or timestamps for semantic/undated reports.
- Licensing: preserve GPLv3 `vendor/GoogleFindMyTools/LICENSE`, copyright headers, `UPSTREAM_INTEGRATION.md`, and `THIRD_PARTY_NOTICES.txt` in git and packaged `.app` bundles.
- Ad-hoc signing only (`CODE_SIGN_IDENTITY = "-"`); no Developer ID secrets or notarization claims; live Google account/hardware verification remains explicitly unverified per `KNOWN_LIMITATIONS.md`.

## Review Focus

1. **Out-of-window fallback mislabeling:** Selecting `1h` when the newest sighting is days old must render `0 sightings in 1h` and an explicit empty-window state with a one-click jump action rather than misreporting `"1 group in 1h"`, while still displaying a dimmed `"Last known (outside filter)"` pin if `latestObservation` has coordinates.
2. **Rapid device switching race:** Switching trackers A → B quickly must cancel the in-flight refresh task for A and guard writes on `selectedDeviceID == requestedID` so A's SQLite results never overwrite B's feed or address cache.
3. **Auth cancellation & Demo ↔ Live transitions:** Cancelling browser auth from Onboarding or Settings, or exiting Demo mode, must never leave `onboardingComplete = true` without credentials or fail to restart/stop the polling scheduler cleanly.
4. **Menu/file-picker focus inside windowed app:** Opening `BrowserSetupView`, `.fileImporter`, or `Settings` (`⌘,`) must activate the app (`NSApp.activate(ignoringOtherApps: true)`), never clip or auto-dismiss on focus change, and disable data-dependent menu actions (`Export CSV`, `Poll Now`) when no tracker/onboarding is active.
5. **Fresh git clone & CI portability:** Cloning `hardiksethi22/tagtrail` on a fresh machine or GitHub Actions runner must include full `vendor/GoogleFindMyTools` source (with `Auth/token_cache.py` patch), succeed with newer `xcodegen >= 2.46.0` and `uv >= 0.13.0`, and copy `TagTrail.icns` into packaged release bundles.

---

## File Structure

- **Branch & Repo Hygiene / Vendor Fix:**
  - `.gitignore` — ignore `.opencode/`, `browser-artifacts/`, `.superpowers/`, local `.idea/` scratch files.
  - `vendor/GoogleFindMyTools/` — remove nested `.git`, remove broken gitlink index entry, commit tracked upstream source + `Auth/token_cache.py` patch.
  - Fold unique notes from `RUN.md` into `README.md`, remove duplicate `RUN.md` and untracked `.opencode/`, untrack `.idea/`.
- **Build, Icon & Release Tooling:**
  - `scripts/bootstrap.sh`, `scripts/generate-project.sh` — replace exact `==` version checks with `>=` minimum checks (`Swift >= 6.0`, `XcodeGen >= 2.46.0`, `uv >= 0.13.0`).
  - `scripts/build-app.sh`, `scripts/test-app-services.sh` — keep clean CLT `--disable-sandbox` behavior.
  - `scripts/make-icon.swift` + `Assets/TagTrail.icns` — crop the inner squircle of `Assets/tagtrail-logo.jpg` cleanly so Finder/Dock icons have no outer dark square border.
  - `scripts/package.sh` — copy `Assets/TagTrail.icns` into `dist/.../Contents/Resources/TagTrail.icns`.
  - `scripts/package-release.sh` & `Makefile` — create `TagTrail-<version>-macos-arm64.dmg`, `.zip`, and `SHA256SUMS.txt`.
  - `Info.plist` — remove `LSUIElement`, bump `CFBundleShortVersionString` to `0.2.0` (`CFBundleVersion` `2`).
- **Core App Model & Services (`App/` & `AppTests/`):**
  - `App/Services/TrackerProvider.swift` — upgrade `BrowserLocator` to detect PATH/Homebrew drivers, accept explicit browser URL for `browserMajorVersion(for:)`, and expose `driverMajorVersion(for:)` + `versionCompatibility(browser:driver:)`.
  - `App/AppModel.swift` — migrate to `@Observable @MainActor`, add 1s cooldown ticker, pre-load SQLite geocode cache on `refreshObservations()`, support multi-label `semanticPlaces: [SemanticPlace]`, track `showingOutOfWindowEmptyState` cleanly without faking `observations`, enable first discovered live tracker on fresh live onboarding (`prior.isEmpty`), cancel stale `selectDevice` tasks, add `searchQuery` filtering helper, `focusRequestToken`/`fitRequestToken`, `dismissStatus()`.
  - `AppTests/ServiceTests.swift`, `AppTests/PortableTestRunner.swift`, `App/AppSmokeRunner.swift` — add deterministic tests covering `AppModel` cooldown state, geocode cache preload, out-of-window empty-filter semantics, multi-label semantic mappings, initial live tracker selection, `BrowserLocator` version parsing, and rapid device switching.
- **Desktop UI Revamp (`App/TagTrailApp.swift` & `App/Views/`):**
  - `App/TagTrailApp.swift` — `NSApplication.shared.setActivationPolicy(.regular)`, `applicationShouldTerminateAfterLastWindowClosed(_:) -> false`, `WindowGroup("TagTrail", id: "main")`, native `Settings` scene, standard app/File/View/Window commands.
  - `App/Views/TagTrailTheme.swift` — brand palette (`TrailStyle`), `TrailBadge`, status badge helpers, coordinate/date formatting helpers.
  - `App/Views/RootContentView.swift` — switches smoothly between `OnboardingView` and `MainWorkspaceView`, owns `.fileImporter` & `.sheet(isPresented:)` cleanly at window root.
  - `App/Views/OnboardingView.swift` — spacious windowed onboarding with Try Demo, Sign in with Google…, Import credentials…, inline status, and privacy sheet/disclosure.
  - `App/Views/BrowserSetupView.swift` — Chromium + ChromeDriver picker with live major-version match indicator.
  - `App/Views/MainWorkspaceView.swift` — `NavigationSplitView` (sidebar + map canvas + `.inspector` / trailing timeline+inspector pane) with toolbar controls and keyboard shortcuts (`⌘R`, `⌘0`, `⌘E`, `⌘F`).
  - `App/Views/SidebarView.swift` — trackers list, live/demo status badge, quick tracker enable/disable toggle, connection health & next poll info.
  - `App/Views/MapCanvasView.swift` — persistent `MapPanel` (no camera reset on selection), map style picker (Standard / Hybrid / Satellite), explicit fit/focus camera animation, accuracy ring, segmented polyline, multi-label semantic markers, out-of-window last-known marker, legend & dismissible toast.
  - `App/Views/SightingTimelineView.swift` & `App/Views/SightingInspectorView.swift` — filter bar (`1h/24h/7d/All`), search bar, simplified/raw toggle, scrollable day-grouped feed with cached addresses inline, empty-window recovery card, and inspector with copyable coords, accuracy, altitude, provenance, and 1-click "Map Semantic Label…".
  - `App/Views/SettingsView.swift` — tabbed native Preferences (`Connection`, `Trackers`, `Polling & History`, `Privacy & Places`) supporting multiple semantic mappings per device.
  - Remove legacy monolithic `App/Views/TagTrailViews.swift`.
- **GitHub Website, CI/CD & Release (`website/`, `.github/workflows/`, Docs):**
  - `website/` (`index.html`, `styles.css`, `app.js`, `assets/`) — responsive landing & download page aligned with TagTrail's visual world (`Assets/tagtrail-logo.jpg`), interactive 3-pane demo preview, dynamic latest release fetch + fallback link, Gatekeeper instructions, privacy/GPLv3 disclosures.
  - `.github/workflows/ci.yml`, `release.yml`, `pages.yml`.
  - Update `README.md`, `VERIFICATION.md`, add `CHANGELOG.md`.

---

### Task 1: Branch Setup, Repo Cleanup & Tracked `vendor/GoogleFindMyTools`

**Files:**
- Modify: `.gitignore`
- Modify: `vendor/GoogleFindMyTools` (replace gitlink with tracked files, remove nested `.git`)
- Modify: `README.md` (absorb unique setup details from `RUN.md`)
- Delete: `RUN.md`, `.opencode/` (untracked scratch), untrack `.idea/`

**Interfaces:**
- Produces: clean branch `feat/desktop-app-revamp` where `git ls-files vendor/GoogleFindMyTools/Auth/token_cache.py` succeeds and a local `git archive` contains all upstream sources + TagTrail's patch.

- [ ] **Step 1: Create feature branch and snapshot uncommitted changes safely**

Run:
```bash
git checkout -b feat/desktop-app-revamp
```
Expected: Switched to a new branch `feat/desktop-app-revamp`.

- [ ] **Step 2: Verify `vendor/GoogleFindMyTools` diff and remove broken gitlink + nested `.git`**

Check `git -C vendor/GoogleFindMyTools diff` still matches `Auth/token_cache.py` memory-store patch, remove `vendor/GoogleFindMyTools/.git`, run `git rm --cached vendor/GoogleFindMyTools`, and remove `.pyc` / `__pycache__` inside `vendor/` before staging.

- [ ] **Step 3: Clean untracked scratch files & update `.gitignore`**

Update `.gitignore` to include `.opencode/`, `.superpowers/`, `.idea/`, `browser-artifacts/`, `*.pyc`, `__pycache__/`. Remove tracked `.idea/` entries with `git rm -r --cached .idea`, delete `.opencode/`, fold any unique setup details from `RUN.md` into `README.md` (deferred/finalized in Task 8, remove `RUN.md` now after verifying `README.md` covers ChromeDriver/browser detection).

- [ ] **Step 4: Commit vendor + repo hygiene**

Run:
```bash
git ls-files vendor/GoogleFindMyTools/Auth/token_cache.py vendor/GoogleFindMyTools/LICENSE
git status --short
```
Expected: Both files listed under `vendor/GoogleFindMyTools/`, no `modified content` submodule warnings.
Commit: `chore: vendor GoogleFindMyTools source with memory-cache patch and clean repo tracking`

---

### Task 2: Fix Build Portability, App Icon & Release Packaging Scripts

**Files:**
- Modify: `scripts/bootstrap.sh`
- Modify: `scripts/generate-project.sh`
- Modify: `scripts/make-icon.swift` -> regenerate `Assets/TagTrail.icns`
- Modify: `scripts/package.sh`
- Create: `scripts/package-release.sh`
- Modify: `Makefile`
- Modify: `Info.plist`

**Interfaces:**
- Produces: `make project`, `make icon`, `make build`, `make package`, `make release-assets` producing `dist/TagTrail-0.2.0-macos-arm64.dmg`, `dist/TagTrail-0.2.0-macos-arm64.zip`, and `dist/SHA256SUMS.txt`; `Info.plist` without `LSUIElement` and version `0.2.0` (`2`).

- [ ] **Step 1: Verify current breakage on `make project` / `make bootstrap`**

Run: `make project`
Expected: FAIL with `error: expected XcodeGen 2.46.0, found 2.49.0`.

- [ ] **Step 2: Update `scripts/bootstrap.sh` and `scripts/generate-project.sh` to minimum-version checks**

Add a `version_ge` helper using `sort -V` (`MIN_SWIFT="6.0"`, `MIN_XCODEGEN="2.46.0"`, `MIN_UV="0.13.0"`), keep `scripts/build-app.sh` and `scripts/test-app-services.sh` CLT `--disable-sandbox` support, and run `make project`.

- [ ] **Step 3: Update `scripts/make-icon.swift`, regenerate `Assets/TagTrail.icns`, and fix `scripts/package.sh`**

Inspect the squircle bounding rect inside `Assets/tagtrail-logo.jpg` (measure exact dark outer margin vs squircle edge) and crop cleanly before applying macOS continuous-corner squircle mask so the Dock icon has clean transparent corners without a dark outer frame. Update `scripts/package.sh` to copy `Assets/TagTrail.icns` into `$APP/Contents/Resources/TagTrail.icns`.

- [ ] **Step 4: Update `Info.plist`, add `scripts/package-release.sh` and `Makefile` `release-assets` target**

Remove `LSUIElement` from `Info.plist`, bump `CFBundleShortVersionString` to `0.2.0` and `CFBundleVersion` to `2`. Create `scripts/package-release.sh` building `.zip` (via `ditto`), `.dmg` (via `hdiutil create` with `/Applications` symlink), and `SHA256SUMS.txt`.

- [ ] **Step 5: Verify `make project`, `make icon`, `make build` and commit**

Run: `make project && make icon && make build`
Expected: Exit 0, `.build/TagTrail.app` and `.build/TagTrail-Dev.app` contain `Contents/Resources/TagTrail.icns` and `Info.plist` without `LSUIElement`.
Commit: `build: modernize tool version checks, icon framing, and dmg/zip release scripts`

---

### Task 3: Upgrade `BrowserLocator` & `AppModel` to `@Observable` with Full Functional Fixes (TDD)

**Files:**
- Modify: `App/Services/TrackerProvider.swift`
- Modify: `App/AppModel.swift`
- Modify: `AppTests/ServiceTests.swift`
- Modify: `AppTests/PortableTestRunner.swift`
- Modify: `App/AppSmokeRunner.swift`

**Interfaces:**
- Produces on `BrowserLocator`:
  - `static func detectDriver(searchPaths: [String] = ...) -> URL?`
  - `static func browserMajorVersion(for browserURL: URL? = detectBrowser()) -> Int?`
  - `static func driverMajorVersion(for driverURL: URL) -> Int?`
  - `enum DriverCompatibility: Equatable { case matched(Int), mismatch(browser: Int, driver: Int), unknown }`
  - `static func compatibility(browser: URL?, driver: URL?) -> DriverCompatibility`
- Produces on `AppModel` (`@Observable @MainActor final class AppModel`):
  - `private(set) var semanticPlaces: [SemanticPlace] = []` (plus computed `var semanticPlace: SemanticPlace? { semanticPlaces.first }`)
  - `private(set) var searchQuery: String = ""`
  - `var filteredGroups: [ObservationGroup]` (filters `visibleGroups` by `searchQuery` against `semanticLabel`, cached address, coordinates, and provenance)
  - `var isShowingOutOfWindowEmptyState: Bool` (`observations.isEmpty && latestObservation != nil`)
  - `private(set) var mapFitToken: Int = 0`, `private(set) var mapFocusToken: Int = 0`
  - `func setSearchQuery(_ query: String)`, `func requestMapFit()`, `func focusSelectedSighting()`, `func dismissStatus()`, `func jumpToLatestSightingWindow()`
  - `func saveSemanticPlace(label: String, coordinate: String) async`, `func deleteSemanticPlace(id: String) async`
  - `func applyResolvedGeocodeCacheForTests()` / automatic SQLite cache preloading in `refreshObservations()`
  - Helper `static func initialTrackingEnabled(existingDevices: [TrackerDevice], discoveredIndex: Int) -> Bool` (enables first device only when `existingDevices.isEmpty`).

- [ ] **Step 1: Write failing tests in `AppTests/ServiceTests.swift` & `AppTests/PortableTestRunner.swift`**

Add tests for:
1. `testInitialLiveTrackingEnablesFirstDeviceOnlyWhenNoPriorDevicesExist`
2. `testBrowserLocatorParsesMajorVersionsAndDetectsMismatch`
3. `testAppModelGeocodeCachePreloadAndOutOfWindowEmptyState`
4. `testAppModelMultipleSemanticPlacesAndSearchFiltering`
5. `testAppModelCooldownCountdownAndRapidDeviceSelection`

- [ ] **Step 2: Run `./scripts/test-app-services.sh` to verify tests fail**

Expected: FAIL with missing symbols on `BrowserLocator` / `AppModel`.

- [ ] **Step 3: Implement `BrowserLocator` enhancements in `App/Services/TrackerProvider.swift`**

Parse `CFBundleShortVersionString` for any chosen browser URL, run `chromedriver --version` cleanly (bounded short timeout) to extract ChromeDriver major version, search common paths + `PATH` for `chromedriver`.

- [ ] **Step 4: Migrate `AppModel` to `@Observable` and implement all functional fixes in `App/AppModel.swift`**

- Replace `ObservableObject` / `@Published` with `@Observable @MainActor`.
- Fix `activateGoogle(discover:)` initial tracking enablement (`prior.isEmpty && index == 0`).
- Add `cooldownTask` 1-second tick only while `cooldownRemainingSeconds > 0`.
- Keep `observations` strictly scoped to `historyWindow` (`latestObservation` tracked separately).
- Preload SQLite `geocode_cache` entries in `refreshObservations()` so feed rows show resolved addresses immediately without network calls.
- Support multiple `semanticPlaces: [SemanticPlace]` per device (preserving compatibility with legacy `"app-place-\(device.id)"` id).
- Cancel in-flight `deviceSelectionTask` on `selectDevice(_:)`, preserving selection consistency.
- Add `searchQuery` filtering, `dismissStatus()`, `requestMapFit()`, `focusSelectedSighting()`, `jumpToLatestSightingWindow()`.
- Update `AppSmokeRunner.swift` if needed so smoke checks cover the new behavior cleanly.

- [ ] **Step 5: Run `./scripts/test-swift.sh` and verify all tests pass**

Run: `make test-swift`
Expected: `PASS core ...`, `PASS TagTrail AppServiceChecks: 20 service tests` (or updated count), `PASS TagTrail self-test`, `PASS TagTrail smoke-demo`.
Commit: `feat: migrate AppModel to @Observable and fix polling, geocoding, window filter, and browser version checks`

---

### Task 4: Revamp `TagTrailApp` & Core Theme / Window Architecture

**Files:**
- Modify: `App/TagTrailApp.swift`
- Create: `App/Views/TagTrailTheme.swift`
- Create: `App/Views/RootContentView.swift`

**Interfaces:**
- Consumes: `AppModel` (`@Observable`)
- Produces: Pure windowed macOS `TagTrailApp` (`WindowGroup("TagTrail", id: "main")` + `Settings` scene + `.regular` activation policy + standard menus & shortcuts), shared `TrailStyle` tokens, `TrailBadge`, `StatusDot`, coordinate/date formatting helpers.

- [ ] **Step 1: Create `App/Views/TagTrailTheme.swift`**

Move and refine brand tokens (`TrailStyle`), `TrailBadge`, `ConnectionStatusBadge`, and cached `DateFormatter` / `RelativeDateTimeFormatter` / coordinate formatting helpers (avoiding recreating `DateFormatter` per row render!).

- [ ] **Step 2: Update `App/TagTrailApp.swift`**

Remove `MenuBarExtra`, set `NSApplication.shared.setActivationPolicy(.regular)` in `TagTrailAppDelegate`, implement `applicationShouldTerminateAfterLastWindowClosed(_:) -> false`, instantiate `@State private var model = AppModel()`, attach `.environment(model)` to `WindowGroup` and `Settings` scenes, preserve `--self-test` and `--smoke-demo` early exit before creating windows, and expose clean macOS commands (`Export CSV… ⌘E`, `Poll Now ⌘R`, `Fit Trail ⌘0`, `Focus Selected`, `Settings… ⌘,`).

- [ ] **Step 3: Create `App/Views/RootContentView.swift`**

Manage window-level `.fileImporter` (JSON credential import), onboarding-to-workspace transition, and global status alert/banner presentation without popover clipping.

- [ ] **Step 4: Update `project.yml` via `make project` (and keep temporary stub or proceed straight to Task 5 views before compiling executable)**

Note: Keep `App/` compiling cleanly at the end of Task 5 when all split views replace `TagTrailViews.swift`, or build modularly and compile right after Task 5. (Wait: let's keep every task compilable! In Task 4 we can keep temporary wrappers or split Onboarding + Workspace cleanly across Tasks 4–6 — actually, creating the complete set of modular view files cleanly and removing `TagTrailViews.swift` once all replacements are in place keeps `swift build` green cleanly!)

---

### Task 5: Implement Onboarding, Browser Setup & Native Tabbed Settings Views

**Files:**
- Create: `App/Views/OnboardingView.swift`
- Create: `App/Views/BrowserSetupView.swift`
- Create: `App/Views/SettingsView.swift`

**Interfaces:**
- Consumes: `AppModel`, `BrowserLocator`, `TrailStyle`, `TrailBadge`
- Produces: Full-window `OnboardingView`, `BrowserSetupView` sheet with major-version match badge, and native tabbed `SettingsView` (`Connection`, `Trackers`, `Polling & History`, `Privacy & Places`).

- [ ] **Step 1: Build `App/Views/OnboardingView.swift`**

Spacious two-column or centered hero card inside the main window: brand mark, crisp explanation of local SQLite + Keychain and unofficial Find Hub scope, prominent **Try Demo** CTA, **Sign in with Google…** and **Import existing credentials…** buttons, loading indicator with Cancel when browser auth is running, inline dismissible error banner, and privacy/limitations disclosure.

- [ ] **Step 2: Build `App/Views/BrowserSetupView.swift`**

Email field with live validation, Chromium browser picker + detected browser/version, ChromeDriver picker + detected driver/version, explicit match status pill (`Matched`, `Version mismatch — update ChromeDriver`, or `Not selected`), and "What this does" disclosure.

- [ ] **Step 3: Build `App/Views/SettingsView.swift`**

Native macOS `TabView` Preferences window (`580×520`):
- **Connection tab:** Demo/Live mode card, Reconnect / Sign in with Google… / Import credentials… / Exit Demo / Disconnect Google (confirmed).
- **Trackers tab:** Per-tracker switch toggles with network badge, last report time, last sync time, and initial-selection guidance.
- **Polling & Retention tab:** Polling interval picker (`Off/5/15/30/60m`), retention picker (`30d/90d/365d/Forever` with confirmation), Simplified grouping toggle, Delete Selected Tracker History (confirmed).
- **Privacy & Places tab:** Opt-in Apple reverse geocoding toggle, security model summary, and multi-label Semantic Place Mappings list + add/edit/remove form.

---

### Task 6: Implement Revamped 3-Pane Workspace (`MainWorkspaceView`, `SidebarView`, `MapCanvasView`, `SightingTimelineView`, `SightingInspectorView`)

**Files:**
- Create: `App/Views/MainWorkspaceView.swift`
- Create: `App/Views/SidebarView.swift`
- Create: `App/Views/MapCanvasView.swift`
- Create: `App/Views/SightingTimelineView.swift`
- Create: `App/Views/SightingInspectorView.swift`
- Delete: `App/Views/TagTrailViews.swift`

**Interfaces:**
- Consumes: `AppModel`, `TrailStyle`, `Simplifier`, `ObservationGroup`, `Sighting`, `SemanticPlace`
- Produces: Complete 3-pane macOS desktop workspace with non-resetting map camera, search/filter timeline, cached-address rows, empty-window CTA, and detailed sighting inspector with copy & semantic mapping popover.

- [ ] **Step 1: Create `SidebarView.swift`**

Navigation sidebar showing Demo/Live mode banner, Trackers list with selection, tracking status indicator & quick toggle, last-report relative age, and bottom Connection & Sync status card (1s live cooldown progress, network status, quick Poll Now button, Settings link).

- [ ] **Step 2: Create `MapCanvasView.swift`**

Persistent `Map(position:)` without `.id(fitToken)` destruction:
- Fits camera on initial device load, `model.mapFitToken` increment (`⌘0` or toolbar Fit button), or `historyWindow` change.
- Smoothly centers camera when `model.mapFocusToken` increments (double-click feed row or click Focus button) without resetting zoom on simple row clicks.
- Supports `.standard`, `.hybrid`, and `.imagery` map styles via compact floating map-style menu/segmented toggle.
- Plots segmented dotted polylines (`Simplifier.segments`), historical pins, emphasized selected/latest pins, accuracy circle on latest/selected geographic point, all `model.semanticPlaces` pins, and an optional dimmed *"Last known (outside filter)"* marker when `isShowingOutOfWindowEmptyState` is true.
- Renders compact floating legend and dismissible status toast.

- [ ] **Step 3: Create `SightingTimelineView.swift` and `SightingInspectorView.swift`**

- `SightingTimelineView`: segmented `1h | 24h | 7d | All` picker, `SearchField` (`⌘F`), Simplified vs. Raw toggle, `ScrollView` wrapping day-grouped `LazyVStack` of `SightingRow` showing preloaded/resolved addresses inline, double-click to focus on map, and empty-window recovery card (*"No sightings in 1h — Latest sighting was X ago"* with *"Show 24h"* / *"Show All"* buttons).
- `SightingInspectorView`: shows full resolved address or semantic label, copyable lat/lon (`NSPasteboard` with "Copied" confirmation), accuracy (`±N m`), altitude (if present), timestamp provenance (`Provider timestamp` vs `Ingestion fallback`), and for `.semantic` sightings, an inline **"Map Approximate Place…"** popover pre-filled with `semanticLabel`.

- [ ] **Step 4: Create `MainWorkspaceView.swift`, remove `TagTrailViews.swift`, regenerate Xcode project and verify build & full test suite**

Run: `make project && make test && make build`
Expected: Exit 0, zero warnings/errors on `TagTrail`, all CoreChecks + AppServiceChecks + `--self-test` + `--smoke-demo` + 31 worker tests pass!
Commit: `feat: revamp TagTrail into full windowed macOS NavigationSplitView desktop app`

---

### Task 7: Visual & Runtime Verification of the Desktop App

**Files:**
- Modify (if needed): `scripts/smoke_launch.py` (ensure windowed `.regular` launch check passes cleanly)

- [ ] **Step 1: Run `make package` and `make smoke-packaged`**

Run: `make package && make smoke-packaged`
Expected: Exit 0, `TagTrail.app` packaged with `TagTrail.icns`, `tagtrail-worker`, GPLv3 notices, Mach-O `<= 14.0` verified, relocated smoke tests and launch `ps` pass.

- [ ] **Step 2: Launch `TagTrail` in Demo mode and inspect rendered GUI**

Launch `.build/TagTrail-Dev.app` in demo mode briefly, verify a real window appears in WindowServer (`CGWindowListCopyWindowInfo` / `osascript` or `screencapture`), inspect rendered screenshot via `read_file` to verify layout, contrast, map, sidebar, timeline, inspector, and Settings window, then cleanly quit the demo instance.

- [ ] **Step 3: Run `make release-assets` and inspect `.dmg` and `.zip` contents**

Run: `make release-assets`
Expected: `dist/TagTrail-0.2.0-macos-arm64.dmg`, `dist/TagTrail-0.2.0-macos-arm64.zip`, `dist/SHA256SUMS.txt` generated and verified.
Commit any fixes made during visual verification.

---

### Task 8: Build GitHub Pages Landing/Download Site (`website/`)

**Files:**
- Create: `website/index.html`
- Create: `website/styles.css`
- Create: `website/app.js`
- Create: `website/assets/icon.png` (exported cleanly from squircle logo)

- [ ] **Step 1: Design & implement `website/` following `impeccable` Persuade standards**

- Dark slate aesthetic matching `Assets/tagtrail-logo.jpg` (`#0c111b` / `#131a28` surfaces, `#08c5b6` teal → `#4f63eb` indigo accents, crisp typography, high contrast, zero generic SaaS card slop).
- Interactive macOS desktop app preview showing realistic synthetic demo tracker data (Demo Keyring & Demo Backpack in San Francisco) with clickable tracker switch and time-window tabs so visitors can feel how TagTrail works.
- Direct **Download for macOS (Apple Silicon)** button wired to `https://api.github.com/repos/hardiksethi22/tagtrail/releases/latest` (auto-resolving the `.dmg` asset URL and version badge, with fallback to `https://github.com/hardiksethi22/tagtrail/releases/latest`).
- Honest section covering privacy & storage (local SQLite, macOS Keychain, optional Apple geocoding), ad-hoc Gatekeeper install instructions (`Open Anyway` or `xattr -dr com.apple.quarantine /Applications/TagTrail.app`), Chrome/ChromeDriver setup guide, and GPLv3 upstream attribution (`leonboe1/GoogleFindMyTools`).

- [ ] **Step 2: Visually verify `website/` across desktop and mobile viewports**

Serve `website/` locally (or open in headless Chrome/Playwright/browse MCP if available) and inspect desktop + mobile layouts, contrast, interactive demo tabs, and zero console errors.
Commit: `feat: add TagTrail showcase and download website for GitHub Pages`

---

### Task 9: GitHub Workflows, Documentation, Merge & Deploy to `hardiksethi22/tagtrail`

**Files:**
- Create: `.github/workflows/ci.yml`
- Create: `.github/workflows/release.yml`
- Create: `.github/workflows/pages.yml`
- Modify: `README.md`, `VERIFICATION.md`, `UPSTREAM_INTEGRATION.md`, `KNOWN_LIMITATIONS.md`
- Create: `CHANGELOG.md`

- [ ] **Step 1: Add `.github/workflows/ci.yml`, `release.yml`, and `pages.yml`**

- `ci.yml`: `on: [push, pull_request]` on `macos-15`, installs `xcodegen` and `uv` via Homebrew, runs `make bootstrap`, `make test`, `make package`, `make smoke-packaged`.
- `release.yml`: `on: push: tags: ["v*"]` and `workflow_dispatch`, runs tests, packages `.dmg` + `.zip` + `SHA256SUMS.txt`, creates/updates GitHub Release with `softprops/action-gh-release`.
- `pages.yml`: `on: push: branches: [master]` (when `website/**` changes) and `workflow_dispatch`, uploads `website/` artifact and deploys via `actions/deploy-pages`.

- [ ] **Step 2: Update `README.md`, `VERIFICATION.md`, `CHANGELOG.md` with fresh measured evidence**

Document the new windowed desktop app, keyboard shortcuts, installation & Gatekeeper instructions, build commands, and verified test runs cleanly.

- [ ] **Step 3: Run full code review (`code-reviewer` subagent) + final test & packaging verification**

Run `make test && make package && make smoke-packaged && make release-assets` after final edits; dispatch `code-reviewer` on the branch diff and resolve any Critical/Important findings.

- [ ] **Step 4: Merge to `master`, push to `origin`, tag & release `v0.2.0`, and deploy GitHub Pages**

Run:
```bash
git checkout master && git merge --ff-only feat/desktop-app-revamp
git push origin master
git tag -a v0.2.0 -m "TagTrail 0.2.0"
git push origin v0.2.0
```
Wait for/trigger or upload release assets (`dist/TagTrail-0.2.0-macos-arm64.dmg`, `.zip`, `SHA256SUMS.txt`) and enable/verify GitHub Pages + Actions workflow runs via `gh`!
