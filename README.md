<div align="center">

<img src="docs/images/icon.png" width="128" alt="Wisp icon">

# Wisp

**The safe, one-click deep clean for developer Macs.**

Scans first, shows you exactly what it found, and only removes what can be rebuilt.
Your files, browser logins, passkeys and passwords are never touched.

[![CI](https://github.com/karanzykx/wisp/actions/workflows/ci.yml/badge.svg)](https://github.com/karanzykx/wisp/actions/workflows/ci.yml)
[![Latest release](https://img.shields.io/github/v/release/karanzykx/wisp?label=release)](https://github.com/karanzykx/wisp/releases/latest)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![OpenSSF Best Practices](https://www.bestpractices.dev/projects/19134/badge)](https://www.bestpractices.dev/projects/19134)
![macOS 11+](https://img.shields.io/badge/macOS-11%2B-black)
![Apple Silicon and Intel](https://img.shields.io/badge/Apple%20Silicon%20%2B%20Intel-universal-success)

[**Download Wisp.dmg**](https://github.com/karanzykx/wisp/releases/latest/download/Wisp.dmg) ·
[Homebrew](#install) · [How it stays safe](docs/SAFETY.md) · [How it works](docs/HOW_IT_WORKS.md) ·
[Changelog](CHANGELOG.md) · [Roadmap](#roadmap)

> **Status: preview release (v0.3.1).** Wisp is tested and usable, but it is early: behaviour can still change between
> 0.x versions, and the app is not notarised by Apple. New versions are small and numbered; what is planned next is
> in the [Roadmap](#roadmap). Ideas and bug reports are very welcome.

<br>

<img src="docs/images/clean.png" width="720" alt="Wisp showing the categories it found, with sizes and risk labels">

</div>

## Why Wisp

Developer Macs fill up with things that are safe to delete but scattered everywhere: Xcode DerivedData, package
manager downloads, Homebrew leftovers, `node_modules` from projects you finished a year ago, editor and browser caches.
General-purpose cleaners either miss most of it, or delete things they should not.

Wisp is built around one rule: **only data that can be rebuilt is ever removed, and every removal goes through a guard
that refuses anything else.**

- **Preview first.** A scan lists every category with its size. Expand one to see the exact folders in it.
- **You choose.** Untick anything. Risky categories are off by default and ask for confirmation.
- **Protects your logins.** Browser profiles (cookies, saved passwords, passkeys, extensions) are refused outright.
  Only the web *cache* is cleaned, and only when the browser is closed.
- **Handles open apps.** Offers to close them, cleans, and opens them again. Nothing is deleted while an app is using it.
- **Open source and testable.** The cleaner is one readable shell script with an end-to-end test suite
  and a built-in self-test you can run on your own Mac.

## Install

### Homebrew

```bash
brew install --cask karanzykx/tap/wisp
```

This installs `Wisp.app` and also puts a `wisp` command on your `PATH` for the terminal.
Update with `brew update && brew upgrade --cask wisp`, remove with `brew uninstall --zap --cask wisp`.

Recent Homebrew versions ask you to trust third-party taps. If it says the tap is not trusted, run
`brew trust --cask karanzykx/tap/wisp` and install again. That trusts this one app and nothing else.

### Direct download

1. Download [**Wisp.dmg**](https://github.com/karanzykx/wisp/releases/latest/download/Wisp.dmg).
2. Open it and drag **Wisp** to **Applications**.
3. Launch it once. See [First launch](#first-launch) below.

Every release lists a SHA-256 checksum (`Wisp.dmg.sha256`). To verify a download:

```bash
cd ~/Downloads && shasum -a 256 -c Wisp.dmg.sha256
```

### First launch

Wisp is open source and **not notarised by Apple**, so macOS shows a
warning the first time you open a downloaded copy. This is expected. Approve it once:

- **macOS 15 (Sequoia) or later:** open Wisp, dismiss the warning, then go to
  **System Settings → Privacy & Security**, scroll down to *"Wisp" was blocked* and choose **Open Anyway**.
- **macOS 14 or earlier:** right-click (or Control-click) **Wisp** and choose **Open**.
- **Or in Terminal:** `xattr -dr com.apple.quarantine /Applications/Wisp.app`

The Homebrew cask removes that quarantine flag for you after verifying the download's SHA-256 checksum, so
`brew install` needs no extra step. You can read exactly what it does in the
[tap's cask file](https://github.com/karanzykx/homebrew-tap/blob/main/Casks/wisp.rb).

## Clean

<p align="center"><img src="docs/images/clean.png" width="760" alt="The Clean page with one number and one button"></p>

Wisp scans when it opens. Press **Clean** and you are done. Nothing is deleted during the scan, and only files that your
Mac and your apps make again by themselves are ticked. **Review** opens any group, down to the single folder; the shield
next to a folder means *never clean this*.

**Open apps** often hold the biggest caches. If they do, Wisp offers to close them, cleans, and opens them again. Each app
closes the normal way, so it can ask you to save first, and you can leave any of them out.

<p align="center"><img src="docs/images/quit.png" width="760" alt="Wisp offering to close two open apps for a deeper clean"></p>

The Trash is never emptied unless you tick it or press **Empty the Trash** afterwards.

## Uninstall

<p align="center"><img src="docs/images/apps.png" width="760" alt="The Apps page with an app selected and the Uninstall button"></p>

Pick an app and press **Uninstall**, or drop an app on the window or the Dock icon. Wisp closes it, moves it and its hidden
files to the Trash, and checks the result. Tick several apps to remove them together.

- **You can put it back** from the result or from **History**, until you empty the Trash.
- **Settings and data** go too, unless you tick *Keep its settings and data*. For browsers, password managers and database
  or virtual machine apps they are kept unless you say otherwise.
- **Protected apps** are moved by Finder, which may ask for your password in its own window. Wisp never sees it and never
  runs anything as administrator.
- **Private app folders** need Full Disk Access. macOS lets no other app move them, whatever password you type. Without it
  Wisp says so first, removes the rest and keeps the folder on its list.
- **Nothing is forgotten.** If macOS or another app holds on to a file, Wisp keeps it listed with the reason until you try
  again, or tell it to leave the file.
- **Files another app uses** stay, and so does anything on your never-touch list.
- **Homebrew apps** are removed from Homebrew's records as well, so `brew list` stays right.
- **Unused** lists apps you have not opened for three months. **Leftovers** finds what apps you removed earlier left behind.

Every file is matched for a reason you can read under *Show the things that go*:

| Match | Evidence | Removed |
|---|---|---|
| Certain | Named after the app's identifier, or starts a program inside the app | yes |
| Strong | A group the app is signed to use, an installer receipt, or a Homebrew recipe naming the app | yes |
| Possible | Only the name matches | only if you tick it |

**Large Files** lists files over 250 MB so you can decide what to do with them, and shows which apps grew since a couple of
days ago.

> The screenshots use sample data.

## Menu bar

<p align="center"><img src="docs/images/panel.png" width="336" alt="The menu bar panel with one ring for storage, memory and processor, a clean button, network speed and what changed"></p>

Click the icon to see how your Mac is doing: one ring for storage, memory and processor, the network speed, the app using the
most memory, and **where your space went** since a couple of days ago. **Clean** clears browser, app and log caches right
there, without opening the window. The small ring in the menu bar fills up as your disk does.

Readings are taken only while the panel is open. Both the icon and what happens when you close the window are switches in
**Preferences**.

## Privacy

Wisp asks before it uninstalls something or looks inside an app's private folder, and says exactly what it is about to do. If
you give it Full Disk Access, it takes that as your answer and stops asking. **Preferences > Privacy** shows what Wisp may do
and a list of everything it did. That list, the history and the disk space record stay on your Mac.

## Updates

Wisp asks once whether to check daily. The check is a request to GitHub for the latest release and sends
nothing about you. *Update now* then installs it and offers a restart. Copies installed with Homebrew are upgraded
through Homebrew (Wisp copies the command); downloaded copies are installed only if the download carries the project's
signature. Version 0.2.0 is the first with updates, so copies of 0.1.0 need one manual update.

## What it cleans

| Category | What is removed | Default |
|---|---|:--:|
| Browser caches | Web page cache of Chrome, Edge, Brave, Firefox, Arc, Opera and Vivaldi | on |
| App caches | `~/Library/Caches` of closed apps. Apple system caches are skipped | on |
| Editor and chat-app caches | `Cache`, `GPUCache`, `CachedData` and logs of VS Code, Cursor, Slack, Docker Desktop and similar | on |
| Old logs | User logs older than 7 days (configurable) | on |
| Xcode build data | DerivedData and simulator caches. **Archives are never touched** | on |
| Unavailable simulators | `xcrun simctl delete unavailable` | on |
| Package caches | npm, Yarn, Bun, pip, uv, Poetry, Composer and Ivy download caches; `pnpm store prune` | on |
| Developer tool caches | Caches of pre-commit, Zig, mise, rustup, kubectl and the Android SDK manager. Each rebuilds itself the next time the tool runs | on |
| Language package downloads | Downloaded packages for Dart/Flutter, Conda/Mamba, NuGet, Hex, Cabal, Terraform and minikube. Projects need an install or restore step again, such as `pub get` or `dotnet restore` | off |
| Homebrew | `brew cleanup --prune=all` (installed software stays) | on |
| Docker | Untagged images and build cache. **Volumes and containers are never touched** | on |
| Device support symbols | Xcode iOS/watchOS/tvOS symbols, re-created when you connect a device | off |
| Gradle and Cargo stores | Build dependency caches. The next build re-downloads them | off |
| Unused Homebrew dependencies | `brew autoremove`, listed for review first | off |
| Old project dependencies | `node_modules`, PHP `vendor`, Maven `target` in projects idle for 90+ days, only next to a manifest **and** lockfile | off |
| Empty the Trash | Permanent, so off by default | off |

## What it never touches

Documents, Desktop, Downloads, Photos, Mail, Messages and iCloud · Keychains, passkeys and saved passwords ·
browser profiles, cookies and sessions · SSH keys · app settings and preferences · iPhone backups · Xcode Archives ·
Docker volumes (your databases) · Python virtualenvs · JetBrains Local History · Time Machine.

The full list and how each rule is enforced is in [docs/SAFETY.md](docs/SAFETY.md).

## Command line

The engine is a standalone script. After `brew install --cask karanzykx/tap/wisp` it is available as `wisp`;
from a clone it is `engine/wisp.sh`.

```bash
wisp --dry-run          # preview everything, delete nothing
wisp                    # interactive: shows sizes, asks before each category
wisp --yes              # no prompts: safe defaults only
wisp --only browsers,pkgcaches,xcode   # clean just these categories
wisp --insights         # list large files and big folders worth a look
wisp apps               # installed apps: source, size, last use
wisp apps info Slack    # every file that belongs to one app, and why
wisp apps uninstall Slack --dry-run   # everything that would go, nothing changed
wisp apps leftovers     # what apps you removed earlier left behind
wisp apps retry         # finish uninstalls that left something behind
wisp apps restore <id>  # put an uninstall back (ids: wisp apps history)
wisp --self-test        # prove the safety guards work on this Mac
wisp --help             # every option
```

## Configuration

Plain text files in `~/.config/wisp/` (Preferences > Cleaning edits these for you):

| File | Purpose |
|---|---|
| `keep.txt` | One path or folder name per line. Anything listed is **never** cleaned, e.g. `~/Library/Caches/com.spotify.client` or `Cursor` |
| `roots.txt` | Extra project folders (inside your home) to check for old `node_modules` / `vendor` / `target` |

Logs of every run are written to `~/Library/Logs/Wisp/`.

## Build from source

You only need the Xcode Command Line Tools (`xcode-select --install`).

```bash
git clone https://github.com/karanzykx/wisp.git
cd wisp
scripts/build.sh        # → dist/Wisp.app, dist/Wisp.dmg, dist/Wisp.dmg.sha256
```

Run the tests with `make test`. See [CONTRIBUTING.md](CONTRIBUTING.md).

## FAQ

**Will it log me out of Chrome, Gmail or anything else?**
No. Wisp never opens, reads or deletes a browser profile; the files that hold your sign-ins, passkeys and saved
passwords are on its never-touch list and rejected by its guard. It only clears the cache folder, and skips a browser
that is running.

**Why did it skip some apps?**
Nothing is deleted from under an open app. Wisp offers to close them first; choose *Clean without closing* to leave them alone.

**Is `--dry-run` really a dry run?**
Yes. Every deletion goes through three functions and each is a no-op in dry-run mode. The test suite checks this.

**Does it need admin rights?**
The app never runs anything as administrator. When macOS protects an app, Finder moves it to the Trash and may ask for your
password itself. On the command line, `sudo` is used only with `--system` or `--maintenance`.

**Which Macs and macOS versions work?**
The app is a universal binary (Apple Silicon and Intel) built for macOS 11 and later. Automated tests run on
macOS 15 on Apple Silicon; older versions and Intel Macs should work but are not covered by CI. Please open an
issue if they do not.

## Roadmap

Wisp ships in small, clearly numbered versions, each listed in the [changelog](CHANGELOG.md). Versions below 1.0.0 are
previews: usable and tested, but still evolving. The plan is public, tracked in
[milestones](https://github.com/karanzykx/wisp/milestones), and open to suggestions; plans can change.

| Version | Focus |
|---|---|
| **0.1.0** | First public preview: app, engine, safety checks, DMG download, Homebrew tap |
| **0.2.0** | Apps view, uninstaller with undo, menu bar Quick Clean, Preferences and signed in-app updates |
| **0.3** (current) | One-press clean that handles open apps, one-press uninstall that keeps track of anything left behind, leftovers of removed apps, menu bar panel, Privacy page, new layout |
| **0.4.0** (next) | Developer tool uninstalls and suggestions, more cleaning categories, scheduled cleans |
| **1.0.0** | Notarised app, stable safety rules, submission to official Homebrew |

Have an idea? [Start a discussion](https://github.com/karanzykx/wisp/discussions) or open a
[feature request](https://github.com/karanzykx/wisp/issues/new?template=feature_request.yml).

## Contributing and suggestions

Suggestions, bug reports and pull requests are welcome from everyone.

- **Suggest something:** [Discussions](https://github.com/karanzykx/wisp/discussions), or a feature request.
- **Report a bug:** use the [issue form](https://github.com/karanzykx/wisp/issues/new/choose).
- **Send code:** fork, branch, open a pull request. CI (lint, end-to-end tests, build) runs on every pull request.

**All changes are reviewed and merged by the maintainer only.** `main` is protected, requires passing checks, and nobody else
has write access. That is deliberate: Wisp deletes files, so every change to what can be removed gets a careful review.
Details, including how to add a category safely, are in [CONTRIBUTING.md](CONTRIBUTING.md). Security issues: see
[SECURITY.md](SECURITY.md).

## Support

Wisp is free. A star helps other people find it, and if it saved you some time you can
[buy me a coffee](https://buymeacoffee.com/zykx).

## License

[MIT](LICENSE) © 2026 KzyKx9959

Made by [Karan Pandya](https://karanpandya.in), who also makes [RepoMoor](https://github.com/karanzykx/repomoor).
