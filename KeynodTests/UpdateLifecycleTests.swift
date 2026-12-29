import Verqod
import CryptoKit
import Darwin
import Foundation
import XCTest

final class UpdateLifecycleTests: XCTestCase {
    private let key = SymmetricKey(size: .bits256)
    private var directory: URL!
    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    func testMissingMetadataIsFreshButNotReadyForAnUpdateCandidate() {
        let status = VaultSeal.loadMetadata(at: directory.appendingPathComponent("vault.json"), key: key)
        XCTAssertEqual(status, .absent)
        XCTAssertFalse(status.readyForUpdate)
        XCTAssertTrue(status.maySave)
    }

    func testUnreadableMetadataCannotBeReplacedOrReportReady() throws {
        let file = directory.appendingPathComponent("vault.json")
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        let status = VaultSeal.loadMetadata(at: file, key: key)
        XCTAssertEqual(status, .unreadable)
        XCTAssertFalse(status.readyForUpdate)
        XCTAssertFalse(status.maySave)
    }

    func testCorruptMetadataIsNotAnEmptyVaultAndCannotBeOverwritten() throws {
        let file = directory.appendingPathComponent("vault.json")
        let original = Data("invalid vault contents".utf8)
        try original.write(to: file)
        let status = VaultSeal.loadMetadata(at: file, key: key)
        XCTAssertEqual(status, .corrupt)
        XCTAssertFalse(status.readyForUpdate)
        XCTAssertFalse(status.maySave)
        XCTAssertEqual(try Data(contentsOf: file), original)
    }

    func testCandidateRequiresValidSealEvenWhenVaultIsEmpty() throws {
        let file = directory.appendingPathComponent("vault.json")
        let empty = Data("[]".utf8)
        try empty.write(to: file)
        XCTAssertFalse(VaultSeal.loadMetadata(at: file, key: key).readyForUpdate)
        try VaultSeal.seal(empty, key: key).write(to: file)
        XCTAssertTrue(VaultSeal.loadMetadata(at: file, key: key).readyForUpdate)
        XCTAssertFalse(VaultSeal.loadMetadata(at: file, key: nil).readyForUpdate)
        XCTAssertFalse(VaultSeal.loadMetadata(at: file, key: SymmetricKey(size: .bits256)).readyForUpdate)
    }

