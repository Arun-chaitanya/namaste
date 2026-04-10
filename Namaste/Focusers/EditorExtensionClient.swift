//
//  EditorExtensionClient.swift
//  Namaste
//
//  Talks to every running instance of the Namaste Focus companion extension.
//  There's one instance per Cursor/VS Code *window*, because
//  `vscode.window.terminals` is scoped to a single window — terminals in
//  other windows are invisible to the extension running in this one. So on
//  each click, we fan out the `/focus` request to every endpoint and the
//  one that owns the matching terminal returns 200. First success wins.
//
//  Endpoint discovery: every extension instance drops a JSON file into
//  `~/Library/Application Support/Namaste/extension-ports/`.
//  Auth: shared secret read from the same support directory.
//
//  Optimization: if the hook's cwd is inside any endpoint's workspace
//  folders, we hit that endpoint first on a very short timer. If it
//  answers 200 fast, we skip the rest. This keeps the common case — one
//  project, one matching window — fast without the full fan-out cost.
//

import Foundation
import os.log

enum EditorExtensionClient {
    private static let logger = Logger(
        subsystem: "com.arunchaitanya.Namaste",
        category: "EditorExtensionClient"
    )

    /// Asks every running editor-extension instance to focus the terminal
    /// whose shell PID matches `pid`. Calls `completion(true)` as soon as
    /// any one instance returns 200, or `completion(false)` when every
    /// endpoint has responded without success.
    ///
    /// - Parameters:
    ///   - pid: shell PID captured by the hook (from `event.ppid`)
    ///   - cwd: working directory of the CC session
    /// - Parameter completion: called once, on a URLSession background
    ///   thread, with the final result.
    static func focusTerminal(
        pid: Int,
        cwd: String,
        completion: @escaping (Bool) -> Void
    ) {
        let endpoints = Secrets.readAllExtensionEndpoints()
        if endpoints.isEmpty {
            logger.log("No editor extension endpoints registered")
            completion(false)
            return
        }
        guard let secret = Secrets.readSecret() else {
            logger.log("No shared secret available")
            completion(false)
            return
        }

        logger.log("Fanning out /focus to \(endpoints.count, privacy: .public) endpoint(s) for pid=\(pid, privacy: .public)")

        // Order endpoints so the one whose workspace contains `cwd` is
        // queried first. In practice this is almost always the right
        // answer — but we don't rely on it, we also query the rest in case
        // our guess is wrong (e.g. multi-root workspace, detached terminal
        // in a different window).
        let (preferred, rest) = partition(endpoints: endpoints, for: cwd)
        let ordered = preferred + rest

        // Shared state across all requests. Protected by the URLSession
        // completion queue being serial per task — we only need to race
        // the "first success" flag, so an atomic-ish Bool behind a lock is
        // enough. Swift doesn't give us an easy atomic, so we use a
        // DispatchQueue for mutual exclusion. This runs at most ~20 times
        // total, so contention is zero.
        let stateQueue = DispatchQueue(label: "com.arunchaitanya.Namaste.EditorExtensionClient.state")
        var done = false
        var pending = ordered.count

        for endpoint in ordered {
            sendFocusRequest(
                endpoint: endpoint,
                secret: secret,
                pid: pid,
                cwd: cwd
            ) { ok in
                stateQueue.async {
                    if done {
                        return
                    }
                    if ok {
                        done = true
                        logger.log("Endpoint port=\(endpoint.port, privacy: .public) pid=\(endpoint.pid, privacy: .public) focused terminal")
                        completion(true)
                        return
                    }
                    pending -= 1
                    if pending == 0 {
                        done = true
                        logger.log("All \(ordered.count, privacy: .public) endpoints failed to focus pid=\(pid, privacy: .public)")
                        completion(false)
                    }
                }
            }
        }
    }

    // MARK: - Helpers

    /// Splits `endpoints` into (preferred, rest) so that any endpoint
    /// whose workspaceFolders contain `cwd` (as a prefix) is queried first.
    /// Tie-broken by longest-prefix match — a monorepo root should lose
    /// to a package directory under it.
    private static func partition(
        endpoints: [Secrets.ExtensionEndpoint],
        for cwd: String
    ) -> (preferred: [Secrets.ExtensionEndpoint], rest: [Secrets.ExtensionEndpoint]) {
        let normalizedCwd = (cwd as NSString).standardizingPath
        var scored: [(Secrets.ExtensionEndpoint, Int)] = []
        var rest: [Secrets.ExtensionEndpoint] = []
        for ep in endpoints {
            var bestMatchLen = 0
            for folder in ep.workspaceFolders {
                let normalized = (folder as NSString).standardizingPath
                if normalizedCwd == normalized || normalizedCwd.hasPrefix(normalized + "/") {
                    bestMatchLen = max(bestMatchLen, normalized.count)
                }
            }
            if bestMatchLen > 0 {
                scored.append((ep, bestMatchLen))
            } else {
                rest.append(ep)
            }
        }
        let preferred = scored.sorted { $0.1 > $1.1 }.map { $0.0 }
        return (preferred, rest)
    }

    private static func sendFocusRequest(
        endpoint: Secrets.ExtensionEndpoint,
        secret: String,
        pid: Int,
        cwd: String,
        completion: @escaping (Bool) -> Void
    ) {
        guard let url = URL(string: "http://127.0.0.1:\(endpoint.port)/focus") else {
            completion(false)
            return
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(secret, forHTTPHeaderField: "X-Namaste-Secret")
        // 800ms per request. We query in parallel, so total time stays
        // bounded regardless of how many stale endpoints exist.
        req.timeoutInterval = 0.8

        let payload: [String: Any] = ["pid": pid, "cwd": cwd]
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)

        let task = URLSession.shared.dataTask(with: req) { _, response, error in
            if error != nil {
                completion(false)
                return
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            completion(status == 200)
        }
        task.resume()
    }
}
