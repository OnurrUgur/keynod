import XCTest

final class ProjectCommandTests: XCTestCase {
    private func guess(_ files: [String: String]) -> String? {
        ProjectCommand.guess(contents: { files[$0] }, exists: { files[$0] != nil })?.joined(separator: " ")
    }

    func testPackageScripts() {
        XCTAssertEqual(guess(["package.json": #"{"scripts": {"test": "vitest", "start": "node .", "dev": "next dev"}}"#]), "npm run dev")
        XCTAssertEqual(guess(["package.json": #"{"scripts": {"start": "node ."}}"#, "pnpm-lock.yaml": ""]), "pnpm run start")
        XCTAssertEqual(guess(["package.json": #"{"scripts": {"dev": "x"}}"#, "yarn.lock": ""]), "yarn run dev")
        XCTAssertNil(guess(["package.json": #"{"scripts": {"lint; rm -rf ~": "x"}}"#]), "only known names are ever printed")
        XCTAssertNil(guess(["package.json": "not json"]))
    }

    func testMakefileTargets() {
        XCTAssertEqual(guess(["Makefile": ".PHONY: build run\nbuild:\n\tcc x.c\nrun: build\n\t./a.out\n"]), "make run")
        XCTAssertNil(guess(["Makefile": "run := yes\nbuild:\n\tdev: x\n"]), "a variable or a recipe line isn't a target")
        XCTAssertEqual(guess(["package.json": "{}", "Makefile": "dev:\n\tx\n"]), "make dev")
    }

    func testProcfile() {
        XCTAssertEqual(guess(["Procfile": "web: rails server\n"]), "foreman start")
        XCTAssertNil(guess(["Procfile": "# web: nothing\n"]))
        XCTAssertNil(guess([:]))
    }
}
