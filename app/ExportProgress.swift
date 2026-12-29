import AppKit
import AVFoundation
import SwiftUI
import UserNotifications

// Making a video or a tutorial page: how far along it is, stopping it, and what's shown while it runs and after.
// The export works from a copy of the edit, so editing goes on meanwhile.

// MARK: - The work

/// What an export is doing, told by the code that does it, from any thread. Each piece of work has a cost in
/// (rough) seconds, measured, so the bar moves at about the speed the time does.
final class ExportWork: @unchecked Sendable {
    enum Step: Int, CaseIterable, Sendable {
        case prepare, pictures, sound, clips, overlays, combine, finish

        /// Said when it goes wrong: "It stopped while …".
        var doing: String {
            switch self {
            case .prepare: "getting ready"
            case .pictures: "drawing the screenshots"
            case .sound: "mixing the sound"
            case .clips: "drawing the clips"
            case .overlays: "drawing the overlays"
            case .combine: "putting the picture together"
            case .finish: "finishing the file"
            }
        }
    }

    struct Unit: Sendable { let step: Step; let cost: Double; var done = 0.0 }
    struct Reading: Sendable { var fraction = 0.0; var step = Step.prepare; var number = 0; var count = 0; var extras = "" }

    private let lock = NSLock()
    private var units: [Unit] = []
    private var processes: [Process] = []
    private var stops: [Int: @Sendable () -> Void] = [:]
    private var nextStop = 0
    private var stopped = false
    private var place = Step.prepare
    /// What the last pass adds, for "Adding text and captions".
    private var extras = ""

    private func locked<T>(_ body: () throws -> T) rethrows -> T { lock.lock(); defer { lock.unlock() }; return try body() }

    /// Adds work to come. All of it is added before any starts, or the bar would have to go back.
    @discardableResult func plan(_ step: Step, cost: Double) -> Int {
        locked { units.append(Unit(step: step, cost: max(0.001, cost))); return units.count - 1 }
    }
    func describe(extras: String) { locked { self.extras = extras } }

    /// How much of one unit is done, 0 to 1. It never goes back.
    func set(_ unit: Int, _ fraction: Double) {
        guard fraction.isFinite else { return }
        locked { units[unit].done = max(units[unit].done, min(1, fraction)) }
    }
    func done(_ unit: Int) { set(unit, 1) }

    /// Runs one unit. If it fails, that's the step to name.
    func doing<T>(_ unit: Int, _ body: () throws -> T) throws -> T {
        try check()
        do { let out = try body(); done(unit); return out } catch {
            locked { if !stopped { place = units[unit].step } }
            throw isStopped ? CancellationError() : error
        }
    }
    func doing<T>(_ unit: Int, _ body: () async throws -> T) async throws -> T {
        try check()
        do { let out = try await body(); done(unit); return out } catch {
            fail(at: unit)
            throw isStopped ? CancellationError() : error
        }
    }
    private func fail(at unit: Int) { locked { if !stopped { place = units[unit].step } } }
    /// The step that failed.
    var failedStep: Step { locked { place } }

    var reading: Reading {
        locked {
            let all = units.reduce(0) { $0 + $1.cost }
            guard all > 0 else { return Reading() }
            var out = Reading(fraction: units.reduce(0) { $0 + $1.cost * $1.done } / all, extras: extras)
            // The first step with work left. Steps run in the order they're listed.
            let step = units.filter { $0.done < 1 }.map(\.step).min { $0.rawValue < $1.rawValue } ?? .finish
            let mine = units.filter { $0.step == step }
            out.step = step
            out.count = mine.count
            out.number = min(mine.count, mine.filter { $0.done >= 1 }.count + 1)
            return out
        }
    }

    // MARK: Stopping

    var isStopped: Bool { locked { stopped } }
    func check() throws { if isStopped { throw CancellationError() } }

