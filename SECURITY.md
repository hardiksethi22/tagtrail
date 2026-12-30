# Security and privacy

Use TagTrail only with trackers you own or are authorized to access. The
integration does not modify anti-stalking protections and is not a substitute
for them. The upstream Find Hub protocol is unofficial and may change or stop
working without notice.

## Credential storage

### macOS: encrypted local store (`0600`, AES-256-GCM)

Ad-hoc signed macOS builds change code-signing identity across rebuilds, which
causes macOS Keychain to issue repeated password prompts and fail background
reads. To eliminate Keychain prompts without storing credentials in plaintext,
TagTrail stores the Google credential bundle in a local **AES-256-GCM encrypted
file** inside the app's `0700` support directory with **`0600` file
permissions**.

Be clear about what this boundary does and does not protect:

- **Protects against:** other non-root local user accounts, accidental casual
  inspection of plaintext files on disk, and accidental leaks into SQLite, logs,
  command-line arguments, or crash reports.
- **Does not protect against:** a compromised process running under the same
  logged-in macOS user account or physical disk access when full-disk encryption
  is disabled. Enable **macOS FileVault** for full-disk encryption at rest.

Credentials are never stored in SQLite, passed through environment variables or
process arguments, or exposed on a listening port. The macOS Python worker
receives credentials exclusively over private `stdin` pipes, though it remains
trusted code once running and process separation does not guarantee memory
zeroization.

### Android: Android Keystore (`0600`, AES-256-GCM)

On Android, [`EncryptedCredentialStore.kt`](android/app/src/main/java/com/tagtrail/data/EncryptedCredentialStore.kt)
encrypts the serialized Find Hub credential bundle in `noBackupFilesDir` using
an **Android Keystore** AES-256-GCM master key, written atomically via temp file
sync and rename with `0600` POSIX permissions. Credential files are excluded
from cloud backup and device transfer rules.

## History database & sensitive local data

Never paste account credentials into a chat, commit them, or include them in a
bug report. Imported upstream `Auth/secrets.json` exports remain sensitive
files: import does not modify or delete the original.

The sighting history database (`tagtrail.sqlite` / `live.sqlite` on macOS,
`live.db` Room database on Android) is **not application-level encrypted**.
Geographic history and user-defined semantic places are sensitive. Restrictive
directory/file permissions (`0700`/`0600`) help isolate accounts, while
FileVault (macOS) and Android file-based encryption provide encryption at rest.
Deleting rows does not guarantee secure erasure from WAL files, backups,
filesystem snapshots, or flash storage.

## Browser sign-in isolation

TagTrail requires **no browser extension** and opens no listening localhost
port. Primary macOS sign-in runs inside a non-persistent `WKWebView`
(`GoogleWebSignInView.swift`) that clears cookies and storage on dismiss and
accepts `window.mm.setVaultSharedKeys(...)` messages only from the top frame of
`https://accounts.google.com` or `https://myaccount.google.com`.

Optional fallback CDP mode (`mode: "cdp"`, when explicitly selected) launches
a Chromium browser with a dedicated `0700` `auth-profile` directory and
`--remote-debugging-port=0` (bound to loopback `127.0.0.1` only), avoiding
`chromedriver` and `alert()` popups, though Google may reject debugged
sessions with `"This browser or app may not be secure."`.

## Network disclosure

- **Live polling & Play/Stop Sound:** contacts Google's Find Hub HTTPS and MCS
  push endpoints (`mtalk.google.com:5228`) directly from your device. There is
  no TagTrail backend or telemetry server.
- **Map tiles:** macOS MapKit contacts Apple's map services; Android MapLibre
  fetches public map tiles when online and falls back gracefully when offline.
- **Reverse geocoding (opt-in):** disabled by default. When explicitly enabled
  on macOS, report coordinates are sent to Apple's geocoder and cached locally
  by rounded grid and locale.
- **Permissions:** viewing recorded reports never requires the Mac's or phone's
  own GPS location or Bluetooth permission. Demo Mode runs entirely with
  synthetic fixtures and never accesses Google credentials.

## Incident reports, disconnect & signing

Share only sanitized error categories, OS/tool versions, architecture, and
reproduction steps. Do not share device names, account emails, tokens, key
material, credential-update events, precise coordinates, raw protobufs, private
history databases, or full worker transcripts.

Disconnecting cancels active work and clears stored connection credentials
without deleting retained sighting history. History deletion is a separate
confirmed action.

Public macOS releases are **ad-hoc signed** without an Apple Developer ID or
notarization; verify release downloads with `SHA256SUMS.txt`. Never disable
Gatekeeper globally, SIP, TLS validation, or other operating-system protections
to run TagTrail.
