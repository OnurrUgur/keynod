import XCTest

/// Fixtures are fake, and assembled from pieces at run time so no literal in
/// this file looks like a live credential to a secret scanner.
private func key(_ parts: String...) -> String { parts.joined() }

/// Stands in for the app: records what the server asks for.
private final class FakeBackend: MCPBackend {
    var secretList: [MCPSecret] = []
    var mappingResult: MCPMapping?
    var mappingAsked: [String?] = []
    var requests: [SecretRequest] = []
    var requestOutcome = SecretRequest.Outcome.stored
    var runs: [MCPRunRequest] = []
    var runResult = MCPRunResult(exitCode: 0, stdout: "", stderr: "")
    /// Called inside `run` (to block until cancelled, for example).
    var whileRunning: ((MCPCancel) -> Void)?
    private let lock = NSLock()

    func secrets() throws -> [MCPSecret] { secretList }

    func request(_ request: SecretRequest, cancel: MCPCancel) throws -> SecretRequest.Outcome {
        requests.append(request)
        return requestOutcome
    }

    func mapping(in directory: String?) throws -> MCPMapping? {
        mappingAsked.append(directory)
        return mappingResult
    }

    func run(_ request: MCPRunRequest, cancel: MCPCancel) throws -> MCPRunResult {
        lock.lock()
        runs.append(request)
        lock.unlock()
        whileRunning?(cancel)
        var result = runResult
        result.cancelled = cancel.isCancelled
        return result
    }
}

final class MCPServerTests: XCTestCase {
    private var backend: FakeBackend!
    private var server: MCPServer!

    override func setUp() {
        super.setUp()
        backend = FakeBackend()
        server = MCPServer(backend: backend, version: "9.9.9")
    }

    private func send(_ json: String) -> [String: Any]? {
        let message = try! JSONSerialization.jsonObject(with: Data(json.utf8))
        return server.respond(to: message)
    }

