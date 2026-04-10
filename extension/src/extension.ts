//
// Namaste Focus — VS Code / Cursor companion extension
//
// Runs a tiny loopback HTTP server inside the editor. When the user clicks a
// Claude Code notification, the Namaste macOS app:
//
//   1. Activates the editor (Launch Services across Spaces).
//   2. POSTs { pid, cwd } to this extension.
//
// The extension walks `vscode.window.terminals`, finds the one whose
// `processId` matches, and calls `terminal.show()`. The result is exact
// per-tab focus — something the macOS Accessibility API cannot provide on
// Electron apps because Cursor does not expose window/tab structure to AX.
//
// Security: authenticated by a shared secret stored alongside the Namaste
// app's other runtime metadata. No auth = no focus.
//
// Port discovery: the extension writes the bound port to a file in the same
// directory so Namaste can find it at click time.
//

import * as vscode from "vscode";
import * as http from "http";
import * as fs from "fs";
import * as path from "path";
import * as os from "os";

//
// Paths. Shared with the Namaste Swift app via
// `~/Library/Application Support/Namaste/`.
//
const SUPPORT_DIR = path.join(
    os.homedir(),
    "Library",
    "Application Support",
    "Namaste"
);
const SECRET_FILE = path.join(SUPPORT_DIR, "secret");

// Directory where every running extension instance writes its own port file.
// One file per Cursor window, because `vscode.window.terminals` is scoped to
// the window an extension activates in. Namaste fans a /focus request out to
// every port file in this directory; whichever instance owns the matching
// terminal returns 200.
const EXTENSION_PORTS_DIR = path.join(SUPPORT_DIR, "extension-ports");

// Legacy single-file path from v0.1.0. We delete it on activation if present
// so stale state can't trick Namaste into only querying one window.
const LEGACY_EXTENSION_PORT_FILE = path.join(SUPPORT_DIR, "extension-port");

// Each extension instance gets a stable-ish identifier used in its port
// file name. `process.pid` is unique within a single Cursor run and changes
// if the window is closed and reopened, which is exactly what we want.
const INSTANCE_ID = `${process.pid}`;
const INSTANCE_PORT_FILE = path.join(
    EXTENSION_PORTS_DIR,
    `${INSTANCE_ID}.json`
);

// Header Namaste uses for the shared secret on the /focus request.
const SECRET_HEADER = "x-namaste-secret";

let server: http.Server | undefined;
let outputChannel: vscode.OutputChannel | undefined;

// History of terminal lifecycle events we've witnessed. Useful for debugging
// cases where `vscode.window.terminals` is unexpectedly empty or partial —
// this tells us whether we got any open/close events at all.
interface TerminalEvent {
    at: string;
    kind: "open" | "close" | "snapshot-at-activate";
    name: string;
    pid?: number;
}
const terminalEvents: TerminalEvent[] = [];

function recordEvent(
    kind: TerminalEvent["kind"],
    terminal: vscode.Terminal
): void {
    // processId is a Thenable, so resolve it asynchronously without blocking.
    const stamp = new Date().toISOString();
    const entry: TerminalEvent = { at: stamp, kind, name: terminal.name };
    terminalEvents.push(entry);
    (async () => {
        try {
            entry.pid = await terminal.processId;
        } catch {
            // leave pid undefined
        }
        log(`${kind} terminal="${terminal.name}" pid=${entry.pid ?? "?"}`);
    })();
}

function log(message: string): void {
    const stamp = new Date().toISOString();
    const line = `[${stamp}] ${message}`;
    if (outputChannel) {
        outputChannel.appendLine(line);
    }
    console.log(`[namaste-focus] ${line}`);
}

//
// Reads the shared secret that Namaste wrote on its first launch. If it
// doesn't exist yet, we still start the server but every request will be
// rejected — on purpose. The user is expected to have installed Namaste
// first.
//
function loadSecret(): string | undefined {
    try {
        const raw = fs.readFileSync(SECRET_FILE, "utf8").trim();
        return raw.length > 0 ? raw : undefined;
    } catch {
        return undefined;
    }
}

