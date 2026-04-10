//
//  TerminalAppFocuser.swift
//  Namaste
//
//  Focuses a specific Terminal.app window + tab matching the tty that the
//  hook captured. Terminal.app is fully AppleScript-scriptable, so we can
//  do this precisely rather than just activating the app.
//

import AppKit
import Foundation
import os.log

enum TerminalAppFocuser {
    private static let logger = Logger(subsystem: "com.arunchaitanya.Namaste", category: "TerminalAppFocuser")

    /// Raises the Terminal.app window whose selected tab's tty matches
    /// `targetTty` (e.g. `/dev/ttys003`). Falls back to activating the app
    /// if the tty isn't found or AppleScript fails.
    static func focus(tty targetTty: String?) {
        // If the hook didn't capture a tty (very unlikely for Terminal.app),
        // just activate.
        guard let tty = targetTty, !tty.isEmpty else {
            activateApp()
            return
        }

        let script = """
        tell application "Terminal"
            activate
            set targetTTY to "\(tty)"
            repeat with w in windows
                repeat with t in tabs of w
                    if (tty of t) is targetTTY then
                        set selected of t to true
                        set index of w to 1
                        return "ok"
                    end if
                end repeat
            end repeat
            return "miss"
        end tell
        """

        let appleScript = NSAppleScript(source: script)
        var errorInfo: NSDictionary?
        let result = appleScript?.executeAndReturnError(&errorInfo)
        if let errorInfo {
            logger.error("Terminal focus AppleScript error: \(errorInfo, privacy: .public)")
            activateApp()
            return
        }
        if result?.stringValue != "ok" {
            logger.log("Terminal tab with tty \(tty, privacy: .public) not found; activated app")
        }
    }

    private static func activateApp() {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }
}
