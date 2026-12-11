import AppKit
import Foundation

#if !BISCUIT_SMOKE
@main
#endif
@MainActor
enum WritingTaskUpdateChecks {
    static func main() async {
        let original = WritingSelection(processID: 123, elementID: "fixture", range: NSRange(location: 2, length: 4), text: "tezt", secure: false)
        do {
            check(!original.permitsReplacement(current: WritingSelection(processID: 999, elementID: "fixture", range: original.range, text: original.text, secure: false)), "changed app rejected")
            check(!original.permitsReplacement(current: WritingSelection(processID: 123, elementID: "other", range: original.range, text: original.text, secure: false)), "changed field rejected")
            check(!original.permitsReplacement(current: WritingSelection(processID: 123, elementID: "fixture", range: original.range, text: "next", secure: false)), "changed text rejected")

            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("writing-fixture-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: directory) }
            let store = try TodoStore(dataDirectory: directory)
            let item = try store.add(text: "Public fixture task")
            let json = "{\"operation\":\"setCompleted\",\"targetID\":\"\(item.id.uuidString)\",\"text\":null,\"dueDate\":null,\"completed\":true}"
            let proposal = try JSONDecoder().decode(TodoProposal.self, from: Data(json.utf8)).validated(items: store.items)
            check(proposal.summary.contains("Public fixture task"), "proposal identifies target")
            try store.updateText("Changed fixture task", for: item.id)
            do { try proposal.apply(to: store); fail("stale target accepted") } catch {}
            check(store.items.first?.isCompleted == false, "stale proposal does not change target")
            let scheduleJSON = "{\"operation\":\"setDueDate\",\"targetID\":\"\(item.id.uuidString)\",\"text\":null,\"dueDate\":\"2027-01-15T12:00:00Z\",\"completed\":null}"
            let schedule = try JSONDecoder().decode(TodoProposal.self, from: Data(scheduleJSON.utf8)).validated(items: store.items)
            check(schedule.summary.contains("2027-01-15T12:00:00Z"), "reschedule preview includes the proposed due date")
            try schedule.apply(to: store)
            check(store.items.first(where: { $0.id == item.id })?.dueDate == ISO8601DateFormatter().date(from: "2027-01-15T12:00:00Z"), "reschedule updates the store")
            let complete = try JSONDecoder().decode(TodoProposal.self, from: Data(json.utf8)).validated(items: store.items)
            try complete.apply(to: store)
            check(store.items.first(where: { $0.id == item.id })?.isCompleted == true, "completion proposal updates the store")
            let reopenJSON = "{\"operation\":\"setCompleted\",\"targetID\":\"\(item.id.uuidString)\",\"text\":null,\"dueDate\":null,\"completed\":false}"
            let reopen = try JSONDecoder().decode(TodoProposal.self, from: Data(reopenJSON.utf8)).validated(items: store.items)
            try reopen.apply(to: store)
            check(store.items.first(where: { $0.id == item.id })?.isCompleted == false, "completion proposal can reopen a todo")
            let invalid = "{\"operation\":\"delete\",\"targetID\":null,\"text\":null,\"dueDate\":null,\"completed\":null}"
            do { _ = try JSONDecoder().decode(TodoProposal.self, from: Data(invalid.utf8)); fail("delete accepted") } catch {}
            let missing = "{\"operation\":\"setDueDate\",\"targetID\":\"\(item.id.uuidString)\",\"text\":null,\"completed\":null}"
            do { _ = try JSONDecoder().decode(TodoProposal.self, from: Data(missing.utf8)); fail("missing due date accepted") } catch {}
            let add = "{\"operation\":\"add\",\"targetID\":null,\"text\":\"Another fixture\",\"dueDate\":null,\"completed\":null}"
            let addition = try JSONDecoder().decode(TodoProposal.self, from: Data(add.utf8)).validated(items: store.items)
            try addition.apply(to: store)
            check(store.items.contains(where: { $0.text == "Another fixture" }), "explicit add proposal uses todo store")
        } catch { fail("unexpected fixture failure: \(error)") }
        print("Writing task update checks passed")
    }

    private static func check(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() { fail(message) }
    }
    private static func fail(_ message: String) -> Never {
        fputs("Writing task check failed: \(message)\n", stderr)
        exit(1)
    }
}
