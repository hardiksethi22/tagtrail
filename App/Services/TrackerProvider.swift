#if canImport(AppKit)
import AppKit
#endif
import Foundation
import TagTrailCore

struct ProviderDevice: Sendable {
    let canonicID: String
    let name: String
    let network: String
    let kind: String?

    init(canonicID: String, name: String, network: String, kind: String? = nil) {
        self.canonicID = canonicID
        self.name = name
        self.network = network
        self.kind = kind
    }
}

struct ProviderPollResult: Sendable {
    let sightings: [Sighting]
    let rejectedCount: Int
}

struct BrowserAuthentication: Sendable {
    enum Mode: String, Sendable {
        case cdp
        case chromedriver
    }

    let mode: Mode
    let accountName: String
    let driverURL: URL?
    let chromeURL: URL?

    init(
        mode: Mode = .chromedriver,
        accountName: String = "",
        driverURL: URL? = nil,
        chromeURL: URL? = nil
    ) {
        self.mode = mode
        self.accountName = accountName
        self.driverURL = driverURL
        self.chromeURL = chromeURL
    }

    static func cdp(chromeURL: URL, accountName: String = "") -> BrowserAuthentication {
        BrowserAuthentication(mode: .cdp, accountName: accountName, driverURL: nil, chromeURL: chromeURL)
    }

    static func chromeDriver(accountName: String, driverURL: URL, chromeURL: URL? = nil) -> BrowserAuthentication {
        BrowserAuthentication(mode: .chromedriver, accountName: accountName, driverURL: driverURL, chromeURL: chromeURL)
    }

    func workerConfiguration() throws -> Data {
        var object: [String: Any] = [
            "enabled": true,
            "mode": mode.rawValue,
            "artifact_directory": "browser-artifacts"
        ]
        if mode == .chromedriver {
            guard let driverURL else { throw ProviderFailure.internalError }
            object["chromedriver_path"] = driverURL.path
        }
        if let chromeURL { object["chrome_binary"] = chromeURL.path }
        return try JSONSerialization.data(withJSONObject: object)
    }
}

struct WebAuthentication: Sendable {
    let oauthToken: String
    let vaultKeys: String
    let username: String

    func workerConfiguration() throws -> Data {
        var object: [String: Any] = [
            "oauth_token": oauthToken,
            "vault_keys": vaultKeys
        ]
        let trimmed = username.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            object["username"] = trimmed
        }
        return try JSONSerialization.data(withJSONObject: object)
    }
}

/// Locates an already-installed Chromium-based browser and a user-supplied
/// ChromeDriver. TagTrail never downloads or installs either.
enum BrowserLocator {
    struct InstalledBrowser: Identifiable, Equatable, Sendable {
        let name: String
        let url: URL
        let isDefault: Bool
        var id: String { url.standardizedFileURL.path }
    }

    enum DriverCompatibility: Equatable, Sendable {
        case matched(Int)
        case mismatch(browser: Int, driver: Int)
        case unknown
    }

    static let preferredBrowserKey = "TagTrail.preferredBrowserPath"

    private static let chromiumBundleIDs: Set<String> = [
        "com.google.chrome",
        "com.google.chrome.canary",
        "com.brave.browser",
        "com.brave.browser.beta",
        "org.chromium.chromium",
        "com.microsoft.edgemac",
        "com.vivaldi.vivaldi",
        "company.thebrowser.browser",
        "com.operasoftware.opera"
    ]

    /// Known Chromium-family app bundles.
    private static let browserCandidates: [(name: String, path: String)] = [
        ("Brave Browser", "/Applications/Brave Browser.app/Contents/MacOS/Brave Browser"),
        ("Google Chrome", "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"),
        ("Google Chrome (user)", NSHomeDirectory() + "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"),
        ("Chromium", "/Applications/Chromium.app/Contents/MacOS/Chromium"),
        ("Microsoft Edge", "/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge"),
        ("Vivaldi", "/Applications/Vivaldi.app/Contents/MacOS/Vivaldi"),
        ("Arc", "/Applications/Arc.app/Contents/MacOS/Arc"),
        ("Opera", "/Applications/Opera.app/Contents/MacOS/Opera"),
        ("Google Chrome Canary", "/Applications/Google Chrome Canary.app/Contents/MacOS/Google Chrome Canary")
    ]

    private static let driverCandidates = [
        "/opt/homebrew/bin/chromedriver",
        "/usr/local/bin/chromedriver",
        NSHomeDirectory() + "/.local/bin/chromedriver",
        NSHomeDirectory() + "/chromedriver"
    ]

    /// True when the URL resolves to an executable regular file (never a plain directory or `.app` folder).
    static func isExecutableRegularFile(at url: URL) -> Bool {
        let resolved = url.resolvingSymlinksInPath()
        guard let values = try? resolved.resourceValues(forKeys: [.isRegularFileKey, .isExecutableKey]) else {
            return false
        }
        return values.isRegularFile == true && values.isExecutable == true
    }

