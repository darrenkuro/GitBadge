# GitBadge TODO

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

## Cleanup
- [ ] Remove debug `os_log` statements before release
- [ ] Add a proper app icon for the host app (currently shows default Xcode "A" icon in Finder sidebar)
