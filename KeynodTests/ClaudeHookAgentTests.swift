import XCTest

/// Codex and Copilot CLI run the same plugin: what they send is understood, the phone is told
/// who asks, and the answer has the form the asking agent reads.
final class ClaudeHookAgentTests: XCTestCase {
    private func data(_ json: String) -> Data { Data(json.utf8) }

    private let codex = """
    {"session_id": "s", "turn_id": "t", "cwd": "/Users/dev/app", "hook_event_name": "PermissionRequest", "model": "m",
     "permission_mode": "default", "tool_name": "Bash", "tool_input": {"command": "npm publish", "description": "Publish the package"}}
    """
    private let copilot = """
    {"hookName": "permissionRequest", "sessionId": "s", "timestamp": 1, "cwd": "/Users/dev/app",
     "toolName": "bash", "toolInput": {"command": "git push", "description": "Push the branch"}}
    """

    func testCodexSendsWhatClaudeCodeSendsAndIsNamed() throws {
        let ask = try XCTUnwrap(ClaudeHooks.permissionAsk(stdin: data(codex)))
        XCTAssertEqual(ask.command, "Permission: Bash")
        XCTAssertEqual(ask.summary, "npm publish")
        XCTAssertEqual(ask.cwd, "/Users/dev/app")
        XCTAssertEqual(ClaudeHooks.agent(stdin: data(codex), environment: [ClaudeHooks.agentVariable: "codex"]), .codex)
        XCTAssertEqual(ClaudeHooks.permissionOutput(outcome: "allowed", agent: .codex), ClaudeHooks.permissionOutput(outcome: "allowed"))
    }

    func testAFinishedCodexTurnThatAsksSomethingGoesToThePhone() throws {
        let stop = data(#"{"cwd": "/Users/dev/app", "hook_event_name": "Stop", "last_assistant_message": "The tests pass. Shall I push?"}"#)
        XCTAssertEqual(try XCTUnwrap(ClaudeHooks.stopAsk(stdin: stop)).command, "Finished")
    }

    func testCopilotsFieldNamesAndAnswerForm() throws {
        let ask = try XCTUnwrap(ClaudeHooks.permissionAsk(stdin: data(copilot)))
        XCTAssertEqual(ask.command, "Permission: bash")
        XCTAssertEqual(ask.summary, "git push")
        XCTAssertTrue(ask.body?.contains("description: Push the branch") == true, "the card shows the whole call")
        XCTAssertEqual(ClaudeHooks.agent(stdin: data(copilot), environment: [:]), .copilot)
        XCTAssertEqual(ClaudeHooks.agent(stdin: data(copilot), environment: [ClaudeHooks.agentVariable: "codex"]), .copilot)
        XCTAssertEqual(ClaudeHooks.permissionOutput(outcome: "allowed", agent: .copilot), #"{"behavior":"allow"}"#)
        XCTAssertEqual(ClaudeHooks.permissionOutput(outcome: "denied", agent: .copilot),
                       #"{"behavior":"deny","message":"Denied from iPhone via Keynod."}"#)
        for outcome in ["skipped", "timedOut", "unavailable", nil] {
            XCTAssertNil(ClaudeHooks.permissionOutput(outcome: outcome, agent: .copilot), "no answer leaves it to Copilot")
        }
    }

    func testALongCopilotCallStaysOnTheMac() {
        let long = #"{"toolName": "bash", "toolInput": {"command": ""# + String(repeating: "a", count: 400) + #""}}"#
        XCTAssertNil(ClaudeHooks.permissionAsk(stdin: data(long)))
    }

    func testInputThatIsNotAnObjectStaysOnTheMac() {
        XCTAssertNil(ClaudeHooks.permissionAsk(stdin: data(#"{"toolName": "bash", "toolInput": "{\"command\": \"rm -rf build\"}"}"#)),
                     "the card would show only the tool's name")
    }

    func testLeavingCopilotsSandboxIsAskedOnTheMac() {
        let bypass = #"{"toolName": "bash", "toolInput": {"command": "make", "requestSandboxBypass": true}}"#
        XCTAssertNil(ClaudeHooks.permissionAsk(stdin: data(bypass)))
    }

    func testAnUnknownAgentNameIsNotUsed() {
        for name in ["", "Your bank", "CODEX"] {
            XCTAssertEqual(ClaudeHooks.agent(stdin: data(codex), environment: [ClaudeHooks.agentVariable: name]), .claude)
        }
        XCTAssertEqual(ClaudeHooks.agent(stdin: Data(), environment: [:]), .claude)
    }
}
