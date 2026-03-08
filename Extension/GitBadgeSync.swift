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

    // Cache git status to avoid re-running git commands for folders
    // that haven't changed. Key = folder path, Value = badge identifier.
    private var statusCache: [String: String] = [:]
    private let cacheQueue = DispatchQueue(label: "com.darrenkuro.GitBadge.cacheQueue")

    // Real home directory — sandbox redirects HOME to the container.
    private let realHomePath = String(cString: getpwuid(getuid())!.pointee.pw_dir)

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
        // We watch ~/Documents/dev where all your git repos live.
        // Note: In sandbox, FileManager.homeDirectoryForCurrentUser returns
        // the container path, so we resolve the real home via passwd.
        let realHome = URL(fileURLWithPath: realHomePath)
        let devFolder = realHome.appendingPathComponent("Documents/dev")

        FIFinderSyncController.default().directoryURLs = [devFolder]
        os_log("GitBadgeSync init — monitoring: %{public}@, git: %{public}@", log: log, devFolder.path, gitURL.path)

        // ── Register badge images ───────────────────────────────────────
        // Each badge has: an image, a label (for accessibility), and an ID.
        // We define 6 states a git repo can be in.
        let badges: [(symbol: String, label: String, id: String, color: NSColor)] = [
            ("circle.fill", "Clean",     "clean",    .systemGreen),
            ("circle.fill", "Push",      "push",     .systemOrange),
            ("circle.fill", "Pull",      "pull",     .systemBlue),
            ("circle.fill", "Dirty",     "dirty",    .systemYellow),
            ("circle.fill", "Diverged",  "diverged", .systemRed),
            ("circle.fill", "No Remote", "noremote", .systemGray),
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
                forBadgeIdentifier: badge.id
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

        // Check cache first
        let cached = cacheQueue.sync { statusCache[url.path] }
        if let cached {
            FIFinderSyncController.default().setBadgeIdentifier(cached, for: url)
            return
        }

        // Run git status on a background thread to avoid blocking Finder.
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            let badge = self.checkGitStatus(at: url)
            os_log("Badge for %{public}@: %{public}@", log: log, url.lastPathComponent, badge)
            self.cacheQueue.sync { self.statusCache[url.path] = badge }
            FIFinderSyncController.default().setBadgeIdentifier(badge, for: url)
        }
    }

    // ─────────────────────────────────────────────────────────────────────
    // MARK: - Observation Lifecycle (protocol methods)
    // ─────────────────────────────────────────────────────────────────────

    // ObjC name: beginObservingDirectoryAtURL:
    override func beginObservingDirectory(at url: URL) {
        cacheQueue.sync { statusCache.removeAll() }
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
            cacheQueue.sync { _ = statusCache.removeValue(forKey: url.path) }
            requestBadgeIdentifier(for: url)
        }
    }

    // ─────────────────────────────────────────────────────────────────────
    // MARK: - Git Status Check
    // ─────────────────────────────────────────────────────────────────────

    // Runs git commands to determine repo state. Called on background thread.
    //
    // Decision tree:
    //   1. Any uncommitted changes?  → "dirty"
    //   2. Both ahead and behind?    → "diverged"
    //   3. Ahead of remote?          → "push"
    //   4. Behind remote?            → "pull"
    //   5. Otherwise                 → "clean"
    private func checkGitStatus(at url: URL) -> String {
        let path = url.path

        // Check for uncommitted changes: git status --porcelain
        let status = runGit(["status", "--porcelain"], in: path)
        let isDirty = !(status?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)

        if isDirty {
            return "dirty"
        }

        // Fetch latest remote refs so ahead/behind is accurate.
        // Ignore failure (offline, no remote, etc.)
        _ = runGit(["fetch", "--quiet"], in: path)

        // Check ahead/behind: git rev-list --left-right --count @{u}...HEAD
        // Output: "3\t1" = 3 behind, 1 ahead
        // Fails if no upstream → "noremote"
        guard let revList = runGit(
            ["rev-list", "--left-right", "--count", "@{u}...HEAD"], in: path
        ) else {
            return "noremote"
        }

        let parts = revList.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: "\t")

        guard parts.count == 2,
              let behind = Int(parts[0]),
              let ahead = Int(parts[1]) else {
            return "clean"
        }

        if ahead > 0 && behind > 0 { return "diverged" }
        if ahead > 0 { return "push" }
        if behind > 0 { return "pull" }

        return "clean"
    }

    private func runGit(_ arguments: [String], in directory: String) -> String? {
        let process = Process()
        let pipe = Pipe()

        process.executableURL = gitURL
        process.arguments = arguments
        process.currentDirectoryURL = URL(fileURLWithPath: directory)
        process.environment = ["HOME": realHomePath]
        let errPipe = Pipe()
        process.standardOutput = pipe
        process.standardError = errPipe

        do {
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                let errMsg = String(data: errData, encoding: .utf8) ?? ""
                os_log("git %{public}@ in %{public}@ exited %d: %{public}@", log: log,
                       arguments.joined(separator: " "), directory, process.terminationStatus, errMsg)
                return nil
            }
            return String(data: data, encoding: .utf8)
        } catch {
            os_log("git launch failed: %{public}@", log: log, error.localizedDescription)
            return nil
        }
    }
}
