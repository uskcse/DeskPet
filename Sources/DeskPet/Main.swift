import AppKit

@main
enum DeskPet {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = Companion()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
