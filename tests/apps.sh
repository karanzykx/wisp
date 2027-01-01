#!/usr/bin/env bash
# Tests for the Apps scanner and uninstaller (core/, remove/ and cli/).
#
# Builds the scanner, creates a throwaway system with fake apps, receipts and
# Homebrew data, then checks what is matched, why and what is left out, that a
# scan changes nothing, and exactly what an uninstall moves and puts back. The
# Trash and Homebrew are fakes. Nothing outside the temporary folder is changed.
#
#   tests/apps.sh                      compiles the scanner first
#   WISP_APPS_BIN=/path tests/apps.sh  uses an existing binary
# shellcheck disable=SC2088,SC2016  # "~/…" is a label matched literally; bash -c snippets are single-quoted on purpose
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d "${TMPDIR:-/tmp}/wisp-apps.XXXXXX")"
T="$(cd "$T" && pwd -P)"
trap 'chmod -R u+w "$T" 2>/dev/null; rm -rf "$T"' EXIT
H="$T/home"; S="$T/sys"

PASS=0; FAIL=0
pass() { PASS=$((PASS + 1)); printf '  ✓ %s\n' "$*"; }
fail() { FAIL=$((FAIL + 1)); printf '  ✗ %s\n' "$*"; }
expect() { local d="$1"; shift; if "$@"; then pass "$d"; else fail "$d"; fi; }
group() { printf '\n%s\n' "$*"; }

