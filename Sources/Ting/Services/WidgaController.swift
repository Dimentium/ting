import Foundation
import Observation
import TingCore
import TingWidga

/// The settings model owns desired state. The resident owns the active subscriptions.
@MainActor final class WidgaController {
    private(set) lazy var resident = makeResident()
    private let model: AppModel
    private let helper: URL?
    private var applied: WidgaSettings?
    private var editing = false
    private var hidden = Set<String>()
    private var revision: Int?
    private var approvals: MicroAppApprovals?
    private var retry: Task<Void, Never>?
    private var failures: [ContinuousClock.Instant] = []
    private var waitingForStop = false

    init(model: AppModel, helper: URL? = nil) {
        self.model = model
        self.helper = helper
        observe()
    }

    private func observe() {
        withObservationTracking {
            sync()
        } onChange: { [weak self] in
            Task { @MainActor in self?.observe() }
        }
    }

    private func makeResident() -> WidgetResident {
        let resident = WidgetResident()
        resident.badgeIDs = { [weak model] in
            guard let model, model.config.widga.enabled, let catalog = model.widgaCatalog else { return [] }
            let active = WidgetLayout.Selection(catalog.layout?.widgets ?? [], disabled: Set(model.config.widga.disabled))
            return Set(catalog.entries.compactMap { entry in
                guard entry.isPlaced, let widget = entry.definition,
                      active.blocks.contains(widget.id) else { return nil }
                return widget.source.bundleID
            })
        }
        model.retryWidget = { [weak resident] id in resident?.send(.retry(id: id)) }
        resident.onStatus = { [weak model] states in model?.widgaStates = states }
        resident.onExit = { [weak self] intentional in
            guard let self else { return }
            self.model.widgaStates = [:]
            if intentional {
                if self.waitingForStop { self.sync() }
            } else {
                self.recover()
            }
        }
        return resident
    }

    func shutdown() {
        waitingForStop = false
        retry?.cancel()
        if applied != nil { resident.stop() }
    }

    private func recover() {
        guard model.config.widga.enabled else { return }
        let now = ContinuousClock.now
        failures.removeAll { $0.duration(to: now) > .seconds(60) }
        guard failures.count < 3 else {
            model.widgaStopped = true
            NSLog("Widga stopped after repeated failures. Reload Widga to retry.")
            return
        }
        let delay = 1 << failures.count
        failures.append(now)
        retry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            self?.retry = nil
            self?.sync(retrying: true)
        }
    }

    private func restartWithCurrentSettings() {
        waitingForStop = true
        applied = nil
        resident.stop()
    }

    private func sync(retrying: Bool = false) {
        let settings = model.config.widga
        waitingForStop = false
        guard model.hasActiveWidgaBlocks, let catalog = model.widgaCatalog else {
            guard applied != nil else { return }
            shutdown()
            retry = nil
            failures = []
            applied = nil
            revision = nil
            model.setWidgaEditing(false)
            model.widgaStates = [:]
            model.widgaStopped = false
            return
        }
        let nextRevision = model.widgaRevision
        let nextApprovals = model.microApprovals
        let nextEditing = model.widgaEditing
        let nextHidden = model.hiddenWidgetIDs
        if resident.isStopping { waitingForStop = true; return }
        if resident.isRunning {
            let reload = revision != nextRevision
            guard hidden == nextHidden || resident.send(.hidden(ids: nextHidden)),
                  applied == settings || resident.send(.disabled(ids: Set(settings.disabled), suppressedFailures: Set(settings.suppressedFailures))),
                  editing == nextEditing || resident.send(.editing(enabled: nextEditing)),
                  reload ? resident.send(.reload(maxTimeout: model.config.microApps.maxTimeout, retryBuilds: model.retryWidgaBuilds))
                         : (approvals == nextApprovals || resident.send(.refreshApprovals)) else {
                restartWithCurrentSettings()
                return
            }
            hidden = nextHidden
            applied = settings
            editing = nextEditing
            if reload {
                model.widgaStates = [:]
                model.retryWidgaBuilds = false
                revision = nextRevision
            }
            approvals = nextApprovals
            return
        }
        guard retry == nil else { return }
        if !retrying && revision == nextRevision && applied == settings { return }
        if revision != nextRevision { failures = [] }
        revision = nextRevision
        approvals = nextApprovals
        applied = settings
        model.widgaStopped = false
        do {
            guard let helper = helper ?? WidgetResident.executable else { throw CocoaError(.fileNoSuchFile) }
            try resident.start(helper: helper, widgets: catalog.folder, micro: model.microStore.folderURL,
                               maxTimeout: model.config.microApps.maxTimeout, disabled: Set(settings.disabled),
                               suppressedFailures: Set(settings.suppressedFailures), hidden: nextHidden)
            hidden = nextHidden
            model.retryWidgaBuilds = false
            editing = nextEditing
            if editing && !resident.send(.editing(enabled: true)) { restartWithCurrentSettings() }
        } catch {
            NSLog("Could not start Widga: %@", error.localizedDescription)
            recover()
        }
    }
}
