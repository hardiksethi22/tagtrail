import AppKit
import Darwin
import SwiftUI
import TagTrailCore

@main
struct TagTrailApp: App {
    @NSApplicationDelegateAdaptor(TagTrailAppDelegate.self) private var appDelegate
    @Environment(\.openWindow) private var openWindow
    @State private var model: AppModel

    init() {
        let smokeTest = ProcessInfo.processInfo.arguments.contains("--smoke-demo")
        let selfTest = ProcessInfo.processInfo.arguments.contains("--self-test")
        if smokeTest || selfTest { Self.runSmokeTestAndExit(selfTest: selfTest) }
        _model = State(wrappedValue: AppModel())
    }

    var body: some Scene {
        Window("TagTrail", id: "main") {
            RootContentView()
                .environment(model)
                .frame(minWidth: 960, minHeight: 620)
        }
        .defaultSize(width: 1240, height: 800)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .saveItem) {
                Button("Export CSV…") { model.exportCSV() }
                    .keyboardShortcut("e", modifiers: .command)
                    .disabled(!model.canExportOrPoll)
            }

            CommandGroup(after: .windowArrangement) {
                Button("TagTrail Workspace") {
                    openWindow(id: "main")
                }
                .keyboardShortcut("1", modifiers: .command)
            }

            CommandMenu("Tracker") {
                Button("Locate Now") { model.startPollNow() }
                    .keyboardShortcut("r", modifiers: .command)
                    .disabled(!model.canPollNow)

                Button(model.ringingDeviceID != nil ? "Stop Sound" : "Play Sound") {
                    model.toggleSoundForSelectedDevice()
                }
                .keyboardShortcut("s", modifiers: [.command, .shift])
                .disabled(!model.canPlaySound && model.ringingDeviceID == nil)

                Button("Fit Trail to Sightings") { model.requestMapFit() }
                    .keyboardShortcut("0", modifiers: .command)
                    .disabled(!model.onboardingComplete)

                Button("Focus Selected Sighting") { model.focusSelectedSighting() }
                    .keyboardShortcut("l", modifiers: .command)
                    .disabled(!model.canFocusSelectedSighting)

                Button("Find Sightings…") { model.requestSearchFocus() }
                    .keyboardShortcut("f", modifiers: .command)
                    .disabled(!model.onboardingComplete)

                Divider()

                Picker("History Window", selection: Binding(
                    get: { model.historyWindow },
                    set: { model.setHistoryWindow($0) }
                )) {
                    ForEach(HistoryWindow.allCases) { window in
                        Text("Window: \(window.rawValue)").tag(window)
                    }
                }
                .pickerStyle(.inline)
                .disabled(!model.onboardingComplete)
            }

            CommandMenu("View") {
                Button(model.isInspectorPresented ? "Hide History Drawer" : "Show History Drawer") {
                    if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                        model.toggleInspector()
                    } else {
                        withAnimation(TrailMotion.surface) {
                            model.toggleInspector()
                        }
                    }
                }
                .keyboardShortcut("h", modifiers: [.command, .shift])
                .disabled(!model.onboardingComplete)

                Divider()

                Menu("Map Style") {
                    Picker("Map Style", selection: Binding(
                        get: { model.mapStyle },
                        set: { model.setMapStyle($0) }
                    )) {
                        ForEach(MapStyleOption.allCases) { option in
                            Text(option.label).tag(option)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
                .disabled(!model.onboardingComplete)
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
        NSApplication.shared.activate()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            if let window = sender.windows.first(where: { $0.canBecomeMain && !$0.isMiniaturized }) {
                window.makeKeyAndOrderFront(nil)
            } else if let window = sender.windows.first(where: { $0.canBecomeMain }) {
                window.deminiaturize(nil)
                window.makeKeyAndOrderFront(nil)
            }
            sender.activate()
        }
        return true
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
    }
}

private final class SmokeResult: @unchecked Sendable {
    private let lock = NSLock()
    private var success = false

    var succeeded: Bool { lock.lock(); defer { lock.unlock() }; return success }
    func setSuccess() { lock.lock(); success = true; lock.unlock() }
    func setFailure() { lock.lock(); success = false; lock.unlock() }
}
