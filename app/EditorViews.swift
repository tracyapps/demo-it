import AppKit
import AVFoundation
import SwiftUI

// MARK: - Window

struct EditorView: View {
    @ObservedObject var model: EditorModel
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if model.viewMode == .steps {
                StepsView(model: model)
            } else if model.viewMode == .storyboard {
                StoryboardView(model: model)
            } else if model.layout == .vertical {
                vertical
            } else {
                standard
            }
        }
        .frame(minWidth: 1100, minHeight: 700)
        .background(Brand.panel)
        .toolbar { EditorToolbar(model: model) }
        .toolbarBackground(Brand.panel, for: .windowToolbar)
        .toolbarBackgroundVisibility(.visible, for: .windowToolbar)
        .toolbar(removing: .title)
        .navigationTitle(model.title)
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear { focused = true; addPending() }
        .onReceive(NotificationCenter.default.publisher(for: .demoItClipsReady)) { _ in
            addPending()
        }
        .onChange(of: model.refocus) { focused = true }
        .onKeyPress(phases: .down) { press in handle(press) }
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: model.layout)
        .disabled(model.busy)
        .sheet(isPresented: $model.exportingPage, onDismiss: model.startPageExport) { PageExportSheet(model: model).allowsQuitting() }
        .background { ExportSheetHost(run: model.exporting) }
        .sheet(isPresented: $model.copyingProject) { ProjectCopySheet(model: model).allowsQuitting() }
    }

    private func addPending() {
        let pending = PendingClips.shared.take()
        model.add(pending.files, note: pending.note)
    }

    private var defaults: EditorModel.PanelPrefs { .defaults(model.layout) }

    private var prefs: Binding<EditorModel.PanelPrefs> {
        Binding(get: { model.panel }, set: { model.panel = $0 })
    }

    /// Transcript, preview and inspector side by side, with the timeline below.
    private var standard: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                if model.shows(.transcript) {
                    TranscriptPanel(model: model)
                        .frame(width: model.panel.left)
                    Splitter(axis: .horizontal, value: prefs.left, range: 240...600, name: "transcript width",
                             reset: defaults.left)
                }
                PreviewColumn(model: model, transport: false)
                    .frame(minWidth: 200, maxWidth: .infinity)
                if model.shows(.inspector) {
                    Splitter(axis: .horizontal, value: prefs.right, range: 280...520, inverted: true, name: "inspector width",
                             reset: defaults.right)
                    InspectorPanel(model: model)
                        .frame(width: model.panel.right)
                }
            }
            .frame(maxHeight: .infinity)
            if model.shows(.timeline) {
                Splitter(axis: .vertical, value: prefs.timeline, range: 180...560, inverted: true, name: "timeline height",
                         reset: defaults.timeline)
            } else {
                Rectangle().fill(Brand.hairline).frame(height: 1)
            }
            ToolRow(model: model)
            Rectangle().fill(Brand.hairline).frame(height: 1)
            if model.shows(.timeline) {
                TimelinePanel(model: model)
                    .frame(height: model.panel.timeline)
            }
        }
    }

    /// Every panel on the left, and the preview at the window's full height on the right. Made for vertical video.
    /// The preview column is only as wide as the picture at the full height (or narrower when the divider
    /// is dragged in), and the left column takes everything else, so there's never an empty gap between them.
    private var vertical: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let ready = size.width.isFinite && size.width > 0 && size.height.isFinite && size.height > 0
            let tall = max(240, (size.height - 64) * model.edit.canvas.aspect)
            // The left column keeps room for the inspector (and the transcript, when shown).
            let leftMin: CGFloat = model.shows(.transcript) ? 600 : 480
            let room = max(200, size.width - leftMin - 1)
            let previewWidth = ready ? min(model.panel.preview, tall, room) : 200
            let shown = Binding<CGFloat>(get: { previewWidth }, set: { model.panel.preview = $0 })
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    HStack(alignment: .top, spacing: 0) {
                        if model.shows(.transcript) {
                            // Never wider than leaves the inspector its minimum.
                            let leftWidth = max(0, size.width - previewWidth - 1)
                            TranscriptPanel(model: model).frame(width: min(model.panel.left, max(240, leftWidth - 300)))
                            if model.shows(.inspector) {
                                Splitter(axis: .horizontal, value: prefs.left, range: 240...600, name: "transcript width",
                                         reset: defaults.left)
                            }
                        }
                        if model.shows(.inspector) {
                            InspectorPanel(model: model).frame(minWidth: 280, maxWidth: .infinity)
                        } else {
                            Spacer(minLength: 0)
                        }
                    }
                    .frame(maxHeight: .infinity)
                    if model.shows(.timeline) {
                        Splitter(axis: .vertical, value: prefs.timeline, range: 180...560, inverted: true, name: "timeline height",
                                 reset: defaults.timeline)
                        ToolRow(model: model, transport: false)
                        Rectangle().fill(Brand.hairline).frame(height: 1)
                        TimelinePanel(model: model)
                            .frame(height: model.panel.timeline)
                    }
                }
                .frame(minWidth: 0, maxWidth: .infinity)
                Splitter(axis: .horizontal, value: shown, range: 200...max(200, min(tall, room)), inverted: true,
                         name: "preview width", reset: tall)
                PreviewColumn(model: model)
                    .frame(width: previewWidth, height: size.height)
            }
            .clipped()
        }
    }

    /// Single-key shortcuts, read from the keymap. They are off while a text field is being typed in.
    private func handle(_ press: KeyPress) -> KeyPress.Result {
        if NSApp.keyWindow?.firstResponder is NSText { return .ignored }
        let mods = press.modifiers.intersection([.shift, .control, .option, .command])
        let shift = mods.contains(.shift)
        if model.viewMode == .steps, let result = handleSteps(press, mods) { return result }
        if press.key == .space && mods.isEmpty { model.togglePlay(); return .handled }
        // This runs before the preview's own key handling, so it leaves the arrows to it when they move something there.
        if [.leftArrow, .rightArrow].contains(press.key), mods.isEmpty || mods == .shift, model.previewTakesArrows { return .ignored }
        if press.key == .leftArrow && (mods.isEmpty || mods == .shift) { model.step(shift ? -10 : -1); return .handled }
        if press.key == .rightArrow && (mods.isEmpty || mods == .shift) { model.step(shift ? 10 : 1); return .handled }
        if (press.key == .delete || press.key == .deleteForward) && mods.isEmpty { model.deleteSelection(); return .handled }
        if mods == .option, case .layer(let id) = model.selection, press.key == .upArrow || press.key == .downArrow {
            model.moveLayerRow(id, by: press.key == .upArrow ? 1 : -1)
            return .handled
        }
        if model.croppingLayer != nil && (press.key == .escape || press.key == .return) { model.endCrop(cancel: press.key == .escape); return .handled }
        if press.key == .escape { model.selection = nil; model.tool = .select; return .handled }
        guard mods.isEmpty || mods == .shift, let command = KeyMap.shared.command(for: press.characters) else { return .ignored }
        if shift && !command.takesShift { return .ignored }
        switch command {
        case .select: model.tool = .select
        case .blade: model.tool = .blade
        case .framing:
            model.tool = .framing
            if let i = model.selectedZoom { model.framingZoom = model.edit.zooms[i].id }
        case .text: model.tool = .text
        case .shuttleBack: model.shuttle(-1)
        case .shuttleStop: model.shuttle(0)
        case .shuttleForward: model.shuttle(1)
        case .nudgeBack: model.nudge(shift ? -10 : -1)
        case .nudgeForward: model.nudge(shift ? 10 : 1)
        case .timelineOut: model.zoomTimeline(1 / 1.5)
        case .timelineIn: model.zoomTimeline(1.5)
        case .fit: model.fit()
        case .addStep: model.addChapter()
        }
        return .handled
    }

    /// Keys that work differently in the Steps view: ↑/↓ move between steps, ⌥↑/⌥↓ reorder, Return edits the title.
    /// Tools and timeline keys do nothing there. Nil lets the usual handling go on.
    private func handleSteps(_ press: KeyPress, _ mods: EventModifiers) -> KeyPress.Result? {
        let vertical = press.key == .upArrow ? -1 : press.key == .downArrow ? 1 : 0
        if vertical != 0 && mods.isEmpty { model.selectStep(by: vertical); return .handled }
        if vertical != 0 && mods == .option { model.moveSelectedStep(by: vertical); return .handled }
        if press.key == .return && mods.isEmpty, model.selectedStep != nil { model.focusStepTitle = true; return .handled }
        guard mods.isEmpty || mods == .shift, let command = KeyMap.shared.command(for: press.characters) else { return nil }
        switch command {
        case .addStep, .shuttleBack, .shuttleStop, .shuttleForward: return nil
        case .nudgeBack: model.step(mods == .shift ? -10 : -1); return .handled
        case .nudgeForward: model.step(mods == .shift ? 10 : 1); return .handled
        default: return .ignored
        }
    }
}

/// Messages in the header, beside the title: hints fade after a few seconds, errors stay until dismissed.
struct StatusNote: View {
    @ObservedObject var model: EditorModel
    var body: some View {
        HStack(spacing: 6) {
            if model.busy { ProgressView().controlSize(.mini).accessibilityLabel("Working") }
            if !model.status.isEmpty {
                if model.statusIsError {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red).accessibilityHidden(true)
                }
                Text(model.status)
                    .font(.system(size: 11))
                    .foregroundStyle(model.statusIsError ? .primary : .secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 360, alignment: .leading)
                    .help(model.status)
                    .textSelection(.enabled)
                if model.statusIsError {
                    Button { model.status = "" } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)) }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Dismiss error")
                }
            }
        }
        .animation(.easeOut(duration: 0.2), value: model.status)
    }
}

// MARK: - Toolbar

struct EditorToolbar: ToolbarContent {
    @ObservedObject var model: EditorModel

    var body: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button { WindowOpener.shared.openWelcome() } label: { Label("Projects", systemImage: "square.grid.2x2") }
                .labelStyle(.iconOnly)
                .help("Show projects: start a new one or open a recent one")
                .accessibilityLabel("Show projects")
        }
        ToolbarItem(placement: .navigation) {
            ProjectTitle(model: model)
        }
        ToolbarItem(placement: .navigation) {
            StatusNote(model: model)
        }
        .sharedBackgroundVisibility(.hidden)
        ToolbarItem(placement: .principal) {
            Picker("View", selection: $model.viewMode) {
                Label("Storyboard", systemImage: "rectangle.grid.2x2").tag(EditorModel.ViewMode.storyboard)
                Label("Timeline", systemImage: "timeline.selection").tag(EditorModel.ViewMode.timeline)
                Label("Steps", systemImage: "list.number").tag(EditorModel.ViewMode.steps)
            }
            .pickerStyle(.segmented)
            .labelStyle(.titleAndIcon)
            .help("Storyboard shows clips as cards, ⌘1. Timeline shows tracks, ⌘2. Steps writes the tutorial page, ⌘3.")
        }
        ToolbarSpacer(.flexible)
        ToolbarItemGroup {
            Button { model.undo() } label: { Label("Undo", systemImage: "arrow.uturn.backward") }
                .disabled(!model.canUndo).help("Undo, ⌘Z")
            Button { model.redo() } label: { Label("Redo", systemImage: "arrow.uturn.forward") }
                .disabled(!model.canRedo).help("Redo, ⇧⌘Z")
        }
        ToolbarItem {
            if model.viewMode == .steps {
                Picker("Page preview appearance", selection: $model.pageAppearance) {
                    ForEach(PageAppearance.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .help("How the page preview looks. The page itself follows each reader's system setting.")
            } else {
                LayoutMenu(model: model).disabled(model.viewMode == .storyboard)
            }
        }
        ToolbarItem {
            // A split button: the main part records a screen clip, the arrow offers narration.
            Menu {
                Button("Record Narration…") { model.recordNarration() }
                    .accessibilityLabel("Record narration")
                Button("Record Camera…") { model.recordCamera() }
                    .accessibilityLabel("Record camera")
            } label: { Label("Add Clip", systemImage: "record.circle") } primaryAction: { model.addClip() }
                .labelStyle(.titleAndIcon)
                .menuStyle(.button)
                .fixedSize()
                .accessibilityLabel("Add Clip")
                .accessibilityHint("Records a new screen clip. Open the menu to record narration instead.")
                .help("Record a new clip and add it to this project, ⇧⌘N. The arrow records narration over the edit, ⌥⇧⌘N.")
        }
        if model.showsExport {
            ToolbarItem { ExportButton(run: model.exporting) }
        }
        ToolbarItem {
            Button("Export…", action: model.exportCurrent)
                .buttonStyle(.glassProminent)
                .disabled(model.edit.clips.isEmpty)
                .help(model.viewMode == .steps ? "Export the tutorial page, ⌘E" : "Export MP4, ⌘E")
        }
    }
}

/// The panel layouts, and which panels show in this one.
struct LayoutMenu: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        Menu {
            Picker("Layout", selection: $model.layout) {
                ForEach(EditorModel.Layout.allCases) { layout in
                    Text("\(layout.label)  ⌃\(layout.rawValue)").tag(layout).help(layout.help)
                }
            }
            .pickerStyle(.inline)
            Section("Panels in This Layout") {
                ForEach(EditorModel.Panel.allCases, id: \.self) { panel in
                    Toggle(panel.rawValue.capitalized, isOn: Binding(get: { model.shows(panel) }, set: { _ in model.toggle(panel) }))
                }
            }
            Divider()
            Button("Reset This Layout") { model.resetLayout() }
        } label: { Label(model.layout.label, systemImage: "rectangle.3.group") }
            .labelStyle(.titleAndIcon)
            .accessibilityLabel("Panel layout, \(model.layout.label)")
            .help("Panel layout: Edit ⌃1, Transcript ⌃2, Framing ⌃3, Review ⌃4, Vertical ⌃5. Drag the lines between panels to resize them.")
    }
}

/// The project name in the toolbar. Click it to rename; Return keeps the new name and Esc cancels.
struct ProjectTitle: View {
    @ObservedObject var model: EditorModel
    @State private var editing = false
    @State private var draft = ""
    @FocusState private var fieldFocused: Bool

    var body: some View {
        Group {
            if editing {
                TextField("Project name", text: $draft)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 220)
                    .focused($fieldFocused)
                    .onSubmit { commit() }
                    .onExitCommand { editing = false }
                    .onChange(of: fieldFocused) { if !fieldFocused && editing { commit() } }
                    .accessibilityLabel("Project name")
            } else {
                HStack(spacing: 8) {
                    Button { begin() } label: {
                        Text(model.title)
                            .font(.system(size: 13, weight: .semibold))
                            .lineLimit(1)
                            .frame(maxWidth: 260, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                    .help("Click to rename the project")
                    .accessibilityLabel("Project title, \(model.title)" + saveSpoken)
                    // A fixed slot, so the title doesn't shift when the dot or "Saved" appears.
                    SaveIndicator(state: model.saveState, file: model.fileURL)
                        .frame(width: 46, alignment: .leading)
                }
                .padding(.leading, 10)
                .padding(.trailing, 4)
                .accessibilityHint("Activate to rename")
            }
        }
    }

    private var saveSpoken: String {
        switch model.saveState {
        case .dirty: ", edited"
        case .saving: ", saving"
        case .saved: ", saved"
        case .clean: ""
        }
    }

    private func begin() {
        draft = model.title
        editing = true
        DispatchQueue.main.async { fieldFocused = true }
    }

    private func commit() {
        editing = false
        model.title = draft
    }
}

/// Beside the title: a dot while there are changes not yet saved, then "Saving…" and "Saved", which fade.
struct SaveIndicator: View {
    let state: EditorModel.SaveState
    let file: URL?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            switch state {
            case .dirty:
                Circle().fill(.secondary).frame(width: 6, height: 6)
                    .help(EditorModel.autosaveOn ? "Edited. Autosaves in a moment." : "Edited. Save with ⌘S.")
            case .saving:
                Text("Saving…").font(.system(size: 11)).foregroundStyle(.secondary)
            case .saved:
                Text("Saved").font(.system(size: 11)).foregroundStyle(.secondary)
                    .help(file.map { "Saved to \($0.path)" } ?? "Saved")
            case .clean:
                EmptyView()
            }
        }
        .transition(.opacity)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: state)
        .accessibilityHidden(true)
    }
}

// MARK: - Transcript

// MARK: - Preview

struct PreviewColumn: View {
    @ObservedObject var model: EditorModel
    /// Playback under the picture, for the layout whose tool row doesn't have it.
    var transport = true
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var panStart: CGSize?

    /// Cropping an overlay in the top half puts the notes at the bottom, off its handles.
    private var notesAtBottom: Bool {
        guard let id = model.croppingLayer, let layer = model.edit.layers.first(where: { $0.id == id }) else { return false }
        return layer.box.midY < 0.5
    }

    /// Points for one output pixel on this display, so 100% shows the export at its actual size.
    private var actualWidth: CGFloat { model.canvas.width / (NSScreen.main?.backingScaleFactor ?? 2) }

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { geometry in
                let area = geometry.size
                let fitWidth = max(1, min(area.width, area.height * model.edit.canvas.aspect))
                let fitScale = fitWidth / actualWidth
                let width = model.previewZoom.map { actualWidth * $0 } ?? fitWidth
                let size = CGSize(width: width, height: width / model.edit.canvas.aspect)
                let zoomed = size.width > area.width + 0.5 || size.height > area.height + 0.5
                let pan = clampedPan(model.previewPan, size: size, area: area)
                let drag = { (move: CGSize?) in
                    guard let move else { panStart = nil; return }
                    guard zoomed, model.tool != .framing else { return }
                    if panStart == nil { panStart = pan }
                    let start = panStart ?? .zero
                    model.previewPan = clampedPan(CGSize(width: start.width + move.width, height: start.height + move.height), size: size, area: area)
                }
                ZStack {
                    ClipOutside(model: model, stage: model.stage, size: size).offset(pan)
                    PreviewSurface(model: model, stage: model.stage, size: size, zoomed: zoomed, pan: drag)
                        .frame(width: size.width, height: size.height)
                        .clipShape(.rect(cornerRadius: zoomed ? 0 : 14))
                        .overlay(RoundedRectangle(cornerRadius: zoomed ? 0 : 14)
                            .strokeBorder(.primary.opacity(contrast == .increased ? 0.4 : 0.1)))
                        .shadow(color: .black.opacity(zoomed ? 0 : 0.2), radius: 18, y: 10)
                        .offset(pan)
                }
                .frame(width: area.width, height: area.height)
                // Zoomed in, the picture stops at its area; fitted, its shadow may use the margin.
                .clipShape(Rectangle().inset(by: zoomed ? 0 : -14))
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 2).onChanged { drag($0.translation) }.onEnded { _ in drag(nil) },
                         including: model.tool == .framing ? .subviews : .all)
                .overlay(alignment: notesAtBottom ? .bottom : .top) {
                    PreviewNotes(model: model).frame(maxWidth: max(120, area.width - 16)).padding(8)
                }
                .background(ZoomCatcher(onMagnify: { factor, _ in
                    let current = model.previewZoom ?? fitScale
                    let next = min(6, max(0.1, current * (1 + factor)))
                    model.previewZoom = next <= fitScale ? nil : next
                    if model.previewZoom == nil { model.previewPan = .zero }
                }))
                .onAppear { model.previewFitScale = fitScale }
                .onChange(of: fitScale) { model.previewFitScale = fitScale }
                .pointerStyle(zoomed && model.tool != .framing ? .grabIdle : nil)
            }
            .padding(14)
            if transport {
                Rectangle().fill(Brand.hairline).frame(height: 1)
                TransportBar(model: model).frame(maxWidth: .infinity).frame(height: 52).background(Brand.raised)
            }
        }
        .background(Brand.well)
    }

    private func clampedPan(_ pan: CGSize, size: CGSize, area: CGSize) -> CGSize {
        let mx = max(0, (size.width - area.width) / 2), my = max(0, (size.height - area.height) / 2)
        return CGSize(width: min(mx, max(-mx, pan.width)), height: min(my, max(-my, pan.height)))
    }
}

