import CryptoKit
import XCTest

final class LinkModeTests: XCTestCase {
    private let mac = P256.Signing.PrivateKey()
    private let phoneDeny = P256.Signing.PrivateKey()
    private var keys: [Data] { [mac.publicKey.x963Representation, phoneDeny.publicKey.x963Representation] }

    func testModeSignedByEitherDeviceVerifies() throws {
        for (signer, by) in [(mac, "mac"), (phoneDeny, "phone")] {
            let signed = try LinkFlow.makeMode(remote: true, by: by, signer: signer)
            let mode = try LinkFlow.checkMode(payload: signed.payload, signature: signed.signature, keys: keys)
            XCTAssertTrue(mode.remote)
            XCTAssertEqual(mode.by, by)
        }
    }

    func testModeSignedByStrangerIsRejected() throws {
        let signed = try LinkFlow.makeMode(remote: true, by: "phone", signer: P256.Signing.PrivateKey())
        XCTAssertThrowsError(try LinkFlow.checkMode(payload: signed.payload, signature: signed.signature, keys: keys)) {
            XCTAssertEqual($0 as? LinkError, .badSignature)
        }
    }

    func testTamperedModeIsRejected() throws {
        let signed = try LinkFlow.makeMode(remote: false, by: "phone", signer: phoneDeny)
        let decoded = try LinkCoding.decode(LinkMode.self, from: signed.payload)
        let flipped = try LinkCoding.encode(LinkMode(remote: true, at: decoded.at, by: "phone"))
        XCTAssertThrowsError(try LinkFlow.checkMode(payload: flipped, signature: signed.signature, keys: keys))
    }

    func testAwakeStateSignedByMacVerifies() throws {
        let until = Date().addingTimeInterval(3600)
        let signed = try LinkFlow.makeAwake(LinkAwake(until: until, at: Date()), signer: mac)
        let awake = try LinkFlow.checkAwake(payload: signed.payload, signature: signed.signature,
                                            macKey: mac.publicKey.x963Representation)
        XCTAssertEqual(awake.until?.timeIntervalSince1970 ?? 0, until.timeIntervalSince1970, accuracy: 1)
        XCTAssertNotNil(awake.activeUntil())
    }

    func testAwakeInThePastIsNotActive() {
        let awake = LinkAwake(until: Date().addingTimeInterval(-60), at: Date().addingTimeInterval(-3600))
        XCTAssertNil(awake.activeUntil())
        XCTAssertNil(awake.sessionEnd())
        XCTAssertNil(LinkAwake(until: nil, at: awake.at, lidOpenUntil: awake.until).sessionEnd())
    }

    func testEveryFieldOfTheAwakeStateArrives() throws {
        let at = Date(timeIntervalSince1970: 1_800_000_000), key = mac.publicKey.x963Representation
        var state = LinkAwake(until: at.addingTimeInterval(120), at: at, lidOpenUntil: at.addingTimeInterval(60), battery: true, stuck: true,
                              zone: "Europe/Berlin", answers: [LinkAnswer(id: UUID(), result: LinkAnswer.hot)])
        var signed = try LinkFlow.makeAwake(state, signer: mac)
        XCTAssertEqual(try LinkFlow.checkAwake(payload: signed.payload, signature: signed.signature, macKey: key), state)
        // An iPhone with another version reads these names.
        let names = try XCTUnwrap(JSONSerialization.jsonObject(with: signed.payload) as? [String: Any]).keys.sorted()
        XCTAssertEqual(names, ["answers", "at", "battery", "lidOpenUntil", "stuck", "until", "v", "zone"])
        state.v = 2
        signed = try LinkFlow.makeAwake(state, signer: mac)
        XCTAssertThrowsError(try LinkFlow.checkAwake(payload: signed.payload, signature: signed.signature, macKey: key))
    }

    func testARemoteModeChangeOfTheMacIsNotAnAwakeState() throws {
        let mode = try LinkFlow.makeMode(remote: true, by: "mac", signer: mac)
        XCTAssertThrowsError(try LinkFlow.checkAwake(payload: mode.payload, signature: mode.signature,
                                                     macKey: mac.publicKey.x963Representation))
        // Nor the other way around.
        let awake = try LinkFlow.makeAwake(LinkAwake(until: nil, at: Date(), answers: []), signer: mac)
        XCTAssertThrowsError(try LinkFlow.checkMode(payload: awake.payload, signature: awake.signature, keys: keys))
    }

    func testAwakeStateFromNonMacIsRejected() throws {
        let signed = try LinkFlow.makeAwake(LinkAwake(until: nil, at: Date()), signer: phoneDeny)
        XCTAssertThrowsError(try LinkFlow.checkAwake(payload: signed.payload, signature: signed.signature,
                                                     macKey: mac.publicKey.x963Representation)) {
            XCTAssertEqual($0 as? LinkError, .badSignature)
        }
    }
}
