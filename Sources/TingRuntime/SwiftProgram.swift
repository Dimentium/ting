import BobukCore
import CryptoKit
import Darwin
import Foundation
import TingCore

/// Compile only at execution time, after the caller's normal approval checks.
/// No template expansion, runtime arguments or user-supplied flags reach swiftc.
package enum SwiftProgram {
    package enum Failure: LocalizedError {
        case missingTools, timeout, compiler(String), invalidCache

        package var errorDescription: String? {
            switch self {
            case .missingTools: "Swift needs Xcode or Command Line Tools. Run xcode-select --install in Terminal."
            case .timeout: "Swift compilation timed out."
            case .compiler(let text): text
            case .invalidCache: "Unsafe Swift cache permissions or invalid executable."
            }
        }
    }

    private static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // Validate the open descriptor before reading any cache data. In particular,
    // a damaged cache entry must not block a worker waiting for a pipe writer.
    private static func cachedFile(_ url: URL, executable: Bool = false) throws -> FileHandle? {
        try SafeFile.check(url)
        let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else {
            if errno == ENOENT { return nil }
            throw Failure.invalidCache
        }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == geteuid(), info.st_mode & 0o077 == 0,
              info.st_nlink == 1 else { throw Failure.invalidCache }
        if executable && info.st_mode & S_IXUSR == 0 { return nil }
        return file
    }

    private static func checksum(_ file: FileHandle) throws -> Data {
        var digest = SHA256()
        while let chunk = try file.read(upToCount: 256 * 1024), !chunk.isEmpty {
            try Task.checkCancellation()
            digest.update(data: chunk)
        }
        return Data(digest.finalize().map { String(format: "%02x", $0) }.joined().utf8)
    }

    private static func cacheRoot() throws -> URL {
        let base = try FileManager.default.url(for: .cachesDirectory, in: .userDomainMask,
                                               appropriateFor: nil, create: true)
        return base.appendingPathComponent("io.bobuk.ting/swift-v1", isDirectory: true)
    }

    private static func privateDirectory(_ url: URL) throws {
        // FileManager can create with 0755 and chmod afterwards. A competing
        // compiler must never observe that intermediate mode.
        try SafeFile.check(url)
        if mkdir(url.path, 0o700) != 0 && errno != EEXIST {
            guard errno == ENOENT else { throw Failure.invalidCache }
            try SafeFile.prepareDirectory(url.deletingLastPathComponent())
            guard mkdir(url.path, 0o700) == 0 || errno == EEXIST else { throw Failure.invalidCache }
        }
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else {
            throw Failure.invalidCache
        }
    }

    package static func compile(_ code: String, timeout: TimeInterval, appID: String? = nil, cache: URL? = nil,
                                inheritSession: Bool = false,
                                toolsInstalled: @Sendable () async -> Bool = { await MicroAppRunner.hasCommandLineTools() }) async throws -> URL {
        let deadline = Date().addingTimeInterval(timeout)
        func remaining() throws -> TimeInterval {
            try Task.checkCancellation()
            let left = deadline.timeIntervalSinceNow
            guard left > 0 else { throw Failure.timeout }
            return left
        }
        let root = try cache ?? cacheRoot()
        try privateDirectory(root)
        #if arch(arm64)
        let arch = "arm64"
        #else
        let arch = "x86_64"
        #endif
        let platform = ProcessInfo.processInfo.operatingSystemVersionString
        let key = hash(Data("\(platform)\n\(arch)\n\(code)".utf8))
        let directory = root.appendingPathComponent(key)
        try privateDirectory(directory)
        let binary = directory.appendingPathComponent("ting-swift")
        let executable: URL
        if let appID {
            guard MicroAppChecker.isKebabCase(appID) else { throw Failure.invalidCache }
            // Leave room for the prefix and keep unusually long IDs distinct within NAME_MAX.
            let name = appID.count <= 244 ? appID : String(appID.prefix(227)) + "-" + String(hash(Data(appID.utf8)).prefix(16))
            executable = directory.appendingPathComponent("ting-swift-" + name)
        } else {
            executable = binary
        }
        let digest = directory.appendingPathComponent("sha256")
        let lock: FileHandle
        while true {
            _ = try remaining()
            do {
                lock = try microAppLock(at: directory.appendingPathComponent("build.lock"))
                break
            } catch SafeFileError.locked {
                try await Task.sleep(nanoseconds: 100_000_000)
            }
        }
        defer { try? lock.close() }
        let expected = try cachedFile(digest)?.read(upToCount: 65)
        func valid(_ file: URL) throws -> Bool {
            guard let input = try cachedFile(file, executable: true),
                  let expected, expected.count == 64 else { return false }
            let actual = try checksum(input)
            _ = try remaining()
            return expected == actual
        }
        // Keep a single compilation per source. Each caller gets a named copy
        // (a clone on APFS) so the kernel reports the micro-app ID in ps.
        func namedCopy() throws -> URL {
            guard executable != binary else { return binary }
            let copy = directory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: copy) }
            try FileManager.default.copyItem(at: binary, to: copy)
            guard rename(copy.path, executable.path) == 0 else { throw Failure.invalidCache }
            return executable
        }
        if try valid(executable) { return executable }
        if executable != binary, try valid(binary) { return try namedCopy() }

        guard await toolsInstalled() else {
            try Task.checkCancellation()
            throw Failure.missingTools
        }
        let staging = directory.appendingPathComponent(UUID().uuidString)
        try privateDirectory(staging)
        defer { try? FileManager.default.removeItem(at: staging) }
        let source = staging.appendingPathComponent("main.swift")
        let built = staging.appendingPathComponent("ting-swift")
        try SafeFile.write(Data(code.utf8), to: source)
        var request = ChildProcessRequest(executable: "/usr/bin/swiftc",
            arguments: ["-O", "-module-name", "TingMicro", "main.swift", "-o", built.path],
            environment: ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": NSHomeDirectory(),
                          "TMPDIR": NSTemporaryDirectory(), "LANG": "en_US.UTF-8"],
            workingDirectory: staging.path, timeLimit: try remaining(), outputLimit: 65536)
        request.inheritSession = inheritSession
        let result = await ChildProcess.run(request)
        switch result.end {
        case .cancelled: throw CancellationError()
        case .timedOut: throw Failure.timeout
        case .notStarted: throw Failure.missingTools
        case .exited(0): break
        case .exited(let status):
            throw Failure.compiler("swiftc exited with \(status)\n" + String(decoding: result.stderr, as: UTF8.self))
        }
        _ = try remaining()
        let builtDigest = try checksum(FileHandle(forReadingFrom: built))
        guard chmod(built.path, 0o500) == 0, rename(built.path, binary.path) == 0 else {
            throw Failure.invalidCache
        }
        try SafeFile.write(builtDigest, to: digest)
        return try namedCopy()
    }
}
