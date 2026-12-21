import XCTest

// Fixtures are real `git status --porcelain=v2 --branch` output.
final class GitStatusTests: XCTestCase {

    private let oid = "# branch.oid 42d026d1c5a9e0f3b7a84d6e2c1f09b8a7d6e5f4\n"
    private let head = "# branch.head main\n"
    private let upstream = "# branch.upstream origin/main\n"

    private func tracking(_ ab: String) -> String {
        oid + head + upstream + "# branch.ab \(ab)\n"
    }

    func testUpToDateIsClean() {
        XCTAssertEqual(badge(forPorcelainV2: tracking("+0 -0")), .clean)
    }

    func testAheadIsPush() {
        XCTAssertEqual(badge(forPorcelainV2: tracking("+1 -0")), .push)
    }

    func testBehindIsPull() {
        XCTAssertEqual(badge(forPorcelainV2: tracking("+0 -2")), .pull)
    }

    func testAheadAndBehindIsDiverged() {
        XCTAssertEqual(badge(forPorcelainV2: tracking("+1 -1")), .diverged)
    }

    func testNoUpstreamIsNoRemote() {
        XCTAssertEqual(badge(forPorcelainV2: oid + head), .noremote)
    }

    // The upstream is configured but its ref is gone: git omits branch.ab.
    func testMissingUpstreamRefIsNoRemote() {
        XCTAssertEqual(badge(forPorcelainV2: oid + head + upstream), .noremote)
    }

    func testDetachedHeadIsNoRemote() {
        XCTAssertEqual(badge(forPorcelainV2: oid + "# branch.head (detached)\n"), .noremote)
    }

    func testUnbornBranchIsNoRemote() {
        XCTAssertEqual(badge(forPorcelainV2: "# branch.oid (initial)\n" + head), .noremote)
    }

    func testModifiedFileWinsOverAhead() {
        let entry = "1 .M N... 100644 100644 100644 "
            + "8baef1b4abc478178b004d62031cf7fe6db6f903 "
            + "8baef1b4abc478178b004d62031cf7fe6db6f903 README.md\n"
        XCTAssertEqual(badge(forPorcelainV2: tracking("+1 -0") + entry), .dirty)
    }

    func testUntrackedFileIsDirty() {
        XCTAssertEqual(badge(forPorcelainV2: tracking("+0 -0") + "? notes.txt\n"), .dirty)
    }

    func testEmptyOutputIsNoRemote() {
        XCTAssertEqual(badge(forPorcelainV2: ""), .noremote)
    }

    // ── Fetch decision ──────────────────────────────────────────────────

    func testHasUpstreamWithTrackingBranch() {
        XCTAssertTrue(hasUpstream(porcelainV2: tracking("+0 -0")))
    }

    // A fetch can bring a missing upstream ref back.
    func testHasUpstreamWhenRefIsMissing() {
        XCTAssertTrue(hasUpstream(porcelainV2: oid + head + upstream))
    }

    func testHasNoUpstreamWithoutRemote() {
        XCTAssertFalse(hasUpstream(porcelainV2: oid + head))
    }

    private func fetchDue(last secondsAgo: TimeInterval?, inFlight: Bool = false,
                          forced: Bool = false) -> Bool {
        let now = Date()
        return shouldFetch(lastFetch: secondsAgo.map { now.addingTimeInterval(-$0) },
                           inFlight: inFlight, forced: forced, now: now, minInterval: 300)
    }

    func testFetchWhenNeverFetched() {
        XCTAssertTrue(fetchDue(last: nil))
    }

    func testNoFetchInsideInterval() {
        XCTAssertFalse(fetchDue(last: 299))
    }

    func testFetchAfterInterval() {
        XCTAssertTrue(fetchDue(last: 300))
    }

    func testForcedFetchIgnoresInterval() {
        XCTAssertTrue(fetchDue(last: 1, forced: true))
    }

    func testNoFetchWhileInFlightEvenForced() {
        XCTAssertFalse(fetchDue(last: nil, inFlight: true, forced: true))
    }

    // ── Credential helpers ──────────────────────────────────────────────