/// Catches trackpad pinches, and scrolls with ⌘ held, over the view it sits behind. Each gesture reports the
/// pointer position in that view, so zooming can stay anchored under the pointer.
struct ZoomCatcher: NSViewRepresentable {
    var onMagnify: (CGFloat, CGPoint) -> Void
    var onCommandScroll: ((CGFloat, CGPoint) -> Void)? = nil

    func makeNSView(context: Context) -> CatcherView {
        let view = CatcherView()
        view.onMagnify = onMagnify
        view.onCommandScroll = onCommandScroll
        return view
    }

    func updateNSView(_ view: CatcherView, context: Context) {
        view.onMagnify = onMagnify
        view.onCommandScroll = onCommandScroll
    }

    final class CatcherView: NSView {
        var onMagnify: (CGFloat, CGPoint) -> Void = { _, _ in }
        var onCommandScroll: ((CGFloat, CGPoint) -> Void)?
        private var monitor: Any?

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.magnify, .scrollWheel]) { [weak self] event in
                guard let self, let window = self.window, event.window === window else { return event }
                let point = self.convert(event.locationInWindow, from: nil)
                guard self.bounds.contains(point) else { return event }
                if event.type == .magnify {
                    self.onMagnify(event.magnification, point)
                    return nil
                }
                if event.modifierFlags.contains(.command), let scroll = self.onCommandScroll {
                    let dy = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 8
                    scroll(dy, point)
                    return nil
                }
                return event
            }
        }

        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }
}

/// What the preview has to say, over its top edge: why a click did nothing, that an overlay is being cropped, or
/// that the selected overlay isn't in the picture.
struct PreviewNotes: View {
    @FollowsPlayhead var model: EditorModel
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(spacing: 6) {
            if let id = model.croppingLayer { crop(id) }
            // The same note the timeline shows, when a locked or collapsed track's item is clicked here.
            if let note = model.lockNote {
                bar {
                    HStack(spacing: 10) {
                        Image(systemName: "lock.fill").accessibilityHidden(true)
                        Text(note.text).font(.system(size: 12, weight: .medium))
                        Button(model.locked.contains(note.track) ? "Unlock" : "Expand") { model.clearInactive(note.track) }
                            .controlSize(.small)
                    }
                }
            }
            if model.croppingLayer == nil, model.rate == 0, TogetherBar.shows(model) { bar { TogetherBar(model: model) } }
            // Not while playing, when overlays come and go.
            if model.rate == 0, let i = model.selectedLayer, !model.isOnScreen(model.edit.layers[i]) { away(model.edit.layers[i].id) }
        }
    }

    private func away(_ id: UUID) -> some View {
        let text = Text("\(model.overlayName(id)) isn’t on screen here").font(.system(size: 12, weight: .medium))
            .fixedSize(horizontal: false, vertical: true)
        let go = Button("Go to It") { model.goToOverlay(id) }
            .controlSize(.small)
            .accessibilityLabel("Go to \(model.overlayName(id))")
            .help("Moves the playhead to where \(model.overlayName(id)) shows")
        return bar {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { Image(systemName: "eye.slash").accessibilityHidden(true); text.fixedSize(); go }
                VStack(spacing: 6) { text.multilineTextAlignment(.center); go }
            }
        }
    }

    private func crop(_ id: UUID) -> some View {
        let title = HStack(spacing: 6) {
            Image(systemName: "crop").accessibilityHidden(true)
            Text("Cropping \(model.overlayName(id))").font(.system(size: 13, weight: .semibold)).fixedSize()
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        let buttons = HStack(spacing: 8) {
            Button("Cancel") { model.endCrop(cancel: true) }.help("Puts back the crop from before, Escape")
            Button("Done") { model.endCrop() }.buttonStyle(.borderedProminent).help("Keeps this crop, Return")
        }
        let hint = Text(hint(id)).font(.system(size: 11)).foregroundStyle(.secondary)
            .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        return bar {
            VStack(spacing: 6) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 16) { title; buttons }
                    VStack(spacing: 6) { title; buttons }
                }
                hint
            }
        }
        .accessibilityElement(children: .contain)
    }

    /// In Fill there's nothing to move until the picture is bigger than its box.
    private func hint(_ id: UUID) -> String {
        guard let layer = model.edit.layers.first(where: { $0.id == id }) else { return "" }
        var far = layer.crop
        far.x = 100_000; far.y = 100_000
        let most = model.limited(far, for: layer)
        return most.x < 1 && most.y < 1 ? "Drag a round handle outward to make the video bigger, then drag it to choose what shows."
                                        : "Drag the video to choose what shows. Drag a round handle to scale it."
    }

    private func bar(@ViewBuilder _ content: () -> some View) -> some View {
        content()
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(.regularMaterial, in: .rect(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.primary.opacity(contrast == .increased ? 0.7 : 0.15)))
    }
}

struct PreviewSurface: View {
    @FollowsPlayhead var model: EditorModel
    @ObservedObject var stage: ClipStage
    let size: CGSize
    /// Bigger than its area, so a drag on nothing moves the view.
    var zoomed = false
    /// Moves a zoomed-in preview by this much since the drag began. Nil when it ends.
    var pan: (CGSize?) -> Void = { _ in }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dragBox: CGRect?
    @State private var textSizes: [UUID: CGSize] = [:]
    @State private var textDragStart: CGPoint?
    /// The height each text needs, to show the ＋ when a set box height crops it.
    @State private var natural: [UUID: CGFloat] = [:]
    @State private var resizeStart: BoxStart?
    @State private var rotateStart: (angle: Double, rotation: Double)?
    private struct BoxStart { var width: CGFloat; var height: CGFloat; var centre: CGPoint }
    /// An overlay clip's box while it's being dragged, as shares of the frame. It's saved when the drag ends,
    /// so the video isn't rebuilt on every step of the drag.
    @State private var layerDraft: LayerDraft?
    @State private var layerStart: LayerDraft?
    /// The overlay a click would pick, under the pointer.
    @State private var hovered: UUID?
    @State private var pointer: CGPoint?
    @State private var overHandle = false
    @State private var press: Press?
    /// Where the picture is in the window. Presses are followed there, since the picture itself moves when it's panned.
    @State private var origin = CGPoint.zero
    private struct Press {
        var target: UUID?
        /// The main clip, when it's selected.
        var clip: UUID?
        var began = false
        var blocked = false
    }
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var snapX: CGFloat?
    @State private var snapY: CGFloat?
    @FocusState private var focused: Bool

