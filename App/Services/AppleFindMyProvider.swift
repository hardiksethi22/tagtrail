import Foundation
import TagTrailCore

struct AppleLoginOutcome: Equatable, Sendable {
    enum Status: String, Equatable, Sendable {
        case authenticated
        case requires2FA = "requires_2fa"
    }

    let status: Status
    let method: String?
    let email: String?
    let findmyReady: Bool
    let message: String?

    init(
        status: Status,
        method: String? = nil,
        email: String? = nil,
        findmyReady: Bool = false,
        message: String? = nil
    ) {
        self.status = status
        self.method = method
        self.email = email
        self.findmyReady = findmyReady
        self.message = message
    }
}

private struct AppleWorkerDeviceResult: Decodable {
    let id: String
    let name: String
    let network: String
    let kind: String?
}

private struct AppleWorkerDeviceListResult: Decodable {
    let devices: [AppleWorkerDeviceResult]?
}

struct AppleFindMyProvider: TrackerProvider {
    let credentials: LocalCredentialStore
    let transport: WorkerProcessClient
    let clock: any TagTrailClock
    var displayName: String { "Apple Find My" }

    static let maxRawAccessoryBytes = 2_500_000

    init(
        credentials: LocalCredentialStore,
        transport: WorkerProcessClient,
        clock: any TagTrailClock = SystemTagTrailClock()
    ) {
        self.credentials = credentials
        self.transport = transport
        self.clock = clock
    }

    func authenticate(using browser: BrowserAuthentication?) async throws {
        throw ProviderFailure.authenticationRequired
    }

    func login(
        email: String,
        password: String,
        onStage: (@Sendable (String) -> Void)? = nil
    ) async throws -> AppleLoginOutcome {
        let trimmedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedEmail.isEmpty, !password.isEmpty else {
            throw ProviderFailure.authenticationRequired
        }
        let existingBundle = try matchingSessionIfPresent(for: trimmedEmail)
        let authData = try JSONSerialization.data(withJSONObject: [
            "email": trimmedEmail,
            "password": password
        ])
        let events = try await perform(
            WorkerRequest(
                command: .appleLogin,
                timeoutMS: 120_000,
                credentialBundle: existingBundle,
                appleAuth: authData
            ),
            hardTimeout: .seconds(135),
            onStage: onStage ?? { _ in }
        )
        return try decodeLoginOutcome(events, fallbackEmail: trimmedEmail)
    }

    func submit2FA(
        code: String,
        method: String? = nil,
        onStage: (@Sendable (String) -> Void)? = nil
    ) async throws -> AppleLoginOutcome {
        let trimmedCode = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedCode.isEmpty else {
            throw ProviderFailure.authenticationRequired
        }
        let session = try loadSession()
        let savedEmail = Self.extractEmail(from: session)
        var authObject: [String: Any] = ["code": trimmedCode]
        if let method = method?.trimmingCharacters(in: .whitespacesAndNewlines), !method.isEmpty {
            authObject["method"] = method
        }
        let authData = try JSONSerialization.data(withJSONObject: authObject)
        let events = try await perform(
            WorkerRequest(
                command: .appleSubmit2FA,
                timeoutMS: 120_000,
                credentialBundle: session,
                appleAuth: authData
            ),
            hardTimeout: .seconds(135),
            onStage: onStage ?? { _ in }
        )
        return try decodeLoginOutcome(events, fallbackEmail: savedEmail)
    }

