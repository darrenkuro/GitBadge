import Foundation

// Pure logic shared by the app, the extension and the unit tests.

// ─────────────────────────────────────────────────────────────────────────────
// MARK: - Config File
// ─────────────────────────────────────────────────────────────────────────────

// Excludes that apply even when the config file names none.
let defaultExcludes = ["node_modules", "~/Library", "~/.Trash", "~/Downloads"]

// Crowded-folder threshold when the config file sets no limit.
let defaultRepoLimit = 50

struct Config: Equatable {
    var includes: [String] = []
    var excludes: [String] = []
    var limit = defaultRepoLimit
}

// Parses the config file: one directive per line; blank lines and lines whose first
// non-blank character is `#` are ignored. A `#` anywhere else is part of the line, so
// paths may contain it. Paths come back expanded; each error names its line.
func parseConfig(_ text: String, home: String,
                 isDirectory: (String) -> Bool) -> (config: Config, errors: [String]) {
    var config = Config()
    var errors: [String] = []

    for (index, rawLine) in text.components(separatedBy: .newlines).enumerated() {
        let line = rawLine.trimmingCharacters(in: .whitespaces)
        if line.hasPrefix("#") { continue }
        let parts = line.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard let directive = parts.first else { continue }
        let argument = parts.count > 1 ? parts[1] : ""
        let fail: (String) -> Void = { errors.append("line \(index + 1): \($0)") }

        switch directive {
        case "include":
            guard isPathEntry(argument) else {
                fail("include needs a path starting with / or ~/")
                continue
            }
            let path = expandPath(argument, home: home)
            guard isDirectory(path) else { fail("\(argument) is not a folder"); continue }
            config.includes.append(path)
        case "exclude":
            if isPathEntry(argument) {
                config.excludes.append(expandPath(argument, home: home))
            } else if !argument.isEmpty, !argument.contains("/") {
                config.excludes.append(argument)
            } else {
                fail("exclude needs a path starting with / or ~/, or a folder name")
            }
        case "limit":
            guard let limit = Int(argument), limit >= 1 else {
                fail("limit needs a whole number of at least 1")
                continue
            }
            config.limit = limit
        default:
            fail("unknown directive \"\(directive)\"")
        }
    }
    return (config, errors)
}

// True for "/…", "~" and "~/…"; anything else is a folder name or glob.
func isPathEntry(_ entry: String) -> Bool {
    entry.hasPrefix("/") || entry == "~" || entry.hasPrefix("~/")
}

// Expands a leading "~" and drops ".", ".." and any trailing "/".
func expandPath(_ path: String, home: String) -> String {
    let expanded = path == "~" || path.hasPrefix("~/") ? home + path.dropFirst() : path
    return URL(fileURLWithPath: expanded).standardized.path
}

// True when `ancestor` is `path` or one of its parents, by whole components and
// ignoring case, like the default APFS volume: "/a/dev" is not a parent of "/a/devtools".
func isAncestor(_ ancestor: String, of path: String) -> Bool {
    let ancestor = ancestor.lowercased(), path = path.lowercased()
    return path == ancestor || path.hasPrefix(ancestor.hasSuffix("/") ? ancestor : ancestor + "/")
}

// ─────────────────────────────────────────────────────────────────────────────
// MARK: - Scope
// ─────────────────────────────────────────────────────────────────────────────

// Which paths get badges: inside an include and outside every exclude. Path
// excludes cover their subtree; a folder-name glob matches any component below
// the include. Excludes always win, and the default excludes always apply.
struct Scope {
    let includes: [String]
    let pathExcludes: [String]
    private let patterns: [String]

    init(includes: [String], excludes: [String], home: String) {
        self.includes = includes.map { expandPath($0, home: home) }
        let all = defaultExcludes + excludes
        pathExcludes = all.filter(isPathEntry).map { expandPath($0, home: home) }
        patterns = all.filter { !isPathEntry($0) }
    }

    func covers(_ path: String) -> Bool {
        // The outermost include, so a nested include cannot escape a pattern.
        let roots = includes.filter { isAncestor($0, of: path) }
        guard let root = roots.min(by: { $0.count < $1.count }),
              !pathExcludes.contains(where: { isAncestor($0, of: path) }) else { return false }

        let below = path.split(separator: "/").dropFirst(root.split(separator: "/").count)
        return !below.contains { component in
            component == ".git"
                || patterns.contains { fnmatch($0, String(component), FNM_CASEFOLD) == 0 }
        }
    }
}

