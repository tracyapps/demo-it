import AppKit
import AVFoundation

// A small runner: each test is a name and a body that calls `check`.
@MainActor var failures = 0
@MainActor var checks = 0

@MainActor func check(_ ok: @autoclosure () -> Bool, _ what: @autoclosure () -> String, line: Int = #line) {
    checks += 1
    if !ok() { failures += 1; print("    ✗ line \(line): \(what())") }
}

@MainActor let prepare: [(String, () async throws -> Void)] = [("prepare", { @MainActor in _ = try Fixture.shared() })]
@MainActor let tests: [(String, () async throws -> Void)] = prepare + cutTests + syncTests + togetherTests + transcriptTests + soundTests + exportTests + pictureTests + measureTests + speedTests

setvbuf(stdout, nil, _IOLBF, 0)
guard ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] != nil else { fatalError("Run with tests/run.sh, so nothing is saved in your own Movies folder.") }
UserDefaults.standard.set(false, forKey: "autosave")
let picked = Array(CommandLine.arguments.dropFirst())
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
Task { @MainActor in
    for (name, body) in tests where picked.isEmpty ? !name.hasPrefix("measure") : picked.contains(where: { name.hasPrefix($0) }) {
        let before = failures, start = Date()
        do { try await body() } catch { failures += 1; print("    ✗ \(error)") }
        print("\(failures == before ? "✓" : "✗") \(name) (\(String(format: "%.1f", Date().timeIntervalSince(start))) s)")
    }
    print("\(checks) checks, \(failures) failed")
    exit(failures == 0 ? 0 : 1)
}
app.run()
