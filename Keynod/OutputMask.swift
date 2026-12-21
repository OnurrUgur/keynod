import Foundation

/// What `keynod run` hides from output that is not a terminal (a pipe or a file: Claude Code's
/// Bash tool, `keynod mcp`, a log): every concealed value it released, each line of a multi-line
/// value, and the value in common encodings, all replaced with `<concealed>`.
///
/// The encodings are the ones a command prints without being asked to hide anything:
/// base64 and base64url at each of the three byte alignments a value can have inside a longer
/// encoded stream (so `printenv | base64` is caught as well as `echo -n "$KEY" | base64`),
/// percent-encoding as URL libraries write it, hex, and the value inside a JSON string.
///
/// A guardrail against accidents, not a boundary: a command can still encode a value another
/// way, wrap or split it across lines, or write it somewhere else (see SECURITY.md).
enum OutputMask {
    static let marker = Data("<concealed>".utf8)

    /// Encoded forms are added only for values of at least this many bytes, and only when the
    /// encoded text is at least this long: shorter ones would hide ordinary output.
    static let minimumEncodedLength = 6
    /// Each line of a multi-line value is also hidden on its own from this length.
    static let minimumLineLength = 4

    /// Everything to hide for one concealed value, without repeats.
    static func needles(for value: Data) -> [Data] {
        var result: [Data] = []
        func add(_ needle: Data) {
            if !needle.isEmpty, !result.contains(needle) { result.append(needle) }
        }
        let whole = trimmed(value)
        add(whole)
        for line in value.split(separator: 0x0A) {
            let part = trimmed(Data(line))
            if part.count >= minimumLineLength { add(part) }
        }
        guard whole.count >= minimumEncodedLength else { return result }
        for text in encodings(of: whole) where text.utf8.count >= minimumEncodedLength {
            add(Data(text.utf8))
        }
        return result
    }

    /// `data` with every needle replaced by the marker, longest needles first.
    static func mask(_ data: Data, needles: [Data]) -> Data {
        guard !needles.isEmpty else { return data }
        var out = data
        for needle in needles.sorted(by: { $0.count > $1.count }) where !needle.isEmpty {
            var searchStart = out.startIndex
            while let range = out.range(of: needle, in: searchStart..<out.endIndex) {
                out.replaceSubrange(range, with: marker)
                searchStart = range.lowerBound + marker.count
            }
        }
        return out
    }

    // MARK: Encodings

    /// The encoded forms of `value` that differ from the value itself.
    static func encodings(of value: Data) -> [String] {
        var texts: [String] = []
        for shift in 0..<3 {
            let standard = base64(value, shift: shift)
            texts.append(standard)
            texts.append(base64URL(standard))
        }
        texts += percentEncodings(of: value)
        let hex = value.map { String(format: "%02x", $0) }.joined()
        texts += [hex, hex.uppercased()]
        texts += jsonStrings(of: value)
        let raw = String(data: value, encoding: .utf8)
        var seen = Set<String>()
        return texts.filter { !$0.isEmpty && $0 != raw && seen.insert($0).inserted }
    }

    /// The part of the base64 encoding of `value` that is the same wherever the value sits in a
    /// longer stream, given that the bytes before it leave `shift` (0, 1 or 2) bytes in its first
    /// three-byte group: characters that also depend on bytes before or after the value are dropped.
    static func base64(_ value: Data, shift: Int) -> String {
        precondition((0..<3).contains(shift))
        var padded = Data(repeating: 0, count: shift)
        padded.append(value)
        let encoded = Array(padded.base64EncodedString().utf8)
        // Each character holds 6 bits: the first n*8/6 depend on the known bytes only.
        let determined = padded.count * 4 / 3
        // With 1 unknown byte before, the first 2 characters include its bits; with 2, the first 3.
        let dropFront = [0, 2, 3][shift]
        guard determined > dropFront, determined <= encoded.count else { return "" }
        return String(decoding: encoded[dropFront..<determined], as: UTF8.self)
    }

    static func base64URL(_ standard: String) -> String {
        standard.replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
    }

    /// Percent-encoding as common libraries write it: everything but RFC 3986's unreserved
    /// characters (upper- and lowercase hex), JavaScript's `encodeURIComponent` (also keeps
    /// `!'()*`), Python's `quote` (also keeps `/`), and form encoding (space as `+`).
    static func percentEncodings(of value: Data) -> [String] {
        let unreserved = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~".utf8)
        func encode(keeping extra: String = "", space: String? = nil, lowercase: Bool = false) -> String {
            let keep = unreserved.union(extra.utf8)
            var out = ""
            for byte in value {
                if keep.contains(byte) {
                    out.unicodeScalars.append(Unicode.Scalar(byte))
                } else if byte == 0x20, let space {
                    out += space
                } else {
                    out += String(format: lowercase ? "%%%02x" : "%%%02X", byte)
                }
            }
            return out
        }
        return [encode(), encode(lowercase: true), encode(keeping: "!'()*"), encode(keeping: "/"), encode(space: "+")]
    }

    /// The value as it appears between the quotes of a JSON string, with `/` as it is and as `\/`.
    static func jsonStrings(of value: Data) -> [String] {
        guard let text = String(data: value, encoding: .utf8) else { return [] }
        var out = ""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if scalar.value < 0x20 {
                    out += String(format: "\\u%04x", scalar.value)
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        return [out, out.replacingOccurrences(of: "/", with: "\\/")]
    }

    private static func trimmed(_ data: Data) -> Data {
        var d = data
        while let last = d.last, last == 0x0A || last == 0x0D || last == 0x20 { d.removeLast() }
        while let first = d.first, first == 0x0A || first == 0x0D || first == 0x20 { d.removeFirst() }
        return d
    }
}
