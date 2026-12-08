import SwiftUI

private enum Palette {
    static let popover = Color(red: 0.949, green: 0.949, blue: 0.957)    // #f2f2f4
    static let divider = Color(red: 0.863, green: 0.867, blue: 0.878)    // #dcdde0
    static let aluminum = Color(red: 0.827, green: 0.835, blue: 0.851)   // #d3d5d9
    static let aluminumEdge = Color(red: 0.714, green: 0.725, blue: 0.745)
    static let padRing = Color(red: 0.749, green: 0.761, blue: 0.780)
    static let key = Color(red: 0.110, green: 0.110, blue: 0.118)        // #1c1c1e
    static let padCenter = Color(red: 0.165, green: 0.165, blue: 0.176)
    static let padCenterEdge = Color(red: 0.227, green: 0.227, blue: 0.235)
    static let text = Color(red: 0.114, green: 0.114, blue: 0.122)       // #1d1d1f
    static let secondary = Color(red: 0.361, green: 0.373, blue: 0.400)  // #5c5f66
    static let activeText = Color(red: 0.114, green: 0.420, blue: 0.204)
    static let activeFill = Color(red: 0.863, green: 0.937, blue: 0.882)
    static let activeDot = Color(red: 0.165, green: 0.616, blue: 0.294)
    static let error = Color(red: 0.70, green: 0.11, blue: 0.11)
}

/// Shrinks a button slightly while it is pressed, like a physical key.
private struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
            .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
    }
}

// MARK: - Popover

