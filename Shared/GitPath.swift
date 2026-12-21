import Foundation

// ─────────────────────────────────────────────────────────────────────────────
// MARK: - Git Lookup
// ─────────────────────────────────────────────────────────────────────────────

// The toolchain's git, preferred: /usr/bin/git is an xcrun shim that refuses to run sandboxed.
let toolchainGits = [
    "/Applications/Xcode.app/Contents/Developer/usr/bin/git",
    "/Library/Developer/CommandLineTools/usr/bin/git",
]

// Homebrew (Apple silicon, then Intel), then the Nix profiles: home-manager, nix-darwin, default.
// Links the sandboxed extension cannot follow, so the app resolves them for it.
func packageGits(home: String, user: String) -> [String] {
    [
        "/opt/homebrew/bin/git",
        "/usr/local/bin/git",
        "/etc/profiles/per-user/\(user)/bin/git",
        home + "/.nix-profile/bin/git",
        "/run/current-system/sw/bin/git",
        "/nix/var/nix/profiles/default/bin/git",
    ]
}

// The first candidate that is executable, passed through `resolve`; nil when there is none.
func findGit(in candidates: [String], isExecutable: (String) -> Bool,
             resolve: (String) -> String = { $0 }) -> String? {
    candidates.first(where: isExecutable).map(resolve)
}
