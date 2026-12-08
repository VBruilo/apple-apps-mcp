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
        Reminders: write a short, actionable title. Notes are optional and at most 1-2 short lines,
        only what is needed to do the task: no explanations, plans or background.
        Never put advice or coaching in a reminder: no tips, priorities or weak spots
        ("focus on X", "weak topics: ..."), no fallback hints ("if stuck, ..."),
        no lifestyle or behaviour instructions ("nothing new in the evening", "go to bed early"),
        and no file paths or where materials are stored (the user knows that).
        If a task has several steps or topics, create one reminder per step instead of one long note.
        """,
    tools: ToolCatalog.tools,
    call: { name, args in try await ToolCatalog.call(name, args, service) }
)
