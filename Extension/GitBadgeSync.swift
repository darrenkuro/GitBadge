import Cocoa
import FinderSync
import os.log

private let log = OSLog(subsystem: "com.darrenkuro.GitBadge.Extension", category: "sync")

// ─────────────────────────────────────────────────────────────────────────────
// MARK: - FinderSync Extension
// ─────────────────────────────────────────────────────────────────────────────
//
// This is loaded by Finder itself — not by our host app. Finder creates an
// instance when it starts and calls our methods as the user navigates.
//
// FIFinderSync is a class that adopts the FIFinderSync protocol.
// The protocol methods are optional — we implement the ones we need.
// They use ObjC-style naming (requestBadgeIdentifierForURL: etc.)
//
// Our strategy: in requestBadgeIdentifier, check if the URL has a .git
// subdirectory. If not, skip it (no badge). If yes, check git status.
// This means we only run git commands on actual repo roots.
// ─────────────────────────────────────────────────────────────────────────────

class GitBadgeSync: FIFinderSync {

    // Cache git status so a badge shows at once. Key = folder path,
    // Value = badge identifier and when it was computed. An entry older
    // than maxAge is still shown, then refreshed in the background.
    private var statusCache: [String: (badge: String, at: Date)] = [:]
    private let maxAge: TimeInterval = 5

    // Repos with a status run in progress, so a repeated request starts no second one.
    private var inFlight: Set<String> = []

    // Serial queue guarding statusCache and inFlight.
    private let stateQueue = DispatchQueue(label: "com.darrenkuro.GitBadge.stateQueue")

