//
//  ProcessTree.swift
//  Namaste
//
//  Walks the process tree via sysctl so we can answer: "given the shell PID
//  that ran the hook, what's the PID of the terminal/IDE app that owns it?"
//  Used by Frontmost for the suppression check.
//

import Darwin
import Foundation
import os.log

enum ProcessTree {
    private static let logger = Logger(subsystem: "com.arunchaitanya.Namaste", category: "ProcessTree")

    /// Returns (pid, ppid, comm) for every running BSD process. Comm is the
    /// short command name (<= 16 chars), which is enough to recognize
    /// Terminal, iTerm2, Code, Cursor, etc.
    static func snapshot() -> [Entry] {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        var size: Int = 0

        // First sysctl call: ask how many bytes we need.
        if sysctl(&mib, 4, nil, &size, nil, 0) < 0 {
            logger.error("sysctl sizing failed")
            return []
        }

        // Allocate and fetch. We may need to retry if processes come and go
        // between the two calls.
        var buffer = [UInt8](repeating: 0, count: size)
        if sysctl(&mib, 4, &buffer, &size, nil, 0) < 0 {
            logger.error("sysctl fetch failed")
            return []
        }

        let count = size / MemoryLayout<kinfo_proc>.stride
        var entries: [Entry] = []
        entries.reserveCapacity(count)

        buffer.withUnsafeBytes { raw in
            let base = raw.bindMemory(to: kinfo_proc.self).baseAddress!
            for i in 0..<count {
                var proc = base[i]
                let pid = Int(proc.kp_proc.p_pid)
                let ppid = Int(proc.kp_eproc.e_ppid)
                // Capture size into a local before taking an inout pointer —
                // Swift's exclusivity checker forbids reading p_comm while
                // we also hold &p_comm.
                let commSize = MemoryLayout.size(ofValue: proc.kp_proc.p_comm)
                let comm = withUnsafePointer(to: &proc.kp_proc.p_comm) { ptr -> String in
                    ptr.withMemoryRebound(to: CChar.self, capacity: commSize) {
                        String(cString: $0)
                    }
                }
                entries.append(Entry(pid: pid, ppid: ppid, comm: comm))
            }
        }
        return entries
    }

    /// Walks from `startPid` up the parent chain. Returns the first ancestor
    /// whose `comm` matches any of the known terminal/IDE names in the
    /// registry. Returns nil if we hit pid 1 without a match, or if startPid
    /// isn't found.
    static func findTerminalAncestor(startPid: Int, in entries: [Entry]) -> Entry? {
        // Index by pid for O(1) parent lookup.
        var byPid: [Int: Entry] = [:]
        byPid.reserveCapacity(entries.count)
        for e in entries { byPid[e.pid] = e }

        var current: Entry? = byPid[startPid]
        var hops = 0
        while let c = current, c.pid > 1, hops < 64 {
            if TerminalRegistry.isTerminalComm(c.comm) {
                return c
            }
            current = byPid[c.ppid]
            hops += 1
        }
        return nil
    }

    struct Entry: Sendable {
        let pid: Int
        let ppid: Int
        let comm: String
    }
}
