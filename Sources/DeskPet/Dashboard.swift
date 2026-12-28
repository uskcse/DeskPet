import SwiftUI
import ServiceManagement

struct Dashboard: View {
    @EnvironmentObject var app: Companion

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: "pawprint.fill").foregroundStyle(.orange)
                Text(title).font(.system(.title2, design: .rounded, weight: .bold))
                Spacer()
                if app.page == .tasks {
                    Button(action: app.play) { Label("Play", systemImage: "gamecontroller") }
                    Button(action: app.settings) { Image(systemName: "gearshape") }.accessibilityLabel("Settings")
                } else {
                    Button("Back", action: app.tasks).keyboardShortcut(.cancelAction)
                }
            }
            if let message = app.message {
                HStack {
                    Text(message).foregroundStyle(.red)
                    Spacer()
                    Button("Retry") { app.message = nil; app.reload() }
                }.font(.caption)
            }
            switch app.page {
            case .tasks: TaskList()
            case .editor: Editor(original: app.editing).id(app.editing?.id)
            case .settings: Preferences()
            case .game: TreatGame()
            }
            Spacer(minLength: 0)
        }
        .padding(18)
        .frame(width: 370, height: 468, alignment: .topLeading)
        .background(LinearGradient(colors: [.orange.opacity(0.11), .clear], startPoint: .topLeading, endPoint: .bottom))
    }

    private var title: String {
        switch app.page {
        case .tasks: return "My tasks"
        case .editor: return app.editing == nil ? "New task" : "Edit task"
        case .settings: return "Settings"
        case .game: return "Catch the Treat"
        }
    }
}

private struct TaskList: View {
    @EnvironmentObject var app: Companion
    @State private var deleting: Todo?
    @State private var expanded = false

    var body: some View {
        if let warning = app.warning {
            VStack(alignment: .leading) {
                Text(warning).font(.caption)
                HStack {
                    Button("Retry") { Task { await app.refresh(ask: true) } }
                    Button("Notification settings") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }.controlSize(.small)
            }
        }
        TimelineView(.everyMinute) { tick in
            let now = tick.date
            let open = app.items.filter { $0.completed == nil }
            let done = app.items.filter { $0.completed != nil }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    if app.ready && open.isEmpty {
                        Label("All clear. Time for a stretch!", systemImage: "sun.max.fill")
                            .foregroundStyle(.secondary).padding(.vertical)
                    }
                    group("Today", open.filter { $0.due.map { Calendar.current.compare($0, to: now, toGranularity: .day) != .orderedDescending } == true }, now)
                    group("Upcoming", open.filter { $0.due.map { Calendar.current.compare($0, to: now, toGranularity: .day) == .orderedDescending } == true }, now)
                    group("No due date", open.filter { $0.due == nil }, now)
                    if !done.isEmpty {
                        DisclosureGroup("Completed (\(done.count))", isExpanded: $expanded) {
                            ForEach(done) { row($0, now) }
                        }
                    }
                }
            }
        }
        Button {
            app.editing = nil
            app.show(.editor)
        } label: {
            Label("Add task", systemImage: "plus").frame(maxWidth: .infinity)
        }.buttonStyle(.borderedProminent).controlSize(.large).keyboardShortcut("n").disabled(!app.ready)
        .alert("Delete this task permanently?", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), presenting: deleting) { item in
            Button("Delete", role: .destructive) { app.remove(item) }
            Button("Cancel", role: .cancel) {}
        } message: { Text($0.title) }
    }

    @ViewBuilder private func group(_ title: String, _ items: [Todo], _ now: Date) -> some View {
        if !items.isEmpty {
            Text(title).font(.headline).padding(.top, 4)
            ForEach(items) { row($0, now) }
        }
    }

    private func row(_ item: Todo, _ now: Date) -> some View {
        HStack {
            Button { app.toggle(item) } label: {
                Image(systemName: item.completed == nil ? "circle" : "checkmark.circle.fill")
                    .font(.title3).foregroundStyle(.teal)
            }.accessibilityLabel((item.completed == nil ? "Complete " : "Reopen ") + item.title)
            Button {
                app.editing = item
                app.show(.editor)
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title).strikethrough(item.completed != nil).lineLimit(2)
                    if let due = item.due {
                        let late = item.completed == nil && due < now
                        Text((late ? "Overdue · " : "") + due.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption).foregroundStyle(late ? Color.red : Color.secondary)
                    }
                    if let time = item.reminder, item.completed == nil {
                        Label(time <= now ? "Past reminder" : time.formatted(date: .numeric, time: .shortened),
                              systemImage: "bell").font(.caption).foregroundStyle(.secondary)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            Button { deleting = item } label: { Image(systemName: "trash") }
                .accessibilityLabel("Delete \(item.title)")
        }
        .disabled(!app.ready).buttonStyle(.plain).padding(10)
        .background(.background, in: RoundedRectangle(cornerRadius: 12))
    }
}

