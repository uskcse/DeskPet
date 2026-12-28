import SwiftUI

struct Round {
    enum Phase { case ready, playing, paused, finished }
    private(set) var phase = Phase.ready
    private(set) var score = 0
    private(set) var target = UUID()
    private var deadline: Duration = .zero
    private var remaining: Duration = .seconds(20)

    mutating func start(at now: Duration) {
        self = Round()
        deadline = now + remaining
        phase = .playing
    }

    mutating func tick(_ now: Duration) {
        if phase == .playing && now >= deadline { phase = .finished }
    }

    mutating func hit(_ id: UUID, at now: Duration) -> Bool {
        tick(now)
        guard phase == .playing, id == target else { return false }
        score += 1
        target = UUID()
        return true
    }

    mutating func setActive(_ active: Bool, at now: Duration) {
        tick(now)
        if !active && phase == .playing {
            remaining = deadline - now
            phase = .paused
        } else if active && phase == .paused {
            deadline = now + remaining
            phase = .playing
        }
    }

    func seconds(at now: Duration) -> Int {
        let left = phase == .playing ? deadline - now : remaining
        return max(0, Int(left.components.seconds) + (left.components.attoseconds > 0 ? 1 : 0))
    }
}

struct TreatGame: View {
    @EnvironmentObject var app: Companion
    @State private var round = Round()
    @State private var epoch = ContinuousClock.now
    @State private var position = CGPoint(x: 165, y: 145)
    @FocusState private var focused: Bool
    @AppStorage("soundEnabled") private var sound = false
    private var now: Duration { epoch.duration(to: .now) }

    var body: some View {
        VStack(spacing: 16) {
            switch round.phase {
            case .ready, .finished:
                Image(systemName: round.phase == .ready ? "carrot.fill" : "star.fill")
                    .font(.system(size: 56)).foregroundStyle(.orange)
                if round.phase == .finished {
                    Text(round.score == 1 ? "You caught 1 treat!" : "You caught \(round.score) treats!")
                        .font(.title2.bold())
                }
                Text("Catch as many treats as you can in 20 seconds. Click or press Space.")
                    .multilineTextAlignment(.center)
                Button(round.phase == .ready ? "Start" : "Play again") {
                    round.start(at: now)
                    app.resetPose()
                }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
            case .paused:
                Text("Paused · Return to DeskPet to resume.")
            case .playing:
                HStack {
                    Text("Score: \(round.score)")
                    Spacer()
                    TimelineView(.periodic(from: .now, by: 0.2)) { _ in
                        Text("\(round.seconds(at: now))s").monospacedDigit()
                    }
                }.font(.headline)
                let target = round.target
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 20).fill(.orange.opacity(0.1))
                    Button {
                        if round.hit(target, at: now) {
                            position = CGPoint(x: .random(in: 32...298), y: .random(in: 32...258))
                            if sound { NSSound(named: "Pop")?.play() }
                        }
                    } label: {
                        Image(systemName: "carrot.fill").font(.largeTitle).foregroundStyle(.orange)
                            .frame(width: 56, height: 56).background(.white, in: Circle())
                    }
                    .buttonStyle(.plain).accessibilityLabel("Catch treat")
                    .keyboardShortcut(.defaultAction).focused($focused)
                    .onAppear { focused = true }.position(position)
                }.frame(width: 330, height: 290)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: app.active) { round.setActive($0, at: now) }
        .onChange(of: round.phase) { if $0 == .finished { app.react(.celebrate) } }
        .task(id: round.phase) {
            guard round.phase == .playing else { return }
            while !Task.isCancelled && round.phase == .playing {
                do { try await Task.sleep(for: .milliseconds(100)) }
                catch { return }
                round.tick(now)
            }
        }
    }
}
