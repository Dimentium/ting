import Foundation
import TingCore
import TingWidga

private func report(_ message: String) {
    FileHandle.standardError.write(Data((message + "\n").utf8))
}

private func usage() -> Never {
    report("usage: ting-widgets check [--micro-dir DIR] [--max-timeout SECONDS] FILE.yaml [more files]")
    report("       ting-widgets check --folder WIDGETS [--micro-dir MICRO] [--max-timeout SECONDS]")
    exit(2)
}

var args = CommandLine.arguments.dropFirst()
let command = args.popFirst()
if command == "resident" {
    guard let pid = args.popFirst().flatMap(Int32.init), pid > 1, pid == getppid(),
          let widgets = args.popFirst(), let micro = args.popFirst(),
          let limit = args.popFirst().flatMap(Int.init), (1...86400).contains(limit),
          let disabled = args.popFirst(), let approvals = args.popFirst(), let suppressed = args.popFirst(), args.count <= 1 else { usage() }
    let hidden = Set((args.first ?? "").split(separator: ",").map(String.init))
    let disabledIDs = Set(disabled.split(separator: ",").map(String.init))
    let suppressedFailureIDs = Set(suppressed.split(separator: ",").map(String.init))
    MainActor.assumeIsolated {
        WidgetApproval.run(parent: pid, widgets: URL(fileURLWithPath: widgets, isDirectory: true),
                           micro: URL(fileURLWithPath: micro, isDirectory: true), maxTimeout: limit,
                           disabledIDs: disabledIDs, suppressedFailureIDs: suppressedFailureIDs,
                           hidden: hidden, approvals: URL(fileURLWithPath: approvals))
    }
    exit(0)
}
guard command == "check" else { usage() }
func argument(_ flag: String) -> URL? {
    guard args.first == flag else { return nil }
    args = args.dropFirst()
    guard let path = args.popFirst(), !path.hasPrefix("-") else { usage() }
    return URL(fileURLWithPath: path, isDirectory: true)
}

let folder = argument("--folder")
let micro = argument("--micro-dir")
var maxTimeout = MicroAppsSettings.defaultMaxTimeout
if args.first == "--max-timeout" {
    args = args.dropFirst()
    guard let seconds = args.popFirst().flatMap(Int.init),
          MicroAppsSettings.maxTimeoutRange.contains(seconds) else { usage() }
    maxTimeout = seconds
}
guard folder != nil ? args.isEmpty : !args.isEmpty && args.allSatisfy({ !$0.hasPrefix("-") && $0.hasSuffix(".yaml") }) else {
    usage()
}

let apps: [String: MicroApp]?
do {
    apps = try micro.map { try WidgetSession.programs(in: $0, maxTimeout: maxTimeout).mapValues(\.app) }
} catch {
    report("\(micro?.path ?? "micro"): \(error)")
    exit(2)
}
let microIDs = apps.map { Set($0.keys) }

if let folder {
    let catalog = WidgetCatalog.load(folder: folder, microIDs: microIDs)
    var status: Int32 = 0
    for entry in catalog.entries {
        if let issue = entry.issue {
            report("\(entry.file):\(issue.line ?? 1): \(issue.message)")
            status = 1
        } else {
            if let source = entry.definition?.source, let app = apps?[source.micro] {
                do { try source.validate(app) }
                catch {
                    report("\(entry.file): \(error)")
                    status = 1
                    continue
                }
            }
            let placement = entry.isPlaced ? "placed" : "not placed"
            print("\(entry.file): ok · \(entry.id ?? "unknown") · \(placement)")
        }
    }
    if let issue = catalog.stylesIssue {
        report("styles.yaml:\(issue.line ?? 1): \(issue.message)")
        status = 1
    }
    if let issue = catalog.layoutIssue {
        report("layout.yaml:\(issue.line ?? 1): \(issue.message)")
        status = 1
    }
    if let issue = catalog.folderIssue {
        report(issue.message)
        status = 1
    }
    if status == 0 { print("\(catalog.entries.count) widget file(s) checked") }
    exit(status)
}

var ids = Set<String>()
var status: Int32 = 0
for path in args.sorted() {
    do {
        let file = URL(fileURLWithPath: path)
        let widget = try WidgetDefinition.parse(WidgetCatalog.readFile(file), microIDs: microIDs, existingIDs: ids,
                                                styles: .load(in: file.deletingLastPathComponent()))
        if let app = apps?[widget.source.micro] { try widget.source.validate(app) }
        ids.insert(widget.id)
        print("\(path): ok")
    } catch let error as WidgetError {
        report("\(path): \(error)")
        status = max(status, 1)
    } catch let error as YAMLError {
        report("\(path):\(error.line): \(error.message)")
        status = max(status, 1)
    } catch {
        report("\(path): \(error.localizedDescription)")
        status = 2
    }
}
exit(status)
