import XCTest

/// Letting one exact `keynod run` repeat for some minutes. The grant is a stand-in for the `LAContext`.
final class RepeatBookTests: XCTestCase {
    private let environment = ["PATH": "/usr/bin:/bin", "HOME": "/Users/dev", "CLAUDE_CODE_SESSION_ID": "one"]
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private var ended: [String] = []
    private lazy var book = RepeatBook<String> { [weak self] in self?.ended.append($0) }

    private func scope(anchor: String? = "agent:100@5", cwd: String? = "/Users/dev/acme",
                       argv: [String] = ["keynod", "run", "--env", "K=OpenAI/Key", "--", "npm", "test"],
                       fields: [String] = ["f1"], program: [String?] = ["/opt/homebrew/bin/npm", nil, "1:2:3", nil, nil],
                       environment changes: [String: String] = [:]) -> RepeatScope? {
        RepeatScope(anchor: anchor, cwd: cwd, argv: argv, fields: fields, program: program,
                    environment: ApprovalText.variableDigests(environment.merging(changes) { $1 }))
    }

    private func candidate(_ scope: RepeatScope) -> RepeatBook<String>.Candidate {
        .init(scope: scope, command: "keynod run -- npm test", folder: "~/acme", who: "claude", items: ["OpenAI/Key"])
    }

    @discardableResult
    private func allow(minutes: Int = 15, runs: Int = 3, grant: String = "touch") throws -> UUID {
        let id = UUID()
        book.remember(candidate(try XCTUnwrap(scope())), id: id)
        XCTAssertTrue(book.start(id, minutes: minutes, runs: runs, grant: grant, epoch: book.epoch, now: start))
        return id
    }

    private func use(_ scope: RepeatScope?, after seconds: TimeInterval = 1) throws -> String {
        switch book.use(try XCTUnwrap(scope), now: start.addingTimeInterval(seconds)) {
        case .allowed(let grant, _): "allowed by \(grant)"
        case .changed(let names): "changed: " + names.joined(separator: ", ")
        case .notCovered: "asks"
        }
    }

    func testNothingRepeatsUntilTheUserSaysSo() throws {
        book.remember(candidate(try XCTUnwrap(scope())), id: UUID())
        XCTAssertEqual(try use(scope()), "asks")
        XCTAssertFalse(book.start(UUID(), minutes: 15, runs: 3, grant: "touch", epoch: book.epoch), "an unknown entry can't be started")
    }

    func testTheSameRequestRepeatsUntilItsRunsAreUsedUp() throws {
        try allow(runs: 3)
        for _ in 0..<3 { XCTAssertEqual(try use(scope()), "allowed by touch") }
        XCTAssertEqual(try use(scope()), "asks")
        XCTAssertEqual(ended, [], "the last run may still be reading its keys")
    }

    func testItEndsAfterItsMinutes() throws {
        try allow(minutes: 5, runs: 50)
        XCTAssertEqual(try use(scope(), after: 299), "allowed by touch")
        XCTAssertEqual(try use(scope(), after: 300), "asks")
        XCTAssertEqual(ended, ["touch"])
    }

    func testAnythingDifferentAsks() throws {
        try allow()
        let changes: [(String, RepeatScope?)] = [
            ("another argument", scope(argv: ["keynod", "run", "--env", "K=OpenAI/Key", "--", "npm", "test", "--all"])),
            ("another variable name for the key", scope(argv: ["keynod", "run", "--env", "OTHER=OpenAI/Key", "--", "npm", "test"])),
            ("another folder", scope(cwd: "/Users/dev/other")),
            ("another key", scope(fields: ["f1", "f2"])),
            ("a changed program", scope(program: ["/opt/homebrew/bin/npm", nil, "1:2:4", nil, nil])),
            ("a mapping file", scope(program: ["/opt/homebrew/bin/npm", nil, "1:2:3", "/x/keynod.toml", "digest"])),
            ("another session", scope(anchor: "agent:100@6")),
        ]
        for (what, changed) in changes { XCTAssertEqual(try use(changed), "asks", what) }
        XCTAssertEqual(try use(scope()), "allowed by touch", "none of them used it up")
    }

