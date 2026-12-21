import Foundation

// ─────────────────────────────────────────────────────────────────────────────
// MARK: - Badge State
// ─────────────────────────────────────────────────────────────────────────────
//
// Pure logic with no Finder dependency, so the unit tests compile this file
// directly. The raw values are the badge identifiers registered with Finder.
// ─────────────────────────────────────────────────────────────────────────────

enum Badge: String, CaseIterable {
    case clean, push, pull, dirty, diverged, noremote
}

// Maps the output of `git status --porcelain=v2 --branch` to a badge.
//
// Header lines start with "# "; every other line is a changed or untracked
// entry. "# branch.ab +A -B" is only printed when the upstream ref exists.
//
// Decision tree:
//   1. Any entry line?           → dirty
//   2. No branch.ab line?        → noremote (no upstream, detached, unborn)
//   3. Both ahead and behind?    → diverged
//   4. Ahead of upstream?        → push
//   5. Behind upstream?          → pull
//   6. Otherwise                 → clean
func badge(forPorcelainV2 output: String) -> Badge {
    var counts: (ahead: Int, behind: Int)?

    for line in output.split(separator: "\n") {
        guard line.hasPrefix("# ") else { return .dirty }

        let fields = line.split(separator: " ")
        if fields.count == 4, fields[1] == "branch.ab",
           let ahead = Int(fields[2].dropFirst()),
           let behind = Int(fields[3].dropFirst()) {
            counts = (ahead, behind)
        }
    }

    guard let counts else { return .noremote }

    if counts.ahead > 0 && counts.behind > 0 { return .diverged }
    if counts.ahead > 0 { return .push }
    if counts.behind > 0 { return .pull }

    return .clean
}

// ─────────────────────────────────────────────────────────────────────────────
// MARK: - Fetch Decision
// ─────────────────────────────────────────────────────────────────────────────

// True when the current branch has an upstream configured. Only then can a
// fetch change the badge, so a repo without a remote is never fetched.
func hasUpstream(porcelainV2 output: String) -> Bool {
    output.split(separator: "\n").contains { $0.hasPrefix("# branch.upstream ") }
}

// Decides whether a background fetch may start for a repo now: never while
// one is in flight, always when forced, otherwise once per `minInterval`.
func shouldFetch(lastFetch: Date?, inFlight: Bool, forced: Bool,
                 now: Date, minInterval: TimeInterval) -> Bool {
    if inFlight { return false }
    if forced { return true }
    guard let lastFetch else { return true }

    return now.timeIntervalSince(lastFetch) >= minInterval
}

// Builds `-c` values that drop credential helpers set in the repo's own config
// and keep all others, in order. Input: `git config --show-scope -z
// --get-regexp` output, one "scope NUL key LF value NUL" record per entry.
// The leading empty helper clears the list git has read from its config files.
func credentialHelperOverrides(showScopeOutput output: String) -> [String] {
    let fields = output.split(separator: "\0", omittingEmptySubsequences: false)
    var overrides = ["credential.helper="]

    for index in stride(from: 0, to: fields.count - 1, by: 2)
    where fields[index] != "local" && fields[index] != "worktree" {
        let entry = fields[index + 1].split(separator: "\n", maxSplits: 1,
                                            omittingEmptySubsequences: false)
        // A key without a value is a boolean true, passed on as a bare key.
        overrides.append(entry.count == 2 ? "\(entry[0])=\(entry[1])" : String(entry[0]))
    }
    return overrides
}

// ─────────────────────────────────────────────────────────────────────────────
// MARK: - File Events
// ─────────────────────────────────────────────────────────────────────────────

// Cached repos that a batch of file events can change: each repo containing an
// event path, or all of them when FSEvents dropped events and asks for a rescan.
func repos(affectedBy eventPaths: [String], rescan: Bool,
           among cached: Set<String>) -> Set<String> {
    if rescan { return cached }

    let directories = eventPaths.map { $0.hasSuffix("/") ? $0 : $0 + "/" }
    return cached.filter { repo in directories.contains { $0.hasPrefix(repo + "/") } }
}

// ─────────────────────────────────────────────────────────────────────────────
// MARK: - Process Runner
// ─────────────────────────────────────────────────────────────────────────────

// Runs an executable and returns its stdout. Returns nil if it could not
// start, exited non-zero, or was terminated after `timeout` seconds.
func run(_ executable: URL, _ arguments: [String], in directory: String,
         environment: [String: String], timeout: TimeInterval) -> String? {
    let process = Process()
    let pipe = Pipe()

    process.executableURL = executable
    process.arguments = arguments
    process.currentDirectoryURL = URL(fileURLWithPath: directory)
    process.environment = environment
    process.standardOutput = pipe
    // Only stdout is read: an unread stderr pipe could fill up and block git.
    process.standardError = FileHandle.nullDevice
    process.standardInput = FileHandle.nullDevice

    do {
        try process.run()
    } catch {
        return nil
    }

    let kill = DispatchWorkItem { process.terminate() }
    DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: kill)

    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    kill.cancel()

    guard process.terminationReason == .exit, process.terminationStatus == 0 else {
        return nil
    }
    return String(data: data, encoding: .utf8)
}