    private var drawing: Bool { model.tool == .framing && !model.edit.clips.isEmpty }
    private var visibleTexts: [TextItem] { model.edit.texts.filter { $0.first <= model.frame && model.frame < $0.end } }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black
            PlayerSurface(player: model.player)
            LiveSurface(stage: stage).opacity(stage.showing ? 1 : 0).allowsHitTesting(false).accessibilityHidden(true)
            if model.guide { SafeAreaGuide(canvas: model.edit.canvas, size: size) }
            framingBox
            InputMarksView(model: model, size: size, draft: stage.draft)
            pickSurface
            layerBoxes
            clipElement
            layerElements
            if model.tool == .text && !model.locked.contains(.text) {
                // Text tool: click the picture to put new text there, starting at the playhead.
                Rectangle().fill(.black.opacity(0.001)).contentShape(Rectangle())
                    .onTapGesture { p in
                        model.addText(at: model.frame, point: CGPoint(x: p.x / size.width, y: p.y / size.height))
                        model.focusTextEditor = true
                    }
                    .pointerStyle(.horizontalText)
                    .accessibilityLabel("Text canvas")
                    .accessibilityHint("Click to add text here, starting at the playhead")
            }
            ForEach(visibleTexts) { item in textView(item) }
            if let (caption, look) = model.captionLook(at: model.frame, motion: !reduceMotion) {
                CaptionOverlay(look: look, style: model.edit.captionStyle, canvas: model.edit.canvas, size: size)
                    .opacity(model.hidden.contains(.caption) ? 0.3 : 1)
                    .allowsHitTesting(false)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Caption")
                    .accessibilityValue(caption.text)
            }
            StepCaptionView(model: model, size: size)
            snapGuides
            if drawing {
                Rectangle().fill(.black.opacity(0.001)).contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 4).onChanged { value in
                        dragBox = Self.box(from: value.startLocation, to: value.location, size: size)
                    }.onEnded { _ in
                        if let box = dragBox, box.width > 0.025, box.height > 0.025 { apply(box) }
                        dragBox = nil
                    })
                    .accessibilityLabel("Framing canvas")
                    .accessibilityHint("Drag around the detail to zoom into it")
                VStack {
                    Text(model.framingZoom == nil ? "Drag to frame a new 2-second zoom" : "Drag to redraw the framing")
                        .font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(.black.opacity(0.62), in: .capsule)
                        .padding(10)
                    Spacer()
                }
                .frame(width: size.width)
                .allowsHitTesting(false)
            }
            if let box = dragBox {
                let fitted = Zoom.fitted(box)
                FramingBoxShape(box: fitted, size: size,
                                label: String(format: "%.1f×", min(Zoom.maxScale, 1 / max(box.width, box.height))))
            }
            if model.croppingLayer == nil {   // Crop mode's own buttons can be down there.
                Button { model.guide.toggle() } label: {
                    Image(systemName: model.guide ? "rectangle.dashed.badge.record" : "rectangle.dashed")
                        .font(.system(size: 12)).foregroundStyle(.white)
                        .frame(width: 26, height: 26)
                        .background(.black.opacity(0.45), in: .circle)
                }
                .buttonStyle(.plain)
                .padding(8)
                .padding(.trailing, cornerHandleInUse ? Self.grab : 0)
                .frame(width: size.width, height: size.height, alignment: .bottomTrailing)
                .accessibilityLabel(model.guide ? "Hide safe-area guide" : "Show safe-area guide")
                .help(model.edit.canvas.isSocial ? "Safe-area guide: where social apps' buttons and captions cover the video. Preview only."
                      : "Safe-area guide: an even margin to keep text inside. Preview only.")
            }
        }
        .coordinateSpace(.named("previewFrame"))
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            if case .active(let p) = phase {
                model.pointerPoint = CGPoint(x: p.x / size.width, y: p.y / size.height)
                pointer = p
            } else { pointer = nil }
            updateHover()
        }
        .onChange(of: model.frame) { updateHover() }
        .onChange(of: model.focusPreview) { takeKeys() }
        .onChange(of: focused) { model.arrowsMove = focused }
        .onGeometryChange(for: CGPoint.self) { $0.frame(in: .global).origin } action: { origin = $0 }
        .contextMenu { previewMenu }
        .focusable()
        .focused($focused)
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow], phases: [.down, .repeat]) { press in
            nudgeText(press)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Preview, \(model.edit.canvas.spoken) output")
    }

    // MARK: Text

    private func placedText(_ item: TextItem, selected: Bool) -> some View {
        let movable = model.tool != .framing && !model.inactive(.text)
        return TextLabel(item: item, canvas: model.edit.canvas, scale: size.width / model.canvas.width, measured: { natural[item.id] = $0 })
            .onGeometryChange(for: CGSize.self) { $0.size } action: { textSizes[item.id] = $0 }
            .opacity(model.hidden.contains(.text) ? 0.3 : 1)
            .contentShape(Rectangle())
            .onTapGesture {
                guard !model.inactive(.text) else { model.noteInactive(.text); return }
                model.select(.text(item.id)); takeKeys()
            }
            // Measured in the frame's own fixed space: measuring in the text's space, which moves with the drag,
            // fed the movement back into itself and made the text jump.
            .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .named("previewFrame")).onChanged { value in
                if model.inactive(.text) { model.noteInactive(.text); return }
                guard movable, let i = model.edit.texts.firstIndex(where: { $0.id == item.id }) else { return }
                if textDragStart == nil {
                    model.checkpoint()
                    model.selection = .text(item.id)
                    textDragStart = CGPoint(x: item.x, y: item.y)
                }
                guard let start = textDragStart else { return }
                let raw = CGPoint(x: start.x + value.translation.width / size.width,
                                  y: start.y + value.translation.height / size.height)
                let snapped = snap(raw, item: item.id, free: NSEvent.modifierFlags.contains(.command))
                // Keep the whole text, as rotated, inside the frame.
                let half = halfExtent(item)
                withoutAnimation {
                    model.edit.texts[i].x = min(max(half.width, 1 - half.width), max(min(half.width, 0.5), snapped.x))
                    model.edit.texts[i].y = min(max(half.height, 1 - half.height), max(min(half.height, 0.5), snapped.y))
                }
            }.onEnded { _ in
                textDragStart = nil; snapX = nil; snapY = nil
                takeKeys()
            })
            .pointerStyle(model.inactive(.text) ? LockedCursor.style : movable ? .grabIdle : nil)
            .overlay {
                if selected { selectionBox(item, editable: movable) }
                else if overflows(item) { overflowMark(item).allowsHitTesting(false) }
            }
            .rotationEffect(.degrees(item.rotation))
            .position(x: size.width * item.x, y: size.height * item.y)
    }

    private func textView(_ item: TextItem) -> some View {
        let selected = model.selection == .text(item.id)
        let value = "\(Int(item.x * model.canvas.width)) across, \(Int(item.y * model.canvas.height)) down"
            + (item.rotation == 0 ? "" : ", rotated \(Int(item.rotation)) degrees")
            + (overflows(item) ? ", some text is cut off" : "")
        return placedText(item, selected: selected)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Text, \(item.text)")
            .accessibilityValue(value)
            .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
            .accessibilityAction { model.selection = .text(item.id) }
            .accessibilityAction(named: "Move left 10 pixels") { move(item.id, dx: -10, dy: 0) }
            .accessibilityAction(named: "Move right 10 pixels") { move(item.id, dx: 10, dy: 0) }
            .accessibilityAction(named: "Move up 10 pixels") { move(item.id, dx: 0, dy: -10) }
            .accessibilityAction(named: "Move down 10 pixels") { move(item.id, dx: 0, dy: 10) }
            .accessibilityAction(named: "Rotate 15 degrees clockwise") { rotate(item.id, by: 15) }
            .accessibilityAction(named: "Rotate 15 degrees counterclockwise") { rotate(item.id, by: -15) }
            .accessibilityAction(named: "Fit box to text") { fitHeight(item) }
            .accessibilityAction(named: "Center across") {
                if let i = model.edit.texts.firstIndex(where: { $0.id == item.id }) { model.change { $0.texts[i].x = 0.5 } }
            }
            .help("Drag to place. Snaps to the centre and the safe area; hold ⌘ to place freely.")
    }

    // MARK: Overlay clip box

    /// While dragging, the change shows here and is saved when the drag ends, so the video isn't rebuilt
    /// on every step.
    private struct LayerDraft {
        var box: CGRect          // shares of the frame
        var rotation: Double
        var crop: ContentCrop
    }

    /// Select tool: a click picks the topmost overlay under it, a drag moves it, and a click on nothing clears the
    /// selection. Texts and handles are above this, so they go first.
    @ViewBuilder private var pickSurface: some View {
        if model.tool == .select {
            Rectangle().fill(.black.opacity(0.001)).contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
                    .onChanged { pressed($0) }
                    .onEnded { released($0) })
                .pointerStyle(pickPointer)
                .accessibilityHidden(true)
        }
    }

    private var pickPointer: PointerStyle? {
        if model.croppingLayer != nil { return .grabIdle }
        if hovered != nil { return model.inactive(.video) ? LockedCursor.style : .grabIdle }
        if let pointer, !model.inactive(.video), inSelectedBox(pointer) || selectedClip(at: pointer) != nil { return .grabIdle }
        return zoomed ? .grabIdle : nil
    }

    /// The overlay a click at this point of the preview picks. Near a cut-out counts as on it.
    private func pick(_ p: CGPoint) -> UUID? {
        let k = model.canvas.width / size.width
        return model.overlay(at: CGPoint(x: p.x * k, y: p.y * k), slack: 10 * k)
    }

    private func updateHover() {
        var next: UUID?
        if let p = pointer, model.tool == .select, model.croppingLayer == nil, !overHandle, press == nil, !isOnText(p) { next = pick(p) }
        if next != hovered { hovered = next }
    }

    private func isOnText(_ p: CGPoint) -> Bool {
        visibleTexts.contains { item in
            guard let s = textSizes[item.id] else { return false }
            return Self.contains(p, in: CGRect(x: item.x * size.width - s.width / 2, y: item.y * size.height - s.height / 2,
                                               width: s.width, height: s.height), rotation: item.rotation)
        }
    }

    private func inSelectedBox(_ p: CGPoint) -> Bool {
        guard let i = model.selectedLayer, model.isOnScreen(model.edit.layers[i]) else { return false }
        return Self.contains(p, in: rect(model.edit.layers[i].box), rotation: model.edit.layers[i].rotation)
    }

    static func contains(_ p: CGPoint, in rect: CGRect, rotation: Double) -> Bool {
        let a = rotation * .pi / 180, dx = p.x - rect.midX, dy = p.y - rect.midY
        return abs(dx * cos(a) + dy * sin(a)) <= rect.width / 2 && abs(-dx * sin(a) + dy * cos(a)) <= rect.height / 2
    }

    /// The arrow keys move what's selected here, until something is picked or scrubbed in the timeline.
    private func takeKeys() {
        focused = true
        model.arrowsMove = true
    }

    private func pressed(_ value: DragGesture.Value) {
        if press == nil {
            let p = CGPoint(x: value.startLocation.x - origin.x, y: value.startLocation.y - origin.y)
            if let id = model.croppingLayer {
                press = Press(target: id)
            } else if let id = pick(p) {
                press = Press(target: id)
            } else if inSelectedBox(p), let i = model.selectedLayer {
                // The empty part of the selected overlay's box still moves it, but a click there is a click on nothing.
                press = Press(target: model.edit.layers[i].id)
            } else {
                // The first click on a recording only selects it, so one that fills the video isn't moved by accident.
                press = Press(clip: selectedClip(at: p))
            }
        }
        guard var now = press, !now.blocked else { return }
        guard now.began || hypot(value.translation.width, value.translation.height) >= 3 else { return }
        if !now.began {
            now.began = true
            if let id = now.target {
                if model.inactive(.video) {
                    now.blocked = true
                    model.noteInactive(.video)
                } else if model.selection != .layer(id) {
                    // One motion: the press picks it and the drag moves it. (⌘ here places freely, so it doesn't add to the selection.)
                    model.setSelection(.layer(id), extra: model.isSelected(.layer(id)) ? model.selectedSet : model.groupMates(of: .layer(id)))
                }
            } else if now.clip != nil, model.inactive(.video) {
                now.blocked = true
                model.noteInactive(.video)
            }
            press = now
            hovered = nil
            guard !now.blocked else { return }
        }
        if let clip = now.clip.flatMap({ id in model.edit.clips.first { $0.id == id } }) { moveClip(clip, by: value.translation); return }
        guard let id = now.target else { pan(value.translation); return }
        guard let layer = model.edit.layers.first(where: { $0.id == id }) else { return }
        model.croppingLayer == id ? panCrop(layer, by: value.translation) : moveLayer(layer, by: value.translation)
    }

    private func released(_ value: DragGesture.Value) {
        let was = press
        press = nil
        defer { updateHover() }
        guard let was, !was.blocked else { return }
        if was.began {
            if let id = was.target { commitLayer(id) } else if was.clip != nil { stage.commit(); takeKeys() } else { pan(nil) }
            return
        }
        guard model.croppingLayer == nil else { return }
        click(CGPoint(x: value.startLocation.x - origin.x, y: value.startLocation.y - origin.y))
    }

    private func click(_ p: CGPoint) {
        defer { takeKeys() }
        guard let id = pick(p) else {
            // ⇧ and ⌘ add to a selection, so a near miss with them keeps it.
            let adding = !NSEvent.modifierFlags.intersection([.shift, .command]).isEmpty
            if !adding, let i = clipHere(at: p) {
                guard !model.inactive(.video) else { model.noteInactive(.video); return }
                let id = model.edit.clips[i].id
                if model.selection != .clip(id) {
                    model.select(.clip(id))
                    AccessibilityNotification.Announcement("Clip \(i + 1) selected").post()
                }
            } else if !adding, model.selection != nil {
                model.selection = nil
                AccessibilityNotification.Announcement("Nothing selected").post()
            }
            return
        }
        guard !model.inactive(.video) else { model.noteInactive(.video); return }
        model.select(.layer(id))
        if model.selection == .layer(id) { model.announceSelection(id) }
    }

    // MARK: The main clip

    /// The main clip at a point of the preview, if its picture is there.
    private func clipHere(at p: CGPoint) -> Int? {
        guard let i = model.mainClipHere, !model.hidden.contains(.video), let map = StageMap(model, clip: model.edit.clips[i], size: size),
              map.rect(model.placement(of: model.edit.clips[i])).contains(p) else { return nil }
        return i
    }

    private func selectedClip(at p: CGPoint) -> UUID? {
        guard let i = clipHere(at: p), model.selection == .clip(model.edit.clips[i].id) else { return nil }
        return model.edit.clips[i].id
    }

    private func moveClip(_ clip: Clip, by t: CGSize) {
        guard let map = StageMap(model, clip: clip, size: size) else { return }
        let free = NSEvent.modifierFlags.contains(.command)
        withoutAnimation {
            stage.drag(clip) { start, source, canvas in
                start.moved(by: map.pixels(t), snap: free ? 0 : map.pixels(8), source: source, canvas: canvas)
            }
        }
    }

    /// The recording under everything else, so VoiceOver can find, pick, move and resize it.
    @ViewBuilder private var clipElement: some View {
        if let i = model.mainClipHere, let map = StageMap(model, clip: model.edit.clips[i], size: size) {
            let clip = model.edit.clips[i], id = clip.id
            let box = map.rect(model.placement(of: clip)).intersection(CGRect(origin: .zero, size: size))
            let selected = model.isSelected(.clip(id))
            Color.clear
                .frame(width: max(1, box.isNull ? 1 : box.width), height: max(1, box.isNull ? 1 : box.height))
                .accessibilityElement()
                .accessibilityLabel("Clip \(i + 1), recording")
                .accessibilityValue(model.placementValue(clip))
                .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
                .accessibilityHint(selected ? "The arrow keys move it" : "Selects it")
                .accessibilityAction { model.moveClipInPreview(id) }
                .accessibilityActions {
                    Button("Move left 10 pixels") { model.nudgeClip(id, dx: -10, dy: 0) }
                    Button("Move right 10 pixels") { model.nudgeClip(id, dx: 10, dy: 0) }
                    Button("Move up 10 pixels") { model.nudgeClip(id, dx: 0, dy: -10) }
                    Button("Move down 10 pixels") { model.nudgeClip(id, dx: 0, dy: 10) }
                    Button("Make larger") { model.scaleClip(id, by: 0.1) }
                    Button("Make smaller") { model.scaleClip(id, by: -0.1) }
                    Button("Fill video") { model.place(id, .fill) }
                    Button("Fit in video") { model.place(id, .fit) }
                }
                .position(x: box.isNull ? 0 : box.midX, y: box.isNull ? 0 : box.midY)
                .allowsHitTesting(false)
                .accessibilitySortPriority(-1000)
        }
    }

    /// A box in shares of the frame, in the preview's points.
    private func rect(_ box: CGRect) -> CGRect {
        CGRect(x: box.minX * size.width, y: box.minY * size.height, width: box.width * size.width, height: box.height * size.height)
    }

    private func draft(_ layer: LayerClip) -> LayerDraft {
        if model.selection == .layer(layer.id), let layerDraft { return layerDraft }
        return LayerDraft(box: layer.box, rotation: layer.rotation, crop: layer.crop)
    }

    /// The outlines and handles, only for overlays that are in the picture now.
    @ViewBuilder private var layerBoxes: some View {
        if model.tool != .framing {
            let here = model.overlaysHere
            if let id = model.croppingLayer, let layer = here.first(where: { $0.id == id }) {
                cropBox(layer, draft: draft(layer))
            } else {
                if let hovered, !model.inactive(.video), !model.isSelected(.layer(hovered)), let layer = here.first(where: { $0.id == hovered }) {
                    outline(layer, draft: draft(layer), selected: false)
                }
                ForEach(here.filter { model.isSelected(.layer($0.id)) && model.selection != .layer($0.id) }) { layer in
                    outline(layer, draft: draft(layer), selected: true)
                }
                if let layer = here.first(where: { model.selection == .layer($0.id) }) {
                    let now = draft(layer)
                    outline(layer, draft: now, selected: true)
                    if !model.inactive(.video) { handles(layer, draft: now) }
                }
                if let i = model.mainClipHere, model.selection == .clip(model.edit.clips[i].id) {
                    ClipBox(model: model, stage: stage, index: i, size: size, onHandle: { overHandle = $0; updateHover() }, takeKeys: takeKeys)
                }
            }
        }
    }

    private func outline(_ layer: LayerClip, draft: LayerDraft, selected: Bool) -> some View {
        OverlayOutline(rect: rect(draft.box), rotation: draft.rotation, size: size, name: model.overlayName(layer.id),
                       symbol: model.inactive(.video) ? "lock.fill" : layer.isFullFrame ? "rectangle.fill.on.rectangle.fill" : "pip",
                       selected: selected, moving: selected && layerDraft != nil && model.selection == .layer(layer.id))
    }

    /// One element for each overlay in the picture, so VoiceOver can find, pick, move and crop them.
    private var layerElements: some View {
        ForEach(Array(model.overlaysHere.enumerated()), id: \.element.id) { order, layer in
            layerElement(layer).accessibilitySortPriority(Double(-order))
        }
        .allowsHitTesting(false)
    }

    private func layerElement(_ layer: LayerClip) -> some View {
        let now = draft(layer), box = rect(now.box), id = layer.id
        let selected = model.isSelected(.layer(id))
        let name: String = model.overlayName(id) + (model.croppingLayer == id ? ", cropping" : "")
        let traits: AccessibilityTraits = selected ? [.isSelected, .isButton] : .isButton
        return Color.clear
            .frame(width: max(1, box.width), height: max(1, box.height))
            .accessibilityElement()
            .accessibilityLabel(name)
            .accessibilityValue(layerValue(layer, draft: now))
            .accessibilityAddTraits(traits)
            .accessibilityHint(selected ? "The arrow keys move it" : "Selects it")
            .accessibilityAction { act(on: id) { _ in } }
            .accessibilityActions { layerActions(layer) }
            .rotationEffect(.degrees(now.rotation))
            .position(x: box.midX, y: box.midY)
    }

    @ViewBuilder private func layerActions(_ layer: LayerClip) -> some View {
        let id = layer.id
        Button("Move left 10 pixels") { act(on: id) { nudgeLayer($0, dx: -10, dy: 0) } }
        Button("Move right 10 pixels") { act(on: id) { nudgeLayer($0, dx: 10, dy: 0) } }
        Button("Move up 10 pixels") { act(on: id) { nudgeLayer($0, dx: 0, dy: -10) } }
        Button("Move down 10 pixels") { act(on: id) { nudgeLayer($0, dx: 0, dy: 10) } }
        Button("Rotate 15 degrees clockwise") { act(on: id) { turnLayer($0, by: 15) } }
        Button("Rotate 15 degrees counterclockwise") { act(on: id) { turnLayer($0, by: -15) } }
        Button(model.croppingLayer == id ? "Finish cropping" : "Crop") { model.toggleCrop(id) }
        Button(layer.isFullFrame ? "Make inset" : "Make full frame") {
            act(on: id) { model.setLayerFrame($0, inset: layer.isFullFrame) }
        }
    }

    /// Selects an overlay for VoiceOver, then does something to it.
    private func act(on id: UUID, _ body: (Int) -> Void) {
        guard !model.inactive(.video) else { model.noteInactive(.video); return }
        guard let i = model.edit.layers.firstIndex(where: { $0.id == id }) else { return }
        if model.selection != .layer(id) {
            model.setSelection(.layer(id), extra: [])
            model.announceSelection(id)
        }
        takeKeys()
        body(i)
    }

    private func turnLayer(_ index: Int, by degrees: Double) {
        model.change { $0.layers[index].rotation = Self.normalized($0.layers[index].rotation + degrees) }
    }

    private func layerValue(_ layer: LayerClip, draft: LayerDraft) -> String {
        let x = Int(draft.box.minX * model.canvas.width), y = Int(draft.box.minY * model.canvas.height)
        let w = Int(draft.box.width * model.canvas.width), h = Int(draft.box.height * model.canvas.height)
        var value = "\(x) across, \(y) down, \(w) by \(h)"
        if draft.rotation != 0 { value += ", rotated \(Int(draft.rotation)) degrees" }
        if layer.crop != .none { value += ", cropped to \(Int(layer.crop.scale * 100)) percent" }
        return value
    }

    /// Whether the selected overlay has a handle in the picture's bottom right corner, where the guide's button is.
    private var cornerHandleInUse: Bool {
        guard model.tool != .framing, !model.inactive(.video) else { return false }
        let corner = CGRect(x: size.width - 48, y: size.height - 48, width: 48, height: 48)
        if let i = model.mainClipHere, model.selection == .clip(model.edit.clips[i].id), let map = StageMap(model, clip: model.edit.clips[i], size: size) {
            return ClipBox.corners(map.rect(model.placement(of: model.edit.clips[i])), in: size).values.contains { corner.contains($0) }
        }
        guard let i = model.selectedLayer, model.isOnScreen(model.edit.layers[i]) else { return false }
        let now = draft(model.edit.layers[i])
        return Self.handleCentres(rect(now.box), rotation: now.rotation, in: size).values.contains { corner.contains($0) }
    }

    /// How big a handle's grab area is, whatever its drawn size.
    static let grab: CGFloat = 24

    /// Where each handle sits, by its index in `handles`. A handle always stays wholly in the picture, where it can
    /// be reached, and one that would sit on a corner's (in a small or mostly hidden box) is left out.
    static func handleCentres(_ rect: CGRect, rotation: Double, in size: CGSize) -> [Int: CGPoint] {
        var centres: [Int: CGPoint] = [:]
        for n in [0, 2, 4, 6, 1, 3, 5, 7] {
            let p = turned(CGPoint(x: handles[n].x * rect.width / 2, y: handles[n].y * rect.height / 2), rect, rotation)
            let c = CGPoint(x: min(max(p.x, grab / 2), max(grab / 2, size.width - grab / 2)),
                            y: min(max(p.y, grab / 2), max(grab / 2, size.height - grab / 2)))
            if n % 2 == 1, centres.values.contains(where: { max(abs($0.x - c.x), abs($0.y - c.y)) < grab }) { continue }
            centres[n] = c
        }
        return centres
    }

    /// The areas just outside the corners that rotate, or just inside where the outside is off the picture.
    static func rotateCentres(_ rect: CGRect, rotation: Double, in size: CGSize) -> [Int: CGPoint] {
        var outside: [Int: CGPoint] = [:], inside: [Int: CGPoint] = [:]
        let picture = CGRect(origin: .zero, size: size).insetBy(dx: 8, dy: 8)
        for n in [0, 2, 4, 6] {
            let h = handles[n]
            func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                turned(CGPoint(x: h.x * (rect.width / 2 + x), y: h.y * (rect.height / 2 + y)), rect, rotation)
            }
            if let p = [at(24, 24), at(24, -39), at(-39, 24)].first(where: { picture.contains($0) }) { outside[n] = p }
            else { inside[n] = at(-39, -39) }
        }
        // One inside the box takes clicks meant for the video, so only when there's no other.
        return outside.isEmpty ? inside : outside
    }

    /// A point given from the box's centre along its own sides, in the preview.
    private static func turned(_ p: CGPoint, _ rect: CGRect, _ rotation: Double) -> CGPoint {
        let a = rotation * .pi / 180
        return CGPoint(x: rect.midX + p.x * cos(a) - p.y * sin(a), y: rect.midY + p.x * sin(a) + p.y * cos(a))
    }

    @ViewBuilder private func handles(_ layer: LayerClip, draft: LayerDraft) -> some View {
        let rect = rect(draft.box)
        let turns = Self.rotateCentres(rect, rotation: draft.rotation, in: size)
        let centres = Self.handleCentres(rect, rotation: draft.rotation, in: size)
        ForEach(turns.keys.sorted(), id: \.self) { n in
            let h = Self.handles[n]
            Color.clear
                .frame(width: 30, height: 30)
                .contentShape(Rectangle())
                .pointerStyle(RotateCursor.style(hx: h.x, hy: h.y, degrees: draft.rotation))
                .onHover { overHandle = $0; updateHover() }
                .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("previewFrame"))
                    .onChanged { rotateLayer(layer, drag: $0, centre: CGPoint(x: rect.midX, y: rect.midY)) }
                    .onEnded { _ in rotateStart = nil; commitLayer(layer.id) })
                .help("Drag to rotate. Hold ⇧ to snap to 15°.")
                .accessibilityHidden(true)
                .position(turns[n]!)
        }
        ForEach(centres.keys.sorted(), id: \.self) { n in
            let h = Self.handles[n]
            Rectangle()
                .fill(.white)
                .overlay(Rectangle().strokeBorder(.black, lineWidth: 1.5))
                .frame(width: 10, height: 10)
                .rotationEffect(.degrees(draft.rotation))
                .frame(width: Self.grab, height: Self.grab)
                .contentShape(Rectangle())
                .onHover { overHandle = $0; updateHover() }
                .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("previewFrame"))
                    .onChanged { resizeLayer(layer, hx: h.x, hy: h.y, by: $0.translation) }
                    .onEnded { _ in commitLayer(layer.id) })
                .pointerStyle(.frameResize(position: Self.position(h.x, h.y)))
                .help("Drag to resize. ⇧ changes the shape, ⌥ resizes from the centre.")
                .accessibilityHidden(true)
                .position(centres[n]!)
        }
    }

    /// Crop mode: everything outside the box is dimmed, and the whole source is outlined as it sits behind the box,
    /// with round handles to scale it. Dragging anywhere else on the picture moves it.
    @ViewBuilder private func cropBox(_ layer: LayerClip, draft: LayerDraft) -> some View {
        let box = rect(draft.box)
        let turn = CGAffineTransform(translationX: box.midX, y: box.midY).rotated(by: draft.rotation * .pi / 180).translatedBy(x: -box.midX, y: -box.midY)
        Path { path in
            path.addRect(CGRect(origin: .zero, size: size))
            path.addPath(Path(box).applying(turn))
        }
        .fill(.black.opacity(contrast == .increased ? 0.75 : 0.6), style: FillStyle(eoFill: true))
        .allowsHitTesting(false).accessibilityHidden(true)
        outline(layer, draft: draft, selected: true)
        if let source = model.sourceSize(layer.file) {
            let k = size.width / model.canvas.width
            let c = LayerArt.contentRect(source: source, box: CGSize(width: box.width / k, height: box.height / k), crop: draft.crop)
            let whole = CGRect(x: box.minX + c.minX * k, y: box.minY + c.minY * k, width: c.width * k, height: c.height * k)
            let edge = Path(whole).applying(turn)
            ZStack {
                edge.stroke(.black.opacity(0.8), lineWidth: 3)
                edge.stroke(.white, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
            }
            .allowsHitTesting(false).accessibilityHidden(true)
            // Turned with the box, about the box's centre.
            let centre = CGPoint(x: whole.midX, y: whole.midY).applying(turn)
            let placed = CGRect(x: centre.x - whole.width / 2, y: centre.y - whole.height / 2, width: whole.width, height: whole.height)
            let centres = Self.handleCentres(placed, rotation: draft.rotation, in: size)
            ForEach([0, 2, 4, 6], id: \.self) { n in
                let h = Self.handles[n]
                Circle().fill(.white).overlay(Circle().strokeBorder(.black, lineWidth: 1.5))
                    .frame(width: 12, height: 12)
                    .frame(width: Self.grab, height: Self.grab)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("previewFrame"))
                        .onChanged { scaleCrop(layer, hx: h.x, hy: h.y, by: $0.translation, outline: whole) }
                        .onEnded { _ in commitLayer(layer.id) })
                    .pointerStyle(.frameResize(position: Self.position(h.x, h.y)))
                    .help("Drag to scale the video in its box")
                    .accessibilityHidden(true)
                    .position(centres[n]!)
            }
        }
    }

    private func draftStart(_ layer: LayerClip) -> LayerDraft {
        if layerStart == nil { layerStart = LayerDraft(box: layer.box, rotation: layer.rotation, crop: layer.crop) }
        return layerStart!
    }

    private func moveLayer(_ layer: LayerClip, by t: CGSize) {
        guard !model.locked.contains(.video) else { return }
        var draft = draftStart(layer)
        var box = draft.box.offsetBy(dx: t.width / size.width, dy: t.height / size.height)
        // It can go past the edges, but its centre stays on the picture so it can't be lost.
        // Near an edge or the centre it snaps there; ⌘ places freely.
        box.origin.x = min(1, max(0, box.midX)) - box.width / 2
        box.origin.y = min(1, max(0, box.midY)) - box.height / 2
        if !NSEvent.modifierFlags.contains(.command) {
            let snap = 8 / size.width, snapY = 8 / size.height
            for target in [0, 1 - box.width, 0.5 - box.width / 2] where abs(box.minX - target) < snap { box.origin.x = target; break }
            for target in [0, 1 - box.height, 0.5 - box.height / 2] where abs(box.minY - target) < snapY { box.origin.y = target; break }
        }
        draft.box = box
        withoutAnimation { layerDraft = draft }
    }

    /// Corners keep the box's shape unless ⇧ is held; edges change one side; ⌥ resizes from the centre.
    /// Works along the box's own sides when it's turned.
    private func resizeLayer(_ layer: LayerClip, hx: CGFloat, hy: CGFloat, by t: CGSize) {
        guard !model.locked.contains(.video) else { return }
        var draft = draftStart(layer)
        let start = draft.box
        let r = CGRect(x: start.minX * size.width, y: start.minY * size.height, width: start.width * size.width, height: start.height * size.height)
        let a = draft.rotation * .pi / 180
        let lx = t.width * cos(a) + t.height * sin(a)
        let ly = -t.width * sin(a) + t.height * cos(a)
        let flags = NSEvent.modifierFlags
        let fromCentre = flags.contains(.option)
        let k: CGFloat = fromCentre ? 2 : 1
        var w = hx == 0 ? r.width : r.width + hx * lx * k
        var h = hy == 0 ? r.height : r.height + hy * ly * k
        if hx != 0 && hy != 0 && !flags.contains(.shift) {
            let sw = w / r.width, sh = h / r.height
            let s = abs(sw - 1) > abs(sh - 1) ? sw : sh
            w = r.width * s; h = r.height * s
        }
        w = max(20, w); h = max(20, h)
        var c = CGPoint(x: r.midX, y: r.midY)
        if !fromCentre {
            let dx = hx * (w - r.width) / 2, dy = hy * (h - r.height) / 2
            c.x += dx * cos(a) - dy * sin(a)
            c.y += dx * sin(a) + dy * cos(a)
        }
        draft.box = CGRect(x: (c.x - w / 2) / size.width, y: (c.y - h / 2) / size.height, width: w / size.width, height: h / size.height)
        withoutAnimation { layerDraft = draft }
    }

    private func rotateLayer(_ layer: LayerClip, drag: DragGesture.Value, centre c: CGPoint) {
        guard !model.locked.contains(.video) else { return }
        var draft = draftStart(layer)
        if rotateStart == nil {
            rotateStart = (atan2(drag.startLocation.y - c.y, drag.startLocation.x - c.x), draft.rotation)
        }
        guard let start = rotateStart else { return }
        var degrees = start.rotation + (atan2(drag.location.y - c.y, drag.location.x - c.x) - start.angle) * 180 / .pi
        if NSEvent.modifierFlags.contains(.shift) { degrees = (degrees / 15).rounded() * 15 }
        draft.rotation = Self.normalized(degrees)
        withoutAnimation { layerDraft = draft }
    }

    /// Crop mode: dragging moves the source inside the fixed box.
    private func panCrop(_ layer: LayerClip, by t: CGSize) {
        guard !model.locked.contains(.video) else { return }
        var draft = draftStart(layer)
        let k = size.width / model.canvas.width
        // Drag in the box's own axes, in output pixels.
        let a = draft.rotation * .pi / 180
        let lx = (t.width * cos(a) + t.height * sin(a)) / k
        let ly = (-t.width * sin(a) + t.height * cos(a)) / k
        // From where it can be, so a crop saved out of bounds answers at once.
        let from = model.limited(layerStart!.crop, for: layer)
        draft.crop.x = (from.x + lx).rounded()
        draft.crop.y = (from.y + ly).rounded()
        draft.crop = model.limited(draft.crop, for: layer)
        withoutAnimation { layerDraft = draft }
    }

    /// Crop mode: a corner of the source's outline scales it about the box's centre.
    private func scaleCrop(_ layer: LayerClip, hx: CGFloat, hy: CGFloat, by t: CGSize, outline: CGRect) {
        guard !model.locked.contains(.video) else { return }
        var draft = draftStart(layer)
        let start = layerStart!.crop
        let a = draft.rotation * .pi / 180
        let lx = t.width * cos(a) + t.height * sin(a)
        let ly = -t.width * sin(a) + t.height * cos(a)
        let grow = max(hx * lx / max(1, outline.width), hy * ly / max(1, outline.height)) * 2
        draft.crop.scale = min(4, max(1, start.scale * (1 + grow)))
        // The part of the picture in the middle of the box stays there.
        let k = draft.crop.scale / max(0.25, start.scale)
        draft.crop.x = (start.x * k).rounded()
        draft.crop.y = (start.y * k).rounded()
        draft.crop = model.limited(draft.crop, for: layer)
        withoutAnimation { layerDraft = draft }
    }

    private func commitLayer(_ id: UUID) {
        defer { layerDraft = nil; layerStart = nil; overHandle = false; takeKeys() }
        guard let draft = layerDraft, let index = model.edit.layers.firstIndex(where: { $0.id == id }) else { return }
        // Snap to whole output pixels, and back to exactly full frame when it's within a pixel of it.
        var box = CGRect(x: (draft.box.minX * model.canvas.width).rounded() / model.canvas.width,
                         y: (draft.box.minY * model.canvas.height).rounded() / model.canvas.height,
                         width: (draft.box.width * model.canvas.width).rounded() / model.canvas.width,
                         height: (draft.box.height * model.canvas.height).rounded() / model.canvas.height)
        if abs(box.minX) < 0.001 && abs(box.minY) < 0.001 && abs(box.width - 1) < 0.001 && abs(box.height - 1) < 0.001 {
            box = LayerClip.fullFrame
        }
        // Resizing keeps the same part of the picture in the box.
        let crop = draft.crop == model.edit.layers[index].crop ? model.crop(of: model.edit.layers[index], in: box) : draft.crop
        model.change {
            $0.layers[index].box = box
            $0.layers[index].rotation = draft.rotation
            $0.layers[index].crop = crop
        }
    }

    private func nudgeLayer(_ index: Int, dx: CGFloat, dy: CGFloat) {
        guard model.edit.layers.indices.contains(index) else { return }
        guard !model.inactive(.video) else { model.noteInactive(.video); return }
        let layer = model.edit.layers[index]
        if model.croppingLayer == layer.id {
            let from = model.limited(layer.crop, for: layer)
            model.setCrop(index) { $0.x = from.x + dx; $0.y = from.y + dy }
            return
        }
        // Like a drag, its centre stays on the picture so it can't be lost. One already past it can come back.
        func moved(_ from: CGFloat, _ length: CGFloat, _ by: CGFloat) -> CGFloat {
            let middle = from + length / 2, next = middle + by
            return (by > 0 ? max(middle, min(1, next)) : min(middle, max(0, next))) - length / 2
        }
        let box = CGRect(x: dx == 0 ? layer.box.minX : moved(layer.box.minX, layer.box.width, dx / model.canvas.width),
                         y: dy == 0 ? layer.box.minY : moved(layer.box.minY, layer.box.height, dy / model.canvas.height),
                         width: layer.box.width, height: layer.box.height)
        guard box != layer.box else { return }
        model.change { $0.layers[index].box = box }
    }

    // MARK: Text box handles

    private func withoutAnimation(_ body: () -> Void) {
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t, body)
    }

    /// Half the text's on-screen extent as a share of the frame, allowing for rotation.
    private func halfExtent(_ item: TextItem) -> CGSize {
        guard let s = textSizes[item.id] else { return .zero }
        let a = item.rotation * .pi / 180
        let w = abs(s.width * cos(a)) + abs(s.height * sin(a))
        let h = abs(s.width * sin(a)) + abs(s.height * cos(a))
        return CGSize(width: w / size.width / 2, height: h / size.height / 2)
    }

    private func overflows(_ item: TextItem) -> Bool {
        guard item.height != nil, let need = natural[item.id], let box = textSizes[item.id] else { return false }
        return need > box.height + 1
    }

    /// The outline, eight resize handles, rotate areas just outside the corners, and the ＋ for cropped text.
    private func selectionBox(_ item: TextItem, editable: Bool) -> some View {
        ZStack {
            Rectangle().strokeBorder(Color.accentColor, lineWidth: 1.5).allowsHitTesting(false)
            if editable {
                ForEach([0, 2, 4, 6], id: \.self) { n in
                    rotateArea(item, hx: Self.handles[n].x, hy: Self.handles[n].y)
                }
                ForEach(0..<8, id: \.self) { n in
                    resizeHandle(item, hx: Self.handles[n].x, hy: Self.handles[n].y)
                }
            }
            if overflows(item) { overflowMark(item) }
        }
    }

    static let handles: [CGPoint] = [
        CGPoint(x: -1, y: -1), CGPoint(x: 0, y: -1), CGPoint(x: 1, y: -1), CGPoint(x: 1, y: 0),
        CGPoint(x: 1, y: 1), CGPoint(x: 0, y: 1), CGPoint(x: -1, y: 1), CGPoint(x: -1, y: 0),
    ]

    private func alignment(_ hx: CGFloat, _ hy: CGFloat) -> Alignment {
        Alignment(horizontal: hx < 0 ? .leading : hx > 0 ? .trailing : .center,
                  vertical: hy < 0 ? .top : hy > 0 ? .bottom : .center)
    }

    private func resizeHandle(_ item: TextItem, hx: CGFloat, hy: CGFloat) -> some View {
        Rectangle()
            .fill(.white)
            .overlay(Rectangle().strokeBorder(Color.accentColor, lineWidth: 1.5))
            .frame(width: 8, height: 8)
            .padding(4)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("previewFrame"))
                .onChanged { resize(item, hx: hx, hy: hy, by: $0.translation) }
                .onEnded { _ in resizeStart = nil; takeKeys() })
            .pointerStyle(.frameResize(position: Self.position(hx, hy)))
            .offset(x: hx * 8, y: hy * 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment(hx, hy))
            .accessibilityHidden(true)
    }

    static func position(_ hx: CGFloat, _ hy: CGFloat) -> FrameResizePosition {
        switch (hx, hy) {
        case (-1, -1): .topLeading
        case (0, -1): .top
        case (1, -1): .topTrailing
        case (1, 0): .trailing
        case (1, 1): .bottomTrailing
        case (0, 1): .bottom
        case (-1, 1): .bottomLeading
        default: .leading
        }
    }

    private func rotateArea(_ item: TextItem, hx: CGFloat, hy: CGFloat) -> some View {
        Color.clear
            .frame(width: 30, height: 30)
            .contentShape(Rectangle())
            .pointerStyle(RotateCursor.style(hx: hx, hy: hy, degrees: item.rotation))
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("previewFrame"))
                .onChanged { rotate(item, drag: $0) }
                .onEnded { _ in rotateStart = nil; takeKeys() })
            .offset(x: hx * 22, y: hy * 22)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment(hx, hy))
            .help("Drag to rotate. Hold ⇧ to snap to 15°.")
            .accessibilityHidden(true)
    }

    /// The ＋ under a box whose set height crops its text. Click it to grow the box to fit.
    private func overflowMark(_ item: TextItem) -> some View {
        Button { fitHeight(item) } label: {
            Image(systemName: "plus")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 14, height: 14)
                .background(Color.red, in: .rect(cornerRadius: 2))
        }
        .buttonStyle(.plain)
        .offset(y: 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .help("Some text doesn't fit. Click to grow the box to fit it.")
        .accessibilityLabel("Grow box to fit text")
    }

    /// Resizes from the dragged handle, keeping the opposite edge in place (⌥ resizes from the centre).
    /// Works in the box's own rotated axes, so a rotated box resizes along its sides.
    private func resize(_ item: TextItem, hx: CGFloat, hy: CGFloat, by t: CGSize) {
        guard let i = model.edit.texts.firstIndex(where: { $0.id == item.id }) else { return }
        if resizeStart == nil {
            model.checkpoint()
            let box = textSizes[item.id] ?? CGSize(width: 100, height: 40)
            resizeStart = BoxStart(width: box.width, height: box.height,
                                   centre: CGPoint(x: item.x * size.width, y: item.y * size.height))
        }
        guard let start = resizeStart else { return }
        let a = item.rotation * .pi / 180
        let lx = t.width * cos(a) + t.height * sin(a)
        let ly = -t.width * sin(a) + t.height * cos(a)
        let fromCentre = NSEvent.modifierFlags.contains(.option)
        let k: CGFloat = fromCentre ? 2 : 1
        let w = hx == 0 ? start.width : min(size.width, max(24, start.width + hx * lx * k))
        let h = hy == 0 ? start.height : min(size.height, max(12, start.height + hy * ly * k))
        var c = start.centre
        if !fromCentre {
            let dx = hx * (w - start.width) / 2, dy = hy * (h - start.height) / 2
            c.x += dx * cos(a) - dy * sin(a)
            c.y += dx * sin(a) + dy * cos(a)
        }
        withoutAnimation {
            if hx != 0 { model.edit.texts[i].width = w / size.width }
            if hy != 0 { model.edit.texts[i].height = h / size.height }
            model.edit.texts[i].x = c.x / size.width
            model.edit.texts[i].y = c.y / size.height
        }
    }

    private func rotate(_ item: TextItem, drag: DragGesture.Value) {
        guard let i = model.edit.texts.firstIndex(where: { $0.id == item.id }) else { return }
        let c = CGPoint(x: item.x * size.width, y: item.y * size.height)
        if rotateStart == nil {
            model.checkpoint()
            rotateStart = (atan2(drag.startLocation.y - c.y, drag.startLocation.x - c.x), item.rotation)
        }
        guard let start = rotateStart else { return }
        var degrees = start.rotation + (atan2(drag.location.y - c.y, drag.location.x - c.x) - start.angle) * 180 / .pi
        if NSEvent.modifierFlags.contains(.shift) { degrees = (degrees / 15).rounded() * 15 }
        withoutAnimation { model.edit.texts[i].rotation = Self.normalized(degrees) }
    }

    private func rotate(_ id: UUID, by degrees: Double) {
        guard let i = model.edit.texts.firstIndex(where: { $0.id == id }) else { return }
        model.change { $0.texts[i].rotation = Self.normalized($0.texts[i].rotation + degrees) }
    }

    static func normalized(_ degrees: Double) -> Double {
        var d = degrees.truncatingRemainder(dividingBy: 360)
        if d > 180 { d -= 360 }
        if d <= -180 { d += 360 }
        return (d * 10).rounded() / 10
    }

    private func fitHeight(_ item: TextItem) {
        guard let i = model.edit.texts.firstIndex(where: { $0.id == item.id }) else { return }
        model.change { $0.texts[i].height = nil }
    }

    /// Snaps the text's centre to the frame's centre lines, and its edges to the safe-area edges.
    private func snap(_ point: CGPoint, item: UUID, free: Bool) -> CGPoint {
        snapX = nil; snapY = nil
        guard !free else { return point }
        let half = model.edit.texts.first(where: { $0.id == item }).map(halfExtent) ?? .zero
        let tx = 8 / size.width, ty = 8 / size.height
        var p = point
        let safe = SafeArea.rect(model.edit.canvas)
        for (target, centre) in [(0.5, 0.5), (safe.minX, safe.minX + half.width), (safe.maxX, safe.maxX - half.width)] {
            let probe = target == 0.5 ? p.x : (target == safe.minX ? p.x - half.width : p.x + half.width)
            if abs(probe - target) < tx { p.x = centre; snapX = target; break }
        }
        for (target, centre) in [(0.5, 0.5), (safe.minY, safe.minY + half.height), (safe.maxY, safe.maxY - half.height)] {
            let probe = target == 0.5 ? p.y : (target == safe.minY ? p.y - half.height : p.y + half.height)
            if abs(probe - target) < ty { p.y = centre; snapY = target; break }
        }
        return p
    }

    @ViewBuilder private var snapGuides: some View {
        if let x = snapX {
            Rectangle().fill(Color.accentColor).frame(width: 1, height: size.height)
                .offset(x: x * size.width).allowsHitTesting(false).accessibilityHidden(true)
        }
        if let y = snapY {
            Rectangle().fill(Color.accentColor).frame(width: size.width, height: 1)
                .offset(y: y * size.height).allowsHitTesting(false).accessibilityHidden(true)
        }
    }

    /// Arrow keys move the selected text, overlay or clip 1 output pixel, or 10 with ⇧, while the preview has focus.
    private func nudgeText(_ press: KeyPress) -> KeyPress.Result {
        guard model.previewTakesArrows else { return .ignored }
        if let i = model.selectedLayer {
            let step: CGFloat = press.modifiers.contains(.shift) ? 10 : 1
            switch press.key {
            case .leftArrow: nudgeLayer(i, dx: -step, dy: 0)
            case .rightArrow: nudgeLayer(i, dx: step, dy: 0)
            case .upArrow: nudgeLayer(i, dx: 0, dy: -step)
            case .downArrow: nudgeLayer(i, dx: 0, dy: step)
            default: return .ignored
            }
            return .handled
        }
        if case .clip(let id) = model.selection {
            let step: CGFloat = press.modifiers.contains(.shift) ? 10 : 1
            switch press.key {
            case .leftArrow: model.nudgeClip(id, dx: -step, dy: 0)
            case .rightArrow: model.nudgeClip(id, dx: step, dy: 0)
            case .upArrow: model.nudgeClip(id, dx: 0, dy: -step)
            case .downArrow: model.nudgeClip(id, dx: 0, dy: step)
            default: return .ignored
            }
            return .handled
        }
        guard case .text(let id) = model.selection, visibleTexts.contains(where: { $0.id == id }),
              !model.locked.contains(.text) else { return .ignored }
        let step: CGFloat = press.modifiers.contains(.shift) ? 10 : 1
        switch press.key {
        case .leftArrow: move(id, dx: -step, dy: 0)
        case .rightArrow: move(id, dx: step, dy: 0)
        case .upArrow: move(id, dx: 0, dy: -step)
        case .downArrow: move(id, dx: 0, dy: step)
        default: return .ignored
        }
        return .handled
    }

    private func move(_ id: UUID, dx: CGFloat, dy: CGFloat) {
        guard let i = model.edit.texts.firstIndex(where: { $0.id == id }) else { return }
        model.change { edit in
            edit.texts[i].x = min(1, max(0, edit.texts[i].x + dx / model.canvas.width))
            edit.texts[i].y = min(1, max(0, edit.texts[i].y + dy / model.canvas.height))
        }
    }

    // MARK: Framing

    /// The selected zoom's framing, in the accent colour with its name and scale, while the playhead
    /// is on an unzoomed frame (inside a zoom the preview is already magnified).
    @ViewBuilder private var framingBox: some View {
        if !drawing, dragBox == nil, case .zoom(let id) = model.selection,
           let zoom = model.edit.zooms.first(where: { $0.id == id }) {
            let number = (model.edit.zooms.sorted { $0.first < $1.first }.firstIndex { $0.id == id } ?? 0) + 1
            let label = "Zoom \(number) · \(String(format: "%.1f×", zoom.scale))"
            if model.edit.zooms.contains(where: { $0.first <= model.frame && model.frame < $0.end }) {
                Text("\(label) · showing zoomed")
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(Color.accentColor, in: .capsule)
                    .padding(8)
                    .allowsHitTesting(false)
            } else {
                FramingBoxShape(box: zoom.box, size: size, label: label)
            }
        }
    }

    @ViewBuilder private var previewMenu: some View {
        Button("Draw Framing") { model.editFraming() }
        Button("Add Text Here") {
            model.addText(at: model.frame, point: model.pointerPoint)
        }
        .disabled(model.edit.clips.isEmpty)
        previewOverlayItems
        if let i = model.mainClipHere, !model.inactive(.video) { PositionMenu(model: model, id: model.edit.clips[i].id, title: "Clip \(i + 1) Position") }
        if case .text = model.selection {
            Button("Center Text Across") {
                if let i = model.selectedText { model.change { $0.texts[i].x = 0.5 } }
            }
        }
        Divider()
        Menu("Preview Zoom") {
            Button("Fit") { model.fitPreview() }
            Button("50%") { model.previewZoom = 0.5 }
            Button("100% (Actual Pixels)") { model.previewZoom = 1 }
            Button("200%") { model.previewZoom = 2 }
        }
        Toggle("Safe-Area Guide", isOn: Binding(get: { model.guide }, set: { model.guide = $0 }))
        if model.selection != nil {
            Divider()
            Button("Delete", role: .destructive) { model.deleteSelection() }
        }
    }

    /// What can be done to the overlay under the pointer (or the selected one), and a way to pick any overlay here,
    /// also one that's covered.
    @ViewBuilder private var previewOverlayItems: some View {
        let here = model.overlaysHere
        if !here.isEmpty {
            Divider()
            if let id = model.croppingLayer {
                Button("Finish Cropping") { model.endCrop() }
                Button("Cancel Cropping \(model.overlayName(id))") { model.endCrop(cancel: true) }
            } else if let layer = here.first(where: { $0.id == hovered }) ?? here.first(where: { model.selection == .layer($0.id) }) {
                Button("Crop \(model.overlayName(layer.id)) in Preview") { model.toggleCrop(layer.id) }
                Button(layer.isFullFrame ? "Make \(model.overlayName(layer.id)) an Inset" : "Make \(model.overlayName(layer.id)) Full Frame") {
                    act(on: layer.id) { model.setLayerFrame($0, inset: layer.isFullFrame) }
                }
            }
            Menu("Select Overlay") {
                ForEach(here) { layer in
                    Toggle(model.overlayName(layer.id), isOn: Binding(get: { model.selection == .layer(layer.id) },
                                                                      set: { _ in act(on: layer.id) { _ in } }))
                }
            }
            Divider()
        }
    }

    private func apply(_ box: CGRect) {
        if let id = model.framingZoom, let i = model.edit.zooms.firstIndex(where: { $0.id == id }) {
            model.change { $0.zooms[i].box = Zoom.fitted(box) }
            model.framingZoom = nil
            model.tool = .select
        } else {
            model.addZoom(first: model.frame, end: model.frame + 2 * Int(frameRate), box: box)
            model.tool = .select
        }
    }

    static func box(from start: CGPoint, to end: CGPoint, size: CGSize) -> CGRect {
        let x1 = min(1, max(0, start.x / size.width)), x2 = min(1, max(0, end.x / size.width))
        let y1 = min(1, max(0, start.y / size.height)), y2 = min(1, max(0, end.y / size.height))
        return CGRect(x: min(x1, x2), y: min(y1, y2), width: abs(x2 - x1), height: abs(y2 - y1))
    }
}

