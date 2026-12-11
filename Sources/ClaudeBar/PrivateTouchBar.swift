import AppKit

/// Private Touch Bar APIs (the same ones Pock and MTMR use) that let a background app
/// put an icon in the Control Strip and show a full-width "system modal" bar.
/// Everything is looked up at runtime, so a missing symbol just disables the feature.
enum PrivateTouchBar {
    private static let dfr = dlopen("/System/Library/PrivateFrameworks/DFRFoundation.framework/DFRFoundation", RTLD_NOW)

    static func setControlStripPresence(_ identifier: NSTouchBarItem.Identifier, _ present: Bool) {
        typealias Fn = @convention(c) (CFString, Bool) -> Void
        guard let dfr, let sym = dlsym(dfr, "DFRElementSetControlStripPresenceForIdentifier") else { return }
        unsafeBitCast(sym, to: Fn.self)(identifier.rawValue as CFString, present)
    }

    static func showCloseBox(_ show: Bool) {
        typealias Fn = @convention(c) (Bool) -> Void
        guard let dfr, let sym = dlsym(dfr, "DFRSystemModalShowsCloseBoxWhenFrontMost") else { return }
        unsafeBitCast(sym, to: Fn.self)(show)
    }

    static func addSystemTrayItem(_ item: NSTouchBarItem) {
        let sel = NSSelectorFromString("addSystemTrayItem:")
        guard NSTouchBarItem.responds(to: sel) else { return }
        _ = (NSTouchBarItem.self as AnyObject).perform(sel, with: item)
    }

    static func present(_ bar: NSTouchBar, trayIdentifier: NSTouchBarItem.Identifier) {
        for name in ["presentSystemModalTouchBar:systemTrayItemIdentifier:",
                     "presentSystemModalFunctionBar:systemTrayItemIdentifier:"] {
            let sel = NSSelectorFromString(name)
            if NSTouchBar.responds(to: sel) {
                _ = (NSTouchBar.self as AnyObject).perform(sel, with: bar, with: trayIdentifier.rawValue)
                return
            }
        }
    }

    static func minimize(_ bar: NSTouchBar) {
        for name in ["minimizeSystemModalTouchBar:", "minimizeSystemModalFunctionBar:"] {
            let sel = NSSelectorFromString(name)
            if NSTouchBar.responds(to: sel) {
                _ = (NSTouchBar.self as AnyObject).perform(sel, with: bar)
                return
            }
        }
    }
}