    /// Resolves a chosen executable path, extracting `Contents/MacOS/<executable>` if an `.app` bundle is selected.
    static func resolveExecutable(from url: URL) -> URL? {
        if url.pathExtension.lowercased() == "app",
           let executable = Bundle(url: url)?.executableURL,
           isExecutableRegularFile(at: executable) {
            return executable
        }
        return isExecutableRegularFile(at: url) ? url : nil
    }

    /// macOS default browser executable if it belongs to the Chromium family.
    static func defaultChromiumBrowser() -> URL? {
        #if canImport(AppKit)
        guard let probeURL = URL(string: "https://accounts.google.com"),
              let appURL = AppKit.NSWorkspace.shared.urlForApplication(toOpen: probeURL),
              let bundle = Bundle(url: appURL),
              let bundleID = bundle.bundleIdentifier?.lowercased(),
              chromiumBundleIDs.contains(bundleID),
              let executable = bundle.executableURL,
              isExecutableRegularFile(at: executable) else {
            return nil
        }
        return executable.standardizedFileURL
        #else
        return nil
        #endif
    }

    /// Explicitly chosen preferred browser stored in UserDefaults, if still executable.
    static func preferredBrowserURL() -> URL? {
        guard let saved = UserDefaults.standard.string(forKey: preferredBrowserKey),
              !saved.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return resolveExecutable(from: URL(fileURLWithPath: saved))?.standardizedFileURL
    }

    static func setPreferredBrowserURL(_ url: URL?) {
        if let url, let resolved = resolveExecutable(from: url) {
            UserDefaults.standard.set(resolved.standardizedFileURL.path, forKey: preferredBrowserKey)
        } else {
            UserDefaults.standard.removeObject(forKey: preferredBrowserKey)
        }
    }

    /// All installed Chromium-family browsers, with macOS default listed first.
    static func detectInstalledBrowsers() -> [InstalledBrowser] {
        let defaultURL = defaultChromiumBrowser()?.standardizedFileURL
        var seen = Set<String>()
        var results: [InstalledBrowser] = []
        if let defaultURL {
            let path = defaultURL.path
            seen.insert(path)
            results.append(InstalledBrowser(
                name: browserName(for: defaultURL) ?? defaultURL.lastPathComponent,
                url: defaultURL,
                isDefault: true
            ))
        }
        for candidate in browserCandidates {
            let url = URL(fileURLWithPath: candidate.path).standardizedFileURL
            guard !seen.contains(url.path), isExecutableRegularFile(at: url) else { continue }
            seen.insert(url.path)
            results.append(InstalledBrowser(
                name: candidate.name,
                url: url,
                isDefault: defaultURL == url
            ))
        }
        return results
    }

    /// Preferred Chromium browser: saved user pick, else macOS default Chromium browser, else first installed.
    static func detectBrowser() -> URL? {
        if let preferred = preferredBrowserURL() {
            return preferred
        }
        if let systemDefault = defaultChromiumBrowser() {
            return systemDefault
        }
        return browserCandidates
            .map { URL(fileURLWithPath: $0.path) }
            .first { isExecutableRegularFile(at: $0) }
    }

    static func browserName(for browserURL: URL?) -> String? {
        guard let browserURL else { return nil }
        if let matched = browserCandidates.first(where: { URL(fileURLWithPath: $0.path).standardizedFileURL == browserURL.standardizedFileURL }) {
            return matched.name
        }
        return browserURL.lastPathComponent
    }

    /// First executable ChromeDriver found on common paths or PATH, if any.
    static func detectDriver(searchPaths: [String]? = nil) -> URL? {
        let pathEntries = (ProcessInfo.processInfo.environment["PATH"] ?? "")
            .split(separator: ":")
            .map { String($0) + "/chromedriver" }
        let candidates = searchPaths ?? (driverCandidates + pathEntries)
        return candidates
            .map { URL(fileURLWithPath: $0) }
            .first { isExecutableRegularFile(at: $0) }
    }

    /// Chromium major version, used to explain ChromeDriver mismatches.
    static func browserMajorVersion(for browserURL: URL? = detectBrowser()) -> Int? {
        guard let browser = browserURL else { return nil }
        let info = browser
            .deletingLastPathComponent() // MacOS
            .deletingLastPathComponent() // Contents
            .appendingPathComponent("Info.plist")
        guard let data = try? Data(contentsOf: info),
              let raw = try? PropertyListSerialization.propertyList(from: data, format: nil),
              let plist = raw as? [String: Any] else { return nil }
        if let short = plist["CFBundleShortVersionString"] as? String,
           let major = parseMajorVersion(from: short), major >= 70 {
            return major
        }
        if let version = plist["CFBundleVersion"] as? String,
           let major = parseMajorVersion(from: version), major >= 70 {
            return major
        }
        if let short = plist["CFBundleShortVersionString"] as? String {
            return parseMajorVersion(from: short)
        }
        return nil
    }

