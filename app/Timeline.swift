import AppKit
import SwiftUI

// MARK: - Timeline panel

struct TimelinePanel: View {
    @ObservedObject var model: EditorModel
    @State private var position = ScrollPosition(x: 0)
    @State private var offset: CGFloat = 0
    @State private var viewport: CGFloat = 900
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControl

    static let chapterRow: CGFloat = 32
    static let rulerRow: CGFloat = 26
    static let row: CGFloat = 34
    static let header: CGFloat = 164
    /// A collapsed track's strip.
    static let collapsedRow: CGFloat = 22
    /// A track's row height. The Text track grows a sub-row for each layer of overlapping text.
    static func height(_ track: EditorModel.Track, lanes: TimelineRows) -> CGFloat {
        if lanes.collapsed.contains(track) { return collapsedRow }
        return switch track {
        case .text: row * CGFloat(max(1, lanes.text))
        case .input: row * CGFloat(max(1, lanes.input))
        case .video: row * CGFloat(1 + lanes.overlay)
        case .audio: row * CGFloat(1 + lanes.sound)
        default: row
        }
    }
    static func contentHeight(lanes: TimelineRows) -> CGFloat {
        chapterRow + rulerRow + EditorModel.Track.allCases.reduce(0) { $0 + height($1, lanes: lanes) }
    }

    var body: some View {
        let map = model.map
        let contentHeight = Self.contentHeight(lanes: model.rows)
        VStack(spacing: 0) {
            // When the timeline is made short, its tracks scroll up and down.
            ScrollView(.vertical) {
                HStack(spacing: 0) {
                    TrackHeaders(model: model)
                        .frame(width: Self.header)
                        .background(Brand.raised)
                    Rectangle().fill(Brand.hairline).frame(width: 1)
                    ScrollView(.horizontal) {
                        TimelineContent(model: model, map: map, near: near)
                            .frame(width: max(map.width, viewport), height: contentHeight, alignment: .topLeading)
                    }
                    .scrollIndicators(.never)
                    .scrollPosition($position)
                    .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.x } action: { _, x in offset = x }
                    .onScrollGeometryChange(for: CGFloat.self) { $0.containerSize.width } action: { _, w in
                        viewport = w
                        model.visibleWidth = w
                    }
                    .onReceive(model.clock.$frame.dropFirst()) { follow(map, to: $0) }
                    .background(ZoomCatcher(onMagnify: { factor, point in
                        zoom(by: 1 + factor, at: point.x)
                    }, onCommandScroll: { dy, point in
                        zoom(by: exp(dy * 0.01), at: point.x)
                    }))
                }
                .frame(height: contentHeight)
            }
            .overlay(alignment: .top) {
                if let note = model.lockNote {
                    HStack(spacing: 10) {
                        Image(systemName: "lock.fill").accessibilityHidden(true)
                        Text(note.text).font(.system(size: 12, weight: .medium))
                        Button(model.locked.contains(note.track) ? "Unlock" : "Expand") { model.clearInactive(note.track) }
                            .controlSize(.small)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(.regularMaterial, in: Capsule())
                    .overlay(Capsule().strokeBorder(.primary.opacity(contrast == .increased ? 0.6 : 0.15)))
                    .padding(.top, 6)
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: model.lockNote?.text)
            // Drop movies here to add them to the end of the main row.
            .dropDestination(for: URL.self) { urls, _ in
                let movies = urls.filter { ["mov", "mp4", "m4v"].contains($0.pathExtension.lowercased()) }
                guard !movies.isEmpty else { return false }
                model.add(movies)
                return true
            }
            .scrollIndicators(.automatic)
            Divider()
            TimelineBottomBar(model: model, map: map, offset: offset, viewport: viewport) { x in
                position.scrollTo(x: max(0, x))
            }
            .frame(height: 32)
            .background(Brand.raised)
        }
        .background(Brand.lanes)
        .clipped()
    }

    /// The part of the timeline to have blocks for: what's showing and as much again on both sides, in steps so it doesn't
    /// change with every point scrolled. All of it for VoiceOver and Switch Control, which go through what's off the edge too.
    private var near: ClosedRange<CGFloat>? {
        guard !voiceOver, !switchControl else { return nil }
        let step = max(200, viewport / 2), at = (offset / step).rounded(.down) * step
        return (at - viewport)...(at + step + 2 * viewport)
    }

    /// Zooms the timeline by `factor`, keeping the moment under the pointer where it is.
    private func zoom(by factor: CGFloat, at x: CGFloat) {
        let before = model.map
        let anchor = before.frame(offset + x)
        let next = min(40, max(0.05, model.pixelsPerFrame * factor))
        guard next != model.pixelsPerFrame else { return }
        model.pixelsPerFrame = next
        let after = model.map
        let target = max(0, after.x(anchor) - x)
        offset = target
        position.scrollTo(x: target)
    }

    /// Keeps the playhead in view while playing.
    private func follow(_ map: TimelineMap, to frame: Int) {
        guard model.rate != 0 else { return }
        let x = map.x(frame)
        if x > offset + viewport - 40 || x < offset { position.scrollTo(x: max(0, x - 60)) }
    }
}

// MARK: - Headers

struct TrackHeaders: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Text("Steps").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button { model.addChapter() } label: { Image(systemName: "plus").frame(width: 24, height: 24).contentShape(.rect) }
                    .buttonStyle(.plain)
                    .disabled(model.edit.clips.isEmpty)
                    .accessibilityLabel("Add step at playhead").help("Add step at playhead, \(KeyMap.shared.label(.addStep)) or ⌘⇧K")
            }
            .padding(.leading, 12).padding(.trailing, 6)
            .frame(height: TimelinePanel.chapterRow)
            Divider()
            HStack {
                Text("Layers").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
            }
            .padding(.leading, 12)
            .frame(height: TimelinePanel.rulerRow)
            Divider()
            ForEach(EditorModel.Track.allCases) { track in
                TrackHeader(model: model, track: track)
                Divider()
            }
        }
    }
}

struct TrackHeader: View {
    @ObservedObject var model: EditorModel
    let track: EditorModel.Track

    var body: some View {
        let isHidden = model.hidden.contains(track)
        let isLocked = model.locked.contains(track)
        let isCollapsed = model.collapsed.contains(track)
        let holdsSelection = model.selection != nil && model.track(of: model.selection) == track
        HStack(spacing: 0) {
            Button { model.toggleCollapsed(track) } label: {
                HStack(spacing: 0) {
                    Image(systemName: isCollapsed ? "chevron.right" : "chevron.down").font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 18)
                    Image(systemName: track.symbol).font(.system(size: 13, weight: .medium))
                        .foregroundStyle(isHidden ? AnyShapeStyle(.secondary) : AnyShapeStyle(track.color))
                        .frame(width: 22)
                    Text(track.rawValue)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(isHidden ? .secondary : .primary)
                        .lineLimit(1)
                        .padding(.leading, 5)
                    Spacer(minLength: 0)
                }
                .frame(maxHeight: .infinity)
                .contentShape(.rect)
            }
            .accessibilityLabel(isCollapsed ? "Expand \(track.rawValue) track" : "Collapse \(track.rawValue) track")
            .accessibilityAddTraits(isCollapsed ? .isSelected : [])
            .help(isCollapsed ? "Expand the \(track.rawValue) track" : "Collapse the \(track.rawValue) track to a thin strip. Its items still play and keep in step, but can't be picked until it's expanded.")
            Button { model.toggleHidden(track) } label: {
                Image(systemName: isHidden ? "eye.slash.fill" : "eye").frame(width: 25, height: 24).contentShape(.rect)
            }
            .foregroundStyle(isHidden ? .primary : .secondary)
            .accessibilityLabel(isHidden ? "Show \(track.rawValue) track" : "Hide \(track.rawValue) track")
            .accessibilityAddTraits(isHidden ? .isSelected : [])
            .help(isHidden ? "Show \(track.rawValue) track, ⌃⌥H" : "Hide \(track.rawValue) track, ⌃⌥H")
            Button { model.toggleLocked(track) } label: {
                Image(systemName: isLocked ? "lock.fill" : "lock.open").frame(width: 25, height: 24).contentShape(.rect)
            }
            .foregroundStyle(isLocked ? .primary : .secondary)
            .accessibilityLabel(isLocked ? "Unlock \(track.rawValue) track" : "Lock \(track.rawValue) track")
            .accessibilityAddTraits(isLocked ? .isSelected : [])
            .help(isLocked ? "Unlock \(track.rawValue) track, ⌃⌥L" : "Lock \(track.rawValue) track, ⌃⌥L")
        }
        .frame(height: TimelinePanel.row - 1)
        .overlay(alignment: .topLeading) {
            // The Audio track's extra rows: detached sound, then narration.
            if track == .audio && !isCollapsed {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(model.soundLaneNames.enumerated()), id: \.offset) { _, name in
                        Text(name).font(.system(size: 11)).foregroundStyle(.secondary)
                            .frame(height: TimelinePanel.row, alignment: .center)
                    }
                }
                .padding(.leading, 45)
                .offset(y: TimelinePanel.row - 1)
                .accessibilityHidden(true)
            }
        }
        .buttonStyle(.plain)
        .font(.system(size: 12))
        .padding(.horizontal, 4)
        .frame(height: min(TimelinePanel.row, TimelinePanel.height(track, lanes: model.rows)) - 1)
        .frame(height: TimelinePanel.height(track, lanes: model.rows) - 1, alignment: .top)
        .clipped()
        .background(holdsSelection ? track.color.opacity(0.16) : .clear)
        .overlay(alignment: .leading) {
            // The track's color down its edge, wider when it holds the selection.
            Rectangle().fill(track.color.opacity(isHidden ? 0.35 : 1)).frame(width: holdsSelection ? 4 : 2).accessibilityHidden(true)
        }
        .contentShape(Rectangle())
        .contextMenu {
            Button(isHidden ? "Show \(track.rawValue) Track" : "Hide \(track.rawValue) Track") { model.toggleHidden(track) }
            Button(isLocked ? "Unlock \(track.rawValue) Track" : "Lock \(track.rawValue) Track") { model.toggleLocked(track) }
            Button(isCollapsed ? "Expand \(track.rawValue) Track" : "Collapse \(track.rawValue) Track") { model.toggleCollapsed(track) }
        }
    }
}

