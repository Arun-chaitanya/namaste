#!/bin/bash
#
# namaste-hook.sh
#
# Claude Code hook script. Called by Claude Code for Stop and Notification
# events. Reads the hook JSON on stdin, captures a few env vars to help the
# app identify which terminal/window is running CC, and POSTs it all to the
# Namaste app running on the loopback interface.
#
# Fire-and-forget: never blocks Claude Code even if the app is not running.
#
# Installed by the Namaste app into ~/.claude/hooks/ and wired up in
# ~/.claude/settings.json.
#

set -u

# Where the app writes its runtime metadata.
APP_SUPPORT="${HOME}/Library/Application Support/Namaste"
PORT_FILE="${APP_SUPPORT}/port"
SECRET_FILE="${APP_SUPPORT}/secret"

# If the app has never run, bail silently. Claude Code shouldn't be
# interrupted by our plumbing.
[ -r "${PORT_FILE}" ] || exit 0
[ -r "${SECRET_FILE}" ] || exit 0

PORT="$(cat "${PORT_FILE}" 2>/dev/null)"
SECRET="$(cat "${SECRET_FILE}" 2>/dev/null)"
[ -n "${PORT}" ] || exit 0
[ -n "${SECRET}" ] || exit 0

# Read the hook payload from stdin. Claude Code gives us JSON with fields
# like hook_event_name, cwd, transcript_path, message (for Notification).
PAYLOAD="$(cat)"

# Helper: extract a top-level string field from the payload JSON using
# python3 (always present on macOS). Returns empty string on miss.
extract() {
    local key="$1"
    printf '%s' "${PAYLOAD}" | /usr/bin/python3 -c "
import json, sys
try:
    d = json.load(sys.stdin)
    v = d.get('$key', '')
    if not isinstance(v, str):
        v = str(v) if v is not None else ''
    print(v)
except Exception:
    pass
" 2>/dev/null
}

HOOK_EVENT="$(extract hook_event_name)"
HOOK_CWD="$(extract cwd)"
HOOK_MSG="$(extract message)"

# Map Claude Code event name -> our EventKind.
case "${HOOK_EVENT}" in
    Stop|SubagentStop)
        KIND="stop"
        ;;
    Notification)
        KIND="notification"
        ;;
    *)
        # Unknown event; don't bother the app.
        exit 0
        ;;
esac

# Fall back to $PWD if the payload didn't carry cwd.
CWD="${HOOK_CWD:-${PWD:-}}"

# Best-effort terminal identification.
TTY_PATH="$(tty 2>/dev/null || true)"
PPID_VAL="${PPID:-0}"
TERM_PROG="${TERM_PROGRAM:-}"
ITERM_SESS="${ITERM_SESSION_ID:-}"

# Build JSON using python3 so we get proper escaping.
JSON="$(/usr/bin/python3 -c "
import json, sys
print(json.dumps({
    'kind': '${KIND}',
    'cwd': sys.argv[1],
    'body': sys.argv[2] or None,
    'term_program': sys.argv[3] or None,
    'tty': sys.argv[4] or None,
    'ppid': int(sys.argv[5]) if sys.argv[5].isdigit() else None,
    'iterm_session_id': sys.argv[6] or None,
}))
" "${CWD}" "${HOOK_MSG}" "${TERM_PROG}" "${TTY_PATH}" "${PPID_VAL}" "${ITERM_SESS}" 2>/dev/null)"

[ -n "${JSON}" ] || exit 0

# POST to the app. Short connect timeout so we never wedge Claude Code if the
# app crashed. Output discarded.
/usr/bin/curl \
    --silent \
    --show-error \
    --max-time 2 \
    --connect-timeout 1 \
    -H "Content-Type: application/json" \
    -H "X-Namaste-Secret: ${SECRET}" \
    --data-binary "${JSON}" \
    "http://127.0.0.1:${PORT}/event" \
    >/dev/null 2>&1 &

# Detach the curl so we exit immediately regardless of network latency.
disown 2>/dev/null || true
exit 0
