import Darwin
import Foundation
import TingCore

/// Shared discovery and hashing for Ting, the Widga resident and its offline checker.
package enum MicroAppFiles {
    package static func readFiles(in folderURL: URL, libraries: MicroAppLibraries, maxTimeLimit: Int) throws
        -> [(file: String, result: Result<MicroApp, MicroAppFailure>, hash: String)] {
        let manager = FileManager.default
        let names = try manager.contentsOfDirectory(atPath: folderURL.path)
        return names.filter(Self.isMicroAppFile).compactMap { name in
            let url = folderURL.appendingPathComponent(name)
            func failure(_ message: String, hash: String = "") -> (String, Result<MicroApp, MicroAppFailure>, String) {
                (name, .failure(MicroAppFailure(issues: [MicroAppIssue(file: name, line: 1, message: message)])), hash)
            }
            // Follow symlinks used by dotfile managers, but check the open
            // descriptor before reading. A pipe must never block catalog loading.
            let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
            guard fd >= 0 else { return errno == ENOENT ? nil : failure(String(cString: strerror(errno))) }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? handle.close() }
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
            let limit = MicroAppChecker.maxFileSize
            guard info.st_size <= limit else { return failure(MicroAppChecker.tooLargeMessage) }
            do {
                var data = Data()
                while let chunk = try handle.read(upToCount: limit + 1 - data.count), !chunk.isEmpty {
                    data.append(chunk)
                    guard data.count <= limit else { return failure(MicroAppChecker.tooLargeMessage) }
                }
                // The hash is of exactly the bytes that were checked, so an approval covers what runs.
                let hash = MicroAppApprovals.hash(data)
                guard let text = String(data: data, encoding: .utf8) else { return failure(MicroAppChecker.notUTF8Message, hash: hash) }
                return (name, MicroAppChecker.check(text, fileName: name, libraries: libraries, maxTimeLimit: maxTimeLimit), hash)
            } catch {
                return failure("cannot read the file: \(error.localizedDescription)")
            }
        }
    }

    package static func isMicroAppFile(_ name: String) -> Bool {
        !name.hasPrefix(".") && name.hasSuffix("." + MicroAppChecker.fileExtension)
    }
}
