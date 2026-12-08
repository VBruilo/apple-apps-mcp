import Foundation
import MCP
import MCPCommon

// MARK: - Schema helpers

private func object(_ p: [String: Value], required: [String] = []) -> Value { Schema.object(p, required: required) }
private func string(_ d: String) -> Value { Schema.string(d) }
private func choice(_ v: [String], _ d: String) -> Value { Schema.choice(v, d) }
private func boolean(_ d: String) -> Value { Schema.boolean(d) }
private func integer(_ d: String) -> Value { Schema.integer(d) }
private func strings(_ d: String) -> Value { Schema.stringArray(d) }

private let readOnly = Tool.Annotations.readOnly
private let write = Tool.Annotations.write
private let destructive = Tool.Annotations.destructive

private let dateHelp = "Format: " + Dates.accepted + "."
private let clearHelp = " Pass an empty string or null to clear it."
private let tagsHelp =
    "Tags without '#', e.g. [\"I2A\"]. Reuse the existing tags from reminders_list_tags; a different case is matched to the existing tag."

/// Hard cap on reminder notes, so agents keep them short and split bigger tasks.
private let maxReminderNotes = 200
private let reminderNotesHelp =
    "Short notes are welcome when they help. At most 1-2 short lines (max \(maxReminderNotes) characters), only what is needed to act."
    + " No advice, tips, weak spots, 'if stuck' hints, lifestyle instructions or file paths."
    + " For multi-step tasks create several reminders instead of a long note."

private func checkReminderNotes(_ a: Args) throws {
    guard let notes = try a.string("notes"), notes.count > maxReminderNotes else { return }
    throw ToolError.invalid(
        "'notes' is \(notes.count) characters, the limit is \(maxReminderNotes). "
            + "Shorten it to the essentials, or split the task into several reminders with short notes.")
}

// MARK: - Catalog

enum ToolCatalog {
    static let tools: [Tool] = [
        // Reminders
        Tool(
            name: "reminders_list_lists",
            description: "List all reminder lists with id, title, account and whether they are writable.",
            inputSchema: object([:]), annotations: readOnly),
        Tool(
            name: "reminders_create_list",
            description: "Create a new reminder list in the default reminders account.",
            inputSchema: object(["title": string("Name of the new list.")], required: ["title"]),
            annotations: write),
        Tool(
            name: "reminders_delete_list",
            description: "Delete a reminder list AND every reminder in it.",
            inputSchema: object(["list": string("List id or exact name.")], required: ["list"]),
            annotations: destructive),
        Tool(
            name: "reminders_list",
            description:
                "List reminders with their tags and parent (for subtasks), sorted by due date. By default only open (not completed) reminders from all lists.",
            inputSchema: object([
                "list": string("Only this list (id or name)."),
                "include_completed": boolean("Also return completed reminders. Default false."),
                "search": string("Case-insensitive text to match in title or notes."),
                "due_before": string(
                    "Only reminders due before the end of this day/time, e.g. today's date for 'due today or overdue'. "
                        + dateHelp),
                "limit": integer("Maximum number of reminders to return. Default 200."),
            ]), annotations: readOnly),
        Tool(
            name: "reminders_get",
            description: "Get one reminder by id.",
            inputSchema: object(["id": string("Reminder id.")], required: ["id"]), annotations: readOnly),
        Tool(
            name: "reminders_list_tags",
            description:
                "List the tags (#hashtags) used by open reminders, with how many reminders and which lists use each."
                + " Check this before creating reminders so they get the same tags as similar ones.",
            inputSchema: object([:]), annotations: readOnly),
        Tool(
            name: "reminders_create",
            description:
                "Create a reminder. A due date without time is all-day; a due date with time also gets a notification."
                + " Keep it small: short title, short notes; split bigger tasks into several reminders.",
            inputSchema: object(
                [
                    "title": string("Title of the reminder."),
                    "list": string("Target list (id or name). Default: the default list."),
                    "due": string("Due date. " + dateHelp),
                    "notes": string(reminderNotesHelp),
                    "priority": choice(["none", "low", "medium", "high"], "Priority."),
                    "url": string("A URL to attach."),
                    "tags": strings(tagsHelp),
                    "parent": string(
                        "Id of a reminder to put this one under as a subtask (e.g. the course reminder)."
                            + " The subtask goes into the parent's list."),
                ], required: ["title"]), annotations: write),
        Tool(
            name: "reminders_update",
            description:
                "Change a reminder by id. Only the fields you pass are changed. Use completed=true to check it off.",
            inputSchema: object(
                [
                    "id": string("Reminder id."),
                    "title": string("New title."),
                    "list": string("Move to this list (id or name)."),
                    "due": string("New due date. " + dateHelp + clearHelp),
                    "notes": string("New notes. " + reminderNotesHelp + clearHelp),
                    "priority": choice(["none", "low", "medium", "high"], "New priority."),
                    "url": string("New URL." + clearHelp),
                    "completed": boolean("Mark as completed (true) or open (false)."),
                    "tags": strings(
                        "Replaces ALL tags of the reminder; pass the existing ones too to keep them, [] removes all. "
                            + tagsHelp),
                    "parent": string(
                        "Make it a subtask of this reminder id (moves it to the parent's list)." + clearHelp
                            + " Clearing makes it a top-level reminder again."),
                ], required: ["id"]), annotations: write),
        Tool(
            name: "reminders_delete",
            description: "Delete a reminder by id.",
            inputSchema: object(["id": string("Reminder id.")], required: ["id"]), annotations: destructive),

        // Calendar
        Tool(
            name: "calendar_list_calendars",
            description: "List all calendars with id, title, account and whether they are writable.",
            inputSchema: object([:]), annotations: readOnly),
        Tool(
            name: "calendar_list_events",
            description:
                "List events in a time range, sorted by start. Default range: today plus 7 days. Max range 4 years. "
                + "Recurring events appear once per occurrence; use start_iso as occurrence_start to change one.",
            inputSchema: object([
                "start": string("Range start. " + dateHelp),
                "end": string("Range end (a date includes the whole day). " + dateHelp),
                "calendar": string("Only this calendar (id or name)."),
                "search": string("Case-insensitive text to match in title, notes or location."),
                "limit": integer("Maximum number of events to return. Default 200."),
            ]), annotations: readOnly),
        Tool(
            name: "calendar_create_event",
            description:
                "Create an event. Dates without time make an all-day event (end = last day, inclusive). "
                + "Timed events default to 1 hour.",
            inputSchema: object(
                [
                    "title": string("Title of the event."),
                    "start": string("Start. " + dateHelp),
                    "end": string("End. " + dateHelp),
                    "calendar": string("Target calendar (id or name). Default: the default calendar."),
                    "location": string("Location text."),
                    "notes": string("Notes."),
                    "url": string("A URL to attach."),
                ], required: ["title", "start"]), annotations: write),
        Tool(
            name: "calendar_update_event",
            description:
                "Change an event by id. Only the fields you pass are changed; moving only the start keeps the duration. "
                + "For recurring events pass occurrence_start, and span 'future' to change that and all later ones.",
            inputSchema: object(
                [
                    "id": string("Event id."),
                    "occurrence_start": string("For recurring events: start_iso of the occurrence to change."),
                    "span": choice(["this", "future"], "For recurring events. Default 'this'."),
                    "title": string("New title."),
                    "start": string("New start. " + dateHelp),
                    "end": string("New end. " + dateHelp),
                    "calendar": string("Move to this calendar (id or name)."),
                    "location": string("New location." + clearHelp),
                    "notes": string("New notes." + clearHelp),
                    "url": string("New URL." + clearHelp),
                ], required: ["id"]), annotations: write),
        Tool(
            name: "calendar_delete_event",
            description:
                "Delete an event by id. For recurring events pass occurrence_start; span 'future' also deletes all later ones.",
            inputSchema: object(
                [
                    "id": string("Event id."),
                    "occurrence_start": string("For recurring events: start_iso of the occurrence to delete."),
                    "span": choice(["this", "future"], "For recurring events. Default 'this'."),
                ], required: ["id"]), annotations: destructive),
    ]

