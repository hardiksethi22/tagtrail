import Foundation
import TagTrailCore

private struct WorkerDeviceResult: Decodable {
    let id: String
    let name: String
    let network: String
    let kind: String?
}

private struct WorkerSighting: Decodable {
    let deviceID: String
    let reportID: String?
    let kind: SightingKind
    let latitude: Double?
    let longitude: Double?
    let altitude: Double?
    let accuracy: Double?
    let providerTimestampMS: Int64?
    let timestampProvenance: String
    let semanticLabel: String?
    let source: String

    enum CodingKeys: String, CodingKey {
        case deviceID = "device_id"
        case reportID = "report_id"
        case kind, latitude, longitude, altitude, accuracy
        case providerTimestampMS = "provider_timestamp_ms"
        case timestampProvenance = "timestamp_provenance"
        case semanticLabel = "semantic_label"
        case source
    }

    func sighting(localDeviceID: String, ingestedAtMS: Int64) throws -> Sighting {
        let row = Sighting(
            deviceID: localDeviceID,
            reportID: reportID,
            kind: kind,
            latitude: latitude,
            longitude: longitude,
            altitude: altitude,
            accuracy: accuracy,
            providerTimestampMS: providerTimestampMS,
            timestampProvenance: timestampProvenance,
            ingestedAtMS: ingestedAtMS,
            semanticLabel: semanticLabel,
            source: source
        )
        try row.validate()
        return row
    }
}

private struct LossyElement: Decodable {
    let value: WorkerSighting?
    init(from decoder: Decoder) throws { value = try? WorkerSighting(from: decoder) }
}

private struct WorkerResult: Decodable {
    let devices: [WorkerDeviceResult]?
    let sightings: [WorkerSighting]?
    let rejectedCount: Int?
    let undecodableCount: Int

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        devices = try container.decodeIfPresent([WorkerDeviceResult].self, forKey: .devices)
        rejectedCount = try container.decodeIfPresent(Int.self, forKey: .rejectedCount)
        if let elements = try container.decodeIfPresent([LossyElement].self, forKey: .sightings) {
            sightings = elements.compactMap(\.value)
            undecodableCount = elements.count - sightings!.count
        } else {
            sightings = nil
            undecodableCount = 0
        }
    }

    enum CodingKeys: String, CodingKey {
        case devices, sightings
        case rejectedCount = "rejected_count"
    }
}

struct GoogleTrackerProvider: TrackerProvider {
    let credentials: LocalCredentialStore
    let transport: WorkerProcessClient
    let clock: any TagTrailClock
    var displayName: String { "Google Find Hub" }

    init(credentials: LocalCredentialStore, transport: WorkerProcessClient, clock: any TagTrailClock = SystemTagTrailClock()) {
        self.credentials = credentials
        self.transport = transport
        self.clock = clock
    }

    func securityDomainUnlockURL() async throws -> URL {
        let events = try await perform(
            WorkerRequest(command: .unlockURL, timeoutMS: 15_000),
            hardTimeout: .seconds(20)
        )
        guard let result = events.last(where: { $0.name == "result" }),
              let object = try? JSONSerialization.jsonObject(with: result.payload) as? [String: Any],
              let rawURL = object["url"] as? String,
              let url = URL(string: rawURL),
              url.scheme == "https",
              url.host == "accounts.google.com" else {
            throw ProviderFailure.protocolError
        }
        return url
    }

    func authenticate(using browser: BrowserAuthentication?) async throws {
        try await authenticate(using: browser, onStage: { _ in })
    }

    func authenticate(
        using browser: BrowserAuthentication?,
        onStage: @escaping @Sendable (String) -> Void
    ) async throws {
        try await authenticate(using: browser, webAuth: nil, onStage: onStage)
    }

    func authenticate(
        usingWebAuth webAuth: WebAuthentication,
        onStage: @escaping @Sendable (String) -> Void = { _ in }
    ) async throws {
        try await authenticate(using: nil, webAuth: webAuth, onStage: onStage)
    }

    private func authenticate(
        using browser: BrowserAuthentication?,
        webAuth: WebAuthentication?,
        onStage: @escaping @Sendable (String) -> Void
    ) async throws {
        if let browser {
            let trimmedAccount = browser.accountName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedAccount.isEmpty {
                try credentials.saveSetupUsername(trimmedAccount)
            }
        }
        let existing: Data?
        do {
            existing = try credentials.loadAuthenticationBundle()
        } catch CredentialStoreError.itemNotFound {
            existing = nil
        } catch CredentialStoreError.storage {
            throw ProviderFailure.credentialsLocked
        } catch CredentialStoreError.invalidBundle {
            throw ProviderFailure.authenticationRequired
        } catch {
            throw ProviderFailure.internalError
        }
        let browserConfiguration = try browser?.workerConfiguration()
        let webConfiguration = try webAuth?.workerConfiguration()
        let events = try await perform(
            WorkerRequest(
                command: .authenticate,
                timeoutMS: 300_000,
                credentialBundle: existing,
                browserHelper: browserConfiguration,
                webAuth: webConfiguration
            ),
            hardTimeout: .seconds(305),
            onStage: onStage
        )
        _ = events
        do {
            _ = try credentials.load()
        } catch CredentialStoreError.storage {
            throw ProviderFailure.credentialsLocked
        } catch {
            throw ProviderFailure.authenticationRequired
        }
    }

