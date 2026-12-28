import Foundation
import SQLite3

struct Todo: Identifiable, Equatable, Sendable {
    let id: UUID
    var title: String
    var notes = ""
    var due: Date?
    var reminder: Date?
    var created = Date()
    var completed: Date?

    init(_ title: String = "", id: UUID = UUID()) {
        self.id = id
        self.title = title
    }
}

struct Problem: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

extension Date {
    var milliseconds: Int64 { Int64((timeIntervalSince1970 * 1000).rounded()) }
}

actor Store {
    private var db: OpaquePointer?

    deinit { sqlite3_close(db) }

    func open(path: String? = nil) throws {
        if db != nil { return }
        let file: String
        if let path {
            file = path
        } else {
            let dir = URL.applicationSupportDirectory.appending(path: "DeskPet")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            file = dir.appending(path: "DeskPet.sqlite").path
        }
        do {
            guard sqlite3_open(file, &db) == SQLITE_OK else { throw failure }
            sqlite3_busy_timeout(db, 2000)
            let version = try statement("PRAGMA user_version") { s in
                guard sqlite3_step(s) == SQLITE_ROW else { throw failure }
                return sqlite3_column_int(s, 0)
            }
            guard version <= 1 else { throw Problem("This database requires a newer DeskPet.") }
            if version == 0 {
                let migration = """
                BEGIN IMMEDIATE;
                CREATE TABLE tasks (
                    id TEXT PRIMARY KEY NOT NULL, title TEXT NOT NULL, notes TEXT NOT NULL DEFAULT '',
                    status TEXT NOT NULL CHECK(status IN ('open','completed')),
                    due_at INTEGER, reminder_at INTEGER, created_at INTEGER NOT NULL,
                    updated_at INTEGER NOT NULL, completed_at INTEGER,
                    CHECK((status='open') = (completed_at IS NULL))
                );
                CREATE INDEX idx_tasks_status_due ON tasks(status,due_at);
                CREATE INDEX idx_tasks_reminders ON tasks(status,reminder_at);
                PRAGMA user_version=1;
                COMMIT;
                """
                guard sqlite3_exec(db, migration, nil, nil, nil) == SQLITE_OK else { throw failure }
            }
        } catch {
            sqlite3_close(db) // Closing rolls back any incomplete migration.
            db = nil
            throw error
        }
    }

    private var failure: Problem { Problem(String(cString: sqlite3_errmsg(db))) }

    private func statement<T>(_ sql: String, _ body: (OpaquePointer) throws -> T) throws -> T {
        guard let db else { throw Problem("Task storage is unavailable.") }
        var query: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &query, nil) == SQLITE_OK, let query else {
            throw failure
        }
        defer { sqlite3_finalize(query) }
        return try body(query)
    }

    func list() throws -> [Todo] {
        try statement("""
            SELECT id,title,notes,due_at,reminder_at,created_at,completed_at FROM tasks
            ORDER BY completed_at IS NOT NULL, completed_at DESC, due_at IS NULL,
                     due_at, CASE WHEN due_at IS NULL THEN created_at END DESC, id
            """) { s in
            func text(_ i: Int32) -> String { String(cString: sqlite3_column_text(s, i)) }
            func date(_ i: Int32) -> Date? {
                sqlite3_column_type(s, i) == SQLITE_NULL ? nil :
                    Date(timeIntervalSince1970: Double(sqlite3_column_int64(s, i)) / 1000)
            }
            var result: [Todo] = []
            while true {
                switch sqlite3_step(s) {
                case SQLITE_ROW:
                    guard let id = UUID(uuidString: text(0)), let created = date(5) else {
                        throw Problem("Invalid task record.")
                    }
                    var item = Todo(text(1), id: id)
                    item.notes = text(2)
                    item.due = date(3)
                    item.reminder = date(4)
                    item.created = created
                    item.completed = date(6)
                    result.append(item)
                case SQLITE_DONE: return result
                default: throw failure
                }
            }
        }
    }

    private enum Value {
        case text(String), date(Date?)
    }

    private func write(_ sql: String, _ values: [Value]) throws {
        try statement(sql) { s in
            for (offset, value) in values.enumerated() {
                let i = Int32(offset + 1)
                let code: Int32
                switch value {
                case .text(let text):
                    code = sqlite3_bind_text(s, i, text, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
                case .date(let date?):
                    code = sqlite3_bind_int64(s, i, date.milliseconds)
                case .date(nil):
                    code = sqlite3_bind_null(s, i)
                }
                guard code == SQLITE_OK else { throw failure }
            }
            guard sqlite3_step(s) == SQLITE_DONE else { throw failure }
            guard sqlite3_changes(db) == 1 else {
                throw Problem("This task or reminder has already changed. Refresh and try again.")
            }
        }
    }

    func save(_ item: Todo, original: Todo?, now: Date = Date()) throws {
        let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...200).contains(title.count) else { throw Problem("Title must be 1–200 characters.") }
        guard item.notes.count <= 2000 else { throw Problem("Notes cannot exceed 2,000 characters.") }
        guard !title.contains("\0"), !item.notes.contains("\0") else { throw Problem("Remove null characters.") }
        if let time = item.reminder, time != original?.reminder, time <= now {
            throw Problem("Choose a future reminder time.")
        }
        let values: [Value] = [.text(title), .text(item.notes), .date(item.due),
                               .date(item.reminder), .date(now), .text(item.id.uuidString)]
        if let original {
            try write("""
                UPDATE tasks SET title=?,notes=?,due_at=?,reminder_at=?,updated_at=?
                WHERE id=? AND reminder_at IS ?
                """, values + [.date(original.reminder)])
        } else {
            try write("""
                INSERT INTO tasks(title,notes,due_at,reminder_at,updated_at,id,created_at,status)
                VALUES(?,?,?,?,?,?,?,'open')
                """, values + [.date(now)])
        }
    }

    func toggle(_ item: Todo, now: Date = Date()) throws {
        let closing = item.completed == nil
        try write("UPDATE tasks SET status=?,completed_at=?,updated_at=? WHERE id=? AND status=?",
                  [.text(closing ? "completed" : "open"), .date(closing ? now : nil),
                   .date(now), .text(item.id.uuidString), .text(closing ? "open" : "completed")])
    }

    func delete(_ id: UUID) throws {
        try write("DELETE FROM tasks WHERE id=?", [.text(id.uuidString)])
    }

    func snooze(_ id: UUID, expected: Date, now: Date = Date()) throws {
        try write("UPDATE tasks SET reminder_at=?,updated_at=? WHERE id=? AND status='open' AND reminder_at=?",
                  [.date(now.addingTimeInterval(600)), .date(now), .text(id.uuidString), .date(expected)])
    }
}
