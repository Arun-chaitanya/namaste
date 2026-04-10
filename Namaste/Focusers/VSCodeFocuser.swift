//
//  VSCodeFocuser.swift
//  Namaste
//
//  Focuses a specific VS Code or Cursor window — and when the companion
//  "Namaste Focus" editor extension is installed, the exact integrated
//  terminal tab where Claude Code ran.
//
//  Three-layer strategy:
//
//    1. Activate the editor app via Launch Services (works across Spaces /
//       full-screen, unlike NSRunningApplication.activate).
//    2. Run the editor's CLI (`cursor <cwd>` or `code <cwd>`) to raise the
//       specific window for the project. This is the *only* way to raise a
//       particular Cursor/VS Code window from outside — microsoft/vscode#51078
//       (closed as out-of-scope) confirms the extension API deliberately does
//       not expose a "raise my window" call. Fortunately the editor's own
//       CLI can do it: when invoked with a folder that's already open in a
//       window, it raises that window. When the project's window is already
//       frontmost this is a no-op.
//    3. Ask the companion extension to focus the terminal tab whose shell
//       PID matches the hook's PPID. The extension uses VS Code's
//       `vscode.window.terminals` + `Terminal.processId` + `Terminal.show()`.
//       By the time the extension runs, the correct window is already at
//       the front (from step 2), so selecting the right tab inside it makes
//       the right thing visible immediately.
//
//  If the extension is not installed, step 3 is silently skipped and the
//  user gets window-level focus (correct project, currently-selected tab).
//  If the CLI is not installed, step 2 is silently skipped and we fall back
//  to the pre-Option-D behavior (works for scenarios 1 and 2; scenario 3
//  lands on the wrong window).
//

import AppKit
import ApplicationServices
import Foundation
import os.log

enum VSCodeFocuser {
    private static let logger = Logger(subsystem: "com.arunchaitanya.Namaste", category: "VSCodeFocuser")

    /// Brings the editor forward and (if the companion extension is
    /// installed) focuses the exact integrated terminal tab whose shell
    /// PID matches `pid`.
    ///
    /// - Parameters:
    ///   - bundleId: e.g. `com.microsoft.VSCode` or `com.todesktop.230313mzl4w4u92`
    ///   - pid: shell PID captured by the hook (`event.ppid`); used by the
    ///     extension to find the matching terminal
    ///   - cwd: working directory of the CC session (for extension-side logging)
    static func focus(bundleId: String, pid: Int?, cwd: String) {
        // 1. Activate the editor across Spaces / full-screen. This goes
        //    through Launch Services because NSRunningApplication.activate
        //    is unreliable across Spaces on recent macOS, and because
        //    Electron apps register multiple processes under the same
        //    bundle ID — openApplication always resolves to the main UI
        //    process.
        activate(bundleId: bundleId)

        // 2. Raise the *specific* window for `cwd` via the editor's CLI.
        //    The extension API has no way to raise its own window (see file
        //    header comment), so we use the editor's own CLI which does the
        //    right thing: if the folder is already open in a window, that
        //    window is brought forward; if not, a new window opens for it.
        //    Without this step, "different project in front, different
        //    project's notification" lands on the wrong window.
        raiseWindow(forBundleId: bundleId, cwd: cwd)

        // 3. If we don't have a shell PID, there's nothing more we can do —
        //    the user lands on whatever editor window is now frontmost
        //    (which, thanks to step 2, should be the right one).
        guard let pid else {
            logger.log("No pid; skipping extension focus call")
            return
        }

        // 4. Ask the companion extension to focus the matching terminal tab.
        //    Fire-and-forget — the request runs on a background URLSession
        //    and has an 800ms timeout, so it never blocks the notification
        //    click. If the extension isn't installed or Cursor's terminal
        //    list doesn't include a match, we silently live with window-
        //    level focus.
        EditorExtensionClient.focusTerminal(pid: pid, cwd: cwd) { ok in
            if ok {
                logger.log("Extension handled focus for pid=\(pid, privacy: .public)")
            } else {
                logger.log("Extension did not focus pid=\(pid, privacy: .public); window-level activation is all the user gets")
            }
        }
    }

    /// Runs `cursor <cwd>` (or `code <cwd>`, etc.) to raise the specific
    /// window for `cwd`. The editor CLI is a thin wrapper that IPC-talks to
    /// the running editor process and returns quickly. We await it so the
    /// subsequent `terminal.show()` call lands in the correct (now-raised)
    /// window. Silently no-ops if the CLI isn't installed.
    private static func raiseWindow(forBundleId bundleId: String, cwd: String) {
        guard let cli = cliPath(forBundleId: bundleId) else {
            logger.log("No CLI registered for bundleId=\(bundleId, privacy: .public); skipping window raise")
            return
        }
        guard FileManager.default.isExecutableFile(atPath: cli) else {
            logger.log("CLI not executable at \(cli, privacy: .public); skipping window raise")
            return
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: cli)
        process.arguments = [cwd]
        // Suppress stdout/stderr so any chatter doesn't leak into unified
        // logging. The CLI is quiet on success anyway.
        process.standardOutput = Pipe()
        process.standardError = Pipe()

        do {
            try process.run()
            // The CLI normally returns in ~50-150ms after signalling the
            // running editor to raise the window. We wait so downstream
            // extension calls land in the now-front window, not the old one.
            // waitUntilExit blocks the current thread, but we're already on
            // a background thread (called from AppDelegate's notification
            // callback) so this is acceptable.
            process.waitUntilExit()
            logger.log("Ran \(cli, privacy: .public) \(cwd, privacy: .public) (exit=\(process.terminationStatus, privacy: .public))")
        } catch {
            logger.log("Failed to run editor CLI: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Maps an editor bundle ID to its CLI absolute path. Returns nil if we
    /// don't know a CLI for this editor. Paths are the canonical install
    /// locations used by each editor's "Install shell command" action.
    private static func cliPath(forBundleId bundleId: String) -> String? {
        switch bundleId {
        case "com.todesktop.230313mzl4w4u92":          // Cursor
            return "/usr/local/bin/cursor"
        case "com.microsoft.VSCode":
            return "/usr/local/bin/code"
        case "com.microsoft.VSCodeInsiders":
            return "/usr/local/bin/code-insiders"
        case "com.exafunction.windsurf":
            return "/usr/local/bin/windsurf"
        default:
            return nil
        }
    }

    // MARK: - Helpers

    /// Brings the app forward. Goes through Launch Services
    /// (`NSWorkspace.openApplication`) rather than `NSRunningApplication.activate`
    /// because the latter doesn't reliably switch Spaces or pull apps out of
    /// full-screen on recent macOS — and `openApplication` always lands on the
    /// main UI process even if helpers also exist with the same bundle ID.
    private static func activate(bundleId: String) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) else {
            return
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: config)
    }
}
