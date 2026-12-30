#if !canImport(XCTest)
import Foundation
import Darwin

class XCTestCase {
    func setUpWithError() throws {}
    func tearDownWithError() throws {}
}

private enum Assertions {
    static let lock = NSLock()
    static var failures = 0

    static func fail(_ message: String, file: StaticString, line: UInt) {
        lock.lock()
        failures += 1
        lock.unlock()
        fputs("FAIL \(file):\(line): \(message)\n", stderr)
    }
}

func XCTFail(_ message: String, file: StaticString = #filePath, line: UInt = #line) {
    Assertions.fail(message, file: file, line: line)
}

func XCTAssertTrue(_ value: Bool, file: StaticString = #filePath, line: UInt = #line) {
    if !value { XCTFail("Expected true.", file: file, line: line) }
}

func XCTAssertFalse(_ value: Bool, file: StaticString = #filePath, line: UInt = #line) {
    if value { XCTFail("Expected false.", file: file, line: line) }
}

func XCTAssertEqual<T: Equatable>(_ lhs: T, _ rhs: T, file: StaticString = #filePath, line: UInt = #line) {
    if lhs != rhs { XCTFail("Values differ.", file: file, line: line) }
}

func XCTAssertNil<T>(_ value: T?, file: StaticString = #filePath, line: UInt = #line) {
    if value != nil { XCTFail("Expected nil.", file: file, line: line) }
}

func XCTUnwrap<T>(_ value: T?, file: StaticString = #filePath, line: UInt = #line) throws -> T {
    guard let value else {
        XCTFail("Expected a value.", file: file, line: line)
        throw PortableTestError.missingValue
    }
    return value
}

func XCTAssertThrowsError<T>(_ operation: @autoclosure () throws -> T, file: StaticString = #filePath, line: UInt = #line) {
    do {
        _ = try operation()
        XCTFail("Expected an error.", file: file, line: line)
    } catch {}
}

func XCTAssertNoThrow<T>(_ operation: @autoclosure () throws -> T, file: StaticString = #filePath, line: UInt = #line) {
    do { _ = try operation() }
    catch { XCTFail("Unexpected error.", file: file, line: line) }
}

private enum PortableTestError: Error { case missingValue }
#endif

