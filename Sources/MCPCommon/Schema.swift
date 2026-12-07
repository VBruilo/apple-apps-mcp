import MCP

/// Builders for JSON Schemas of tool inputs.
public enum Schema {
    public static func object(_ properties: [String: Value], required: [String] = []) -> Value {
        .object([
            "type": "object",
            "properties": .object(properties),
            "required": .array(required.map { .string($0) }),
            "additionalProperties": false,
        ])
    }

    public static func string(_ description: String) -> Value {
        .object(["type": "string", "description": .string(description)])
    }

    public static func choice(_ values: [String], _ description: String) -> Value {
        .object(["type": "string", "enum": .array(values.map { .string($0) }), "description": .string(description)])
    }

    public static func boolean(_ description: String) -> Value {
        .object(["type": "boolean", "description": .string(description)])
    }

    public static func integer(_ description: String, max: Int = 1000) -> Value {
        .object(["type": "integer", "minimum": 1, "maximum": .int(max), "description": .string(description)])
    }

    public static func stringArray(_ description: String) -> Value {
        .object(["type": "array", "items": ["type": "string"], "description": .string(description)])
    }
}

public extension Tool.Annotations {
    static let readOnly = Tool.Annotations(readOnlyHint: true, destructiveHint: false, openWorldHint: false)
    static let write = Tool.Annotations(readOnlyHint: false, destructiveHint: false, openWorldHint: false)
    static let destructive = Tool.Annotations(readOnlyHint: false, destructiveHint: true, openWorldHint: false)
}
