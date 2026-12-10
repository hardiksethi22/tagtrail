import Foundation
import TagTrailCore

struct ProviderDevice: Sendable {
    let canonicID: String
    let name: String
    let network: String
}

struct ProviderPollResult: Sendable {
    let sightings: [Sighting]
    let rejectedCount: Int
}

struct BrowserAuthentication: Sendable {
    let accountName: String
    let driverURL: URL
    let chromeURL: URL?

    func workerConfiguration() throws -> Data {
        var object: [String: Any] = [
            "enabled": true,
            "chromedriver_path": driverURL.path,
            "artifact_directory": "browser-artifacts"
        ]
        if let chromeURL { object["chrome_binary"] = chromeURL.path }
        return try JSONSerialization.data(withJSONObject: object)
    }
}

/// Locates an already-installed Chromium-based browser and a user-supplied
/// ChromeDriver. TagTrail never downloads or installs either.
enum BrowserLocator {
    enum DriverCompatibility: Equatable, Sendable {
        case matched(Int)
        case mismatch(browser: Int, driver: Int)
        case unknown
    }

    /// Known Chromium-family app bundles, most Google-compatible first.
    private static let browserCandidates: [(name: String, path: String)] = [
        ("Google Chrome", "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"),
        ("Google Chrome (user)", NSHomeDirectory() + "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"),
        ("Brave Browser", "/Applications/Brave Browser.app/Contents/MacOS/Brave Browser"),
        ("Chromium", "/Applications/Chromium.app/Contents/MacOS/Chromium"),
        ("Microsoft Edge", "/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge"),
        ("Vivaldi", "/Applications/Vivaldi.app/Contents/MacOS/Vivaldi")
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

    /// First installed Chromium-family browser executable, if any.
    static func detectBrowser() -> URL? {
        browserCandidates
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
    case credentialsLocked
    case unsupportedDevice
    case rateLimited(until: Date?)
    case networkUnavailable
    case timeout
    case protocolError
    case decryptionError
    case internalError

    var errorDescription: String? {
        switch self {
        case .authenticationRequired: "Authentication is required. Reconnect your Google account."
        case .credentialsLocked: "Credentials are unavailable because Keychain access is locked or denied."
        case .unsupportedDevice: "This tracker is not supported by the current provider."
        case .rateLimited: "The provider is rate limiting requests."
        case .networkUnavailable: "The provider could not be reached."
        case .timeout: "The provider did not respond before the request timed out."
        case .protocolError: "The provider returned an invalid response."
        case .decryptionError: "The provider could not decrypt a location report."
        case .internalError: "The provider operation failed."
        }
    }

    var stateCode: String {
        switch self {
        case .authenticationRequired: "authentication-required"
        case .credentialsLocked: "credentials-locked"
        case .unsupportedDevice: "unsupported-device"
        case .rateLimited: "rate-limited"
        case .networkUnavailable: "network-unavailable"
        case .timeout: "timeout"
        case .protocolError: "protocol-error"
        case .decryptionError: "decryption-error"
        case .internalError: "internal-error"
        }
    }
}

protocol TrackerProvider: Sendable {
    var displayName: String { get }
    func authenticate(using browser: BrowserAuthentication?) async throws
    func discover() async throws -> [ProviderDevice]
    func poll(device: TrackerDevice) async throws -> ProviderPollResult
}
