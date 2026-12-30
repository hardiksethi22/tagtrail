import Foundation
import CoreFoundation
import Darwin

enum WorkerCommand: String, Codable, Sendable {
    case doctor
    case unlockURL = "unlock_url"
    case authenticate
    case listDevices = "list_devices"
    case poll
    case startSound = "start_sound"
    case stopSound = "stop_sound"
    case appleLogin = "apple_login"
    case appleSubmit2FA = "apple_submit_2fa"
    case parseAccessory = "parse_accessory"
}

struct WorkerRequest: Sendable {
    let requestID: String
    let command: WorkerCommand
    let timeoutMS: Int
    let credentialBundle: Data?
    let deviceID: String?
    let browserHelper: Data?
    let webAuth: Data?
    let appleAuth: Data?
    let accessoryData: Data?

    init(
        command: WorkerCommand,
        timeoutMS: Int,
        credentialBundle: Data? = nil,
        deviceID: String? = nil,
        browserHelper: Data? = nil,
        webAuth: Data? = nil,
        appleAuth: Data? = nil,
        accessoryData: Data? = nil
    ) {
        self.requestID = UUID().uuidString
        self.command = command
        self.timeoutMS = timeoutMS
        self.credentialBundle = credentialBundle
        self.deviceID = deviceID
        self.browserHelper = browserHelper
        self.webAuth = webAuth
        self.appleAuth = appleAuth
        self.accessoryData = accessoryData
    }

    func encodedLine() throws -> Data {
        var object: [String: Any] = [
            "protocol_version": 1,
            "request_id": requestID,
            "command": command.rawValue,
            "timeout_ms": timeoutMS
        ]
        if let credentialBundle {
            guard let bundle = try JSONSerialization.jsonObject(with: credentialBundle) as? [String: Any] else {
                throw WorkerTransportError.malformedOutput
            }
            object["credential_bundle"] = bundle
        }
        if let deviceID { object["device_id"] = deviceID }
        if let browserHelper {
            guard let helper = try JSONSerialization.jsonObject(with: browserHelper) as? [String: Any] else {
                throw WorkerTransportError.malformedOutput
            }
            object["browser_helper"] = helper
        }
        if let webAuth {
            guard let auth = try JSONSerialization.jsonObject(with: webAuth) as? [String: Any] else {
                throw WorkerTransportError.malformedOutput
            }
            object["web_auth"] = auth
        }
        if let appleAuth {
            guard let auth = try JSONSerialization.jsonObject(with: appleAuth) as? [String: Any] else {
                throw WorkerTransportError.malformedOutput
            }
            object["apple_auth"] = auth
        }
        if let accessoryData {
            guard let accessory = try JSONSerialization.jsonObject(with: accessoryData) as? [String: Any] else {
                throw WorkerTransportError.malformedOutput
            }
            object["accessory_data"] = accessory
        }
        var data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        data.append(0x0A)
        return data
    }
}

struct WorkerEvent: Sendable {
    let requestID: String
    let name: String
    let payload: Data
}

enum WorkerTransportError: Error {
    case unavailable
    case launchFailed
    case timeout
    case cancelled
    case outputLimit
    case malformedOutput
    case unexpectedEvent
    case missingTerminal
    case failedExit
}

final class WorkerProcessClient: @unchecked Sendable {
    private let lock = NSLock()
    private let gate = WorkerRequestGate()
    private let unlockGate = WorkerRequestGate()
    private let soundGate = WorkerRequestGate()
    private var activeProcesses: [String: OwnedProcess] = [:]
    private var cancelledRequests = Set<String>()
    private let maxLineBytes: Int
    private let maxOutputBytes: Int
    private let entrypointModule: String
    private let bundledArguments: [String]
    private let configuredWorkingDirectory: URL?
    private let configuredExecutable: URL?
    private let configuredArguments: [String]