    func discover() async throws -> [ProviderDevice] {
        let bundle = try loadCredentials()
        let events = try await perform(
            WorkerRequest(command: .listDevices, timeoutMS: 45_000, credentialBundle: bundle),
            hardTimeout: .seconds(60)
        )
        guard let result = try decodeResult(events),
              let devices = result.devices else { throw ProviderFailure.protocolError }
        return devices.map { ProviderDevice(canonicID: $0.id, name: $0.name, network: $0.network, kind: $0.kind) }
    }

    func poll(device: TrackerDevice) async throws -> ProviderPollResult {
        try await poll(device: device, onStage: nil)
    }

    func poll(device: TrackerDevice, onStage: (@Sendable (String) -> Void)?) async throws -> ProviderPollResult {
        let bundle = try loadCredentials()
        let events = try await perform(
            WorkerRequest(command: .poll, timeoutMS: 45_000, credentialBundle: bundle, deviceID: device.canonicID),
            hardTimeout: .seconds(60),
            onStage: onStage ?? { _ in }
        )
        guard let terminal = events.last(where: { $0.name == "result" }) else { throw ProviderFailure.protocolError }
        return try Self.normalizedPoll(payload: terminal.payload, device: device, ingestedAtMS: Int64(clock.now.timeIntervalSince1970 * 1000))
    }

    func startSound(device: TrackerDevice) async throws -> Bool {
        try await sendSoundCommand(.startSound, device: device)
    }

    func stopSound(device: TrackerDevice) async throws -> Bool {
        try await sendSoundCommand(.stopSound, device: device)
    }

    private func sendSoundCommand(_ command: WorkerCommand, device: TrackerDevice) async throws -> Bool {
        let bundle = try loadCredentials()
        let events = try await perform(
            WorkerRequest(command: command, timeoutMS: 20_000, credentialBundle: bundle, deviceID: device.canonicID),
            hardTimeout: .seconds(30)
        )
        guard let terminal = events.last(where: { $0.name == "result" }),
              let object = try? JSONSerialization.jsonObject(with: terminal.payload) as? [String: Any] else {
            throw ProviderFailure.protocolError
        }
        return (object["acknowledged"] as? Bool) ?? false
    }

    static func normalizedPoll(payload: Data, device: TrackerDevice, ingestedAtMS: Int64) throws -> ProviderPollResult {
        let result: WorkerResult
        do { result = try JSONDecoder().decode(WorkerResult.self, from: payload) }
        catch { throw ProviderFailure.protocolError }
        guard
              let rows = result.sightings,
              let rejectedCount = result.rejectedCount, rejectedCount >= 0 else {
            throw ProviderFailure.protocolError
        }
        var valid: [Sighting] = []
        var rejected = rejectedCount + result.undecodableCount
        for row in rows {
            guard row.deviceID == device.canonicID else { throw ProviderFailure.protocolError }
            do {
                valid.append(try row.sighting(localDeviceID: device.id, ingestedAtMS: ingestedAtMS))
            } catch {
                rejected += 1
            }
        }
        return ProviderPollResult(sightings: valid, rejectedCount: rejected)
    }

    private func loadCredentials() throws -> Data {
        do { return try credentials.load() }
        catch CredentialStoreError.itemNotFound { throw ProviderFailure.authenticationRequired }
        catch CredentialStoreError.invalidBundle { throw ProviderFailure.authenticationRequired }
        catch CredentialStoreError.storage { throw ProviderFailure.credentialsLocked }
        catch { throw ProviderFailure.internalError }
    }

    private func perform(
        _ request: WorkerRequest,
        hardTimeout: Duration,
        onStage: @escaping @Sendable (String) -> Void = { _ in }
    ) async throws -> [WorkerEvent] {
        let stageBox = LastStageBox()
        do {
            return try await transport.request(
                request,
                hardTimeout: hardTimeout,
                onProgress: { stage in
                    stageBox.set(stage)
                    onStage(stage)
                }
            ) { [credentials] payload in
                try Self.persistCredentialUpdate(payload, store: credentials)
            }
        } catch WorkerTransportError.timeout {
            if let stage = stageBox.value {
                throw ProviderFailure.timeoutAt(stage: stage)
            }
            throw ProviderFailure.timeout
        } catch ProviderFailure.timeout {
            if let stage = stageBox.value {
                throw ProviderFailure.timeoutAt(stage: stage)
            }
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
        } catch ProviderFailure.authenticationRequired {
            if stageBox.value == "browser-signin-rejected" {
                throw ProviderFailure.browserSignInRejected
            }
            throw ProviderFailure.authenticationRequired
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
              let encoded = object["credential_bundle"],
              JSONSerialization.isValidJSONObject(encoded) else { throw ProviderFailure.protocolError }
        let data = try JSONSerialization.data(withJSONObject: encoded)
        try store.saveWorkerUpdate(data)
    }

    private func decodeResult(_ events: [WorkerEvent]) throws -> WorkerResult? {
        guard let event = events.last(where: { $0.name == "result" }) else { return nil }
        do { return try JSONDecoder().decode(WorkerResult.self, from: event.payload) }
        catch { throw ProviderFailure.protocolError }
    }
}

private final class LastStageBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stage: String?
    var value: String? { lock.lock(); defer { lock.unlock() }; return stage }
    func set(_ value: String) { lock.lock(); stage = value; lock.unlock() }
}
