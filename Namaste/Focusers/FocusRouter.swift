//
//  FocusRouter.swift
//  Namaste
//
//  Dispatches notification clicks to the right focuser.
//
//  The interesting bit: `$TERM_PROGRAM` lies. VS Code forks (Cursor,
//  Windsurf, etc.) all inherit `TERM_PROGRAM=vscode` from their parent, so
//  we can't tell them apart by env var alone. When we see `vscode`, we walk
//  up the process tree from the hook's PPID to find the actual owning app
//  and look up its real bundle ID via NSRunningApplication.
//

import AppKit
import Foundation
import os.log

enum FocusRouter {
    private static let logger = Logger(subsystem: "com.arunchaitanya.Namaste", category: "FocusRouter")

    /// Routes the click for `event` to the appropriate focuser.
    static func focus(_ event: HookEvent) {
        let termProgram = event.termProgram ?? ""
        logger.log("Routing focus: term_program=\(termProgram, privacy: .public) ppid=\(event.ppid ?? -1, privacy: .public) cwd=\(event.cwd, privacy: .public)")

        switch termProgram {
        case "Apple_Terminal":
            TerminalAppFocuser.focus(tty: event.tty)

        case "vscode", "cursor":
            // Cursor and any other VS Code fork all report `vscode`. Walk the
            // process tree to find the actual owning app.
            routeViaProcessTree(event: event)

        default:
            // Unknown terminal — try the process tree first; if that fails,
            // fall back to env-var guessing.
            if !routeViaProcessTree(event: event) {
                let bundleId = TerminalRegistry.bundleId(for: event.termProgram)
                logger.log("Fallback focus via term_program=\(termProgram, privacy: .public) -> bundle=\(bundleId ?? "nil", privacy: .public)")
                FallbackFocuser.focus(bundleId: bundleId)
            }
        }
    }

    /// Walks from `event.ppid` up the process tree looking for a terminal/IDE
    /// ancestor, then uses NSRunningApplication to resolve its real bundle ID
    /// and dispatches to the appropriate focuser.
    /// Returns true if routing succeeded, false if we couldn't find an
    /// ancestor or resolve a bundle ID (so the caller can fall back).
    @discardableResult
    private static func routeViaProcessTree(event: HookEvent) -> Bool {
        guard let ppid = event.ppid else {
            logger.log("No ppid in event — can't walk process tree")
            return false
        }

        let entries = ProcessTree.snapshot()
        guard let ancestor = ProcessTree.findTerminalAncestor(startPid: ppid, in: entries) else {
            logger.log("No terminal ancestor found for ppid=\(ppid, privacy: .public)")
            return false
        }

        guard let app = NSRunningApplication(processIdentifier: pid_t(ancestor.pid)) else {
            logger.log("NSRunningApplication nil for pid=\(ancestor.pid, privacy: .public) (comm=\(ancestor.comm, privacy: .public))")
            return false
        }

        guard let rawBundleId = app.bundleIdentifier else {
            logger.log("No bundleIdentifier for pid=\(ancestor.pid, privacy: .public)")
            return false
        }

        // Electron apps (VS Code, Cursor, Windsurf…) host the integrated
        // terminal inside "<app> Helper (Renderer)" processes whose bundle
        // ID is `com.vendor.app.helper`. Activating a helper by PID fails
        // with "The application is not open anymore" once the PID recycles
        // — which is exactly what was happening before this fix.
        //
        // Strip `.helper`-style suffixes to recover the main app bundle ID.
        let bundleId = normalizeHelperBundleId(rawBundleId)

        logger.log("Resolved ancestor: pid=\(ancestor.pid, privacy: .public) comm=\(ancestor.comm, privacy: .public) bundle=\(rawBundleId, privacy: .public) normalized=\(bundleId, privacy: .public)")

        // Dispatch based on the *real* bundle ID.
        switch bundleId {
        case "com.microsoft.VSCode",
             "com.microsoft.VSCodeInsiders",
             "com.todesktop.230313mzl4w4u92",   // Cursor
             "com.exafunction.windsurf",
             "dev.zed.Zed":
            VSCodeFocuser.focus(bundleId: bundleId, pid: event.ppid, cwd: event.cwd)
            return true

        case "com.apple.Terminal":
            TerminalAppFocuser.focus(tty: event.tty)
            return true

        default:
            // Any other terminal we recognize — just activate it.
            FallbackFocuser.focus(bundleId: bundleId)
            return true
        }
    }

    /// Strips Electron helper suffixes from a bundle ID so we always resolve
    /// to the main app. Electron apps ship helper executables with bundle
    /// IDs like `com.vendor.app.helper`, `.helper.Renderer`, `.helper.GPU`,
    /// etc. Activating a helper by PID is unreliable (the PID may have been
    /// recycled by the time the user clicks) and semantically wrong (we want
    /// the UI app, not the renderer).
    ///
    /// If the input doesn't look like a helper, returns it unchanged.
    private static func normalizeHelperBundleId(_ raw: String) -> String {
        // Match `.helper` or `.helper.<anything>` at the end, case-insensitive.
        let lower = raw.lowercased()
        guard let range = lower.range(of: ".helper") else {
            return raw
        }
        // Only strip if `.helper` appears as its own component, i.e. it's
        // followed by end-of-string or another dot.
        let afterHelper = lower.index(range.lowerBound, offsetBy: ".helper".count)
        if afterHelper == lower.endIndex || lower[afterHelper] == "." {
            return String(raw[..<range.lowerBound])
        }
        return raw
    }
}