// ─────────────────────────────────────────────────────────────────────────────
// MARK: - Crowded Folders
// ─────────────────────────────────────────────────────────────────────────────

// A folder with more than `limit` repos among its direct children is crowded:
// its repos keep their local badges but are never fetched.
func isCrowded(repoChildren: Int, limit: Int) -> Bool {
    repoChildren > limit
}

// Direct subfolders of `directory`, skipping symlinks and packages. Hidden ones count:
// Finder shows them on demand and the extension badges them then.
private func subfolders(of directory: String) -> [String] {
    let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey]
    let urls = (try? FileManager.default.contentsOfDirectory(
        at: URL(fileURLWithPath: directory, isDirectory: true),
        includingPropertiesForKeys: keys)) ?? []
    return urls.compactMap { url in
        let values = try? url.resourceValues(forKeys: Set(keys))
        guard values?.isDirectory == true, values?.isSymbolicLink != true,
              values?.isPackage != true else { return nil }
        // Built from `directory`, which keeps the caller's form of the path (not /private/var).
        return (directory as NSString).appendingPathComponent(url.lastPathComponent)
    }
}

private func isRepo(_ path: String) -> Bool {
    FileManager.default.fileExists(atPath: path + "/.git")
}

// Counts the repos among the direct subfolders of `directory`, stopping at `upTo`.
func countRepoChildren(in directory: String, upTo: Int = .max) -> Int {
    var count = 0
    for folder in subfolders(of: directory) where isRepo(folder) {
        count += 1
        if count >= upTo { break }
    }
    return count
}

struct ScanReport: Equatable {
    var repos = 0
    var crowded: [String: Int] = [:]
    var truncated = false
    // When truncated: the deepest folder below the root that took at least half
    // of the listings, and how many it took, so the report can name its exclude.
    var heaviest: String?
    var heaviestListings = 0
}

// Counts the covered repos under `root`, breadth first: repos and crowded folders
// are not descended, nor anything deeper than `maxDepth` levels. Stops, marked
// truncated, after `maxDirectories` listings or at `deadline`.
func scanRepos(under root: String, scope: Scope, limit: Int, maxDepth: Int = 8,
               maxDirectories: Int = 50_000, deadline: Date = .distantFuture) -> ScanReport {
    var report = ScanReport()
    var queue = [(path: root, depth: 0)]
    var listed = 0
    var listingsUnder: [String: Int] = [:]  // per folder below the root, itself included

    while listed < queue.count {
        guard listed < maxDirectories, Date() < deadline else {
            report.truncated = true
            let heavy = listingsUnder.filter { $0.value * 2 >= listed }
                .max { $0.key.split(separator: "/").count < $1.key.split(separator: "/").count }
            report.heaviest = heavy?.key
            report.heaviestListings = heavy?.value ?? 0
            break
        }
        let (directory, depth) = queue[listed]
        listed += 1
        var ancestor = directory
        for _ in 0..<depth {
            listingsUnder[ancestor, default: 0] += 1
            ancestor = (ancestor as NSString).deletingLastPathComponent
        }

        let folders = subfolders(of: directory).filter(scope.covers)
        let repos = Set(folders.filter(isRepo))
        if isCrowded(repoChildren: repos.count, limit: limit) {
            report.crowded[directory] = repos.count
            continue
        }
        report.repos += repos.count
        if depth < maxDepth {
            queue += folders.filter { !repos.contains($0) }.map { ($0, depth + 1) }
        }
    }
    return report
}

// ─────────────────────────────────────────────────────────────────────────────
// MARK: - Fetch Budget
// ─────────────────────────────────────────────────────────────────────────────

// Caps fetch starts at `max` per sliding `window`, across all repos.
struct FetchBudget {
    let max: Int
    let window: TimeInterval
    private var starts: [Date] = []

    init(max: Int, window: TimeInterval) {
        self.max = max
        self.window = window
    }

    // Takes one start if the window has room.
    mutating func take(at now: Date) -> Bool {
        starts.removeAll { now.timeIntervalSince($0) >= window }
        guard starts.count < max else { return false }
        starts.append(now)
        return true
    }
}
