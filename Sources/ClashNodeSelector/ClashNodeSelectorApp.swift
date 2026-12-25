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
        // Keep MenuBar assistant alive when the main workbench window is closed.
        false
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
        Window("Clash 节点测速顾问", id: "workbench") {
            ContentView(model: model)
                .frame(minWidth: 760, idealWidth: 900, minHeight: 580, idealHeight: 680)
                .onAppear {
                    appDelegate.model = model
                }
        }
        .defaultSize(width: 900, height: 680)
        .windowResizability(.automatic)

        MenuBarExtra {
            MenuBarContentView(model: model)
                .onAppear {
                    appDelegate.model = model
                }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: model.isTesting ? "bolt.horizontal.circle.fill" : "speedometer")
                if let live = model.liveSpeedMBps, model.isTesting {
                    Text(String(format: "%.0fM", live))
                        .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                }
            }
        }
        .menuBarExtraStyle(.window)
    }
}
