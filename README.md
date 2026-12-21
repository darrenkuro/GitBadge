<h1 align="center">GitBadge</h1>

<p align="center">
  <img src="https://img.shields.io/badge/status-active%20development-yellow" alt="Status">
  <img src="https://img.shields.io/badge/platform-macOS%2014%2B-blue" alt="Platform">
  <img src="https://img.shields.io/badge/swift-5-orange" alt="Swift">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-green" alt="License"></a>
</p>

> A macOS FinderSync extension that badges git repo folders with their status at a glance.

---

## Overview

GitBadge adds colored status badges to git repository folders in Finder. Open a folder of repos and instantly see which have uncommitted changes, need a push, are behind remote, or have no upstream — without opening a terminal.

The folders it covers are listed in a config file (see [Configuration](#configuration)). Inside them, every folder Finder shows is checked for a `.git` directory. The badge comes from one local `git status --porcelain=v2 --branch` per repo, so it shows at once and never waits on the network. Finder asks for a badge only when it displays an item, so the extension also watches the included folders for file events: an edit, commit or checkout in a repo that already has a badge re-runs its status within about 2 seconds, even in a window left open.

A background `git fetch` over HTTPS brings the remote state up to date: when Finder displays a repo, on a timer while the extension runs, and from the context menu. Each repo is fetched at most once every 5 minutes (the menu ignores that limit), with a 15-second timeout and no prompts, so in an open window Pull and Diverged are at most about 6 minutes old. At most 60 fetches start in any 5 minutes, and repos in a [crowded folder](#crowded-folders) are never fetched. If a fetch fails (offline, no credentials, timeout), the badge keeps showing the last known remote state.

## Badge States

| Badge | Color | Meaning |
|-------|-------|---------|
| ● | Green | **Clean** — working tree clean, up to date with remote |
| ● | Orange | **Push** — ahead of remote, needs push |
| ● | Blue | **Pull** — behind remote, needs pull |
| ● | Yellow | **Dirty** — uncommitted changes |
| ● | Red | **Diverged** — both ahead and behind remote |
| ● | Gray | **No Remote** — no upstream tracking branch, upstream ref missing, or detached HEAD |

No badge on a repo means git could not run there.

## Project Structure

```
GitBadge/
├── .github/workflows/ci.yml       # Build and test on GitHub Actions
├── App/
│   ├── AppIcon.icns
│   ├── ApplyConfig.swift          # Reads the config file, grants its folders, reports the result
│   ├── GitBadgeApp.swift          # Host app — status window, or printed status from a terminal
│   ├── GitBadge.entitlements
│   └── Info.plist
├── Extension/
│   ├── GitBadgeSync.swift         # FinderSync extension — badge requests, cache, file events, fetch
│   ├── GitStatus.swift            # Pure logic — status parser, fetch and refresh decisions, git runner
│   ├── GitBadgeExtension.entitlements
│   └── Info.plist
├── Shared/
│   ├── GitPath.swift              # Pure logic — where git is looked for
│   ├── Scope.swift                # Pure logic — config parser, include/exclude matching, crowded folders
│   └── SharedSettings.swift       # App-group keys the app writes and the extension reads
├── Tests/
│   ├── GitPathTests.swift         # Unit tests for GitPath.swift
│   ├── GitStatusTests.swift       # Unit tests for GitStatus.swift
│   └── ScopeTests.swift           # Unit tests for Scope.swift
└── project.yml                    # xcodegen project definition
```

## Usage

### Prerequisites

- macOS 14.0+
- git: from Xcode or the Command Line Tools, else from Homebrew or Nix
- [xcodegen](https://github.com/yonaskolb/XcodeGen)

### Build & Install

Signing is automatic with the team in `project.yml`; set `DEVELOPMENT_TEAM` to your own.

```sh
xcodegen generate
xcodebuild -scheme GitBadge -configuration Release -derivedDataPath build build
APP=build/Build/Products/Release/GitBadge.app
EXT=Contents/PlugIns/GitBadgeExtension.appex

pkill -x GitBadgeExtension
rm -rf /Applications/GitBadge.app && ditto "$APP" /Applications/GitBadge.app

# The build copy registers itself as a second extension: remove it
pluginkit -r "$PWD/$APP/$EXT"
rm -rf build

pluginkit -a "/Applications/GitBadge.app/$EXT"
pluginkit -m -v -i com.darrenkuro.GitBadge.Extension   # path under /Applications
open -g -a GitBadge                                     # apply the config file
```

To run the tests:

```sh
xcodebuild -scheme GitBadge -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO build test
```

### Enable the Extension

1. **System Settings → General → Login Items & Extensions → Extensions**
2. In the **GitBadge** row, click ⓘ and turn **File Provider** on
3. Open a folder you included in Finder

On macOS 14 the switch is under **Privacy & Security → Extensions → Added Extensions**. From a terminal: `pluginkit -e use -i com.darrenkuro.GitBadge.Extension`.

### Configuration

GitBadge reads `~/.config/gitbadge/config` (`$XDG_CONFIG_HOME/gitbadge/config` when the app sees that variable). It can be a symlink, so a dotfiles manager such as home-manager can own it. One directive per line; a line whose first non-blank character is `#` is a comment. A `#` anywhere else is part of the line, so a path may contain one and a comment cannot follow a directive:

```
include ~/Documents
exclude ~/Documents/clones
exclude build
limit 50
```

| Directive | Meaning |
|-----------|---------|
| `include <path>` | A folder whose repos get badges, and everything below it. Several allowed. |
| `exclude <path>` | A path starting with `/` or `~/`: that folder and everything below it. |
| `exclude <name>` | A folder name or glob (`node_modules`, `*.photoslibrary`), matched against every folder name below an include, ignoring case. |
| `limit <n>` | The crowded-folder threshold, 50 by default. |

- Excludes always win, even over an include inside them. `node_modules`, `~/Library`, `~/.Trash` and `~/Downloads` are always excluded.
- Without a config file nothing gets a badge; the app shows the path and an example.
- The app is the only reader of the file. **Apply a change by running the app again**: `open -g -a GitBadge`. It checks the file, grants the extension access to each include, hands the settings over and shows a status window: the config path, the git it found, includes with their repo counts, excludes, the limit, any errors (by line number; with an error nothing is applied and the previous settings stay) and crowded folders. The count stops after 50,000 folders or 5 seconds per include; then the window names the folder that took most of it, with its `exclude` line, since crowded folders past that point go unreported.
- From a terminal, `/Applications/GitBadge.app/Contents/MacOS/GitBadge` applies the file and prints the same status instead of opening a window; it exits non-zero on a config error.

### Crowded Folders

A folder with more than `limit` repos among its direct children (a dump of clones, say) is crowded: its repos keep their local badges but are never fetched, so one Finder window can never start hundreds of fetches. The app reports each crowded folder it finds with its repo count and the `exclude` line that hides it; the extension recounts at runtime (once a minute per folder), so a dump that appears later is safe too.

### Context Menu

Right-click any repo folder for **Refresh Git Status** to re-check it and fetch right away, ignoring the 5-minute limit (not the crowded rule or the 60-fetch cap).

### Multiple Accounts

GitBadge fetches over HTTPS only and authenticates through the credential helpers in your global git config. Nothing in the app is account-aware.

**GitHub SSH remotes** (`git@github.com:…`, `ssh://git@github.com/…`) are fetched over HTTPS: the fetch passes `-c url.https://github.com/.insteadOf=git@github.com:` (and the same for `ssh://git@github.com/`), so your HTTPS credential helpers apply to them too. SSH remotes on other hosts are not fetched and keep their local badge. Pushes and your own fetches are unaffected.

A global rule the other way, `url."git@github.com:".insteadOf https://github.com/`, sends every GitHub fetch to ssh, which GitBadge refuses, so those repos keep their local badge. To push over ssh while fetching over HTTPS, use `pushInsteadOf` instead:

```ini
[url "git@github.com:"]
    pushInsteadOf = https://github.com/
```

**HTTPS with the GitHub CLI** — `gh auth git-credential` answers only for gh's *active* account. With two accounts, repos that only the inactive one can reach fail to fetch and keep their local badge: that is the fallback, not an error.

The fix lives in git config, not in GitBadge: git picks a credential helper by URL prefix, so an org-specific helper can hand out a named account's token. In `~/.gitconfig`:

```ini
[credential "https://github.com/work-org"]
    helper =
    helper = "!f() { test \"$1\" = get && echo username=work-account && echo \"password=$(/opt/homebrew/bin/gh auth token --user work-account)\"; }; f"
```

- The empty `helper =` clears the helper inherited from the broader `https://github.com` entry, for this prefix only.
- Matching is per path segment: `work-org` does not match `work-org2`.
- Use the full path to `gh` (`command -v gh`): GitBadge runs git without your shell's `PATH`.
- `gh` commands themselves still follow the active account.

---

<details>
<summary>Notes</summary>

### Sandbox

FinderSync extensions must run sandboxed. This creates several constraints:

- **HOME redirect** — the sandbox maps `~/` to `~/Library/Containers/<bundle-id>/Data/`, so git can't find `~/.gitconfig`. The extension resolves the real home via `getpwuid()` and passes it as `HOME` to git.
- **xcrun blocked** — `/usr/bin/git` is an xcrun shim that refuses to run in a sandbox. The extension uses the real git binary from Xcode or the Command Line Tools directly. Without either, the app looks for git from Homebrew (`/opt/homebrew/bin`, `/usr/local/bin`) or Nix (the home-manager, user, nix-darwin and default profiles), resolves its links into the store and hands that path to the extension; after an upgrade or garbage collection removes it, run `open -g -a GitBadge` again.
- **Folder access by bookmark** — the extension has no fixed folder in its entitlements. The host app (not sandboxed) makes a plain bookmark of each include and stores it in the shared app group (`$(DEVELOPMENT_TEAM).com.darrenkuro.GitBadge`); the extension resolves it, which grants read-write access to that folder (a fetch writes `.git`) and nothing outside it. The app makes the bookmarks again at each run and the extension renews its access from them, so if badges ever stop, run `open -g -a GitBadge`. The write boundary is the include itself: excluded folders inside it are kept out by GitBadge's checks, not by the sandbox, so narrower includes are safer.
- **Entitlements** — extension: `app-sandbox`, `network.client` (for the fetch), the app group, and read-only `~/.gitconfig`, `~/.config/git/`, `~/.config/gh/` (the `gh` credential helper; its token comes from the keychain), `/nix/store/` (where home-manager keeps git config and `gh`), `/opt/homebrew/` and `/usr/local/` (a Homebrew git). Nothing under `~/.ssh` is readable. Host app: the app group only. A fetch that needs anything else fails quietly and the badge keeps the last known remote state.
- **Read-only status** — `git status` runs with `GIT_OPTIONAL_LOCKS=0`, so a badge check never rewrites `.git/index` under a commit or rebase in a terminal.
- **Repo config runs nothing** — git runs unasked in every covered repo, so settings in a repo's own config that make git start a program are overridden. Status: `-c core.fsmonitor=false`. Fetch: `-c core.hooksPath=/dev/null` (a fetch runs the `reference-transaction` hook), `-c core.alternateRefsCommand=true`, `--upload-pack=git-upload-pack` (`remote.<name>.uploadpack`), `--no-recurse-submodules`, the variables `GIT_ASKPASS` and `GIT_PROXY_COMMAND` (`core.askPass`, `core.gitProxy`), and `GIT_ALLOW_PROTOCOL=file:git:http:https` (no ssh, so no `core.sshCommand`; no `ext::` or remote helpers). The same keys in your global config are overridden too, except credential helpers: those from your global and system config are kept, those from the repo's config are dropped. Not covered: clean filters from `.gitattributes`, which git-lfs needs to compare files.

### FinderSync vs FileProvider

Badge icons in FinderSync are static image overlays rendered at ~16px by Finder. They are not clickable. The iCloud/Dropbox cloud-download icons use a different system entirely — the **FileProvider** framework (`NSFileProviderItemDecorating`), which provides native Finder decorations with click-to-act behavior. FileProvider is designed for cloud storage sync and requires implementing file provider domains, item enumeration, and materialization — a much heavier architecture.

### Thread Safety

The scope, the badge cache, the in-flight, pending and last-fetch bookkeeping, the crowded-folder cache and the fetch budget are plain Swift values accessed from both the main thread (badge requests, settings changes) and background threads (git runs, file events, the fetch timer). All access goes through the serial `stateQueue`. Status runs and fetches use separate operation queues, capped at 4 and 2 processes, so a slow remote never delays a badge.

</details>

---

## License

[MIT](LICENSE) - Darren Kuro
