//
//  FontChooser.swift
//  demo it
//
//  Adapted from the EXP [design] font family picker (FEAT-008): one previewed font list with one
//  mutually exclusive filter rail. All / Fonts Used / Recent and the type categories are alternative
//  views of the same list, never facets that intersect into an empty result.
//

import AppKit
import SwiftUI

/// Installed font families and their broad type categories.
enum FontCatalog {
    /// AppKit's documented family classes. Font metadata is incomplete in the wild, so an explicit Other
    /// bucket is more truthful than guessing from a family name.
    enum Category: String, CaseIterable {
        case sansSerif, serif, monospaced, handwriting, display, symbol, other
    }

    static let families: [String] = NSFontManager.shared.availableFontFamilies
        .filter { !$0.hasPrefix(".") }
        .sorted()

    static func category(for family: String) -> Category {
        if family.isEmpty { return .sansSerif }
        return categoriesByFamily[family] ?? .other
    }

    /// Classified once: reopening hundreds of descriptors on every redraw would be slow.
    private static let categoriesByFamily: [String: Category] = {
        var result: [String: Category] = [:]
        for family in families { result[family] = uncachedCategory(for: family) }
        return result
    }()

    private static func uncachedCategory(for family: String) -> Category {
        let members = NSFontManager.shared.availableMembers(ofFontFamily: family) ?? []
        let regular = members.first { ($0.count > 1 ? $0[1] as? String : nil) == "Regular" } ?? members.first
        guard let name = regular?.first as? String, let font = NSFont(name: name, size: 12) else { return .other }
        let traits = font.fontDescriptor.symbolicTraits
        if traits.contains(.monoSpace) { return .monospaced }
        switch traits.intersection(.classMask) {
        case .classOldStyleSerifs, .classTransitionalSerifs, .classModernSerifs,
             .classClarendonSerifs, .classSlabSerifs, .classFreeformSerifs:
            return .serif
        case .classSansSerif: return .sansSerif
        case .classScripts: return .handwriting
        case .classOrnamentals: return .display
        case .classSymbolic: return .symbol
        default: return .other
        }
    }
}

@MainActor
private enum RecentFontStore {
    static let key = "fontChooser.recentFamilies"
    static let limit = 12

    static func load() -> [String] { UserDefaults.standard.stringArray(forKey: key) ?? [] }

    @discardableResult
    static func record(_ family: String) -> [String] {
        var updated = load().filter { $0 != family }
        updated.insert(family, at: 0)
        if updated.count > limit { updated.removeLast(updated.count - limit) }
        UserDefaults.standard.set(updated, forKey: key)
        return updated
    }
}

/// A dropdown that opens a searchable list of fonts, each shown in its own face.
struct FontChooser: View {
    /// Family applied now, or "" for the system font.
    let family: String
    /// Families used anywhere in the project, read when the list opens.
    var fontsUsed: () -> Set<String> = { [] }
    let onPick: (String) -> Void

    @State private var open = false
    @State private var recentFamilies: [String] = []
    @State private var usedFamilies: Set<String> = []
    @State private var searchText = ""
    @State private var hoveredFilter: FontFilter?
    @State private var searchAnnouncementToken = UUID()
    @FocusState private var searchFocused: Bool
    @FocusState private var focusedFilter: FontFilter?

    @AppStorage("fontChooser.filter") private var storedFilter = FontFilter.all.rawValue
    @AppStorage("fontChooser.railHidden") private var railHidden = false

    private static let systemRowID = "__system__"
    private static let railWidth: CGFloat = 132
    private static let rowHeight: CGFloat = 26

    private enum FontFilter: String, CaseIterable, Identifiable {
        case all, used, recent
        case sansSerif, serif, monospaced, handwriting, display, symbol, other

        var id: String { rawValue }
        var title: String {
            switch self {
            case .all: "All Fonts"
            case .used: "Fonts Used"
            case .recent: "Recent"
            case .sansSerif: "Sans Serif"
            case .serif: "Serif"
            case .monospaced: "Monospaced"
            case .handwriting: "Handwriting"
            case .display: "Display"
            case .symbol: "Symbol"
            case .other: "Other"
            }
        }
        var category: FontCatalog.Category? {
            switch self {
            case .all, .used, .recent: nil
            case .sansSerif: .sansSerif
            case .serif: .serif
            case .monospaced: .monospaced
            case .handwriting: .handwriting
            case .display: .display
            case .symbol: .symbol
            case .other: .other
            }
        }
    }

    private struct Option: Identifiable {
        let value: String
        let title: String
        var id: String { value.isEmpty ? FontChooser.systemRowID : value }
    }