/// An overlay's outline and name in the preview. Selected, it's the green of the timeline's ring; under the pointer,
/// white. Dark and light lines side by side keep 3:1 against any picture.
struct OverlayOutline: View {
    let rect: CGRect
    let rotation: Double
    /// The preview's size, so the name stays in the picture.
    let size: CGSize
    let name: String
    let symbol: String
    let selected: Bool
    var moving = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let line: CGFloat = contrast == .increased ? 3 : selected ? 2 : 1.5
        // On light, the ring's green is dark and needs a light line beside it as well.
        let inner: Color = selected && scheme == .light ? .white : .black
        ZStack {
            Rectangle().fill(Brand.live.opacity(moving ? 0.15 : 0))
            Rectangle().inset(by: 1 + line).strokeBorder(inner, lineWidth: 1)
            Rectangle().inset(by: 1).strokeBorder(selected ? Brand.live : .white, lineWidth: line)
            Rectangle().strokeBorder(.black, lineWidth: 1)
        }
        .frame(width: max(1, rect.width), height: max(1, rect.height))
        .rotationEffect(.degrees(rotation))
        .position(x: rect.midX, y: rect.midY)
        .overlay(alignment: .topLeading) { tag }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var tag: some View {
        let a = rotation * .pi / 180
        let w = abs(rect.width * cos(a)) + abs(rect.height * sin(a)), h = abs(rect.width * sin(a)) + abs(rect.height * cos(a))
        let left = rect.midX - w / 2, top = rect.midY - h / 2
        let above = top >= 34
        return HStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 10, weight: .bold))
            Text(name).font(.system(size: 11, weight: .semibold)).fixedSize()
        }
        .foregroundStyle(selected ? Brand.onLive : .white)
        .padding(.horizontal, 7).padding(.vertical, 3)
        .background(selected ? Brand.live : .black, in: .rect(cornerRadius: 5))
        .overlay(RoundedRectangle(cornerRadius: 5).inset(by: -1).strokeBorder(selected && scheme == .dark ? .black : .white, lineWidth: 1))
        // Above the box, clear of its corner handle, or inside it where there's no room.
        .offset(x: min(max(left, 0) + (above ? 0 : 30), max(4, size.width - 104)), y: above ? top - 32 : min(max(top, 0) + 8, size.height - 26))
    }
}

