import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var monitor: SystemMonitor?
    private var statusBarController: StatusBarController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Intentional menu-bar-only app: no Dock icon, no launch window.
        NSApp.setActivationPolicy(.accessory)
        ProcessInfo.processInfo.disableAutomaticTermination("SilBar menu bar monitor")

        let verifiesLaunch = CommandLine.arguments.dropFirst().first == "--silbar-verify-launch"
        let pasteboard = verifiesLaunch ? NSPasteboard.withUniqueName() : NSPasteboard.general
        defer { if verifiesLaunch { pasteboard.releaseGlobally() } }
        let monitor = SystemMonitor()
        self.monitor = monitor
        let controller = StatusBarController(monitor: monitor, pasteboard: pasteboard)
        statusBarController = controller
        monitor.start()
        if controller.hasMainButton { UpdateInstaller.signalStartup("ready") }
        if verifiesLaunch {
            guard controller.hasMainButton else { exit(EXIT_FAILURE) }
            NSApp.terminate(nil)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        monitor?.stop()
    }
}

@main
enum SilBarEntryPoint {
    @MainActor
    static func main() {
        if CommandLine.arguments.dropFirst().first == UpdateInstaller.installArgument {
            exit(UpdateInstaller.install(arguments: CommandLine.arguments) ? 0 : 1)
        }
        UpdateInstaller.signalStartup("started")
        SilBarApp.main()
    }
}

struct SilBarApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Settings {
            EmptyView()
        }
    }
}
