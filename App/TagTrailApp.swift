import AppKit
import Darwin
import SwiftUI
import TagTrailCore

@main
struct TagTrailApp: App {
    @NSApplicationDelegateAdaptor(TagTrailAppDelegate.self) private var appDelegate
    @State private var model: AppModel

    init() {
        let smokeTest = ProcessInfo.processInfo.arguments.contains("--smoke-demo")
        let selfTest = ProcessInfo.processInfo.arguments.contains("--self-test")
        if smokeTest || selfTest { Self.runSmokeTestAndExit(selfTest: selfTest) }
        _model = State(wrappedValue: AppModel())
    }

    var body: some Scene {
        WindowGroup("TagTrail", id: "main") {
            RootContentView()
                .environment(model)
                .frame(minWidth: 880, minHeight: 580)
        }
        .defaultSize(width: 1180, height: 760)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .saveItem) {
                Button("Export CSV…") { model.exportCSV() }
                    .keyboardShortcut("e", modifiers: .command)
                    .disabled(!model.canExportOrPoll)
            }
            CommandMenu("Tracker") {
                Button("Poll Now") { model.startPollNow() }
                    .keyboardShortcut("r", modifiers: .command)
                    .disabled(!model.canExportOrPoll || model.isBusy || model.cooldownRemainingSeconds > 0)

                Button("Fit Trail to Sightings") { model.requestMapFit() }
                    .keyboardShortcut("0", modifiers: .command)
                    .disabled(!model.onboardingComplete)

                Button("Focus Selected Sighting") { model.focusSelectedSighting() }
                    .keyboardShortcut("l", modifiers: .command)
                    .disabled(model.selectedSighting == nil)

                Divider()

                ForEach(HistoryWindow.allCases) { window in
                    Button("Window: \(window.rawValue)") {
                        model.setHistoryWindow(window)
                    }
                    .disabled(!model.onboardingComplete)
                }
            }
        }

        Settings {
            SettingsView()
                .environment(model)
        }
    }

    private static func runSmokeTestAndExit(selfTest: Bool) -> Never {
        let command = selfTest ? "self-test" : "smoke-demo"
        let directory = FileManager.default.temporaryDirectory
        let result = SmokeResult()
        let semaphore = DispatchSemaphore(value: 0)
        let task = Task.detached {
            do {
                if selfTest { try await NativeServiceChecks.run() }
                else { try await AppSmokeRunner.run(directory: directory) }
                result.setSuccess()
            } catch {
                result.setFailure()
            }
            semaphore.signal()
        }
        if semaphore.wait(timeout: .now() + (selfTest ? 50 : 90)) == .timedOut {
            task.cancel()
            fputs("FAIL TagTrail \(command): timed out.\n", stderr)
            fflush(stderr)
            exit(1)
        }
        if result.succeeded {
            print(selfTest ? "PASS TagTrail self-test" : "PASS TagTrail smoke-demo")
            fflush(stdout)
            exit(0)
        }
        fputs("FAIL TagTrail \(command): local fixture verification failed.\n", stderr)
        fflush(stderr)
        exit(1)
    }
}

final class TagTrailAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}

private final class SmokeResult: @unchecked Sendable {
    private let lock = NSLock()
    private var success = false

    var succeeded: Bool { lock.lock(); defer { lock.unlock() }; return success }
    func setSuccess() { lock.lock(); success = true; lock.unlock() }
    func setFailure() { lock.lock(); success = false; lock.unlock() }
}
