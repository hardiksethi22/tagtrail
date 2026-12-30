import CryptoKit
import Darwin
import Foundation

enum CredentialStoreError: Error, LocalizedError {
    case invalidBundle
    case itemNotFound
    case storage(String)

    var errorDescription: String? {
        switch self {
        case .invalidBundle:
            "The credential export is incomplete or invalid."
        case .itemNotFound:
            "No saved Google credential bundle was found."
        case .storage(let message):
            "Encrypted local credential store error: \(message)"
        }
    }
}

struct LocalCredentialStore: Sendable {
    let supportDirectory: URL

    private static let keyFileName = ".credential-key"
    private static let credentialFileName = "credentials.enc"
    private static let appleSessionFileName = "apple-session.enc"
    private static let appleAccessoriesFileName = "apple-accessories.enc"
    private static let setupFileName = "setup.json"
    private static let keyByteCount = 32
    private static let maxBundleBytes = 512 * 1024
    static let maxAppleBytes = 4 * 1024 * 1024

    init(supportDirectory: URL? = nil) {
        self.supportDirectory = supportDirectory
            ?? (try? FileManager.default.url(
                for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false
            ))?.appendingPathComponent("TagTrail", isDirectory: true)
            ?? FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/TagTrail", isDirectory: true)
    }

    func save(_ data: Data, account: String = "google") throws {
        try Self.validate(data)
        try storeEncrypted(data, account: account)
    }

    func load(account: String = "google") throws -> Data {
        let data = try loadRaw(account: account)
        try Self.validate(data)
        return data
    }

