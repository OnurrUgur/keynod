import XCTest

/// Values here are harmless words: nothing in this file should look like a key to a secret
/// scanner, and every encoded form is computed at run time.
final class OutputMaskTests: XCTestCase {
    private let marker = "<concealed>"
    private let value = "harmless-test-value-for-masking"

    private func masked(_ output: String, value: String) -> String {
        let data = OutputMask.mask(Data(output.utf8), needles: OutputMask.needles(for: Data(value.utf8)))
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: The value itself

    func testTheValueAndEachLongLineAreHidden() {
        let multiLine = "first line of it\nsecond line of it\nab"
        XCTAssertEqual(masked("A first line of it B\nsecond line of it\nab cd", value: multiLine),
                       "A \(marker) B\n\(marker)\nab cd")
        // "ab" is shorter than a line needs to be to be hidden on its own; the whole value goes as one.
        XCTAssertEqual(masked("x \(multiLine) y", value: multiLine), "x \(marker) y")
    }

    func testSurroundingSpaceAndLineBreaksDontCount() {
        XCTAssertEqual(masked("token: \(value).", value: "\n \(value) \n"), "token: \(marker).")
    }

    func testLongerNeedlesGoFirst() {
        let needles = [Data("value".utf8), Data("a value here".utf8)]
        let out = OutputMask.mask(Data("is a value here".utf8), needles: needles)
        XCTAssertEqual(String(decoding: out, as: UTF8.self), "is \(marker)")
    }

    func testShortValuesHideOnlyThemselves() {
        XCTAssertEqual(OutputMask.needles(for: Data("abcde".utf8)), [Data("abcde".utf8)])
        XCTAssertEqual(OutputMask.needles(for: Data("   ".utf8)), [])
    }

    // MARK: Base64

    func testBase64IsHiddenAtEveryAlignment() {
        // `printenv | base64` puts the value after a name and an equals sign, so it can start at
        // any of the three byte positions of a base64 group.
        for prefix in ["", "A", "AB", "ABC", "KEY=", "LONGER_NAME=", "X\n"] {
            for suffix in ["", "\n", "!", "+more after it"] {
                let plain = prefix + value + suffix
                let encoded = Data(plain.utf8).base64EncodedString()
                let out = masked(encoded, value: value)
                XCTAssertTrue(out.contains(marker), "prefix \(prefix.debugDescription), suffix \(suffix.debugDescription)")
                // What is left can't hold more than a few characters of the value's encoding.
                XCTAssertLessThan(out.count - marker.count, encoded.count - Data(value.utf8).count * 4 / 3 + 8)
            }
        }
    }

    func testBase64URLIsHidden() {
        let urlSafe = Data("\(value)???>>>".utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        XCTAssertTrue(masked(urlSafe, value: value).contains(marker))
        XCTAssertTrue(masked(urlSafe, value: value + "???>>>").hasPrefix(marker))
    }

    func testBase64OfTheWholeValueIsHiddenWithItsPadding() {
        let encoded = Data(value.utf8).base64EncodedString()
        let out = masked("decoded: \(encoded) end", value: value)
        XCTAssertTrue(out.hasPrefix("decoded: \(marker)"))
        // At most the last group's character that also depends on what follows, and the padding.
        XCTAssertLessThanOrEqual(out.count, "decoded: \(marker)w== end".count)
    }

    func testBase64PiecesMatchTheirStream() {
        // Each shifted piece is a substring of the stream it was made for.
        let bytes = Data(value.utf8)
        for shift in 0..<3 {
            let stream = Data(repeating: 0x41, count: shift) + bytes + Data("tail".utf8)
            let piece = OutputMask.base64(bytes, shift: shift)
            XCTAssertFalse(piece.isEmpty)
            XCTAssertTrue(stream.base64EncodedString().contains(piece), "shift \(shift)")
        }
    }

    // MARK: Percent-encoding, hex and JSON

    func testPercentEncodingsAreHidden() {
        let special = "harmless value/with+symbols&more"
        let forms = [
            "harmless%20value%2Fwith%2Bsymbols%26more",  // everything but unreserved, as encodeURIComponent writes it
            "harmless%20value%2fwith%2bsymbols%26more",  // lowercase hex
            "harmless%20value/with%2Bsymbols%26more",    // Python's quote keeps "/"
            "harmless+value%2Fwith%2Bsymbols%26more",    // form encoding
        ]
        for form in forms {
            XCTAssertEqual(masked("url=https://example.test/?q=\(form)&x=1", value: special),
                           "url=https://example.test/?q=\(marker)&x=1", form)
        }
    }

    func testHexIsHidden() {
        let hex = Data(value.utf8).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(masked("hex \(hex) done", value: value), "hex \(marker) done")
        XCTAssertEqual(masked("HEX \(hex.uppercased())", value: value), "HEX \(marker)")
    }

    func testJSONStringsAreHidden() throws {
        let withBreaks = "line one of it\nline \"two\" of it/with\tslash"
        let object = ["value": withBreaks]
        let escapedSlashes = String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        let plainSlashes = String(decoding: try encoder.encode(object), as: UTF8.self)
        for json in [escapedSlashes, plainSlashes] {
            XCTAssertEqual(masked(json, value: withBreaks), "{\"value\":\"\(marker)\"}", json)
        }
    }

    func testEncodedFormsDontRepeatTheValue() {
        let plain = "plain-words-only"
        let needles = OutputMask.needles(for: Data(plain.utf8)).map { String(decoding: $0, as: UTF8.self) }
        XCTAssertEqual(needles.filter { $0 == plain }.count, 1)
        XCTAssertEqual(Set(needles).count, needles.count)
    }
}
