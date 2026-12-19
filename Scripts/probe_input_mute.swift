#!/usr/bin/env swift
// Core Audio input mute probe for Ting issue #118 ("Toggle microphone mute with live menu-bar status").
//
// A diagnostic only: it is not part of Ting, its package targets or its release bundle.
//
//   swift Scripts/probe_input_mute.swift                  read-only inventory of every Core Audio input
//   swift Scripts/probe_input_mute.swift --watch [secs]   read-only: default-input, device-list and mute callbacks
//   swift Scripts/probe_input_mute.swift --active <UID>   toggles input mute on ONE test input, then restores it
//   swift Scripts/probe_input_mute.swift --self-test      fake devices only; never touches Core Audio devices
//
// Read-only modes never write a property and never capture audio. The active mode writes only
// kAudioDevicePropertyMute (input scope) of the device named by its UID, never volume or gain,
// saves each original value before its first write and restores it on the same device object,
// also on errors and on Ctrl-C. A restoration that fails is printed as RESTORE FAILED and the
// probe exits 3. Run the active mode outside calls, on test inputs only: it refuses a device that
// is running somewhere (in a call or a recording) unless --allow-running is given.
import CoreAudio
import Darwin
import Foundation

// MARK: - Errors and outcomes

enum AudioError: Error, Equatable, CustomStringConvertible {
    case os(OSStatus, String)
    case refused(String)

    var description: String {
        switch self {
        case .os(let status, let what): return "\(what) failed: \(fourCC(status))"
        case .refused(let why): return "refused: \(why)"
        }
    }
}

func fourCC(_ status: OSStatus) -> String {
    let bytes = withUnsafeBytes(of: UInt32(bitPattern: status).bigEndian) { Array($0) }
    if bytes.allSatisfy({ $0 >= 0x20 && $0 < 0x7F }) {
        return "'\(String(decoding: bytes, as: UTF8.self))' (\(status))"
    }
    return "\(status)"
}

/// How a property exists on one element.
enum Presence: Equatable, CustomStringConvertible {
    case missing, readOnly, writable
    case unknown(AudioError)

    var description: String {
        switch self {
        case .missing: return "missing"
        case .readOnly: return "read-only"
        case .writable: return "writable"
        case .unknown(let error): return "unknown (\(error))"
        }
    }
}

/// The result of one measured step.
enum Outcome: Equatable, CustomStringConvertible {
    case notRun(String)
    case ok(String)
    case failed(String)

    var isOK: Bool { if case .ok = self { return true } else { return false } }
    var isFailed: Bool { if case .failed = self { return true } else { return false } }

    var description: String {
        switch self {
        case .notRun(let why): return "– (\(why))"
        case .ok(let what): return "ok: \(what)"
        case .failed(let what): return "FAIL: \(what)"
        }
    }
}

func errorOf<T>(_ result: Result<T, AudioError>?) -> AudioError? {
    if case .failure(let error)? = result { return error }
    return nil
}

func muteWord(_ value: Bool) -> String { value ? "muted" : "unmuted" }
func elementName(_ element: UInt32) -> String { element == 0 ? "main" : "ch \(element)" }

// MARK: - Backend

struct DeviceInfo: Equatable {
    let id: AudioObjectID
    let uid: String
    let name: String
    let manufacturer: String
    let transport: String
    let inputChannels: Int
}

enum Watched: Equatable {
    case defaultInput
    case deviceList
    case mute(AudioObjectID, UInt32)
}

final class ListenerToken {
    private var remove: (() -> Void)?
    init(remove: @escaping () -> Void) { self.remove = remove }
    func cancel() { remove?(); remove = nil }
    deinit { cancel() }
}

/// What the probe may do with Core Audio. There is deliberately no way to write volume or gain.
protocol AudioBackend: AnyObject {
    func inputDevices() -> [DeviceInfo]
    func defaultInputID() -> AudioObjectID?
    /// The UID of a live device object, nil when the object is gone.
    func uid(of device: AudioObjectID) -> String?
    func hasMute(_ device: AudioObjectID, _ element: UInt32) -> Bool
    func isMuteSettable(_ device: AudioObjectID, _ element: UInt32) -> Result<Bool, AudioError>
    func readMute(_ device: AudioObjectID, _ element: UInt32) -> Result<Bool, AudioError>
    func writeMute(_ device: AudioObjectID, _ element: UInt32, _ value: Bool) -> Result<Void, AudioError>
    func hasVolume(_ device: AudioObjectID, _ element: UInt32) -> Bool
    func isVolumeSettable(_ device: AudioObjectID, _ element: UInt32) -> Result<Bool, AudioError>
    func readVolume(_ device: AudioObjectID, _ element: UInt32) -> Result<Float, AudioError>
    func isRunningSomewhere(_ device: AudioObjectID) -> Bool?
    func observe(_ what: Watched, _ handler: @escaping () -> Void) -> Result<ListenerToken, AudioError>
}

/// Writes a mute value from another process (the real probe re-runs itself with --set-mute).
protocol ExternalWriter {
    func setMute(uid: String, element: UInt32, value: Bool) -> Result<Void, AudioError>
}

func elements(of device: DeviceInfo) -> [UInt32] {
    [0] + (device.inputChannels > 0 ? Array(1...UInt32(device.inputChannels)) : [])
}

func mutePresence(_ backend: AudioBackend, _ device: AudioObjectID, _ element: UInt32) -> Presence {
    guard backend.hasMute(device, element) else { return .missing }
    switch backend.isMuteSettable(device, element) {
    case .success(let settable): return settable ? .writable : .readOnly
    case .failure(let error): return .unknown(error)
    }
}

func volumeSummary(_ backend: AudioBackend, _ device: AudioObjectID, _ element: UInt32) -> String {
    guard backend.hasVolume(device, element) else { return "missing" }
    let presence: String
    switch backend.isVolumeSettable(device, element) {
    case .success(let settable): presence = settable ? "settable" : "read-only"
    case .failure(let error): presence = "settable? \(error)"
    }
    switch backend.readVolume(device, element) {
    case .success(let value): return "\(presence) \(String(format: "%.2f", value))"
    case .failure(let error): return "\(presence), read \(error)"
    }
}

// MARK: - Waiting for callbacks

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func bump() { lock.lock(); count += 1; lock.unlock() }
    func reset() { lock.lock(); count = 0; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return count }
}

/// Spins the current run loop (Core Audio may deliver there) until `done` or the deadline.
@discardableResult
func spin(for seconds: TimeInterval, until done: () -> Bool = { false }) -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if done() { return true }
        let slice = min(deadline, Date().addingTimeInterval(0.02))
        if !RunLoop.current.run(mode: .default, before: slice) { usleep(10_000) }
    }
    return done()
}

func waitForCallback(_ counter: Counter, timeout: TimeInterval) -> Outcome {
    let start = Date()
    if spin(for: timeout, until: { counter.value > 0 }) {
        return .ok(String(format: "callback after %.0f ms", Date().timeIntervalSince(start) * 1000))
    }
    return .failed(String(format: "no callback within %.1f s", timeout))
}

