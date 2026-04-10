//
//  NamasteApp.swift
//  Namaste
//
//  SwiftUI @main entry point. Installs an NSApplicationDelegate via
//  @NSApplicationDelegateAdaptor — we need a classic AppDelegate because
//  all the lifecycle wiring (menu bar item, notification delegate, hook
//  server startup) is AppKit-native.
//

import SwiftUI

@main
struct NamasteApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        // No windows — this is a menu bar–only app (LSUIElement in Info.plist).
        // Settings scene keeps SwiftUI happy with an empty scene tree.
        Settings { EmptyView() }
    }
}
