import XCTest

final class GitPathTests: XCTestCase {

    private let packages = packageGits(home: "/Users/me", user: "me")

    func testToolchainGitComesFirst() {
        let present: Set<String> = [toolchainGits[1], "/opt/homebrew/bin/git"]
        XCTAssertEqual(findGit(in: toolchainGits + packages, isExecutable: present.contains),
                       toolchainGits[1])
    }

    func testFallsBackToPackageGitResolved() {
        let present: Set<String> = ["/Users/me/.nix-profile/bin/git", "/run/current-system/sw/bin/git"]
        let found = findGit(in: toolchainGits + packages, isExecutable: present.contains,
                            resolve: { "/nix/store/abc-git" + $0 })
        XCTAssertEqual(found, "/nix/store/abc-git/Users/me/.nix-profile/bin/git")
    }

    func testHomebrewBeforeNix() {
        let present: Set<String> = ["/usr/local/bin/git", "/etc/profiles/per-user/me/bin/git"]
        XCTAssertEqual(findGit(in: packages, isExecutable: present.contains), "/usr/local/bin/git")
    }

    func testNoGitIsNil() {
        XCTAssertNil(findGit(in: toolchainGits + packages, isExecutable: { _ in false }))
    }

    func testResolvesSymlinkOnDisk() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gitpath-\(UUID().uuidString)").resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = dir.appendingPathComponent("store/git")
        let link = dir.appendingPathComponent("profile/git")
        try FileManager.default.createDirectory(at: store.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: link.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try "#!/bin/sh\n".write(to: store, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: store.path)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: store)

        let found = findGit(in: ["/nonexistent/git", link.path],
                            isExecutable: FileManager.default.isExecutableFile(atPath:),
                            resolve: { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path })
        XCTAssertEqual(found, store.path)
    }
}
