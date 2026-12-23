import CryptoKit
import XCTest

final class MapReviewTests: XCTestCase {
    private let path = "/Users/dev/src/app/keynod.toml"
    private let digest = String(repeating: "a", count: 64)
    private let names = ["AUTH_SECRET", "POSTGRES_URL", "REDIS_URL", "BLOB_READ_WRITE_TOKEN", "AI_GATEWAY_API_KEY",
                         "OPENAI_API_KEY", "ANTHROPIC_API_KEY", "STRIPE_SECRET_KEY", "STRIPE_WEBHOOK_SECRET", "RESEND_API_KEY",
                         "SENTRY_AUTH_TOKEN", "GITHUB_CLIENT_SECRET", "GOOGLE_CLIENT_SECRET", "UPSTASH_TOKEN", "CRON_SECRET"]

    private func row(_ id: Int, _ name: String, secret: String, label: String, concealed: Bool = true,
                     found: Bool = true) -> MapReview.Row {
        MapReview.Row(id: id, name: name, ref: "\(secret)/\(label)", isFile: false, hit: found
            ? MapReview.Hit(field: UUID(), secret: secret, label: label, concealed: concealed) : nil)
    }

    private func review(_ rows: [MapReview.Row]) -> MapReview {
        MapReview(file: "~/src/app/keynod.toml", who: "zsh", rows: rows)
    }

    private func imported() -> MapReview {
        review(names.enumerated().map { row($0.offset, $0.element, secret: "ai-chatbot .env", label: $0.element) })
    }

    // MARK: When the window is needed

    func testAShortMappingIsNamedByTheDialogItself() {
        XCTAssertFalse(review([row(0, "OPENAI_API_KEY", secret: "OpenAI", label: "Key"),
                               row(1, "STRIPE_SECRET_KEY", secret: "Stripe", label: "Live Key")]).needsWindow)
    }

    func testAWholeImportedProjectNeedsTheWindow() {
        XCTAssertTrue(imported().needsWindow)
        XCTAssertEqual(imported().reviewed.count, 15)
    }

    func testShortReferencesToLongTitlesNeedItToo() {
        // The references fit, but a run names the fields as the Vault titles them.
        let long = String(repeating: "Production ", count: 4)
        let rows = ["a", "b", "c"].enumerated().map { index, name in
            MapReview.Row(id: index, name: name.uppercased(), ref: "\(name)/Key", isFile: false,
                          hit: MapReview.Hit(field: UUID(), secret: long + name, label: "Key", concealed: true))
        }
        XCTAssertTrue(review(rows).needsWindow)
    }

    func testPlainFieldsDontCount() {
        let long = String(repeating: "Production ", count: 4)
        let rows = ["a", "b", "c"].enumerated().map { index, name in
            MapReview.Row(id: index, name: name.uppercased(), ref: "\(name)/Region", isFile: false,
                          hit: MapReview.Hit(field: UUID(), secret: long + name, label: "Region", concealed: false))
        }
        XCTAssertFalse(review(rows).needsWindow)
    }

    func testTheEndCountsOnlyOnceItIsInView() {
        XCTAssertFalse(MapReview.endShows(at: 430, viewHeight: 400), "made ahead by the lazy stack, still below the edge")
        XCTAssertTrue(MapReview.endShows(at: 400, viewHeight: 400))
        XCTAssertTrue(MapReview.endShows(at: 120, viewHeight: 400), "a short list")
        XCTAssertTrue(MapReview.endShows(at: -50, viewHeight: 400), "scrolled past")
        XCTAssertFalse(MapReview.endShows(at: 0, viewHeight: 0), "not laid out yet")
    }

    // MARK: What was seen

    func testOnlyFieldsThatWereSeenAreCovered() throws {
        var rows = imported().rows
        rows.append(row(15, "LATER_KEY", secret: "Not there yet", label: "Key", found: false))
        let review = review(rows)
        let grants = MapGrants.allowing([], path: path, digest: digest, reviewed: review.reviewed)

        XCTAssertTrue(MapGrants.covers(grants, path: path, digest: digest, fields: review.reviewed))
        XCTAssertTrue(MapGrants.covers(grants, path: path, digest: digest, fields: Array(review.reviewed.prefix(3))))
        XCTAssertFalse(MapGrants.covers(grants, path: path, digest: String(repeating: "b", count: 64), fields: review.reviewed),
                       "other contents of the file")
        XCTAssertFalse(MapGrants.covers(grants, path: "/Users/dev/other/keynod.toml", digest: digest, fields: review.reviewed))

        // A secret stored later under the title a line named: nobody saw it when allowing the file.
        let later = MapGrants.Reviewed(ref: "Not there yet/Key", field: UUID(), secret: "Not there yet", label: "Key")
        XCTAssertFalse(MapGrants.covers(grants, path: path, digest: digest, fields: review.reviewed + [later]))

        // The same reference now naming another field, or the same field under another title.
        var swapped = review.reviewed
        swapped[0].field = UUID()
        XCTAssertFalse(MapGrants.covers(grants, path: path, digest: digest, fields: swapped))
        var renamed = review.reviewed
        renamed[0].secret = "Bank"
        XCTAssertFalse(MapGrants.covers(grants, path: path, digest: digest, fields: renamed))
    }

    func testAnAllowanceGivenInTheDialogCoversNoCount() {
        let grants = MapGrants.allowing([], path: path, digest: digest)
        XCTAssertTrue(MapGrants.isAllowed(grants, path: path, digest: digest))
        XCTAssertFalse(MapGrants.covers(grants, path: path, digest: digest, fields: imported().reviewed))
    }

    func testReviewedFieldsAreSealedAndOlderListsStillOpen() throws {
        let key = SymmetricKey(size: .bits256)
        let grants = MapGrants.allowing([], path: path, digest: digest, reviewed: imported().reviewed)
        XCTAssertEqual(MapGrants.open(try XCTUnwrap(MapGrants.seal(grants, key: key)), key: key), grants)

        // As 0.3.0 wrote it: no "reviewed".
        struct Old: Encodable { let path: String, digest: String }
        struct File: Encodable { let list: Data, seal: Data }
        let list = try JSONEncoder().encode([Old(path: path, digest: digest)])
        let seal = Data(HMAC<SHA256>.authenticationCode(for: Data("keynod.maps.v1|".utf8) + list, using: key))
        let opened = MapGrants.open(try JSONEncoder().encode(File(list: list, seal: seal)), key: key)
        XCTAssertEqual(opened, [MapGrants.Grant(path: path, digest: digest)])
    }

    // MARK: The iPhone's card

    func testTheIPhoneIsAskedOnlyWhenItsCardShowsEverything() {
        XCTAssertTrue(imported().fitsPhone(redact: { $0 }))
        XCTAssertTrue(imported().summary.hasPrefix("let ~/src/app/keynod.toml request ai-chatbot .env: AUTH_SECRET, POSTGRES_URL, "))

        let many = review((1...60).map { row($0, "KEY_\($0)", secret: "acme .env", label: "SOME_LONG_NAME_\($0)") })
        XCTAssertFalse(many.fitsPhone(redact: { $0 }), "the card cuts at 400 characters")
        let long = review([row(0, "A", secret: String(repeating: "t", count: 70), label: "Key")])
        XCTAssertFalse(long.fitsPhone(redact: { $0 }), "a shortened name isn't the whole name")
        XCTAssertFalse(imported().fitsPhone(redact: { $0.replacingOccurrences(of: "REDIS_URL", with: "\u{2039}redacted\u{203A}") }))
    }
}
