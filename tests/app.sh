#!/usr/bin/env bash
# Tests for the decisions the app makes by itself (app/Sources), without opening a window.
# Runs in a throwaway home, so your own Wisp settings and history are never read or changed.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d "${TMPDIR:-/tmp}/wisp-app.XXXXXX")"
trap 'rm -rf "$T"; defaults delete app-test >/dev/null 2>&1' EXIT
mkdir -p "$T/src" "$T/home/Library/Preferences"

cp "$ROOT"/app/Sources/*.swift "$T/src/"
sed -i '' 's/^@main$//; s/^@main //' "$T/src/WispApp.swift"
echo "Compiling the app…"
swiftc -parse-as-library -target "$(uname -m)-apple-macos11.0" "$ROOT"/core/Sources/*.swift "$ROOT"/remove/Sources/*.swift "$ROOT"/update/Sources/*.swift \
  "$T"/src/*.swift "$ROOT/tests/app_test.swift" -o "$T/app-test" || exit 1

# A stand-in for the engine: same lock, same messages, touches no files.
cat >"$T/wisp.sh" <<'ENGINE'
#!/bin/bash
lock="$TMPDIR/wisp.lock"
mkdir "$lock" 2>/dev/null || { printf '@@ERROR\tbusy\n'; exit 1; }
trap 'rm -rf "$lock"' EXIT; trap 'exit 130' TERM
args=" $* "; sleep 1
if [[ "$args" == *" --dry-run "* ]]; then
  printf '@@CAT\tlogs\tOld logs\tsafe\t5000\ty\tdoc\tLogs\n@@CAT\ttrash\tEmpty the Trash\tpermanent\t900\tn\ttrash\tTrash\n'
else
  for id in logs trash; do [[ "$args" == *"--only $id "* ]] && printf '@@CATDONE\t%s\t700\n' "$id"; done
fi
printf '@@RESULT\tok\t700\t1000\t1700\n'
ENGINE
mkdir -p "$T/tmp"
HOME="$T/home" TMPDIR="$T/tmp" CFFIXED_USER_HOME="$T/home" "$T/app-test"
