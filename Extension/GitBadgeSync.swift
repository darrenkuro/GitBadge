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
//
// Finder asks again only when it redisplays an item, so badges already shown
// are kept current by file events (local status) and a timer (fetch).
// ─────────────────────────────────────────────────────────────────────────────

class GitBadgeSync: FIFinderSync {

    // Cache git status so a badge shows at once. Key = folder path,
    // Value = badge identifier, when it was computed, and whether the branch
    // has an upstream. An entry older than maxAge is still shown, then
    // refreshed in the background.
    private var statusCache: [String: (badge: String, at: Date, upstream: Bool)] = [:]
    private let maxAge: TimeInterval = 5

    // Repos with a status run in progress, so a repeated request starts no second one.
    private var inFlight: Set<String> = []

    // Repos whose files changed during their status run: each runs once more.
    private var pending: Set<String> = []

    // Serial queue guarding statusCache, inFlight and pending.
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

    // At most 60 fetch starts per 5 minutes across all repos, guarded by stateQueue.
    private var fetchBudget = FetchBudget(max: 60, window: 5 * 60)

    // Whether each parent folder is crowded, recounted after a minute; guarded by stateQueue.
    private var crowdedCache: [String: (crowded: Bool, at: Date)] = [:]
    private var repoLimit = defaultRepoLimit

