# DeskPet — Low-Level Design

**Status:** Local v1 build · **Platform:** macOS 13+ · **Storage:** Local only

DeskPet is a small desktop companion that keeps a to-do list, celebrates
progress, and occasionally offers a short game. It should feel present without
interrupting work. The pet never takes focus on its own, starts a game without
permission, or makes the user feel guilty for ignoring it.

### Build and run

Use a recent Swift toolchain with the macOS SDK (Xcode Command Line Tools).
Run `make test` for the standalone Swift checks and `make run` to build,
ad-hoc sign, and open [DeskPet.app](.build/DeskPet.app). Use the app bundle
rather than `swift run` so macOS can identify the notification sender.
Quit the existing instance from the paw menu before rebuilding. `make app`
only builds the bundle. This is a local build, not a notarized distribution.

Click the pet and it runs away; drag it to reposition. Use the menu-bar
paw to open Tasks or Settings, where you can choose a cat, dog, rabbit, or
mini bot and turn off the run-away interaction. With that option off, or
when Reduce Motion is enabled, clicking the pet opens tasks. To test a reminder, add a task with a future
reminder, allow notifications, and check the banner's snooze action. Verify
login registration separately in System Settings; move the bundle to a stable
location before enabling it.

The implementation combines lifecycle, panel routing, and pet reactions in
`Companion`, and task validation and SQLite operations in the `Store` actor.
The interfaces below describe logical responsibilities, not separate packages.

## 1. Scope and design decisions

| Area | v1 decision |
| --- | --- |
| Desktop integration | AppKit for the pet window, menu bar, and display changes |
| Views | SwiftUI hosted in AppKit windows and panels |
| Tasks | SQLite with transactional migrations and a single serialized writer |
| Reminders | Local notifications through `UserNotifications` |
| Preferences | `UserDefaults`; `SMAppService` for launch at login |
| Play | One optional 20-second game, **Catch the Treat** |
| Privacy | No accounts, network requests, telemetry, or cloud synchronization |

Recurring tasks, AI chat, calendar integration, multiple simultaneous pets, multiplayer,
and persistent game scores are outside v1.

## 2. User experience

### 2.1 The companion

Choose one companion at a time: a cream cat, a floppy-eared dog, a long-eared
rabbit, or an antenna-topped mini bot. The choice changes the artwork immediately
without changing tasks, position, or reminders. Their expressions communicate
what they are doing even when sound and motion are off.

| Trigger | Pet response | Example copy |
| --- | --- | --- |
| Idle | Blinks, breathes, occasionally stretches | No text |
| Click pet | Runs away with animated feet if playful escape is enabled | No text |
| Task panel opens | Tilts its head toward the panel | “What shall we tackle?” |
| Task completed | Raises both paws; a star appears | “One more done!” |
| Reminder arrives | Waves once, without moving the window | “A little reminder.” |
| Play invitation | Holds up a treat | “20-second treat break?” |
| Invitation dismissed | Returns to idle | No follow-up |
| Game ends | Smiles and shows the score | “You caught 7 treats!” |

Copy is illustrative. Use localized strings and plural-aware score formatting.
Never show task notes in pet speech bubbles.

### 2.2 Desktop and task panel

```text
+---------------------------------------+
| Today                       Settings  |
| [ ] Send the proposal      Overdue    |
| [ ] Water the plants       4:30 PM    |
|                                       |
| Upcoming                              |
| [ ] Book tickets           Tomorrow   |
|                                       |
| > Completed (2)                       |
| + Add task                     Play   |
+---------------------------------------+
                              /\_/\
                             ( o.o )
                              > ^ <
```

- **Click** the pet to make it run away. **Drag** to reposition it. A drag
  must not also trigger an escape on release. Click detection happens on
  release, so dragging remains possible. Play invitations still open the game.
- When playful escape is off, Reduce Motion is enabled, or there is no room
  to move, clicking toggles the task panel instead. VoiceOver activation
  always opens tasks (or accepts the play invitation) without running away.
