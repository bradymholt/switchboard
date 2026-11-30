import AppKit
import os

/// Focus and window activity, for tracking down input that goes missing mid-typing.
/// Read it with `log stream --predicate 'subsystem == "Switchboard"' --level info`.
@MainActor
enum FocusLog {
    nonisolated private static let logger = Logger(subsystem: "Switchboard", category: "focus")
    private static var observations: [NSObjectProtocol] = []
    private static var responderObservation: NSKeyValueObservation?

    nonisolated static func log(_ message: String) {
        logger.notice("\(message, privacy: .public)")
    }

    static func start(mainWindow: NSWindow) {
        responderObservation = mainWindow.observe(\.firstResponder, options: [.new]) { window, _ in
            MainActor.assumeIsolated { log("first responder → \(describe(window.firstResponder))") }
        }

        let center = NotificationCenter.default
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            observations.append(center.addObserver(forName: name, object: nil, queue: .main) { note in
                MainActor.assumeIsolated {
                    let window = note.object as? NSWindow
                    log("\(name.rawValue) \(window.map { "\"\($0.title)\" \(type(of: $0))" } ?? "nil")")
                }
            })
        }
        observations.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            log("app activated: \(app?.localizedName ?? "?") (\(app?.bundleIdentifier ?? "?"))")
        })
    }

    private static func describe(_ responder: NSResponder?) -> String {
        guard let responder else { return "nil" }
        var name = String(describing: type(of: responder))
        if let webView = (responder as? NSView).flatMap(enclosingWebView),
           let service = ServiceStore.shared.controllers.first(where: { $0.webView === webView }) {
            name += " in \(service.config.name)"
        }
        return name
    }

    private static func enclosingWebView(_ view: NSView) -> NSView? {
        var current: NSView? = view
        while let view = current {
            if view is ServiceWebView { return view }
            current = view.superview
        }
        return nil
    }
}
