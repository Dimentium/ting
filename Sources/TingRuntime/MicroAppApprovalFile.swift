import BobukCore
import Darwin
import Foundation
import TingCore

/// Ting and Widga share this file. Lock only the read-modify-write, never a user prompt.
public enum MicroAppApprovalFile {
    @discardableResult
    public static func merge(at url: URL, grants: [String: String]) throws -> MicroAppApprovals {
        try update(at: url) { current in
            for (id, hash) in grants { current.approve(id: id, hash: hash) }
        }
    }

    @discardableResult
    public static func revoke(at url: URL, id: String) throws -> MicroAppApprovals {
        try update(at: url) { current in
            current.approvals.removeValue(forKey: id)
        }
    }

    private static func update(at url: URL, _ edit: (inout MicroAppApprovals) -> Void) throws -> MicroAppApprovals {
        try SafeFile.check(url)
        try SafeFile.prepareDirectory(url.deletingLastPathComponent())
        let lock = try microAppLock(at: url.appendingPathExtension("lock"))
        return try withExtendedLifetime(lock) {
            var current: MicroAppApprovals
            do { current = MicroAppApprovals.decode(try Data(contentsOf: url)) }
            catch CocoaError.fileReadNoSuchFile { current = MicroAppApprovals() }
            edit(&current)
            try SafeFile.write(current.encoded(), to: url)
            return current
        }
    }
}

/// Callers prepare the parent directory. Acquire the lock as part of open so
/// a failed attempt never owns (or closes) a descriptor. A successful handle
/// releases the flock on close, including when a task is cancelled.
func microAppLock(at url: URL) throws -> FileHandle {
    try SafeFile.check(url)
    let fd = open(url.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW | O_EXLOCK | O_NONBLOCK, 0o600)
    guard fd >= 0 else {
        if errno == EWOULDBLOCK { throw SafeFileError.locked("Another operation is in progress. Try again.") }
        throw SafeFileError.cannotLock(url.path)
    }
    return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
}