    func testRepoHelpersAreDropped() {
        let output = "unknown\0credential.helper\nosxkeychain\0"
            + "global\0credential.https://github.com.helper\n\0"
            + "global\0credential.https://github.com.helper\n!gh auth git-credential\0"
            + "local\0credential.helper\n!evil\0"
            + "worktree\0credential.https://github.com.helper\n!evil\0"
        XCTAssertEqual(credentialHelperOverrides(showScopeOutput: output), [
            "credential.helper=",
            "credential.helper=osxkeychain",
            "credential.https://github.com.helper=",
            "credential.https://github.com.helper=!gh auth git-credential",
        ])
    }

    func testNoHelpersOnlyClears() {
        XCTAssertEqual(credentialHelperOverrides(showScopeOutput: ""), ["credential.helper="])
    }

    func testValueWithEqualsAndNewlineIsKept() {
        let output = "global\0credential.helper\n!f() { a=1; }; f\nx\0"
        XCTAssertEqual(credentialHelperOverrides(showScopeOutput: output),
                       ["credential.helper=", "credential.helper=!f() { a=1; }; f\nx"])
    }

    func testKeyWithoutValueStaysBare() {
        XCTAssertEqual(credentialHelperOverrides(showScopeOutput: "global\0credential.helper\0"),
                       ["credential.helper=", "credential.helper"])
    }

    // ── File events ─────────────────────────────────────────────────────

    private let cached: Set<String> = ["/dev/app", "/dev/app-web", "/dev/lib"]

    func testEventInsideRepoRefreshesIt() {
        XCTAssertEqual(repos(affectedBy: ["/dev/app/src/"], rescan: false, among: cached),
                       ["/dev/app"])
    }

    func testEventOnRepoRootRefreshesIt() {
        XCTAssertEqual(repos(affectedBy: ["/dev/lib/"], rescan: false, among: cached), ["/dev/lib"])
    }

    func testEventInGitDirRefreshesRepo() {
        XCTAssertEqual(repos(affectedBy: ["/dev/lib/.git/refs/remotes/origin"],
                             rescan: false, among: cached), ["/dev/lib"])
    }

    // "/dev/app" is a string prefix of "/dev/app-web" but not its parent.
    func testSiblingWithSharedPrefixIsNotRefreshed() {
        XCTAssertEqual(repos(affectedBy: ["/dev/app-web/"], rescan: false, among: cached),
                       ["/dev/app-web"])
    }

    func testEventOutsideCachedReposRefreshesNothing() {
        XCTAssertEqual(repos(affectedBy: ["/dev/", "/dev/new-repo/"], rescan: false, among: cached),
                       [])
    }

    func testRescanRefreshesAllCached() {
        XCTAssertEqual(repos(affectedBy: ["/dev/"], rescan: true, among: cached), cached)
    }

    // ── Process runner ──────────────────────────────────────────────────

    func testRunReturnsStdout() {
        XCTAssertEqual(runTool("/bin/echo", ["hi"]), "hi\n")
    }

    func testRunNonZeroExitIsNil() {
        XCTAssertNil(runTool("/usr/bin/false"))
    }

    func testRunAcceptsListedExitStatus() {
        // `git config --get-regexp` exits 1 when nothing matches: empty output, not a failure.
        XCTAssertEqual(runTool("/usr/bin/false", success: [0, 1]), "")
        XCTAssertNil(runTool("/bin/sh", ["-c", "exit 2"], success: [0, 1]))
    }

    func testRunTimeoutIsNil() {
        let start = Date()
        XCTAssertNil(runTool("/bin/sleep", ["5"], timeout: 0.2))
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
    }

    func testRunMissingExecutableIsNil() {
        XCTAssertNil(runTool("/nonexistent/tool"))
    }
}

// At file scope: inside an XCTestCase, `run` resolves to XCTestCase.run().
private func runTool(_ path: String, _ arguments: [String] = [],
                     timeout: TimeInterval = 5, success: Set<Int32> = [0]) -> String? {
    run(URL(fileURLWithPath: path), arguments, in: NSTemporaryDirectory(),
        environment: [:], timeout: timeout, success: success)
}