    init(
        workingDirectory: URL? = nil,
        executableURL: URL? = nil,
        arguments: [String] = [],
        entrypointModule: String = "worker.entrypoint",
        bundledArguments: [String] = [],
        maxLineBytes: Int = 1_048_576,
        maxOutputBytes: Int = 8 * 1_048_576
    ) {
        self.configuredWorkingDirectory = workingDirectory
        self.configuredExecutable = executableURL
        self.configuredArguments = arguments
        self.entrypointModule = entrypointModule
        self.bundledArguments = bundledArguments
        self.maxLineBytes = maxLineBytes
        self.maxOutputBytes = maxOutputBytes
    }

    static func appleWorker(
        workingDirectory: URL? = nil,
        executableURL: URL? = nil,
        arguments: [String] = []
    ) -> WorkerProcessClient {
        WorkerProcessClient(
            workingDirectory: workingDirectory,
            executableURL: executableURL,
            arguments: arguments,
            entrypointModule: "worker.apple_main",
            bundledArguments: ["--apple"],
            maxLineBytes: 4 * 1_048_576,
            maxOutputBytes: 16 * 1_048_576
        )
    }

    func request(
        _ request: WorkerRequest,
        hardTimeout: Duration,
        onProgress: @escaping @Sendable (String) -> Void = { _ in },
        onCredentialUpdate: @escaping @Sendable (Data) throws -> Void = { _ in }
    ) async throws -> [WorkerEvent] {
        try Task.checkCancellation()
        let requestGate: WorkerRequestGate
        switch request.command {
        case .unlockURL:
            requestGate = unlockGate
        case .startSound, .stopSound:
            requestGate = soundGate
        default:
            requestGate = gate
        }
        guard await requestGate.acquire() else { throw CancellationError() }
        if Task.isCancelled {
            await requestGate.release()
            throw CancellationError()
        }
        do {
            let result = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    do {
                        let events = try self.run(
                            request,
                            hardTimeout: hardTimeout,
                            onProgress: onProgress,
                            onCredentialUpdate: onCredentialUpdate
                        )
                        continuation.resume(returning: events)
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
            } onCancel: {
                self.terminate(requestID: request.requestID)
            }
            await requestGate.release()
            return result
        } catch {
            await requestGate.release()
            throw error
        }
    }

