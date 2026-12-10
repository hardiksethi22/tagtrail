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

    var symbol: String {
        switch self {
        case .ready, .noNewData: "checkmark.circle.fill"
        case .polling, .loading: "arrow.triangle.2.circlepath"
        case .offline, .stale: "wifi.slash"
        case .authenticationRequired, .error, .unsupportedDevice: "exclamationmark.triangle.fill"
        case .rateLimited: "clock.fill"
        case .notConnected: "circle"
        }
    }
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
    private(set) var statusMessage: String?
    private(set) var statusIsError = false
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
    private(set) var mapFitToken = 0
    private(set) var mapFocusToken = 0

    @ObservationIgnored private let maxAddressCache = 100
    @ObservationIgnored private let clock: any TagTrailClock
    @ObservationIgnored private let credentialStore = KeychainCredentialStore()
    @ObservationIgnored private let worker: WorkerProcessClient
    @ObservationIgnored private let coordinator: PollCoordinator
    @ObservationIgnored private let connectivityMonitor = ConnectivityMonitor()
    @ObservationIgnored private let applicationSupport: URL
    @ObservationIgnored private var database: Database?
    @ObservationIgnored private var provider: (any TrackerProvider)?
    @ObservationIgnored private var profileID = ""
    @ObservationIgnored private var schedulerTask: Task<Void, Never>?
    @ObservationIgnored private var operationTask: Task<Void, Never>?
    @ObservationIgnored private var deviceSelectionTask: Task<Void, Never>?
    @ObservationIgnored private var cooldownTask: Task<Void, Never>?
    @ObservationIgnored private var statusDismissTask: Task<Void, Never>?
    @ObservationIgnored private var geocodingService: GeocodingService?
    @ObservationIgnored private var lastRetentionSweepMS: Int64 = 0
    @ObservationIgnored private var workspaceObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var memoryPressureSource: DispatchSourceMemoryPressure?
    @ObservationIgnored private var sleeping = false

    init(
        clock: any TagTrailClock = SystemTagTrailClock(),
        supportDirectory: URL? = nil,
        restoreSessionOnLaunch: Bool = true
    ) {
        self.clock = clock
        self.coordinator = PollCoordinator(clock: clock)
        let support = supportDirectory
            ?? (try? FileManager.default.url(
                for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false
            ))?.appendingPathComponent("TagTrail", isDirectory: true)
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/TagTrail", isDirectory: true)
        self.applicationSupport = support
        self.worker = WorkerProcessClient(workingDirectory: support)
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
                Task { await restoreLiveConnection() }
            }
        }
    }

    deinit {
        schedulerTask?.cancel()
        operationTask?.cancel()
        deviceSelectionTask?.cancel()
        cooldownTask?.cancel()
        statusDismissTask?.cancel()
        connectivityMonitor.stop()
        memoryPressureSource?.cancel()
        let center = NSWorkspace.shared.notificationCenter
        workspaceObservers.forEach(center.removeObserver)
    }

    var selectedDevice: TrackerDevice? { devices.first { $0.id == selectedDeviceID } }
    var semanticPlace: SemanticPlace? { semanticPlaces.first }
    var selectedSighting: Sighting? {
        if let selectedSightingID, let selected = observations.first(where: { $0.id == selectedSightingID }) {
            return selected
        }
        if let selectedSightingID, latestObservation?.id == selectedSightingID {
            return latestObservation
        }
        return observations.last ?? latestObservation
    }
    var selectedAddress: String? { selectedSighting.flatMap { addresses[$0.id] ?? $0.semanticLabel } }
    var visibleGroups: [ObservationGroup] {
        Simplifier.groups(observations, simplified: simplified).sorted { $0.endMS > $1.endMS }
    }
    var filteredGroups: [ObservationGroup] {
        Self.filterGroups(visibleGroups, query: searchQuery, addresses: addresses)
    }
    var isShowingOutOfWindowEmptyState: Bool {
        observations.isEmpty && latestObservation != nil
    }
    var modeLabel: String { isDemoMode ? "Demo Mode" : "Google Find Hub" }
    var isBusy: Bool { connectionState == .polling }
    var filteredCountLabel: String {
        let cap = observations.count == ObservationHistory.displayLimit ? " (latest \(ObservationHistory.displayLimit) raw)" : ""
        return "\(visibleGroups.count) \(simplified ? "groups" : "sightings") in \(historyWindow.rawValue)\(cap)"
    }
    var canExportOrPoll: Bool { onboardingComplete && selectedDevice != nil }

    func enterDemo() async {
        schedulerTask?.cancel()
        schedulerTask = nil
        operationTask?.cancel()
        operationTask = nil
        deviceSelectionTask?.cancel()
        deviceSelectionTask = nil
        do {
            let demoURL = applicationSupport.appendingPathComponent("demo.sqlite")
            let demoDB = try await DatabaseOpener.open(url: demoURL)
            database = demoDB
            let demoProvider = DemoProvider(clock: clock)
            provider = demoProvider
            geocodingService = nil
            profileID = "demo-profile"
            isDemoMode = true
            onboardingComplete = true
            searchQuery = ""
            // Demo is a per-launch choice, never a persisted preference.
            UserDefaults.standard.removeObject(forKey: "TagTrail.demoMode")
            UserDefaults.standard.set(true, forKey: "TagTrail.onboardingComplete")
            try await demoDB.upsertProfile(id: profileID, provider: "demo", label: "Demo data")
            let found = try await demoProvider.discover()
            let prior = try await demoDB.devices(profileID: profileID)
            devices = found.enumerated().map { index, item in
                let id = "demo-\(item.canonicID)"
                let old = prior.first { $0.id == id }
                return TrackerDevice(
                    id: id, profileID: profileID, canonicID: item.canonicID, name: item.name, network: item.network,
                    trackingEnabled: old?.trackingEnabled ?? Self.initialTrackingEnabled(existingDevices: prior, discoveredIndex: index),
                    lastAttemptMS: old?.lastAttemptMS, lastSuccessMS: old?.lastSuccessMS, lastIngestionMS: old?.lastIngestionMS
                )
            }
            for device in devices { try await demoDB.upsertDevice(device) }
            selectedDeviceID = devices.first(where: \.trackingEnabled)?.id ?? devices.first?.id
            try await coordinator.restoreCooldown(from: demoDB)
            try await refreshObservations()
            await loadSemanticPlaces()
            try await loadSettings()
            connectionState = .ready
            if let device = selectedDevice {
                do {
                    _ = try await coordinator.poll(device: device, provider: demoProvider, database: demoDB, manual: false)
                } catch {
                    show(error: error)
                }
            }
            try await refresh()
            await refreshCooldown()
            mapFitToken += 1
            startScheduler()
        } catch {
            connectionState = .error("Demo data could not be loaded")
            setStatus("TagTrail could not initialize its separate demo history.", isError: true)
        }
    }

    func importGoogleCredentials(_ data: Data) async throws {
        try KeychainCredentialStore.validate(data)
        schedulerTask?.cancel()
        schedulerTask = nil
        operationTask?.cancel()
        operationTask = nil
        deviceSelectionTask?.cancel()
        deviceSelectionTask = nil
        try credentialStore.save(data)
        try credentialStore.deleteSetupUsername()
        isDemoMode = false
        UserDefaults.standard.set(false, forKey: "TagTrail.demoMode")
        try await activateGoogle(discover: true)
    }

    func connectGoogle(using browser: BrowserAuthentication? = nil) async {
        let hadLiveConnection = onboardingComplete && !isDemoMode
        do {
            let support = applicationSupport
            try await Task.detached {
                try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
            }.value
            provider = GoogleTrackerProvider(credentials: credentialStore, transport: worker, clock: clock)
            connectionState = .loading
            setStatus(nil)
            try await provider?.authenticate(using: browser)
            try credentialStore.deleteSetupUsername()
            await coordinator.authenticationRepaired()
            try await activateGoogle(discover: true)
        } catch is CancellationError {
            connectionState = hadLiveConnection ? .ready : .notConnected
            setStatus("Authentication was cancelled. Local history is unchanged; any saved credential updates remain in Keychain.", isError: false)
            if hadLiveConnection, !Task.isCancelled { startScheduler() }
        } catch {
            show(error: error)
            if hadLiveConnection, !Task.isCancelled { startScheduler() }
        }
    }

    func startGoogleConnect(using browser: BrowserAuthentication) {
        schedulerTask?.cancel()
        let previousScheduler = schedulerTask
        schedulerTask = nil
        operationTask?.cancel()
        operationTask = Task {
            await previousScheduler?.value
            await connectGoogle(using: browser)
        }
    }

    func reconnectGoogle() {
        schedulerTask?.cancel()
        let previousScheduler = schedulerTask
        schedulerTask = nil
        operationTask?.cancel()
        operationTask = Task {
            await previousScheduler?.value
            await connectGoogle(using: nil)
        }
    }

    func cancelProviderOperation() {
        operationTask?.cancel()
        operationTask = nil
        connectionState = (isDemoMode || onboardingComplete) ? .ready : .notConnected
        setStatus("Authentication was cancelled. Local history is unchanged; any saved credential updates remain in Keychain.", isError: false)
        if onboardingComplete { startScheduler() }
    }

    func disconnectGoogle() async {
        schedulerTask?.cancel()
        schedulerTask = nil
        operationTask?.cancel()
        await operationTask?.value
        operationTask = nil
        deviceSelectionTask?.cancel()
        deviceSelectionTask = nil
        cooldownTask?.cancel()
        cooldownTask = nil
        do {
            try credentialStore.deleteConnectionItems()
            database = nil
            provider = nil
            geocodingService = nil
            devices = []
            observations = []
            latestObservation = nil
            semanticPlaces = []
            addresses = [:]
            selectedDeviceID = nil
            selectedSightingID = nil
            lastSuccessfulSyncMS = nil
            cooldownRemainingSeconds = 0
            onboardingComplete = false
            isDemoMode = false
            UserDefaults.standard.set(false, forKey: "TagTrail.onboardingComplete")
            UserDefaults.standard.set(false, forKey: "TagTrail.demoMode")
            connectionState = .notConnected
            setStatus("Disconnected Google account. Local history remains on this Mac.", isError: false, autoDismiss: true)
        } catch {
            setStatus(error.localizedDescription, isError: true)
        }
    }

    func leaveDemo() {
        schedulerTask?.cancel()
        schedulerTask = nil
        operationTask?.cancel()
        operationTask = nil
        deviceSelectionTask?.cancel()
        deviceSelectionTask = nil
        cooldownTask?.cancel()
        cooldownTask = nil
        database = nil
        provider = nil
        geocodingService = nil
        devices = []
        observations = []
        latestObservation = nil
        semanticPlaces = []
        addresses = [:]
        selectedDeviceID = nil
        selectedSightingID = nil
        lastSuccessfulSyncMS = nil
        cooldownRemainingSeconds = 0
        searchQuery = ""
        isDemoMode = false
        onboardingComplete = false
        UserDefaults.standard.set(false, forKey: "TagTrail.demoMode")
        UserDefaults.standard.set(false, forKey: "TagTrail.onboardingComplete")
        connectionState = .notConnected
        setStatus(nil)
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
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard let size = attributes[.size] as? NSNumber, size.intValue <= 512 * 1024 else {
            throw CredentialStoreError.invalidBundle
        }
        try await importGoogleCredentials(Data(contentsOf: url, options: [.mappedIfSafe]))
    }

    func deleteHistory() async {
        guard let database else { return }
        do {
            try await database.deleteHistory(deviceID: selectedDeviceID)
            try await refresh()
            setStatus("Deleted local history for the selected tracker.", isError: false, autoDismiss: true)
        } catch {
            setStatus("Could not delete local history.", isError: true)
        }
    }

    func selectDevice(_ id: String?) {
        guard id != selectedDeviceID else { return }
        deviceSelectionTask?.cancel()
        selectedDeviceID = id
        selectedSightingID = nil
        observations = []
        latestObservation = nil
        semanticPlaces = []
        addresses = [:]
        lastSuccessfulSyncMS = nil
        let requestedID = id
        deviceSelectionTask = Task {
            do {
                try await refresh(expectedDeviceID: requestedID)
                guard !Task.isCancelled, selectedDeviceID == requestedID else { return }
                await loadSemanticPlaces(expectedDeviceID: requestedID)
                guard !Task.isCancelled, selectedDeviceID == requestedID else { return }
                mapFitToken += 1
            } catch is CancellationError {
                return
            } catch {
                if selectedDeviceID == requestedID {
                    setStatus("Could not load this tracker's local history.", isError: true)
                }
            }
        }
    }

    func selectSighting(_ id: String?) {
        selectedSightingID = id
        Task { await updateAddress() }
    }

    func focusSelectedSighting() {
        mapFocusToken += 1
    }

    func requestMapFit() {
        mapFitToken += 1
    }

    func setSearchQuery(_ query: String) {
        searchQuery = query
    }

    func dismissStatus() {
        statusDismissTask?.cancel()
        statusDismissTask = nil
        statusMessage = nil
        statusIsError = false
    }

    func setHistoryWindow(_ value: HistoryWindow) {
        Task { await setHistoryWindowAndWait(value) }
    }

    func setHistoryWindowAndWait(_ value: HistoryWindow) async {
        historyWindow = value
        do {
            try await refreshObservations()
            mapFitToken += 1
        } catch {
            setStatus("Could not load the requested history window.", isError: true)
        }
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

    func pollNow() async {
        guard let device = selectedDevice, let provider, let database else { return }
        guard networkAvailable else {
            connectionState = .offline
            setStatus("The Mac is offline. Polling will resume when network connectivity returns.", isError: true)
            return
        }
        connectionState = .polling
        setStatus(nil)
        do {
            let outcome = try await coordinator.poll(device: device, provider: provider, database: database, manual: true)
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
            await refreshCooldown()
        } catch is CancellationError {
            connectionState = .ready
        } catch {
            show(error: error)
            await refreshCooldown()
        }
    }

    func startPollNow() {
        guard !isBusy, cooldownRemainingSeconds == 0 else { return }
        operationTask?.cancel()
        operationTask = Task { await pollNow() }
    }

    func refresh(expectedDeviceID: String? = nil) async throws {
        let targetID = expectedDeviceID ?? selectedDeviceID
        try await refreshObservations(expectedDeviceID: targetID)
        if let database, let targetID,
           selectedDeviceID == targetID,
           let row = try await database.devices(profileID: profileID).first(where: { $0.id == targetID }) {
            lastSuccessfulSyncMS = row.lastSuccessMS
            devices = try await database.devices(profileID: profileID)
        }
    }

    func setTracked(_ enabled: Bool, deviceID: String) async {
        guard let database else { return }
        do {
            try await database.setTracking(deviceID: deviceID, enabled: enabled)
            if enabled { await coordinator.resumeDevice(deviceID) }
            devices = try await database.devices(profileID: profileID)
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

    func updateAddress() async {
        guard let sighting = selectedSighting else { return }
        if isDemoMode {
            if let value = sighting.semanticLabel {
                mergeCachedAddresses([sighting.id: value])
            }
            return
        }
        guard let service = geocodingService else { return }
        do {
            if let value = try await service.address(for: sighting, enabled: isGeocodingEnabled, demo: false) {
                mergeCachedAddresses([sighting.id: value])
            }
        } catch {
            setStatus("The address cache could not be updated. Coordinates remain available.", isError: false)
        }
    }

    private func mergeCachedAddresses(_ newEntries: [String: String]) {
        guard !newEntries.isEmpty else { return }
        for (key, value) in newEntries {
            addresses[key] = value
        }
        pruneAddressCache()
    }

    /// Keeps the in-memory address cache bounded so browsing many sightings
    /// does not leak memory.
    private func pruneAddressCache() {
        guard addresses.count > maxAddressCache else { return }
        let overflow = addresses.count - maxAddressCache
        let toRemove = addresses.keys.prefix(max(overflow, addresses.count / 2))
        for key in toRemove { addresses[key] = nil }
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

    func clearSemanticPlace() async {
        guard let first = semanticPlaces.first else { return }
        await deleteSemanticPlace(id: first.id)
    }

    func exportCSV() {
        guard let device = selectedDevice, let database else { return }
        let window = historyWindow
        let cutoff = window.cutoff(nowMS: Int64(clock.now.timeIntervalSince1970 * 1000))
        Task {
            do {
                let rows = try await ObservationHistory.exportRows(database: database, deviceID: device.id, sinceMS: cutoff)
                var exportAddresses = addresses
                for row in rows where exportAddresses[row.id] == nil && row.kind == .geographic {
                    guard let latitude = row.latitude, let longitude = row.longitude else { continue }
                    let key = GeocodingService.cacheKey(latitude: latitude, longitude: longitude)
                    if let entry = try await database.geocode(key: key, locale: Locale.current.identifier),
                       entry.status == "resolved" {
                        exportAddresses[row.id] = entry.shortLabel ?? entry.fullAddress
                    }
                }
                let csv = CSVExporter.string(deviceName: device.name, observations: rows, addresses: exportAddresses)
                let panel = NSSavePanel()
                panel.allowedContentTypes = [.commaSeparatedText]
                panel.nameFieldStringValue = "\(Self.filename(device.name))-\(window.rawValue).csv"
                guard panel.runModal() == .OK, let url = panel.url else { return }
                try Data(csv.utf8).write(to: url, options: .atomic)
                setStatus("Exported \(rows.count) raw observation(s) to CSV.", isError: false, autoDismiss: true)
            } catch {
                setStatus("CSV export failed. Check the destination and try again.", isError: true)
            }
        }
    }

    private func activateGoogle(discover: Bool) async throws {
        let liveDB = try await DatabaseOpener.open(url: applicationSupport.appendingPathComponent("live.sqlite"))
        database = liveDB
        geocodingService = GeocodingService(database: liveDB, clock: clock)
        provider = GoogleTrackerProvider(credentials: credentialStore, transport: worker, clock: clock)
        profileID = "google-profile"
        isDemoMode = false
        searchQuery = ""
        UserDefaults.standard.set(false, forKey: "TagTrail.demoMode")
        try await liveDB.upsertProfile(id: profileID, provider: "google-find-hub", label: "Google Find Hub")
        if discover, let provider {
            let found = try await provider.discover()
            let prior = try await liveDB.devices(profileID: profileID)
            devices = found.enumerated().map { index, item in
                let id = "google-\(item.canonicID)"
                let old = prior.first { $0.id == id }
                return TrackerDevice(
                    id: id, profileID: profileID, canonicID: item.canonicID, name: item.name, network: item.network,
                    trackingEnabled: old?.trackingEnabled ?? Self.initialTrackingEnabled(existingDevices: prior, discoveredIndex: index),
                    lastAttemptMS: old?.lastAttemptMS, lastSuccessMS: old?.lastSuccessMS, lastIngestionMS: old?.lastIngestionMS
                )
            }
            for device in devices { try await liveDB.upsertDevice(device) }
            selectedDeviceID = selectedDeviceID.flatMap { selected in devices.first(where: { $0.id == selected })?.id }
                ?? devices.first(where: \.trackingEnabled)?.id
                ?? devices.first?.id
        }
        try await coordinator.restoreCooldown(from: liveDB)
        await refreshCooldown()
        try await loadSettings()
        try await refreshObservations()
        await loadSemanticPlaces()
        onboardingComplete = true
        UserDefaults.standard.set(true, forKey: "TagTrail.onboardingComplete")
        connectionState = .ready
        mapFitToken += 1
        startScheduler()
    }

    private func restoreLiveConnection() async {
        do {
            _ = try credentialStore.load()
            try await activateGoogle(discover: true)
        } catch CredentialStoreError.itemNotFound {
            onboardingComplete = false
            connectionState = .notConnected
        } catch {
            connectionState = .authenticationRequired
            setStatus("Saved credentials are unavailable. Reconnect to resume live polling.", isError: true)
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
    }

    private func refreshObservations(expectedDeviceID: String? = nil) async throws {
        guard let database, let targetID = expectedDeviceID ?? selectedDeviceID else {
            observations = []
            latestObservation = nil
            return
        }
        let nowMS = Int64(clock.now.timeIntervalSince1970 * 1000)
        let inWindow = try await database.latestObservations(
            deviceID: targetID,
            sinceMS: historyWindow.cutoff(nowMS: nowMS),
            limit: ObservationHistory.displayLimit
        )
        let latest = try await database.latestObservations(deviceID: targetID, limit: 1).last
        guard !Task.isCancelled, selectedDeviceID == targetID else { return }

        observations = inWindow
        latestObservation = latest

        let toPreload = inWindow + (latest.map { [$0] } ?? [])
        if isDemoMode {
            var demoMap: [String: String] = [:]
            for item in toPreload {
                if let label = item.semanticLabel, !label.isEmpty {
                    demoMap[item.id] = label
                }
            }
            mergeCachedAddresses(demoMap)
        } else {
            let cached = await Self.loadCachedAddresses(for: toPreload, database: database, localeIdentifier: Locale.current.identifier)
            guard !Task.isCancelled, selectedDeviceID == targetID else { return }
            mergeCachedAddresses(cached)
        }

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
        guard provider != nil else { return }
        schedulerTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, !Task.isCancelled else { return }
                await self.refreshCooldown()
                await self.pollDueDevices()
                await self.cleanupRetention()
                do {
                    try await Task.sleep(for: .seconds(30))
                } catch is CancellationError {
                    return
                } catch {
                    self.setStatus("The polling scheduler could not wait for its next cycle.", isError: true)
                    return
                }
            }
        }
    }

    private func pollDueDevices() async {
        guard let database, let provider, pollingIntervalMinutes > 0, networkAvailable, !isBusy, !sleeping else { return }
        guard await coordinator.remainingCooldownMS() == 0,
              !(await coordinator.isAuthenticationPaused()) else { return }
        do {
            devices = try await database.devices(profileID: profileID)
            let nowMS = Int64(clock.now.timeIntervalSince1970 * 1000)
            for device in SchedulingPolicy.eligibleDevices(devices, nowMS: nowMS, intervalMinutes: pollingIntervalMinutes) {
                if Task.isCancelled { return }
                if await coordinator.isDevicePaused(device.id) { continue }
                connectionState = .polling
                do {
                    let outcome = try await coordinator.poll(device: device, provider: provider, database: database, manual: false)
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
                    await refreshCooldown()
                } catch is CancellationError {
                    return
                } catch {
                    show(error: error)
                    await refreshCooldown()
                }
                break
            }
        } catch is CancellationError {
            return
        } catch {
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
            case .authenticationRequired, .credentialsLocked:
                connectionState = .authenticationRequired
            case .unsupportedDevice: connectionState = .unsupportedDevice
            case .rateLimited(let until): connectionState = .rateLimited(until: until ?? Date().addingTimeInterval(60))
            case .networkUnavailable: connectionState = .offline
            default: connectionState = .error(failure.localizedDescription)
            }
            setStatus(failure.localizedDescription, isError: true)
        } else if let failure = error as? WorkerTransportError {
            connectionState = failure == .timeout ? .offline : .error("Worker protocol error")
            setStatus(failure == .timeout
                ? "The tracker request timed out. No location was assumed."
                : "The bundled provider worker could not complete the request.", isError: true)
        } else {
            connectionState = .error("Operation failed")
            setStatus(error.localizedDescription, isError: true)
        }
    }

    private func setStatus(_ message: String?, isError: Bool = false, autoDismiss: Bool = false) {
        statusDismissTask?.cancel()
        statusDismissTask = nil
        statusMessage = message
        statusIsError = isError && message != nil
        if autoDismiss, message != nil {
            statusDismissTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled else { return }
                self?.statusMessage = nil
                self?.statusIsError = false
                self?.statusDismissTask = nil
            }
        }
    }

    private func observePowerState() {
        let center = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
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
        workspaceObservers.append(center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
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
        source.setEventHandler { [weak self] in
            guard let self else { return }
            let pressure = source.data
            Task { @MainActor in
                if pressure.contains(.critical) {
                    self.addresses.removeAll(keepingCapacity: false)
                    self.observations.removeAll(keepingCapacity: true)
                    self.latestObservation = nil
                } else if pressure.contains(.warning) {
                    self.pruneAddressCache()
                }
            }
        }
        source.resume()
        memoryPressureSource = source
    }

    // MARK: - Testable Pure & Async Helpers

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
