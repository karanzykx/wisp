# Changelog

All notable changes to Wisp are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project uses
[Semantic Versioning](https://semver.org/).

**Versioning:** versions below 1.0.0 are *preview* releases. They are tested and usable, but behaviour can still change between
minor versions (0.1 → 0.2 → 0.3). **1.0.0** will mean a notarised app and a stable set of safety rules. What is planned next is
tracked in the [milestones](https://github.com/karanzykx/wisp/milestones) and the roadmap in the README.

Every pull request that changes behaviour adds a line under **Unreleased**; the maintainer moves them under a version heading when
cutting a release.

## [Unreleased]

## [0.3.1] - 2027-01-01

Fixes for 0.3.0. If you gave Wisp Full Disk Access, turn it on again after the update, because macOS ties it to one version.

### Added
- Once Wisp has Full Disk Access, it says which files of an earlier removal can go now, in the window and in the menu bar panel,
  and finishes the job with one press.

### Changed
- Parts of one removed app are listed once under Leftovers, not once for each part.

### Fixed
- Opening the window while the menu bar panel was still looking for junk ended in "Another clean is already running". The window
  now goes first.
- An app that was uninstalled and then installed again could have files listed as leftovers.
- "Put back" on a removal where nothing had moved made Wisp forget the files that stayed. It now says there is nothing to put back.
- Leftovers that all had to stay are no longer reported as removed.
- Emptying the Trash after a clean no longer repeats the earlier categories in its History entry.
- Files moved to the Trash from Large Files are written down on the Privacy page, like everything else.

## [0.3.0] - 2026-12-27

**Simpler, and nothing gets lost.** Clean and uninstall are one press each, and the menu bar shows how your Mac is doing. Copies
of 0.2.0 can update from inside the app. If you gave Wisp Full Disk Access, turn it on again
after the update, because macOS ties it to one version.

### Added
- **Close and clean.** Caches held by open apps used to be skipped. Wisp now shows how much they hold, offers to close
  those apps, cleans, and opens them again. An app with unsaved work gets to ask first.
- **Leftovers:** finds what apps you removed earlier left behind, by strict rules, and moves it to the Trash.
- Uninstall several apps at once, or by dropping an app on the window or the Dock icon.
- **New menu bar panel** in Wisp's own look: storage, memory and processor in one ring, network speed, the app using the most
  memory, the last clean, and a clean you can run without opening the window. The icon is a ring that fills up with your disk.
- **Where your space went:** Wisp remembers free space and app sizes, and tells you what grew since a couple of days ago.
- **Nothing left behind is forgotten.** A file that could not be moved stays listed with its reason in History, Leftovers and the
  menu bar panel, with *Try again* and *Leave it*. On the command line: `wisp apps retry`.
- When only Full Disk Access would help, Wisp says so before it starts and shows how to turn it on. It never sends you through
  password windows for something macOS will refuse.
- **Wisp asks first.** Before an uninstall it lists what it is about to do, unless you gave it Full Disk Access or chose not to
  be asked. A new **Privacy** page shows its permissions and everything it did.
- Only one copy of Wisp runs at a time. Opening another one closes the older copy, after any clean it is busy with.
- History entries open to show every file and where it is now.
- Uninstalls also find recent-document lists and crash records of the app.

### Changed
- **Uninstalling is one press.** Wisp closes the app and Finder moves what macOS protects, asking for your password itself if
  it needs it. There are no more commands to copy, and Wisp never runs anything as administrator.
- Settings and data are now removed with an app by default, and can be put back. For browsers, password managers and
  database or virtual machine apps they are still kept unless you choose otherwise.
- Homebrew apps now go to the Trash like any other, so they can be put back, and Homebrew's record goes with them.
- **New layout:** a larger window with a sidebar, one button on the Clean page, a list beside the details on the Apps page,
  larger text and stronger contrast. Pages no longer stretch with the window.
- Cleaning no longer repeats the whole scan, so it finishes much sooner.

### Fixed
- Quitting Wisp during an uninstall now waits until the uninstall is finished.
- Putting an app back failed for folders such as `~/.vscode`.

## [0.2.0] - 2026-12-10

**Apps, uninstaller, menu bar and updates.** Wisp 0.1.0 has no updater, so copies of 0.1.0 need one manual update
(download the new DMG, or `brew upgrade --cask wisp`). From 0.2.0 on, updates can be installed from inside the app.

### Fixed
- **Empty the Trash** showed "n/a" and could not empty the Trash from the app. Without Full Disk Access it now shows about
  how many items it holds, and says that their size is hidden by macOS. Emptying asks Finder, which macOS allows once
  under Privacy & Security > Automation; if that is refused, Wisp says so and links to the setting instead of
  reporting success. The app's Info.plist now carries the reason macOS shows in that prompt.

### Added
- **Apps view** (read-only): a new tab and the `wisp apps` command list installed apps with their install source,
  size, last use and matched files. Every match is marked Certain, Strong or Possible with its reason, shared files are
  flagged, and bundled uninstallers and system extensions are pointed out. Scanning changes nothing.
- **Uninstaller**: warnings first, then a reviewable list. Keeps your data unless you ask, moves files to the Trash and
  can put them back, hands Finder or password steps to you, and reports anything left behind. Also available as
  `wisp apps uninstall`, with `--dry-run`.
- **Menu bar icon** with free disk space and a previewed Quick Clean of safe categories.
- **In-app updates**: an optional daily check and a restart prompt. Downloads are installed only when signed with the
  project's key; Homebrew copies get the upgrade command instead.

### Changed
- Settings is now **Preferences**, with General, Cleaning, Updates and About pages.
- Roadmap: the uninstaller is planned for 0.2.0 to 0.4.0. More cleaning categories and scheduled cleans move later.

## [0.1.0] - 2026-11-18

**First public preview.** The cleaner, the app and the safety checks are complete enough to use daily; the next versions add
more categories and automation (see the roadmap).

### Added
- **Wisp.app**: a native window (SwiftUI, universal binary for Apple Silicon and Intel, macOS 11+) that scans first,
  shows every category with its size and risk, lets you expand and untick anything, and only then cleans.
- **Large Files** tab: files over 250 MB found through Spotlight, with *Show in Finder* and *Move to Trash*
  (recoverable). App data is shown but never offered for removal.
- **History** tab and a **Settings** tab with a never-clean list, tunable log and project age rules,
  extra project folders, and a one-click safety check.
- **`wisp` engine** (`engine/wisp.sh`, bash 3.2 compatible): browser, app, editor and Xcode caches, old logs,
  package-manager caches (npm, Yarn, Bun, pip, uv, Poetry, Composer, Ivy), Gradle and Cargo stores, Homebrew,
  Docker leftovers, old `node_modules` / `vendor` / `target` folders, and the Trash.
- Safety model: an allowlist guard on every deletion, browser profiles (logins, passkeys, saved passwords)
  refused outright, in-use files and running apps skipped, symlinks never followed, one clean at a time,
  and a real `--dry-run`.
- `--self-test` command, a ShellCheck-clean engine, and an end-to-end test suite that runs the real engine against
  a throwaway home folder.
- Direct DMG download (with SHA-256) and a Homebrew tap: `brew install --cask karanzykx/tap/wisp`.
- A registry of developer tool caches (`TOOL_CACHES` in the engine) and two categories built on it: **Developer tool caches**
  (safe, on by default) and **Language package downloads** (off by default, marked Reinstall because projects need an
  install or restore step again). It starts with Dart/Flutter and Conda/Mamba packages, thanks to @P1LOTRX, plus NuGet, Hex,
  Cabal, the Terraform plugin cache, minikube, rustup, pre-commit, Zig, mise, kubectl and the Android SDK manager.
  Supporting another tool is one line, and the tests check every entry automatically.
- `wisp --list-targets` prints every folder in the registry.

### Known limitations
- The app is not notarised by Apple, so macOS asks for one extra approval on first launch; see the README.
- Automated tests run on macOS 15 (Apple Silicon). Intel Macs and macOS 11 to 14 are supported by the build but not
  covered by CI.

[Unreleased]: https://github.com/karanzykx/wisp/compare/v0.3.1...HEAD
[0.3.1]: https://github.com/karanzykx/wisp/compare/v0.3.0...v0.3.1
[0.3.0]: https://github.com/karanzykx/wisp/compare/v0.2.0...v0.3.0
[0.2.0]: https://github.com/karanzykx/wisp/compare/v0.1.0...v0.2.0
[0.1.0]: https://github.com/karanzykx/wisp/releases/tag/v0.1.0
