//
//  FallbackFocuser.swift
//  Namaste
//
//  Last-resort focuser: just activate the app by bundle ID. No per-window
//  targeting. Used when we don't have a specialised focuser for the
//  terminal program, or when the specialised focuser couldn't find a match.
//

import AppKit
import Foundation

enum FallbackFocuser {
    /// Activates the app with the given bundle identifier. If already
    /// running, brings it forward; if not, launches it.
    static func focus(bundleId: String?) {
        guard let bundleId, !bundleId.isEmpty else { return }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) else {
            return
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: config)
    }
}
