import Foundation
#if canImport(XCTest)
import XCTest
#endif
import TagTrailCore
@testable import TagTrail
final class ServiceTests: XCTestCase {
    private var directory: URL!
    private let epoch = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("TagTrail-AppTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    func testDemoIsClockAnchoredAndSeparateFromLive() async throws {
        let clock = TestClock(now: epoch)
        let provider = DemoProvider(clock: clock)
        let database = try Database(url: directory.appendingPathComponent("demo.sqlite"))
        let live = try Database(url: directory.appendingPathComponent("live.sqlite"))
        try await database.upsertProfile(id: "demo", provider: "demo", label: "Demo")
        let discovered = try await provider.discover()
        XCTAssertEqual(discovered.count, 2)
        for discovery in discovered {
            let device = TrackerDevice(id: discovery.canonicID, profileID: "demo", canonicID: discovery.canonicID,
                                       name: discovery.name, network: discovery.network, trackingEnabled: true)
            try await database.upsertDevice(device)
            let batch = try await provider.poll(device: device)
            XCTAssertEqual(batch.rejectedCount, 0)
            XCTAssertFalse(batch.sightings.isEmpty)
            let nowMS = Int64(epoch.timeIntervalSince1970 * 1000)
            XCTAssertTrue(batch.sightings.allSatisfy {
                $0.effectiveTimeMS <= nowMS && $0.effectiveTimeMS > nowMS - 86_400_000
                    && $0.deviceID == device.id && $0.source == "demo fixture"
            })
            let inserted = try await database.ingest(batch.sightings)
            let repeated = try await database.ingest(batch.sightings)
            XCTAssertEqual(inserted, batch.sightings.count)
            XCTAssertEqual(repeated, 0)
            let observations = try await database.observations(deviceID: device.id, sinceMS: nowMS - 86_400_000)
            XCTAssertEqual(observations.count, batch.sightings.count)
        }
        let liveDevices = try await live.devices(profileID: "demo")
        XCTAssertTrue(liveDevices.isEmpty)
    }

    func testCooldownIncludesManualPollsAndSurvivesCoordinatorRestart() async throws {
        let clock = TestClock(now: epoch)
        let (database, device) = try await makeDevice()
        let provider = RecordingProvider()
        let coordinator = PollCoordinator(clock: clock)
        let first = try await coordinator.poll(device: device, provider: provider, database: database, manual: true)
        XCTAssertEqual(first.insertedCount, 0)
        let cooldown = await coordinator.remainingCooldownMS()
        XCTAssertEqual(cooldown, 60_000)
        do {
            _ = try await coordinator.poll(device: device, provider: provider, database: database, manual: true)
            XCTFail("A second account locate must be rejected during cooldown.")
        } catch let failure as ProviderFailure {
            XCTAssertEqual(failure.stateCode, "rate-limited")
        }
        let restored = PollCoordinator(clock: clock)
        try await restored.restoreCooldown(from: database)
        let restoredCooldown = await restored.remainingCooldownMS()
        XCTAssertEqual(restoredCooldown, 60_000)
        clock.advance(seconds: 60)
        _ = try await restored.poll(device: device, provider: provider, database: database, manual: false)
        let calls = await provider.pollCount
        XCTAssertEqual(calls, 2)
    }

    func testCredentialLockPausesAccountUntilExplicitRepair() async throws {
        let clock = TestClock(now: epoch)
        let (database, device) = try await makeDevice()
        let provider = RecordingProvider(failure: .credentialsLocked)
        let coordinator = PollCoordinator(clock: clock)
        do {
            _ = try await coordinator.poll(device: device, provider: provider, database: database, manual: false)
            XCTFail("Expected locked credentials.")
        } catch let failure as ProviderFailure {
            XCTAssertEqual(failure.stateCode, "credentials-locked")
        }
        clock.advance(seconds: 3_600)
        do {
            _ = try await coordinator.poll(device: device, provider: provider, database: database, manual: true)
            XCTFail("A paused account must not retry its provider.")
        } catch let failure as ProviderFailure {
            XCTAssertEqual(failure.stateCode, "authentication-required")
        }
        let calls = await provider.pollCount
        XCTAssertEqual(calls, 1)
        await coordinator.authenticationRepaired()
        let paused = await coordinator.isAuthenticationPaused()
        XCTAssertFalse(paused)
    }

    func testUnsupportedDeviceDoesNotPauseOtherDevices() async throws {
        let clock = TestClock(now: epoch)
        let (database, device) = try await makeDevice()
        let coordinator = PollCoordinator(clock: clock)
        do {
            _ = try await coordinator.poll(device: device, provider: RecordingProvider(failure: .unsupportedDevice),
                                           database: database, manual: false)
            XCTFail("Expected unsupported device.")
        } catch let failure as ProviderFailure {
            XCTAssertEqual(failure.stateCode, "unsupported-device")
        }
        let pausedDevice = await coordinator.isDevicePaused(device.id)
        let pausedAccount = await coordinator.isAuthenticationPaused()
        XCTAssertTrue(pausedDevice)
        XCTAssertFalse(pausedAccount)
        clock.advance(seconds: 3_600)
        let other = TrackerDevice(id: "other", profileID: "test", canonicID: "other", name: "Other", network: "fixture", trackingEnabled: true)
        try await database.upsertDevice(other)
        _ = try await coordinator.poll(device: other, provider: RecordingProvider(), database: database, manual: false)
    }

    func testGeocoderUsesLabelsWithoutNetworkAndCachesByCoordinateAndLocale() async throws {
        let (database, device) = try await makeDevice()
        let geocoder = RecordingGeocoder(result: GeocodedAddress(shortLabel: "Fixture address", fullAddress: "Fixture full address"))
        let service = GeocodingService(database: database, geocoder: geocoder, clock: TestClock(now: epoch))
        let geographic = observation(deviceID: device.id)
        let disabled = try await service.address(for: geographic, enabled: false, demo: false)
        let demo = try await service.address(for: geographic, enabled: true, demo: true)
        XCTAssertNil(disabled)
        XCTAssertNil(demo)
        let semantic = Sighting(id: "semantic", deviceID: device.id, kind: .semantic,
                                timestampProvenance: "unknown", ingestedAtMS: 1,
                                semanticLabel: "Home", source: "fixture")
        let label = try await service.address(for: semantic, enabled: true, demo: false)
        XCTAssertEqual(label, "Home")
        let resolved = try await service.address(for: geographic, enabled: true, demo: false)
        let cached = try await service.address(for: geographic, enabled: true, demo: false)
        XCTAssertEqual(resolved, "Fixture address")
        XCTAssertEqual(cached, "Fixture address")
        let calls = await geocoder.calls
        XCTAssertEqual(calls, 1)
        let entry = try await database.geocode(key: GeocodingService.cacheKey(latitude: 0, longitude: 0), locale: Locale.current.identifier)
        XCTAssertEqual(entry?.status, "resolved")
        XCTAssertEqual(entry?.fullAddress, "Fixture full address")
    }

    func testNoGeocodeResultIsNegativelyCached() async throws {
        let (database, device) = try await makeDevice()
        let clock = TestClock(now: epoch)
        let geocoder = RecordingGeocoder(result: nil)
        let service = GeocodingService(database: database, geocoder: geocoder, clock: clock)
        let first = try await service.address(for: observation(deviceID: device.id), enabled: true, demo: false)
        clock.advance(seconds: 120)
        let repeated = try await service.address(for: observation(deviceID: device.id), enabled: true, demo: false)
        XCTAssertNil(first)
        XCTAssertNil(repeated)
        let calls = await geocoder.calls
        XCTAssertEqual(calls, 1)
    }