// MARK: - Content

struct TimelineContent: View {
    @ObservedObject var model: EditorModel
    let map: TimelineMap
    /// See `TimelinePanel.near`.
    let near: ClosedRange<CGFloat>?

    static func y(_ track: EditorModel.Track, lanes: TimelineRows) -> CGFloat {
        let above = EditorModel.Track.allCases.prefix { $0 != track }
        return TimelinePanel.chapterRow + TimelinePanel.rulerRow + above.reduce(0) { $0 + TimelinePanel.height($1, lanes: lanes) }
    }

    private var lanes: TimelineRows { model.rows }
    private func y(_ track: EditorModel.Track) -> CGFloat { Self.y(track, lanes: lanes) }
    private func open(_ track: EditorModel.Track) -> Bool { !model.collapsed.contains(track) }

    /// Where each item sits on the timeline, for the drag box. Collapsed tracks have none.
    static func itemRects(model: EditorModel, map: TimelineMap) -> [(EditorModel.Selection, CGRect)] {
        let lanes = model.rows
        func y(_ t: EditorModel.Track) -> CGFloat { Self.y(t, lanes: lanes) }
        func box(_ a: Int, _ b: Int, _ top: CGFloat) -> CGRect { CGRect(x: map.x(a), y: top, width: max(8, map.x(b) - map.x(a)), height: 26) }
        var out: [(EditorModel.Selection, CGRect)] = []
        let shut = model.collapsed
        if !shut.contains(.zoom) { out += model.edit.zooms.map { (.zoom($0.id), box($0.first, $0.end, y(.zoom) + 4)) } }
        if !shut.contains(.text) {
            let rows = model.textLanes.row
            out += model.edit.texts.map { (.text($0.id), box($0.first, $0.end, y(.text) + 4 + CGFloat(rows[$0.id] ?? 0) * TimelinePanel.row)) }
        }
        if !shut.contains(.caption) { out += model.edit.captions.map { (.caption($0.id), box($0.first, $0.end, y(.caption) + 4)) } }
        if !shut.contains(.video) {
            let main = y(.video) + CGFloat(lanes.overlay) * TimelinePanel.row
            for (clip, a) in zip(model.edit.clips, model.edit.starts) {
                out.append((.clip(clip.id), box(a, a + clip.count, main + 4)))
            }
            let rows = LayerClip.rows(model.edit.layers).row
            out += model.edit.layers.map { (.layer($0.id), box($0.start, $0.stop, main - CGFloat((rows[$0.id] ?? 0) + 1) * TimelinePanel.row + 4)) }
        }
        if !shut.contains(.audio) {
            let rows = model.soundLanes.row
            out += model.edit.sounds.map { (.sound($0.id), box($0.start, $0.stop, y(.audio) + CGFloat((rows[$0.id] ?? 0) + 1) * TimelinePanel.row + 4)) }
        }
        return out
    }

