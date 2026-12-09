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
make_app "$A/Surfer.app"      com.example.surfer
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
apps() { "$BIN" --home "$H" --root "$S" --trash "$T/trash" --pkgutil "$T/pkgutil" --recipes "$T/cask.json" \
           --brew "$T/brew" --no-spotlight "$@"; }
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

group "1/10  Finding apps"
expect "the scan succeeds" test -s "$T/out.json"
expect "apps in subfolders are found" q "Nested Tool" "a is not None"
expect "an app without Info.plist is skipped" q "Broken" "a is None"
expect "an app with a path-like identifier is skipped" q "Evil" "a is None"

group "2/10  Where each app came from"
for pair in "Acme Editor:direct" "Store App:appStore" "Pkg Tool:package" "Brewed:homebrew"; do
  expect "${pair%%:*} is ${pair##*:}" q "${pair%%:*}" "a['source'] == '${pair##*:}'"
done
expect "an installed package cask is recognised" q "Tunnel" "a['source'] == 'homebrew' and a['sourceDetail'] == 'tunnel-app'"
expect "a helper that the cask only quits is not claimed" q "Auto Updater" "a['source'] == 'direct' and a['files'] == []"
expect "its own uninstaller is found" q "Pkg Tool" "[u.split('/')[-1] for u in a['uninstallers']] == ['uninstall.sh']"

group "3/10  Exact matches"
E="Acme Editor"
for p in "~/Library/Caches/com.acme.editor" "~/Library/Caches/com.acme.editor.ShipIt" "~/Library/Preferences/com.acme.editor.plist" \
         "~/Library/Preferences/ByHost/com.acme.editor.01234567-89AB-CDEF-0123-456789ABCDEF.plist" \
         "~/Library/Application Support/com.acme.editor" "~/Library/Containers/com.acme.editor.share" \
         "/Library/PrivilegedHelperTools/com.acme.editor" "~/Library/LaunchAgents/com.acme.helper.plist"; do
  tier "$E" "$p" certain
done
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

group "4/10  Shared files and receipts"
G="~/Library/Group Containers/TEAM1.com.acme.shared"
tier "$E" "$G" strong
expect "the group folder is marked shared" q "$E" "f['$G']['sharedWith'] == ['Acme Notes']"
P="Pkg Tool"
tier "$P" "/Library/LaunchDaemons/com.example.pkgtool.daemon.plist" strong
has  "$P" "/Library/Application Support/PkgTool"
none "$P" "/Library/Application Support"
none "$P" "/Library/LaunchDaemons"
none "$P" "/Library/Keychains/System.keychain"

group "5/10  Recipes and the never-list"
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

group "6/10  Scanning is read-only"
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
  rm -rf "${H:?}" "${S:?}" "$T/trash" "$T/brew.log"
  cp -Rp "$T/pristine/home" "$H"; cp -Rp "$T/pristine/sys" "$S"
}
cat >"$T/brew" <<SH
#!/bin/bash
echo "\$*" >>"$T/brew.log"
[[ -e "$T/brew-fails" ]] && { echo "Error: something went wrong"; exit 1; }
mv "$S/Applications/Brewed.app" "$T/brew-removed-\$\$"
SH
chmod +x "$T/brew"
here()  { [[ -e "$1" ]]; }
away()  { [[ ! -e "$1" ]]; }
tree()  { (cd "$T" && find home sys ! -path 'home/Library/Application Support/Wisp*' -type f -exec stat -f '%N %z' {} + | sort | shasum -a 256); }
says()  { grep -q -- "$1" "$T/run.txt"; }
remove() { local answer="$1"; shift; printf '%s\n' "$answer" | apps uninstall "$@" >"$T/run.txt" 2>&1; }

group "7/10  Warnings and refusals"
reset; FRESH="$(tree)"
apps uninstall "Acme Editor" --dry-run >"$T/run.txt" 2>&1
expect "a dry run lists the plan" says "Goes to the Trash"
expect "a dry run changes nothing" test "$(tree)" = "$FRESH"
remove "yes" "Acme Editor"
expect "anything but the app's name cancels" says "Not confirmed"
expect "cancelling changes nothing" test "$(tree)" = "$FRESH"
remove "Acme" "Acme"
expect "a partial name never selects an app to remove" says "Did you mean"
echo "/Applications/Acme Editor.app" >"$S/running.txt"
remove "Acme Editor" "Acme Editor"
expect "an open app is not touched" says "is open"
rm "$S/running.txt"
echo "$S/Applications/Acme Editor.app" >>"$H/.config/wisp/keep.txt"
remove "Acme Editor" "Acme Editor"
expect "an app on the never-touch list is refused" says "never-touch list"
expect "nothing moved for refused apps" away "$T/trash"
apps uninstall "Pkg Tool" --dry-run >"$T/run.txt" 2>&1
expect "an app with its own uninstaller is warned about" says "CAREFUL  It has its own uninstaller"
apps uninstall "Surfer" --dry-run >"$T/run.txt" 2>&1
expect "removing a browser warns about its web apps" says "Web apps made with it will stop working. Mail Page."

