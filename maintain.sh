#!/bin/bash
# Two-tier quality gate for Watch Me Sleep:
#   ./maintain.sh            fast commit gate (SwiftLint + swift test)
#   ./maintain.sh --release  full release gate (or GATE_RELEASE=1): adds release .app bundle build
# Shared by translate-like-me, watch-me-sleep and rota (claude-config docs/macos-apps.md, "Shared files").

set -euo pipefail
cd "$(dirname "$0")"

MODE="commit"
for arg in "$@"; do
  case "$arg" in
    --release) MODE="release" ;;
    *) echo "usage: $0 [--release]" >&2; exit 2 ;;
  esac
done
if [ "${GATE_RELEASE:-0}" = "1" ] || [ "$MODE" = "release" ]; then
  MODE="release"
  export GATE_RELEASE=1
fi

SWIFT_JOBS="${SWIFT_JOBS:-4}"

run_in_gate_slot() {
  if [ -x "$HOME/.claude/bin/gate-slot.py" ]; then
    "$HOME/.claude/bin/gate-slot.py" gate -- "$@"
  else
    "$@"
  fi
}

command -v swiftlint >/dev/null 2>&1 ||
    { echo "error: swiftlint is not installed (brew install swiftlint)" >&2; exit 1; }
swiftlint lint --fix
# `--fix` prints only what it corrected; fail on what it could not fix, as CI does.
swiftlint lint --strict --quiet

# The release bundle runs on --release (assembly, actool, Sparkle embedding,
# signing, and SDK stamp check); ordinary commit gates stop after swift test.
if [ "$MODE" = "release" ]; then
  run_in_gate_slot bash -c 'set -euo pipefail; swift test -j "$1" && ./create-app.sh' _ "$SWIFT_JOBS"
else
  run_in_gate_slot swift test -j "$SWIFT_JOBS"
  echo "Skipping release .app bundle build (use --release or GATE_RELEASE=1 for ./create-app.sh)"
fi
