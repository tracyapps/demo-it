import AppKit
import AVFoundation
import SwiftUI

// MARK: - Colors

/// Status colors that keep 4.5:1 on the panels in light and dark.
enum StepColor {
    private static func pair(_ light: UInt32, _ dark: UInt32) -> Color {
        func color(_ v: UInt32) -> NSColor {
            NSColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
        }
        return Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? color(dark) : color(light) })
    }
    static let pass = pair(0x1E7F3A, 0x5EDB8A)
    static let warn = pair(0x9A5800, 0xF5C451)
}

// MARK: - The view

/// Writes the tutorial page: the steps on the left, the selected one in the middle, the page itself on the right.
struct StepsView: View {
    @ObservedObject var model: EditorModel
    @AppStorage("steps.list") private var list = 332.0
    @AppStorage("steps.editor") private var editor = 360.0

    private func width(_ value: Binding<Double>) -> Binding<CGFloat> {
        Binding(get: { CGFloat(value.wrappedValue) }, set: { value.wrappedValue = Double($0) })
    }

    var body: some View {
        HStack(spacing: 0) {
            StepList(model: model, stills: model.stills).frame(width: list)
            Splitter(axis: .horizontal, value: width($list), range: 260...420, name: "steps list width", reset: 332)
            Group {
                if let step = model.selectedStep { StepEditor(model: model, stills: model.stills, step: step) }
                else { PageDetails(model: model) }
            }
            .frame(width: editor)
            Splitter(axis: .horizontal, value: width($editor), range: 300...460, name: "step editor width", reset: 360)
            PagePreviewCard(model: model).frame(minWidth: 240, maxWidth: .infinity)
        }
        .onAppear { model.enterSteps() }
        .onReceive(model.$edit) { _ in model.stills.refresh(model) }
        .onReceive(model.$hidden) { _ in model.stills.refresh(model) }
        .onReceive(model.$events) { _ in model.stills.refresh(model) }
    }
}

// MARK: - List

struct StepBadge: View {
    let number: Int?
    let color: Int
    var body: some View {
        Group {
            if let number { Text("\(number)").font(.system(size: 11, weight: .bold)).lineLimit(1).minimumScaleFactor(0.6) }
            else { Image(systemName: "eye.slash").font(.system(size: 9, weight: .bold)) }
        }
        // Near-black reads at 4.5:1 or better on all three step colors; white doesn't.
        .foregroundStyle(Color(red: 0.05, green: 0.05, blue: 0.06))
        .frame(width: 20, height: 20)
        .background(EditorModel.chapterColors[color % EditorModel.chapterColors.count], in: .circle)
        .accessibilityHidden(true)
    }
}

struct StepAltStatus: View {
    let chapter: Chapter
    var label: String {
        switch chapter.altState {
        case .missing: "Needs alt text"
        case .draft: "Check alt text"
        case .long: "Alt text is long"
        case .ready: "Alt text"
        }
    }
    var body: some View {
        Label(label, systemImage: chapter.altState == .ready ? "checkmark" : "exclamationmark.triangle")
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(chapter.altState == .ready ? StepColor.pass : StepColor.warn)
    }
}