//
// Writes our bound port to a per-instance file in `extension-ports/`. The
// contents are JSON so we can carry workspace metadata alongside the port —
// Namaste uses that metadata to short-circuit the fan-out, sending /focus
// only to the instance whose workspace contains the CC session's cwd.
//
// One file per Cursor window. Files from crashed/killed instances are
// cleaned up lazily on Namaste's side (a stale port file just means one
// extra 404 response).
//
interface PortFileContents {
    port: number;
    pid: number;
    workspaceFolders: string[];
    createdAt: string;
}

function writeExtensionPort(port: number): void {
    try {
        fs.mkdirSync(EXTENSION_PORTS_DIR, { recursive: true });
        const workspaceFolders =
            vscode.workspace.workspaceFolders?.map((w) => w.uri.fsPath) ?? [];
        const contents: PortFileContents = {
            port,
            pid: process.pid,
            workspaceFolders,
            createdAt: new Date().toISOString(),
        };
        fs.writeFileSync(INSTANCE_PORT_FILE, JSON.stringify(contents), {
            mode: 0o644,
        });
        log(
            `Wrote port ${port} to ${INSTANCE_PORT_FILE} ` +
                `(workspaceFolders=${JSON.stringify(workspaceFolders)})`
        );
    } catch (err) {
        log(`Failed to write extension port file: ${err}`);
    }
}

//
// Best-effort removal of the legacy single-file port path from v0.1.0.
// Runs on activation. If the file exists, it was left behind by the old
// extension version and can only confuse Namaste — delete it.
//
function cleanLegacyPortFile(): void {
    try {
        fs.unlinkSync(LEGACY_EXTENSION_PORT_FILE);
        log(`Removed legacy port file ${LEGACY_EXTENSION_PORT_FILE}`);
    } catch {
        // not there, fine
    }
}

//
// Finds the terminal whose shell PID matches `pid`, or undefined if none.
// `Terminal.processId` is a Thenable<number>, so we await each in sequence.
// With typical CC usage (< 20 terminals total) the latency is unmeasurable.
//
async function findTerminalByPid(
    pid: number
): Promise<vscode.Terminal | undefined> {
    for (const terminal of vscode.window.terminals) {
        try {
            const tpid = await terminal.processId;
            if (tpid === pid) {
                return terminal;
            }
        } catch {
            // Terminal may have died; skip.
        }
    }
    return undefined;
}

//
// Best-effort: if direct PID match fails, walk up the parent chain to find a
// terminal whose shell is an *ancestor* of `pid`. This handles the case where
// Claude Code forked a subshell (e.g. running a bash wrapper) — the hook
// script's PPID is the wrapper, but the terminal's processId is the outer
// shell. We use /bin/ps to walk up the chain.
//
async function findTerminalByAncestorPid(
    pid: number
): Promise<vscode.Terminal | undefined> {
    const ancestors = new Set<number>();
    let current: number | undefined = pid;

    // Walk up at most 10 parents; deeper than that is almost certainly a bug
    // in our walk logic, not a real shell chain.
    for (let i = 0; i < 10 && current && current > 1; i++) {
        ancestors.add(current);
        current = await getParentPid(current);
    }

    for (const terminal of vscode.window.terminals) {
        try {
            const tpid = await terminal.processId;
            if (typeof tpid === "number" && ancestors.has(tpid)) {
                return terminal;
            }
        } catch {
            // ignore
        }
    }
    return undefined;
}

