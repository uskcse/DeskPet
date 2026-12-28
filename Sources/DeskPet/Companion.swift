import AppKit
import SwiftUI
import UserNotifications
import ServiceManagement

enum Page { case tasks, editor, game, settings }
enum Pose { case idle, attentive, celebrate, wave, play, invite }

@MainActor
final class Companion: NSObject, NSApplicationDelegate, ObservableObject, UNUserNotificationCenterDelegate {
    let store = Store()
    let reminders = Reminders()
    private var status: NSStatusItem!
    private let menu = NSMenu()
    private let pet = PetPanel()
    private let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 370, height: 468),
                                styleMask: [.titled, .closable], backing: .buffered, defer: false)
    @Published var page = Page.tasks
    @Published var items: [Todo] = []
    @Published var editing: Todo?
    @Published var ready = false
    @Published var message: String?
    @Published var warning: String?
    @Published var pose = Pose.idle
    @Published var login = SMAppService.mainApp.status
    @Published var active = false
    @Published var dragging = false
    @Published var running = false
    @Published var visible = UserDefaults.standard.object(forKey: "petVisible") as? Bool ?? true
    private var pendingCelebration = false
    private var transient: Task<Void, Never>?
    private var eligibleSeconds = 0
    private var sleeping = false
    private var queued: [UNNotificationResponse] = []
    private var revision = 0

    func applicationDidFinishLaunching(_ notification: Notification) {
        reminders.center.delegate = self
        let snooze = UNNotificationAction(identifier: "snooze", title: "Snooze 10 minutes")
        let open = UNNotificationAction(identifier: "open", title: "Open task", options: .foreground)
        reminders.center.setNotificationCategories([
            UNNotificationCategory(identifier: "task", actions: [open, snooze], intentIdentifiers: [])
        ])
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status.button?.image = NSImage(systemSymbolName: "pawprint.fill", accessibilityDescription: "DeskPet")
        status.menu = menu
        let main = NSMenu()
        let edit = NSMenu(title: "Edit")
        main.addItem(withTitle: "Edit", action: nil, keyEquivalent: "").submenu = edit
        for (name, key, action) in [("Cut", "x", #selector(NSText.cut(_:))),
                                    ("Copy", "c", #selector(NSText.copy(_:))),
                                    ("Paste", "v", #selector(NSText.paste(_:))),
                                    ("Select All", "a", #selector(NSText.selectAll(_:)))] {
            edit.addItem(withTitle: name, action: action, keyEquivalent: key)
        }
        NSApp.mainMenu = main
        for (title, action) in [("Hide Pet", #selector(togglePet)), ("Tasks", #selector(tasks)),
                                ("Play", #selector(play)), ("Settings", #selector(settings)),
                                ("Quit DeskPet", #selector(quit))] {
            menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
        }
        pet.setup(self, menu: menu)
        panel.title = "DeskPet"
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.contentView = NSHostingView(rootView: Dashboard().environmentObject(self))
        panel.delegate = self
        updateVisibility()
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(self, selector: #selector(sleep), name: NSWorkspace.willSleepNotification, object: nil)
        workspace.addObserver(self, selector: #selector(wake), name: NSWorkspace.didWakeNotification, object: nil)
        for name in [NSNotification.Name.NSSystemTimeZoneDidChange, .NSCalendarDayChanged, .NSSystemClockDidChange] {
            NotificationCenter.default.addObserver(self, selector: #selector(reload), name: name, object: nil)
        }
        Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.invitationTick() }
        }
        reload()
    }

    @objc func reload() { Task { await refresh() } }

    func refresh(ask: Bool = false) async {
        revision += 1
        let current = revision
        do {
            try await store.open()
            let snapshot = try await store.list()
            if current == revision {
                items = snapshot
                ready = true
                let responses = queued
                queued.removeAll()
                for response in responses { handle(response) }
            }
            await reminders.reconcile(self, ask: ask)
        } catch {
            ready = false
            report(error)
        }
    }

    func report(_ error: Error) {
        message = error.localizedDescription
        if !panel.isVisible {
            page = .tasks
            placePanel()
            panel.orderFrontRegardless()
        }
    }

    func save(_ draft: Todo, original: Todo?) async throws {
        try await store.save(draft, original: original)
        draftDirty = false
        editing = nil
        show(.tasks)
        await refresh(ask: draft.reminder != nil && draft.reminder != original?.reminder)
    }

    func toggle(_ item: Todo) {
        Task {
            do {
                try await store.toggle(item)
                if item.completed == nil {
                    if panel.isVisible && page == .game { pendingCelebration = true }
                    else { react(.celebrate) }
                }
                await refresh()
            } catch { report(error) }
        }
    }

    func remove(_ item: Todo) {
        Task {
            do { try await store.delete(item.id); await refresh() }
            catch { report(error) }
        }
    }

    @objc func togglePet() { visible.toggle(); updateVisibility() }
    private func updateVisibility() {
        UserDefaults.standard.set(visible, forKey: "petVisible")
        menu.item(at: 0)?.title = visible ? "Hide Pet" : "Show Pet"
        if visible { pet.orderFrontRegardless() } else { pet.stopRunning(); pet.orderOut(nil) }
        resetPose()
    }

    @objc func tasks() { show(.tasks) }
    @objc func settings() { show(.settings) }
    @objc func play() { show(.game) }
    @objc func quit() { NSApp.terminate(nil) }

    func petClick() {
        if pose == .invite { play() }
        else if panel.isVisible { panel.performClose(nil) }
        else { tasks() }
    }

    func show(_ destination: Page) {
        if page == .editor && panel.isVisible && destination != .editor && !allowDiscard() { return }
        page = destination
        if !panel.isVisible { placePanel() }
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        resetPose()
    }

    var draftDirty = false
    func allowDiscard() -> Bool {
        guard draftDirty else { return true }
        let alert = NSAlert()
        alert.messageText = "Discard unsaved changes?"
        alert.addButton(withTitle: "Keep editing")
        alert.addButton(withTitle: "Discard")
        guard alert.runModal() == .alertSecondButtonReturn else { return false }
        draftDirty = false
        return true
    }

    private func placePanel() {
        guard let bounds = pet.screen?.visibleFrame ?? NSScreen.main?.visibleFrame else { return }
        let size = panel.frame.size
        let right = pet.frame.maxX + 8
        let x = right + size.width <= bounds.maxX ? right : pet.frame.minX - size.width - 8
        panel.setFrameOrigin(NSPoint(x: max(bounds.minX, min(x, bounds.maxX - size.width)),
                                     y: max(bounds.minY, min(pet.frame.minY, bounds.maxY - size.height))))
    }

    func resetPose() {
        transient?.cancel()
        if panel.isVisible && page == .game { pose = .play }
        else if pendingCelebration {
            pendingCelebration = false
            react(.celebrate)
        } else { pose = panel.isVisible ? .attentive : .idle }
    }

    func react(_ newPose: Pose) {
        guard visible, !(pose == .celebrate && newPose == .wave) else { return }
        transient?.cancel()
        pose = newPose
        if newPose == .celebrate && UserDefaults.standard.bool(forKey: "soundEnabled") {
            NSSound(named: "Pop")?.play()
        }
        transient = Task {
            do { try await Task.sleep(for: .seconds(newPose == .invite ? 15 : 1.5)) }
            catch { return }
            resetPose()
        }
    }

    private func invitationTick() {
        let defaults = UserDefaults.standard
        guard visible, active, !dragging, !running, page == .tasks, pose == .idle || pose == .attentive,
              defaults.object(forKey: "playInvitations") as? Bool ?? true else { return }
        eligibleSeconds += 60
        guard eligibleSeconds >= 7200,
              Date().timeIntervalSince1970 - defaults.double(forKey: "lastInvitationAt") >= 7200 else { return }
        eligibleSeconds = 0
        defaults.set(Date().timeIntervalSince1970, forKey: "lastInvitationAt")
        react(.invite)
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        pet.restore()
        if panel.isVisible { placePanel() }
    }
    func applicationDidBecomeActive(_ notification: Notification) {
        active = !sleeping
        login = SMAppService.mainApp.status
        reload()
    }
    func applicationDidResignActive(_ notification: Notification) { active = false }
    @objc private func sleep() { sleeping = true; active = false; pet.stopRunning() }
    @objc private func wake() { sleeping = false; active = NSApp.isActive; reload() }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        await MainActor.run { if self.pose != .play { self.react(.wave) } }
        return [.banner, .list]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        await MainActor.run { self.handle(response) }
    }

    private func handle(_ response: UNNotificationResponse) {
        guard ready else { queued.append(response); return }
        let info = response.notification.request.content.userInfo
        guard let raw = info["id"] as? String, let id = UUID(uuidString: raw),
              let time = info["time"] as? NSNumber else { report(Problem("Invalid reminder.")); return }
        if response.actionIdentifier == "snooze" {
            Task {
                do {
                    try await store.snooze(id, expected: Date(timeIntervalSince1970: time.doubleValue / 1000))
                    await refresh()
                } catch { report(error) }
            }
        } else {
            guard let item = items.first(where: { $0.id == id }) else {
                report(Problem("This task no longer exists.")); return
            }
            guard allowDiscard() else { return }
            editing = item
            show(.editor)
        }
    }
}

extension Companion: NSWindowDelegate {
    func windowShouldClose(_ sender: NSWindow) -> Bool { allowDiscard() }
    func windowWillClose(_ notification: Notification) {
        page = .tasks
        editing = nil
        Task { resetPose() }
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        allowDiscard() ? .terminateNow : .terminateCancel
    }
}