    private var label: String { family.isEmpty ? "System" : family }
    private var selectedFilter: FontFilter { FontFilter(rawValue: storedFilter) ?? .all }
    private var filterBinding: Binding<FontFilter> {
        Binding(get: { selectedFilter }, set: { storedFilter = $0.rawValue })
    }

    private var allOptions: [Option] {
        [Option(value: "", title: "System")] + FontCatalog.families.map { Option(value: $0, title: $0) }
    }

    private func options(for filter: FontFilter) -> [Option] {
        switch filter {
        case .all: return allOptions
        case .used: return allOptions.filter { usedFamilies.contains($0.value) }
        case .recent:
            // Most recent first, not alphabetized.
            return recentFamilies.compactMap { value in allOptions.first { $0.value == value } }
        default:
            guard let category = filter.category else { return allOptions }
            return allOptions.filter { FontCatalog.category(for: $0.value) == category }
        }
    }

    private var filteredOptions: [Option] {
        let base = options(for: selectedFilter)
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return base }
        return base.filter { $0.title.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }

    private var selectedRowID: String { family.isEmpty ? Self.systemRowID : family }

    private var preferredPopoverHeight: CGFloat {
        let visible = (NSApp.keyWindow?.screen ?? NSScreen.main)?.visibleFrame.height ?? 900
        return min(640, max(420, visible * 0.55))
    }

