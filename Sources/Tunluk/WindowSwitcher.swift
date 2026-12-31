import AppKit
import Carbon
import SwiftUI
import TunlukCore

enum SwitcherShortcut: Int, CaseIterable {
    case optionTab = 0, controlTab = 1, commandOptionTab = 2, commandTab = 3

    var title: String {
        switch self {
        case .optionTab: return L("⌥ Tab", "⌥ Tab")
        case .controlTab: return L("⌃ Tab", "⌃ Tab")
        case .commandOptionTab: return L("⌘ ⌥ Tab", "⌘ ⌥ Tab")
        case .commandTab: return L("⌘ Tab", "⌘ Tab")
        }
    }
    var carbonModifiers: UInt32 {
        switch self {
        case .optionTab: return UInt32(optionKey)
        case .controlTab: return UInt32(controlKey)
        case .commandOptionTab: return UInt32(cmdKey | optionKey)
        case .commandTab: return UInt32(cmdKey)
        }
    }
    var flags: NSEvent.ModifierFlags {
        switch self {
        case .optionTab: return [.option]
        case .controlTab: return [.control]
        case .commandOptionTab: return [.command, .option]
        case .commandTab: return [.command]
        }
    }
    /// Command+Tab belongs to the system; only a CGEventTap can consume it (see DECISIONS D14).
    var usesEventTap: Bool { self == .commandTab }
}

enum SwitcherStyle: Int, CaseIterable {
    case thumbnails, icons, titles
    var title: String {
        switch self {
        case .thumbnails: return L("Thumbnails", "Küçük resimler")
        case .icons: return L("App icons", "Uygulama simgeleri")
        case .titles: return L("Titles", "Başlıklar")
        }
    }
}

enum SwitcherSize: Int, CaseIterable {
    case small, medium, large
    var title: String {
        switch self {
        case .small: return L("Small", "Küçük")
        case .medium: return L("Medium", "Orta")
        case .large: return L("Large", "Büyük")
        }
    }
    var scale: CGFloat {
        switch self {
        case .small: return 0.8
        case .medium: return 1
        case .large: return 1.25
        }
    }
}

enum SwitcherScreens: Int, CaseIterable {
    case all, mouseScreen
    var title: String {
        switch self {
        case .all: return L("All displays", "Tüm ekranlar")
        case .mouseScreen: return L("Display under pointer", "İmlecin olduğu ekran")
        }
    }
}

extension Settings {
    private func flag(_ key: String, _ fallback: Bool) -> Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? fallback
    }
    var switcherShowMinimized: Bool {
        get { flag("switcherShowMinimized", true) }
        set { UserDefaults.standard.set(newValue, forKey: "switcherShowMinimized") }
    }
    var switcherShowHidden: Bool {
        get { flag("switcherShowHidden", true) }
        set { UserDefaults.standard.set(newValue, forKey: "switcherShowHidden") }
    }
    var switcherShowOtherSpaces: Bool {
        get { flag("switcherShowOtherSpaces", true) }
        set { UserDefaults.standard.set(newValue, forKey: "switcherShowOtherSpaces") }
    }
    var switcherShowBadges: Bool {
        get { flag("switcherShowBadges", true) }
        set { UserDefaults.standard.set(newValue, forKey: "switcherShowBadges") }
    }
    var switcherSize: SwitcherSize {
        get { UserDefaults.standard.object(forKey: "switcherSize") == nil
            ? .medium : (SwitcherSize(rawValue: UserDefaults.standard.integer(forKey: "switcherSize")) ?? .medium) }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "switcherSize") }
    }
    var switcherScreens: SwitcherScreens {
        get { SwitcherScreens(rawValue: UserDefaults.standard.integer(forKey: "switcherScreens")) ?? .all }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "switcherScreens") }
    }
    var switcherStyle: SwitcherStyle {
        get { SwitcherStyle(rawValue: UserDefaults.standard.integer(forKey: "switcherStyle")) ?? .thumbnails }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "switcherStyle") }
    }
    var switcherPreviewSelected: Bool {
        get { UserDefaults.standard.object(forKey: "switcherPreviewSelected") as? Bool ?? false }
        set { UserDefaults.standard.set(newValue, forKey: "switcherPreviewSelected") }
    }
    var switcherEnabled: Bool {
        get { UserDefaults.standard.object(forKey: "switcherEnabled") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "switcherEnabled")
              NotificationCenter.default.post(name: .switcherSettingsChanged, object: nil) }
    }
    var switcherShortcut: SwitcherShortcut {
        get {
            guard let raw = UserDefaults.standard.object(forKey: "switcherShortcut") as? Int else { return .commandTab }
            return SwitcherShortcut(rawValue: raw) ?? .commandTab
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "switcherShortcut")
              NotificationCenter.default.post(name: .switcherSettingsChanged, object: nil) }
    }
}

extension Notification.Name {
    static let switcherRetryRequested = Notification.Name("tunlukSwitcherRetryRequested")
    static let switcherSettingsChanged = Notification.Name("tunlukSwitcherSettingsChanged")
    static let switcherTapStatusChanged = Notification.Name("tunlukSwitcherTapStatusChanged")
}

private final class SwitcherViewModel: ObservableObject {
    @Published var windows: [SwitchWindow] = [] { didSet { searchResults = nil } }
    @Published var selected = 0 { didSet { if oldValue != selected { onSelectionChanged?() } } }
    @Published var previews: [CGWindowID: NSImage] = [:]
    @Published var loading = true
    @Published var searchMode = false { didSet { searchResults = nil } }
    /// False only for the instant before the panel springs in.
    @Published var presented = true
    @Published var query = "" { didSet { if oldValue != query { onQueryChanged?(oldValue) } } }
    var openMouse = NSPoint.zero
    /// The user navigated or hovered in this session.
    var touched = false
    var onCommit: ((SwitchWindow) -> Void)?
    var onSelectionChanged: (() -> Void)?
    var onQueryChanged: ((String) -> Void)?
    // Hover, preview updates and selection changes all reuse the current search.
    private var searchResults: (query: String, matches: [SwitchWindow])?
    var filtered: [SwitchWindow] { results(for: query) }
    func results(for query: String) -> [SwitchWindow] {
        guard searchMode else { return windows }
        if let searchResults, searchResults.query == query { return searchResults.matches }
        let indices = WindowSwitchLogic.filteredIndices(windows.map { ($0.title, $0.appName) }, query: query)
        let matches = indices.map { windows[$0] }
        searchResults = (query, matches)
        return matches
    }

    func preserveSelection(from previous: [SwitchWindow], catalogChanged: Bool) {
        guard previous.indices.contains(selected) else {
            if selected >= 0 { selected = 0 }
            return
        }
        let target = previous[selected]
        let current = filtered
        let matches = current.indices.filter {
            (!catalogChanged || target.id < 0xF0000000) &&
                current[$0].pid == target.pid && current[$0].id == target.id
        }
        // A missing or ambiguous result needs a new explicit choice.
        selected = matches.count == 1 ? matches[0] : -1
    }
}

