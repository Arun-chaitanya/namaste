#!/usr/bin/env bash
#
# install.sh — one-shot installer for Namaste
#
# Builds and installs everything:
#   1. The Swift menu bar app           -> /Applications/Namaste.app
#   2. The Cursor companion extension   -> Cursor (if installed)
#   3. The VS Code companion extension  -> VS Code (if installed)
#
# The Swift app takes care of the Claude Code hook installation on first
# launch (it patches ~/.claude/settings.json and drops the shell hook into
# ~/.claude/hooks/namaste-hook.sh). You don't need to do anything manual.
#
# Run from the repo root:
#     bash install.sh
#
# Re-runnable. Safe to run again after pulling updates.
#

set -euo pipefail

# --- pretty output --------------------------------------------------------

BOLD=$(printf '\033[1m')
DIM=$(printf '\033[2m')
RED=$(printf '\033[31m')
GREEN=$(printf '\033[32m')
YELLOW=$(printf '\033[33m')
BLUE=$(printf '\033[34m')
RESET=$(printf '\033[0m')

step()    { printf "\n%s==>%s %s%s%s\n" "$BLUE" "$RESET" "$BOLD" "$*" "$RESET"; }
ok()      { printf "  %s✓%s %s\n" "$GREEN" "$RESET" "$*"; }
warn()    { printf "  %s!%s %s\n" "$YELLOW" "$RESET" "$*"; }
fail()    { printf "  %s✗%s %s\n" "$RED" "$RESET" "$*" >&2; exit 1; }
note()    { printf "  %s%s%s\n" "$DIM" "$*" "$RESET"; }

# --- preflight ------------------------------------------------------------

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$REPO_ROOT"

if [ "$(uname -s)" != "Darwin" ]; then
  fail "Namaste is macOS-only (uname=$(uname -s))."
fi

step "Checking required tools"

need() {
  local cmd="$1"; local hint="$2"
  if command -v "$cmd" >/dev/null 2>&1; then
    ok "$cmd ($(command -v "$cmd"))"
  else
    fail "$cmd not found. $hint"
  fi
}

need xcodebuild "Install Xcode from the App Store."
need npm        "Install Node.js 20+: https://nodejs.org/ (or brew install node)."
need node       "Install Node.js 20+: https://nodejs.org/ (or brew install node)."

if command -v xcodegen >/dev/null 2>&1; then
  ok "xcodegen ($(command -v xcodegen))"
else
  warn "xcodegen not found — will skip regenerating Namaste.xcodeproj."
  note "Install with: brew install xcodegen"
fi

# --- editor detection (at least one of cursor/code must be installed) -----

HAS_CURSOR=0; HAS_VSCODE=0
if command -v cursor >/dev/null 2>&1; then HAS_CURSOR=1; ok "cursor CLI found"; fi
if command -v code   >/dev/null 2>&1; then HAS_VSCODE=1; ok "code CLI found";   fi

if [ $HAS_CURSOR -eq 0 ] && [ $HAS_VSCODE -eq 0 ]; then
  warn "Neither \`cursor\` nor \`code\` CLIs found in PATH."
  note "Install one of them via:"
  note "  Cursor:  Command Palette -> \"Shell Command: Install 'cursor' command in PATH\""
  note "  VS Code: Command Palette -> \"Shell Command: Install 'code' command in PATH\""
  note "Continuing anyway — extension install will be skipped."
fi

# --- 1. Swift app ---------------------------------------------------------

step "Building the Swift app"

if command -v xcodegen >/dev/null 2>&1; then
  xcodegen > /dev/null
  ok "Regenerated Namaste.xcodeproj from project.yml"
fi

BUILD_DIR="$REPO_ROOT/build"
mkdir -p "$BUILD_DIR"
xcodebuild \
  -project Namaste.xcodeproj \
  -scheme Namaste \
  -configuration Debug \
  -derivedDataPath "$BUILD_DIR" \
  build \
  > "$BUILD_DIR/xcodebuild.log" 2>&1 \
  || { tail -30 "$BUILD_DIR/xcodebuild.log"; fail "xcodebuild failed. Full log: $BUILD_DIR/xcodebuild.log"; }

APP_BUNDLE="$BUILD_DIR/Build/Products/Debug/Namaste.app"
[ -d "$APP_BUNDLE" ] || fail "Expected build output at $APP_BUNDLE but it's not there."
ok "Build succeeded"

step "Installing Namaste.app"

# Stop any running instance cleanly before replacing.
if pgrep -f "Namaste.app/Contents/MacOS/Namaste" >/dev/null 2>&1; then
  note "Stopping running Namaste instance…"
  pkill -f "Namaste.app/Contents/MacOS/Namaste" || true
  sleep 1
fi

rm -rf /Applications/Namaste.app
cp -R "$APP_BUNDLE" /Applications/
ok "Copied to /Applications/Namaste.app"

open /Applications/Namaste.app
ok "Launched — look for the bell icon in your menu bar"

# Give the app a moment to write the port file + install hooks.
sleep 2

# --- 2. Extension build ---------------------------------------------------

step "Building the companion extension"

pushd extension > /dev/null

if [ ! -d node_modules ]; then
  npm install --silent
  ok "Installed npm dependencies"
else
  npm install --silent
  ok "npm dependencies up to date"
fi

npm run compile --silent
ok "Compiled TypeScript"

npx --yes vsce package --out namaste-focus.vsix --allow-missing-repository > /dev/null
VSIX_PATH="$REPO_ROOT/extension/namaste-focus.vsix"
[ -f "$VSIX_PATH" ] || fail "Expected $VSIX_PATH but vsce didn't produce it."
ok "Packaged namaste-focus.vsix"

popd > /dev/null

# --- 3. Install extension in Cursor / VS Code -----------------------------

install_extension() {
  local cli="$1"
  step "Installing extension into $cli"
  if "$cli" --install-extension "$VSIX_PATH" --force > /dev/null 2>&1; then
    ok "Installed into $cli"
  else
    warn "Failed to install into $cli — run \`$cli --install-extension $VSIX_PATH\` manually."
  fi
}

[ $HAS_CURSOR -eq 1 ] && install_extension cursor
[ $HAS_VSCODE -eq 1 ] && install_extension code

# --- 4. Post-install instructions ----------------------------------------

step "Done"

cat <<EOF

  ${GREEN}${BOLD}Namaste is installed.${RESET}

  ${BOLD}What the app did on first launch${RESET}
    - Registered Claude Code hooks in ~/.claude/settings.json
    - Dropped the shell hook at ~/.claude/hooks/namaste-hook.sh
    - Started a loopback HTTP server for hooks to POST to
    - Asked macOS for notification permission (grant it if you haven't)

  ${BOLD}One more thing${RESET}
    ${YELLOW}Restart every open Cursor / VS Code window${RESET} so each one loads
    the new extension instance. After this one restart, everything
    reconnects automatically on future launches.

  ${BOLD}Try it${RESET}
    Open a terminal in Cursor, run \`claude\` in any project, let it
    finish a turn — you'll get a native notification. Click it, and
    you'll jump straight back to that terminal tab.

  ${BOLD}Uninstall${RESET}
    - App:       menu bar bell icon -> Uninstall hooks -> Quit Namaste
    - Extension: cursor --uninstall-extension arunchaitanya.namaste-focus
                 code   --uninstall-extension arunchaitanya.namaste-focus

EOF
