import Darwin
import Foundation
import TingCore
import TingRuntime
import TingWidga

/// The CLI envelope and a micro-app's stdout are different protocols.
/// An incomplete or oversized record must never become part of the next one.
struct WidgetRecords {
    static let limit = 1_048_576
    private var line = Data()
    private var overflow = false

    mutating func feed(_ chunk: Data, emit: (Result<Data, Error>) -> Void) {
        var start = chunk.startIndex
        while start < chunk.endIndex {
            let end = chunk[start...].firstIndex(of: 10) ?? chunk.endIndex
            if end - start > Self.limit - line.count { overflow = true }
            if !overflow { line.append(chunk[start..<end]) }
            guard end != chunk.endIndex else { return }
            if line.last == 13 { line.removeLast() }
            if overflow || String(data: line, encoding: .utf8) == nil {
                emit(.failure(WidgetError("expected UTF-8 snapshot up to 1 MiB", category: .invalidRecord)))
            } else if !line.isEmpty {
                emit(.success(line))
            }
            line = Data()
            overflow = false
            start = end + 1
        }
    }
}

/// A serial queue owns the child and pipe. There is no timer while stdout is idle.
final class WidgetStreamProcess: @unchecked Sendable {
    typealias Event = Result<Data, Error>
    private let queue = DispatchQueue(label: "io.bobuk.ting.widga.stdout", qos: .utility)
    private var reader: DispatchSourceRead?
    private var process: Process?
    private var group: pid_t?
    private var records = WidgetRecords()
    private let output = AsyncStream<Event>.makeStream(bufferingPolicy: .bufferingNewest(1))
    var events: AsyncStream<Event> { output.stream }

    static let path = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"

    static func python(path: String = path, installed: () async -> Bool = { await MicroAppRunner.hasCommandLineTools() }) async throws -> URL {
        guard let python = MicroAppRunner.find("python3", inPATH: path) else {
            throw WidgetError("missing python3", category: .missingPython)
        }
        if python == "/usr/bin/python3", !(await installed()) {
            throw WidgetError("missing Command Line Tools", category: .missingCommandLineTools)
        }
        return URL(fileURLWithPath: python)
    }

    init(_ app: MicroApp, executable: URL? = nil) {
        queue.async { [self] in
            do { try launch(app, executable: executable) }
            catch {
                let issue = error as? WidgetError ?? WidgetError("could not launch stream", category: .launchFailed)
                output.continuation.yield(.failure(issue))
                output.continuation.finish()
            }
        }
    }

    private func launch(_ app: MicroApp, executable: URL?) throws {
        let child = Process()
        guard app.steps.count == 1, let step = app.steps.first else { throw WidgetError("expected one step") }
        switch step.action {
        case .command(let code):
            child.executableURL = URL(fileURLWithPath: "/bin/sh")
            child.arguments = ["-c", code]
        case .swift:
            guard let executable else { throw WidgetError("Swift compilation failed", category: .swiftBuildFailed) }
            child.executableURL = executable
        case .python(let code):
            guard let python = executable else { throw WidgetError("missing python3", category: .missingPython) }
            child.executableURL = python
            child.arguments = ["-I", "-u", "-c", code]
        default: throw WidgetError("unsupported stream program")
        }
        let pipe = Pipe()
        child.environment = ["PATH": Self.path, "HOME": NSHomeDirectory(), "LANG": "en_US.UTF-8"]
        child.standardInput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice
        child.standardOutput = pipe
        let handle = pipe.fileHandleForReading
        let fd = handle.fileDescriptor
        guard fcntl(fd, F_SETFL, O_NONBLOCK) != -1 else {
            throw WidgetError("could not configure stream pipe", category: .launchFailed)
        }
        child.terminationHandler = { [weak self] _ in
            self?.queue.async { [weak self] in
                guard let self, self.reader != nil else { return }
                // A descendant may keep writing after the producer exits.
                // Drain buffered final records without waiting for EOF.
                var remaining = WidgetRecords.limit + 2
                while remaining > 0 {
                    let count = self.readChunk(fd, limit: min(remaining, 65536))
                    guard count > 0 else { break }
                    remaining -= count
                }
                self.finish()
            }
        }
        try child.run()
        process = child
        let pid = child.processIdentifier
        if getpgid(pid) == pid { group = pid }
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        reader = source
        source.setCancelHandler { try? handle.close() }
        source.setEventHandler { [weak self] in
            guard let self else { return }
            if readChunk(fd, limit: 65536) == 0 { finish() }
        }
        source.resume()
    }

    private func readChunk(_ fd: Int32, limit: Int) -> Int {
        var buffer = [UInt8](repeating: 0, count: limit)
        var count: Int
        repeat { count = read(fd, &buffer, limit) } while count < 0 && errno == EINTR
        if count < 0 && errno == EAGAIN { return -1 }
        guard count > 0 else { return 0 }
        records.feed(Data(buffer.prefix(count))) { self.output.continuation.yield($0) }
        return count
    }

    private func finish() {
        reader?.cancel()
        reader = nil
        if let group {
            // The resident can exit immediately on parent EOF. Kill the owned group
            // synchronously so grandchildren cannot survive a settings toggle.
            killpg(group, SIGKILL)
            self.group = nil
        } else if let process, process.isRunning {
            process.terminate()
        }
        process = nil
        output.continuation.finish()
    }

    func stop() async {
        await withCheckedContinuation { done in
            queue.async { [self] in
                finish()
                done.resume()
            }
        }
    }
    func shutdown() { queue.sync { finish() } }
}