    /// Queries `<driver> --version` to obtain ChromeDriver's Chromium major version.
    static func driverMajorVersion(for driverURL: URL) -> Int? {
        guard isExecutableRegularFile(at: driverURL) else { return nil }
        let process = Process()
        let output = Pipe()
        process.executableURL = driverURL
        process.arguments = ["--version"]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice

        final class Box: @unchecked Sendable {
            var data = Data()
        }
        let box = Box()
        let terminated = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in terminated.signal() }
        do {
            try process.run()
        } catch {
            return nil
        }

        // Drain stdout concurrently before wait to avoid pipe-buffer deadlocks.
        let pipeGroup = DispatchGroup()
        pipeGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            box.data = (try? output.fileHandleForReading.readToEnd()) ?? Data()
            pipeGroup.leave()
        }

        if terminated.wait(timeout: .now() + 2) == .timedOut {
            process.terminate()
            process.waitUntilExit()
            _ = pipeGroup.wait(timeout: .now() + 0.5)
            return nil
        }
        _ = pipeGroup.wait(timeout: .now() + 1)
        guard process.terminationStatus == 0,
              let text = String(data: box.data, encoding: .utf8) else { return nil }
        return parseMajorVersion(from: text)
    }

    static func parseMajorVersion(from raw: String) -> Int? {
        for token in raw.split(whereSeparator: { $0.isWhitespace }) {
            let parts = token.split(separator: ".")
            if parts.count >= 2, let major = Int(parts[0]), major > 0 {
                return major
            }
        }
        return nil
    }

    static func driverCompatibility(browserMajor: Int?, driverMajor: Int?) -> DriverCompatibility {
        guard let browserMajor, let driverMajor else { return .unknown }
        return browserMajor == driverMajor ? .matched(browserMajor) : .mismatch(browser: browserMajor, driver: driverMajor)
    }

    static func compatibility(browser: URL?, driver: URL?) -> DriverCompatibility {
        guard let driver else { return .unknown }
        return driverCompatibility(browserMajor: browserMajorVersion(for: browser), driverMajor: driverMajorVersion(for: driver))
    }
}

enum ProviderFailure: Error, LocalizedError, Sendable {
    case authenticationRequired
    case browserSignInRejected
    case credentialsLocked
    case unsupportedDevice
    case rateLimited(until: Date?)
    case networkUnavailable
    case timeout
    case timeoutAt(stage: String)
    case protocolError
    case decryptionError
    case internalError

    var errorDescription: String? {
        switch self {
        case .authenticationRequired: "Authentication is required. Reconnect your Google account."
        case .browserSignInRejected: "Google blocked sign-in in the debugged browser (“This browser or app may not be secure”). Try In-app sign-in (password/2FA) or import secrets.json under More sign-in options."
        case .credentialsLocked: "Credentials are unavailable from the encrypted local credential store."
        case .unsupportedDevice: "This tracker is not supported by the current provider."
        case .rateLimited: "The provider is rate limiting requests."
        case .networkUnavailable: "The provider could not be reached."
        case .timeout: "The provider did not respond before the request timed out."
        case .timeoutAt(let stage): Self.timeoutHint(for: stage)
        case .protocolError: "The provider returned an invalid response."
        case .decryptionError: "The provider could not decrypt a location report."
        case .internalError: "The provider operation failed."
        }
    }

    var stateCode: String {
        switch self {
        case .authenticationRequired, .browserSignInRejected: "authentication-required"
        case .credentialsLocked: "credentials-locked"
        case .unsupportedDevice: "unsupported-device"
        case .rateLimited: "rate-limited"
        case .networkUnavailable: "network-unavailable"
        case .timeout, .timeoutAt: "timeout"
        case .protocolError: "protocol-error"
        case .decryptionError: "decryption-error"
        case .internalError: "internal-error"
        }
    }

    static func timeoutHint(for stageCode: String?) -> String {
        switch stageCode {
        case "fcm-connecting", "reregistering-fcm":
            "The push connection to Google Find Hub timed out before completing registration. Retry or re-sign in if it persists."
        case "trail-requested", "current-requested":
            "Google Find Hub did not return a sighting before the timeout. The tracker may be out of range of nearby Android devices."
        default:
            "The tracker request timed out. No location was assumed."
        }
    }
}

protocol TrackerProvider: Sendable {
    var displayName: String { get }
    func authenticate(using browser: BrowserAuthentication?) async throws
    func discover() async throws -> [ProviderDevice]
    func poll(device: TrackerDevice) async throws -> ProviderPollResult
    func poll(device: TrackerDevice, onStage: (@Sendable (String) -> Void)?) async throws -> ProviderPollResult
    func startSound(device: TrackerDevice) async throws -> Bool
    func stopSound(device: TrackerDevice) async throws -> Bool
}

extension TrackerProvider {
    func poll(device: TrackerDevice, onStage: (@Sendable (String) -> Void)?) async throws -> ProviderPollResult {
        try await poll(device: device)
    }

    func startSound(device: TrackerDevice) async throws -> Bool {
        throw ProviderFailure.unsupportedDevice
    }

    func stopSound(device: TrackerDevice) async throws -> Bool {
        throw ProviderFailure.unsupportedDevice
    }
}
