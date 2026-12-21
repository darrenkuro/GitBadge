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
}
