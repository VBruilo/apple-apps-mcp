import Foundation
import MCPCommon

let service = EventKitService()

try await runToolServer(
    name: "reminders-calendar",
    version: "1.0.0",
    instructions: """
        Local access to Apple Reminders and Calendar on this Mac.
        Address reminders and events by the id from the list tools, never by title.
        Dates: 'YYYY-MM-DD' is all-day, 'YYYY-MM-DD HH:mm' is local time.
        """,
    tools: ToolCatalog.tools,
    call: { name, args in try await ToolCatalog.call(name, args, service) }
)
