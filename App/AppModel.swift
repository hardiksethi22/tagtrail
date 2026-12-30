import AppKit
import CryptoKit
import Foundation
import Observation
import TagTrailCore

enum HistoryWindow: String, CaseIterable, Identifiable {
    case hour = "1h", day = "24h", week = "7d", all = "All"
    var id: String { rawValue }
    func cutoff(nowMS: Int64) -> Int64? {
        switch self {
        case .hour: nowMS - 3_600_000
        case .day: nowMS - 86_400_000
        case .week: nowMS - 604_800_000
        case .all: nil
        }
    }
}

enum ConnectionState: Equatable {
    case loading, ready, polling, noNewData, offline, stale, authenticationRequired
    case rateLimited(until: Date), unsupportedDevice, error(String), notConnected

    var title: String {
        switch self {
        case .loading: "Loading"
        case .ready: "Ready"
        case .polling: "Polling"
        case .noNewData: "No new data"
        case .offline: "Offline"
        case .stale: "Stale"
        case .authenticationRequired: "Authentication required"
        case .rateLimited: "Rate limited"
        case .unsupportedDevice: "Unsupported tracker"
        case .error(let message): message
        case .notConnected: "Not connected"
        }
    }
}

enum MapStyleOption: String, CaseIterable, Identifiable, Sendable {
    case standard, hybrid, imagery
    var id: String { rawValue }
    var label: String {
        switch self {
        case .standard: "Standard"
        case .hybrid: "Hybrid"
        case .imagery: "Imagery"
        }
    }
}

enum GeocodingStatus: Equatable, Sendable {
    case idle
    case resolving
    case rateLimited
    case unavailable
    case failed(String)
}

enum AppleAuthStep: Equatable, Sendable {
    case idle
    case authenticating
    case requires2FA(method: String, message: String)
    case authenticated
}

struct AppleAccessorySummary: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let model: String
}

private struct SemanticPlaceRecord: Codable {
    let label: String
    let latitude: Double
    let longitude: Double
}

@Observable
@MainActor
final class AppModel {
    private(set) var devices: [TrackerDevice] = []
    var selectedDeviceID: String?
    var selectedSightingID: String?
    var historyWindow: HistoryWindow = .day
    private(set) var observations: [Sighting] = []
    private(set) var latestObservation: Sighting?
    private(set) var connectionState: ConnectionState = .notConnected
    private(set) var lastSuccessfulSyncMS: Int64?
    private(set) var statusID: UUID?
    private(set) var statusMessage: String?
    private(set) var statusIsError = false
    private(set) var pollingDeviceID: String?
    private(set) var isDemoMode = false
    private(set) var onboardingComplete = false
    private(set) var isGeocodingEnabled = false
    private(set) var simplified = true
    private(set) var pollingIntervalMinutes = 15
    private(set) var retentionDays = 90
    private(set) var addresses: [String: String] = [:]
    private(set) var cooldownRemainingSeconds = 0
    private(set) var semanticPlaces: [SemanticPlace] = []
    private(set) var networkAvailable = true
    private(set) var searchQuery = ""
    private(set) var visibleGroups: [ObservationGroup] = []
    private(set) var filteredGroups: [ObservationGroup] = []
    private(set) var deviceLatestSightings: [String: Sighting] = [:]
    private(set) var deviceLatestLabels: [String: String] = [:]
    private(set) var pollStageMessage: String?
    private(set) var ringingDeviceID: String?
    private(set) var soundBusyDeviceID: String?
    private(set) var movementAlertsEnabled = false
    var movementSensitivity: MovementAlertSensitivity = .balanced
    private(set) var mapFitToken = 0
    private(set) var mapFocusToken = 0
    private(set) var searchFocusToken = 0
    var mapStyle: MapStyleOption = .standard
    var isInspectorPresented: Bool = false
    var geocodingStatus: GeocodingStatus = .idle
    var initialGeocodingOptIn = false
    private(set) var appleConnected = false
    private(set) var appleAccountEmail = ""
    private(set) var appleAccessoryNames: [AppleAccessorySummary] = []
    private(set) var appleAuthStep: AppleAuthStep = .idle
    private(set) var appleAuthError: String?

    private static let googleProfileID = "google-profile"
    private static let appleProfileID = "apple-profile"

    @ObservationIgnored private let maxAddressCache = ObservationHistory.displayLimit
    @ObservationIgnored private let persistPreferences: Bool
    @ObservationIgnored private let clock: any TagTrailClock
    @ObservationIgnored private let credentialStore: LocalCredentialStore
    @ObservationIgnored private let worker: WorkerProcessClient
    @ObservationIgnored private let appleWorker: WorkerProcessClient
    @ObservationIgnored private let coordinator: PollCoordinator
    @ObservationIgnored private let notifier: any MovementNotificationDelivering
    @ObservationIgnored private let connectivityMonitor = ConnectivityMonitor()
    @ObservationIgnored private let lifecycle = LifecycleResources()
    @ObservationIgnored private let applicationSupport: URL
    @ObservationIgnored private var database: Database?
    @ObservationIgnored private var provider: (any TrackerProvider)?
    @ObservationIgnored private var appleProvider: AppleFindMyProvider?
    @ObservationIgnored private var googleConnected = false
    @ObservationIgnored private var activeAppleDeviceIDs: Set<String>?
    @ObservationIgnored private var applePending2FAMethod: String?
    @ObservationIgnored private var appleAuthGeneration = 0
    @ObservationIgnored private var profileID = ""
    @ObservationIgnored private var restoreTask: Task<Void, Never>? {
        didSet { lifecycle.setTask("restore", restoreTask) }
    }
    @ObservationIgnored private var schedulerTask: Task<Void, Never>? {
        didSet { lifecycle.setTask("scheduler", schedulerTask) }
    }
    @ObservationIgnored private var operationTask: Task<Void, Never>? {
        didSet { lifecycle.setTask("operation", operationTask) }
    }
    @ObservationIgnored private var deviceSelectionTask: Task<Void, Never>? {
        didSet { lifecycle.setTask("deviceSelection", deviceSelectionTask) }
    }
    @ObservationIgnored private var historyWindowTask: Task<Void, Never>? {
        didSet { lifecycle.setTask("historyWindow", historyWindowTask) }
    }
    @ObservationIgnored private var cooldownTask: Task<Void, Never>? {
        didSet { lifecycle.setTask("cooldown", cooldownTask) }
    }
    @ObservationIgnored private var statusDismissTask: Task<Void, Never>? {
        didSet { lifecycle.setTask("statusDismiss", statusDismissTask) }
    }
    @ObservationIgnored private var soundTimerTask: Task<Void, Never>? {
        didSet { lifecycle.setTask("soundTimer", soundTimerTask) }
    }
    @ObservationIgnored private var geocodingService: GeocodingService?
    @ObservationIgnored private var lastRetentionSweepMS: Int64 = 0
    @ObservationIgnored private var operationGeneration = 0
    @ObservationIgnored private var historyWindowGeneration = 0
    @ObservationIgnored private var geocodingGeneration = 0
    @ObservationIgnored private var sleeping = false
    @ObservationIgnored private var lastPollStageCode: String?
    @ObservationIgnored private var pendingInitialGeocodingPreference: Bool?
    @ObservationIgnored private var lastNotifiedSightingIDByDevice: [String: String] = [:]
    @ObservationIgnored private var lastNotifiedAtMSByDevice: [String: Int64] = [:]

    init(
        clock: any TagTrailClock = SystemTagTrailClock(),
        supportDirectory: URL? = nil,
        restoreSessionOnLaunch: Bool = true,
        persistPreferences: Bool? = nil,
        notifier: (any MovementNotificationDelivering)? = nil
    ) {
        self.clock = clock
        self.persistPreferences = persistPreferences ?? restoreSessionOnLaunch
        self.coordinator = PollCoordinator(clock: clock)
        self.notifier = notifier ?? NotificationService()
        let support = supportDirectory
            ?? (try? FileManager.default.url(
                for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false
            ))?.appendingPathComponent("TagTrail", isDirectory: true)
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/TagTrail", isDirectory: true)
        self.applicationSupport = support
        self.credentialStore = LocalCredentialStore(supportDirectory: support)
        self.worker = WorkerProcessClient(workingDirectory: support)
        self.appleWorker = WorkerProcessClient.appleWorker(workingDirectory: support)
        lifecycle.setConnectivityMonitor(connectivityMonitor)
        connectivityMonitor.start { [weak self] available in
            self?.networkAvailable = available
            if !available {
                if self?.connectionState == .ready || self?.connectionState == .noNewData {
                    self?.connectionState = .offline
                }
            } else if self?.connectionState == .offline {
                self?.connectionState = .stale
            }
        }
        observePowerState()
        observeMemoryPressure()
        if restoreSessionOnLaunch {
            // Demo is a per-launch flag (`-TagTrail.demoMode YES`), not a persisted
            // preference: persisting it made `make run` boot into demo mode.
            let launchDemo = UserDefaults.standard.bool(forKey: "TagTrail.demoMode")
            if launchDemo {
                Task { await enterDemo() }
            } else if UserDefaults.standard.bool(forKey: "TagTrail.onboardingComplete") {
                startRestoreLiveConnection()
            }
        }
    }

    deinit {
        lifecycle.cleanup()
    }

    func shutdown() {
        lifecycle.cleanup()
        restoreTask = nil
        schedulerTask = nil
        operationTask = nil
        deviceSelectionTask = nil
        historyWindowTask = nil
        cooldownTask = nil
        statusDismissTask = nil
        soundTimerTask = nil
    }

