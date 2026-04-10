//
//  HookInstaller.swift
//  Namaste
//
//  Writes the hook shell script to ~/.claude/hooks/ and patches
//  ~/.claude/settings.json to register Stop + Notification hooks pointing at
//  it. Idempotent: safe to run on every launch.
//
//  The idempotent-JSON-merge approach is adapted from claude-island's
//  HookInstaller (Apache 2.0). See NOTICE in the repo root.
//

import Foundation
import os.log

enum HookInstaller {
    static let logger = Logger(subsystem: "com.arunchaitanya.Namaste", category: "HookInstaller")
    static let scriptName = "namaste-hook.sh"

    /// Paths we write to. Exposed so AppDelegate can surface them in logs.
    static var claudeDir: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude")
    }
    static var hooksDir: URL { claudeDir.appendingPathComponent("hooks") }
    static var scriptPath: URL { hooksDir.appendingPathComponent(scriptName) }
    static var settingsPath: URL { claudeDir.appendingPathComponent("settings.json") }

    /// Writes the shell script (overwriting any existing copy) and patches
    /// settings.json to include our hooks if not already present.
    static func install() {
        writeScript()
        patchSettings()
    }

    /// Removes our hook script and strips our entries from settings.json.
    /// Leaves unrelated hooks alone.
    static func uninstall() {
        try? FileManager.default.removeItem(at: scriptPath)
        stripFromSettings()
    }

    // MARK: - Script

    private static func writeScript() {
        try? FileManager.default.createDirectory(
            at: hooksDir,
            withIntermediateDirectories: true
        )
        let bundled = Bundle.main.url(forResource: "namaste-hook", withExtension: "sh")
        guard let bundled else {
            logger.error("namaste-hook.sh not found in bundle — hooks will not fire")
            return
        }
        // Always overwrite so app updates ship new script versions.
        try? FileManager.default.removeItem(at: scriptPath)
        do {
            try FileManager.default.copyItem(at: bundled, to: scriptPath)
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o755],
                ofItemAtPath: scriptPath.path
            )
        } catch {
            logger.error("Failed to copy hook script: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - settings.json patching

    /// Command line written into settings.json. Uses the literal tilde path so
    /// it's portable across restarts — Claude Code expands it.
    private static var hookCommand: String {
        "~/.claude/hooks/\(scriptName)"
    }

    private static func patchSettings() {
        var json = readSettings() ?? [:]
        var hooks = json["hooks"] as? [String: Any] ?? [:]

        // Stop and Notification both take a bare hook entry (no matcher).
        let entry: [[String: Any]] = [
            ["hooks": [["type": "command", "command": hookCommand]]]
        ]

        for event in ["Stop", "Notification"] {
            if var existing = hooks[event] as? [[String: Any]] {
                if !containsOurHook(existing) {
                    existing.append(contentsOf: entry)
                    hooks[event] = existing
                }
            } else {
                hooks[event] = entry
            }
        }

        json["hooks"] = hooks
        writeSettings(json)
    }

    private static func stripFromSettings() {
        guard var json = readSettings(),
              var hooks = json["hooks"] as? [String: Any] else {
            return
        }

        for (event, value) in hooks {
            guard var entries = value as? [[String: Any]] else { continue }
            entries.removeAll { entry in
                guard let entryHooks = entry["hooks"] as? [[String: Any]] else { return false }
                return entryHooks.contains { cmd in
                    (cmd["command"] as? String ?? "").contains(scriptName)
                }
            }
            if entries.isEmpty {
                hooks.removeValue(forKey: event)
            } else {
                hooks[event] = entries
            }
        }

        if hooks.isEmpty {
            json.removeValue(forKey: "hooks")
        } else {
            json["hooks"] = hooks
        }
        writeSettings(json)
    }

    private static func containsOurHook(_ entries: [[String: Any]]) -> Bool {
        for entry in entries {
            guard let entryHooks = entry["hooks"] as? [[String: Any]] else { continue }
            for hook in entryHooks {
                if let cmd = hook["command"] as? String, cmd.contains(scriptName) {
                    return true
                }
            }
        }
        return false
    }

    private static func readSettings() -> [String: Any]? {
        guard let data = try? Data(contentsOf: settingsPath),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return json
    }

    private static func writeSettings(_ json: [String: Any]) {
        try? FileManager.default.createDirectory(
            at: claudeDir,
            withIntermediateDirectories: true
        )
        guard let data = try? JSONSerialization.data(
            withJSONObject: json,
            options: [.prettyPrinted, .sortedKeys]
        ) else {
            logger.error("Failed to serialize settings.json")
            return
        }
        do {
            try data.write(to: settingsPath)
        } catch {
            logger.error("Failed to write settings.json: \(error.localizedDescription, privacy: .public)")
        }
    }
}
