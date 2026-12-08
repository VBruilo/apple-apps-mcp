import Foundation
import MCPCommon
import ObjectiveC

/// Reads and writes what EventKit cannot: reminder tags (#hashtags) and subtasks (parent reminders).
///
/// This goes through Apple's private ReminderKit framework,
/// the one the Reminders app itself uses. Reminder ids are the same UUIDs as EventKit's
/// calendarItemIdentifier. Private API: a macOS update can break it, so every entry point
/// fails with a clear error instead of crashing when a class or method is missing.
final class ReminderKitBridge {
    private static let frameworkPath = "/System/Library/PrivateFrameworks/ReminderKit.framework/ReminderKit"
    private var cachedStore: NSObject?

    // MARK: Runtime plumbing

    private func cls(_ name: String) throws -> NSObject.Type {
        guard let c = NSClassFromString(name) as? NSObject.Type else {
            throw ToolError.failed("tags unavailable: ReminderKit class \(name) not found on this macOS")
        }
        return c
    }

    private func imp<T>(_ obj: NSObject, _ selector: String, as: T.Type) throws -> (T, Selector) {
        let sel = NSSelectorFromString(selector)
        guard obj.responds(to: sel) else {
            throw ToolError.failed("tags unavailable: ReminderKit method \(selector) not found on this macOS")
        }
        return (unsafeBitCast(obj.method(for: sel), to: T.self), sel)
    }

    private func alloc(_ c: NSObject.Type) -> NSObject {
        c.perform(NSSelectorFromString("alloc")).takeUnretainedValue() as! NSObject
    }

    private func store() throws -> NSObject {
        if let s = cachedStore { return s }
        guard dlopen(Self.frameworkPath, RTLD_NOW) != nil else {
            throw ToolError.failed("tags unavailable: could not load ReminderKit")
        }
        let s = try cls("REMStore").init()
        cachedStore = s
        return s
    }

    private func objectID(_ id: String) throws -> NSObject {
        guard let uuid = NSUUID(uuidString: id) else { throw ToolError.invalid("'\(id)' is not a reminder id") }
        typealias Fn = @convention(c) (AnyObject, Selector, NSUUID, NSString) -> AnyObject
        let raw = alloc(try cls("REMObjectID"))
        let (f, sel) = try imp(raw, "initWithUUID:entityName:", as: Fn.self)
        return f(raw, sel, uuid, "REMCDReminder") as! NSObject
    }

    private func fetch(_ id: String) throws -> NSObject {
        typealias Fn = @convention(c) (AnyObject, Selector, AnyObject, UnsafeMutablePointer<NSError?>) -> AnyObject?
        let s = try store()
        let (f, sel) = try imp(s, "fetchReminderWithObjectID:error:", as: Fn.self)
        var err: NSError?
        guard let r = f(s, sel, try objectID(id), &err) as? NSObject else {
            throw ToolError.notFound("reminder '\(id)' in ReminderKit\(err.map { ": \($0.localizedDescription)" } ?? "")")
        }
        return r
    }

