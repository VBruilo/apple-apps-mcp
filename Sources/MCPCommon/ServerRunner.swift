import Foundation
import MCP

/// Runs a tools-only MCP server over stdio until the client disconnects.
/// `call` returns the tool result as text; a thrown error becomes an isError result.
public func runToolServer(
    name: String, version: String, instructions: String, tools: [Tool],
    call: @escaping @Sendable (String, Args) async throws -> String
) async throws {
    let server = Server(
        name: name, version: version, instructions: instructions,
        capabilities: .init(tools: .init(listChanged: false)))

    await server.withMethodHandler(ListTools.self) { _ in
        .init(tools: tools)
    }

    await server.withMethodHandler(CallTool.self) { params in
        do {
            let text = try await call(params.name, Args(params.arguments ?? [:]))
            return .init(content: [.text(text: text, annotations: nil, _meta: nil)], isError: false)
        } catch {
            log("\(params.name) failed: \(error)")
            return .init(content: [.text(text: "Error: \(error)", annotations: nil, _meta: nil)], isError: true)
        }
    }

    log("starting")
    try await server.start(transport: StdioTransport())
    await server.waitUntilCompleted()
    log("stopped")
}
