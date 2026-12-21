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
