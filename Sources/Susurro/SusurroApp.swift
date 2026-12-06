import AppKit
import SwiftUI


struct SusurroApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("Susurro", id: "main") {
            RootView()
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 960, height: 660)

        MenuBarExtra {
            MenuBarContent()
        } label: {
            MenuBarLabel()
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        Prefs.register()
        MainActor.assumeIsolated { Prefs.applyAppearance() }
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--selftest"), i + 1 < args.count {
            NSApp.setActivationPolicy(.prohibited)
            NSApp.windows.forEach { $0.orderOut(nil) }
            Task { @MainActor in
                await SelfTest.run(file: args[i + 1])
                exit(0)
            }
            return
        }
        if args.contains("--mic-latency") {
            NSApp.setActivationPolicy(.prohibited)
            NSApp.windows.forEach { $0.orderOut(nil) }
            Task { @MainActor in
                await SelfTest.micLatency()
                exit(0)
            }
            return
        }
        if let i = args.firstIndex(of: "--hud-demo") {
            let only = i + 1 < args.count ? args[i + 1] : nil
            NSApp.setActivationPolicy(.accessory)
            NSApp.windows.forEach { $0.orderOut(nil) }
            Task { @MainActor in
                await SelfTest.hudDemo(only: only)
                exit(0)
            }
            return
        }
        if let i = args.firstIndex(of: "--cleantest"), i + 1 < args.count {
            NSApp.setActivationPolicy(.prohibited)
            NSApp.windows.forEach { $0.orderOut(nil) }
            Task { @MainActor in
                await SelfTest.cleanText(file: args[i + 1])
                exit(0)
            }
            return
        }
        if let i = args.firstIndex(of: "--summarytest"), i + 1 < args.count {
            NSApp.setActivationPolicy(.prohibited)
            NSApp.windows.forEach { $0.orderOut(nil) }
            Task { @MainActor in
                await SelfTest.summary(file: args[i + 1])
                exit(0)
            }
            return
        }
        MainActor.assumeIsolated { AppModel.shared.startup() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Cmd+Q: termina la reunión en curso, descarga el modelo de IA y apaga todo antes de salir.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Task { @MainActor in
            let cleanup = Task { await AppModel.shared.shutdown() }
            let timeout = Task { try? await Task.sleep(for: .seconds(6)) }
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await cleanup.value }
                group.addTask { await timeout.value }
                await group.next()
                group.cancelAll()
            }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