    private var emptyState: (title: String, detail: String) {
        if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return ("No fonts found", "Try a different search or choose another filter.")
        }
        switch selectedFilter {
        case .recent where recentFamilies.isEmpty: return ("No recent fonts", "Choose a font and it will appear here next time.")
        case .recent: return ("No available recent fonts", "Your recent fonts aren't installed on this Mac.")
        case .used: return ("No fonts used", "No text in this project uses an installed font yet.")
        case .all: return ("No installed fonts", "No fonts are available to the app.")
        default: return ("No matching fonts", "No installed fonts are classified as \(selectedFilter.title.lowercased()).")
        }
    }

    var body: some View {
        Button {
            // End editing in the inspector first, so typing in Search doesn't go to the text field.
            NSApp.keyWindow?.makeFirstResponder(nil)
            open.toggle()
        } label: {
            HStack {
                Text(label).font(family.isEmpty ? .system(size: 12) : .custom(family, size: 12))
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down").font(.caption2).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(.primary.opacity(0.06), in: .rect(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.primary.opacity(0.12)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Font")
        .accessibilityValue(label)
        .accessibilityHint("Opens a searchable font list with filters.")
        .help("Font: \(label)")
        .popover(isPresented: $open, arrowEdge: .leading) { pickerPopover }
    }

    private var pickerPopover: some View {
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                header
                Divider()
                HStack(spacing: 0) {
                    if !railHidden {
                        filterRail
                        Divider()
                    }
                    resultList
                }
            }
            .frame(width: railHidden ? 330 : 430, height: preferredPopoverHeight)
            .onAppear {
                recentFamilies = RecentFontStore.load()
                usedFamilies = fontsUsed()
                searchText = ""
                DispatchQueue.main.async {
                    searchFocused = true
                    scrollToSelection(proxy)
                }
            }
            .onChange(of: storedFilter) { _, _ in filterChanged(proxy) }
            .onChange(of: railHidden) { _, hidden in
                announce(hidden ? "Font filters hidden. Current filter: \(selectedFilter.title)."
                                : "Font filters shown. Current filter: \(selectedFilter.title).")
            }
            .onChange(of: searchText) { _, _ in searchChanged(proxy) }
        }
    }

    private var header: some View {
        HStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "line.3.horizontal.decrease").accessibilityHidden(true)
                Text("Filters").fontWeight(.medium)
                Spacer(minLength: 2)
                Toggle("Show Filters", isOn: Binding(get: { !railHidden }, set: { railHidden = !$0 }))
                    .labelsHidden().toggleStyle(.switch).controlSize(.mini)
                    .accessibilityLabel(railHidden ? "Show Filters" : "Hide Filters")
                    .accessibilityValue("Current filter: \(selectedFilter.title)")
            }
            .padding(.horizontal, 8)
            .frame(width: Self.railWidth, height: 40)
            .help(railHidden ? "Show font filters" : "Hide font filters")
            Divider()
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.tertiary).frame(width: 12).accessibilityHidden(true)
                TextField("Search", text: $searchText)
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                    .accessibilityLabel("Search fonts")
                if !searchText.isEmpty {
                    Button { searchText = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary) }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear font search")
                }
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .frame(height: 40)
    }

    private var filterRail: some View {
        ScrollView {
            VStack(spacing: 3) {
                ForEach(FontFilter.allCases) { filter in filterButton(filter) }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
        }
        .frame(width: Self.railWidth)
        .frame(maxHeight: .infinity)
        // VoiceOver gets the exclusive choice as a native radio group with full labels and counts.
        .accessibilityRepresentation {
            Picker("Filters", selection: filterBinding) {
                ForEach(FontFilter.allCases) { filter in
                    Text("\(filter.title), \(options(for: filter).count) fonts").tag(filter)
                }
            }
            .pickerStyle(.radioGroup)
            .accessibilityLabel("Font Filters")
            .accessibilityHint("Choose one filter. Use the arrow keys to move between filters.")
        }
    }

    @ViewBuilder
    private func filterButton(_ filter: FontFilter) -> some View {
        let isSelected = filter == selectedFilter
        let isHovered = filter == hoveredFilter
        let count = options(for: filter).count
        Button {
            storedFilter = filter.rawValue
            DispatchQueue.main.async { focusedFilter = filter }
        } label: {
            HStack(spacing: 4) {
                filterIcon(filter).frame(width: 38, height: 34)
                Spacer(minLength: 0)
                Text("\(count)")
                    .font(.system(size: 10, weight: .medium)).monospacedDigit()
                    .padding(.horizontal, 6)
                    .frame(minWidth: 25, minHeight: 21)
                    .background((isSelected ? Color.white : Color.secondary).opacity(0.18), in: Capsule())
            }
            .padding(.horizontal, 7)
            .frame(width: 94, height: 44)
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .foregroundStyle(isSelected ? Color.white : Color.primary)
        .background(isSelected ? Color.accentColor : (isHovered ? Color.primary.opacity(0.08) : Color.primary.opacity(0.03)),
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .stroke(isSelected ? Color.clear : Color.primary.opacity(0.1), lineWidth: 1)
        }
        .focusable(isSelected)
        .focused($focusedFilter, equals: filter)
        .onMoveCommand { moveFilter(from: filter, direction: $0) }
        .onHover { inside in hoveredFilter = inside ? filter : nil }
        .help("\(filter.title) — \(count) fonts")
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func filterIcon(_ filter: FontFilter) -> some View {
        switch filter {
        case .all: Text("ALL").font(.system(size: 11, weight: .black))
        case .used: Image(systemName: "doc.text").font(.system(size: 20))
        case .recent: Image(systemName: "clock.arrow.circlepath").font(.system(size: 20))
        case .sansSerif: Text("S").font(.system(size: 28, design: .default))
        case .serif: Text("S").font(.system(size: 29, design: .serif))
        case .monospaced: Text("M").font(.system(size: 25, design: .monospaced))
        case .handwriting: Image(systemName: "signature").font(.system(size: 23))
        case .display: Image(systemName: "textformat.size").font(.system(size: 21, weight: .semibold))
        case .symbol: Image(systemName: "diamond.inset.filled").font(.system(size: 21))
        case .other: Image(systemName: "ellipsis").font(.system(size: 22, weight: .bold))
        }
    }

    @ViewBuilder
    private var resultList: some View {
        if filteredOptions.isEmpty {
            VStack(spacing: 6) {
                Image(systemName: "textformat").font(.title2).foregroundStyle(.tertiary).accessibilityHidden(true)
                Text(emptyState.title).font(.headline)
                Text(emptyState.detail).font(.caption).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityElement(children: .combine)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(filteredOptions) { option in
                        row(option)
                        if option.value.isEmpty && filteredOptions.count > 1 { Divider().padding(.vertical, 2) }
                    }
                }
                .padding(.vertical, 4)
            }
            .accessibilityLabel("Fonts")
            .accessibilityValue("\(filteredOptions.count) results")
            .accessibilityHint("Use Search or Filters to narrow the list.")
        }
    }

    private func row(_ option: Option) -> some View {
        let current = option.value == family
        return Button {
            recentFamilies = RecentFontStore.record(option.value)
            onPick(option.value)
            open = false
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "checkmark").font(.system(size: 10, weight: .semibold))
                    .opacity(current ? 1 : 0).frame(width: 12)
                Text(option.title)
                    .font(option.value.isEmpty ? .system(size: 13) : .custom(option.value, size: 13))
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(height: Self.rowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .id(option.id)
        .background(current ? Color.accentColor.opacity(0.15) : Color.clear)
        .accessibilityLabel(option.title)
        .accessibilityAddTraits(current ? [.isSelected] : [])
    }

    private func moveFilter(from filter: FontFilter, direction: MoveCommandDirection) {
        guard let index = FontFilter.allCases.firstIndex(of: filter) else { return }
        let delta = (direction == .down || direction == .right) ? 1 : -1
        let count = FontFilter.allCases.count
        let next = FontFilter.allCases[(index + delta + count) % count]
        storedFilter = next.rawValue
        DispatchQueue.main.async { focusedFilter = next }
    }

    private func scrollToSelection(_ proxy: ScrollViewProxy) {
        guard filteredOptions.contains(where: { $0.id == selectedRowID }) else { return }
        proxy.scrollTo(selectedRowID, anchor: .center)
    }

    private func filterChanged(_ proxy: ScrollViewProxy) {
        DispatchQueue.main.async {
            if let first = filteredOptions.first { proxy.scrollTo(first.id, anchor: .top) }
            announce("\(selectedFilter.title), \(filteredOptions.count) fonts.")
        }
    }

    private func searchChanged(_ proxy: ScrollViewProxy) {
        let token = UUID()
        searchAnnouncementToken = token
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            guard searchAnnouncementToken == token else { return }
            if let first = filteredOptions.first { proxy.scrollTo(first.id, anchor: .top) }
            announce("\(filteredOptions.count) fonts found.")
        }
    }

    private func announce(_ message: String) {
        guard let app = NSApp else { return }
        NSAccessibility.post(element: app, notification: .announcementRequested,
                             userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }
}

/// A color well, six fixed swatches, and up to five recent custom colors in their own group.
/// Dragging in the system color wheel changes the color live but records one recent color, once it
/// settles, and one undo step for the whole drag.
struct ColorSwatchPicker: View {
    let label: String
    let hex: String
    /// Called once before a change starts, for undo.
    let begin: () -> Void
    let onPick: (String) -> Void
    @AppStorage("colorPicker.recent") private var recentStore = ""
    @State private var lastLive = Date.distantPast
    @State private var settleToken = UUID()

    private static let basics = ["#FFFFFF", "#000000", "#FFD60A", "#0A84FF", "#FF453A", "#30D158"]
    private var recents: [String] { recentStore.split(separator: ",").map(String.init) }

    var body: some View {
        // Two short rows, so nothing is pushed out at the inspector's narrowest width.
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                ColorPicker(label, selection: Binding(get: { Color(hex: hex) ?? .white }, set: { live($0.hex) }),
                            supportsOpacity: false)
                    .labelsHidden()
                    .accessibilityLabel(label)
                ForEach(Self.basics, id: \.self) { swatch($0) }
            }
            if !recents.isEmpty {
                HStack(spacing: 6) {
                    Text("Recent").font(.system(size: 10)).foregroundStyle(.secondary).accessibilityHidden(true)
                    ForEach(recents, id: \.self) { swatch($0) }
                }
            }
        }
    }

    private func swatch(_ value: String) -> some View {
        let current = value.caseInsensitiveCompare(hex) == .orderedSame
        return Button {
            begin()
            onPick(value)
        } label: {
            Circle().fill(Color(hex: value) ?? .clear)
                .frame(width: 16, height: 16)
                .overlay(Circle().strokeBorder(.primary.opacity(0.25)))
                .overlay(Circle().strokeBorder(Color.accentColor, lineWidth: 2).padding(-3).opacity(current ? 1 : 0))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(label), \(Self.name(value))")
        .accessibilityAddTraits(current ? .isSelected : [])
        .help(Self.name(value))
    }

    /// A change from the color well. A pause of 0.6 s ends the drag: then it's remembered as recent.
    private func live(_ value: String) {
        let now = Date()
        if now.timeIntervalSince(lastLive) > 0.6 { begin() }
        lastLive = now
        onPick(value)
        let token = UUID()
        settleToken = token
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            guard settleToken == token else { return }
            remember(value)
        }
    }

    private func remember(_ value: String) {
        guard !Self.basics.contains(where: { Self.close($0, value) }) else { return }
        var list = recents.filter { !Self.close($0, value) }
        list.insert(value.uppercased(), at: 0)
        recentStore = list.prefix(5).joined(separator: ",")
    }

    /// True when two colors are near enough to look the same as swatches.
    static func close(_ a: String, _ b: String) -> Bool {
        guard let x = NSColor(Color(hex: a) ?? .clear).usingColorSpace(.sRGB),
              let y = NSColor(Color(hex: b) ?? .clear).usingColorSpace(.sRGB) else { return a == b }
        let d = pow(x.redComponent - y.redComponent, 2) + pow(x.greenComponent - y.greenComponent, 2)
            + pow(x.blueComponent - y.blueComponent, 2)
        return d.squareRoot() < 0.08
    }

    static func name(_ hex: String) -> String {
        switch hex.uppercased() {
        case "#FFFFFF": "White"
        case "#000000": "Black"
        case "#FFD60A": "Yellow"
        case "#0A84FF": "Blue"
        case "#FF453A": "Red"
        case "#30D158": "Green"
        default: "Color \(hex)"
        }
    }
}
