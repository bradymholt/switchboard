import SwiftUI
import UserNotifications

@main
struct SwitchboardApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var store = ServiceStore.shared
    @AppStorage(MacNotifications.key) private var macNotifications = true

    var body: some Scene {
        Settings { EmptyView() }
            .defaultLaunchBehavior(.suppressed)
            .commands {
                CommandGroup(replacing: .appSettings) {
                    Button("Edit Services…", action: ConfigFile.open).keyboardShortcut(",")
                    Toggle("Show macOS Notifications", isOn: $macNotifications)
                        .onChange(of: macNotifications) { if macNotifications { MacNotifications.requestAuthorization() } }
                }
                CommandGroup(replacing: .newItem) {}
                CommandGroup(after: .textEditing) {
                    Button("Find…") { store.container.findBar.show() }.keyboardShortcut("f")
                    Button("Find Next") { store.container.findBar.findNext() }.keyboardShortcut("g")
                    Button("Find Previous") { store.container.findBar.findPrevious() }.keyboardShortcut("g", modifiers: [.command, .shift])
                }
                CommandGroup(after: .toolbar) {
                    Button("Reload") { store.selected?.reload() }.keyboardShortcut("r")
                    Button("Back") { store.selected?.goBack() }.keyboardShortcut("[")
                    Button("Forward") { store.selected?.goForward() }.keyboardShortcut("]")
                    Divider()
                    Button("Actual Size") { store.selected?.zoom(by: nil) }.keyboardShortcut("0")
                    Button("Zoom In") { store.selected?.zoom(by: 0.1) }.keyboardShortcut("=")
                    Button("Zoom Out") { store.selected?.zoom(by: -0.1) }.keyboardShortcut("-")
                    Divider()
                    Button("Show Web Inspector") { store.selected?.showInspector() }.keyboardShortcut("i", modifiers: [.command, .option])
                }
                CommandMenu("Services") {
                    ForEach(Array(store.controllers.enumerated()), id: \.element.config.id) { index, controller in
                        if index < 9 {
                            Button(controller.config.name) { store.select(controller.config.id) }
                                .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")))
                        } else {
                            Button(controller.config.name) { store.select(controller.config.id) }
                        }
                    }
                    Divider()
                    Button("Next Service") { store.selectAdjacent(1) }.keyboardShortcut("]", modifiers: [.command, .shift])
                    Button("Previous Service") { store.selectAdjacent(-1) }.keyboardShortcut("[", modifiers: [.command, .shift])
                    Divider()
                    Button("Open in Browser") { store.selected?.openInBrowser() }
                    Button("Copy URL") { store.selected?.copyURL() }.keyboardShortcut("c", modifiers: [.command, .shift])
                }
            }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, UNUserNotificationCenterDelegate {
    private var window: NSWindow!

    func applicationDidFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = self
        if MacNotifications.enabled { MacNotifications.requestAuthorization() }
        // Web views otherwise follow the system autocorrect setting, and its bubble swallows the
        // arrow keys that pages like Slack's search use to move through results. Safari defaults it off.
        UserDefaults.standard.register(defaults: ["WebAutomaticSpellingCorrectionEnabled": false])

        let store = ServiceStore.shared
        let sidebar = NSHostingView(rootView: SidebarView(store: store))
        sidebar.sizingOptions = []
        sidebar.appearance = NSAppearance(named: .darkAqua)
        let root = NSView()
        for view in [sidebar, store.container] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        NSLayoutConstraint.activate([
            sidebar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            sidebar.topAnchor.constraint(equalTo: root.topAnchor),
            sidebar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            sidebar.widthAnchor.constraint(equalToConstant: SidebarView.width),
            store.container.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            store.container.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            store.container.topAnchor.constraint(equalTo: root.topAnchor),
            store.container.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])

        window = MainWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 860),
                            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                            backing: .buffered, defer: false)
        window.title = "Switchboard"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.minSize = NSSize(width: 600, height: 400)
        window.delegate = self
        window.contentView = root
        window.center()
        window.setFrameAutosaveName("SwitchboardMain")

        store.start()
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            switch (modifiers, event.charactersIgnoringModifiers) {
            case (.command, "r"): store.selected?.reload()
            case (.command, "f"): store.container.findBar.show()
            case (.command, "g"): store.container.findBar.findNext()
            case ([.command, .shift], "g"), ([.command, .shift], "G"): store.container.findBar.findPrevious()
            default: return event
            }
            return nil
        }
        window.makeKeyAndOrderFront(nil)
    }

    func showWindow() {
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        sender.orderOut(nil)
        return false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow()
        return true
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        ServiceStore.shared.selected?.hasUnseenNotification = false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        guard let service = info["service"] as? String, let id = info["notification"] as? String else { return }
        await MainActor.run {
            showWindow()
            ServiceStore.shared.notificationClicked(service: service, notification: id)
        }
    }
}

/// Background services' pages call element.focus() too, and WebKit answers by making their hidden
/// web view first responder, which takes the keyboard from the service on screen.
final class MainWindow: NSWindow {
    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        if let view = responder as? NSView, view.isHiddenOrHasHiddenAncestor { return false }
        return super.makeFirstResponder(responder)
    }
}

enum MacNotifications {
    static let key = "macNotifications"

    static var enabled: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }

    static func requestAuthorization() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }
}
