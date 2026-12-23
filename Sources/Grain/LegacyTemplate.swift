import Foundation

// Lightroom's legacy format uses a Lua table literal. Accept only the data
// subset emitted by Develop presets. There is no interpreter or name lookup.
struct LegacyTemplate {
    enum Value {
        case scalar(String)
        case table(fields: [String: Value], items: [Value])

        var text: String? {
            if case .scalar(let value) = self { return value }
            return nil
        }

        var fields: [String: Value]? {
            if case .table(let fields, let items) = self, items.isEmpty { return fields }
            return nil
        }

        var points: [(UInt8, UInt8)]? {
            guard case .table(let fields, let items) = self, fields.isEmpty,
                  (4...512).contains(items.count), items.count.isMultiple(of: 2) else { return nil }
            var pairs = [(UInt8, UInt8)]()
            for i in stride(from: 0, to: items.count, by: 2) {
                guard let sx = items[i].text, let x = UInt8(sx),
                      let sy = items[i+1].text, let y = UInt8(sy) else { return nil }
                pairs.append((x, y))
            }
            return pairs
        }
    }

    let title: String?
    let settings: [String: Value]

    init(_ data: Data) throws {
        var reader = Reader(bytes: Array(data))
        let root = try reader.read()
        guard root["type"]?.text == "Develop",
              let settings = root["value"]?.fields?["settings"]?.fields, !settings.isEmpty else {
            throw Failure("Expected a Lightroom Develop preset.")
        }
        title = root["title"]?.text ?? root["internalName"]?.text
        self.settings = settings
    }

    private struct Reader {
        let bytes: [UInt8]
        var index = 0
        var count = 0
        let invalid = Failure("Malformed Lightroom Develop preset.")

        // NUL is excluded by the shared file reader.
        var next: UInt8 { index < bytes.count ? bytes[index] : 0 }

        mutating func take(_ character: Unicode.Scalar) -> Bool {
            guard next == character.value else { return false }
            index += 1
            return true
        }

        mutating func whitespace() {
            while true {
                if next == 32 || (9...13).contains(next) {
                    index += 1
                } else if bytes[index...].starts(with: "--".utf8) {
                    // Support line comments only. Leave block openers for the
                    // caller to reject instead of treating their body as data.
                    guard !bytes[index...].starts(with: "--[".utf8) else { return }
                    while next != 0 && next != 10 && next != 13 { index += 1 }
                } else { return }
            }
        }

        mutating func read() throws -> [String: Value] {
            if bytes.starts(with: [0xef, 0xbb, 0xbf]) { index += 3 }
            whitespace()
            guard take("s") else { throw invalid }
            whitespace()
            guard take("=") else { throw invalid }
            whitespace()
            guard let fields = try table(depth: 0).fields else { throw invalid }
            whitespace()
            if take(";") { whitespace() }
            guard index == bytes.count else { throw invalid }
            return fields
        }

        var letter: Bool { (65...90).contains(next) || (97...122).contains(next) || next == 95 }
        var digit: Bool { (48...57).contains(next) }
        var quoted: Bool { next == 34 || next == 39 }

        mutating func table(depth: Int) throws -> Value {
            guard depth < 32, take("{") else { throw invalid }
            var fields = [String: Value]()
            var items = [Value]()
            whitespace()
            while !take("}") {
                count += 1
                guard count <= 100_000 else { throw invalid }
                var key: String?
                if take("[") {
                    whitespace()
                    key = try string()
                    whitespace()
                    guard take("]") else { throw invalid }
                } else if letter {
                    let start = index
                    while letter || digit { index += 1 }
                    key = String(decoding: bytes[start..<index], as: UTF8.self)
                }
                if let key, key == "true" || key == "false" {
                    items.append(.scalar(key))
                } else if let key {
                    whitespace()
                    guard fields[key] == nil, take("=") else { throw invalid }
                    whitespace()
                    fields[key] = try value(depth: depth)
                } else {
                    items.append(try value(depth: depth))
                }
                whitespace()
                if take("}") { break }
                guard take(",") || take(";") else { throw invalid }
                whitespace()
            }
            return .table(fields: fields, items: items)
        }

        mutating func value(depth: Int) throws -> Value {
            if next == UInt8(ascii: "{") { return try table(depth: depth + 1) }
            if quoted { return .scalar(try string()) }
            let start = index
            while digit || letter || "+-.".utf8.contains(next) {
                guard index - start < 128 else { throw invalid }
                if bytes[index...].starts(with: "--".utf8) { break }
                index += 1
            }
            let token = String(decoding: bytes[start..<index], as: UTF8.self)
            if token == "true" || token == "false" { return .scalar(token) }
            guard let number = Double(token), number.isFinite else { throw invalid }
            return .scalar(token)
        }

        mutating func string() throws -> String {
            guard quoted else { throw invalid }
            let quote = next
            index += 1
            var result = [UInt8]()
            while next != quote {
                guard next != 0, next != 10, next != 13 else { throw invalid }
                if take("\\") {
                    if digit {
                        // Lua decimal escapes encode bytes, including UTF-8 sequences.
                        var value = 0
                        for _ in 0..<3 where digit {
                            value = value * 10 + Int(next - 48)
                            index += 1
                        }
                        guard (1...255).contains(value) else { throw invalid }
                        result.append(UInt8(value))
                        continue
                    }
                    switch next {
                    case 34, 39, 92: result.append(next)
                    case UInt8(ascii: "n"), 10: result.append(10)
                    case UInt8(ascii: "r"): result.append(13)
                    case UInt8(ascii: "t"): result.append(9)
                    default: throw invalid
                    }
                } else { result.append(next) }
                index += 1
            }
            index += 1
            guard let string = String(bytes: result, encoding: .utf8) else { throw invalid }
            return string
        }
    }
}