    private static func names(ofContext ctx: NSObject?) -> [String] {
        let set = ctx?.value(forKey: "hashtags") as? NSSet
        let names = (set?.allObjects as? [NSObject] ?? []).compactMap { $0.value(forKey: "name") as? String }
        return names.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    // MARK: Public API

    struct Details {
        var tags: [String]
        var parentID: String?
    }

    /// Tags and parent reminder of many reminders at once, keyed by reminder id.
    func details(for ids: [String]) throws -> [String: Details] {
        guard !ids.isEmpty else { return [:] }
        typealias Fn = @convention(c) (AnyObject, Selector, NSArray, UnsafeMutablePointer<NSError?>) -> AnyObject?
        let s = try store()
        let (f, sel) = try imp(s, "fetchRemindersWithObjectIDs:error:", as: Fn.self)
        let oids = try ids.map { try objectID($0) } as NSArray
        var err: NSError?
        guard let result = f(s, sel, oids, &err) else {
            throw ToolError.failed("could not read tags\(err.map { ": \($0.localizedDescription)" } ?? "")")
        }
        // Returned as a dictionary keyed by object id on some versions, an array on others.
        let reminders: [NSObject]
        if let dict = result as? NSDictionary {
            reminders = dict.allValues.compactMap { $0 as? NSObject }
        } else {
            reminders = (result as? [NSObject]) ?? []
        }
        var out: [String: Details] = [:]
        for r in reminders {
            guard let uuid = Self.uuid(r.value(forKey: "objectID")) else { continue }
            out[uuid] = Details(
                tags: Self.names(ofContext: r.value(forKey: "hashtagContext") as? NSObject),
                parentID: Self.uuid(r.value(forKey: "parentReminderID")))
        }
        return out
    }

    private static func uuid(_ objectID: Any?) -> String? {
        ((objectID as? NSObject)?.value(forKey: "uuid") as? NSUUID)?.uuidString
    }

    private func saveRequest() throws -> NSObject {
        let s = try store()
        guard let request = alloc(try cls("REMSaveRequest")).perform(NSSelectorFromString("initWithStore:"), with: s)?
            .takeUnretainedValue() as? NSObject
        else { throw ToolError.failed("could not create a ReminderKit save request") }
        return request
    }

    private func changeItem(_ request: NSObject, _ id: String) throws -> NSObject {
        guard let change = request.perform(NSSelectorFromString("updateReminder:"), with: try fetch(id))?
            .takeUnretainedValue() as? NSObject
        else { throw ToolError.failed("could not prepare change of reminder '\(id)'") }
        return change
    }

    private func commit(_ request: NSObject, what: String) throws {
        typealias SaveFn = @convention(c) (AnyObject, Selector, UnsafeMutablePointer<NSError?>) -> Bool
        let (save, saveSel) = try imp(request, "saveSynchronouslyWithError:", as: SaveFn.self)
        var err: NSError?
        guard save(request, saveSel, &err) else {
            throw ToolError.failed("could not save \(what)\(err.map { ": \($0.localizedDescription)" } ?? "")")
        }
    }

    /// Makes `id` a subtask of `parentID`, or a top-level reminder again when `parentID` is nil.
    /// Both must already be in the same list.
    func setParent(_ parentID: String?, for id: String) throws {
        let request = try saveRequest()
        let child = try changeItem(request, id)
        if let parentID {
            guard parentID != id else { throw ToolError.invalid("a reminder cannot be its own parent") }
            let parent = try changeItem(request, parentID)
            if (parent.value(forKey: "isSubtask") as? Bool) == true {
                throw ToolError.invalid("'\(parentID)' is itself a subtask; subtasks cannot have subtasks")
            }
            guard let ctx = parent.value(forKey: "subtaskContext") as? NSObject else {
                throw ToolError.failed("reminder '\(parentID)' cannot take subtasks")
            }
            _ = try imp(ctx, "addReminderChangeItem:", as: (@convention(c) (AnyObject, Selector, AnyObject) -> Void).self)
            ctx.perform(NSSelectorFromString("addReminderChangeItem:"), with: child)
        } else {
            guard (child.value(forKey: "isSubtask") as? Bool) == true else { return }
            // Re-add it to its list at top level. (removeFromParentReminder would DELETE the subtask.)
            typealias Fn = @convention(c) (AnyObject, Selector, AnyObject, UnsafeMutablePointer<NSError?>) -> AnyObject?
            let s = try store()
            let (fetchList, sel) = try imp(s, "fetchListWithObjectID:error:", as: Fn.self)
            var err: NSError?
            guard let listID = try fetch(id).value(forKey: "listID") as? NSObject,
                let list = fetchList(s, sel, listID, &err) as? NSObject,
                let listChange = request.perform(NSSelectorFromString("updateList:"), with: list)?
                    .takeUnretainedValue() as? NSObject
            else { throw ToolError.failed("could not load the list of reminder '\(id)'") }
            _ = try imp(listChange, "addReminderChangeItem:", as: (@convention(c) (AnyObject, Selector, AnyObject) -> Void).self)
            listChange.perform(NSSelectorFromString("addReminderChangeItem:"), with: child)
        }
        try commit(request, what: "parent reminder")
    }

    /// Replaces the tags of one reminder with `wanted` (an empty array removes all tags).
    /// A name matching an existing tag case-insensitively takes that tag's spelling.
    func setTags(_ wanted: [String], for id: String, knownTags: [String]) throws -> [String] {
        var target: [String] = []
        for raw in wanted {
            var name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            while name.hasPrefix("#") { name.removeFirst() }
            name = name.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { continue }
            guard !name.contains(where: { $0.isWhitespace }) else {
                throw ToolError.invalid("tag '\(raw)' contains spaces; tags are single words like 'I2A'")
            }
            if let existing = knownTags.first(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
                name = existing
            }
            if !target.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) { target.append(name) }
        }

        let request = try saveRequest()
        guard let ctx = try changeItem(request, id).value(forKey: "hashtagContext") as? NSObject else {
            throw ToolError.failed("could not prepare tag change")
        }

        let current = (ctx.value(forKey: "hashtags") as? NSSet)?.allObjects as? [NSObject] ?? []
        for tag in current {
            let name = tag.value(forKey: "name") as? String ?? ""
            if !target.contains(where: { $0 == name }) {
                ctx.perform(NSSelectorFromString("removeHashtag:"), with: tag)
            }
        }
        let currentNames = current.compactMap { $0.value(forKey: "name") as? String }
        typealias AddFn = @convention(c) (AnyObject, Selector, Int, NSString) -> AnyObject?
        let (add, addSel) = try imp(ctx, "addHashtagWithType:name:", as: AddFn.self)
        for name in target where !currentNames.contains(name) {
            _ = add(ctx, addSel, 0, name as NSString)
        }

        try commit(request, what: "tags")
        return Self.names(ofContext: try fetch(id).value(forKey: "hashtagContext") as? NSObject)
    }
}
