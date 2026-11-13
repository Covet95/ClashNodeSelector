import SwiftUI
import AppKit
import ClashNodeSelectorCore

@MainActor
final class AppLifecycleDelegate: NSObject, NSApplicationDelegate {
    weak var model: AppModel?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let restorer = model?.makeTerminationRestorer() else {
            return .terminateNow
        }

        let lock = NSLock()
        var replied = false
        let replyOnce: @Sendable () -> Void = {
            DispatchQueue.main.async {
                let shouldReply = lock.withLock {
                    let first = !replied
                    replied = true
                    return first
                }
                if shouldReply {
                    sender.reply(toApplicationShouldTerminate: true)
                }
            }
        }

        DispatchQueue.global(qos: .userInitiated).async {
            restorer()
            replyOnce()
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            replyOnce()
        }

        return .terminateLater
    }
}

@main
struct ClashNodeSelectorApp: App {
    @NSApplicationDelegateAdaptor(AppLifecycleDelegate.self) private var appDelegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            ContentView(model: model)
                .frame(minWidth: 1180, minHeight: 820)
                .onAppear {
                    appDelegate.model = model
                }
        }
        .windowResizability(.automatic)
    }
}