// MARK: - Saving and restoring the original mute values

/// Holds the original mute value of each element of ONE device object, recorded before its first
/// write. Every write and every restoration goes to that object after its UID is checked again, so
/// a switch of the default input, a disconnect or a reused object ID can never redirect a write to
/// another input. After `restoreAll` (also from a signal handler) no measurement write gets through.
final class RestoreLedger: @unchecked Sendable {
    let device: AudioObjectID
    let uid: String
    private let backend: AudioBackend
    private let lock = NSLock()
    private var originals: [UInt32: Bool] = [:]
    private var closed = false
    private var finalOutcomes: [(UInt32, Outcome)]?

    init(backend: AudioBackend, device: AudioObjectID, uid: String) {
        self.backend = backend
        self.device = device
        self.uid = uid
    }

    func record(_ element: UInt32, original: Bool) {
        lock.lock(); defer { lock.unlock() }
        if originals[element] == nil { originals[element] = original }
    }

    /// A measurement write: refused after restoreAll, for an element without a saved original or
    /// when the object no longer is the same device.
    func write(_ element: UInt32, _ value: Bool) -> Result<Void, AudioError> {
        lock.lock(); defer { lock.unlock() }
        guard !closed else { return .failure(.refused("restoration already ran")) }
        guard originals[element] != nil else { return .failure(.refused("no saved original for \(elementName(element))")) }
        guard backend.uid(of: device) == uid else { return .failure(.refused("device \(uid) is gone")) }
        return backend.writeMute(device, element, value)
    }

    /// Puts one element back to its original value and reads it back.
    func restore(_ element: UInt32) -> Outcome {
        lock.lock(); defer { lock.unlock() }
        if closed { return finalOutcomes?.first { $0.0 == element }?.1 ?? .notRun("restoration already ran") }
        return restoreLocked(element)
    }

    /// Restores every recorded element once and closes the ledger. Later calls return the same result.
    func restoreAll() -> [(UInt32, Outcome)] {
        lock.lock(); defer { lock.unlock() }
        if let finalOutcomes { return finalOutcomes }
        closed = true
        let outcomes = originals.keys.sorted().map { ($0, restoreLocked($0)) }
        finalOutcomes = outcomes
        return outcomes
    }

    private func restoreLocked(_ element: UInt32) -> Outcome {
        guard let original = originals[element] else { return .notRun("never written") }
        guard backend.uid(of: device) == uid else {
            return .failed("device \(uid) is gone; \(elementName(element)) not restored to \(muteWord(original))")
        }
        if case .success(let current) = backend.readMute(device, element), current == original {
            return .ok("is \(muteWord(original))")
        }
        if case .failure(let error) = backend.writeMute(device, element, original) {
            return .failed("writing \(muteWord(original)) back: \(error)")
        }
        switch backend.readMute(device, element) {
        case .success(let value) where value == original: return .ok("restored \(muteWord(original))")
        case .success(let value): return .failed("wrote \(muteWord(original)) back, reads \(muteWord(value))")
        case .failure(let error): return .failed("wrote \(muteWord(original)) back, read-back \(error)")
        }
    }
}

// MARK: - Inventory (read-only)

func inventory(_ backend: AudioBackend) -> [String] {
    let devices = backend.inputDevices()
    let defaultID = backend.defaultInputID()
    var lines = ["Inputs: \(devices.count). Default input: " +
        (devices.first { $0.id == defaultID }.map { "\($0.name) [\($0.uid)]" } ?? "none")]
    for device in devices {
        let running = backend.isRunningSomewhere(device.id).map { $0 ? "yes" : "no" } ?? "unknown"
        lines.append("")
        lines.append("## \(device.name)\(device.id == defaultID ? " (default input)" : "")")
        lines.append("uid \(device.uid) · \(device.manufacturer) · transport \(device.transport) · " +
            "\(device.inputChannels) input channels · running somewhere: \(running)")
        lines.append("| element | mute | mute value | volume (never changed) |")
        lines.append("| --- | --- | --- | --- |")
        for element in elements(of: device) {
            let presence = mutePresence(backend, device.id, element)
            var value = "–"
            if presence != .missing {
                switch backend.readMute(device.id, element) {
                case .success(let muted): value = muteWord(muted)
                case .failure(let error): value = "\(error)"
                }
            }
            lines.append("| \(elementName(element)) | \(presence) | \(value) | \(volumeSummary(backend, device.id, element)) |")
        }
    }
    return lines
}

// MARK: - Active measurement

struct ElementReport {
    let element: UInt32
    var mute: Presence = .missing
    var original: Outcome = .notRun("no mute")
    var write: Outcome = .notRun("not writable")
    var readBack: Outcome = .notRun("no write")
    var ownCallback: Outcome = .notRun("no write")
    var externalWrite: Outcome = .notRun("no write")
    var externalCallback: Outcome = .notRun("no write")
    var externalReadBack: Outcome = .notRun("no write")
    var restore: Outcome = .notRun("never written")
    var volume = "missing"
}

struct ActiveReport {
    var device: DeviceInfo?
    var refusal: String?
    var elements: [ElementReport] = []
    var defaultInputCallbacks = 0
    var finalRestore: [(UInt32, Outcome)] = []

    var restoreFailed: Bool { finalRestore.contains { $0.1.isFailed } }
    var exitCode: Int32 { refusal != nil ? 2 : (restoreFailed ? 3 : 0) }
}

final class ActiveProbe {
    let backend: AudioBackend
    let external: ExternalWriter
    let timeout: TimeInterval
    let settle: TimeInterval
    /// Called with the ledger once it exists, so a signal handler can restore.
    var onLedger: ((RestoreLedger) -> Void)?

    init(backend: AudioBackend, external: ExternalWriter, timeout: TimeInterval, settle: TimeInterval = 0.25) {
        self.backend = backend
        self.external = external
        self.timeout = timeout
        self.settle = settle
    }

    func run(uid: String, allowRunning: Bool) -> ActiveReport {
        var report = ActiveReport()
        guard let device = backend.inputDevices().first(where: { $0.uid == uid }) else {
            report.refusal = "no input device with UID \(uid); run without arguments to list inputs"
            return report
        }
        report.device = device
        if backend.isRunningSomewhere(device.id) == true && !allowRunning {
            report.refusal = "\(device.name) is running somewhere (a call or a recording may use it); " +
                "close those apps or pass --allow-running for a test input"
            return report
        }
        let ledger = RestoreLedger(backend: backend, device: device.id, uid: uid)
        onLedger?(ledger)
        let defaultCallbacks = Counter()
        let defaultToken = try? backend.observe(.defaultInput) { defaultCallbacks.bump() }.get()
        defer { defaultToken?.cancel() }

        for element in elements(of: device) {
            report.elements.append(measure(device, element, ledger))
        }
        report.finalRestore = ledger.restoreAll()
        spin(for: 0.05)
        report.defaultInputCallbacks = defaultCallbacks.value
        return report
    }