struct StepList: View {
    @FollowsPlayhead var model: EditorModel
    @ObservedObject var stills: StepStills
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let steps = model.edit.orderedSteps
        EditorPanel(title: "Steps", subtitle: steps.isEmpty ? nil : "\(steps.count) · \(shortClock(frames: model.edit.count))", scrolls: false) {
            Button("Page Details") { model.setSelection(nil, extra: []) }
                .controlSize(.small)
                .disabled(model.selectedStep == nil)
                .help("The page's title and introduction")
        } content: {
            if steps.isEmpty {
                empty
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 10) {
                            ForEach(Array(steps.enumerated()), id: \.element.id) { index, step in
                                StepCard(model: model, step: step, index: index, total: steps.count, image: stills.stills[step.id]?.image)
                                    .id(step.id)
                            }
                        }
                        .padding(.horizontal, 14).padding(.vertical, 4)
                    }
                    .onChange(of: model.selection) {
                        guard let id = model.selectedStep?.id else { return }
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { proxy.scrollTo(id) }
                    }
                }
                if model.edit.pageOrderDiffers {
                    HStack {
                        Text("The page's order differs from the video.").font(.system(size: 11)).foregroundStyle(.secondary)
                        Spacer()
                        Button("Use Video Order") { model.useVideoOrder() }.controlSize(.small)
                    }
                    .padding(.horizontal, 16).padding(.top, 8)
                }
                addButton.padding(14)
            }
        }
    }

    private var addButton: some View {
        Button { model.addChapter() } label: {
            HStack(spacing: 6) {
                Image(systemName: "plus")
                Text("Add step at playhead")
                Text(KeyMap.shared.label(.addStep)).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
        }
        .controlSize(.large)
        .disabled(model.edit.clips.isEmpty)
        .accessibilityLabel("Add step at playhead, \(clock(frames: model.frame))")
        .help("Starts a new step at \(clock(frames: model.frame))")
    }

    private var empty: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(model.edit.clips.isEmpty ? "Record or import a clip first. Then split it into steps here."
                 : "Steps split the video into parts and become the tutorial page. Play the video and press \(KeyMap.shared.label(.addStep)) where each step starts.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !model.edit.clips.isEmpty {
                StepPlayer(model: model, range: (0, max(1, model.edit.count)), height: 260)
                addButton
                if model.edit.clips.count > 1 {
                    Button("Make one step per clip (\(model.edit.clips.count))") { model.addStepsFromClips() }
                }
            }
        }
        .padding(16)
    }
}

struct StepCard: View {
    @ObservedObject var model: EditorModel
    let step: Chapter
    let index: Int
    let total: Int
    let image: CGImage?
    @State private var targeted = false
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let selected = model.selection == .chapter(step.id)
        let status = StepAltStatus(chapter: step)
        HStack(alignment: .top, spacing: 12) {
            StepThumbnail(image: image, size: StepThumbnail.size(model.edit.canvas.aspect))
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    StepBadge(number: model.edit.stepNumbers[step.id], color: step.color).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 5 }
                    Text(step.title.isEmpty ? "Untitled step" : step.title).font(.system(size: 13, weight: .semibold)).lineLimit(2)
                    Spacer(minLength: 4)
                    Text(shortClock(frames: step.start)).font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
                }
                Text(step.instruction.isEmpty ? "No instruction yet" : step.instruction)
                    .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2)
                HStack(spacing: 10) {
                    status
                    if !step.onPage { Text("Not on the page").font(.system(size: 11)).foregroundStyle(.secondary) }
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Brand.raised, in: .rect(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14)
            .strokeBorder(selected ? Brand.live : .primary.opacity(contrast == .increased ? 0.5 : 0.1), lineWidth: selected ? 2 : 1))
        .overlay(alignment: .top) {
            if targeted { Capsule().fill(Color.accentColor).frame(height: 4).offset(y: -7).accessibilityHidden(true) }
        }
        .contentShape(.rect(cornerRadius: 14))
        .onTapGesture { model.selectStep(step.id); model.refocus += 1 }
        .draggable(step.id.uuidString) {
            Text(step.title).font(.system(size: 12, weight: .semibold))
                .padding(.horizontal, 10).padding(.vertical, 6).background(Brand.panel, in: .capsule)
        }
        .dropDestination(for: String.self) { items, _ in
            guard let id = items.first.flatMap(UUID.init(uuidString:)), model.edit.chapters.contains(where: { $0.id == id }) else { return false }
            model.moveStep(id, to: index)
            model.selectStep(id)
            return true
        } isTargeted: { targeted = $0 }
        .contextMenu {
            Button("Move Up") { model.moveStep(step.id, by: -1) }.disabled(index == 0)
            Button("Move Down") { model.moveStep(step.id, by: 1) }.disabled(index == total - 1)
            Divider()
            Button(step.onPage ? "Leave Off the Page" : "Include on the Page") { model.changeStep(step.id) { $0.onPage.toggle() } }
            Button("Delete Step", role: .destructive) { model.deleteStep(step.id) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(model.stepSpoken(step))
        .accessibilityValue("Starts at \(shortClock(frames: step.start)). \(step.instruction.isEmpty ? "No instruction yet" : step.instruction) \(status.label).")
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
        .accessibilityAction { model.selectStep(step.id) }
        .accessibilityAction(named: "Move up") { model.moveStep(step.id, by: -1) }
        .accessibilityAction(named: "Move down") { model.moveStep(step.id, by: 1) }
        .accessibilityAction(named: step.onPage ? "Leave off the page" : "Include on the page") { model.changeStep(step.id) { $0.onPage.toggle() } }
        .accessibilityAction(named: "Delete") { model.deleteStep(step.id) }
    }
}