- **Right-click** for Tasks, Play, Settings, Hide Pet, and Quit. The menu bar
  also provides Show Pet so a hidden pet is always recoverable.
- Open the panel beside the pet, flipping sides and clamping to the visible
  display frame as needed. Only explicit user actions activate an editor.
- Group open tasks into Today (including overdue), Upcoming, and No due date.
  Put completed tasks in a collapsible section. An empty list offers **Add task**.
- The editor has title, notes, optional due time, optional reminder time,
  Save, and Cancel. Keep unsaved input visible after validation or write errors.
  Ask for confirmation before permanent deletion.
- Give each control a VoiceOver label and keyboard action. Use text as well
  as color for overdue and reminder status. Escape closes the current transient
  surface; confirm before discarding unsaved edits.

## 3. Architecture and ownership

```mermaid
flowchart TD
    App[AppCoordinator] --> UI[Menu bar and SwiftUI panels]
    App --> Window[PetWindowController]
    UI --> Tasks[TaskService]
    Tasks --> Repo[SQLiteTaskRepository]
    Tasks --> Reminders[ReminderCoordinator]
    Reminders --> Repo
    Reminders --> OS[UNUserNotificationCenter]
    UI --> Game[GameSession]
    UI --> Settings[SettingsService]
    App --> Pet[PetCoordinator]
    Pet --> Window
    Settings --> Prefs[UserDefaults and SMAppService]
```

| Component | Owns | Contract |
| --- | --- | --- |
| `AppCoordinator` | App lifecycle and dependency wiring | Restore state, route notification actions, forward committed events to the pet |
| `PetWindowController` | Transparent, borderless, nonactivating floating panel | Show, hide, move, clamp, and restore the pet |
| `PetCoordinator` | Current pose, transient animation, invitation cooldown | Resolve competing events without changing task or game data |
| `TaskPanelModel` | Draft, visible task snapshot, loading and error states | Submit commands and display committed results |
| `TaskService` | Validation and task transitions | Serialize mutations and publish changes only after commit |
| `SQLiteTaskRepository` | SQLite connection and migrations | Execute parameterized queries and atomic mutations |
| `ReminderCoordinator` | Desired versus scheduled notifications | Reconcile from persisted tasks and report delivery limitations |
| `GameSession` | Score, target identity, active elapsed time | Start, accept a hit, pause, resume, finish, or cancel |
| `SettingsService` | Pet preferences and login-item status | Persist settings and expose actual system registration state |

Keep window, view-model, game, and animation updates on `@MainActor`. Run
SQLite operations on a dedicated serial queue. Never hold a database transaction
open while requesting notification permission or calling macOS services.
Pass immutable task snapshots across isolation boundaries.

### Startup and recovery

1. Install the notification delegate, register actions, and create the menu bar.
2. Load preferences and restore the pet if visible.
3. Open the database and apply outstanding migrations in order.
4. Load tasks, process any queued notification action, then reconcile reminders.
5. Observe app activation, wake, local day/time-zone changes, display changes,
   and accessibility settings. Refresh only the affected views and schedules.

If storage cannot open, keep the menu bar available, disable task mutations,
and offer Retry. Never replace unreadable data with a new empty database.

## 4. Persistence and domain rules

Store `DeskPet.sqlite` in the app's Application Support directory. Track the
schema version with `PRAGMA user_version`. Update the version in the same
transaction as the migration; roll back and report failure on error.

### 4.1 Task schema

```sql
CREATE TABLE tasks (
    id           TEXT PRIMARY KEY NOT NULL,
    title        TEXT NOT NULL,
    notes        TEXT NOT NULL DEFAULT '',
    status       TEXT NOT NULL CHECK (status IN ('open', 'completed')),
    due_at       INTEGER,
    reminder_at  INTEGER,
    created_at   INTEGER NOT NULL,
    updated_at   INTEGER NOT NULL,
    completed_at INTEGER,
    CHECK (
        (status = 'open' AND completed_at IS NULL) OR
        (status = 'completed' AND completed_at IS NOT NULL)
    )
);

CREATE INDEX idx_tasks_status_due ON tasks(status, due_at);
CREATE INDEX idx_tasks_reminders ON tasks(status, reminder_at);
```

