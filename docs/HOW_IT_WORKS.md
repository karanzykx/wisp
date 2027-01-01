# How Wisp works

Wisp has two parts that talk through a tiny text protocol.

```mermaid
flowchart LR
  UI["Wisp.app<br/>(SwiftUI window)"] -- "runs, then reads<br/>@@ lines from stdout" --> ENG["engine/wisp.sh<br/>(bash 3.2)"]
  ENG -- "guard_path()" --> FS[("Caches, logs,<br/>build output")]
  CFG["~/.config/wisp<br/>keep.txt, roots.txt"] --> ENG
```

| Part | Where | Job |
|---|---|---|
| **Engine** | `engine/wisp.sh` | Finds candidates, decides what is allowed, deletes. Works on its own as a CLI |
| **App** | `app/Sources/` | Shows what the engine found, lets you choose, runs the engine again for exactly that choice |

The app contains **no deletion code**. That keeps every safety rule in one auditable file.

## A clean, step by step

1. **Scan.** The app runs `wisp --dry-run --yes --app --no-report`. The engine walks its categories and, for each one with
   something to clean, prints a `CAT` line and one `ITEM` line per folder. Because it is a dry run, nothing is changed.
2. **Choose.** The app lists the categories. Defaults come from the engine (`y` or `n` per category). You tick, untick and
   expand rows.
3. **Clean.** On *Clean*, the app runs `wisp --yes --app --no-report --only id1,id2,…` with exactly the ticked ids.
   Any category not named answers *no* to its own confirmation.
4. **Report.** The engine prints `CATDONE` per category and a final `RESULT` with the space freed and free space before
   and after. The app stores the run in History.

The scan and the clean are two separate processes that re-evaluate everything, so what is removed is decided by the
engine at that moment (for example, an app you opened in between is skipped), never by a stale list.

## Categories

Each category has a stable id used by `--only`.

| id | Description | Default |
|---|---|:--:|
| `browsers` | Browser web caches in `~/Library/Caches` (closed browsers only) | on |
| `appcaches` | Other `~/Library/Caches` folders (not `com.apple.*`) | on |
| `electron` | Cache folders of Electron/Chromium apps in Application Support | on |
| `logs` | `~/Library/Logs` files older than N days | on |
| `xcode` | DerivedData and simulator caches | on |
| `devsupport` | Xcode device-support symbols | off |
| `simulators` | `xcrun simctl delete unavailable` | on |
| `pkgcaches` | npm, Yarn, Bun, pip, uv, Poetry, Composer, Ivy caches | on |
| `pnpm` | `pnpm store prune` | on |
| `depstores` | Gradle caches and wrapper dists, Cargo registry | off |
| `toolcaches` | Pure caches of developer tools, from the tool cache registry | on |
| `toolpackages` | Downloaded packages (Dart/Flutter, Conda/Mamba, NuGet, Hex, Cabal, Terraform, minikube), from the registry | off |
| `brew` | `brew cleanup --prune=all` | on |
| `brewauto` | `brew autoremove`, with the list shown first | off |
| `docker` | Dangling images and build cache (never volumes) | on |
| `projdeps` | Old `node_modules`, `vendor`, `target` | off |
| `trash` | Empty the Trash via Finder | off |

## The `@@` protocol

With `--app` the engine prints machine-readable lines to stdout alongside its normal output. Each starts with `@@` and is
tab-separated. The app ignores every other line.

| Line | Fields | Meaning |
|---|---|---|
| `SECTION` | title | A new step started |
| `STEP` | n, total | Progress |
| `CAT` | id, title, risk, size_kb, default, sf_symbol, description | A category with something to clean. `size_kb` is `-1` when it runs a command instead of deleting listed files |
| `ITEM` | id, size_kb, path | One folder inside the most recent category |
| `BUSY` | names | Apps that were open, so their caches were skipped |
| `HELD` | id, size_kb, path, app id or name, process ids, title, risk | One skipped cache and what is holding it |
| `FAIL` | id, message | A category that could not be cleaned |
| `CATDONE` | id, freed_kb | A category finished |
| `RESULT` | `dry` or `done`, freed_kb, free_before_kb, free_after_kb | The run finished |
| `ERROR` | `busy` or `interrupted` | The run stopped |
| `BIG` | size_kb, `user` or `app`, path | `--insights`: a large file |
| `HINT` | size_kb, path, advice | `--insights`: a big folder worth a manual look |
| `DONE` | | `--insights` finished |

Try it: `engine/wisp.sh --dry-run --yes --app --no-report | grep '^@@'`.

## The tool cache registry