#if !canImport(XCTest) && !SWIFT_PACKAGE
@main
enum AppServiceChecks {
    static func main() async {
        let tests: [(String, (ServiceTests) async throws -> Void)] = [
            ("demo-clock-and-isolation", { try await $0.testDemoIsClockAnchoredAndSeparateFromLive() }),
            ("persistent-manual-cooldown", { try await $0.testCooldownIncludesManualPollsAndSurvivesCoordinatorRestart() }),
            ("credentials-locked-pause", { try await $0.testCredentialLockPausesAccountUntilExplicitRepair() }),
            ("unsupported-device-scope", { try await $0.testUnsupportedDeviceDoesNotPauseOtherDevices() }),
            ("geocode-labels-and-cache", { try await $0.testGeocoderUsesLabelsWithoutNetworkAndCachesByCoordinateAndLocale() }),
            ("geocode-negative-cache", { try await $0.testNoGeocodeResultIsNegativelyCached() }),
            ("credential-validation", { try $0.testImportRejectsPartialOversizeAndMalformedCredentials() }),
            ("worker-request-contract", { try $0.testWorkerRequestKeepsCredentialsInNDJSONAndUsesContractKeys() }),
            ("worker-unicode-and-credential-envelopes", { try $0.testWorkerParserAcceptsUnicodeAndBothCredentialEnvelopeShapes() }),
            ("worker-malformed-stream-rejection", { try $0.testWorkerParserRejectsBadVersionIdentityEOFAndPostTerminalEvents() }),
            ("worker-error-classification", { try $0.testWorkerParserPreservesMachineReadableFailureClassification() }),
            ("latest-display-and-paginated-export", { try await $0.testLatestDisplayAndExportPaginationPreserveNewestAndAllRawRows() }),
            ("semantic-mapping-preserves-evidence", { try await $0.testSemanticMappingUsesCorePersistenceWithoutChangingRawEvidence() }),
            ("actual-worker-pipes-and-cancellation", { try await $0.testActualWorkerPipesBoundEOFNonzeroOverflowTimeoutAndCancellation() }),
            ("shared-worker-protocol-fixture", { try $0.testSharedWorkerProtocolFixture() }),
            ("initial-live-tracking-selection", { $0.testInitialLiveTrackingEnablesFirstDeviceOnlyWhenNoPriorDevicesExist() }),
            ("browser-locator-version-compatibility", { $0.testBrowserLocatorParsesMajorVersionsAndDetectsMismatch() }),
            ("cached-geocodes-preload", { try await $0.testCachedGeocodesPreloadWithoutNetworkCalls() }),
            ("multi-semantic-places-and-search", { try await $0.testMultiSemanticPlacesAndSearchFilteringPreserveDistinctLabels() }),
            ("empty-window-preserves-latest", { try await $0.testAppModelEmptyWindowPreservesLatestWithoutMislabelingCount() }),
            ("browser-locator-bundle-and-regular-file", { try $0.testBrowserLocatorRejectsDirectoriesAndResolvesAppBundleExecutable() }),
            ("demo-auth-preserves-workspace", { try await $0.testDemoAuthFailureAndCancelPreserveDemoWorkspace() }),
            ("rapid-history-window-switch", { try await $0.testRapidHistoryWindowSwitchMatchesFinalWindow() }),
            ("retention-confirmation-predicate", { $0.testRetentionConfirmationPredicateHandlesForeverToBoundedDays() }),
            ("demo-seeds-all-devices-and-search-label", { try await $0.testDemoSeedsAllDevicesWithoutImmediateCooldownAndUpdatesSearchLabel() }),
            ("live-offline-local-history-fallback", { try await $0.testActivateLiveWorkspaceFallsBackToLocalHistoryWhenOffline() }),
            ("web-auth-and-live-progress", { try await $0.testWebAuthRequestContractAndLiveProgressStreaming() }),
            ("device-summaries-stages-and-geocoding-opt-in", { try await $0.testDeviceSummariesStageDescriptionsAndInitialGeocodingOptIn() }),
            ("delete-history-guards-nil-and-purges-addresses", { try await $0.testDeleteHistoryGuardsNilAndPurgesAddressesAndSummaries() }),
            ("demo-live-isolation", { try await $0.testDemoAndLiveIsolateCoordinatorAddressesAndSettings() }),
            ("restore-cancelled-by-enter-demo", { try await $0.testRestoreLiveConnectionCancelledByEnterDemo() }),
            ("geocode-negative-zero-normalization", { try await $0.testGeocodingServiceNormalizesNegativeZeroAndReturnsResolutionStatus() }),
            ("app-model-revamp-properties-and-select-and-poll", { try await $0.testAppModelRevampPropertiesAndSelectDeviceAndPoll() }),
            ("worker-unlock-url-bypasses-poll-gate", { try await $0.testWorkerUnlockURLBypassesActivePollGate() }),
            ("local-credential-store-encryption-and-permissions", { try $0.testLocalCredentialStoreEncryptsAtRestEnforcesPermissionsAndMerges() }),
            ("sound-commands-bypass-poll-gate", { try await $0.testSoundCommandsWorkAndBypassPollGate() }),
            ("app-model-sound-bypasses-poll-cooldown", { try await $0.testAppModelSoundBypassesPollCooldownAndUpdatesState() }),
            ("app-model-movement-alerts-and-cooldown", { try await $0.testAppModelMovementAlertsDeliverOnceAndRespectCooldownAndToggle() })
        ]
        for (name, operation) in tests {
            let test = ServiceTests()
            do {
                try test.setUpWithError()
                do { try await operation(test) }
                catch {
                    XCTFail("\(name): unexpected \(type(of: error)).")
                }
                try test.tearDownWithError()
            } catch {
                XCTFail("\(name): setup or cleanup failed.")
            }
        }
        guard Assertions.failures == 0 else {
            fputs("FAIL TagTrail AppServiceChecks: \(Assertions.failures) assertions.\n", stderr)
            exit(1)
        }
        print("PASS TagTrail AppServiceChecks: \(tests.count) service tests")
    }
}
#endif
