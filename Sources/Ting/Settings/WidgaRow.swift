import TingCore
import TingWidga

/// Resolve configuration blockers before consulting the last resident report.
struct WidgaRow {
    enum Status: Equatable {
        case invalid, layoutError, unplaced, unsupported, disabled, off, approval, accessibility, stopped
        case waiting, retrying, visible, hidden, hiddenBySelecta, hiddenByStyle, failed

        var title: String {
            switch self {
            case .invalid: "Invalid YAML"
            case .layoutError: "Layout error"
            case .unplaced: "Not placed"
            case .unsupported: "Unsupported"
            case .disabled: "Disabled"
            case .off: "Widga off"
            case .approval: "Needs approval"
            case .accessibility: "Needs access"
            case .stopped: "Stopped"
            case .waiting: "Waiting for data"
            case .retrying: "Retrying…"
            case .visible: "Visible"
            case .hidden: "Hidden by layout"
            case .hiddenBySelecta: "Hidden by Selecta"
            case .hiddenByStyle: "Hidden by style"
            case .failed: "Update failed"
            }
        }

        var icon: String {
            switch self {
            case .approval, .accessibility: "lock.fill"
            case .visible: "checkmark.circle"
            case .waiting, .retrying: "clock"
            case .hidden, .hiddenBySelecta, .hiddenByStyle: "eye.slash"
            case .invalid, .layoutError, .unsupported, .stopped, .failed: "exclamationmark.triangle.fill"
            default: "minus.circle"
            }
        }

        var warning: Bool {
            switch self {
            case .approval, .accessibility, .invalid, .layoutError, .unsupported, .stopped, .failed: true
            default: false
            }
        }
    }

    private(set) var status: Status = .invalid
    private(set) var detail = ""
    private(set) var micro: MicroAppEntry?
    private(set) var canRetry = false

    @MainActor init(_ entry: WidgetCatalog.Entry, model: AppModel, selection: WidgetLayout.Selection? = nil) {
        guard let widget = entry.definition else {
            detail = entry.issue?.message ?? entry.file
            return
        }
        if let catalog = model.widgaCatalog, catalog.layout == nil, let issue = catalog.layoutIssue {
            status = .layoutError
            detail = "layout.yaml:\(issue.line ?? 1): \(issue.message)"
            return
        }
        guard entry.isPlaced else {
            status = .unplaced
            detail = "Add \(widget.id) to layout.yaml."
            return
        }
        let source = widget.source
        var approved = false
        if source.system == nil {
            guard let candidate = model.microApps.first(where: { $0.app?.id == source.micro }),
                  let app = candidate.app else { detail = "Missing micro-app \(source.micro)"; return }
            do { try source.validate(app) }
            catch { status = .unsupported; detail = String(describing: error); return }
            micro = candidate
            approved = model.isMicroAppApproved(candidate)
        }
        let settings = model.config.widga
        let widgets = model.widgaCatalog?.layout?.widgets ?? []
        let active = selection ?? WidgetLayout.Selection(widgets, disabled: Set(settings.disabled),
                                                          hidden: model.hiddenWidgetIDs)
        if !active.blocks.contains(widget.id) { status = .disabled }
        else if !settings.enabled { status = .off }
        else if micro != nil && !approved { status = .approval }
        else if model.widgaStopped { status = .stopped }
        else {
            let state = model.widgaStates[widget.id] ?? .waiting
            switch state {
            case .needsApproval: status = .approval
            case .waiting: status = .waiting
            case .retrying: status = .retrying
            case .visible: status = .visible
            case .hidden:
                status = active.visible.isDisjoint(with: entry.owners) ? .hiddenBySelecta : .hidden
            case .hiddenByStyle: status = .hiddenByStyle
            case .accessibilityRequired:
                status = .accessibility
                detail = "Choose Allow… under Accessibility to read Dock badges."
                return
            default:
                status = .failed
                detail = state.failureDetail ?? status.title
                canRetry = state.canRetry && !source.isStream && !source.isClock
                return
            }
        }
        switch status {
        case .approval: detail = "Open \(source.micro) in Micro-apps and choose Review…."
        case .stopped: detail = "Widga stopped after repeated failures. Choose Reload to retry."
        case .hiddenByStyle: detail = "The widget is still receiving updates. Check its style and rules."
        case .hiddenBySelecta: detail = "Use Selecta to show the widget again. Its source is still active."
        case .hidden: detail = "Check available space and notch settings in layout.yaml."
        default: detail = status.title
        }
    }
}