    private func run(
        _ request: WorkerRequest,
        hardTimeout: Duration,
        onProgress: @escaping @Sendable (String) -> Void,
        onCredentialUpdate: @escaping @Sendable (Data) throws -> Void
    ) throws -> [WorkerEvent] {
        let override = configuredExecutable.map {
            WorkerLaunch(executableURL: $0, arguments: configuredArguments,
                         workingDirectory: configuredWorkingDirectory ?? Self.defaultSupportDirectory())
        }
        guard let launch = override ?? Self.workerLaunch(
            configuredWorkingDirectory: configuredWorkingDirectory,
            entrypointModule: entrypointModule,
            bundledArguments: bundledArguments
        ) else {
            throw WorkerTransportError.unavailable
        }
        let process = Process()
        let owned = OwnedProcess(process)
        let input = Pipe(), output = Pipe(), errors = Pipe()
        process.executableURL = launch.executableURL
        process.arguments = launch.arguments
        process.currentDirectoryURL = launch.workingDirectory
        process.environment = [
            "HOME": NSHomeDirectory(),
            "TMPDIR": NSTemporaryDirectory(),
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "LANG": Locale.current.identifier
        ]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        do {
            try process.run()
        } catch {
            owned.markExited()
            throw WorkerTransportError.launchFailed
        }
        lock.lock()
        activeProcesses[request.requestID] = owned
        let cancelledBeforeStart = cancelledRequests.remove(request.requestID) != nil
        lock.unlock()
        defer {
            lock.lock()
            activeProcesses.removeValue(forKey: request.requestID)
            cancelledRequests.remove(request.requestID)
            lock.unlock()
        }
        if cancelledBeforeStart { owned.terminate() }

        let timedOut = AtomicFlag()
        let exceededLimit = AtomicFlag()
        let stdoutBuffer = LockedData()
        let stdoutFailure = LockedFailure()
        let stderrSize = LockedCounter()
        let stopSignal = PipeStopSignal()
        let readGroup = DispatchGroup()
        let stdoutHandle = output.fileHandleForReading
        let stderrHandle = errors.fileHandleForReading
        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            defer { readGroup.leave() }
            Self.consumeStdout(
                stdoutHandle, stopSignal: stopSignal, maxBytes: self.maxOutputBytes, maxLineBytes: self.maxLineBytes,
                output: stdoutBuffer, overflow: exceededLimit, failure: stdoutFailure, process: owned,
                requestID: request.requestID, onProgress: onProgress, onCredentialUpdate: onCredentialUpdate
            )
        }
        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            defer { readGroup.leave() }
            Self.consume(
                stderrHandle, stopSignal: stopSignal, maxBytes: self.maxOutputBytes,
                output: nil, total: stderrSize, overflow: exceededLimit, process: owned
            )
        }

        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .userInitiated))
        let components = hardTimeout.components
        let timeoutMS = max(1, components.seconds * 1_000 + components.attoseconds / 1_000_000_000_000_000)
        timer.schedule(deadline: .now() + .milliseconds(Int(timeoutMS)))
        timer.setEventHandler {
            if owned.isRunning {
                timedOut.set()
                owned.terminate()
            }
        }
        timer.resume()
        defer { timer.cancel() }

        var inputClosed = false
        func closeInputOnce() {
            guard !inputClosed else { return }
            inputClosed = true
            try? input.fileHandleForWriting.close()
        }

        func drainReaders(timeout: DispatchTimeInterval) -> Bool {
            if readGroup.wait(timeout: .now() + timeout) == .success {
                return true
            }
            stopSignal.trigger()
            return readGroup.wait(timeout: .now() + .seconds(1)) == .success
        }

        if cancelledBeforeStart {
            owned.terminate()
            closeInputOnce()
            process.waitUntilExit()
            owned.markExited()
            guard drainReaders(timeout: .seconds(3)) else {
                throw WorkerTransportError.cancelled
            }
            if let failure = stdoutFailure.value { throw failure }
            throw WorkerTransportError.cancelled
        }

        do {
            let data = try request.encodedLine()
            try input.fileHandleForWriting.write(contentsOf: data)
            closeInputOnce()
        } catch {
            owned.terminate()
            closeInputOnce()
            process.waitUntilExit()
            owned.markExited()
            _ = drainReaders(timeout: .seconds(3))
            throw WorkerTransportError.launchFailed
        }
        process.waitUntilExit()
        owned.markExited()
        guard drainReaders(timeout: .seconds(3)) else {
            throw WorkerTransportError.timeout
        }
        lock.lock()
        let cancelled = cancelledRequests.contains(request.requestID)
        lock.unlock()
        if cancelled { throw WorkerTransportError.cancelled }
        if timedOut.value { throw WorkerTransportError.timeout }
        if exceededLimit.value { throw WorkerTransportError.outputLimit }
        if let failure = stdoutFailure.value { throw failure }
        let events = try Self.parse(stdoutBuffer.data, requestID: request.requestID, maxLineBytes: maxLineBytes)
        guard process.terminationStatus == 0 else { throw WorkerTransportError.failedExit }
        return events
    }

    private func terminate(requestID: String) {
        lock.lock()
        let process = activeProcesses[requestID]
        cancelledRequests.insert(requestID)
        lock.unlock()
        process?.terminate()
    }

    private static func readChunk(from fd: Int32, stopSignal: PipeStopSignal, buffer: inout [UInt8]) -> Int {
        while !stopSignal.isTriggered {
            var readCount = 1
            var fds = [
                pollfd(fd: fd, events: Int16(POLLIN | POLLHUP | POLLERR), revents: 0),
                pollfd(fd: stopSignal.readFD, events: Int16(POLLIN | POLLHUP | POLLERR), revents: 0)
            ]
            let timeoutMS: Int32
            if stopSignal.readFD >= 0 {
                readCount = 2
                timeoutMS = -1
            } else {
                timeoutMS = 100
            }
            let ready = Darwin.poll(&fds, nfds_t(readCount), timeoutMS)
            if ready < 0 {
                if errno == EINTR { continue }
                return -1
            }
            if ready == 0 { continue }
            if stopSignal.isTriggered { return 0 }
            if readCount == 2 && (fds[1].revents & Int16(POLLIN | POLLHUP | POLLERR | POLLNVAL)) != 0 {
                return 0
            }
            if (fds[0].revents & Int16(POLLNVAL)) != 0 {
                return -1
            }
            if (fds[0].revents & Int16(POLLIN | POLLHUP | POLLERR)) != 0 {
                let count = Darwin.read(fd, &buffer, buffer.count)
                if count < 0 && (errno == EINTR || errno == EAGAIN) { continue }
                return count
            }
        }
        return 0
    }

    private static func consume(
        _ handle: FileHandle,
        stopSignal: PipeStopSignal,
        maxBytes: Int,
        output: LockedData?,
        total: LockedCounter?,
        overflow: AtomicFlag,
        process: OwnedProcess
    ) {
        defer { try? handle.close() }
        let fd = handle.fileDescriptor
        var buffer = [UInt8](repeating: 0, count: 8192)
        while true {
            let count = readChunk(from: fd, stopSignal: stopSignal, buffer: &buffer)
            if count <= 0 { break }
            let chunk = Data(buffer[0..<count])
            if let output {
                if !output.append(chunk, limit: maxBytes) {
                    overflow.set()
                    process.terminate()
                    break
                }
            } else if let total, !total.add(chunk.count, limit: maxBytes) {
                overflow.set()
                process.terminate()
                break
            }
        }
    }

    private static func consumeStdout(
        _ handle: FileHandle,
        stopSignal: PipeStopSignal,
        maxBytes: Int,
        maxLineBytes: Int,
        output: LockedData,
        overflow: AtomicFlag,
        failure: LockedFailure,
        process: OwnedProcess,
        requestID: String,
        onProgress: @escaping @Sendable (String) -> Void,
        onCredentialUpdate: @escaping @Sendable (Data) throws -> Void
    ) {
        defer { try? handle.close() }
        let fd = handle.fileDescriptor
        var buffer = [UInt8](repeating: 0, count: 8192)
        var remainder = Data()
        var terminalSeen = false
        while true {
            let count = readChunk(from: fd, stopSignal: stopSignal, buffer: &buffer)
            if count <= 0 { break }
            let chunk = Data(buffer[0..<count])
            guard output.append(chunk, limit: maxBytes) else {
                overflow.set()
                process.terminate()
                break
            }
            remainder.append(chunk)
            while let newline = remainder.firstIndex(of: 0x0A) {
                let line = Data(remainder[..<newline])
                remainder.removeSubrange(...newline)
                do {
                    guard line.count <= maxLineBytes else { throw WorkerTransportError.outputLimit }
                    let event = try decodeEvent(line, requestID: requestID)
                    guard !terminalSeen else { throw WorkerTransportError.malformedOutput }
                    if event.name == "result" || event.name == "error" { terminalSeen = true }
                    if event.name == "progress",
                       let obj = try? JSONSerialization.jsonObject(with: event.payload) as? [String: Any],
                       let stage = obj["stage"] as? String {
                        onProgress(stage)
                    }
                    if event.name == "credential_update" {
                        try onCredentialUpdate(event.payload)
                    }
                } catch {
                    failure.set(error)
                    process.terminate()
                    return
                }
            }
            if remainder.count > maxLineBytes {
                failure.set(WorkerTransportError.outputLimit)
                process.terminate()
                break
            }
        }
        if !stopSignal.isTriggered, !remainder.isEmpty, failure.value == nil {
            failure.set(WorkerTransportError.malformedOutput)
        }
    }

    private static func decodeEvent(_ line: Data, requestID: String) throws -> WorkerEvent {
        let known: Set<String> = ["ready", "progress", "credential_update", "result", "error", "auth_challenge"]
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let version = object["protocol_version"] as? NSNumber,
              CFGetTypeID(version) != CFBooleanGetTypeID(), version == 1,
              let id = object["request_id"] as? String, id == requestID,
              let name = object["event"] as? String, known.contains(name) else {
            throw WorkerTransportError.malformedOutput
        }
        guard name != "auth_challenge" else { throw WorkerTransportError.unexpectedEvent }
        let payload: Any
        if let embedded = object["payload"] {
            payload = embedded
        } else if name == "credential_update", let bundle = object["credential_bundle"] {
            payload = ["credential_bundle": bundle]
        } else if name == "error", let code = object["code"] as? String {
            var errorPayload: [String: Any] = ["code": code]
            if let retry = object["retry_after_ms"] { errorPayload["retry_after_ms"] = retry }
            payload = errorPayload
        } else {
            throw WorkerTransportError.malformedOutput
        }
        guard JSONSerialization.isValidJSONObject(payload),
              let payloadData = try? JSONSerialization.data(withJSONObject: payload) else {
            throw WorkerTransportError.malformedOutput
        }
        return WorkerEvent(requestID: id, name: name, payload: payloadData)
    }

    static func parse(_ data: Data, requestID: String, maxLineBytes: Int) throws -> [WorkerEvent] {
        guard !data.isEmpty else { throw WorkerTransportError.missingTerminal }
        guard data.last == 0x0A else { throw WorkerTransportError.malformedOutput }
        let lines = data.split(separator: 0x0A, omittingEmptySubsequences: false)
        var events: [WorkerEvent] = []
        var terminalCount = 0
        for (index, line) in lines.enumerated() {
            if index == lines.count - 1 && line.isEmpty { continue }
            guard terminalCount == 0 else { throw WorkerTransportError.malformedOutput }
            guard !line.isEmpty else { throw WorkerTransportError.malformedOutput }
            guard line.count <= maxLineBytes else { throw WorkerTransportError.outputLimit }
            let event = try decodeEvent(Data(line), requestID: requestID)
            let name = event.name
            if name == "result" || name == "error" { terminalCount += 1 }
            if name != "credential_update" { events.append(event) }
        }
        guard terminalCount == 1 else {
            throw terminalCount == 0 ? WorkerTransportError.missingTerminal : WorkerTransportError.malformedOutput
        }
        guard let terminal = events.last, terminal.name == "result" || terminal.name == "error" else {
            throw WorkerTransportError.malformedOutput
        }
        if terminal.name == "error" {
            let payload = (try? JSONSerialization.jsonObject(with: terminal.payload)) as? [String: Any]
            let retryAfterMS = (payload?["retry_after_ms"] as? NSNumber)?.int64Value
                ?? (payload?["retry_after_seconds"] as? NSNumber).map { $0.int64Value * 1_000 }
            throw ProviderFailure.fromWorkerCode(payload?["code"] as? String, retryAfterMS: retryAfterMS)
        }
        return events
    }

    private actor WorkerRequestGate {
        private var held = false
        private var waiters: [(id: UUID, continuation: CheckedContinuation<Bool, Never>)] = []

        /// Returns false when the waiting task was cancelled before acquiring the gate.
        func acquire() async -> Bool {
            if Task.isCancelled { return false }
            if !held {
                held = true
                return true
            }
            let id = UUID()
            return await withTaskCancellationHandler {
                await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                    waiters.append((id, continuation))
                }
            } onCancel: {
                Task { await self.cancelWaiter(id) }
            }
        }

        private func cancelWaiter(_ id: UUID) {
            guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
            waiters.remove(at: index).continuation.resume(returning: false)
        }

        func release() {
            if waiters.isEmpty {
                held = false
            } else {
                waiters.removeFirst().continuation.resume(returning: true)
            }
        }
    }

    private struct WorkerLaunch {
        let executableURL: URL
        let arguments: [String]
        let workingDirectory: URL
    }

    private static func workerLaunch(
        configuredWorkingDirectory: URL?,
        entrypointModule: String,
        bundledArguments: [String]
    ) -> WorkerLaunch? {
        let isAppleWorker = entrypointModule == "worker.apple_main"
        #if DEBUG
        let envKey = isAppleWorker ? "TAGTRAIL_APPLE_WORKER_PATH" : "TAGTRAIL_WORKER_PATH"
        if let path = ProcessInfo.processInfo.environment[envKey], !path.isEmpty {
            let url = URL(fileURLWithPath: path)
            if FileManager.default.isExecutableFile(atPath: url.path) {
                return WorkerLaunch(
                    executableURL: url, arguments: [],
                    workingDirectory: configuredWorkingDirectory ?? defaultSupportDirectory()
                )
            }
        }
        if isAppleWorker,
           let path = ProcessInfo.processInfo.environment["TAGTRAIL_WORKER_PATH"], !path.isEmpty {
            let url = URL(fileURLWithPath: path)
            if FileManager.default.isExecutableFile(atPath: url.path) {
                return WorkerLaunch(
                    executableURL: url, arguments: bundledArguments,
                    workingDirectory: configuredWorkingDirectory ?? defaultSupportDirectory()
                )
            }
        }

        if let root = developmentProjectRoot(entryFile: isAppleWorker ? "worker/apple_main.py" : "worker/__main__.py") {
            let pythonCandidates = isAppleWorker
                ? [root.appendingPathComponent("worker/.venv/bin/python"), root.appendingPathComponent(".venv/bin/python")]
                : [root.appendingPathComponent(".venv/bin/python"), root.appendingPathComponent("worker/.venv/bin/python")]
            if let python = pythonCandidates.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) {
                let moduleArg = entrypointModule == "worker.entrypoint" ? "worker" : entrypointModule
                return WorkerLaunch(executableURL: python, arguments: ["-m", moduleArg], workingDirectory: root)
            }
        }
        #endif

        let candidates = [
            Bundle.main.resourceURL?.appendingPathComponent("worker/tagtrail-worker"),
            Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/worker/tagtrail-worker"),
            Bundle.main.resourceURL?.appendingPathComponent("worker/TagTrailWorker"),
            Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/worker/TagTrailWorker"),
            Bundle.main.resourceURL?.appendingPathComponent("TagTrailWorker")
        ].compactMap { $0 }
        guard let executable = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) else {
            return nil
        }
        return WorkerLaunch(
            executableURL: executable, arguments: bundledArguments,
            workingDirectory: configuredWorkingDirectory ?? defaultSupportDirectory()
        )
    }

    private static func developmentProjectRoot(entryFile: String = "worker/__main__.py") -> URL? {
        let fileManager = FileManager.default
        var candidates: [URL] = []
        if let root = ProcessInfo.processInfo.environment["TAGTRAIL_PROJECT_ROOT"], !root.isEmpty {
            candidates.append(URL(fileURLWithPath: root, isDirectory: true))
        }
        candidates.append(URL(fileURLWithPath: fileManager.currentDirectoryPath, isDirectory: true))
        candidates.append(Bundle.main.bundleURL.deletingLastPathComponent())
        for candidate in candidates {
            var directory = candidate.standardizedFileURL
            for _ in 0..<8 {
                let workerEntry = directory.appendingPathComponent(entryFile)
                if fileManager.fileExists(atPath: workerEntry.path) { return directory }
                let parent = directory.deletingLastPathComponent()
                if parent.path == directory.path { break }
                directory = parent
            }
        }
        return nil
    }

    private static func defaultSupportDirectory() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/TagTrail", isDirectory: true)
    }
}