private enum SwitcherMetrics {
    static var scale: CGFloat = SwitcherSize.medium.scale
    /// Target (maximum) thumbnail height; the size setting scales it. Rows shrink below it to fit the panel.
    static var thumbHeight: CGFloat { (156 * scale).rounded() }
    static let cardPadding: CGFloat = 10
    static let headerHeight: CGFloat = 36
    static var cardInsetX: CGFloat { cardPadding * 2 }
    static var cardExtraHeight: CGFloat { cardPadding * 2 + headerHeight + 8 }
    static let gap: CGFloat = 10
    static let outerPadding: CGFloat = 14

    /// `frames` are card frames (top-left origin, thumbnails at the window's own aspect) inside the padded content box.
    struct Layout { var size: NSSize; var frames: [CGRect] = [] }

    static func aspect(_ window: SwitchWindow) -> CGFloat {
        window.frame.width > 0 && window.frame.height > 0 ? window.frame.width / window.frame.height : 1.6
    }

    static func layout(windows: [SwitchWindow], in space: NSRect, style: SwitcherStyle, search: Bool) -> Layout {
        let count = windows.count
        let searchHeight: CGFloat = search ? 48 : 0
        if style == .titles {
            return Layout(size: NSSize(width: 420, height: min(space.height * 0.9, max(90, CGFloat(count) * 38 + 28 + searchHeight))))
        }
        if style == .icons {
            return Layout(size: NSSize(width: min(space.width * 0.9, max(190, CGFloat(count) * 88 + 28)), height: 128 + searchHeight))
        }
        guard count > 0 else { return Layout(size: NSSize(width: 280, height: 90)) }
        let aspects = windows.map(aspect)
        let cap = thumbHeight
        let usableWidth = space.width * 0.9 - outerPadding * 2
        let maxHeight = space.height * 0.9 - searchHeight - outerPadding * 2
        // One row at the target height if it fits; otherwise the full width, wrapped into balanced rows.
        let natural = aspects.reduce(CGFloat(0)) { $0 + PlacementAssistLayout.clampedAspect($1) * cap + cardInsetX }
            + CGFloat(count - 1) * gap
        let width = max(search ? 380 : 0, min(usableWidth, natural))
        let raw = PlacementAssistLayout.justifiedRows(in: CGSize(width: width, height: maxHeight), aspects: aspects, gap: gap,
                                                      insetX: cardInsetX, extraHeight: cardExtraHeight, maxThumbHeight: cap)
        let top = raw.map(\.minY).min() ?? 0
        let frames = raw.map { $0.offsetBy(dx: 0, dy: -top) }
        let contentHeight = frames.map(\.maxY).max() ?? 0
        return Layout(size: NSSize(width: width + outerPadding * 2,
                                   height: min(contentHeight + outerPadding * 2 + searchHeight, space.height * 0.9)),
                      frames: frames)
    }
}

private struct SwitcherView: View {
    @ObservedObject var model: SwitcherViewModel
    let frames: [CGRect]
    let appearance: NSAppearance.Name
    let style: SwitcherStyle
    var renderingToImage = false
    @FocusState private var searchFocused: Bool
    private typealias M = SwitcherMetrics

    private var isDark: Bool { appearance == .darkAqua }
    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    private func selectionAnimation(reduced: Bool) -> Animation {
        reduced ? .easeOut(duration: 0.15) : .spring(response: 0.22, dampingFraction: 0.8)
    }