BIN="${WISP_APPS_BIN:-}"
if [[ -z "$BIN" ]]; then
  echo "Compiling the scanner…"
  BIN="$T/wisp-apps"
  swiftc "$ROOT"/core/Sources/*.swift "$ROOT"/remove/Sources/*.swift "$ROOT/cli/main.swift" -o "$BIN" || exit 1
fi

# ── Fixtures ─────────────────────────────────────────────────────────────────
make_plist() {   # make_plist <file> <key> <value> [<key> <value>…]
  local file="$1"; shift
  mkdir -p "$(dirname "$file")"
  plutil -create xml1 "$file"
  while (( $# )); do plutil -insert "$1" -string "$2" "$file"; shift 2; done
}
make_app() {   # make_app <path> <bundle id> [<app group>]
  mkdir -p "$1/Contents/MacOS" "$1/Contents/Resources"
  make_plist "$1/Contents/Info.plist" CFBundleIdentifier "$2" CFBundleShortVersionString 1.0 CFBundleExecutable run
  cp /usr/bin/true "$1/Contents/MacOS/run"
  if [[ -n "${3:-}" ]]; then
    printf '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>com.apple.security.application-groups</key><array><string>%s</string></array></dict></plist>' "$3" >"$T/ent.plist"
    codesign --force --sign - --entitlements "$T/ent.plist" "$1" 2>/dev/null
  fi
}
file() { mkdir -p "$(dirname "$1")"; dd if=/dev/zero of="$1" bs=1024 count="${2:-8}" 2>/dev/null; }

A="$S/Applications"; L="$H/Library"
make_app "$A/Acme Editor.app" com.acme.editor TEAM1.com.acme.shared
make_app "$A/Acme Notes.app"  com.acme.notes  TEAM1.com.acme.shared
make_app "$A/Acme Editor Beta.app" com.acme.editor.beta
make_app "$A/Pkg Tool.app"    com.example.pkgtool
make_app "$A/Store App.app"   com.example.store
make_app "$A/Brewed.app"      com.example.brewed
make_app "$A/Namesake.app"    com.example.namesake
make_app "$A/Surfer.app"      com.example.surfer                   # a browser: it opens web links
plutil -insert CFBundleURLTypes -json '[{"CFBundleURLSchemes":["https"]}]' "$A/Surfer.app/Contents/Info.plist"
make_app "$H/Applications/Surfer Apps/Mail Page.app" com.example.surfer.app.abcdef
make_app "$A/Utilities/Nested Tool.app" com.example.nested
mkdir -p "$A/Broken.app/Contents"                                  # no Info.plist
make_app "$A/Evil.app" "../../Documents"                           # hostile identifier
file "$A/Store App.app/Contents/_MASReceipt/receipt"
file "$A/Pkg Tool.app/Contents/Resources/uninstall.sh"
file "$A/Pkg Tool.app/Contents/Resources/UninstallView.nib"
make_plist "$A/Acme Editor.app/Contents/PlugIns/Share.appex/Contents/Info.plist" CFBundleIdentifier com.acme.editor.share
make_plist "$A/Acme Editor.app/Contents/XPCServices/Up.xpc/Contents/Info.plist" CFBundleIdentifier org.sparkle-project.Downloader
codesign --force --sign - --entitlements "$T/ent.plist" "$A/Acme Editor.app" 2>/dev/null

file "$L/Caches/com.acme.editor/blob" 512
file "$L/Caches/com.acme.editor.ShipIt/blob"
file "$L/Preferences/com.acme.editor.plist"
file "$L/Preferences/ByHost/com.acme.editor.01234567-89AB-CDEF-0123-456789ABCDEF.plist"
file "$L/Preferences/ByHost/com.acme.editor.other.plist"
file "$L/Application Support/com.acme.editor/data"
file "$L/Application Support/Acme Editor/data"
file "$L/Containers/com.acme.editor.share/data"
file "$L/Caches/org.sparkle-project.Downloader/blob"
file "$L/Group Containers/TEAM1.com.acme.shared/data"
file "$L/Caches/com.acme.editor.beta/blob"
file "$L/Caches/com.acme.editorial/blob"
file "$L/Caches/com.acme/blob"
file "$S/Library/PrivilegedHelperTools/com.acme.editor"
RECENTS="$L/Application Support/com.apple.sharedfilelist/com.apple.LSSharedFileList.ApplicationRecentDocuments"
file "$RECENTS/com.acme.editor.sfl3"; file "$RECENTS/com.acme.editor.beta.sfl3"
file "$L/Application Support/CrashReporter/Acme Editor_01234567-89AB-CDEF-0123-456789ABCDEF.plist"
make_plist "$L/LaunchAgents/com.acme.helper.plist" Label com.acme.helper Program "$A/Acme Editor.app/Contents/MacOS/run"
make_plist "$L/LaunchAgents/com.other.agent.plist" Label com.other.agent Program /usr/bin/true

# Installer package
file "$S/Library/Application Support/PkgTool/engine"
file "$S/Library/LaunchDaemons/com.example.pkgtool.daemon.plist"
file "$S/Library/Keychains/System.keychain"
cat >"$T/pkgutil" <<SH
#!/bin/bash
case "\$1" in
  --pkgs) echo com.example.pkg.tool; echo com.apple.pkg.Something ;;
  --file-info) [[ "\$2" == *"Pkg Tool.app" ]] && printf 'volume: /\npath: %s\npkgid: com.example.pkg.tool\n' "\$2" ;;
  --pkg-info) echo "location: " ;;
  --files) printf '%s\n' Library "Library/Application Support" "Library/Application Support/PkgTool" \
             "Library/Application Support/PkgTool/engine" Library/LaunchDaemons \
             Library/LaunchDaemons/com.example.pkgtool.daemon.plist Library/Keychains/System.keychain ;;
esac
exit 0
SH
chmod +x "$T/pkgutil"

make_app "$A/Tunnel.app"        net.example.tunnel
make_app "$A/Auto Updater.app"  com.example.updater
mkdir -p "$S/opt/homebrew/Caskroom/tunnel-app/1.0"

# Homebrew: one installed cask, and recipes in the formulae.brew.sh format
mkdir -p "$S/opt/homebrew/Caskroom/brewed/1.0/Brewed.app"
file "$H/.brewed/config"
file "$L/Application Support/Vendor/Brewed/data"
file "$L/Application Support/Vendor/Other/data"
file "$L/Application Support/GoogleSoftwareUpdate/u"
file "$L/Application Support/NamesakeData/data"; file "$L/Application Support/TunnelState/data"
file "$H/.zshrc"; file "$H/.npmrc"
file "$H/Documents/thesis.txt"; file "$H/.ssh/id_ed25519"
file "$L/Keychains/login.keychain-db"; file "$L/Mobile Documents/cloud/file"
file "$L/Caches/brewed-keep/blob"
mkdir -p "$H/.config/wisp"; echo "$L/Caches/brewed-keep   # mine" >"$H/.config/wisp/keep.txt"
cat >"$T/cask.json" <<'JSON'
[
 {"token":"brewed","artifacts":[{"app":["Brewed.app"]},{"uninstall":[{"quit":"com.example.brewed"}]},
  {"zap":[{"trash":["~/.brewed","~/Library/Application Support/Vendor/Brew*","~/Library/Application Support/GoogleSoftwareUpdate",
                    "~/Library/Caches/brewed-keep","~/Documents/thesis.txt","~/.ssh","~/Library/Keychains/login.keychain-db",
                    "~/Library/Mobile Documents/cloud","~/Library/Application Support","~/Library/Caches","~","/",
                    "~/Library/Caches/../../Documents","~/.zshrc","~/.npmrc"],
           "rmdir":["~/Library/Application Support/Vendor"]}]}]},
 {"token":"tunnel-app","artifacts":[{"uninstall":[{"quit":["net.example.tunnel","com.example.updater"]}]},{"pkg":["Tunnel.pkg"]},
  {"zap":[{"trash":["~/Library/Application Support/TunnelState"]}]}]},
 {"token":"namesake","artifacts":[{"app":["Namesake.app"]},{"zap":[{"trash":["~/Library/Application Support/NamesakeData"]}]}]}
]
JSON

snapshot() { (cd "$T" && find home sys -exec stat -f '%N %z %m' {} + | sort | shasum -a 256); }
BEFORE="$(snapshot)"
ACCESS=--full-access      # "Full Disk Access" is on, unless a test clears this
# shellcheck disable=SC2086  # empty means no argument
apps() { "$BIN" $ACCESS --home "$H" --root "$S" --trash "$T/trash" --pkgutil "$T/pkgutil" --recipes "$T/cask.json" \
           --finder "$T/finder" --no-spotlight "$@"; }
mkdir -p "$T/pristine"; cp -Rp "$H" "$S" "$T/pristine/"
apps --json >"$T/out.json" 2>"$T/err.txt"

# q <app> <python expression using a (the app) and f (path → file)>
q() {
  /usr/bin/python3 -I - "$T/out.json" "$1" "$2" "$H" "$S" <<'PY'
import json, sys
data, name, expr, H, S = sys.argv[1:6]
apps = {a["name"]: a for a in json.load(open(data))["apps"]}
a = apps.get(name)
f = {x["path"].replace(H, "~").replace(S, ""): x for x in (a or {}).get("files", [])}
sys.exit(0 if eval(expr, {"a": a, "f": f, "apps": apps}) else 1)
PY
}
has()  { expect "$1: matches $2" q "$1" "'$2' in f"; }
none() { expect "$1: leaves out $2" q "$1" "'$2' not in f"; }
tier() { expect "$1: $2 is $3" q "$1" "f.get('$2', {}).get('tier') == '$3'"; }

group "1/12  Finding apps"
expect "the scan succeeds" test -s "$T/out.json"
expect "apps in subfolders are found" q "Nested Tool" "a is not None"
expect "an app without Info.plist is skipped" q "Broken" "a is None"
expect "an app with a path-like identifier is skipped" q "Evil" "a is None"

group "2/12  Where each app came from"
for pair in "Acme Editor:direct" "Store App:appStore" "Pkg Tool:package" "Brewed:homebrew"; do
  expect "${pair%%:*} is ${pair##*:}" q "${pair%%:*}" "a['source'] == '${pair##*:}'"
done
expect "an installed package cask is recognised" q "Tunnel" "a['source'] == 'homebrew' and a['sourceDetail'] == 'tunnel-app'"
expect "a helper that the cask only quits is not claimed" q "Auto Updater" "a['source'] == 'direct' and a['files'] == []"
expect "its own uninstaller is found" q "Pkg Tool" "[u.split('/')[-1] for u in a['uninstallers']] == ['uninstall.sh']"

group "3/12  Exact matches"
E="Acme Editor"
for p in "~/Library/Caches/com.acme.editor" "~/Library/Caches/com.acme.editor.ShipIt" "~/Library/Preferences/com.acme.editor.plist" \
         "~/Library/Preferences/ByHost/com.acme.editor.01234567-89AB-CDEF-0123-456789ABCDEF.plist" \
         "~/Library/Application Support/com.acme.editor" "~/Library/Containers/com.acme.editor.share" \
         "/Library/PrivilegedHelperTools/com.acme.editor" "~/Library/LaunchAgents/com.acme.helper.plist"; do
  tier "$E" "$p" certain
done
R="~/Library/Application Support/com.apple.sharedfilelist/com.apple.LSSharedFileList.ApplicationRecentDocuments"
tier "$E" "$R/com.acme.editor.sfl3" certain
none "$E" "$R/com.acme.editor.beta.sfl3"
tier "$E" "~/Library/Application Support/CrashReporter/Acme Editor_01234567-89AB-CDEF-0123-456789ABCDEF.plist" certain
none "$E" "~/Library/Caches/com.acme.editor.beta"
none "$E" "~/Library/Caches/com.acme.editorial"
none "$E" "~/Library/Caches/com.acme"
none "$E" "~/Library/Preferences/ByHost/com.acme.editor.other.plist"
none "$E" "~/Library/Caches/org.sparkle-project.Downloader"
none "$E" "~/Library/LaunchAgents/com.other.agent.plist"
has "Acme Editor Beta" "~/Library/Caches/com.acme.editor.beta"
tier "$E" "~/Library/Application Support/Acme Editor" possible
expect "a cache is removed by default" q "$E" "f['~/Library/Caches/com.acme.editor']['removedByDefault']"
expect "settings and data are kept by default" q "$E" "not any(x['removedByDefault'] for x in f.values() if x['kind'] in ('data','settings'))"
expect "a name-only match is never removed by default" q "$E" "not any(x['removedByDefault'] for x in f.values() if x['tier'] == 'possible')"
expect "sizes are measured" q "$E" "f['~/Library/Caches/com.acme.editor']['kb'] >= 512"
expect "containers are not opened by the list" q "$E" "f['~/Library/Containers/com.acme.editor.share']['kb'] == -1"

group "4/12  Shared files and receipts"
G="~/Library/Group Containers/TEAM1.com.acme.shared"
tier "$E" "$G" strong
expect "the group folder is marked shared" q "$E" "f['$G']['sharedWith'] == ['Acme Notes']"
P="Pkg Tool"
tier "$P" "/Library/LaunchDaemons/com.example.pkgtool.daemon.plist" strong
has  "$P" "/Library/Application Support/PkgTool"
none "$P" "/Library/Application Support"
none "$P" "/Library/LaunchDaemons"
none "$P" "/Library/Keychains/System.keychain"

group "5/12  Recipes and the never-list"
B="Brewed"
tier "$B" "~/.brewed" strong
has  "$B" "~/Library/Application Support/Vendor/Brewed"
none "$B" "~/Library/Application Support/Vendor"
none "$B" "~/Library/Application Support/Vendor/Other"
expect "a shared updater is marked shared" q "$B" "f['~/Library/Application Support/GoogleSoftwareUpdate']['sharedWith']"
for p in "~/Library/Caches/brewed-keep" "~/Documents/thesis.txt" "~/.zshrc" "~/.npmrc" "~/.ssh" "~/Library/Keychains/login.keychain-db" \
         "~/Library/Mobile Documents/cloud" "~/Library/Application Support" "~/Library/Caches" "~" "/"; do
  none "$B" "$p"
done
expect "nothing resolves into Documents" q "$B" "not any('Documents' in k for k in f)"
tier "Namesake" "~/Library/Application Support/NamesakeData" possible
tier "Tunnel" "~/Library/Application Support/TunnelState" strong

group "6/12  Scanning is read-only"
apps info "Acme Editor" >"$T/info.txt" 2>&1
expect "info shows a reason for a match" grep -q "Named after the bundle ID com.acme.editor" "$T/info.txt"
expect "info says nothing was changed" grep -q "Nothing was changed" "$T/info.txt"
expect "an unknown app is reported" bash -c '! "$0" --home "$1" --root "$2" --trash "$1/t" --no-spotlight info zzz >/dev/null 2>&1' "$BIN" "$H" "$S"
expect "a test root without a fake Trash is refused" bash -c '! "$0" --root "$1" --no-spotlight >/dev/null 2>&1' "$BIN" "$S"
expect "not one file was added, removed or modified" test "$(snapshot)" = "$BEFORE"
WRITES='removeItem|trashItem|moveItem|copyItem|replaceItem|createFile|createDirectory|createSymbolicLink|setAttributes|\.write\(|unlink|rmdir\(|rename\(|truncate|NSAppleScript|recycle\('
expect "the scanner contains no call that writes or deletes" bash -c '! grep -rnE "$0" "$1/core" "$1/cli"' "$WRITES" "$ROOT"
expect "the only program it runs is pkgutil" bash -c 'test "$(grep -rh "executableURL" "$0/core" "$0/cli" | grep -c .)" = 1 && grep -rq "executableURL = URL(fileURLWithPath: env.pkgutil)" "$0/core"' "$ROOT"
expect "pkgutil is only asked questions" bash -c '! grep -rnE -- "--(forget|expand|bom|flatten|set-)" "$0/core"' "$ROOT"


# ── Removal ──────────────────────────────────────────────────────────────────
reset() {
  chmod -R u+w "$H" "$S" 2>/dev/null
  rm -rf "${H:?}" "${S:?}" "$T/trash" "$T"/finder.log "$T"/finder-says-no "$T"/finder-refuses; mkdir -p "$T/trash"
  cp -Rp "$T/pristine/home" "$H"; cp -Rp "$T/pristine/sys" "$S"
}
# Stands in for Finder: moves items to the fake Trash and prints where they went, or carries one back.
# What Finder is allowed to do is imitated by making the fake system writable first.
cat >"$T/finder" <<SH
#!/bin/bash
job="\$1"; shift
printf '%s|' "\$job" "\$@" >>"$T/finder.log"; echo >>"$T/finder.log"
[[ -e "$T/finder-says-no" ]] && { echo "User canceled. (-128)"; exit 1; }
if [[ "\$job" == move ]]; then chmod u+w "\$1" "\$(dirname "\$2")"; mv "\$1" "\$2"; exit; fi
for p in "\$@"; do   # like the real one, a single refusal fails the whole request
  # Finder may not touch private app folders on behalf of another program.
  [[ "\$p" == */Library/Containers/* || "\$p" == */Library/Group\ Containers/* ]] && { echo "Finder got an error (-5000)"; exit 1; }
  grep -qxF "\$p" "$T/finder-refuses" 2>/dev/null && { echo "Finder got an error (-8003)"; exit 1; }
done
for p in "\$@"; do
  [[ -L "\$p" ]] || chmod u+w "\$p"; chmod u+w "\$(dirname "\$p")"
  d="\$(mktemp -d "$T/trash/f.XXXXXX")"; mv "\$p" "\$d/"
  python3 -c 'import sys, urllib.parse; print("file:///.nofollow" + urllib.parse.quote(sys.argv[1]) + "/")' "\$d/\$(basename "\$p")"
done
SH
chmod +x "$T/finder"
here()  { [[ -e "$1" || -L "$1" ]]; }
away()  { ! here "$1"; }
tree()  { (cd "$T" && find home sys ! -path 'home/Library/Application Support/Wisp*' \( -type f -o -type l \) -exec stat -f '%N %z' {} + | sort | shasum -a 256); }
says()  { grep -q -- "$1" "$T/run.txt"; }
remove() { local answer="$1"; shift; printf '%s\n' "$answer" | apps uninstall "$@" >"$T/run.txt" 2>&1; }
last()  { apps history | awk 'NR==1{print $1}'; }

group "7/12  Refusals"
reset; FRESH="$(tree)"
apps uninstall "Acme Editor" --dry-run >"$T/run.txt" 2>&1
expect "a dry run lists what goes" says "Goes to the Trash"
expect "a dry run changes nothing" test "$(tree)" = "$FRESH"
remove "yes" "Acme Editor"
expect "anything but the app's name cancels" says "Not confirmed"
expect "cancelling changes nothing" test "$(tree)" = "$FRESH"
remove "Acme" "Acme"
expect "a partial name never selects an app to remove" says "Did you mean"
echo "/Applications/Acme Editor.app" >"$S/running.txt"
remove "Acme Editor" "Acme Editor"
expect "an app that will not quit is not touched" says "still open"
expect "and neither are its files" here "$L/Caches/com.acme.editor/blob"
rm "$S/running.txt"
echo "$S/Applications/Acme Editor.app" >>"$H/.config/wisp/keep.txt"
remove "Acme Editor" "Acme Editor"
expect "an app on the never-touch list is refused" says "never-touch list"
expect "nothing moved for refused apps" test -z "$(ls -A "$T/trash")"

group "8/12  Remove everything, then put it back"
reset; FRESH="$(tree)"
remove "Acme Editor" "Acme Editor"
for p in "$S/Applications/Acme Editor.app" "$L/Caches/com.acme.editor" "$L/LaunchAgents/com.acme.helper.plist" \
         "$L/Application Support/com.acme.editor" "$L/Preferences/com.acme.editor.plist" "$L/Containers/com.acme.editor.share"; do
  expect "gone: ${p#"$T"/}" away "$p"
done
for p in "$L/Group Containers/TEAM1.com.acme.shared/data" "$L/Application Support/Acme Editor/data" \
         "$L/Caches/com.acme.editor.beta/blob" "$L/Caches/com.acme.editorial/blob" "$S/Applications/Acme Notes.app" \
         "$S/Applications/Acme Editor Beta.app" "$H/Documents/thesis.txt"; do
  expect "kept: ${p#"$T"/}" here "$p"
done
expect "nothing is deleted, only moved" test "$(find "$T/trash" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' ')" -ge 6
ID="$(last)"
expect "the uninstall is written down" test -n "$ID"
apps restore "$ID" >"$T/run.txt" 2>&1
expect "everything is back exactly as it was" test "$(tree)" = "$FRESH"

reset
remove "Acme Editor" "Acme Editor" --keep-data
expect "--keep-data removes the app" away "$S/Applications/Acme Editor.app"
expect "--keep-data removes its cache" away "$L/Caches/com.acme.editor"
expect "--keep-data keeps its data" here "$L/Application Support/com.acme.editor/data"
expect "--keep-data keeps its settings" here "$L/Preferences/com.acme.editor.plist"
apps leftovers >"$T/run.txt" 2>&1
expect "data you chose to keep is not called a leftover" bash -c '! grep -q "com.acme.editor" "$1"' _ "$T/run.txt"

reset
for d in "$L/Application Support/com.example.surfer" "$L/Preferences/com.example.surfer"; do file "$d/profile"; done
remove "Surfer" "Surfer"
expect "a browser's profile is kept unless asked for" here "$L/Application Support/com.example.surfer/profile"
remove "Acme Editor" "Acme Editor"; ID="$(last)"
J="$H/Library/Application Support/Wisp/Uninstalls/$ID.json"
/usr/bin/python3 -I - "$J" "$H" <<'PY'
import json, sys
j = json.load(open(sys.argv[1]))
j["entries"] = [dict(j["entries"][-1], original=sys.argv[2] + "/Documents/planted", isApp=False)]
json.dump(j, open(sys.argv[1], "w"))
PY
apps restore "$ID" >"$T/run.txt" 2>&1
expect "an edited record cannot write outside app folders" away "$H/Documents/planted"

# A restore that was interrupted can be run again and finishes.
reset
remove "Acme Editor" "Acme Editor"
ID="$(last)"
FIRST="$(find "$T/trash" -mindepth 1 -maxdepth 1 | head -1)"
mv "$FIRST" "$T/held-back"
apps restore "$ID" >"$T/run.txt" 2>&1
expect "a restore with one item missing reports the problem" says "not in the Trash"
mv "$T/held-back" "$FIRST"
apps restore "$ID" >"$T/run.txt" 2>&1
expect "running the restore again finishes it" says "Put back"
expect "and the record is then marked as restored" test -z "$(apps history | grep -v 'put back' | grep "$ID")"

group "9/12  Homebrew"
reset
file "$S/opt/homebrew/bin/other"
ln -s "$S/Applications/Brewed.app/Contents/MacOS/run" "$S/opt/homebrew/bin/brewed"
ln -s "$S/Applications/Acme Notes.app/Contents/MacOS/run" "$S/opt/homebrew/bin/notes"
FRESH="$(tree)"
remove "Brewed" "Brewed"
expect "the app and its leftovers go" away "$H/.brewed"
expect "Homebrew no longer lists it" away "$S/opt/homebrew/Caskroom/brewed"
expect "Homebrew's other records stay" here "$S/opt/homebrew/Caskroom/tunnel-app"
expect "its command line link goes" away "$S/opt/homebrew/bin/brewed"
expect "another app's link stays" here "$S/opt/homebrew/bin/notes"
expect "the shared updater stays" here "$L/Application Support/GoogleSoftwareUpdate/u"
apps restore "$(last)" >"$T/run.txt" 2>&1
expect "the app, its link and the record all come back" test "$(tree)" = "$FRESH"

reset
mv "$L/Application Support/Vendor" "$H/Documents/vendor"
ln -s "$H/Documents/vendor" "$L/Application Support/Vendor"
remove "Brewed" "Brewed"
expect "a linked folder cannot lead the move into Documents" here "$H/Documents/vendor/Brewed/data"

group "10/12  What macOS protects goes through Finder"
reset; chmod a-w "$S/Applications/Store App.app"
file "$L/Caches/com.example.store/blob"; FRESH="$(tree)"
: >"$T/finder-says-no"
remove "Store App" "Store App"
expect "dismissing Finder's window is reported" says "Cancelled"
expect "and nothing at all was changed" bash -c '[[ -e "$1" && -e "$2" && -z "$(ls -A "$3")" ]]' _ "$S/Applications/Store App.app" "$L/Caches/com.example.store/blob" "$T/trash"
rm "$T/finder-says-no"
remove "Store App" "Store App"
expect "with permission, the protected app goes" away "$S/Applications/Store App.app"
expect "and its files follow" away "$L/Caches/com.example.store"
APPDIR="$(find "$T/trash" -maxdepth 2 -name 'Store App.app')"
expect "it is in the Trash, not deleted" test -n "$APPDIR"
chmod a-w "$APPDIR"
apps restore "$(last)" >"$T/run.txt" 2>&1; chmod u+w "$S/Applications/Store App.app"
expect "a protected app can be put back too" test "$(tree)" = "$FRESH"

reset; chmod a-w "$S/Library/LaunchDaemons" "$S/Library/PrivilegedHelperTools"
file "$L/Containers/com.example.pkgtool/data"
remove "Pkg Tool" "Pkg Tool"
expect "a protected service is removed with the app" away "$S/Library/LaunchDaemons/com.example.pkgtool.daemon.plist"
expect "app and service are one request, so one password" bash -c 'head -n 1 "$1" | grep -q "Pkg Tool.app.*pkgtool.daemon"' _ "$T/finder.log"
expect "the user is told to restart" says "Restart your Mac"
expect "its private folder goes as well" away "$L/Containers/com.example.pkgtool"

reset
mkdir -p "$S/Applications/Tunnel.app/Contents/Library/SystemExtensions/net.example.tunnel.ext.systemextension"
: >"$T/finder-says-no"
remove "Tunnel" "Tunnel"
expect "an app with a system extension is left to Finder" grep -q "Tunnel.app" "$T/finder.log"
expect "saying no in Finder changes nothing" here "$L/Application Support/TunnelState/data"
rm "$T/finder-says-no"
remove "Tunnel" "Tunnel"
expect "once Finder has removed it, the files follow" away "$L/Application Support/TunnelState"

group "11/12  Nothing that stays behind is forgotten"
reset; FRESH="$(tree)"
C="$L/Containers/com.acme.editor.share"
ACCESS=""
remove "Acme Editor" "Acme Editor"
expect "the app is gone" away "$S/Applications/Acme Editor.app"
expect "without Full Disk Access its private folder stays and is named" says "com.acme.editor.share"
expect "with a reason" says "Full Disk Access"
expect "Finder is not asked for what macOS will refuse" bash -c '! grep -q Containers "$1" 2>/dev/null' _ "$T/finder.log"
expect "everything else still went" away "$L/Application Support/com.acme.editor"
apps history >"$T/run.txt" 2>&1
expect "the history remembers it later" says "still there: ~/Library/Containers/com.acme.editor.share"
apps leftovers >"$T/run.txt" 2>&1
expect "and the leftovers list it at once, not after a month" says "com.acme.editor"
expect "under the name of the app" says "Acme Editor"
expect "without touching the developer's other apps" bash -c '! grep -q "com.acme.notes" "$1"' _ "$T/run.txt"
apps retry >"$T/run.txt" 2>&1
expect "trying again too early keeps it on the list" says "1 still there"
ACCESS=--full-access
apps retry >"$T/run.txt" 2>&1
expect "with access, trying again finishes the job" away "$C"
apps retry >"$T/run.txt" 2>&1
expect "then nothing is waiting any more" says "Nothing is waiting"
ACCESS=""
apps restore "$(last)" >"$T/run.txt" 2>&1
expect "putting a private folder back without access says why" says "Full Disk Access"
ACCESS=--full-access
apps restore "$(last)" >"$T/run.txt" 2>&1
expect "what was moved later is put back as well" test "$(tree)" = "$FRESH"

reset; ACCESS=""
remove "Acme Editor" "Acme Editor"
rm -rf "$C"
apps retry >"$T/run.txt" 2>&1
expect "a file that vanished by itself is dropped from the list" says "Nothing is waiting"
ACCESS=--full-access

reset; chmod a-w "$S/Library/LaunchDaemons" "$S/Library/PrivilegedHelperTools"
echo "$S/Library/LaunchDaemons/com.example.pkgtool.daemon.plist" >"$T/finder-refuses"
remove "Pkg Tool" "Pkg Tool"
expect "one refusal does not hold up the app" away "$S/Applications/Pkg Tool.app"
expect "and what was refused is named" says "com.example.pkgtool.daemon.plist"
expect "without asking Finder over and over" test "$(wc -l <"$T/finder.log")" -le 5

reset
/usr/bin/python3 -I -c 'import json,sys,os; p=sys.argv[1]; os.makedirs(p); json.dump({"id":"20260101-000000-old","appName":"Old","date":700000000,"entries":[],"restored":False}, open(p+"/20260101-000000-old.json","w"))' "$H/Library/Application Support/Wisp/Uninstalls"
apps history >"$T/run.txt" 2>&1
expect "records of older versions still open" says "Old"

group "12/12  Leftovers of apps that are gone"
reset
OLD=202501010000
old() { file "$1"; touch -t "$OLD" "$1" "$(dirname "$1")"; }
old "$L/Application Support/com.gone.player/data"; old "$L/Preferences/com.gone.player.plist"; touch -t "$OLD" "$L/Preferences/com.gone.player.plist"
old "$L/Containers/org.lost.painter/data"
old "$L/Application Support/com.acme.oldproduct/data"; old "$L/Preferences/com.acme.oldproduct.plist"
old "$L/Application Support/com.single.sign/data"
file "$L/Application Support/com.recent.app/data"; file "$L/Preferences/com.recent.app.plist"
old "$L/Application Support/com.apple.something/data"; old "$L/Preferences/com.apple.something.plist"
old "$L/Application Support/My Notes/data"
apps leftovers >"$T/run.txt" 2>&1
expect "a removed app's files are found" says "com.gone.player"
expect "a sandboxed app's container is found" says "org.lost.painter"
expect "a developer with another app installed is left out" bash -c '! grep -q com.acme "$1"' _ "$T/run.txt"
expect "one folder alone is not enough evidence" bash -c '! grep -q com.single.sign "$1"' _ "$T/run.txt"
expect "anything used in the last month is left out" bash -c '! grep -q com.recent.app "$1"' _ "$T/run.txt"
expect "macOS's own files are left out" bash -c '! grep -q com.apple "$1"' _ "$T/run.txt"
expect "ordinary folder names are left out" bash -c '! grep -q "My Notes" "$1"' _ "$T/run.txt"
expect "looking changes nothing" here "$L/Application Support/com.gone.player/data"
echo yes | apps leftovers --remove >"$T/run.txt" 2>&1
expect "leftovers move to the Trash" away "$L/Application Support/com.gone.player"
apps restore "$(last)" >"$T/run.txt" 2>&1
expect "and can be put back" here "$L/Application Support/com.gone.player/data"

reset; ACCESS=""
old "$L/Containers/org.lost.painter/data"
echo yes | apps leftovers --remove >"$T/run.txt" 2>&1
expect "a leftover that has to stay is named" says "org.lost.painter"
apps restore "$(last)" >"$T/run.txt" 2>&1
expect "when nothing was moved there is nothing to put back" says "Nothing was moved"
apps history >"$T/run.txt" 2>&1
expect "and trying does not make Wisp forget what stayed" says "still there: ~/Library/Containers/org.lost.painter"
apps leftovers >"$T/run.txt" 2>&1
expect "what stayed keeps the name of its app" bash -c 'grep -q "^Painter  " "$1"' _ "$T/run.txt"
ACCESS=--full-access

reset
remove "Acme Editor" "Acme Editor"
make_app "$S/Applications/Acme Editor.app" com.acme.editor
file "$L/Caches/com.acme.editor.ShipIt/update"; file "$L/Application Support/com.acme.editor.helper/data"
apps leftovers >"$T/run.txt" 2>&1
expect "an app that was installed again has no leftovers" bash -c '! grep -q "com.acme.editor" "$1"' _ "$T/run.txt"

reset
old "$L/Containers/us.maker.drill.mountprovider/data"; old "$L/Containers/us.maker.drill.FinderSync/data"; old "$L/Containers/us.maker.mas.drill.mountprovider/data"
apps leftovers >"$T/run.txt" 2>&1
expect "parts of one app are listed once" test "$(grep -c '^Drill ' "$T/run.txt")" = 1
expect "with all of its folders" test "$(grep -c 'Containers/us.maker' "$T/run.txt")" = 3

group "Code rules"
expect "the uninstaller has no permanent delete" bash -c '! grep -rnE "removeItem|unlink|rmdir\(|removefile|truncate|ftruncate|NSAppleScript|\"/bin/rm\"|\"rm\"" "$0/remove" "$0/cli"' "$ROOT"
expect "a password is only ever typed into macOS's own window" bash -c '! grep -rnE "AuthorizationExecute|SMJobBless|/usr/bin/sudo|hidden answer|SecureField|getpass|SUDO_ASKPASS" "$0/remove" "$0/core" "$0/cli" "$0/app"' "$ROOT"
expect "nothing is ever run as administrator" bash -c '! grep -rnE "administrator privileges|/usr/bin/sudo|sudo " "$0/remove" "$0/core" "$0/cli" "$0/app"' "$ROOT"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
(( FAIL == 0 ))