- IDs are UUID strings. All timestamps are Unix milliseconds. Convert to
  local time for display; changing time zones does not move the stored instant.
- Trim title whitespace and require 1–200 Swift `Character` values. Notes
  allow up to 2,000. Validate in the service, not only in the editor.
- A due time does not imply a reminder. A new or changed reminder must be in
  the future. An unchanged past reminder does not block unrelated edits.
- Completion sets `completed_at` and retains the reminder time for reopening.
  Reopening clears `completed_at`; only a still-future reminder is rescheduled.
- Sort dated open tasks by due time ascending, undated open tasks by creation
  time descending, and completed tasks by completion time descending. Break
  ties by ID. Use local calendar boundaries, not fixed 24-hour offsets.

### 4.2 Preferences

| Key | Default | Behavior |
| --- | --- | --- |
| `petVisible` | `true` | Hiding stops pet animations and invitations, not reminders |
| `petKind` | `cat` | One of `cat`, `dog`, `rabbit`, or `bot`; persisted immediately |
| `playfulEscape` | `true` | Clicks trigger an escape instead of opening the panel |
| `petPosition` | Bottom-right of main display | Display UUID and normalized x/y within usable travel bounds |
| `soundEnabled` | `false` | Controls pet and game effects |
| `reduceMotion` | `false` | Reduce motion if this setting **or** system Reduce Motion is on |
| `playInvitations` | `true` | Enables passive invitations only |
| `lastInvitationAt` | Absent | Persist when shown so relaunch cannot reset the cooldown |

Launch at login defaults to off. Read its status from `SMAppService` rather
than maintaining a second preference that can drift from system settings.

For each axis, travel is `max(0, visibleFrameSize - petSize)`. Restore the
origin as `visibleFrameMin + clamp(normalizedPosition, 0, 1) * travel`.
When travel is zero, use the visible minimum and skip division when saving.
Fall back to the main display when the saved display is missing.

## 5. Task commands

The following Swift signatures describe the boundary between the panel,
notification actions, and the task service.

```swift
enum TaskStatus: String, Sendable {
    case open, completed
}

struct TaskInput: Sendable {
    var title: String
    var notes: String
    var dueAt: Date?
    var reminderAt: Date?
}

struct TaskItem: Identifiable, Sendable {
    let id: UUID
    let input: TaskInput
    let status: TaskStatus
    let createdAt: Date
    let updatedAt: Date
    let completedAt: Date?
}

protocol TaskService: Sendable {
    func list() async throws -> [TaskItem]
    func create(_ input: TaskInput) async throws -> TaskItem
    func edit(id: UUID, input: TaskInput) async throws -> TaskItem
    func complete(id: UUID) async throws
    func reopen(id: UUID) async throws
    func snooze(id: UUID, expectedReminder: Date) async throws
    func delete(id: UUID) async throws
}
```

Edits change only editable fields. Completion and reopening use conditional
updates against the expected status. A repeated completion produces no second
celebration. Distinguish a missing task from an already-applied transition.
Return field-specific validation errors, not-found, stale-action, or storage
errors to the caller. A scheduling warning is separate from a failed save.

### Completion sequence

```mermaid
sequenceDiagram
    actor User
    participant Panel
    participant Service as TaskService
    participant DB as SQLite
    participant Pet as PetCoordinator
    participant R as ReminderCoordinator
    User->>Panel: Check task
    Panel->>Service: complete(id)
    Service->>DB: Update open task in transaction
    alt Transition committed
        DB-->>Service: Changed row
        Service-->>Panel: Refresh committed task
        Service-->>Pet: Task completed via AppCoordinator
        Service->>R: Request reconciliation
        R-->>Panel: Surface warning if cleanup fails
    else Write failed
        DB-->>Service: Rollback and error
        Service-->>Panel: Restore checkbox and show Retry
    end
```