private final class OwnedProcess: @unchecked Sendable {
    private let process: Process
    private let lock = NSLock()
    private var exited = false
    private var terminationRequested = false
    private var killScheduled = false

    init(_ process: Process) {
        self.process = process
        process.terminationHandler = { [weak self] _ in
            self?.markExited()
        }
    }

    var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !exited && process.isRunning
    }

    func markExited() {
        lock.lock()
        exited = true
        lock.unlock()
    }

    func terminate() {
        let shouldKillLater: Bool
        lock.lock()
        guard !exited, process.isRunning else {
            exited = true
            lock.unlock()
            return
        }
        if !terminationRequested {
            terminationRequested = true
            process.terminate()
        }
        shouldKillLater = !killScheduled
        if shouldKillLater { killScheduled = true }
        lock.unlock()
        guard shouldKillLater else { return }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            defer { self.lock.unlock() }
            guard !self.exited, self.process.isRunning else {
                self.exited = true
                return
            }
            let pid = self.process.processIdentifier
            guard pid > 0 else { return }
            _ = Darwin.kill(pid, SIGKILL)
        }
    }
}

private final class PipeStopSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var triggered = false
    let readFD: Int32
    private var writeFD: Int32

    init() {
        var fds: [Int32] = [-1, -1]
        if Darwin.pipe(&fds) == 0 {
            readFD = fds[0]
            writeFD = fds[1]
            let flags = fcntl(writeFD, F_GETFL)
            if flags >= 0 { _ = fcntl(writeFD, F_SETFL, flags | O_NONBLOCK) }
        } else {
            readFD = -1
            writeFD = -1
        }
    }

    var isTriggered: Bool {
        lock.lock()
        defer { lock.unlock() }
        return triggered
    }

    func trigger() {
        lock.lock()
        if triggered {
            lock.unlock()
            return
        }
        triggered = true
        let fd = writeFD
        writeFD = -1
        lock.unlock()
        if fd >= 0 {
            var byte: UInt8 = 1
            _ = Darwin.write(fd, &byte, 1)
            _ = Darwin.close(fd)
        }
    }

    deinit {
        if writeFD >= 0 { _ = Darwin.close(writeFD) }
        if readFD >= 0 { _ = Darwin.close(readFD) }
    }
}

