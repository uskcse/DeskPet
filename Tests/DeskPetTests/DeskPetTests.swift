import Foundation

@main
struct DeskPetTests {
    static func main() async throws {
        let tests = DeskPetTests()
        try await tests.testPersistenceAndStaleSnooze()
        try await tests.testValidationAndOrdering()
        tests.testRoundRejectsDuplicatesAndExcludesPause()
        tests.testReminderQueue()
        tests.testPetEscape()
        print("Passed: persistence and snooze, validation and ordering, game timing, reminder queue, pet escape")
    }

    func testPersistenceAndStaleSnooze() async throws {
        let path = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let store = Store()
        try await store.open(path: path.path)
        let now = Date(timeIntervalSince1970: 1000)
        var item = Todo("  Water plants ")
        let time = now.addingTimeInterval(60)
        item.reminder = time
        try await store.save(item, original: nil, now: now)
        let second = Store()
        try await second.open(path: path.path)
        let loaded = try await second.list()
        precondition(loaded.first?.title == "Water plants")
        try await second.snooze(item.id, expected: time, now: time)
        do {
            try await second.snooze(item.id, expected: time, now: time)
            fatalError("Replayed snooze accepted")
        } catch is Problem {}
        try await store.toggle(item, now: now)
        let completed = try await store.list()
        precondition(Reminder.upcoming(completed, now: now).isEmpty)
        guard let closed = completed.first else { fatalError("Missing completed task") }
        precondition(closed.reminder == time.addingTimeInterval(600))
        try await store.toggle(closed, now: now)
        let reopened = try await store.list()
        precondition(Reminder.upcoming(reopened, now: now).count == 1)
        try await store.delete(item.id)
        let final = try await second.list()
        precondition(final.isEmpty)
    }

    func testValidationAndOrdering() async throws {
        let store = Store()
        try await store.open(path: ":memory:")
        for invalid in ["  \n ", String(repeating: "a", count: 201)] {
            do {
                try await store.save(Todo(invalid), original: nil)
                fatalError("Accepted invalid title")
            } catch is Problem {}
        }
        var item = Todo(String(repeating: "a", count: 200))
        item.notes = String(repeating: "b", count: 2000)
        try await store.save(item, original: nil)
        var dated = Todo("First")
        dated.due = .distantPast
        try await store.save(dated, original: nil)
        let items = try await store.list()
        precondition(items.map(\.id) == [dated.id, item.id])
    }

    func testRoundRejectsDuplicatesAndExcludesPause() {
        var round = Round()
        round.start(at: .zero)
        let first = round.target
        precondition(round.hit(first, at: .seconds(2)))
        precondition(!round.hit(first, at: .seconds(3)))
        round.setActive(false, at: .seconds(5))
        round.setActive(true, at: .seconds(105))
        precondition(round.hit(round.target, at: .seconds(119)))
        precondition(!round.hit(round.target, at: .seconds(120)))
        precondition(round.phase == .finished && round.score == 2)
    }

    func testReminderQueue() {
        let now = Date()
        var tasks = (0...49).reversed().map { offset in
            var task = Todo(String(offset))
            task.reminder = now.addingTimeInterval(Double(offset))
            return task
        }
        let first = Reminder.upcoming(tasks, now: now).prefix(Reminder.budget)
        precondition(first.count == 48 && first.first?.title == "1" && first.last?.title == "48")
        tasks[48].completed = now
        let next = Reminder.upcoming(tasks, now: now).prefix(Reminder.budget)
        precondition(next.last?.title == "49")
    }

    func testPetEscape() {
        let bounds = CGRect(x: -1000, y: 25, width: 1000, height: 700)
        let frame = CGRect(x: -600, y: 100, width: 146, height: 150)
        let right = PetMovement.destination(frame: frame, bounds: bounds,
                                            pointer: CGPoint(x: frame.minX, y: frame.midY))
        precondition(right == CGPoint(x: -380, y: 100))
        let left = PetMovement.destination(frame: frame, bounds: bounds,
                                           pointer: CGPoint(x: frame.maxX, y: frame.midY))
        precondition(left == CGPoint(x: -820, y: 100))
        let edge = CGRect(x: -146, y: 100, width: 146, height: 150)
        let fallback = PetMovement.destination(frame: edge, bounds: bounds,
                                               pointer: CGPoint(x: edge.minX, y: edge.midY))
        precondition(fallback == CGPoint(x: -366, y: 100))
        let narrow = CGRect(x: 0, y: 0, width: 146, height: 500)
        let vertical = PetMovement.destination(frame: CGRect(x: 0, y: 0, width: 146, height: 150),
                                               bounds: narrow, pointer: .zero)
        precondition(vertical == CGPoint(x: 0, y: 150))
        precondition(PetMovement.destination(frame: CGRect(x: 0, y: 0, width: 146, height: 150),
                                             bounds: CGRect(x: 0, y: 0, width: 146, height: 150),
                                             pointer: .zero) == nil)
    }
}
