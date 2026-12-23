import XCTest

final class SecretRequestTests: XCTestCase {
    private func request(_ title: String? = "Resend", _ field: String? = nil, _ reason: String? = nil) throws -> SecretRequest {
        try SecretRequest(title: title, field: field, reason: reason)
    }

    private func value(_ typed: String) throws -> String {
        String(decoding: try SecretRequest.value(typed: typed), as: UTF8.self)
    }

    // MARK: What may be asked for

    func testNamesAndReasonAreCleaned() throws {
        let asked = try request(" Resend ", " API Key ", "send the\nwelcome\u{200B} email ")
        XCTAssertEqual(asked.reference, "Resend/API Key")
        XCTAssertEqual(asked.reason, "send the welcome email")
        XCTAssertEqual(try request().reference, "Resend/Key")
        XCTAssertNil(try request("Resend", nil, "  ").reason)
    }

    func testNamesThatCouldMisleadOrNotBeReferredToAreRefused() {
        for title in [nil, "", "  ", "Re\nsend", "Re\u{202E}send", "Re\u{200B}send", "Re  send", "a/b"] {
            XCTAssertThrowsError(try request(title), title ?? "nil")
        }
        for field in ["", " ", "K\ney", "a/b"] { XCTAssertThrowsError(try request("Resend", field), field) }
        XCTAssertThrowsError(try request("Resend", "Key", String(repeating: "a", count: SecretRequest.reasonLimit + 1)))
        XCTAssertNoThrow(try request("Resend", "Key", String(repeating: "a", count: SecretRequest.reasonLimit)))
    }

    func testNothingAskedForCanLeaveItsQuotes() throws {
        for quote in ["\"", "\u{201C}", "\u{201D}"] {
            XCTAssertThrowsError(try request("Resend\(quote) x"), quote)
            XCTAssertThrowsError(try request("Resend", "Key\(quote)"), quote)
            XCTAssertEqual(try request("Resend", "Key", "a\(quote) b").reason, "a' b")
        }
        XCTAssertEqual(try request("Ünal's app").title, "Ünal's app")
    }

    func testAStoredKeyFitsALaterApproval() throws {
        let longest = String(repeating: "t", count: ApprovalText.fieldNameLimit - 4)
        XCTAssertTrue(ApprovalText.fieldsFit([try request(longest).reference]))
        XCTAssertThrowsError(try request(longest + "t"))
    }

    // MARK: What the asker hears

    func testAnswersSayOnlyHowItEnded() throws {
        let asked = try request()
        XCTAssertEqual(asked.answer(.stored), "stored \"Resend/Key\"")
        XCTAssertEqual(asked.answer(.declined), "declined")
        XCTAssertEqual(asked.answer(.timedOut), "timed out")
        XCTAssertLessThan(SecretRequest.timeout, 10 * 60)
    }

    // MARK: The window

    func testWindowNamesWhoAsksAndWhere() throws {
        XCTAssertEqual(try request().headline, "Add \u{201C}Resend\u{201D} to your Vault?")
        XCTAssertEqual(SecretRequest.askedBy("claude", folder: "~/code/shop"), "Asked by claude in ~/code/shop")
        XCTAssertEqual(SecretRequest.askedBy("claude", folder: ""), "Asked by claude")
    }

    func testTypedValueLosesOnlyWhatSurroundsIt() throws {
        XCTAssertEqual(try value(" abc def \n"), "abc def")
        XCTAssertThrowsError(try value(" \n"))
        let begin = "-----BEGIN " + "PRIVATE " + "KEY-----", end = "-----END " + "PRIVATE " + "KEY-----"
        XCTAssertEqual(try value("\(begin)\nabc\n\(end)\n"), "\(begin)\nabc\n\(end)")
        XCTAssertThrowsError(try value("\(begin) abc \(end)"))
    }

    // MARK: How often it may ask

    func testOneRequestAtATime() {
        var limit = SecretRequestLimit()
        let now = Date()
        XCTAssertNil(limit.open(at: now))
        XCTAssertNotNil(limit.open(at: now))
        limit.close(.stored, at: now)
        XCTAssertNil(limit.open(at: now))
    }

    func testRepeatedRefusalsPauseRequests() {
        var limit = SecretRequestLimit()
        let start = Date()
        // Hanging up and errors count too: neither gets around the pause.
        for (i, outcome) in [SecretRequest.Outcome.declined, .withdrawn, .timedOut].enumerated() {
            let at = start.addingTimeInterval(Double(i) * 60)
            XCTAssertNil(limit.open(at: at))
            limit.close(outcome, at: at)
        }
        XCTAssertNotNil(limit.open(at: start.addingTimeInterval(180)))
        XCTAssertNotNil(limit.open(at: start.addingTimeInterval(SecretRequestLimit.pause)))
        XCTAssertNil(limit.open(at: start.addingTimeInterval(120 + SecretRequestLimit.pause)))
    }

    func testWindowsNobodyAnswersPauseRequestsToo() {
        var limit = SecretRequestLimit()
        var now = Date()
        for _ in 0..<SecretRequestLimit.refusals {
            XCTAssertNil(limit.open(at: now))
            now += SecretRequest.timeout
            limit.close(.timedOut, at: now)
        }
        XCTAssertNotNil(limit.open(at: now))
        XCTAssertNotNil(limit.open(at: now + SecretRequestLimit.pause - 1))
        XCTAssertNil(limit.open(at: now + SecretRequestLimit.pause))
    }

    func testAStoredKeyEndsTheCount() {
        var limit = SecretRequestLimit()
        let now = Date()
        for outcome in [SecretRequest.Outcome.declined, .declined, .stored, .declined, .declined] {
            XCTAssertNil(limit.open(at: now))
            limit.close(outcome, at: now)
        }
        XCTAssertNil(limit.open(at: now))
    }
}