    /// Stops FFmpeg and everything else at once. The export then removes what it made.
    func stop() {
        let (running, others): ([Process], [@Sendable () -> Void]) = locked {
            stopped = true
            return (processes, Array(stops.values))
        }
        for p in running where p.isRunning { p.terminate() }
        others.forEach { $0() }
        // FFmpeg tidies up when asked to stop. If it's stuck, it's ended anyway.
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
            for p in running where p.isRunning { kill(p.processIdentifier, SIGKILL) }
        }
    }

    /// Something to call on stop, until the returned number is given to `forget`.
    func onStop(_ body: @escaping @Sendable () -> Void) -> Int {
        let (n, now): (Int, Bool) = locked { nextStop += 1; stops[nextStop] = body; return (nextStop, stopped) }
        if now { body() }
        return n
    }
    func forget(_ n: Int) { locked { stops[n] = nil } }

    /// Starts a process unless the export was stopped, and keeps it so it can be.
    func start(_ process: Process) throws {
        try locked {
            if stopped { throw CancellationError() }
            try process.run()
            processes.append(process)
        }
    }
    func ended(_ process: Process) { locked { processes.removeAll { $0 === process } } }
}

// MARK: - Time left

/// How long is left, once that's steady. The number only goes down: when it turns out longer, the old one waits.
struct TimeLeft {
    private var guesses: [(at: Double, total: Double)] = []
    private(set) var shown: Double?
    private var asOf = 0.0

    mutating func add(elapsed: Double, fraction: Double) {
        guard fraction > 0.03, elapsed > 4 else { return }
        let total = elapsed / fraction
        guesses.append((elapsed, total))
        guesses.removeAll { elapsed - $0.at > 12 }
        let totals = guesses.map(\.total).sorted(), middle = totals[totals.count / 2]
        let left = max(0, middle - elapsed)
        if let old = shown {
            let now = max(0, old - (elapsed - asOf))
            // Far off: saying nothing is better than a number that's wrong.
            if left > now * 1.6 + 20 { shown = nil; guesses.removeAll() } else { shown = min(now, left); if left > now { shown = min(old, left) } }
            asOf = elapsed
        } else if let first = guesses.first, elapsed - first.at >= 5, totals.last! - totals.first! < middle * 0.12 {
            shown = left
            asOf = elapsed
        }
    }

    /// Rounded, so it isn't a stopwatch.
    static func text(_ s: Double) -> String {
        switch s {
        case ..<10: "A few seconds left"
        case ..<55: "About \(Int((s / 10).rounded(.up)) * 10) seconds left"
        case ..<90: "About a minute left"
        case ..<3570: "About \(Int((s / 60).rounded())) minutes left"
        default: "About \(Int(s / 3600)) h \(Int((s / 60).rounded()) % 60) min left"
        }
    }
}

// MARK: - The run

/// The export that's running or just ended. Kept apart from `EditorModel`, so the bar moving doesn't redraw the editor.
@MainActor
final class ExportRun: ObservableObject {
    struct Result: Equatable {
        /// The movie, or the page's folder.
        let url: URL
        var page = false
        /// Bytes, and the video's length in seconds.
        let size: Int64
        let length: Double
        let took: Double
        /// Said under the result, such as caption files that couldn't be saved.
        var note: String?
        var shows: URL { page ? url.appendingPathComponent("index.html") : url }
    }
    struct Failure: Equatable {
        let title: String
        let advice: String
        let details: String
    }
    enum Phase: Equatable { case idle, running, stopping, done(Result), failed(Failure) }

    @Published private(set) var phase = Phase.idle
    /// 0 to 1. Never goes back, and stays under 1 until the file is in place.
    @Published private(set) var fraction = 0.0
    @Published private(set) var step = ""
    @Published private(set) var elapsed = 0
    @Published private(set) var left: String?
    /// What's being made: "Demo.mp4".
    @Published private(set) var name = ""
    @Published var sheet = false
    /// Tell the person when it's done and demo it isn't in front.
    @Published var notify = UserDefaults.standard.bool(forKey: "export.notify")
    @Published private(set) var notifyBlocked = false