    static func call(_ name: String, _ a: Args, _ ek: EventKitService) async throws -> String {
        func date(_ key: String) throws -> DateInput? {
            try a.string(key).flatMap { $0.isEmpty ? nil : $0 }.map { try Dates.parse($0, field: key) }
        }
        let limit = max(1, min(try a.int("limit") ?? 200, 1000))

        let result: Any
        switch name {
        case "reminders_list_lists":
            result = try await ek.reminderLists()
        case "reminders_create_list":
            result = try await ek.createReminderList(title: try a.requiredString("title"))
        case "reminders_delete_list":
            result = try await ek.deleteReminderList(try a.requiredString("list"))
        case "reminders_list":
            result = try await ek.listReminders(
                list: try a.string("list"), includeCompleted: try a.bool("include_completed") ?? false,
                search: try a.string("search"), dueBefore: try date("due_before"), limit: limit)
        case "reminders_get":
            result = try await ek.getReminder(id: try a.requiredString("id"))
        case "reminders_create":
            try checkReminderNotes(a)
            result = try await ek.createReminder(
                title: try a.requiredString("title"), list: try a.string("list"), due: try date("due"),
                notes: try a.string("notes"), priority: try a.string("priority"), url: try a.string("url"),
                tags: try a.stringList("tags"), parent: try a.string("parent"))
        case "reminders_list_tags":
            result = ["tags": try await ek.reminderTags()]
        case "reminders_update":
            try checkReminderNotes(a)
            result = try await ek.updateReminder(id: try a.requiredString("id"), args: a)
        case "reminders_delete":
            result = try await ek.deleteReminder(id: try a.requiredString("id"))
        case "calendar_list_calendars":
            result = try await ek.calendars()
        case "calendar_list_events":
            result = try await ek.listEvents(
                start: try date("start"), end: try date("end"), calendar: try a.string("calendar"),
                search: try a.string("search"), limit: limit)
        case "calendar_create_event":
            guard let start = try date("start") else { throw ToolError.invalid("'start' is required") }
            result = try await ek.createEvent(
                title: try a.requiredString("title"), start: start, end: try date("end"),
                calendar: try a.string("calendar"), location: try a.string("location"),
                notes: try a.string("notes"), url: try a.string("url"))
        case "calendar_update_event":
            result = try await ek.updateEvent(id: try a.requiredString("id"), args: a)
        case "calendar_delete_event":
            result = try await ek.deleteEvent(
                id: try a.requiredString("id"), occurrenceStart: try a.string("occurrence_start"),
                span: try a.string("span"))
        default:
            throw ToolError.invalid("unknown tool '\(name)'")
        }
        return Output.json(result)
    }
}
