import Foundation
import MCP

let service = EventKitService()

let server = Server(
    name: "reminders-calendar",
    version: "1.0.0",
    instructions: """
        Local access to Apple Reminders and Calendar on this Mac.
        Address reminders and events by the id from the list tools, never by title.
        Dates: 'YYYY-MM-DD' is all-day, 'YYYY-MM-DD HH:mm' is local time.
        """,
    capabilities: .init(tools: .init(listChanged: false))
)

await server.withMethodHandler(ListTools.self) { _ in
    .init(tools: ToolCatalog.tools)
}

await server.withMethodHandler(CallTool.self) { params in
    do {
        let text = try await ToolCatalog.call(params.name, Args(params.arguments ?? [:]), service)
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