    var body: some View {
        let look = BlockLook(model, map: map, near: near)
        ZStack(alignment: .topLeading) {
            laneRows
            ChaptersRow(model: model, map: map)
            Ruler(model: model, map: map)
                .offset(y: TimelinePanel.chapterRow)
            if !open(.zoom) { CollapsedTicks(spans: model.edit.zooms.map { ($0.first, $0.end) }, map: map).offset(y: y(.zoom)) } else { zoomItems(look) }
            if !open(.text) { CollapsedTicks(spans: model.edit.texts.map { ($0.first, $0.end) }, map: map).offset(y: y(.text)) } else { textItems(look) }
            if !open(.input) { CollapsedTicks(spans: model.placedEvents.filter { !$0.hidden }.map { model.inputSpan($0) }, map: map).offset(y: y(.input)) }
            else { InputLane(model: model, look: look).offset(y: y(.input)) }
            if !open(.video) {
                CollapsedTicks(spans: model.edit.clips.indices.map { (model.edit.start(of: $0), model.edit.start(of: $0) + model.edit.clips[$0].count) }
                               + model.edit.layers.map { ($0.start, $0.stop) }, map: map).offset(y: y(.video))
            } else { videoItems(look) }
            if !open(.audio) { CollapsedTicks(spans: model.edit.sounds.map { ($0.start, $0.stop) }, map: map).offset(y: y(.audio)) }
            else { AudioLane(model: model, look: look).offset(y: y(.audio)) }
            if !open(.caption) { CollapsedTicks(spans: model.edit.captions.map { ($0.first, $0.end) }, map: map).offset(y: y(.caption)) } else { captionItems(look) }
            if let box = model.marquee {
                Rectangle().fill(Color.accentColor.opacity(0.12))
                    .overlay(Rectangle().strokeBorder(Color.accentColor, lineWidth: 1))
                    .frame(width: box.width, height: box.height)
                    .offset(x: box.minX, y: box.minY)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            foldedColumns
            Playhead(clock: model.clock, map: map, height: TimelinePanel.contentHeight(lanes: lanes) - TimelinePanel.chapterRow)
            if let snap = model.snapFrame {
                SnapLine(height: TimelinePanel.contentHeight(lanes: lanes) - TimelinePanel.chapterRow)
                    .offset(x: map.x(snap) - 8, y: TimelinePanel.chapterRow)
            }
        }
        .coordinateSpace(.named("timeline"))
        // Remember the frame under the pointer, so a right-click "Here" acts where you clicked.
        .onContinuousHover { phase in
            if case .active(let p) = phase { model.pointerFrame = map.frame(p.x) }
        }
    }

    // Row backgrounds, which also take clicks on empty space.
    private var laneRows: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: TimelinePanel.chapterRow + TimelinePanel.rulerRow)
            ForEach(EditorModel.Track.allCases) { track in
                Lane(model: model, map: map, track: track)
                    .frame(height: TimelinePanel.height(track, lanes: lanes) - 1)
                    .background(track.color.opacity(0.045))
                Divider()
            }
        }
    }

    private func zoomItems(_ look: BlockLook) -> some View {
        let numbers = Dictionary(uniqueKeysWithValues: model.edit.zooms.sorted { $0.first < $1.first }.enumerated().map { ($1.id, $0 + 1) })
        return ForEach(model.edit.zooms.filter { look.shows(.zoom($0.id), $0.first, $0.end) }) { zoom in
            let number = numbers[zoom.id] ?? 1
            RangeBlock(model: model, look: look, selection: .zoom(zoom.id), track: .zoom,
                       first: zoom.first, end: zoom.end,
                       title: "Zoom \(number)",
                       detail: String(format: "%.1f×", zoom.scale),
                       trailing: zoom.transition == .cut ? "Cut" : "Ease",
                       style: .accent, symbol: "plus.magnifyingglass").equatable()
                .offset(y: y(.zoom) + 4)
        }
    }

    private func textItems(_ look: BlockLook) -> some View {
        let rows = model.textLanes.row, top = y(.text) + 4
        return ForEach(model.edit.texts.filter { look.shows(.text($0.id), $0.first, $0.end) }) { item in
            RangeBlock(model: model, look: look, selection: .text(item.id), track: .text,
                       first: item.first, end: item.end, title: item.text, detail: "", trailing: "",
                       style: .raised, symbol: "textformat").equatable()
                .offset(y: top + CGFloat(rows[item.id] ?? 0) * TimelinePanel.row)
        }
    }

    private func captionItems(_ look: BlockLook) -> some View {
        let numbers = Dictionary(uniqueKeysWithValues: model.edit.captions.sorted { $0.first < $1.first }.enumerated().map { ($1.id, $0 + 1) })
        let top = y(.caption) + 4
        return ZStack(alignment: .topLeading) {
            ForEach(model.edit.captions.filter { look.shows(.caption($0.id), $0.first, $0.end) }) { item in
                let number = numbers[item.id] ?? 1
                RangeBlock(model: model, look: look, selection: .caption(item.id), track: .caption,
                           first: item.first, end: item.end, title: item.text, detail: "", trailing: "",
                           style: .raised, symbol: "captions.bubble",
                           spoken: "Caption \(number): \(item.text)", dimmed: model.hidden.contains(.caption)).equatable()
                    .offset(y: top)
            }
            if model.edit.captions.isEmpty && !model.locked.contains(.caption) {
                Button {
                    model.buildCaptions()
                } label: {
                    Label("Build Captions from Transcript", systemImage: "captions.bubble")
                        .font(.system(size: 11))
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .help("Makes caption blocks from the transcript's words")
                .offset(x: map.x(0) + 6, y: y(.caption) + 8)
            }
        }
    }

    private func videoItems(_ look: BlockLook) -> some View {
        // Overlay rows sit above the main row: the highest row at the top.
        let main = y(.video) + CGFloat(lanes.overlay) * TimelinePanel.row
        let starts = model.edit.starts
        return ZStack(alignment: .topLeading) {
            ForEach(Array(model.edit.clips.enumerated()).filter { look.shows(.clip($1.id), starts[$0], starts[$0] + $1.count) }, id: \.element.id) { index, clip in
                ClipBlock(model: model, look: look, index: index, clip: clip, start: starts[index]).equatable()
                    .offset(y: main + 4)
            }
            overlayItems(look, above: main)
        }
    }

    private func overlayItems(_ look: BlockLook, above main: CGFloat) -> some View {
        let rows = LayerClip.rows(model.edit.layers).row
        let numbers = model.overlayNumbers
        let linked = Set(model.edit.sounds.compactMap(\.linkedLayer))
        return ForEach(model.edit.layers.filter { look.shows(.layer($0.id), $0.start, $0.stop) }) { layer in
            let row = rows[layer.id] ?? 0
            let kind = layer.isFullFrame ? "Cutaway" : "Inset"
            RangeBlock(model: model, look: look, selection: .layer(layer.id), track: .video,
                       first: layer.start, end: layer.stop, title: "Overlay \(numbers[layer.id] ?? 1)", detail: kind,
                       trailing: layer.file.deletingPathExtension().lastPathComponent,
                       style: .raised, symbol: layer.isFullFrame ? "rectangle.fill.on.rectangle.fill" : "pip",
                       spoken: "Overlay \(numbers[layer.id] ?? 1), row \(row + 2), \(kind.lowercased())"
                           + (layer.effects.isEmpty ? "" : layer.effectsBypassed ? ", effects bypassed" : ", with effects")
                           + (layer.linkedClip == nil ? "" : ", linked to its screen clip"),
                       layerRow: row, linked: linked.contains(layer.id)).equatable()
                .overlay(alignment: .trailing) {
                    if !layer.effects.isEmpty && map.x(layer.stop) - map.x(layer.start) > 90 {
                        EffectsBadge(model: model, item: .layer(layer.id), bypassed: layer.effectsBypassed)
                            .padding(.trailing, 10)
                            .offset(x: map.x(layer.start))
                    }
                }
                .offset(y: main - CGFloat(row + 1) * TimelinePanel.row + 4)
        }
    }

    private var foldedColumns: some View {
        ForEach(Array(zip(model.chapterSpans, map.spans)), id: \.0.id) { chapter, span in
            if span.folded {
                Hatch(color: chapter.color)
                    .frame(width: span.width, height: TimelinePanel.contentHeight(lanes: lanes) - TimelinePanel.chapterRow)
                    .offset(x: span.x, y: TimelinePanel.chapterRow)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

/// Click empty lane space: Select seeks and clears the selection, Text adds text, Framing drags out a zoom range.
struct Lane: View {
    @ObservedObject var model: EditorModel
    let map: TimelineMap
    let track: EditorModel.Track
    @State private var draft: (Int, Int)?

    var body: some View {
        Color.primary.opacity(0.001)
            .contentShape(Rectangle())
            .onTapGesture(coordinateSpace: .named("timeline")) { location in
                let f = map.frame(location.x)
                if track == .text && model.tool == .text { model.addText(at: f); return }
                model.selection = nil
                model.player.pause()
                model.seek(f)
            }
            .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .named("timeline")).onChanged { value in
                if track == .zoom, model.tool == .framing {
                    draft = (map.frame(value.startLocation.x), map.frame(value.location.x))
                } else if model.tool == .select {
                    // A drag on empty space draws a box: what it touches, on any open, unlocked track, is selected.
                    let a = value.startLocation, b = value.location
                    model.marquee = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
                }
            }.onEnded { _ in
                if let (a, b) = draft { model.addZoom(first: a, end: b) }
                draft = nil
                if let box = model.marquee {
                    let hits = TimelineContent.itemRects(model: model, map: map)
                        .filter { $0.1.intersects(box) && !model.locked.contains(model.track(of: $0.0)) }.map(\.0)
                    let adding = NSEvent.modifierFlags.contains(.shift) || NSEvent.modifierFlags.contains(.command)
                    let all = adding ? model.selectedSet.union(hits) : Set(hits)
                    let primary = hits.first ?? model.selection
                    model.setSelection(primary, extra: all)
                    model.marquee = nil
                    AccessibilityNotification.Announcement("\(all.count) items selected").post()
                }
            })
            .contextMenu { LaneMenu(model: model, track: track) }
            .overlay(alignment: .topLeading) {
                if let (a, b) = draft {
                    let x = map.x(min(a, b))
                    RoundedRectangle(cornerRadius: 7).fill(Color.accentColor.opacity(0.3))
                        .frame(width: max(2, map.x(max(a, b)) - x), height: 26)
                        .offset(x: x, y: 4)
                        .allowsHitTesting(false)
                }
            }
            .accessibilityHidden(true)
    }
}

// MARK: - Steps

struct ChaptersRow: View {
    @ObservedObject var model: EditorModel
    let map: TimelineMap

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(zip(model.chapterSpans, map.spans)), id: \.0.id) { chapter, span in
                ChapterCapsule(model: model, chapter: chapter, span: span)
                    .offset(x: span.x + 2, y: 3)
            }
        }
        .frame(height: TimelinePanel.chapterRow, alignment: .topLeading)
    }
}

struct ChapterCapsule: View {
    @ObservedObject var model: EditorModel
    let chapter: EditorModel.ChapterSpan
    let span: TimelineMap.Span

    var body: some View {
        let selected = model.selection == .chapter(chapter.id)
        let width = max(30, span.width - 4)
        // The fold chevron sits at the same spot, the capsule's left edge, whether the chapter is open or folded,
        // so the button that folded it is right there to unfold it.
        HStack(spacing: 4) {
            Button { toggle() } label: {
                Image(systemName: span.folded ? "chevron.right" : "chevron.down")
                    .font(.system(size: 10, weight: .bold))
                    .frame(width: 16, height: 26)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(span.folded ? "Unfold \(chapter.spoken)"
                                            : "Fold \(chapter.spoken)")
            .help(span.folded ? "Unfold step, ⌥⌘]" : "Fold step, ⌥⌘[")
            if span.folded {
                Text(chapter.number.map(String.init) ?? "–").font(.system(size: 11, weight: .semibold)).accessibilityHidden(true)
                Spacer(minLength: 0)
            } else {
                Circle().fill(chapter.color).frame(width: 8, height: 8).accessibilityHidden(true)
                Text(chapter.label).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                Spacer(minLength: 4)
                Text("\(shortClock(frames: chapter.first))–\(shortClock(frames: chapter.end))")
                    .font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .padding(.leading, 4)
        .padding(.trailing, span.folded ? 2 : 8)
        .frame(width: width, height: 26)
        .contentShape(Capsule())
        .onTapGesture {
            if span.folded { toggle() } else if !chapter.implicit { model.selection = .chapter(chapter.id) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(chapter.spoken), \(shortClock(frames: chapter.first)) to \(shortClock(frames: chapter.end))\(span.folded ? ", folded" : "")")
        .buttonStyle(.plain)
        .contextMenu { ChapterMenu(model: model, chapter: chapter) }
        .background(chapter.color.opacity(0.2), in: .capsule)
        .overlay(Capsule().strokeBorder(chapter.color, lineWidth: selected ? 2.5 : 1.5))
    }

    private func toggle() {
        if model.folded.contains(chapter.id) { model.folded.remove(chapter.id) } else { model.folded.insert(chapter.id) }
    }
}

struct Hatch: View {
    let color: Color
    var body: some View {
        Canvas { context, size in
            var path = Path()
            var x: CGFloat = -size.height
            while x < size.width {
                path.move(to: CGPoint(x: x, y: size.height))
                path.addLine(to: CGPoint(x: x + size.height, y: 0))
                x += 10
            }
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Brand.lanes))
            context.stroke(path, with: .color(color.opacity(0.35)), lineWidth: 4)
        }
        .overlay(Rectangle().strokeBorder(.primary.opacity(0.08)))
    }
}

// MARK: - Ruler and playhead

struct Ruler: View {
    @ObservedObject var model: EditorModel
    let map: TimelineMap

    var body: some View {
        Canvas { context, size in
            let step = Self.step(map.pixelsPerFrame)
            for span in map.spans where !span.folded {
                var f = (span.first + step - 1) / step * step
                while f <= span.end {
                    let x = map.x(f)
                    context.stroke(Path { $0.move(to: CGPoint(x: x, y: 4)); $0.addLine(to: CGPoint(x: x, y: size.height)) },
                                   with: .color(.primary.opacity(0.15)), lineWidth: 1)
                    context.draw(Text(shortClock(frames: f)).font(.system(size: 10.5).monospacedDigit()).foregroundStyle(.secondary),
                                 at: CGPoint(x: x + 4, y: 12), anchor: .leading)
                    f += step
                }
            }
        }
        .frame(height: TimelinePanel.rulerRow)
        .contentShape(Rectangle())
        .contextMenu {
            Button("Add Step Here") { model.addChapter(at: model.hereFrame) }
            Button("Move Playhead Here") { model.seek(model.hereFrame) }
            Divider()
            Button("Set In and Out · coming later") { }.disabled(true)
        }
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local).onChanged { value in
            model.scrubbing = true
            model.player.pause()
            model.seek(map.frame(value.location.x))
        }.onEnded { _ in model.scrubbing = false })
        .overlay(alignment: .bottom) { Divider() }
        .modifier(PlayheadValue(model: model))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: model.step(Int(frameRate))
            case .decrement: model.step(-Int(frameRate))
            @unknown default: break
            }
        }
    }

    /// Tick spacing in frames, at least about 70 points apart.
    static func step(_ ppf: CGFloat) -> Int {
        for seconds in [1, 2, 5, 10, 15, 30, 60, 120, 300, 600] where CGFloat(seconds) * CGFloat(frameRate) * ppf >= 70 {
            return seconds * Int(frameRate)
        }
        return 1200 * Int(frameRate)
    }
}

