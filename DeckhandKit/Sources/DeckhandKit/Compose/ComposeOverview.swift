import Foundation

/// A light read of a compose file for display (service names, images, ports).
/// Not a YAML parser: it understands the block style Dockge writes and degrades
/// gracefully (unknown shapes just yield fewer details).
public struct ComposeOverview: Sendable, Hashable {
    public struct Service: Sendable, Hashable, Identifiable {
        public var name: String
        public var image: String?
        public var ports: [String]
        public var id: String { name }

        public init(name: String, image: String? = nil, ports: [String] = []) {
            self.name = name
            self.image = image
            self.ports = ports
        }
    }

    public var services: [Service]

    public init(services: [Service]) { self.services = services }

    public init(yaml: String) {
        var services: [Service] = []
        var inServices = false
        var serviceIndent: Int?
        var current: Service?
        var inPorts = false
        var portsIndent = 0

        func flush() {
            if let current { services.append(current) }
            current = nil
        }

        for rawLine in yaml.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = rawLine.replacingOccurrences(of: "\t", with: "  ")
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            let indent = line.prefix(while: { $0 == " " }).count

            if indent == 0 {
                flush()
                inServices = trimmed.hasPrefix("services:")
                serviceIndent = nil
                inPorts = false
                continue
            }
            guard inServices else { continue }

            if serviceIndent == nil { serviceIndent = indent }
            if indent == serviceIndent, trimmed.hasSuffix(":") {
                flush()
                current = Service(name: Self.unquote(String(trimmed.dropLast())))
                inPorts = false
                continue
            }
            guard current != nil, let serviceIndent, indent > serviceIndent else { continue }

            if inPorts {
                if indent > portsIndent, trimmed.hasPrefix("-") {
                    let port = Self.unquote(trimmed.dropFirst().trimmingCharacters(in: .whitespaces))
                    if !port.isEmpty { current?.ports.append(port) }
                    continue
                }
                inPorts = false
            }
            if let value = Self.value(of: "image", in: trimmed) {
                current?.image = value
            } else if trimmed == "ports:" {
                inPorts = true
                portsIndent = indent
            }
        }
        flush()
        self.services = services
    }

    private static func value(of key: String, in line: String) -> String? {
        guard line.hasPrefix(key + ":") else { return nil }
        let value = line.dropFirst(key.count + 1).trimmingCharacters(in: .whitespaces)
        return value.isEmpty ? nil : unquote(value)
    }

    private static func unquote(_ text: String) -> String {
        var text = text
        if let hash = text.range(of: " #") { text = String(text[..<hash.lowerBound]) }
        text = text.trimmingCharacters(in: .whitespaces)
        if text.count >= 2, let first = text.first, first == text.last, first == "\"" || first == "'" {
            text = String(text.dropFirst().dropLast())
        }
        return text
    }
}

/// Variables in a `.env` file, in order. Comments and blank lines are skipped.
public struct EnvFile: Sendable, Hashable {
    public struct Variable: Sendable, Hashable, Identifiable {
        public var key: String
        public var value: String
        public var id: String { key }
    }

    public var variables: [Variable]

    public init(_ text: String) {
        variables = text.split(separator: "\n").compactMap { rawLine in
            var line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { return nil }
            if line.hasPrefix("export ") { line = String(line.dropFirst(7)) }
            guard let equals = line.firstIndex(of: "=") else { return nil }
            let key = line[..<equals].trimmingCharacters(in: .whitespaces)
            var value = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            if value.count >= 2, let first = value.first, first == value.last, first == "\"" || first == "'" {
                value = String(value.dropFirst().dropLast())
            }
            return key.isEmpty ? nil : Variable(key: key, value: value)
        }
    }
}
