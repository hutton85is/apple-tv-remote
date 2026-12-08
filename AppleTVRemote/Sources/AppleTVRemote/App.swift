import AppKit
import SwiftUI

@main
enum AppleTVRemoteApp {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory) // menu bar only, no Dock icon
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private var statusItem: NSStatusItem!
    private let popover = NSPopover()
    private let model = RemoteModel()
    private let capture = InputCapture()
    private var permissionTimer: Timer?
    private var askedFor: Set<String> = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        signal(SIGPIPE, SIG_IGN)

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            button.image = Self.icon(active: false)
            button.target = self
            button.action = #selector(togglePopover(_:))
        }

        let hosting = NSHostingController(
            rootView: RemotePopoverView(
                model: model,
                onOpenSettings: { problem in Self.openSettings(for: problem) },
                onRestart: { Self.restartApp() },
                onQuit: { NSApp.terminate(nil) }
            )
        )
        hosting.sizingOptions = .preferredContentSize
        popover.contentViewController = hosting
        popover.behavior = .applicationDefined // stays open until ⌘C or the icon is clicked
        popover.animates = true
        popover.delegate = self

        configureCapture()
        model.onStateChange = { [weak self] _ in self?.updateCapture() }
        model.startHelper()
    }

    func applicationWillTerminate(_ notification: Notification) {
        capture.stop()
        model.stopHelper()
    }

    // MARK: - Opening and closing the remote

    @objc private func togglePopover(_ sender: Any?) {
        if popover.isShown {
            closeRemote()
        } else {
            openRemote()
        }
    }

    private func openRemote() {
        guard let button = statusItem.button else { return }
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        if model.state == .disconnected { model.reconnect() }
        updateCapture()
    }

    private func closeRemote() {
        popover.performClose(nil)
        updateCapture()
    }

    func popoverDidClose(_ notification: Notification) {
        updateCapture()
    }

    // MARK: - Keyboard and trackpad capture

    private func configureCapture() {
        capture.onButton = { [weak self] button in self?.model.press(button) }
        capture.onText = { [weak self] text in self?.model.type(text) }
        capture.onBackspace = { [weak self] in self?.model.backspace() }
        capture.onApp = { [weak self] app in self?.model.openApp(app) }
        capture.onExit = { [weak self] in self?.closeRemote() }
        capture.isTextFieldFocused = { [weak self] in self?.model.textFieldFocused ?? false }
        capture.reverseSwipe = { [weak self] in self?.model.reverseSwipe ?? false }
        capture.passThroughRects = { [weak self] in
            guard let self else { return [] }
            var frames: [NSRect] = []
            if let window = self.popover.contentViewController?.view.window { frames.append(window.frame) }
            if let window = self.statusItem.button?.window { frames.append(window.frame) }
            // Cocoa frames start bottom-left; event locations start top-left of the main screen.
            let height = NSScreen.screens.first?.frame.height ?? 0
            return frames.map { CGRect(x: $0.minX, y: height - $0.maxY, width: $0.width, height: $0.height) }
        }
    }

    /// Capture input while the remote is open and connected, and keep it
    /// while reconnecting so key presses don't land in other Mac apps.
    /// Nothing is sent to the TV unless it is connected.
    private func updateCapture() {
        let remoteStates: [ConnectionState] = [.connected, .connecting, .disconnected]
        let wanted = popover.isShown && remoteStates.contains(model.state)
        if wanted {
            if let problem = capture.start() {
                model.captureProblem = problem
                // Show macOS's own request once per launch; after that the
                // note in the remote explains what to do.
                switch problem {
                case .accessibility:
                    if askedFor.insert("accessibility").inserted {
                        _ = InputCapture.hasPermission(prompt: true)
                    }
                case .inputMonitoring:
                    if askedFor.insert("input").inserted {
                        _ = CGRequestListenEventAccess()
                    }
                }
                startPermissionTimer()
            } else {
                model.captureProblem = nil
                stopPermissionTimer()
            }
        } else {
            capture.stop()
            model.captureProblem = nil
            stopPermissionTimer()
        }
        statusItem.button?.image = Self.icon(active: capture.isRunning)
    }

    private func startPermissionTimer() {
        guard permissionTimer == nil else { return }
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.updateCapture() // try again until macOS allows it
                }
            }
        }
    }

    private func stopPermissionTimer() {
        permissionTimer?.invalidate()
        permissionTimer = nil
    }

    private static func openSettings(for problem: CaptureProblem) {
        let pane = problem == .accessibility ? "Privacy_Accessibility" : "Privacy_ListenEvent"
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }

    /// macOS often applies a newly granted permission only after a restart.
    private static func restartApp() {
        let relaunch = Process()
        relaunch.executableURL = URL(fileURLWithPath: "/bin/sh")
        relaunch.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", Bundle.main.bundlePath]
        try? relaunch.run()
        NSApp.terminate(nil)
    }

    private static func icon(active: Bool) -> NSImage? {
        let name = active ? "appletvremote.gen4.fill" : "appletvremote.gen4"
        let image = NSImage(systemSymbolName: name, accessibilityDescription: "Apple TV Remote")
            ?? NSImage(systemSymbolName: active ? "av.remote.fill" : "av.remote",
                       accessibilityDescription: "Apple TV Remote")
        image?.isTemplate = true
        return image
    }
}
