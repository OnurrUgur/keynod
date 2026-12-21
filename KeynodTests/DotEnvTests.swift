import XCTest

/// Values here are harmless words: nothing in this file should look like a key
/// to a secret scanner (see `KeyCatcherTests` for how real-looking fixtures are built).
final class DotEnvTests: XCTestCase {
    private func parse(_ text: String) throws -> [String: String] {
        Dictionary(try DotEnv.parse(text).map { ($0.name, $0.value) }, uniquingKeysWith: { $1 })
    }

    private func failure(_ text: String) -> DotEnv.Failure? {
        do {
            _ = try DotEnv.plan(try DotEnv.parse(text))
            return nil
        } catch {
            return error as? DotEnv.Failure
        }
    }

    // MARK: Lines

    func testPlainLinesCommentsAndExport() throws {
        let text = """
        # a comment
        ALPHA=one

           BRAVO = two words
        export CHARLIE=three
        export\tDELTA=four
        """
        XCTAssertEqual(try parse(text), ["ALPHA": "one", "BRAVO": "two words", "CHARLIE": "three", "DELTA": "four"])
    }

    func testLineNumbersCountEveryLine() throws {
        let entries = try DotEnv.parse("# head\n\nALPHA=one\nBRAVO=\"a\nb\"\nCHARLIE=three\n")
        XCTAssertEqual(entries.map(\.line), [3, 4, 6])
    }

    func testCRLFAndAByteOrderMark() throws {
        XCTAssertEqual(try parse("\u{FEFF}ALPHA=one\r\nBRAVO=two\rCHARLIE=three\r\n"),
                       ["ALPHA": "one", "BRAVO": "two", "CHARLIE": "three"])
    }

    // MARK: Values

    func testInlineCommentsNeedASpaceBeforeTheHash() throws {
        let values = try parse("ALPHA=one # note\nBRAVO=one#two\nCHARLIE=\t# only a comment\nDELTA=#start\n")
        XCTAssertEqual(values["ALPHA"], "one")
        XCTAssertEqual(values["BRAVO"], "one#two")
        XCTAssertEqual(values["CHARLIE"], "")
        XCTAssertEqual(values["DELTA"], "")
    }

