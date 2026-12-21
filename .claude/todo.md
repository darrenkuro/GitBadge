# GitBadge — todo

## Follow-ups
- [ ] `~/.config/gitbadge/config` exists only on the MacBook — needs Darren: move it into hm (`xdg.configFile`) so it is versioned and the iMac gets the same lists, then `! re` (2026-12-21)
- [ ] Look up git from Homebrew or Nix when Xcode and the Command Line Tools are missing (2026-12-21)
- [ ] Check the macOS 14 settings path from the README on a macOS 14 machine (2026-12-21)
- [ ] Clean filters from `.gitattributes` still run on `git status` (git-lfs needs them): decide whether a repo-level filter driver should be refused (2026-12-21)
- [ ] A repo with no credential helper anywhere logs one error line per fetch (`git config --get-regexp` exits 1 on no match) (2026-12-21)
- [ ] Build output written inside a repo re-runs its status every 2 s while it lasts; ignore paths git ignores if that shows up in CPU (2026-12-21)
- [ ] Confirm the app's plain bookmark still grants the extension access after a reboot; if not, apply the config at login (2026-12-21)
- [ ] Let the extension report crowded folders it finds at runtime, so the app can list them (2026-12-21)
- [ ] The apply-time scan stops at 50,000 folders: `42tirana/resources/data/exams` alone has ~55,000, so without that exclude crowded folders past it go unreported (2026-12-21)
- [ ] A global `url.<ssh>.insteadOf=https://github.com/` would send GitHub fetches back to ssh, which the extension refuses; document or override if anyone uses it (2026-12-21)
- [ ] CI floats on `macos-latest` and an unpinned `brew install xcodegen`; pin if it breaks (2026-12-21)
- [ ] Finder did not relaunch the extension within about two minutes of it being killed; `pluginkit -e ignore -i com.darrenkuro.GitBadge.Extension && pluginkit -e use -i com.darrenkuro.GitBadge.Extension` brought it back in a second. Find out when Finder relaunches it, and put the command in the README if badges can stay gone (2026-12-21)
- [ ] `updateGrants` keeps a folder's access by path for the life of the process: if it goes stale, applying the config again does not renew it, only an extension restart does (2026-12-21)
- [ ] The app's repo count skips hidden folders (`subfolders` uses `.skipsHiddenFiles`), but the extension badges a repo inside one when Finder shows it, so the count can be low (2026-12-21)
- [ ] `parseConfig` cuts a line at ` #`, so a path containing ` #` loses its end; allow quoting or only treat `#` at line start as a comment (2026-12-21)

## Future: Custom Badge Icons
- Current SF Symbols render as tiny colored blobs at badge size (~16px)
- Dropbox uses hand-crafted pixel-perfect PNGs (16×16, 32×32) for crisp badges
- Create custom icon assets in an Xcode asset catalog, load with `NSImage(named:)` instead of `NSImage(systemSymbolName:)`
- Design 6 icons at 16×16 and 32×32 (retina): clean, push, pull, dirty, diverged, noremote

## Future: Clickable Badge Actions
- The iCloud/Dropbox cloud-download icons are NOT FinderSync badges — they use the **FileProvider** framework
- FileProvider (`NSFileProviderItemDecorating`) provides native Finder decorations with click-to-act behavior
- FileProvider is designed for cloud storage providers with on-demand file download/eviction
- Two possible approaches for GitBadge:
  1. **FinderSync toolbar button** — `FIFinderSyncController` supports adding a toolbar item to Finder windows via `toolbarItemName`/`toolbarItemImage`/`toolbarItemToolTip`. Clicking it triggers `beginObservingDirectory` and custom actions. Simpler but limited to a toolbar button.
  2. **FileProvider extension** — Full native Finder integration with clickable decorations and custom actions (`NSFileProviderCustomAction`). Much more complex — requires implementing a file provider domain, item enumeration, etc. Overkill unless GitBadge evolves into a full git sync tool.
- References:
  - [NSFileProviderItemDecorating](https://developer.apple.com/documentation/fileprovider/nsfileprovideritemdecorating)
  - [NSFileProviderCustomAction](https://developer.apple.com/documentation/fileprovider/nsfileprovidercustomaction)
  - [WWDC21: Sync files to the cloud with FileProvider](https://developer.apple.com/videos/play/wwdc2021/10182/)
  - [FinderSync toolbar items](https://developer.apple.com/library/archive/documentation/General/Conceptual/ExtensibilityPG/Finder.html)