    private var work = ExportWork()
    private var task: Task<Void, Never>?
    private var ticker: Task<Void, Never>?
    private var started = Date()
    private var said = 0
    private let dock = DockProgress()

    var isRunning: Bool { phase == .running || phase == .stopping }
    var percent: Int { min(99, Int(fraction * 100)) }

    /// Starts an export, or shows the one that's running. `facts` go with the details of a failure.
    func start(name: String, facts: [(name: String, value: String)] = [], _ body: @escaping @MainActor (ExportWork) async throws -> Result) {
        guard !isRunning else { sheet = true; return }
        let work = ExportWork()
        self.work = work
        self.name = name
        phase = .running
        fraction = 0; step = "Getting ready"; elapsed = 0; left = nil; said = 0
        started = Date()
        sheet = true
        // Macs nap apps that aren't in front, and go to sleep, which would stop the export part way.
        let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Exporting a video")
        tick(work)
        task = Task {
            defer { ProcessInfo.processInfo.endActivity(awake) }
            do {
                let result = try await body(work)
                fraction = 1
                finish(.done(result))
            } catch {
                if work.isStopped || error is CancellationError {
                    finish(.idle)
                    sheet = false
                    say("Export canceled")
                } else {
                    finish(.failed(Self.failure(error, step: work.failedStep, facts: facts)))
                }
            }
        }
    }

    func cancel() {
        guard phase == .running else { return }
        phase = .stopping
        step = "Stopping"
        left = nil
        work.stop()
    }

    /// For quitting: stops and waits until everything it made is gone.
    func cancelAndWait() async {
        cancel()
        await task?.value
    }
    func wait() async { await task?.value }

