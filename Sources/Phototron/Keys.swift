import AppKit

enum Arrow {
    case left, right, up, down
}

/// Arrow keys, handled in one place. SwiftUI keyboard shortcuts on arrow keys are unreliable:
/// a scroll view or list that has keyboard focus swallows them first, so ← and → sometimes did
/// nothing. A local key monitor sees every arrow press before anything else and sends it to
/// whichever screen is in front: the full-screen viewer, a review batch, or the library grid.
@MainActor
enum ArrowRouter {
    /// Handlers registered by screens, by name: "viewer", "review", "library".
    static var handlers: [String: (Arrow) -> Bool] = [:]
    /// Which handler is in front right now; set by AppState.
    static var active: () -> String? = { nil }
    private static var monitor: Any? = nil

    static func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let arrow: Arrow?
            switch event.keyCode {
            case 123: arrow = .left
            case 124: arrow = .right
            case 125: arrow = .down
            case 126: arrow = .up
            default: arrow = nil
            }
            guard let arrow else { return event }
            // With a modifier held, leave the key to its own shortcut (Shift-arrows skip video).
            let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
            guard mods.isEmpty else { return event }
            // Typing in a text field (a search box, Settings): arrows move the cursor there.
            if NSApp.keyWindow?.firstResponder is NSText { return event }
            // Menus and popovers handle their own arrows.
            if let window = event.window, window !== NSApp.mainWindow, window.level != .normal { return event }
            guard let name = active(), let handle = handlers[name] else { return event }
            return handle(arrow) ? nil : event
        }
    }
}