    func testDoubleQuotesUnderstandEscapes() throws {
        let values = try parse(#"ALPHA="a\nb\tc \"d\" e\\f \x" # note"#)
        XCTAssertEqual(values["ALPHA"], "a\nb\tc \"d\" e\\f \\x")
    }

    func testSingleQuotesAndBackticksAreLiteral() throws {
        let values = try parse(#"""
        ALPHA='a\nb # not a comment'
        BRAVO=`one "two" 'three'`
        """#)
        XCTAssertEqual(values["ALPHA"], #"a\nb # not a comment"#)
        XCTAssertEqual(values["BRAVO"], #"one "two" 'three'"#)
    }

    func testQuotedValuesMaySpanLines() throws {
        let text = "BLOCK=\"first line\nsecond line\nthird line\"\nAFTER=yes\nRAW='x\ny'\n"
        let values = try parse(text)
        XCTAssertEqual(values["BLOCK"], "first line\nsecond line\nthird line")
        XCTAssertEqual(values["AFTER"], "yes")
        XCTAssertEqual(values["RAW"], "x\ny")
    }

    func testAnEmptyQuotedValueIsEmpty() throws {
        XCTAssertEqual(try parse("ALPHA=\"\"\nBRAVO=''\n"), ["ALPHA": "", "BRAVO": ""])
    }

    // MARK: Refusals (never with the value)

    func testUnclosedQuoteStopsAtItsLine() {
        XCTAssertEqual(failure("ALPHA=one\nBRAVO=\"never closed\nCHARLIE=three\n"),
                       DotEnv.Failure(line: 2, reason: "a quoted value is never closed"))
    }

    func testTextAfterTheClosingQuoteIsRefused() {
        XCTAssertEqual(failure("ALPHA=\"one\" two\n")?.line, 1)
    }

    func testALineWithoutEqualsIsRefusedWithoutRepeatingIt() throws {
        let text = "ALPHA=one\nsomething-that-could-be-a-value\n"
        let error = try XCTUnwrap(failure(text))
        XCTAssertEqual(error.line, 2)
        XCTAssertFalse(error.description.contains("something"))
    }

    func testAnInvalidNameIsRefusedWithoutRepeatingIt() throws {
        for line in ["1ALPHA=one", "MY-NAME=one", "A B=one", "=one", "NAME.PART=one"] {
            let error = try XCTUnwrap(failure(line), line)
            XCTAssertEqual(error.line, 1, line)
            XCTAssertFalse(error.description.contains("one"), line)
        }
    }

    func testValidNames() {
        XCTAssertTrue(DotEnv.isValidName("_A1"))
        XCTAssertTrue(DotEnv.isValidName("lower_case"))
        XCTAssertFalse(DotEnv.isValidName(""))
        XCTAssertFalse(DotEnv.isValidName("9A"))
        XCTAssertFalse(DotEnv.isValidName("A\u{00C9}"))
    }

    // MARK: Plan

    func testTheLastValueWinsInFirstOrder() throws {
        let plan = try DotEnv.plan(try DotEnv.parse("ALPHA=one\nBRAVO=two\nALPHA=three\n"))
        XCTAssertEqual(plan.variables.map(\.name), ["ALPHA", "BRAVO"])
        XCTAssertEqual(plan.variables.map(\.value), ["three", "two"])
        XCTAssertEqual(plan.notes, ["ALPHA is set on lines 1, 3; the last value is imported"])
    }

    func testEmptyValuesAreSkippedAndNamed() throws {
        let plan = try DotEnv.plan(try DotEnv.parse("ALPHA=\nBRAVO=two\n"))
        XCTAssertEqual(plan.variables.map(\.name), ["BRAVO"])
        XCTAssertEqual(plan.notes, ["ALPHA is empty and was skipped"])
    }

    func testAValueStartingWithHashIsNamedAsAComment() throws {
        let plan = try DotEnv.plan(try DotEnv.parse("ALPHA=#word\nBRAVO= # just a comment\nCHARLIE=\"#word\"\n"))
        XCTAssertEqual(plan.variables.map(\.name), ["CHARLIE"])
        XCTAssertEqual(plan.variables.map(\.value), ["#word"])
        XCTAssertEqual(plan.notes, [
            "ALPHA was skipped: an unquoted value that starts with # is read as a comment; "
                + "put it in quotes if the # is part of the value",
            "BRAVO is empty and was skipped",
        ])
    }

    func testNothingToImportIsAnError() {
        XCTAssertEqual(failure("# nothing\nALPHA=\n"), DotEnv.Failure(line: nil, reason: "no variable with a value to import"))
    }

    func testNamesThatDifferOnlyInCaseAreRefused() throws {
        let error = try XCTUnwrap(failure("ALPHA=one\nalpha=two\n"))
        XCTAssertEqual(error.line, 2)
        XCTAssertTrue(error.reason.hasPrefix("ALPHA and alpha differ only in case"))
    }

    func testNotesNeverHoldAValue() throws {
        let plan = try DotEnv.plan(try DotEnv.parse("ALPHA=uniqueword#x\nBRAVO=\"pre${OTHER}post\"\nCHARLIE='keep${X}#y'\n"))
        XCTAssertEqual(plan.variables.count, 3)
        XCTAssertEqual(plan.notes.count, 2)
        XCTAssertTrue(plan.notes.contains { $0.hasPrefix("ALPHA has a # in its unquoted value") })
        XCTAssertTrue(plan.notes.contains { $0.hasPrefix("BRAVO refers to another variable") })
        XCTAssertFalse(plan.notes.joined().contains("uniqueword"))
        XCTAssertFalse(plan.notes.joined().contains("pre"))
    }

    func testTooManyVariables() {
        let text = (1...3).map { "V\($0)=x" }.joined(separator: "\n")
        XCTAssertThrowsError(try DotEnv.plan(try DotEnv.parse(text), limit: 2))
        XCTAssertNoThrow(try DotEnv.plan(try DotEnv.parse(text), limit: 3))
    }

    // MARK: Title

    func testDefaultTitleIsFolderAndFileName() {
        XCTAssertEqual(DotEnv.defaultTitle(for: "/Users/dev/src/my-app/.env"), "my-app .env")
        XCTAssertEqual(DotEnv.defaultTitle(for: "/Users/dev/src/my-app/.env.local"), "my-app .env.local")
        XCTAssertEqual(DotEnv.defaultTitle(for: "/.env"), ".env")
    }
}
