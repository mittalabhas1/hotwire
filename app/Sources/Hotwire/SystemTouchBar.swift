import AppKit

/// Wrappers around the private API that lets a background app put a button in
/// the Touch Bar's Control Strip (the right-hand area next to volume/brightness)
/// and open a full-width "system modal" Touch Bar from it. Pock, MTMR and
/// BetterTouchTool rely on the same calls. Everything is looked up at runtime,
/// so if Apple removes a symbol the app keeps running and that call is skipped.
enum SystemTouchBar {
    private static let dfr = dlopen("/System/Library/PrivateFrameworks/DFRFoundation.framework/DFRFoundation", RTLD_NOW)

    static var isAvailable: Bool {
        dfr != nil && classMethod(NSTouchBarItem.self, "addSystemTrayItem:") != nil
    }

    /// Show or hide our item in the Control Strip.
    static func setControlStripPresence(_ id: NSTouchBarItem.Identifier, _ visible: Bool) {
        typealias Fn = @convention(c) (CFString, Bool) -> Void
        guard let dfr, let sym = dlsym(dfr, "DFRElementSetControlStripPresenceForIdentifier") else { return }
        unsafeBitCast(sym, to: Fn.self)(id.rawValue as CFString, visible)
    }

    /// Show the "×" close box on the left of our expanded Touch Bar.
    static func showsCloseBoxWhenFrontMost(_ show: Bool) {
        typealias Fn = @convention(c) (Bool) -> Void
        guard let dfr, let sym = dlsym(dfr, "DFRSystemModalShowsCloseBoxWhenFrontMost") else { return }
        unsafeBitCast(sym, to: Fn.self)(show)
    }

    /// +[NSTouchBarItem addSystemTrayItem:]
    static func addSystemTrayItem(_ item: NSTouchBarItem) {
        typealias Fn = @convention(c) (AnyObject, Selector, NSTouchBarItem) -> Void
        guard case let (sel, imp)? = classMethod(NSTouchBarItem.self, "addSystemTrayItem:") else { return }
        unsafeBitCast(imp, to: Fn.self)(NSTouchBarItem.self as AnyObject, sel, item)
    }

    /// +[NSTouchBarItem removeSystemTrayItem:]
    static func removeSystemTrayItem(_ item: NSTouchBarItem) {
        typealias Fn = @convention(c) (AnyObject, Selector, NSTouchBarItem) -> Void
        guard case let (sel, imp)? = classMethod(NSTouchBarItem.self, "removeSystemTrayItem:") else { return }
        unsafeBitCast(imp, to: Fn.self)(NSTouchBarItem.self as AnyObject, sel, item)
    }

    /// Present `bar` full width, owned by our Control Strip item.
    static func present(_ bar: NSTouchBar, from id: NSTouchBarItem.Identifier) {
        if case let (sel, imp)? = classMethod(NSTouchBar.self, "presentSystemModalTouchBar:placement:systemTrayItemIdentifier:") {
            typealias Fn = @convention(c) (AnyObject, Selector, NSTouchBar, Int64, NSString) -> Void
            unsafeBitCast(imp, to: Fn.self)(NSTouchBar.self as AnyObject, sel, bar, 1, id.rawValue as NSString)
        } else if case let (sel, imp)? = classMethod(NSTouchBar.self, "presentSystemModalTouchBar:systemTrayItemIdentifier:") {
            typealias Fn = @convention(c) (AnyObject, Selector, NSTouchBar, NSString) -> Void
            unsafeBitCast(imp, to: Fn.self)(NSTouchBar.self as AnyObject, sel, bar, id.rawValue as NSString)
        }
    }

    /// Collapse the expanded bar back to the normal Touch Bar.
    static func minimize(_ bar: NSTouchBar) {
        typealias Fn = @convention(c) (AnyObject, Selector, NSTouchBar) -> Void
        if case let (sel, imp)? = classMethod(NSTouchBar.self, "minimizeSystemModalTouchBar:") {
            unsafeBitCast(imp, to: Fn.self)(NSTouchBar.self as AnyObject, sel, bar)
        } else if case let (sel, imp)? = classMethod(NSTouchBar.self, "dismissSystemModalTouchBar:") {
            unsafeBitCast(imp, to: Fn.self)(NSTouchBar.self as AnyObject, sel, bar)
        }
    }

    private static func classMethod(_ cls: AnyClass, _ name: String) -> (Selector, IMP)? {
        let sel = NSSelectorFromString(name)
        guard let m = class_getClassMethod(cls, sel) else { return nil }
        return (sel, method_getImplementation(m))
    }
}