struct RemotePopoverView: View {
    @ObservedObject var model: RemoteModel
    let onOpenSettings: (CaptureProblem) -> Void
    let onRestart: () -> Void
    let onQuit: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            header
            Palette.divider.frame(height: 1)
            content
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity)
            if let problem = model.captureProblem {
                permissionBanner(problem)
            }
            Palette.divider.frame(height: 1)
            footer
        }
        .frame(width: 300)
        .background(Palette.popover)
        .foregroundColor(Palette.text)
        .environment(\.colorScheme, .light)
    }

    private var header: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.state == .connected ? model.deviceName : "Apple TV Remote")
                    .font(.system(size: 14, weight: .semibold))
                Text(statusLine)
                    .font(.system(size: 12))
                    .foregroundColor(Palette.secondary)
            }
            Spacer()
            if model.state == .connected {
                HStack(spacing: 6) {
                    Circle().fill(Palette.activeDot).frame(width: 7, height: 7)
                    Text("Active").font(.system(size: 11, weight: .semibold))
                }
                .foregroundColor(Palette.activeText)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Capsule().fill(Palette.activeFill))
            }
            Menu {
                Toggle("Reverse swipe direction", isOn: $model.reverseSwipe)
                Button("Change Apple TV…") { model.changeDevice() }
                Divider()
                Button("Quit Apple TV Remote") { onQuit() }
            } label: {
                Image(systemName: "gearshape")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Settings")
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 12)
    }

    private var statusLine: String {
        switch model.state {
        case .connected:
            if model.powerOn == false { return "Apple TV · Asleep" }
            return "Apple TV · Connected"
        case .starting: return "Starting…"
        case .helperMissing: return "Helper not installed"
        case .scanning, .choosing: return "Set up"
        case .pairStarting, .waitingForPIN, .pairing: return "Pairing"
        case .connecting: return "Connecting…"
        case .disconnected: return "Not connected"
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.state {
        case .connected:
            VStack(spacing: 12) {
                RemoteBodyView(model: model)
                AppShortcutsView(model: model)
                (Text("Last sent: ") + Text(model.lastSent).bold())
                    .font(.system(size: 12))
                    .foregroundColor(Color(red: 0.231, green: 0.243, blue: 0.267))
                if model.textFieldFocused {
                    Text("Typing goes to the TV's text field")
                        .font(.system(size: 11))
                        .foregroundColor(Palette.secondary)
                }
                errorText
            }
        case .starting, .connecting, .pairStarting, .pairing:
            VStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text(progressText).font(.system(size: 12)).foregroundColor(Palette.secondary)
            }
            .padding(.vertical, 24)
        case .scanning, .choosing, .waitingForPIN:
            SetupView(model: model)
        case .helperMissing:
            VStack(alignment: .leading, spacing: 10) {
                Text("The Apple TV helper isn't installed.")
                    .font(.system(size: 13, weight: .semibold))
                Text("Run ./build-app.sh again from the AppleTVRemote folder. It installs the helper (Python + pyatv).")
                    .font(.system(size: 12))
                    .foregroundColor(Palette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                errorText
                Button("Try again") { model.startHelper() }
            }
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
        case .disconnected:
            VStack(spacing: 10) {
                Image(systemName: "wifi.exclamationmark")
                    .font(.system(size: 26))
                    .foregroundColor(Palette.error)
                Text("Not connected to \(model.deviceName)")
                    .font(.system(size: 13, weight: .semibold))
                errorText
                Text("Button presses aren't sent while disconnected. Trying again automatically…")
                    .font(.system(size: 11))
                    .foregroundColor(Palette.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Reconnect") { model.reconnect() }
                        .keyboardShortcut(.defaultAction)
                    Button("Change Apple TV…") { model.changeDevice() }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
    }

    private var progressText: String {
        switch model.state {
        case .starting: return "Starting the helper…"
        case .pairStarting: return "Asking your TV for a PIN…"
        case .pairing: return "Pairing…"
        default: return "Connecting to your Apple TV…"
        }
    }

    @ViewBuilder
    private var errorText: some View {
        if let message = model.errorMessage {
            Text(message)
                .font(.system(size: 11))
                .foregroundColor(Palette.error)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 16)
        }
    }

    private func permissionBanner(_ problem: CaptureProblem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(problem == .accessibility
                 ? "macOS hasn't allowed Apple TV Remote to use the keyboard and trackpad. In Privacy & Security › Accessibility (Device Control), turn it on. If it's already on, select it, remove it with −, add it again, then restart the app."
                 : "Accessibility is allowed, but macOS still blocks the keyboard. Turn on Apple TV Remote in Privacy & Security › Input Monitoring, then restart the app.")
                .font(.system(size: 11))
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(problem == .accessibility ? "Open Accessibility" : "Open Input Monitoring") {
                    onOpenSettings(problem)
                }
                Button("Restart app") { onRestart() }
            }
            .font(.system(size: 11))
            Text("Accessibility: \(InputCapture.hasPermission(prompt: false) ? "on" : "off") · Input Monitoring: \(InputCapture.hasInputMonitoring ? "on" : "off")")
                .font(.system(size: 10))
                .foregroundColor(Palette.secondary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(red: 1.0, green: 0.95, blue: 0.85))
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 4) {
            if model.state == .connected {
                Text("Keyboard & trackpad now control the TV")
                (Text("Press ") + Text("⌘C").bold().foregroundColor(Palette.text) + Text(" to exit remote mode"))
            } else {
                Text("Your Apple TV and Mac must be on the same network.")
            }
        }
        .font(.system(size: 11))
        .foregroundColor(Palette.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 12)
    }
}

// MARK: - The remote itself

struct RemoteBodyView: View {
    @ObservedObject var model: RemoteModel

    var body: some View {
        VStack(spacing: 18) {
            HStack {
                Spacer()
                roundKey(.power, size: 30) {
                    Image(systemName: "power").font(.system(size: 12, weight: .semibold))
                }
            }
            clickPad
            VStack(spacing: 14) {
                HStack(spacing: 22) {
                    roundKey(.back) { Image(systemName: "chevron.left").font(.system(size: 16, weight: .semibold)) }
                    roundKey(.home) { Image(systemName: "tv").font(.system(size: 16)) }
                }
                HStack(alignment: .center, spacing: 22) {
                    roundKey(.playPause) { Image(systemName: "playpause.fill").font(.system(size: 15)) }
                    volumeRocker
                }
            }
        }
        .padding(EdgeInsets(top: 18, leading: 18, bottom: 30, trailing: 18))
        .frame(width: 196)
        .background(RoundedRectangle(cornerRadius: 44, style: .continuous).fill(Palette.aluminum))
        .overlay(RoundedRectangle(cornerRadius: 44, style: .continuous).stroke(Palette.aluminumEdge, lineWidth: 1))
    }

