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
        Reminders: write a short, actionable title. Short notes are welcome when they help
        (what exactly to do, e.g. which problems or pages), but keep them to 1-2 short lines:
        no long explanations, plans or background.
        Never put advice or coaching in a reminder: no tips, priorities or weak spots
        ("focus on X", "weak topics: ..."), no fallback hints ("if stuck, ..."),
        no lifestyle or behaviour instructions ("nothing new in the evening", "go to bed early"),
        and no file paths or where materials are stored (the user knows that).
        If a task has several steps or topics, create one reminder per step instead of one long note.
        Before creating reminders, ALWAYS get the context first: call reminders_list (for the target list)
        and reminders_list_tags, and look at what already exists.
        - Do not create a reminder that an existing one already covers, especially recurring ones
          (e.g. a daily "Flashcards" reminder already covers Anki reviews). Update existing ones instead.
        - Put each new reminder exactly where similar ones are: same list, same parent and same tags.
          If the existing reminders for a course or project are subtasks of a reminder for that course
          (e.g. "Introduction to Algorithms" #I2A), create the new one as a subtask of it (parent)
          with the same tag, never as a loose top-level reminder.
        - Never invent a new tag or parent when an existing one fits.
        """,
    tools: ToolCatalog.tools,
    call: { name, args in try await ToolCatalog.call(name, args, service) }
)
