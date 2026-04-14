# Namaste

A macOS menu bar app + Cursor/VS Code companion extension that shows a
native notification whenever Claude Code finishes a task or asks for your
attention — and brings you back to the **exact terminal tab** the session
ran in, even when it's in a background Cursor window on another Space.

## What it does

- Listens for Claude Code `Stop` and `Notification` hook events.
- Shows a macOS notification with the project folder name and the event.
- Clicking the notification:
  - Activates the editor (cross-Space, cross-full-screen via Launch Services)
  - Raises the **specific Cursor/VS Code window** for the project (via the
    editor's CLI — `cursor <cwd>` / `code <cwd>`)
  - Selects the **exact integrated terminal tab** where Claude Code is
    running (via a companion extension that matches on shell PID)
- Suppresses notifications when you're already looking at the CC session.
- `Notification` events use `.timeSensitive` so they punch through Focus
  Mode.

That's the whole thing. No notch UI, no session manager, no tmux
integration, no settings panel.

## Why it's two pieces

Neither half of this can do the whole job alone, and the split is forced
by macOS and VS Code API boundaries — not by choice:

| Capability | Lives in |
|---|---|
| Receive Claude Code hooks | Swift app (hooks are shell scripts that POST to a long-running process) |
| Show macOS notifications | Swift app (extensions can't post system notifications) |
| Receive notification clicks | Swift app (macOS delivers clicks to app bundles, not extensions) |
| Activate editor across Spaces / full-screen | Swift app (Launch Services is macOS-only) |
| Raise a specific editor window | Swift app (via `cursor <cwd>` subprocess — the VS Code extension API deliberately does not expose "raise my window", see [microsoft/vscode#51078](https://github.com/microsoft/vscode/issues/51078)) |
| Enumerate integrated terminals | Extension (`vscode.window.terminals` is editor-internal) |
| Map terminals to shell PIDs | Extension (`Terminal.processId`) |
| Focus a specific terminal tab | Extension (`terminal.show()` — no external equivalent exists) |

The **shell PID** is the bridge: the hook captures it, the Swift app
forwards it to the extension, the extension finds the matching terminal
and focuses it.

## Install (one command)

```bash
git clone https://github.com/Arun-chaitanya/namaste.git
cd namaste
bash install.sh
```

That's it. `install.sh` builds the Swift app, copies it to
`/Applications/`, launches it (which patches
`~/.claude/settings.json` with the right hooks), then builds and
installs the companion extension into Cursor *and* VS Code if either
is present. Re-runnable — pull changes, run again.

After install, **restart every open Cursor / VS Code window once** so
each one loads its own extension instance. After that one restart,
everything reconnects automatically on future launches.

### Requirements

- macOS 15.0+ (Sequoia or newer)
- Xcode 16+ (for `xcodebuild`)
- Node.js 20+ and npm
- Claude Code CLI (with hooks support)
- Cursor and/or VS Code with the `cursor` / `code` shell command in PATH
  (Command Palette → "Shell Command: Install 'cursor' command in PATH")
- Optional: `xcodegen` (`brew install xcodegen`) — regenerates
  `Namaste.xcodeproj` from `project.yml`

### Manual build (if you'd rather do it by hand)

<details>
<summary>Swift app + extension, step by step</summary>

```bash
# Swift app
xcodegen                                          # generates Namaste.xcodeproj
xcodebuild -scheme Namaste -configuration Debug build
cp -R ~/Library/Developer/Xcode/DerivedData/Namaste-*/Build/Products/Debug/Namaste.app /Applications/
open /Applications/Namaste.app

# Extension
cd extension
npm install
npm run compile
npx vsce package --out namaste-focus.vsix
cursor --install-extension namaste-focus.vsix    # or `code --install-extension ...`
```

</details>

## First launch

On first run of the Swift app:

1. Generates a shared secret and port file at
   `~/Library/Application Support/Namaste/`.
2. Starts an HTTP server on `127.0.0.1:52893` for the hook to POST to.
3. Patches `~/.claude/settings.json` to add `Stop` and `Notification` hooks.
4. Installs `~/.claude/hooks/namaste-hook.sh`.
5. Asks you for notification permission.

When you open Cursor/VS Code with the extension installed:

1. Each Cursor window starts its own extension instance on a random port.
2. Each instance writes its port + workspace folders to
   `~/Library/Application Support/Namaste/extension-ports/<pid>.json`.
3. The Swift app fans out `/focus` requests to every port on click and
   the one owning the matching terminal returns 200.

## How a click resolves — the three scenarios

1. **Same project, different terminal tab inside it, Cursor already in
   front.** Click → extension selects the right tab inside the already-visible
   window. (No window raising needed.)
2. **Same project, you're in a different app (Teams/Finder/full-screen on
   another Space).** Click → Launch Services pulls Cursor across → the
   project's window happens to be the last-focused one → extension selects
   the right tab.
3. **You've switched Cursor to a *different* project, then switched to
   another app.** Click → Launch Services pulls Cursor across → Swift app
   runs `cursor <cwd>` which raises the specific window for the notifying
   project → extension selects the right tab inside that now-front window.

## Uninstall

Swift app: menu bar icon → **Uninstall hooks**. Removes the hook script
and strips our entries from `~/.claude/settings.json` without touching
unrelated hooks.

Extension: `cursor --uninstall-extension arunchaitanya.namaste-focus`

## Repository layout

```
.
├── Namaste/              # Swift app source
│   ├── AppDelegate.swift
│   ├── HookServer.swift         # loopback HTTP server the hook POSTs to
│   ├── HookInstaller.swift      # idempotent patching of ~/.claude/settings.json
│   ├── Notifier.swift           # UNUserNotificationCenter wrapper
│   ├── Focusers/
│   │   ├── FocusRouter.swift    # routes clicks based on process tree walk
│   │   ├── VSCodeFocuser.swift  # three-layer Cursor/VS Code focus path
│   │   ├── EditorExtensionClient.swift  # fan-out HTTP client to extensions
│   │   └── …
│   └── Resources/
│       └── namaste-hook.sh      # installed into ~/.claude/hooks/
├── extension/            # Cursor/VS Code companion extension (TypeScript)
│   ├── src/extension.ts         # HTTP server + terminal.show() lookup
│   ├── package.json
│   └── tsconfig.json
├── project.yml           # xcodegen spec for the Swift app
├── LICENSE               # Apache 2.0
├── NOTICE                # attribution for code borrowed from claude-island
└── README.md             # you are here
```

## Credits

The approach for patching `~/.claude/settings.json` idempotently is
adapted from [claude-island](https://github.com/farouqaldori/claude-island)
(Apache 2.0). See `NOTICE` for details.

## License

Apache 2.0.