/// The ruler as VoiceOver reads it. On its own, so the ruler isn't drawn again for every frame.
private struct PlayheadValue: ViewModifier {
    @FollowsPlayhead var model: EditorModel
    func body(content: Content) -> some View {
        content
            .accessibilityElement()
            .accessibilityLabel("Playhead")
            .accessibilityValue("\(spoken(frames: model.frame)) of \(spoken(frames: model.edit.count))")
    }
}

struct Playhead: View {
    @ObservedObject var clock: PlayClock
    let map: TimelineMap
    let height: CGFloat

    var body: some View {
        let x = map.x(clock.frame)
        ZStack(alignment: .top) {
            Rectangle().fill(.primary).frame(width: 2)
            UnevenRoundedRectangle(bottomLeadingRadius: 7, bottomTrailingRadius: 7).fill(.primary).frame(width: 14, height: 12)
        }
        .frame(width: 14, height: height)
        .offset(x: x - 7, y: TimelinePanel.chapterRow)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - Items

/// What every block on the timeline needs from the editor, worked out once each time the timeline is drawn.
@MainActor
struct BlockLook {
    let map: TimelineMap
    let selected: Set<EditorModel.Selection>
    /// Linked to the selection: an overlay's sound, or a sound's overlay.
    let partners: Set<UUID>
    let groups: [EditorModel.Selection: Int]
    let inactive: Set<EditorModel.Track>
    let hidden: Set<EditorModel.Track>
    let blade: Bool
    private let near: ClosedRange<CGFloat>?

    init(_ model: EditorModel, map: TimelineMap, near: ClosedRange<CGFloat>?) {
        self.map = map
        self.near = near
        selected = model.selectedSet
        partners = model.linkedToSelection
        var sizes: [EditorModel.Selection: Int] = [:]
        for group in model.edit.groups { for item in group where sizes[item] == nil { sizes[item] = group.count } }
        groups = sizes
        inactive = model.locked.union(model.collapsed)
        hidden = model.hidden
        blade = model.tool == .blade
    }

    /// Whether it needs a block now. What's selected always has one, since it may be in the middle of a drag.
    func shows(_ item: EditorModel.Selection, _ first: Int, _ end: Int) -> Bool {
        guard let near else { return true }
        return (map.x(first) <= near.upperBound && map.x(end) >= near.lowerBound) || selected.contains(item)
    }
}

/// A zoom or text range: drag the body to move it, drag an edge to trim it.
///
/// There can be hundreds of these, so a block doesn't watch the editor: it's given all it draws, and is drawn again
/// only when some of that is different. What it draws has to be in `Shown`. Its gestures and menus ask the editor
/// when they're used.
struct RangeBlock: View, @MainActor Equatable {
    enum Style { case accent, raised }

    struct Shown: Equatable {
        let selection: EditorModel.Selection
        let track: EditorModel.Track
        let first: Int
        let end: Int
        let x: CGFloat
        let width: CGFloat
        let title: String
        let detail: String
        let trailing: String
        let style: Style
        let symbol: String?
        /// The VoiceOver name, when it should say more than the title.
        let spoken: String?
        /// For overlay clips, the row it's shown on: dragging up or down moves it between rows,
        /// and below the lowest row puts it back on the main row.
        let layerRow: Int?
        /// Left out of the video but kept on the track, like a hidden layer.
        let dimmed: Bool
        /// A sound item's waveform, drawn behind the title.
        let wave: SoundWave?
        /// Linked to another item (an overlay and its sound): shows a link mark, and the ring when its partner is selected.
        let linked: Bool
        let selected: Bool
        let partnerSelected: Bool
        let grouped: Int
        let inactive: Bool
        let hidden: Bool
        let blade: Bool
    }

    let model: EditorModel
    let shown: Shown
    @State private var dragStart: (Int, Int)?
    @State private var startRow = 0
    @State private var dragY: CGFloat = 0
    @Environment(\.colorSchemeContrast) private var contrast

    init(model: EditorModel, look: BlockLook, selection: EditorModel.Selection, track: EditorModel.Track, first: Int, end: Int,
         title: String, detail: String, trailing: String, style: Style, symbol: String? = nil, spoken: String? = nil,
         layerRow: Int? = nil, dimmed: Bool = false, wave: SoundWave? = nil, linked: Bool = false) {
        self.model = model
        let x = look.map.x(first)
        let partner: Bool = switch selection {
        case .layer(let id), .sound(let id): look.partners.contains(id)
        default: false
        }
        shown = Shown(selection: selection, track: track, first: first, end: end, x: x, width: max(8, look.map.x(end) - x),
                      title: title, detail: detail, trailing: trailing, style: style, symbol: symbol, spoken: spoken,
                      layerRow: layerRow, dimmed: dimmed, wave: wave, linked: linked, selected: look.selected.contains(selection),
                      partnerSelected: partner, grouped: look.groups[selection] ?? 0, inactive: look.inactive.contains(track),
                      hidden: look.hidden.contains(track), blade: look.blade)
    }

    static func == (a: RangeBlock, b: RangeBlock) -> Bool { a.model === b.model && a.shown == b.shown }

    private var selection: EditorModel.Selection { shown.selection }
    private var track: EditorModel.Track { shown.track }
    private var first: Int { shown.first }
    private var end: Int { shown.end }
    private var layerRow: Int? { shown.layerRow }
    /// As it is now, for a gesture.
    private var map: TimelineMap { model.map }

    var body: some View {
        let x = shown.x, width = shown.width, selected = shown.selected, grouped = shown.grouped, inactive = shown.inactive
        let title = shown.title, detail = shown.detail, trailing = shown.trailing, symbol = shown.symbol, linked = shown.linked
        // Narrow blocks drop the trailing note, then the detail; below 72 pt they show only the icon,
        // with the full name in the tooltip and for VoiceOver, rather than clipped text.
        let iconOnly = width < 72
        HStack(spacing: 6) {
            if linked && width >= 40 { Image(systemName: "link").font(.system(size: 10, weight: .bold)).accessibilityHidden(true) }
            if grouped > 0 && width >= 40 {
                Image(systemName: "square.on.square").font(.system(size: 10, weight: .bold)).accessibilityHidden(true)
                    .help("Grouped with \(grouped - 1) other item\(grouped == 2 ? "" : "s"): they move together. ⌥-click picks just this one.")
            }
            if let symbol, iconOnly || width >= 110 { Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(track.color) }
            if !iconOnly { Text(title).font(.system(size: 12, weight: .semibold)).lineLimit(1).layoutPriority(1) }
            if !detail.isEmpty && width >= 96 { Text(detail).opacity(0.85).lineLimit(1).fixedSize() }
            if !iconOnly { Spacer(minLength: 0) }
            if !trailing.isEmpty && width >= 140 { Text(trailing).font(.system(size: 11).monospaced()).opacity(0.85).fixedSize() }
        }
        .font(.system(size: 12))
        .padding(.horizontal, iconOnly ? 0 : 9)
        .frame(maxWidth: .infinity, alignment: iconOnly ? .center : .leading)
        .foregroundStyle(.primary)
        .frame(width: width, height: 26)
        .background { shown.wave }
        .background(background(selected), in: .rect(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(border(selected), lineWidth: contrast == .increased ? 2 : 1))
        .clipShape(.rect(cornerRadius: 7))
        .selectionRing(selected || shown.partnerSelected)
        .contentShape(Rectangle())
        .onTapGesture(coordinateSpace: .named("timeline")) { location in
            if model.tool == .blade {
                model.splitItem(selection, at: map.frame(location.x))
                return
            }
            guard !model.inactive(track) else { model.noteInactive(track); return }
            model.select(selection)
            if model.tool == .framing, case .zoom(let id) = selection { model.framingZoom = id }
        }
        .gesture(drag(.move))
        .overlay(alignment: .leading) { edge(.leading) }
        .overlay(alignment: .trailing) { edge(.trailing) }
        .opacity((shown.hidden ? 0.35 : 1) * (shown.dimmed ? 0.4 : 1))
        .pointerStyle(inactive ? LockedCursor.style : shown.blade ? BladeCursor.style : nil)
        .offset(x: x, y: dragY)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(shown.spoken ?? title)\(linked ? ", linked" : "")\(grouped > 0 ? ", grouped with \(grouped - 1) item\(grouped == 2 ? "" : "s")" : ""), \(shortClock(frames: first)) to \(shortClock(frames: end))")
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
        .accessibilityAction { model.selection = selection }
        .accessibilityAction(named: "Move earlier 1 frame") { model.selection = selection; model.nudge(-1) }
        .accessibilityAction(named: "Move later 1 frame") { model.selection = selection; model.nudge(1) }
        .accessibilityAction(named: "Move earlier 10 frames") { model.selection = selection; model.nudge(-10) }
        .accessibilityAction(named: "Move later 10 frames") { model.selection = selection; model.nudge(10) }
        .accessibilityAction(named: "Delete") { model.selection = selection; model.deleteSelection() }
        .modifier(LayerRowActions(model: model, selection: selection))
        .contextMenu { ItemMenu(model: model, selection: selection) }
        .help("\(title)\(detail.isEmpty ? "" : " · \(detail)"). Drag to move, drag an edge to trim. , and . nudge by a frame, ⇧ for 10.")
    }

    private enum Mode { case move, leading, trailing }

    private func edge(_ side: HorizontalEdge) -> some View {
        Color.clear.frame(width: 7, height: 26).contentShape(Rectangle())
            .gesture(drag(side == .leading ? .leading : .trailing))
            .pointerStyle(.frameResize(position: side == .leading ? .leading : .trailing))
    }

    private func drag(_ mode: Mode) -> some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .named("timeline")).onChanged { value in
            guard !model.inactive(track) else { model.noteInactive(track); return }
            guard model.tool != .blade else { return }
            if dragStart == nil {
                dragStart = (first, end)
                startRow = layerRow ?? 0
                model.checkpoint()
                // Dragging one of several selected keeps them all; dragging another picks it (and its group).
                if !model.isSelected(selection) { model.select(selection) }
                else if model.selection != selection { model.setSelection(selection, extra: model.selectedSet) }
            }
            guard let (a, b) = dragStart else { return }
            let df = Int((value.translation.width / max(0.01, map.pixelsPerFrame)).rounded())
            // Edges snap to nearby edit points; hold ⌘ to place freely (or, with snapping off, to snap).
            let targets = model.snapsNow ? model.snapTargets(excluding: selection, moving: mode == .move) : []
            let reach = map.snapReach
            var snapped: Int?
            switch mode {
            case .move:
                var na = a + df, nb = b + df
                if let hit = EditorModel.snap([na, nb], to: targets, reach: reach) { na += hit.shift; nb += hit.shift; snapped = hit.frame }
                model.setRange(selection, first: na, end: nb)
                if layerRow != nil, case .layer(let id) = selection {
                    // Up and down moves between overlay rows, live; one above the top makes a new row.
                    let rows = Int((-value.translation.height / TimelinePanel.row).rounded())
                    let target = startRow + rows
                    model.setLayerRow(id, max(0, target))
                    dragY = target < 0 ? TimelinePanel.row * 0.5 : 0
                }
            case .leading:
                var na = min(a + df, b - 3)
                if let hit = EditorModel.snap([na], to: targets, reach: reach), na + hit.shift < b - 3 { na += hit.shift; snapped = hit.frame }
                model.setRange(selection, first: na, end: b)
            case .trailing:
                var nb = max(b + df, a + 3)
                if let hit = EditorModel.snap([nb], to: targets, reach: reach), nb + hit.shift > a + 3 { nb += hit.shift; snapped = hit.frame }
                model.setRange(selection, first: a, end: nb)
            }
            if model.snapFrame != snapped { model.snapFrame = snapped }
        }.onEnded { value in
            dragStart = nil
            dragY = 0
            model.snapFrame = nil
            guard mode == .move, layerRow != nil, case .layer(let id) = selection else { return }
            let rows = Int((-value.translation.height / TimelinePanel.row).rounded())
            if startRow + rows < 0 { model.moveLayerToMain(id) } else { model.settleLayerRows(); model.announceLayer(id) }
        }
    }

    /// Every item is tinted with its track's color; the selected one is stronger, inside the green ring.
    private func background(_ selected: Bool) -> AnyShapeStyle {
        AnyShapeStyle(track.color.opacity(selected ? 0.36 : shown.style == .accent ? 0.24 : 0.17))
    }

    private func border(_ selected: Bool) -> Color {
        track.color.opacity(selected || contrast == .increased ? 1 : 0.55)
    }
}

/// A clip on the Video track: click to select, Blade-click to split, drag to reorder, drag an edge to trim.
/// Like `RangeBlock`, it's given what it draws.
struct ClipBlock: View, @MainActor Equatable {
    let model: EditorModel
    let index: Int
    let clip: Clip
    let start: Int
    private let x: CGFloat, width: CGFloat
    private let selected: Bool, hidden: Bool, locked: Bool, blade: Bool
    @State private var dragX: CGFloat = 0
    @State private var dragY: CGFloat = 0
    @State private var trimStart: Clip?
    /// What the trimmed edge can snap to, from when the drag began.
    @State private var trimTargets: [Int] = []
    @Environment(\.colorSchemeContrast) private var contrast