    /// The text and isError of a tools/call answer.
    private func call(_ tool: String, _ arguments: [String: Any] = [:], id: Int = 1) -> (text: String, isError: Bool) {
        let request: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": "tools/call",
                                      "params": ["name": tool, "arguments": arguments] as [String: Any]]
        // Through JSON, as the client sends it.
        let data = try! JSONSerialization.data(withJSONObject: request)
        let answer = server.respond(to: try! JSONSerialization.jsonObject(with: data))
        let result = answer?["result"] as? [String: Any]
        let content = result?["content"] as? [[String: Any]]
        return (content?.first?["text"] as? String ?? "", result?["isError"] as? Bool ?? false)
    }

    // MARK: Protocol

    func testInitializeAnswersTheVersionAskedForWhenSupported() {
        let answer = send(#"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"test","version":"1"}}}"#)
        let result = answer?["result"] as? [String: Any]
        XCTAssertEqual(answer?["id"] as? Int, 0)
        XCTAssertEqual(result?["protocolVersion"] as? String, "2025-06-18")
        XCTAssertNotNil((result?["capabilities"] as? [String: Any])?["tools"])
        XCTAssertEqual((result?["serverInfo"] as? [String: Any])?["name"] as? String, "keynod")
        XCTAssertEqual((result?["serverInfo"] as? [String: Any])?["version"] as? String, "9.9.9")

        let other = send(#"{"jsonrpc":"2.0","id":"a","method":"initialize","params":{"protocolVersion":"1999-01-01"}}"#)
        XCTAssertEqual(other?["id"] as? String, "a")
        XCTAssertEqual((other?["result"] as? [String: Any])?["protocolVersion"] as? String, MCPServer.protocolVersions[0])
    }

    func testNotificationsAndResponsesGetNoAnswer() {
        XCTAssertNil(send(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#))
        XCTAssertNil(send(#"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":3}}"#))
        XCTAssertNil(send(#"{"jsonrpc":"2.0","id":5,"result":{}}"#))
    }

    func testUnknownMethodsAndBatchesAreErrors() {
        let unknown = send(#"{"jsonrpc":"2.0","id":2,"method":"resources/read","params":{}}"#)
        XCTAssertEqual((unknown?["error"] as? [String: Any])?["code"] as? Int, -32601)
        let batch = send(#"[{"jsonrpc":"2.0","id":2,"method":"ping"}]"#)
        XCTAssertEqual((batch?["error"] as? [String: Any])?["code"] as? Int, -32600)
        XCTAssertNotNil(send(#"{"jsonrpc":"2.0","id":9,"method":"ping"}"#)?["result"])
    }

    func testToolsAreOnlyTheFourThatReturnNoValue() {
        let answer = send(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#)
        let tools = (answer?["result"] as? [String: Any])?["tools"] as? [[String: Any]] ?? []
        XCTAssertEqual(Set(tools.compactMap { $0["name"] as? String }), ["list_secrets", "request_secret", "run_with_secrets", "mapping_status"])
        let run = tools.first { $0["name"] as? String == "run_with_secrets" }
        let schema = run?["inputSchema"] as? [String: Any]
        XCTAssertEqual(schema?["required"] as? [String], ["command"])
        XCTAssertEqual(schema?["additionalProperties"] as? Bool, false)
        // Every tool definition survives JSON as the client gets it.
        XCTAssertNoThrow(try JSONSerialization.data(withJSONObject: tools))
    }

    func testUnknownToolIsAnError() {
        let answer = send(#"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"get_secret","arguments":{}}}"#)
        XCTAssertEqual((answer?["error"] as? [String: Any])?["code"] as? Int, -32602)
    }

    // MARK: request_secret

    func testRequestPassesOnWhatIsAskedForAndHowItEnded() {
        let answer = call("request_secret", ["title": "Resend", "reason": "send the welcome email"])
        XCTAssertEqual(answer.text, "stored \"Resend/Key\"")
        XCTAssertFalse(answer.isError)
        XCTAssertEqual(backend.requests.map(\.reference), ["Resend/Key"])
        XCTAssertEqual(backend.requests.first?.reason, "send the welcome email")

        backend.requestOutcome = .declined
        XCTAssertEqual(call("request_secret", ["title": "Resend", "field": "API Key"]).text, "declined")
        backend.requestOutcome = .timedOut
        XCTAssertEqual(call("request_secret", ["title": "Resend"]).text, "timed out")
    }

    func testRequestRefusesBadArgumentsWithoutAsking() {
        for arguments: [String: Any] in [[:], ["title": ""], ["title": 3], ["title": "a/b"], ["title": "Resend", "field": ""],
                                         ["title": "Resend", "value": "x"]] {
            XCTAssertTrue(call("request_secret", arguments).isError, "\(arguments)")
        }
        XCTAssertTrue(backend.requests.isEmpty)
    }

    // MARK: list_secrets

    func testListSecretsGivesNamesAndReferencesOnly() {
        let pasted = key("sk-", "proj-", "1234567890abcdef1234567890")
        backend.secretList = [
            MCPSecret(id: "3F2A9C1E-0000-0000-0000-000000000001", title: "OpenAI",
                      details: "Team key, rotated monthly. Old one: \(pasted)", tags: ["ai"],
                      fields: [MCPSecret.Field(label: "Key", concealed: true, filename: nil),
                               MCPSecret.Field(label: "Organization", concealed: false, filename: nil)]),
            MCPSecret(id: "3F2A9C1E-0000-0000-0000-000000000002", title: "App Store Connect", details: "", tags: [],
                      fields: [MCPSecret.Field(label: "Private Key", concealed: true, filename: "AuthKey.p8")]),
        ]
        let answer = call("list_secrets")
        XCTAssertFalse(answer.isError)
        let listed = (try? JSONSerialization.jsonObject(with: Data(answer.text.utf8))) as? [String: Any]
        let secrets = listed?["secrets"] as? [[String: Any]] ?? []
        XCTAssertEqual(secrets.compactMap { $0["title"] as? String }, ["OpenAI", "App Store Connect"])
        XCTAssertEqual(secrets.first?["id"] as? String, "3F2A9C1E-0000-0000-0000-000000000001")
        let fields = secrets.flatMap { $0["fields"] as? [[String: Any]] ?? [] }
        XCTAssertEqual(fields.compactMap { $0["reference"] as? String },
                       ["OpenAI/Key", "OpenAI/Organization", "App Store Connect/Private Key"])
        XCTAssertEqual(fields.compactMap { $0["concealed"] as? Bool }, [true, false, true])
        XCTAssertEqual(fields.last?["file"] as? String, "AuthKey.p8")
        // Nothing in a field but its name, whether it is concealed, its file name and its reference.
        XCTAssertTrue(fields.allSatisfy { Set($0.keys).isSubset(of: ["label", "concealed", "file", "reference"]) })
        // A key pasted into a description is replaced before it is listed.
        XCTAssertFalse(answer.text.contains(pasted))
        XCTAssertTrue(answer.text.contains("redacted"))
    }

    func testListSecretsFiltersByEveryWord() {
        backend.secretList = [
            MCPSecret(id: "1", title: "OpenAI", details: "", tags: ["ai"],
                      fields: [MCPSecret.Field(label: "Key", concealed: true, filename: nil)]),
            MCPSecret(id: "2", title: "Stripe", details: "payments", tags: ["billing"],
                      fields: [MCPSecret.Field(label: "Secret Key", concealed: true, filename: nil)]),
        ]
        XCTAssertTrue(call("list_secrets", ["query": "stripe key"]).text.contains("Stripe"))
        XCTAssertFalse(call("list_secrets", ["query": "stripe key"]).text.contains("OpenAI"))
        XCTAssertTrue(call("list_secrets", ["query": "#ai"]).text.contains("OpenAI"))
        XCTAssertEqual(call("list_secrets", ["query": "nothing-like-this"]).text, "No secret matches.")
        XCTAssertTrue(call("list_secrets", ["query": 5]).isError)
    }

    func testSearchDoesNotSeeARedactedKey() {
        let pasted = key("sk-", "proj-", "1234567890abcdef1234567890")
        backend.secretList = [MCPSecret(id: "1", title: "Notes", details: "old \(pasted)", tags: [], fields: [])]
        // Otherwise the query could be used to guess a key one character at a time.
        XCTAssertEqual(call("list_secrets", ["query": String(pasted.prefix(12))]).text, "No secret matches.")
    }

    // MARK: run_with_secrets

    func testRunBuildsAKeynodRunCommandLine() {
        backend.runResult = MCPRunResult(exitCode: 0, stdout: "ok <concealed>\n", stderr: "")
        let answer = call("run_with_secrets", [
            "command": ["npm", "test", "--", "--watch=false"],
            "env": ["OPENAI_API_KEY": "OpenAI/Key", "A_FIRST": "Other/Token"],
            "files": ["ASC_KEY_PATH": "App Store Connect/Private Key"],
            "cwd": "packages/api",
            "timeout_seconds": 90,
        ])
        XCTAssertFalse(answer.isError)
        XCTAssertEqual(backend.runs.first?.arguments, [
            "run", "--env", "A_FIRST=Other/Token", "--env", "OPENAI_API_KEY=OpenAI/Key",
            "--file", "ASC_KEY_PATH=App Store Connect/Private Key", "--", "npm", "test", "--", "--watch=false",
        ])
        XCTAssertEqual(backend.runs.first?.command, ["npm", "test", "--", "--watch=false"])
        XCTAssertEqual(backend.runs.first?.directory, "packages/api")
        XCTAssertEqual(backend.runs.first?.timeout, 90)
        XCTAssertTrue(answer.text.hasPrefix("exit code: 0\nstdout:\nok <concealed>"))
    }

    func testRunWithoutVariablesUsesTheProjectMapping() {
        _ = call("run_with_secrets", ["command": ["make", "deploy"]])
        XCTAssertEqual(backend.runs.first?.arguments, ["run", "--", "make", "deploy"])
        XCTAssertEqual(backend.runs.first?.directory, nil)
        XCTAssertEqual(backend.runs.first?.timeout, MCPServer.defaultTimeout)
    }

    func testRunTimeoutIsKeptInRange() {
        _ = call("run_with_secrets", ["command": ["true"], "timeout_seconds": 999_999])
        _ = call("run_with_secrets", ["command": ["true"], "timeout_seconds": 0])
        _ = call("run_with_secrets", ["command": ["true"], "timeout_seconds": 1])
        XCTAssertEqual(backend.runs.map(\.timeout), [MCPServer.maxTimeout, 1, 1])
        XCTAssertTrue(call("run_with_secrets", ["command": ["true"], "timeout_seconds": "soon"]).isError)
        // JSON true is not one second.
        XCTAssertTrue(call("run_with_secrets", ["command": ["true"], "timeout_seconds": true]).isError)
        XCTAssertEqual(backend.runs.count, 3)
    }

    func testRunRefusesBadArgumentsWithoutRunningAnything() {
        let bad: [[String: Any]] = [
            [:],
            ["command": []],
            ["command": [""]],
            ["command": "npm test"],
            ["command": ["printenv"], "env": ["1ABC": "OpenAI/Key"]],
            ["command": ["printenv"], "env": ["KEY": "OpenAI"]],
            ["command": ["printenv"], "env": ["KEY": "/Key"]],
            ["command": ["printenv"], "env": ["KEY": "Open\u{200B}AI/Key"]],
            // The reference is passed on as written, so it must check as written: no spaces around it.
            ["command": ["printenv"], "env": ["KEY": "OpenAI/Key\t"]],
            ["command": ["printenv"], "env": ["KEY": " OpenAI/Key"]],
            ["command": ["printenv"], "env": ["KEY": 5]],
            ["command": ["printenv"], "env": ["KEY": "OpenAI/Key"], "files": ["KEY": "OpenAI/Key"]],
            ["command": ["printenv"], "cwd": ""],
            ["command": ["printenv"], "cwd": 3],
        ]
        for arguments in bad {
            XCTAssertTrue(call("run_with_secrets", arguments).isError, "\(arguments)")
        }
        XCTAssertTrue(backend.runs.isEmpty)
    }

    func testRunNeverStartsKeynodItself() {
        for program in ["keynod", "/Users/dev/.local/bin/keynod", "KEYNOD", "keynod-dev"] {
            let answer = call("run_with_secrets", ["command": [program, "get", "OpenAI/Key", "--reveal"]])
            XCTAssertTrue(answer.isError, program)
            XCTAssertTrue(answer.text.contains("doesn't run keynod"), program)
        }
        XCTAssertTrue(backend.runs.isEmpty)
    }

    func testRunReportsTheExitCodeAndMarksFailures() {
        backend.runResult = MCPRunResult(exitCode: 2, stdout: "", stderr: "keynod: denied\n")
        let answer = call("run_with_secrets", ["command": ["deploy"]])
        XCTAssertTrue(answer.isError)
        XCTAssertTrue(answer.text.contains("exit code: 2"))
        XCTAssertTrue(answer.text.contains("stdout:\n(empty)"))
        XCTAssertTrue(answer.text.contains("keynod: denied"))

        backend.runResult = MCPRunResult(exitCode: 143, stdout: "", stderr: "", timedOut: true)
        let late = call("run_with_secrets", ["command": ["deploy"], "timeout_seconds": 30])
        XCTAssertTrue(late.isError)
        XCTAssertTrue(late.text.contains("no result within 30 seconds"))
    }

    func testRunOutputHasRecognisedKeysReplaced() {
        let leaked = key("gh", "p_", "1234567890abcdefghijklmnopqrstuvwxyz")
        backend.runResult = MCPRunResult(exitCode: 0, stdout: "token=\(leaked)\n", stderr: "")
        let answer = call("run_with_secrets", ["command": ["deploy"]])
        XCTAssertFalse(answer.text.contains(leaked))
        XCTAssertTrue(answer.text.contains("redacted GitHub Token"))
    }

    // MARK: mapping_status

    func testMappingStatusSaysWhetherItIsAllowed() {
        XCTAssertTrue(call("mapping_status").text.hasPrefix("No keynod.toml"))

        backend.mappingResult = MCPMapping(path: "/Users/dev/app/keynod.toml",
                                           entries: [MCPMapping.Entry(name: "OPENAI_API_KEY", ref: "OpenAI/Key", isFile: false),
                                                     MCPMapping.Entry(name: "ASC_KEY", ref: "ASC/Private Key", isFile: true)],
                                           allowed: false)
        let refused = call("mapping_status", ["directory": "/Users/dev/app/src"])
        XCTAssertFalse(refused.isError)
        XCTAssertTrue(refused.text.contains("allowed: no"))
        XCTAssertTrue(refused.text.contains("OPENAI_API_KEY <- OpenAI/Key"))
        XCTAssertTrue(refused.text.contains("ASC_KEY <- ASC/Private Key (as a file)"))
        XCTAssertTrue(refused.text.contains("keynod allow"))
        XCTAssertEqual(backend.mappingAsked.last, "/Users/dev/app/src")

        backend.mappingResult = MCPMapping(path: "/Users/dev/app/keynod.toml", entries: [], allowed: true)
        XCTAssertTrue(call("mapping_status").text.contains("allowed: yes\n"))

        backend.mappingResult = MCPMapping(path: "/Users/dev/app/.claude/worktrees/x/keynod.toml", entries: [], allowed: true,
                                           allowedThrough: "~/app")
        XCTAssertTrue(call("mapping_status").text.contains("allowed: yes, through ~/app"))
        XCTAssertTrue(call("mapping_status", ["directory": ""]).isError)
    }

    // MARK: Session

    func testSessionAnswersOtherRequestsWhileARunWaitsAndStopsItOnCancel() {
        let started = expectation(description: "run started")
        let stopped = expectation(description: "run cancelled")
        backend.whileRunning = { cancel in
            started.fulfill()
            let done = DispatchSemaphore(value: 0)
            cancel.onCancel { done.signal() }
            if done.wait(timeout: .now() + 10) == .success { stopped.fulfill() }
        }
        let lock = NSLock()
        var written: [[String: Any]] = []
        let session = MCPSession(server: server) { data in
            let object = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
            lock.lock()
            written.append(object)
            lock.unlock()
        }
        session.receive(Data(#"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"run_with_secrets","arguments":{"command":["sleep","100"]}}}"#.utf8))
        wait(for: [started], timeout: 5)
        session.receive(Data(#"{"jsonrpc":"2.0","id":8,"method":"ping"}"#.utf8))
        lock.lock()
        XCTAssertEqual(written.compactMap { $0["id"] as? Int }, [8])
        lock.unlock()

        session.receive(Data(#"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":7,"reason":"user"}}"#.utf8))
        wait(for: [stopped], timeout: 5)
        session.finish()
        lock.lock()
        // The cancelled call gets no answer.
        XCTAssertEqual(written.compactMap { $0["id"] as? Int }, [8])
        lock.unlock()
    }

    func testSessionAnswersAParseError() {
        var written: [Data] = []
        let session = MCPSession(server: server) { written.append($0) }
        session.receive(Data("not json\r".utf8))
        session.receive(Data("   ".utf8))
        XCTAssertEqual(written.count, 1)
        let answer = try? JSONSerialization.jsonObject(with: written[0]) as? [String: Any]
        XCTAssertEqual((answer?["error"] as? [String: Any])?["code"] as? Int, -32700)
        XCTAssertTrue(answer?["id"] is NSNull)
        // One line each: no line break inside a message.
        XCTAssertFalse(written[0].contains(0x0A))
    }

    func testSessionRefusesAToolCallWithoutAUsableID() {
        var written: [Data] = []
        let session = MCPSession(server: server) { written.append($0) }
        session.receive(Data(#"{"jsonrpc":"2.0","id":null,"method":"tools/call","params":{"name":"run_with_secrets","arguments":{"command":["true"]}}}"#.utf8))
        session.receive(Data(#"{"jsonrpc":"2.0","id":{"a":1},"method":"tools/call","params":{"name":"list_secrets","arguments":{}}}"#.utf8))
        XCTAssertEqual(written.count, 2)
        for data in written {
            let answer = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            XCTAssertEqual((answer?["error"] as? [String: Any])?["code"] as? Int, -32600)
        }
        XCTAssertTrue(backend.runs.isEmpty)
    }

    func testSessionFinishWaitsLongerThanTheKillGrace() {
        // A run gets SIGTERM, then SIGKILL 5 seconds later; the server must not exit in between.
        let started = expectation(description: "run started")
        backend.whileRunning = { cancel in
            started.fulfill()
            let done = DispatchSemaphore(value: 0)
            cancel.onCancel { done.signal() }
            _ = done.wait(timeout: .now() + 10)
            Thread.sleep(forTimeInterval: 6)
        }
        let session = MCPSession(server: server) { _ in }
        session.receive(Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"run_with_secrets","arguments":{"command":["sleep","100"]}}}"#.utf8))
        wait(for: [started], timeout: 5)
        let begun = Date()
        session.finish()
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(begun), 5.5)
    }

    func testSessionFinishStopsRunningCalls() {
        let started = expectation(description: "run started")
        var sawCancel = false
        backend.whileRunning = { cancel in
            started.fulfill()
            let done = DispatchSemaphore(value: 0)
            cancel.onCancel { done.signal() }
            sawCancel = done.wait(timeout: .now() + 10) == .success
        }
        let session = MCPSession(server: server) { _ in }
        session.receive(Data(#"{"jsonrpc":"2.0","id":"x","method":"tools/call","params":{"name":"run_with_secrets","arguments":{"command":["sleep","100"]}}}"#.utf8))
        wait(for: [started], timeout: 5)
        session.finish()
        XCTAssertTrue(sawCancel)
    }

    // MARK: Output capture

    func testCaptureKeepsTheStartAndTheEnd() {
        let capture = MCPOutputCapture(headLimit: 4, tailLimit: 3)
        capture.append(Data("abcdef".utf8))
        capture.append(Data("ghij".utf8))
        XCTAssertEqual(capture.text, "abcd\n[3 bytes of output left out]\nhij")

        let short = MCPOutputCapture(headLimit: 4, tailLimit: 3)
        short.append(Data("abcde".utf8))
        XCTAssertEqual(short.text, "abcde")
    }

    func testCaptureBoundaries() {
        // Empty output stays empty, with no truncation marker.
        let empty = MCPOutputCapture(headLimit: 4, tailLimit: 3)
        XCTAssertEqual(empty.text, "")

        // Exactly head + tail capacity: everything is kept, no marker.
        let exact = MCPOutputCapture(headLimit: 4, tailLimit: 3)
        exact.append(Data("abcdefg".utf8))
        XCTAssertEqual(exact.text, "abcdefg")

        // One byte over capacity: exactly one byte is reported left out.
        let over = MCPOutputCapture(headLimit: 4, tailLimit: 3)
        over.append(Data("abcdefgh".utf8))
        XCTAssertEqual(over.text, "abcd\n[1 bytes of output left out]\nfgh")

        // The same longer stream split into chunks, including an empty
        // chunk and splits inside the head and tail, reads identically.
        let whole = MCPOutputCapture(headLimit: 4, tailLimit: 3)
        whole.append(Data("abcdefghij".utf8))
        let chunked = MCPOutputCapture(headLimit: 4, tailLimit: 3)
        for chunk in ["ab", "", "cdef", "g", "hij"] {
            chunked.append(Data(chunk.utf8))
        }
        XCTAssertEqual(chunked.text, whole.text)
        XCTAssertEqual(chunked.text, "abcd\n[3 bytes of output left out]\nhij")
    }

    func testCancelRunsHandlersOnce() {
        let cancel = MCPCancel()
        var count = 0
        cancel.onCancel { count += 1 }
        cancel.cancel()
        cancel.cancel()
        XCTAssertEqual(count, 1)
        cancel.onCancel { count += 10 }
        XCTAssertEqual(count, 11)
        XCTAssertTrue(cancel.isCancelled)
    }
}