    /// Bytes in a file, or in everything in a folder.
    nonisolated static func size(of url: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.fileSizeKey]
        let inside = (FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys))?.allObjects as? [URL]) ?? []
        return ([url] + inside).reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: keys).fileSize) ?? 0) }
    }

    func dismiss() {
        sheet = false
        if !isRunning { phase = .idle }
    }

    private func finish(_ end: Phase) {
        ticker?.cancel()
        left = nil
        phase = end
        dock.show(nil)
        switch end {
        case .done(let r): say("Exported \(r.page ? "the tutorial page" : r.url.lastPathComponent)"); tell("Export finished", r.url.lastPathComponent)
        case .failed(let f): say("\(f.title). \(f.advice)"); tell("Export didn’t finish", f.advice); if NSApp.isActive { sheet = true }
        default: break
        }
    }

    // MARK: Keeping up

    private func tick(_ work: ExportWork) {
        ticker?.cancel()
        ticker = Task {
            var time = TimeLeft()
            while !Task.isCancelled {
                let now = work.reading, t = Date().timeIntervalSince(started)
                fraction = max(fraction, min(0.99, now.fraction))
                if elapsed != Int(t) { elapsed = Int(t) }
                if phase == .running {
                    let words = Self.words(now)
                    if step != words { step = words }
                    time.add(elapsed: t, fraction: now.fraction)
                    let text = time.shown.map(TimeLeft.text)
                    if left != text { left = text }
                    announce(t)
                }
                dock.show(fraction)
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    /// VoiceOver hears each quarter, not every change. The bar itself can be read at any time.
    private func announce(_ t: Double) {
        let quarter = Int(fraction * 4)
        guard quarter > said, quarter < 4, t > 5 else { return }
        said = quarter
        say("Export \(quarter * 25) percent")
    }

    private func say(_ text: String) { AccessibilityNotification.Announcement(text).post() }

    nonisolated static func words(_ r: ExportWork.Reading) -> String {
        let of = r.count > 1 ? ", \(r.number) of \(r.count)" : ""
        switch r.step {
        case .prepare: return "Getting ready"
        case .pictures: return "Drawing screenshots" + of
        case .sound: return "Mixing sound"
        case .clips: return "Drawing clips" + of
        case .overlays: return "Drawing overlays" + of
        case .combine: return r.extras.isEmpty ? "Putting it together" : r.extras
        case .finish: return "Finishing"
        }
    }

    // MARK: When it goes wrong

    /// Home-folder paths start with ~, so a report doesn't carry someone's name.
    nonisolated static func shortened(_ s: String, home: String = NSHomeDirectory()) -> String { s.replacingOccurrences(of: home, with: "~") }

    nonisolated static func failure(_ error: Error, step: ExportWork.Step, facts: [(name: String, value: String)] = []) -> Failure {
        var raw = error.localizedDescription
        if case EditorError.exportFailed(let d) = error { raw = d }
        let text = raw + " " + String(describing: error)
        let advice: String
        if let e = error as? EditorError, case .missing = e { advice = raw } else if let e = error as? EditorError, case .invalidVideo = e { advice = raw
        } else if let e = error as? EditorError, case .exportUnavailable = e { advice = raw
        } else if text.contains("No space left") || text.contains("NSFileWriteOutOfSpaceError") || (error as? CocoaError)?.code == .fileWriteOutOfSpace {
            advice = "The disk is full. An export needs room for its working files as well as the video. Free some space, or save to another disk, then export again."
        } else if text.contains("Permission denied") || text.contains("Operation not permitted") || (error as? CocoaError)?.code == .fileWriteNoPermission {
            advice = "demo it isn’t allowed to save there. Choose another folder and export again."
        } else if text.contains("Read-only file system") || (error as? CocoaError)?.code == .fileWriteVolumeReadOnly {
            advice = "That disk can’t be written to. Choose another place and export again."
        } else if text.contains("No such file") || (error as? CocoaError)?.code == .fileReadNoSuchFile || (error as? CocoaError)?.code == .fileNoSuchFile {
            advice = "A file it needs is missing. Check that your recordings, and the folder you’re saving to, are still there."
        } else {
            advice = "Try exporting again. If it happens again, copy the details and report a bug from the Help menu."
        }
        let details = (["Export failed while \(step.doing)."] + facts.map { "\($0.name): \($0.value)" } + ["", raw.trimmingCharacters(in: .whitespacesAndNewlines)]).joined(separator: "\n")
        return Failure(title: "The export stopped while \(step.doing)", advice: shortened(advice), details: shortened(details))
    }

    // MARK: Notifications

    /// macOS only has a notification center for real apps, not for test programs.
    private static var center: UNUserNotificationCenter? {
        Bundle.main.bundleURL.pathExtension == "app" ? .current() : nil
    }

    /// Asks macOS only when the person turns this on, so its question comes when it's expected.
    func setNotify(_ on: Bool) {
        notify = on
        notifyBlocked = false
        UserDefaults.standard.set(on, forKey: "export.notify")
        guard on, let center = Self.center else { return }
        Task {
            let ok = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
            if !ok { notify = false; notifyBlocked = true; UserDefaults.standard.set(false, forKey: "export.notify") }
        }
    }

    private func tell(_ title: String, _ body: String) {
        guard !NSApp.isActive else { return }
        // Bounces the Dock icon once, which needs no permission.
        NSApp.requestUserAttention(.informationalRequest)
        guard notify, let center = Self.center else { return }
        Task {
            guard await center.notificationSettings().authorizationStatus == .authorized else { return }
            let note = UNMutableNotificationContent()
            note.title = title; note.body = body; note.sound = .default
            try? await center.add(UNNotificationRequest(identifier: "export", content: note, trigger: nil))
        }
    }
}

/// The app's icon with a bar across it while an export runs.
@MainActor
private final class DockProgress {
    private var view: Picture?
    private var last = -1

    func show(_ fraction: Double?) {
        let tile = NSApplication.shared.dockTile
        guard let fraction else {
            guard view != nil else { return }
            view = nil; last = -1
            tile.contentView = nil
            tile.display()
            return
        }
        let percent = Int(fraction * 100)
        guard percent != last else { return }
        last = percent
        if view == nil { view = Picture(frame: CGRect(origin: .zero, size: tile.size)); tile.contentView = view }
        view?.fraction = fraction
        tile.display()
    }

    private final class Picture: NSView {
        var fraction = 0.0
        override func draw(_ dirty: NSRect) {
            NSApp.applicationIconImage.draw(in: bounds)
            let bar = CGRect(x: bounds.width * 0.14, y: bounds.height * 0.13, width: bounds.width * 0.72, height: max(8, bounds.height * 0.1))
            NSColor.black.withAlphaComponent(0.75).setFill()
            NSBezierPath(roundedRect: bar, xRadius: bar.height / 2, yRadius: bar.height / 2).fill()
            let inner = bar.insetBy(dx: 2, dy: 2)
            let fill = CGRect(x: inner.minX, y: inner.minY, width: max(inner.height, inner.width * fraction), height: inner.height)
            NSColor.white.setFill()
            NSBezierPath(roundedRect: fill, xRadius: inner.height / 2, yRadius: inner.height / 2).fill()
        }
    }
}

// MARK: - What's shown

/// Progress, then the result or what went wrong. It can be hidden: the toolbar keeps showing how far along it is.
struct ExportSheet: View {
    @ObservedObject var run: ExportRun
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            switch run.phase {
            case .running, .stopping, .idle: running
            case .done(let result): done(result)
            case .failed(let failure): failed(failure)
            }
        }
        .padding(22)
        .frame(width: 440)
        .onChange(of: run.phase) { copied = false }
    }

    @ViewBuilder private var running: some View {
        title("Exporting \(run.name)")
        VStack(alignment: .leading, spacing: 8) {
            ProgressView(value: run.fraction)
                .progressViewStyle(.linear)
                .animation(reduceMotion ? nil : .linear(duration: 0.25), value: run.fraction)
                .accessibilityLabel("Export")
                .accessibilityValue("\(run.percent) percent, \(run.step)")
            HStack(alignment: .firstTextBaseline) {
                Text(run.step).lineLimit(1)
                Spacer(minLength: 12)
                Text("\(run.percent)%").monospacedDigit().accessibilityHidden(true)
            }
            .font(.system(size: 13, weight: .medium))
            HStack(alignment: .firstTextBaseline) {
                Text(run.left ?? " ")
                Spacer(minLength: 12)
                Text(clock(Double(run.elapsed))).monospacedDigit().accessibilityLabel("Time so far \(clock(Double(run.elapsed)))")
            }
            .font(.system(size: 12)).foregroundStyle(.secondary)
        }
        Text("You can keep editing. This export uses the project as it was when you started.")
            .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        VStack(alignment: .leading, spacing: 4) {
            Toggle("Notify me when it’s done", isOn: Binding(get: { run.notify }, set: { run.setNotify($0) }))
                .help("Shows a notification if you’re in another app when it finishes")
            if run.notifyBlocked {
                Text("Notifications are off for demo it. Turn them on in System Settings › Notifications.")
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        HStack {
            Button("Cancel Export") { run.cancel() }
                .disabled(run.phase == .stopping)
                .help("Stops and removes what was made so far. A file you were replacing stays as it was.")
            Spacer()
            Button("Hide") { run.sheet = false }.keyboardShortcut(.defaultAction)
                .help("Keep editing. Progress shows in the toolbar.")
        }
        // Escape hides it. Stopping the export takes a click on Cancel Export.
        .background { Button("") { run.sheet = false }.keyboardShortcut(.cancelAction).opacity(0).accessibilityHidden(true) }
    }

    @ViewBuilder private func done(_ r: ExportRun.Result) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(StepColor.pass).accessibilityHidden(true)
            title(r.page ? "Tutorial page exported" : "Video exported")
        }
        VStack(alignment: .leading, spacing: 4) {
            Text(r.url.lastPathComponent).font(.system(size: 13, weight: .medium)).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
            Text("\(ByteCountFormatter.string(fromByteCount: r.size, countStyle: .file)) · \(clock(r.length)) long · took \(clock(r.took))")
                .font(.system(size: 12)).foregroundStyle(.secondary)
            if let note = r.note {
                Text(note).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        HStack {
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([r.shows]) }
            Button(r.page ? "Open Page" : "Play") { NSWorkspace.shared.open(r.shows) }
            Spacer()
            Button("Done") { run.dismiss() }.keyboardShortcut(.defaultAction)
        }
        .background { Button("") { run.dismiss() }.keyboardShortcut(.cancelAction).opacity(0).accessibilityHidden(true) }
    }

    @ViewBuilder private func failed(_ f: ExportRun.Failure) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(StepColor.warn).accessibilityHidden(true)
            title(f.title)
        }
        Text(f.advice).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        Text("Nothing was saved, and any file you were replacing is unchanged.").font(.system(size: 12)).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        HStack {
            Button(copied ? "Copied" : "Copy Details") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(f.details, forType: .string)
                copied = true
                AccessibilityNotification.Announcement("Details copied").post()
            }
            .help("Copies what happened, for a bug report")
            Spacer()
            Button("Close") { run.dismiss() }.keyboardShortcut(.defaultAction)
        }
        .background { Button("") { run.dismiss() }.keyboardShortcut(.cancelAction).opacity(0).accessibilityHidden(true) }
    }

    private func title(_ s: String) -> some View {
        Text(s).font(.system(size: 17, weight: .semibold)).lineLimit(3).truncationMode(.middle)
            .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
    }

    private func clock(_ s: Double) -> String {
        let n = Int(s.rounded())
        return n >= 3600 ? String(format: "%d:%02d:%02d", n / 3600, n / 60 % 60, n % 60) : String(format: "%d:%02d", n / 60, n % 60)
    }
}

