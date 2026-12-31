import Foundation

/// Reads the values that PluginLua.c copied from Lua.
nonisolated struct PluginValueReader {
    private var values: UnsafeBufferPointer<PluginLuaValue>.Iterator

    /// The arguments of a command. No arguments are the same as an empty table.
    static func arguments(_ values: UnsafeBufferPointer<PluginLuaValue>) throws(CommandArgumentError) -> JSON {
        var reader = Self(values: values.makeIterator())
        let json = try reader.read(at: "arguments", depth: 1)
        return json == .null ? .object([:]) : json
    }

    private mutating func read(at path: String, depth: Int) throws(CommandArgumentError) -> JSON {
        func problem(_ text: String) -> CommandArgumentError { CommandArgumentError(reason: "\(path) \(text)") }
        guard let value = values.next() else { throw problem("is incomplete") }
        switch value.kind {
        case PluginLuaNil: return .null
        case PluginLuaBoolean: return .bool(value.boolean)
        case PluginLuaInteger: return .integer(value.integer)
        case PluginLuaNumber:
            guard value.number.isFinite else { throw problem("isn't a finite number") }
            return .number(value.number)
        case PluginLuaString:
            guard let text = String(validating: UnsafeRawBufferPointer(start: value.text.bytes, count: value.text.length), as: UTF8.self)
            else { throw problem("isn't valid UTF-8") }
            return .string(text)
        case PluginLuaTable: return try readFields(of: value, at: path, depth: depth)
        default: throw problem("is a \(String(value.text))")
        }
    }

    private mutating func readFields(of table: PluginLuaValue, at path: String, depth: Int) throws(CommandArgumentError) -> JSON {
        guard depth <= Int(PluginLuaMaxDepth) else {
            throw CommandArgumentError(reason: "arguments has tables nested more than \(PluginLuaMaxDepth) levels deep")
        }
        var fields: [String: JSON] = [:]
        var items: [Int64: JSON] = [:]
        for _ in 0..<table.integer {
            switch try read(at: "a key of \(path)", depth: depth + 1) {
            case .string(let name): fields[name] = try read(at: "\(path).\(name)", depth: depth + 1)
            case .integer(let index): items[index] = try read(at: "\(path)[\(index)]", depth: depth + 1)
            default: throw CommandArgumentError(reason: "\(path) has a key that is neither a name nor a position")
            }
        }
        if items.isEmpty { return .object(fields) }
        guard fields.isEmpty else { throw CommandArgumentError(reason: "\(path) mixes a list with named fields") }
        let list = (1...Int64(items.count)).compactMap { items[$0] }
        guard list.count == items.count else { throw CommandArgumentError(reason: "\(path) is a list with missing items") }
        return .array(list)
    }
}

/// Owns the values that PluginLua.c reads after a callback has returned.
nonisolated final class PluginLuaResult {
    private let texts: [NSData]
    private let values: UnsafeMutableBufferPointer<PluginLuaValue>
    let start: UnsafePointer<PluginLuaValue>

    init(_ json: JSON) {
        var encoder = Encoder()
        encoder.add(json)
        texts = encoder.texts
        values = .allocate(capacity: encoder.values.count)
        _ = values.initialize(from: encoder.values)
        // There is at least the value of json itself.
        start = UnsafePointer(values.baseAddress!)
    }

    deinit { values.deallocate() }

    private struct Encoder {
        var values: [PluginLuaValue] = []
        /// Keep the text of the values in place.
        var texts: [NSData] = []

        /// A null in a table is left out, because a Lua table can't have one.
        mutating func add(_ json: JSON) {
            var value = PluginLuaValue()
            switch json {
            case .null: value.kind = PluginLuaNil
            case .bool(let bool):
                value.kind = PluginLuaBoolean
                value.boolean = bool
            case .integer(let integer):
                value.kind = PluginLuaInteger
                value.integer = integer
            case .number(let number):
                value.kind = PluginLuaNumber
                value.number = number
            case .string(let string):
                let text = NSData(data: Data(string.utf8))
                texts.append(text)
                value.kind = PluginLuaString
                value.text = PluginLuaText(bytes: text.bytes.assumingMemoryBound(to: CChar.self), length: text.length)
            case .array(let items):
                return addTable(items.enumerated().map { (.integer(Int64($0.offset + 1)), $0.element) })
            case .object(let fields):
                return addTable(fields.map { (.string($0.key), $0.value) })
            }
            values.append(value)
        }

        private mutating func addTable(_ fields: [(key: JSON, value: JSON)]) {
            let present = fields.filter { $0.value != .null }
            var table = PluginLuaValue()
            table.kind = PluginLuaTable
            table.integer = Int64(present.count)
            values.append(table)
            for field in present {
                add(field.key)
                add(field.value)
            }
        }
    }
}

extension String {
    nonisolated init(_ text: PluginLuaText) {
        self.init(decoding: UnsafeRawBufferPointer(start: text.bytes, count: text.length), as: UTF8.self)
    }
}
