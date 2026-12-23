import XCTest

final class SetupChecksTests: XCTestCase {
    private var root = ""
    private var home: String { root + "/home" }
    private var app: String { root + "/Applications/Keynod.app/Contents/MacOS/Keynod" }
    private var link: String { home + "/.local/bin/keynod" }

    override func setUpWithError() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("keynod-setup-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // The real path: /var is a link on macOS, and the app compares real paths.
        root = try XCTUnwrap(realpath(folder.path, nil).map { String(cString: $0) })
        try write("", to: app)
        try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: root)
    }

    private func write(_ text: String, to path: String) throws {
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent,
                                                withIntermediateDirectories: true)
        try text.write(toFile: path, atomically: true, encoding: .utf8)
    }

    private func symlink(_ path: String, to destination: String) throws {
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent,
                                                withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: path, withDestinationPath: destination)
    }

    private func state(_ executable: String? = nil) -> CommandLink.State {
        CommandLink.state(name: "keynod", executable: executable ?? app, home: home, elsewhere: [root + "/brew"])
    }

    private func create() throws -> String {
        try CommandLink.create(name: "keynod", executable: app, home: home, elsewhere: [root + "/brew"])
    }

    // MARK: The link

    func testCreatesTheLinkWhenNothingIsThere() throws {
        XCTAssertEqual(state(), .missing)
        XCTAssertEqual(try create(), link)
        XCTAssertEqual(state(), .linked(link))
        XCTAssertEqual(try create(), link, "a second press changes nothing")
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link), app)
    }

    func testPointsALinkToAnotherKeynodHere() throws {
        let old = root + "/old/Keynod.app/Contents/MacOS/Keynod" // deleted since
        try symlink(link, to: old)
        XCTAssertEqual(state(), .otherCopy(old))
        XCTAssertEqual(try create(), link)
        XCTAssertEqual(state(), .linked(link))
    }

    func testNeverReplacesAnythingElse() throws {
        try write("#!/bin/sh\n", to: link)
        XCTAssertEqual(state(), .taken)
        XCTAssertThrowsError(try create())
        XCTAssertEqual(try String(contentsOfFile: link, encoding: .utf8), "#!/bin/sh\n")

        // A link to something that isn't Keynod, also when it leads nowhere.
        for destination in [root + "/tools/keynod", "/x/Other.app/Contents/MacOS/Other", "Keynod"] {
            try FileManager.default.removeItem(atPath: link)
            try symlink(link, to: destination)
            XCTAssertEqual(state(), .taken, destination)
            XCTAssertThrowsError(try create())
            XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link), destination)
        }
    }

    func testFindsALinkSomewhereElse() throws {
        try symlink(root + "/brew/keynod", to: app)
        XCTAssertEqual(state(), .linked(root + "/brew/keynod"))
        XCTAssertEqual(try create(), root + "/brew/keynod")
        XCTAssertFalse(FileManager.default.fileExists(atPath: link))
    }

    func testDoesNotLinkToADiskImageOrATranslocatedCopy() {
        for path in ["/Volumes/Keynod/Keynod.app/Contents/MacOS/Keynod",
                     "/private/var/folders/x/AppTranslocation/1/d/Keynod.app/Contents/MacOS/Keynod"] {
            XCTAssertEqual(state(path), .notInApplications)
            XCTAssertThrowsError(try CommandLink.create(name: "keynod", executable: path, home: home))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: link))
    }

    // MARK: PATH

    private func onPath(_ line: String, file: String = ".zshrc", shell: String = "/bin/zsh") throws -> Bool {
        let path = home + "/" + file
        try write("# a comment\n\(line)\n", to: path)
        defer { try? FileManager.default.removeItem(atPath: path) }
        return ShellPath.includes(home + "/.local/bin", shell: shell, home: home, systemFolder: root + "/etc")
    }

    func testRecognisesTheUsualWaysToAddTheFolder() throws {
        for line in [#"export PATH="$HOME/.local/bin:$PATH""#, "export PATH=~/.local/bin:$PATH", "path+=(${HOME}/.local/bin)",
                     #"export PATH="$PATH:\#(home)/.local/bin/""#, #". "$HOME/.local/bin/env""#, "path=($HOME/.local/bin $path)"] {
            XCTAssertTrue(try onPath(line), line)
        }
        XCTAssertTrue(try onPath(#"export PATH="$HOME/.local/bin:$PATH""#, file: ".zprofile"))
        XCTAssertTrue(try onPath(#"export PATH="$HOME/.local/bin:$PATH""#, file: ".bash_profile", shell: "/bin/bash"))
        XCTAssertTrue(try onPath(#"SETUVAR fish_user_paths:\#(home)/.local/bin"#, file: ".config/fish/fish_variables",
                                 shell: "/opt/homebrew/bin/fish"))
    }

    func testIsNotFooledByOtherLines() throws {
        for line in [#"# export PATH="$HOME/.local/bin:$PATH""#, "alias k=~/.local/bin/keynod", "export PATH=/usr/bin",
                     #"export PATH="$HOME/.local/binaries:$PATH""#] {
            XCTAssertFalse(try onPath(line), line)
        }
        // A file this shell doesn't read.
        XCTAssertFalse(try onPath(#"export PATH="$HOME/.local/bin:$PATH""#, file: ".bash_profile"))
    }

    func testReadsTheSystemPathFiles() throws {
        func found(_ folder: String) -> Bool {
            ShellPath.includes(folder, shell: "/bin/zsh", home: home, systemFolder: root + "/etc")
        }
        XCTAssertFalse(found("/usr/local/bin"))
        try write("/usr/local/bin\n/usr/bin\n", to: root + "/etc/paths")
        try write("/opt/homebrew/bin\n", to: root + "/etc/paths.d/homebrew")
        XCTAssertTrue(found("/usr/local/bin"))
        XCTAssertTrue(found("/opt/homebrew/bin"))
        XCTAssertFalse(found("/usr/local"))
    }

    /// The line the window offers is one it recognises afterwards.
    func testTheOfferedLineIsRecognised() throws {
        for (shell, file) in [("/bin/zsh", ".zshrc"), ("/bin/bash", ".bash_profile")] {
            let line = ShellPath.addLine(shell: shell)
            XCTAssertTrue(line.hasSuffix(">> ~/" + file))
            let added = try XCTUnwrap(line.split(separator: "'").dropFirst().first.map(String.init))
            XCTAssertTrue(try onPath(added, file: file, shell: shell))
        }
        XCTAssertEqual(ShellPath.addLine(shell: "/opt/homebrew/bin/fish"), "fish_add_path ~/.local/bin")
    }

    // MARK: Try it

    func testTheTestSecret() {
        XCTAssertNotEqual(TestSecret.value(), TestSecret.value())
        XCTAssertTrue(KeyCatcher.redact(TestSecret.value()).hasPrefix("keynod-test-"), "it doesn't look like a real key")
        XCTAssertEqual(TestSecret.command(keynod: "~/.local/bin/keynod"),
                       #"~/.local/bin/keynod run --env DEMO="Keynod test/Key" -- printenv DEMO | cat"#)

        let key = SecretField(label: "Key", concealed: true)
        XCTAssertTrue(TestSecret.matches(Secret(title: "Keynod test\nMade by Set Up Keynod.", fields: [key])))
        XCTAssertFalse(TestSecret.matches(Secret(title: "OpenAI", fields: [key])))
        XCTAssertFalse(TestSecret.matches(Secret(title: "Keynod test", fields: [key, SecretField(label: "Mine")])),
                       "one the user added to isn't thrown away with one press")
    }

    func testTriedMeansApproved() {
        let made = Date()
        func record(_ decision: ApprovalRecord.Decision, _ items: [String], _ offset: TimeInterval = 1) -> ApprovalRecord {
            ApprovalNote(kind: .run, caller: nil, agent: false, folder: nil, items: items)
                .record(decision, on: .mac, at: made.addingTimeInterval(offset))
        }
        XCTAssertFalse(TestSecret.tried([], since: made))
        XCTAssertFalse(TestSecret.tried([record(.denied, [TestSecret.reference])], since: made))
        XCTAssertFalse(TestSecret.tried([record(.approved, ["OpenAI/Key"])], since: made))
        XCTAssertFalse(TestSecret.tried([record(.approved, [TestSecret.reference], -60)], since: made), "an earlier test secret")
        XCTAssertTrue(TestSecret.tried([record(.approved, [TestSecret.reference], -60)], since: nil), "deleted afterwards")
        XCTAssertTrue(TestSecret.tried([record(.approved, [TestSecret.reference])], since: made))
    }

    // MARK: Agents

    func testSeesWhatClaudeCodeWrites() throws {
        XCTAssertFalse(AgentSetup.hasPlugin(home: home))
        XCTAssertFalse(AgentSetup.hasMCPServer(home: home))

        try write(#"{"enabledPlugins": {"keynod@keynod": false}}"#, to: home + "/.claude/settings.json")
        XCTAssertFalse(AgentSetup.hasPlugin(home: home), "turned off")
        try write(#"{"enabledPlugins": {"keynod@keynod": true}}"#, to: home + "/.claude/settings.json")
        XCTAssertTrue(AgentSetup.hasPlugin(home: home))

        try write(#"{"mcpServers": {"other": {"type": "http", "url": "https://example.com"}}}"#, to: home + "/.claude.json")
        XCTAssertFalse(AgentSetup.hasMCPServer(home: home))
        try write(#"{"mcpServers": {"keynod": {"type": "stdio", "command": "/u/.local/bin/keynod", "args": ["mcp"], "env": {}}}}"#,
                  to: home + "/.claude.json")
        XCTAssertTrue(AgentSetup.hasMCPServer(home: home))

        try write("not json", to: home + "/.claude.json")
        XCTAssertFalse(AgentSetup.hasMCPServer(home: home))
    }

    func testSeesInstructionsForOtherAgents() throws {
        XCTAssertFalse(AgentSetup.hasInstructions(home: home))
        try write("Be brief.\n\n" + AgentSetup.instructions, to: home + "/.codex/AGENTS.md")
        XCTAssertTrue(AgentSetup.hasInstructions(home: home))
    }

    /// One text for other agents, in two places.
    func testTheReadmeHasTheSameInstructions() throws {
        let readme = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("README.md")
        let text = try String(contentsOf: readme, encoding: .utf8)
        XCTAssertTrue(text.contains("```markdown\n" + AgentSetup.instructions + "\n```"))
        XCTAssertTrue(text.contains(AgentSetup.pluginCommands))
    }
}