//
// Returns the parent PID of `pid` using `ps`. Returns undefined on failure.
//
function getParentPid(pid: number): Promise<number | undefined> {
    return new Promise((resolve) => {
        try {
            const { exec } = require("child_process") as typeof import("child_process");
            exec(`/bin/ps -o ppid= -p ${pid}`, (err: unknown, stdout: string) => {
                if (err) {
                    resolve(undefined);
                    return;
                }
                const ppid = parseInt(stdout.trim(), 10);
                resolve(Number.isFinite(ppid) && ppid > 0 ? ppid : undefined);
            });
        } catch {
            resolve(undefined);
        }
    });
}

//
// Request handler. Parses JSON body, verifies secret, looks up terminal,
// focuses it.
//
async function handleRequest(
    req: http.IncomingMessage,
    res: http.ServerResponse
): Promise<void> {
    const url = req.url || "/";

    // Health check — Namaste uses this to verify the extension is alive.
    if (req.method === "GET" && url === "/health") {
        res.writeHead(200, { "Content-Type": "text/plain" });
        res.end("ok");
        return;
    }

    // Diagnostic: dump what terminals the extension can see AND the history
    // of open/close events we've witnessed. Unauthenticated because it's a
    // one-off troubleshooting endpoint and only runs on the loopback
    // interface.
    if (req.method === "GET" && url === "/debug/terminals") {
        const rows: Array<{ name: string; pid: number | undefined }> = [];
        for (const terminal of vscode.window.terminals) {
            try {
                const tpid = await terminal.processId;
                rows.push({ name: terminal.name, pid: tpid });
            } catch {
                rows.push({ name: terminal.name, pid: undefined });
            }
        }
        res.writeHead(200, { "Content-Type": "application/json" });
        res.end(
            JSON.stringify(
                {
                    activeCount: rows.length,
                    activeTerminals: rows,
                    eventCount: terminalEvents.length,
                    events: terminalEvents,
                },
                null,
                2
            )
        );
        return;
    }

    if (req.method !== "POST" || url !== "/focus") {
        res.writeHead(404, { "Content-Type": "text/plain" });
        res.end("not found");
        return;
    }

    // Shared-secret check. Case-insensitive header lookup because Node
    // lowercases them, but belt and braces.
    const providedSecret =
        (req.headers[SECRET_HEADER] as string | undefined) ||
        (req.headers[SECRET_HEADER.toLowerCase()] as string | undefined);
    const expectedSecret = loadSecret();
    if (!expectedSecret || providedSecret !== expectedSecret) {
        log("Rejected /focus — bad or missing secret");
        res.writeHead(401, { "Content-Type": "text/plain" });
        res.end("unauthorized");
        return;
    }

    // Read JSON body.
    let body = "";
    req.on("data", (chunk: Buffer) => {
        body += chunk.toString();
        if (body.length > 64 * 1024) {
            // Absurd payload; kill.
            req.destroy();
        }
    });
    req.on("end", async () => {
        let payload: { pid?: number; cwd?: string };
        try {
            payload = JSON.parse(body);
        } catch {
            res.writeHead(400, { "Content-Type": "text/plain" });
            res.end("bad json");
            return;
        }

        const pid = payload.pid;
        if (typeof pid !== "number") {
            res.writeHead(400, { "Content-Type": "text/plain" });
            res.end("missing pid");
            return;
        }

        log(`/focus pid=${pid} cwd=${payload.cwd ?? "<none>"}`);

        // Exact match first.
        let terminal = await findTerminalByPid(pid);

        // Fall back to ancestor walk if no direct match. This happens when
        // the hook's PPID points at a subshell the hook forked, not the
        // terminal's own shell.
        if (!terminal) {
            terminal = await findTerminalByAncestorPid(pid);
            if (terminal) {
                log(`Matched terminal via ancestor walk`);
            }
        }

        if (terminal) {
            // preserveFocus=false: actually focus, don't just reveal.
            terminal.show(false);
            // Ask VS Code to also focus the terminal view. On macOS this
            // tends to trigger Electron's BrowserWindow.focus() as a side
            // effect, which can pull the window to the front — something
            // no extension API can do directly (microsoft/vscode#51078 is
            // closed as out-of-scope). Best-effort: if the command doesn't
            // exist or fails, we still return 200 and the user at least
            // gets the correct tab selected inside the window.
            try {
                await vscode.commands.executeCommand(
                    "workbench.action.terminal.focus"
                );
            } catch (err) {
                log(`terminal.focus command failed: ${err}`);
            }
            log(`Focused terminal "${terminal.name}"`);
            res.writeHead(200, { "Content-Type": "text/plain" });
            res.end("ok");
        } else {
            log(`No terminal matched pid=${pid}`);
            res.writeHead(404, { "Content-Type": "text/plain" });
            res.end("no terminal");
        }
    });
}

