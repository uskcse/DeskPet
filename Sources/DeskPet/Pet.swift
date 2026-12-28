import SwiftUI

enum PetKind: String, CaseIterable, Identifiable {
    case cat, dog, rabbit, bot
    var id: String { rawValue }
    var title: String {
        switch self {
        case .cat: return "Cat"
        case .dog: return "Dog"
        case .rabbit: return "Rabbit"
        case .bot: return "Mini bot"
        }
    }
}

enum PetMovement {
    static func destination(frame: CGRect, bounds: CGRect, pointer: CGPoint) -> CGPoint? {
        let minX = bounds.minX, maxX = max(minX, bounds.maxX - frame.width)
        let minY = bounds.minY, maxY = max(minY, bounds.maxY - frame.height)
        let current = CGPoint(x: min(max(frame.minX, minX), maxX),
                              y: min(max(frame.minY, minY), maxY))
        let horizontalDirection: CGFloat = pointer.x <= frame.midX ? 1 : -1
        let verticalDirection: CGFloat = pointer.y <= frame.midY ? 1 : -1
        let candidates = [
            CGPoint(x: min(max(current.x + horizontalDirection * 220, minX), maxX), y: current.y),
            CGPoint(x: min(max(current.x - horizontalDirection * 220, minX), maxX), y: current.y),
            CGPoint(x: current.x, y: min(max(current.y + verticalDirection * 150, minY), maxY)),
            CGPoint(x: current.x, y: min(max(current.y - verticalDirection * 150, minY), maxY))
        ]
        return candidates.first { hypot($0.x - current.x, $0.y - current.y) >= 20 }
    }
}

final class PetPanel: NSPanel {
    private weak var companion: Companion?
    private var start = NSPoint.zero
    private var origin = NSPoint.zero
    private var context = NSMenu()
    private var runTimer: Timer?

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 146, height: 150),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        hidesOnDeactivate = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    }

    func setup(_ app: Companion, menu: NSMenu) {
        companion = app
        context = menu
        contentView = NSHostingView(rootView: PetView().environmentObject(app))
        restore()
    }

    private func identifier(_ screen: NSScreen) -> String? {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              let uuid = CGDisplayCreateUUIDFromDisplayID(number.uint32Value)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, uuid) as String
    }

    func restore() {
        stopRunning()
        let defaults = UserDefaults.standard
        let saved = defaults.string(forKey: "display")
        guard let screen = NSScreen.screens.first(where: { identifier($0) == saved }) ?? NSScreen.main else { return }
        let bounds = screen.visibleFrame
        let x = defaults.object(forKey: "petX") as? Double ?? 1
        let y = defaults.double(forKey: "petY")
        setFrameOrigin(NSPoint(x: bounds.minX + min(1, max(0, x)) * max(0, bounds.width - frame.width),
                               y: bounds.minY + min(1, max(0, y)) * max(0, bounds.height - frame.height)))
    }

    private func savePosition(on screen: NSScreen) {
        let bounds = screen.visibleFrame
        let defaults = UserDefaults.standard
        defaults.set(identifier(screen), forKey: "display")
        defaults.set((frame.minX - bounds.minX) / max(1, bounds.width - frame.width), forKey: "petX")
        defaults.set((frame.minY - bounds.minY) / max(1, bounds.height - frame.height), forKey: "petY")
    }

    func stopRunning() {
        guard runTimer != nil else { return }
        runTimer?.invalidate()
        runTimer = nil
        companion?.running = false
        if let screen { savePosition(on: screen) }
    }

    private func runAway(from pointer: CGPoint) -> Bool {
        let defaults = UserDefaults.standard
        let enabled = defaults.object(forKey: "playfulEscape") as? Bool ?? true
        guard enabled, !defaults.bool(forKey: "reduceMotion"),
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              let screen, let destination = PetMovement.destination(frame: frame, bounds: screen.visibleFrame, pointer: pointer) else {
            return false
        }
        let origin = frame.origin
        let started = ProcessInfo.processInfo.systemUptime
        companion?.running = true
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            let progress = min(1, (ProcessInfo.processInfo.systemUptime - started) / 0.6)
            let eased = 1 - pow(1 - progress, 3)
            self.setFrameOrigin(NSPoint(x: origin.x + (destination.x - origin.x) * eased,
                                        y: origin.y + (destination.y - origin.y) * eased))
            if progress >= 1 { self.stopRunning() }
        }
        runTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        return true
    }

    override func sendEvent(_ event: NSEvent) {
        let point = NSEvent.mouseLocation
        switch event.type {
        case .rightMouseDown:
            stopRunning()
            context.popUp(positioning: nil, at: point, in: nil)
        case .leftMouseDown:
            stopRunning()
            start = point
            origin = frame.origin
            companion?.dragging = false
        case .leftMouseDragged:
            let dx = point.x - start.x, dy = point.y - start.y
            guard companion?.dragging == true || hypot(dx, dy) > 4 else { return }
            if companion?.dragging == false { companion?.dragging = true }
            setFrameOrigin(NSPoint(x: origin.x + dx, y: origin.y + dy))
        case .leftMouseUp:
            if companion?.dragging != true {
                if companion?.pose == .invite && event.locationInWindow.y > 120 && event.locationInWindow.x > 99 {
                    companion?.resetPose()
                } else if companion?.pose == .invite {
                    companion?.petClick()
                } else if !runAway(from: start) {
                    companion?.petClick()
                }
                return
            }
            companion?.dragging = false
            guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? screen ?? NSScreen.main else { return }
            savePosition(on: screen)
            restore()
        default: super.sendEvent(event)
        }
    }
}