    var body: some View {
        VStack(spacing: 0) {
            if model.searchMode {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                    TextField(L("Search…", "Ara…"), text: $model.query)
                        .textFieldStyle(.plain)
                        .focused($searchFocused)
                    Text(L("\(model.filtered.count) of \(model.windows.count) windows", "\(model.filtered.count) / \(model.windows.count) pencere", "共 \(model.windows.count) 个窗口，显示 \(model.filtered.count) 个"))
                        .font(.system(size: 11)).foregroundColor(.secondary)
                }
                .padding(.horizontal, 16).frame(height: 48)
                .onAppear { if !renderingToImage { searchFocused = true } }
            }
            Group {
            if model.windows.isEmpty || (model.loading && model.filtered.isEmpty) {
                HStack(spacing: 10) {
                    if model.loading { ProgressView().controlSize(.small) }
                    Text(model.loading ? L("Loading windows…", "Pencereler yükleniyor…") : L("No windows found", "Pencere bulunamadı"))
                        .foregroundColor(.primary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.filtered.isEmpty {
                Text(L("No results", "Sonuç bulunamadı")).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if renderingToImage {
                content // ImageRenderer draws ScrollView content as empty.
            } else {
                ScrollView(style == .icons ? .horizontal : .vertical) { content }
                    .scrollIndicators(.hidden)
            }
            }
        }
        .background {
            if renderingToImage {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(isDark ? Color(red: 0.14, green: 0.15, blue: 0.17) : Color(red: 0.92, green: 0.93, blue: 0.95))
                    .shadow(color: .black.opacity(isDark ? 0.35 : 0.18), radius: 28, y: 12)
            } else {
                VisualEffectBackground()
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            }
        }
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous)
            .strokeBorder(isDark ? Color.white.opacity(0.15) : Color.white.opacity(0.6), lineWidth: 1))
        .scaleEffect(model.presented || reduceMotion || renderingToImage ? 1 : 0.96)
        .environment(\.colorScheme, isDark ? .dark : .light)
    }

    @ViewBuilder private var content: some View {
        let motionReduced = reduceMotion
        let animation = selectionAnimation(reduced: motionReduced)
        switch style {
        case .thumbnails: grid(motionReduced: motionReduced, animation: animation)
        case .icons:
            HStack(spacing: 8) {
                ForEach(Array(model.filtered.enumerated()), id: \.element.id) { index, window in
                    iconCard(window, index: index, motionReduced: motionReduced, animation: animation)
                }
            }.padding(14)
        case .titles:
            VStack(spacing: 2) {
                ForEach(Array(model.filtered.enumerated()), id: \.element.id) { index, window in
                    titleRow(window, index: index, motionReduced: motionReduced, animation: animation)
                }
            }.padding(14)
        }
    }

    private func grid(motionReduced: Bool, animation: Animation) -> some View {
        let windows = model.filtered
        let bounds = frames.reduce(CGRect.null) { $0.union($1) }
        // Cards sit at their justified-row frames; a stale frame list (mid-update) draws nothing.
        return ZStack(alignment: .topLeading) {
            if frames.count == windows.count {
                ForEach(Array(windows.enumerated()), id: \.element.id) { index, window in
                    card(window, index: index, selected: index == model.selected, frame: frames[index],
                         motionReduced: motionReduced, animation: animation)
                        .offset(x: frames[index].minX, y: frames[index].minY)
                }
            }
        }
        .frame(width: bounds.isNull ? 0 : bounds.maxX, height: bounds.isNull ? 0 : bounds.maxY, alignment: .topLeading)
        .padding(M.outerPadding)
    }

    // Keep the image, material and labels independent of hover and selection changes.
    private struct ThumbnailContent: View {
        let window: SwitchWindow
        let preview: NSImage?
        let frame: CGRect
        let isDark: Bool

        var body: some View {
            let thumbWidth = max(1, frame.width - M.cardInsetX)
            let thumbHeight = max(1, frame.height - M.cardExtraHeight)
            VStack(alignment: .leading, spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(isDark ? Color.black.opacity(0.2) : Color.white.opacity(0.42))
                    if let preview {
                        // The tile already has the window's proportions, so fill crops almost nothing for a normal
                        // capture, and still covers the tile when a capture comes back at a different shape (video).
                        Image(nsImage: preview).resizable().interpolation(.high).scaledToFill()
                            .frame(width: thumbWidth, height: thumbHeight)
                    } else if let icon = window.icon {
                        VStack(spacing: 8) {
                            Image(nsImage: icon).resizable().scaledToFit().frame(width: 52, height: 52)
                        }
                    }
                    if let badge = SwitcherView.badge(window) {
                        VStack { Spacer(); HStack { Spacer(); badge.padding(7) } }
                    }
                }
                .frame(width: thumbWidth, height: thumbHeight)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(alignment: .bottomLeading) {
                    Group {
                        if let icon = window.icon { Image(nsImage: icon).resizable().scaledToFit() }
                        else { Image(systemName: "app").resizable().scaledToFit().padding(5) }
                    }
                    .frame(width: 30, height: 30)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(.white.opacity(0.55), lineWidth: 1))
                    .shadow(color: .black.opacity(0.25), radius: 4, y: 2)
                    .offset(x: 8, y: 7)
                }
                .shadow(color: .black.opacity(0.08), radius: 3, y: 2)
                VStack(alignment: .leading, spacing: 1) {
                    Text(window.appName).font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.primary)
                    Text(window.title.isEmpty ? L("(Untitled)", "(Başlıksız)") : window.title)
                        .font(.system(size: 11)).foregroundColor(.secondary)
                        .truncationMode(.middle)
                }
                .lineLimit(1)
                .frame(width: max(1, thumbWidth - 4), height: M.headerHeight, alignment: .leading)
                .padding(.leading, 4)
            }
            .padding(M.cardPadding)
            .frame(width: frame.width, height: frame.height)
        }
    }

    @ViewBuilder private func card(_ window: SwitchWindow, index: Int, selected: Bool, frame: CGRect,
                                   motionReduced: Bool, animation: Animation) -> some View {
        ThumbnailContent(window: window, preview: model.previews[window.id], frame: frame, isDark: isDark)
        // Glow only on the card shape, not on its text and thumbnail.
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(Color.white.opacity(isDark ? (selected ? 0.12 : 0.06) : (selected ? 0.5 : 0.35)))
            .shadow(color: selected ? Color(nsColor: .controlAccentColor).opacity(0.32) : .clear, radius: 11, y: 3))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(selected ? Color(nsColor: .controlAccentColor) : .clear, lineWidth: 2))
        .scaleEffect(selected && !motionReduced ? 1.015 : 1)
        .animation(animation, value: selected)
        .contentShape(Rectangle())
        .onHover { inside in
            guard inside else { return }
            let now = NSEvent.mouseLocation
            // Ignore the hover that fires only because the panel opened under a stationary pointer.
            guard abs(now.x - model.openMouse.x) + abs(now.y - model.openMouse.y) > 3 else { return }
            model.touched = true
            if model.selected != index { model.selected = index }
        }
        .onTapGesture { model.onCommit?(window) }
        .modifier(cardAccessibility(window, selected: selected))
    }

    private func cardAccessibility(_ window: SwitchWindow, selected: Bool) -> CardAccessibility {
        CardAccessibility(label: window.spokenLabel, selected: selected) { model.onCommit?(window) }
    }

    /// One VoiceOver element per card or row; no visual effect.
    private struct CardAccessibility: ViewModifier {
        let label: String
        let selected: Bool
        let commit: () -> Void

        func body(content: Content) -> some View {
            content.accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(label))
                .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
                .accessibilityAction { commit() }
        }
    }

    private static func badge(_ window: SwitchWindow, compact: Bool = false) -> AnyView? {
        let label: (String, String)? = window.minimized ? ("arrow.down.right", L("Minimized", "Küçültüldü"))
            : window.hidden ? ("eye.slash", L("Hidden", "Gizli"))
            : window.otherSpace ? ("square.on.square", L("Other desktop", "Başka masaüstü")) : nil
        guard let label, Settings.shared.switcherShowBadges else { return nil }
        if compact {   // Icon style: no room for text.
            return AnyView(Image(systemName: label.0).font(.system(size: 9, weight: .semibold))
                .foregroundColor(.white).frame(width: 20, height: 16)
                .background(.black.opacity(0.68), in: Capsule()).help(label.1))
        }
        return AnyView(Label(label.1, systemImage: label.0).font(.system(size: 10, weight: .medium))
            .foregroundColor(.white).padding(.horizontal, 7).padding(.vertical, 4)
            .background(.black.opacity(0.68), in: Capsule()))
    }

    private func iconCard(_ window: SwitchWindow, index: Int, motionReduced: Bool, animation: Animation) -> some View {
        VStack(spacing: 3) {
            if let icon = window.icon { Image(nsImage: icon).resizable().scaledToFit().frame(width: 54, height: 54) }
            else { Image(systemName: "app").font(.system(size: 46)).frame(width: 54, height: 54) }
            Text(window.appName).font(.system(size: 10, weight: .semibold)).lineLimit(1)
                .frame(width: 76)
            Text(window.title).font(.system(size: 9)).foregroundColor(.secondary)
                .lineLimit(1).truncationMode(.middle).frame(width: 76)
            if let badge = Self.badge(window, compact: true) { badge }
        }
        .frame(width: 80, height: 102)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(index == model.selected ? Color.accentColor.opacity(0.18) : Color.white.opacity(isDark ? 0.06 : 0.22))
            .shadow(color: index == model.selected ? Color.accentColor.opacity(0.25) : .clear, radius: 8))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(index == model.selected ? Color.accentColor : .clear, lineWidth: 2))
        .scaleEffect(index == model.selected && !motionReduced ? 1.025 : 1)
        .animation(animation, value: index == model.selected)
        .contentShape(Rectangle()).onHover { if $0 { hover(index: index) } }
        .onTapGesture { model.onCommit?(window) }
        .modifier(cardAccessibility(window, selected: index == model.selected))
    }

    private func titleRow(_ window: SwitchWindow, index: Int, motionReduced: Bool, animation: Animation) -> some View {
        HStack(spacing: 8) {
            if let icon = window.icon { Image(nsImage: icon).resizable().scaledToFit().frame(width: 16, height: 16) }
            else { Image(systemName: "app").frame(width: 16, height: 16) }
            VStack(alignment: .leading, spacing: 1) {
                Text(window.appName).font(.system(size: 11, weight: .semibold)).lineLimit(1)
                Text(window.title).font(.system(size: 10)).foregroundColor(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 0)
            if let badge = Self.badge(window) { badge }
        }
        .font(.system(size: 12)).padding(.horizontal, 8).frame(height: 36)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
            .fill(index == model.selected ? Color.accentColor.opacity(0.18) : Color.white.opacity(isDark ? 0.04 : 0.2))
            .shadow(color: index == model.selected ? Color.accentColor.opacity(0.22) : .clear, radius: 7))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
            .strokeBorder(index == model.selected ? Color.accentColor : .clear, lineWidth: 1.5))
        .scaleEffect(index == model.selected && !motionReduced ? 1.01 : 1)
        .animation(animation, value: index == model.selected)
        .contentShape(Rectangle()).onHover { if $0 { hover(index: index) } }
        .onTapGesture { model.onCommit?(window) }
        .modifier(cardAccessibility(window, selected: index == model.selected))
    }

    private func hover(index: Int) {
        let now = NSEvent.mouseLocation
        guard abs(now.x - model.openMouse.x) + abs(now.y - model.openMouse.y) > 3 else { return }
        model.touched = true
        if model.selected != index { model.selected = index }
    }
}

