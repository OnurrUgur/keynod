import XCTest

/// Codex runs the same plugin: what it sends is understood, and the phone is told who asks.
final class ClaudeHookAgentTests: XCTestCase {
    private func data(_ json: String) -> Data { Data(json.utf8) }

    private let codex = """
    {"session_id": "s", "turn_id": "t", "cwd": "/Users/dev/app", "hook_event_name": "PermissionRequest", "model": "m",
     "permission_mode": "default", "tool_name": "Bash", "tool_input": {"command": "npm publish", "description": "Publish the package"}}
    """

    func testCodexSendsWhatClaudeCodeSendsAndIsNamed() throws {
        let ask = try XCTUnwrap(ClaudeHooks.permissionAsk(stdin: data(codex)))
        XCTAssertEqual(ask.command, "Permission: Bash")
        XCTAssertEqual(ask.summary, "npm publish")
        XCTAssertEqual(ask.cwd, "/Users/dev/app")
        XCTAssertEqual(ClaudeHooks.agent(environment: [ClaudeHooks.agentVariable: "codex"]), .codex)
    }

    func testAFinishedCodexTurnThatAsksSomethingGoesToThePhone() throws {
        let stop = data(#"{"cwd": "/Users/dev/app", "hook_event_name": "Stop", "last_assistant_message": "The tests pass. Shall I push?"}"#)
        XCTAssertEqual(try XCTUnwrap(ClaudeHooks.stopAsk(stdin: stop)).command, "Finished")
    }

    /// Copilot CLI runs this hook before its own rules, so an Allow would override them: not supported.
    func testCopilotsOwnFieldNamesAreNotAnswered() {
        XCTAssertNil(ClaudeHooks.permissionAsk(stdin: data(#"{"toolName": "bash", "toolInput": {"command": "git push"}}"#)))
    }

    func testInputThatIsNotAnObjectStaysOnTheMac() {
        XCTAssertNil(ClaudeHooks.permissionAsk(stdin: data(#"{"tool_name": "Bash", "tool_input": "{\"command\": \"rm -rf build\"}"}"#)),
                     "the card would show only the tool's name")
    }

    func testAnUnknownAgentNameIsNotUsed() {
        for name in ["", "Your bank", "CODEX", "copilot"] {
            XCTAssertEqual(ClaudeHooks.agent(environment: [ClaudeHooks.agentVariable: name]), .claude)
        }
        XCTAssertEqual(ClaudeHooks.agent(environment: [:]), .claude)
    }
}
