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

The extension monitors `~/Documents/dev` and checks each subfolder for a `.git` directory. It runs `git status` and `git rev-list` in parallel across all repos, with `git fetch` to ensure remote tracking is accurate.

## Badge States

| Badge | Color | Meaning |
|-------|-------|---------|
| ● | Green | **Clean** — working tree clean, up to date with remote |
| ● | Orange | **Push** — ahead of remote, needs push |
| ● | Blue | **Pull** — behind remote, needs pull |
| ● | Yellow | **Dirty** — uncommitted changes |
| ● | Red | **Diverged** — both ahead and behind remote |
| ● | Gray | **No Remote** — no upstream tracking branch configured |

## Project Structure

```
GitBadge/
├── App/
│   └── GitBadgeApp.swift          # Minimal host app (required for extension loading)
├── Extension/
│   ├── GitBadgeSync.swift         # FinderSync extension — badge logic, git commands
│   ├── GitBadgeExtension.entitlements
│   └── Info.plist
├── project.yml                    # xcodegen project definition
└── tasks/
    └── todo.md
```

## Usage

### Prerequisites

- macOS 14.0+
- Xcode (or Command Line Tools) with git
- [xcodegen](https://github.com/yonaskolb/XcodeGen)

### Build & Install

```sh
xcodegen generate
xcodebuild -scheme GitBadge -configuration Debug build
cp -R ~/Library/Developer/Xcode/DerivedData/GitBadge-*/Build/Products/Debug/GitBadge.app /Applications/
open /Applications/GitBadge.app
```

### Enable the Extension

1. **System Settings → General → Login Items & Extensions → Finder Extensions**
2. Toggle **GitBadgeExtension** on
3. Navigate to `~/Documents/dev` in Finder

### Context Menu

Right-click any repo folder for **Refresh Git Status** to clear the cache and re-check.

---

<details>
<summary>Notes</summary>

### Sandbox

FinderSync extensions must run sandboxed. This creates several constraints:

- **HOME redirect** — the sandbox maps `~/` to `~/Library/Containers/<bundle-id>/Data/`, so git can't find `~/.gitconfig`. The extension resolves the real home via `getpwuid()` and passes it as `HOME` to git.
- **xcrun blocked** — `/usr/bin/git` is an xcrun shim that refuses to run in a sandbox. The extension uses the real git binary from the Xcode toolchain directly.
- **Entitlements** — the extension needs `network.client` (for `git fetch`) and a temporary file access exception for read-write to `/`.

### FinderSync vs FileProvider

Badge icons in FinderSync are static image overlays rendered at ~16px by Finder. They are not clickable. The iCloud/Dropbox cloud-download icons use a different system entirely — the **FileProvider** framework (`NSFileProviderItemDecorating`), which provides native Finder decorations with click-to-act behavior. FileProvider is designed for cloud storage sync and requires implementing file provider domains, item enumeration, and materialization — a much heavier architecture.

### Thread Safety

`statusCache` is a plain Swift dictionary accessed from both the main thread (badge requests) and background threads (git status checks). All access is protected by a serial `DispatchQueue`.

</details>

---

## License

[MIT](LICENSE) - Darren Kuro
