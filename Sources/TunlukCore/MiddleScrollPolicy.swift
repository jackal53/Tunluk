import Foundation
import CoreGraphics

/// Pure decisions for where middle-button scrolling may run. System lookups (frontmost app, Info.plist, accessibility) stay in the app target.
public enum MiddleScrollPolicy {
    public enum Verdict: Equatable { case allow, deny }

    /// Bundle ids (matched as case-insensitive prefixes) of games, 3D and design apps where the middle button means something else.
    public static let denyPrefixes: [String] = [
        "org.blenderfoundation.blender", "com.figma.desktop",
        "com.adobe.photoshop", "com.adobe.illustrator", "com.adobe.premierepro", "com.adobe.aftereffects",
        "com.adobe.indesign", "com.adobe.animate", "com.adobe.audition",
        "com.autodesk.maya", "com.autodesk.mas.fusion360", "com.autodesk.fusion", "com.autodesk.autocad",
        "com.maxon.", "com.pixologic.", "com.sidefx.", "com.unity3d.", "com.unity.", "com.epicgames.",
        "org.godotengine.", "com.valvesoftware.steam", "com.mcneel.", "com.sketchup.", "com.bohemiancoding.sketch",
        "com.seriflabs.", "com.canva.affinity", "org.krita.", "com.pixelmatorteam.",
        "com.blackmagic-design.davinciresolve", "com.apple.finalcut", "com.apple.motionapp",
    ]

    public static func isDeniedBundle(_ id: String) -> Bool {
        let lower = id.lowercased()
        return denyPrefixes.contains { lower.hasPrefix($0) }
    }

    /// `LSApplicationCategoryType`: games (and every `*-games` subcategory), graphics and design, video.
    public static func isDeniedCategory(_ category: String?) -> Bool {
        guard let c = category?.lowercased() else { return false }
        return c == "public.app-category.games" || c.hasSuffix("-games")
            || c == "public.app-category.graphics-design" || c == "public.app-category.video"
    }

    /// A window that fills the whole display is a game or a full-screen canvas.
    public static func coversDisplay(window: CGRect, display: CGRect, tolerance: CGFloat = 1) -> Bool {
        guard display.width > 0, display.height > 0 else { return false }
        return window.minX <= display.minX + tolerance && window.minY <= display.minY + tolerance
            && window.maxX >= display.maxX - tolerance && window.maxY >= display.maxY - tolerance
    }

    /// User lists come first: "never" beats "always". nil means no opinion.
    public static func userVerdict(bundleID: String, always: [String], never: [String]) -> Verdict? {
        if never.contains(bundleID) { return .deny }
        if always.contains(bundleID) { return .allow }
        return nil
    }

    /// Built-in deny layer, cached per bundle id by the caller. `fullScreen` is ignored for browsers (native full screen).
    public static func isHardDenied(bundleID: String, category: String?, coversDisplay fullScreen: Bool, isBrowser: Bool) -> Bool {
        isDeniedBundle(bundleID) || isDeniedCategory(category) || (fullScreen && !isBrowser)
    }

    // MARK: Accessibility veto (negative only)

    public struct AXNode: Equatable {
        public var role: String
        public var subrole: String
        /// True for the browser's built-in PDF viewer page (see MiddleScrollController).
        public var pdfViewer: Bool
        public init(role: String, subrole: String = "", pdfViewer: Bool = false) {
            self.role = role; self.subrole = subrole; self.pdfViewer = pdfViewer
        }
    }

    static let scrollableRoles: Set<String> = ["AXScrollArea", "AXWebArea", "AXTextArea"]
    static let controlRoles: Set<String> = ["AXButton", "AXSlider", "AXPopUpButton", "AXMenuButton", "AXCheckBox",
                                            "AXRadioButton", "AXToolbar", "AXMenuBar", "AXMenuBarItem", "AXTabGroup", "AXSegmentedControl"]
    static let chromeRoles: Set<String> = ["AXToolbar", "AXMenuBar", "AXTabGroup"]
    static let canvasRoles: Set<String> = ["AXGroup", "AXUnknown"]

    /// `chain` runs from the element under the pointer up through its parents (at most 10).
    /// `complete` is true when the walk reached the top (an AXWindow/AXApplication), so a missing scroll area is meaningful.
    /// Only a clear non-scrollable hit denies; everything else allows.
    /// A built-in PDF viewer (Brave) has its own scrolling and zoom, so middle-button scrolling stays off over it.
    public static func axVerdict(chain: [AXNode], complete: Bool) -> Verdict {
        guard let hit = chain.first else { return .allow }
        if chain.contains(where: { $0.pdfViewer }) { return .deny }
        if chain.contains(where: { scrollableRoles.contains($0.role) }) { return .allow }
        if controlRoles.contains(hit.role) || hit.subrole == "AXTabButton" { return .deny }
        if chain.contains(where: { chromeRoles.contains($0.role) }) { return .deny }
        if complete && canvasRoles.contains(hit.role) && chain.allSatisfy({ canvasRoles.contains($0.role) || $0.role == "AXWindow" || $0.role == "AXSplitGroup" || $0.role == "AXApplication" }) {
            return .deny
        }
        return .allow
    }
}
