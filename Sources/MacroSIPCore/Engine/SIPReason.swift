import Foundation

extension Engine {
    /// `CallState.disconnected` reason of an incoming call that stopped ringing because it was
    /// answered on another device: the CANCEL carried `Reason: SIP;cause=200` (RFC 3326).
    public static let answeredElsewhereReason = "answered elsewhere"
}

/// The Reason header of a SIP request (RFC 3326): `SIP;cause=200;text="Call completed elsewhere"`,
/// possibly several values separated by commas (`Q.850;cause=16, SIP;cause=200`).
enum SIPReason {
    /// The CANCEL of a ringing call says the call was answered elsewhere: protocol SIP with
    /// cause 200 (forked call answered on another device, RFC 3326 section 2).
    static func answeredElsewhere(_ header: String?) -> Bool {
        guard let header else { return false }
        return values(header).contains { $0.protocol == "sip" && $0.cause == 200 }
    }

    /// Protocol (lowercased) and cause of each value of the header.
    static func values(_ header: String) -> [(protocol: String, cause: Int?)] {
        splitOutsideQuotes(header, on: ",").compactMap { value in
            let parts = splitOutsideQuotes(value, on: ";").map { $0.trimmingCharacters(in: .whitespaces) }
            guard let proto = parts.first, !proto.isEmpty else { return nil }
            var cause: Int?
            for p in parts.dropFirst() {
                let kv = p.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                if kv.count == 2, kv[0].lowercased() == "cause" { cause = Int(kv[1]) }
            }
            return (proto.lowercased(), cause)
        }
    }

    /// Splits on `separator` except inside a quoted string (the `text` parameter may contain commas).
    private static func splitOutsideQuotes(_ s: String, on separator: Character) -> [String] {
        var out: [String] = []
        var current = ""
        var quoted = false
        var escaped = false
        for ch in s {
            if escaped { current.append(ch); escaped = false; continue }
            if quoted && ch == "\\" { current.append(ch); escaped = true; continue }
            if ch == "\"" { quoted.toggle() }
            if ch == separator && !quoted {
                out.append(current)
                current = ""
            } else {
                current.append(ch)
            }
        }
        out.append(current)
        return out
    }
}