private struct PetView: View {
    @EnvironmentObject var app: Companion
    @Environment(\.accessibilityReduceMotion) var systemReduced
    @AppStorage("reduceMotion") var reduced = false
    @AppStorage("petKind") var kind = PetKind.cat

    var body: some View {
        let still = systemReduced || reduced || !app.visible || app.dragging
        ZStack(alignment: .top) {
            TimelineView(.animation(minimumInterval: 1 / 15, paused: still)) { timeline in
                let time = still ? 0 : timeline.date.timeIntervalSinceReferenceDate
                Canvas { canvas, _ in
                    let ink = Color(red: 0.29, green: 0.18, blue: 0.19)
                    let vanilla: Color = kind == .dog ? Color(red: 0.82, green: 0.65, blue: 0.46) :
                        kind == .rabbit ? Color(red: 0.94, green: 0.93, blue: 0.91) :
                        kind == .bot ? Color(red: 0.67, green: 0.83, blue: 0.87) :
                        Color(red: 1, green: 0.92, blue: 0.76)
                    let blush = Color(red: 1, green: 0.60, blue: 0.54)
                    func oval(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ color: Color, border: Bool = false) {
                        let path = Path(ellipseIn: CGRect(x: x, y: y, width: w, height: h))
                        canvas.fill(path, with: .color(color))
                        if border { canvas.stroke(path, with: .color(ink), lineWidth: 2.6) }
                    }
                    oval(22, 133, 104, 11, .black.opacity(0.16))
                    canvas.translateBy(x: 0, y: sin(time * (app.running ? 16 : 2)) * (app.running ? 4 : app.pose == .celebrate ? 5 : 1.2))
                    var tail = Path()
                    tail.move(to: CGPoint(x: 98, y: 128))
                    tail.addCurve(to: CGPoint(x: 123, y: 99 + sin(time * (app.running ? 14 : 3)) * 4),
                                  control1: CGPoint(x: 132, y: 137), control2: CGPoint(x: 138, y: 95))
                    if kind != .bot {
                        for (color, width) in [(ink, 16.0), (vanilla, 11.0)] {
                            canvas.stroke(tail, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round))
                        }
                    }
                    oval(36, 78, 74, 61, vanilla, border: true)
                    oval(50, 99, 46, 37, .white.opacity(0.7))
                    switch kind {
                    case .cat:
                        for x in [28.0, 87.0] {
                            var ear = Path()
                            ear.move(to: CGPoint(x: x, y: 68))
                            ear.addQuadCurve(to: CGPoint(x: x + 5, y: 34), control: CGPoint(x: x - 2, y: 33))
                            ear.addQuadCurve(to: CGPoint(x: x + 31, y: 55), control: CGPoint(x: x + 11, y: 32))
                            ear.closeSubpath()
                            canvas.fill(ear, with: .color(vanilla))
                            canvas.stroke(ear, with: .color(ink), lineWidth: 2.6)
                            oval(x + 5, 42, 11, 18, blush)
                        }
                    case .rabbit:
                        for x in [35.0, 91.0] {
                            oval(x, 12, 21, 62, vanilla, border: true)
                            oval(x + 6, 20, 9, 39, blush)
                        }
                    case .dog:
                        oval(12, 49, 35, 54, Color(red: 0.56, green: 0.37, blue: 0.25), border: true)
                        oval(99, 49, 35, 54, Color(red: 0.56, green: 0.37, blue: 0.25), border: true)
                    case .bot:
                        var antenna = Path()
                        antenna.move(to: CGPoint(x: 73, y: 49))
                        antenna.addLine(to: CGPoint(x: 73, y: 30))
                        canvas.stroke(antenna, with: .color(ink), lineWidth: 3)
                        oval(66, 22, 14, 14, .orange, border: true)
                    }
                    if kind == .bot {
                        let head = Path(roundedRect: CGRect(x: 21, y: 46, width: 104, height: 68), cornerRadius: 19)
                        canvas.fill(head, with: .color(vanilla))
                        canvas.stroke(head, with: .color(ink), lineWidth: 2.6)
                        let screen = Path(roundedRect: CGRect(x: 37, y: 63, width: 72, height: 36), cornerRadius: 10)
                        canvas.fill(screen, with: .color(Color(red: 0.15, green: 0.28, blue: 0.34)))
                    } else {
                        oval(21, 46, 104, 68, vanilla, border: true)
                    }
                    for x in [51.0, 95.0] {
                        let footY = 124.0 + (app.running ? sin(time * 16 + (x < 70 ? 0 : .pi)) * 4 : 0)
                        let blink = time.truncatingRemainder(dividingBy: 4.7) > 4.52
                        if kind == .bot {
                            oval(x - 5, 74, 10, 10, .cyan)
                        } else if app.dragging {
                            oval(x - 7, 70, 14, 18, ink)
                            oval(x - 4, 72, 6, 6, .white)
                        } else if blink || app.pose == .celebrate {
                            oval(x - 6, 79, 12, 3, ink)
                        } else {
                            oval(x - 6, 72, 12, 15, ink)
                            oval(x - 4, 74, 5, 5, .white)
                        }
                        if kind != .bot { oval(x + (x < 70 ? -17 : 2), 87, 15, 8, blush) }
                        oval(x - 12, footY, 24, 15, vanilla, border: true)
                    }
                    if kind != .bot {
                        oval(69, 84, 8, 5, ink)
                        var smile = Path()
                        smile.move(to: CGPoint(x: 63, y: 91))
                        smile.addQuadCurve(to: CGPoint(x: 73, y: 89), control: CGPoint(x: 69, y: 98))
                        smile.addQuadCurve(to: CGPoint(x: 83, y: 91), control: CGPoint(x: 77, y: 98))
                        canvas.stroke(smile, with: .color(ink), lineWidth: 2)
                    }
                    if app.pose == .wave || app.pose == .celebrate {
                        oval(105, 84 + sin(time * 10) * 4, 21, 25, vanilla, border: true)
                        oval(110, 94 + sin(time * 10) * 4, 11, 10, blush)
                    }
                }
            }
            if app.pose == .invite {
                Text("Treat break?    ×").font(.caption.bold()).padding(6).background(.regularMaterial, in: Capsule())
            } else if app.pose != .idle {
                Image(systemName: icon).foregroundStyle(.orange).padding(5).background(.white, in: Circle())
            }
        }
        .frame(width: 146, height: 150)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(app.pose == .invite ? "Play Catch the Treat" : "\(kind.title), open DeskPet tasks")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { app.petClick() }
    }

    private var icon: String {
        switch app.pose {
        case .celebrate: return "star.fill"
        case .wave: return "bell.fill"
        case .play: return "gamecontroller.fill"
        default: return "heart.fill"
        }
    }
}
