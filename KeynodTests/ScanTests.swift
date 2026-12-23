import XCTest

/// `keynod scan`: every kind Key Catcher knows is found in a file, with its line, and no value
/// ever gets into what is printed. Fixtures are fake and assembled from pieces.
private func key(_ parts: String...) -> String { parts.joined() }

final class ScanTests: XCTestCase {
    private var dir: String!
    private let samples = KeyCatcherTests.aiSamples + KeyCatcherTests.cloudSamples

    override func setUpWithError() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("keynod-scan-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        dir = folder.path
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(atPath: dir)
    }

    @discardableResult
    private func write(_ name: String, _ text: String) throws -> String {
        let path = dir + "/" + name
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: URL(fileURLWithPath: path))
        return path
    }

    private func scan(_ text: String, isDotEnv: Bool = false) -> [Scan.Hit] {
        Scan.scan(Data(text.utf8), isDotEnv: isDotEnv).hits
    }

    private func result(limit: Int = Scan.maxFiles, maxSize: Int = Scan.maxSize) -> Scan.Result {
        var skipped = Scan.Skipped()
        let files = Scan.files(under: dir, skipped: &skipped, limit: limit)
        let reports = Scan.reports(files, maxSize: maxSize, skipped: &skipped)
        return Scan.Result(reports: reports, files: files.count, skipped: skipped)
    }

    // MARK: One file

    func testEveryKindIsFoundWithItsLine() {
        for (token, kind) in samples {
            XCTAssertEqual(scan("# settings\n\nexport A_KEY=\(token)\n"), [Scan.Hit(line: 3, kind: kind)], kind)
            XCTAssertEqual(scan("{\"env\": {\"A\": \"\(token)\"}}"), [Scan.Hit(line: 1, kind: kind)], "\(kind) in JSON")
            XCTAssertEqual(scan("output:\\n\(token)\\nnext"), [Scan.Hit(line: 1, kind: kind)], "\(kind) after a written line break")
        }
        XCTAssertEqual(Set(samples.map(\.1)), Set(KeyCatcher.rules.map(\.kind)), "add a sample for every rule")
    }

    func testAPrivateKeyIsReportedAtItsHeader() {
        let pem = [key("-----BEGIN ", "RSA PRIVATE KEY-----"), "MIGHAgEAMBMGByqGSM49AgEG", key("-----END ", "RSA PRIVATE KEY-----")]
        XCTAssertEqual(scan("a\n" + pem.joined(separator: "\n")), [Scan.Hit(line: 2, kind: "Private Key")])
        XCTAssertEqual(scan("SIGNING_CERTIFICATE_KEY=" + pem.joined(separator: "\\n")), [Scan.Hit(line: 1, kind: "Private Key")])
        XCTAssertEqual(scan(key("-----BEGIN ", "PUBLIC KEY-----") + "\n-----BEGIN"), [])
    }

    func testAKeyIsCountedOnceAndListedWhereverItIs() {
        let token = samples[0].0
        let (hits, keys) = Scan.scan(Data("A=\(token)\nB=\(token)\nC=\(samples[1].0)\n".utf8))
        XCTAssertEqual(hits.map(\.line), [1, 2, 3])
        XCTAssertEqual(keys, 2)
    }

    func testOrdinaryTextAndPlaceholdersAreNotKeys() {
        XCTAssertEqual(scan("let applicationDidFinishLaunching = \"sk-this-is-just-a-long-slug\"\n"), [])
        XCTAssertEqual(scan("OPENAI_API_KEY=" + key("sk-", "ant-", String(repeating: "x", count: 40))), [])
        XCTAssertEqual(scan(""), [])
    }

    func testLiteralPrefixIsOnlyWhatAMatchMustContain() {
        XCTAssertEqual(Scan.literalPrefix(of: "(?<![A-Za-z0-9_-])sk-ant-[a-z]{20,}"), "sk-ant-")
        XCTAssertEqual(Scan.literalPrefix(of: #"(?<![a-z.])dp\.st\.[a-z]+"#), "dp.st.")
        XCTAssertEqual(Scan.literalPrefix(of: "abcd?ef"), "abc")
        XCTAssertNil(Scan.literalPrefix(of: "abc|def"))
        XCTAssertNil(Scan.literalPrefix(of: "(?:sk|rk)_live_[a-z]+"))
        XCTAssertNil(Scan.literalPrefix(of: "[0-9]{8}:AA"))
    }

    // MARK: .env files

    func testDotEnvNamesThatSaySecret() {
        let secret = key("q7Zp", "2mXv", "9LtR")
        let text = """
        PORT=3000
        SESSION_SECRET=\(secret)
        NEXT_PUBLIC_MAP_KEY=\(secret)
        API_KEY=your-api-key-here
        ADMIN_PASSWORD="$PASSWORD"
        MONKEY=\(secret)
        # OLD_TOKEN=\(secret)
        DATABASE_URL=postgres://app:\(secret)@db.example.com/app
        LOCAL_DATABASE_URL=postgres://postgres:postgres@localhost/app
        """
        XCTAssertEqual(scan(text, isDotEnv: true), [Scan.Hit(line: 2, kind: "SESSION_SECRET"), Scan.Hit(line: 8, kind: "DATABASE_URL")])
        XCTAssertEqual(scan(text), [], "only in .env files")
    }

    func testWindowsLineEndings() {
        let secret = key("q7Zp", "2mXv", "9LtR")
        XCTAssertEqual(scan("PORT=3000\r\n\r\nSESSION_SECRET=\(secret)\r\nA=\(samples[0].0)\r\n", isDotEnv: true),
                       [Scan.Hit(line: 3, kind: "SESSION_SECRET"), Scan.Hit(line: 4, kind: samples[0].1)])
    }

    func testWhichFilesAreDotEnv() {
        for name in [".env", ".env.local", ".env.production", "prod.env"] { XCTAssertTrue(Scan.isDotEnv(name), name) }
        for name in [".env.example", ".env.local.example", ".env.sample", "example.env.template", "environment", ".envrc"] {
            XCTAssertFalse(Scan.isDotEnv(name), name)
        }
    }

    // MARK: Folders

    func testAFolderIsWalkedWithoutLinksPackagesBinariesOrLargeFiles() throws {
        let token = samples[0].0
        try write("app/.env", "A=\(token)\n")
        try write("app/node_modules/pkg/index.js", token)
        try write("app/.git/config", token)
        try write("app/image.png", "\u{0}\(token)")
        try write("app/big.log", token + String(repeating: "\n", count: 500))
        try write("elsewhere", token)
        try FileManager.default.createSymbolicLink(atPath: dir + "/app/link", withDestinationPath: dir + "/elsewhere")
        dir += "/app"
        defer { dir = (dir as NSString).deletingLastPathComponent }

        let found = result(maxSize: 400)
        XCTAssertEqual(found.reports.map(\.path), [dir + "/.env"])
        XCTAssertEqual(found.skipped, Scan.Skipped(binary: 1, large: 1, unreadable: 0, folders: ["node_modules", ".git"], stopped: false))
        XCTAssertTrue(result(limit: 1).skipped.stopped)
    }

    func testAScanThatMissedSomethingIsNotClean() throws {
        let pipe = dir + "/pipe"
        XCTAssertEqual(mkfifo(pipe, 0o600), 0)
        var skipped = Scan.Skipped()
        XCTAssertEqual(Scan.files(under: pipe, skipped: &skipped), [])
        let named = Scan.Result(reports: [], files: 0, skipped: skipped)
        XCTAssertEqual(named.exitStatus, 2, "a pipe asked for by name")
        XCTAssertTrue(Scan.text(named, home: dir).contains("incomplete"))

        try write("a.txt", "hello\n")
        XCTAssertEqual(result().exitStatus, 0, "a pipe in a folder holds nothing")
        let image = try write("image.png", "\u{0}")
        XCTAssertEqual(result().exitStatus, 0)
        skipped = Scan.Skipped()
        XCTAssertEqual(Scan.reports([image], named: [image], skipped: &skipped), [])
        XCTAssertEqual(skipped, Scan.Skipped(unreadable: 1))

        XCTAssertEqual(result(limit: 1).exitStatus, 2)
        try write("big.log", String(repeating: "\n", count: 500))
        XCTAssertEqual(result(maxSize: 400).exitStatus, 2)
        try write("key.txt", samples[0].0)
        let found = result(maxSize: 400)
        XCTAssertEqual(found.exitStatus, 1)
        XCTAssertTrue(Scan.text(found, home: dir).contains("incomplete"))
    }

    func testFoldersThatHoldTheHomeFolder() {
        for folder in ["/", "/Users", "/Users/dev"] { XCTAssertTrue(Scan.holdsHome(folder, home: "/Users/dev"), folder) }
        for folder in ["/Users/dev/app", "/Users/de", "/tmp"] { XCTAssertFalse(Scan.holdsHome(folder, home: "/Users/dev"), folder) }
    }

    // MARK: What is printed

    func testNoValueIsEverPrinted() throws {
        for (i, sample) in samples.enumerated() { try write("src/file\(i).txt", "x\nexport KEY=\(sample.0)\n") }
        try write(".env", "SESSION_SECRET=" + key("q7Zp", "2mXv", "9LtR") + "\n")
        var found = result()
        found.transcripts = (3, [found.reports[1]])
        XCTAssertEqual(found.reports.count, samples.count + 1)
        for output in [Scan.text(found, home: dir), Scan.json(found), "\(found)"] {
            for (token, kind) in samples {
                XCTAssertFalse(output.contains(token), kind)
                XCTAssertFalse(output.contains(token.suffix(12)), "\(kind): not even a part")
            }
            XCTAssertFalse(output.contains("2mXv"))
        }
        let text = Scan.text(found, home: dir)
        XCTAssertTrue(text.contains("~/.env"))
        XCTAssertTrue(text.contains("SESSION_SECRET (line 1)"))
        XCTAssertTrue(text.contains("in 1 of 3 files"))
        XCTAssertTrue(text.contains("keynod import "))
        XCTAssertTrue(text.contains("Nothing was changed or sent anywhere."))
    }

    func testCleanResult() throws {
        try write("a.txt", "hello\n")
        let clean = result()
        XCTAssertTrue(clean.isClean)
        XCTAssertEqual(Scan.text(clean, home: dir), "No keys found in 1 file. Nothing was changed or sent anywhere.")
        XCTAssertTrue(Scan.json(clean).contains("\"found\""))
    }

    func testAFileNameCannotDrawOnTheTerminal() throws {
        try write("bad\u{1B}[2Jname", samples[0].0)
        XCTAssertFalse(Scan.text(result(), home: dir).contains("\u{1B}"))
        try write("dir\u{1B}[2J/.env", "A=\(samples[0].0)\n")
        let text = Scan.text(result(), home: dir)
        XCTAssertFalse(text.contains("\u{1B}"), "nor in the command to move it")
        XCTAssertTrue(text.contains("keynod import"))
    }

    func testAKeyInAFileNameIsNotPrinted() throws {
        let token = samples[0].0
        try write("\(token)/.env", "A=\(token)\n")
        for output in [Scan.text(result(), home: dir), Scan.json(result())] { XCTAssertFalse(output.contains(token)) }
    }

    func testAdviceFitsThePlace() {
        let home = "/Users/dev"
        XCTAssertEqual(Scan.place(of: home + "/.zshrc", home: home), .profile)
        XCTAssertEqual(Scan.place(of: home + "/.claude/settings.json", home: home), .agent)
        XCTAssertEqual(Scan.place(of: home + "/app/.claude/settings.local.json", home: home), .agent)
        XCTAssertEqual(Scan.place(of: home + "/.claude/projects/x/1.jsonl", home: home), .transcripts)
        XCTAssertEqual(Scan.place(of: home + "/app/main.py", home: home), .project)
    }

    func testAMegabyteOfCodeIsQuick() {
        let code = String(repeating: "    func applicationDidFinishLaunching(_ notification: Notification) { window.makeKeyAndOrderFront(nil) }\n", count: 20_000)
        let start = Date()
        XCTAssertEqual(scan(code + "K=\(samples[0].0)\n"), [Scan.Hit(line: 20_001, kind: samples[0].1)])
        XCTAssertLessThan(Date().timeIntervalSince(start), 10, "about 2 MB, in a debug build")
    }
}
