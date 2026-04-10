//
//  Secrets.swift
//  Namaste
//
//  Manages the shared secret and port file in
//  ~/Library/Application Support/Namaste/. Both the Swift app and the
//  shell hook script read these files; only the app writes them.
//

import Foundation
import os.log

enum Secrets {
    private static let logger = Logger(subsystem: "com.arunchaitanya.Namaste", category: "Secrets")

    static var supportDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("Namaste")
    }
    static var secretFile: URL { supportDir.appendingPathComponent("secret") }
    static var portFile: URL { supportDir.appendingPathComponent("port") }
    /// Directory where every Cursor/VS Code window's Namaste Focus extension
    /// instance writes its own port file. One JSON file per window —
    /// necessary because `vscode.window.terminals` is window-scoped, so
    /// each window needs to be queried independently.
    static var extensionPortsDir: URL { supportDir.appendingPathComponent("extension-ports") }

    /// A single running extension instance's port + metadata.
    struct ExtensionEndpoint: Sendable {
        let port: UInt16
        let pid: Int
        let workspaceFolders: [String]
    }

    /// Returns the existing secret or generates a new one on first call.
    static func loadOrCreateSecret() -> String {
        ensureSupportDir()
        if let data = try? Data(contentsOf: secretFile),
           let existing = String(data: data, encoding: .utf8),
           !existing.isEmpty {
            return existing.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let fresh = UUID().uuidString + "-" + UUID().uuidString
        do {
            try fresh.write(to: secretFile, atomically: true, encoding: .utf8)
            // Owner read/write only — the hook needs it, nothing else does.
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: secretFile.path
            )
        } catch {
            logger.error("Failed to write secret: \(error.localizedDescription, privacy: .public)")
        }
        return fresh
    }

    /// Writes the bound port so the hook script can read it.
    static func writePort(_ port: UInt16) {
        ensureSupportDir()
        let s = "\(port)\n"
        do {
            try s.write(to: portFile, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o644],
                ofItemAtPath: portFile.path
            )
        } catch {
            logger.error("Failed to write port: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Reads every per-window extension endpoint currently registered in
    /// `extension-ports/`. Returns an empty array if the directory is
    /// missing or empty. Stale files from crashed instances are tolerated —
    /// Namaste just treats them as a 404.
    static func readAllExtensionEndpoints() -> [ExtensionEndpoint] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: extensionPortsDir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var endpoints: [ExtensionEndpoint] = []
        for url in entries where url.pathExtension == "json" {
            guard let data = try? Data(contentsOf: url),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let portNum = obj["port"] as? Int,
                  let port = UInt16(exactly: portNum),
                  let pid = obj["pid"] as? Int else {
                continue
            }
            let folders = (obj["workspaceFolders"] as? [String]) ?? []
            endpoints.append(ExtensionEndpoint(
                port: port,
                pid: pid,
                workspaceFolders: folders
            ))
        }
        return endpoints
    }

    /// Reads the shared secret without creating one. Use at click time,
    /// where we just want to pass it through to the editor extension.
    static func readSecret() -> String? {
        guard let data = try? Data(contentsOf: secretFile),
              let s = String(data: data, encoding: .utf8) else {
            return nil
        }
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func ensureSupportDir() {
        try? FileManager.default.createDirectory(
            at: supportDir,
            withIntermediateDirectories: true
        )
    }
}
