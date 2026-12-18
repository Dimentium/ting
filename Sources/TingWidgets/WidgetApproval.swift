import AppKit
import BobukSystem
import TingCore
import TingWidga

enum WidgetApproval {
    static func blockedWidgets(in session: WidgetSession, at url: URL) -> Set<String> {
        guard session.entries.contains(where: { $0.live != nil }) else { return [] }
        let grants = (try? Data(contentsOf: url)).map(MicroAppApprovals.decode) ?? MicroAppApprovals()
        return Set(session.entries.compactMap { entry in
            guard entry.live != nil else { return nil }
            let source = entry.source
            return grants.isApproved(id: source.micro, hash: entry.approvalHash) ? nil : entry.id
        })
    }

    @MainActor static func run(parent: pid_t, widgets: URL, micro: URL, maxTimeout: Int,
                               disabledIDs: Set<String> = [], suppressedFailureIDs: Set<String> = [],
                               hidden: Set<String> = [], approvals: URL) {
        // Foundation launches Process as a group leader. Leave that group before
        // setsid so Ting can identify this session even after a hard crash.
        guard parent == getppid(), setpgid(0, getpgid(parent)) == 0, setsid() == getpid() else {
            NSLog("Could not isolate Widga session")
            exit(1)
        }
        let monitor = DispatchSource.makeProcessSource(identifier: parent, eventMask: .exit, queue: .main)
        monitor.setEventHandler { MainActor.assumeIsolated { NSApp.terminate(nil) } }
        monitor.resume()
        defer { monitor.cancel() }
        guard parent == getppid() else { return }
        _ = NSApplication.shared
        AppActivation.becomeAccessory()
        let session: WidgetSession
        do {
            session = try WidgetSession(folder: widgets, micro: micro, maxTimeout: maxTimeout,
                                        disabledIDs: disabledIDs, suppressedFailureIDs: suppressedFailureIDs)
        } catch {
            NSLog("Could not load widgets: %@", String(describing: error))
            return
        }
        WidgetHost.run(session, hidden: hidden, approvals: approvals, reload: { limit in
            try WidgetSession(folder: widgets, micro: micro, maxTimeout: limit)
        })
    }
}
