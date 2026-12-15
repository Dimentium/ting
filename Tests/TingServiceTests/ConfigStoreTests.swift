import XCTest
import TingCore
@testable import Ting

/// Every test uses its own temporary folder; the real `~/.config/ting` is never touched.
@MainActor
final class ConfigStoreTests: XCTestCase {
    private func temporaryFolder() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ting-config-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory.resolvingSymlinksInPath()
    }

    private func isSymlink(_ url: URL) -> Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil
    }

    func testWriteKeepsARelativeSymlinkAndUpdatesItsTarget() throws {
        let root = try temporaryFolder()
        let dotfiles = root.appendingPathComponent("dotfiles/ting")
        let config = root.appendingPathComponent("config/ting")
        try FileManager.default.createDirectory(at: dotfiles, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        let target = dotfiles.appendingPathComponent("config.json")
        try ConfigCodec.encode(.sample).write(to: target)
        let link = config.appendingPathComponent("config.json")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "../../dotfiles/ting/config.json")

        let store = ConfigStore(url: link)
        var changed = try store.load().get()
        changed.showDelay = 1.5
        try store.write(changed)

        XCTAssertTrue(isSymlink(link))
        XCTAssertEqual(try ConfigCodec.decode(Data(contentsOf: target)).showDelay, 1.5)
    }

    /// `..` in a relative link counts from the link's real folder, as the kernel resolves it, not
    /// from the path that reached the link through a symlinked folder.
    func testWriteResolvesARelativeSymlinkFromItsRealFolder() throws {
        let root = try temporaryFolder()
        let target = root.appendingPathComponent("dotfiles/ting/config.json")
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try ConfigCodec.encode(.sample).write(to: target)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("linked/ting"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("home"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent("home/.config").path,
                                                   withDestinationPath: "../linked")
        let link = root.appendingPathComponent("home/.config/ting/config.json")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "../../dotfiles/ting/config.json")

        let store = ConfigStore(url: link)
        var changed = try store.load().get()
        changed.showDelay = 1.5
        try store.write(changed)

        XCTAssertTrue(isSymlink(link))
        XCTAssertEqual(try ConfigCodec.decode(Data(contentsOf: target)).showDelay, 1.5)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("home/dotfiles").path))
    }

    /// A dangling relative link with `..` in a symlinked folder: the target does not exist yet, so
    /// `..` must still count from the real folder, as the kernel creates the file through the link.
    func testWriteThroughADanglingRelativeSymlinkInASymlinkedFolderCreatesTheKernelsTarget() throws {
        let root = try temporaryFolder()
        try FileManager.default.createDirectory(at: root.appendingPathComponent("linked/ting"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("dotfiles/ting"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("home"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent("home/.config").path,
                                                   withDestinationPath: "../linked")
        let link = root.appendingPathComponent("home/.config/ting/config.json")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "../../dotfiles/ting/config.json")
        let target = root.appendingPathComponent("dotfiles/ting/config.json")
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))

        // The kernel's answer: open(2) with O_CREAT through the link, then the real path of what it made.
        let probe = open(link.path, O_WRONLY | O_CREAT, 0o600)
        XCTAssertGreaterThanOrEqual(probe, 0)
        close(probe)
        let kernelTarget = link.resolvingSymlinksInPath()
        try FileManager.default.removeItem(at: kernelTarget)
        XCTAssertEqual(kernelTarget.path, target.path)

        XCTAssertEqual(try ConfigStore.writeTarget(for: link).path, target.path)
        let store = ConfigStore(url: link)
        guard case .failure(.missing) = store.load() else { return XCTFail("a dangling link is a missing config") }
        try store.write(.sample)

        XCTAssertTrue(isSymlink(link))
        XCTAssertNoThrow(try ConfigCodec.decode(Data(contentsOf: target)))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("home/dotfiles").path))
        guard case .success = store.load() else { return XCTFail("the saved config loads through the link") }
    }

    func testWriteFollowsAChainOfAbsoluteSymlinks() throws {
        let root = try temporaryFolder()
        let target = root.appendingPathComponent("real.json")
        let middle = root.appendingPathComponent("middle.json")
        let link = root.appendingPathComponent("config.json")
        try ConfigCodec.encode(.sample).write(to: target)
        try FileManager.default.createSymbolicLink(atPath: middle.path, withDestinationPath: target.path)
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: middle.path)

        XCTAssertEqual(try ConfigStore.writeTarget(for: link), target)
        try ConfigStore(url: link).write(.sample)

        XCTAssertTrue(isSymlink(link))
        XCTAssertTrue(isSymlink(middle))
        XCTAssertFalse(isSymlink(target))
    }

    func testWriteThroughADanglingSymlinkCreatesItsTarget() throws {
        let root = try temporaryFolder()
        let target = root.appendingPathComponent("dotfiles/config.json")
        let link = root.appendingPathComponent("config.json")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "dotfiles/config.json")

        let store = ConfigStore(url: link)
        guard case .failure(.missing) = store.load() else { return XCTFail("a dangling link is a missing config") }
        try store.write(.sample)

        XCTAssertTrue(isSymlink(link))
        XCTAssertNoThrow(try ConfigCodec.decode(Data(contentsOf: target)))
    }

    func testWriteToAPlainFileReplacesIt() throws {
        let url = try temporaryFolder().appendingPathComponent("config.json")
        XCTAssertEqual(try ConfigStore.writeTarget(for: url), url)
        try ConfigStore(url: url).write(.sample)
        XCTAssertFalse(isSymlink(url))
        XCTAssertNoThrow(try ConfigCodec.decode(Data(contentsOf: url)))
    }

    func testWriteRefusesASymlinkLoopAndLeavesItAlone() throws {
        let root = try temporaryFolder()
        let link = root.appendingPathComponent("config.json")
        let other = root.appendingPathComponent("other.json")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "other.json")
        try FileManager.default.createSymbolicLink(atPath: other.path, withDestinationPath: "config.json")

        XCTAssertThrowsError(try ConfigStore(url: link).write(.sample))
        XCTAssertTrue(isSymlink(link))
        XCTAssertTrue(isSymlink(other))
    }
}
