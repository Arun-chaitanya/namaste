//
//  AppDelegate.swift
//  Namaste
//
//  App lifecycle and glue. Responsible for:
//    1. Creating the menu bar status item.
//    2. Starting the HookServer and writing port/secret for the shell hook.
//    3. Installing Claude Code hooks into ~/.claude/settings.json.
//    4. Requesting notification permission.
//    5. Handling notification-click → FocusRouter.
//

import AppKit
import SwiftUI
import UserNotifications
import os.log

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    private let logger = Logger(subsystem: "com.arunchaitanya.Namaste", category: "AppDelegate")
    private var statusItem: NSStatusItem!
    private var hookServer: HookServer?

    // MARK: - Lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenuBar()

        // Notification permission + click delegate.
        UNUserNotificationCenter.current().delegate = self
        Notifier.shared.requestAuthorization()

        // Shared secret must exist before we start the server.
        let secret = Secrets.loadOrCreateSecret()

        // Start the HTTP listener. Writes the actual bound port so the
        // hook script can find us.
        let server = HookServer(secret: secret) { [weak self] event in
            self?.handleHookEvent(event)
        }
        if let port = server.start() {
            Secrets.writePort(port)
            hookServer = server
        } else {
            logger.error("HookServer failed to start — notifications will not fire")
        }

        // Install / refresh hooks in ~/.claude/settings.json.
        HookInstaller.install()
    }

    func applicationWillTerminate(_ notification: Notification) {
        hookServer?.stop()
    }

    // MARK: - Menu bar

    private func buildMenuBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            // Use a system symbol so we don't need custom icon assets.
            let image = NSImage(systemSymbolName: "bell.badge", accessibilityDescription: "Namaste")
            button.image = image
            button.imagePosition = .imageOnly
        }

        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "Namaste — Claude Code notifier", action: nil, keyEquivalent: ""))
        menu.addItem(NSMenuItem.separator())
        menu.addItem(NSMenuItem(
            title: "Reinstall hooks",
            action: #selector(reinstallHooks),
            keyEquivalent: ""
        ))
        menu.addItem(NSMenuItem(
            title: "Uninstall hooks",
            action: #selector(uninstallHooks),
            keyEquivalent: ""
        ))
        menu.addItem(NSMenuItem.separator())
        menu.addItem(NSMenuItem(
            title: "Quit Namaste",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        ))
        statusItem.menu = menu
    }

    @objc private func reinstallHooks() {
        HookInstaller.install()
    }

    @objc private func uninstallHooks() {
        HookInstaller.uninstall()
    }

    // MARK: - Hook events

    private func handleHookEvent(_ event: HookEvent) {
        // Notification-event filtering happens at the hook layer: we only
        // register the Notification hook for `permission_prompt` via the
        // matcher in HookInstaller, so idle_prompt reminders never reach us.
        DispatchQueue.main.async {
            Notifier.shared.show(event)
        }
    }

    // MARK: - UNUserNotificationCenterDelegate

    /// Deliver banners even while Namaste itself is frontmost. macOS's
    /// default behaviour is to swallow notifications when the app is in
    /// the foreground; for a menu bar app that's almost never what you want.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound, .list])
    }

    /// User clicked a notification (or hit its default action).
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        defer { completionHandler() }

        guard let event = Notifier.decodeEvent(from: response.notification.request.content.userInfo) else {
            logger.error("Clicked notification had no decodable event payload")
            return
        }
        FocusRouter.focus(event)
    }
}