    private var clickPad: some View {
        ZStack {
            Circle()
                .fill(Palette.key)
                .overlay(Circle().stroke(Palette.padRing, lineWidth: 3))
            padDot(.up).offset(y: -56)
            padDot(.down).offset(y: 56)
            padDot(.left).offset(x: -56)
            padDot(.right).offset(x: 56)
            Button { model.press(.select) } label: {
                Circle()
                    .fill(Palette.padCenter)
                    .overlay(Circle().stroke(Palette.padCenterEdge, lineWidth: 1))
                    .frame(width: 70, height: 70)
                    .contentShape(Circle())
            }
            .buttonStyle(PressStyle())
            .accessibilityLabel("Select")
        }
        .frame(width: 156, height: 156)
    }

    private func padDot(_ button: RemoteButton) -> some View {
        Button { model.press(button) } label: {
            Circle()
                .fill(Color(white: 0.9))
                .frame(width: 5, height: 5)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(button.label)
    }

    private func roundKey<Icon: View>(_ button: RemoteButton, size: CGFloat = 48,
                                      @ViewBuilder icon: () -> Icon) -> some View {
        Button { model.press(button) } label: {
            icon()
                .foregroundColor(.white)
                .frame(width: size, height: size)
                .background(Circle().fill(Palette.key))
                .contentShape(Circle())
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(button.label)
    }

    private var volumeRocker: some View {
        VStack(spacing: 0) {
            Button { model.press(.volumeUp) } label: {
                Image(systemName: "plus").font(.system(size: 14, weight: .semibold))
                    .frame(width: 48, height: 55)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle())
            .accessibilityLabel("Volume up")
            Button { model.press(.volumeDown) } label: {
                Image(systemName: "minus").font(.system(size: 14, weight: .semibold))
                    .frame(width: 48, height: 55)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle())
            .accessibilityLabel("Volume down")
        }
        .foregroundColor(.white)
        .background(Capsule().fill(Palette.key))
    }
}

// MARK: - App shortcuts

/// A row of buttons that open apps on the Apple TV (keys 1, 2, 3).
struct AppShortcutsView: View {
    @ObservedObject var model: RemoteModel

    var body: some View {
        HStack(spacing: 8) {
            ForEach(AppShortcut.allCases) { app in
                Button { model.openApp(app) } label: {
                    Text(app.label)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                        .frame(width: 82, height: 32)
                        .background(Capsule().fill(Palette.key))
                        .contentShape(Capsule())
                }
                .buttonStyle(PressStyle())
                .help("Open \(app.label) on the Apple TV")
                .accessibilityLabel("Open \(app.label)")
            }
        }
    }
}

// MARK: - First-time setup

struct SetupView: View {
    @ObservedObject var model: RemoteModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if model.state == .waitingForPIN {
                Text("Enter the PIN shown on your TV")
                    .font(.system(size: 13, weight: .semibold))
                TextField("1234", text: $model.pinEntry)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 20, design: .monospaced))
                    .onSubmit(submit)
                HStack {
                    Button("Cancel") {
                        model.cancelPairing()
                    }
                    Spacer()
                    Button("Pair", action: submit)
                        .keyboardShortcut(.defaultAction)
                        .disabled(model.pinEntry.filter(\.isNumber).count < 4)
                }
            } else {
                Text("Choose your Apple TV")
                    .font(.system(size: 13, weight: .semibold))
                if model.state == .scanning {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Looking on your network…")
                            .font(.system(size: 12))
                            .foregroundColor(Palette.secondary)
                    }
                } else if model.devices.isEmpty {
                    Text("No Apple TV found. Make sure it's turned on and on the same Wi‑Fi as your Mac.")
                        .font(.system(size: 12))
                        .foregroundColor(Palette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(model.devices) { device in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(device.name).font(.system(size: 13, weight: .medium))
                            Text(device.address).font(.system(size: 11)).foregroundColor(Palette.secondary)
                        }
                        Spacer()
                        Button(device.paired ? "Connect" : "Pair") {
                            model.choose(device)
                        }
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.white))
                }
                Button("Search again") { model.scan() }
                    .disabled(model.state == .scanning)
            }
            if let message = model.errorMessage {
                Text(message)
                    .font(.system(size: 11))
                    .foregroundColor(Palette.error)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func submit() {
        guard model.pinEntry.filter(\.isNumber).count >= 4 else { return }
        model.submitPIN(model.pinEntry)
    }
}