//
// Tries to bind on 127.0.0.1:0 (kernel-assigned port). Returns the bound
// port, or undefined on failure.
//
function startServer(): Promise<number | undefined> {
    return new Promise((resolve) => {
        const httpServer = http.createServer((req, res) => {
            handleRequest(req, res).catch((err) => {
                log(`Handler error: ${err}`);
                try {
                    res.writeHead(500, { "Content-Type": "text/plain" });
                    res.end("error");
                } catch {
                    // response already sent
                }
            });
        });

        httpServer.once("error", (err) => {
            log(`Server error: ${err}`);
            resolve(undefined);
        });

        // Bind to the loopback only — never listen on external interfaces.
        httpServer.listen(0, "127.0.0.1", () => {
            const addr = httpServer.address();
            if (addr && typeof addr === "object") {
                server = httpServer;
                resolve(addr.port);
            } else {
                resolve(undefined);
            }
        });
    });
}

export async function activate(
    context: vscode.ExtensionContext
): Promise<void> {
    outputChannel = vscode.window.createOutputChannel("Namaste Focus");
    context.subscriptions.push(outputChannel);
    log(`Activating (instance pid=${process.pid})`);

    cleanLegacyPortFile();

    const port = await startServer();
    if (port === undefined) {
        log("Failed to start HTTP server; extension is inert");
        return;
    }
    log(`HTTP server listening on 127.0.0.1:${port}`);
    writeExtensionPort(port);

    // Snapshot whatever terminals already existed when we activated. These
    // are terminals the extension was "too late" for — we didn't see their
    // onDidOpenTerminal event. Whether they show up here at all tells us
    // whether the Terminal API is exposing restored/pre-existing terminals.
    log(
        `Activation snapshot: vscode.window.terminals.length = ${vscode.window.terminals.length}`
    );
    for (const t of vscode.window.terminals) {
        recordEvent("snapshot-at-activate", t);
    }

    // Subscribe to future terminal lifecycle events.
    context.subscriptions.push(
        vscode.window.onDidOpenTerminal((t) => recordEvent("open", t))
    );
    context.subscriptions.push(
        vscode.window.onDidCloseTerminal((t) => recordEvent("close", t))
    );

    // Simple status command so the user can verify the extension is alive
    // from Cmd+Shift+P.
    const statusCmd = vscode.commands.registerCommand(
        "namasteFocus.status",
        () => {
            const secretOk = loadSecret() !== undefined;
            const terminalCount = vscode.window.terminals.length;
            vscode.window.showInformationMessage(
                `Namaste Focus active on port ${port}. ` +
                    `Secret ${secretOk ? "loaded" : "missing"}. ` +
                    `Terminals: ${terminalCount}.`
            );
        }
    );
    context.subscriptions.push(statusCmd);

    // Clean up this instance's per-window port file on deactivate.
    context.subscriptions.push({
        dispose: () => {
            try {
                fs.unlinkSync(INSTANCE_PORT_FILE);
            } catch {
                // ignore
            }
        },
    });
}

export function deactivate(): void {
    log("Deactivating");
    if (server) {
        server.close();
        server = undefined;
    }
    try {
        fs.unlinkSync(INSTANCE_PORT_FILE);
    } catch {
        // ignore
    }
}
