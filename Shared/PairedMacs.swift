import Foundation

/// The rules for one iPhone paired with several Macs. Each pairing has its own Mac key, its own
/// iPhone keys and, from the versions that know this, its own iCloud zone.
enum PairedMacs {
    /// Why the Mac that shows `offer` can't be paired next to `macs`; nil when it can. Older Macs all
    /// use one zone and would overwrite each other's remote mode there, so only one of them fits.
    static func problem(adding offer: PairOffer, to macs: [PairedMac]) -> String? {
        guard offer.ownZone != true,
              macs.contains(where: { $0.macKey != offer.macKey && $0.zoneName == Link.zoneName }) else { return nil }
        return "This iPhone already has a Mac paired by an older Keynod. Update Keynod on \(offer.macName), then show a new code there."
    }

    /// `macs` with `mac` added. A Mac paired before (the same key) is replaced, not doubled.
    static func adding(_ mac: PairedMac, to macs: [PairedMac]) -> (macs: [PairedMac], replaced: PairedMac?) {
        (macs.filter { $0.id != mac.id } + [mac], macs.first { $0.id == mac.id })
    }

    /// What the iPhone calls the Mac that shows `offer`: its own name, numbered when another paired
    /// Mac has that name already.
    static func name(for offer: PairOffer, among macs: [PairedMac]) -> String {
        let plain = clean(offer.macName)
        let base = plain.isEmpty ? "Mac" : plain
        let taken = Set(macs.filter { $0.macKey != offer.macKey }.map { $0.name.lowercased() })
        guard taken.contains(base.lowercased()) else { return base }
        return (2...).lazy.map { "\(base) \($0)" }.first { !taken.contains($0.lowercased()) }!
    }

    /// A long name cut in the middle: its end may be the number that sets two Macs apart.
    static func short(_ name: String, limit: Int = 40) -> String {
        guard name.count > limit else { return name }
        return name.prefix(limit - 13) + "\u{2026}" + name.suffix(12)
    }

    /// The name a request is shown under: always the one the iPhone gave the Mac whose key signed it.
    /// What the Mac calls itself now follows only when it differs, as its own claim.
    static func label(_ request: LinkRequest, from mac: PairedMac) -> String {
        let claimed = clean(request.macName)
        let numbered = mac.name.hasPrefix(claimed + " ") && Int(mac.name.dropFirst(claimed.count + 1)) != nil
        guard !claimed.isEmpty, claimed != clean(mac.name), !numbered else { return mac.name }
        return "\(mac.name) (now calls itself \u{201C}\(claimed)\u{201D})"
    }

    /// One line without control or invisible characters, so two names that look the same are the same.
    private static func clean(_ name: String) -> String {
        let visible = name.unicodeScalars.map { scalar -> Character in
            switch scalar.properties.generalCategory {
            case .control, .lineSeparator, .paragraphSeparator: return " "
            case .format: return "\u{0}"
            default: return Character(scalar)
            }
        }.filter { $0 != "\u{0}" }
        return String(visible).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
