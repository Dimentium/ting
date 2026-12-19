import Darwin
import Foundation
import TingCore

/// A tolerant view of the user's widget folder. One malformed file does not hide its valid peers.
public struct WidgetCatalog: Equatable, Sendable {
    public struct Issue: Equatable, Sendable {
        public let line: Int?
        public let message: String
    }

    public struct Entry: Equatable, Sendable {
        public let file: String
        public let definition: WidgetDefinition?
        public let issue: Issue?

        public var id: String? { definition?.id }
        public var isValid: Bool { definition != nil }
        public let owners: [String]
        public var isPlaced: Bool { !owners.isEmpty }
    }

    public let folder: URL
    package private(set) var linkTargets: Set<URL> = []
    public let entries: [Entry]
    public let layout: WidgetLayout?
    public private(set) var layoutYAML: String? = nil
    public private(set) var stylesIssue: Issue? = nil
    public let folderIssue: Issue?
    public let layoutIssue: Issue?

    public var validDefinitions: [WidgetDefinition] { entries.compactMap(\.definition) }
    public var issues: [Issue] {
        [folderIssue, stylesIssue, layoutIssue].compactMap { $0 } + entries.compactMap(\.issue)
    }

    public static func load(folder: URL, microIDs: Set<String>? = nil) -> Self {
        load(folder: folder, hasMicroApp: { microIDs?.contains($0) ?? true })
    }

    package static func load(folder: URL, hasMicroApp: (String) throws -> Bool) -> Self {
        let fileManager = FileManager.default
        let contents: [URL]
        do {
            contents = try fileManager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                                                           options: .skipsHiddenFiles)
        } catch {
            let issue = Issue(line: nil, message: "Cannot open widget folder \(folder.path): \(error.localizedDescription)")
            return Self(folder: folder, entries: [], layout: nil, folderIssue: issue, layoutIssue: nil)
        }
        var targets = Set<URL>()
        let files = contents.filter { file in
            guard file.pathExtension == "yaml",
                  let info = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { return false }
            if info.isSymbolicLink == true {
                // readFile checks the opened target, including after a concurrent replacement.
                targets.insert(file.resolvingSymlinksInPath())
            } else if info.isRegularFile != true { return false }
            return file.lastPathComponent != "layout.yaml" && file.lastPathComponent != "styles.yaml"
        }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }

        var styles = WidgetStyles()
        var stylesIssue: Issue?
        do { styles = try WidgetStyles.load(in: folder) }
        catch let issue as YAMLError { stylesIssue = Issue(line: issue.line, message: issue.message) }
        catch { stylesIssue = Issue(line: nil, message: error.localizedDescription) }
        var ids = Set<String>()
        var brokenIDs = Set<String>()
        var parsed: [(String, WidgetDefinition?, Issue?)] = []
        for file in files {
            var source = ""
            do {
                source = try readFile(file)
                let definition = try WidgetDefinition.parse(source, hasMicroApp: hasMicroApp, existingIDs: ids,
                                                            styles: styles)
                ids.insert(definition.id)
                parsed.append((file.lastPathComponent, definition, nil))
                continue
            } catch let error as YAMLError {
                parsed.append((file.lastPathComponent, nil, Issue(line: error.line, message: error.message)))
            } catch {
                parsed.append((file.lastPathComponent, nil, Issue(line: nil, message: error.localizedDescription)))
            }
            // Only a matching broken block can leave its peers running. Fall
            // back to the file stem when the document has no readable ID.
            if case .mapping(let fields, _) = try? YAMLSubset.parse(source),
               case .scalar(let id) = fields.first(where: { $0.key == "id" })?.value {
                brokenIDs.insert(id.value)
            } else {
                brokenIDs.insert(file.deletingPathExtension().lastPathComponent)
            }
        }

        let layoutURL = folder.appendingPathComponent("layout.yaml")
        var owners: [String: [String]] = [:]
        var layout: WidgetLayout?
        var layoutYAML: String?
        var layoutIssue: Issue?
        if fileManager.fileExists(atPath: layoutURL.path) {
            do {
                let yaml = try readFile(layoutURL)
                let parsedLayout = try WidgetLayout.parse(yaml, blockIDs: ids.union(brokenIDs))
                layoutYAML = yaml
                layout = parsedLayout
                owners = parsedLayout.ownersByBlock
                let missing = owners.keys.filter { !ids.contains($0) }.sorted()
                if !missing.isEmpty {
                    layoutIssue = Issue(line: nil, message: "Invalid block IDs: " + missing.joined(separator: ", "))
                }
            } catch let error as YAMLError {
                layoutIssue = Issue(line: error.line, message: error.message)
            } catch {
                layoutIssue = Issue(line: nil, message: error.localizedDescription)
            }
        }
        let entries = parsed.map { file, definition, issue in
            Entry(file: file, definition: definition, issue: issue, owners: definition.flatMap { owners[$0.id] } ?? [])
        }
        return Self(folder: folder, linkTargets: targets, entries: entries, layout: layout, layoutYAML: layoutYAML,
                    stylesIssue: stylesIssue, folderIssue: nil, layoutIssue: layoutIssue)
    }

    package static func readFile(_ url: URL) throws -> String {
        // Preserve dotfile symlinks, but check the opened target before reading.
        let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            throw YAMLError(line: 1, message: "Expected a regular YAML file")
        }
        let limit = MicroAppChecker.maxFileSize
        var data = Data()
        while let chunk = try handle.read(upToCount: limit + 1 - data.count), !chunk.isEmpty {
            data.append(chunk)
            guard data.count <= limit else { throw YAMLError(line: 1, message: MicroAppChecker.tooLargeMessage) }
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw YAMLError(line: 1, message: MicroAppChecker.notUTF8Message)
        }
        return text
    }
}
