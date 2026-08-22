import Foundation

public enum XMLUtil {
    public static func escape(_ string: String) -> String {
        var result = ""
        result.reserveCapacity(string.count)
        for ch in string {
            switch ch {
            case "&": result.append("&amp;")
            case "<": result.append("&lt;")
            case ">": result.append("&gt;")
            case "\"": result.append("&quot;")
            case "'": result.append("&apos;")
            default: result.append(ch)
            }
        }
        return result
    }

    /// Extracts the inner text of an XML element, ignoring optional namespace prefixes.
    public static func extract(tag: String, from xml: String) -> String? {
        let escaped = NSRegularExpression.escapedPattern(for: tag)
        let pattern = "<(?:[\\w.-]+:)?\(escaped)(?:\\s[^>]*)?>([\\s\\S]*?)</(?:[\\w.-]+:)?\(escaped)>"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let range = NSRange(xml.startIndex..., in: xml)
        guard let match = regex.firstMatch(in: xml, range: range),
              let inner = Range(match.range(at: 1), in: xml)
        else { return nil }
        return String(xml[inner]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func extractInt(tag: String, from xml: String, default defaultValue: Int) -> Int {
        guard let raw = extract(tag: tag, from: xml), let value = Int(raw) else {
            return defaultValue
        }
        return value
    }
}