Tools that keep their downloads outside `~/Library/Caches` (Dart's pub cache, Conda packages, NuGet and so on) are listed
in one table, `TOOL_CACHES` in `engine/wisp.sh`, one line per folder:

```
toolpackages|.pub-cache/hosted
```

The guard allows exactly those folders and nothing inside, above or beside them. The scanner, the self-test and
`tests/e2e.sh` all read the same table, so a new line is checked automatically. `wisp --list-targets` prints it.

## How "in use" is detected

At the start of each run the engine records every file currently open by your processes (`lsof`) and the bundle identifiers
and names of running apps (`lsappinfo`). A candidate is skipped when something is open under it, or when its folder name
belongs to a running app (for example `com.microsoft.VSCode` or `Slack`). Cache folder names that are not app names are
only counted, not shown.

## The Apps scanner

`core/` is shared by the app and the `wisp apps` command.

1. **Discovery** reads `Info.plist`, the code signature and the helpers inside each app in `/Applications` and
   `~/Applications`.
2. **Source** is decided from the App Store receipt, Homebrew's Caskroom, installer receipts and the app's location.
3. **Matching** collects candidates from exact bundle IDs, launch items, signed app groups, receipts, Homebrew
   recipes and, last, the app's name. `PathRules` filters every candidate.
4. **Measuring** sizes files without following links and reads the last-used date from Spotlight. If an app's own files
   changed long after that date, or there is no date, the change date is shown as a hint.

Recipes come from the local Homebrew cache. Its package file format is internal to Homebrew and may change; the public
cask list format is read too, and without either the scan still works with fewer matches.

## An uninstall, step by step

1. `Planner` sorts each file into remove, optional or stays, and decides how the app goes: moved directly, or by Finder.
2. The app lists the steps and asks, unless you chose not to be asked.
3. `Quitter` closes the app and its helpers.
4. `Executor` removes the app first and the files after it. Everything Finder has to move goes in one request.
5. Each move is written to `~/Library/Application Support/Wisp/Uninstalls/`, together with anything that is still there and
   why. `retry` works from that record, so it also works after a restart.

## The menu bar panel

`StatusBar` draws the icon and opens a borderless panel. `SystemStats` reads processor, memory and network counters from the
kernel every 1.5 seconds and stops when the panel closes. `SpaceWatch` notes free space about once an hour and app sizes about once a
day at background priority, and compares the newest look with one from about two days ago. The clean button runs the same engine
as the window, limited to the quick categories.

## Repository layout

```
engine/wisp.sh        the cleaner: CLI, guard, categories, --self-test
app/Sources/          SwiftUI app (Engine.swift talks to the script, Shell.swift is the window)
core/Sources/         the read-only Apps scanner
remove/Sources/       the uninstaller: planning, warnings, Trash and undo
update/Sources/       the updater: release check, signature and install
cli/main.swift        the `wisp apps` command
scripts/build.sh      builds dist/Wisp.app and dist/Wisp.dmg (universal, signed ad hoc)
scripts/make_icon.swift   draws the app icon
scripts/update_key.swift, setup-updates.sh   update signing
tests/e2e.sh          end-to-end tests against a throwaway HOME
tests/app.sh          what the app decides by itself: asking, disk space story, readings
tests/apps.sh         scanner and uninstaller tests against a throwaway system
tests/update.sh       updater tests: signatures, versions and refusals
Makefile              make build, make lint, make test
docs/                 this documentation and the README images
.github/workflows/    CI, CodeQL and the tag-triggered release
```

## Test hooks

These environment variables exist for tests and screenshots only.

| Variable | Effect |
|---|---|
| `WISP_SKIP_TOOLS=1` | Engine ignores `brew`, `docker`, `pnpm` and `mdfind` |
| `WISP_PANE`, `WISP_UPDATE_DEMO=ask\|available\|ready` | Preferences page, and sample update states with `WISP_DEMO` |
| `WISP_SHEET=quit\|app\|many\|leftovers\|consent\|access\|done` | With `WISP_DEMO`, opens that state with sample data; nothing can be removed |
| `WISP_PANEL=1`, `WISP_EXPAND=1` | With `WISP_SNAPSHOT`, captures the menu bar panel, or opens the first list |
| `WISP_GROUP`, `WISP_NO_ACCESS=1` | With `WISP_DEMO`, opens a group on the Clean page, or shows the Full Disk Access card |
| `WISP_DEMO=ready\|cleaning\|done` | App shows built-in sample data and never runs the engine |
| `WISP_SNAPSHOT=/path.png` | App saves a 2x image of its window and quits; the Clean button is disabled |
