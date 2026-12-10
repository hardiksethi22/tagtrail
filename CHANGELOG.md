# Changelog

All notable changes to TagTrail are documented in this file.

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