    private func measure(_ device: DeviceInfo, _ element: UInt32, _ ledger: RestoreLedger) -> ElementReport {
        var r = ElementReport(element: element)
        r.mute = mutePresence(backend, device.id, element)
        r.volume = volumeSummary(backend, device.id, element)
        guard r.mute != .missing else { return r }
        let original: Bool
        switch backend.readMute(device.id, element) {
        case .success(let value): original = value; r.original = .ok(muteWord(value))
        case .failure(let error): r.original = .failed("\(error)"); return r
        }
        guard r.mute == .writable else { r.write = .notRun("\(r.mute)"); return r }
        ledger.record(element, original: original)

        let callbacks = Counter()
        let token: ListenerToken?
        switch backend.observe(.mute(device.id, element), { callbacks.bump() }) {
        case .success(let t): token = t
        case .failure(let error): token = nil; r.ownCallback = .failed("listener \(error)"); r.externalCallback = r.ownCallback
        }
        toggle(device, element, original, ledger, callbacks, listening: token != nil, &r)
        token?.cancel()
        r.restore = ledger.restore(element)
        return r
    }

    private func toggle(_ device: DeviceInfo, _ element: UInt32, _ original: Bool, _ ledger: RestoreLedger,
                        _ callbacks: Counter, listening: Bool, _ r: inout ElementReport) {
        // 1. This process toggles the value.
        callbacks.reset()
        switch ledger.write(element, !original) {
        case .success: r.write = .ok("wrote \(muteWord(!original))")
        case .failure(let error): r.write = .failed("\(error)")
        }
        r.readBack = readBack(device.id, element, expected: !original)
        guard r.write.isOK else {
            // This process cannot write here, so it could not undo a second process either.
            if listening { r.ownCallback = .notRun("write failed") }
            r.externalWrite = .notRun("own write failed")
            r.externalCallback = .notRun("own write failed")
            r.externalReadBack = .notRun("own write failed")
            return
        }
        if listening {
            r.ownCallback = waitForCallback(callbacks, timeout: timeout)
            spin(for: settle) // late duplicates of this write must not count for the next step
        }

        // 2. A second process flips it to the opposite of what this process reads now.
        let current = (try? backend.readMute(device.id, element).get()) ?? !original
        callbacks.reset()
        switch external.setMute(uid: device.uid, element: element, value: !current) {
        case .success:
            r.externalWrite = .ok("wrote \(muteWord(!current))")
            if listening { r.externalCallback = waitForCallback(callbacks, timeout: timeout) }
            r.externalReadBack = readBack(device.id, element, expected: !current)
        case .failure(let error):
            r.externalWrite = .failed("\(error)")
            r.externalCallback = .notRun("second process failed")
            r.externalReadBack = .notRun("second process failed")
        }
    }

    private func readBack(_ device: AudioObjectID, _ element: UInt32, expected: Bool) -> Outcome {
        switch backend.readMute(device, element) {
        case .success(let value) where value == expected: return .ok(muteWord(value))
        case .success(let value): return .failed("expected \(muteWord(expected)), reads \(muteWord(value))")
        case .failure(let error): return .failed("\(error)")
        }
    }
}

func render(_ report: ActiveReport) -> [String] {
    var lines: [String] = []
    if let device = report.device {
        lines.append("## \(device.name) [\(device.uid)] · \(device.manufacturer) · transport \(device.transport) · \(device.inputChannels) input channels")
    }
    if let refusal = report.refusal {
        lines.append("Refused, nothing written: \(refusal)")
        return lines
    }
    lines.append("| element | mute | original | write | read-back | own-write callback | 2nd-process write | 2nd-process callback | read-back after 2nd process | restore | volume (never changed) |")
    lines.append("| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |")
    for e in report.elements {
        let cells: [String] = [elementName(e.element), "\(e.mute)", "\(e.original)", "\(e.write)", "\(e.readBack)", "\(e.ownCallback)",
                               "\(e.externalWrite)", "\(e.externalCallback)", "\(e.externalReadBack)", "\(e.restore)", e.volume]
        lines.append("| " + cells.joined(separator: " | ") + " |")
    }
    lines.append("Default-input callbacks during the run: \(report.defaultInputCallbacks) (expected 0)")
    let usable = report.elements.filter { $0.write.isOK && $0.readBack.isOK && $0.externalCallback.isOK && $0.externalReadBack.isOK }
    if usable.isEmpty {
        let volume = report.elements.filter { $0.volume.hasPrefix("settable") }.map { elementName($0.element) }
        lines.append("Verdict: input mute NOT usable on this device. Settable volume (fallback candidate): " +
            (volume.isEmpty ? "none" : volume.joined(separator: ", ")))
    } else {
        lines.append("Verdict: input mute usable on " + usable.map { elementName($0.element) }.joined(separator: ", ") +
            " (write, read-back and second-process callbacks pass)")
    }
    if report.finalRestore.isEmpty {
        lines.append("Restore: nothing was written")
    }
    for (element, outcome) in report.finalRestore {
        lines.append(outcome.isFailed ? "RESTORE FAILED on \(elementName(element)): \(outcome)" : "Restore \(elementName(element)): \(outcome)")
    }
    return lines
}

// MARK: - Watching default-input, device-list and mute callbacks (read-only)

final class Inbox: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [Watched] = []
    func push(_ item: Watched) { lock.lock(); items.append(item); lock.unlock() }
    func take() -> [Watched] { lock.lock(); defer { items = []; lock.unlock() }; return items }
}

final class Watcher {
    let backend: AudioBackend
    private let inbox = Inbox()
    private var tokens: [ListenerToken] = []
    private var muteToken: ListenerToken?
    private var watchedMute: (AudioObjectID, UInt32)?
    private var known: [String: String] = [:]
    private(set) var log: [String] = []
    private(set) var defaultCallbacks = 0
    private(set) var deviceListCallbacks = 0
    private(set) var muteCallbacks = 0
    var clock: () -> String = { "" }

    init(backend: AudioBackend) { self.backend = backend }

    func start() {
        known = Dictionary(backend.inputDevices().map { ($0.uid, $0.name) }, uniquingKeysWith: { a, _ in a })
        for what in [Watched.defaultInput, .deviceList] {
            switch backend.observe(what, { [inbox] in inbox.push(what) }) {
            case .success(let token): tokens.append(token)
            case .failure(let error): note("listener for \(what) \(error)")
            }
        }
        note("start: " + describeDefault())
        retargetMute()
    }

    func stop() {
        tokens.forEach { $0.cancel() }
        tokens = []
        muteToken?.cancel()
        muteToken = nil
    }

