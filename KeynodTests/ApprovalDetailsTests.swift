import LocalAuthentication
import XCTest

/// What Keynod's own approval window shows.
final class ApprovalDetailsTests: XCTestCase {
    private func details(_ command: [String], exec: String, kind: String = "run", cwd: String = "/Users/dev/acme",
                         items: [String] = ["OpenAI/Key"]) -> ApprovalDetails {
        let argv = ["/Users/dev/.local/bin/keynod", "run", "--env", "K=OpenAI/Key", "--"] + command
        return ApprovalDetails.make(kind: kind, argv: argv,
                                    command: ApprovalText.command(purpose: kind, argv: argv, home: "/Users/dev", exec: exec),
                                    exec: exec, cwd: cwd, who: "claude \u{2190} zsh", folder: "~/acme", items: items)
    }

    /// The issue's five commands: none fits the Touch ID text with a normal folder, all show whole here.
    func testCommandsThatDoNotFitTheTouchIDTextShowWhole() {
        let commands: [([String], String)] = [
            (["curl", "-X", "POST", "https://api.example.com/v1/messages", "-H", "Authorization: Bearer $TOKEN", "-H",
              "Content-Type: application/json", "-d", #"{"model":"small","messages":[{"role":"user","content":"hello"}]}"#], "/usr/bin/curl"),
            (["psql", "-c", "select id, email, created_at from users where created_at > now() - interval '7 days' and plan = 'pro' "
              + "order by created_at desc limit 20"], "/opt/homebrew/bin/psql"),
            (["gh", "pr", "create", "--title", "Add retries to the webhook worker", "--body",
              "Retries failed deliveries three times with a growing delay, and logs the last error so support can find it."], "/opt/homebrew/bin/gh"),
            (["python3", "-c", "import os, json\nkey = os.environ['K']\nprint(json.dumps({'length': len(key), 'ok': key.startswith('x')}))\n"
              + "print('a third line that makes this longer than the dialog')"], "/usr/bin/python3"),
            (["npm", "run", "deploy", "--"] + (1...20).map { "--flag-number-\($0)=value" }, "/opt/homebrew/bin/npm"),
        ]
        for (command, exec) in commands {
            let argv = ["keynod", "run", "--env", "K=OpenAI/Key", "--"] + command
            let text = ApprovalText.command(purpose: "run", argv: argv, home: "/Users/dev", exec: exec)
            XCTAssertFalse(ApprovalText.commandFits(command: text, who: "claude \u{2190} zsh", cwd: "~/Developer/acme/api",
                                                    verb: "read", fields: ["OpenAI/Key"]), command[0])
            let shown = details(command, exec: exec)
            XCTAssertTrue(shown.fits)
            XCTAssertTrue(shown.command.hasPrefix(exec + " "))
            // Line breaks aside, it is exactly what the Touch ID text would have shown uncut.
            XCTAssertEqual("keynod run -- " + shown.command.replacingOccurrences(of: "\u{21B5}\n", with: "\\n"), text.full)
        }
    }

    func testALineBreakInAnArgumentStartsANewLineAndSaysSo() {
        XCTAssertEqual(details(["sh", "-c", "make a\nmake b"], exec: "/bin/sh").command, "/bin/sh -c 'make a\u{21B5}\nmake b'")
        XCTAssertEqual(details(["sh", "-c", #"echo a\nb"#], exec: "/bin/sh").command, #"/bin/sh -c 'echo a\nb'"#)
    }

    func testNamesEveryKey() {
        let keys = (1...30).map { "acme .env/VARIABLE_\($0)" }
        let shown = details(["npm", "start"], exec: "/opt/homebrew/bin/npm", items: keys)
        XCTAssertEqual(shown.title, "Run this command with 30 keys?")
        XCTAssertEqual(shown.items, keys)
        XCTAssertEqual(details(["npm", "start"], exec: "/opt/homebrew/bin/npm").title, "Run this command with this key?")
    }

    func testTooMuchToReadIsNotShown() {
        XCTAssertFalse(details(["echo", String(repeating: "x", count: ApprovalDetails.commandLimit)], exec: "/bin/echo").fits)
        XCTAssertFalse(details(["env"], exec: "/usr/bin/env", items: (0...ApprovalDetails.itemLimit).map { "s/\($0)" }).fits)
    }

    func testTooManyLinesAreNotShown() {
        func script(_ breaks: Int) -> [String] { ["sh", "-c", String(repeating: "\n", count: breaks) + "make"] }
        XCTAssertTrue(details(script(ApprovalDetails.lineLimit - 1), exec: "/bin/sh").fits)
        XCTAssertFalse(details(script(ApprovalDetails.lineLimit), exec: "/bin/sh").fits)
    }

    func testARefusalSaysWhatToDo() {
        let file = ApprovalDetails.refusal(names: 201, importing: true)
        XCTAssertTrue(file.contains("201 names") && file.contains("split the file"), file)
        XCTAssertTrue(ApprovalDetails.refusal(names: 201).contains("several commands"))
        XCTAssertTrue(ApprovalDetails.refusal(names: 200, importing: true).contains("too long"), "200 names are shown")
    }

    func testAnInterruptedTouchIDCanBeTriedAgain() {
        XCTAssertEqual(TouchIDEnd(LAError(.systemCancel)), .interrupted)
        XCTAssertEqual(TouchIDEnd(LAError(.appCancel)), .interrupted)
        XCTAssertEqual(TouchIDEnd(LAError(.authenticationFailed)), .notRecognised)
        XCTAssertTrue(TouchIDEnd(LAError(.systemCancel)).canRetry)
        XCTAssertFalse(TouchIDEnd(LAError(.notInteractive)).canRetry)
        XCTAssertFalse(TouchIDEnd(nil).canRetry)
    }

    // MARK: Show File

    private func scripts(_ command: [String], exec: String) -> [String] { details(command, exec: exec).scripts }

    func testFindsTheScriptACommandRuns() {
        XCTAssertEqual(scripts(["./deploy.sh", "prod"], exec: "/Users/dev/acme/deploy.sh"), ["/Users/dev/acme/deploy.sh"])
        XCTAssertEqual(scripts(["bash", "-x", "scripts/ci.sh"], exec: "/bin/bash"), ["/Users/dev/acme/scripts/ci.sh"])
        XCTAssertEqual(scripts(["python3.12", "../tools/a.py", "b.py"], exec: "/usr/bin/python3.12"), ["/Users/dev/tools/a.py"])
        XCTAssertEqual(scripts(["node", "/srv/x.js"], exec: "/usr/bin/node"), ["/srv/x.js"])
        XCTAssertEqual(scripts(["bun", "run", "x.ts"], exec: "/opt/homebrew/bin/bun"), ["/Users/dev/acme/x.ts"])
    }

    func testNoScriptWhenTheProgramTextIsAnArgument() {
        XCTAssertEqual(scripts(["sh", "-c", "make deploy"], exec: "/bin/sh"), [])
        XCTAssertEqual(scripts(["python3", "-m", "pytest"], exec: "/usr/bin/python3"), [])
        XCTAssertEqual(scripts(["node", "-e", "1"], exec: "/usr/bin/node"), [])
        XCTAssertEqual(scripts(["npm", "test"], exec: "/opt/homebrew/bin/npm"), [])
    }

    func testNoScriptWhenAnOptionMayTakeTheNextArgument() {
        XCTAssertEqual(scripts(["node", "--require", "./x.js", "app.js"], exec: "/usr/bin/node"), [])
        XCTAssertEqual(scripts(["python3", "-W", "ignore", "app.py"], exec: "/usr/bin/python3"), [])
        XCTAssertEqual(scripts(["bash", "-o", "pipefail", "ci.sh"], exec: "/bin/bash"), [])
        XCTAssertEqual(scripts(["bash", "-ec", "make", "ci.sh"], exec: "/bin/bash"), [])
        XCTAssertEqual(scripts(["node", "--eval=1", "app.js"], exec: "/usr/bin/node"), [])
        // These stand alone, so the script is the next argument.
        XCTAssertEqual(scripts(["node", "--require=./x.js", "app.js"], exec: "/usr/bin/node"), ["/Users/dev/acme/app.js"])
        XCTAssertEqual(scripts(["bash", "-eux", "ci.sh"], exec: "/bin/bash"), ["/Users/dev/acme/ci.sh"])
        XCTAssertEqual(scripts(["bash", "run", "ci.sh"], exec: "/bin/bash"), ["/Users/dev/acme/run"])
    }

    func testOnlyARegularFileIsRead() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("keynod-script-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("a.sh"), pipe = folder.appendingPathComponent("pipe")
        try Data("make\n".utf8).write(to: file)
        XCTAssertEqual(ApprovalDetails.readScript(file.path), Data("make\n".utf8))
        try Data().write(to: file)
        XCTAssertEqual(ApprovalDetails.readScript(file.path), Data(), "empty isn't unreadable")
        XCTAssertEqual(mkfifo(pipe.path, 0o600), 0)
        XCTAssertNil(ApprovalDetails.readScript(pipe.path), "and doesn't wait for a writer")
        XCTAssertNil(ApprovalDetails.readScript(folder.path))
    }

    func testAScriptShowsWhatWouldNotShow() {
        let text = "#!/bin/sh\r\necho a\u{202E}b\u{200B}\n\tdone\n"
        XCTAssertEqual(ApprovalDetails.scriptLines(Data(text.utf8)),
                       ["#!/bin/sh", "echo a\u{27E8}U+202E\u{27E9}b\u{27E8}U+200B\u{27E9}", "\tdone", ""])
        XCTAssertNil(ApprovalDetails.scriptLines(Data([0xCF, 0xFA, 0xED, 0xFE, 0x00])), "a program")
        XCTAssertEqual(ApprovalDetails.scriptLines(Data("a\u{E9}".utf8).dropLast()), ["a"], "cut inside a character")
    }

    // MARK: The iPhone's copy

    func testTheIPhoneGetsALongCommandWholeAndRedacted() {
        let long = "keynod run -- /usr/bin/curl " + (1...30).map { "--header-\($0)" }.joined(separator: " ")
        let command = CommandText(lead: long + " hunter2", program: nil, arguments: "")
        let redact: (String) -> String = { $0.replacingOccurrences(of: "hunter2", with: "<redacted>") }
        XCTAssertEqual(ApprovalText.phoneCommand(command, whole: true, redact: redact), long + " <redacted>")
        XCTAssertLessThanOrEqual(ApprovalText.phoneCommand(command, redact: redact).count, ApprovalText.phoneCommandLimit)
        let summary = "new secret " + String(repeating: "x", count: 500)
        XCTAssertEqual(ApprovalText.phoneSummary(summary, whole: true, redact: redact), summary)
        XCTAssertEqual(ApprovalText.phoneSummary(summary, redact: redact).count, 400)
    }
}
