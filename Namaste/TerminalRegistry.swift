//
//  TerminalRegistry.swift
//  Namaste
//
//  Names and bundle IDs of terminal apps and IDEs Namaste knows how to
//  recognize. Used to detect terminal ancestors in the process tree and to
//  dispatch the right focuser when a notification is clicked.
//

import Foundation

enum TerminalRegistry {
    /// BSD `comm` names (truncated to 16 chars by the kernel). These are what
    /// we match against when walking the process tree.
    static let comms: Set<String> = [
        "Terminal",
        "iTerm2",
        "Ghostty",
        "Alacritty",
        "kitty",
        "Hyper",
        "Warp",
        "WezTerm",
        "Code Helper",       // VS Code's renderer process (truncated)
        "Code Helper (P",    // VS Code Plugin helper (varies)
        "Code",
        "Code - Insider",
        "Cursor",
        "Cursor Helper",
        "Windsurf",
        "Zed",
    ]

    /// macOS bundle identifiers. Used for NSWorkspace activation and for
    /// mapping `$TERM_PROGRAM` to the underlying app.
    static let bundleIdentifiers: Set<String> = [
        "com.apple.Terminal",
        "com.googlecode.iterm2",
        "com.mitchellh.ghostty",
        "io.alacritty",
        "org.alacritty",
        "net.kovidgoyal.kitty",
        "co.zeit.hyper",
        "dev.warp.Warp-Stable",
        "com.github.wez.wezterm",
        "com.microsoft.VSCode",
        "com.microsoft.VSCodeInsiders",
        "com.todesktop.230313mzl4w4u92",  // Cursor
        "com.exafunction.windsurf",
        "dev.zed.Zed",
    ]

    /// True if `comm` matches any known terminal/IDE. Case-insensitive
    /// substring match because kernel truncates to 16 chars.
    static func isTerminalComm(_ comm: String) -> Bool {
        let lower = comm.lowercased()
        for name in comms where lower.contains(name.lowercased()) {
            return true
        }
        return false
    }

    /// Best-effort bundle ID lookup from a `$TERM_PROGRAM` value.
    static func bundleId(for termProgram: String?) -> String? {
        guard let termProgram else { return nil }
        switch termProgram {
        case "Apple_Terminal": return "com.apple.Terminal"
        case "iTerm.app":      return "com.googlecode.iterm2"
        case "ghostty":        return "com.mitchellh.ghostty"
        case "WarpTerminal":   return "dev.warp.Warp-Stable"
        case "WezTerm":        return "com.github.wez.wezterm"
        case "vscode":         return "com.microsoft.VSCode"
        case "cursor":         return "com.todesktop.230313mzl4w4u92"
        default:               return nil
        }
    }
}