    func drain() {
        for event in inbox.take() {
            switch event {
            case .defaultInput:
                defaultCallbacks += 1
                note("default-input callback: " + describeDefault())
                retargetMute()
            case .deviceList:
                deviceListCallbacks += 1
                let now = Dictionary(backend.inputDevices().map { ($0.uid, $0.name) }, uniquingKeysWith: { a, _ in a })
                let added = now.keys.filter { known[$0] == nil }.sorted().map { "\(now[$0]!) [\($0)]" }
                let removed = known.keys.filter { now[$0] == nil }.sorted().map { "\(known[$0]!) [\($0)]" }
                known = now
                note("device-list callback: added \(added.isEmpty ? "none" : added.joined(separator: ", ")); " +
                    "removed \(removed.isEmpty ? "none" : removed.joined(separator: ", "))")
            case .mute(let device, let element):
                guard let watched = watchedMute, watched == (device, element) else { continue }
                muteCallbacks += 1
                let value = backend.readMute(device, element).map(muteWord)
                note("mute callback on \(name(of: device)) \(elementName(element)): " +
                    ((try? value.get()) ?? "read failed"))
            }
        }
    }

    private func note(_ line: String) { log.append(clock() + line) }

    private func name(of device: AudioObjectID) -> String {
        backend.inputDevices().first { $0.id == device }?.name ?? "object \(device)"
    }

    private func describeDefault() -> String {
        guard let id = backend.defaultInputID(), let device = backend.inputDevices().first(where: { $0.id == id }) else {
            return "no default input"
        }
        let presence = mutePresence(backend, id, 0)
        let value = presence == .missing ? "" : " " + ((try? backend.readMute(id, 0).map(muteWord).get()) ?? "unreadable")
        return "default input \(device.name) [\(device.uid)], main mute \(presence)\(value)"
    }

    /// Follows the mute of the current default input: its main element, else its first channel with mute.
    private func retargetMute() {
        muteToken?.cancel()
        muteToken = nil
        watchedMute = nil
        guard let id = backend.defaultInputID(), let device = backend.inputDevices().first(where: { $0.id == id }) else { return }
        guard let element = elements(of: device).first(where: { backend.hasMute(id, $0) }) else {
            note("\(device.name) has no input mute to follow")
            return
        }
        switch backend.observe(.mute(id, element), { [inbox] in inbox.push(.mute(id, element)) }) {
        case .success(let token):
            muteToken = token
            watchedMute = (id, element)
        case .failure(let error):
            note("mute listener on \(device.name) \(error)")
        }
    }
}

// MARK: - Core Audio backend

func address(_ selector: AudioObjectPropertySelector,
             _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
             _ element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
}

let systemObject = AudioObjectID(kAudioObjectSystemObject)

final class CoreAudioBackend: AudioBackend {
    let allowWrites: Bool
    private let queue = DispatchQueue(label: "io.bobuk.probe-input-mute.listeners")

    init(allowWrites: Bool) { self.allowWrites = allowWrites }

    private func get<T: BitwiseCopyable>(_ object: AudioObjectID, _ addr: AudioObjectPropertyAddress, _ initial: T, _ what: String) -> Result<T, AudioError> {
        var a = addr
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutableBytes(of: &value) { AudioObjectGetPropertyData(object, &a, 0, nil, &size, $0.baseAddress!) }
        return status == noErr ? .success(value) : .failure(.os(status, what))
    }