private struct Editor: View {
    @EnvironmentObject var app: Companion
    let original: Todo?
    @State private var draft: Todo
    @State private var saving = false
    @State private var error: String?

    init(original: Todo?) {
        self.original = original
        _draft = State(initialValue: original ?? Todo())
    }

    var body: some View {
        TextField("Task title", text: $draft.title).textFieldStyle(.roundedBorder)
        Text("Notes").font(.headline)
        TextEditor(text: $draft.notes).frame(height: 80).accessibilityLabel("Notes")
            .clipShape(RoundedRectangle(cornerRadius: 8))
        date("Due", $draft.due)
        date("Reminder", $draft.reminder)
        if let error { Text(error).font(.caption).foregroundStyle(.red) }
        HStack {
            Spacer()
            Button("Save") {
                saving = true
                Task {
                    defer { saving = false }
                    do { try await app.save(draft, original: original) }
                    catch { self.error = error.localizedDescription }
                }
            }
            .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            .disabled(saving || !app.ready)
        }.onChange(of: draft) { _ in app.draftDirty = true }
    }

    private func date(_ label: String, _ value: Binding<Date?>) -> some View {
        HStack {
            Toggle(label, isOn: Binding(get: { value.wrappedValue != nil }, set: {
                value.wrappedValue = $0 ? Date().addingTimeInterval(3600) : nil
            }))
            Spacer()
            if let selection = Binding(value) {
                DatePicker(label, selection: selection, displayedComponents: [.date, .hourAndMinute])
                    .labelsHidden().controlSize(.small)
            }
        }
    }
}

private struct Preferences: View {
    @EnvironmentObject var app: Companion
    @AppStorage("soundEnabled") private var sound = false
    @AppStorage("reduceMotion") private var reduced = false
    @AppStorage("playInvitations") private var invites = true
    @AppStorage("petKind") private var kind = PetKind.cat
    @AppStorage("playfulEscape") private var escape = true

    var body: some View {
        Picker("Your pet", selection: $kind) {
            ForEach(PetKind.allCases) { pet in Text(pet.title).tag(pet) }
        }
        Toggle("Pet runs away when clicked", isOn: $escape)
        Text("Open tasks from the paw menu. Turn this off to click the pet for tasks.")
            .font(.caption).foregroundStyle(.secondary)
        Toggle("Show desktop pet", isOn: Binding(get: { app.visible }, set: { _ in app.togglePet() }))
        Toggle("Sound effects", isOn: $sound)
        Toggle("Reduce motion", isOn: $reduced)
        Toggle("Offer occasional treat breaks", isOn: $invites)
        Toggle("Launch at login", isOn: Binding(get: { app.login == .enabled }, set: { enabled in
            do {
                if enabled { try SMAppService.mainApp.register() }
                else { try SMAppService.mainApp.unregister() }
            } catch { app.report(error) }
            app.login = SMAppService.mainApp.status
        }))
        if app.login == .requiresApproval {
            Button("Approve in Login Items") { SMAppService.openSystemSettingsLoginItems() }
        }
        Divider()
        Text("Tasks stay on this Mac. Notification previews may show task titles, but never your notes.")
            .foregroundStyle(.secondary)
    }
}
