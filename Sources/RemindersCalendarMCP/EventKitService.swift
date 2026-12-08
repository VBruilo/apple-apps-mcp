@preconcurrency import EventKit
import Foundation
import MCPCommon

/// All EventKit access goes through this actor, so calls are serialized.
actor EventKitService {
    private let store = EKEventStore()
    private let bridge = ReminderKitBridge()

    // MARK: - Access

    func ensureAccess(_ type: EKEntityType) async throws {
        let what = type == .reminder ? "Reminders" : "Calendars"
        switch EKEventStore.authorizationStatus(for: type) {
        case .fullAccess:
            return
        case .notDetermined:
            let granted: Bool
            do {
                granted =
                    type == .reminder
                    ? try await store.requestFullAccessToReminders()
                    : try await store.requestFullAccessToEvents()
            } catch {
                throw ToolError.access("\(what) access request failed: \(error.localizedDescription)")
            }
            guard granted else {
                throw ToolError.access(
                    "\(what) access was denied. Allow it in System Settings > Privacy & Security > \(what).")
            }
            store.reset()
        case .writeOnly:
            throw ToolError.access(
                "\(what) access is 'add only'. Switch it to 'Full Access' in System Settings > Privacy & Security > \(what) "
                    + "for the app that launches this server (e.g. Claude or Terminal).")
        case .denied:
            throw ToolError.access(
                "\(what) access was denied. Allow it in System Settings > Privacy & Security > \(what) "
                    + "for the app that launches this server (e.g. Claude or Terminal).")
        case .restricted:
            throw ToolError.access("\(what) access is restricted on this Mac (e.g. by a profile).")
        @unknown default:
            throw ToolError.access("\(what) access status is unknown (\(EKEventStore.authorizationStatus(for: type).rawValue)).")
        }
    }

    // MARK: - Shared helpers

    private func calendarInfo(_ c: EKCalendar, defaultID: String?) -> [String: Any] {
        [
            "id": c.calendarIdentifier,
            "title": c.title,
            "source": c.source?.title ?? "",
            "writable": c.allowsContentModifications,
            "is_default": c.calendarIdentifier == defaultID,
        ]
    }

    /// Letters and digits only, case- and accent-folded, for loose title matching.
    static func looseKey(_ s: String) -> String {
        let folded = s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        let scalars = folded.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }
        return String(String.UnicodeScalarView(scalars))
    }

    /// Finds a list/calendar by identifier, exact title, case-insensitive title,
    /// or loosely (ignoring emoji, punctuation and spaces).
    private func resolveCalendar(_ nameOrID: String, type: EKEntityType) throws -> EKCalendar {
        let all = store.calendars(for: type)
        let kind = type == .reminder ? "reminder list" : "calendar"
        if let byID = all.first(where: { $0.calendarIdentifier == nameOrID }) { return byID }
        var matches = all.filter { $0.title == nameOrID }
        if matches.isEmpty {
            matches = all.filter { $0.title.caseInsensitiveCompare(nameOrID) == .orderedSame }
        }
        if matches.isEmpty {
            // Loose match: ignore emoji, punctuation, spaces, case and accents ("private" → "Private🪩").
            let wanted = Self.looseKey(nameOrID)
            if !wanted.isEmpty {
                matches = all.filter { Self.looseKey($0.title) == wanted }
            }
        }
        if matches.count == 1 { return matches[0] }
        if matches.isEmpty {
            let names = all.map(\.title).sorted().joined(separator: ", ")
            throw ToolError.notFound("\(kind) '\(nameOrID)'. Available: \(names)")
        }
        let options = matches.map { "\($0.title) [\($0.source?.title ?? "?")] id=\($0.calendarIdentifier)" }
        throw ToolError.invalid(
            "several \(kind)s are named '\(nameOrID)'; pass the id instead: \(options.joined(separator: "; "))")
    }

    private func requireWritable(_ c: EKCalendar) throws {
        guard c.allowsContentModifications else {
            throw ToolError.invalid("'\(c.title)' is read-only")
        }
    }

    // MARK: - Reminder lists

    func reminderLists() async throws -> [[String: Any]] {
        try await ensureAccess(.reminder)
        let defaultID = store.defaultCalendarForNewReminders()?.calendarIdentifier
        return store.calendars(for: .reminder)
            .map { calendarInfo($0, defaultID: defaultID) }
    }

    func createReminderList(title: String) async throws -> [String: Any] {
        try await ensureAccess(.reminder)
        guard let source = store.defaultCalendarForNewReminders()?.source else {
            throw ToolError.failed("no default reminders account found")
        }
        let list = EKCalendar(for: .reminder, eventStore: store)
        list.title = title
        list.source = source
        do { try store.saveCalendar(list, commit: true) } catch {
            throw ToolError.failed("could not create list: \(error.localizedDescription)")
        }
        return calendarInfo(list, defaultID: nil)
    }

    func deleteReminderList(_ nameOrID: String) async throws -> [String: Any] {
        try await ensureAccess(.reminder)
        let list = try resolveCalendar(nameOrID, type: .reminder)
        let info = calendarInfo(list, defaultID: nil)
        do { try store.removeCalendar(list, commit: true) } catch {
            throw ToolError.failed("could not delete list: \(error.localizedDescription)")
        }
        return ["deleted": info]
    }

    // MARK: - Reminders

    private func fetchReminders(_ predicate: NSPredicate) async -> [EKReminder] {
        await withCheckedContinuation { cont in
            store.fetchReminders(matching: predicate) { cont.resume(returning: $0 ?? []) }
        }
    }

    private func reminder(id: String) throws -> EKReminder {
        guard let r = store.calendarItem(withIdentifier: id) as? EKReminder else {
            throw ToolError.notFound("reminder with id \(id)")
        }
        return r
    }

    private static func priorityName(_ p: Int) -> String {
        switch p {
        case 1...4: return "high"
        case 5: return "medium"
        case 6...9: return "low"
        default: return "none"
        }
    }

    private static func priorityValue(_ name: String) throws -> Int {
        switch name.lowercased() {
        case "none": return 0
        case "high": return 1
        case "medium": return 5
        case "low": return 9
        default: throw ToolError.invalid("'priority' must be none, low, medium or high")
        }
    }

    private func dueDate(_ r: EKReminder) -> Date? {
        guard let c = r.dueDateComponents else { return nil }
        return Dates.calendar.date(from: c)
    }

    private func reminderInfo(_ r: EKReminder) -> [String: Any] {
        var d: [String: Any] = [
            "id": r.calendarItemIdentifier,
            "title": r.title ?? "",
            "list": r.calendar?.title ?? "",
            "list_id": r.calendar?.calendarIdentifier ?? "",
            "completed": r.isCompleted,
            "priority": Self.priorityName(r.priority),
            "recurring": r.hasRecurrenceRules,
            "has_alarms": r.hasAlarms,
        ]
        if let c = r.dueDateComponents, let date = dueDate(r) {
            let allDay = c.hour == nil
            d["due"] = allDay ? Dates.formatDay(date) : Dates.formatLocal(date)
            d["due_all_day"] = allDay
        }
        if let n = r.notes, !n.isEmpty { d["notes"] = n }
        if let u = r.url { d["url"] = u.absoluteString }
        if let done = r.completionDate { d["completed_at"] = Dates.formatLocal(done) }
        return d
    }

    /// Applies a due date. Timed due dates also get an alarm, like reminders made in the Reminders app.
    private func applyDue(_ input: DateInput?, to r: EKReminder) {
        for alarm in r.alarms ?? [] where alarm.absoluteDate != nil {
            r.removeAlarm(alarm)
        }
        guard let input else {
            r.dueDateComponents = nil
            return
        }
        switch input {
        case .day(let c):
            var comps = DateComponents(year: c.year, month: c.month, day: c.day)
            comps.calendar = Dates.calendar
            r.dueDateComponents = comps
        case .time(let date):
            var comps = Dates.calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
            comps.calendar = Dates.calendar
            comps.timeZone = TimeZone.current
            r.dueDateComponents = comps
            r.addAlarm(EKAlarm(absoluteDate: date))
        }
    }

    private func parseURL(_ s: String) throws -> URL {
        guard let u = URL(string: s), u.scheme != nil else { throw ToolError.invalid("'url' is not a valid URL") }
        return u
    }

    func listReminders(
        list: String?, includeCompleted: Bool, search: String?, dueBefore: DateInput?, limit: Int
    ) async throws -> [String: Any] {
        try await ensureAccess(.reminder)
        let calendars = try list.map { [try resolveCalendar($0, type: .reminder)] }
        let predicate =
            includeCompleted
            ? store.predicateForReminders(in: calendars)
            : store.predicateForIncompleteReminders(
                withDueDateStarting: nil, ending: nil, calendars: calendars)
        var items = await fetchReminders(predicate)
        var tagError: String?

        if let q = search?.lowercased(), !q.isEmpty {
            items = items.filter {
                ($0.title ?? "").lowercased().contains(q) || ($0.notes ?? "").lowercased().contains(q)
            }
        }
        if let dueBefore {
            let limitDate = Dates.endExclusive(dueBefore)
            items = items.filter { r in dueDate(r).map { $0 < limitDate } ?? false }
        }
        items.sort { a, b in
            switch (dueDate(a), dueDate(b)) {
            case let (x?, y?) where x != y: return x < y
            case (.some, nil): return true
            case (nil, .some): return false
            default: return (a.title ?? "") < (b.title ?? "")
            }
        }
        let total = items.count
        var out: [String: Any] = [
            "total": total,
            "returned": min(total, limit),
            "reminders": withTags(Array(items.prefix(limit)), into: &tagError),
        ]
        if let tagError { out["tags_error"] = tagError }
        return out
    }

    func getReminder(id: String) async throws -> [String: Any] {
        try await ensureAccess(.reminder)
        var tagError: String?
        var d = withTags([try reminder(id: id)], into: &tagError)[0]
        if let tagError { d["tags_error"] = tagError }
        return d
    }

    // MARK: - Tags

    /// reminderInfo for each reminder, plus its tags and parent. A read failure is reported, not thrown.
    private func withTags(_ items: [EKReminder], into tagError: inout String?) -> [[String: Any]] {
        var infos = items.map(reminderInfo)
        do {
            let details = try bridge.details(for: items.map(\.calendarItemIdentifier))
            for i in infos.indices {
                let d = details[items[i].calendarItemIdentifier]
                infos[i]["tags"] = d?.tags ?? []
                if let pid = d?.parentID {
                    infos[i]["parent_id"] = pid
                    infos[i]["parent"] = (store.calendarItem(withIdentifier: pid) as? EKReminder)?.title ?? ""
                }
            }
        } catch {
            tagError = "\(error)"
        }
        return infos
    }

    /// All tags used by open reminders, with how often and in which lists.
    func reminderTags() async throws -> [[String: Any]] {
        try await ensureAccess(.reminder)
        let items = await fetchReminders(
            store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: nil))
        let details = try bridge.details(for: items.map(\.calendarItemIdentifier))
        var count: [String: Int] = [:]
        var lists: [String: Set<String>] = [:]
        for r in items {
            for t in details[r.calendarItemIdentifier]?.tags ?? [] {
                count[t, default: 0] += 1
                lists[t, default: []].insert(r.calendar?.title ?? "")
            }
        }
        return count.keys.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }.map {
            ["tag": $0, "open_reminders": count[$0] ?? 0, "lists": (lists[$0] ?? []).sorted()]
        }
    }

    private func knownTags() async -> [String] {
        (try? await reminderTags().compactMap { $0["tag"] as? String }) ?? []
    }

    /// Resolves a parent reminder id for a subtask. Subtasks live in their parent's list.
    private func parentReminder(_ id: String) throws -> EKReminder {
        guard let p = store.calendarItem(withIdentifier: id) as? EKReminder else {
            throw ToolError.notFound("parent reminder '\(id)'")
        }
        // Checked before anything is saved: Reminders only has one level of subtasks.
        if try bridge.details(for: [p.calendarItemIdentifier])[p.calendarItemIdentifier]?.parentID != nil {
            throw ToolError.invalid("'\(id)' is itself a subtask; subtasks cannot have subtasks")
        }
        return p
    }

    /// After the EventKit save: sets parent and tags through ReminderKit, then returns the full info.
    /// `parent`: nil = leave as is, .some(nil) = make top-level, .some(id) = make subtask of id.
    private func applyExtras(parent: String??, tags: [String]?, to r: EKReminder) async throws -> [String: Any] {
        let id = r.calendarItemIdentifier
        do {
            if let parent { try bridge.setParent(parent, for: id) }
            if let tags { _ = try bridge.setTags(tags, for: id, knownTags: await knownTags()) }
        } catch {
            throw ToolError.failed("reminder '\(id)' was saved, but setting parent/tags failed: \(error)")
        }
        var err: String?
        var d = withTags([r], into: &err)[0]
        if let err { d["tags_error"] = err }
        return d
    }

    func createReminder(
        title: String, list: String?, due: DateInput?, notes: String?, priority: String?, url: String?,
        tags: [String]?, parent: String?
    ) async throws -> [String: Any] {
        try await ensureAccess(.reminder)
        let parentItem = try parent.flatMap { $0.isEmpty ? nil : try parentReminder($0) }
        let calendar: EKCalendar
        if let parentItem, let pc = parentItem.calendar {
            if let list, try resolveCalendar(list, type: .reminder).calendarIdentifier != pc.calendarIdentifier {
                throw ToolError.invalid("the parent reminder is in list '\(pc.title)'; a subtask must be in the same list")
            }
            calendar = pc
        } else if let list {
            calendar = try resolveCalendar(list, type: .reminder)
        } else if let def = store.defaultCalendarForNewReminders() {
            calendar = def
        } else {
            throw ToolError.failed("no default reminder list")
        }
        try requireWritable(calendar)

        let r = EKReminder(eventStore: store)
        r.calendar = calendar
        r.title = title
        if let notes, !notes.isEmpty { r.notes = notes }
        if let priority { r.priority = try Self.priorityValue(priority) }
        if let url, !url.isEmpty { r.url = try parseURL(url) }
        if let due { applyDue(due, to: r) }

        do { try store.save(r, commit: true) } catch {
            throw ToolError.failed("could not save reminder: \(error.localizedDescription)")
        }
        if parentItem != nil || !(tags ?? []).isEmpty {
            return try await applyExtras(
                parent: parentItem.map { .some($0.calendarItemIdentifier) }, tags: tags, to: r)
        }
        return reminderInfo(r)
    }

    func updateReminder(id: String, args: Args) async throws -> [String: Any] {
        try await ensureAccess(.reminder)
        let r = try reminder(id: id)
        try requireWritable(r.calendar)

        if let title = try args.string("title") {
            guard !title.trimmingCharacters(in: .whitespaces).isEmpty else {
                throw ToolError.invalid("'title' must not be empty")
            }
            r.title = title
        }
        if args.has("notes") { r.notes = args.isClear("notes") ? nil : try args.string("notes") }
        if args.has("url") { r.url = args.isClear("url") ? nil : try parseURL(try args.requiredString("url")) }
        if let p = try args.string("priority") { r.priority = try Self.priorityValue(p) }
        if args.has("due") {
            applyDue(args.isClear("due") ? nil : try Dates.parse(try args.requiredString("due"), field: "due"), to: r)
        }
        if let list = try args.string("list") {
            let target = try resolveCalendar(list, type: .reminder)
            try requireWritable(target)
            r.calendar = target
        }
        if let completed = try args.bool("completed") { r.isCompleted = completed }
        let tags = try args.stringList("tags")
        var parent: String?? = nil
        if args.has("parent") {
            if args.isClear("parent") {
                parent = .some(nil)
            } else {
                let p = try parentReminder(try args.requiredString("parent"))
                if let pc = p.calendar, pc.calendarIdentifier != r.calendar?.calendarIdentifier {
                    try requireWritable(pc)
                    r.calendar = pc
                }
                parent = .some(p.calendarItemIdentifier)
            }
        }

        do { try store.save(r, commit: true) } catch {
            throw ToolError.failed("could not save reminder: \(error.localizedDescription)")
        }
        if args.has("tags") || parent != nil {
            return try await applyExtras(parent: parent, tags: args.has("tags") ? (tags ?? []) : nil, to: r)
        }
        return reminderInfo(r)
    }

    func deleteReminder(id: String) async throws -> [String: Any] {
        try await ensureAccess(.reminder)
        let r = try reminder(id: id)
        try requireWritable(r.calendar)
        let info = reminderInfo(r)
        do { try store.remove(r, commit: true) } catch {
            throw ToolError.failed("could not delete reminder: \(error.localizedDescription)")
        }
        return ["deleted": info]
    }

    // MARK: - Calendars

    func calendars() async throws -> [[String: Any]] {
        try await ensureAccess(.event)
        let defaultID = store.defaultCalendarForNewEvents?.calendarIdentifier
        return store.calendars(for: .event).map { calendarInfo($0, defaultID: defaultID) }
    }

    private func eventInfo(_ e: EKEvent) -> [String: Any] {
        var d: [String: Any] = [
            "id": e.eventIdentifier ?? "",
            "title": e.title ?? "",
            "calendar": e.calendar?.title ?? "",
            "calendar_id": e.calendar?.calendarIdentifier ?? "",
            "all_day": e.isAllDay,
            "recurring": e.hasRecurrenceRules,
            "start_iso": Dates.formatISO(e.startDate),
        ]
        if e.isAllDay {
            d["start"] = Dates.formatDay(e.startDate)
            // EventKit stores the end of an all-day event as the last second of the last day.
            d["end"] = Dates.formatDay(e.endDate.addingTimeInterval(-1))
        } else {
            d["start"] = Dates.formatLocal(e.startDate)
            d["end"] = Dates.formatLocal(e.endDate)
        }
        if let l = e.location, !l.isEmpty { d["location"] = l }
        if let n = e.notes, !n.isEmpty { d["notes"] = n }
        if let u = e.url { d["url"] = u.absoluteString }
        if e.hasAttendees { d["attendee_count"] = e.attendees?.count ?? 0 }
        return d
    }

    func listEvents(
        start: DateInput?, end: DateInput?, calendar: String?, search: String?, limit: Int
    ) async throws -> [String: Any] {
        try await ensureAccess(.event)
        let from = start.map(Dates.start) ?? Dates.calendar.startOfDay(for: Date())
        let to = end.map(Dates.endExclusive) ?? Dates.calendar.date(byAdding: .day, value: 7, to: from)!
        guard to > from else { throw ToolError.invalid("'end' must be after 'start'") }
        guard to.timeIntervalSince(from) <= 4 * 366 * 86400 else {
            throw ToolError.invalid("the range may be at most 4 years")
        }
        let calendars = try calendar.map { [try resolveCalendar($0, type: .event)] }
        var events = store.events(matching: store.predicateForEvents(withStart: from, end: to, calendars: calendars))

        if let q = search?.lowercased(), !q.isEmpty {
            events = events.filter {
                ($0.title ?? "").lowercased().contains(q) || ($0.notes ?? "").lowercased().contains(q)
                    || ($0.location ?? "").lowercased().contains(q)
            }
        }
        events.sort { $0.startDate < $1.startDate }
        let total = events.count
        return [
            "range": ["start": Dates.formatLocal(from), "end_exclusive": Dates.formatLocal(to)],
            "total": total,
            "returned": min(total, limit),
            "events": events.prefix(limit).map(eventInfo),
        ]
    }

    /// Finds an event. For recurring events `occurrence` picks the occurrence by its start.
    private func event(id: String, occurrence: DateInput?, span: EKSpan) throws -> EKEvent {
        guard let first = store.event(withIdentifier: id) else {
            throw ToolError.notFound("event with id \(id)")
        }
        guard let occurrence else {
            if first.hasRecurrenceRules && span == .thisEvent {
                throw ToolError.invalid(
                    "this is a recurring event. Pass 'occurrence_start' (the start_iso from calendar_list_events) "
                        + "to pick one occurrence, or span 'future' to change the series from its first occurrence.")
            }
            return first
        }
        let target = Dates.start(occurrence)
        let window = store.predicateForEvents(
            withStart: target.addingTimeInterval(-86400), end: target.addingTimeInterval(86400),
            calendars: [first.calendar])
        let match = store.events(matching: window).first {
            $0.eventIdentifier == id && abs($0.startDate.timeIntervalSince(target)) < 60
        }
        guard let match else {
            throw ToolError.notFound("no occurrence of event \(id) starts at \(Dates.formatLocal(target))")
        }
        return match
    }

    private static func span(_ s: String?) throws -> EKSpan {
        switch s?.lowercased() {
        case nil, "this": return .thisEvent
        case "future": return .futureEvents
        default: throw ToolError.invalid("'span' must be 'this' or 'future'")
        }
    }

    /// Applies start/end to an event; a date without time makes it all-day.
    private func applyTimes(start: DateInput, end: DateInput?, to e: EKEvent) throws {
        if let end, end.isDay != start.isDay {
            throw ToolError.invalid("'start' and 'end' must both be dates or both be date-times")
        }
        switch start {
        case .day(let s):
            let startDate = Dates.startOfDay(s)
            let lastDay = end.map(Dates.start) ?? startDate
            guard lastDay >= startDate else { throw ToolError.invalid("'end' is before 'start'") }
            e.isAllDay = true
            e.startDate = startDate
            e.endDate = lastDay
        case .time(let s):
            let endDate = end.map(Dates.start) ?? s.addingTimeInterval(3600)
            guard endDate > s else { throw ToolError.invalid("'end' must be after 'start'") }
            e.isAllDay = false
            e.timeZone = TimeZone.current
            e.startDate = s
            e.endDate = endDate
        }
    }

    func createEvent(
        title: String, start: DateInput, end: DateInput?, calendar: String?, location: String?, notes: String?,
        url: String?
    ) async throws -> [String: Any] {
        try await ensureAccess(.event)
        let cal: EKCalendar
        if let calendar {
            cal = try resolveCalendar(calendar, type: .event)
        } else if let def = store.defaultCalendarForNewEvents {
            cal = def
        } else {
            throw ToolError.failed("no default calendar")
        }
        try requireWritable(cal)

        let e = EKEvent(eventStore: store)
        e.calendar = cal
        e.title = title
        try applyTimes(start: start, end: end, to: e)
        if let location, !location.isEmpty { e.location = location }
        if let notes, !notes.isEmpty { e.notes = notes }
        if let url, !url.isEmpty { e.url = try parseURL(url) }

        do { try store.save(e, span: .thisEvent, commit: true) } catch {
            throw ToolError.failed("could not save event: \(error.localizedDescription)")
        }
        return eventInfo(e)
    }

    func updateEvent(id: String, args: Args) async throws -> [String: Any] {
        try await ensureAccess(.event)
        let span = try Self.span(try args.string("span"))
        let occurrence = try args.string("occurrence_start").map { try Dates.parse($0, field: "occurrence_start") }
        let e = try event(id: id, occurrence: occurrence, span: span)
        try requireWritable(e.calendar)

        if let title = try args.string("title") {
            guard !title.trimmingCharacters(in: .whitespaces).isEmpty else {
                throw ToolError.invalid("'title' must not be empty")
            }
            e.title = title
        }
        let newStart = try args.string("start").map { try Dates.parse($0, field: "start") }
        let newEnd = try args.string("end").map { try Dates.parse($0, field: "end") }
        if let newStart {
            if let newEnd {
                try applyTimes(start: newStart, end: newEnd, to: e)
            } else if newStart.isDay == e.isAllDay {
                // Keep the duration when only the start moves.
                let duration = e.endDate.timeIntervalSince(e.startDate)
                switch newStart {
                case .day(let c):
                    let s = Dates.startOfDay(c)
                    let days = Dates.calendar.dateComponents(
                        [.day], from: e.startDate, to: e.endDate.addingTimeInterval(-1)
                    ).day ?? 0
                    try applyTimes(
                        start: newStart,
                        end: .day(Dates.calendar.dateComponents(
                            [.year, .month, .day], from: Dates.calendar.date(byAdding: .day, value: days, to: s)!)),
                        to: e)
                case .time(let s):
                    try applyTimes(start: newStart, end: .time(s.addingTimeInterval(duration)), to: e)
                }
            } else {
                try applyTimes(start: newStart, end: nil, to: e)
            }
        } else if let newEnd {
            let current: DateInput =
                e.isAllDay
                ? .day(Dates.calendar.dateComponents([.year, .month, .day], from: e.startDate))
                : .time(e.startDate)
            try applyTimes(start: current, end: newEnd, to: e)
        }
        if args.has("location") { e.location = args.isClear("location") ? nil : try args.string("location") }
        if args.has("notes") { e.notes = args.isClear("notes") ? nil : try args.string("notes") }
        if args.has("url") { e.url = args.isClear("url") ? nil : try parseURL(try args.requiredString("url")) }
        if let calendar = try args.string("calendar") {
            let target = try resolveCalendar(calendar, type: .event)
            try requireWritable(target)
            e.calendar = target
        }

        do { try store.save(e, span: span, commit: true) } catch {
            throw ToolError.failed("could not save event: \(error.localizedDescription)")
        }
        return eventInfo(e)
    }

    func deleteEvent(id: String, occurrenceStart: String?, span: String?) async throws -> [String: Any] {
        try await ensureAccess(.event)
        let span = try Self.span(span)
        let occurrence = try occurrenceStart.map { try Dates.parse($0, field: "occurrence_start") }
        let e = try event(id: id, occurrence: occurrence, span: span)
        try requireWritable(e.calendar)
        let info = eventInfo(e)
        do { try store.remove(e, span: span, commit: true) } catch {
            throw ToolError.failed("could not delete event: \(error.localizedDescription)")
        }
        return ["deleted": info, "span": span == .futureEvents ? "future" : "this"]
    }
}