    func testAChangedVariableAsksAndIsNamed() throws {
        try allow()
        XCTAssertEqual(try use(scope(environment: ["PATH": "/tmp/evil:/usr/bin"])), "changed: PATH")
        XCTAssertEqual(try use(scope(environment: ["NODE_OPTIONS": "--require x", "CLAUDE_CODE_SESSION_ID": "two"])),
                       "changed: CLAUDE_CODE_SESSION_ID, NODE_OPTIONS")
        XCTAssertEqual(try use(scope(environment: ["PWD": "/tmp/evil"])), "changed: PWD", "a Makefile may trust it")
        // What a new shell sets by itself doesn't count.
        XCTAssertEqual(try use(scope(environment: ["_": "/usr/bin/env", "SHLVL": "2", "OLDPWD": "/x"])), "allowed by touch")
    }

    func testTextThatOnlyComparesEqualAsks() throws {
        let one = try XCTUnwrap(scope(argv: ["keynod", "run", "--", "sh", "-c", "a\u{37E} b"]))
        let other = try XCTUnwrap(scope(argv: ["keynod", "run", "--", "sh", "-c", "a; b"]))
        XCTAssertEqual(one.argv, other.argv, "Swift calls them equal")
        XCTAssertNotEqual(one, other)
        XCTAssertNil(one.changedVariables(in: other))
        XCTAssertEqual(one, one)
    }

    func testAReplacedValueEndsTheRepeatsThatReleaseIt() throws {
        try allow()
        XCTAssertEqual(book.stop(field: "f2"), [])
        XCTAssertEqual(try use(scope()), "allowed by touch", "another key")
        XCTAssertEqual(book.stop(field: "f1"), [try XCTUnwrap(scope())])
        XCTAssertEqual(try use(scope()), "asks")
        XCTAssertEqual(ended, ["touch"])
    }

    func testAStartConfirmedBeforeTheScreenLockedDoesNothing() throws {
        let id = UUID(), epoch = book.epoch
        book.remember(candidate(try XCTUnwrap(scope())), id: id)
        book.stopAll()
        XCTAssertFalse(book.start(id, minutes: 5, runs: 5, grant: "touch", epoch: epoch, now: start))
        XCTAssertEqual(try use(scope()), "asks")
        XCTAssertTrue(book.start(id, minutes: 5, runs: 5, grant: "touch", epoch: book.epoch, now: start))
    }

    func testARunNamesTheRepeatThatLetItThrough() throws {
        let id = try allow()
        guard case .allowed(_, let used) = book.use(try XCTUnwrap(scope()), now: start) else { return XCTFail("asks") }
        XCTAssertEqual(used, id, "so it can be ended when its grant no longer opens the keys")
    }

    func testStopEndsIt() throws {
        let id = try allow()
        XCTAssertEqual(book.stop(id), [try XCTUnwrap(scope())], "so its 5-minute window can be dropped too")
        XCTAssertEqual(try use(scope()), "asks")
        XCTAssertEqual(ended, ["touch"])
        try allow(grant: "again")
        book.stopAll()
        XCTAssertEqual(try use(scope()), "asks")
        XCTAssertEqual(ended, ["touch", "again"])
    }

    func testStartingAgainReplacesTheLimits() throws {
        let id = try allow(runs: 1)
        XCTAssertTrue(book.start(id, minutes: 60, runs: 2, grant: "second", epoch: book.epoch, now: start))
        XCTAssertEqual(book.current(now: start).map(\.runsLeft), [2])
        XCTAssertEqual(ended, ["touch"])
        XCTAssertEqual(try use(scope()), "allowed by second")
    }

