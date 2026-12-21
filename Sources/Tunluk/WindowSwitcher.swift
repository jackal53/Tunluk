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
    static let switcherSettingsChanged = Notification.Name("tunlukSwitcherSettingsChanged")
    static let switcherTapStatusChanged = Notification.Name("tunlukSwitcherTapStatusChanged")
}

private final class SwitcherViewModel: ObservableObject {
    @Published var windows: [SwitchWindow] = []
    @Published var selected = 0 { didSet { if oldValue != selected { onSelectionChanged?() } } }
    @Published var previews: [CGWindowID: NSImage] = [:]
    @Published var loading = true
    @Published var searchMode = false
    /// False only for the instant before the panel springs in.
    @Published var presented = true
    @Published var query = "" { didSet { onQueryChanged?() } }
    var openMouse = NSPoint.zero
    var onCommit: ((Int) -> Void)?
    var onSelectionChanged: (() -> Void)?
    var onQueryChanged: (() -> Void)?
    var filtered: [SwitchWindow] {
        guard searchMode else { return windows }
        let indices = WindowSwitchLogic.filteredIndices(windows.map { ($0.title, $0.appName) }, query: query)
        return indices.map { windows[$0] }
    }
}

private enum SwitcherMetrics {
    static var scale: CGFloat = SwitcherSize.medium.scale
    /// Target (maximum) thumbnail height; the size setting scales it. Rows shrink below it to fit the panel.
    static var thumbHeight: CGFloat { (144 * scale).rounded() }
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
    private var selectionAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.22, dampingFraction: 0.8)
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
            if model.windows.isEmpty {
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
        switch style {
        case .thumbnails: grid
        case .icons:
            HStack(spacing: 8) {
                ForEach(Array(model.filtered.enumerated()), id: \.element.id) { index, window in
                    iconCard(window, index: index)
                }
            }.padding(14)
        case .titles:
            VStack(spacing: 2) {
                ForEach(Array(model.filtered.enumerated()), id: \.element.id) { index, window in
                    titleRow(window, index: index)
                }
            }.padding(14)
        }
    }

    private var grid: some View {
        let windows = model.filtered
        let bounds = frames.reduce(CGRect.null) { $0.union($1) }
        // Cards sit at their justified-row frames; a stale frame list (mid-update) draws nothing.
        return ZStack(alignment: .topLeading) {
            if frames.count == windows.count {
                ForEach(Array(windows.enumerated()), id: \.element.id) { index, window in
                    card(window, index: index, selected: index == model.selected, frame: frames[index])
                        .offset(x: frames[index].minX, y: frames[index].minY)
                }
            }
        }
        .frame(width: bounds.isNull ? 0 : bounds.maxX, height: bounds.isNull ? 0 : bounds.maxY, alignment: .topLeading)
        .padding(M.outerPadding)
    }

    @ViewBuilder private func card(_ window: SwitchWindow, index: Int, selected: Bool, frame: CGRect) -> some View {
        let thumbWidth = max(1, frame.width - M.cardInsetX)
        let thumbHeight = max(1, frame.height - M.cardExtraHeight)
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isDark ? Color.black.opacity(0.2) : Color.white.opacity(0.42))
                if let preview = model.previews[window.id] {
                    // The tile already has the window's proportions, so fill crops almost nothing for a normal
                    // capture, and still covers the tile when a capture comes back at a different shape (video).
                    Image(nsImage: preview).resizable().interpolation(.high).scaledToFill()
                        .frame(width: thumbWidth, height: thumbHeight)
                } else if let icon = window.icon {
                    VStack(spacing: 8) {
                        Image(nsImage: icon).resizable().scaledToFit().frame(width: 52, height: 52)
                    }
                }
                if let badge = badge(window) {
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
        // Glow only on the card shape, not on its text and thumbnail.
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(Color.white.opacity(isDark ? (selected ? 0.12 : 0.06) : (selected ? 0.5 : 0.35)))
            .shadow(color: selected ? Color(nsColor: .controlAccentColor).opacity(0.32) : .clear, radius: 11, y: 3))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(selected ? Color(nsColor: .controlAccentColor) : .clear, lineWidth: 2))
        .scaleEffect(selected && !reduceMotion ? 1.015 : 1)
        .animation(selectionAnimation, value: selected)
        .contentShape(Rectangle())
        .onHover { inside in
            guard inside else { return }
            let now = NSEvent.mouseLocation
            // Ignore the hover that fires only because the panel opened under a stationary pointer.
            guard abs(now.x - model.openMouse.x) + abs(now.y - model.openMouse.y) > 3 else { return }
            if model.selected != index { model.selected = index }
        }
        .onTapGesture { model.onCommit?(index) }
    }

    private func badge(_ window: SwitchWindow, compact: Bool = false) -> AnyView? {
        let label: (String, String)? = window.minimized ? ("arrow.down.right", L("Minimized", "Küçültüldü"))
            : window.hidden ? ("eye.slash", L("Hidden", "Gizli"))
            : window.otherSpace ? ("square.on.square", L("Other desktop", "Başka masaüstü")) : nil
        guard Settings.shared.switcherShowBadges, let label else { return nil }
        if compact {   // Icon style: no room for text.
            return AnyView(Image(systemName: label.0).font(.system(size: 9, weight: .semibold))
                .foregroundColor(.white).frame(width: 20, height: 16)
                .background(.black.opacity(0.68), in: Capsule()).help(label.1))
        }
        return AnyView(Label(label.1, systemImage: label.0).font(.system(size: 10, weight: .medium))
            .foregroundColor(.white).padding(.horizontal, 7).padding(.vertical, 4)
            .background(.black.opacity(0.68), in: Capsule()))
    }

    private func iconCard(_ window: SwitchWindow, index: Int) -> some View {
        VStack(spacing: 3) {
            if let icon = window.icon { Image(nsImage: icon).resizable().scaledToFit().frame(width: 54, height: 54) }
            else { Image(systemName: "app").font(.system(size: 46)).frame(width: 54, height: 54) }
            Text(window.appName).font(.system(size: 10, weight: .semibold)).lineLimit(1)
                .frame(width: 76)
            Text(window.title).font(.system(size: 9)).foregroundColor(.secondary)
                .lineLimit(1).truncationMode(.middle).frame(width: 76)
            if let badge = badge(window, compact: true) { badge }
        }
        .frame(width: 80, height: 102)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(index == model.selected ? Color.accentColor.opacity(0.18) : Color.white.opacity(isDark ? 0.06 : 0.22))
            .shadow(color: index == model.selected ? Color.accentColor.opacity(0.25) : .clear, radius: 8))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(index == model.selected ? Color.accentColor : .clear, lineWidth: 2))
        .scaleEffect(index == model.selected && !reduceMotion ? 1.025 : 1)
        .animation(selectionAnimation, value: model.selected)
        .contentShape(Rectangle()).onHover { if $0 { hover(index: index) } }
        .onTapGesture { model.onCommit?(index) }
    }

    private func titleRow(_ window: SwitchWindow, index: Int) -> some View {
        HStack(spacing: 8) {
            if let icon = window.icon { Image(nsImage: icon).resizable().scaledToFit().frame(width: 16, height: 16) }
            else { Image(systemName: "app").frame(width: 16, height: 16) }
            VStack(alignment: .leading, spacing: 1) {
                Text(window.appName).font(.system(size: 11, weight: .semibold)).lineLimit(1)
                Text(window.title).font(.system(size: 10)).foregroundColor(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 0)
            if let badge = badge(window) { badge }
        }
        .font(.system(size: 12)).padding(.horizontal, 8).frame(height: 36)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
            .fill(index == model.selected ? Color.accentColor.opacity(0.18) : Color.white.opacity(isDark ? 0.04 : 0.2))
            .shadow(color: index == model.selected ? Color.accentColor.opacity(0.22) : .clear, radius: 7))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
            .strokeBorder(index == model.selected ? Color.accentColor : .clear, lineWidth: 1.5))
        .scaleEffect(index == model.selected && !reduceMotion ? 1.01 : 1)
        .animation(selectionAnimation, value: model.selected)
        .contentShape(Rectangle()).onHover { if $0 { hover(index: index) } }
        .onTapGesture { model.onCommit?(index) }
    }

    private func hover(index: Int) {
        let now = NSEvent.mouseLocation
        guard abs(now.x - model.openMouse.x) + abs(now.y - model.openMouse.y) > 3 else { return }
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
            if let port { CGEvent.tapEnable(tap: port, enable: true) }
            if !isInstalled { DispatchQueue.main.async { [weak self] in self?.onHealthChanged?() } }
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
    private enum FocusRecord {
        case id(CGWindowID)
        case frame(pid_t, CGRect)
    }
    private let model = SwitcherViewModel()
    private var panel: NSPanel?
    private var hostingView: NSHostingView<SwitcherView>?
    private var mainHotkeys: [EventHotKeyRef] = []
    private var temporaryHotkeys: [EventHotKeyRef] = []
    private var handler: EventHandlerRef?
    private let commandTap = CommandTabTap()
    private var globalFlags: Any?
    private var localFlags: Any?
    private var releaseTimer: Timer?
    private var searchKeyMonitor: Any?
    private var searchMouseMonitor: Any?
    private var searchResignObserver: Any?
    private var overlay: NSPanel?
    private var cardFrames: [CGRect] = []   // justified-row frames of the filtered windows, for arrow navigation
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
    private var pendingCommit = false
    private var isOpen = false
    private var navigationSteps = 0
    private let queue = DispatchQueue(label: "com.jk.tunluk.switcher", qos: .userInitiated)
    private let activationQueue = DispatchQueue(label: "com.jk.tunluk.switcher.activation", qos: .userInitiated)

    init() {
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let callback: EventHandlerUPP = { _, event, userData in
            guard let event, let userData else { return OSStatus(eventNotHandledErr) }
            let owner = Unmanaged<WindowSwitcher>.fromOpaque(userData).takeUnretainedValue()
            var id = EventHotKeyID()
            let status = GetEventParameter(event, UInt32(kEventParamDirectObject), UInt32(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard status == noErr else { return status }
            if Thread.isMainThread { owner.handleHotkey(id.id) }
            else { DispatchQueue.main.async { owner.handleHotkey(id.id) } }
            return noErr
        }
        InstallEventHandler(GetApplicationEventTarget(), callback, 1, &type,
                            Unmanaged.passUnretained(self).toOpaque(), &handler)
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
        model.onQueryChanged = { [weak self] in self?.queryChanged() }
        model.onCommit = { [weak self] index in
            guard let self, self.model.windows.indices.contains(index) else { return }
            self.model.selected = index
            self.close(commit: true)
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
        close(commit: false)
        commandTap.remove()
        mainHotkeys.forEach { UnregisterEventHotKey($0) }
        if let handler { RemoveEventHandler(handler) }
    }

    private func registerMainHotkeys() {
        mainHotkeys.forEach { UnregisterEventHotKey($0) }
        mainHotkeys.removeAll()
        guard Settings.shared.switcherEnabled else {
            commandTap.remove(); setTapFailed(false); close(commit: false); return
        }
        let shortcut = Settings.shared.switcherShortcut
        if shortcut.usesEventTap {
            if commandTap.install() { setTapFailed(false); return }
            setTapFailed(true) // fall back to Carbon below; the system usually keeps Command+Tab
        } else {
            commandTap.remove(); setTapFailed(false)
        }
        let modifiers = shortcut.carbonModifiers
        register(key: UInt32(kVK_Tab), modifiers: modifiers, id: 1, in: &mainHotkeys)
        register(key: UInt32(kVK_Tab), modifiers: modifiers | UInt32(shiftKey), id: 2, in: &mainHotkeys)
    }

    func checkCommandTapHealth() {
        guard Settings.shared.switcherEnabled, Settings.shared.switcherShortcut.usesEventTap else { return }
        if commandTap.install() {
            mainHotkeys.forEach { UnregisterEventHotKey($0) }
            mainHotkeys.removeAll()
            setTapFailed(false)
        }
        else { registerMainHotkeys() }
    }

    private func setTapFailed(_ failed: Bool) {
        guard WindowSwitcher.commandTabTapFailed != failed else { return }
        WindowSwitcher.commandTabTapFailed = failed
        NotificationCenter.default.post(name: .switcherTapStatusChanged, object: nil)
    }

    private func register(key: UInt32, modifiers: UInt32, id: UInt32, in refs: inout [EventHotKeyRef]) {
        var ref: EventHotKeyRef?
        let hotkeyID = EventHotKeyID(signature: OSType(0x53465753), id: id)
        let status = RegisterEventHotKey(key, modifiers, hotkeyID, GetApplicationEventTarget(), 0, &ref)
        if status == noErr, let ref { refs.append(ref) }
        else { logger.error("switcher hotkey id=\(id) key=\(key) mods=\(modifiers) failed: \(status)") }
    }

    private func handleHotkey(_ id: UInt32) {
        if id == 5 { enterSearch(); return }
        if id == 3 || id == 4 { close(commit: false); return }
        guard Settings.shared.switcherEnabled else { return }
        if pendingCommit { close(commit: false); open(backwards: id == 2); return }
        if !isOpen { open(backwards: id == 2); return }
        navigationSteps += id == 2 ? -1 : 1
        if let next = WindowSwitchLogic.step(model.selected, count: model.filtered.count, backwards: id == 2) {
            model.selected = next
        }
    }

    private var needsPreviews: Bool {
        Settings.shared.switcherStyle == .thumbnails || Settings.shared.switcherPreviewSelected
    }

    private func open(backwards: Bool) {
        logger.info("switcher open backwards=\(backwards)")
        SwitcherMetrics.scale = Settings.shared.switcherSize.scale
        isOpen = true
        commandTap.beginSession()
        model.openMouse = NSEvent.mouseLocation
        pendingCommit = false
        navigationSteps = 0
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
        let visibleIDs = WindowSwitchLogic.ordered(visibleEntries, mru: resolve(history, in: visible))
        let visibleLookup = Dictionary(visible.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        model.windows = visibleIDs.compactMap { visibleLookup[$0] }
        model.selected = WindowSwitchLogic.initialSelection(count: visibleIDs.count, backwards: backwards) ?? 0
        if needsPreviews {
            for id in visibleIDs { model.previews[id] = WindowSwitcherPreviewCache.shared.image(for: id) }
        }
        showPanel()
        resizePanel()
        let modifiers = Settings.shared.switcherShortcut.carbonModifiers
        // With the event tap Esc is consumed by the tap itself; Carbon keys are the fallback.
        if !commandTap.isInstalled {
            register(key: UInt32(kVK_Escape), modifiers: modifiers, id: 3, in: &temporaryHotkeys)
            register(key: UInt32(kVK_Escape), modifiers: modifiers | UInt32(shiftKey), id: 3, in: &temporaryHotkeys)
            register(key: UInt32(kVK_Escape), modifiers: 0, id: 4, in: &temporaryHotkeys)
        }
        register(key: UInt32(kVK_Space), modifiers: modifiers, id: 5, in: &temporaryHotkeys)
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
            let orderedIDs = WindowSwitchLogic.ordered(entries, mru: self.resolve(history, in: found))
            let byID = Dictionary(found.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let sorted = orderedIDs.compactMap { byID[$0] }
            DispatchQueue.main.async {
                guard self.generation == currentGeneration else { return }
                self.model.windows = sorted
                if self.model.searchMode {
                    // The user already started searching: keep their place, do not reset it.
                    self.model.selected = WindowSwitchLogic.clampedSelection(self.model.selected, count: self.model.filtered.count) ?? 0
                } else {
                    let initial = WindowSwitchLogic.initialSelection(count: sorted.count, backwards: backwards) ?? 0
                    self.model.selected = ((initial + self.navigationSteps) % max(sorted.count, 1) + max(sorted.count, 1)) % max(sorted.count, 1)
                }
                self.model.loading = false
                self.scheduleOverlay()
                self.resizePanel()
                if self.needsPreviews {
                    let ids = Set(sorted.compactMap { $0.id < 0xF0000000 ? $0.id : nil })
                    for id in ids { self.model.previews[id] = WindowSwitcherPreviewCache.shared.image(for: id) }
                    WindowSwitcherPreviewCache.shared.refresh(ids: ids) { [weak self] id, image in
                        guard let self, self.generation == currentGeneration else { return }
                        self.model.previews[id] = image
                        if self.model.filtered.indices.contains(self.model.selected),
                           self.model.filtered[self.model.selected].id == id { self.scheduleOverlay() }
                    }
                }
                if self.pendingCommit { self.close(commit: true) }
            }
        }
    }

    private func showPanel() {
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        let frame = NSRect(x: 0, y: 0, width: 260, height: 90)
        let panel = SwitcherPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        let appearance = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) ?? .aqua
        if hostingView == nil { hostingView = NSHostingView(rootView: SwitcherView(model: model, frames: [], appearance: appearance, style: Settings.shared.switcherStyle)) }
        panel.contentView = hostingView
        panel.setFrameOrigin(NSPoint(x: (screen?.frame.midX ?? 0) - 130, y: (screen?.frame.midY ?? 0) - 45))
        model.presented = false
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        self.panel = panel
        // Next runloop turn: the content has its final size by then.
        DispatchQueue.main.async { [weak self, weak panel] in
            guard let self, let panel, self.panel === panel, self.isOpen else { return }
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

    private func resizePanel() {
        guard let panel else { return }
        typealias M = SwitcherMetrics
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        let space = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 700)
        let style = Settings.shared.switcherStyle
        let layout = M.layout(windows: model.filtered, in: space, style: style, search: model.searchMode)
        cardFrames = layout.frames
        let appearance = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) ?? .aqua
        hostingView?.rootView = SwitcherView(model: model, frames: layout.frames, appearance: appearance, style: style)
        panel.setFrame(NSRect(x: space.midX - layout.size.width / 2, y: space.midY - layout.size.height / 2,
                              width: layout.size.width, height: layout.size.height), display: true)
    }

    private func enterSearch() {
        guard isOpen, !model.searchMode else { return }
        model.searchMode = true
        model.selected = WindowSwitchLogic.clampedSelection(model.selected, count: model.filtered.count) ?? 0
        resizePanel()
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
            let key = Int(event.keyCode)
            if key == kVK_Escape { self.close(commit: false); return nil }
            if key == kVK_Return || key == kVK_ANSI_KeypadEnter { self.close(commit: true); return nil }
            if key == kVK_UpArrow || key == kVK_DownArrow {
                // Rows differ in length: go to the card whose center is nearest in the adjacent row.
                if Settings.shared.switcherStyle != .thumbnails || self.cardFrames.count != self.model.filtered.count {
                    if let next = WindowSwitchLogic.step(self.model.selected, count: self.model.filtered.count, backwards: key == kVK_UpArrow) {
                        self.model.selected = next
                    }
                } else if let next = PlacementAssistLayout.verticalNeighbor(frames: self.cardFrames, from: self.model.selected,
                                                                           down: key == kVK_DownArrow) {
                    self.model.selected = next
                }
                return nil
            }
            let backwards = key == kVK_LeftArrow || (key == kVK_Tab && event.modifierFlags.contains(.shift))
            if backwards || key == kVK_RightArrow || key == kVK_Tab {
                if let next = WindowSwitchLogic.step(self.model.selected, count: self.model.filtered.count, backwards: backwards) {
                    self.model.selected = next
                }
                return nil
            }
            return event
        }
    }

    private func queryChanged() {
        guard model.searchMode else { return }
        model.selected = WindowSwitchLogic.clampedSelection(model.selected, count: model.filtered.count) ?? 0
        resizePanel()
        scheduleOverlay()
    }

    private func hideOverlay() {
        previewTask?.cancel(); previewTask = nil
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
            let image = await WindowSwitcherPreviewCache.captureSelected(id: window.id)
                ?? WindowSwitcherPreviewCache.shared.image(for: window.id)
            guard !Task.isCancelled, let image, !(window.minimized && image.size == .zero) else { return }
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
        if let searchKeyMonitor { NSEvent.removeMonitor(searchKeyMonitor); self.searchKeyMonitor = nil }
        if let searchMouseMonitor { NSEvent.removeMonitor(searchMouseMonitor); self.searchMouseMonitor = nil }
        if let searchResignObserver { NotificationCenter.default.removeObserver(searchResignObserver); self.searchResignObserver = nil }
        temporaryHotkeys.forEach { UnregisterEventHotKey($0) }
        temporaryHotkeys.removeAll()
        if let globalFlags { NSEvent.removeMonitor(globalFlags); self.globalFlags = nil }
        if let localFlags { NSEvent.removeMonitor(localFlags); self.localFlags = nil }
        releaseTimer?.invalidate(); releaseTimer = nil
    }

    /// Thumbnails need Screen Recording. Setup does not ask for it; after the first switch the user
    /// is offered it once (later: Settings or the menu bar). Shown after the panel closes, so the
    /// Command-key session is never interrupted.
    private func askForScreenRecordingOnce() {
        let key = "screenRecordingOffered"
        guard !CGPreflightScreenCaptureAccess(), !UserDefaults.standard.bool(forKey: key) else { return }
        let currentGeneration = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard self?.generation == currentGeneration, !CGPreflightScreenCaptureAccess() else { return }
            UserDefaults.standard.set(true, forKey: key)
            let alert = NSAlert()
            alert.messageText = L("Show window thumbnails?", "Pencerelerin küçük resmini göstereyim mi?")
            alert.informativeText = L("The window switcher needs Screen Recording permission to show window thumbnails. Images stay in memory and are never saved or sent. If you decline, the switcher shows app icons.", "Pencere değiştiricide küçük resimleri göstermek için Ekran Kaydı izni gerekir. Görüntüler yalnızca bellekte tutulur, kaydedilmez ve hiçbir yere gönderilmez. İzin vermezsen uygulama simgeleri gösterilir.")
            alert.addButton(withTitle: L("Grant permission", "İzin ver"))
            alert.addButton(withTitle: L("Not now", "Şimdi değil"))
            let previous = NSWorkspace.shared.frontmostApplication
            NSApp.activate(ignoringOtherApps: true)
            if alert.runModal() == .alertFirstButtonReturn { PermissionHelper.shared.request(.screenRecording) }
            else { previous?.activate() }   // give focus back to the window just switched to
        }
    }

    private func close(commit: Bool) {
        guard isOpen else { return }
        if commit && model.loading && !model.filtered.indices.contains(model.selected) {
            pendingCommit = true
            commandTap.suspendSession()
            hideAndStopInput()
            let currentGeneration = generation
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
                guard let self, self.generation == currentGeneration, self.pendingCommit else { return }
                self.close(commit: self.model.filtered.indices.contains(self.model.selected))
            }
            return
        }
        isOpen = false
        hideOverlay()
        commandTap.endSession()
        logger.info("switcher \(commit ? "commit" : "cancel")")
        pendingCommit = false
        generation += 1
        WindowSwitcherPreviewCache.shared.endSession()
        stopInput()
        // Start activating before the panel goes away, so the AX work does not wait for it
        // and the chosen window appears as the panel disappears (no gap / flash).
        if commit, model.filtered.indices.contains(model.selected) {
            askForScreenRecordingOnce()
            let window = model.filtered[model.selected]
            logger.info("switcher activate pid=\(window.pid) minimized=\(window.minimized) count=\(self.model.windows.count)")
            record(window.id < 0xF0000000 ? .id(window.id) : .frame(window.pid, window.frame))
            activationQueue.async { SwitchWindowCatalog.activate(window) }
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

    private func resolve(_ history: [FocusRecord], in windows: [SwitchWindow]) -> [CGWindowID] {
        var result: [CGWindowID] = []
        for item in history {
            let id: CGWindowID?
            switch item {
            case .id(let value): id = windows.contains { $0.id == value } ? value : nil
            case .frame(let pid, let frame):
                id = windows.filter { $0.pid == pid }
                    .map { window in
                        (window.id, abs(window.frame.minX - frame.minX) + abs(window.frame.minY - frame.minY)
                         + abs(window.frame.width - frame.width) + abs(window.frame.height - frame.height))
                    }.min { $0.1 < $1.1 }.flatMap { $0.1 < 60 ? $0.0 : nil }
            }
            if let id, !result.contains(id) { result.append(id) }
        }
        return result
    }
}