    func parseAccessory(
        filename: String,
        data: Data
    ) async throws -> (id: String, name: String, model: String, mappingData: Data) {
        guard !data.isEmpty, data.count <= Self.maxRawAccessoryBytes else {
            throw CredentialStoreError.invalidBundle
        }
        let payload = try JSONSerialization.data(withJSONObject: [
            "filename": filename,
            "data_base64": data.base64EncodedString()
        ])
        let events = try await perform(
            WorkerRequest(
                command: .parseAccessory,
                timeoutMS: 30_000,
                accessoryData: payload
            ),
            hardTimeout: .seconds(40)
        )
        guard let terminal = events.last(where: { $0.name == "result" }),
              let object = try? JSONSerialization.jsonObject(with: terminal.payload) as? [String: Any] else {
            throw ProviderFailure.protocolError
        }
        let entryBase: [String: Any]
        if let nested = object["accessory"] as? [String: Any] {
            entryBase = nested
        } else if let mapping = object["mapping"] as? [String: Any] {
            entryBase = mapping
        } else {
            entryBase = object
        }
        guard let id = ((object["id"] as? String) ?? (entryBase["id"] as? String))?.trimmingCharacters(in: .whitespacesAndNewlines),
              !id.isEmpty else {
            throw ProviderFailure.protocolError
        }
        let fallbackName = URL(fileURLWithPath: filename).deletingPathExtension().lastPathComponent
        let rawName = ((object["name"] as? String) ?? (entryBase["name"] as? String))?.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = (rawName?.isEmpty == false) ? rawName! : (fallbackName.isEmpty ? id : fallbackName)
        let rawModel = ((object["model"] as? String) ?? (entryBase["model"] as? String))?.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = (rawModel?.isEmpty == false) ? rawModel! : "AirTag"

        var storedEntry = entryBase
        storedEntry["id"] = id
        storedEntry["name"] = name
        storedEntry["model"] = model
        let mappingData = try JSONSerialization.data(withJSONObject: storedEntry, options: [.sortedKeys])

        var existing = try loadAccessoriesArray()
        if let index = existing.firstIndex(where: { ($0["id"] as? String) == id }) {
            existing[index] = storedEntry
        } else {
            existing.append(storedEntry)
        }
        let encodedArray = try JSONSerialization.data(withJSONObject: existing)
        try credentials.saveAppleAccessories(encodedArray)
        return (id: id, name: name, model: model, mappingData: mappingData)
    }