    func testOnlyTheNewestRunsAreRemembered() throws {
        var ids: [UUID] = []
        for i in 0..<(RepeatBook<String>.candidateLimit + 1) {
            let id = UUID()
            ids.append(id)
            book.remember(candidate(try XCTUnwrap(scope(cwd: "/Users/dev/\(i)"))), id: id)
        }
        XCTAssertNil(book.candidate(ids[0]))
        XCTAssertNotNil(book.candidate(ids[1]))
    }

    func testARequestThatCannotBeToldApartHasNoScope() {
        XCTAssertNil(scope(anchor: nil))
        XCTAssertNil(scope(cwd: nil))
        XCTAssertNil(scope(argv: []))
        XCTAssertNil(scope(fields: []), "nothing to ask about")
        XCTAssertNil(RepeatScope(anchor: "a", cwd: "/", argv: ["x"], fields: ["f"], program: [], environment: nil))
    }

    // MARK: What it is tied to

    private func anchor(_ chain: [(pid: pid_t, start: UInt64?, isClaude: Bool, isMCPServer: Bool)], cut: Bool = false) -> String? {
        ApprovalText.repeatAnchor(parentPID: chain.first?.pid, parentStart: chain.first?.start, chainCut: cut, chain: chain)
    }

    func testAnAgentIsTheAnchorNotItsShell() {
        let one = anchor([(50, 1, false, false), (40, 2, true, false), (30, 3, false, false)])
        let two = anchor([(51, 9, false, false), (40, 2, true, false), (30, 3, false, false)])
        XCTAssertEqual(one, "agent:40@2")
        XCTAssertEqual(one, two, "a new shell for every command")
        XCTAssertNotEqual(one, anchor([(50, 1, false, false), (40, 7, true, false)]), "a recycled pid")
        XCTAssertEqual(anchor([(60, 4, false, true), (40, 2, true, false)]), "agent:40@2", "Claude above its MCP server")
        XCTAssertEqual(anchor([(60, 4, false, true), (41, 2, false, false)]), "agent:60@4", "another client's MCP server")
        XCTAssertEqual(anchor([(50, 1, false, false), (30, 3, false, false)]), "parent:50@1")
    }

    func testNoAnchorWhenTheSessionCannotBeTold() {
        XCTAssertNil(anchor([(50, 1, false, false), (40, 2, true, false)], cut: true))
        XCTAssertNil(anchor([(50, 1, false, false), (40, nil, true, false)]), "never falls back to the shell under an agent")
        XCTAssertNil(ApprovalText.repeatAnchor(parentPID: 1, parentStart: 1, chainCut: false, chain: []), "detached")
    }

    func testDigestsNameTheVariableAndHideItsValue() {
        let digests = ApprovalText.variableDigests(["A": "same", "B": "same"])
        XCTAssertEqual(Set(digests.keys), ["A", "B"])
        XCTAssertNotEqual(digests["A"], digests["B"])
        XCTAssertFalse(digests.values.contains { $0.contains("same") })
    }

    // MARK: Recent Approvals

    func testARepeatIsListedAsOne() throws {
        var note = ApprovalNote(kind: .run, caller: "claude", agent: true, folder: "~/acme", items: ["OpenAI/Key"])
        XCTAssertEqual(note.repeated().repeated, true)
        XCTAssertNil(note.repeated().device, "nobody was asked")
        note.detail = "Asked again: a different value in PATH\nApproved"
        let record = note.record(.approved, on: .mac)
        XCTAssertEqual(record.detail, "Asked again: a different value in PATH Approved")
        XCTAssertNil(record.repeated)
        // An entry an older Keynod wrote still reads.
        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as? [String: Any])
        old["repeated"] = nil
        old["detail"] = nil
        XCTAssertNil(try JSONDecoder().decode(ApprovalRecord.self, from: JSONSerialization.data(withJSONObject: old)).detail)
    }
}