extension WindowSwitcher {
#if tunluk_dev
    @MainActor static func renderDebug(to path: String) async {
        SwitcherMetrics.scale = Settings.shared.switcherSize.scale
        let windows = await Task.detached(priority: .userInitiated) { SwitchWindowCatalog.collect() }.value
        let entries = windows.enumerated().map { index, window in
            WindowSwitchLogic.Entry(id: window.id, visible: !window.minimized && window.zOrder != nil,
                                    zOrder: window.zOrder ?? index + 10000)
        }
        let ordered = WindowSwitchLogic.ordered(entries, mru: [])
        let byID = Dictionary(windows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let model = SwitcherViewModel()
        model.windows = ordered.compactMap { byID[$0] }
        model.loading = false
        model.selected = WindowSwitchLogic.initialSelection(count: model.windows.count) ?? 0
        let ids = Set(model.windows.compactMap { $0.id < 0xF0000000 ? $0.id : nil })
        model.previews = await WindowSwitcherPreviewCache.captureForRender(ids: ids)
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        let space = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 700)
        let style = Settings.shared.switcherStyle
        let layout = SwitcherMetrics.layout(windows: model.windows, in: space, style: style, search: false)
        let appearance = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) ?? .aqua
        let view = SwitcherView(model: model, frames: layout.frames, appearance: appearance,
                                style: style, renderingToImage: true)
            .frame(width: layout.size.width, height: layout.size.height)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        renderer.isOpaque = true   // debug PNG: no alpha, so viewers do not wash it out
        guard let cgImage = renderer.cgImage,
              let data = NSBitmapImageRep(cgImage: cgImage).representation(using: .png, properties: [:]) else {
            logger.error("switcher render failed")
            return
        }
        do {
            try data.write(to: URL(fileURLWithPath: path), options: .atomic)
            logger.info("switcher render written")
            print("switcher render written: \(path)")
        } catch {
            logger.error("switcher render write failed: \(error.localizedDescription)")
        }
    }
#endif
}

private struct VisualEffectBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

private final class SwitcherPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Public CGEventTap that consumes Command+Tab. The callback runs on the main run loop, only
/// decides consume/pass and dispatches the work asynchronously; no AX or window enumeration here.
private final class CommandTabTap {
    var onStep: ((Bool) -> Void)?   // backwards
    var onCancel: (() -> Void)?
    var onRelease: (() -> Void)?
    var onSearch: (() -> Void)?
    var onHealthChanged: (() -> Void)?
    private var port: CFMachPort?
    private var source: CFRunLoopSource?
    private var active = false        // a Command+Tab session started by this tap
    private var suspended = false     // pending commit must leave keys to the system
    private var swallowedTabDown = false
    private var swallowedSpaceDown = false

    var isInstalled: Bool { port.map { CFMachPortIsValid($0) && CGEvent.tapIsEnabled(tap: $0) } ?? false }

    func install() -> Bool {
        if let port {
            if CFMachPortIsValid(port) {
                if !CGEvent.tapIsEnabled(tap: port) { CGEvent.tapEnable(tap: port, enable: true) }
                if CGEvent.tapIsEnabled(tap: port) { return true }
            }
            remove()
        }
        let mask: CGEventMask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
            | (1 << CGEventType.flagsChanged.rawValue)
        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo else { return Unmanaged.passUnretained(event) }
            let owner = Unmanaged<CommandTabTap>.fromOpaque(userInfo).takeUnretainedValue()
            return owner.handle(type, event) ? nil : Unmanaged.passUnretained(event)
        }
        let candidates: [(CGEventTapLocation, String)] = [(.cghidEventTap, "hid"), (.cgSessionEventTap, "session"),
                                                          (.cgAnnotatedSessionEventTap, "annotatedSession")]
        for (location, name) in candidates {
            if let created = CGEvent.tapCreate(tap: location, place: .headInsertEventTap, options: .defaultTap,
                                               eventsOfInterest: mask, callback: callback,
                                               userInfo: Unmanaged.passUnretained(self).toOpaque()) {
                let runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, created, 0)
                CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
                CGEvent.tapEnable(tap: created, enable: true)
                port = created
                source = runLoopSource
                logger.info("switcher command-tab event tap created location=\(name)")
                if isInstalled { return true }
                remove()
            }
        }
        logger.error("switcher command-tab event tap failed (Accessibility permission missing?)")
        return false
    }

    func remove() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let port { CGEvent.tapEnable(tap: port, enable: false); CFMachPortInvalidate(port) }
        port = nil; source = nil; active = false; suspended = false; swallowedTabDown = false; swallowedSpaceDown = false
    }

    func beginSession() { suspended = false; active = true }
    func endSession() { active = false; suspended = false }
    func suspendSession() { active = false; suspended = true; swallowedTabDown = false; swallowedSpaceDown = false }

    /// Returns true when the event must be consumed.
    private func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // Recheck trust off the tap callback before attempting to re-enable it.
            DispatchQueue.main.async { [weak self] in self?.onHealthChanged?() }
            let wasActive = active
            active = false
            swallowedTabDown = false
            swallowedSpaceDown = false
            if wasActive {
                DispatchQueue.main.async { [weak self] in self?.onCancel?() }
            }
            return false
        case .keyDown:
            // While a commit is pending (`suspended`) only Esc is released to other apps;
            // Command+Tab must still reach us so macOS's own switcher never appears.
            let key = event.getIntegerValueField(.keyboardEventKeycode)
            let flags = event.flags
            if WindowSwitchLogic.isVoiceOverChord(control: flags.contains(.maskControl),
                                                  option: flags.contains(.maskAlternate)) {
                // Pass the matching key-up through even if a previous key-up was missed.
                if key == Int64(kVK_Tab) { swallowedTabDown = false }
                if key == Int64(kVK_Space) { swallowedSpaceDown = false }
                return false
            }
            if key == Int64(kVK_Tab), !flags.contains(.maskCommand) {
                swallowedTabDown = false
            }
            if key == Int64(kVK_Tab), flags.contains(.maskCommand),
               !flags.contains(.maskAlternate), !flags.contains(.maskControl) {
                active = true
                swallowedTabDown = true
                let backwards = flags.contains(.maskShift)
                DispatchQueue.main.async { [weak self] in self?.onStep?(backwards) }
                return true
            }
            if key == Int64(kVK_Escape), active, !suspended {
                active = false
                DispatchQueue.main.async { [weak self] in self?.onCancel?() }
                return true
            }
            if key == Int64(kVK_Space), active, flags.contains(.maskCommand) {
                swallowedSpaceDown = true
                DispatchQueue.main.async { [weak self] in self?.onSearch?() }
                return true
            }
            return false
        case .keyUp:
            if event.getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_Space), swallowedSpaceDown {
                swallowedSpaceDown = false
                return true
            }
            if event.getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_Tab), swallowedTabDown {
                swallowedTabDown = false
                return true
            }
            return false
        case .flagsChanged:
            if active, !event.flags.contains(.maskCommand) {
                active = false
                DispatchQueue.main.async { [weak self] in self?.onRelease?() }
            }
            return false
        default:
            return false
        }
    }
}