    init(model: EditorModel, look: BlockLook, index: Int, clip: Clip, start: Int) {
        self.model = model
        self.index = index
        self.clip = clip
        self.start = start
        x = look.map.x(start)
        width = max(8, look.map.x(start + clip.count) - x)
        selected = look.selected.contains(.clip(clip.id))
        hidden = look.hidden.contains(.video)
        locked = model.locked.contains(.video)
        blade = look.blade
    }

    static func == (a: ClipBlock, b: ClipBlock) -> Bool {
        a.model === b.model && a.index == b.index && a.clip == b.clip && a.start == b.start && a.x == b.x && a.width == b.width
            && a.selected == b.selected && a.hidden == b.hidden && a.locked == b.locked && a.blade == b.blade
    }

    private var map: TimelineMap { model.map }

    var body: some View {
        ZStack(alignment: .leading) {
            ClipStrip(clip: clip, height: 26)
            HStack(spacing: 4) {
                Text("Clip \(index + 1)")
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(.white)
                    .padding(.horizontal, 7).padding(.vertical, 1)
                    .background(.black.opacity(0.55), in: .rect(cornerRadius: 6))
                    .lineLimit(1)
                if !clip.audio.detached && width > 90 {
                    // Its sound, on the Audio track below, is linked to it.
                    Image(systemName: "link").font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
                        .padding(3).background(.black.opacity(0.55), in: .rect(cornerRadius: 5))
                        .help("Its sound is linked: they move, trim and delete together")
                        .accessibilityHidden(true)
                }
                if !clip.effects.isEmpty && width > 70 {
                    EffectsBadge(model: model, item: .clip(clip.id), bypassed: clip.effectsBypassed)
                }
            }
            .padding(.leading, 6)
        }
        .frame(width: width, height: 26)
        .clipShape(.rect(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(EditorModel.Track.video.color.opacity(contrast == .increased ? 1 : 0.55)))
        .selectionRing(selected)
        .contentShape(Rectangle())
        .onTapGesture(coordinateSpace: .named("timeline")) { location in
            if model.locked.contains(.video) {
                model.noteInactive(.video)
                model.seek(map.frame(location.x))
            } else if model.tool == .blade {
                model.split(at: map.frame(location.x))
            } else {
                model.select(.clip(clip.id))
                model.player.pause()
                model.seek(map.frame(location.x))
            }
        }
        .gesture(reorder)
        .overlay(alignment: .leading) { edge(leading: true) }
        .overlay(alignment: .trailing) { edge(leading: false) }
        .opacity(hidden ? 0.35 : 1)
        .offset(x: x + dragX, y: dragY < -TimelinePanel.row * 0.3 ? dragY : 0)
        .zIndex(dragX == 0 ? 0 : 1)
        .pointerStyle(locked ? LockedCursor.style : blade ? BladeCursor.style : nil)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Clip \(index + 1)\(clip.audio.detached ? ", sound unlinked" : ""), \(shortClock(frames: start)) to \(shortClock(frames: start + clip.count))")
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
        .accessibilityAction { model.selection = .clip(clip.id) }
        .accessibilityAction(named: "Split at playhead") { model.split() }
        .accessibilityAction(named: "Move earlier") { model.moveClip(clip.id, to: index - 1) }
        .accessibilityAction(named: "Move later") { model.moveClip(clip.id, to: index + 1) }
        .accessibilityAction(named: "Move to overlay row") { model.moveClipToOverlay(clip.id) }
        .accessibilityAction(named: "Delete") { model.selection = .clip(clip.id); model.deleteSelection() }
        .contextMenu { ClipMenu(model: model, clip: clip, index: index) }
        .help(blade ? "Click to split here" : "Drag to reorder, drag up to put it on an overlay row, drag an edge to trim")
    }

    /// Where a clip dragged up starts when one of its edges is near an edit point, and that point.
    private func liftSnap(_ value: DragGesture.Value) -> (start: Int, frame: Int)? {
        guard model.snapsNow else { return nil }
        let at = max(0, start + Int((value.translation.width / max(0.01, map.pixelsPerFrame)).rounded()))
        guard let hit = EditorModel.snap([at, at + clip.count], to: model.snapTargets(forClip: clip.id) + [start], reach: map.snapReach),
              at + hit.shift >= 0 else { return nil }
        return (at + hit.shift, hit.frame)
    }

    private var reorder: some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named("timeline")).onChanged { value in
            guard model.tool == .select, !model.locked.contains(.video) else { return }
            model.selection = .clip(clip.id)
            dragX = value.translation.width
            dragY = min(0, value.translation.height)
            // On its way to an overlay row, where it can start anywhere, it snaps like an overlay.
            let hit = value.translation.height < -TimelinePanel.row * 0.6 ? liftSnap(value) : nil
            if let hit { dragX = map.x(hit.start) - map.x(start) }
            if model.snapFrame != hit?.frame { model.snapFrame = hit?.frame }
        }.onEnded { value in
            defer { dragX = 0; dragY = 0; model.snapFrame = nil }
            guard model.tool == .select, !model.locked.contains(.video) else { return }
            // Dragged up: onto an overlay row, where it plays over the main clips.
            if value.translation.height < -TimelinePanel.row * 0.6 {
                let df = Int((value.translation.width / max(0.01, map.pixelsPerFrame)).rounded())
                let rows = Int((-value.translation.height / TimelinePanel.row).rounded()) - 1
                model.moveClipToOverlay(clip.id, start: liftSnap(value)?.start ?? max(0, start + df), row: max(0, rows))
                return
            }
            let center = map.x(start + clip.count / 2) + value.translation.width
            let target = map.frame(center)
            var destination = model.edit.clips.count - 1
            var s = 0
            for (i, c) in model.edit.clips.enumerated() {
                if target < s + c.count { destination = i; break }
                s += c.count
            }
            model.moveClip(clip.id, to: destination)
        }
    }

