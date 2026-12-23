import XCTest

/// A `keynod.toml` allowed in a repository's main checkout is allowed in its git worktrees, and
/// nowhere else.
final class GitWorktreeTests: XCTestCase {
    private var dir: String!
    private var main: String { dir + "/acme" }
    private var worktree: String { main + "/.claude/worktrees/fix" }
    private var admin: String { main + "/.git/worktrees/fix" }
    private let digest = String(repeating: "a", count: 64)

    override func setUpWithError() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("keynod-worktree-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        dir = try XCTUnwrap(GitWorktree.Files.onDisk.realPath(folder.path))
        // What `git worktree add .claude/worktrees/fix` leaves behind.
        try write(main + "/keynod.toml", "[env]\n")
        try write(worktree + "/keynod.toml", "[env]\n")
        try write(worktree + "/.git", "gitdir: \(admin)\n")
        try write(admin + "/gitdir", worktree + "/.git\n")
        try write(admin + "/commondir", "../..\n")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(atPath: dir)
    }

    private func write(_ path: String, _ text: String) throws {
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: URL(fileURLWithPath: path))
    }

    private func allowance(_ path: String, digest: String? = nil, grants: [MapGrants.Grant]? = nil) -> MapGrants.Allowance? {
        MapGrants.allowance(grants ?? [MapGrants.Grant(path: main + "/keynod.toml", digest: self.digest)],
                            path: path, digest: digest ?? self.digest, mainCheckout: { GitWorktree.main(of: $0) })
    }

    func testAWorktreeUsesItsMainCheckoutsAllowance() {
        XCTAssertEqual(GitWorktree.main(of: worktree + "/keynod.toml"), GitWorktree.Main(folder: main, path: main + "/keynod.toml"))
        XCTAssertEqual(allowance(worktree + "/keynod.toml"), .mainCheckout(main))
        XCTAssertEqual(allowance(main + "/keynod.toml"), .itself)
    }

    /// A mapping too long for the dialog, looked through in the main checkout, runs in its worktrees too.
    func testAWorktreeUsesItsMainCheckoutsReview() {
        let field = MapGrants.Reviewed(ref: "acme/Key", field: UUID(), secret: "acme", label: "Key")
        let other = MapGrants.Reviewed(ref: "acme/Other", field: UUID(), secret: "acme", label: "Other")
        let allowed = main + "/keynod.toml"
        func covering(_ path: String, _ fields: [MapGrants.Reviewed], reviewed: [MapGrants.Reviewed]?) -> String? {
            MapGrants.covering([MapGrants.Grant(path: allowed, digest: digest, reviewed: reviewed)], path: path, digest: digest,
                               fields: fields, mainCheckout: { GitWorktree.main(of: $0) })
        }
        XCTAssertEqual(covering(worktree + "/keynod.toml", [field], reviewed: [field]), allowed)
        XCTAssertEqual(covering(allowed, [field], reviewed: [field]), allowed)
        XCTAssertNil(covering(worktree + "/keynod.toml", [field, other], reviewed: [field]))
        XCTAssertNil(covering(worktree + "/keynod.toml", [field], reviewed: nil))
        XCTAssertNil(covering(dir + "/elsewhere/keynod.toml", [field], reviewed: [field]))
    }

    func testRelativePathsWork() throws {
        try write(worktree + "/.git", "gitdir: ../../../.git/worktrees/fix\n")
        try write(admin + "/gitdir", "../../../.claude/worktrees/fix/.git\n")
        XCTAssertEqual(allowance(worktree + "/keynod.toml"), .mainCheckout(main))
    }

    func testAWorktreeElsewhereAndAFileInASubfolder() throws {
        let away = dir + "/elsewhere"
        try write(away + "/.git", "gitdir: \(admin)\n")
        try write(admin + "/gitdir", away + "/.git\n")
        try write(away + "/packages/api/keynod.toml", "[env]\n")
        let grants = [MapGrants.Grant(path: main + "/packages/api/keynod.toml", digest: digest)]
        XCTAssertEqual(allowance(away + "/packages/api/keynod.toml", grants: grants), .mainCheckout(main))
        XCTAssertNil(allowance(away + "/packages/api/keynod.toml"), "another file of the repository was allowed, not this one")
    }

    func testChangedContentsAreRefused() {
        XCTAssertNil(allowance(worktree + "/keynod.toml", digest: String(repeating: "b", count: 64)))
    }

    func testDenyingTheMainCheckoutCoversItsWorktrees() {
        XCTAssertNil(allowance(worktree + "/keynod.toml", grants: MapGrants.removing([MapGrants.Grant(path: main + "/keynod.toml", digest: digest)],
                                                                                    path: main + "/keynod.toml")))
    }

    func testAWorktreeAllowedByItselfIsDeniedByItself() {
        let own = MapGrants.Grant(path: worktree + "/keynod.toml", digest: digest)
        let both = [MapGrants.Grant(path: main + "/keynod.toml", digest: digest), own]
        XCTAssertEqual(allowance(worktree + "/keynod.toml", grants: MapGrants.removing(both, path: main + "/keynod.toml")), .itself)
        // What `keynod deny` in the worktree says is left: the main checkout, only for the same contents.
        let left = MapGrants.removing(both, path: own.path)
        XCTAssertEqual(allowance(own.path, grants: left), .mainCheckout(main))
        XCTAssertNil(allowance(own.path, digest: String(repeating: "b", count: 64), grants: left))
        XCTAssertNil(allowance(own.path, digest: "", grants: left), "a file that is gone")
    }

    func testAFolderRegisteredInTheRepositoryIsAWorktree() throws {
        // Accepted: only a process that can write to the repository's .git can do this, as `git worktree add` does.
        let folder = dir + "/registered", entry = main + "/.git/worktrees/registered"
        try write(folder + "/keynod.toml", "[env]\n")
        try write(folder + "/.git", "gitdir: \(entry)\n")
        try write(entry + "/gitdir", folder + "/.git\n")
        XCTAssertEqual(allowance(folder + "/keynod.toml"), .mainCheckout(main))
        XCTAssertNil(allowance(folder + "/keynod.toml", digest: String(repeating: "b", count: 64)), "never other contents")
    }

    func testACopyOfAWorktreeIsRefused() throws {
        try FileManager.default.copyItem(atPath: worktree, toPath: dir + "/copy")
        XCTAssertNil(allowance(dir + "/copy/keynod.toml"), "the repository names the original, not the copy")
    }

    func testACopyOfTheRepositoryIsRefused() throws {
        try FileManager.default.copyItem(atPath: main, toPath: dir + "/clone")
        XCTAssertNil(allowance(dir + "/clone/keynod.toml"), "a checkout of its own needs its own allowance")
        XCTAssertNil(allowance(dir + "/clone/.claude/worktrees/fix/keynod.toml"))
    }

    func testAForgedGitFileIsRefused() throws {
        let evil = dir + "/evil"
        try write(evil + "/keynod.toml", "[env]\n")
        for pointer in ["gitdir: \(main)/.git/worktrees/fix\n", "gitdir: \(main)/.git\n", "gitdir: \(main)/.git/worktrees\n",
                        "gitdir: \(main)/.git/worktrees/missing\n", "\(admin)\n", "gitdir: \(admin)\nmore\n", ""] {
            try write(evil + "/.git", pointer)
            XCTAssertNil(allowance(evil + "/keynod.toml"), pointer)
        }
    }

    func testAFolderOfItsOwnThatPointsBackIsNotTheRepositorys() throws {
        // Both directions agree, but in a folder of the attacker's own: its main checkout was never allowed.
        let evil = dir + "/evil", fake = dir + "/fake/.git/worktrees/x"
        try write(evil + "/keynod.toml", "[env]\n")
        try write(evil + "/.git", "gitdir: \(fake)\n")
        try write(fake + "/gitdir", evil + "/.git\n")
        XCTAssertNil(allowance(evil + "/keynod.toml"))
    }

    func testALinkInPlaceOfGitsFileIsRefused() throws {
        try FileManager.default.removeItem(atPath: worktree + "/.git")
        try write(dir + "/pointer", "gitdir: \(admin)\n")
        try FileManager.default.createSymbolicLink(atPath: worktree + "/.git", withDestinationPath: dir + "/pointer")
        XCTAssertNil(allowance(worktree + "/keynod.toml"))
    }

    func testALargeGitFileIsRefused() throws {
        try write(worktree + "/.git", "gitdir: \(admin)" + String(repeating: "/", count: 5000) + "\n")
        XCTAssertNil(allowance(worktree + "/keynod.toml"))
    }

    func testASubmoduleIsNotAWorktree() throws {
        let submodule = main + "/vendor/lib", module = main + "/.git/modules/lib"
        try write(submodule + "/.git", "gitdir: ../../.git/modules/lib\n")
        try write(module + "/HEAD", "ref: refs/heads/main\n")
        XCTAssertNil(GitWorktree.main(of: submodule + "/keynod.toml"))
    }

    func testOtherFilesAreNeverLookedAt() {
        _ = MapGrants.allowance([], path: worktree + "/keynod.toml", digest: digest) { _ in
            XCTFail("nothing with these contents was allowed")
            return nil
        }
    }
}