group "8/10  Keep my data, then put it back"
reset; FRESH="$(tree)"
remove "Acme Editor" "Acme Editor"
expect "the app is moved" away "$S/Applications/Acme Editor.app"
expect "its cache is moved" away "$L/Caches/com.acme.editor"
expect "its background item is moved" away "$L/LaunchAgents/com.acme.helper.plist"
for p in "$L/Application Support/com.acme.editor/data" "$L/Preferences/com.acme.editor.plist" \
         "$L/Containers/com.acme.editor.share/data" "$L/Group Containers/TEAM1.com.acme.shared/data" \
         "$L/Application Support/Acme Editor/data" "$L/Caches/com.acme.editor.beta/blob" "$L/Caches/com.acme.editorial/blob" \
         "$S/Applications/Acme Notes.app" "$S/Applications/Acme Editor Beta.app" "$H/Documents/thesis.txt"; do
  expect "kept: ${p#"$T"/}" here "$p"
done
ID="$(apps history | awk 'NR==1{print $1}')"
expect "the uninstall is written down" test -n "$ID"
apps restore "$ID" >"$T/run.txt" 2>&1
expect "restore reports success" says "Put back"
expect "everything is back exactly as it was" test "$(tree)" = "$FRESH"

group "9/10  Remove everything"
reset
remove "Acme Editor" "Acme Editor" --data
expect "data is moved" away "$L/Application Support/com.acme.editor"
expect "settings are moved" away "$L/Preferences/com.acme.editor.plist"
expect "its container is moved" away "$L/Containers/com.acme.editor.share"
expect "the shared group stays" here "$L/Group Containers/TEAM1.com.acme.shared/data"
expect "a name-only folder stays" here "$L/Application Support/Acme Editor/data"
expect "the neighbouring beta stays" here "$L/Caches/com.acme.editor.beta/blob"
expect "nothing is deleted, only moved" test "$(find "$T/trash" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' ')" -ge 5
ID="$(apps history | awk 'NR==1{print $1}')"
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
remove "Acme Editor" "Acme Editor" --data
ID="$(apps history | awk 'NR==1{print $1}')"
FIRST="$(find "$T/trash" -mindepth 1 -maxdepth 1 | head -1)"
mv "$FIRST" "$T/held-back"
apps restore "$ID" >"$T/run.txt" 2>&1
expect "a restore with one item missing reports the problem" says "not in the Trash"
mv "$T/held-back" "$FIRST"
apps restore "$ID" >"$T/run.txt" 2>&1
expect "running the restore again finishes it" says "Put back"
expect "and the record is then marked as restored" test -z "$(apps history | grep -v 'put back' | grep "$ID")"

group "10/10  Homebrew, Finder, passwords and links"
reset
remove "Brewed" "Brewed" --data
expect "Homebrew is asked to uninstall the cask" grep -qx "uninstall --cask brewed" "$T/brew.log"
expect "the leftovers are moved" away "$H/.brewed"
expect "the shared updater stays" here "$L/Application Support/GoogleSoftwareUpdate/u"
reset; touch "$T/brew-fails"
remove "Brewed" "Brewed" --data
expect "if Homebrew fails, it is reported" says "something went wrong"
expect "if Homebrew fails, no file is touched" here "$H/.brewed/config"
rm "$T/brew-fails"

reset
mv "$L/Application Support/Vendor" "$H/Documents/vendor"
ln -s "$H/Documents/vendor" "$L/Application Support/Vendor"
remove "Brewed" "Brewed" --data
expect "a linked folder cannot lead the move into Documents" here "$H/Documents/vendor/Brewed/data"

reset
printf 'Tunnel\nstop\n' | apps uninstall "Tunnel" >"$T/run.txt" 2>&1
expect "a package cask is handed to Terminal" says "brew uninstall --cask tunnel-app"
expect "stopping there changes nothing" here "$S/Applications/Tunnel.app"
printf 'Tunnel\n' | apps uninstall "Tunnel" >"$T/run.txt" 2>&1 &
WAITER=$!
for _ in 1 2 3 4 5 6 7 8 9 10; do kill -0 "$WAITER" 2>/dev/null || break; sleep 0.3; done
if kill -0 "$WAITER" 2>/dev/null; then kill "$WAITER" 2>/dev/null; fail "input ending does not leave it waiting or looping"; else pass "input ending does not leave it waiting or looping"; fi

reset; chmod a-w "$S/Applications/Store App.app"
file "$L/Caches/com.example.store/blob"
printf 'Store App\nstop\n' | apps uninstall "Store App" >"$T/run.txt" 2>&1
expect "a protected app is handed to Finder" says "in Finder"
expect "its files wait until the app is gone" here "$L/Caches/com.example.store/blob"
{ echo "Store App"; sleep 4; chmod u+w "$S/Applications/Store App.app"; mv "$S/Applications/Store App.app" "$T/by-hand-$$"; echo; } \
  | apps uninstall "Store App" >"$T/run.txt" 2>&1
expect "once Finder has removed it, the files follow" away "$L/Caches/com.example.store"

reset; chmod a-w "$S/Library/LaunchDaemons"
remove "Pkg Tool" "Pkg Tool"
expect "a protected service is left where it is" here "$S/Library/LaunchDaemons/com.example.pkgtool.daemon.plist"
expect "the command to remove it is given" says "sudo launchctl bootout system"
expect "the receipt is mentioned" says "sudo pkgutil --forget com.example.pkg.tool"

group "Code rules"
expect "the uninstaller has no permanent delete" bash -c '! grep -rnE "removeItem|unlink|rmdir\(|removefile|truncate|ftruncate|NSAppleScript|\"/bin/rm\"|\"rm\"" "$0/remove" "$0/cli"' "$ROOT"
expect "it never asks for a password" bash -c '! grep -rnE "AuthorizationExecute|SMJobBless|\"/usr/bin/sudo\"|osascript" "$0/remove" "$0/core" "$0/cli" "$0/app"' "$ROOT"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
(( FAIL == 0 ))
