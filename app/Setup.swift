import AppKit
import AVFoundation
import IOKit.hid
import SwiftUI

/// The macOS permissions demo it uses, checked and asked for in one place.
@MainActor
enum Permissions {
    enum Kind: String, CaseIterable, Identifiable {
        case screen, microphone, camera, input
        var id: String { rawValue }
        var title: String {
            switch self {
            case .screen: "Screen Recording"
            case .microphone: "Microphone"
            case .camera: "Camera"
            case .input: "Input Monitoring"
            }
        }
        var settingsName: String {
            switch self {
            case .screen: "Screen & System Audio Recording"
            case .microphone: "Microphone"
            case .camera: "Camera"
            case .input: "Input Monitoring"
            }
        }
        var purpose: String {
            switch self {
            case .screen: "Needed to record. demo it records only the display or area you choose."
            case .microphone: "Optional. Records your voice with the screen, when you pick a microphone in the capture bar."
            case .camera: "Optional. Records your camera with the screen, as a presenter overlay. Choose it on the capture bar or in Settings › Video."
            case .input: "Optional. Shows keyboard shortcuts such as ⌘S as badges in your video."
            }
        }
        var required: Bool { self == .screen }
        var symbol: String {
            switch self {
            case .screen: "rectangle.dashed.badge.record"
            case .microphone: "mic"
            case .camera: "video"
            case .input: "keyboard"
            }
        }
        var pane: String {
            let base = "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?"
            switch self {
            case .screen: return base + "Privacy_ScreenCapture"
            case .microphone: return base + "Privacy_Microphone"
            case .camera: return base + "Privacy_Camera"
            case .input: return base + "Privacy_ListenEvent"
            }
        }
    }

    static func granted(_ kind: Kind) -> Bool {
        switch kind {
        case .screen: CGPreflightScreenCaptureAccess()
        case .input: CGPreflightListenEventAccess()
        case .microphone: AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        case .camera: AVCaptureDevice.authorizationStatus(for: .video) == .authorized
        }
    }

    /// Asks macOS, which also adds demo it to the list in System Settings so there's a switch to turn on.
    static func request(_ kind: Kind) {
        switch kind {
        case .microphone:
            AVCaptureDevice.requestAccess(for: .audio) { _ in }
        case .camera:
            AVCaptureDevice.requestAccess(for: .video) { _ in }
        case .screen:
            _ = CGRequestScreenCaptureAccess()
        case .input:
            _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
            _ = CGRequestListenEventAccess()
            // Trying to listen also registers the app with Input Monitoring on some macOS versions.
            let callback: CGEventTapCallBack = { _, _, event, _ in Unmanaged.passUnretained(event) }
            if let probe = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
                                             eventsOfInterest: CGEventMask(1 << CGEventType.keyDown.rawValue),
                                             callback: callback, userInfo: nil) {
                CFMachPortInvalidate(probe)
            }
        }
    }

    /// Asks, then opens the right page of Privacy & Security.
    static func openSettings(_ kind: Kind) {
        // The microphone asks in its own dialog the first time; Settings is only needed after a no.
        if (kind == .microphone && AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined)
            || (kind == .camera && AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined) {
            request(kind)
            return
        }
        request(kind)
        if let url = URL(string: kind.pane) { NSWorkspace.shared.open(url) }
    }

    /// For adding the app by hand with the + button in System Settings.
    static func revealApp() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    /// macOS applies these permissions to an app only after it starts again.
    static func relaunch() {
        let url = Bundle.main.bundleURL
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }

    /// Whether the person said to record without shortcuts and not be asked again.
    static var skipInputPrompt: Bool {
        get { UserDefaults.standard.bool(forKey: "permissions.skipInput") }
        set { UserDefaults.standard.set(newValue, forKey: "permissions.skipInput") }
    }

    static var setupDone: Bool {
        get { UserDefaults.standard.bool(forKey: "setup.done") }
        set { UserDefaults.standard.set(newValue, forKey: "setup.done") }
    }
}

/// Goes through what demo it needs from macOS before the first recording, and stays reachable from
/// the Welcome window and the demo it menu.
struct SetupView: View {
    let done: () -> Void
    @State private var status: [Permissions.Kind: Bool] = [:]
    /// Turned on in System Settings after this launch: macOS wants a relaunch before it applies.
    @State private var asked: Set<Permissions.Kind> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Set up demo it").font(.system(size: 22, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                Text("macOS asks you to allow these in Privacy & Security. You can change them later in System Settings.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(Permissions.Kind.allCases) { kind in row(kind) }
            VStack(alignment: .leading, spacing: 4) {
                Text("What's recorded").font(.system(size: 12, weight: .semibold))
                Text("Clicks, key presses made with ⌘, ⌃ or ⌥ (plus Return, Escape and Tab), and modifier keys held during a click. Plain typing is never recorded, and nothing is recorded while a password field is active. Sound only when you pick a microphone or turn on system audio. Everything stays on this Mac.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if !asked.isEmpty {
                    Button("Relaunch demo it") { Permissions.relaunch() }
                        .help("macOS applies a new permission after the app starts again.")
                }
                Spacer()
                Button(allRequired ? "Done" : "Skip for Now") {
                    Permissions.setupDone = true
                    done()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 520)
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
        .onReceive(Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()) { _ in refresh() }
    }

    private var allRequired: Bool { Permissions.Kind.allCases.filter(\.required).allSatisfy { status[$0] == true } }

    private func refresh() {
        for kind in Permissions.Kind.allCases { status[kind] = Permissions.granted(kind) }
    }

    @ViewBuilder private func row(_ kind: Permissions.Kind) -> some View {
        let on = status[kind] == true
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: kind.symbol).font(.system(size: 20)).foregroundStyle(Brand.accentText)
                .frame(width: 28).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(kind.title).font(.system(size: 13, weight: .semibold))
                    Text(kind.required ? "Required" : "Optional").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Text(kind.purpose).font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if !on && asked.contains(kind) {
                    Text("Turned it on? Relaunch demo it so macOS applies it. Not in the list? Click + there and choose demo it.")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Show demo it in Finder") { Permissions.revealApp() }
                        .buttonStyle(.link).font(.system(size: 11))
                }
            }
            Spacer(minLength: 8)
            if on {
                Label("Allowed", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green).font(.system(size: 12, weight: .medium))
            } else {
                Button("Open Settings") {
                    asked.insert(kind)
                    Permissions.openSettings(kind)
                }
                .help("Asks macOS, then opens \(kind.settingsName) in System Settings.")
            }
        }
        .padding(12)
        .background(.primary.opacity(0.04), in: .rect(cornerRadius: 10))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(kind.title), \(kind.required ? "required" : "optional"), \(on ? "allowed" : "not allowed")")
    }
}
