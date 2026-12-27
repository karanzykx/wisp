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
HOME="$T/home" CFFIXED_USER_HOME="$T/home" "$T/app-test"
