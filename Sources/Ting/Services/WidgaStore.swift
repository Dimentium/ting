import AppKit
import BobukSystem
import Foundation
import TingCore
import TingWidga

/// Resolves and watches the user's Widga catalog. It never executes a micro-app.
@MainActor final class WidgaStore {
    let folderURL: URL
    private(set) var catalog: WidgetCatalog?
    private struct DirectoryID: Equatable {
        let device: dev_t
        let inode: ino_t

        init?(_ url: URL) {
            var info = stat()
            guard stat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }
            device = info.st_dev
            inode = info.st_ino
        }
    }

    private var directoryID: DirectoryID?
    private var parentWatcher: FileWatcher?
    private var folderWatcher: FileWatcher?
    private var linkWatchers: [URL: FileWatcher] = [:]
    private(set) var pendingReload: Task<Void, Never>?
    private var microFolderIssue: String?
    private var microIDs: Set<String> = []
    private var onChange: ((WidgetCatalog) -> Void)?

    init(configURL: URL, environment: [String: String] = ProcessInfo.processInfo.environment) {
        folderURL = Self.folderURL(configURL: configURL, environment: environment)
    }

    nonisolated static func folderURL(configURL: URL, environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let override = environment["TING_CONFIG"], !override.isEmpty {
            return configURL.appendingPathExtension("widgets")
        }
        return configURL.deletingLastPathComponent().appendingPathComponent("widgets", isDirectory: true)
    }

    var displayPath: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return folderURL.path.hasPrefix(home + "/") ? "~" + folderURL.path.dropFirst(home.count) : folderURL.path
    }

    func watch(microIDs: Set<String>, microFolderIssue: String? = nil, onChange: @escaping (WidgetCatalog) -> Void) {
        self.microIDs = microIDs
        self.microFolderIssue = microFolderIssue
        // An explicit refresh must reach the resident even for identical YAML
        // (e.g. a micro-app changed without changing its ID).
        catalog = nil
        self.onChange = onChange
        if parentWatcher == nil {
            parentWatcher = FileWatcher(url: folderURL) { [weak self] in
                guard let self, self.updateFolderWatcher() else { return }
                self.scheduleReload()
            }
        }
        _ = updateFolderWatcher()
        scheduleReload()
    }

    enum Refresh { case catalog, resident, none }

    /// Widget validation depends on available IDs. Only placed blocks also
    /// depend on the program bytes (including referenced libraries).
    func refreshNeeded(from previous: MicroAppCatalog, to current: MicroAppCatalog) -> Refresh {
        guard let catalog, current.folderIssue?.message == microFolderIssue, Set(current.apps.map(\.id)) == microIDs else { return .catalog }
        let used = Set(catalog.entries.compactMap { entry -> String? in
            guard entry.isPlaced, let source = entry.definition?.source, source.system == nil else { return nil }
            return source.micro
        })
        guard !used.isEmpty else { return .none }
        func hashes(_ apps: MicroAppCatalog) -> [String: String] {
            var result: [String: String] = [:]
            for entry in apps.entries {
                if let id = entry.app?.id, used.contains(id) { result[id] = entry.contentHash }
            }
            return result
        }
        return hashes(previous) == hashes(current) ? .none : .resident
    }

    func stopWatching() {
        pendingReload?.cancel()
        pendingReload = nil
        catalog = nil
        parentWatcher?.stop()
        folderWatcher?.stop()
        parentWatcher = nil
        folderWatcher = nil
        linkWatchers.values.forEach { $0.stop() }
        linkWatchers.removeAll()
        directoryID = nil
        onChange = nil
    }

    func ensureFolder() -> String? {
        do {
            try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        } catch {
            return "Cannot create \(displayPath): \(error.localizedDescription)"
        }
        return nil
    }

    func openFolder() -> String? {
        if let error = ensureFolder() { return error }
        return NSWorkspace.shared.open(folderURL) ? nil : "Cannot open \(displayPath) in Finder."
    }

    // FileWatcher already coalesces saves and refreshes file descriptors.
    // Replace the directory watch only when the folder itself changes.
    private func updateFolderWatcher() -> Bool {
        let next = DirectoryID(folderURL)
        guard next != directoryID else { return false }
        directoryID = next
        folderWatcher?.stop()
        folderWatcher = next == nil ? nil : FileWatcher(folder: folderURL) { [weak self] in
            self?.scheduleReload()
        }
        return true
    }

    private func scheduleReload() {
        pendingReload?.cancel()
        pendingReload = Task { [weak self, folderURL, microIDs, microFolderIssue] in
            guard !Task.isCancelled else { return }
            let updated = await Task.detached(priority: .utility) {
                WidgetCatalog.load(folder: folderURL) { id in
                    if let microFolderIssue { throw YAMLError(line: 1, message: microFolderIssue) }
                    return microIDs.contains(id)
                }
            }.value
            guard let self, !Task.isCancelled else { return }
            pendingReload = nil
            // The folder watcher skips symlinks. Watch each distinct target across atomic saves.
            for url in linkWatchers.keys where !updated.linkTargets.contains(url) {
                linkWatchers.removeValue(forKey: url)?.stop()
            }
            for url in updated.linkTargets where linkWatchers[url] == nil {
                linkWatchers[url] = FileWatcher(url: url) { [weak self] in self?.scheduleReload() }
            }
            guard updated != catalog else { return }
            catalog = updated
            onChange?(updated)
        }
    }
}