## 6. Reminders

Ask for notification permission only when the user first requests a reminder.
Save the task even if authorization is denied. Display **Notifications off**
with a link to system settings. Do not repeatedly prompt after denial.

### 6.1 Reconciliation algorithm

SQLite is the source of truth. Use `deskpet.task.<uuid>` as the stable request
identifier. Include the task ID and scheduled reminder timestamp in the action
payload so an old notification cannot overwrite a newer reminder.

1. Read open tasks with `reminder_at > now`, ordered by reminder time then ID.
2. Select the earliest 48 as the app's pending-request budget. This is a
   design choice, not a guaranteed macOS capacity.
3. Fetch pending requests and consider only the `deskpet.task.` namespace.
4. Remove obsolete requests. Add missing requests and replace requests whose
   title or fire time changed. Use one-shot triggers for the stored instant.
5. Remove delivered notifications for completed, deleted, or superseded tasks.
6. Report denied access, scheduling failures, and reminders outside the budget
   separately. Retry on the next reconciliation.

Run after mutations, launch, activation, wake, notification actions, and clock
changes. While running, refresh after the next scheduled instant to refill the
budget. Allow one pass at a time; if a change arrives during an asynchronous
pass, mark it dirty and run again from a fresh snapshot before becoming idle.

The app cannot replenish the queue while quit. Tell users when later reminders
need another launch. macOS controls actual delivery. Label elapsed reminders
**Past reminder**, not **Missed**, because elapsed time does not prove delivery
failed. Never replay a backlog on launch.

### 6.2 Actions

| Action | Behavior |
| --- | --- |
| Open task | Activate the panel and look up the task by ID; explain if deleted |
| Snooze 10 minutes | Atomically require an open task and matching reminder timestamp; set reminder to now + 10 minutes and reconcile |
| Stale snooze | Leave the task unchanged and explain that the reminder is no longer current |
| Foreground delivery | Request one gentle wave if visible and not playing; do not steal focus |

## 7. Pet behavior and play

### 7.1 Playful escape and animation arbitration

On mouse release without a drag, `PetPanel` selects a destination inside the
current screen's visible frame, preferring up to 220 points horizontally away
from the pointer. At an edge it tries the opposite direction, then up to 150
points vertically. If none gives at least 20 points of travel, it opens tasks.
The panel follows a 0.6-second eased path and animates the pet's feet. Its final
position is persisted using the existing display and normalized-position keys.
Hiding, sleeping, a display change, or another pointer action cancels movement.
No global mouse monitoring or accessibility permissions are needed. The
menu-bar Tasks item and VoiceOver activation remain available independently.

Evaluate the first applicable row on each event. The animation state never
controls task completion, reminder delivery, or game timing.

| Priority | Condition | Pose and exit |
| --- | --- | --- |
| 1 | Pet hidden | Stop animation timers; resume from current state when shown |
| 2 | Drag in progress | Surprised pose until release |
| 3 | Escape in progress | Running feet while moving; underlying pose is retained |
| 4 | Game active | Watch the target until game exits |
| 5 | Task completed | Celebrate for 1.5 seconds, then reevaluate |
| 6 | Foreground reminder | Wave once; skip during play |
| 7 | Task panel open | Attentive until closed |
| 8 | Otherwise | Idle |

Coalesce completions during play into one celebration at game exit. Cancel
obsolete animation callbacks when a higher-priority pose takes over. Reduced
motion uses static poses and text instead of bouncing or sliding.

### 7.2 Invitations

After two hours of eligible use, offer a small dismissible bubble beside the
pet. Count time only while the app is active, the pet is visible, invitations
are enabled, and no game or editor is open. Never show more than one invitation
per two wall-clock hours, including across restarts. Dismissal does not start
a game. Manual Play remains available when invitations are disabled.

### 7.3 Catch the Treat