    var selectedDevice: TrackerDevice? { devices.first { $0.id == selectedDeviceID } }
    var selectedSighting: Sighting? {
        if let selectedSightingID, let selected = observations.first(where: { $0.id == selectedSightingID }) {
            return selected
        }
        if let selectedSightingID, latestObservation?.id == selectedSightingID {
            return latestObservation
        }
        return observations.last ?? latestObservation
    }
    var canFocusSelectedSighting: Bool {
        selectedCoordinate != nil
    }
    var selectedCoordinate: (latitude: Double, longitude: Double)? {
        guard let selectedSighting else { return nil }
        if let lat = selectedSighting.latitude, let lon = selectedSighting.longitude {
            return (lat, lon)
        }
        if let label = selectedSighting.semanticLabel,
           let place = semanticPlaces.first(where: { $0.label == label }) {
            return (place.latitude, place.longitude)
        }
        return nil
    }
    var selectedAddress: String? { selectedSighting.flatMap { addresses[$0.id] ?? $0.semanticLabel } }
    var activeLatestSighting: Sighting? { latestObservation ?? selectedDevice.flatMap { deviceLatestSightings[$0.id] } }
    var activeLatestLabel: String? {
        if let latestObservation {
            return addresses[latestObservation.id] ?? latestObservation.semanticLabel
        }
        if let id = selectedDevice?.id {
            return deviceLatestLabels[id]
        }
        return nil
    }
    var isShowingOutOfWindowEmptyState: Bool {
        observations.isEmpty && latestObservation != nil
    }
    var modeLabel: String {
        if isDemoMode { return "Demo Mode" }
        if googleConnected && appleConnected { return "Find Hub & Find My" }
        if appleConnected { return "Apple Find My" }
        return "Google Find Hub"
    }
    var isBusy: Bool { connectionState == .polling }
    var filteredCountLabel: String {
        let cap = observations.count == ObservationHistory.displayLimit ? " (latest \(ObservationHistory.displayLimit) raw)" : ""
        let noun = simplified ? "groups" : "sightings"
        if !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "\(filteredGroups.count) of \(visibleGroups.count) \(noun) in \(historyWindow.rawValue)\(cap)"
        }
        return "\(visibleGroups.count) \(noun) in \(historyWindow.rawValue)\(cap)"
    }
    var canExportOrPoll: Bool { onboardingComplete && selectedDevice != nil }
    var canPollNow: Bool {
        selectedDeviceID != nil
            && networkAvailable
            && !isBusy
            && connectionState != .authenticationRequired
            && connectionState != .notConnected
            && connectionState != .loading
            && cooldownRemainingSeconds == 0
    }
    var canPlaySound: Bool {
        onboardingComplete
            && selectedDevice.map { !AppleFindMyProvider.isAirTag($0) } == true
            && networkAvailable
            && soundBusyDeviceID == nil
            && connectionState != .authenticationRequired
            && connectionState != .notConnected
            && connectionState != .loading
    }

    func setMapStyle(_ style: MapStyleOption) {
        mapStyle = style
        guard let database else { return }
        Task { [weak self] in
            do {
                try await database.setSetting(key: "map_style", value: style.rawValue)
            } catch {
                guard let self, self.database === database else { return }
                self.setStatus("Could not save the map style preference.", isError: true)
            }
        }
    }

    func toggleInspector() {
        isInspectorPresented.toggle()
    }

    func selectDeviceAndPoll(_ id: String) {
        if id != selectedDeviceID {
            selectDevice(id)
        }
        guard canPollNow else { return }
        operationGeneration += 1
        let generation = operationGeneration
        let selectionTask = deviceSelectionTask
        let previous = operationTask
        previous?.cancel()
        operationTask = Task {
            await previous?.value
            await selectionTask?.value
            guard !Task.isCancelled, generation == operationGeneration, self.selectedDeviceID == id, self.canPollNow else { return }
            await pollNow(expectedGeneration: generation)
        }
    }

    func enterDemo() async {
        operationGeneration += 1
        historyWindowGeneration += 1
        geocodingGeneration += 1
        let generation = operationGeneration
        restoreTask?.cancel()
        restoreTask = nil
        let previousScheduler = schedulerTask
        schedulerTask = nil
        previousScheduler?.cancel()
        let previousOperation = operationTask
        operationTask = nil
        previousOperation?.cancel()
        let previousCooldown = cooldownTask
        cooldownTask = nil
        previousCooldown?.cancel()
        deviceSelectionTask?.cancel()
        deviceSelectionTask = nil
        historyWindowTask?.cancel()
        historyWindowTask = nil
        await previousScheduler?.value
        await previousOperation?.value
        await previousCooldown?.value
        guard !Task.isCancelled, generation == operationGeneration else { return }

        await coordinator.reset()
        clearTransientAndSettingsState()
        do {
            let demoURL = applicationSupport.appendingPathComponent("demo.sqlite")
            let demoDB = try await DatabaseOpener.open(url: demoURL)
            guard !Task.isCancelled, generation == operationGeneration else { return }
            database = demoDB
            let demoProvider = DemoProvider(clock: clock)
            provider = demoProvider
            geocodingService = nil
            profileID = "demo-profile"
            isDemoMode = true
            onboardingComplete = true
            searchQuery = ""
            if persistPreferences {
                UserDefaults.standard.removeObject(forKey: "TagTrail.demoMode")
            }
            try await demoDB.upsertProfile(id: profileID, provider: "demo", label: "Demo data")
            let found = try await demoProvider.discover()
            guard !Task.isCancelled, generation == operationGeneration else { return }
            try await mergeDiscoveredDevices(found, profileID: profileID, prefix: "demo-", database: demoDB, preserveSelection: false)
            // Seed synthetic trails for any empty demo tracker so switching
            // devices shows data right away without burning the 60s poll cooldown.
            let nowMS = Int64(clock.now.timeIntervalSince1970 * 1000)
            for device in devices {
                if try await demoDB.latestObservations(deviceID: device.id, limit: 1).isEmpty {
                    let batch = try await demoProvider.poll(device: device)
                    let inserted = try await demoDB.ingest(batch.sightings)
                    try await demoDB.recordPoll(
                        deviceID: device.id, attemptMS: nowMS, completedMS: nowMS,
                        classification: inserted == 0 ? "no-new-data" : "success",
                        insertedCount: inserted, errorCode: nil
                    )
                }
            }
            guard !Task.isCancelled, generation == operationGeneration else { return }
            devices = try await demoDB.devices(profileID: profileID)
            try await coordinator.restoreCooldown(from: demoDB)
            try await loadSettings()
            try await refreshObservations()
            await refreshDeviceSummaries(in: demoDB)
            await loadSemanticPlaces()
            guard !Task.isCancelled, generation == operationGeneration else { return }
            rebuildGroups()
            connectionState = .ready
            lastSuccessfulSyncMS = selectedDevice?.lastSuccessMS ?? nowMS
            await refreshCooldown()
            mapFitToken += 1
            startScheduler()
        } catch is CancellationError {
            return
        } catch {
            guard generation == operationGeneration else { return }
            connectionState = .error("Demo data could not be loaded")
            setStatus("TagTrail could not initialize its separate demo history.", isError: true)
        }
    }

    func fetchSecurityDomainUnlockURL() async throws -> URL {
        let authProvider = GoogleTrackerProvider(credentials: credentialStore, transport: worker, clock: clock)
        return try await authProvider.securityDomainUnlockURL()
    }

    func setInitialGeocodingPreference(_ enabled: Bool) {
        initialGeocodingOptIn = enabled
        pendingInitialGeocodingPreference = enabled
    }

    func importGoogleCredentials(_ data: Data) async throws {
        try LocalCredentialStore.validate(data)
        operationGeneration += 1
        let generation = operationGeneration
        restoreTask?.cancel()
        restoreTask = nil
        let previousScheduler = schedulerTask
        schedulerTask = nil
        previousScheduler?.cancel()
        let previousOperation = operationTask
        operationTask = nil
        previousOperation?.cancel()
        let previousCooldown = cooldownTask
        cooldownTask = nil
        previousCooldown?.cancel()
        deviceSelectionTask?.cancel()
        deviceSelectionTask = nil
        historyWindowTask?.cancel()
        historyWindowTask = nil
        await previousScheduler?.value
        await previousOperation?.value
        await previousCooldown?.value
        guard !Task.isCancelled, generation == operationGeneration else { throw CancellationError() }
        try credentialStore.save(data)
        try credentialStore.deleteSetupUsername()
        isDemoMode = false
        if persistPreferences {
            UserDefaults.standard.set(false, forKey: "TagTrail.demoMode")
        }
        try await activateGoogle(discover: true, expectedGeneration: generation)
        if selectedDevice != nil && latestObservation == nil && networkAvailable && cooldownRemainingSeconds == 0 && generation == operationGeneration {
            startPollNow()
        }
    }

    func connectGoogle(using browser: BrowserAuthentication? = nil) async {
        let generation = operationGeneration
        let returningToDemo = isDemoMode
        let hadLiveConnection = onboardingComplete && !isDemoMode
        do {
            let support = applicationSupport
            try await Task.detached {
                try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
            }.value
            guard generation == operationGeneration else { return }
            let authProvider = GoogleTrackerProvider(credentials: credentialStore, transport: worker, clock: clock)
            connectionState = .loading
            pollStageMessage = browser?.mode == .cdp
                ? Self.stageDescription(for: "browser-authentication")
                : "Signing in with Google…"
            setStatus(nil)
            try await authProvider.authenticate(using: browser) { [weak self] stage in
                let label = Self.stageDescription(for: stage)
                Task { @MainActor in
                    guard let self, self.operationGeneration == generation else { return }
                    self.lastPollStageCode = stage
                    self.pollStageMessage = label
                }
            }
            guard !Task.isCancelled, generation == operationGeneration else { return }
            try credentialStore.deleteSetupUsername()
            await coordinator.authenticationRepaired()
            try await activateGoogle(discover: true, expectedGeneration: generation)
            pollStageMessage = nil
            lastPollStageCode = nil
            if selectedDevice != nil && latestObservation == nil && networkAvailable && cooldownRemainingSeconds == 0 {
                await pollNow(expectedGeneration: generation)
            }
        } catch is CancellationError {
            pollStageMessage = nil
            lastPollStageCode = nil
            guard generation == operationGeneration else { return }
            connectionState = (returningToDemo || hadLiveConnection) ? (networkAvailable ? .ready : .offline) : .notConnected
            setStatus("Authentication was cancelled. Local history is unchanged; any saved credential updates remain in encrypted local store.", isError: false)
            if returningToDemo || hadLiveConnection { startScheduler() }
        } catch {
            pollStageMessage = nil
            guard generation == operationGeneration else { return }
            show(error: error)
            lastPollStageCode = nil
            if returningToDemo {
                connectionState = .ready
                startScheduler()
            } else if hadLiveConnection {
                startScheduler()
            }
        }
    }

    func startGoogleWebConnect(_ webAuth: WebAuthentication) {
        operationGeneration += 1
        let generation = operationGeneration
        restoreTask?.cancel()
        restoreTask = nil
        let previousScheduler = schedulerTask
        schedulerTask = nil
        previousScheduler?.cancel()
        let previousOperation = operationTask
        previousOperation?.cancel()
        operationTask = Task {
            await previousScheduler?.value
            await previousOperation?.value
            guard !Task.isCancelled, generation == operationGeneration else { return }
            await connectGoogle(usingWebAuth: webAuth)
        }
    }

    func connectGoogle(usingWebAuth webAuth: WebAuthentication) async {
        let generation = operationGeneration
        let returningToDemo = isDemoMode
        let hadLiveConnection = onboardingComplete && !isDemoMode
        do {
            let support = applicationSupport
            try await Task.detached {
                try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
            }.value
            guard generation == operationGeneration else { return }
            let authProvider = GoogleTrackerProvider(credentials: credentialStore, transport: worker, clock: clock)
            connectionState = .loading
            pollStageMessage = "Finishing Google sign-in…"
            setStatus(nil)
            try await authProvider.authenticate(usingWebAuth: webAuth) { [weak self] stage in
                let label = Self.stageDescription(for: stage)
                Task { @MainActor in
                    guard let self, self.operationGeneration == generation else { return }
                    self.lastPollStageCode = stage
                    self.pollStageMessage = label
                }
            }
            guard !Task.isCancelled, generation == operationGeneration else { return }
            try credentialStore.deleteSetupUsername()
            await coordinator.authenticationRepaired()
            try await activateGoogle(discover: true, expectedGeneration: generation)
            pollStageMessage = nil
            lastPollStageCode = nil
            if selectedDevice != nil && networkAvailable && cooldownRemainingSeconds == 0 {
                await pollNow(expectedGeneration: generation)
            }
        } catch is CancellationError {
            pollStageMessage = nil
            lastPollStageCode = nil
            guard generation == operationGeneration else { return }
            connectionState = (returningToDemo || hadLiveConnection) ? (networkAvailable ? .ready : .offline) : .notConnected
            setStatus("Authentication was cancelled. Local history is unchanged; any saved credential updates remain in encrypted local store.", isError: false)
            if returningToDemo || hadLiveConnection { startScheduler() }
        } catch {
            pollStageMessage = nil
            guard generation == operationGeneration else { return }
            show(error: error)
            lastPollStageCode = nil
            if returningToDemo {
                connectionState = .ready
                startScheduler()
            } else if hadLiveConnection {
                startScheduler()
            }
        }
    }

    func startGoogleConnect(using browser: BrowserAuthentication) {
        operationGeneration += 1
        let generation = operationGeneration
        restoreTask?.cancel()
        restoreTask = nil
        let previousScheduler = schedulerTask
        schedulerTask = nil
        previousScheduler?.cancel()
        let previousOperation = operationTask
        previousOperation?.cancel()
        operationTask = Task {
            await previousScheduler?.value
            await previousOperation?.value
            guard !Task.isCancelled, generation == operationGeneration else { return }
            await connectGoogle(using: browser)
        }
    }

    func reconnectGoogle() {
        operationGeneration += 1
        let generation = operationGeneration
        restoreTask?.cancel()
        restoreTask = nil
        let previousScheduler = schedulerTask
        schedulerTask = nil
        previousScheduler?.cancel()
        let previousOperation = operationTask
        previousOperation?.cancel()
        operationTask = Task {
            await previousScheduler?.value
            await previousOperation?.value
            guard !Task.isCancelled, generation == operationGeneration else { return }
            await connectGoogle(using: nil)
        }
    }

    func cancelProviderOperation() {
        let wasPolling = connectionState == .polling
        operationGeneration += 1
        operationTask?.cancel()
        operationTask = nil
        pollStageMessage = nil
        lastPollStageCode = nil
        if isDemoMode || (onboardingComplete && database != nil) {
            connectionState = networkAvailable ? .ready : .offline
        } else {
            connectionState = .notConnected
        }
        let message = wasPolling
            ? "Operation was cancelled. Local history is unchanged."
            : "Authentication was cancelled. Local history is unchanged; any saved credential updates remain in encrypted local store."
        setStatus(message, isError: false)
        if onboardingComplete { startScheduler() }
    }

    func disconnectGoogle() async {
        do {
            try credentialStore.deleteConnectionItems()
            googleConnected = false
            provider = nil
            if appleConnected {
                let removedIDs = Set(devices.filter { $0.profileID != Self.appleProfileID }.map(\.id))
                devices.removeAll { $0.profileID != Self.appleProfileID }
                for id in removedIDs {
                    deviceLatestSightings[id] = nil
                    deviceLatestLabels[id] = nil
                }
                if let ringingDeviceID, removedIDs.contains(ringingDeviceID) {
                    self.ringingDeviceID = nil
                }
                profileID = Self.appleProfileID
                if let selectedDeviceID, removedIDs.contains(selectedDeviceID) {
                    self.selectedDeviceID = devices.first(where: \.trackingEnabled)?.id ?? devices.first?.id
                    try? await refresh()
                    await loadSemanticPlaces()
                }
                setStatus("Disconnected Google account. Apple Find My remains active; local history remains on this Mac.", isError: false, autoDismiss: true)
            } else {
                try await resetWorkspaceState(clearCredentials: true, notifyDisconnect: true)
            }
        } catch {
            setStatus(error.localizedDescription, isError: true)
        }
    }

    func leaveDemo() {
        Task {
            try? await resetWorkspaceState(clearCredentials: false, notifyDisconnect: false)
        }
    }

    // MARK: - Apple Find My

    private func ensureAppleProvider() -> AppleFindMyProvider {
        if let appleProvider { return appleProvider }
        let created = AppleFindMyProvider(credentials: credentialStore, transport: appleWorker, clock: clock)
        appleProvider = created
        return created
    }

    func startAppleSignIn(email: String, password: String) async {
        let trimmedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedEmail.isEmpty, !password.isEmpty else {
            appleAuthStep = .idle
            appleAuthError = "Enter your Apple Account email and password."
            return
        }
        appleAuthGeneration += 1
        let authGen = appleAuthGeneration
        appleAuthError = nil
        appleAuthStep = .authenticating
        do {
            let support = applicationSupport
            try await Task.detached {
                try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
            }.value
            guard !Task.isCancelled, authGen == appleAuthGeneration else { return }
            let ap = ensureAppleProvider()
            let outcome = try await ap.login(email: trimmedEmail, password: password)
            guard !Task.isCancelled, authGen == appleAuthGeneration else { return }
            appleAccountEmail = outcome.email ?? trimmedEmail
            switch outcome.status {
            case .requires2FA:
                let method = outcome.method ?? "trusted_device"
                applePending2FAMethod = method
                let message = outcome.message ?? (method == "sms"
                    ? "Enter the verification code sent via SMS."
                    : "Enter the 6-digit verification code sent to your Apple devices.")
                appleAuthStep = .requires2FA(method: method, message: message)
            case .authenticated:
                applePending2FAMethod = nil
                try await activateAppleWorkspace(discover: true, allowLocalFallbackOnDiscoverError: false)
                guard authGen == appleAuthGeneration else { return }
                appleAuthStep = .authenticated
            }
        } catch is CancellationError {
            guard authGen == appleAuthGeneration else { return }
            appleAuthStep = appleConnected ? .authenticated : .idle
        } catch {
            guard authGen == appleAuthGeneration else { return }
            appleAuthStep = .idle
            appleAuthError = error.localizedDescription
        }
    }

    func submitApple2FA(code: String) async {
        let trimmedCode = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedCode.isEmpty else {
            appleAuthError = "Enter the 6-digit verification code."
            return
        }
        let previousStep = appleAuthStep
        appleAuthGeneration += 1
        let authGen = appleAuthGeneration
        appleAuthError = nil
        appleAuthStep = .authenticating
        do {
            let ap = ensureAppleProvider()
            let outcome = try await ap.submit2FA(code: trimmedCode, method: applePending2FAMethod)
            guard !Task.isCancelled, authGen == appleAuthGeneration else { return }
            if let email = outcome.email, !email.isEmpty {
                appleAccountEmail = email
            }
            switch outcome.status {
            case .requires2FA:
                let method = outcome.method ?? applePending2FAMethod ?? "trusted_device"
                applePending2FAMethod = method
                let message = outcome.message ?? "Enter the 6-digit verification code."
                appleAuthStep = .requires2FA(method: method, message: message)
            case .authenticated:
                applePending2FAMethod = nil
                try await activateAppleWorkspace(discover: true, allowLocalFallbackOnDiscoverError: false)
                guard authGen == appleAuthGeneration else { return }
                appleAuthStep = .authenticated
            }
        } catch is CancellationError {
            guard authGen == appleAuthGeneration else { return }
            appleAuthStep = previousStep
        } catch {
            guard authGen == appleAuthGeneration else { return }
            appleAuthError = error.localizedDescription
            if case .requires2FA = previousStep {
                appleAuthStep = previousStep
            } else {
                appleAuthStep = .idle
            }
        }
    }

    func importAppleAccessoryFile(at url: URL) async throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let resolved = url.resolvingSymlinksInPath()
        let values = try resolved.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, let size = values.fileSize, size <= AppleFindMyProvider.maxRawAccessoryBytes else {
            throw CredentialStoreError.invalidBundle
        }
        let data = try Data(contentsOf: resolved, options: [.mappedIfSafe])
        let ap = ensureAppleProvider()
        _ = try await ap.parseAccessory(filename: url.lastPathComponent, data: data)
        appleAccessoryNames = try ap.listAccessories()
        if appleConnected {
            await refreshAppleDevices()
        }
        setStatus("Imported AirTag accessory key file.", isError: false, autoDismiss: true)
    }

    func removeAppleAccessory(id: String) async {
        do {
            let ap = ensureAppleProvider()
            try ap.removeAccessory(id: id)
            appleAccessoryNames = (try? ap.listAccessories()) ?? []
            let normalizedID = id.hasPrefix("airtag:") ? "apple-\(id)" : "apple-airtag:\(id)"
            let removedIDs = Set(devices.filter {
                $0.profileID == Self.appleProfileID && ($0.id == normalizedID || $0.canonicID == id || $0.canonicID == "airtag:\(id)")
            }.map(\.id))
            if !removedIDs.isEmpty {
                if var active = activeAppleDeviceIDs {
                    active.subtract(removedIDs)
                    activeAppleDeviceIDs = active
                } else {
                    activeAppleDeviceIDs = Set(devices.filter { $0.profileID == Self.appleProfileID && !removedIDs.contains($0.id) }.map(\.id))
                }
                devices.removeAll { removedIDs.contains($0.id) }
                for removedID in removedIDs {
                    deviceLatestSightings[removedID] = nil
                    deviceLatestLabels[removedID] = nil
                }
                if let selectedDeviceID, removedIDs.contains(selectedDeviceID) {
                    self.selectedDeviceID = devices.first(where: \.trackingEnabled)?.id ?? devices.first?.id
                    try? await refresh()
                    await loadSemanticPlaces()
                }
            }
            if appleConnected && networkAvailable {
                await refreshAppleDevices()
            }
        } catch {
            setStatus("Could not remove the AirTag accessory: \(error.localizedDescription)", isError: true)
        }
    }

    func disconnectApple() async {
        appleAuthGeneration += 1
        do {
            try credentialStore.deleteAppleItems()
            appleConnected = false
            appleAccountEmail = ""
            appleAccessoryNames = []
            appleAuthStep = .idle
            appleAuthError = nil
            applePending2FAMethod = nil
            appleProvider = nil
            activeAppleDeviceIDs = nil
            if googleConnected {
                let removedIDs = Set(devices.filter { $0.profileID == Self.appleProfileID }.map(\.id))
                devices.removeAll { $0.profileID == Self.appleProfileID }
                for id in removedIDs {
                    deviceLatestSightings[id] = nil
                    deviceLatestLabels[id] = nil
                }
                if let ringingDeviceID, removedIDs.contains(ringingDeviceID) {
                    self.ringingDeviceID = nil
                }
                if let selectedDeviceID, removedIDs.contains(selectedDeviceID) {
                    self.selectedDeviceID = devices.first(where: \.trackingEnabled)?.id ?? devices.first?.id
                    try? await refresh()
                    await loadSemanticPlaces()
                }
                setStatus("Disconnected Apple Find My. Local history remains on this Mac.", isError: false, autoDismiss: true)
            } else if isDemoMode {
                setStatus("Disconnected Apple Find My.", isError: false, autoDismiss: true)
            } else {
                try await resetWorkspaceState(clearCredentials: false, notifyDisconnect: false)
                setStatus("Disconnected Apple Find My. Local history remains on this Mac.", isError: false, autoDismiss: true)
            }
        } catch {
            setStatus(error.localizedDescription, isError: true)
        }
    }

    func refreshAppleDevices() async {
        guard appleConnected else { return }
        do {
            let ap = ensureAppleProvider()
            appleAccessoryNames = (try? ap.listAccessories()) ?? appleAccessoryNames
            let found = try await ap.discover()
            guard let database, !isDemoMode else { return }
            try await database.upsertProfile(id: Self.appleProfileID, provider: "apple-find-my", label: "Apple Find My")
            activeAppleDeviceIDs = Set(found.map { "apple-\($0.canonicID)" })
            try await mergeDiscoveredDevices(
                found,
                profileID: Self.appleProfileID,
                prefix: "apple-",
                database: database,
                preserveSelection: true,
                mergeIntoExisting: true
            )
            await refreshDeviceSummaries(in: database)
            if selectedDeviceID != nil {
                try? await refreshObservations()
            }
            appleAuthError = nil
        } catch {
            appleAuthError = error.localizedDescription
            setStatus("Could not refresh Apple Find My devices: \(error.localizedDescription)", isError: true)
        }
    }

    func resetAppleAuthFlow() {
        appleAuthGeneration += 1
        applePending2FAMethod = nil
        appleAuthStep = appleConnected ? .authenticated : .idle
        appleAuthError = nil
    }

    private func clearTransientAndSettingsState() {
        addresses = [:]
        deviceLatestSightings = [:]
        deviceLatestLabels = [:]
        observations = []
        latestObservation = nil
        semanticPlaces = []
        visibleGroups = []
        filteredGroups = []
        selectedSightingID = nil
        lastSuccessfulSyncMS = nil
        cooldownRemainingSeconds = 0
        lastRetentionSweepMS = 0
        geocodingStatus = .idle
        pollStageMessage = nil
        lastPollStageCode = nil
        ringingDeviceID = nil
        soundBusyDeviceID = nil
        soundTimerTask?.cancel()
        soundTimerTask = nil
        movementAlertsEnabled = false
        movementSensitivity = .balanced
        lastNotifiedSightingIDByDevice = [:]
        lastNotifiedAtMSByDevice = [:]
        searchQuery = ""
        pollingIntervalMinutes = 15
        retentionDays = 90
        simplified = true
        isGeocodingEnabled = false
        mapStyle = .standard
    }

    private func resetWorkspaceState(clearCredentials: Bool, notifyDisconnect: Bool) async throws {
        operationGeneration += 1
        historyWindowGeneration += 1
        geocodingGeneration += 1
        restoreTask?.cancel()
        restoreTask = nil
        let previousScheduler = schedulerTask
        schedulerTask = nil
        previousScheduler?.cancel()
        let previousOperation = operationTask
        operationTask = nil
        previousOperation?.cancel()
        let previousCooldown = cooldownTask
        cooldownTask = nil
        previousCooldown?.cancel()
        deviceSelectionTask?.cancel()
        deviceSelectionTask = nil
        historyWindowTask?.cancel()
        historyWindowTask = nil
        await previousScheduler?.value
        await previousOperation?.value
        await previousCooldown?.value
        if clearCredentials {
            try credentialStore.deleteConnectionItems()
        }
        await coordinator.reset()
        database = nil
        provider = nil
        appleProvider = nil
        googleConnected = false
        appleConnected = false
        activeAppleDeviceIDs = nil
        applePending2FAMethod = nil
        appleAuthGeneration += 1
        appleAuthStep = .idle
        appleAuthError = nil
        geocodingService = nil
        devices = []
        selectedDeviceID = nil
        isInspectorPresented = false
        clearTransientAndSettingsState()
        onboardingComplete = false
        isDemoMode = false
        if persistPreferences {
            UserDefaults.standard.set(false, forKey: "TagTrail.onboardingComplete")
            UserDefaults.standard.set(false, forKey: "TagTrail.demoMode")
        }
        connectionState = .notConnected
        if notifyDisconnect {
            setStatus("Disconnected Google account. Local history remains on this Mac.", isError: false, autoDismiss: true)
        } else {
            setStatus(nil)
        }
    }

    func reportCredentialImportError(_ error: Error) {
        if let credentialError = error as? CredentialStoreError {
            setStatus(credentialError.localizedDescription, isError: true)
        } else {
            setStatus("The selected credential export could not be read or imported.", isError: true)
        }
        connectionState = .authenticationRequired
    }

    func importGoogleCredentialFile(at url: URL) async throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let resolved = url.resolvingSymlinksInPath()
        let values = try resolved.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, let size = values.fileSize, size <= 512 * 1024 else {
            throw CredentialStoreError.invalidBundle
        }
        try await importGoogleCredentials(Data(contentsOf: resolved, options: [.mappedIfSafe]))
    }

    func deleteHistory() async {
        guard let database, let targetDeviceID = selectedDeviceID else { return }
        do {
            try await database.deleteHistory(deviceID: targetDeviceID)
            guard self.database === database else { return }
            deviceLatestSightings[targetDeviceID] = nil
            deviceLatestLabels[targetDeviceID] = nil
            if selectedDeviceID == targetDeviceID {
                addresses.removeAll()
                selectedSightingID = nil
                geocodingGeneration += 1
                geocodingStatus = .idle
            }
            try await refresh(expectedDeviceID: targetDeviceID)
            setStatus("Deleted local history for the selected tracker.", isError: false, autoDismiss: true)
        } catch {
            setStatus("Could not delete local history.", isError: true)
        }
    }

    func selectDevice(_ id: String?) {
        guard id != selectedDeviceID else { return }
        deviceSelectionTask?.cancel()
        historyWindowTask?.cancel()
        historyWindowTask = nil
        historyWindowGeneration += 1
        geocodingGeneration += 1
        geocodingStatus = .idle
        selectedDeviceID = id
        selectedSightingID = nil
        if id == nil {
            observations = []
            latestObservation = nil
            semanticPlaces = []
            addresses = [:]
            visibleGroups = []
            filteredGroups = []
            lastSuccessfulSyncMS = nil
            return
        }
        let requestedID = id
        let requestedWindow = historyWindow
        let generation = historyWindowGeneration
        deviceSelectionTask = Task {
            do {
                try await refresh(expectedDeviceID: requestedID, expectedWindow: requestedWindow, expectedHistoryGeneration: generation)
                guard !Task.isCancelled, selectedDeviceID == requestedID else { return }
                await loadSemanticPlaces(expectedDeviceID: requestedID)
                guard !Task.isCancelled, selectedDeviceID == requestedID else { return }
                mapFitToken += 1
            } catch is CancellationError {
                return
            } catch {
                if selectedDeviceID == requestedID {
                    observations = []
                    latestObservation = nil
                    semanticPlaces = []
                    addresses = [:]
                    visibleGroups = []
                    filteredGroups = []
                    lastSuccessfulSyncMS = nil
                    setStatus("Could not load this tracker's local history.", isError: true)
                }
            }
        }
    }

    func selectSighting(_ id: String?) {
        selectedSightingID = id
        geocodingGeneration += 1
        geocodingStatus = .idle
        Task { await updateAddress() }
    }

    func focusSelectedSighting() {
        mapFocusToken += 1
    }

    func requestMapFit() {
        mapFitToken += 1
    }

    func requestSearchFocus() {
        searchFocusToken += 1
    }

    func setSearchQuery(_ query: String) {
        searchQuery = query
        filteredGroups = Self.filterGroups(visibleGroups, query: searchQuery, addresses: addresses)
    }

    func dismissStatus() {
        statusDismissTask?.cancel()
        statusDismissTask = nil
        statusID = nil
        statusMessage = nil
        statusIsError = false
    }

    func setHistoryWindow(_ value: HistoryWindow) {
        historyWindowGeneration += 1
        let generation = historyWindowGeneration
        historyWindow = value
        historyWindowTask?.cancel()
        let previous = historyWindowTask
        historyWindowTask = Task {
            await previous?.value
            guard !Task.isCancelled, generation == historyWindowGeneration else { return }
            await setHistoryWindowAndWait(value, generation: generation)
        }
    }

    func setHistoryWindowAndWait(_ value: HistoryWindow, generation explicitGeneration: Int? = nil) async {
        let generation: Int
        if let explicitGeneration {
            generation = explicitGeneration
        } else {
            historyWindowGeneration += 1
            generation = historyWindowGeneration
            historyWindow = value
        }
        do {
            try await refreshObservations(expectedWindow: value, expectedHistoryGeneration: generation)
            guard !Task.isCancelled, historyWindowGeneration == generation, historyWindow == value else { return }
            mapFitToken += 1
        } catch is CancellationError {
            return
        } catch {
            if historyWindowGeneration == generation {
                setStatus("Could not load the requested history window.", isError: true)
            }
        }
    }

    func waitForHistoryWindowTask() async {
        await historyWindowTask?.value
    }

    func waitForDeviceSelectionTask() async {
        await deviceSelectionTask?.value
    }

    func jumpToLatestSightingWindow() async {
        guard let latest = latestObservation else { return }
        let nowMS = Int64(clock.now.timeIntervalSince1970 * 1000)
        let target: HistoryWindow
        if let cutoff = HistoryWindow.hour.cutoff(nowMS: nowMS), latest.effectiveTimeMS >= cutoff {
            target = .hour
        } else if let cutoff = HistoryWindow.day.cutoff(nowMS: nowMS), latest.effectiveTimeMS >= cutoff {
            target = .day
        } else if let cutoff = HistoryWindow.week.cutoff(nowMS: nowMS), latest.effectiveTimeMS >= cutoff {
            target = .week
        } else {
            target = .all
        }
        await setHistoryWindowAndWait(target)
        selectedSightingID = latest.id
        mapFocusToken += 1
    }

    func pollNow(expectedGeneration: Int? = nil) async {
        guard let device = selectedDevice, let deviceProvider = provider(for: device), let database else { return }
        let generation = expectedGeneration ?? operationGeneration
        guard networkAvailable else {
            connectionState = .offline
            setStatus("The Mac is offline. Polling will resume when network connectivity returns.", isError: true)
            return
        }
        let initialStage = device.profileID == Self.appleProfileID ? "apple-polling" : "fcm-connecting"
        connectionState = .polling
        pollingDeviceID = device.id
        lastPollStageCode = initialStage
        pollStageMessage = Self.stageDescription(for: initialStage)
        setStatus(nil)
        do {
            let outcome = try await coordinator.poll(device: device, provider: deviceProvider, database: database, manual: true) { [weak self] stage in
                let label = Self.stageDescription(for: stage)
                Task { @MainActor in
                    guard let self, self.operationGeneration == generation, self.connectionState == .polling else { return }
                    self.lastPollStageCode = stage
                    self.pollStageMessage = label
                }
            }
            guard !Task.isCancelled, generation == operationGeneration, onboardingComplete else {
                pollingDeviceID = nil
                pollStageMessage = nil
                lastPollStageCode = nil
                return
            }
            pollingDeviceID = nil
            pollStageMessage = nil
            lastPollStageCode = nil
            connectionState = outcome.insertedCount == 0 ? .noNewData : .ready
            if outcome.rejectedCount > 0 {
                setStatus("\(outcome.rejectedCount) invalid report(s) were rejected; valid reports were retained.", isError: false)
            } else if outcome.insertedCount == 0 {
                setStatus("Poll succeeded with no new reports available.", isError: false, autoDismiss: true)
            } else {
                setStatus("Recorded \(outcome.insertedCount) new sighting(s).", isError: false, autoDismiss: true)
            }
            lastSuccessfulSyncMS = Int64(clock.now.timeIntervalSince1970 * 1000)
            try await refresh()
            if outcome.insertedCount > 0 && movementAlertsEnabled {
                await evaluateMovementAlert(for: device, in: database)
            }
            await refreshCooldown()
        } catch is CancellationError {
            pollingDeviceID = nil
            pollStageMessage = nil
            lastPollStageCode = nil
            guard generation == operationGeneration, onboardingComplete, self.database != nil else { return }
            connectionState = networkAvailable ? .ready : .offline
        } catch {
            pollingDeviceID = nil
            pollStageMessage = nil
            guard generation == operationGeneration, onboardingComplete, self.database != nil else { return }
            show(error: error)
            lastPollStageCode = nil
            await refreshCooldown()
        }
    }

    func toggleSoundForSelectedDevice() {
        guard let deviceID = selectedDeviceID else { return }
        if ringingDeviceID == deviceID {
            Task { await stopSound(deviceID: deviceID) }
        } else {
            Task { await startSound(deviceID: deviceID) }
        }
    }

    func startSound(deviceID: String? = nil) async {
        guard let targetID = deviceID ?? selectedDeviceID,
              let device = devices.first(where: { $0.id == targetID }),
              let deviceProvider = provider(for: device),
              onboardingComplete,
              connectionState != .authenticationRequired,
              connectionState != .notConnected,
              connectionState != .loading else { return }
        if AppleFindMyProvider.isAirTag(device) {
            setStatus("Apple does not support ringing AirTags over the cloud.", isError: true)
            return
        }
        guard networkAvailable else {
            setStatus("The Mac is offline. Connect to the internet to play sound on \(device.name).", isError: true)
            return
        }
        guard soundBusyDeviceID == nil else { return }
        let generation = operationGeneration
        soundTimerTask?.cancel()
        soundTimerTask = nil
        soundBusyDeviceID = device.id
        let stage = device.profileID == Self.appleProfileID ? "apple-sound-requested" : "sound-requested"
        setStatus(Self.stageDescription(for: stage), isError: false)
        defer {
            if soundBusyDeviceID == device.id {
                soundBusyDeviceID = nil
            }
        }
        do {
            let acknowledged = try await deviceProvider.startSound(device: device)
            guard !Task.isCancelled, generation == operationGeneration, onboardingComplete else { return }
            if device.profileID != Self.appleProfileID {
                ringingDeviceID = device.id
                soundTimerTask?.cancel()
                soundTimerTask = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(60))
                    guard !Task.isCancelled, let self, self.ringingDeviceID == device.id else { return }
                    self.ringingDeviceID = nil
                    self.soundTimerTask = nil
                }
            }
            let message = acknowledged
                ? "Playing sound on \(device.name)."
                : "Sound command sent to \(device.name) (no acknowledgment yet)."
            setStatus(message, isError: false, autoDismiss: true)
        } catch is CancellationError {
            return
        } catch {
            guard generation == operationGeneration else { return }
            setStatus("Could not play sound on \(device.name): \(error.localizedDescription)", isError: true)
        }
    }

    func stopSound(deviceID: String? = nil) async {
        guard let targetID = deviceID ?? ringingDeviceID ?? selectedDeviceID,
              let device = devices.first(where: { $0.id == targetID }),
              let deviceProvider = provider(for: device),
              onboardingComplete,
              connectionState != .authenticationRequired,
              connectionState != .notConnected,
              connectionState != .loading else { return }
        guard networkAvailable else {
            setStatus("The Mac is offline. Connect to the internet to stop sound on \(device.name).", isError: true)
            return
        }
        guard soundBusyDeviceID == nil else { return }
        let generation = operationGeneration
        soundTimerTask?.cancel()
        soundTimerTask = nil
        soundBusyDeviceID = device.id
        setStatus(Self.stageDescription(for: "stop-sound-requested"), isError: false)
        defer {
            if soundBusyDeviceID == device.id {
                soundBusyDeviceID = nil
            }
        }
        do {
            let acknowledged = try await deviceProvider.stopSound(device: device)
            guard !Task.isCancelled, generation == operationGeneration, onboardingComplete else { return }
            if ringingDeviceID == device.id {
                ringingDeviceID = nil
            }
            let message = acknowledged
                ? "Stopped sound on \(device.name)."
                : "Stop sound command sent to \(device.name) (no acknowledgment yet)."
            setStatus(message, isError: false, autoDismiss: true)
        } catch is CancellationError {
            return
        } catch {
            guard generation == operationGeneration else { return }
            setStatus("Could not stop sound on \(device.name): \(error.localizedDescription)", isError: true)
        }
    }

    func setMovementAlertsEnabled(_ enabled: Bool) async {
        if enabled {
            let authorized = await notifier.requestAuthorization()
            if !authorized {
                movementAlertsEnabled = false
                if let database {
                    try? await database.setSetting(key: "notifications.movement_enabled", value: "false")
                }
                setStatus("Enable notifications for TagTrail in System Settings to receive movement alerts.", isError: true)
                return
            }
        }
        guard let database else {
            movementAlertsEnabled = enabled
            return
        }
        do {
            try await database.setSetting(key: "notifications.movement_enabled", value: enabled ? "true" : "false")
            movementAlertsEnabled = enabled
            setStatus(enabled ? "Movement alerts enabled." : "Movement alerts disabled.", isError: false, autoDismiss: true)
        } catch {
            setStatus("Could not save the movement alert preference.", isError: true)
        }
    }

    func setMovementSensitivity(_ value: MovementAlertSensitivity) async {
        guard let database else {
            movementSensitivity = value
            return
        }
        do {
            try await database.setSetting(key: "notifications.movement_sensitivity", value: value.rawValue)
            movementSensitivity = value
        } catch {
            setStatus("Could not save the movement alert sensitivity.", isError: true)
        }
    }

    func sendTestMovementNotification() {
        let sensitivityLabel = movementSensitivity.label
        Task { [weak self] in
            guard let self else { return }
            let authorized = await self.notifier.requestAuthorization()
            guard authorized else {
                self.setStatus("Notifications are unavailable or not authorized for TagTrail.", isError: true)
                return
            }
            await self.notifier.send(
                title: "TagTrail Test Alert",
                body: "Movement alerts are active (\(sensitivityLabel)).",
                identifier: "tagtrail-test-\(UUID().uuidString)"
            )
            self.setStatus("Sent a test movement alert.", isError: false, autoDismiss: true)
        }
    }

    private func evaluateMovementAlert(for device: TrackerDevice, in database: Database) async {
        guard movementAlertsEnabled else { return }
        let nowMS = Int64(clock.now.timeIntervalSince1970 * 1000)
        let sinceMS = nowMS - movementSensitivity.windowMS
        guard let recent = try? await database.latestObservations(deviceID: device.id, sinceMS: sinceMS, limit: 200) else {
            return
        }
        let lastSightingKey = "notifications.last_sighting.\(device.id)"
        let lastTimeKey = "notifications.last_at_ms.\(device.id)"
        let lastSightingID: String?
        if let cached = lastNotifiedSightingIDByDevice[device.id] {
            lastSightingID = cached
        } else {
            lastSightingID = try? await database.setting(key: lastSightingKey)
        }
        let lastAtMS: Int64?
        if let cached = lastNotifiedAtMSByDevice[device.id] {
            lastAtMS = cached
        } else {
            lastAtMS = (try? await database.setting(key: lastTimeKey)).flatMap(Int64.init)
        }
        guard let alert = MovementDetector.detect(
            device: device,
            sightings: recent,
            sensitivity: movementSensitivity,
            lastNotifiedSightingID: lastSightingID,
            lastNotifiedAtMS: lastAtMS,
            nowMS: nowMS
        ) else { return }
        lastNotifiedSightingIDByDevice[device.id] = alert.latestSightingID
        lastNotifiedAtMSByDevice[device.id] = nowMS
        try? await database.setSetting(key: lastSightingKey, value: alert.latestSightingID)
        try? await database.setSetting(key: lastTimeKey, value: String(nowMS))
        let meters = Int(alert.distanceMeters.rounded())
        await notifier.send(
            title: "\(alert.deviceName) moved",
            body: "\(alert.reason) (~\(meters) m).",
            identifier: "tagtrail-move-\(alert.deviceID)-\(alert.latestSightingID)"
        )
    }

    func startPollNow() {
        guard !isBusy, cooldownRemainingSeconds == 0 else { return }
        operationGeneration += 1
        let generation = operationGeneration
        operationTask?.cancel()
        let previous = operationTask
        operationTask = Task {
            await previous?.value
            guard !Task.isCancelled, generation == operationGeneration else { return }
            await pollNow(expectedGeneration: generation)
        }
    }

    func refresh(
        expectedDeviceID: String? = nil,
        expectedWindow: HistoryWindow? = nil,
        expectedHistoryGeneration: Int? = nil
    ) async throws {
        let targetID = expectedDeviceID ?? selectedDeviceID
        try await refreshObservations(
            expectedDeviceID: targetID,
            expectedWindow: expectedWindow,
            expectedHistoryGeneration: expectedHistoryGeneration
        )
        if let database, let targetID, selectedDeviceID == targetID {
            let currentDevices = isDemoMode
                ? try await database.devices(profileID: profileID)
                : try await loadLiveDevices(in: database)
            guard !Task.isCancelled, selectedDeviceID == targetID else { return }
            devices = currentDevices
            if let row = currentDevices.first(where: { $0.id == targetID }) {
                lastSuccessfulSyncMS = row.lastSuccessMS
            }
            await refreshDeviceSummaries(in: database)
        }
    }

    func setTracked(_ enabled: Bool, deviceID: String) async {
        guard let database else { return }
        do {
            try await database.setTracking(deviceID: deviceID, enabled: enabled)
            if enabled { await coordinator.resumeDevice(deviceID) }
            devices = isDemoMode
                ? try await database.devices(profileID: profileID)
                : try await loadLiveDevices(in: database)
        } catch {
            setStatus("Could not update tracking selection.", isError: true)
        }
    }

    func setPollingInterval(_ minutes: Int) async {
        guard [0, 5, 15, 30, 60].contains(minutes), let database else { return }
        do {
            try await database.setSetting(key: "poll.interval_minutes", value: String(minutes))
            pollingIntervalMinutes = minutes
            startScheduler()
        } catch {
            setStatus("Could not save the polling interval.", isError: true)
        }
    }

    func setRetention(_ days: Int) async {
        guard [0, 30, 90, 365].contains(days), let database else { return }
        do {
            try await database.setSetting(key: "retention.days", value: String(days))
            retentionDays = days
            if days > 0 {
                let nowMS = Int64(clock.now.timeIntervalSince1970 * 1000)
                let cutoff = nowMS - Int64(days) * 86_400_000
                try await database.retain(sinceMS: cutoff)
                lastRetentionSweepMS = nowMS
                try await refresh()
            }
        } catch {
            setStatus("Could not apply the retention setting.", isError: true)
        }
    }

    func setSimplified(_ value: Bool) async {
        guard let database else { return }
        do {
            try await database.setSetting(key: "display.simplified", value: value ? "true" : "false")
            simplified = value
            rebuildGroups()
        } catch {
            setStatus("Could not save the display preference.", isError: true)
        }
    }

    func setGeocodingEnabled(_ value: Bool) async {
        guard let database else { return }
        do {
            try await database.setSetting(key: "geocoding.enabled", value: value ? "true" : "false")
            isGeocodingEnabled = value
        } catch {
            setStatus("Could not save the geocoding preference.", isError: true)
            return
        }
        await updateAddress()
    }

    func enableGeocodingAndResolve() async {
        if !isGeocodingEnabled {
            await setGeocodingEnabled(true)
        } else {
            await updateAddress()
        }
    }

    func copySelectedCoordinates() {
        guard let coord = selectedCoordinate else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(String(format: "%.6f, %.6f", coord.latitude, coord.longitude), forType: .string)
        setStatus("Copied coordinates to clipboard.", isError: false, autoDismiss: true)
    }

    func openSelectedInAppleMaps() {
        guard let coord = selectedCoordinate else { return }
        let label = selectedDevice?.name ?? "TagTrail Tracker"
        var components = URLComponents(string: "https://maps.apple.com/")
        components?.queryItems = [
            URLQueryItem(name: "ll", value: String(format: "%.6f,%.6f", coord.latitude, coord.longitude)),
            URLQueryItem(name: "q", value: label),
        ]
        if let url = components?.url {
            NSWorkspace.shared.open(url)
        }
    }

    func updateAddress() async {
        guard let sighting = selectedSighting else {
            geocodingStatus = .idle
            return
        }
        if isDemoMode {
            geocodingStatus = .idle
            if let value = sighting.semanticLabel {
                mergeCachedAddresses([sighting.id: value])
            }
            return
        }
        guard let service = geocodingService, isGeocodingEnabled else {
            geocodingStatus = .idle
            return
        }
        if let label = sighting.semanticLabel, !label.isEmpty {
            geocodingStatus = .idle
            mergeCachedAddresses([sighting.id: label])
            return
        }
        guard sighting.kind == .geographic, sighting.latitude != nil, sighting.longitude != nil else {
            geocodingStatus = .idle
            return
        }
        geocodingGeneration += 1
        let generation = geocodingGeneration
        let sightingID = sighting.id
        do {
            let resolution = try await service.resolveAddress(
                for: sighting,
                enabled: isGeocodingEnabled,
                demo: false,
                onStartResolving: { [weak self] in
                    Task { @MainActor in
                        guard let self,
                              self.geocodingGeneration == generation,
                              self.selectedSighting?.id == sightingID else { return }
                        self.geocodingStatus = .resolving
                    }
                }
            )
            guard !Task.isCancelled,
                  self.geocodingGeneration == generation,
                  self.selectedSighting?.id == sightingID else { return }
            switch resolution {
            case .resolved(let value):
                mergeCachedAddresses([sightingID: value])
                geocodingStatus = .idle
            case .rateLimited:
                geocodingStatus = .rateLimited
            case .unavailable:
                geocodingStatus = .unavailable
            case .skipped:
                geocodingStatus = .idle
            }
        } catch is CancellationError {
            guard self.geocodingGeneration == generation else { return }
            geocodingStatus = .idle
        } catch {
            guard self.geocodingGeneration == generation,
                  self.selectedSighting?.id == sightingID else { return }
            geocodingStatus = .failed(error.localizedDescription)
            setStatus("The address cache could not be updated. Coordinates remain available.", isError: false)
        }
    }

    private func mergeCachedAddresses(_ newEntries: [String: String]) {
        guard !newEntries.isEmpty else { return }
        var changed = false
        for (key, value) in newEntries where addresses[key] != value {
            addresses[key] = value
            changed = true
        }
        if let latest = latestObservation, let label = newEntries[latest.id] ?? latest.semanticLabel {
            deviceLatestLabels[latest.deviceID] = label
        }
        pruneAddressCache()
        if changed, !searchQuery.isEmpty {
            filteredGroups = Self.filterGroups(visibleGroups, query: searchQuery, addresses: addresses)
        }
    }

    /// Keeps the in-memory address cache bounded while never evicting the
    /// currently selected sighting or currently visible latest sightings.
    private func pruneAddressCache() {
        guard addresses.count > maxAddressCache else { return }
        var criticalProtected = Set(deviceLatestSightings.values.map(\.id))
        if let latestID = latestObservation?.id { criticalProtected.insert(latestID) }
        if let selectedSightingID { criticalProtected.insert(selectedSightingID) }
        let protected = Set(observations.map(\.id)).union(criticalProtected)
        let staleKeys = addresses.keys.filter { !protected.contains($0) }
        for key in staleKeys {
            if addresses.count <= maxAddressCache { break }
            addresses[key] = nil
        }
        if addresses.count > maxAddressCache {
            for sighting in observations where addresses.count > maxAddressCache {
                if !criticalProtected.contains(sighting.id) {
                    addresses[sighting.id] = nil
                }
            }
        }
        if addresses.count > maxAddressCache {
            let remaining = addresses.keys.filter { !criticalProtected.contains($0) }
            for key in remaining {
                if addresses.count <= maxAddressCache { break }
                addresses[key] = nil
            }
        }
    }

    private func rebuildGroups() {
        visibleGroups = Simplifier.groups(observations, simplified: simplified).sorted { $0.endMS > $1.endMS }
        filteredGroups = Self.filterGroups(visibleGroups, query: searchQuery, addresses: addresses)
    }

    func saveSemanticPlace(label: String, coordinate: String) async {
        let cleanLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let device = selectedDevice, let database,
              let pair = Self.parseCoordinate(coordinate),
              !cleanLabel.isEmpty else {
            setStatus("Enter a place label and a valid latitude, longitude pair.", isError: true)
            return
        }
        do {
            let placeID = Self.semanticPlaceID(deviceID: device.id, label: cleanLabel)
            try await database.saveSemanticPlace(
                id: placeID, profileID: device.profileID, deviceID: device.id,
                label: cleanLabel, latitude: pair.0, longitude: pair.1
            )
            semanticPlaces = try await database.semanticPlaces(profileID: device.profileID, deviceID: device.id)
            setStatus("Saved “\(cleanLabel)” as a user-mapped approximate place.", isError: false, autoDismiss: true)
        } catch {
            setStatus("Could not save this semantic-place mapping.", isError: true)
        }
    }

    func deleteSemanticPlace(id: String) async {
        guard let device = selectedDevice, let database else { return }
        do {
            try await database.deleteSemanticPlace(id: id)
            try await database.setSetting(key: "semantic_place.\(device.id)", value: "")
            semanticPlaces = try await database.semanticPlaces(profileID: device.profileID, deviceID: device.id)
            setStatus("Removed semantic place mapping.", isError: false, autoDismiss: true)
        } catch {
            setStatus("Could not remove the semantic-place mapping.", isError: true)
        }
    }

    func exportCSV() {
        guard let device = selectedDevice, let database else { return }
        let window = historyWindow
        let cutoff = window.cutoff(nowMS: Int64(clock.now.timeIntervalSince1970 * 1000))
        let demoMode = isDemoMode
        let deviceName = device.name
        let deviceID = device.id
        let existingAddresses = addresses
        let localeID = Locale.current.identifier
        Task {
            do {
                let rows = try await ObservationHistory.exportRows(database: database, deviceID: deviceID, sinceMS: cutoff)
                var exportAddresses = existingAddresses
                if demoMode {
                    for row in rows where exportAddresses[row.id] == nil {
                        if let label = row.semanticLabel, !label.isEmpty {
                            exportAddresses[row.id] = label
                        }
                    }
                } else {
                    var resolvedByKey: [String: String?] = [:]
                    for row in rows where exportAddresses[row.id] == nil && row.kind == .geographic {
                        guard let latitude = row.latitude, let longitude = row.longitude else { continue }
                        let key = GeocodingService.cacheKey(latitude: latitude, longitude: longitude)
                        if let cached = resolvedByKey[key] {
                            if let label = cached { exportAddresses[row.id] = label }
                            continue
                        }
                        if let entry = try await database.geocode(key: key, locale: localeID),
                           entry.status == "resolved",
                           let label = entry.shortLabel ?? entry.fullAddress {
                            resolvedByKey[key] = label
                            exportAddresses[row.id] = label
                        } else {
                            resolvedByKey[key] = .some(nil)
                        }
                    }
                }
                let panel = NSSavePanel()
                panel.allowedContentTypes = [.commaSeparatedText]
                panel.nameFieldStringValue = "\(Self.filename(deviceName))-\(window.rawValue).csv"
                guard panel.runModal() == .OK, let url = panel.url else { return }
                let capturedAddresses = exportAddresses
                try await Task.detached(priority: .userInitiated) {
                    let csv = CSVExporter.string(deviceName: deviceName, observations: rows, addresses: capturedAddresses)
                    try Data(csv.utf8).write(to: url, options: .atomic)
                }.value
                let truncated = rows.count == ObservationHistory.exportRowCap
                    ? " (capped at \(ObservationHistory.exportRowCap)-row export limit)"
                    : ""
                setStatus("Exported \(rows.count) raw observation(s) to CSV\(truncated).", isError: false, autoDismiss: truncated.isEmpty)
            } catch {
                setStatus("CSV export failed. Check the destination and try again.", isError: true)
            }
        }
    }

    private func provider(for device: TrackerDevice) -> (any TrackerProvider)? {
        if isDemoMode { return provider }
        if device.profileID == Self.appleProfileID { return appleProvider }
        return provider
    }

    private func loadLiveDevices(in database: Database) async throws -> [TrackerDevice] {
        var combined: [TrackerDevice] = []
        if googleConnected || (provider != nil && !isDemoMode) {
            combined.append(contentsOf: try await database.devices(profileID: Self.googleProfileID))
        }
        if appleConnected {
            let appleRows = try await database.devices(profileID: Self.appleProfileID)
            if let activeAppleDeviceIDs {
                combined.append(contentsOf: appleRows.filter { activeAppleDeviceIDs.contains($0.id) })
            } else {
                combined.append(contentsOf: appleRows)
            }
        }
        return combined
    }

    private func mergeDiscoveredDevices(
        _ found: [ProviderDevice],
        profileID targetProfileID: String,
        prefix: String,
        database: Database,
        preserveSelection: Bool,
        mergeIntoExisting: Bool = false
    ) async throws {
        let prior = try await database.devices(profileID: targetProfileID)
        let updated = found.enumerated().map { index, item in
            let id = "\(prefix)\(item.canonicID)"
            let old = prior.first { $0.id == id }
            return TrackerDevice(
                id: id, profileID: targetProfileID, canonicID: item.canonicID, name: item.name, network: item.network,
                trackingEnabled: old?.trackingEnabled ?? Self.initialTrackingEnabled(existingDevices: prior, discoveredIndex: index),
                lastAttemptMS: old?.lastAttemptMS, lastSuccessMS: old?.lastSuccessMS, lastIngestionMS: old?.lastIngestionMS
            )
        }
        for device in updated { try await database.upsertDevice(device) }
        if mergeIntoExisting {
            devices = devices.filter { $0.profileID != targetProfileID } + updated
        } else {
            devices = updated
        }
        if preserveSelection, let selectedDeviceID, devices.contains(where: { $0.id == selectedDeviceID }) {
            return
        }
        selectedDeviceID = devices.first(where: \.trackingEnabled)?.id ?? devices.first?.id
    }

    private func activateGoogle(
        discover: Bool,
        allowLocalFallbackOnDiscoverError: Bool = false,
        expectedGeneration: Int? = nil
    ) async throws {
        let googleProvider = GoogleTrackerProvider(credentials: credentialStore, transport: worker, clock: clock)
        try await activateLiveWorkspace(
            provider: googleProvider,
            discover: discover,
            allowLocalFallbackOnDiscoverError: allowLocalFallbackOnDiscoverError,
            expectedGeneration: expectedGeneration
        )
        if (try? credentialStore.loadAppleSession()) != nil {
            do {
                try await activateAppleWorkspace(
                    discover: discover,
                    allowLocalFallbackOnDiscoverError: true,
                    expectedGeneration: expectedGeneration
                )
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                appleAuthError = error.localizedDescription
            }
        }
    }

    private func activateAppleWorkspace(
        discover: Bool,
        allowLocalFallbackOnDiscoverError: Bool = false,
        expectedGeneration: Int? = nil
    ) async throws {
        let reusingLiveDB = !isDemoMode && onboardingComplete && database != nil
        let liveDB: Database
        if let existing = database, reusingLiveDB {
            liveDB = existing
        } else {
            liveDB = try await DatabaseOpener.open(url: applicationSupport.appendingPathComponent("live.sqlite"))
        }
        try await liveDB.upsertProfile(id: Self.appleProfileID, provider: "apple-find-my", label: "Apple Find My")
        let ap = ensureAppleProvider()
        appleAccessoryNames = (try? ap.listAccessories()) ?? []
        if let savedEmail = ap.savedAccountEmail(), !savedEmail.isEmpty {
            appleAccountEmail = savedEmail
        }
        let prior = try await liveDB.devices(profileID: Self.appleProfileID)
        var discovered: [ProviderDevice]?
        var discoverFailure: Error?
        if discover {
            do {
                discovered = try await ap.discover()
            } catch {
                guard allowLocalFallbackOnDiscoverError, !prior.isEmpty, !(error is CancellationError) else {
                    throw error
                }
                discoverFailure = error
            }
        }
        guard !Task.isCancelled, expectedGeneration == nil || expectedGeneration == operationGeneration else {
            throw CancellationError()
        }

        if let discovered {
            activeAppleDeviceIDs = Set(discovered.map { "apple-\($0.canonicID)" })
        } else {
            activeAppleDeviceIDs = nil
        }

        if reusingLiveDB, database === liveDB {
            appleConnected = true
            appleAuthStep = .authenticated
            if let discovered {
                try await mergeDiscoveredDevices(
                    discovered,
                    profileID: Self.appleProfileID,
                    prefix: "apple-",
                    database: liveDB,
                    preserveSelection: true,
                    mergeIntoExisting: true
                )
            } else {
                devices = devices.filter { $0.profileID != Self.appleProfileID } + prior
                if selectedDeviceID == nil || !devices.contains(where: { $0.id == selectedDeviceID }) {
                    selectedDeviceID = devices.first(where: \.trackingEnabled)?.id ?? devices.first?.id
                }
            }
            try? await refreshObservations()
            await refreshDeviceSummaries(in: liveDB)
            await loadSemanticPlaces()
            if let discoverFailure {
                appleAuthError = discoverFailure.localizedDescription
            } else {
                appleAuthError = nil
            }
            if schedulerTask == nil { startScheduler() }
            return
        }

        let previousScheduler = schedulerTask
        schedulerTask = nil
        previousScheduler?.cancel()
        let previousCooldown = cooldownTask
        cooldownTask = nil
        previousCooldown?.cancel()
        deviceSelectionTask?.cancel()
        deviceSelectionTask = nil
        historyWindowTask?.cancel()
        historyWindowTask = nil
        historyWindowGeneration += 1
        geocodingGeneration += 1
        await previousScheduler?.value
        await previousCooldown?.value
        guard !Task.isCancelled, expectedGeneration == nil || expectedGeneration == operationGeneration else {
            throw CancellationError()
        }

        await coordinator.reset()
        clearTransientAndSettingsState()
        database = liveDB
        geocodingService = GeocodingService(database: liveDB, clock: clock)
        provider = nil
        googleConnected = false
        appleConnected = true
        appleAuthStep = .authenticated
        profileID = Self.appleProfileID
        isDemoMode = false
        if persistPreferences {
            UserDefaults.standard.set(false, forKey: "TagTrail.demoMode")
        }

        if let discovered {
            try await mergeDiscoveredDevices(discovered, profileID: Self.appleProfileID, prefix: "apple-", database: liveDB, preserveSelection: true)
        } else {
            devices = prior
            if selectedDeviceID == nil || !devices.contains(where: { $0.id == selectedDeviceID }) {
                selectedDeviceID = devices.first(where: \.trackingEnabled)?.id ?? devices.first?.id
            }
        }
        try await coordinator.restoreCooldown(from: liveDB)
        await refreshCooldown()
        try await loadSettings()
        if let pending = pendingInitialGeocodingPreference {
            pendingInitialGeocodingPreference = nil
            if pending {
                try? await liveDB.setSetting(key: "geocoding.enabled", value: "true")
                isGeocodingEnabled = true
            }
        }
        try await refreshObservations()
        await refreshDeviceSummaries(in: liveDB)
        await loadSemanticPlaces()
        guard !Task.isCancelled, expectedGeneration == nil || expectedGeneration == operationGeneration else {
            throw CancellationError()
        }
        rebuildGroups()
        onboardingComplete = true
        if persistPreferences {
            UserDefaults.standard.set(true, forKey: "TagTrail.onboardingComplete")
        }
        lastSuccessfulSyncMS = selectedDevice?.lastSuccessMS
        if let discoverFailure {
            show(error: discoverFailure)
        } else {
            appleAuthError = nil
            connectionState = networkAvailable ? .ready : .offline
        }
        mapFitToken += 1
        startScheduler()
    }

    func activateLiveWorkspace(
        provider liveProvider: any TrackerProvider,
        discover: Bool,
        allowLocalFallbackOnDiscoverError: Bool = false,
        expectedGeneration: Int? = nil
    ) async throws {
        let liveDB = try await DatabaseOpener.open(url: applicationSupport.appendingPathComponent("live.sqlite"))
        let liveProfileID = Self.googleProfileID
        try await liveDB.upsertProfile(id: liveProfileID, provider: "google-find-hub", label: "Google Find Hub")
        let prior = try await liveDB.devices(profileID: liveProfileID)

        var discovered: [ProviderDevice]?
        var discoverFailure: Error?
        if discover {
            do {
                discovered = try await liveProvider.discover()
            } catch {
                guard allowLocalFallbackOnDiscoverError, !prior.isEmpty, !(error is CancellationError) else {
                    throw error
                }
                discoverFailure = error
            }
        }

        guard !Task.isCancelled, expectedGeneration == nil || expectedGeneration == operationGeneration else {
            throw CancellationError()
        }

        let previousScheduler = schedulerTask
        schedulerTask = nil
        previousScheduler?.cancel()
        let previousCooldown = cooldownTask
        cooldownTask = nil
        previousCooldown?.cancel()
        deviceSelectionTask?.cancel()
        deviceSelectionTask = nil
        historyWindowTask?.cancel()
        historyWindowTask = nil
        historyWindowGeneration += 1
        geocodingGeneration += 1
        await previousScheduler?.value
        await previousCooldown?.value
        guard !Task.isCancelled, expectedGeneration == nil || expectedGeneration == operationGeneration else {
            throw CancellationError()
        }

        // Commit workspace switch only after discovery succeeds (or falls back
        // to non-empty local history), so Demo Mode stays untouched on error.
        await coordinator.reset()
        clearTransientAndSettingsState()
        database = liveDB
        geocodingService = GeocodingService(database: liveDB, clock: clock)
        provider = liveProvider
        googleConnected = true
        profileID = liveProfileID
        isDemoMode = false
        if persistPreferences {
            UserDefaults.standard.set(false, forKey: "TagTrail.demoMode")
        }

        if let discovered {
            try await mergeDiscoveredDevices(discovered, profileID: profileID, prefix: "google-", database: liveDB, preserveSelection: true)
        } else {
            devices = prior
            if selectedDeviceID == nil || !devices.contains(where: { $0.id == selectedDeviceID }) {
                selectedDeviceID = devices.first(where: \.trackingEnabled)?.id ?? devices.first?.id
            }
        }
        try await coordinator.restoreCooldown(from: liveDB)
        await refreshCooldown()
        try await loadSettings()
        if let pending = pendingInitialGeocodingPreference {
            pendingInitialGeocodingPreference = nil
            if pending {
                try? await liveDB.setSetting(key: "geocoding.enabled", value: "true")
                isGeocodingEnabled = true
            }
        }
        try await refreshObservations()
        await refreshDeviceSummaries(in: liveDB)
        await loadSemanticPlaces()
        guard !Task.isCancelled, expectedGeneration == nil || expectedGeneration == operationGeneration else {
            throw CancellationError()
        }
        rebuildGroups()
        onboardingComplete = true
        if persistPreferences {
            UserDefaults.standard.set(true, forKey: "TagTrail.onboardingComplete")
        }
        lastSuccessfulSyncMS = selectedDevice?.lastSuccessMS
        if let discoverFailure {
            show(error: discoverFailure)
        } else {
            connectionState = networkAvailable ? .ready : .offline
        }
        mapFitToken += 1
        startScheduler()
    }

    func startRestoreLiveConnection(
        loadCredentials: (() throws -> Data)? = nil,
        activate: ((Int) async throws -> Void)? = nil
    ) {
        restoreTask?.cancel()
        let generation = operationGeneration
        restoreTask = Task {
            await restoreLiveConnection(
                expectedGeneration: generation,
                loadCredentials: loadCredentials,
                activate: activate
            )
        }
    }

    func restoreLiveConnection(
        expectedGeneration: Int? = nil,
        loadCredentials: (() throws -> Data)? = nil,
        activate: ((Int) async throws -> Void)? = nil
    ) async {
        let generation = expectedGeneration ?? operationGeneration
        guard !Task.isCancelled, generation == operationGeneration else { return }
        if loadCredentials != nil || activate != nil {
            do {
                if let loadCredentials {
                    _ = try loadCredentials()
                } else {
                    _ = try credentialStore.load()
                }
                guard !Task.isCancelled, generation == operationGeneration else { return }
                if let activate {
                    try await activate(generation)
                } else {
                    try await activateGoogle(
                        discover: true,
                        allowLocalFallbackOnDiscoverError: true,
                        expectedGeneration: generation
                    )
                }
                guard !Task.isCancelled, generation == operationGeneration else { return }
                if selectedDevice != nil && latestObservation == nil && networkAvailable && cooldownRemainingSeconds == 0 && connectionState == .ready {
                    startPollNow()
                }
            } catch is CancellationError {
                return
            } catch CredentialStoreError.itemNotFound {
                guard !Task.isCancelled, generation == operationGeneration else { return }
                onboardingComplete = false
                connectionState = .notConnected
                if persistPreferences {
                    UserDefaults.standard.set(false, forKey: "TagTrail.onboardingComplete")
                }
            } catch CredentialStoreError.storage {
                guard !Task.isCancelled, generation == operationGeneration else { return }
                show(error: ProviderFailure.credentialsLocked)
            } catch CredentialStoreError.invalidBundle {
                guard !Task.isCancelled, generation == operationGeneration else { return }
                connectionState = .authenticationRequired
                setStatus(CredentialStoreError.invalidBundle.localizedDescription, isError: true)
            } catch {
                guard !Task.isCancelled, generation == operationGeneration else { return }
                show(error: error)
            }
            return
        }

        var hasGoogle = false
        var googleLoadError: Error?
        do {
            _ = try credentialStore.load()
            hasGoogle = true
        } catch CredentialStoreError.itemNotFound {
            hasGoogle = false
        } catch {
            googleLoadError = error
        }

        var hasApple = false
        var appleLoadError: Error?
        do {
            _ = try credentialStore.loadAppleSession()
            hasApple = true
        } catch CredentialStoreError.itemNotFound {
            hasApple = false
        } catch {
            appleLoadError = error
        }

        guard !Task.isCancelled, generation == operationGeneration else { return }
        if !hasGoogle && !hasApple {
            if let error = googleLoadError ?? appleLoadError {
                if case CredentialStoreError.storage = error {
                    show(error: ProviderFailure.credentialsLocked)
                } else if case CredentialStoreError.invalidBundle = error {
                    connectionState = .authenticationRequired
                    setStatus(CredentialStoreError.invalidBundle.localizedDescription, isError: true)
                } else {
                    show(error: error)
                }
            } else {
                onboardingComplete = false
                connectionState = .notConnected
                if persistPreferences {
                    UserDefaults.standard.set(false, forKey: "TagTrail.onboardingComplete")
                }
            }
            return
        }

        do {
            if hasGoogle {
                try await activateGoogle(
                    discover: true,
                    allowLocalFallbackOnDiscoverError: true,
                    expectedGeneration: generation
                )
            } else if hasApple {
                try await activateAppleWorkspace(
                    discover: true,
                    allowLocalFallbackOnDiscoverError: true,
                    expectedGeneration: generation
                )
            }
            if let appleLoadError {
                appleAuthError = appleLoadError.localizedDescription
            }
            guard !Task.isCancelled, generation == operationGeneration else { return }
            if selectedDevice != nil && latestObservation == nil && networkAvailable && cooldownRemainingSeconds == 0 && connectionState == .ready {
                startPollNow()
            }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, generation == operationGeneration else { return }
            show(error: error)
        }
    }

    private func loadSettings() async throws {
        guard let database else { return }
        if let value = try await database.setting(key: "poll.interval_minutes"), let parsed = Int(value), [0, 5, 15, 30, 60].contains(parsed) {
            pollingIntervalMinutes = parsed
        }
        if let value = try await database.setting(key: "retention.days"), let parsed = Int(value), [0, 30, 90, 365].contains(parsed) {
            retentionDays = parsed
        }
        if let value = try await database.setting(key: "display.simplified") { simplified = value != "false" }
        if let value = try await database.setting(key: "geocoding.enabled") { isGeocodingEnabled = value == "true" }
        if let value = try await database.setting(key: "map_style"), let parsed = MapStyleOption(rawValue: value) {
            mapStyle = parsed
        }
        if let value = try await database.setting(key: "notifications.movement_enabled") {
            movementAlertsEnabled = value == "true"
        }
        if let value = try await database.setting(key: "notifications.movement_sensitivity"),
           let parsed = MovementAlertSensitivity(rawValue: value) {
            movementSensitivity = parsed
        }
    }

    private func refreshObservations(
        expectedDeviceID: String? = nil,
        expectedWindow: HistoryWindow? = nil,
        expectedHistoryGeneration: Int? = nil
    ) async throws {
        guard let database, let targetID = expectedDeviceID ?? selectedDeviceID else {
            observations = []
            latestObservation = nil
            rebuildGroups()
            return
        }
        let queriedWindow = expectedWindow ?? historyWindow
        let nowMS = Int64(clock.now.timeIntervalSince1970 * 1000)
        let inWindow = try await database.latestObservations(
            deviceID: targetID,
            sinceMS: queriedWindow.cutoff(nowMS: nowMS),
            limit: ObservationHistory.displayLimit
        )
        let latest = try await database.latestObservations(deviceID: targetID, limit: 1).last
        guard !Task.isCancelled,
              selectedDeviceID == targetID,
              historyWindow == queriedWindow,
              expectedHistoryGeneration == nil || historyWindowGeneration == expectedHistoryGeneration else { return }

        let toPreload = inWindow + (latest.map { [$0] } ?? [])
        let preloadedAddresses: [String: String]
        if isDemoMode {
            var demoMap: [String: String] = [:]
            for item in toPreload {
                if let label = item.semanticLabel, !label.isEmpty {
                    demoMap[item.id] = label
                }
            }
            preloadedAddresses = demoMap
        } else {
            let cached = await Self.loadCachedAddresses(for: toPreload, database: database, localeIdentifier: Locale.current.identifier)
            guard !Task.isCancelled,
                  selectedDeviceID == targetID,
                  historyWindow == queriedWindow,
                  expectedHistoryGeneration == nil || historyWindowGeneration == expectedHistoryGeneration else { return }
            preloadedAddresses = cached
        }

        observations = inWindow
        latestObservation = latest
        for (id, value) in preloadedAddresses {
            addresses[id] = value
        }
        rebuildGroups()

        if let id = selectedSightingID, !inWindow.contains(where: { $0.id == id }) {
            selectedSightingID = nil
        }
        if selectedSightingID == nil {
            selectedSightingID = inWindow.last?.id
        }
        await updateAddress()
    }

    private func startScheduler() {
        schedulerTask?.cancel()
        guard provider != nil || appleProvider != nil else { return }
        schedulerTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(30))
                } catch is CancellationError {
                    return
                } catch {
                    self?.setStatus("The polling scheduler could not wait for its next cycle.", isError: true)
                    return
                }
                guard let self, !Task.isCancelled else { return }
                await self.refreshCooldown()
                await self.pollDueDevices()
                await self.cleanupRetention()
            }
        }
    }

    private func pollDueDevices() async {
        guard let database, (provider != nil || appleProvider != nil), pollingIntervalMinutes > 0, networkAvailable, !isBusy, !sleeping else { return }
        guard await coordinator.remainingCooldownMS() == 0,
              !(await coordinator.isAuthenticationPaused()) else { return }
        do {
            devices = isDemoMode
                ? try await database.devices(profileID: profileID)
                : try await loadLiveDevices(in: database)
            let nowMS = Int64(clock.now.timeIntervalSince1970 * 1000)
            for device in SchedulingPolicy.eligibleDevices(devices, nowMS: nowMS, intervalMinutes: pollingIntervalMinutes) {
                if Task.isCancelled { return }
                if await coordinator.isDevicePaused(device.id) { continue }
                guard let deviceProvider = provider(for: device) else { continue }
                let generation = operationGeneration
                let initialStage = device.profileID == Self.appleProfileID ? "apple-polling" : "fcm-connecting"
                connectionState = .polling
                pollingDeviceID = device.id
                lastPollStageCode = initialStage
                pollStageMessage = Self.stageDescription(for: initialStage)
                do {
                    let outcome = try await coordinator.poll(device: device, provider: deviceProvider, database: database, manual: false) { [weak self] stage in
                        let label = Self.stageDescription(for: stage)
                        Task { @MainActor in
                            guard let self, self.operationGeneration == generation, self.connectionState == .polling else { return }
                            self.lastPollStageCode = stage
                            self.pollStageMessage = label
                        }
                    }
                    guard !Task.isCancelled, self.operationGeneration == generation, self.database === database else {
                        pollingDeviceID = nil
                        pollStageMessage = nil
                        lastPollStageCode = nil
                        if connectionState == .polling {
                            connectionState = (isDemoMode || onboardingComplete) ? (networkAvailable ? .ready : .offline) : .notConnected
                        }
                        return
                    }
                    pollingDeviceID = nil
                    pollStageMessage = nil
                    lastPollStageCode = nil
                    connectionState = outcome.insertedCount == 0 ? .noNewData : .ready
                    if outcome.rejectedCount > 0 {
                        setStatus("\(outcome.rejectedCount) invalid report(s) were rejected; valid reports were retained.", isError: false)
                    } else if statusIsError {
                        setStatus(nil)
                    }
                    if device.id == selectedDeviceID {
                        lastSuccessfulSyncMS = Int64(clock.now.timeIntervalSince1970 * 1000)
                    }
                    try await refresh()
                    if outcome.insertedCount > 0 && movementAlertsEnabled {
                        await evaluateMovementAlert(for: device, in: database)
                    }
                    await refreshCooldown()
                } catch is CancellationError {
                    pollingDeviceID = nil
                    pollStageMessage = nil
                    lastPollStageCode = nil
                    if self.operationGeneration == generation, connectionState == .polling {
                        connectionState = (isDemoMode || onboardingComplete) ? (networkAvailable ? .ready : .offline) : .notConnected
                    }
                    return
                } catch {
                    pollingDeviceID = nil
                    pollStageMessage = nil
                    guard self.operationGeneration == generation, self.database === database else {
                        lastPollStageCode = nil
                        return
                    }
                    show(error: error)
                    lastPollStageCode = nil
                    await refreshCooldown()
                }
                break
            }
        } catch is CancellationError {
            pollingDeviceID = nil
            pollStageMessage = nil
            lastPollStageCode = nil
            if connectionState == .polling {
                connectionState = (isDemoMode || onboardingComplete) ? (networkAvailable ? .ready : .offline) : .notConnected
            }
            return
        } catch {
            pollingDeviceID = nil
            connectionState = .error("Local history unavailable")
        }
    }

    private func cleanupRetention() async {
        guard retentionDays > 0, let database else { return }
        let nowMS = Int64(clock.now.timeIntervalSince1970 * 1000)
        guard nowMS - lastRetentionSweepMS >= 12 * 60 * 60 * 1000 else { return }
        do {
            try await database.retain(sinceMS: nowMS - Int64(retentionDays) * 86_400_000)
            lastRetentionSweepMS = nowMS
        } catch {
            setStatus("Automatic history retention could not run.", isError: true)
        }
    }

    private func refreshCooldown() async {
        let milliseconds = await coordinator.remainingCooldownMS()
        let seconds = Int((milliseconds + 999) / 1000)
        cooldownRemainingSeconds = seconds
        if seconds > 0 {
            ensureCooldownTicker()
        } else {
            cooldownTask?.cancel()
            cooldownTask = nil
        }
        if let lastSuccessfulSyncMS, pollingIntervalMinutes > 0, networkAvailable,
           Int64(clock.now.timeIntervalSince1970 * 1000) - lastSuccessfulSyncMS > Int64(pollingIntervalMinutes * 2) * 60_000,
           (connectionState == .ready || connectionState == .noNewData) {
            connectionState = .stale
        }
    }

    private func ensureCooldownTicker() {
        guard cooldownTask == nil else { return }
        cooldownTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(1))
                } catch {
                    return
                }
                guard let self, !Task.isCancelled else { return }
                let ms = await self.coordinator.remainingCooldownMS()
                let secs = Int((ms + 999) / 1000)
                self.cooldownRemainingSeconds = secs
                if secs <= 0 {
                    self.cooldownTask = nil
                    return
                }
            }
        }
    }

    private func loadSemanticPlaces(expectedDeviceID: String? = nil) async {
        let targetID = expectedDeviceID ?? selectedDeviceID
        guard let targetID, let device = devices.first(where: { $0.id == targetID }), let database else {
            if selectedDeviceID == targetID { semanticPlaces = [] }
            return
        }
        do {
            let saved = try await database.semanticPlaces(profileID: device.profileID, deviceID: device.id)
            guard !Task.isCancelled, selectedDeviceID == targetID else { return }
            if !saved.isEmpty {
                semanticPlaces = saved
                return
            }
            guard let json = try await database.setting(key: "semantic_place.\(device.id)"),
                  !json.isEmpty,
                  let data = json.data(using: .utf8) else {
                semanticPlaces = []
                return
            }
            let record = try JSONDecoder().decode(SemanticPlaceRecord.self, from: data)
            guard record.latitude.isFinite, record.longitude.isFinite,
                  (-90...90).contains(record.latitude), (-180...180).contains(record.longitude) else {
                semanticPlaces = []
                return
            }
            let placeID = Self.semanticPlaceID(deviceID: device.id, label: record.label)
            try await database.saveSemanticPlace(
                id: placeID, profileID: device.profileID,
                deviceID: device.id, label: record.label,
                latitude: record.latitude, longitude: record.longitude
            )
            semanticPlaces = try await database.semanticPlaces(profileID: device.profileID, deviceID: device.id)
            try await database.setSetting(key: "semantic_place.\(device.id)", value: "")
        } catch {
            if selectedDeviceID == targetID {
                semanticPlaces = []
                setStatus("Saved semantic-place mappings could not be read.", isError: true)
            }
        }
    }

    private func show(error: Error) {
        if let failure = error as? ProviderFailure {
            switch failure {
            case .authenticationRequired, .browserSignInRejected, .credentialsLocked:
                connectionState = .authenticationRequired
            case .unsupportedDevice:
                connectionState = .unsupportedDevice
            case .rateLimited(let until):
                connectionState = .rateLimited(until: until ?? Date().addingTimeInterval(60))
            case .networkUnavailable:
                connectionState = .offline
            case .timeout:
                connectionState = .offline
                setStatus(ProviderFailure.timeoutHint(for: lastPollStageCode), isError: true)
                return
            case .timeoutAt(let stage):
                connectionState = .offline
                setStatus(ProviderFailure.timeoutHint(for: stage), isError: true)
                return
            default:
                connectionState = .error(failure.localizedDescription)
            }
            setStatus(failure.localizedDescription, isError: true)
        } else if let failure = error as? WorkerTransportError {
            connectionState = failure == .timeout ? .offline : .error("Worker protocol error")
            if failure == .timeout {
                setStatus(ProviderFailure.timeoutHint(for: lastPollStageCode), isError: true)
            } else {
                setStatus("The bundled provider worker could not complete the request.", isError: true)
            }
        } else {
            connectionState = .error("Operation failed")
            setStatus(error.localizedDescription, isError: true)
        }
    }

    private func setStatus(_ message: String?, isError: Bool = false, autoDismiss: Bool = false) {
        statusDismissTask?.cancel()
        statusDismissTask = nil
        statusID = message == nil ? nil : UUID()
        statusMessage = message
        statusIsError = isError && message != nil
        if autoDismiss, message != nil {
            statusDismissTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled else { return }
                self?.statusID = nil
                self?.statusMessage = nil
                self?.statusIsError = false
                self?.statusDismissTask = nil
            }
        }
    }

    private func observePowerState() {
        let center = NSWorkspace.shared.notificationCenter
        lifecycle.addWorkspaceObserver(center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.schedulerTask?.cancel()
                self?.schedulerTask = nil
                self?.operationTask?.cancel()
                self?.cooldownTask?.cancel()
                self?.cooldownTask = nil
                self?.sleeping = true
                await self?.coordinator.setSuspended(true)
            }
        })
        lifecycle.addWorkspaceObserver(center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.sleeping = false
                await self?.coordinator.setSuspended(false)
                await self?.refreshCooldown()
                self?.startScheduler()
            }
        })
    }

    /// Reacts to system memory pressure by flushing in-memory caches
    /// (addresses, observations) so the app does not contribute to
    /// system-wide RAM exhaustion.
    private func observeMemoryPressure() {
        let source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.warning, .critical],
            queue: .main
        )
        source.setEventHandler { [weak self, weak source] in
            guard let self, let source else { return }
            let pressure = source.data
            Task { @MainActor in
                if pressure.contains(.critical) {
                    self.addresses.removeAll(keepingCapacity: false)
                    if self.observations.count > 1 {
                        self.observations = self.latestObservation.map { [$0] } ?? []
                        self.rebuildGroups()
                        self.setStatus("Trimmed older sightings from memory under system pressure; switch time windows to reload.", isError: false)
                    } else {
                        self.rebuildGroups()
                    }
                } else if pressure.contains(.warning) {
                    self.pruneAddressCache()
                }
            }
        }
        source.resume()
        lifecycle.setMemoryPressureSource(source)
    }

    func refreshDeviceSummaries(in database: Database) async {
        var latestByDevice: [String: Sighting] = [:]
        var labelsByDevice: [String: String] = [:]
        var needsGeocode: [Sighting] = []
        for device in devices {
            if let latest = try? await database.latestObservations(deviceID: device.id, limit: 1).last {
                latestByDevice[device.id] = latest
                if let label = latest.semanticLabel, !label.isEmpty {
                    labelsByDevice[device.id] = label
                } else if let cachedMem = addresses[latest.id] {
                    labelsByDevice[device.id] = cachedMem
                } else if !isDemoMode {
                    needsGeocode.append(latest)
                }
            }
        }
        if !needsGeocode.isEmpty {
            let resolved = await Self.loadCachedAddresses(
                for: needsGeocode,
                database: database,
                localeIdentifier: Locale.current.identifier
            )
            for sighting in needsGeocode {
                if let label = resolved[sighting.id] {
                    labelsByDevice[sighting.deviceID] = label
                }
            }
        }
        guard self.database === database else { return }
        deviceLatestSightings = latestByDevice
        deviceLatestLabels = labelsByDevice
    }

    // MARK: - Testable Pure & Async Helpers

    nonisolated static func stageDescription(for code: String) -> String {
        switch code {
        case "browser-authentication": "Finish signing in with Google in your browser…"
        case "browser-signin-rejected": "Google rejected this browser session…"
        case "exchanging-credentials": "Exchanging Google session tokens…"
        case "registering-push": "Registering push receiver…"
        case "exchanging-token": "Exchanging Google OAuth token…"
        case "unlocking-keys": "Unlock your Find Hub keys in the browser…"
        case "fcm-connecting": "Connecting to Find Hub push service…"
        case "trail-requested": "Requesting recent Find Hub sightings…"
        case "current-requested": "Pinging Find Hub network for live location…"
        case "reregistering-fcm": "Refreshing push registration…"
        case "push-received": "Receiving encrypted location report…"
        case "decrypting": "Decrypting tracker location…"
        case "sound-requested": "Sending play sound command…"
        case "stop-sound-requested": "Sending stop sound command…"
        case "apple-authenticating": "Signing in with Apple Find My…"
        case "apple-2fa": "Waiting for Apple two-factor verification…"
        case "apple-polling": "Requesting location from Apple Find My…"
        case "apple-sound-requested": "Sending Play Sound alert via Apple Find My…"
        case "apple-discovering": "Loading Apple devices and AirTags…"
        default: "Contacting Google Find Hub…"
        }
    }

    nonisolated static func requiresRetentionConfirmation(newDays: Int, currentDays: Int) -> Bool {
        newDays == 0 || currentDays == 0 || newDays < currentDays
    }

    nonisolated static func initialTrackingEnabled(existingDevices: [TrackerDevice], discoveredIndex: Int) -> Bool {
        existingDevices.isEmpty && discoveredIndex == 0
    }

    nonisolated static func semanticPlaceID(deviceID: String, label: String) -> String {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let allowed = CharacterSet.alphanumerics
        var slug = trimmed.unicodeScalars.map { allowed.contains($0) ? String($0) : "-" }.joined()
        while slug.contains("--") {
            slug = slug.replacingOccurrences(of: "--", with: "-")
        }
        slug = slug.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        if slug.isEmpty { slug = "place" }
        let digest = SHA256.hash(data: Data(trimmed.utf8)).prefix(3).map { String(format: "%02x", $0) }.joined()
        return "app-place-\(deviceID)-\(slug)-\(digest)"
    }

    nonisolated static func loadCachedAddresses(
        for sightings: [Sighting],
        database: Database,
        localeIdentifier: String = Locale.current.identifier
    ) async -> [String: String] {
        var resolvedByKey: [String: String?] = [:]
        var result: [String: String] = [:]
        for sighting in sightings {
            if let label = sighting.semanticLabel, !label.isEmpty {
                result[sighting.id] = label
                continue
            }
            guard sighting.kind == .geographic,
                  let latitude = sighting.latitude,
                  let longitude = sighting.longitude else { continue }
            let key = GeocodingService.cacheKey(latitude: latitude, longitude: longitude)
            let cached: String?
            if let existing = resolvedByKey[key] {
                cached = existing
            } else {
                let entry = try? await database.geocode(key: key, locale: localeIdentifier)
                let label = (entry?.status == "resolved") ? (entry?.shortLabel ?? entry?.fullAddress) : nil
                resolvedByKey[key] = label
                cached = label
            }
            if let cached { result[sighting.id] = cached }
        }
        return result
    }

    nonisolated static func filterGroups(
        _ groups: [ObservationGroup],
        query: String,
        addresses: [String: String]
    ) -> [ObservationGroup] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return groups }
        return groups.filter { group in
            let row = group.representative
            if let address = addresses[row.id], address.localizedCaseInsensitiveContains(needle) { return true }
            if let label = row.semanticLabel, label.localizedCaseInsensitiveContains(needle) { return true }
            if row.timestampProvenance.localizedCaseInsensitiveContains(needle) { return true }
            if let lat = row.latitude, let lon = row.longitude {
                let coord = String(format: "%.5f, %.5f", lat, lon)
                if coord.localizedCaseInsensitiveContains(needle) { return true }
            }
            return false
        }
    }

    private static func filename(_ name: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        return name.unicodeScalars.map { allowed.contains($0) ? String($0) : "-" }.joined()
    }

    private static func parseCoordinate(_ string: String) -> (Double, Double)? {
        let values = string.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard values.count == 2, values[0].isFinite, values[1].isFinite,
              (-90...90).contains(values[0]), (-180...180).contains(values[1]) else { return nil }
        return (values[0], values[1])
    }
}

