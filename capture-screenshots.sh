#!/bin/bash
# Regenerate README screenshots from the signed development bundle.
# Usage: ./capture-screenshots.sh [light|dark|all] (default: all).
# Requires Accessibility and Screen Recording. Uses AX identifiers, never mouse
# coordinates. ScreenCaptureKit composites only the app and a clean backdrop.
# The camera stays off. Appearance overrides apply only to the development app.
set -euo pipefail
cd "$(dirname "$0")"

# Default to a disposable VM. --host is only for host diagnostics agreed with Victor.
AUDIT="${MACAUDIT:-$HOME/Documents/GitHub/claude-config/skills/ui-audit-macos/scripts/macaudit.py}"
if [[ "${1:-}" == --host ]]; then
    shift
    uv run -q "$AUDIT" scope --allow-host
else
    uv run -q "$AUDIT" scope
fi

MODE="${1:-all}"
case "$MODE" in light|dark|all) ;; *) echo "Usage: $0 [light|dark|all]" >&2; exit 2 ;; esac
APP_NAME="Watch Me Sleep Dev"
APP_DIR="$PWD/$APP_NAME.app"
DOMAIN="com.wiltodelta.watchmesleep.dev"
EXECUTABLE="$APP_DIR/Contents/MacOS/WatchMeSleep"
WORK=$(mktemp -d)
PID=""
BACKDROP_PID=""
SAVED_DEFAULTS=false
HAD_DEFAULTS=false
stop_app() {
    [ -n "$PID" ] || return 0
    kill "$PID" 2>/dev/null || true
    for _ in $(seq 1 50); do
        if ! kill -0 "$PID" 2>/dev/null; then PID=""; return 0; fi
        sleep 0.1
    done
    echo "Development app did not exit; defaults backup retained at $WORK/defaults.plist" >&2
    return 1
}
# Keep what a failed run saw (the screen, the app's windows, its AX geometry)
# before the app quits; diagnose from that folder rather than a second run.
save_evidence() {
    [ -n "$PID" ] || return 0
    uv run -q "${MACAUDIT:-$HOME/Documents/GitHub/claude-config/skills/ui-audit-macos/scripts/macaudit.py}" \
        evidence --pid "$PID" --out "${TMPDIR:-/tmp}/watch-me-sleep-capture-failures" --label capture >/dev/null || true
}
cleanup() {
    local status=$?
    [ "$status" = 0 ] || save_evidence
    # Terminating our process disarms its timer and closes its windows.
    stop_app || return 1
    if [ -n "$BACKDROP_PID" ]; then kill "$BACKDROP_PID" 2>/dev/null || true; wait "$BACKDROP_PID" 2>/dev/null || true; fi
    if $SAVED_DEFAULTS; then
        # An import only adds keys, so clear what the capture wrote first.
        defaults delete "$DOMAIN" 2>/dev/null || true
        if $HAD_DEFAULTS; then
            defaults import "$DOMAIN" "$WORK/defaults.plist"
            defaults export "$DOMAIN" "$WORK/restored.plist"
            helper verify-defaults "$WORK/defaults.plist" "$WORK/restored.plist"
        fi
    fi
    rm -rf "$WORK"
}
trap cleanup EXIT
swiftc -O scripts/screenshot-helper.swift -o "$WORK/helper"
helper() { "$WORK/helper" "$@"; }
helper preflight
helper running "$DOMAIN"
if defaults export "$DOMAIN" "$WORK/defaults.plist" 2>/dev/null; then HAD_DEFAULTS=true; fi
SAVED_DEFAULTS=true
./create-app.sh
mkdir -p screenshots

ax() {
    helper preflight
    osascript -e "with timeout of 10 seconds" \
        -e "tell application \"System Events\" to tell (first process whose unix id is $PID) to $1" \
        -e "end timeout"
}
control() { helper press "$PID" "$1"; }

open_panel() {
    for _ in 1 2 3 4; do
        if [ -n "$(helper window "$PID" 360)" ] && [ "$(ax 'count windows')" -ge 1 ]; then return; fi
        ax 'click menu bar item 1 of menu bar 2' >/dev/null
        sleep 0.5
    done
    echo "The panel did not open." >&2; exit 1
}
capture_window() { # name width
    local id
    id=$(helper window "$PID" "$2")
    [ -n "$id" ] || { echo "No $1 window." >&2; exit 1; }
    helper capture "$id" "$BACKDROP_ID" "$WORK/$1$SUFFIX.png"
}
capture_panel() {
    open_panel
    capture_window "$1" 360
}
# Start the development app with a timer length in hours and open its panel.
launch() {
    local args=(-Timer.selectedHours "$1" "${ARGS[@]}")
    helper preflight
    open "$APP_DIR" --args "${args[@]}"
    for _ in $(seq 1 30); do
        PID=$(pgrep -f "^$EXECUTABLE" || true)
        [ -n "$PID" ] && break
        sleep 0.2
    done
    [ -n "$PID" ] || { echo "The development app did not start." >&2; exit 1; }
    helper verify-args "$PID" "${args[@]}"
    sleep 2
    open_panel
}

for THEME in light dark; do
    [ "$MODE" = all ] || [ "$MODE" = "$THEME" ] || continue
    SUFFIX=""
    if [ "$THEME" = dark ]; then SUFFIX=-dark; fi
    helper backdrop "$WORK/backdrop-id" "$THEME" &
    BACKDROP_PID=$!
    for _ in $(seq 1 30); do [ -s "$WORK/backdrop-id" ] && break; sleep 0.1; done
    BACKDROP_ID=$(cat "$WORK/backdrop-id")
    ARGS=(-NightWatch.enabled YES
          -NightWatch.bedtimeStart 1260 -NightWatch.bedtimeEnd 480
          -AutoActivation.checksWithCamera NO -NightWatch.soundChoiceAsked YES
          -NightWatch.keepsSoundPlaying NO -Screenshot.appearance "$THEME"
          -AppleLanguages '(en)' -AppleLocale en_US)
    launch 2
    # Verify that the requested idle state was reached before starting a timer.
    grep -q 'Night watch' <<<"$(ax 'get help of menu bar item 1 of menu bar 2')" || exit 1
    capture_panel manual-timer
    open_panel
    control startTimer
    sleep 1
    grep -q 'running' <<<"$(ax 'get help of menu bar item 1 of menu bar 2')" || exit 1
    capture_panel active-manual-timer
    open_panel
    control stopTimer
    control openSettings
    ax 'set frontmost to true' >/dev/null
    sleep 1
    capture_window settings 500
    stop_app
    # The final minute's warning, from a 72-second timer. The app quits right
    # after the capture, long before the timer would put the Mac to sleep.
    launch 0.02
    control startTimer
    for _ in $(seq 1 60); do
        [ -n "$(helper window "$PID" 320)" ] && break
        sleep 0.5
    done
    sleep 1
    capture_window sleep-warning 320
    stop_app
    kill "$BACKDROP_PID"; wait "$BACKDROP_PID" 2>/dev/null || true; BACKDROP_PID=""
    rm "$WORK/backdrop-id"
    # Publish a complete theme only after every state was captured successfully.
    for NAME in manual-timer active-manual-timer settings sleep-warning; do
        cp "$WORK/$NAME$SUFFIX.png" "screenshots/$NAME$SUFFIX.png"
    done
done
