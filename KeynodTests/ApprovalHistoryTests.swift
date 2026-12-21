import LocalAuthentication
import XCTest

final class ApprovalHistoryTests: XCTestCase {
    private var dir: URL!
    private var file: URL { dir.appendingPathComponent("approvals.json") }

    override func setUp() {
        super.setUp()
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("approvals-\(UUID().uuidString.prefix(8))")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
        super.tearDown()
    }

    private func note(_ kind: ApprovalRecord.Kind = .run, items: [String] = ["OpenAI/Key"]) -> ApprovalNote {
        ApprovalNote(kind: kind, caller: "zsh", agent: false, folder: "~/Developer/app", items: items)
    }

    func testRecordsNewestFirstAndKeepsThemAcrossLaunches() {
        let history = ApprovalHistory(url: file)
        history.record(note(.run).record(.approved, on: .mac, at: Date(timeIntervalSince1970: 1_000)))
        history.record(note(.get).record(.denied, on: .iPhone, at: Date(timeIntervalSince1970: 2_000)))

        _ = history.entries // waits for the writes
        let reopened = ApprovalHistory(url: file).entries
        XCTAssertEqual(reopened.map(\.kind), [.get, .run])
        XCTAssertEqual(reopened.map(\.decision), [.denied, .approved])
        XCTAssertEqual(reopened.map(\.device), [.iPhone, .mac])
        XCTAssertEqual(reopened, history.entries)
    }

    func testTheFileIsReadableOnlyByTheUser() throws {
        let history = ApprovalHistory(url: file)
        history.record(note().record(.approved, on: .mac))
        history.record(note().record(.denied, on: .mac))
        _ = history.entries
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertEqual(leftovers, ["approvals.json"])
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o600)
    }

    func testKeepsOnlyTheLastEntries() {
        let history = ApprovalHistory(url: file)
        for i in 0..<(ApprovalHistory.limit + 5) {
            history.record(note(items: ["Secret \(i)/Key"]).record(.approved, on: .mac))
        }
        XCTAssertEqual(history.entries.count, ApprovalHistory.limit)
        let entries = ApprovalHistory(url: file).entries
        XCTAssertEqual(entries.count, ApprovalHistory.limit)
        XCTAssertEqual(entries.first?.items, ["Secret \(ApprovalHistory.limit + 4)/Key"])
        XCTAssertEqual(entries.last?.items, ["Secret 5/Key"])
    }

    func testClearRemovesTheList() {
        let history = ApprovalHistory(url: file)
        history.record(note().record(.approved, on: .mac))
        _ = history.entries
        history.clear()
        XCTAssertTrue(history.entries.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertTrue(ApprovalHistory(url: file).entries.isEmpty)
    }

    func testAnUnreadableFileStartsAnEmptyListAndUnknownEntriesAreSkipped() throws {
        try Data("not json".utf8).write(to: file)
        XCTAssertTrue(ApprovalHistory(url: file).entries.isEmpty)

        let history = ApprovalHistory(url: file)
        history.record(note().record(.approved, on: .mac))
        _ = history.entries
        var list = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [[String: Any]])
        var future = list[0]
        future["kind"] = "somethingNew"
        list.insert(future, at: 0)
        try JSONSerialization.data(withJSONObject: list).write(to: file)

        XCTAssertEqual(ApprovalHistory(url: file).entries.map(\.kind), [.run])
    }

    /// Names, the folder and the caller only: never values, arguments, environment or output.
    func testARecordHoldsNoValueArgumentsOrEnvironment() throws {
        let history = ApprovalHistory(url: file)
        history.record(note().record(.approved, on: .mac))
        _ = history.entries
        let list = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [[String: Any]])
        let first = try XCTUnwrap(list.first)
        XCTAssertEqual(Set(first.keys), ["id", "date", "kind", "decision", "device", "caller", "agent", "folder", "items"])
    }

    func testNamesAreFlattenedAndShortened() {
        let long = String(repeating: "a", count: 400)
        let n = ApprovalNote(kind: .delete, caller: "zsh\u{202E}\n", agent: true, folder: "~/" + long,
                             items: ["Line\nbreak\u{200B}", long] + (0..<30).map { "S\($0)" })
        XCTAssertEqual(n.caller, "zsh")
        XCTAssertEqual(n.items.first, "Line break")
        XCTAssertEqual(n.items[1].count, ApprovalNote.itemLength)
        XCTAssertEqual(n.items.count, ApprovalNote.itemLimit)
        XCTAssertEqual(n.items.last, "+\(32 - ApprovalNote.itemLimit + 1) more")
        XCTAssertEqual(n.folder?.count, ApprovalNote.folderLength)
        XCTAssertNil(ApprovalNote(kind: .run, caller: " ", agent: false, folder: "", items: []).caller)
    }

    func testADialogThatApprovedNothingIsListedByWhatEndedIt() {
        typealias D = ApprovalRecord.Decision
        XCTAssertEqual(D(failure: LAError(.userCancel), withdrawn: false), .denied)
        XCTAssertEqual(D(failure: LAError(.authenticationFailed), withdrawn: false), .denied)
        XCTAssertEqual(D(failure: LinkError.denied, withdrawn: false), .denied)
        XCTAssertEqual(D(failure: LinkError.expired, withdrawn: false), .expired)
        XCTAssertEqual(D(failure: LAError(.userCancel), withdrawn: true), .withdrawn)
        XCTAssertEqual(D(failure: LAError(.systemCancel), withdrawn: false), .failed)
        XCTAssertEqual(D(failure: LAError(.biometryNotAvailable), withdrawn: false), .failed)
        XCTAssertEqual(D(failure: LinkError.badKey, withdrawn: false), .failed)
    }

    func testTheCallerIsNamedOnlyWhenItCanBeToldReliably() {
        XCTAssertEqual(ApprovalNote.caller(who: "zsh", parents: 3, parentPathKnown: true, detached: false, chainCut: false), "zsh")
        XCTAssertEqual(ApprovalNote.caller(who: "claude \u{2190} zsh", parents: 5, parentPathKnown: true, detached: false,
                                           chainCut: false), "claude \u{2190} zsh")
        // Detached (launchd adopted it), a walk that didn't reach launchd, no readable parent, or a
        // parent named only by its own argv[0]: Unknown.
        XCTAssertNil(ApprovalNote.caller(who: "a detached process (its parent is launchd)", parents: 0, parentPathKnown: false,
                                         detached: true, chainCut: false))
        XCTAssertNil(ApprovalNote.caller(who: "zsh", parents: 32, parentPathKnown: true, detached: false, chainCut: true))
        XCTAssertNil(ApprovalNote.caller(who: "an unknown parent process", parents: 0, parentPathKnown: false, detached: false,
                                         chainCut: true))
        XCTAssertNil(ApprovalNote.caller(who: "Terminal", parents: 3, parentPathKnown: false, detached: false, chainCut: false))
    }
}
