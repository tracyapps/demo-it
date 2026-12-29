import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WebKit

// MARK: - Content

/// Everything the tutorial page says, gathered from the edit. The preview and the export build the same page from it.
struct TutorialContent {
    struct Step { let id: UUID; let number: Int; let title: String; let instruction: String; let alt: String; let start: Int }
    struct Said { let title: String; let text: String }
    /// A BCP 47 language tag, from the transcript's language.
    var lang = "en"
    var rtl = false
    var eyebrow = ""
    var title = ""
    var intro = ""
    var steps: [Step] = []
    var shape = VideoShape.vertical
    /// The video's length in frames.
    var frames = 0
    var said: [Said] = []
    var captions = ""
    /// The captions are the step instructions, because nothing else was there to make them from.
    var captionsAreSteps = false
    var chapters = ""
    var languageName = "English"
}

extension EditorModel {
    var pageTitle: String { edit.page.title.allSatisfy(\.isWhitespace) ? title : edit.page.title }

    func tutorialContent() -> TutorialContent {
        var page = TutorialContent()
        let locale = transcripts.locale ?? Locale.current
        page.lang = locale.identifier(.bcp47)
        page.rtl = locale.language.characterDirection == .rightToLeft
        page.languageName = locale.localizedString(forIdentifier: locale.identifier) ?? page.lang
        page.eyebrow = edit.page.eyebrow
        page.title = pageTitle
        page.intro = edit.page.intro
        page.frames = edit.count
        page.shape = edit.canvas
        let numbers = edit.stepNumbers
        page.steps = edit.orderedSteps.compactMap { step in
            numbers[step.id].map { .init(id: step.id, number: $0, title: step.title, instruction: step.instruction, alt: step.alt, start: step.start) }
        }
        // The transcript follows the video, whatever order the steps are in.
        let spans: [(String, Int, Int)] = edit.chapters.isEmpty ? [("", 0, edit.count)] : edit.stepsInTime.compactMap { step in
            edit.stepRange(step.id).map { (step.title, $0.first, $0.end) }
        }
        page.said = spans.compactMap { title, first, end in
            let words = transcriptWords(from: first, to: end)
            return words.isEmpty ? nil : .init(title: title, text: words.joined(separator: " "))
        }
        var items = edit.captions.filter { !$0.text.allSatisfy(\.isWhitespace) }
        if items.isEmpty { items = CaptionText.build(from: captionTiming.tokens(self), style: edit.captionStyle) }
        if items.isEmpty {
            items = edit.stepsInTime.compactMap { step in
                guard !step.instruction.allSatisfy(\.isWhitespace), let (first, end) = edit.stepRange(step.id) else { return nil }
                return CaptionItem(first: first, end: end, text: step.instruction)
            }
            page.captionsAreSteps = !items.isEmpty
        }
        page.captions = items.isEmpty ? "" : Subtitles.vtt(items, style: edit.captionStyle)
        var plain = CaptionStyle(); plain.maxChars = 10_000
        page.chapters = Subtitles.vtt(edit.stepsInTime.compactMap { step in
            edit.stepRange(step.id).map { CaptionItem(first: $0.first, end: $0.end, text: step.title) }
        }, style: plain)
        return page
    }
}

// MARK: - HTML

/// Plain HTML and CSS: no scripts, no outside files.
enum TutorialHTML {
    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// Typed line breaks become line breaks.
    private static func prose(_ text: String) -> String {
        escape(text.trimmingCharacters(in: .whitespacesAndNewlines)).replacingOccurrences(of: "\n", with: "<br>")
    }

    static func length(_ frames: Int) -> String {
        let seconds = Int((Double(frames) / Double(frameRate)).rounded())
        return seconds < 60 ? "\(seconds) s" : "\(seconds / 60) min" + (seconds % 60 == 0 ? "" : " \(seconds % 60) s")
    }

    static func alt(_ step: TutorialContent.Step) -> String {
        step.alt.allSatisfy(\.isWhitespace) ? "Screenshot for step \(step.number), \(step.title)" : step.alt
    }

