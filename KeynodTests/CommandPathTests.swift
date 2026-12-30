import XCTest

/// Which `keynod` ends up in Claude's settings: only one that leads to this app.
final class CommandPathTests: XCTestCase {
    private let app = "/Applications/Keynod.app/Contents/MacOS/Keynod"

    private func find(_ links: [String: String], path: String? = nil, startedAs: String? = nil) -> String? {
        CommandPath.find(name: "keynod", executable: app, folders: CommandPath.folders(home: "/Users/dev", path: path),
                         startedAs: startedAs, resolve: { links[$0] })
    }

    func testHomebrewsLinkIsFoundWithoutLocalBinOrPATH() {
        XCTAssertEqual(find(["/opt/homebrew/bin/keynod": app]), "/opt/homebrew/bin/keynod")
        XCTAssertEqual(find(["/usr/local/bin/keynod": app]), "/usr/local/bin/keynod")
    }

    func testMakeInstallsLinkComesFirst() {
        XCTAssertEqual(find(["/Users/dev/.local/bin/keynod": app, "/opt/homebrew/bin/keynod": app], path: "/opt/homebrew/bin:/usr/bin"),
                       "/Users/dev/.local/bin/keynod")
    }

    func testAnotherKeynodEarlierOnThePATHIsNotTaken() {
        let links = ["/Users/dev/evil/keynod": "/Users/dev/evil/keynod", "/Users/dev/.local/bin/keynod": "/tmp/other",
                     "/opt/homebrew/bin/keynod": app]
        XCTAssertEqual(find(links, path: "/Users/dev/evil:/opt/homebrew/bin"), "/opt/homebrew/bin/keynod")
        XCTAssertNil(find(["/Users/dev/evil/keynod": "/Users/dev/evil/keynod"], path: "/Users/dev/evil", startedAs: "/Users/dev/evil/keynod"))
    }

    func testThePathItWasStartedByIsTheLastResort() {
        XCTAssertEqual(find(["/Users/dev/tools/keynod": app], startedAs: "/Users/dev/tools/keynod"), "/Users/dev/tools/keynod")
        XCTAssertNil(find(["tools/keynod": app], startedAs: "tools/keynod"), "a relative path means nothing to Claude Code")
        XCTAssertNil(find([app: app], startedAs: app), "the app's own binary starts the app, not the command")
    }

    func testFoldersKeepTheirOrderOnceEachAndSkipRelativeOnes() {
        XCTAssertEqual(CommandPath.folders(home: "/Users/dev", path: "/usr/bin:.:bin:/Users/dev/.local/bin:/opt/homebrew/bin/"),
                       ["/Users/dev/.local/bin", "/usr/bin", "/opt/homebrew/bin", "/usr/local/bin"])
    }

    func testALinkIsFollowedToTheEnd() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("keynod-path-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let real = dir.appendingPathComponent("Keynod"), one = dir.appendingPathComponent("one"), link = dir.appendingPathComponent("keynod-link")
        try Data().write(to: real)
        try FileManager.default.createSymbolicLink(at: one, withDestinationURL: real)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: one)
        XCTAssertEqual(CommandPath.resolved(link.path), CommandPath.resolved(real.path))
        XCTAssertNil(CommandPath.resolved(dir.appendingPathComponent("missing").path))
    }

    func testHowToLinkNamesThisAppUnlessItRunsFromTheDiskImage() {
        let hint = CommandPath.howToLink(name: "keynod", executable: app)
        XCTAssertTrue(hint.contains("ln -sn \(app) ~/.local/bin/keynod"))
        XCTAssertFalse(hint.contains("-sf"), "the hint must not replace what is already there")
        XCTAssertTrue(CommandPath.howToLink(name: "keynod", executable: "/Volumes/Keynod 0.4.0/Keynod.app/Contents/MacOS/Keynod")
            .contains("move Keynod to Applications"))
    }

    func testAPathToPasteIsShortOrQuoted() {
        XCTAssertEqual(CommandPath.forShell("/Users/dev/.local/bin/keynod", home: "/Users/dev"), "~/.local/bin/keynod")
        XCTAssertEqual(CommandPath.forShell("/opt/homebrew/bin/keynod", home: "/Users/dev"), "/opt/homebrew/bin/keynod")
        XCTAssertEqual(CommandPath.forShell("/Users/dev/my bin/keynod", home: "/Users/dev"), "'/Users/dev/my bin/keynod'")
    }
}
