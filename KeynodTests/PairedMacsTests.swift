import XCTest

final class PairedMacsTests: XCTestCase {
    private func key(_ byte: UInt8) -> Data { Data([4]) + Data(repeating: byte, count: 64) }

    private func mac(_ byte: UInt8, _ name: String, ownZone: Bool? = true, slot: String? = "slot") -> PairedMac {
        PairedMac(name: name, macKey: key(byte), pairedAt: Date(timeIntervalSince1970: 0), ownZone: ownZone, slot: slot)
    }

    private func offer(_ byte: UInt8, _ name: String = "Studio", ownZone: Bool? = true) -> PairOffer {
        PairOffer(macName: name, macKey: key(byte), secret: Data(repeating: 1, count: 32),
                  expires: Date(timeIntervalSince1970: 600), ownZone: ownZone)
    }

    // MARK: Zones

    func testEachMacHasAZoneOfItsOwn() {
        let a = mac(1, "Studio"), b = mac(2, "Studio")
        XCTAssertNotEqual(a.zoneName, b.zoneName)
        XCTAssertNotEqual(a.zoneName, Link.zoneName)
        XCTAssertEqual(a.zoneName, mac(1, "Renamed").zoneName)
        XCTAssertTrue(a.zoneName.hasPrefix("keynod-"))
        XCTAssertEqual(a.zoneName.count, "keynod-".count + 16)
    }

    func testAPairingFromBeforeKeepsTheFirstZoneAndItsKeys() throws {
        // As an older iPhone app stored it.
        let stored = #"{"macKey":"\#(key(1).base64EncodedString())","name":"Studio","pairedAt":0}"#
        let old = try LinkCoding.decode(PairedMac.self, from: Data(stored.utf8))
        XCTAssertEqual(old.zoneName, Link.zoneName)
        XCTAssertNil(old.slot)
        // And what an older app reads must not have grown keys it can't know when there is nothing to say.
        XCTAssertEqual(String(decoding: try LinkCoding.encode(old), as: UTF8.self), stored.replacingOccurrences(of: "/", with: "\\/"))
    }

    // MARK: Adding a Mac

    func testASecondMacIsAddedAndTheSameOneReplaced() {
        let a = mac(1, "Studio", slot: "one"), b = mac(2, "Laptop", slot: "two")
        let both = PairedMacs.adding(b, to: [a])
        XCTAssertEqual(both.macs, [a, b])
        XCTAssertNil(both.replaced)

        let again = mac(1, "Studio", slot: "three")
        let replaced = PairedMacs.adding(again, to: both.macs)
        XCTAssertEqual(replaced.macs, [b, again])
        XCTAssertEqual(replaced.replaced, a)
    }

    func testOnlyOneMacFitsInTheFirstZone() {
        let old = mac(1, "Studio", ownZone: nil, slot: nil)
        XCTAssertNil(PairedMacs.problem(adding: offer(2), to: [old]))
        XCTAssertNil(PairedMacs.problem(adding: offer(2, ownZone: nil), to: [mac(1, "Studio")]))
        XCTAssertNil(PairedMacs.problem(adding: offer(1, ownZone: nil), to: [old]), "the same Mac again")
        XCTAssertNotNil(PairedMacs.problem(adding: offer(2, ownZone: nil), to: [old]))
    }

    // MARK: Names

    func testMacsWithOneNameAreNumbered() {
        XCTAssertEqual(PairedMacs.name(for: offer(2, "Studio"), among: [mac(1, "Laptop")]), "Studio")
        XCTAssertEqual(PairedMacs.name(for: offer(2, "studio"), among: [mac(1, "Studio")]), "studio 2")
        XCTAssertEqual(PairedMacs.name(for: offer(3, "Studio"), among: [mac(1, "Studio"), mac(2, "Studio 2")]), "Studio 3")
        XCTAssertEqual(PairedMacs.name(for: offer(1, "Studio"), among: [mac(1, "Studio")]), "Studio", "pairing it again keeps the name")
        XCTAssertEqual(PairedMacs.name(for: offer(2, "Stu\u{200B}dio\n"), among: [mac(1, "Studio")]), "Studio 2")
        XCTAssertEqual(PairedMacs.name(for: offer(2, " "), among: []), "Mac")
    }

    func testALongNameKeepsItsNumber() {
        let long = String(repeating: "Studio ", count: 10)
        let first = PairedMacs.name(for: offer(1, long), among: [])
        let second = PairedMacs.name(for: offer(2, long), among: [mac(1, first)])
        XCTAssertNotEqual(PairedMacs.short(first), PairedMacs.short(second))
        XCTAssertTrue(PairedMacs.short(second).hasSuffix(" 2"))
        XCTAssertEqual(PairedMacs.short(second).count, 40)
        XCTAssertEqual(PairedMacs.short("Studio"), "Studio")
    }

    func testARequestIsShownUnderThePairedName() {
        func label(_ claimed: String, _ mac: PairedMac) -> String {
            let request = LinkRequest(id: UUID(), macName: claimed, created: Date(), expires: Date(), kind: "run", who: "", command: "",
                                      cwd: "", summary: "", items: [], reply: Data())
            return PairedMacs.label(request, from: mac)
        }
        XCTAssertEqual(label("Studio", mac(1, "Studio")), "Studio")
        XCTAssertEqual(label("Studio", mac(1, "Studio 2")), "Studio 2")
        XCTAssertEqual(label("Laptop", mac(1, "Studio")), "Studio (now calls itself \u{201C}Laptop\u{201D})")
        XCTAssertEqual(label("Studio", mac(1, "Studio Big")), "Studio Big (now calls itself \u{201C}Studio\u{201D})")
        XCTAssertEqual(label("", mac(1, "Studio")), "Studio")
    }

    // MARK: Cleaning up

    func testAMacWithItsOwnZoneLeavesOthersRecordsAlone() {
        let now = Date(timeIntervalSince1970: 2_000_000_000), old = now.addingTimeInterval(-100_000)
        let names = ["req-\(UUID().uuidString)", "resp-\(UUID().uuidString)", "cmd-a", "pair-a", "pairack-a", Link.modeName]
        let items = names.map { LinkCleanup.Item(name: $0, expires: old, created: old) }
        XCTAssertEqual(LinkCleanup.stale(items, pairingOnly: true, now: now), ["pair-a", "pairack-a"])
    }
}