    // Fetches get their own queue so a slow remote never delays a badge.
    private let fetchQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 2
        queue.qualityOfService = .utility
        return queue
    }()

    // Offers every badged repo a fetch each tick; fetchInterval still applies,
    // so each repo is fetched within a tick of its interval running out.
    private let fetchTick: TimeInterval = 60
    private var fetchTimer: DispatchSourceTimer?

    // Reports file changes in the included folders, so badges already shown
    // follow local edits without Finder asking again.
    private var eventStream: FSEventStreamRef?

    // Folders that get badges, from the app's settings; guarded by stateQueue.
    private var scope = Scope(includes: [], excludes: [], home: "/")

    // Included folders this process can access, by path; main thread only.
    private var grants: [String: URL] = [:]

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

        loadSettings()
        DistributedNotificationCenter.default().addObserver(
            forName: SharedSettings.changed, object: nil, queue: .main
        ) { [weak self] _ in self?.loadSettings() }
        startFetchTimer()
    }

    deinit {
        fetchTimer?.cancel()
        if let eventStream {
            FSEventStreamStop(eventStream)
            FSEventStreamInvalidate(eventStream)
            FSEventStreamRelease(eventStream)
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
        guard stateQueue.sync(execute: { scope.covers(url.path) }) else { return }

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
            self.finishStatus(path)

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
        let upstream = status.map { hasUpstream(porcelainV2: $0) } ?? false
        stateQueue.sync { statusCache[url.path] = (identifier, Date(), upstream) }
        FIFinderSyncController.default().setBadgeIdentifier(identifier, for: url)
        return status
    }

    // Ends a status run; a refresh asked for meanwhile runs once more.
    private func finishStatus(_ path: String) {
        let again = stateQueue.sync { () -> Bool in
            _ = inFlight.remove(path)
            return pending.remove(path) != nil
        }
        if again { refreshLocal(path) }
    }

    // Re-runs the local status of a badged repo, never fetching. If a run is
    // in flight, the repo is marked pending instead.
    private func refreshLocal(_ path: String) {
        guard FileManager.default.fileExists(atPath: path + "/.git") else {
            stateQueue.sync { _ = statusCache.removeValue(forKey: path) }
            return  // No longer a repo — forget it
        }
        let start = stateQueue.sync { () -> Bool in
            if inFlight.insert(path).inserted { return true }
            pending.insert(path)
            return false
        }
        guard start else { return }

        gitQueue.addOperation { [weak self] in
            guard let self else { return }
            self.updateBadge(for: URL(fileURLWithPath: path, isDirectory: true))
            self.finishStatus(path)
        }
    }

    // ─────────────────────────────────────────────────────────────────────
    // MARK: - Settings
    // ─────────────────────────────────────────────────────────────────────

    // Reads the app's settings: at launch and each time the app applies its config.
    private func loadSettings() {
        let defaults = SharedSettings.defaults
        let includes = defaults?.stringArray(forKey: SharedSettings.includes) ?? []
        let bookmarks = defaults?.dictionary(forKey: SharedSettings.bookmarks) as? [String: Data] ?? [:]
        let excludes = defaults?.stringArray(forKey: SharedSettings.excludes) ?? []
        let limit = defaults?.integer(forKey: SharedSettings.limit) ?? 0
        let newScope = Scope(includes: includes, excludes: excludes, home: realHome.path)

        updateGrants(includes, appBookmarks: bookmarks)
        let dropped = stateQueue.sync { () -> [String] in
            scope = newScope
            repoLimit = limit > 0 ? limit : defaultRepoLimit
            crowdedCache.removeAll()
            let dropped = statusCache.keys.filter { !newScope.covers($0) }
            dropped.forEach { statusCache.removeValue(forKey: $0) }
            return dropped
        }
        for path in dropped {
            FIFinderSyncController.default().setBadgeIdentifier("", for: URL(fileURLWithPath: path))
        }

        // Finder only calls our methods for items inside these directories.
        FIFinderSyncController.default().directoryURLs = Set(includes.map {
            URL(fileURLWithPath: $0, isDirectory: true)
        })
        startEventStream(over: includes, excluding: newScope.pathExcludes.filter { exclude in
            includes.contains { isAncestor($0, of: exclude) }
        })
    }

    // Keeps each include accessible: through this extension's own security-scoped
    // bookmark, else the app's plain bookmark, which then becomes an own one.
    private func updateGrants(_ includes: [String], appBookmarks: [String: Data]) {
        var own = UserDefaults.standard.dictionary(forKey: "grants") as? [String: Data] ?? [:]
        for (path, url) in grants where !includes.contains(path) {
            url.stopAccessingSecurityScopedResource()
            grants.removeValue(forKey: path)
        }
        own = own.filter { includes.contains($0.key) }

        for path in includes where grants[path] == nil {
            if let url = access(own[path], options: .withSecurityScope) {
                grants[path] = url
            } else if let url = access(appBookmarks[path], options: []) {
                grants[path] = url
                own[path] = try? url.bookmarkData(options: .withSecurityScope)
            } else {
                os_log("No access to %{private}@; open GitBadge to renew it", log: log,
                       type: .error, path)
            }
        }
        UserDefaults.standard.set(own, forKey: "grants")
    }

    private func access(_ bookmark: Data?, options: URL.BookmarkResolutionOptions) -> URL? {
        guard let bookmark else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: bookmark, options: options,
                                 bookmarkDataIsStale: &stale),
              url.startAccessingSecurityScopedResource() else { return nil }
        return url
    }

    // ─────────────────────────────────────────────────────────────────────
    // MARK: - File Events
    // ─────────────────────────────────────────────────────────────────────

    // One stream over all includes, 2 s latency, replacing any earlier one. A
    // status run writes nothing, so it causes no event of its own; a fetch
    // causes at most one more status run, never another fetch.
    private func startEventStream(over folders: [String], excluding excludes: [String]) {
        if let eventStream {
            FSEventStreamStop(eventStream)
            FSEventStreamInvalidate(eventStream)
            FSEventStreamRelease(eventStream)
            self.eventStream = nil
        }
        guard !folders.isEmpty else { return }

        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil, release: nil, copyDescription: nil
        )
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            guard let info else { return }
            let sync = Unmanaged<GitBadgeSync>.fromOpaque(info).takeUnretainedValue()
            let eventPaths = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            let rescan = (0..<count).contains {
                flags[$0] & FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs) != 0
            }
            sync.handleFileEvents(eventPaths, rescan: rescan)
        }
        guard let stream = FSEventStreamCreate(
            nil, callback, &context, folders as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 2,
            FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes)
        ) else { return }

        // FSEvents takes at most 8 exclusion paths; events from the rest are filtered later.
        FSEventStreamSetExclusionPaths(stream, Array(excludes.prefix(8)) as CFArray)
        FSEventStreamSetDispatchQueue(stream, .global(qos: .utility))
        FSEventStreamStart(stream)
        eventStream = stream
    }

    // Only repos that already have a badge are refreshed.
    private func handleFileEvents(_ eventPaths: [String], rescan: Bool) {
        let cached = stateQueue.sync { Set(statusCache.keys) }
        for path in repos(affectedBy: eventPaths, rescan: rescan, among: cached) {
            refreshLocal(path)
        }
    }

    // ─────────────────────────────────────────────────────────────────────
    // MARK: - Background Fetch
    // ─────────────────────────────────────────────────────────────────────

    // Offers each badged repo with an upstream a fetch on every tick.
    private func startFetchTimer() {
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.schedule(deadline: .now() + fetchTick, repeating: fetchTick, leeway: .seconds(10))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let paths = self.stateQueue.sync { self.statusCache.filter { $0.value.upstream }.keys }
            for path in paths {
                self.fetchInBackground(URL(fileURLWithPath: path, isDirectory: true), forced: false)
            }
        }
        timer.resume()
        fetchTimer = timer
    }

    // Fetches the repo off the badge path if it is outside a crowded folder,
    // shouldFetch allows it and the budget has room, then re-runs the local
    // status. On any failure (offline, no credentials, timeout) the badge from
    // the local refs stays.
    private func fetchInBackground(_ url: URL, forced: Bool) {
        let path = url.path
        guard !inCrowdedFolder(path) else { return }
        let now = Date()
        let due = stateQueue.sync { () -> Bool in
            guard shouldFetch(lastFetch: lastFetch[path], inFlight: fetchInFlight.contains(path),
                              forced: forced, now: now, minInterval: fetchInterval),
                  fetchBudget.take(at: now) else {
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
            if fetched { self.refreshLocal(path) }
        }
    }

    // Counts the repos next to this one at most once a minute per folder, so a
    // clone dump that appears later is never fetched.
    private func inCrowdedFolder(_ path: String) -> Bool {
        let parent = (path as NSString).deletingLastPathComponent
        let now = Date()
        let (cached, limit) = stateQueue.sync { (crowdedCache[parent], repoLimit) }
        if let cached, now.timeIntervalSince(cached.at) < 60 { return cached.crowded }

        let crowded = isCrowded(repoChildren: countRepoChildren(in: parent, upTo: limit + 1),
                                limit: limit)
        stateQueue.sync { crowdedCache[parent] = (crowded, now) }
        return crowded
    }

    // Config for a fetch that runs no program named in the repo's own config:
    // no hooks or alternate-refs command, and only credential helpers from the
    // user's and system config. GitHub SSH remotes are fetched over HTTPS.
    private func fetchConfig(in path: String) -> [String] {
        let helpers = runGit(["config", "--show-scope", "-z",
                              "--get-regexp", #"^credential\..*helper$"#],
                             in: path, environment: statusEnvironment, timeout: 10)
        return ["core.hooksPath=/dev/null", "core.alternateRefsCommand=true",
                "url.https://github.com/.insteadOf=git@github.com:",
                "url.https://github.com/.insteadOf=ssh://git@github.com/"]
            + credentialHelperOverrides(showScopeOutput: helpers ?? "")
    }

    // ─────────────────────────────────────────────────────────────────────
    // MARK: - Git Runner
    // ─────────────────────────────────────────────────────────────────────

    // GIT_OPTIONAL_LOCKS=0 keeps status from rewriting .git/index under a lock.
    private var statusEnvironment: [String: String] {
        ["HOME": realHome.path, "GIT_OPTIONAL_LOCKS": "0"]
    }

    // A fetch must never prompt. The variables also override a repo's
    // core.askPass and core.gitProxy, and allow only the built-in transports
    // other than ssh (no ext::, so no core.sshCommand either).
    private var fetchEnvironment: [String: String] {
        [
            "HOME": realHome.path,
            "GIT_TERMINAL_PROMPT": "0",
            "GIT_ASKPASS": "",
            "GIT_PROXY_COMMAND": "",
            "GIT_ALLOW_PROTOCOL": "file:git:http:https",
        ]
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
