import XCTest

final class DevModeTests: XCTestCase {
    func testTestsAndReleaseBuildsAreTheRegularKeynod() {
        XCTAssertFalse(DevMode.isOn)
        XCTAssertEqual(DevMode.commandName, "keynod")
        XCTAssertEqual(DevMode.folderName, "Keynod")
        XCTAssertEqual(ApprovalText.tool, "keynod")
        XCTAssertEqual(ApprovalText.reasonLimit, 260 - ApprovalText.phoneHint.count)
    }

    func testADevelopmentBuildNeedsABundleIdentifierOfItsOwn() {
        XCTAssertNil(DevMode.problem(isOn: false, bundleID: "dev.keynod.app"))
        XCTAssertNil(DevMode.problem(isOn: true, bundleID: "dev.keynod.app.dev"))
        // The real app's identifier (or anything not ending in ".dev") would share its keychain items.
        XCTAssertNotNil(DevMode.problem(isOn: true, bundleID: "dev.keynod.app"))
        XCTAssertNotNil(DevMode.problem(isOn: true, bundleID: "dev.keynod.app.development"))
        XCTAssertNotNil(DevMode.problem(isOn: true, bundleID: ".dev"))
    }

    func testADevelopmentBuildLeavesClaudeCodeHooksAlone() {
        XCTAssertThrowsError(try ClaudeHooks.refuseInDevelopmentBuild(true))
        XCTAssertNoThrow(try ClaudeHooks.refuseInDevelopmentBuild(false))
    }
}