    private func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var a = address(selector)
        var ref: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &ref) { AudioObjectGetPropertyData(object, &a, 0, nil, &size, $0) }
        guard status == noErr, let ref else { return nil }
        return ref.takeRetainedValue() as String
    }

    private func has(_ object: AudioObjectID, _ addr: AudioObjectPropertyAddress) -> Bool {
        var a = addr
        return AudioObjectHasProperty(object, &a)
    }

    private func settable(_ object: AudioObjectID, _ addr: AudioObjectPropertyAddress, _ what: String) -> Result<Bool, AudioError> {
        var a = addr
        var settable = DarwinBoolean(false)
        let status = AudioObjectIsPropertySettable(object, &a, &settable)
        return status == noErr ? .success(settable.boolValue) : .failure(.os(status, what))
    }

    private func inputChannels(_ device: AudioObjectID) -> Int {
        var a = address(kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyScopeInput)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &a, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(device, &a, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private func transport(_ device: AudioObjectID) -> String {
        guard case .success(let type) = get(device, address(kAudioDevicePropertyTransportType), UInt32(0), "transport") else { return "unknown" }
        let names: [UInt32: String] = [
            kAudioDeviceTransportTypeBuiltIn: "built-in", kAudioDeviceTransportTypeUSB: "USB",
            kAudioDeviceTransportTypeBluetooth: "Bluetooth", kAudioDeviceTransportTypeBluetoothLE: "Bluetooth LE",
            kAudioDeviceTransportTypeVirtual: "virtual", kAudioDeviceTransportTypeAggregate: "aggregate",
            kAudioDeviceTransportTypeAirPlay: "AirPlay", kAudioDeviceTransportTypeThunderbolt: "Thunderbolt",
            kAudioDeviceTransportTypeHDMI: "HDMI", kAudioDeviceTransportTypeDisplayPort: "DisplayPort",
            kAudioDeviceTransportTypePCI: "PCI", kAudioDeviceTransportTypeFireWire: "FireWire",
            kAudioDeviceTransportTypeAVB: "AVB", kAudioDeviceTransportTypeContinuityCaptureWired: "Continuity (wired)",
            kAudioDeviceTransportTypeContinuityCaptureWireless: "Continuity (wireless)",
        ]
        return names[type] ?? fourCC(OSStatus(bitPattern: type))
    }

    func inputDevices() -> [DeviceInfo] {
        var a = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(systemObject, &a, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(systemObject, &a, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            let channels = inputChannels(id)
            guard channels > 0, let uid = string(id, kAudioDevicePropertyDeviceUID) else { return nil }
            return DeviceInfo(id: id, uid: uid, name: string(id, kAudioObjectPropertyName) ?? "?",
                              manufacturer: string(id, kAudioObjectPropertyManufacturer) ?? "?",
                              transport: transport(id), inputChannels: channels)
        }
    }

    func defaultInputID() -> AudioObjectID? {
        guard case .success(let id) = get(systemObject, address(kAudioHardwarePropertyDefaultInputDevice), AudioObjectID(0), "default input"),
              id != kAudioObjectUnknown else { return nil }
        return id
    }

    func uid(of device: AudioObjectID) -> String? {
        if case .success(let alive) = get(device, address(kAudioDevicePropertyDeviceIsAlive), UInt32(0), "alive"), alive == 0 { return nil }
        return string(device, kAudioDevicePropertyDeviceUID)
    }

    private func mute(_ element: UInt32) -> AudioObjectPropertyAddress {
        address(kAudioDevicePropertyMute, kAudioObjectPropertyScopeInput, element)
    }

    private func volume(_ element: UInt32) -> AudioObjectPropertyAddress {
        address(kAudioDevicePropertyVolumeScalar, kAudioObjectPropertyScopeInput, element)
    }

    func hasMute(_ device: AudioObjectID, _ element: UInt32) -> Bool { has(device, mute(element)) }
    func isMuteSettable(_ device: AudioObjectID, _ element: UInt32) -> Result<Bool, AudioError> { settable(device, mute(element), "mute settable") }
    func readMute(_ device: AudioObjectID, _ element: UInt32) -> Result<Bool, AudioError> {
        get(device, mute(element), UInt32(0), "mute read").map { $0 != 0 }
    }

    func writeMute(_ device: AudioObjectID, _ element: UInt32, _ value: Bool) -> Result<Void, AudioError> {
        guard allowWrites else { return .failure(.refused("this mode is read-only")) }
        var a = mute(element)
        var data: UInt32 = value ? 1 : 0
        let status = AudioObjectSetPropertyData(device, &a, 0, nil, UInt32(MemoryLayout<UInt32>.size), &data)
        return status == noErr ? .success(()) : .failure(.os(status, "mute write"))
    }

    func hasVolume(_ device: AudioObjectID, _ element: UInt32) -> Bool { has(device, volume(element)) }
    func isVolumeSettable(_ device: AudioObjectID, _ element: UInt32) -> Result<Bool, AudioError> { settable(device, volume(element), "volume settable") }
    func readVolume(_ device: AudioObjectID, _ element: UInt32) -> Result<Float, AudioError> { get(device, volume(element), Float32(0), "volume read") }

    func isRunningSomewhere(_ device: AudioObjectID) -> Bool? {
        try? get(device, address(kAudioDevicePropertyDeviceIsRunningSomewhere), UInt32(0), "running").get() != 0
    }

    func observe(_ what: Watched, _ handler: @escaping () -> Void) -> Result<ListenerToken, AudioError> {
        let object: AudioObjectID
        let addr: AudioObjectPropertyAddress
        switch what {
        case .defaultInput: object = systemObject; addr = address(kAudioHardwarePropertyDefaultInputDevice)
        case .deviceList: object = systemObject; addr = address(kAudioHardwarePropertyDevices)
        case .mute(let device, let element): object = device; addr = mute(element)
        }
        let block: AudioObjectPropertyListenerBlock = { _, _ in handler() }
        var a = addr
        let status = AudioObjectAddPropertyListenerBlock(object, &a, queue, block)
        guard status == noErr else { return .failure(.os(status, "add listener")) }
        let queue = self.queue
        return .success(ListenerToken {
            var a = addr
            AudioObjectRemovePropertyListenerBlock(object, &a, queue, block)
        })
    }
}

let scriptPath: String = {
    let path = #filePath
    return path.hasPrefix("/") ? path : FileManager.default.currentDirectoryPath + "/" + path
}()

/// The second process: this probe again with --set-mute, compiled or through `swift`.
struct ChildProcessWriter: ExternalWriter {
    let timeout: TimeInterval = 180

    func setMute(uid: String, element: UInt32, value: Bool) -> Result<Void, AudioError> {
        let process = Process()
        let arguments = ["--set-mute", uid, String(element), value ? "1" : "0"]
        let executable = Bundle.main.executablePath ?? CommandLine.arguments[0]
        if URL(fileURLWithPath: executable).lastPathComponent.hasPrefix("swift") {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = ["swift", scriptPath] + arguments
        } else {
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
        }
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        do { try process.run() } catch { return .failure(.refused("cannot start second process: \(error)")) }
        if !spin(for: timeout, until: { !process.isRunning }) {
            process.terminate()
            return .failure(.refused("second process timed out after \(Int(timeout)) s"))
        }
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return process.terminationStatus == 0 ? .success(()) : .failure(.refused("second process: \(text)"))
    }
}

// MARK: - Self-test with fake devices

final class FakeMute {
    var value: Bool
    var settable: Bool
    var notifiesOwnWrites = true
    var notifiesExternalWrites = true
    var ignoresWrites = false
    var writeError: OSStatus?
    init(_ value: Bool, settable: Bool) { self.value = value; self.settable = settable }
}

final class FakeDevice {
    let id: AudioObjectID
    let uid: String
    let name: String
    let channels: Int
    var mute: [UInt32: FakeMute] = [:]
    var volume: [UInt32: (value: Float, settable: Bool)] = [:]
    var running = false
    init(id: AudioObjectID, uid: String, name: String, channels: Int = 1) {
        self.id = id; self.uid = uid; self.name = name; self.channels = channels
    }
}

final class FakeBackend: AudioBackend {
    var devices: [FakeDevice]
    var defaultInput: AudioObjectID?
    private(set) var writes: [(device: String, element: UInt32, value: Bool)] = []
    private(set) var externalWrites: [(device: String, element: UInt32, value: Bool)] = []
    var readErrorsRemaining = 0
    /// Write number (1-based) → error, for failure paths.
    var failWrite: (Int) -> OSStatus? = { _ in nil }
    /// Runs after each write by this process, to switch or disconnect inputs mid-measurement.
    var afterWrite: (FakeBackend, Int) -> Void = { _, _ in }
    private var listeners: [Int: (Watched, () -> Void)] = [:]
    private var nextListener = 0

    init(_ devices: [FakeDevice], defaultInput: AudioObjectID?) {
        self.devices = devices
        self.defaultInput = defaultInput
    }

    func device(_ id: AudioObjectID) -> FakeDevice? { devices.first { $0.id == id } }
    func writes(to uid: String) -> Int { writes.filter { $0.device == uid }.count }

    func fire(_ what: Watched) { listeners.values.filter { $0.0 == what }.forEach { $0.1() } }

    func switchDefault(to id: AudioObjectID?) { defaultInput = id; fire(.defaultInput) }

    func disconnect(_ id: AudioObjectID) {
        devices.removeAll { $0.id == id }
        if defaultInput == id { defaultInput = devices.first?.id; fire(.defaultInput) }
        fire(.deviceList)
    }

    func connect(_ device: FakeDevice) { devices.append(device); fire(.deviceList) }

    /// A mute change made by another process (or a hardware button).
    func externalSet(uid: String, element: UInt32, value: Bool) -> Result<Void, AudioError> {
        guard let d = devices.first(where: { $0.uid == uid }), let m = d.mute[element] else {
            return .failure(.os(kAudioHardwareBadObjectError, "external mute write"))
        }
        externalWrites.append((uid, element, value))
        m.value = value
        if m.notifiesExternalWrites { fire(.mute(d.id, element)) }
        return .success(())
    }

    func inputDevices() -> [DeviceInfo] {
        devices.map { DeviceInfo(id: $0.id, uid: $0.uid, name: $0.name, manufacturer: "Fake", transport: "fake", inputChannels: $0.channels) }
    }

    func defaultInputID() -> AudioObjectID? { defaultInput }
    func uid(of device: AudioObjectID) -> String? { self.device(device)?.uid }
    func hasMute(_ device: AudioObjectID, _ element: UInt32) -> Bool { self.device(device)?.mute[element] != nil }

    func isMuteSettable(_ device: AudioObjectID, _ element: UInt32) -> Result<Bool, AudioError> {
        guard let m = self.device(device)?.mute[element] else { return .failure(.os(kAudioHardwareUnknownPropertyError, "mute settable")) }
        return .success(m.settable)
    }

    func readMute(_ device: AudioObjectID, _ element: UInt32) -> Result<Bool, AudioError> {
        if readErrorsRemaining > 0 { readErrorsRemaining -= 1; return .failure(.os(kAudioHardwareUnspecifiedError, "mute read")) }
        guard let m = self.device(device)?.mute[element] else { return .failure(.os(kAudioHardwareBadObjectError, "mute read")) }
        return .success(m.value)
    }

    func writeMute(_ device: AudioObjectID, _ element: UInt32, _ value: Bool) -> Result<Void, AudioError> {
        guard let d = self.device(device) else { return .failure(.os(kAudioHardwareBadObjectError, "mute write")) }
        writes.append((d.uid, element, value))
        let number = writes.count
        defer { afterWrite(self, number) }
        guard let m = d.mute[element] else { return .failure(.os(kAudioHardwareUnknownPropertyError, "mute write")) }
        guard m.settable else { return .failure(.os(kAudioHardwareIllegalOperationError, "mute write")) }
        if let status = m.writeError ?? failWrite(number) { return .failure(.os(status, "mute write")) }
        if !m.ignoresWrites { m.value = value }
        if m.notifiesOwnWrites { fire(.mute(device, element)) }
        return .success(())
    }

    func hasVolume(_ device: AudioObjectID, _ element: UInt32) -> Bool { self.device(device)?.volume[element] != nil }
    func isVolumeSettable(_ device: AudioObjectID, _ element: UInt32) -> Result<Bool, AudioError> {
        guard let v = self.device(device)?.volume[element] else { return .failure(.os(kAudioHardwareUnknownPropertyError, "volume settable")) }
        return .success(v.settable)
    }
    func readVolume(_ device: AudioObjectID, _ element: UInt32) -> Result<Float, AudioError> {
        guard let v = self.device(device)?.volume[element] else { return .failure(.os(kAudioHardwareUnknownPropertyError, "volume read")) }
        return .success(v.value)
    }
    func isRunningSomewhere(_ device: AudioObjectID) -> Bool? { self.device(device)?.running }

    func observe(_ what: Watched, _ handler: @escaping () -> Void) -> Result<ListenerToken, AudioError> {
        if case .mute(let device, let element) = what, !hasMute(device, element) {
            return .failure(.os(kAudioHardwareUnknownPropertyError, "add listener"))
        }
        nextListener += 1
        let key = nextListener
        listeners[key] = (what, handler)
        return .success(ListenerToken { [weak self] in self?.listeners[key] = nil })
    }
}

struct FakeExternalWriter: ExternalWriter {
    let backend: FakeBackend
    var fails = false
    /// Stands for a signal that arrives while the second process runs; the real probe exits after restoring.
    var interrupt: (() -> Void)?
    func setMute(uid: String, element: UInt32, value: Bool) -> Result<Void, AudioError> {
        if let interrupt { interrupt(); return .failure(.refused("interrupted")) }
        return fails ? .failure(.refused("second process: fake failure")) : backend.externalSet(uid: uid, element: element, value: value)
    }
}

func selfTest() -> Int32 {
    var failures: [String] = []
    var checks = 0
    func check(_ condition: Bool, _ what: String, line: Int = #line) {
        checks += 1
        if !condition { failures.append("line \(line): \(what)") }
    }
    let timeout: TimeInterval = 0.05

    /// Builtin-like device A (writable main mute, unmuted) and a USB-like device B with read-only mute.
    func fixture() -> (FakeBackend, FakeDevice, FakeDevice) {
        let a = FakeDevice(id: 40, uid: "fake-builtin", name: "Fake Built-in")
        a.mute[0] = FakeMute(false, settable: true)
        a.volume[0] = (0.6, true)
        let b = FakeDevice(id: 41, uid: "fake-usb", name: "Fake USB", channels: 2)
        b.mute[0] = FakeMute(true, settable: true)
        return (FakeBackend([a, b], defaultInput: a.id), a, b)
    }
    func probe(_ backend: FakeBackend, external: ExternalWriter? = nil) -> ActiveProbe {
        ActiveProbe(backend: backend, external: external ?? FakeExternalWriter(backend: backend), timeout: timeout, settle: 0)
    }

    // Classification: missing, read-only, writable, unknown; volume is reported, never written.
    do {
        let d = FakeDevice(id: 7, uid: "fake-classes", name: "Classes", channels: 3)
        d.mute[1] = FakeMute(false, settable: false)
        d.mute[2] = FakeMute(false, settable: true)
        d.volume[0] = (0.5, true)
        let backend = FakeBackend([d], defaultInput: d.id)
        check(mutePresence(backend, 7, 0) == .missing, "main without mute is missing")
        check(mutePresence(backend, 7, 1) == .readOnly, "read-only channel mute")
        check(mutePresence(backend, 7, 2) == .writable, "writable channel mute")
        check(mutePresence(backend, 7, 3) == .missing, "channel without mute is missing")
        let report = probe(backend).run(uid: "fake-classes", allowRunning: false)
        check(report.elements.map(\.mute) == [.missing, .readOnly, .writable, .missing], "report classes \(report.elements.map(\.mute))")
        check(report.elements[0].volume == "settable 0.50", "volume reported when mute is missing: \(report.elements[0].volume)")
        check(report.elements[0].write == .notRun("not writable") && report.elements[1].write == .notRun("read-only"), "no write without writable mute")
        check(backend.writes.allSatisfy { $0.element == 2 }, "writes only to the writable element: \(backend.writes)")
        check(d.volume[0]?.value == 0.5, "volume unchanged")
        check(d.mute[1]?.value == false && d.mute[2]?.value == false, "mute values restored")
        check(report.exitCode == 0, "clean run exits 0")
    }

    // Writable happy path with own and second-process callbacks.
    do {
        let (backend, a, _) = fixture()
        let report = probe(backend).run(uid: a.uid, allowRunning: false)
        let main = report.elements[0]
        check(main.mute == .writable && main.write.isOK && main.readBack.isOK, "writable main: \(main)")
        check(main.ownCallback.isOK && main.externalCallback.isOK && main.externalReadBack.isOK, "callbacks delivered: \(main)")
        check(backend.externalWrites.count == 1 && backend.externalWrites[0].value == false, "second process writes back the opposite")
        check(main.restore.isOK && a.mute[0]?.value == false && report.exitCode == 0, "restored unmuted")
        check(render(report).contains { $0.hasPrefix("Verdict: input mute usable on main") }, "verdict usable")
    }

    // Write error: reported, nothing to restore, exit 0.
    do {
        let (backend, a, _) = fixture()
        a.mute[0]?.writeError = kAudioHardwareIllegalOperationError
        let report = probe(backend).run(uid: a.uid, allowRunning: false)
        check(report.elements[0].write.isFailed, "write error reported: \(report.elements[0].write)")
        check(report.elements[0].ownCallback == .notRun("write failed"), "no callback wait after failed write")
        check(report.elements[0].readBack.isFailed, "read-back shows the unchanged value")
        check(a.mute[0]?.value == false && report.exitCode == 0, "original kept after write error")
        check(render(report).contains { $0.hasPrefix("Verdict: input mute NOT usable") && $0.contains("main") }, "fallback volume named in verdict")
    }

    // Write accepted but ignored: read-back mismatch.
    do {
        let (backend, a, _) = fixture()
        a.mute[0]?.ignoresWrites = true
        let report = probe(backend).run(uid: a.uid, allowRunning: false)
        check(report.elements[0].write.isOK && report.elements[0].readBack == .failed("expected muted, reads unmuted"), "read-back mismatch: \(report.elements[0].readBack)")
    }

    // Read-back error after the write.
    do {
        let (backend, a, _) = fixture()
        backend.afterWrite = { backend, number in if number == 1 { backend.readErrorsRemaining = 1 } }
        let report = probe(backend).run(uid: a.uid, allowRunning: false)
        check(report.elements[0].readBack.isFailed && report.elements[0].readBack.description.contains("mute read failed"), "read-back error: \(report.elements[0].readBack)")
        check(a.mute[0]?.value == false && report.exitCode == 0, "restored after read-back error")
    }

    // Unreadable original: nothing is written.
    do {
        let (backend, a, _) = fixture()
        backend.readErrorsRemaining = 1
        let report = probe(backend).run(uid: a.uid, allowRunning: false)
        check(report.elements[0].original.isFailed && backend.writes.isEmpty, "no write without a saved original")
    }

    // Notification timeout: no callbacks, bounded time, still restored.
    do {
        let (backend, a, _) = fixture()
        a.mute[0]?.notifiesOwnWrites = false
        a.mute[0]?.notifiesExternalWrites = false
        let start = Date()
        let report = probe(backend).run(uid: a.uid, allowRunning: false)
        check(Date().timeIntervalSince(start) < 2, "timeouts are bounded")
        check(report.elements[0].ownCallback == .failed("no callback within 0.1 s") || report.elements[0].ownCallback.isFailed, "own-write timeout")
        check(report.elements[0].externalCallback.isFailed, "second-process timeout: \(report.elements[0].externalCallback)")
        check(render(report).contains { $0.hasPrefix("Verdict: input mute NOT usable") }, "no callbacks → not usable")
        check(a.mute[0]?.value == false && report.exitCode == 0, "restored after timeouts")
    }

    // Second process fails: reported, own toggle restored.
    do {
        let (backend, a, _) = fixture()
        let report = probe(backend, external: FakeExternalWriter(backend: backend, fails: true)).run(uid: a.uid, allowRunning: false)
        check(report.elements[0].externalWrite.isFailed && a.mute[0]?.value == false && report.exitCode == 0, "restored after second-process failure")
    }

    // Restoration failure is surfaced with exit 3.
    do {
        let (backend, a, _) = fixture()
        backend.failWrite = { $0 >= 2 ? kAudioHardwareUnspecifiedError : nil }
        let report = probe(backend, external: FakeExternalWriter(backend: backend, fails: true)).run(uid: a.uid, allowRunning: false)
        check(report.restoreFailed && report.exitCode == 3, "restore failure → exit 3")
        check(render(report).contains { $0.hasPrefix("RESTORE FAILED on main") }, "restore failure printed")
    }

    // Switching the default input mid-run never redirects a write to the replacement input.
    do {
        let (backend, a, b) = fixture()
        backend.afterWrite = { backend, number in if number == 1 { backend.switchDefault(to: b.id) } }
        let report = probe(backend).run(uid: a.uid, allowRunning: false)
        check(backend.writes(to: b.uid) == 0 && b.mute[0]?.value == true, "replacement input untouched: \(backend.writes)")
        check(a.mute[0]?.value == false && report.exitCode == 0, "original input restored after the switch")
        check(report.defaultInputCallbacks == 1, "default-input callback counted: \(report.defaultInputCallbacks)")
    }

    // The same switch when the second process fails: restoration has to write, and writes to the saved input.
    do {
        let (backend, a, b) = fixture()
        b.mute[0]?.value = false
        backend.afterWrite = { backend, number in if number == 1 { backend.switchDefault(to: b.id) } }
        let report = probe(backend, external: FakeExternalWriter(backend: backend, fails: true)).run(uid: a.uid, allowRunning: false)
        check(backend.writes.map(\.device) == [a.uid, a.uid], "toggle and restoration both on the saved input: \(backend.writes)")
        check(backend.writes(to: b.uid) == 0 && b.mute[0]?.value == false, "replacement input untouched")
        check(a.mute[0]?.value == false && report.elements[0].restore == .ok("restored unmuted") && report.exitCode == 0, "restored after the switch: \(report.elements[0].restore)")
    }

    // Disconnect with the object ID reused by another input: no write to it, restore failure surfaced.
    do {
        let (backend, a, _) = fixture()
        let replacement = FakeDevice(id: a.id, uid: "fake-replacement", name: "Replacement")
        replacement.mute[0] = FakeMute(true, settable: true)
        backend.afterWrite = { backend, number in
            if number == 1 { backend.disconnect(a.id); backend.connect(replacement) }
        }
        let report = probe(backend).run(uid: a.uid, allowRunning: false)
        check(backend.writes(to: "fake-replacement") == 0 && replacement.mute[0]?.value == true, "reused object ID not written: \(backend.writes)")
        check(report.exitCode == 3 && render(report).contains { $0.contains("RESTORE FAILED") && $0.contains("is gone") }, "gone device surfaced")
    }

    // An interruption (signal) restores at once; later measurement writes are refused.
    do {
        let (backend, a, _) = fixture()
        var ledger: RestoreLedger?
        let p = probe(backend, external: FakeExternalWriter(backend: backend, interrupt: { _ = ledger?.restoreAll() }))
        p.onLedger = { ledger = $0 }
        let report = p.run(uid: a.uid, allowRunning: false)
        check(a.mute[0]?.value == false && report.exitCode == 0, "restored by the interruption")
        check(backend.writes.count == 2, "one toggle and one restoration, nothing after: \(backend.writes)")
        check(errorOf(ledger?.write(0, true)) == (.refused("restoration already ran")), "closed ledger refuses writes")
    }

    // Active mode refuses a busy or unknown device without writing.
    do {
        let (backend, a, _) = fixture()
        a.running = true
        check(probe(backend).run(uid: a.uid, allowRunning: false).exitCode == 2 && backend.writes.isEmpty, "running device refused")
        check(probe(backend).run(uid: "nope", allowRunning: false).exitCode == 2 && backend.writes.isEmpty, "unknown UID refused")
    }

    // Inventory and the watcher never write.
    do {
        let (backend, a, b) = fixture()
        let lines = inventory(backend)
        check(backend.writes.isEmpty, "inventory writes nothing")
        check(lines.contains("| main | writable | unmuted | settable 0.60 |"), "inventory row: \(lines)")
        check(lines.contains("| ch 1 | missing | – | missing |"), "inventory missing row")
        check(lines.first?.contains("Default input: Fake Built-in") == true, "inventory default input")

        let watcher = Watcher(backend: backend)
        watcher.start()
        _ = backend.externalSet(uid: a.uid, element: 0, value: true)
        watcher.drain()
        check(watcher.muteCallbacks == 1 && watcher.log.last?.contains("Fake Built-in main: muted") == true, "watcher sees an external mute: \(watcher.log)")
        backend.switchDefault(to: b.id)
        watcher.drain()
        check(watcher.defaultCallbacks == 1 && watcher.log.contains { $0.contains("default-input callback: default input Fake USB") }, "watcher sees the switch")
        _ = backend.externalSet(uid: a.uid, element: 0, value: false)
        _ = backend.externalSet(uid: b.uid, element: 0, value: false)
        watcher.drain()
        check(watcher.muteCallbacks == 2 && watcher.log.last?.contains("Fake USB main: unmuted") == true, "watcher follows the new default only: \(watcher.log)")
        backend.disconnect(b.id)
        watcher.drain()
        check(watcher.deviceListCallbacks == 1 && watcher.log.contains { $0.contains("removed Fake USB [fake-usb]") }, "watcher sees the disconnect: \(watcher.log)")
        check(watcher.defaultCallbacks == 2, "disconnect of the default fires a default-input callback")
        watcher.stop()
        check(backend.writes.isEmpty, "watcher writes nothing")
    }

    // The Core Audio backend refuses writes in read-only modes before calling Core Audio.
    check(errorOf(CoreAudioBackend(allowWrites: false).writeMute(kAudioObjectUnknown, 0, true)) == (.refused("this mode is read-only")),
          "read-only backend refuses writes")

    for failure in failures { print("FAIL \(failure)") }
    print("self-test: \(checks - failures.count)/\(checks) checks passed")
    return failures.isEmpty ? 0 : 1
}

// MARK: - Command line

func sysctlString(_ name: String) -> String {
    var size = 0
    guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return "?" }
    var bytes = [UInt8](repeating: 0, count: size)
    guard sysctlbyname(name, &bytes, &size, nil, 0) == 0 else { return "?" }
    return String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
}

func machineHeader(_ mode: String) -> [String] {
    let os = ProcessInfo.processInfo.operatingSystemVersion
    let version = "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion) (\(sysctlString("kern.osversion")))"
    return ["# Input mute probe (\(mode))",
            "Machine \(sysctlString("hw.model")) · macOS \(version) · \(ISO8601DateFormatter().string(from: Date()))"]
}

let usage = """
Usage:
  swift Scripts/probe_input_mute.swift                   read-only inventory of Core Audio inputs
  swift Scripts/probe_input_mute.swift --watch [secs]    read-only: print default-input, device-list and
                                                         mute callbacks while you switch and disconnect inputs (default 120 s)
  swift Scripts/probe_input_mute.swift --active <UID> [--timeout secs] [--allow-running]
                                                         toggle input mute on one TEST input and restore it
  swift Scripts/probe_input_mute.swift --self-test       fake devices; no Core Audio writes
"""

func fail(_ message: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(code)
}

nonisolated(unsafe) var signalSources: [DispatchSourceSignal] = []  // kept alive for the whole run

func main() -> Int32 {
    var args = Array(CommandLine.arguments.dropFirst())
    guard let mode = args.first else {
        let lines = machineHeader("inventory, read-only: no writes, no capture") + inventory(CoreAudioBackend(allowWrites: false))
        print(lines.joined(separator: "\n"))
        return 0
    }
    args.removeFirst()
    switch mode {
    case "--self-test":
        return selfTest()
    case "--watch":
        let seconds = args.first.flatMap(TimeInterval.init) ?? 120
        let backend = CoreAudioBackend(allowWrites: false)
        print((machineHeader("watch, read-only: no writes, no capture")).joined(separator: "\n"))
        print("For \(Int(seconds)) s: switch the default input in System Settings › Sound › Input, connect and",
              "disconnect the external inputs (unplug the USB microphone, put the AirPods in their case) and",
              "press their mute buttons. Ctrl-C ends early.\n")
        let started = Date()
        let watcher = Watcher(backend: backend)
        watcher.clock = { String(format: "+%6.1fs  ", Date().timeIntervalSince(started)) }
        watcher.start()
        var printed = 0
        let flush = {
            watcher.drain()
            for line in watcher.log[printed...] { print(line) }
            printed = watcher.log.count
            fflush(stdout)
        }
        signal(SIGINT, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        var interrupted = false
        source.setEventHandler { interrupted = true }
        source.resume()
        signalSources.append(source)
        while !interrupted && Date().timeIntervalSince(started) < seconds {
            spin(for: 0.2)
            flush()
        }
        watcher.stop()
        flush()
        print("\nCallbacks: default input \(watcher.defaultCallbacks), device list \(watcher.deviceListCallbacks), " +
              "mute of the default input \(watcher.muteCallbacks)")
        return 0
    case "--active":
        guard let uid = args.first, !uid.hasPrefix("--") else { fail(usage) }
        args.removeFirst()
        var timeout: TimeInterval = 2
        var allowRunning = false
        while let option = args.first {
            args.removeFirst()
            switch option {
            case "--timeout": timeout = args.first.flatMap(TimeInterval.init) ?? timeout; if !args.isEmpty { args.removeFirst() }
            case "--allow-running": allowRunning = true
            default: fail("unknown option \(option)\n\(usage)")
            }
        }
        let backend = CoreAudioBackend(allowWrites: true)
        let probe = ActiveProbe(backend: backend, external: ChildProcessWriter(), timeout: timeout)
        probe.onLedger = { ledger in
            for sig in [SIGINT, SIGTERM, SIGHUP] {
                signal(sig, SIG_IGN)
                let source = DispatchSource.makeSignalSource(signal: sig, queue: .global())
                source.setEventHandler {
                    let outcomes = ledger.restoreAll()
                    for (element, outcome) in outcomes {
                        print(outcome.isFailed ? "RESTORE FAILED on \(elementName(element)): \(outcome)" : "Restore \(elementName(element)): \(outcome)")
                    }
                    exit(outcomes.contains { $0.1.isFailed } ? 3 : 128 + sig)
                }
                source.resume()
                signalSources.append(source)
            }
        }
        print(machineHeader("active: toggles input mute on \(uid) only, then restores it; volume is never changed").joined(separator: "\n"))
        print("The second process is this probe run again; through `swift` it compiles first and may take a while.")
        let report = probe.run(uid: uid, allowRunning: allowRunning)
        print(render(report).joined(separator: "\n"))
        return report.exitCode
    case "--set-mute":
        // The second process of --active: writes one value to one device found by its UID.
        guard args.count == 3, let element = UInt32(args[1]), ["0", "1"].contains(args[2]) else { fail(usage) }
        let backend = CoreAudioBackend(allowWrites: true)
        guard let device = backend.inputDevices().first(where: { $0.uid == args[0] }) else { fail("no input device with UID \(args[0])") }
        switch backend.writeMute(device.id, element, args[2] == "1") {
        case .success: print("ok"); return 0
        case .failure(let error): fail("\(error)")
        }
    case "--help", "-h":
        print(usage)
        return 0
    default:
        fail("unknown mode \(mode)\n\(usage)")
    }
}

exit(main())
