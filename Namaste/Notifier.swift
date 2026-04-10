//
//  Notifier.swift
//  Namaste
//
//  Thin wrapper around UNUserNotificationCenter. Handles permission,
//  builds notification content for HookEvents, and stashes the event in
//  userInfo so the click handler can rehydrate it and focus the window.
//

import Foundation
import UserNotifications
import os.log

@MainActor
final class Notifier {
    static let shared = Notifier()

    private let logger = Logger(subsystem: "com.arunchaitanya.Namaste", category: "Notifier")
    private let center = UNUserNotificationCenter.current()

    /// userInfo key where we stash the JSON-encoded HookEvent. `nonisolated`
    /// because it's a compile-time constant and is read from the notification
    /// delivery callback which runs off the main actor.
    nonisolated static let eventPayloadKey = "namaste.event"

    private init() {}

    /// Asks for notification permission. Call once at launch. Silent no-op
    /// if the user has already answered.
    func requestAuthorization() {
        center.requestAuthorization(options: [.alert, .sound, .badge]) { [weak self] granted, error in
            if let error {
                self?.logger.error("Auth error: \(error.localizedDescription, privacy: .public)")
            }
            self?.logger.log("Notification auth granted=\(granted, privacy: .public)")
        }
    }

    /// Builds and posts a notification for `event`.
    func show(_ event: HookEvent) {
        let content = UNMutableNotificationContent()

        switch event.kind {
        case .stop:
            content.title = "[\(event.projectName)] Claude is done"
            content.body = event.body?.isEmpty == false ? event.body! : "Task complete."
            content.sound = .default
            content.interruptionLevel = .active
        case .notification:
            content.title = "[\(event.projectName)] Claude is waiting"
            content.body = event.body?.isEmpty == false ? event.body! : "Claude needs your input."
            content.sound = UNNotificationSound(named: UNNotificationSoundName("Glass.aiff"))
            content.interruptionLevel = .timeSensitive
        }

        content.threadIdentifier = event.cwd

        // Stash the full event so the click handler can focus the right window.
        if let data = try? JSONEncoder().encode(event),
           let encoded = String(data: data, encoding: .utf8) {
            content.userInfo = [Self.eventPayloadKey: encoded]
        }

        let request = UNNotificationRequest(
            identifier: UUID().uuidString,
            content: content,
            trigger: nil  // deliver immediately
        )

        center.add(request) { [weak self] error in
            if let error {
                self?.logger.error("Add notification failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Decodes the HookEvent stashed in a delivered notification's userInfo.
    /// `nonisolated` because delivery callbacks arrive on arbitrary threads
    /// and pure decoding has no shared state.
    nonisolated static func decodeEvent(from userInfo: [AnyHashable: Any]) -> HookEvent? {
        guard let encoded = userInfo[eventPayloadKey] as? String,
              let data = encoded.data(using: .utf8),
              let event = try? JSONDecoder().decode(HookEvent.self, from: data) else {
            return nil
        }
        return event
    }
}