/// A zoom's framing on the preview: accent outline and a small name-and-scale label.
struct FramingBoxShape: View {
    let box: CGRect
    let size: CGSize
    let label: String

    var body: some View {
        ZStack(alignment: .topLeading) {
            Rectangle().strokeBorder(Color.accentColor, lineWidth: 2)
                .frame(width: box.width * size.width, height: box.height * size.height)
            Text(label)
                .font(.system(size: 10, weight: .semibold)).foregroundStyle(.white)
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(Color.accentColor, in: .rect(cornerRadius: 3))
                .offset(y: box.minY * size.height > 18 ? -17 : 2)
        }
        .offset(x: box.minX * size.width, y: box.minY * size.height)
        .allowsHitTesting(false)
        .accessibilityElement()
        .accessibilityLabel("Framing, \(label)")
    }
}

/// Hatches the edges of the frame where social apps' buttons and captions sit, with a short label.
struct SafeAreaGuide: View {
    let canvas: VideoShape
    let size: CGSize

    var body: some View {
        let area = SafeArea.rect(canvas)
        let safe = CGRect(x: area.minX * size.width, y: area.minY * size.height,
                          width: area.width * size.width, height: area.height * size.height)
        ZStack(alignment: .topLeading) {
            Hatch(color: .white)
                .opacity(0.35)
                .mask {
                    Path { path in
                        path.addRect(CGRect(origin: .zero, size: size))
                        path.addRect(safe)
                    }
                    .fill(style: FillStyle(eoFill: true))
                }
            Rectangle().strokeBorder(.white.opacity(0.7), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                .frame(width: safe.width, height: safe.height)
                .offset(x: safe.minX, y: safe.minY)
            Text("Safe area")
                .font(.system(size: 10, weight: .semibold)).foregroundStyle(.white)
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(.black.opacity(0.6), in: .rect(cornerRadius: 3))
                .offset(x: safe.minX + 4, y: safe.minY + 4)
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .allowsHitTesting(false)
        .accessibilityElement()
        .accessibilityLabel(canvas.isSocial ? "Safe-area guide. Social apps' buttons and captions may cover the hatched edges."
                            : "Safe-area guide. Text is easiest to read inside the hatched edges.")
    }
}

/// Playback: previous, play, next, the time, and how large the preview is.
struct TransportBar: View {
    @FollowsPlayhead var model: EditorModel

    private var zoomLabel: String { model.previewZoom.map { "\(Int(($0 * 100).rounded()))%" } ?? "Fit" }

    var body: some View {
        HStack(spacing: 2) {
            Button(action: model.previousEdit) { Image(systemName: "backward.end.fill").frame(width: 32, height: 32) }
                .accessibilityLabel("Previous edit").help("Previous edit")
            Button(action: model.togglePlay) {
                Image(systemName: model.rate != 0 ? "pause.fill" : "play.fill").frame(width: 32, height: 32)
                    .background(.primary.opacity(0.12), in: .circle)
            }
            .accessibilityLabel(model.rate != 0 ? "Pause" : "Play").help("Play or pause, Space · J K L shuttle")
            Button(action: model.nextEdit) { Image(systemName: "forward.end.fill").frame(width: 32, height: 32) }
                .accessibilityLabel("Next edit").help("Next edit")
            Divider().frame(height: 20).padding(.horizontal, 6)
            Text("\(clock(frames: model.frame)) \(Text("/ \(clock(frames: model.edit.count))").foregroundStyle(.secondary))")
                .font(.system(size: 13, weight: .medium).monospacedDigit())
                .fixedSize()
                .padding(.trailing, 10)
                .accessibilityLabel("Playhead \(spoken(frames: model.frame)) of \(spoken(frames: model.edit.count))")
            Divider().frame(height: 20).padding(.horizontal, 4)
            Menu {
                Button("Fit") { model.fitPreview() }
                Divider()
                ForEach([0.5, 1, 2] as [CGFloat], id: \.self) { z in
                    Button("\(Int(z * 100))%") { model.previewZoom = z > model.previewFitScale ? z : nil; model.previewPan = .zero }
                }
                Divider()
                Button("Zoom In") { model.stepPreviewZoom(1, fitScale: model.previewFitScale) }
                Button("Zoom Out") { model.stepPreviewZoom(-1, fitScale: model.previewFitScale) }
            } label: {
                Text(zoomLabel).font(.system(size: 12).monospacedDigit()).frame(minWidth: 40)
            }
            .menuStyle(.button)
            .buttonStyle(.borderless)
            .fixedSize()
            .padding(.trailing, 6)
            .help("Preview zoom, view only; it doesn't change the export. ⌘= zooms in, ⌘− out, ⌘0 fits. Pinch on the preview, and drag to look around.")
            .accessibilityLabel("Preview zoom")
            .accessibilityValue(zoomLabel == "Fit" ? "Fit to panel" : zoomLabel)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 6)
        .frame(height: 40)
        .glassEffect(.regular, in: .capsule)
    }
}

// MARK: - Inspector

struct InspectorPanel: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        let head = header
        EditorPanel(title: head.title, subtitle: head.subtitle, dot: head.dot, symbol: symbol) {
            switch model.selection {
            case .zoom(let id) where model.selectedZoom != nil: ZoomInspector(model: model, id: id)
            case .clip(let id) where model.selectedClip != nil: ClipInspector(model: model, id: id)
            case .text(let id) where model.selectedText != nil: TextInspector(model: model, id: id)
            case .caption(let id) where model.selectedCaption != nil: CaptionInspector(model: model, id: id)
            case .layer(let id) where model.selectedLayer != nil: LayerInspector(model: model, id: id)
            case .sound(let id) where model.selectedSound != nil:
                if let item = model.edit.sounds.first(where: { $0.id == id }) {
                    AudioControls(audio: item.audio, hasSound: model.waveform(item.file).map { !$0.isEmpty }) { body in
                        model.setSoundAudio(id, body)
                    }
                }
            case .input(let key) where model.placedEvents.contains(where: { $0.key == key }): InputInspector(model: model, key: key)
            case .chapter(let id) where model.edit.chapters.contains(where: { $0.id == id }): ChapterInspector(model: model, id: id)
            default: ProjectSummary(model: model)
            }
        }
    }

    /// The selected item's track icon, the same as in its track header.
    private var symbol: String {
        guard let selection = model.selection else { return "doc" }
        if case .chapter = selection { return "list.number" }
        return model.track(of: selection).symbol
    }

    /// The pinned title for whatever is selected.
    private var header: (title: String, subtitle: String, dot: Color) {
        func seconds(_ frames: Int) -> String { String(format: "%.2f s", Double(frames) / Double(frameRate)) }
        if let i = model.selectedZoom {
            let zoom = model.edit.zooms[i]
            let number = (model.edit.zooms.sorted { $0.first < $1.first }.firstIndex { $0.id == zoom.id } ?? i) + 1
            return ("Zoom \(number)", "\(clock(frames: zoom.first)) → \(clock(frames: zoom.end)) · \(seconds(zoom.end - zoom.first))", EditorModel.Track.zoom.color)
        }
        if let i = model.selectedClip {
            let clip = model.edit.clips[i], start = model.edit.start(of: i)
            return ("Clip \(i + 1)", "\(clock(frames: start)) → \(clock(frames: start + clip.count)) · \(seconds(clip.count))", EditorModel.Track.video.color)
        }
        if let i = model.selectedText {
            let item = model.edit.texts[i]
            return ("Text", "\(clock(frames: item.first)) → \(clock(frames: item.end))", EditorModel.Track.text.color)
        }
        if let i = model.selectedCaption {
            let item = model.edit.captions[i]
            let number = (model.edit.captions.sorted { $0.first < $1.first }.firstIndex { $0.id == item.id } ?? i) + 1
            return ("Caption \(number)", "\(clock(frames: item.first)) → \(clock(frames: item.end)) · \(seconds(item.end - item.first))", EditorModel.Track.caption.color)
        }
        if let i = model.selectedSound {
            let item = model.edit.sounds[i]
            return (item.narration ? "Narration" : "Sound", "\(clock(frames: item.start)) → \(clock(frames: item.stop)) · \(seconds(item.count))", EditorModel.Track.audio.color)
        }
        if let i = model.selectedLayer {
            let layer = model.edit.layers[i]
            return (model.overlayName(layer.id), "\(clock(frames: layer.start)) → \(clock(frames: layer.stop)) · \(seconds(layer.count))", EditorModel.Track.video.color)
        }
        if case .input(let key) = model.selection, let item = model.placedEvents.first(where: { $0.key == key }) {
            return (item.event.title, "At \(clock(frames: item.frame))", EditorModel.Track.input.color)
        }
        if case .chapter(let id) = model.selection, let chapter = model.edit.chapters.first(where: { $0.id == id }) {
            return ("Step", "Starts at \(clock(frames: chapter.start))",
                    EditorModel.chapterColors[chapter.color % EditorModel.chapterColors.count])
        }
        return (model.title, "\(model.edit.clips.count) clips · \(clock(frames: model.edit.count))", .secondary)
    }
}

/// A time field you can type into: "0:12.00", "12.5" or "1:02".
/// Delete sits apart at the bottom of the inspector, quiet and red, so it doesn't read as one of the edits.
struct DeleteButton: View {
    let title: String
    let detail: String
    let action: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider().padding(.top, 6)
            HStack(spacing: 8) {
                Button(role: .destructive, action: action) {
                    Label(title, systemImage: "trash").font(.system(size: 12))
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.red)
                .help("\(title), Delete")
                Text(detail).font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
    }
}

struct ZoomInspector: View {
    @ObservedObject var model: EditorModel
    /// Looked up by id each time, so an item that was just moved or removed shows nothing rather than a stale row.
    let id: UUID

    var body: some View {
        if let index = model.edit.zooms.firstIndex(where: { $0.id == id }) { content(index) }
    }

    @ViewBuilder private func content(_ index: Int) -> some View {
        let zoom = model.edit.zooms[index]
        let scale = zoom.scale
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Scale").foregroundStyle(.secondary)
                Spacer()
                NumberField(label: "Scale", value: Double(scale), range: 1...Double(Zoom.maxScale), step: 0.1, showsLabel: false,
                            unit: "times", format: { String(format: "%.1f×", $0) },
                            parse: { Double($0.replacingOccurrences(of: "×", with: "").replacingOccurrences(of: "x", with: "").trimmingCharacters(in: .whitespaces)) }) { v in
                    model.checkpoint(); model.setZoomScale(index, CGFloat(v))
                }
                .frame(width: 64)
            }
            Slider(value: Binding(get: { Double(scale) }, set: { model.setZoomScale(index, CGFloat($0)) }),
                   in: 1...Double(Zoom.maxScale), onEditingChanged: { if $0 { model.checkpoint() } })
                .accessibilityLabel("Scale")
                .accessibilityValue(String(format: "%.1f times", scale))
        }
        VStack(alignment: .leading, spacing: 8) {
            Text("Transition").foregroundStyle(.secondary)
            Picker("Transition", selection: Binding(get: { zoom.transition }, set: { value in model.change { $0.zooms[index].transition = value } })) {
                Text("Cut").tag(Zoom.Transition.cut)
                Text("Ease").tag(Zoom.Transition.ease)
            }
            .pickerStyle(.segmented).labelsHidden()
            .arrowsCycle(zoom.transition, through: Zoom.Transition.allCases) { t in model.change { $0.zooms[index].transition = t } }
            if zoom.transition == .ease {
                Text("Ease is saved but not exported yet; export still cuts.").font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
        HStack(spacing: 8) {
            TimecodeField(label: "In", frames: zoom.first) { f in model.checkpoint(); model.setRange(.zoom(zoom.id), first: f, end: f + zoom.end - zoom.first) }
            TimecodeField(label: "Out", frames: zoom.end) { f in model.checkpoint(); model.setRange(.zoom(zoom.id), first: zoom.first, end: f) }
        }
        Button {
            model.tool = .framing
            model.framingZoom = zoom.id
        } label: {
            Label("Draw new framing", systemImage: "viewfinder").frame(maxWidth: .infinity)
        }
        .help("Draw new framing on the preview, Z")
        Button("Center 2×") { model.change { $0.zooms[index].box = CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5) } }
            .disabled(model.locked.contains(.zoom))
        DeleteButton(title: "Delete Zoom", detail: "Undo with ⌘Z.", action: model.deleteSelection)
            .disabled(model.locked.contains(.zoom))
    }
}