final class WindowSwitcher {
    /// Set when the Command+Tab preset is selected but the event tap could not be created.
    static private(set) var commandTabTapFailed = false
    static private(set) var shortcutFailure: ShortcutFailure?
    private enum FocusRecord {
        case id(CGWindowID)
        case frame(pid_t, CGRect)
    }
    private let model = SwitcherViewModel()
    private var panel: NSPanel?
    private var hostingView: NSHostingView<SwitcherView>?
    private var mainHotkeys = ShortcutRegistration<EventHotKeyRef>()
    private var temporaryHotkeys: [EventHotKeyRef] = []
    private var handler: EventHandlerRef?
    private let commandTap = CommandTabTap()
    private var globalFlags: Any?
    private var localFlags: Any?
    private var releaseTimer: Timer?
    private var pendingEscape: Any?
    private var searchKeyMonitor: Any?
    private var searchMouseMonitor: Any?
    private var searchResignObserver: Any?
    private var overlay: NSPanel?
    private var cardFrames: [CGRect] = []   // justified-row frames of the filtered windows, for arrow navigation
    private var displayObserver: NSObjectProtocol?
    private var revokeObserver: NSObjectProtocol?
    private var previewTask: Task<Void, Never>?
    private var mru: [FocusRecord] = []
    private var generation = 0 {
        didSet { genLock.lock(); mirroredGeneration = generation; genLock.unlock() }
    }
    private let genLock = NSLock()
    private var mirroredGeneration = 0   // readable from the collect queue
    private func isCurrentGeneration(_ value: Int) -> Bool {
        genLock.lock(); defer { genLock.unlock() }
        return mirroredGeneration == value
    }
    // Invalidate queued focus work without cancelling the delayed panel cleanup.
    private var activationEpoch = 0
    private func activationIsCurrent(_ request: Int, epoch: Int) -> Bool {
        genLock.lock(); defer { genLock.unlock() }
        return mirroredGeneration == request && activationEpoch == epoch
    }
    private var pending = PendingSwitch<SwitchWindow>()
    private var partialList = false
    private var openedAt: TimeInterval?   // when the panel appeared
    private var openScreen: NSScreen?
    private var primed = false
    private var isOpen = false
    private var navigationSteps = 0
    private let queue = DispatchQueue(label: "com.jk.tunluk.switcher", qos: .userInitiated)
    private let activationQueue = DispatchQueue(label: "com.jk.tunluk.switcher.activation", qos: .userInitiated)