    func testImportRejectsPartialOversizeAndMalformedCredentials() throws {
        for data in [Data("{}".utf8), Data("not-json".utf8), Data(repeating: 32, count: 512 * 1024 + 1),
                     try JSONSerialization.data(withJSONObject: ["username": "fixture@example.invalid", "aas_token": "fixture"])] {
            XCTAssertThrowsError(try LocalCredentialStore.validate(data))
        }
        let partial = try JSONSerialization.data(withJSONObject: ["username": "fixture@example.invalid"])
        XCTAssertNoThrow(try LocalCredentialStore.validateWorkerUpdate(partial))
        for object: [String: Any] in [["username": 42], ["aas_token": ""], ["owner_key": "bad"], ["unrecognized": "fixture"]] {
            XCTAssertThrowsError(try LocalCredentialStore.validateWorkerUpdate(JSONSerialization.data(withJSONObject: object)))
        }
    }

    func testWorkerRequestKeepsCredentialsInNDJSONAndUsesContractKeys() throws {
        let credentials = try JSONSerialization.data(withJSONObject: ["username": "fixture@example.invalid"])
        let request = WorkerRequest(command: .poll, timeoutMS: 45_000, credentialBundle: credentials, deviceID: "fixture-device")
        let line = try request.encodedLine()
        XCTAssertEqual(line.last, 10)
        XCTAssertEqual(line.filter { $0 == 10 }.count, 1)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: line) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["protocol_version", "request_id", "command", "timeout_ms", "credential_bundle", "device_id"])
        XCTAssertEqual(object["protocol_version"] as? Int, 1)
        XCTAssertEqual(object["request_id"] as? String, request.requestID)
        XCTAssertEqual(object["command"] as? String, "poll")
        XCTAssertEqual(object["timeout_ms"] as? Int, 45_000)
        XCTAssertEqual(object["device_id"] as? String, "fixture-device")
        XCTAssertThrowsError(try WorkerRequest(command: .authenticate, timeoutMS: 300_000, credentialBundle: Data("[]".utf8)).encodedLine())
    }

    func testWorkerParserAcceptsUnicodeAndBothCredentialEnvelopeShapes() throws {
        for update in [
            ["payload": ["credential_bundle": ["username": "fixture@example.invalid"]]],
            ["credential_bundle": ["username": "fixture@example.invalid"]]
        ] {
            let stream = try event("ready", payload: [:]) + event("credential_update", fields: update)
                + event("result", payload: ["devices": [["id": "fixture", "name": "Clés", "network": "fixture"]]])
            let parsed = try WorkerProcessClient.parse(stream, requestID: "fixture", maxLineBytes: 1_048_576)
            XCTAssertEqual(parsed.map(\.name), ["ready", "result"])
            let result = try XCTUnwrap(JSONSerialization.jsonObject(with: parsed[1].payload) as? [String: Any])
            let devices = try XCTUnwrap(result["devices"] as? [[String: String]])
            XCTAssertEqual(devices.first?["name"], "Clés")
        }
    }

    func testWorkerParserRejectsBadVersionIdentityEOFAndPostTerminalEvents() throws {
        let result = try event("result", payload: [:])
        let ready = try event("ready", payload: [:])
        let progress = try event("progress", payload: [:])
        let update = try event("credential_update", fields: ["credential_bundle": ["username": "fixture"]])
        let invalidStreams = [
            Data(), ready, Data(result.dropLast()), result + result, result + progress, result + update,
            Data("\n".utf8) + result, Data("{invalid}\n".utf8),
            try event("result", fields: ["payload": [:], "protocol_version": 2]),
            try event("result", fields: ["payload": [:], "protocol_version": true]),
            try event("result", fields: ["payload": [:], "request_id": "another-request"]),
            try event("unknown", payload: [:]),
            try event("auth_challenge", payload: [:]),
            try event("result", fields: [:])
        ]
        for data in invalidStreams {
            XCTAssertThrowsError(try WorkerProcessClient.parse(data, requestID: "fixture", maxLineBytes: 1_048_576))
        }
        XCTAssertThrowsError(try WorkerProcessClient.parse(result, requestID: "fixture", maxLineBytes: 8))
    }

    func testWorkerParserPreservesMachineReadableFailureClassification() throws {
        for code in ["authentication-required", "credentials-locked", "unsupported-device", "network-unavailable",
                     "timeout", "decryption-error", "protocol-error", "internal-error", "rate-limited"] {
            let data = try event("error", fields: ["code": code, "retry_after_ms": 120_000])
            do {
                _ = try WorkerProcessClient.parse(data, requestID: "fixture", maxLineBytes: 1_048_576)
                XCTFail("A terminal provider error must throw.")
            } catch let failure as ProviderFailure {
                XCTAssertEqual(failure.stateCode, code)
                if case .rateLimited(let until) = failure {
                    let date = try XCTUnwrap(until)
                    XCTAssertTrue(date.timeIntervalSinceNow > 115)
                }
            }
        }
    }

    func testLatestDisplayAndExportPaginationPreserveNewestAndAllRawRows() async throws {
        let (database, device) = try await makeDevice()
        let rows = (0..<10_005).map { index in
            Sighting(id: "page-\(index)", deviceID: device.id, reportID: "page-report-\(index)",
                     kind: .geographic, latitude: 0, longitude: 0, providerTimestampMS: Int64(index + 1),
                     timestampProvenance: "fixture", ingestedAtMS: 20_000, source: "fixture")
        }
        let inserted = try await database.ingest(rows)
        XCTAssertEqual(inserted, rows.count)
        let display = try await database.latestObservations(deviceID: device.id, limit: ObservationHistory.displayLimit)
        XCTAssertEqual(display.count, 1_000)
        XCTAssertEqual(display.first?.providerTimestampMS, 9_006)
        XCTAssertEqual(display.last?.providerTimestampMS, 10_005)
        let latest = try await database.latestObservations(deviceID: device.id, limit: 1)
        XCTAssertEqual(latest.first?.id, rows.last?.id)
        let exported = try await ObservationHistory.exportRows(database: database, deviceID: device.id, sinceMS: nil)
        XCTAssertEqual(exported.map(\.id), rows.map(\.id))
        let filtered = try await ObservationHistory.exportRows(database: database, deviceID: device.id, sinceMS: 10_000)
        XCTAssertEqual(filtered.count, 6)
        XCTAssertEqual(filtered.first?.providerTimestampMS, 10_000)
    }

    func testSemanticMappingUsesCorePersistenceWithoutChangingRawEvidence() async throws {
        let (database, device) = try await makeDevice()
        let semantic = Sighting(id: "semantic-raw", deviceID: device.id, kind: .semantic,
                                timestampProvenance: "unknown", ingestedAtMS: 1, semanticLabel: "Home", source: "fixture")
        _ = try await database.ingest([semantic])
        try await database.saveSemanticPlace(id: "place", profileID: device.profileID, deviceID: device.id,
                                             label: "Home", latitude: 0, longitude: 0)
        let places = try await database.semanticPlaces(profileID: device.profileID, deviceID: device.id)
        XCTAssertEqual(places.count, 1)
        XCTAssertEqual(places.first?.label, "Home")
        XCTAssertEqual(places.first?.latitude, 0)
        let raw = try await database.latestObservations(deviceID: device.id, limit: 1)
        XCTAssertNil(raw.first?.latitude)
        XCTAssertNil(raw.first?.longitude)
        try await database.deleteSemanticPlace(id: "place")
        let remaining = try await database.semanticPlaces(profileID: device.profileID, deviceID: device.id)
        XCTAssertTrue(remaining.isEmpty)
        let preserved = try await database.observations(deviceID: device.id)
        XCTAssertEqual(preserved.count, 1)
    }

    func testActualWorkerPipesBoundEOFNonzeroOverflowTimeoutAndCancellation() async throws {
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("worker-fixture.sh")
        func client(_ mode: String) -> WorkerProcessClient {
            WorkerProcessClient(workingDirectory: directory, executableURL: URL(fileURLWithPath: "/bin/sh"),
                                arguments: [fixture.path, mode])
        }
        let success = try await client("success").request(WorkerRequest(command: .doctor, timeoutMS: 1_000), hardTimeout: .seconds(2))
        XCTAssertEqual(success.map(\.name), ["ready", "result"])
        for (mode, expected): (String, WorkerTransportError) in [
            ("eof", .malformedOutput), ("nonzero", .failedExit), ("overflow", .outputLimit), ("stall", .timeout)
        ] {
            do {
                _ = try await client(mode).request(WorkerRequest(command: .doctor, timeoutMS: 1_000),
                                                   hardTimeout: mode == "stall" ? .milliseconds(250) : .seconds(5))
                XCTFail("Expected \(mode) failure.")
            } catch let failure as WorkerTransportError {
                if failure != expected {
                    XCTFail("Worker fixture \(mode): expected \(expected), received \(failure).")
                }
            }
        }
        do {
            _ = try await client("credentials").request(WorkerRequest(command: .doctor, timeoutMS: 1_000), hardTimeout: .seconds(2), onCredentialUpdate: { _ in
                throw CredentialStoreError.invalidBundle
            })
            XCTFail("Credential persistence failure must propagate.")
        } catch CredentialStoreError.invalidBundle {}
        let stalled = client("stall")
        let task = Task {
            try await stalled.request(WorkerRequest(command: .doctor, timeoutMS: 30_000), hardTimeout: .seconds(30))
        }
        try await Task.sleep(for: .milliseconds(100))
        let cancellationStart = Date()
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Cancelled worker must not succeed.")
        } catch WorkerTransportError.cancelled {
        } catch is CancellationError {}
        XCTAssertTrue(Date().timeIntervalSince(cancellationStart) < 3)
    }

    private func event(_ name: String, payload: [String: Any]) throws -> Data {
        try event(name, fields: ["payload": payload])
    }

    func testSharedWorkerProtocolFixture() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("worker/fixtures/protocol-v1.json")
        try ProtocolFixtureChecks.run(url: url)
    }

    func testInitialLiveTrackingEnablesFirstDeviceOnlyWhenNoPriorDevicesExist() {
        let existing = TrackerDevice(id: "google-old", profileID: "google-profile", canonicID: "old",
                                     name: "Old", network: "google", trackingEnabled: false)
        XCTAssertTrue(AppModel.initialTrackingEnabled(existingDevices: [], discoveredIndex: 0))
        XCTAssertFalse(AppModel.initialTrackingEnabled(existingDevices: [], discoveredIndex: 1))
        XCTAssertFalse(AppModel.initialTrackingEnabled(existingDevices: [existing], discoveredIndex: 0))
    }

    func testBrowserLocatorParsesMajorVersionsAndDetectsMismatch() {
        XCTAssertEqual(BrowserLocator.parseMajorVersion(from: "ChromeDriver 134.0.6998.165 (hash)"), 134)
        XCTAssertEqual(BrowserLocator.parseMajorVersion(from: "135.0.7049.42"), 135)
        XCTAssertNil(BrowserLocator.parseMajorVersion(from: "unknown"))
        XCTAssertEqual(BrowserLocator.driverCompatibility(browserMajor: 134, driverMajor: 134), .matched(134))
        XCTAssertEqual(BrowserLocator.driverCompatibility(browserMajor: 135, driverMajor: 134), .mismatch(browser: 135, driver: 134))
        XCTAssertEqual(BrowserLocator.driverCompatibility(browserMajor: nil, driverMajor: 134), .unknown)
    }

    func testCachedGeocodesPreloadWithoutNetworkCalls() async throws {
        let (database, device) = try await makeDevice()
        let resolvedSighting = Sighting(id: "geo-resolved", deviceID: device.id, kind: .geographic,
                                        latitude: 37.7749, longitude: -122.4194,
                                        timestampProvenance: "provider", ingestedAtMS: 100, source: "fixture")
        let negativeSighting = Sighting(id: "geo-negative", deviceID: device.id, kind: .geographic,
                                        latitude: 37.8000, longitude: -122.4000,
                                        timestampProvenance: "provider", ingestedAtMS: 200, source: "fixture")
        try await database.saveGeocode(
            key: GeocodingService.cacheKey(latitude: 37.7749, longitude: -122.4194),
            locale: "en_US", shortLabel: "Market St", fullAddress: "Market St, San Francisco",
            status: "resolved", attempts: 1, nextRetryMS: nil, resolvedMS: 100
        )
        try await database.saveGeocode(
            key: GeocodingService.cacheKey(latitude: 37.8000, longitude: -122.4000),
            locale: "en_US", shortLabel: nil, fullAddress: nil,
            status: "no-result", attempts: 1, nextRetryMS: 999_999, resolvedMS: nil
        )
        let loaded = await AppModel.loadCachedAddresses(
            for: [resolvedSighting, negativeSighting],
            database: database,
            localeIdentifier: "en_US"
        )
        XCTAssertEqual(loaded["geo-resolved"], "Market St")
        XCTAssertNil(loaded["geo-negative"])
    }

    @MainActor
    func testMultiSemanticPlacesAndSearchFilteringPreserveDistinctLabels() async throws {
        let model = AppModel(clock: TestClock(now: epoch), supportDirectory: directory, restoreSessionOnLaunch: false)
        await model.enterDemo()
        await model.saveSemanticPlace(label: "Home", coordinate: "37.7749, -122.4194")
        await model.saveSemanticPlace(label: "Office", coordinate: "37.7897, -122.4014")
        XCTAssertEqual(model.semanticPlaces.count, 2)
        XCTAssertEqual(Set(model.semanticPlaces.map(\.label)), Set(["Home", "Office"]))
        let homeID = AppModel.semanticPlaceID(deviceID: "d", label: "Home")
        let officeID = AppModel.semanticPlaceID(deviceID: "d", label: "Office")
        XCTAssertFalse(homeID == officeID)

        model.setSearchQuery("Sutro")
        let matches = model.filteredGroups
        XCTAssertTrue(matches.allSatisfy { ($0.representative.semanticLabel ?? "").localizedCaseInsensitiveContains("Sutro") })
    }

    @MainActor
    func testAppModelEmptyWindowPreservesLatestWithoutMislabelingCount() async throws {
        let oldEpoch = Date(timeIntervalSince1970: 1_800_000_000)
        let oldClock = TestClock(now: oldEpoch)
        let model = AppModel(clock: oldClock, supportDirectory: directory, restoreSessionOnLaunch: false)
        await model.enterDemo()
        let latestBefore = try XCTUnwrap(model.latestObservation)
        // Advance clock by 3 days so 1h window has zero sightings while latestObservation remains 3 days old.
        oldClock.advance(seconds: 3 * 86_400)
        await model.setHistoryWindowAndWait(.hour)
        XCTAssertTrue(model.observations.isEmpty)
        XCTAssertEqual(model.latestObservation?.id, latestBefore.id)
        XCTAssertTrue(model.isShowingOutOfWindowEmptyState)
        XCTAssertEqual(model.filteredCountLabel, "0 groups in 1h")
        await model.jumpToLatestSightingWindow()
        XCTAssertEqual(model.historyWindow, .week)
        XCTAssertFalse(model.observations.isEmpty)
        XCTAssertFalse(model.isShowingOutOfWindowEmptyState)
    }

    func testBrowserLocatorRejectsDirectoriesAndResolvesAppBundleExecutable() throws {
        let dir = directory.appendingPathComponent("plain-dir")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        XCTAssertFalse(BrowserLocator.isExecutableRegularFile(at: dir))
        XCTAssertNil(BrowserLocator.resolveExecutable(from: dir))

        let bundle = directory.appendingPathComponent("TestBrowser.app")
        let macOS = bundle.appendingPathComponent("Contents/MacOS")
        try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        let infoPlist: [String: Any] = [
            "CFBundleExecutable": "TestBrowser",
            "CFBundleIdentifier": "test.browser",
            "CFBundleShortVersionString": "135.0.7049.42",
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: infoPlist, format: .xml, options: 0)
        try plistData.write(to: bundle.appendingPathComponent("Contents/Info.plist"))
        let exec = macOS.appendingPathComponent("TestBrowser")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: exec)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exec.path)

        XCTAssertFalse(BrowserLocator.isExecutableRegularFile(at: bundle))
        let resolved = try XCTUnwrap(BrowserLocator.resolveExecutable(from: bundle))
        XCTAssertEqual(resolved.standardizedFileURL, exec.standardizedFileURL)
        XCTAssertEqual(BrowserLocator.browserMajorVersion(for: resolved), 135)
    }

    @MainActor
    func testDemoAuthFailureAndCancelPreserveDemoWorkspace() async throws {
        let model = AppModel(clock: TestClock(now: epoch), supportDirectory: directory, restoreSessionOnLaunch: false)
        await model.enterDemo()
        XCTAssertTrue(model.isDemoMode)
        XCTAssertEqual(model.connectionState, .ready)
        let beforeDevices = model.devices
        XCTAssertFalse(beforeDevices.isEmpty)

        // Starting and immediately failing Google auth from Demo must preserve Demo Mode & Demo devices.
        await model.connectGoogle(using: nil)
        XCTAssertTrue(model.isDemoMode)
        XCTAssertTrue(model.onboardingComplete)
        XCTAssertEqual(model.devices.map(\.id), beforeDevices.map(\.id))
        XCTAssertEqual(model.connectionState, .ready)

        model.cancelProviderOperation()
        XCTAssertTrue(model.isDemoMode)
        XCTAssertEqual(model.connectionState, .ready)
    }

    @MainActor
    func testRapidHistoryWindowSwitchMatchesFinalWindow() async throws {
        let testClock = TestClock(now: epoch)
        let model = AppModel(clock: testClock, supportDirectory: directory, restoreSessionOnLaunch: false)
        await model.enterDemo()
        XCTAssertFalse(model.observations.isEmpty)
        testClock.advance(seconds: 2 * 3_600)

        model.setHistoryWindow(.day)
        model.setHistoryWindow(.hour)
        await model.waitForHistoryWindowTask()
        XCTAssertEqual(model.historyWindow, .hour)
        XCTAssertTrue(model.observations.isEmpty)
        XCTAssertTrue(model.isShowingOutOfWindowEmptyState)
    }

    func testRetentionConfirmationPredicateHandlesForeverToBoundedDays() {
        XCTAssertTrue(AppModel.requiresRetentionConfirmation(newDays: 0, currentDays: 90))
        XCTAssertTrue(AppModel.requiresRetentionConfirmation(newDays: 30, currentDays: 0))
        XCTAssertTrue(AppModel.requiresRetentionConfirmation(newDays: 90, currentDays: 0))
        XCTAssertTrue(AppModel.requiresRetentionConfirmation(newDays: 30, currentDays: 90))
        XCTAssertFalse(AppModel.requiresRetentionConfirmation(newDays: 365, currentDays: 90))
        XCTAssertFalse(AppModel.requiresRetentionConfirmation(newDays: 90, currentDays: 90))
    }

    @MainActor
    func testDemoSeedsAllDevicesWithoutImmediateCooldownAndUpdatesSearchLabel() async throws {
        let model = AppModel(clock: TestClock(now: epoch), supportDirectory: directory, restoreSessionOnLaunch: false)
        await model.enterDemo()
        XCTAssertEqual(model.devices.count, 2)
        XCTAssertEqual(model.cooldownRemainingSeconds, 0)
        XCTAssertFalse(model.observations.isEmpty)
        let beforeFocus = model.searchFocusToken
        model.requestSearchFocus()
        XCTAssertEqual(model.searchFocusToken, beforeFocus + 1)

        // Switching to the second demo tracker immediately shows its seeded trail.
        let other = try XCTUnwrap(model.devices.first(where: { $0.id != model.selectedDeviceID }))
        model.selectDevice(other.id)
        await model.waitForDeviceSelectionTask()
        XCTAssertFalse(model.observations.isEmpty)
        model.setSearchQuery("Yerba")
        XCTAssertTrue(model.filteredCountLabel.contains("1 of "))
    }

    @MainActor
    func testActivateLiveWorkspaceFallsBackToLocalHistoryWhenOffline() async throws {
        let liveURL = directory.appendingPathComponent("live.sqlite")
        let seeded = try Database(url: liveURL)
        try await seeded.upsertProfile(id: "google-profile", provider: "google-find-hub", label: "Google Find Hub")
        let tracker = TrackerDevice(
            id: "google-tracker-1", profileID: "google-profile", canonicID: "tracker-1",
            name: "Keys", network: "google", trackingEnabled: true
        )
        try await seeded.upsertDevice(tracker)
        let sighting = Sighting(
            id: "s1", deviceID: tracker.id, kind: .geographic, latitude: 37.77, longitude: -122.42,
            providerTimestampMS: Int64(epoch.timeIntervalSince1970 * 1000) - 60_000,
            timestampProvenance: "provider", ingestedAtMS: Int64(epoch.timeIntervalSince1970 * 1000),
            source: "google-find-my"
        )
        _ = try await seeded.ingest([sighting])

        let model = AppModel(clock: TestClock(now: epoch), supportDirectory: directory, restoreSessionOnLaunch: false)
        try await model.activateLiveWorkspace(
            provider: RecordingProvider(discoverFailure: .networkUnavailable),
            discover: true,
            allowLocalFallbackOnDiscoverError: true
        )
        XCTAssertTrue(model.onboardingComplete)
        XCTAssertFalse(model.isDemoMode)
        XCTAssertEqual(model.devices.map(\.id), [tracker.id])
        XCTAssertEqual(model.observations.map(\.id), [sighting.id])
        XCTAssertEqual(model.connectionState, .offline)
    }

    func testWebAuthRequestContractAndLiveProgressStreaming() async throws {
        let unlockReq = WorkerRequest(command: .unlockURL, timeoutMS: 15_000)
        let unlockLine = try unlockReq.encodedLine()
        let unlockJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: unlockLine) as? [String: Any])
        XCTAssertEqual(unlockJSON["command"] as? String, "unlock_url")
        XCTAssertEqual(unlockJSON["timeout_ms"] as? Int, 15_000)

        let webConfig = try WebAuthentication(oauthToken: "oauth2_4/fixture", vaultKeys: "{\"0\":\"abc\"}", username: "fixture@example.invalid").workerConfiguration()
        let authLine = try WorkerRequest(command: .authenticate, timeoutMS: 60_000, webAuth: webConfig).encodedLine()
        let authJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: authLine) as? [String: Any])
        let webObj = try XCTUnwrap(authJSON["web_auth"] as? [String: Any])
        XCTAssertEqual(webObj["oauth_token"] as? String, "oauth2_4/fixture")
        XCTAssertEqual(webObj["vault_keys"] as? String, "{\"0\":\"abc\"}")
        XCTAssertEqual(webObj["username"] as? String, "fixture@example.invalid")
        XCTAssertNil(authJSON["browser_helper"])

        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("worker-fixture.sh")
        let client = WorkerProcessClient(workingDirectory: directory, executableURL: URL(fileURLWithPath: "/bin/sh"),
                                         arguments: [fixture.path, "progress"])
        let stageBox = StageRecorder()
        let events = try await client.request(
            WorkerRequest(command: .poll, timeoutMS: 2_000),
            hardTimeout: .seconds(3),
            onProgress: { stage in stageBox.append(stage) }
        )
        XCTAssertEqual(events.map(\.name), ["ready", "progress", "progress", "result"])
        XCTAssertEqual(stageBox.stages, ["fcm-connecting", "push-received"])
        #if !canImport(XCTest)
        try testBrowserAuthenticationCDPAndChromeDriverEncoding()
        #endif
    }

    @MainActor
    func testDeviceSummariesStageDescriptionsAndInitialGeocodingOptIn() async throws {
        let model = AppModel(clock: TestClock(now: epoch), supportDirectory: directory, restoreSessionOnLaunch: false)
        await model.enterDemo()
        XCTAssertEqual(model.devices.count, 2)
        for device in model.devices {
            XCTAssertFalse((model.deviceLatestSightings[device.id] == nil))
            XCTAssertFalse((model.deviceLatestLabels[device.id] ?? "").isEmpty)
        }
        XCTAssertEqual(AppModel.stageDescription(for: "fcm-connecting"), "Connecting to Find Hub push service…")
        XCTAssertEqual(AppModel.stageDescription(for: "decrypting"), "Decrypting tracker location…")

        let liveURL = directory.appendingPathComponent("live.sqlite")
        let seeded = try Database(url: liveURL)
        try await seeded.upsertProfile(id: "google-profile", provider: "google-find-hub", label: "Google Find Hub")
        let tracker = TrackerDevice(
            id: "google-tracker-1", profileID: "google-profile", canonicID: "tracker-1",
            name: "Backpack", network: "google", trackingEnabled: true
        )
        try await seeded.upsertDevice(tracker)
        let sighting = Sighting(
            id: "s-live-1", deviceID: tracker.id, kind: .geographic, latitude: 37.77, longitude: -122.42,
            providerTimestampMS: Int64(epoch.timeIntervalSince1970 * 1000) - 60_000,
            timestampProvenance: "provider", ingestedAtMS: Int64(epoch.timeIntervalSince1970 * 1000),
            source: "google-find-my"
        )
        _ = try await seeded.ingest([sighting])

        model.setInitialGeocodingPreference(true)
        try await model.activateLiveWorkspace(provider: RecordingProvider(), discover: false, allowLocalFallbackOnDiscoverError: true)
        XCTAssertTrue(model.isGeocodingEnabled)
        XCTAssertEqual(model.deviceLatestSightings[tracker.id]?.id, sighting.id)
        await model.setGeocodingEnabled(false)
        XCTAssertFalse(model.isGeocodingEnabled)
    }

    @MainActor
    func testDeleteHistoryGuardsNilAndPurgesAddressesAndSummaries() async throws {
        let model = AppModel(clock: TestClock(now: epoch), supportDirectory: directory, restoreSessionOnLaunch: false)
        await model.deleteHistory()
        XCTAssertNil(model.selectedDeviceID)
        XCTAssertNil(model.statusMessage)

        await model.enterDemo()
        let deletedID = try XCTUnwrap(model.selectedDeviceID)
        let other = try XCTUnwrap(model.devices.first(where: { $0.id != deletedID }))
        XCTAssertFalse(model.addresses.isEmpty)
        XCTAssertFalse(model.deviceLatestSightings[deletedID] == nil)

        await model.deleteHistory()
        XCTAssertTrue(model.addresses.isEmpty)
        XCTAssertTrue(model.observations.isEmpty)
        XCTAssertNil(model.latestObservation)
        XCTAssertNil(model.deviceLatestSightings[deletedID])
        XCTAssertNil(model.deviceLatestLabels[deletedID])
        XCTAssertEqual(model.geocodingStatus, .idle)
        XCTAssertFalse(model.deviceLatestSightings[other.id] == nil)
        XCTAssertFalse((model.deviceLatestLabels[other.id] ?? "").isEmpty)
    }

    @MainActor
    func testDemoAndLiveIsolateCoordinatorAddressesAndSettings() async throws {
        let testClock = TestClock(now: epoch)
        let liveURL = directory.appendingPathComponent("live.sqlite")
        let seeded = try Database(url: liveURL)
        try await seeded.upsertProfile(id: "google-profile", provider: "google-find-hub", label: "Google Find Hub")
        let tracker = TrackerDevice(
            id: "google-tracker-1", profileID: "google-profile", canonicID: "tracker-1",
            name: "Wallet", network: "google", trackingEnabled: true
        )
        try await seeded.upsertDevice(tracker)
        let sighting = Sighting(
            id: "live-iso-1", deviceID: tracker.id, kind: .geographic, latitude: 37.77, longitude: -122.42,
            providerTimestampMS: Int64(epoch.timeIntervalSince1970 * 1000) - 60_000,
            timestampProvenance: "provider", ingestedAtMS: Int64(epoch.timeIntervalSince1970 * 1000),
            semanticLabel: "Live Office", source: "google-find-my"
        )
        _ = try await seeded.ingest([sighting])
        try await seeded.setSetting(key: "poll.interval_minutes", value: "60")
        try await seeded.setSetting(key: "retention.days", value: "365")
        try await seeded.setSetting(key: "display.simplified", value: "false")
        try await seeded.setSetting(key: "geocoding.enabled", value: "true")
        try await seeded.setSetting(key: "map_style", value: "imagery")
        let futureMS = Int64(epoch.timeIntervalSince1970 * 1000) + 120_000
        try await seeded.setSetting(key: "account.not_before_ms", value: String(futureMS))

        let model = AppModel(clock: testClock, supportDirectory: directory, restoreSessionOnLaunch: false)
        try await model.activateLiveWorkspace(provider: RecordingProvider(), discover: false)
        XCTAssertEqual(model.pollingIntervalMinutes, 60)
        XCTAssertEqual(model.retentionDays, 365)
        XCTAssertFalse(model.simplified)
        XCTAssertTrue(model.isGeocodingEnabled)
        XCTAssertEqual(model.mapStyle, .imagery)
        XCTAssertTrue(model.cooldownRemainingSeconds > 0)
        XCTAssertEqual(model.addresses["live-iso-1"], "Live Office")

        await model.enterDemo()
        XCTAssertTrue(model.isDemoMode)
        XCTAssertEqual(model.pollingIntervalMinutes, 15)
        XCTAssertEqual(model.retentionDays, 90)
        XCTAssertTrue(model.simplified)
        XCTAssertFalse(model.isGeocodingEnabled)
        XCTAssertEqual(model.mapStyle, .standard)
        XCTAssertEqual(model.cooldownRemainingSeconds, 0)
        XCTAssertEqual(model.geocodingStatus, .idle)
        XCTAssertNil(model.addresses["live-iso-1"])
        XCTAssertTrue(model.canPollNow)

        await model.setPollingInterval(30)
        await model.setRetention(30)
        await model.setSimplified(true)
        model.setMapStyle(.hybrid)
        try await Task.sleep(for: .milliseconds(100))

        try await model.activateLiveWorkspace(provider: RecordingProvider(), discover: false)
        XCTAssertFalse(model.isDemoMode)
        XCTAssertEqual(model.pollingIntervalMinutes, 60)
        XCTAssertEqual(model.retentionDays, 365)
        XCTAssertFalse(model.simplified)
        XCTAssertTrue(model.isGeocodingEnabled)
        XCTAssertEqual(model.mapStyle, .imagery)
        XCTAssertTrue(model.cooldownRemainingSeconds > 0)

        let coordinator = PollCoordinator(clock: testClock)
        let (db, device) = try await makeDevice()
        do {
            _ = try await coordinator.poll(device: device, provider: RecordingProvider(failure: .authenticationRequired), database: db, manual: true)
            XCTFail("Expected auth failure.")
        } catch ProviderFailure.authenticationRequired {}
        await coordinator.setSuspended(true)
        await coordinator.reset()
        let resetCooldown = await coordinator.remainingCooldownMS()
        let resetPaused = await coordinator.isAuthenticationPaused()
        XCTAssertEqual(resetCooldown, 0)
        XCTAssertFalse(resetPaused)
        let emptyDB = try Database(url: directory.appendingPathComponent("empty-cooldown.sqlite"))
        try await coordinator.restoreCooldown(from: db)
        let restoredCooldown = await coordinator.remainingCooldownMS()
        XCTAssertTrue(restoredCooldown > 0)
        try await coordinator.restoreCooldown(from: emptyDB)
        let emptyCooldown = await coordinator.remainingCooldownMS()
        XCTAssertEqual(emptyCooldown, 0)
    }

    @MainActor
    func testRestoreLiveConnectionCancelledByEnterDemo() async throws {
        let model = AppModel(clock: TestClock(now: epoch), supportDirectory: directory, restoreSessionOnLaunch: false)
        model.startRestoreLiveConnection(
            loadCredentials: { Data() },
            activate: { generation in
                try? await Task.sleep(for: .milliseconds(150))
                try await model.activateLiveWorkspace(
                    provider: RecordingProvider(),
                    discover: false,
                    expectedGeneration: generation
                )
            }
        )
        try await Task.sleep(for: .milliseconds(25))
        await model.enterDemo()
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertTrue(model.isDemoMode)
        XCTAssertEqual(model.connectionState, .ready)
        XCTAssertTrue(model.devices.allSatisfy { $0.id.hasPrefix("demo-") })
    }

    func testGeocodingServiceNormalizesNegativeZeroAndReturnsResolutionStatus() async throws {
        XCTAssertEqual(GeocodingService.cacheKey(latitude: -0.0001, longitude: -0.0004), "0.000,0.000")
        XCTAssertEqual(GeocodingService.cacheKey(latitude: 0.0001, longitude: -0.0001), "0.000,0.000")
        XCTAssertEqual(GeocodingService.cacheKey(latitude: -10.0, longitude: -20.0), "-10.000,-20.000")

        let (database, device) = try await makeDevice()
        let clock = TestClock(now: epoch)
        let geocoder = RecordingGeocoder(result: GeocodedAddress(shortLabel: "Null Island", fullAddress: "Null Island"))
        let service = GeocodingService(database: database, geocoder: geocoder, clock: clock)
        let neg = Sighting(id: "neg-zero", deviceID: device.id, kind: .geographic,
                           latitude: -0.0001, longitude: -0.0004,
                           timestampProvenance: "provider", ingestedAtMS: 1, source: "fixture")
        let pos = Sighting(id: "pos-zero", deviceID: device.id, kind: .geographic,
                           latitude: 0.0001, longitude: 0.0001,
                           timestampProvenance: "provider", ingestedAtMS: 2, source: "fixture")
        let first = try await service.resolveAddress(for: neg, enabled: true, demo: false)
        let second = try await service.resolveAddress(for: pos, enabled: true, demo: false)
        XCTAssertEqual(first, .resolved("Null Island"))
        XCTAssertEqual(second, .resolved("Null Island"))
        let geocodeCalls = await geocoder.calls
        XCTAssertEqual(geocodeCalls, 1)

        let skipped = try await service.resolveAddress(for: pos, enabled: false, demo: false)
        XCTAssertEqual(skipped, .skipped)
    }

    @MainActor
    func testAppModelRevampPropertiesAndSelectDeviceAndPoll() async throws {
        let model = AppModel(clock: TestClock(now: epoch), supportDirectory: directory, restoreSessionOnLaunch: false)
        XCTAssertEqual(model.mapStyle, .standard)
        XCTAssertFalse(model.isInspectorPresented)
        XCTAssertEqual(model.geocodingStatus, .idle)
        XCTAssertFalse(model.canPollNow)

        model.toggleInspector()
        XCTAssertTrue(model.isInspectorPresented)
        model.toggleInspector()
        XCTAssertFalse(model.isInspectorPresented)

        await model.enterDemo()
        XCTAssertTrue(model.canPollNow)
        model.setMapStyle(.imagery)
        XCTAssertEqual(model.mapStyle, .imagery)
        try await Task.sleep(for: .milliseconds(100))

        await model.enterDemo()
        XCTAssertEqual(model.mapStyle, .imagery)

        let other = try XCTUnwrap(model.devices.first(where: { $0.id != model.selectedDeviceID }))
        model.selectDeviceAndPoll(other.id)
        XCTAssertEqual(model.selectedDeviceID, other.id)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(model.cooldownRemainingSeconds > 0)
        XCTAssertFalse(model.canPollNow)

        XCTAssertThrowsError(try LocalCredentialStore.validatedSetupUsername(""))
        XCTAssertThrowsError(try LocalCredentialStore.validatedSetupUsername("missing-at-sign"))
        XCTAssertEqual(try LocalCredentialStore.validatedSetupUsername("  user@example.invalid  "), "user@example.invalid")
        XCTAssertTrue(ProviderFailure.timeoutHint(for: "fcm-connecting").contains("push connection"))
        XCTAssertTrue(ProviderFailure.timeoutHint(for: "trail-requested").contains("out of range"))
    }

    func testWorkerUnlockURLBypassesActivePollGate() async throws {
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("worker-fixture.sh")
        let client = WorkerProcessClient(workingDirectory: directory, executableURL: URL(fileURLWithPath: "/bin/sh"),
                                         arguments: [fixture.path, "unlock-or-stall"])
        let activePoll = Task {
            try await client.request(WorkerRequest(command: .poll, timeoutMS: 30_000), hardTimeout: .seconds(30))
        }
        try await Task.sleep(for: .milliseconds(100))
        let start = Date()
        let unlockEvents = try await client.request(WorkerRequest(command: .unlockURL, timeoutMS: 5_000), hardTimeout: .seconds(5))
        XCTAssertTrue(Date().timeIntervalSince(start) < 2)
        let result = try XCTUnwrap(unlockEvents.last(where: { $0.name == "result" }))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: result.payload) as? [String: Any])
        XCTAssertEqual(object["url"] as? String, "https://accounts.google.com/fixture")
        activePoll.cancel()
        _ = try? await activePoll.value
    }

    func testLocalCredentialStoreEncryptsAtRestEnforcesPermissionsAndMerges() throws {
        let storeDir = directory.appendingPathComponent("credentials-test", isDirectory: true)
        let store = LocalCredentialStore(supportDirectory: storeDir)
        let bundle = try validCredentialBundle(aasToken: "plaintext-secret-aas-token-999")
        try store.save(bundle)

        let encURL = storeDir.appendingPathComponent("credentials.enc")
        let keyURL = storeDir.appendingPathComponent(".credential-key")
        let setupURL = storeDir.appendingPathComponent("setup.json")
        let ciphertext = try Data(contentsOf: encURL)
        XCTAssertFalse(String(decoding: ciphertext, as: UTF8.self).contains("plaintext-secret-aas-token-999"))
        XCTAssertEqual(try Data(contentsOf: keyURL).count, 32)

        let dirPerms = (try FileManager.default.attributesOfItem(atPath: storeDir.path)[.posixPermissions] as? NSNumber)?.intValue
        let encPerms = (try FileManager.default.attributesOfItem(atPath: encURL.path)[.posixPermissions] as? NSNumber)?.intValue
        let keyPerms = (try FileManager.default.attributesOfItem(atPath: keyURL.path)[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(dirPerms, 0o700)
        XCTAssertEqual(encPerms, 0o600)
        XCTAssertEqual(keyPerms, 0o600)
        XCTAssertEqual(try encURL.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        XCTAssertEqual(try keyURL.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        XCTAssertEqual(try store.load(), bundle)

        try store.saveSetupUsername("  user@example.invalid ")
        let setupPerms = (try FileManager.default.attributesOfItem(atPath: setupURL.path)[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(setupPerms, 0o600)

        let update = try JSONSerialization.data(withJSONObject: ["fcm_credentials": ["gcm": ["token": "rotated-token"]]])
        try store.saveWorkerUpdate(update)
        let merged = try XCTUnwrap(JSONSerialization.jsonObject(with: store.load()) as? [String: Any])
        XCTAssertEqual(merged["aas_token"] as? String, "plaintext-secret-aas-token-999")
        let gcm = try XCTUnwrap((merged["fcm_credentials"] as? [String: Any])?["gcm"] as? [String: Any])
        XCTAssertEqual(gcm["token"] as? String, "rotated-token")

        // Tampered ciphertext must fail cleanly as .storage
        try Data("corrupted".utf8).write(to: encURL)
        XCTAssertThrowsError(try store.load())

        try store.deleteConnectionItems()
        XCTAssertFalse(FileManager.default.fileExists(atPath: encURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: keyURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: setupURL.path))
    }

    func testSoundCommandsWorkAndBypassPollGate() async throws {
        let storeDir = directory.appendingPathComponent("sound-creds", isDirectory: true)
        let store = LocalCredentialStore(supportDirectory: storeDir)
        try store.save(try validCredentialBundle(aasToken: "fixture-token"))

        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("worker-fixture.sh")
        let client = WorkerProcessClient(workingDirectory: directory, executableURL: URL(fileURLWithPath: "/bin/sh"),
                                         arguments: [fixture.path, "sound"])
        let device = TrackerDevice(id: "google-d1", profileID: "google-profile", canonicID: "d1", name: "Keys", network: "google", trackingEnabled: true)
        let provider = GoogleTrackerProvider(credentials: store, transport: client, clock: TestClock(now: epoch))

        let activePoll = Task {
            try await client.request(WorkerRequest(command: .poll, timeoutMS: 30_000), hardTimeout: .seconds(30))
        }
        try await Task.sleep(for: .milliseconds(100))
        let start = Date()
        let started = try await provider.startSound(device: device)
        let stopped = try await provider.stopSound(device: device)
        XCTAssertTrue(started)
        XCTAssertTrue(stopped)
        XCTAssertTrue(Date().timeIntervalSince(start) < 2)
        activePoll.cancel()
        _ = try? await activePoll.value

        let unackedClient = WorkerProcessClient(workingDirectory: directory, executableURL: URL(fileURLWithPath: "/bin/sh"),
                                                arguments: [fixture.path, "sound-unacked"])
        let unackedProvider = GoogleTrackerProvider(credentials: store, transport: unackedClient, clock: TestClock(now: epoch))
        let unackedStarted = try await unackedProvider.startSound(device: device)
        let unackedStopped = try await unackedProvider.stopSound(device: device)
        XCTAssertFalse(unackedStarted)
        XCTAssertFalse(unackedStopped)

        let errorClient = WorkerProcessClient(workingDirectory: directory, executableURL: URL(fileURLWithPath: "/bin/sh"),
                                              arguments: [fixture.path, "sound-error"])
        let errorProvider = GoogleTrackerProvider(credentials: store, transport: errorClient, clock: TestClock(now: epoch))
        do {
            _ = try await errorProvider.startSound(device: device)
            XCTFail("Expected unsupported-device error.")
        } catch let failure as ProviderFailure {
            XCTAssertEqual(failure.stateCode, "unsupported-device")
        }
    }

    @MainActor
    func testAppModelSoundBypassesPollCooldownAndUpdatesState() async throws {
        let testClock = TestClock(now: epoch)
        let provider = SoundRecordingProvider()
        let liveURL = directory.appendingPathComponent("live.sqlite")
        let seeded = try Database(url: liveURL)
        try await seeded.upsertProfile(id: "google-profile", provider: "google-find-hub", label: "Google Find Hub")
        let tracker = TrackerDevice(id: "google-t1", profileID: "google-profile", canonicID: "t1",
                                    name: "Backpack", network: "google", trackingEnabled: true)
        try await seeded.upsertDevice(tracker)

        let model = AppModel(clock: testClock, supportDirectory: directory, restoreSessionOnLaunch: false)
        try await model.activateLiveWorkspace(provider: provider, discover: false)
        await model.pollNow()
        XCTAssertTrue(model.cooldownRemainingSeconds > 0)
        XCTAssertFalse(model.canPollNow)
        XCTAssertTrue(model.canPlaySound)

        await model.startSound()
        XCTAssertEqual(model.ringingDeviceID, tracker.id)
        XCTAssertNil(model.soundBusyDeviceID)
        let startCount = await provider.startCount
        XCTAssertEqual(startCount, 1)

        await model.stopSound()
        XCTAssertNil(model.ringingDeviceID)
        XCTAssertNil(model.soundBusyDeviceID)
        let stopCount = await provider.stopCount
        XCTAssertEqual(stopCount, 1)

        XCTAssertEqual(AppModel.stageDescription(for: "sound-requested"), "Sending play sound command…")
        XCTAssertEqual(AppModel.stageDescription(for: "stop-sound-requested"), "Sending stop sound command…")
    }

    func testBrowserAuthenticationCDPAndChromeDriverEncoding() throws {
        let chromeURL = URL(fileURLWithPath: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome")
        let driverURL = URL(fileURLWithPath: "/opt/homebrew/bin/chromedriver")

        let cdpAuth = BrowserAuthentication.cdp(chromeURL: chromeURL)
        let cdpData = try cdpAuth.workerConfiguration()
        let cdpObject = try XCTUnwrap(JSONSerialization.jsonObject(with: cdpData) as? [String: Any])
        XCTAssertEqual(cdpObject["mode"] as? String, "cdp")
        XCTAssertEqual(cdpObject["enabled"] as? Bool, true)
        XCTAssertEqual(cdpObject["artifact_directory"] as? String, "browser-artifacts")
        XCTAssertEqual(cdpObject["chrome_binary"] as? String, chromeURL.path)
        XCTAssertNil(cdpObject["chromedriver_path"])
        XCTAssertEqual(cdpAuth.accountName, "")

        let cdpRequest = WorkerRequest(command: .authenticate, timeoutMS: 300_000, browserHelper: cdpData)
        let cdpLine = try cdpRequest.encodedLine()
        let cdpEnvelope = try XCTUnwrap(JSONSerialization.jsonObject(with: cdpLine) as? [String: Any])
        let cdpHelper = try XCTUnwrap(cdpEnvelope["browser_helper"] as? [String: Any])
        XCTAssertEqual(cdpHelper["mode"] as? String, "cdp")
        XCTAssertNil(cdpHelper["chromedriver_path"])
        XCTAssertNil(cdpEnvelope["web_auth"])

        let driverAuth = BrowserAuthentication.chromeDriver(
            accountName: "user@example.invalid",
            driverURL: driverURL,
            chromeURL: chromeURL
        )
        let driverData = try driverAuth.workerConfiguration()
        let driverObject = try XCTUnwrap(JSONSerialization.jsonObject(with: driverData) as? [String: Any])
        XCTAssertEqual(driverObject["mode"] as? String, "chromedriver")
        XCTAssertEqual(driverObject["enabled"] as? Bool, true)
        XCTAssertEqual(driverObject["artifact_directory"] as? String, "browser-artifacts")
        XCTAssertEqual(driverObject["chromedriver_path"] as? String, driverURL.path)
        XCTAssertEqual(driverObject["chrome_binary"] as? String, chromeURL.path)

        let defaultModeAuth = BrowserAuthentication(accountName: "user@example.invalid", driverURL: driverURL)
        let defaultObject = try XCTUnwrap(JSONSerialization.jsonObject(with: defaultModeAuth.workerConfiguration()) as? [String: Any])
        XCTAssertEqual(defaultObject["mode"] as? String, "chromedriver")
        XCTAssertEqual(defaultObject["chromedriver_path"] as? String, driverURL.path)
        XCTAssertNil(defaultObject["chrome_binary"])

        XCTAssertThrowsError(try BrowserAuthentication(mode: .chromedriver, accountName: "user@example.invalid", driverURL: nil).workerConfiguration())

        XCTAssertEqual(AppModel.stageDescription(for: "browser-authentication"), "Finish signing in with Google in your browser…")
        XCTAssertEqual(AppModel.stageDescription(for: "browser-signin-rejected"), "Google rejected this browser session…")
        XCTAssertEqual(AppModel.stageDescription(for: "exchanging-credentials"), "Exchanging Google session tokens…")
        XCTAssertEqual(AppModel.stageDescription(for: "unlocking-keys"), "Unlock your Find Hub keys in the browser…")

        let priorPreference = UserDefaults.standard.object(forKey: BrowserLocator.preferredBrowserKey)
        defer {
            if let priorPreference {
                UserDefaults.standard.set(priorPreference, forKey: BrowserLocator.preferredBrowserKey)
            } else {
                UserDefaults.standard.removeObject(forKey: BrowserLocator.preferredBrowserKey)
            }
        }
        let fakeBrowser = directory.appendingPathComponent("FakeBrowser")
        try "#!/bin/sh\nexit 0\n".write(to: fakeBrowser, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeBrowser.path)
        BrowserLocator.setPreferredBrowserURL(fakeBrowser)
        XCTAssertEqual(BrowserLocator.preferredBrowserURL()?.standardizedFileURL, fakeBrowser.standardizedFileURL)
        XCTAssertEqual(BrowserLocator.detectBrowser()?.standardizedFileURL, fakeBrowser.standardizedFileURL)
        BrowserLocator.setPreferredBrowserURL(nil)
        XCTAssertNil(BrowserLocator.preferredBrowserURL())
    }

    @MainActor
    func testAppModelMovementAlertsDeliverOnceAndRespectCooldownAndToggle() async throws {
        let testClock = TestClock(now: epoch)
        let nowMS = Int64(epoch.timeIntervalSince1970 * 1000)
        let notifier = StubNotifier(authorized: true)
        let liveURL = directory.appendingPathComponent("live.sqlite")
        let seeded = try Database(url: liveURL)
        try await seeded.upsertProfile(id: "google-profile", provider: "google-find-hub", label: "Google Find Hub")
        let tracker = TrackerDevice(id: "google-move", profileID: "google-profile", canonicID: "move",
                                    name: "Bike", network: "google", trackingEnabled: true)
        try await seeded.upsertDevice(tracker)
        let sightings = [
            Sighting(id: "m1", deviceID: tracker.id, kind: .geographic, latitude: 37.7700, longitude: -122.4194,
                     accuracy: 15, providerTimestampMS: nowMS - 600_000, timestampProvenance: "provider",
                     ingestedAtMS: nowMS, source: "google-find-my"),
            Sighting(id: "m2", deviceID: tracker.id, kind: .geographic, latitude: 37.7715, longitude: -122.4194,
                     accuracy: 15, providerTimestampMS: nowMS - 300_000, timestampProvenance: "provider",
                     ingestedAtMS: nowMS, source: "google-find-my"),
            Sighting(id: "m3", deviceID: tracker.id, kind: .geographic, latitude: 37.7730, longitude: -122.4194,
                     accuracy: 15, providerTimestampMS: nowMS, timestampProvenance: "provider",
                     ingestedAtMS: nowMS, source: "google-find-my")
        ]
        let batchProvider = RecordingProvider(pollSightings: sightings)
        let model = AppModel(clock: testClock, supportDirectory: directory, restoreSessionOnLaunch: false, notifier: notifier)
        try await model.activateLiveWorkspace(provider: batchProvider, discover: false)

        XCTAssertFalse(model.movementAlertsEnabled)
        await model.setMovementSensitivity(.sensitive)
        XCTAssertEqual(model.movementSensitivity, .sensitive)
        await model.setMovementAlertsEnabled(true)
        XCTAssertTrue(model.movementAlertsEnabled)

        await model.pollNow()
        let firstSent = await notifier.sent
        XCTAssertEqual(firstSent.count, 1)
        XCTAssertTrue(firstSent[0].title.contains("Bike"))

        // Second poll with another moving sighting during 15m cooldown must be suppressed.
        testClock.advance(seconds: 60)
        let secondMS = Int64(testClock.now.timeIntervalSince1970 * 1000)
        let extra = Sighting(id: "m4", deviceID: tracker.id, kind: .geographic, latitude: 37.7800, longitude: -122.4194,
                             accuracy: 15, providerTimestampMS: secondMS, timestampProvenance: "provider",
                             ingestedAtMS: secondMS, source: "google-find-my")
        let nextProvider = RecordingProvider(pollSightings: [extra])
        try await model.activateLiveWorkspace(provider: nextProvider, discover: false)
        await model.pollNow()
        let sentAlerts = await notifier.sent
        XCTAssertEqual(sentAlerts.count, 1)

        // Denied authorization keeps toggle off.
        let deniedNotifier = StubNotifier(authorized: false)
        let deniedModel = AppModel(clock: testClock, supportDirectory: directory.appendingPathComponent("denied"), restoreSessionOnLaunch: false, notifier: deniedNotifier)
        await deniedModel.enterDemo()
        await deniedModel.setMovementAlertsEnabled(true)
        XCTAssertFalse(deniedModel.movementAlertsEnabled)
    }

    private func validCredentialBundle(aasToken: String) throws -> Data {
        let object: [String: Any] = [
            "username": "fixture@example.invalid",
            "aas_token": aasToken,
            "owner_key": String(repeating: "a", count: 64),
            "fcm_credentials": [
                "gcm": ["android_id": "123456", "security_token": "987654", "app_id": "fixture", "token": "fixture"],
                "keys": ["private": "fixture", "public": "fixture", "secret": "fixture"],
                "fcm": ["registration": ["token": "fixture"], "installation": ["token": "fixture", "refresh_token": "fixture"]]
            ]
        ]
        return try JSONSerialization.data(withJSONObject: object)
    }

    private func event(_ name: String, fields: [String: Any]) throws -> Data {
        var object: [String: Any] = ["protocol_version": 1, "request_id": "fixture", "event": name]
        object.merge(fields) { _, incoming in incoming }
        var data = try JSONSerialization.data(withJSONObject: object)
        data.append(10)
        return data
    }

    private func makeDevice() async throws -> (Database, TrackerDevice) {
        let database = try Database(url: directory.appendingPathComponent("test.sqlite"))
        try await database.upsertProfile(id: "test", provider: "fixture", label: "Fixture")
        let device = TrackerDevice(id: "fixture", profileID: "test", canonicID: "fixture", name: "Fixture", network: "fixture", trackingEnabled: true)
        try await database.upsertDevice(device)
        return (database, device)
    }

    private func observation(deviceID: String) -> Sighting {
        Sighting(id: "observation", deviceID: deviceID, kind: .geographic, latitude: 0, longitude: 0,
                 timestampProvenance: "unknown", ingestedAtMS: 1, source: "fixture")
    }
}

private final class TestClock: TagTrailClock, @unchecked Sendable {
    private let lock = NSLock()
    private var instant: Date
    init(now: Date) { instant = now }
    var now: Date { lock.lock(); defer { lock.unlock() }; return instant }
    func advance(seconds: TimeInterval) { lock.lock(); instant.addTimeInterval(seconds); lock.unlock() }
    func sleep(for duration: Duration) async throws { try Task.checkCancellation() }
}

private actor RecordingProvider: TrackerProvider {
    nonisolated var displayName: String { "Fixture" }
    private let failure: ProviderFailure?
    private let discoverFailure: ProviderFailure?
    private let pollSightings: [Sighting]
    private(set) var pollCount = 0
    init(failure: ProviderFailure? = nil, discoverFailure: ProviderFailure? = nil, pollSightings: [Sighting] = []) {
        self.failure = failure
        self.discoverFailure = discoverFailure
        self.pollSightings = pollSightings
    }
    func authenticate(using browser: BrowserAuthentication?) async throws {}
    func discover() async throws -> [ProviderDevice] {
        if let discoverFailure { throw discoverFailure }
        return []
    }
    func poll(device: TrackerDevice) async throws -> ProviderPollResult {
        pollCount += 1
        if let failure { throw failure }
        return ProviderPollResult(sightings: pollSightings, rejectedCount: 0)
    }
}

private actor SoundRecordingProvider: TrackerProvider {
    nonisolated var displayName: String { "Sound Fixture" }
    private(set) var startCount = 0
    private(set) var stopCount = 0
    func authenticate(using browser: BrowserAuthentication?) async throws {}
    func discover() async throws -> [ProviderDevice] { [] }
    func poll(device: TrackerDevice) async throws -> ProviderPollResult {
        ProviderPollResult(sightings: [], rejectedCount: 0)
    }
    func startSound(device: TrackerDevice) async throws -> Bool {
        startCount += 1
        return true
    }
    func stopSound(device: TrackerDevice) async throws -> Bool {
        stopCount += 1
        return true
    }
}

private actor StubNotifier: MovementNotificationDelivering {
    private let authorized: Bool
    private(set) var authorizationRequests = 0
    private(set) var sent: [(title: String, body: String, identifier: String)] = []
    init(authorized: Bool) { self.authorized = authorized }
    func requestAuthorization() async -> Bool {
        authorizationRequests += 1
        return authorized
    }
    func send(title: String, body: String, identifier: String) async {
        sent.append((title, body, identifier))
    }
}

private actor RecordingGeocoder: ReverseGeocoder {
    private let result: GeocodedAddress?
    private(set) var calls = 0
    init(result: GeocodedAddress?) { self.result = result }
    func resolve(latitude: Double, longitude: Double, locale: Locale) async throws -> GeocodedAddress? {
        calls += 1
        return result
    }
}

private final class StageRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String] = []
    func append(_ value: String) {
        lock.lock()
        values.append(value)
        lock.unlock()
    }
    var stages: [String] {
        lock.lock()
        defer { lock.unlock() }
        return values
    }
}