/// An overlay clip: a full-frame cutaway, or an inset with its own box, corners, border and shadow.
struct LayerInspector: View {
    @ObservedObject var model: EditorModel
    /// Looked up by id each time, so an item that was just moved or removed shows nothing rather than a stale row.
    let id: UUID

    var body: some View {
        if let index = model.edit.layers.firstIndex(where: { $0.id == id }) { content(index) }
    }

    @ViewBuilder private func content(_ index: Int) -> some View {
        let layer = model.edit.layers[index]
        let box = layer.box
        LabeledContent("Source") { Text(layer.file.lastPathComponent).lineLimit(1).truncationMode(.middle) }
        if let size = model.sourceSize(layer.file) { LabeledContent("Shape") { ShapeTag(size) } }
        TogetherSection(model: model)
        InspectorSection("Frame") {
            Picker("Frame", selection: Binding(get: { layer.isFullFrame }, set: { full in model.setLayerFrame(index, inset: !full) })) {
                Text("Full Frame").tag(true)
                Text("Inset").tag(false)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityLabel("Frame")
            .arrowsCycle(layer.isFullFrame, through: [true, false]) { full in model.setLayerFrame(index, inset: !full) }
            HStack(spacing: 8) {
                NumberField(label: "X", value: box.minX * model.canvas.width, range: -model.canvas.width...model.canvas.width) { v in
                    model.change { $0.layers[index].box.origin.x = v / model.canvas.width }
                }
                NumberField(label: "Y", value: box.minY * model.canvas.height, range: -model.canvas.height...model.canvas.height) { v in
                    model.change { $0.layers[index].box.origin.y = v / model.canvas.height }
                }
            }
            HStack(spacing: 8) {
                NumberField(label: "W", value: box.width * model.canvas.width, range: 40...model.canvas.width * 2) { v in
                    model.setLayerBox(index, CGRect(x: box.minX, y: box.minY, width: v / model.canvas.width, height: box.height))
                }
                NumberField(label: "H", value: box.height * model.canvas.height, range: 40...model.canvas.height * 2) { v in
                    model.setLayerBox(index, CGRect(x: box.minX, y: box.minY, width: box.width, height: v / model.canvas.height))
                }
            }
            HStack(spacing: 8) {
                NumberField(label: "Rotation", value: layer.rotation, range: -180...180, unit: "degrees") { v in
                    model.change { $0.layers[index].rotation = PreviewSurface.normalized(v) }
                }
                Button("Reset") { model.change { $0.layers[index].rotation = 0 } }
                    .disabled(layer.rotation == 0)
                    .accessibilityLabel("Reset rotation")
            }
            Text("Click the video in the preview to select it and drag to move it. Drag a corner to resize it keeping its shape (⇧ to change the shape, ⌥ from the centre); just outside a corner, drag to rotate (⇧ snaps to 15°).")
                .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 8) {
                if CameraTake.isTake(layer.file) {
                    Button("Place in Corner") { model.placeInCorner(index) }
                        .help("Small, at the corner chosen in Settings › Video, where a new camera take lands. Resets its crop and rotation.")
                }
                Button("Reset to Full Frame") { model.setLayerFrame(index, inset: false) }
                    .disabled(layer.isFullFrame && layer.rotation == 0)
            }
        }
        InspectorSection("Crop") {
            Picker("Crop", selection: Binding(get: { layer.crop.fill }, set: { v in model.setLayerFill(index, v) })) {
                Text("Fill").tag(true)
                Text("Fit").tag(false)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityLabel("Fill or fit the box")
            .arrowsCycle(layer.crop.fill, through: [true, false]) { v in model.setLayerFill(index, v) }
            if !layer.crop.fill && !layer.isFullFrame && model.fittedBox(layer) != nil {
                Button("Fit Box to Picture") { model.fitBoxToPicture(index) }
                    .help("Shrinks the box to the picture, so the handles sit on what you can see")
            }
            NumberField(label: "Scale", value: layer.crop.scale * 100, range: 100...400, unit: "percent") { v in
                model.setCrop(index) { $0.scale = v / 100 }
            }
            HStack(spacing: 8) {
                NumberField(label: "Offset X", value: layer.crop.x, range: -4000...4000) { v in model.setCrop(index) { $0.x = v } }
                NumberField(label: "Offset Y", value: layer.crop.y, range: -4000...4000) { v in model.setCrop(index) { $0.y = v } }
            }
            HStack(spacing: 8) {
                Button(model.croppingLayer == layer.id ? "Done" : "Crop in Preview") { model.toggleCrop(layer.id) }
                    .help("Drag the video inside its box to choose what shows; drag a round handle to scale it. Return when done, Escape to cancel.")
                Button("Reset Crop") { model.change { $0.layers[index].crop = .none } }
                    .disabled(layer.crop == .none)
            }
        }
        InspectorSection("Mask") {
            Picker("Shape", selection: Binding(get: { layer.mask }, set: { v in model.setMask(index, v) })) {
                ForEach(MaskShape.allCases) { shape in
                    Image(systemName: shape.symbol).accessibilityLabel(shape.label).help(shape.label).tag(shape)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityLabel("Mask shape")
            .arrowsCycle(layer.mask, through: MaskShape.allCases) { v in model.setMask(index, v) }
            if layer.mask == .roundedRectangle {
                NumberField(label: "Corner radius", value: layer.cornerRadius, range: 0...960) { v in
                    model.change { $0.layers[index].cornerRadius = v }
                }
            }
            NumberField(label: "Feather", value: layer.feather, range: 0...200) { v in
                model.change { $0.layers[index].feather = v }
            }
            NumberField(label: "Border", value: layer.borderWidth, range: 0...60) { v in
                model.change { $0.layers[index].borderWidth = v }
            }
            if layer.borderWidth > 0 {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Border color").foregroundStyle(.secondary)
                    ColorSwatchPicker(label: "Border color", hex: layer.borderColor, begin: model.checkpoint) { hex in
                        model.edit.layers[index].borderColor = hex
                    }
                }
            }
        }
        InspectorSection("Shadow") {
            ShadowControls(model: model, slot: .layer(layer.id, \.shadow))
        }
        InspectorSection("Backdrop") {
            BackdropControls(model: model, slot: .layer(layer.id, \.backdrop))
        }
        if let linked = layer.linkedClip, let n = model.edit.clips.firstIndex(where: { $0.id == linked }) {
            HStack {
                Label("Linked to Clip \(n + 1)", systemImage: "link").font(.system(size: 12))
                Spacer()
                Button("Unlink") { model.unlink(layer.id) }.controlSize(.small)
                    .help("Let this camera take move on its own, instead of with its screen clip")
            }
            .accessibilityElement(children: .combine)
            .accessibilityAction(named: "Unlink") { model.unlink(layer.id) }
        }
        EffectsEditor(model: model, item: .layer(layer.id))
        AudioControls(audio: layer.audio, hasSound: model.waveform(layer.file).map { !$0.isEmpty }) { body in
            model.setLayerAudio(layer.id, body)
        }
        InspectorSection("Timing") {
            HStack(spacing: 8) {
                TimecodeField(label: "Starts", frames: layer.start) { f in
                    model.checkpoint(); model.setRange(.layer(layer.id), first: f, end: f + layer.count)
                }
                TimecodeField(label: "Ends", frames: layer.stop) { f in
                    model.checkpoint(); model.setRange(.layer(layer.id), first: layer.start, end: f)
                }
            }
            Text("Zooms apply to the main row only.").font(.system(size: 11)).foregroundStyle(.secondary)
        }
        InspectorSection("Arrange") {
            Button { model.moveLayerToMain(layer.id) } label: {
                Label("Move to Main Row", systemImage: "arrow.down.to.line").frame(maxWidth: .infinity, alignment: .leading)
            }
            .help("Put it back in the main sequence, ⌥⌘↓")
        }
        DeleteButton(title: "Delete Overlay", detail: "Undo with ⌘Z.", action: model.deleteSelection)
    }
}

/// Shadow on/off, color, opacity, blur and offset, for text and overlay clips.
struct ShadowControls: View {
    @ObservedObject var model: EditorModel
    let slot: EditSlot<ShadowStyle>

    var body: some View {
        if let shadow = slot.get(model.edit) {
        Toggle("Shadow", isOn: Binding(get: { shadow.on }, set: { v in model.change { slot.set(&$0) { $0.on = v } } }))
        if shadow.on {
            VStack(alignment: .leading, spacing: 6) {
                Text("Shadow color").foregroundStyle(.secondary)
                ColorSwatchPicker(label: "Shadow color", hex: shadow.color, begin: model.checkpoint) { hex in
                    slot.set(&model.edit) { $0.color = hex }
                }
            }
            HStack(spacing: 8) {
                NumberField(label: "Opacity", value: shadow.opacity * 100, range: 0...100, unit: "percent") { v in
                    model.change { slot.set(&$0) { $0.opacity = v / 100 } }
                }
                NumberField(label: "Blur", value: shadow.blur, range: 0...200) { v in
                    model.change { slot.set(&$0) { $0.blur = v } }
                }
            }
            HStack(alignment: .center, spacing: 8) {
                VStack(spacing: 8) {
                    NumberField(label: "Offset X", value: shadow.x, range: -200...200) { v in model.change { slot.set(&$0) { $0.x = v } } }
                    NumberField(label: "Offset Y", value: shadow.y, range: -200...200) { v in model.change { slot.set(&$0) { $0.y = v } } }
                }
                OffsetPuck(x: shadow.x, y: shadow.y, begin: model.checkpoint) { x, y in
                    slot.set(&model.edit) { $0.x = x }
                    slot.set(&model.edit) { $0.y = y }
                }
            }
        }
        }
    }
}

/// A small pad to drag a shadow's offset; the X and Y fields beside it do the same from the keyboard.
struct OffsetPuck: View {
    let x: Double
    let y: Double
    let begin: () -> Void
    let set: (Double, Double) -> Void
    private let side: CGFloat = 56
    private let reach = 60.0
    @State private var dragging = false

    var body: some View {
        let k = Double(side / 2) / reach
        ZStack {
            RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06))
            RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.15))
            Path { p in p.move(to: CGPoint(x: side / 2, y: 4)); p.addLine(to: CGPoint(x: side / 2, y: side - 4))
                p.move(to: CGPoint(x: 4, y: side / 2)); p.addLine(to: CGPoint(x: side - 4, y: side / 2)) }
                .stroke(Color.primary.opacity(0.15), lineWidth: 1)
            Circle().fill(Color.accentColor).frame(width: 10, height: 10)
                .offset(x: CGFloat(max(-reach, min(reach, x)) * k), y: CGFloat(max(-reach, min(reach, y)) * k))
        }
        .frame(width: side, height: side)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0).onChanged { value in
            if !dragging { dragging = true; begin() }
            let px = (Double(value.location.x - side / 2) / k).rounded()
            let py = (Double(value.location.y - side / 2) / k).rounded()
            set(max(-reach, min(reach, px)), max(-reach, min(reach, py)))
        }.onEnded { _ in dragging = false })
        .help("Drag to set the shadow's offset")
        .accessibilityHidden(true)
    }
}

struct ClipInspector: View {
    @ObservedObject var model: EditorModel
    /// Looked up by id each time, so an item that was just moved or removed shows nothing rather than a stale row.
    let id: UUID

    var body: some View {
        if let index = model.edit.clips.firstIndex(where: { $0.id == id }) { content(index) }
    }

    @ViewBuilder private func content(_ index: Int) -> some View {
        let clip = model.edit.clips[index]
        LabeledContent("Source") { Text(clip.file.lastPathComponent).lineLimit(1).truncationMode(.middle) }
        if let size = model.sourceSize(clip.file) { LabeledContent("Shape") { ShapeTag(size) } }
        LabeledContent("Source range") {
            Text("\(clock(frames: clip.first)) – \(clock(frames: clip.end)) of \(clock(frames: model.sourceLength(clip)))")
                .font(.system(size: 11).monospacedDigit())
        }
        TogetherSection(model: model)
        if let size = model.sourceSize(clip.file) { PositionSection(model: model, clip: clip, source: size) }
        InspectorSection("Length") {
            HStack {
                Button("Trim Start Here") { model.trimClip(startEdge: true) }.help("Trim the clip's start to the playhead")
                Button("Trim End Here") { model.trimClip(startEdge: false) }.help("Trim the clip's end to the playhead")
            }
            Button { model.split() } label: { Label("Split at Playhead", systemImage: "scissors").frame(maxWidth: .infinity) }
                .help("Split at playhead, ⌘B. Or use the Blade tool, \(KeyMap.shared.label(.blade)), and click the clip.")
        }
        EffectsEditor(model: model, item: .clip(clip.id))
        AudioControls(audio: clip.audio, hasSound: model.waveform(clip.file).map { !$0.isEmpty }) { body in
            model.setClipAudio(clip.id, body)
        }
        InspectorSection("Arrange") {
            Button { model.moveClip(clip.id, to: index - 1) } label: {
                Label("Move Before Previous Clip", systemImage: "arrow.left.to.line").frame(maxWidth: .infinity, alignment: .leading)
            }
            .disabled(index == 0)
            .help("Swap with the clip before it, ⌥⌘←")
            Button { model.moveClip(clip.id, to: index + 1) } label: {
                Label("Move After Next Clip", systemImage: "arrow.right.to.line").frame(maxWidth: .infinity, alignment: .leading)
            }
            .disabled(index == model.edit.clips.count - 1)
            .help("Swap with the clip after it, ⌥⌘→")
            Button { model.moveClipToOverlay(clip.id) } label: {
                Label("Move to Overlay Row", systemImage: "arrow.up.to.line").frame(maxWidth: .infinity, alignment: .leading)
            }
            .disabled(model.edit.clips.count < 2)
            .help("Play it over the main clips instead, as a cutaway or an inset, ⌥⌘↑. Or drag it up in the timeline.")
        }
        DeleteButton(title: "Delete Clip", detail: "Closes the gap. Undo with ⌘Z.", action: model.deleteSelection)
    }
}

struct TextInspector: View {
    @ObservedObject var model: EditorModel
    /// Looked up by id each time, so an item that was just moved or removed shows nothing rather than a stale row.
    let id: UUID

    static let auto: (Double) -> String = { $0 < 1 ? "Auto" : String(Int($0.rounded())) }
    static let parseAuto: (String) -> Double? = { text in
        let t = text.trimmingCharacters(in: .whitespaces)
        return t.isEmpty || t.lowercased() == "auto" ? 0 : Double(t)
    }

    @FocusState private var editorFocused: Bool

    var body: some View {
        if let index = model.edit.texts.firstIndex(where: { $0.id == id }) { content(index) }
    }

