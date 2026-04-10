//
//  Frontmost.swift
//  Namaste
//
//  Suppression check: is the CC session's terminal already visible/focused?
//  If yes, we swallow the notification silently — no need to badge you about
//  a thing you're actively looking at.
//

import AppKit
import Foundation

enum Frontmost {
    /// Returns true if the terminal/IDE that owns the given shell PID is
    /// currently the frontmost application. Used to skip notifications when
    /// you're already staring at the CC terminal.
    ///
    /// Best-effort: if we can't resolve a terminal ancestor we assume not
    /// frontmost, so the notification fires.
    static func isSessionFrontmost(shellPid: Int?) -> Bool {
        guard let shellPid else { return false }
        guard let frontApp = NSWorkspace.shared.frontmostApplication else { return false }

        let entries = ProcessTree.snapshot()
        guard let ancestor = ProcessTree.findTerminalAncestor(startPid: shellPid, in: entries) else {
            return false
        }

        return ancestor.pid == Int(frontApp.processIdentifier)
    }
}
