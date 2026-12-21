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

GitBadge adds colored status badges to git repository folders in Finder. Navigate to your dev directory and instantly see which repos have uncommitted changes, need a push, are behind remote, or have no upstream — without opening a terminal.

The extension monitors `~/Documents/dev` and checks each subfolder for a `.git` directory. The badge comes from one local `git status --porcelain=v2 --branch` per repo, so it shows at once and never waits on the network. Finder asks for a badge only when it displays an item, so the extension also watches the folder for file events: an edit, commit or checkout in a repo that already has a badge re-runs its status within about 2 seconds, even in a window left open.

A background `git fetch` brings the remote state up to date: when Finder displays a repo, on a timer while the extension runs, and from the context menu. Each repo is fetched at most once every 5 minutes (the menu ignores that limit), with a 15-second timeout and no prompts, so in an open window Pull and Diverged are at most about 6 minutes old. If a fetch fails (offline, no credentials, timeout), the badge keeps showing the last known remote state.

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
│   ├── GitBadgeApp.swift          # Minimal host app (required for extension loading)
│   └── Info.plist
├── Extension/
│   ├── GitBadgeSync.swift         # FinderSync extension — badge requests, cache, file events, fetch
│   ├── GitStatus.swift            # Pure logic — status parser, fetch and refresh decisions, git runner
│   ├── GitBadgeExtension.entitlements
│   └── Info.plist
├── Tests/
│   └── GitStatusTests.swift       # Unit tests for GitStatus.swift
└── project.yml                    # xcodegen project definition
```

## Usage

### Prerequisites

- macOS 14.0+
- Xcode (or Command Line Tools) with git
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
```

To run the tests:

```sh
xcodebuild -scheme GitBadge -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO build test
```

### Enable the Extension

1. **System Settings → General → Login Items & Extensions → Extensions**
2. In the **GitBadge** row, click ⓘ and turn **File Provider** on
3. Navigate to `~/Documents/dev` in Finder

On macOS 14 the switch is under **Privacy & Security → Extensions → Added Extensions**. From a terminal: `pluginkit -e use -i com.darrenkuro.GitBadge.Extension`.

### Context Menu

Right-click any repo folder for **Refresh Git Status** to re-check it and fetch right away, ignoring the 5-minute limit.

### Multiple Accounts

GitBadge runs your own git with your global git config, so a fetch authenticates however your git does. Nothing in the app is account-aware.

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

**SSH remotes** authenticate with whatever key ssh offers (the agent or a key in `~/.ssh`): one identity per host, unless you set up host aliases in `~/.ssh/config`. A repo's own `core.sshCommand` is ignored, so aliases are the way to pick a key per repo. The sandbox can read only the key paths listed in the entitlements (see Notes → Sandbox).

---

<details>
<summary>Notes</summary>

### Sandbox

FinderSync extensions must run sandboxed. This creates several constraints:

- **HOME redirect** — the sandbox maps `~/` to `~/Library/Containers/<bundle-id>/Data/`, so git can't find `~/.gitconfig`. The extension resolves the real home via `getpwuid()` and passes it as `HOME` to git.
- **xcrun blocked** — `/usr/bin/git` is an xcrun shim that refuses to run in a sandbox. The extension uses the real git binary from the Xcode toolchain directly.
- **Entitlements** — the extension gets the network (for the background fetch), read-write access to the watched folder only (a fetch writes `.git`), and read-only access to the rest of what git needs: its config (`~/.gitconfig`, `~/.config/git/`, and `/nix/store/`, where home-manager keeps that config) and what authenticates a fetch. For HTTPS that is `~/.config/gh/`, used by the `gh` credential helper; for SSH it is `~/.ssh/known_hosts`, the key `~/.ssh/id_rsa` and the file included from `~/.ssh/config`. A fetch that needs anything else fails quietly and the badge keeps the last known remote state.
- **Read-only status** — `git status` runs with `GIT_OPTIONAL_LOCKS=0`, so a badge check never rewrites `.git/index` under a commit or rebase in a terminal.
- **Repo config runs nothing** — git runs unasked in every repo in the folder, so settings in a repo's own config that make git start a program are overridden. Status: `-c core.fsmonitor=false`. Fetch: `-c core.hooksPath=/dev/null` (a fetch runs the `reference-transaction` hook), `-c core.alternateRefsCommand=true`, `--upload-pack=git-upload-pack` (`remote.<name>.uploadpack`), `--no-recurse-submodules`, and the variables `GIT_SSH_COMMAND`, `GIT_ASKPASS` and `GIT_PROXY_COMMAND` (`core.sshCommand`, `core.askPass`, `core.gitProxy`) and `GIT_ALLOW_PROTOCOL` (built-in transports only: no `ext::` or remote helpers). The same keys in your global config are overridden too, except credential helpers: those from your global and system config are kept, those from the repo's config are dropped. Not covered: clean filters from `.gitattributes`, which git-lfs needs to compare files.
- **Another folder** — change `watchedFolder` in `Extension/GitBadgeSync.swift` and the `home-relative-path.read-write` entry in `Extension/GitBadgeExtension.entitlements`.

### FinderSync vs FileProvider

Badge icons in FinderSync are static image overlays rendered at ~16px by Finder. They are not clickable. The iCloud/Dropbox cloud-download icons use a different system entirely — the **FileProvider** framework (`NSFileProviderItemDecorating`), which provides native Finder decorations with click-to-act behavior. FileProvider is designed for cloud storage sync and requires implementing file provider domains, item enumeration, and materialization — a much heavier architecture.

### Thread Safety

The badge cache and the in-flight, pending and last-fetch bookkeeping are plain Swift collections accessed from both the main thread (badge requests) and background threads (git runs, file events, the fetch timer). All access goes through the serial `stateQueue`. Status runs and fetches use separate operation queues, capped at 4 and 2 processes, so a slow remote never delays a badge.

</details>

---

## License

[MIT](LICENSE) - Darren Kuro