    /// - Parameter image: where a step's screenshot is. - Parameter video: nil in the preview, which shows the poster instead.
    static func body(_ page: TutorialContent, image: (TutorialContent.Step) -> String?, poster: String?, video: String?) -> String {
        var out = "<main>\n<header>\n"
        if !page.eyebrow.allSatisfy(\.isWhitespace) { out += "<p class=\"eyebrow\">\(escape(page.eyebrow))</p>\n" }
        out += "<h1>\(escape(page.title))</h1>\n"
        out += "<p class=\"meta\">\(page.steps.count) step\(page.steps.count == 1 ? "" : "s") · \(length(page.frames)) video</p>\n"
        if !page.intro.allSatisfy(\.isWhitespace) { out += "<p class=\"intro\">\(prose(page.intro))</p>\n" }
        out += "</header>\n"
        if let video {
            out += "<div class=\"video\">\n<video controls playsinline preload=\"metadata\" width=\"\(page.shape.width)\" height=\"\(page.shape.height)\""
            if let poster { out += " poster=\"\(poster)\"" }
            out += " aria-label=\"\(escape(page.title))\">\n<source src=\"\(video)\" type=\"video/mp4\">\n"
            if !page.captions.isEmpty {
                out += "<track kind=\"captions\" src=\"captions.vtt\" srclang=\"\(escape(page.lang))\" label=\"\(page.captionsAreSteps ? "Step instructions" : escape(page.languageName))\" default>\n"
            }
            if !page.steps.isEmpty { out += "<track kind=\"chapters\" src=\"chapters.vtt\" srclang=\"\(escape(page.lang))\" label=\"Steps\">\n" }
            out += "<a href=\"\(video)\">Download the video</a>\n</video>\n</div>\n"
        } else if let poster {
            out += "<div class=\"video\"><img src=\"\(poster)\" width=\"\(page.shape.width)\" height=\"\(page.shape.height)\" alt=\"The video goes here when you export\"></div>\n"
        }
        if !page.steps.isEmpty {
            // role="list" keeps it a list in VoiceOver, which drops lists styled without markers.
            let shape = page.shape.aspect > 1.15 ? " wide" : page.shape.isSocial ? "" : " square"
            out += "<ol class=\"steps\(shape)\" role=\"list\">\n"
            for step in page.steps {
                out += "<li id=\"step-\(step.number)\"\(video == nil ? " data-step=\"\(step.id.uuidString)\"" : "")>\n<div class=\"words\">\n"
                out += "<h2><span class=\"number\"><span class=\"hidden\">Step </span>\(step.number)</span> \(escape(step.title))</h2>\n"
                if !step.instruction.allSatisfy(\.isWhitespace) { out += "<p>\(prose(step.instruction))</p>\n" }
                if let video {
                    let seconds = Double(step.start) / Double(frameRate)
                    let at = String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), seconds)
                    out += "<p class=\"watch\"><a href=\"\(video)#t=\(at)\">Watch from \(shortClock(frames: step.start))<span class=\"hidden\">, \(escape(step.title))</span></a></p>\n"
                } else {
                    out += "<p class=\"watch\"><a>Watch from \(shortClock(frames: step.start))</a></p>\n"
                }
                out += "</div>\n"
                if let source = image(step) {
                    out += "<img src=\"\(source)\" width=\"\(page.shape.width)\" height=\"\(page.shape.height)\" alt=\"\(escape(alt(step)))\" loading=\"lazy\">\n"
                }
                out += "</li>\n"
            }
            out += "</ol>\n"
        }
        if !page.said.isEmpty {
            out += "<details class=\"transcript\">\n<summary>Transcript</summary>\n"
            for said in page.said {
                if !said.title.isEmpty { out += "<h2>\(escape(said.title))</h2>\n" }
                out += "<p>\(escape(said.text))</p>\n"
            }
            out += "</details>\n"
        }
        return out + "</main>\n"
    }

    static func document(_ page: TutorialContent, body: String, head: String) -> String {
        """
        <!doctype html>
        <html lang="\(escape(page.lang))"\(page.rtl ? " dir=\"rtl\"" : "")>
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <meta name="color-scheme" content="light dark">
        <title>\(escape(page.title))</title>
        \(head)
        </head>
        <body>
        \(body)</body>
        </html>

        """
    }

    static let css = """
    /* The page follows the reader's light or dark setting. Change these to match your site. */
    :root {
      color-scheme: light dark;
      --page: #ffffff;
      --ink: #1d1d1f;
      --muted: #5f5f66;
      --surface: #f2f2f4;
      --accent: #0058b0;
      --line: #d9d9de;
      --number: #1d1d1f;
      --on-number: #ffffff;
      --measure: 46rem;
      --radius: 14px;
      --font: system-ui, -apple-system, "Segoe UI", Roboto, sans-serif;
    }

    @media (prefers-color-scheme: dark) {
      :root {
        --page: #161618;
        --ink: #f5f5f7;
        --muted: #a1a1aa;
        --surface: #232326;
        --accent: #7db8ff;
        --line: #3a3a3f;
        --number: #f5f5f7;
        --on-number: #161618;
      }
    }

    @media (prefers-contrast: more) {
      :root { --muted: var(--ink); --line: var(--ink); }
    }

    * { box-sizing: border-box; }

    body {
      margin: 0;
      background: var(--page);
      color: var(--ink);
      font: 1rem/1.55 var(--font);
      -webkit-text-size-adjust: 100%;
    }

    main {
      max-width: var(--measure);
      margin: 0 auto;
      padding: 2rem 1.5rem 4rem;
    }

    h1, h2, p { margin: 0; overflow-wrap: anywhere; }
    h1 { font-size: 1.9rem; line-height: 1.2; letter-spacing: -0.01em; text-wrap: balance; }
    h2 { font-size: 1.1rem; line-height: 1.4; }
    img, video { display: block; max-width: 100%; height: auto; }
    a { color: var(--accent); text-underline-offset: 0.15em; }
    :focus-visible { outline: 3px solid var(--accent); outline-offset: 3px; border-radius: 4px; }

    .eyebrow {
      margin-bottom: 0.4rem;
      color: var(--accent);
      font-size: 0.8rem;
      font-weight: 600;
      letter-spacing: 0.05em;
      text-transform: uppercase;
    }

    .meta { margin-top: 0.4rem; color: var(--muted); font-size: 0.9rem; }
    .intro { margin-top: 1rem; font-size: 1.05rem; }

    .video {
      margin: 1.5rem 0 1rem;
      border: 1px solid var(--line);
      border-radius: var(--radius);
      background: var(--surface);
      overflow: hidden;
    }
    .video > * { width: auto; max-height: min(65vh, 30rem); margin: 0 auto; }

    .steps { margin: 0; padding: 0; list-style: none; }
    .steps li {
      display: flex;
      justify-content: space-between;
      gap: 1.5rem;
      padding: 1.5rem 0;
      border-top: 1px solid var(--line);
      scroll-margin-top: 1rem;
    }
    .words { flex: 1; min-width: 0; padding-inline-start: 2.6rem; }
    .words h2 { position: relative; }
    .words p { margin-top: 0.35rem; }
    .number {
      position: absolute;
      inset-inline-start: -2.6rem;
      min-width: 1.7rem;
      height: 1.7rem;
      padding: 0 0.35rem;
      border-radius: 1rem;
      background: var(--number);
      color: var(--on-number);
      font-size: 0.85rem;
      line-height: 1.7rem;
      text-align: center;
    }
    .watch { font-size: 0.9rem; }
    .steps img {
      flex: none;
      width: 11rem;
      align-self: flex-start;
      border: 1px solid var(--line);
      border-radius: 10px;
    }

    /* The less tall the video, the more width its screenshots need to be read. */
    .steps.square img { width: 15rem; }
    .steps.wide img { width: 18rem; }

    .transcript { padding-top: 1.25rem; border-top: 1px solid var(--line); }
    .transcript summary { font-weight: 600; cursor: pointer; }
    .transcript h2 { margin-top: 1.25rem; font-size: 1rem; }

    /* Read by screen readers, not shown. */
    .hidden {
      position: absolute;
      width: 1px;
      height: 1px;
      overflow: hidden;
      clip-path: inset(50%);
      white-space: nowrap;
    }

    @media (max-width: 34rem) {
      .steps li { flex-direction: column; gap: 1rem; }
      .steps img { width: min(100% - 2.6rem, 16rem); margin-inline-start: 2.6rem; }
    }

    /* Beside the words, these would squeeze them sooner. A wide screenshot takes the full width. */
    @media (max-width: 44rem) {
      .steps.square li, .steps.wide li { flex-direction: column; gap: 1rem; }
      .steps.square img { width: min(100% - 2.6rem, 20rem); margin-inline-start: 2.6rem; }
      .steps.wide img { width: 100%; margin-inline-start: 0; }
    }

    @media print {
      .video, .watch { display: none; }
      .steps li { break-inside: avoid; }
    }

    """
}