    private func edge(leading: Bool) -> some View {
        Color.clear.frame(width: 7, height: 26).contentShape(Rectangle())
            .pointerStyle(.frameResize(position: leading ? .leading : .trailing))
            .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .named("timeline")).onChanged { value in
                guard !model.locked.contains(.video), let i = model.edit.clips.firstIndex(where: { $0.id == clip.id }) else { return }
                if trimStart == nil { trimStart = clip; model.checkpoint(); model.selection = .clip(clip.id)
                    trimTargets = model.snapTargets(forClip: clip.id)
                }
                guard let original = trimStart else { return }
                var df = Int((value.translation.width / max(0.01, map.pixelsPerFrame)).rounded())
                // The edge under the pointer snaps to edit points; hold ⌘ to place freely (or, with snapping off in Settings, to snap).
                let edge = leading ? start : start + original.count
                let targets = model.snapsNow ? trimTargets.filter { $0 != edge } : []
                let hit = EditorModel.snap([edge + df], to: targets, reach: map.snapReach)
                if let hit { df += hit.shift }
                if leading {
                    model.edit.clips[i].first = max(0, min(original.end - 1, original.first + df))
                } else {
                    model.edit.clips[i].end = max(original.first + 1, min(model.sourceLength(original), original.end + df))
                }
                // Only when it got there: the source can run out first.
                let now = model.edit.clips[i]
                let reached = leading ? now.first == original.first + df : now.end == original.end + df
                let line = reached ? hit?.frame : nil
                if model.snapFrame != line { model.snapFrame = line }
            }.onEnded { _ in trimStart = nil; model.snapFrame = nil })
    }
}

/// Clicks as rings and shortcuts as key chips, at the moments they happened in the edit.
struct InputLane: View {
    @ObservedObject var model: EditorModel
    let look: BlockLook

    var body: some View {
        let placed = model.placedEvents
        let rows = model.inputLanes.row
        ZStack(alignment: .topLeading) {
            ForEach(placed.filter { let span = model.inputSpan($0); return look.shows(.input($0.key), span.first, span.end) }) { item in
                let span = model.inputSpan(item)
                RangeBlock(model: model, look: look, selection: .input(item.key), track: .input,
                           first: span.first, end: span.end, title: item.click ? (item.event.modifiers.map { "\($0) \(item.event.drag == true ? "Drag" : "Click")" } ?? (item.event.drag == true ? "Drag" : "Click")) : (item.event.keys ?? "Shortcut"),
                           detail: item.hidden ? "Hidden" : "", trailing: "", style: .raised,
                           symbol: item.click ? (item.event.drag == true ? "hand.draw" : "cursorarrow.click") : "keyboard",
                           spoken: item.event.title + (item.hidden ? ", hidden from video" : ""), dimmed: item.hidden).equatable()
                    .offset(y: 4 + CGFloat(rows[item.key] ?? 0) * TimelinePanel.row)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Input track, \(placed.filter(\.click).count) clicks and \(placed.filter { !$0.click }.count) shortcuts")
    }
}

// MARK: - Tools

/// One tool in the palette. The active tool is filled green, and each shows its key.
struct ToolButton: View {
    @ObservedObject var model: EditorModel
    let tool: EditorModel.Tool
    @ObservedObject var keymap: KeyMap
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let on = model.tool == tool
        let key = keymap.label(tool.command)
        Button { model.tool = tool } label: {
            HStack(spacing: 3) {
                Image(systemName: tool.symbol).font(.system(size: 12, weight: on ? .semibold : .regular))
                Text(key == "None" ? "" : key).font(.system(size: 9, weight: .semibold).monospaced())
                    .opacity(on ? 1 : 0.7)
            }
            .foregroundStyle(on ? AnyShapeStyle(Brand.onLive) : AnyShapeStyle(.primary))
            .frame(width: 40, height: 28)
            .background(on ? AnyShapeStyle(Brand.live) : AnyShapeStyle(.clear), in: .capsule)
            .overlay(Capsule().strokeBorder(on && contrast == .increased ? Color.primary : .clear, lineWidth: 1))
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tool.label)
        .accessibilityValue(key == "None" ? "No shortcut" : "Shortcut \(key)")
        .accessibilityAddTraits(on ? .isSelected : [])
        .help(key == "None" ? tool.label : "\(tool.label) (\(key))")
    }
}

/// The one row of tools, attached to the top of the timeline: add and edit on the left, playback in the middle,
/// the timeline's zoom on the right. Layouts without a timeline show only playback.
struct ToolRow: View {
    @ObservedObject var model: EditorModel
    @ObservedObject private var keymap = KeyMap.shared
    /// Off in the Vertical layout, where playback stays under the preview.
    var transport = true
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let tools = model.shows(.timeline)
        HStack(spacing: 8) {
            if tools { editing.frame(maxWidth: transport ? .infinity : nil, alignment: .leading) }
            if transport { TransportBar(model: model).layoutPriority(1) } else { Spacer(minLength: 0) }
            if tools { zoom.frame(maxWidth: transport ? .infinity : nil, alignment: .trailing) }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 12)
        .frame(height: 52)
        .background(Brand.raised)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Tools")
    }

    private var editing: some View {
        HStack(spacing: 8) {
            AddMenu(model: model)
            HStack(spacing: 2) {
                ForEach(EditorModel.Tool.allCases) { tool in
                    ToolButton(model: model, tool: tool, keymap: keymap)
                }
            }
            .padding(3)
            .glassEffect(.regular, in: .capsule)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Edit tools")
            Button { model.deleteSelection() } label: { RowIcon(symbol: "trash") }
                .buttonStyle(.plain)
                .disabled(model.selection == nil)
                .accessibilityLabel("Delete selection")
                .help("Delete the selection, ⌫")
        }
    }

    private var zoom: some View {
        HStack(spacing: 2) {
            Button { model.zoomTimeline(1 / 1.5) } label: { RowIcon(symbol: "minus.magnifyingglass") }
                .accessibilityLabel("Zoom timeline out").help("Zoom timeline out (\(keymap.label(.timelineOut))). Pinch or ⌘-scroll on the tracks too.")
            if transport {
                // Even steps feel even: the slider moves through the zoom range by ratio.
                Slider(value: Binding(get: { log(Double(model.pixelsPerFrame)) }, set: { model.pixelsPerFrame = CGFloat(exp($0)) }),
                       in: log(0.05)...log(40))
                    .controlSize(.mini)
                    .frame(minWidth: 50, maxWidth: 110)
                    .accessibilityLabel("Timeline zoom")
                    .help("Timeline zoom")
            }
            Button { model.zoomTimeline(1.5) } label: { RowIcon(symbol: "plus.magnifyingglass") }
                .accessibilityLabel("Zoom timeline in").help("Zoom timeline in (\(keymap.label(.timelineIn))). Pinch or ⌘-scroll on the tracks too.")
            Button { model.fit() } label: {
                HStack(spacing: 4) {
                    Text("Fit")
                    Text(keymap.label(.fit)).font(.system(size: 10, weight: .semibold).monospaced()).foregroundStyle(.secondary)
                }
                .font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 8).frame(height: 32).contentShape(.rect)
            }
            .accessibilityLabel("Fit the whole edit")
            .help("Fit the whole edit (\(keymap.label(.fit)))")
        }
        .buttonStyle(.plain)
    }
}

/// An icon in the tool row, with a target larger than the icon.
struct RowIcon: View {
    let symbol: String
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Image(systemName: symbol).font(.system(size: 14, weight: .medium))
            .frame(width: 32, height: 32)
            .opacity(enabled ? 1 : 0.35)
            .contentShape(.rect)
    }
}