Open a small panel beside the pet. Show a countdown, score, one treat, and
an Exit control. Each treat is a keyboard-focusable button; Space or Return
activates it. Move the same focused button to the next valid position without
overlapping the score or controls. Reduced motion changes position without
travel animation.

```mermaid
stateDiagram-v2
    [*] --> Ready
    Ready --> Playing: Start
    Playing --> Paused: App inactive or system sleeps
    Paused --> Playing: App active again
    Playing --> Finished: 20 active seconds elapsed
    Playing --> Cancelled: Close
    Paused --> Cancelled: Close
    Finished --> Playing: Play again
    Finished --> [*]: Close
    Cancelled --> [*]
```

- Start with score zero, a new target ID, and 20 seconds remaining.
- Measure active time with a monotonic clock. On pause, save remaining time
  and stop the timer. On resume, derive a fresh deadline from the remainder.
- Before scoring, require `playing`, a matching target ID, and `now < deadline`.
  Consume the ID before spawning a new target. Duplicate clicks cannot score
  twice, and a late timer callback cannot extend the game.
- On expiry, stop input and show the final score. On cancellation, release
  timers and discard the score. Neither path changes tasks.

## 8. Failure handling and privacy

| Failure | User-visible result | Recovery |
| --- | --- | --- |
| Invalid draft | Inline field error | Preserve draft and focus the field |
| Write fails | No false completion or celebration | Restore committed state and offer Retry |
| Migration fails | Task controls unavailable | Preserve database and retry opening |
| Reminder cleanup fails | Saved task plus scheduling warning | Retry reconciliation; reject stale actions |
| Display disappears | Pet stays reachable | Reposition on the main display |
| Login registration needs approval | Show actual approval status | Open Login Items settings |

Keep titles and notes out of diagnostic logs. Notification previews may expose
titles according to macOS lock-screen settings; never include notes. Local
storage does not imply application-level encryption.

## 9. Verification and delivery

Use a temporary SQLite database, a fake notification center, and controllable
wall and monotonic clocks. Test real window behavior and notification delivery
on macOS.

| Test | Acceptance criteria |
| --- | --- |
| Validation | Whitespace-only and 201-character titles fail; 200 characters pass; notes accept 2,000 but reject 2,001 |
| Persistence | Create, edit, complete, reopen, and delete survive restart; failed migration leaves the previous schema intact |
| Completion | Two completion commands yield one transition and one celebration; failed writes yield neither |
| Ordering | Overdue, today, upcoming, undated, and completed tasks appear correctly across midnight and time-zone changes |
| Reminder budget | With 49 future reminders, the first 48 are requested; removing one promotes the next on reconciliation |
| Reminder races | Editing during reconciliation converges on the latest time; stale snooze cannot revive a completed or rescheduled task |
| Permissions | Denial preserves the task and displays a warning; later authorization schedules future reminders |
| Pet placement | Dragging does not open the panel; unplugging a display restores a reachable pet; menu bar restores a hidden pet |
| Pet choice and escape | Choice persists across restart; each pet runs on click, stays within the visible frame, and stops when hidden; drag and invitation actions remain usable |
| Escape accessibility | Reduced Motion or disabling escape restores click-to-open; VoiceOver and menu-bar Tasks remain usable regardless of escape setting |
| Invitations | No automatic game, no invitation during editing or play, and no repeat within two hours after relaunch |
| Gameplay | Duplicate hits count once; a hit at exactly 20 seconds fails; pause excludes inactive time; closing cancels timers |
| Accessibility | Tasks and game work by keyboard and VoiceOver; reduced motion preserves feedback without movement |

**Suggested delivery order:** pet window and menu bar → task storage and panel
→ reminder scheduling and actions → game and pet reactions → end-to-end macOS
verification. Check keyboard access and reduced motion as each view is built.

## 10. Design change log

| Date | Change | Affected sections |
| --- | --- | --- |
| 2026-12-28 | Added selectable cat, dog, rabbit, and mini-bot artwork and persisted pet choice; click-to-escape behavior, accessible fallbacks, and movement boundaries | 1, 2, 4.2, 7.1, 9 |