// MARK: - Live preview

/// The page as it will export, with its scripts off and links going nowhere. Typing updates it in place.
struct TutorialPreview: NSViewRepresentable {
    @ObservedObject var model: EditorModel
    @ObservedObject var stills: StepStills
    let appearance: PageAppearance
    let selected: UUID?

    static let scheme = "demoit-page"

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKURLSchemeHandler {
        var html = ""
        var body = ""
        var images: [String: Data] = [:]
        var loaded = false
        var selected: UUID?
        weak var view: WKWebView?

        func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
            guard let url = task.request.url else { return }
            let name = url.lastPathComponent
            let page = name == "index.html"
            guard let data = page ? Data(html.utf8) : images[name],
                  let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: [
                    "Content-Type": page ? "text/html; charset=utf-8" : "image/jpeg", "Content-Length": "\(data.count)",
                  ]) else { task.didFailWithError(URLError(.fileDoesNotExist)); return }
            task.didReceive(response)
            task.didReceive(data)
            task.didFinish()
        }
        func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            action.request.url?.scheme == TutorialPreview.scheme && action.navigationType == .other ? .allow : .cancel
        }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { loaded = true; push(); scroll() }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { loaded = false; webView.reload() }

        /// Changes only the parts of the page that differ, so it keeps its place and its pictures.
        func push() {
            guard loaded, let view else { return }
            view.callAsyncJavaScript("""
                const next = document.createElement('body');
                next.innerHTML = html;
                const same = (a, b) => a.nodeType === b.nodeType && a.nodeName === b.nodeName;
                const update = (a, b) => {
                  if (a.nodeType !== 1) { if (a.nodeValue !== b.nodeValue) a.nodeValue = b.nodeValue; return; }
                  for (const { name, value } of [...b.attributes]) if (a.getAttribute(name) !== value) a.setAttribute(name, value);
                  for (const { name } of [...a.attributes]) if (!b.hasAttribute(name) && name !== 'open') a.removeAttribute(name);
                  const from = [...a.childNodes], to = [...b.childNodes];
                  to.forEach((node, i) => {
                    if (!from[i]) a.appendChild(node);
                    else if (same(from[i], node)) update(from[i], node);
                    else from[i].replaceWith(node);
                  });
                  from.slice(to.length).forEach(node => node.remove());
                };
                update(document.body, next);
                """, arguments: ["html": body], in: nil, in: .defaultClient) { _ in }
        }

        func scroll() {
            guard loaded, let view, let selected else { return }
            view.callAsyncJavaScript("document.querySelector(`[data-step=\"${id}\"]`)?.scrollIntoView({ block: 'nearest' })",
                                     arguments: ["id": selected.uuidString], in: nil, in: .defaultClient) { _ in }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(context.coordinator, forURLScheme: Self.scheme)
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.setAccessibilityLabel("Tutorial page preview")
        context.coordinator.view = view
        fill(context.coordinator)
        view.appearance = appearance.appearance
        view.load(URLRequest(url: URL(string: "\(Self.scheme)://preview/index.html")!))
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        let c = context.coordinator
        if view.appearance?.name != appearance.appearance?.name { view.appearance = appearance.appearance }
        let before = c.body
        fill(c)
        if c.body != before { c.push(); c.scroll() }
        if c.selected != selected { c.selected = selected; c.scroll() }
    }

    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) { view.stopLoading() }

    private func fill(_ c: Coordinator) {
        let page = model.tutorialContent()
        func name(_ id: UUID) -> String? { stills.stills[id].map { "\(id.uuidString)-\($0.revision).jpg" } }
        c.images = Dictionary(uniqueKeysWithValues: stills.stills.map { ("\($0.key.uuidString)-\($0.value.revision).jpg", $0.value.jpeg) })
        c.body = TutorialHTML.body(page, image: { name($0.id) }, poster: page.steps.first.flatMap { name($0.id) }, video: nil)
        c.html = TutorialHTML.document(page, body: c.body, head: "<style>\n\(TutorialHTML.css)</style>")
    }
}