/// Beside Export while one runs, and after, until it's been looked at.
struct ExportButton: View {
    @ObservedObject var run: ExportRun

    var body: some View {
        switch run.phase {
        case .idle: EmptyView()
        case .running, .stopping:
            Button { run.sheet = true } label: {
                HStack(spacing: 6) {
                    ProgressView(value: run.fraction).progressViewStyle(.circular).controlSize(.small)
                    Text("\(run.percent)%").font(.system(size: 12, weight: .medium)).monospacedDigit()
                }
            }
            .accessibilityLabel("Export progress").accessibilityValue("\(run.percent) percent, \(run.step)")
            .help("Exporting \(run.name): \(run.step). Click for details or to cancel.")
        case .done(let r):
            Button { run.sheet = true } label: { Label("Exported", systemImage: "checkmark.circle.fill").font(.system(size: 11)) }
                .labelStyle(.titleAndIcon)
                .help("Exported \(r.url.lastPathComponent). Click to play it or show it in Finder.")
        case .failed:
            Button { run.sheet = true } label: { Label("Export Stopped", systemImage: "exclamationmark.triangle.fill").font(.system(size: 11)) }
                .labelStyle(.titleAndIcon)
                .help("The export didn’t finish. Click to see why.")
        }
    }
}

/// Holds the sheet, so its opening and closing doesn't redraw the editor.
struct ExportSheetHost: View {
    @ObservedObject var run: ExportRun
    var body: some View {
        Color.clear.accessibilityHidden(true)
            .sheet(isPresented: $run.sheet, onDismiss: { if !run.isRunning { run.dismiss() } }) { ExportSheet(run: run).allowsQuitting() }
    }
}
