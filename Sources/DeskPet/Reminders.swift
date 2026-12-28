import UserNotifications

struct Reminder: Equatable {
    static let prefix = "deskpet.task."
    static let budget = 48
    let id: UUID
    let title: String
    let time: Date
    var key: String { Self.prefix + id.uuidString }

    init?(_ task: Todo) {
        guard task.completed == nil, let reminder = task.reminder else { return nil }
        id = task.id
        title = task.title
        time = reminder
    }

    static func upcoming(_ tasks: [Todo], now: Date) -> [Reminder] {
        tasks.compactMap(Reminder.init).filter { $0.time > now }.sorted {
            $0.time == $1.time ? $0.key < $1.key : $0.time < $1.time
        }
    }

    func matches(_ request: UNNotificationRequest) -> Bool {
        request.identifier == key && request.content.title == title &&
            (request.content.userInfo["time"] as? NSNumber)?.int64Value == time.milliseconds
    }

    var request: UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = "A little reminder from DeskPet."
        content.categoryIdentifier = "task"
        content.userInfo = ["id": id.uuidString, "time": time.milliseconds]
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, time.timeIntervalSinceNow),
                                                        repeats: false)
        return UNNotificationRequest(identifier: key, content: content, trigger: trigger)
    }
}

@MainActor
final class Reminders {
    let center = UNUserNotificationCenter.current()
    private var running = false
    private var dirty = false
    private var prompt = false
    private var timer: Timer?

    func reconcile(_ app: Companion, ask: Bool = false) async {
        prompt = prompt || ask
        dirty = true
        guard !running else { return }
        running = true
        defer { running = false }
        while dirty {
            dirty = false
            let requestPermission = prompt
            prompt = false
            timer?.invalidate()
            do {
                let tasks = try await app.store.list()
                let future = Reminder.upcoming(tasks, now: Date())
                if let first = future.first {
                    let next = Timer(fire: first.time.addingTimeInterval(1), interval: 0, repeats: false) { _ in
                        Task { @MainActor in await app.refresh() }
                    }
                    RunLoop.main.add(next, forMode: .common)
                    timer = next
                }
                app.warning = try await schedule(tasks, future: future, ask: requestPermission)
            } catch {
                app.warning = "Reminder sync failed: \(error.localizedDescription)"
            }
        }
    }

    private func schedule(_ tasks: [Todo], future: [Reminder], ask: Bool) async throws -> String? {
        let pending = await center.pendingNotificationRequests()
        let delivered = await center.deliveredNotifications()
        let desired = future.prefix(Reminder.budget)
        let active = tasks.compactMap(Reminder.init)
        center.removeDeliveredNotifications(withIdentifiers: delivered.map(\.request).filter { request in
            request.identifier.hasPrefix(Reminder.prefix) && !active.contains { $0.matches(request) }
        }.map(\.identifier))
        center.removePendingNotificationRequests(withIdentifiers: pending.filter { request in
            request.identifier.hasPrefix(Reminder.prefix) && !desired.contains { $0.key == request.identifier }
        }.map(\.identifier))
        guard !future.isEmpty else { return nil }
        var status = await center.notificationSettings().authorizationStatus
        if status == .notDetermined && ask {
            _ = try await center.requestAuthorization(options: [.alert])
            status = await center.notificationSettings().authorizationStatus
        }
        guard status == .authorized || status == .provisional else {
            return "Notifications off. Enable them to receive reminders."
        }
        var failures: [String] = []
        for reminder in desired where !pending.contains(where: reminder.matches) {
            guard reminder.time > Date() else { continue }
            do { try await center.add(reminder.request) }
            catch { failures.append(error.localizedDescription) }
        }
        if let first = failures.first { return "\(failures.count) reminders failed: \(first)" }
        return future.count > Reminder.budget ? "Only the next \(Reminder.budget) reminders are scheduled. Keep DeskPet running to schedule later ones." : nil
    }
}
