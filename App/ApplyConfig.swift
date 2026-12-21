import Foundation

// The app is not sandboxed, so this is the real home directory.
private let home = FileManager.default.homeDirectoryForCurrentUser.path

// $XDG_CONFIG_HOME/gitbadge/config when the app sees that variable, else ~/.config/gitbadge/config.
let configPath: String = {
    let xdg = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"] ?? ""
    return (xdg.hasPrefix("/") ? xdg : home + "/.config") + "/gitbadge/config"
}()

private let example = """
    include ~/Documents
    exclude ~/Documents/clones
    exclude build
    limit 50
"""

// Reads the config file, stores its folders for the extension, tells the extension,
// and describes the outcome. Not `ok` when nothing could be applied.
func applyConfig() -> (report: String, ok: Bool) {
    var lines = ["Config: \(tilde(configPath))"]
    let fail = { (message: [String]) in (report: (lines + message).joined(separator: "\n"), ok: false) }

    guard let defaults = SharedSettings.defaults else {
        return fail(["Error: the app group is unavailable; check the app's signing"])
    }
    let missing = !FileManager.default.fileExists(atPath: configPath)
    guard let text = missing ? "" : try? String(contentsOfFile: configPath, encoding: .utf8) else {
        return fail(["Error: the config file cannot be read"])
    }
    let (config, errors) = parseConfig(text, home: home, isDirectory: isFolder)
    guard errors.isEmpty else {
        return fail(["", "Errors, nothing applied (the previous settings stay):"]
            + errors.map { "  " + $0 })
    }

    let includes = config.includes.map(realPath)
    let excludes = config.excludes.map { isPathEntry($0) ? realPath($0) : $0 }
    var bookmarks: [String: Data] = [:]
    for path in includes {
        do {
            bookmarks[path] = try URL(fileURLWithPath: path).bookmarkData(options: [])
        } catch {
            return fail(["", "Error: no access to \(tilde(path)): \(error.localizedDescription)"])
        }
    }

    defaults.set(includes, forKey: SharedSettings.includes)
    defaults.set(bookmarks, forKey: SharedSettings.bookmarks)
    defaults.set(excludes, forKey: SharedSettings.excludes)
    defaults.set(config.limit, forKey: SharedSettings.limit)
    let git = findGit(in: toolchainGits + packageGits(home: home, user: NSUserName()),
                      isExecutable: FileManager.default.isExecutableFile(atPath:),
                      resolve: realPath)
    defaults.set(git, forKey: SharedSettings.git)
    defaults.synchronize()
    DistributedNotificationCenter.default().postNotificationName(
        SharedSettings.changed, object: nil, userInfo: nil, deliverImmediately: true)

    lines.append(git.map { "Git: \(tilde($0))" }
        ?? "Git: none found, so no badges; install the Command Line Tools (xcode-select --install)")

    if missing {
        lines += ["", "No config file, so no folder gets badges. Create it, for example:", "",
                  example, "", "then apply it: open -g -a GitBadge"]
        return (lines.joined(separator: "\n"), true)
    }

    let scope = Scope(includes: includes, excludes: excludes, home: home)
    var crowded: [String: Int] = [:]
    var stopped: [String] = []
    if includes.isEmpty { lines.append("Include: none, so no folder gets badges") }
    for include in includes {
        // A nested include is counted with its outer one.
        guard !includes.contains(where: { $0 != include && isAncestor($0, of: include) }) else {
            lines.append("Include: \(tilde(include))")
            continue
        }
        let report = scanRepos(under: include, scope: scope, limit: config.limit,
                               deadline: Date().addingTimeInterval(5))
        let count = report.truncated
            ? "\(report.repos)+ repos, scan stopped early" : "\(report.repos) repos"
        lines.append("Include: \(tilde(include)) (\(count))")
        crowded.merge(report.crowded) { first, _ in first }
        if let heavy = report.heaviest {
            stopped.append("  \(tilde(heavy)): \(report.heaviestListings) folders → exclude \(tilde(heavy))")
        }
    }
    lines += excludes.map { "Exclude: \(isPathEntry($0) ? tilde($0) : $0)" }
    lines.append("Exclude (built in): " + defaultExcludes.joined(separator: ", "))
    lines.append("Limit: \(config.limit) repos per folder")

    if !crowded.isEmpty {
        lines += ["", "Crowded folders: local badges only, never fetched. To skip one, add its line:"]
        for (path, count) in crowded.sorted(by: { $0.key < $1.key }) {
            lines.append("  \(tilde(path)): \(count) repos → exclude \(tilde(path))")
        }
    }
    if !stopped.isEmpty {
        lines += ["", "Scan stopped early, so crowded folders past it are not listed. Most of it was",
                  "under this folder; if it holds no repos to badge, add its line and apply again:"]
            + stopped
    }
    return (lines.joined(separator: "\n"), true)
}

private func isFolder(_ path: String) -> Bool {
    var isDirectory: ObjCBool = false
    return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
        && isDirectory.boolValue
}

// The path with symlinks resolved, as Finder reports it (/tmp is /private/tmp).
private func realPath(_ path: String) -> String {
    guard let resolved = realpath(path, nil) else { return path }
    defer { free(resolved) }
    return String(cString: resolved)
}

// Shows paths under the home directory with "~".
private func tilde(_ path: String) -> String {
    isAncestor(home, of: path) ? "~" + path.dropFirst(home.count) : path
}
