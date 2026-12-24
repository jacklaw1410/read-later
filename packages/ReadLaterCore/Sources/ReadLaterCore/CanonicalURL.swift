import Foundation

public enum CanonicalURL {
    public static func canonicalize(_ raw: String) -> String {
        guard var parts = URLComponents(string: raw),
            let scheme = parts.scheme, !scheme.isEmpty,
            let host = parts.host, !host.isEmpty
        else { return raw }
        parts.scheme = scheme.lowercased()
        parts.host = host.lowercased()
        if (parts.scheme == "http" && parts.port == 80)
            || (parts.scheme == "https" && parts.port == 443)
        {
            parts.port = nil
        }
        parts.fragment = nil
        if let rawQuery = parts.percentEncodedQuery {
            let pairs = rawQuery.split(separator: "&", omittingEmptySubsequences: false).compactMap { part -> (name: String, value: String, raw: String)? in
                guard !part.isEmpty else { return nil }
                let piece = String(part)
                if let eq = piece.firstIndex(of: "=") {
                    let nameRaw = String(piece[..<eq])
                    let valueRaw = String(piece[piece.index(after: eq)...])
                    let name = nameRaw.removingPercentEncoding ?? nameRaw
                    let value = valueRaw.removingPercentEncoding ?? valueRaw
                    return (name, value, normalizeEncoding(piece))
                }
                let name = piece.removingPercentEncoding ?? piece
                return (name, "", normalizeEncoding(piece))
            }
            let kept = pairs.filter {
                !isTrackingParam($0.name) && !($0.name.isEmpty && $0.value.isEmpty)
            }
            .sorted {
                if $0.name != $1.name { return $0.name < $1.name }
                return $0.value < $1.value
            }
            parts.percentEncodedQuery = kept.isEmpty ? nil : kept.map(\.raw).joined(separator: "&")
        }
        return parts.string ?? raw
    }

    public static func normalizeEncoding(_ pair: String) -> String {
        var out = ""
        out.reserveCapacity(pair.count)
        let chars = Array(pair)
        var i = 0
        while i < chars.count {
            if chars[i] == "%", i + 2 < chars.count,
               let byte = UInt8(String(chars[i + 1...i + 2]), radix: 16) {
                let scalar = Unicode.Scalar(byte)
                if scalar == "-" || scalar == "." || scalar == "_" || scalar == "~"
                    || (scalar.value >= 48 && scalar.value <= 57)
                    || (scalar.value >= 65 && scalar.value <= 90)
                    || (scalar.value >= 97 && scalar.value <= 122) {
                    out.append(Character(scalar))
                } else {
                    out.append("%" + String(chars[i + 1...i + 2]).uppercased())
                }
                i += 3
                continue
            }
            out.append(chars[i])
            i += 1
        }
        return out
    }

    public static func canonicalize(_ url: URL) -> URL {
        URL(string: canonicalize(url.absoluteString)) ?? url
    }

    private static func isTrackingParam(_ name: String) -> Bool {
        let n = name.lowercased()
        if n.hasPrefix("utm_") { return true }
        switch n {
        case "fbclid", "gclid", "igshid", "source", "ref":
            return true
        default:
            return false
        }
    }
}
