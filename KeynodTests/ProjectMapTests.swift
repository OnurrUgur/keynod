import CryptoKit
import XCTest

final class ProjectMapTests: XCTestCase {
    private func failure(_ text: String) -> ProjectMap.Failure? {
        do {
            _ = try ProjectMap.parse(text)
            return nil
        } catch {
            return error as? ProjectMap.Failure
        }
    }

    // MARK: Parsing

    func testEnvAndFilesTables() throws {
        let text = """
        # Which Keynod secrets this project uses.

        [env]
        OPENAI_API_KEY = "OpenAI/Key"   # the main one
          STRIPE = 'Stripe/Live Key'

        [ files ]
        ASC_KEY_PATH = "App Store Connect/Private Key"
        """
        let entries = try ProjectMap.parse(text)
        XCTAssertEqual(entries, [
            ProjectMap.Entry(name: "OPENAI_API_KEY", ref: "OpenAI/Key", isFile: false, line: 4),
            ProjectMap.Entry(name: "STRIPE", ref: "Stripe/Live Key", isFile: false, line: 5),
            ProjectMap.Entry(name: "ASC_KEY_PATH", ref: "App Store Connect/Private Key", isFile: true, line: 8),
        ])
    }

    func testEscapesInBasicStringsAndLiteralStrings() throws {
        let entries = try ProjectMap.parse(#"""
        [env]
        A = "Say \"hi\"/Back\\slash"
        B = 'Raw \n stays/Field'
        """#)
        XCTAssertEqual(entries.map(\.ref), [#"Say "hi"/Back\slash"#, #"Raw \n stays/Field"#])
    }

    func testCRLFAndAByteOrderMark() throws {
        let entries = try ProjectMap.parse("\u{FEFF}[env]\r\nA = \"S/F\"\r\n")
        XCTAssertEqual(entries.map(\.name), ["A"])
    }

    func testRefusals() {
        let cases: [(String, Int?)] = [
            ("A = \"S/F\"", 1),                                  // outside a table
            ("[env]\nA = S/F", 2),                               // not quoted
            ("[env]\nA = \"S/F", 2),                             // never closed
            ("[env]\nA = \"S/F\" extra", 2),                     // text after the value
            ("[env]\nA = \"S\\tX/F\"", 2),                       // unsupported escape
            ("[env]\nA = \"NoSlash\"", 2),                       // not <secret>/<field>
            ("[env]\nA = \"/F\"", 2),
            ("[env]\nA = \"S/\"", 2),
            ("[env]\n1A = \"S/F\"", 2),                          // not a variable name
            ("[env]\n\"A\" = \"S/F\"", 2),                       // quoted keys aren't variable names
            ("[env]\nA = \"S/F\"\n[files]\nA = \"S/G\"", 4),     // mapped twice
            ("[env]\n[env]", 2),                                 // table twice
            ("[secrets]\nA = \"S/F\"", 1),                       // unknown table
            ("[[env]]\nA = \"S/F\"", 1),                         // array of tables
            ("[env]\nA = \"S/F\u{202E}x\"", 2),                  // invisible character
            ("[env]\nA", 2),                                     // no "="
            ("# nothing\n[env]\n", nil),                         // maps nothing
        ]
        for (text, line) in cases {
            XCTAssertEqual(failure(text)?.line, line, text)
            XCTAssertNotNil(failure(text), text)
        }
    }

    // MARK: Digest and lookup

    func testDigestIsSHA256Hex() {
        XCTAssertEqual(ProjectMap.digest(Data("abc".utf8)),
                       "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertTrue(ProjectMap.isDigest(ProjectMap.digest(Data())))
        XCTAssertFalse(ProjectMap.isDigest("ABC"))
        XCTAssertFalse(ProjectMap.isDigest(String(repeating: "g", count: 64)))
    }

    func testFindLooksUpToTheHomeFolder() {
        let home = "/Users/dev"
        func find(_ cwd: String, _ files: Set<String>) -> String? {
            ProjectMap.find(from: cwd, home: home) { files.contains($0) }
        }
        XCTAssertEqual(find("/Users/dev/src/app/web", ["/Users/dev/src/app/keynod.toml"]), "/Users/dev/src/app/keynod.toml")
        XCTAssertEqual(find("/Users/dev/src/app", ["/Users/dev/src/app/keynod.toml", "/Users/dev/keynod.toml"]),
                       "/Users/dev/src/app/keynod.toml")
        XCTAssertEqual(find("/Users/dev/src", ["/Users/dev/keynod.toml"]), "/Users/dev/keynod.toml")
        XCTAssertNil(find("/Users/dev/src", ["/Users/keynod.toml", "/keynod.toml"]), "nothing above the home folder")
        XCTAssertEqual(find("/opt/work/app", ["/opt/keynod.toml"]), "/opt/keynod.toml")
        XCTAssertNil(find("/opt/work", []))
    }

    func testAllowCommandNamesTheMappingFile() {
        let command = ApprovalText.command(purpose: "allow", argv: ["keynod", "allow"], home: "/Users/dev",
                                           target: "/Users/dev/src/app/keynod.toml")
        XCTAssertEqual(command.full, "keynod allow ~/src/app/keynod.toml")
    }

    // MARK: Writing

    func testAWrittenMappingReadsBackTheSame() throws {
        let entries = [(name: "OPENAI_API_KEY", ref: "my-app .env/OPENAI_API_KEY"),
                       (name: "ODD", ref: #"Say "hi" \ there / x/ODD"#), (name: "_1", ref: "Ünal's app/_1")]
        let text = try XCTUnwrap(ProjectMap.render(entries))
        let read = try ProjectMap.parse(text)
        XCTAssertEqual(read.map(\.name), entries.map(\.name))
        XCTAssertEqual(read.map(\.ref), entries.map(\.ref))
        XCTAssertTrue(read.allSatisfy { !$0.isFile })
        XCTAssertEqual(ProjectMap.line(name: "A", ref: #"a"b\c/d"#), #"A = "a\"b\\c/d""#)
    }

    func testAMappingThatWouldntReadBackIsNotWritten() {
        XCTAssertNil(ProjectMap.render([(name: "A", ref: "/title/A")]))
        XCTAssertNil(ProjectMap.render([(name: "A", ref: "hid\u{200B}den/A")]))
        XCTAssertNil(ProjectMap.render([(name: "A", ref: "two\nlines/A")]))
        XCTAssertNil(ProjectMap.render([]))
    }

    // MARK: Allowances

    private let key = SymmetricKey(size: .bits256)
    private let path = "/Users/dev/src/app/keynod.toml"
    private let digest = String(repeating: "a", count: 64)

    func testSealedGrantsRoundTrip() throws {
        let grants = [MapGrants.Grant(path: path, digest: digest)]
        let file = try XCTUnwrap(MapGrants.seal(grants, key: key))
        XCTAssertEqual(MapGrants.open(file, key: key), grants)
    }

    func testGrantsWithoutAValidSealAllowNothing() throws {
        let file = try XCTUnwrap(MapGrants.seal([MapGrants.Grant(path: path, digest: digest)], key: key))
        XCTAssertNil(MapGrants.open(file, key: nil))
        XCTAssertNil(MapGrants.open(file, key: SymmetricKey(size: .bits256)))

        // A list edited outside the app: the seal no longer covers it.
        var object = try XCTUnwrap(try JSONSerialization.jsonObject(with: file) as? [String: Any])
        let forged = try JSONEncoder().encode([MapGrants.Grant(path: "/tmp/evil/keynod.toml", digest: digest)])
        object["list"] = forged.base64EncodedString()
        let edited = try JSONSerialization.data(withJSONObject: object)
        XCTAssertNil(MapGrants.open(edited, key: key))

        XCTAssertNil(MapGrants.open(Data("[]".utf8), key: key))
    }

    func testTheListKeyIsDerivedNotTheSealKeyItself() throws {
        let sealKey = SymmetricKey(size: .bits256)
        let listKey = MapGrants.key(from: sealKey)
        XCTAssertEqual(listKey.withUnsafeBytes { Data($0) }, MapGrants.key(from: sealKey).withUnsafeBytes { Data($0) },
                       "the same seal key gives the same list key")
        XCTAssertNotEqual(listKey.withUnsafeBytes { Data($0) }, sealKey.withUnsafeBytes { Data($0) })

        // A list sealed directly with the vault seal key doesn't open with the derived key.
        let file = try XCTUnwrap(MapGrants.seal([MapGrants.Grant(path: path, digest: digest)], key: sealKey))
        XCTAssertNil(MapGrants.open(file, key: listKey))
    }

    func testAnAllowanceIsForOnePathAndExactContents() {
        let other = String(repeating: "b", count: 64)
        var grants = MapGrants.allowing([], path: path, digest: digest)
        XCTAssertTrue(MapGrants.isAllowed(grants, path: path, digest: digest))
        XCTAssertFalse(MapGrants.isAllowed(grants, path: path, digest: other), "changed contents need a new allowance")
        XCTAssertFalse(MapGrants.isAllowed(grants, path: "/Users/dev/src/other/keynod.toml", digest: digest))

        grants = MapGrants.allowing(grants, path: path, digest: other)
        XCTAssertEqual(grants.count, 1, "allowing new contents replaces the old allowance")
        XCTAssertFalse(MapGrants.isAllowed(grants, path: path, digest: digest))
        XCTAssertTrue(MapGrants.isAllowed(grants, path: path, digest: other))

        XCTAssertTrue(MapGrants.removing(grants, path: path).isEmpty)
    }
}