struct StepThumbnail: View {
    let image: CGImage?
    let size: CGSize

    /// The video's shape, with the area of a 54 × 96 vertical picture, and no side longer than 96.
    static func size(_ aspect: CGFloat) -> CGSize {
        let width = min(96, 96 * aspect, (54 * 96 * aspect).squareRoot())
        return CGSize(width: width.rounded(), height: (width / aspect).rounded())
    }

    var body: some View {
        ZStack {
            Rectangle().fill(.quaternary)
            // Until it's redrawn after the video's shape changes, the old picture fills the new shape.
            if let image {
                Image(decorative: image, scale: 1).resizable().interpolation(.high).scaledToFill()
                    .frame(width: size.width, height: size.height)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(.rect(cornerRadius: 8))
        .accessibilityHidden(true)
    }
}

// MARK: - Editor

/// A text field for one of a step's words. A run of typing undoes in one go, and the video isn't redrawn.
struct StepTextField: View {
    @ObservedObject var model: EditorModel
    let id: UUID
    let label: String
    let path: WritableKeyPath<Chapter, String>
    var lines: ClosedRange<Int> = 1...1
    var showsLabel = true
    var focusOnRequest = false

    var body: some View {
        WordsField(model: model, label: label, lines: lines, showsLabel: showsLabel, focus: focusOnRequest ? $model.focusStepTitle : .constant(false),
                   get: { model.edit.chapters.first { $0.id == id }?[keyPath: path] ?? "" },
                   set: { text in
                       model.changeStep(id, undoable: false) {
                           $0[keyPath: path] = text
                           if path == \.alt { $0.altDraft = false }
                       }
                   })
        .id(id)
    }
}

struct WordsField: View {
    @ObservedObject var model: EditorModel
    let label: String
    var lines: ClosedRange<Int> = 1...1
    var showsLabel = true
    var prompt = ""
    var focus: Binding<Bool> = .constant(false)
    let get: () -> String
    let set: (String) -> Void
    /// What this field last wrote. Anything else there means an undo or a suggestion came between, so typing starts a new undo step.
    @State private var wrote: String?
    @FocusState private var focused: Bool

    private var text: Binding<String> {
        Binding(get: get, set: { next in
            guard next != get() else { return }
            if wrote != get() { model.checkpoint() }
            wrote = next
            set(next)
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if showsLabel { Text(label).foregroundStyle(.secondary).accessibilityHidden(true) }
            TextField(label, text: text, prompt: Text(prompt), axis: lines.upperBound > 1 ? .vertical : .horizontal)
                .lineLimit(lines)
                .labelsHidden()
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .padding(.horizontal, 10).padding(.vertical, 7)
                .background(.primary.opacity(0.05), in: .rect(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(focused ? Color.accentColor : .primary.opacity(0.18), lineWidth: focused ? 2 : 1))
                .focused($focused)
                .accessibilityLabel(label)
                .onSubmit { model.refocus += 1 }
                .onExitCommand { model.refocus += 1 }
                .onChange(of: focused) { if !focused { wrote = nil } }
                .onChange(of: focus.wrappedValue, initial: true) {
                    guard focus.wrappedValue else { return }
                    // After the field for a new step is on screen.
                    Task { try? await Task.sleep(for: .milliseconds(60)); focused = true; focus.wrappedValue = false }
                }
        }
    }
}

struct StepEditor: View {
    @ObservedObject var model: EditorModel
    @ObservedObject var stills: StepStills
    let step: Chapter

    private func flag(_ path: WritableKeyPath<Chapter, Bool>) -> Binding<Bool> {
        Binding(get: { step[keyPath: path] }, set: { on in model.changeStep(step.id) { $0[keyPath: path] = on } })
    }

    var body: some View {
        let range = model.edit.stepRange(step.id) ?? (0, 1)
        EditorPanel(title: step.title.isEmpty ? "Untitled step" : step.title, scrolls: true) {
            HStack(spacing: 8) {
                Text("\(shortClock(frames: range.first))–\(shortClock(frames: range.end))").monospacedDigit()
                    .accessibilityLabel("From \(shortClock(frames: range.first)) to \(shortClock(frames: range.end))")
                StepBadge(number: model.edit.stepNumbers[step.id], color: step.color)
            }
        } content: {
            StepTextField(model: model, id: step.id, label: "Step title", path: \.title, focusOnRequest: true)
            VStack(alignment: .leading, spacing: 8) {
                StepTextField(model: model, id: step.id, label: "What the viewer does", path: \.instruction, lines: 2...8)
                suggest("Suggest Instruction", help: "Writes it from the clicks and shortcuts recorded in this step, or from what was said") {
                    model.suggestInstruction(step.id)
                }
            }
            StepShot(model: model, step: step, range: range, image: stills.stills[step.id]?.image)
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Alt text for the screenshot").foregroundStyle(.secondary).accessibilityHidden(true)
                    Spacer()
                    Text("\(step.alt.count) / \(Chapter.altLimit)").font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(step.alt.count > Chapter.altLimit ? StepColor.warn : .secondary)
                        .accessibilityLabel("\(step.alt.count) of \(Chapter.altLimit) characters")
                }
                StepTextField(model: model, id: step.id, label: "Alt text for the screenshot", path: \.alt, lines: 2...8, showsLabel: false)
                if step.altState != .ready {
                    HStack(alignment: .firstTextBaseline) {
                        StepAltStatus(chapter: step)
                        if step.altState == .draft {
                            Text("Does it match the picture?").font(.system(size: 11)).foregroundStyle(.secondary)
                            Spacer()
                            Button("Looks Right") { model.changeStep(step.id) { $0.altDraft = false } }.controlSize(.small)
                        }
                    }
                }
                suggest("Suggest Alt Text", help: "Drafts it from the words in the screenshot") { model.suggestAlt(step.id) }
            }
            Divider()
            VStack(alignment: .leading, spacing: 10) {
                Toggle("Show caption in the video", isOn: flag(\.showCaption))
                    .help("Shows what the viewer does over the video for the whole step, in the caption style")
                Toggle("Include on the tutorial page", isOn: flag(\.onPage))
            }
            .toggleStyle(.switch)
            Divider()
            HStack(alignment: .bottom, spacing: 16) {
                TimecodeField(label: "Starts at", frames: range.first) { model.setStepStart(step.id, $0) }
                    .disabled(range.first == 0)
                    .help(range.first == 0 ? "The first step starts with the video" : "Where this step starts. The step before it ends there.")
                Picker("Color", selection: Binding(get: { step.color % 3 }, set: { model.setChapterColor(step.id, $0) })) {
                    Text("Blue").tag(0); Text("Orange").tag(1); Text("Teal").tag(2)
                }
            }
            DeleteButton(title: "Delete Step", detail: "The video stays.") { model.deleteStep(step.id) }
        }
    }

    private func suggest(_ title: String, help: String, _ action: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Button(action: action) { Label(title, systemImage: "sparkle") }
                .disabled(model.drafting != nil).help(help)
            if model.drafting == step.id { ProgressView().controlSize(.small).accessibilityLabel("Working") }
            else { Text("Runs on this Mac").font(.system(size: 11)).foregroundStyle(.secondary) }
        }
    }
}

/// The step's screenshot beside the video, to pick a better frame.
struct StepShot: View {
    @FollowsPlayhead var model: EditorModel
    let step: Chapter
    let range: (first: Int, end: Int)
    let image: CGImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Screenshot").foregroundStyle(.secondary).accessibilityAddTraits(.isHeader)
            let aspect = model.edit.canvas.aspect
            if model.edit.canvas.isSocial {
                HStack(alignment: .top, spacing: 14) {
                    VStack(alignment: .leading, spacing: 5) {
                        StepThumbnail(image: image, size: CGSize(width: (180 * aspect).rounded(), height: 180))
                        onPage
                    }
                    StepPlayer(model: model, range: range, height: 180)
                }
                HStack { buttons }
            } else {
                // Side by side, these would be too small to choose a frame from, so the video gets the full width.
                StepPlayer(model: model, range: range, height: 240)
                HStack(alignment: .top, spacing: 14) {
                    StepThumbnail(image: image, size: CGSize(width: min(132, (110 * aspect).rounded()), height: min(110, (132 / aspect).rounded())))
                    VStack(alignment: .leading, spacing: 8) { onPage; buttons }
                }
            }
        }
    }

    private var onPage: some View { Text("On the page").font(.system(size: 11)).foregroundStyle(.secondary) }

    @ViewBuilder private var buttons: some View {
        Button("Use This Frame") { model.setStill(step.id, model.frame) }
            .disabled(model.frame < range.first || model.frame >= range.end)
            .help("Takes the screenshot from the playhead")
        if step.still != nil {
            Button("Automatic") { model.setStill(step.id, nil) }.help("Takes it from the middle of the step")
        }
    }
}