/// Everything that can be added to the edit, in one place.
struct AddMenu: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        let empty = model.edit.clips.isEmpty
        Menu {
            Section("At the Playhead") {
                Button { model.addZoom(at: model.frame) } label: { Label("Zoom", systemImage: EditorModel.Track.zoom.symbol) }
                    .disabled(empty || model.locked.contains(.zoom))
                Button { model.addText(at: model.frame) } label: { Label("Text", systemImage: EditorModel.Track.text.symbol) }
                    .disabled(empty || model.locked.contains(.text))
                Button { model.addCaption(at: model.frame) } label: { Label("Caption", systemImage: EditorModel.Track.caption.symbol) }
                    .disabled(empty || model.locked.contains(.caption))
                Button { model.addChapter() } label: { Label("Step", systemImage: "list.number") }.disabled(empty)
            }
            Section("Record") {
                Button { model.addClip() } label: { Label("Screen Clip…", systemImage: "record.circle") }
                Button { model.recordNarration() } label: { Label("Narration…", systemImage: "mic") }
                Button { model.recordCamera() } label: { Label("Camera…", systemImage: "video") }
            }
            Section {
                Button { model.importVideo() } label: { Label("Import Video…", systemImage: "square.and.arrow.down") }
                Button { model.buildCaptions() } label: {
                    Label(model.edit.captions.isEmpty ? "Build Captions from Transcript" : "Rebuild Captions from Transcript", systemImage: "text.quote")
                }
                .disabled(empty || model.locked.contains(.caption))
            }
        } label: {
            Label("Add", systemImage: "plus").font(.system(size: 12, weight: .semibold))
        }
        .menuStyle(.button)
        .buttonStyle(.glass)
        .fixedSize()
        .accessibilityLabel("Add to the edit")
        .help("Add a zoom, text, caption or step at the playhead, or record or import something")
    }
}

/// The strip under the tracks: the whole edit, with the part that's showing.
struct TimelineBottomBar: View {
    @ObservedObject var model: EditorModel
    let map: TimelineMap
    let offset: CGFloat
    let viewport: CGFloat
    let scrollTo: (CGFloat) -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text("\(visibleLabel) showing").font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
                .frame(width: TimelinePanel.header - 20, alignment: .leading)
                .accessibilityHidden(true)
            Overview(model: model, map: map, offset: offset, viewport: viewport, scrollTo: scrollTo)
                .frame(height: 24)
                .padding(.horizontal, 12)
        }
        .padding(.leading, 12).padding(.trailing, 6)
    }

    private var visibleLabel: String {
        let frames = max(0, map.frame(offset + viewport) - map.frame(offset))
        let seconds = Double(frames) / Double(frameRate)
        return seconds >= 60 ? String(format: "%.1f m", seconds / 60) : String(format: "%.0f s", seconds)
    }
}

/// The whole edit in chapter colours, with a thumb for the visible range. Drag the thumb to scroll, its ends to zoom.
/// Drags measure from where they started in the bar's own space, and the thumb follows the drag directly rather
/// than waiting for the timeline to report its new scroll position, so it stays under the pointer.
struct Overview: View {
    @ObservedObject var model: EditorModel
    let map: TimelineMap
    let offset: CGFloat
    let viewport: CGFloat
    let scrollTo: (CGFloat) -> Void
    @State private var dragStart: (first: Int, last: Int)?
    @State private var live: (first: Int, last: Int)?

    var body: some View {
        GeometryReader { geometry in
            let total = max(1, model.edit.count)
            let scale = geometry.size.width / CGFloat(total)
            let shownFirst = map.frame(offset)
            let shownLast = max(shownFirst + 1, map.frame(offset + viewport))
            let first = live?.first ?? shownFirst
            let last = min(total, live?.last ?? shownLast)
            ZStack(alignment: .leading) {
                Capsule().fill(.primary.opacity(0.05)).frame(height: 10)
                ForEach(model.chapterSpans) { chapter in
                    Capsule().fill(chapter.color.opacity(0.55))
                        .frame(width: max(2, CGFloat(chapter.end - chapter.first) * scale - 2), height: 8)
                        .offset(x: CGFloat(chapter.first) * scale + 1)
                }
                Capsule().fill(.gray.opacity(0.12))
                    .overlay(Capsule().strokeBorder(.primary, lineWidth: 2))
                    .frame(width: max(14, CGFloat(last - first) * scale), height: 22)
                    .overlay(alignment: .leading) { handle(leading: true, scale: scale, first: shownFirst, last: shownLast) }
                    .overlay(alignment: .trailing) { handle(leading: false, scale: scale, first: shownFirst, last: shownLast) }
                    .offset(x: CGFloat(first) * scale)
                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("overview")).onChanged { value in
                        if dragStart == nil { dragStart = (shownFirst, shownLast) }
                        guard let start = dragStart else { return }
                        let length = start.last - start.first
                        let f = min(max(0, total - length), max(0, start.first + Int((value.translation.width / scale).rounded())))
                        live = (f, f + length)
                        scrollTo(map.x(f) - TimelineMap.inset)
                    }.onEnded { _ in dragStart = nil; live = nil })
            }
            .frame(maxHeight: .infinity)
            .coordinateSpace(.named("overview"))
            .transaction { $0.animation = nil }
            .accessibilityElement()
            .accessibilityLabel("Visible range")
            .accessibilityValue("\(shortClock(frames: first)) to \(shortClock(frames: last)), \(spoken(frames: last - first)) visible")
            .accessibilityAdjustableAction { direction in
                let step = max(1, last - first) / 2
                let f = direction == .increment ? first + step : max(0, first - step)
                scrollTo(map.x(f) - TimelineMap.inset)
            }
        }
    }

    private func handle(leading: Bool, scale: CGFloat, first: Int, last: Int) -> some View {
        RoundedRectangle(cornerRadius: 4).fill(.primary).frame(width: 8, height: 12)
            .offset(x: leading ? -6 : 6)
            .contentShape(Rectangle().inset(by: -6))
            .pointerStyle(.frameResize(position: leading ? .leading : .trailing))
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("overview")).onChanged { value in
                if dragStart == nil { dragStart = (first, last) }
                guard let start = dragStart else { return }
                let df = Int((value.translation.width / scale).rounded())
                let a = leading ? max(0, min(start.last - 15, start.first + df)) : start.first
                let b = leading ? start.last : max(start.first + 15, min(model.edit.count, start.last + df))
                live = (a, b)
                model.pixelsPerFrame = min(40, max(0.05, (viewport - 2 * TimelineMap.inset) / CGFloat(b - a)))
                scrollTo(model.map.x(a) - TimelineMap.inset)
            }.onEnded { _ in dragStart = nil; live = nil })
            .accessibilityHidden(true)
    }
}

extension View {
    /// The one selection style for every timeline item: a green ring just outside the item.
    func selectionRing(_ selected: Bool) -> some View {
        overlay {
            if selected {
                RoundedRectangle(cornerRadius: 9).strokeBorder(Brand.live, lineWidth: 2).padding(-3)
                    .allowsHitTesting(false)
            }
        }
    }
}

// MARK: - Right-click menus
// Every command here is also in the Timeline or Clip menu, with its shortcut, so it can be reached by keyboard.

/// Empty lane space: add the item the lane holds, at the time under the pointer.
struct LaneMenu: View {
    @ObservedObject var model: EditorModel
    let track: EditorModel.Track

    var body: some View {
        switch track {
        case .zoom:
            Button("Add Zoom Here") { model.addZoom(at: model.hereFrame) }.disabled(model.locked.contains(.zoom))
        case .text:
            Button("Add Text Here") { model.addText(at: model.hereFrame) }.disabled(model.locked.contains(.text))
        case .caption:
            Button(model.edit.captions.isEmpty ? "Build Captions from Transcript" : "Rebuild Captions from Transcript") { model.buildCaptions() }
                .disabled(model.locked.contains(.caption))
            Button("Add Caption Here") { model.addCaption(at: model.hereFrame) }.disabled(model.locked.contains(.caption))
            Button("Remove All Captions", role: .destructive) { model.clearCaptions() }
                .disabled(model.locked.contains(.caption) || model.edit.captions.isEmpty)
        case .input:
            Button("Show All Events") { model.showAllEvents() }.disabled(model.edit.hiddenEvents.isEmpty)
        case .video:
            Button("Split Here") { model.split(at: model.hereFrame) }
            Button("Add Clip…") { model.addClip() }
            Button("Import Video…") { model.importVideo() }
        case .audio:
            Button(model.hidden.contains(.audio) ? "Unmute Audio Track" : "Mute Audio Track") {
                if model.hidden.contains(.audio) { model.hidden.remove(.audio) } else { model.hidden.insert(.audio) }
            }
        }
        Divider()
        Button("Add Step Here") { model.addChapter(at: model.hereFrame) }
        Button("Move Playhead Here") { model.seek(model.hereFrame) }
    }
}

/// A zoom or text item.
struct ItemMenu: View {
    @ObservedObject var model: EditorModel
    let selection: EditorModel.Selection

