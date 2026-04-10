//
//  Models.swift
//  Namaste
//
//  Data structures exchanged between the shell hook and the Swift app.
//

import Foundation

/// Kind of Claude Code event that triggered the hook.
enum EventKind: String, Codable, Sendable {
    /// Claude finished responding.
    case stop
    /// Claude is waiting for user input (permission prompt, idle prompt, etc).
    case notification
}

/// Payload POSTed by the shell hook script to the local HTTP server.
///
/// The hook captures terminal-identifying env vars so the click handler can
/// raise the right window. Not every field is always present — e.g. VS Code
/// integrated terminal sets `TERM_PROGRAM=vscode` but not `ITERM_SESSION_ID`.
struct HookEvent: Codable, Sendable {
    /// `stop` or `notification`.
    let kind: EventKind

    /// Absolute path of the Claude Code working directory. Used for title,
    /// threadIdentifier, and window-title matching for IDE focusers.
    let cwd: String

    /// Optional short body text. For `notification` this is the question/prompt
    /// Claude is asking; for `stop` it's typically empty or a brief summary.
    let body: String?

    /// Value of `$TERM_PROGRAM` inside the hook. Drives focuser selection:
    /// `Apple_Terminal`, `iTerm.app`, `vscode`, `cursor`, `ghostty`, etc.
    let termProgram: String?

    /// Output of `tty` inside the hook — e.g. `/dev/ttys003`. Uniquely
    /// identifies a Terminal.app tab. Empty or absent for IDE integrated
    /// terminals, which don't expose a pty to the shell in the classic sense.
    let tty: String?

    /// Parent PID of the shell that ran the hook. Walking up the PPID chain
    /// yields the terminal app's PID, which we use for frontmost-suppression.
    let ppid: Int?

    /// iTerm2-specific session handle. Absent in other terminals.
    let itermSessionId: String?

    enum CodingKeys: String, CodingKey {
        case kind
        case cwd
        case body
        case termProgram = "term_program"
        case tty
        case ppid
        case itermSessionId = "iterm_session_id"
    }

    /// Basename of `cwd`, used as the human-readable project label.
    var projectName: String {
        (cwd as NSString).lastPathComponent
    }
}