/// A small live view of the video with a play button and a scrubber over `range`.
struct StepPlayer: View {
    @FollowsPlayhead var model: EditorModel
    let range: (first: Int, end: Int)
    /// As high as this, or as wide as there's room for if that's less.
    let height: CGFloat

    var body: some View {
        let full = CGSize(width: (height * model.edit.canvas.aspect).rounded(), height: height)
        VStack(alignment: .leading, spacing: 5) {
            Color.black
                .aspectRatio(model.edit.canvas.aspect, contentMode: .fit)
                .overlay {
                    GeometryReader { geometry in
                        let size = geometry.size
                        ZStack(alignment: .topLeading) {
                            PlayerSurface(player: model.player)
                            if !model.hidden.contains(.input) { InputMarksView(model: model, size: size) }
                            if !model.hidden.contains(.text) {
                                ForEach(model.edit.texts.filter { $0.first <= model.frame && model.frame < $0.end }) { TextOverlay(item: $0, canvas: model.edit.canvas, size: size) }
                            }
                        }
                        .frame(width: size.width, height: size.height)
                    }
                }
            .frame(maxWidth: full.width)
            .clipShape(.rect(cornerRadius: 8))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            HStack(spacing: 6) {
                Button { model.togglePlay(); model.refocus += 1 } label: { Image(systemName: model.rate == 0 ? "play.fill" : "pause.fill").frame(width: 14) }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(model.rate == 0 ? "Play" : "Pause")
                    .help("Play or pause, Space")
                Slider(value: Binding(get: { Double(min(range.end - 1, max(range.first, model.frame))) }, set: { model.player.pause(); model.seek(Int($0)) }),
                       in: Double(range.first)...Double(max(range.first + 1, range.end - 1)))
                    .controlSize(.mini)
                    .accessibilityLabel("Playhead")
                    .accessibilityValue(clock(frames: model.frame))
            }
            .frame(maxWidth: max(190, full.width))
            Text(clock(frames: model.frame)).font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary).accessibilityHidden(true)
        }
    }
}

