import Foundation

/// Says what is wrong with a command's arguments.
nonisolated struct CommandArgumentError: Error, Equatable {
    let reason: String
}

/// Converts a command's arguments between their type and the JSON that a plugin's table becomes.
nonisolated enum CommandArguments {
    static func encode(_ arguments: some Encodable) throws -> JSON {
        try JSONDecoder().decode(JSON.self, from: JSONEncoder().encode(arguments))
    }

    static func decode<Arguments: Codable>(_ type: Arguments.Type, from json: JSON) throws(CommandArgumentError) -> Arguments {
        guard case .object = json else {
            throw CommandArgumentError(reason: "The arguments must be a table with named fields.")
        }
        var json = json
        while true {
            do {
                let arguments = try decodeOnce(type, from: json)
                if let unknown = unknownField(in: json, known: try encode(arguments), at: []) {
                    throw CommandArgumentError(reason: "There is no argument “\(name(of: unknown))”.")
                }
                return arguments
            } catch let error as CommandArgumentError {
                throw error
            } catch DecodingError.typeMismatch(_, let context) {
                let path = json.path(context.codingPath)
                guard json.value(at: path[...]) == .object([:]) else { throw problem(context, at: path) }
                // A Lua table without fields doesn't say that it is a list.
                json = json.replacing(path[...], with: .array([]))
            } catch DecodingError.keyNotFound(let key, let context) {
                throw CommandArgumentError(reason: "“\(name(of: json.path(context.codingPath + [key])))” is missing.")
            } catch DecodingError.valueNotFound(_, let context) {
                throw problem(context, at: json.path(context.codingPath))
            } catch DecodingError.dataCorrupted(let context) {
                throw context.codingPath.isEmpty ? unfitNumber(context, in: json, for: type)
                    : problem(context, at: json.path(context.codingPath))
            } catch {
                throw CommandArgumentError(reason: error.localizedDescription)
            }
        }
    }

    private static func decodeOnce<Arguments: Decodable>(_ type: Arguments.Type, from json: JSON) throws -> Arguments {
        try JSONDecoder().decode(type, from: JSONEncoder().encode(json))
    }

    private static func problem(_ context: DecodingError.Context, at path: [JSONField]) -> CommandArgumentError {
        let description = (context.underlyingError as NSError?)?.userInfo[NSDebugDescriptionErrorKey] as? String
            ?? context.debugDescription
        return CommandArgumentError(reason: path.isEmpty ? description : "“\(name(of: path))”: \(description)")
    }

    /// JSONDecoder doesn't say where a number is that doesn't fit its type, such as 1.5 for an integer. Replaces the
    /// numbers one by one until that error is gone.
    private static func unfitNumber<Arguments: Decodable>(
        _ context: DecodingError.Context, in json: JSON, for type: Arguments.Type
    ) -> CommandArgumentError {
        var json = json, context = context
        for path in json.numbers() {
            json = json.replacing(path[...], with: .integer(0))
            do {
                _ = try decodeOnce(type, from: json)
            } catch DecodingError.dataCorrupted(let remaining) where remaining.codingPath.isEmpty {
                context = remaining
                continue
            } catch {}
            return problem(context, at: path)
        }
        return problem(context, at: [])
    }

    /// The first field of json that isn't in known, which was encoded from what json became.
    private static func unknownField(in json: JSON, known: JSON, at path: [JSONField]) -> [JSONField]? {
        switch (json, known) {
        case (.object(let fields), .object(let known)):
            for (key, value) in fields.sorted(by: { $0.key < $1.key }) {
                let path = path + [.name(key)]
                guard let other = known[key] else { return path }
                if let unknown = unknownField(in: value, known: other, at: path) { return unknown }
            }
        case (.array(let items), .array(let known)):
            for (index, (item, other)) in zip(items, known).enumerated() {
                if let unknown = unknownField(in: item, known: other, at: path + [.item(index)]) { return unknown }
            }
        default: break
        }
        return nil
    }

    /// Items are counted from 1, as in Lua.
    private static func name(of path: [JSONField]) -> String {
        path.reduce("") { name, field in
            switch field {
            case .name(let key): name.isEmpty ? key : "\(name).\(key)"
            case .item(let index): "\(name)[\(index + 1)]"
            }
        }
    }
}

private nonisolated enum JSONField {
    case name(String), item(Int)
}

private nonisolated extension JSON {
    /// A key of a dictionary can look like an index, so only the value tells the two apart.
    func path(_ codingPath: [any CodingKey]) -> [JSONField] {
        var value = self
        return codingPath.map { key in
            if case .array(let items) = value, let index = key.intValue {
                value = items.indices.contains(index) ? items[index] : .null
                return .item(index)
            }
            value = value[key.stringValue]
            return .name(key.stringValue)
        }
    }

    func value(at path: ArraySlice<JSONField>) -> JSON {
        path.reduce(self) { value, field in
            switch field {
            case .name(let key): value[key]
            case .item(let index): value.elements?[index] ?? .null
            }
        }
    }

    func replacing(_ path: ArraySlice<JSONField>, with new: JSON) -> JSON {
        switch (path.first, self) {
        case (nil, _): return new
        case (.name(let key), .object(var fields)):
            fields[key] = fields[key]?.replacing(path.dropFirst(), with: new)
            return .object(fields)
        case (.item(let index), .array(var items)):
            items[index] = items[index].replacing(path.dropFirst(), with: new)
            return .array(items)
        default: return self
        }
    }

    /// The paths of the numbers in it.
    func numbers() -> [[JSONField]] {
        switch self {
        case .integer, .number: [[]]
        case .object(let fields):
            fields.sorted { $0.key < $1.key }.flatMap { key, value in value.numbers().map { [.name(key)] + $0 } }
        case .array(let items):
            items.enumerated().flatMap { index, item in item.numbers().map { [.item(index)] + $0 } }
        default: []
        }
    }
}
