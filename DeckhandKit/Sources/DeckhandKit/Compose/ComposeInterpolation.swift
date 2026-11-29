import Foundation

/// Compose's variable substitution, for reading image names such as `immich:${IMMICH_VERSION:-release}`.
public enum ComposeInterpolation {
    /// Replaces `$VAR`, `${VAR}`, `${VAR:-default}`, `${VAR-default}` (and `${VAR:?…}`/`${VAR?…}`,
    /// which just use the value) from `environment`; `$$` is a literal `$`. Unset variables become
    /// empty, as in Compose.
    public static func resolve(_ text: String, environment: [String: String]) -> String {
        var output = ""
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            guard character == "$" else {
                output.append(character)
                index = text.index(after: index)
                continue
            }
            let next = text.index(after: index)
            guard next < text.endIndex else { output.append("$"); break }
            if text[next] == "$" {
                output.append("$")
                index = text.index(after: next)
            } else if text[next] == "{", let close = text[next...].firstIndex(of: "}") {
                let body = String(text[text.index(after: next)..<close])
                output += expand(body, environment)
                index = text.index(after: close)
            } else {
                let name = text[next...].prefix { $0.isLetter || $0.isNumber || $0 == "_" }
                if name.isEmpty {
                    output.append("$")
                    index = next
                } else {
                    output += environment[String(name)] ?? ""
                    index = text.index(next, offsetBy: name.count)
                }
            }
        }
        return output
    }

    private static func expand(_ body: String, _ environment: [String: String]) -> String {
        for (separator, needsValue) in [(":-", true), ("-", false), (":?", true), ("?", false)] {
            guard let range = body.range(of: separator) else { continue }
            let name = String(body[..<range.lowerBound])
            let fallback = String(body[range.upperBound...])
            let value = environment[name]
            let isSet = needsValue ? !(value ?? "").isEmpty : value != nil
            if separator.contains("?") { return value ?? "" }
            return isSet ? (value ?? "") : resolve(fallback, environment: environment)
        }
        return environment[body] ?? ""
    }
}