    var body: some View {
        let many = model.selectedSet.count > 1 && model.isSelected(selection)
        if many {
            Button("Group \(model.selectedSet.count) Items") { model.groupSelection() }.disabled(!model.canGroup)
            Button("Delete \(model.selectedSet.count) Items", role: .destructive) { model.deleteSelection() }
            Divider()
        }
        if model.groupSize(of: selection) > 0 {
            Button("Ungroup") { model.setSelection(selection, extra: model.groupMates(of: selection)); model.ungroupSelection() }
            Button("Select Just This One") { model.setSelection(selection, extra: []) }
            Divider()
        } else if !many, model.selectedSet.count > 1 {
            EmptyView()
        }
        if case .input(let key) = selection {
            let hidden = model.edit.hiddenEvents.contains(key)
            Button(hidden ? "Show in Video" : "Hide from Video") { model.setEventHidden(key, !hidden) }
            Button("Show All Events") { model.showAllEvents() }.disabled(model.edit.hiddenEvents.isEmpty)
            Button("Reset Timing") { model.change { $0.inputTiming[key] = nil } }.disabled(model.edit.inputTiming[key] == nil)
            Divider()
            Button("Move Playhead Here") { model.seek(model.hereFrame) }
        } else if case .zoom = selection {
            Button("Edit Framing") { model.selection = selection; model.editFraming() }
            Menu("Transition") {
                Button("Cut") { model.selection = selection; model.setTransition(.cut) }
                Button("Ease") { model.selection = selection; model.setTransition(.ease) }
            }
        } else if case .layer(let id) = selection {
            if let i = model.edit.layers.firstIndex(where: { $0.id == id }) {
                let full = model.edit.layers[i].isFullFrame
                Button(full ? "Make Inset" : "Make Full Frame") { model.selection = selection; model.setLayerFrame(i, inset: full) }
            }
            TogetherMenu(model: model, item: selection)
            Button("Move to Main Row") { model.moveLayerToMain(id) }
            if let layer = model.edit.layers.first(where: { $0.id == id }) {
                Button(layer.audio.muted ? "Unmute Audio" : "Mute Audio") { model.setLayerAudio(id) { $0.muted.toggle() } }
            }
            Button("Split Here") { model.splitItem(selection, at: model.hereFrame) }
            Button(model.croppingLayer == id ? "Finish Cropping" : "Crop in Preview") { model.toggleCrop(id) }
            Button("Move Playhead to Overlay") { model.selection = selection; model.goToOverlay(id) }
            Button("Reset Crop") { if let i = model.edit.layers.firstIndex(where: { $0.id == id }) { model.change { $0.layers[i].crop = .none } } }
            Menu("Mask Shape") {
                ForEach(MaskShape.allCases) { shape in
                    Button(shape.label) { if let i = model.edit.layers.firstIndex(where: { $0.id == id }) { model.setMask(i, shape) } }
                }
            }
        } else if case .sound(let id) = selection {
            if let item = model.edit.sounds.first(where: { $0.id == id }) {
                Button(item.audio.muted ? "Unmute" : "Mute") { model.setSoundAudio(id) { $0.muted.toggle() } }
            }
            Button("Split Here") { model.splitItem(selection, at: model.hereFrame) }
            Button("Delete") { model.selection = selection; model.deleteSelection() }
        } else if case .caption(let id) = selection {
            Button("Edit Caption") { model.selection = selection }
            if let item = model.edit.captions.first(where: { $0.id == id }) {
                Menu("Emphasize Word") {
                    ForEach(Array(model.captionWords(item).enumerated()), id: \.offset) { _, word in
                        Toggle(word.text, isOn: Binding(get: { model.edit.captionStyle.emphasis && word.emphasized },
                                                        set: { model.setEmphasis([word.key], $0) }))
                    }
                }
            }
            Button("Split Here") { model.splitItem(selection, at: model.hereFrame) }
            Button("Rebuild Captions from Transcript") { model.buildCaptions() }
        } else {
            Button("Edit Text") { model.selection = selection }
        }
        if case .layer(let id) = selection, let layer = model.edit.layers.first(where: { $0.id == id }), !layer.audio.detached {
            Button("Unlink Audio") { model.detachAudio(selection) }
        }
        if case .layer(let id) = selection, model.edit.layers.first(where: { $0.id == id })?.linkedClip != nil {
            Button("Unlink from Clip") { model.unlink(id) }
        }
        if case .layer(let id) = selection, !model.edit.linkedSounds(of: id).isEmpty {
            Button("Unlink Audio") { model.unlinkSound(selection) }
        }
        if case .sound(let id) = selection, model.edit.sounds.first(where: { $0.id == id })?.linkedLayer != nil {
            Button("Unlink from Video") { model.unlinkSound(selection) }
        }
        if case .sound(let id) = selection, model.relinkTarget(id) != nil {
            Button("Link to Clip") { model.relink(id) }
        }
        if case .layer = selection {
            Button("Copy Effects") { model.copyEffects(selection) }.disabled(model.effects(of: selection)?.list.isEmpty ?? true)
            Button("Paste Effects") { model.pasteEffects(selection) }.disabled(model.copiedEffects == nil)
        }
        if case .input = selection {} else if case .sound = selection {} else {
            Button("Duplicate") { model.selection = selection; model.duplicateSelection() }
            Divider()
            Button("Add Step Here") { model.addChapter(at: model.hereFrame) }
            Divider()
            Button("Delete", role: .destructive) { model.selection = selection; model.deleteSelection() }
        }
    }
}

struct ClipMenu: View {
    @ObservedObject var model: EditorModel
    let clip: Clip
    let index: Int

    var body: some View {
        Button("Split Here") { model.split(at: model.hereFrame) }
        Button("Trim Start Here") { select(); model.seek(model.hereFrame); model.trimClip(startEdge: true) }
        Button("Trim End Here") { select(); model.seek(model.hereFrame); model.trimClip(startEdge: false) }
        Divider()
        Button("Move Before Previous Clip") { model.moveClip(clip.id, to: index - 1) }.disabled(index == 0)
        Button("Move After Next Clip") { model.moveClip(clip.id, to: index + 1) }.disabled(index == model.edit.clips.count - 1)
        Button("Move to Overlay Row") { model.moveClipToOverlay(clip.id) }.disabled(model.edit.clips.count < 2)
        Button(clip.audio.muted ? "Unmute Clip Audio" : "Mute Clip Audio") { model.setClipAudio(clip.id) { $0.muted.toggle() } }
            .disabled(clip.audio.detached)
        Button("Unlink Audio") { model.detachAudio(.clip(clip.id)) }.disabled(clip.audio.detached)
        PositionMenu(model: model, id: clip.id)
        TogetherMenu(model: model, item: .clip(clip.id))
        Divider()
        Button("Copy Effects") { model.copyEffects(.clip(clip.id)) }.disabled(clip.effects.isEmpty)
        Button("Paste Effects") { model.pasteEffects(.clip(clip.id)) }.disabled(model.copiedEffects == nil)
        Divider()
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([clip.file]) }
        Button("Add Step Here") { model.addChapter(at: model.hereFrame) }
        Divider()
        Button("Delete Clip", role: .destructive) { select(); model.deleteSelection() }
    }

    private func select() { model.selection = .clip(clip.id) }
}

struct ChapterMenu: View {
    @ObservedObject var model: EditorModel
    let chapter: EditorModel.ChapterSpan

    var body: some View {
        Button("Add Step Here") { model.addChapter(at: model.hereFrame) }
        if !chapter.implicit {
            Button("Edit Step…") { model.selection = .chapter(chapter.id); model.viewMode = .steps; model.focusStepTitle = true }
            Menu("Color") {
                Button("Blue") { model.setChapterColor(chapter.id, 0) }
                Button("Orange") { model.setChapterColor(chapter.id, 1) }
                Button("Teal") { model.setChapterColor(chapter.id, 2) }
            }
        }
        Button(model.folded.contains(chapter.id) ? "Unfold" : "Fold") { model.toggleFold(chapter.id) }
        Button("Focus This Step") { model.folded = Set(model.chapterSpans.map(\.id)).subtracting([chapter.id]) }
        if !chapter.implicit {
            Divider()
            Button("Delete Step", role: .destructive) { model.selection = .chapter(chapter.id); model.deleteSelection() }
        }
    }
}

/// Where a dragged item's edge has snapped.
struct SnapLine: View {
    let height: CGFloat
    var body: some View {
        // The green of what's active, beside dark and light lines so it shows on any item and over the playhead.
        ZStack(alignment: .top) {
            Rectangle().fill(.black).frame(width: 7)
            Rectangle().fill(.white).frame(width: 5)
            Rectangle().fill(Brand.live).frame(width: 3)
            RoundedRectangle(cornerRadius: 2).fill(Brand.live).stroke(.white, lineWidth: 1).frame(width: 11, height: 11)
                .rotationEffect(.degrees(45)).offset(y: 3)
        }
        .frame(width: 16, height: height)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// VoiceOver actions to move an overlay clip between rows.
struct LayerRowActions: ViewModifier {
    let model: EditorModel
    let selection: EditorModel.Selection

    func body(content: Content) -> some View {
        if case .layer(let id) = selection {
            content
                .accessibilityAction(named: "Move up a row") { model.selection = selection; model.moveLayerRow(id, by: 1) }
                .accessibilityAction(named: "Move down a row") { model.selection = selection; model.moveLayerRow(id, by: -1) }
                .accessibilityAction(named: "Move to main row") { model.moveLayerToMain(id) }
        } else {
            content
        }
    }
}

/// A collapsed track: a thin strip with a mark where each item is, not clickable.
struct CollapsedTicks: View {
    let spans: [(Int, Int)]
    let map: TimelineMap

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(spans.enumerated()), id: \.offset) { _, span in
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color.primary.opacity(0.35))
                    .frame(width: max(3, map.x(span.1) - map.x(span.0)), height: 6)
                    .offset(x: map.x(span.0), y: (TimelinePanel.collapsedRow - 6) / 2)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