// MARK: - Page

/// The page's own words, shown when no step is selected.
struct PageDetails: View {
    @ObservedObject var model: EditorModel

    private func field(_ label: String, _ path: WritableKeyPath<TutorialPage, String>, prompt: String = "", lines: ClosedRange<Int> = 1...1) -> some View {
        WordsField(model: model, label: label, lines: lines, prompt: prompt, get: { model.edit.page[keyPath: path] },
                   set: { text in model.changeWords { $0.page[keyPath: path] = text } })
    }

    var body: some View {
        EditorPanel(title: "Page details") {
            field("Page title", \.title, prompt: model.title)
            field("Line above the title", \.eyebrow, prompt: "Help · Color tokens")
            field("Introduction", \.intro, prompt: "What this shows, and who it's for", lines: 3...10)
            if !model.edit.chapters.isEmpty {
                Text("Select a step to edit it.").foregroundStyle(.secondary)
            }
        }
    }
}

/// The page in a browser-like frame.
struct PagePreviewCard: View {
    @ObservedObject var model: EditorModel
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                HStack(spacing: 6) { ForEach(0..<3, id: \.self) { _ in Circle().fill(.quaternary).frame(width: 9, height: 9) } }
                    .accessibilityHidden(true)
                Text("index.html").font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity).padding(.vertical, 4)
                    .background(.primary.opacity(0.05), in: .capsule)
                    .accessibilityHidden(true)
                Text("LIVE").font(.system(size: 10, weight: .semibold)).tracking(0.6).foregroundStyle(.secondary)
                    .accessibilityLabel("Live preview. It updates as you type.")
                    .help("Updates as you type. The video is added when you export.")
            }
            .padding(.horizontal, 14).padding(.vertical, 9)
            Divider()
            TutorialPreview(model: model, stills: model.stills, appearance: model.pageAppearance, selected: model.selectedStep?.id)
        }
        .background(Brand.raised)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Page preview")
    }
}