    func testSymlinkMetadataIsNotFreshOrReadable() throws {
        let target = directory.appendingPathComponent("elsewhere")
        try VaultSeal.seal(Data("[]".utf8), key: key).write(to: target)
        let file = directory.appendingPathComponent("vault.json")
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: target)
        let status = VaultSeal.loadMetadata(at: file, key: key)
        XCTAssertEqual(status, .unreadable)
        XCTAssertFalse(status.maySave)
        XCTAssertFalse(status.readyForUpdate)
    }

    func testSavePreservesCorruptFileAndRefusesChangedMetadata() throws {
        let file=directory.appendingPathComponent("vault.json")
        let corrupt=Data("never overwrite corrupt metadata".utf8)
        let empty=Data("[]".utf8)
        try corrupt.write(to:file)
        XCTAssertThrowsError(try VaultSeal.saveMetadata(at:file,list:empty,key:key,trusted:true,expected:.corrupt))
        XCTAssertEqual(try Data(contentsOf:file),corrupt)
        // A stale in-memory snapshot cannot overwrite the new file either.
        XCTAssertThrowsError(try VaultSeal.saveMetadata(at:file,list:empty,key:key,trusted:true,expected:.absent))
        XCTAssertEqual(try Data(contentsOf:file),corrupt)
    }

    func testSaveCreatesDurableSealedMetadataOnlyOnExpectedSnapshot() throws {
        let file=directory.appendingPathComponent("vault.json")
        let empty=Data("[]".utf8)
        let written=try VaultSeal.saveMetadata(at:file,list:empty,key:key,trusted:true,expected:.absent)
        XCTAssertEqual(written,.loaded([],sealed:true))
        XCTAssertEqual(VaultSeal.loadMetadata(at:file,key:key),written)
        var info=stat()
        XCTAssertEqual(lstat(file.path,&info),0)
        XCTAssertEqual(info.st_mode & 0o777,0o600)
    }

    func testInvalidNewMetadataNeverReplacesPreviouslyValidFile() throws {
        let file=directory.appendingPathComponent("vault.json")
        let valid=VaultSeal.seal(Data("[]".utf8),key:key)
        try valid.write(to:file)
        let expected=VaultSeal.loadMetadata(at:file,key:key)
        XCTAssertThrowsError(try VaultSeal.saveMetadata(at:file,list:Data("invalid".utf8),key:key,trusted:true,expected:expected))
        XCTAssertEqual(try Data(contentsOf:file),valid)
    }

    func testUnreadableVaultIsSetAsideWithoutReplacingAnything() throws {
        let file=directory.appendingPathComponent("vault.json"),now=Date(timeIntervalSince1970:1_800_000_000)
        try Data("broken".utf8).write(to:file)
        let moved=try XCTUnwrap(VaultSeal.setAside(file,now:now))
        XCTAssertEqual(try Data(contentsOf:moved),Data("broken".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath:file.path))
        try Data("second".utf8).write(to:file)
        XCTAssertNil(VaultSeal.setAside(file,now:now),"an earlier copy is never replaced")
        XCTAssertEqual(try Data(contentsOf:file),Data("second".utf8))
        XCTAssertEqual(try Data(contentsOf:moved),Data("broken".utf8))
    }

    // Verqod's own tests cover the marker, the locks and recovery.
    func testABuildWithoutAnUpdaterIgnoresUpdates() throws {
        XCTAssertFalse(UpdateGuard.isConfigured)
        XCTAssertTrue(UpdateGuard.isClear)
        XCTAssertNil(UpdateGuard.obstacle)
        XCTAssertFalse(UpdateGuard.helperIsActive)
        var started = 0
        try UpdateGuard.withLaunchPermit { started += 1 }
        XCTAssertEqual(started, 1)
        struct Broken: Error {}
        XCTAssertThrowsError(try UpdateGuard.withLaunchPermit { throw Broken() }) { XCTAssertTrue($0 is Broken) }
    }

    func testRequestsNeedAClearMarkerOrExplicitApproval() {
        XCTAssertTrue(UpdateGuard.admitsRequests(isClear: true, vaultAccessGranted: false))
        XCTAssertTrue(UpdateGuard.admitsRequests(isClear: false, vaultAccessGranted: true))
        XCTAssertFalse(UpdateGuard.admitsRequests(isClear: false, vaultAccessGranted: false))
    }

    func testOnlyANormalStartMayCreateKeysOrAdmitWork() {
        for mode in [UpdateGuard.StartupMode.candidate, .recovery] {
            XCTAssertTrue(mode.requiresExistingKeys); XCTAssertTrue(mode.requiresSealedAdmission)
        }
        XCTAssertFalse(UpdateGuard.StartupMode.normal.requiresExistingKeys)
        XCTAssertFalse(UpdateGuard.StartupMode.normal.requiresSealedAdmission)
    }

    func testQuittingNeverInterruptsAHelper() {
        for phase in [VerqodUpdater.Phase.idle, .checking, .downloading, .restarting] { XCTAssertTrue(UpdateGuard.mayQuit(phase: phase, helperActive: true)) }
        for phase in [VerqodUpdater.Phase.finishingWork, .verifying, .cancelling] { XCTAssertFalse(UpdateGuard.mayQuit(phase: phase, helperActive: false)) }
        XCTAssertFalse(UpdateGuard.mayQuit(phase: .recovery, helperActive: true))
        XCTAssertTrue(UpdateGuard.mayQuit(phase: .recovery, helperActive: false))
    }
}
