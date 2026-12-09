#!/usr/bin/env bash
# Tests the updater: release parsing, signature checks and installing from real disk
# images, all inside a throwaway folder. No network, and the installed Wisp is not touched.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d "${TMPDIR:-/tmp}/wisp-update.XXXXXX")"
T="$(cd "$T" && pwd -P)"
trap 'rm -rf "$T"' EXIT

make_app() {   # make_app <folder> <bundle id> <version>
  mkdir -p "$1/Wisp.app/Contents/MacOS" "$1/Wisp.app/Contents/Resources"
  cp /usr/bin/true "$1/Wisp.app/Contents/MacOS/Wisp"
  plutil -create xml1 "$1/Wisp.app/Contents/Info.plist"
  plutil -insert CFBundleIdentifier -string "$2" "$1/Wisp.app/Contents/Info.plist"
  plutil -insert CFBundleShortVersionString -string "$3" "$1/Wisp.app/Contents/Info.plist"
  plutil -insert CFBundleExecutable -string Wisp "$1/Wisp.app/Contents/Info.plist"
  echo resource >"$1/Wisp.app/Contents/Resources/data"
  codesign --force --sign - "$1/Wisp.app" 2>/dev/null
}
image() { hdiutil create -quiet -volname Wisp -srcfolder "$T/$1" -format UDZO -fs HFS+ "$T/$1.dmg"; }

mkdir -p "$T/Applications"
make_app "$T/old" io.github.karanzykx.wisp 0.1.0
make_app "$T/good" io.github.karanzykx.wisp 0.2.0; image good
make_app "$T/other" com.example.impostor 0.2.0; image other
make_app "$T/tampered" io.github.karanzykx.wisp 0.2.0; echo changed >"$T/tampered/Wisp.app/Contents/Resources/data"; image tampered

echo "Compiling the updater tests…"
swiftc -parse-as-library "$ROOT"/update/Sources/*.swift "$ROOT/tests/update_test.swift" -o "$T/run"
"$T/run" "$T"