private final class AtomicFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = false
    var value: Bool { lock.lock(); defer { lock.unlock() }; return storage }
    func set() { lock.lock(); storage = true; lock.unlock() }
}

private final class LockedData: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = Data()
    var data: Data { lock.lock(); defer { lock.unlock() }; return storage }
    func append(_ value: Data, limit: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard storage.count + value.count <= limit else { return false }
        storage.append(value)
        return true
    }
}

private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = 0
    func add(_ value: Int, limit: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        storage += value
        return storage <= limit
    }
}

private final class LockedFailure: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Error?
    var value: Error? { lock.lock(); defer { lock.unlock() }; return storage }
    func set(_ error: Error) { lock.lock(); storage = error; lock.unlock() }
}

private extension ProviderFailure {
    static func fromWorkerCode(_ code: String?, retryAfterMS: Int64? = nil) -> ProviderFailure {
        switch code {
        case "authentication_required", "authentication-required": .authenticationRequired
        case "credentials_locked", "credentials-locked": .credentialsLocked
        case "unsupported_device", "unsupported-device": .unsupportedDevice
        case "rate_limited", "rate-limited":
            .rateLimited(until: retryAfterMS.map { Date().addingTimeInterval(max(0, Double($0) / 1000)) })
        case "network_unavailable", "network-unavailable": .networkUnavailable
        case "timeout": .timeout
        case "decryption_error", "decryption-error": .decryptionError
        case "protocol_error", "protocol-error": .protocolError
        default: .internalError
        }
    }
}