// MARK: - Checks

/// One line of the accessibility check before a page is exported.
struct PageCheck: Identifiable {
    enum Result { case pass, review, none
        var label: String { switch self { case .pass: "Pass"; case .review: "Review"; case .none: "N/A" } }
    }
    let id: String
    let title: String
    let detail: String
    let result: Result
    /// Where Fix goes: a step, or the page's own details.
    var fix: Fix?
    enum Fix { case step(UUID), page, captions }
}

extension EditorModel {
    var pageChecks: [PageCheck] {
        var out: [PageCheck] = []
        let steps = edit.orderedSteps.filter(\.onPage)
        func named(_ list: [Chapter]) -> String {
            let numbers = edit.stepNumbers
            let n = list.compactMap { numbers[$0.id] }.map(String.init)
            return (n.count == 1 ? "step " : "steps ") + n.joined(separator: ", ")
        }
        func empty(_ s: String) -> Bool { s.allSatisfy(\.isWhitespace) }
        out.append(steps.isEmpty
            ? .init(id: "steps", title: "Steps", detail: "No steps on the page yet.", result: .review, fix: .page)
            : .init(id: "steps", title: "Steps", detail: "\(steps.count) on the page, as a numbered list with headings.", result: .pass))
        let untitled = pageTitle == "Untitled" || empty(pageTitle)
        out.append(.init(id: "title", title: "Page title", detail: untitled ? "Give the page a title." : "“\(pageTitle)”",
                         result: untitled ? .review : .pass, fix: .page))
        let plain = steps.filter { empty($0.title) || $0.title.range(of: #"^(Step|Chapter) \d+$"#, options: .regularExpression) != nil }
        if !steps.isEmpty {
            out.append(plain.isEmpty ? .init(id: "names", title: "Step titles", detail: "Every step has its own title.", result: .pass)
                : .init(id: "names", title: "Step titles", detail: "Still the placeholder on \(named(plain)).", result: .review, fix: .step(plain[0].id)))
            let silent = steps.filter { empty($0.instruction) }
            out.append(silent.isEmpty ? .init(id: "words", title: "Instructions", detail: "Every step says what to do.", result: .pass)
                : .init(id: "words", title: "Instructions", detail: "Missing on \(named(silent)).", result: .review, fix: .step(silent[0].id)))
            let missing = steps.filter { $0.altState == .missing }, drafts = steps.filter { $0.altState == .draft }, long = steps.filter { $0.altState == .long }
            if let first = missing.first ?? drafts.first ?? long.first {
                let parts = [missing.isEmpty ? nil : "Missing on \(named(missing)).", drafts.isEmpty ? nil : "Not checked yet on \(named(drafts)).",
                             long.isEmpty ? nil : "Over \(Chapter.altLimit) characters on \(named(long))."].compactMap { $0 }
                out.append(.init(id: "alt", title: "Alt text", detail: parts.joined(separator: " "), result: .review, fix: .step(first.id)))
            } else {
                out.append(.init(id: "alt", title: "Alt text", detail: "Every screenshot is described.", result: .pass))
            }
        }
        let states = speechSources.compactMap { transcripts.state(for: $0) }
        let transcribing = transcripts.modelState == .ready
        let waiting = states.contains { if case .queued = $0 { true } else if case .working = $0 { true } else { false } }
        let page = tutorialContent()
        if !edit.captions.isEmpty {
            out.append(.init(id: "captions", title: "Captions", detail: "From the Captions track, as a file readers can turn on or off.", result: .pass))
        } else if waiting {
            out.append(.init(id: "captions", title: "Captions", detail: transcribing ? "The transcript isn't finished. Wait for it, or the captions will be incomplete."
                              : "This hasn't been transcribed. Set up transcription in the Transcript panel to add captions.",
                             result: .review, fix: transcribing ? nil : .captions))
        } else if !page.said.isEmpty {
            out.append(.init(id: "captions", title: "Captions", detail: "Made from the transcript. Read through it for mistakes.", result: .pass, fix: .captions))
        } else if page.captionsAreSteps {
            out.append(.init(id: "captions", title: "Captions", detail: "No speech found, so the captions show each step's instruction.", result: .review, fix: .captions))
        } else {
            out.append(.init(id: "captions", title: "Captions", detail: "None: there's no transcript and no instructions to make them from.", result: .review, fix: .captions))
        }
        if waiting { out.append(.init(id: "transcript", title: "Transcript", detail: transcribing ? "Still being made on this Mac." : "Not made yet.", result: .review)) }
        else { out.append(page.said.isEmpty ? .init(id: "transcript", title: "Transcript", detail: "No speech was transcribed.", result: .none)
                   : .init(id: "transcript", title: "Transcript", detail: "On the page, grouped by step.", result: .pass)) }
        return out
    }

    func fix(_ check: PageCheck) {
        exportingPage = false
        switch check.fix {
        case .step(let id): viewMode = .steps; selectStep(id)
        case .page: viewMode = .steps; setSelection(nil, extra: [])
        case .captions: viewMode = .timeline; layout = .transcript
        case nil: break
        }
    }
}

// MARK: - Export

extension EditorModel {
    private static let folderKey = "export.pageFolder"
    static var pageFolder: URL {
        get {
            if let path = UserDefaults.standard.string(forKey: folderKey), FileManager.default.fileExists(atPath: path) {
                return URL(fileURLWithPath: path)
            }
            return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Movies/demo it")
        }
        set { UserDefaults.standard.set(newValue.path, forKey: folderKey) }
    }

    /// A folder that doesn't exist yet, so an earlier export (or anything edited in it) is never replaced.
    func newPageFolder(in parent: URL) -> URL {
        var name = pageTitle.components(separatedBy: CharacterSet(charactersIn: "/:\\\n")).joined(separator: "-")
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        name = String(name.prefix(80))
        if name.isEmpty { name = "Untitled" }
        var url = parent.appendingPathComponent("\(name) tutorial page")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = parent.appendingPathComponent("\(name) tutorial page \(n)"); n += 1
        }
        return url
    }

    /// Starts once the page's own sheet has closed, since a window shows one sheet at a time.
    func startPageExport() {
        guard let parent = pageParent else { return }
        pageParent = nil
        let length = Double(edit.count) / Double(frameRate)
        exporting.start(name: "“\(pageTitle)” tutorial page", facts: FeedbackReport.facts(self)) { work in
            let started = Date()
            let folder = try await self.writePage(to: parent, work: work)
            return .init(url: folder, page: true, size: ExportRun.size(of: folder), length: length, took: Date().timeIntervalSince(started))
        }
    }

    /// Makes the page folder. It's built beside its final place and moved there when complete, so a failed
    /// export leaves nothing half made.
    func writePage(to parent: URL, work progress: ExportWork = ExportWork()) async throws -> URL {
        let manager = FileManager.default
        let page = tutorialContent()
        let edit = edit, marks = hidden.contains(.input) ? [] : inputMarks
        let texts = hidden.contains(.text) ? [] : edit.texts
        let muted = hidden.contains(.audio), silences = micMutes
        try manager.createDirectory(at: parent, withIntermediateDirectories: true)
        let work = parent.appendingPathComponent(".demo-it-page-\(UUID().uuidString)")
        let images = work.appendingPathComponent("images")
        try manager.createDirectory(at: images, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: work) }

        let frames = try await EditFrames(edit: edit, marks: marks, texts: texts)
        // Captions come as a file the reader controls, so they aren't drawn into this video as well.
        let overlays = Render.overlays(for: texts, canvas: edit.canvas) + (page.captionsAreSteps ? [] : Render.stepCaptions(edit))
        let render = try await Render(edit: edit, muted: muted, silences: silences)
        let pictures = page.steps.map { _ in progress.plan(.pictures, cost: 0.4) }
        let plan = render.plan(progress, overlays: overlays, inputs: marks)
        for (i, step) in page.steps.enumerated() {
            try await progress.doing(pictures[i]) {
                guard let chapter = edit.chapters.first(where: { $0.id == step.id }),
                      let data = EditFrames.jpeg(try await frames.image(at: edit.stillFrame(chapter))) else {
                    throw EditorError.exportFailed("Couldn't draw the screenshot for step \(step.number).")
                }
                try data.write(to: images.appendingPathComponent("step-\(step.number).jpg"))
                if i == 0 { try data.write(to: work.appendingPathComponent("poster.jpg")) }
            }
        }
        try await render.export(to: work.appendingPathComponent("video.mp4"), overlays: overlays, inputs: marks, work: progress, plan: plan)

        func write(_ text: String, _ name: String) throws {
            try text.write(to: work.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        if !page.captions.isEmpty { try write(page.captions, "captions.vtt") }
        if !page.steps.isEmpty { try write(page.chapters, "chapters.vtt") }
        try write(TutorialHTML.css, "style.css")
        let body = TutorialHTML.body(page, image: { "images/step-\($0.number).jpg" }, poster: page.steps.isEmpty ? nil : "poster.jpg", video: "video.mp4")
        try write(TutorialHTML.document(page, body: body, head: "<link rel=\"stylesheet\" href=\"style.css\">"), "index.html")
        try progress.check()
        let folder = newPageFolder(in: parent)
        try manager.moveItem(at: work, to: folder)
        return folder
    }
}

/// Checks the page, then exports it as a folder. Nothing here blocks an export except having no steps.
struct PageExportSheet: View {
    @ObservedObject var model: EditorModel
    @State private var folder = EditorModel.pageFolder
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let checks = model.pageChecks
        let review = checks.filter { $0.result == .review }.count
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Export Tutorial Page").font(.system(size: 17, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Text("A folder with the page, its styles, the video, captions and screenshots. Plain HTML, no scripts.")
                    .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("Accessibility check").font(.system(size: 12, weight: .semibold)).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Text(review == 0 ? "Nothing to review" : "\(review) to review").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                .padding(.bottom, 6)
                ForEach(checks) { check in
                    Divider()
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            CheckBadge(result: check.result).frame(width: 74, alignment: .leading)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(check.title).font(.system(size: 12, weight: .medium))
                                Text(check.detail).font(.system(size: 11)).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .accessibilityElement(children: .combine)
                        Spacer(minLength: 8)
                        if check.result == .review, check.fix != nil {
                            Button("Fix") { model.fix(check) }.controlSize(.small).accessibilityLabel("Fix \(check.title)")
                        }
                    }
                    .padding(.vertical, 7)
                }
                Divider()
                Text("Flashing and color contrast inside your recording aren't checked.")
                    .font(.system(size: 11)).foregroundStyle(.secondary).padding(.top, 8)
            }
            HStack(alignment: .firstTextBaseline) {
                Text("Save in").font(.system(size: 12)).foregroundStyle(.secondary)
                Text(model.newPageFolder(in: folder).path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                    .font(.system(size: 12)).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                Spacer()
                Button("Change…", action: change)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Export") {
                    EditorModel.pageFolder = folder
                    model.pageParent = folder
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!model.edit.chapters.contains(where: \.onPage))
            }
        }
        .padding(22)
        .frame(width: 520)
    }

    private func change() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = folder
        panel.prompt = "Choose"
        panel.message = "Choose where to put the tutorial page's folder."
        if panel.runAllowingQuit() == .OK, let url = panel.url { folder = url }
    }
}

struct CheckBadge: View {
    let result: PageCheck.Result
    var body: some View {
        Label(result.label, systemImage: symbol)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(result == .pass ? StepColor.pass : result == .review ? StepColor.warn : .secondary)
    }
    private var symbol: String {
        switch result { case .pass: "checkmark"; case .review: "exclamationmark.triangle"; case .none: "minus" }
    }
}
