import XCTest

/// `keynod hooks install` writes the path of a command that exists, and follows it when it moves.
final class ClaudeHookInstallTests: XCTestCase {
    private var dir: URL!
    private var settings: URL { dir.appendingPathComponent("settings.json") }

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("keynod-hooks-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func command(in folder: String) throws -> String {
        let parent = dir.appendingPathComponent(folder)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let file = parent.appendingPathComponent("keynod")
        try Data("#!/bin/sh\n".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        return file.path
    }

    private func written() throws -> String {
        try String(contentsOf: settings, encoding: .utf8)
    }

    func testInstallsWhereTheCommandIs() throws {
        let brew = try command(in: "homebrew/bin")
        XCTAssertEqual(ClaudeHooks.state(settings: settings), .notInstalled)
        XCTAssertTrue(try ClaudeHooks.install(settings: settings, keynod: brew).changed)
        XCTAssertTrue(try written().contains("\"\(brew) hook permission\""))
        XCTAssertEqual(ClaudeHooks.state(settings: settings), .installed)
        XCTAssertFalse(try ClaudeHooks.install(settings: settings, keynod: brew).changed, "a second install changes nothing")
    }

    func testHooksFollowTheCommandWhenItMoves() throws {
        let old = try command(in: "my local/bin"), new = try command(in: "homebrew/bin")
        try ClaudeHooks.install(settings: settings, keynod: old)
        XCTAssertFalse(try ClaudeHooks.install(settings: settings, keynod: new).changed, "the old path still works")
        try FileManager.default.removeItem(atPath: old)
        XCTAssertEqual(ClaudeHooks.state(settings: settings), .partial, "the hooks point at a file that is gone")
        XCTAssertTrue(try ClaudeHooks.install(settings: settings, keynod: new).changed)
        XCTAssertFalse(try written().contains("my local"))
        XCTAssertEqual(ClaudeHooks.state(settings: settings), .installed)
        try ClaudeHooks.uninstall(settings: settings)
        XCTAssertEqual(ClaudeHooks.state(settings: settings), .notInstalled)
    }

    func testOtherHooksAreLeftAlone() throws {
        let other = #"{"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "/nowhere/other hook stop"}]}]}, "model": "x"}"#
        try Data(other.utf8).write(to: settings)
        let brew = try command(in: "homebrew/bin")
        try ClaudeHooks.install(settings: settings, keynod: brew)
        XCTAssertTrue(try written().contains("\"/nowhere/other hook stop\""))
        XCTAssertTrue(try written().contains("\"model\": \"x\""))
    }

    func testWithoutACommandNothingIsWritten() {
        XCTAssertThrowsError(try ClaudeHooks.install(settings: settings, keynod: nil))
        XCTAssertThrowsError(try ClaudeHooks.install(settings: settings, keynod: dir.path + "/missing/keynod"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: settings.path))
    }
}
