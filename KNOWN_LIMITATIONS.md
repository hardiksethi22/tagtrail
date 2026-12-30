# Known limitations and acceptance boundaries

## Product boundaries

TagTrail records available reports while the app runs on an awake, connected
Mac (or via scheduled WorkManager polling on Android). It cannot promise a
fresh report on every poll, complete historical backfill, continuous GPS, a
fixed upstream cache duration, or immunity from account restrictions.

Google-paired JioTag 2 is **targeted**, not live-verified. Moto Tag, Chipolo ONE
Point, and other provider-supported trackers are compatibility candidates, not
verified devices. Discovery alone is not proof of geographic decryption. No
physical tracker has been live-verified in automated CI or build runs because
no authorized Google account or tracker hardware was supplied; live hardware
verification remains pending user testing.

### Sound relay & alerts scope

- **Play / Stop Sound** and **Movement Alerts** are implemented via the Find Hub
  **cloud relay** and local coordinate comparison.
- Direct **Bluetooth LE ringing from macOS**, precision finding (UWB), and
  continuous background listening when the Mac is asleep remain out of scope.
- Apple-paired JioTag, Apple Find My, cloud sync, a hosted web backend, Docker
  companions, and full geofence zone authoring remain out of scope.

### No hosted web app

A hosted web client cannot connect directly to Google Find Hub's raw TCP MCS
push channel (`mtalk.google.com:5228`) or non-CORS endpoints without routing
user tokens and E2EE decryption keys through a third-party server. TagTrail is
intentionally local-first; the GitHub Pages site provides only an offline
synthetic preview.

## Data & security boundaries

Missing timestamps and accuracy values remain missing. Provider timestamps may
denote report creation rather than physical detection. Repeated equivalent
reports without stable identities or timestamps cannot be distinguished
reliably. Semantic labels are approximate user annotations, never measured
coordinates.

Credential bundles are encrypted on disk (`0600` AES-256-GCM local store on
macOS; Android Keystore AES-256-GCM on Android), eliminating macOS Keychain
prompts on ad-hoc signed builds. History SQLite / Room databases are **not**
application-level encrypted; enable FileVault on macOS for full-disk
encryption at rest. Map tiles require network connectivity even in Demo Mode,
while the sighting feed stays usable offline. Reverse geocoding is opt-in and
rate-paced.

## Verification & distribution boundaries

- **macOS toolchain:** Local Command Line Tools builds on macOS with Swift 6+
  pin `SDKROOT` to `MacOSX26.5.sdk` (`scripts/sdk-env.sh`) because macOS 27+
  SDKs declare `@State` via an external `SwiftUIMacros.dylib` shipped only
  inside `Xcode.app`. Full Xcode UI testing is not claimed from SwiftPM builds.
- **macOS deployment & signing:** The macOS 14 deployment target and `arm64`
  packaging do not establish Intel compatibility or runtime testing on macOS
  14/15 hosts. Public macOS artifacts are **ad-hoc signed** without Developer ID
  notarization; first launch requires allowing the app or clearing quarantine.
- **Android signing, auth & hardware:** Embedded Android WebViews cannot run
  passkeys, and Chrome Custom Tabs cannot return `HttpOnly` `oauth_token`
  cookies or `window.mm.setVaultSharedKeys(...)` across origins; passkey and
  hardware-key users can sign in on TagTrail for macOS (direct Chromium
  browser via loopback CDP) and import `secrets.json` on Android. When
  repository keystore secrets are absent, CI release builds produce a
  **debug-signed** APK so every release remains installable (clearly labeled in
  the GitHub Release notes). Automated JVM unit tests verify golden crypto
  vectors and client logic, not physical Android device push reception.

See [VERIFICATION.md](VERIFICATION.md) for executed commands and recorded
results.
