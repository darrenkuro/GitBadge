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
//
// The badge comes from local refs and never waits on the network. A
// throttled background fetch then updates it; if the fetch fails, the
// badge from the last known remote state stays.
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

    // Runs at most 4 git status processes at a time.
    private let gitQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 4
        queue.qualityOfService = .utility
        return queue
    }()

    // Repos being fetched and when each was last tried, guarded by stateQueue.
    // A failed try counts too, so a broken remote is not retried in a loop.
    private var fetchInFlight: Set<String> = []
    private var lastFetch: [String: Date] = [:]

    // At most one fetch per repo in this interval, so opening a folder is
    // not a network call per repo. "Refresh Git Status" ignores it.
    private let fetchInterval: TimeInterval = 5 * 60

    // Fetches get their own queue so a slow remote never delays a badge.
    private let fetchQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 2
        queue.qualityOfService = .utility
        return queue
    }()

    // Folder whose repos get badges, relative to the home directory. Must match
    // the home-relative-path.read-write entry in GitBadgeExtension.entitlements.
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
                os_log("Failed to load SF Symbol: %{public}@", log: log, type: .error, badge.symbol)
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
        requestBadge(for: url, forceFetch: false)
    }

    private func requestBadge(for url: URL, forceFetch: Bool) {
        // Quick check: is this a git repo root?
        let gitDir = url.appendingPathComponent(".git").path
        guard FileManager.default.fileExists(atPath: gitDir) else {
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
            let status = self.updateBadge(for: url)
            self.stateQueue.sync { _ = self.inFlight.remove(path) }

            // The badge is up; a fetch can only change it if there is an upstream.
            if let status, hasUpstream(porcelainV2: status) {
                self.fetchInBackground(url, forced: forceFetch)
            }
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
            requestBadge(for: url, forceFetch: true)
        }
    }

    // ─────────────────────────────────────────────────────────────────────
    // MARK: - Git Status Check
    // ─────────────────────────────────────────────────────────────────────

    // Runs one local git status, then caches and shows its badge. Called on
    // background threads. Returns the raw output, nil when git could not run.
    // Badge rules: see GitStatus.swift.
    @discardableResult
    private func updateBadge(for url: URL) -> String? {
        // core.fsmonitor in a repo's config would make status run a program.
        let status = runGit(["status", "--porcelain=v2", "--branch"], in: url.path,
                            config: ["core.fsmonitor=false"],
                            environment: statusEnvironment, timeout: 10)
        // No result means git could not run: an empty identifier removes the badge.
        let identifier = status.map(badge(forPorcelainV2:))?.rawValue ?? ""
        stateQueue.sync { statusCache[url.path] = (identifier, Date()) }
        FIFinderSyncController.default().setBadgeIdentifier(identifier, for: url)
        return status
    }

    // ─────────────────────────────────────────────────────────────────────
    // MARK: - Background Fetch
    // ─────────────────────────────────────────────────────────────────────

    // Fetches the repo off the badge path if shouldFetch allows it, then
    // re-runs the local status. On any failure (offline, no credentials,
    // timeout) the badge from the local refs stays.
    private func fetchInBackground(_ url: URL, forced: Bool) {
        let path = url.path
        let now = Date()
        let due = stateQueue.sync { () -> Bool in
            guard shouldFetch(lastFetch: lastFetch[path], inFlight: fetchInFlight.contains(path),
                              forced: forced, now: now, minInterval: fetchInterval) else {
                return false
            }
            fetchInFlight.insert(path)
            lastFetch[path] = now
            return true
        }
        guard due else { return }

        fetchQueue.addOperation { [weak self] in
            guard let self else { return }
            // Neither hooks, a repo's upload-pack command nor its submodules run.
            let fetched = self.runGit(["fetch", "--quiet", "--no-recurse-submodules",
                                       "--upload-pack=git-upload-pack"], in: path,
                                      config: self.fetchConfig(in: path),
                                      environment: self.fetchEnvironment, timeout: 15) != nil
            self.stateQueue.sync { _ = self.fetchInFlight.remove(path) }
            if fetched { self.updateBadge(for: url) }
        }
    }

    // Config for a fetch that runs no program named in the repo's own config:
    // no hooks or alternate-refs command, and only credential helpers from the
    // user's and system config.
    private func fetchConfig(in path: String) -> [String] {
        let helpers = runGit(["config", "--show-scope", "-z",
                              "--get-regexp", #"^credential\..*helper$"#],
                             in: path, environment: statusEnvironment, timeout: 10)
        return ["core.hooksPath=/dev/null", "core.alternateRefsCommand=true"]
            + credentialHelperOverrides(showScopeOutput: helpers ?? "")
    }

    // ─────────────────────────────────────────────────────────────────────
    // MARK: - Git Runner
    // ─────────────────────────────────────────────────────────────────────

    // GIT_OPTIONAL_LOCKS=0 keeps status from rewriting .git/index under a lock.
    private var statusEnvironment: [String: String] {
        ["HOME": realHome.path, "GIT_OPTIONAL_LOCKS": "0"]
    }

    // A fetch must never prompt: no terminal prompt, ssh in batch mode. The
    // variables also override a repo's core.sshCommand, core.askPass and
    // core.gitProxy, and allow only the built-in transports (no ext::).
    private var fetchEnvironment: [String: String] {
        var environment = [
            "HOME": realHome.path,
            "GIT_TERMINAL_PROMPT": "0",
            "GIT_SSH_COMMAND": "/usr/bin/ssh -oBatchMode=yes -oConnectTimeout=5",
            "GIT_ASKPASS": "",
            "GIT_PROXY_COMMAND": "",
            "GIT_ALLOW_PROTOCOL": "file:git:http:https:ssh",
        ]
        // The launchd ssh-agent socket, when this process was given one.
        environment["SSH_AUTH_SOCK"] = ProcessInfo.processInfo.environment["SSH_AUTH_SOCK"]
        return environment
    }

    // Each config entry is passed as `-c key=value`, ahead of the subcommand.
    private func runGit(_ arguments: [String], in directory: String, config: [String] = [],
                        environment: [String: String], timeout: TimeInterval) -> String? {
        let output = run(gitURL, config.flatMap { ["-c", $0] } + arguments, in: directory,
                         environment: environment, timeout: timeout)
        if output == nil {
            os_log("git %{public}@ failed or timed out in %{private}@", log: log, type: .error,
                   arguments.first ?? "", directory)
        }
        return output
    }
}