    func saveWorkerUpdate(_ data: Data) throws {
        try Self.validateWorkerUpdate(data)
        guard let incoming = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CredentialStoreError.invalidBundle
        }
        var merged: [String: Any]
        do {
            let existing = try loadRaw(account: "google")
            guard let object = try JSONSerialization.jsonObject(with: existing) as? [String: Any] else {
                throw CredentialStoreError.invalidBundle
            }
            merged = object
        } catch CredentialStoreError.itemNotFound {
            merged = [:]
        }
        merged = Self.merge(merged, incoming)
        let updated = try JSONSerialization.data(withJSONObject: merged)
        try Self.validateWorkerUpdate(updated)
        try storeEncrypted(updated, account: "google")
    }

    func delete(account: String = "google") throws {
        if account == "google-setup" {
            try removeFileIfPresent(at: setupFileURL)
            return
        }
        try removeFileIfPresent(at: credentialFileURL(for: account))
        if account == "google" || account == "apple-session" || account == "apple-accessories" {
            try removeKeyIfNoEncryptedFilesRemain()
        }
    }

    func deleteConnectionItems() throws {
        var firstError: Error?
        for account in ["google", "google-setup"] {
            do { try delete(account: account) }
            catch { if firstError == nil { firstError = error } }
        }
        do { try removeKeyIfNoEncryptedFilesRemain() }
        catch { if firstError == nil { firstError = error } }
        if let firstError { throw firstError }
    }

    func saveAppleSession(_ data: Data) throws {
        try Self.validateAppleSession(data)
        try storeEncrypted(data, account: "apple-session")
    }

    func loadAppleSession() throws -> Data {
        let data = try loadRaw(account: "apple-session")
        try Self.validateAppleSession(data)
        return data
    }

    func deleteAppleSession() throws {
        try delete(account: "apple-session")
    }

    func saveAppleAccessories(_ data: Data) throws {
        try Self.validateAppleAccessories(data)
        try storeEncrypted(data, account: "apple-accessories")
    }

    func loadAppleAccessories() throws -> Data {
        let data = try loadRaw(account: "apple-accessories")
        try Self.validateAppleAccessories(data)
        return data
    }

    func deleteAppleAccessories() throws {
        try delete(account: "apple-accessories")
    }

    func deleteAppleItems() throws {
        var firstError: Error?
        for account in ["apple-session", "apple-accessories"] {
            do { try delete(account: account) }
            catch { if firstError == nil { firstError = error } }
        }
        do { try removeKeyIfNoEncryptedFilesRemain() }
        catch { if firstError == nil { firstError = error } }
        if let firstError { throw firstError }
    }

    static func validateAppleSession(_ data: Data) throws {
        guard data.count <= maxAppleBytes,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              !root.isEmpty else {
            throw CredentialStoreError.invalidBundle
        }
    }

    static func validateAppleAccessories(_ data: Data) throws {
        guard data.count <= maxAppleBytes,
              (try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]) != nil else {
            throw CredentialStoreError.invalidBundle
        }
    }

    static func validatedSetupUsername(_ raw: String) throws -> String {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.count <= 320, value.contains("@") else {
            throw CredentialStoreError.invalidBundle
        }
        return value
    }

    func saveSetupUsername(_ username: String) throws {
        let value = try Self.validatedSetupUsername(username)
        guard let data = try? JSONSerialization.data(withJSONObject: ["username": value]) else {
            throw CredentialStoreError.invalidBundle
        }
        try ensureSupportDirectory()
        try atomicWrite(data, to: setupFileURL)
    }

    func loadAuthenticationBundle() throws -> Data? {
        do {
            let data = try loadRaw(account: "google")
            try Self.validateWorkerUpdate(data)
            return data
        } catch CredentialStoreError.itemNotFound {
            guard let username = try loadSetupUsername() else { return nil }
            return try JSONSerialization.data(withJSONObject: ["username": username])
        }
    }

    func deleteSetupUsername() throws {
        try delete(account: "google-setup")
    }

    static func validate(_ data: Data) throws {
        guard data.count <= maxBundleBytes,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              nonemptyString(root, "username"),
              nonemptyString(root, "aas_token"),
              let fcm = root["fcm_credentials"] as? [String: Any],
              let gcm = fcm["gcm"] as? [String: Any],
              ["android_id", "security_token"].allSatisfy({ (gcm[$0] as? String).map { !$0.isEmpty && $0.allSatisfy(\.isNumber) } == true }),
              ["app_id", "token"].allSatisfy({ nonemptyString(gcm, $0) }),
              let fcmState = fcm["fcm"] as? [String: Any],
              let registration = fcmState["registration"] as? [String: Any],
              nonemptyString(registration, "token"),
              let installation = fcmState["installation"] as? [String: Any],
              nonemptyString(installation, "token"),
              nonemptyString(installation, "refresh_token"),
              let keys = fcm["keys"] as? [String: Any],
              ["private", "public", "secret"].allSatisfy({ nonemptyString(keys, $0) }),
              validKey(root["owner_key"]) || validKey(root["shared_key"]) else {
            throw CredentialStoreError.invalidBundle
        }
        for key in ["owner_key", "shared_key"] where root[key] != nil {
            guard validKey(root[key]) else { throw CredentialStoreError.invalidBundle }
        }
    }

    static func validateWorkerUpdate(_ data: Data) throws {
        let recognizedKeys = ["username", "aas_token", "fcm_credentials", "owner_key", "shared_key"]
        guard data.count <= maxBundleBytes,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              !root.isEmpty,
              Set(root.keys).isSubset(of: recognizedKeys) else {
            throw CredentialStoreError.invalidBundle
        }
        if let username = root["username"] as? String, username.isEmpty || username.count > 320 {
            throw CredentialStoreError.invalidBundle
        }
        if root["username"] != nil, !(root["username"] is String) {
            throw CredentialStoreError.invalidBundle
        }
        if root["aas_token"] != nil, !nonemptyString(root, "aas_token") {
            throw CredentialStoreError.invalidBundle
        }
        if root["fcm_credentials"] != nil, !(root["fcm_credentials"] is [String: Any]) {
            throw CredentialStoreError.invalidBundle
        }
        for key in ["owner_key", "shared_key"] where root[key] != nil {
            guard validKey(root[key]) else { throw CredentialStoreError.invalidBundle }
        }
    }

    private var keyFileURL: URL {
        supportDirectory.appendingPathComponent(Self.keyFileName)
    }

    private var setupFileURL: URL {
        supportDirectory.appendingPathComponent(Self.setupFileName)
    }

    private func credentialFileURL(for account: String) -> URL {
        if account == "google" {
            return supportDirectory.appendingPathComponent(Self.credentialFileName)
        }
        if account == "apple-session" {
            return supportDirectory.appendingPathComponent(Self.appleSessionFileName)
        }
        if account == "apple-accessories" {
            return supportDirectory.appendingPathComponent(Self.appleAccessoriesFileName)
        }
        let digest = SHA256.hash(data: Data(account.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        return supportDirectory.appendingPathComponent("credentials-\(digest).enc")
    }

    private func loadRaw(account: String) throws -> Data {
        let targetURL = credentialFileURL(for: account)
        guard FileManager.default.fileExists(atPath: targetURL.path) else {
            throw CredentialStoreError.itemNotFound
        }
        let combined: Data
        do {
            combined = try Data(contentsOf: targetURL)
        } catch {
            throw CredentialStoreError.storage("Unable to read saved credentials.")
        }
        let key = try loadExistingKey()
        do {
            let sealedBox = try AES.GCM.SealedBox(combined: combined)
            return try AES.GCM.open(sealedBox, using: key)
        } catch {
            throw CredentialStoreError.storage("Unable to decrypt saved credentials.")
        }
    }

    private func storeEncrypted(_ plaintext: Data, account: String) throws {
        try ensureSupportDirectory()
        let key = try loadOrCreateKey()
        let combined: Data
        do {
            let sealed = try AES.GCM.seal(plaintext, using: key)
            guard let bytes = sealed.combined else {
                throw CredentialStoreError.storage("Encryption produced an empty payload.")
            }
            combined = bytes
        } catch let error as CredentialStoreError {
            throw error
        } catch {
            throw CredentialStoreError.storage("Unable to encrypt credentials.")
        }
        try atomicWrite(combined, to: credentialFileURL(for: account))
    }

    private func loadSetupUsername() throws -> String? {
        guard FileManager.default.fileExists(atPath: setupFileURL.path) else {
            return nil
        }
        let data: Data
        do {
            data = try Data(contentsOf: setupFileURL)
        } catch {
            throw CredentialStoreError.storage("Unable to read setup metadata.")
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: String],
              let username = object["username"] else {
            throw CredentialStoreError.invalidBundle
        }
        return try Self.validatedSetupUsername(username)
    }

    private func loadExistingKey() throws -> SymmetricKey {
        guard FileManager.default.fileExists(atPath: keyFileURL.path) else {
            throw CredentialStoreError.storage("Local encryption key is missing.")
        }
        let data: Data
        do {
            data = try Data(contentsOf: keyFileURL)
        } catch {
            throw CredentialStoreError.storage("Unable to read local encryption key.")
        }
        guard data.count == Self.keyByteCount else {
            throw CredentialStoreError.storage("Local encryption key has an invalid length.")
        }
        return SymmetricKey(data: data)
    }

    private func loadOrCreateKey() throws -> SymmetricKey {
        if FileManager.default.fileExists(atPath: keyFileURL.path) {
            return try loadExistingKey()
        }
        let generated = SymmetricKey(size: .bits256)
        let keyData = generated.withUnsafeBytes { Data($0) }
        if try writeExclusiveIfMissing(keyData, to: keyFileURL) {
            return generated
        }
        return try loadExistingKey()
    }

    private func ensureSupportDirectory() throws {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: supportDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            if Darwin.chmod(supportDirectory.path, 0o700) != 0 {
                throw CredentialStoreError.storage("Could not restrict credential directory permissions.")
            }
            excludeFromBackup(supportDirectory)
        } catch let error as CredentialStoreError {
            throw error
        } catch {
            throw CredentialStoreError.storage("Could not create credential storage directory.")
        }
    }

    private func writeExclusiveIfMissing(_ data: Data, to url: URL) throws -> Bool {
        let fd = Darwin.open(url.path, O_WRONLY | O_CREAT | O_EXCL, S_IRUSR | S_IWUSR)
        if fd < 0 {
            if errno == EEXIST { return false }
            throw CredentialStoreError.storage("Could not create local encryption key (errno \(errno)).")
        }
        do {
            try writeAll(data, to: fd)
            _ = Darwin.fsync(fd)
            _ = Darwin.close(fd)
            guard Darwin.chmod(url.path, 0o600) == 0 else {
                throw CredentialStoreError.storage("Could not restrict encryption key permissions.")
            }
            excludeFromBackup(url)
            return true
        } catch {
            _ = Darwin.close(fd)
            _ = Darwin.unlink(url.path)
            throw error
        }
    }

    private func atomicWrite(_ data: Data, to targetURL: URL) throws {
        let tempURL = targetURL.deletingLastPathComponent()
            .appendingPathComponent(".\(targetURL.lastPathComponent).tmp.\(UUID().uuidString)")
        let fd = Darwin.open(tempURL.path, O_WRONLY | O_CREAT | O_EXCL, S_IRUSR | S_IWUSR)
        guard fd >= 0 else {
            throw CredentialStoreError.storage("Could not create temporary credential file (errno \(errno)).")
        }
        var closed = false
        do {
            try writeAll(data, to: fd)
            _ = Darwin.fsync(fd)
            guard Darwin.close(fd) == 0 else {
                closed = true
                throw CredentialStoreError.storage("Could not finalize credential file (errno \(errno)).")
            }
            closed = true
            guard Darwin.chmod(tempURL.path, 0o600) == 0 else {
                throw CredentialStoreError.storage("Could not restrict credential file permissions.")
            }
            guard Darwin.rename(tempURL.path, targetURL.path) == 0 else {
                throw CredentialStoreError.storage("Could not atomically replace credential file (errno \(errno)).")
            }
            excludeFromBackup(targetURL)
        } catch {
            if !closed { _ = Darwin.close(fd) }
            _ = Darwin.unlink(tempURL.path)
            throw error
        }
    }

    private func writeAll(_ data: Data, to fd: Int32) throws {
        try data.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return }
            var writtenTotal = 0
            while writtenTotal < rawBuffer.count {
                let pointer = baseAddress.advanced(by: writtenTotal)
                let written = Darwin.write(fd, pointer, rawBuffer.count - writtenTotal)
                if written < 0 {
                    if errno == EINTR { continue }
                    throw CredentialStoreError.storage("Could not write credential file (errno \(errno)).")
                }
                writtenTotal += written
            }
        }
    }

    private func removeFileIfPresent(at url: URL) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return }
        do {
            try fm.removeItem(at: url)
        } catch {
            throw CredentialStoreError.storage("Could not remove saved credential file.")
        }
    }

    private func removeKeyIfNoEncryptedFilesRemain() throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: supportDirectory.path) else { return }
        let items = (try? fm.contentsOfDirectory(atPath: supportDirectory.path)) ?? []
        if !items.contains(where: { $0.hasSuffix(".enc") }) {
            try removeFileIfPresent(at: keyFileURL)
        }
    }

    private func excludeFromBackup(_ url: URL) {
        var mutableURL = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutableURL.setResourceValues(values)
    }

    private static func merge(_ current: [String: Any], _ update: [String: Any]) -> [String: Any] {
        var result = current
        for (key, value) in update {
            if let currentObject = result[key] as? [String: Any],
               let updateObject = value as? [String: Any] {
                result[key] = merge(currentObject, updateObject)
            } else {
                result[key] = value
            }
        }
        return result
    }

    private static func nonemptyString(_ object: [String: Any], _ key: String) -> Bool {
        guard let value = object[key] as? String else { return false }
        return !value.isEmpty
    }

    private static func validKey(_ value: Any?) -> Bool {
        guard let encoded = value as? String, encoded.count.isMultiple(of: 2),
              encoded.allSatisfy(\.isHexDigit), let decoded = decodeHex(encoded) else { return false }
        return [16, 24, 32].contains(decoded.count)
    }

    private static func decodeHex(_ encoded: String) -> Data? {
        var result = Data(capacity: encoded.count / 2)
        var index = encoded.startIndex
        while index < encoded.endIndex {
            let next = encoded.index(index, offsetBy: 2)
            guard let byte = UInt8(encoded[index..<next], radix: 16) else { return nil }
            result.append(byte)
            index = next
        }
        return result
    }
}