    // Runs at most 4 git processes at a time.
    private let gitQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 4
        queue.qualityOfService = .utility
        return queue
    }()

    // Folder whose repos get badges, relative to the home directory. Must match
    // the home-relative-path entry in GitBadgeExtension.entitlements.
    private let watchedFolder = "Documents/dev"

    // Real home directory — sandbox redirects HOME to the container, and
    // FileManager.homeDirectoryForCurrentUser returns the container path,
    // so we resolve it via passwd.
    private let realHome: URL = {
        if let entry = getpwuid(getuid()), let dir = entry.pointee.pw_dir {
            return URL(fileURLWithPath: String(cString: dir))
        }
        return URL(fileURLWithPath: "/Users/" + NSUserName())
    }()

    // /usr/bin/git is an xcrun shim that refuses to run in sandbox.
    // Use the real git binary from Xcode or Command Line Tools directly.
    private let gitURL: URL = {
        let candidates = [
            "/Applications/Xcode.app/Contents/Developer/usr/bin/git",
            "/Library/Developer/CommandLineTools/usr/bin/git",
        ]
        for path in candidates {
            if FileManager.default.isExecutableFile(atPath: path) {
                return URL(fileURLWithPath: path)
            }
        }
        return URL(fileURLWithPath: "/usr/bin/git")
    }()

    override init() {
        super.init()

        // ── Register monitored folder ───────────────────────────────────
        // Finder only calls our methods for items inside these directories.
        let devFolder = realHome.appendingPathComponent(watchedFolder)

        FIFinderSyncController.default().directoryURLs = [devFolder]
        os_log("GitBadgeSync init — monitoring: %{public}@, git: %{public}@", log: log, devFolder.path, gitURL.path)

        // ── Register badge images ───────────────────────────────────────
        // Each badge has: an image, a label (for accessibility), and an ID.
        // We define 6 states a git repo can be in.
        let badges: [(symbol: String, label: String, id: Badge, color: NSColor)] = [
            ("circle.fill", "Clean",     .clean,    .systemGreen),
            ("circle.fill", "Push",      .push,     .systemOrange),
            ("circle.fill", "Pull",      .pull,     .systemBlue),
            ("circle.fill", "Dirty",     .dirty,    .systemYellow),
            ("circle.fill", "Diverged",  .diverged, .systemRed),
            ("circle.fill", "No Remote", .noremote, .systemGray),
        ]

        for badge in badges {
            guard let image = NSImage(systemSymbolName: badge.symbol,
                                      accessibilityDescription: badge.label) else {
                os_log("Failed to load SF Symbol: %{public}@", log: log, badge.symbol)
                continue
            }
            let tinted = image.withSymbolConfiguration(
                .init(pointSize: 14, weight: .bold)
                    .applying(.init(paletteColors: [badge.color]))
            )
            FIFinderSyncController.default().setBadgeImage(
                tinted ?? image,
                label: badge.label,
                forBadgeIdentifier: badge.id.rawValue
            )
        }
    }

    // ─────────────────────────────────────────────────────────────────────
    // MARK: - Badge Request (protocol method)
    // ─────────────────────────────────────────────────────────────────────

    // Called by Finder for each visible item. This is the hot path.
    // ObjC name: requestBadgeIdentifierForURL:
    override func requestBadgeIdentifier(for url: URL) {
        os_log("requestBadgeIdentifier called for: %{public}@", log: log, url.path)

        // Quick check: is this a git repo root?
        let gitDir = url.appendingPathComponent(".git").path
        guard FileManager.default.fileExists(atPath: gitDir) else {
            os_log("No .git dir at: %{public}@", log: log, gitDir)
            return  // Not a git repo — no badge
        }

        // Check cache first; a stale entry is shown, then refreshed below.
        let path = url.path
        let cached = stateQueue.sync { statusCache[path] }
        if let cached {
            FIFinderSyncController.default().setBadgeIdentifier(cached.badge, for: url)
            if Date().timeIntervalSince(cached.at) < maxAge { return }
        }

        // Skip if a status run for this repo is already in flight.
        guard stateQueue.sync(execute: { inFlight.insert(path).inserted }) else { return }

        // Run git status on a background thread to avoid blocking Finder.
        gitQueue.addOperation { [weak self] in
            guard let self else { return }
            // No result means git could not run: an empty identifier removes the badge.
            let badge = self.checkGitStatus(at: url)?.rawValue ?? ""
            os_log("Badge for %{public}@: %{public}@", log: log, url.lastPathComponent, badge)
            self.stateQueue.sync {
                self.statusCache[path] = (badge, Date())
                self.inFlight.remove(path)
            }
            FIFinderSyncController.default().setBadgeIdentifier(badge, for: url)
        }
    }

    // ─────────────────────────────────────────────────────────────────────
    // MARK: - Context Menu (protocol method)
    // ─────────────────────────────────────────────────────────────────────

    // ObjC name: menuForMenuKind:
    override func menu(for menuKind: FIMenuKind) -> NSMenu {
        let menu = NSMenu(title: "GitBadge")

        guard menuKind == .contextualMenuForItems else { return menu }

        let refreshItem = NSMenuItem(
            title: "Refresh Git Status",
            action: #selector(refreshStatus(_:)),
            keyEquivalent: ""
        )
        menu.addItem(refreshItem)

        return menu
    }

    @objc private func refreshStatus(_ sender: AnyObject?) {
        guard let items = FIFinderSyncController.default().selectedItemURLs() else { return }
        for url in items {
            stateQueue.sync { _ = statusCache.removeValue(forKey: url.path) }
            requestBadgeIdentifier(for: url)
        }
    }

    // ─────────────────────────────────────────────────────────────────────
    // MARK: - Git Status Check
    // ─────────────────────────────────────────────────────────────────────

    // Runs one git status to determine repo state. Called on background thread.
    // Returns nil when git could not run. Badge rules: see GitStatus.swift.
    private func checkGitStatus(at url: URL) -> Badge? {
        runGit(["status", "--porcelain=v2", "--branch"], in: url.path)
            .map(badge(forPorcelainV2:))
    }

    // GIT_OPTIONAL_LOCKS=0 keeps status from rewriting .git/index under a lock.
    private func runGit(_ arguments: [String], in directory: String) -> String? {
        let output = run(gitURL, arguments, in: directory,
                         environment: ["HOME": realHome.path, "GIT_OPTIONAL_LOCKS": "0"],
                         timeout: 10)
        if output == nil {
            os_log("git %{public}@ in %{public}@ failed or timed out", log: log,
                   arguments.joined(separator: " "), directory)
        }
        return output
    }
}