private final class LifecycleResources: @unchecked Sendable {
    private let lock = NSLock()
    private var connectivityMonitor: ConnectivityMonitor?
    private var memoryPressureSource: DispatchSourceMemoryPressure?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var tasks: [String: Task<Void, Never>] = [:]

    func setConnectivityMonitor(_ monitor: ConnectivityMonitor) {
        lock.lock()
        connectivityMonitor = monitor
        lock.unlock()
    }

    func setMemoryPressureSource(_ source: DispatchSourceMemoryPressure) {
        lock.lock()
        let previous = memoryPressureSource
        memoryPressureSource = source
        lock.unlock()
        previous?.cancel()
    }

    func addWorkspaceObserver(_ observer: NSObjectProtocol) {
        lock.lock()
        workspaceObservers.append(observer)
        lock.unlock()
    }

    func setTask(_ key: String, _ task: Task<Void, Never>?) {
        lock.lock()
        if let task {
            tasks[key] = task
        } else {
            tasks.removeValue(forKey: key)
        }
        lock.unlock()
    }

    func cleanup() {
        lock.lock()
        let tasksToCancel = Array(tasks.values)
        tasks.removeAll()
        let source = memoryPressureSource
        memoryPressureSource = nil
        let observers = workspaceObservers
        workspaceObservers.removeAll()
        let monitor = connectivityMonitor
        connectivityMonitor = nil
        lock.unlock()

        tasksToCancel.forEach { $0.cancel() }
        monitor?.stop()
        source?.cancel()
        if !observers.isEmpty {
            let center = NSWorkspace.shared.notificationCenter
            observers.forEach(center.removeObserver)
        }
    }
}
