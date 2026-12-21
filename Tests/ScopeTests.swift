import XCTest

final class ScopeTests: XCTestCase {

    private let home = "/Users/me"

    private func parse(_ text: String,
                       folders: Set<String> = ["/Users/me/Documents", "/Volumes/Work"])
        -> (config: Config, errors: [String]) {
        parseConfig(text, home: home, isDirectory: folders.contains)
    }

    // ── Config file ─────────────────────────────────────────────────────

    func testParsesDirectivesCommentsAndBlankLines() {
        let text = """
        # GitBadge
        include ~/Documents

          # indented comment
        include /Volumes/Work/
        exclude ~/Documents/dumps
        exclude node_modules
        \tlimit\t30
        """
        let result = parse(text)
        XCTAssertEqual(result.errors, [])
        XCTAssertEqual(result.config, Config(includes: ["/Users/me/Documents", "/Volumes/Work"],
                                             excludes: ["/Users/me/Documents/dumps", "node_modules"],
                                             limit: 30))
    }

    func testEmptyFileHasDefaults() {
        XCTAssertEqual(parse("").config, Config(includes: [], excludes: [], limit: 50))
    }

    func testPathWithSpacesIsKept() {
        let result = parse("include ~/My Repos", folders: ["/Users/me/My Repos"])
        XCTAssertEqual(result.config.includes, ["/Users/me/My Repos"])
    }

    func testHashInsideALineIsPartOfThePath() {
        let result = parse("include ~/a #1\nexclude ~/a #1/old #2\nexclude #tmp",
                           folders: ["/Users/me/a #1"])
        XCTAssertEqual(result.errors, [])
        XCTAssertEqual(result.config, Config(includes: ["/Users/me/a #1"],
                                             excludes: ["/Users/me/a #1/old #2", "#tmp"]))
    }

    // A trailing comment is not stripped: on an include or a limit it is an error.
    func testTrailingCommentIsAnError() {
        XCTAssertEqual(parse("include ~/Documents # mine\nlimit 30 # more").errors, [
            "line 1: ~/Documents # mine is not a folder",
            "line 2: limit needs a whole number of at least 1",
        ])
    }

    func testErrorsNameTheirLine() {
        let text = """
        inclde ~/Documents
        include
        include Documents
        include ~/Missing
        exclude a/b
        exclude
        limit 0
        limit many
        """
        XCTAssertEqual(parse(text).errors, [
            "line 1: unknown directive \"inclde\"",
            "line 2: include needs a path starting with / or ~/",
            "line 3: include needs a path starting with / or ~/",
            "line 4: ~/Missing is not a folder",
            "line 5: exclude needs a path starting with / or ~/, or a folder name",
            "line 6: exclude needs a path starting with / or ~/, or a folder name",
            "line 7: limit needs a whole number of at least 1",
            "line 8: limit needs a whole number of at least 1",
        ])
    }

    func testExpandPath() {
        XCTAssertEqual(expandPath("~", home: home), "/Users/me")
        XCTAssertEqual(expandPath("~/dev/", home: home), "/Users/me/dev")
        XCTAssertEqual(expandPath("/a/./b/../c", home: home), "/a/c")
    }

    // ── Scope ───────────────────────────────────────────────────────────

    private func scope(_ includes: [String], _ excludes: [String] = []) -> Scope {
        Scope(includes: includes, excludes: excludes, home: home)
    }

    func testIncludeCoversItselfAndBelow() {
        let docs = scope(["~/Documents"])
        XCTAssertTrue(docs.covers("/Users/me/Documents"))
        XCTAssertTrue(docs.covers("/Users/me/Documents/dev/app"))
        XCTAssertFalse(docs.covers("/Users/me/Desktop/app"))
    }

    func testWholeComponentsOnly() {
        XCTAssertFalse(scope(["/a/dev"]).covers("/a/devtools/app"))
        XCTAssertFalse(scope(["/a"], ["/a/dev"]).covers("/a/dev"))
        XCTAssertTrue(scope(["/a"], ["/a/dev"]).covers("/a/devtools"))
    }

    func testPathExcludeWinsOverNestedInclude() {
        let s = scope(["~/Documents", "~/Documents/x/keep"], ["~/Documents/x"])
        XCTAssertFalse(s.covers("/Users/me/Documents/x/keep/app"))
        XCTAssertTrue(s.covers("/Users/me/Documents/y"))
    }

    func testPatternMatchesAnyComponentBelowInclude() {
        let s = scope(["/w/build"], ["build", "*.photoslibrary"])
        XCTAssertTrue(s.covers("/w/build/app"))
        XCTAssertFalse(s.covers("/w/build/app/build"))
        XCTAssertFalse(s.covers("/w/build/a/Old.PhotosLibrary/b"))
    }

    func testDefaultExcludesAlwaysApply() {
        let s = scope(["~"])
        XCTAssertFalse(s.covers("/Users/me/Library/app"))
        XCTAssertFalse(s.covers("/Users/me/Downloads/app"))
        XCTAssertFalse(s.covers("/Users/me/.Trash/app"))
        XCTAssertFalse(s.covers("/Users/me/dev/web/node_modules/pkg"))
        XCTAssertTrue(s.covers("/Users/me/dev/web"))
    }