    func listAccessories() throws -> [AppleAccessorySummary] {
        let items = try loadAccessoriesArray()
        return items.compactMap { entry in
            guard let id = (entry["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !id.isEmpty else { return nil }
            let rawName = (entry["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = (rawName?.isEmpty == false) ? rawName! : id
            let rawModel = (entry["model"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let model = (rawModel?.isEmpty == false) ? rawModel! : "AirTag"
            return AppleAccessorySummary(id: id, name: name, model: model)
        }
    }

    func removeAccessory(id: String) throws {
        var existing = try loadAccessoriesArray()
        existing.removeAll { ($0["id"] as? String) == id }
        if existing.isEmpty {
            try credentials.deleteAppleAccessories()
        } else {
            let encoded = try JSONSerialization.data(withJSONObject: existing)
            try credentials.saveAppleAccessories(encoded)
        }
    }

    func savedAccountEmail() -> String? {
        guard let session = try? credentials.loadAppleSession() else { return nil }
        return Self.extractEmail(from: session)
    }

    func discover() async throws -> [ProviderDevice] {
        let bundle = try mergedCredentialBundle()
        let events = try await perform(
            WorkerRequest(command: .listDevices, timeoutMS: 45_000, credentialBundle: bundle),
            hardTimeout: .seconds(60)
        )
        guard let terminal = events.last(where: { $0.name == "result" }),
              let decoded = try? JSONDecoder().decode(AppleWorkerDeviceListResult.self, from: terminal.payload),
              let devices = decoded.devices else {
            throw ProviderFailure.protocolError
        }
        return devices.map { device in
            let resolvedKind = device.kind ?? (device.id.hasPrefix("airtag:") ? "airtag" : (device.id.hasPrefix("icloud:") ? "icloud" : nil))
            return ProviderDevice(
                canonicID: device.id,
                name: device.name,
                network: device.network.isEmpty ? displayName : device.network,
                kind: resolvedKind
            )
        }
    }

    func poll(device: TrackerDevice) async throws -> ProviderPollResult {
        try await poll(device: device, onStage: nil)
    }

    func poll(device: TrackerDevice, onStage: (@Sendable (String) -> Void)?) async throws -> ProviderPollResult {
        let bundle = try mergedCredentialBundle()
        let events = try await perform(
            WorkerRequest(command: .poll, timeoutMS: 60_000, credentialBundle: bundle, deviceID: device.canonicID),
            hardTimeout: .seconds(75),
            onStage: onStage ?? { _ in }
        )
        guard let terminal = events.last(where: { $0.name == "result" }) else {
            throw ProviderFailure.protocolError
        }
        return try GoogleTrackerProvider.normalizedPoll(
            payload: terminal.payload,
            device: device,
            ingestedAtMS: Int64(clock.now.timeIntervalSince1970 * 1000)
        )
    }

    func startSound(device: TrackerDevice) async throws -> Bool {
        if Self.isAirTag(device) {
            throw ProviderFailure.unsupportedDevice
        }
        let bundle = try mergedCredentialBundle()
        let events = try await perform(
            WorkerRequest(command: .startSound, timeoutMS: 20_000, credentialBundle: bundle, deviceID: device.canonicID),
            hardTimeout: .seconds(30)
        )
        guard let terminal = events.last(where: { $0.name == "result" }),
              let object = try? JSONSerialization.jsonObject(with: terminal.payload) as? [String: Any] else {
            throw ProviderFailure.protocolError
        }
        return (object["acknowledged"] as? Bool) ?? false
    }

    func stopSound(device: TrackerDevice) async throws -> Bool {
        throw ProviderFailure.unsupportedDevice
    }

    static func isAirTag(_ device: TrackerDevice) -> Bool {
        device.canonicID.hasPrefix("airtag:") || device.id.hasPrefix("apple-airtag:")
    }

    private func decodeLoginOutcome(_ events: [WorkerEvent], fallbackEmail: String?) throws -> AppleLoginOutcome {
        guard let terminal = events.last(where: { $0.name == "result" }),
              let object = try? JSONSerialization.jsonObject(with: terminal.payload) as? [String: Any],
              let rawStatus = object["status"] as? String else {
            throw ProviderFailure.protocolError
        }
        if let inlineBundle = object["credential_bundle"] as? [String: Any] {
            try Self.persistBundleObject(inlineBundle, store: credentials, fallbackEmail: fallbackEmail)
        }
        let status: AppleLoginOutcome.Status
        switch rawStatus {
        case "authenticated":
            status = .authenticated
        case "requires_2fa", "requires2FA":
            status = .requires2FA
        default:
            throw ProviderFailure.protocolError
        }
        let email = (object["email"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedEmail = (email?.isEmpty == false) ? email : fallbackEmail
        if let resolvedEmail, !resolvedEmail.isEmpty,
           let saved = try? credentials.loadAppleSession(),
           Self.extractEmail(from: saved) == nil,
           var parsed = try? JSONSerialization.jsonObject(with: saved) as? [String: Any] {
            parsed["email"] = resolvedEmail
            if let updated = try? JSONSerialization.data(withJSONObject: parsed) {
                try? credentials.saveAppleSession(updated)
            }
        }
        let method = object["method"] as? String
        let findmyReady = (object["findmy_ready"] as? Bool) ?? (status == .authenticated)
        let message = object["message"] as? String
        return AppleLoginOutcome(
            status: status,
            method: method,
            email: resolvedEmail,
            findmyReady: findmyReady,
            message: message
        )
    }

    private func matchingSessionIfPresent(for email: String) throws -> Data? {
        let data: Data
        do {
            data = try credentials.loadAppleSession()
        } catch CredentialStoreError.itemNotFound {
            return nil
        } catch CredentialStoreError.invalidBundle {
            return nil
        } catch CredentialStoreError.storage {
            throw ProviderFailure.credentialsLocked
        }
        guard let existingEmail = Self.extractEmail(from: data),
              existingEmail.caseInsensitiveCompare(email) == .orderedSame else {
            return nil
        }
        return data
    }

    private func loadSession() throws -> Data {
        do {
            return try credentials.loadAppleSession()
        } catch CredentialStoreError.itemNotFound, CredentialStoreError.invalidBundle {
            throw ProviderFailure.authenticationRequired
        } catch CredentialStoreError.storage {
            throw ProviderFailure.credentialsLocked
        } catch {
            throw ProviderFailure.internalError
        }
    }

    private func loadAccessoriesArray() throws -> [[String: Any]] {
        let data: Data
        do {
            data = try credentials.loadAppleAccessories()
        } catch CredentialStoreError.itemNotFound {
            return []
        } catch CredentialStoreError.storage {
            throw ProviderFailure.credentialsLocked
        }
        guard let array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw CredentialStoreError.invalidBundle
        }
        return array
    }

    private func mergedCredentialBundle() throws -> Data {
        let sessionData = try loadSession()
        guard var sessionObject = try? JSONSerialization.jsonObject(with: sessionData) as? [String: Any] else {
            throw ProviderFailure.authenticationRequired
        }
        let accessories = try loadAccessoriesArray()
        if !accessories.isEmpty {
            sessionObject["accessories"] = accessories
        }
        let encoded = try JSONSerialization.data(withJSONObject: sessionObject)
        guard encoded.count <= LocalCredentialStore.maxAppleBytes else {
            throw ProviderFailure.protocolError
        }
        return encoded
    }

    private func perform(
        _ request: WorkerRequest,
        hardTimeout: Duration,
        onStage: @escaping @Sendable (String) -> Void = { _ in }
    ) async throws -> [WorkerEvent] {
        do {
            return try await transport.request(
                request,
                hardTimeout: hardTimeout,
                onProgress: onStage
            ) { [credentials] payload in
                try Self.persistCredentialUpdate(payload, store: credentials)
            }
        } catch WorkerTransportError.timeout {
            throw ProviderFailure.timeout
        } catch WorkerTransportError.cancelled {
            throw CancellationError()
        } catch CredentialStoreError.storage {
            throw ProviderFailure.credentialsLocked
        } catch CredentialStoreError.invalidBundle {
            throw ProviderFailure.protocolError
        } catch WorkerTransportError.unavailable, WorkerTransportError.launchFailed, WorkerTransportError.failedExit {
            throw ProviderFailure.internalError
        } catch WorkerTransportError.malformedOutput, WorkerTransportError.unexpectedEvent,
                WorkerTransportError.missingTerminal, WorkerTransportError.outputLimit {
            throw ProviderFailure.protocolError
        } catch let failure as ProviderFailure {
            throw failure
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw ProviderFailure.internalError
        }
    }

    private static func persistCredentialUpdate(_ payload: Data, store: LocalCredentialStore) throws {
        guard let object = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
              let bundleObject = object["credential_bundle"] as? [String: Any] else {
            throw ProviderFailure.protocolError
        }
        try persistBundleObject(bundleObject, store: store)
    }

    private static func persistBundleObject(
        _ incoming: [String: Any],
        store: LocalCredentialStore,
        fallbackEmail: String? = nil
    ) throws {
        var sessionUpdate = incoming
        let accessoriesUpdate = sessionUpdate.removeValue(forKey: "accessories")

        if let accessories = accessoriesUpdate as? [[String: Any]] {
            let encoded = try JSONSerialization.data(withJSONObject: accessories)
            try store.saveAppleAccessories(encoded)
        } else if accessoriesUpdate != nil {
            throw ProviderFailure.protocolError
        }

        if !sessionUpdate.isEmpty {
            var merged: [String: Any]
            do {
                let existing = try store.loadAppleSession()
                guard let object = try JSONSerialization.jsonObject(with: existing) as? [String: Any] else {
                    throw CredentialStoreError.invalidBundle
                }
                merged = object
            } catch CredentialStoreError.itemNotFound {
                merged = [:]
            }
            merged = mergeJSON(merged, sessionUpdate)
            if let fallbackEmail, !fallbackEmail.isEmpty,
               (merged["email"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
                merged["email"] = fallbackEmail
            }
            let encoded = try JSONSerialization.data(withJSONObject: merged)
            try store.saveAppleSession(encoded)
        }
    }

    private static func mergeJSON(_ current: [String: Any], _ update: [String: Any]) -> [String: Any] {
        var result = current
        for (key, value) in update {
            if let currentObject = result[key] as? [String: Any],
               let updateObject = value as? [String: Any] {
                result[key] = mergeJSON(currentObject, updateObject)
            } else {
                result[key] = value
            }
        }
        return result
    }

    private static func extractEmail(from sessionData: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: sessionData) as? [String: Any] else {
            return nil
        }
        for key in ["email", "account_email", "apple_id"] {
            if let raw = (object[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
                return raw
            }
        }
        return nil
    }
}