    init() {
        NotificationCenter.default.addObserver(forName: .switcherRetryRequested, object: nil, queue: .main) { [weak self] _ in
            self?.checkCommandTapHealth()
        }
        NotificationCenter.default.addObserver(forName: .switcherSettingsChanged, object: nil, queue: .main) { [weak self] _ in
            self?.registerMainHotkeys()
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                                          object: nil, queue: nil) { [weak self] note in
            guard let self, Settings.shared.switcherEnabled, AXIsProcessTrusted(),
                  let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
            let pid = app.processIdentifier
            self.activationQueue.async {
                if let frame = SwitchWindowCatalog.focusedWindowFrame(of: pid) {
                    DispatchQueue.main.async {
                        guard Settings.shared.switcherEnabled, AXIsProcessTrusted() else { return }
                        self.record(.frame(pid, frame))
                    }
                }
            }
        }
        commandTap.onStep = { [weak self] backwards in self?.handleHotkey(backwards ? 2 : 1) }
        commandTap.onCancel = { [weak self] in self?.handleHotkey(4) }
        commandTap.onRelease = { [weak self] in if self?.model.searchMode == false { self?.close(commit: true) } }
        commandTap.onSearch = { [weak self] in self?.enterSearch() }
        commandTap.onHealthChanged = { [weak self] in self?.checkCommandTapHealth() }
        model.onSelectionChanged = { [weak self] in self?.scheduleOverlay() }
        model.onQueryChanged = { [weak self] in self?.queryChanged(previousQuery: $0) }
        displayObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.genLock.lock()
            self.activationEpoch &+= 1
            self.genLock.unlock()
            self.close(commit: false)
        }
        revokeObserver = NotificationCenter.default.addObserver(forName: Notification.Name("TunlukPreviewRevoked"),
                                                                  object: nil, queue: .main) { [weak self] _ in
            self?.hideOverlay()
            self?.model.previews = [:]
        }
        model.onCommit = { [weak self] window in
            guard let self, let index = self.model.filtered.firstIndex(where: {
                $0.pid == window.pid && $0.id == window.id
            }) else { return }
            self.model.selected = index
            self.close(commit: true, explicitChoice: true)
        }
        // Accessibility may be granted later; retry the tap when Tunluk becomes active (e.g. Settings).
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.checkCommandTapHealth()
        }
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.checkCommandTapHealth()
            }
        }
        DistributedNotificationCenter.default().addObserver(forName: Notification.Name("com.apple.screenIsUnlocked"),
                                                             object: nil, queue: .main) { [weak self] _ in
            self?.checkCommandTapHealth()
        }
        registerMainHotkeys()
    }

    deinit {
        if let displayObserver { NotificationCenter.default.removeObserver(displayObserver) }
        if let revokeObserver { NotificationCenter.default.removeObserver(revokeObserver) }
        close(commit: false)
        commandTap.remove()
        mainHotkeys.clear { UnregisterEventHotKey($0) }
        if let handler { RemoveEventHandler(handler) }
    }

    private func ensureHandler() -> Bool {
        if handler != nil { return true }
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let callback: EventHandlerUPP = { _, event, userData in
            guard let event, let userData else { return OSStatus(eventNotHandledErr) }
            let owner = Unmanaged<WindowSwitcher>.fromOpaque(userData).takeUnretainedValue()
            var id = EventHotKeyID()
            let status = GetEventParameter(event, UInt32(kEventParamDirectObject), UInt32(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard status == noErr else { return status }
            guard id.signature == 0x53465753 else { return OSStatus(eventNotHandledErr) }
            if Thread.isMainThread { owner.handleHotkey(id.id) }
            else { DispatchQueue.main.async { owner.handleHotkey(id.id) } }
            return noErr
        }
        var installed: EventHandlerRef?
        let status = InstallEventHandler(GetApplicationEventTarget(), callback, 1, &type,
                                         Unmanaged.passUnretained(self).toOpaque(), &installed)
        guard status == noErr, let installed else {
            logger.error("switcher hotkey handler failed: \(status)")
            return false
        }
        handler = installed
        return true
    }

    private func registerMainHotkeys() {
        mainHotkeys.clear { UnregisterEventHotKey($0) }
        guard Settings.shared.switcherEnabled else {
            commandTap.remove()
            setShortcutStatus(tapFailed: false, failure: nil)
            close(commit: false)
            return
        }
        retryShortcut()
    }

    func checkCommandTapHealth() {
        guard Settings.shared.switcherEnabled,
              Settings.shared.switcherShortcut.usesEventTap || Self.shortcutFailure != nil else { return }
        retryShortcut()
    }

    private func retryShortcut() {
        let shortcut = Settings.shared.switcherShortcut
        let mayInstallTap = shortcut.usesEventTap && Permissions.isTrusted
        if !mayInstallTap { commandTap.remove() }
        primeWindowMemory()
        if mayInstallTap, commandTap.install() {
            mainHotkeys.clear { UnregisterEventHotKey($0) }
            setShortcutStatus(tapFailed: false, failure: nil)
            return
        }
        let modifiers = shortcut.carbonModifiers
        let ready = ensureHandler()
        let failure = mainHotkeys.retry(handlerReady: ready) { backwards in
            Self.registerKey(key: UInt32(kVK_Tab), modifiers: backwards ? modifiers | UInt32(shiftKey) : modifiers,
                             id: backwards ? 2 : 1)
        }
        setShortcutStatus(tapFailed: shortcut.usesEventTap, failure: failure)
    }

    /// The fast list cannot tell empty helper windows from real ones until one full scan
    /// has run. Do that once, off the main and switcher queues.
    private func primeWindowMemory() {
        guard !primed, Permissions.isTrusted else { return }
        primed = true
        DispatchQueue.global(qos: .userInitiated).async {
            _ = SwitchWindowCatalog.collect()
        }
    }

    private func setShortcutStatus(tapFailed: Bool, failure: ShortcutFailure?) {
        guard Self.commandTabTapFailed != tapFailed || Self.shortcutFailure != failure else { return }
        Self.commandTabTapFailed = tapFailed
        Self.shortcutFailure = failure
        NotificationCenter.default.post(name: .switcherTapStatusChanged, object: nil)
    }

    private static func registerKey(key: UInt32, modifiers: UInt32, id: UInt32) -> EventHotKeyRef? {
        var ref: EventHotKeyRef?
        let hotkeyID = EventHotKeyID(signature: OSType(0x53465753), id: id)
        let status = RegisterEventHotKey(key, modifiers, hotkeyID, GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else {
            logger.error("switcher hotkey registration failed: \(status)")
            return nil
        }
        return ref
    }

    private func registerTemporary(key: UInt32, modifiers: UInt32, id: UInt32) {
        if let ref = Self.registerKey(key: key, modifiers: modifiers, id: id) { temporaryHotkeys.append(ref) }
    }

    private func handleHotkey(_ id: UInt32) {
        if id == 5 { enterSearch(); return }
        if id == 3 || id == 4 { close(commit: false); return }
        guard Settings.shared.switcherEnabled else { return }
        if pending.isWaiting { close(commit: false); open(backwards: id == 2); return }
        if !isOpen { open(backwards: id == 2); return }
        navigationSteps += id == 2 ? -1 : 1
        model.touched = true
        if let next = WindowSwitchLogic.step(model.selected, count: model.filtered.count, backwards: id == 2) {
            model.selected = next
            announceSelection()
        }
    }

    private func announceSelection() {
        guard model.filtered.indices.contains(model.selected) else { return }
        announceForVoiceOver(model.filtered[model.selected].spokenLabel)
    }

    private var needsPreviews: Bool {
        Settings.shared.switcherStyle == .thumbnails || Settings.shared.switcherPreviewSelected
    }

    private func open(backwards: Bool) {
        SwitcherMetrics.scale = Settings.shared.switcherSize.scale
        isOpen = true
        commandTap.beginSession()
        model.openMouse = NSEvent.mouseLocation
        pending = .init()
        navigationSteps = 0
        model.touched = false
        openedAt = nil
        openScreen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) }
        generation += 1
        let currentGeneration = generation
        model.loading = true
        model.windows = []
        model.previews = [:]
        model.selected = 0
        model.searchMode = false
        model.query = ""
        let history = mru
        let visible = SwitchWindowCatalog.visibleOnly()
        let visibleEntries = visible.map { WindowSwitchLogic.Entry(id: $0.id, visible: true, zOrder: $0.zOrder) }
        let visibleLookup = Dictionary(visible.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let visibleIDs = WindowSwitchLogic.ordered(visibleEntries, mru: resolve(history, in: visible, byID: visibleLookup))
        let provisional = visibleIDs.compactMap { visibleLookup[$0] }
        // Show confirmed cards immediately. If none are ready the panel already
        // has a loading state; neither search nor a timeout may expose helpers.
        model.windows = WindowCardFilter.confirmed(provisional, undecided: \.undecided)
        partialList = model.windows.count != provisional.count
        model.selected = WindowSwitchLogic.initialSelection(count: model.windows.count, backwards: backwards) ?? 0
        // Join revocation handling now. Images arrive only after collection.
        if needsPreviews { WindowSwitcherPreviewCache.shared.beginSession() }
        showPanel()
        let modifiers = Settings.shared.switcherShortcut.carbonModifiers
        // The event tap already handles Esc and Space during the session.
        if !commandTap.isInstalled {
            registerTemporary(key: UInt32(kVK_Escape), modifiers: modifiers, id: 3)
            registerTemporary(key: UInt32(kVK_Escape), modifiers: modifiers | UInt32(shiftKey), id: 3)
            registerTemporary(key: UInt32(kVK_Escape), modifiers: 0, id: 4)
            registerTemporary(key: UInt32(kVK_Space), modifiers: modifiers, id: 5)
        }
        globalFlags = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            self?.checkRelease(event.modifierFlags)
        }
        localFlags = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            self?.checkRelease(event.modifierFlags)
            return event
        }
        releaseTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            self?.checkRelease(NSEvent.modifierFlags)
        }
        queue.async { [weak self] in
            // Rapid open/close cycles must not pile up stale enumerations behind a slow app.
            guard let self, self.isCurrentGeneration(currentGeneration) else { return }
            let found = SwitchWindowCatalog.collect()
            let entries = found.enumerated().map { index, w in
                WindowSwitchLogic.Entry(id: w.id, visible: !w.minimized && w.zOrder != nil, zOrder: w.zOrder ?? index + 10000)
            }
            let byID = Dictionary(found.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let orderedIDs = WindowSwitchLogic.ordered(entries, mru: self.resolve(history, in: found, byID: byID))
            let sorted = orderedIDs.compactMap { byID[$0] }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == currentGeneration else { return }
                let previous = self.model.filtered
                self.model.windows = sorted
                if self.model.searchMode {
                    self.model.preserveSelection(from: previous, catalogChanged: true)
                } else {
                    // A waiting release already saved its visible choice. If the panel
                    // was hidden before the fade ended, use the full list's default.
                    let key = { (w: SwitchWindow) in WindowIdentity.Key(pid: w.pid, id: w.id, frame: w.frame) }
                    self.model.selected = WindowIdentity.selection(
                        old: previous.map(key), selected: self.model.selected, new: sorted.map(key),
                        keep: !self.pending.isWaiting && WindowIdentity.keepsHighlight(
                            cards: previous.count, touched: self.model.touched,
                            elapsed: self.openedAt.map { ProcessInfo.processInfo.systemUptime - $0 }),
                        steps: self.navigationSteps, backwards: backwards)
                }
                self.model.loading = false
                if !self.pending.isWaiting { self.announceSelection() }
                self.scheduleOverlay()
                self.resizePanel()
                if self.needsPreviews {
                    let ids = Set(sorted.compactMap { $0.id < 0xF0000000 ? $0.id : nil })
                    WindowSwitcherPreviewCache.shared.refresh(ids: ids) { [weak self] id, image in
                        guard let self, self.generation == currentGeneration else { return }
                        self.model.previews[id] = image
                        guard image != nil else { return }
                        if self.model.filtered.indices.contains(self.model.selected),
                           self.model.filtered[self.model.selected].id == id { self.scheduleOverlay() }
                    }
                }
                if self.pending.isWaiting { self.close(commit: true) }   // loading is false now
            }
        }
    }

    private func showPanel() {
        openedAt = ProcessInfo.processInfo.systemUptime
        model.presented = false
        let (frame, view) = panelLayout()
        let panel = SwitcherPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        if let hostingView { hostingView.rootView = view }
        else { hostingView = NSHostingView(rootView: view) }
        panel.contentView = hostingView
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        self.panel = panel
        // Next runloop turn: the content has its final size by then.
        DispatchQueue.main.async { [weak self, weak panel] in
            guard let self, let panel, self.panel === panel, self.isOpen, !self.pending.isWaiting else { return }
            withAnimation(.spring(response: 0.22, dampingFraction: 0.78)) { self.model.presented = true }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.15
                panel.animator().alphaValue = 1
            }, completionHandler: { panel.invalidateShadow() })
        }
    }

    /// Fades the panel away without delaying the activation of the chosen window.
    private func dismiss(_ panel: NSPanel?) {
        guard let panel, panel.isVisible else { panel?.orderOut(nil); return }
        if panel.isKeyWindow { panel.orderOut(nil); return }   // search mode: don't swallow the next keystrokes
        panel.ignoresMouseEvents = true
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.12
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
        }, completionHandler: { panel.orderOut(nil) })
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { panel.orderOut(nil) }   // if the completion is lost
    }

    private func panelLayout() -> (NSRect, SwitcherView) {
        typealias M = SwitcherMetrics
        let screen = openScreen ?? NSScreen.main
        let space = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 700)
        let style = Settings.shared.switcherStyle
        let layout = M.layout(windows: model.filtered, in: space, style: style, search: model.searchMode)
        cardFrames = layout.frames
        let appearance = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) ?? .aqua
        let frame = NSRect(x: space.midX - layout.size.width / 2, y: space.midY - layout.size.height / 2,
                           width: layout.size.width, height: layout.size.height)
        return (frame, SwitcherView(model: model, frames: layout.frames, appearance: appearance, style: style))
    }

    private func resizePanel() {
        guard let panel else { return }
        let (frame, view) = panelLayout()
        if hostingView?.rootView.frames != view.frames || hostingView?.rootView.style != view.style ||
            hostingView?.rootView.appearance != view.appearance {
            hostingView?.rootView = view
        }
        if panel.frame != frame { panel.setFrame(frame, display: true) }
    }

    private func enterSearch() {
        guard isOpen, !model.searchMode else { return }
        model.searchMode = true
        model.selected = WindowSwitchLogic.clampedSelection(model.selected, count: model.filtered.count) ?? 0
        resizePanel()
        temporaryHotkeys.forEach { UnregisterEventHotKey($0) }
        temporaryHotkeys.removeAll()
        commandTap.endSession() // Esc now belongs to the search panel.
        guard let panel else { return }
        panel.makeKeyAndOrderFront(nil)
        searchResignObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification,
                                                                      object: panel, queue: .main) { [weak self] _ in
            if self?.model.searchMode == true { self?.close(commit: false) }
        }
        searchMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
            if self?.model.searchMode == true { self?.close(commit: false) }
        }
        searchKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isOpen, self.model.searchMode, event.window === self.panel,
                  self.panel?.isKeyWindow == true else { return event }
            let modifiers = event.modifierFlags
            if WindowSwitchLogic.isVoiceOverChord(control: modifiers.contains(.control),
                                                  option: modifiers.contains(.option)) { return event }
            let key = Int(event.keyCode)
            if let editor = self.panel?.firstResponder as? NSTextView,
               editor.hasMarkedText() || key == kVK_LeftArrow || key == kVK_RightArrow { return event }
            if self.model.selected < 0, !self.model.filtered.isEmpty,
               [kVK_Tab, kVK_UpArrow, kVK_DownArrow].contains(key) {
                self.model.selected = 0
                self.announceSelection()
                return nil
            }
            if key == kVK_Escape { self.close(commit: false); return nil }
            if key == kVK_Return || key == kVK_ANSI_KeypadEnter { self.close(commit: true); return nil }
            if key == kVK_UpArrow || key == kVK_DownArrow {
                // Rows differ in length: go to the card whose center is nearest in the adjacent row.
                if Settings.shared.switcherStyle != .thumbnails || self.cardFrames.count != self.model.filtered.count {
                    if let next = WindowSwitchLogic.step(self.model.selected, count: self.model.filtered.count, backwards: key == kVK_UpArrow) {
                        self.model.selected = next
                        self.announceSelection()
                    }
                } else if let next = PlacementAssistLayout.verticalNeighbor(frames: self.cardFrames, from: self.model.selected,
                                                                           down: key == kVK_DownArrow) {
                    self.model.selected = next
                    self.announceSelection()
                }
                return nil
            }
            let backwards = key == kVK_LeftArrow || (key == kVK_Tab && event.modifierFlags.contains(.shift))
            if backwards || key == kVK_RightArrow || key == kVK_Tab {
                if let next = WindowSwitchLogic.step(self.model.selected, count: self.model.filtered.count, backwards: backwards) {
                    self.model.selected = next
                    self.announceSelection()
                }
                return nil
            }
            return event
        }
    }

    private func queryChanged(previousQuery: String) {
        guard model.searchMode else { return }
        model.preserveSelection(from: model.results(for: previousQuery), catalogChanged: false)
        resizePanel()
        scheduleOverlay()
    }

    private func hideOverlay() {
        previewTask?.cancel(); previewTask = nil
        WindowSwitcherPreviewCache.shared.overlay = nil
        overlay?.orderOut(nil); overlay = nil
    }

    private func scheduleOverlay() {
        hideOverlay()
        guard isOpen, Settings.shared.switcherPreviewSelected,
              model.filtered.indices.contains(model.selected) else { return }
        let window = model.filtered[model.selected]
        let currentGeneration = generation
        previewTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard !Task.isCancelled, let self, self.isOpen, self.generation == currentGeneration,
                  self.model.filtered.indices.contains(self.model.selected),
                  self.model.filtered[self.model.selected].id == window.id else { return }
            let captured = await WindowSwitcherPreviewCache.captureSelected(id: window.id)
            guard !Task.isCancelled, self.isOpen, self.generation == currentGeneration else { return }
            guard let image = captured, !(window.minimized && image.size == .zero) else { return }
            WindowSwitcherPreviewCache.shared.overlay = (window.id, { [weak self] in self?.hideOverlay() })
            self.showOverlay(window: window, image: image)
        }
    }

    private func showOverlay(window: SwitchWindow, image: NSImage) {
        // CG/AX frames have a global top-left origin; AppKit uses bottom-left screen coordinates.
        let primaryTop = NSScreen.screens.first?.frame.maxY ?? 0
        let frame = NSRect(x: window.frame.minX, y: primaryTop - window.frame.maxY,
                           width: window.frame.width, height: window.frame.height)
        guard NSScreen.screens.contains(where: { $0.frame.intersects(frame) }) else { return }
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.ignoresMouseEvents = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.contentView = NSHostingView(rootView:
            Image(nsImage: image).resizable().scaledToFill().frame(width: frame.width, height: frame.height)
                .clipped()
                .overlay(Rectangle().strokeBorder(Color.accentColor, lineWidth: 2))
                .overlay(alignment: .top) {
                    Text(L("Preview", "Önizleme")).font(.system(size: 11, weight: .medium))
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(.black.opacity(0.7), in: Capsule()).foregroundColor(.white)
                        .padding(.top, 5)
                })
        panel.orderFrontRegardless()
        overlay = panel
    }

    private func checkRelease(_ flags: NSEvent.ModifierFlags) {
        guard isOpen, !model.searchMode else { return }
        let needed = Settings.shared.switcherShortcut.flags
        if flags.intersection(needed) != needed { close(commit: true) }
    }

    private func hideAndStopInput() {
        hideOverlay()
        stopInput()   // first: orderOut resigns key synchronously and must not trigger a cancel
        dismiss(panel)
    }

    private func stopInput() {
        if let pendingEscape { NSEvent.removeMonitor(pendingEscape); self.pendingEscape = nil }
        if let searchKeyMonitor { NSEvent.removeMonitor(searchKeyMonitor); self.searchKeyMonitor = nil }
        if let searchMouseMonitor { NSEvent.removeMonitor(searchMouseMonitor); self.searchMouseMonitor = nil }
        if let searchResignObserver { NotificationCenter.default.removeObserver(searchResignObserver); self.searchResignObserver = nil }
        temporaryHotkeys.forEach { UnregisterEventHotKey($0) }
        temporaryHotkeys.removeAll()
        if let globalFlags { NSEvent.removeMonitor(globalFlags); self.globalFlags = nil }
        if let localFlags { NSEvent.removeMonitor(localFlags); self.localFlags = nil }
        releaseTimer?.invalidate(); releaseTimer = nil
    }

    private func close(commit: Bool, force: Bool = false, explicitChoice: Bool = false) {
        guard isOpen else { return }
        let highlighted = model.filtered.indices.contains(model.selected) ? model.filtered[model.selected] : nil
        if commit && model.searchMode && !pending.isWaiting && highlighted == nil { return }
        // Only the full list identifies windows reliably: a quick release waits for it
        // (a few ms). `force` is the fallback; activation then refuses ambiguous targets.
        if commit && model.loading && !force {
            let shown = WindowCardFilter.canChoosePartial(partial: partialList, searching: model.searchMode,
                cards: model.filtered.count, touched: model.touched,
                elapsed: openedAt.map { ProcessInfo.processInfo.systemUptime - $0 })
            guard pending.wait(highlighted: highlighted, cards: model.filtered.count,
                               searching: model.searchMode, shown: shown, explicitChoice: explicitChoice) else { return }
            commandTap.suspendSession()
            hideAndStopInput()
            // Passive: Esc still reaches the front app and also cancels the waiting commit.
            pendingEscape = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard !WindowSwitchLogic.isVoiceOverChord(control: event.modifierFlags.contains(.control),
                                                         option: event.modifierFlags.contains(.option)) else { return }
                if self?.pending.isCancelKey(Int(event.keyCode)) == true { self?.close(commit: false) }
            }
            let currentGeneration = generation
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
                guard let self, self.generation == currentGeneration, self.pending.isWaiting else { return }
                let now = self.model.filtered.indices.contains(self.model.selected)
                    ? self.model.filtered[self.model.selected] : nil
                self.close(commit: self.pending.commits(highlighted: shown ? now : nil), force: true)
            }
            return
        }
        let chosen = pending.card(full: model.windows, highlighted: highlighted) { $0.pid == $1.pid && $0.id == $1.id }
        isOpen = false
        hideOverlay()
        commandTap.endSession()
        pending = .init()
        generation += 1
        WindowSwitcherPreviewCache.shared.endSession()
        model.previews = [:]
        stopInput()
        // Start activating before the panel goes away, so the AX work does not wait for it
        // and the chosen window appears as the panel disappears (no gap / flash).
        if commit, let window = chosen {
            record(window.id < 0xF0000000 ? .id(window.id) : .frame(window.pid, window.frame))
            let request = generation
            let epoch = activationEpoch // written only on the main queue
            activationQueue.async { [weak self] in
                SwitchWindowCatalog.activate(window) { [weak self] in self?.activationIsCurrent(request, epoch: epoch) == true }
            }
        }
        dismiss(panel)
        panel = nil
        // Keep the model intact for the fade. A rapid reopen resets it in open()
        // and must never be cleared by the previous session's delayed cleanup.
        let closedGeneration = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, !self.isOpen, self.generation == closedGeneration else { return }
            self.model.searchMode = false
            self.model.query = ""
            self.model.windows = []
            self.model.previews = [:]
            self.hostingView = nil
        }
    }

    private func record(_ entry: FocusRecord) {
        switch entry {
        case .id(let id): mru.removeAll { if case .id(let value) = $0 { return value == id }; return false }
        case .frame(let pid, _): mru.removeAll { if case .frame(let value, _) = $0 { return value == pid }; return false }
        }
        mru.insert(entry, at: 0)
        if mru.count > 100 { mru.removeLast(mru.count - 100) }
    }

    private func resolve(_ history: [FocusRecord], in windows: [SwitchWindow], byID: [CGWindowID: SwitchWindow]) -> [CGWindowID] {
        var seen = Set<CGWindowID>()
        var result: [CGWindowID] = []
        for item in history {
            let id: CGWindowID?
            switch item {
            case .id(let value): id = byID[value]?.id
            case .frame(let pid, let frame):
                // Strict comparison preserves the first match on ties and the 60-point cutoff.
                var closest: CGWindowID?
                var bestDistance: CGFloat = 60
                for window in windows where window.pid == pid {
                    let distance = abs(window.frame.minX - frame.minX) + abs(window.frame.minY - frame.minY)
                        + abs(window.frame.width - frame.width) + abs(window.frame.height - frame.height)
                    if distance < bestDistance {
                        bestDistance = distance
                        closest = window.id
                    }
                }
                id = closest
            }
            if let id, seen.insert(id).inserted { result.append(id) }
        }
        return result
    }
}