    func testCaseIsIgnored() {
        XCTAssertTrue(scope(["~/documents"]).covers("/Users/me/Documents/app"))
        XCTAssertFalse(scope(["~/Documents"], ["~/documents/x"]).covers("/Users/me/Documents/X/app"))
    }

    func testInsideGitDirIsNeverCovered() {
        XCTAssertFalse(scope(["~/Documents"]).covers("/Users/me/Documents/app/.git/refs"))
    }

    func testNoIncludesCoverNothing() {
        XCTAssertFalse(scope([]).covers("/Users/me/Documents"))
    }

    // ── Crowded folders ─────────────────────────────────────────────────

    func testCrowdedAboveLimitOnly() {
        XCTAssertFalse(isCrowded(repoChildren: 50, limit: 50))
        XCTAssertTrue(isCrowded(repoChildren: 51, limit: 50))
    }

    private var root = ""

    override func setUpWithError() throws {
        root = NSTemporaryDirectory() + "ScopeTests-" + UUID().uuidString
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(atPath: root)
    }

    private func makeRepo(_ relative: String) throws {
        try FileManager.default.createDirectory(atPath: "\(root)/\(relative)/.git",
                                                withIntermediateDirectories: true)
    }

    private func makeFolder(_ relative: String) throws {
        try FileManager.default.createDirectory(atPath: "\(root)/\(relative)",
                                                withIntermediateDirectories: true)
    }

    // Hidden repos count: the extension badges them when Finder shows hidden files.
    func testCountRepoChildrenCountsHiddenAndSkipsSymlinks() throws {
        try makeRepo("a")
        try makeRepo("b")
        try makeRepo(".hidden")
        try makeFolder("plain")
        try FileManager.default.createSymbolicLink(atPath: "\(root)/link", withDestinationPath: "\(root)/a")
        XCTAssertEqual(countRepoChildren(in: root), 3)
    }

    func testCountRepoChildrenStopsAtUpTo() throws {
        for index in 0..<5 { try makeRepo("r\(index)") }
        XCTAssertEqual(countRepoChildren(in: root, upTo: 3), 3)
    }

    func testScanCountsReposAndSkipsExcludes() throws {
        try makeRepo("dev/app")
        try makeRepo("dev/app/nested")       // inside a repo: not descended
        try makeRepo("dev/web/node_modules/pkg")
        try makeRepo("work/tool")
        try makeRepo("dumps/x")
        let s = scope([root], ["\(root)/dumps"])
        XCTAssertEqual(scanRepos(under: root, scope: s, limit: 50), ScanReport(repos: 2))
    }

    func testScanCountsReposInHiddenFolders() throws {
        try makeRepo(".config/tool")
        try makeRepo("dev/.dotfiles")
        XCTAssertEqual(scanRepos(under: root, scope: scope([root]), limit: 50).repos, 2)
    }

    func testScanReportsCrowdedFolderWithoutDescending() throws {
        for index in 0..<4 { try makeRepo("clones/r\(index)") }
        try makeRepo("clones/sub/deep")
        try makeRepo("dev/app")
        let report = scanRepos(under: root, scope: scope([root]), limit: 3)
        XCTAssertEqual(report, ScanReport(repos: 1, crowded: ["\(root)/clones": 4]))
    }

    func testScanHonorsDepth() throws {
        try makeRepo("a/b/c/repo")
        XCTAssertEqual(scanRepos(under: root, scope: scope([root]), limit: 50, maxDepth: 2).repos, 0)
        XCTAssertEqual(scanRepos(under: root, scope: scope([root]), limit: 50, maxDepth: 3).repos, 1)
    }

    func testScanStopsAtDirectoryBudget() throws {
        try makeRepo("a/b/repo")
        let report = scanRepos(under: root, scope: scope([root]), limit: 50, maxDirectories: 2)
        XCTAssertEqual(report, ScanReport(repos: 0, truncated: true, heaviest: "\(root)/a",
                                          heaviestListings: 1))
    }

    func testTruncatedScanNamesTheFolderThatTookTheBudget() throws {
        for index in 0..<8 { try makeRepo("data/exams/x\(index)/deep/repo") }
        try makeRepo("dev/app")
        let report = scanRepos(under: root, scope: scope([root]), limit: 50, maxDirectories: 12)
        XCTAssertTrue(report.truncated)
        XCTAssertEqual(report.heaviest, "\(root)/data/exams")
        XCTAssertGreaterThanOrEqual(report.heaviestListings * 2, 12)
    }

    func testCompleteScanNamesNoHeaviestFolder() throws {
        for index in 0..<8 { try makeRepo("data/exams/x\(index)/deep/repo") }
        XCTAssertNil(scanRepos(under: root, scope: scope([root]), limit: 50).heaviest)
    }

    // ── Fetch budget ────────────────────────────────────────────────────

    func testBudgetRefillsAfterWindow() {
        var budget = FetchBudget(max: 2, window: 300)
        let start = Date()
        XCTAssertTrue(budget.take(at: start))
        XCTAssertTrue(budget.take(at: start.addingTimeInterval(1)))
        XCTAssertFalse(budget.take(at: start.addingTimeInterval(299)))
        XCTAssertTrue(budget.take(at: start.addingTimeInterval(300)))
        XCTAssertFalse(budget.take(at: start.addingTimeInterval(300)))
    }
}
