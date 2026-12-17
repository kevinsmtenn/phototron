import AppKit
import SwiftUI
import UserNotifications

@main
struct PhototronApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var state = AppState()

    var body: some Scene {
        Window("Phototron", id: "main") {
            RootView()
                .environment(state)
                .frame(minWidth: 1000, minHeight: 680)
        }
        .defaultSize(width: 1560, height: 1000)
        .commands {
            CommandGroup(after: .sidebar) {
                Button("Refresh Library") { state.refreshLibrary() }
                    .keyboardShortcut("r", modifiers: .command)
            }
            CommandGroup(replacing: .undoRedo) {
                Button("Undo Last Card") { state.back() }
                    .keyboardShortcut("z", modifiers: .command)
                    .disabled(!state.canGoBack)
            }
        }

        Settings {
            SettingsView().environment(state)
        }

        MenuBarExtra {
            MenuContent().environment(state)
        } label: {
            Image(systemName: state.doneToday ? "checkmark.circle" : "sparkles")
        }
    }
}

struct MenuContent: View {
    @Environment(AppState.self) private var state
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(state.doneToday ? "Done for today" : "Today's sweep is waiting")
        Text("Streak: \(state.data.streak) day\(state.data.streak == 1 ? "" : "s") · Freed \(Fmt.bytes(state.data.totalFreedBytes))")
        Divider()
        Button("Open Phototron") {
            WindowOpener.action = openWindow
            WindowOpener.open()
        }
        SettingsLink { Text("Settings…") }
        Divider()
        Button("Quit Phototron") { NSApp.terminate(nil) }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    // Set the notification delegate before launch finishes, so a click that launched the app
    // is delivered here too.
    func applicationWillFinishLaunching(_ notification: Notification) {
        if Bundle.main.bundleIdentifier != nil {
            UNUserNotificationCenter.current().delegate = self
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        ArrowRouter.install()
        DevLog.write("launched; notification delegate set = \(UNUserNotificationCenter.current().delegate === self)")
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        DevLog.write("notification clicked: id=\(response.notification.request.identifier)")
        DispatchQueue.main.async {
            WindowOpener.open()
            DevLog.write("after open: windows=\(NSApp.windows.map { "\($0.title)|visible=\($0.isVisible)" }) active=\(NSApp.isActive)")
        }
        completionHandler()
    }
}