    /// Text added with the text tool is ready to type into, with its placeholder selected.
    private func takeFocus() {
        guard model.focusTextEditor else { return }
        DispatchQueue.main.async {
            model.focusTextEditor = false
            editorFocused = true
            DispatchQueue.main.async { NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil) }
        }
    }

    @ViewBuilder private func content(_ index: Int) -> some View {
        let item = model.edit.texts[index]
        let style = item.style
        // Return adds a line break here.
        TextEditor(text: Binding(get: { item.text }, set: { value in model.edit.texts[index].text = value }))
            .focused($editorFocused)
            .onAppear { takeFocus() }
            .onChange(of: model.focusTextEditor) { takeFocus() }
            .font(.system(size: 13))
            .scrollContentBackground(.hidden)
            .padding(.horizontal, 4).padding(.vertical, 5)
            .frame(minHeight: 48, maxHeight: 110)
            .background(Brand.lanes, in: .rect(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.primary.opacity(0.15)))
            .accessibilityLabel("Text")
            .accessibilityHint("Return adds a line break")
        InspectorSection("Position") {
            HStack(spacing: 8) {
                NumberField(label: "X", value: item.x * model.canvas.width, range: 0...model.canvas.width) { v in
                    model.change { $0.texts[index].x = v / model.canvas.width }
                }
                NumberField(label: "Y", value: item.y * model.canvas.height, range: 0...model.canvas.height) { v in
                    model.change { $0.texts[index].y = v / model.canvas.height }
                }
            }
            HStack {
                Button("Center Across") { model.change { $0.texts[index].x = 0.5 } }
                    .help("Center the text across the frame")
                Spacer()
            }
            Text("Drag the text in the preview to place it. Arrow keys nudge 1 px, ⇧ for 10, once the preview is focused.")
                .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        InspectorSection("Box") {
            HStack(spacing: 8) {
                NumberField(label: "W", value: (item.width ?? 0) * model.canvas.width, range: 0...model.canvas.width,
                            format: Self.auto, parse: Self.parseAuto) { v in
                    model.change { $0.texts[index].width = v < 1 ? nil : max(40, v) / model.canvas.width }
                }
                NumberField(label: "H", value: (item.height ?? 0) * model.canvas.height, range: 0...model.canvas.height,
                            format: Self.auto, parse: Self.parseAuto) { v in
                    model.change { $0.texts[index].height = v < 1 ? nil : max(20, v) / model.canvas.height }
                }
            }
            HStack(spacing: 8) {
                NumberField(label: "Rotation", value: item.rotation, range: -180...180, unit: "degrees",
                            format: { "\(Int($0.rounded()))°" },
                            parse: { Double($0.replacingOccurrences(of: "°", with: "").trimmingCharacters(in: .whitespaces)) }) { v in
                    model.change { $0.texts[index].rotation = v }
                }
                Button("Reset") { model.change { $0.texts[index].rotation = 0 } }
                    .disabled(item.rotation == 0)
            }
            Text("Drag the handles in the preview to resize the box, or just outside a corner to rotate (⇧ snaps to 15°). Auto fits the text; clear a field to go back to Auto.")
                .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        InspectorSection("Style") {
            FontChooser(family: style.family, fontsUsed: { Set(model.edit.texts.map(\.style.family)) }) { family in
                model.change { $0.texts[index].style.family = family }
            }
            HStack(spacing: 8) {
                Picker("Weight", selection: Binding(get: { style.weight }, set: { w in model.change { $0.texts[index].style.weight = w } })) {
                    ForEach(TextStyle.Weight.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .accessibilityLabel("Weight")
                NumberField(label: "Size", value: style.size, range: 12...400, showsLabel: false) { v in
                    model.change { $0.texts[index].style.size = v }
                }
                .frame(width: 64)
                .help("Size in output pixels")
            }
            HStack(spacing: 8) {
                NumberField(label: "Line height", value: style.lineHeight * 100, range: 50...300, unit: "percent") { v in
                    model.change { $0.texts[index].style.lineHeight = v / 100 }
                }
                .help("Space between wrapped lines, as a percentage of the font's line height")
                NumberField(label: "Letter spacing", value: style.letterSpacing, range: -40...200) { v in
                    model.change { $0.texts[index].style.letterSpacing = v }
                }
                .help("Extra space between letters, in output pixels")
            }
            Picker("Alignment", selection: Binding(get: { style.alignment }, set: { a in model.change { $0.texts[index].style.alignment = a } })) {
                ForEach(TextStyle.Alignment.allCases) { a in
                    Image(systemName: a.symbol).accessibilityLabel(a.title).tag(a)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityLabel("Alignment")
            .arrowsCycle(style.alignment, through: TextStyle.Alignment.allCases) { a in model.change { $0.texts[index].style.alignment = a } }
            VStack(alignment: .leading, spacing: 6) {
                Text("Color").foregroundStyle(.secondary)
                ColorSwatchPicker(label: "Text color", hex: style.color, begin: model.checkpoint) { hex in
                    model.edit.texts[index].style.color = hex
                }
            }
            ShadowControls(model: model, slot: .text(model.edit.texts[index].id, \.style.shadow))
            Toggle("Backing", isOn: Binding(get: { style.backing }, set: { v in model.change { $0.texts[index].style.backing = v } }))
                .help("A rounded panel behind the text")
            if style.backing {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Backing color").foregroundStyle(.secondary)
                    ColorSwatchPicker(label: "Backing color", hex: style.backingColor, begin: model.checkpoint) { hex in
                        model.edit.texts[index].style.backingColor = hex
                    }
                }
                HStack {
                    Text("Opacity").foregroundStyle(.secondary)
                    Slider(value: Binding(get: { style.backingOpacity }, set: { model.edit.texts[index].style.backingOpacity = $0 }),
                           in: 0.1...1, onEditingChanged: { if $0 { model.checkpoint() } })
                        .accessibilityLabel("Backing opacity")
                        .accessibilityValue("\(Int(style.backingOpacity * 100)) percent")
                    NumberField(label: "Backing opacity", value: style.backingOpacity * 100, range: 10...100, showsLabel: false,
                                unit: "percent", format: { "\(Int($0.rounded()))%" },
                                parse: { Double($0.replacingOccurrences(of: "%", with: "").trimmingCharacters(in: .whitespaces)) }) { v in
                        model.change { $0.texts[index].style.backingOpacity = v / 100 }
                    }
                    .frame(width: 58)
                }
            }
        }
        InspectorSection("Timing") {
            HStack(spacing: 8) {
                TimecodeField(label: "In", frames: item.first) { f in model.checkpoint(); model.setRange(.text(item.id), first: f, end: f + item.end - item.first) }
                TimecodeField(label: "Out", frames: item.end) { f in model.checkpoint(); model.setRange(.text(item.id), first: item.first, end: f) }
            }
        }
        DeleteButton(title: "Delete Text", detail: "Undo with ⌘Z.", action: model.deleteSelection)
    }
}

struct ChapterInspector: View {
    @ObservedObject var model: EditorModel
    /// Looked up by id each time, so an item that was just moved or removed shows nothing rather than a stale row.
    let id: UUID

    var body: some View {
        if let chapter = model.edit.chapters.first(where: { $0.id == id }) { content(chapter) }
    }

    @ViewBuilder private func content(_ chapter: Chapter) -> some View {
        StepTextField(model: model, id: id, label: "Step title", path: \.title)
        StepTextField(model: model, id: id, label: "What the viewer does", path: \.instruction, lines: 2...6)
        HStack {
            StepAltStatus(chapter: chapter)
            Spacer()
            Button("Open in Steps") { model.viewMode = .steps }
                .help("Alt text, the screenshot and the page preview, ⌘3")
        }
        Picker("Color", selection: Binding(get: { chapter.color % 3 }, set: { model.setChapterColor(id, $0) })) {
            Text("Blue").tag(0); Text("Orange").tag(1); Text("Teal").tag(2)
        }
        .pickerStyle(.segmented)
        Button(model.folded.contains(id) ? "Unfold" : "Fold") { model.toggleFold(id) }
        DeleteButton(title: "Delete Step", detail: "The video stays; only the step goes.", action: model.deleteSelection)
    }
}

struct ProjectSummary: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        if model.edit.clips.isEmpty {
            Text("Record a clip with ⇧⌘N or import a movie with ⌘I.").foregroundStyle(.secondary)
            HStack {
                Button("Add Clip…") { model.addClip() }
                Button("Import…", action: model.importVideo)
            }
        } else {
            VideoShapePicker(model: model, selection: Binding(get: { model.edit.canvas }, set: { model.setShape($0) }))
            BackgroundControls(model: model)
            LabeledContent("Zooms", value: "\(model.edit.zooms.count)")
            LabeledContent("Text", value: "\(model.edit.texts.count)")
            LabeledContent("Clicks and shortcuts", value: "\(model.placedEvents.count)")
            LabeledContent("Steps", value: "\(max(1, model.edit.chapters.count))")
            InspectorSection("Audio") {
                NumberField(label: "Mix volume", value: model.edit.audioVolume, range: ClipAudio.range, unit: "decibels") { v in
                    model.change { $0.audioVolume = v }
                }
                Text("Every clip's sound together. Hide the Audio track to mute it all.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Text("Select something on the timeline to edit it. \(KeyMap.shared.label(.select)) selects, \(KeyMap.shared.label(.blade)) is the blade, \(KeyMap.shared.label(.framing)) draws a zoom, \(KeyMap.shared.label(.text)) adds text. Change these in Settings (⌘,).")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Storyboard

struct StoryboardView: View {
    @ObservedObject var model: EditorModel

    /// Every picture has the same height, so rows line up whatever shapes are in them. Lower when some are wide,
    /// so more than two fit in a row.
    private var pictureHeight: CGFloat {
        model.edit.clips.contains { StoryboardCard.aspect($0, model) > 1.2 } ? 184 : 220
    }

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                CardFlow(spacing: 14) {
                    ForEach(Array(model.edit.clips.enumerated()), id: \.element.id) { index, clip in
                        StoryboardCard(model: model, index: index, clip: clip, height: pictureHeight,
                                       maxWidth: max(200, geometry.size.width - 32 - 16))
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                if model.edit.clips.isEmpty {
                    Text("No clips yet. Record with ⌘⇧N or import with ⌘I.").foregroundStyle(.secondary).padding(40)
                        .frame(maxWidth: .infinity)
                }
            }
        }
    }
}

/// Cards of different widths in rows, in the order they're written.
struct CardFlow: Layout {
    var spacing: CGFloat = 14

    private func place(_ subviews: Subviews, width: CGFloat) -> (points: [CGPoint], size: CGSize) {
        var points: [CGPoint] = []
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width + 0.5 { x = 0; y += row + spacing; row = 0 }
            points.append(CGPoint(x: x, y: y))
            widest = max(widest, x + size.width)
            x += size.width + spacing
            row = max(row, size.height)
        }
        return (points, CGSize(width: widest, height: y + row))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        place(subviews, width: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        // The width the size was worked out for: bounds are only as wide as the widest row.
        for (view, p) in zip(subviews, place(subviews, width: proposal.width ?? bounds.width).points) {
            view.place(at: CGPoint(x: bounds.minX + p.x, y: bounds.minY + p.y), proposal: .unspecified)
        }
    }
}

struct StoryboardCard: View {
    @ObservedObject var model: EditorModel
    let index: Int
    let clip: Clip
    let height: CGFloat
    let maxWidth: CGFloat
    @State private var targeted = false

    /// The recording's own shape. The video's, until the file has been read.
    static func aspect(_ clip: Clip, _ model: EditorModel) -> CGFloat {
        guard let size = model.sourceSize(clip.file), size.width > 0, size.height > 0 else { return model.edit.canvas.aspect }
        return size.width / size.height
    }

    var body: some View {
        let selected: Bool = model.selection == .clip(clip.id)
        let source = model.sourceSize(clip.file)
        let aspect = Self.aspect(clip, model)
        let width = min(maxWidth, height * aspect)
        let picture = CGSize(width: width, height: width / aspect)
        let crop = source.map { ShapeCrop(source: $0, placement: clip.placement, canvas: model.edit.canvas) } ?? ShapeCrop(source: aspect, video: model.edit.canvas.aspect)
        let label: String = "Clip \(index + 1), \(spoken(frames: clip.count))" + (source.map { ", " + ShapeName($0).spoken } ?? "")
        let cropHelp: String = crop.isVisible ? clip.placement == nil ? "The dimmed \(crop.edges) fall outside the video's shape, \(model.edit.canvas.name.text)"
            : "The dimmed parts fall outside the video" : ""
        let cropValue: String = crop.isVisible ? clip.placement == nil ? "The video's shape cuts off its \(crop.edges)" : "The video cuts off its \(crop.edges)" : ""
        card(picture: picture, crop: crop, source: source)
        .frame(width: max(104, picture.width))
        .padding(8)
        .background(Brand.raised, in: .rect(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(selected ? Brand.live : .primary.opacity(0.12),
                                                                  lineWidth: selected ? 2 : 1))
        .overlay(alignment: .leading) {
            if targeted {
                Capsule().fill(Color.accentColor).frame(width: 4).padding(.vertical, 8).offset(x: -9)
                    .accessibilityHidden(true)
            }
        }
        .contentShape(.rect(cornerRadius: 14))
        .onTapGesture { model.selection = .clip(clip.id); model.seek(model.edit.start(of: index)) }
        .draggable(clip.id.uuidString) {
            Text("Clip \(index + 1)").font(.system(size: 12, weight: .semibold))
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(Brand.panel, in: .capsule)
        }
        .dropDestination(for: String.self) { items, _ in
            guard let id = items.first.flatMap(UUID.init(uuidString:)) else { return false }
            model.moveClip(id, to: index)
            model.selection = .clip(id)
            return true
        } isTargeted: { targeted = $0 }
        .contextMenu {
            Button("Move Earlier") { model.moveClip(clip.id, to: index - 1) }.disabled(index == 0)
            Button("Move Later") { model.moveClip(clip.id, to: index + 1) }.disabled(index == model.edit.clips.count - 1)
            PositionMenu(model: model, id: clip.id)
            TogetherMenu(model: model, item: .clip(clip.id))
            Button("Delete", role: .destructive) { model.selection = .clip(clip.id); model.deleteSelection() }
        }
        .help(cropHelp)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(cropValue)
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
        .accessibilityAction { model.selection = .clip(clip.id) }
        .accessibilityAction(named: "Move earlier") { model.moveClip(clip.id, to: index - 1) }
        .accessibilityAction(named: "Move later") { model.moveClip(clip.id, to: index + 1) }
        .accessibilityAction(named: "Delete") { model.selection = .clip(clip.id); model.deleteSelection() }
    }

    private func card(picture: CGSize, crop: ShapeCrop, source: CGSize?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ClipStrip(clip: clip, height: picture.height, maxFrames: 1)
                .frame(width: picture.width, height: picture.height)
                .overlay { if crop.isVisible { CroppedEdges(crop: crop) } }
                .clipShape(.rect(cornerRadius: min(10, min(picture.width, picture.height) / 6)))
                // A very long strip is lower than the rest and a very thin one narrower than its title.
                .frame(minWidth: 104, minHeight: height)
            HStack(spacing: 6) {
                Text("Clip \(index + 1)").font(.system(size: 12, weight: .semibold)).lineLimit(1).fixedSize()
                Spacer(minLength: 0)
                Text(clock(frames: clip.count)).font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
                    .lineLimit(1).fixedSize()
            }
            if let source { ShapeTag(source) }
        }
    }
}

/// Dims the parts of a recording that fall outside the video.
struct CroppedEdges: View {
    let crop: ShapeCrop

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let shown = CGRect(x: size.width * crop.shown.minX, y: size.height * crop.shown.minY,
                               width: size.width * crop.shown.width, height: size.height * crop.shown.height)
            Path { $0.addRect(CGRect(origin: .zero, size: size)); $0.addRect(shown) }
                .fill(.black.opacity(0.4), style: FillStyle(eoFill: true))
            // The line keeps the edge visible on a dark recording.
            Path { path in
                for x in [shown.minX, shown.maxX] where x > 0.5 && x < size.width - 0.5 {
                    path.move(to: CGPoint(x: x, y: shown.minY)); path.addLine(to: CGPoint(x: x, y: shown.maxY))
                }
                for y in [shown.minY, shown.maxY] where y > 0.5 && y < size.height - 0.5 {
                    path.move(to: CGPoint(x: shown.minX, y: y)); path.addLine(to: CGPoint(x: shown.maxX, y: y))
                }
            }
            .stroke(.white.opacity(0.7), lineWidth: 1)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - Thumbnails

/// Frames from a clip's source range, each whole and in the recording's own shape: one picture, or a strip of them.
struct ClipStrip: View {
    let clip: Clip
    let height: CGFloat
    var maxFrames = 12
    @State private var images: [CGImage] = []

    var body: some View {
        GeometryReader { geometry in
            if maxFrames == 1 {
                if let image = images.first {
                    Image(decorative: image, scale: 1).resizable().interpolation(.high)
                        .frame(width: geometry.size.width, height: geometry.size.height)
                }
            } else {
                strip(geometry.size)
            }
        }
        .background(.quaternary)
        .accessibilityHidden(true)
        .task(id: key) { await load() }
    }

    private var key: String { "\(clip.file.path)-\(clip.first)-\(clip.end)-\(Int(height))-\(maxFrames)" }

    /// Strips made before, for when a clip scrolls back into view.
    private final class Strip { let images: [CGImage]; init(_ images: [CGImage]) { self.images = images } }
    private static let made: NSCache<NSString, Strip> = {
        let cache = NSCache<NSString, Strip>()
        cache.totalCostLimit = 64 << 20
        return cache
    }()

    /// The strip is cut into parts, one for each moment. A part wider than its picture repeats it.
    @ViewBuilder private func strip(_ size: CGSize) -> some View {
        if let first = images.first, size.width > 0, size.height > 0 {
            let tile = size.height * CGFloat(first.width) / CGFloat(max(1, first.height))
            let parts = max(1, min(images.count, Int(size.width / tile)))
            // Parts begin where a picture ends, so none is cut except by the clip's own end.
            let edges = (0...parts).map { $0 == parts ? size.width : (size.width * CGFloat($0) / CGFloat(parts) / tile).rounded() * tile }
            HStack(spacing: 0) {
                ForEach(0..<parts, id: \.self) { i in
                    let image = images[i * images.count / parts]
                    Image(decorative: image, scale: CGFloat(image.height) / size.height).resizable(resizingMode: .tile)
                        .frame(width: max(0, edges[i + 1] - edges[i]), height: size.height)
                }
            }
        }
    }

    private func load() async {
        let key = key as NSString
        if let kept = Self.made.object(forKey: key) { images = kept.images; return }
        let source = AVURLAsset(url: clip.file)
        let generator = AVAssetImageGenerator(asset: source)
        generator.appliesPreferredTrackTransform = true
        // Two pixels a point, and room for a recording four times as wide as it's high.
        generator.maximumSize = CGSize(width: height * 8, height: height * 2)
        generator.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 2)
        generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 2)
        guard let track = try? await source.loadTracks(withMediaType: .video).first,
              let range = try? await track.load(.timeRange) else { return }
        let n = max(1, min(maxFrames, clip.count / Int(frameRate) + 1))
        var result: [CGImage] = []
        for i in 0..<n {
            let frame = clip.first + clip.count * i / n
            if let image = try? await generator.image(at: range.start + time(frame)).image { result.append(image) }
            if Task.isCancelled { return }
        }
        images = result
        if result.count == n { Self.made.setObject(Strip(result), forKey: key, cost: result.reduce(0) { $0 + $1.bytesPerRow * $1.height }) }
    }
}

// MARK: - Menu commands

struct DemoItCommands: Commands {
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.openSettings) private var openSettings

    /// True while a text field is being typed in, so editing commands go to the text instead.
    /// The transcript is text too, but its words are the edit: ⌘Z there undoes the edit.
    @MainActor private static var typing: Bool {
        let responder = NSApp.keyWindow?.firstResponder
        return responder is NSText && !(responder is TranscriptTextView)
    }

    var body: some Commands {
        let open = openWindow
        let dismiss = dismissWindow
        let settings = openSettings
        let _ = {
            WindowOpener.shared.openSettings = { settings() }
            WindowOpener.shared.openEditor = { open(id: "editor") }
            WindowOpener.shared.openWelcome = { open(id: "welcome") }
            WindowOpener.shared.closeWelcome = { dismiss(id: "welcome") }
        }()
        let model = EditorModel.shared
        CommandGroup(after: .appInfo) { CheckForUpdatesButton() }
        CommandGroup(replacing: .help) {
            ForEach(FeedbackKind.allCases) { kind in
                Button("\(kind.title)…") {
                    FeedbackDraft.shared.kind = kind
                    open(id: "feedback")
                }
            }
            Divider()
            Button("demo it Website") { NSWorkspace.shared.open(URL(string: "https://demoit.app")!) }
        }
        CommandGroup(after: .appSettings) {
            Button("Set Up Permissions…") {
                open(id: "welcome")
                DispatchQueue.main.async { NotificationCenter.default.post(name: .demoItShowSetup, object: nil) }
            }
        }
        CommandGroup(replacing: .newItem) {
            Button("New Project…") { open(id: "welcome") }
                .keyboardShortcut("n")
            ProjectCopyButton(model: model) { openWindow(id: "editor") }
            Button("Add Clip…") { model.addClip() }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            Button("Record Narration…") { model.recordNarration() }
                .keyboardShortcut("n", modifiers: [.command, .shift, .option])
            Button("Record Camera…") { model.recordCamera() }
                .keyboardShortcut("n", modifiers: [.command, .shift, .control])
            Divider()
            Button("Show Editor") { openWindow(id: "editor") }
                .keyboardShortcut("e", modifiers: [.command, .shift])
            Button("Import Video…") { openWindow(id: "editor"); model.importVideo() }.keyboardShortcut("i")
            Button("Open Project…") { openWindow(id: "editor"); model.openEdit() }.keyboardShortcut("o")
        }
        CommandGroup(replacing: .saveItem) {
            Button("Save") { model.saveEdit() }.keyboardShortcut("s")
            Button("Save As…") { model.saveEditAs() }.keyboardShortcut("s", modifiers: [.command, .shift])
            Divider()
            Button("Export…") { model.exportCurrent() }.keyboardShortcut("e")
            Button("Export MP4…") { model.export() }
            Button("Export Tutorial Page…") { openWindow(id: "editor"); model.exportPage() }
                .keyboardShortcut("e", modifiers: [.command, .option])
        }
        CommandGroup(replacing: .undoRedo) {
            Button("Undo") {
                if Self.typing { NSApp.keyWindow?.firstResponder?.undoManager?.undo() } else { model.undo() }
            }.keyboardShortcut("z")
            Button("Redo") {
                if Self.typing { NSApp.keyWindow?.firstResponder?.undoManager?.redo() } else { model.redo() }
            }.keyboardShortcut("z", modifiers: [.command, .shift])
        }
        CommandMenu("Timeline") {
            Button("Add Zoom at Playhead") { model.addZoom(at: model.frame) }
                .keyboardShortcut("z", modifiers: [.command, .option])
            Button("Add Text at Playhead") { model.addText(at: model.frame) }
                .keyboardShortcut("t", modifiers: [.command, .option])
            Button("Add Step at Playhead") { model.addChapter() }.keyboardShortcut("k", modifiers: [.command, .shift])
            Divider()
            Button("Edit Framing of Selected Zoom") { model.editFraming() }
                .keyboardShortcut("f", modifiers: [.command, .option])
            Menu("Zoom Transition") {
                Button("Cut") { model.setTransition(.cut) }
                Button("Ease") { model.setTransition(.ease) }
            }
            Button("Duplicate") { model.duplicateSelection() }.keyboardShortcut("d")
            Button("Select All Items") { model.selectAll() }
            // Always enabled: the menu's enabled state doesn't refresh as the selection changes, so a
            // disabled item swallowed ⌘G with a beep. These say what's missing when there's nothing to group.
            Button("Group") { model.groupSelection() }.keyboardShortcut("g")
            Button("Ungroup") { model.ungroupSelection() }.keyboardShortcut("g", modifiers: [.command, .shift])
            Button("Delete Selection") {
                // ⌘⌫ in a text field still deletes to the start of the line.
                if Self.typing { NSApp.sendAction(#selector(NSStandardKeyBindingResponding.deleteToBeginningOfLine(_:)), to: nil, from: nil) }
                else if let words = NSApp.keyWindow?.firstResponder as? TranscriptTextView { words.deleteOrRestore() }
                else { model.deleteSelection() }
            }
            .keyboardShortcut(.delete, modifiers: .command)
            Divider()
            Button("Fold Step") { model.foldCurrent() }.keyboardShortcut("[", modifiers: [.command, .option])
            Button("Unfold Step") { model.unfoldCurrent() }.keyboardShortcut("]", modifiers: [.command, .option])
            Button("Focus Current Step") { model.focusCurrent() }.keyboardShortcut("0", modifiers: [.command, .option])
            Divider()
            Button("Show or Hide Selected Track") { model.toggleHidden(model.track(of: model.selection)) }
                .keyboardShortcut("h", modifiers: [.control, .option])
            Button("Lock or Unlock Selected Track") { model.toggleLocked(model.track(of: model.selection)) }
                .keyboardShortcut("l", modifiers: [.control, .option])
            Button("Collapse or Expand Selected Track") { model.toggleCollapsed(model.track(of: model.selection)) }
                .keyboardShortcut("c", modifiers: [.control, .option])
            Button("Show All Input Events") { model.showAllEvents() }
            Divider()
            VideoShapeMenu(model: model)
        }
        CommandMenu("Clip") {
            Button("Split at Playhead") { model.split() }.keyboardShortcut("b")
            Divider()
            Button("Copy Effects") { model.copyEffects(model.selection) }
                .keyboardShortcut("c", modifiers: [.command, .option])
                .disabled(!(model.effects(of: model.selection)?.list.isEmpty == false))
            Button("Paste Effects") { model.pasteEffects(model.selection) }
                .keyboardShortcut("v", modifiers: [.command, .option])
                .disabled(model.copiedEffects == nil || model.effects(of: model.selection) == nil)
            Button("Bypass Effects") {
                if let s = model.selection, let e = model.effects(of: s) { model.setEffectsBypassed(s, !e.bypassed) }
            }
            .disabled(!(model.effects(of: model.selection)?.list.isEmpty == false))
            Divider()
            Button("Unlink Audio") { if let s = model.selection { model.detachAudio(s) } }
                .keyboardShortcut("d", modifiers: [.control, .option])
                .disabled(!model.canDetachAudio)
            Button("Trim Start to Playhead") { model.trimClip(startEdge: true) }
                .keyboardShortcut("[", modifiers: [.command, .shift])
            Button("Trim End to Playhead") { model.trimClip(startEdge: false) }
                .keyboardShortcut("]", modifiers: [.command, .shift])
            Divider()
            Button("Move Clip Before Previous") {
                if let i = model.selectedClip { model.moveClip(model.edit.clips[i].id, to: i - 1) }
            }
            .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
            Button("Move Clip After Next") {
                if let i = model.selectedClip { model.moveClip(model.edit.clips[i].id, to: i + 1) }
            }
            .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
            Divider()
            Menu("Clip Position") {
                Button("Fill Video") { if let i = model.selectedClip { model.place(model.edit.clips[i].id, .fill) } }
                Button("Fit in Video") { if let i = model.selectedClip { model.place(model.edit.clips[i].id, .fit) } }
                Button("Reset Position") { if let i = model.selectedClip { model.place(model.edit.clips[i].id, .reset) } }
                Divider()
                Button("Move in Preview") { if let i = model.selectedClip { model.moveClipInPreview(model.edit.clips[i].id) } }
                Button("Use Position for All Clips") { if let i = model.selectedClip { model.usePlacementForAll(model.edit.clips[i].id) } }
            }
            .disabled(model.selectedClip == nil)
            TogetherMenu(model: model)
            Button("Move to Overlay Row") {
                if let i = model.selectedClip { model.moveClipToOverlay(model.edit.clips[i].id) }
            }
            .keyboardShortcut(.upArrow, modifiers: [.command, .option])
            .disabled(model.selectedClip == nil || model.edit.clips.count < 2)
            Button("Move to Main Row") {
                if case .layer(let id) = model.selection { model.moveLayerToMain(id) }
            }
            .keyboardShortcut(.downArrow, modifiers: [.command, .option])
            .disabled(model.selectedLayer == nil)
            Button("Make Inset") { if let i = model.selectedLayer { model.setLayerFrame(i, inset: true) } }
                .disabled(model.selectedLayer.map { !model.edit.layers[$0].isFullFrame } ?? true)
            Button("Make Full Frame") { if let i = model.selectedLayer { model.setLayerFrame(i, inset: false) } }
                .disabled(model.selectedLayer.map { model.edit.layers[$0].isFullFrame } ?? true)
            Button(model.croppingLayer != nil ? "Finish Cropping" : "Crop in Preview") {
                if case .layer(let id) = model.selection { model.toggleCrop(id) }
            }
            .keyboardShortcut("k", modifiers: [.command, .option])
            .disabled(model.selectedLayer == nil)
            Button("Select Next Overlay at Playhead") { model.selectNextOverlayHere() }
                .keyboardShortcut("o", modifiers: [.command, .option])
            Button("Move Playhead to Selected Overlay") { if case .layer(let id) = model.selection { model.goToOverlay(id) } }
                .disabled(model.selectedLayer == nil)
            Button("Reset Crop") { if let i = model.selectedLayer { model.change { $0.layers[i].crop = .none } } }
                .disabled(model.selectedLayer.map { model.edit.layers[$0].crop == .none } ?? true)
            Menu("Mask Shape") {
                ForEach(MaskShape.allCases) { shape in
                    Button(shape.label) { if let i = model.selectedLayer { model.setMask(i, shape) } }
                }
            }
            .disabled(model.selectedLayer == nil)
            Divider()
            Button("Show Source in Finder") { model.revealSelectedClip() }
                .keyboardShortcut("r", modifiers: [.command, .shift])
        }
        CommandGroup(after: .toolbar) {
            ForEach(EditorModel.Layout.allCases) { layout in
                Button("\(layout.label) Layout") { model.viewMode = .timeline; model.layout = layout }
                    .keyboardShortcut(KeyEquivalent(Character("\(layout.rawValue)")), modifiers: .control)
            }
            Menu("Panels") {
                Toggle("Transcript", isOn: Binding(get: { model.shows(.transcript) }, set: { _ in model.toggle(.transcript) }))
                Toggle("Inspector", isOn: Binding(get: { model.shows(.inspector) }, set: { _ in model.toggle(.inspector) }))
                Toggle("Timeline", isOn: Binding(get: { model.shows(.timeline) }, set: { _ in model.toggle(.timeline) }))
                Divider()
                Button("Reset This Layout") { model.resetLayout() }
            }
            Divider()
            Button("Zoom Preview In") { model.stepPreviewZoom(1, fitScale: model.previewFitScale) }
                .keyboardShortcut("=", modifiers: .command)
            Button("Zoom Preview Out") { model.stepPreviewZoom(-1, fitScale: model.previewFitScale) }
                .keyboardShortcut("-", modifiers: .command)
            Button("Fit Preview") { model.fitPreview() }
                .keyboardShortcut("0", modifiers: .command)
            Divider()
            Button("Storyboard") { model.viewMode = .storyboard }.keyboardShortcut("1")
            Button("Timeline") { model.viewMode = .timeline }.keyboardShortcut("2")
            Button("Steps") { model.viewMode = .steps }.keyboardShortcut("3")
            Toggle("Safe-Area Guide", isOn: Binding(get: { model.guide }, set: { model.guide = $0 }))
        }
    }
}


// MARK: - Clicks and shortcuts

/// Draws the clicks and shortcuts showing at the playhead, with the same images the export uses.
struct InputMarksView: View {
    @FollowsPlayhead var model: EditorModel
    let size: CGSize
    /// The main clip being moved: its clicks go with it.
    var draft: ClipStage.Draft?

    var body: some View {
        let k = size.width / model.canvas.width
        let f = model.frame
        let live = model.inputMarks(without: model.framingZoom).filter { $0.first <= f && f < $0.end }
        ZStack(alignment: .topLeading) {
            ForEach(live) { mark in
                if mark.click {
                    let p = CGFloat(f - mark.first) / CGFloat(max(1, mark.end - mark.first))
                    if let image = InputArt.click(mark.style, progress: p) {
                        Image(decorative: image, scale: 1)
                            .resizable()
                            .frame(width: CGFloat(image.width) * k, height: CGFloat(image.height) * k)
                            .position(x: mark.point(at: f).x * k, y: mark.point(at: f).y * k)
                    }
                } else if let keys = mark.keys, let image = InputArt.keys(keys, style: mark.style) {
                    let c = InputArt.keyCentre(mark.style, row: mark.row, canvas: model.edit.canvas)
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .frame(width: CGFloat(image.width) * k, height: CGFloat(image.height) * k)
                        .position(x: c.x * k, y: c.y * k)
                }
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .opacity(model.hidden.contains(.input) ? 0.3 : 1)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// One recorded click or shortcut: show or hide it, and how clicks and shortcuts look.
struct InputInspector: View {
    @ObservedObject var model: EditorModel
    let key: String

    var body: some View {
        if let item = model.placedEvents.first(where: { $0.key == key }) { content(item) }
    }

    @ViewBuilder private func content(_ item: EditorModel.PlacedEvent) -> some View {
        let own = model.edit.inputOverrides[key] != nil
        let style = model.inputStyle(key)
        let target: String? = own ? key : nil
        InspectorSection(item.click ? (item.event.drag == true ? "Drag" : "Click") : "Shortcut") {
            Toggle(item.click ? "Show this click in the video" : "Show this shortcut in the video",
                   isOn: Binding(get: { !item.hidden }, set: { model.setEventHidden(key, !$0) }))
            Toggle("Style this one on its own", isOn: Binding(get: { own }, set: { model.setInputOwnStyle(key, $0) }))
            Text(own ? "Changes below apply to this one only." : "Changes below apply to every click and shortcut.")
                .font(.system(size: 11)).foregroundStyle(.secondary)
            Button("Move Playhead Here") { model.seek(model.inputSpan(item).first) }
        }
        let span = model.inputSpan(item)
        InspectorSection("Timing") {
            HStack(spacing: 8) {
                TimecodeField(label: "Starts", frames: span.first) { f in
                    model.checkpoint(); model.setRange(.input(key), first: f, end: f + span.end - span.first)
                }
                TimecodeField(label: "Ends", frames: span.end) { f in
                    model.checkpoint(); model.setRange(.input(key), first: span.first, end: f)
                }
            }
            HStack(spacing: 6) {
                Button { model.selection = .input(key); model.nudge(-1) } label: { Image(systemName: "chevron.left") }
                    .accessibilityLabel("Move earlier 1 frame").help("Move earlier 1 frame (,)")
                Button { model.selection = .input(key); model.nudge(1) } label: { Image(systemName: "chevron.right") }
                    .accessibilityLabel("Move later 1 frame").help("Move later 1 frame (.)")
                Spacer()
                Button("Reset Timing") { model.change { $0.inputTiming[key] = nil } }
                    .disabled(model.edit.inputTiming[key] == nil)
            }
            Text("Drag it on the Input track, or drag an edge. , and . nudge by a frame, ⇧ for 10.")
                .font(.system(size: 11)).foregroundStyle(.secondary)
        }
        if item.click {
            InspectorSection("Click style") {
                Picker("Style", selection: Binding(get: { style.click }, set: { v in model.setInputStyle(target) { $0.click = v } })) {
                    ForEach(InputStyle.Click.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .accessibilityLabel("Click style")
                VStack(alignment: .leading, spacing: 6) {
                    Text("Color").foregroundStyle(.secondary)
                    ColorSwatchPicker(label: "Click color", hex: style.clickColor, begin: model.checkpoint) { hex in
                        if let target, model.edit.inputOverrides[target] != nil { model.edit.inputOverrides[target]?.clickColor = hex }
                        else { model.edit.inputStyle.clickColor = hex }
                    }
                }
                HStack(spacing: 8) {
                    NumberField(label: "Size", value: style.clickSize, range: 20...400) { v in model.setInputStyle(target) { $0.clickSize = v } }
                    NumberField(label: "Opacity", value: style.clickOpacity * 100, range: 5...100, unit: "percent") { v in
                        model.setInputStyle(target) { $0.clickOpacity = v / 100 }
                    }
                }
                NumberField(label: "Duration", value: Double(style.clickFrames) / Double(frameRate), range: 0.1...3, step: 0.1, unit: "seconds",
                            format: { String(format: "%.1f s", $0) },
                            parse: { Double($0.replacingOccurrences(of: "s", with: "").trimmingCharacters(in: .whitespaces)) }) { v in
                    model.setInputStyle(target) { $0.clickFrames = max(1, Int((v * Double(frameRate)).rounded())) }
                }
            }
        } else {
            InspectorSection("Shortcut style") {
                Picker("Place", selection: Binding(get: { style.keyPlace }, set: { v in model.setInputStyle(target) { $0.keyPlace = v } })) {
                    ForEach(InputStyle.KeyPlace.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .accessibilityLabel("Shortcut position")
                Picker("Look", selection: Binding(get: { style.keyDark }, set: { v in model.setInputStyle(target) { $0.keyDark = v } })) {
                    Text("Dark").tag(true)
                    Text("Light").tag(false)
                }
                .pickerStyle(.segmented)
                .accessibilityLabel("Shortcut badge look")
                HStack(spacing: 8) {
                    NumberField(label: "Size", value: style.keySize, range: 24...200) { v in model.setInputStyle(target) { $0.keySize = v } }
                    NumberField(label: "Duration", value: Double(style.keyFrames) / Double(frameRate), range: 0.2...5, step: 0.1, unit: "seconds",
                                format: { String(format: "%.1f s", $0) },
                                parse: { Double($0.replacingOccurrences(of: "s", with: "").trimmingCharacters(in: .whitespaces)) }) { v in
                        model.setInputStyle(target) { $0.keyFrames = max(1, Int((v * Double(frameRate)).rounded())) }
                    }
                }
            }
        }
        DeleteButton(title: item.click ? "Hide Click" : "Hide Shortcut",
                     detail: "Leaves it out of the video. It stays on the Input track, dimmed, to show again.") {
            model.setEventHidden(key, true)
        }
    }
}


/// Dims, and can blur, everything under an overlay clip while it plays.
struct BackdropControls: View {
    @ObservedObject var model: EditorModel
    let slot: EditSlot<Backdrop>

    var body: some View {
        if let b = slot.get(model.edit) {
        Toggle("Dim what's behind", isOn: Binding(get: { b.on }, set: { v in model.change { slot.set(&$0) { $0.on = v } } }))
            .help("While this overlay plays, everything under it is dimmed, like the backdrop behind a dialog.")
        if b.on {
            VStack(alignment: .leading, spacing: 6) {
                Text("Backdrop color").foregroundStyle(.secondary)
                ColorSwatchPicker(label: "Backdrop color", hex: b.color, begin: model.checkpoint) { hex in
                    slot.set(&model.edit) { $0.color = hex }
                }
            }
            HStack(spacing: 8) {
                NumberField(label: "Opacity", value: b.opacity * 100, range: 0...100, unit: "percent") { v in
                    model.change { slot.set(&$0) { $0.opacity = v / 100 } }
                }
                NumberField(label: "Blur", value: b.blur, range: 0...80) { v in model.change { slot.set(&$0) { $0.blur = v } } }
            }
            NumberField(label: "Fade", value: b.fade, range: 0...2, step: 0.05, unit: "seconds",
                        format: { $0 == 0 ? "Cut" : String(format: "%.2f s", $0) },
                        parse: { t in
                            let v = t.trimmingCharacters(in: .whitespaces).lowercased()
                            return v == "cut" ? 0 : Double(v.replacingOccurrences(of: "s", with: "").trimmingCharacters(in: .whitespaces))
                        }) { v in model.change { slot.set(&$0) { $0.fade = v } } }
            Text("The video underneath keeps playing. Slow and freeze are coming later.")
                .font(.system(size: 11)).foregroundStyle(.secondary)
        }
        }
    }
}

/// A setting inside one item of the edit, found by the item's id each time, so a control whose item
/// was just deleted reads nothing instead of indexing past the end.
struct EditSlot<T> {
    let get: (Edit) -> T?
    let set: (inout Edit, (inout T) -> Void) -> Void

    static func layer(_ id: UUID, _ path: WritableKeyPath<LayerClip, T>) -> EditSlot<T> {
        EditSlot(get: { $0.layers.first { $0.id == id }?[keyPath: path] },
                 set: { edit, body in if let i = edit.layers.firstIndex(where: { $0.id == id }) { body(&edit.layers[i][keyPath: path]) } })
    }

    static func text(_ id: UUID, _ path: WritableKeyPath<TextItem, T>) -> EditSlot<T> {
        EditSlot(get: { $0.texts.first { $0.id == id }?[keyPath: path] },
                 set: { edit, body in if let i = edit.texts.firstIndex(where: { $0.id == id }) { body(&edit.texts[i][keyPath: path]) } })
    }
}
