import Foundation

/// Every button on the remote, and the command it sends to the bridge.
enum RemoteButton: String, CaseIterable {
    case up, down, left, right, select, back, home, playPause, volumeUp, volumeDown, power

    var label: String {
        switch self {
        case .up: return "Up"
        case .down: return "Down"
        case .left: return "Left"
        case .right: return "Right"
        case .select: return "Select"
        case .back: return "Back"
        case .home: return "Home"
        case .playPause: return "Play/Pause"
        case .volumeUp: return "Volume +"
        case .volumeDown: return "Volume −"
        case .power: return "Power"
        }
    }

    var command: [String: Any] {
        switch self {
        case .up: return ["cmd": "key", "name": "up"]
        case .down: return ["cmd": "key", "name": "down"]
        case .left: return ["cmd": "key", "name": "left"]
        case .right: return ["cmd": "key", "name": "right"]
        case .select: return ["cmd": "key", "name": "select"]
        case .back: return ["cmd": "key", "name": "menu"]
        case .home: return ["cmd": "key", "name": "home"]
        case .playPause: return ["cmd": "key", "name": "play_pause"]
        case .volumeUp: return ["cmd": "volume_up"]
        case .volumeDown: return ["cmd": "volume_down"]
        case .power: return ["cmd": "power"]
        }
    }
}

/// Apps that have a shortcut button. The helper finds each one by name in
/// the Apple TV's list of installed apps.
enum AppShortcut: String, CaseIterable, Identifiable {
    case netflix, hbo, ruv

    var id: String { rawValue }

    var label: String {
        switch self {
        case .netflix: return "Netflix"
        case .hbo: return "HBO Max"
        case .ruv: return "RÚV"
        }
    }
}

struct AppleTVDevice: Identifiable, Equatable {
    let id: String
    let name: String
    let address: String
    let paired: Bool
}

enum ConnectionState: Equatable {
    case starting        // helper launching
    case helperMissing   // Python helper not installed
    case scanning        // looking for Apple TVs
    case choosing        // showing the list of Apple TVs
    case pairStarting    // asking the TV to show a PIN
    case waitingForPIN   // user types the PIN shown on the TV
    case pairing         // checking the PIN
    case connecting
    case connected
    case disconnected
}

/// Talks to the Python bridge (Helper/atv_bridge.py) and holds the app's state.
@MainActor
final class RemoteModel: ObservableObject {
    @Published private(set) var state: ConnectionState = .starting {
        didSet {
            guard oldValue != state else { return }
            if state == .connected { startWatchdog() } else { stopWatchdog() }
            onStateChange?(state)
        }
    }
    @Published private(set) var devices: [AppleTVDevice] = []
    @Published private(set) var deviceName = "Apple TV"
    @Published private(set) var textFieldFocused = false
    @Published private(set) var powerOn: Bool?
    @Published private(set) var lastSent = "—"
    @Published var errorMessage: String?
    /// Set when macOS won't let the keyboard and trackpad act as the remote.
    @Published var captureProblem: CaptureProblem?
    /// What the user has typed in the pairing PIN field.
    @Published var pinEntry = ""
    @Published var reverseSwipe = UserDefaults.standard.bool(forKey: "reverseSwipe") {
        didSet { UserDefaults.standard.set(reverseSwipe, forKey: "reverseSwipe") }
    }

    var onStateChange: ((ConnectionState) -> Void)?

    private var process: Process?
    private var input: FileHandle?
    private var buffer = Data()
    private var reconnectWork: DispatchWorkItem?

    /// A button press that doesn't reach the Apple TV within this time is
    /// given up on, and the connection is treated as broken.
    static let responseTimeout: TimeInterval = 3
    private var nextSeq = 1
    private var pending: [Int: Date] = [:]   // sent presses waiting for "ack", by deadline
    private var watchdog: Timer?
    /// True when connecting by itself (at launch or to recover), so a
    /// failure means "try again later" rather than "pick a device".
    private var autoConnecting = false
    private var reconnectAttempts = 0

    private var savedDeviceID: String? {
        get { UserDefaults.standard.string(forKey: "deviceID") }
        set { UserDefaults.standard.set(newValue, forKey: "deviceID") }
    }

    static var supportDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/AppleTVRemote")
    }

    static var pythonURL: URL {
        supportDirectory.appendingPathComponent("venv/bin/python3")
    }

    // MARK: - Helper process

    func startHelper() {
        stopHelper()
        errorMessage = nil

        let python = Self.pythonURL
        guard FileManager.default.isExecutableFile(atPath: python.path),
              let script = Bundle.main.url(forResource: "atv_bridge", withExtension: "py") else {
            state = .helperMissing
            return
        }

        let proc = Process()
        proc.executableURL = python
        proc.arguments = ["-u", script.path]

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        proc.standardInput = stdinPipe
        proc.standardOutput = stdoutPipe
        proc.standardError = Self.logHandle() ?? FileHandle.nullDevice

        stdoutPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.receive(data) }
            }
        }
        proc.terminationHandler = { [weak self] finished in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.helperExited(finished) }
            }
        }

        do {
            try proc.run()
        } catch {
            state = .helperMissing
            errorMessage = error.localizedDescription
            return
        }
        process = proc
        input = stdinPipe.fileHandleForWriting
        state = .starting
    }

    func stopHelper() {
        reconnectWork?.cancel()
        guard let proc = process else { return }
        process = nil
        try? input?.close()
        input = nil
        if proc.isRunning { proc.terminate() }
        buffer.removeAll()
    }

    private func helperExited(_ proc: Process) {
        guard proc === process else { return } // we stopped it on purpose
        process = nil
        input = nil
        state = .disconnected
        errorMessage = "The helper stopped unexpectedly (see bridge.log). Click Reconnect."
    }

    private static func logHandle() -> FileHandle? {
        let dir = supportDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("bridge.log")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        return try? FileHandle(forWritingTo: url)
    }

    private func send(_ message: [String: Any]) {
        guard let input,
              var data = try? JSONSerialization.data(withJSONObject: message) else { return }
        data.append(0x0A)
        do {
            try input.write(contentsOf: data)
        } catch {
            errorMessage = "Couldn't reach the helper: \(error.localizedDescription)"
        }
    }

    private func receive(_ data: Data) {
        buffer.append(data)
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = buffer.subdata(in: buffer.startIndex..<newline)
            buffer.removeSubrange(buffer.startIndex...newline)
            if let object = try? JSONSerialization.jsonObject(with: line),
               let message = object as? [String: Any] {
                handle(message)
            }
        }
    }

    private func handle(_ message: [String: Any]) {
        switch message["event"] as? String {
        case "ready":
            if let id = savedDeviceID { connect(id: id, auto: true) } else { scan() }

        case "devices":
            let list = message["devices"] as? [[String: Any]] ?? []
            devices = list.compactMap { item in
                guard let id = item["id"] as? String else { return nil }
                return AppleTVDevice(
                    id: id,
                    name: item["name"] as? String ?? "Apple TV",
                    address: item["address"] as? String ?? "",
                    paired: item["paired"] as? Bool ?? false
                )
            }
            if state == .scanning { state = .choosing }

        case "pair_pin_needed":
            pinEntry = ""
            state = .waitingForPIN

        case "paired":
            if let id = message["id"] as? String { connect(id: id) }

        case "connected":
            if let id = message["id"] as? String { savedDeviceID = id }
            deviceName = message["name"] as? String ?? "Apple TV"
            errorMessage = nil
            reconnectAttempts = 0
            state = .connected

        case "disconnected":
            if state == .connected || state == .connecting {
                connectionProblem("Lost the connection to \(deviceName).")
            }

        case "ack":
            if let seq = message["seq"] as? Int { pending[seq] = nil }
            errorMessage = nil
            reconnectAttempts = 0

        case "dropped":
            if let seq = message["seq"] as? Int { pending[seq] = nil }
            lastSent = "Not sent (no connection)"

        case "timeout":
            if let seq = message["seq"] as? Int { pending[seq] = nil }
            let lost = message["lost"] as? Bool ?? true
            if lost {
                if state == .connected { connectionProblem("\(deviceName) stopped responding.") }
            } else {
                // One slow press: skip it, but keep the connection.
                lastSent = "TV was slow to respond"
            }

        case "focus":
            textFieldFocused = message["focused"] as? Bool ?? false

        case "power":
            powerOn = message["on"] as? Bool

        case "error":
            let text = message["message"] as? String ?? "Something went wrong"
            if let seq = message["seq"] as? Int {
                // A button press failed.
                pending[seq] = nil
                if state == .connected && text.contains("Not connected") {
                    connectionProblem("Lost the connection to \(deviceName).")
                } else {
                    errorMessage = text
                }
                return
            }
            errorMessage = text
            switch state {
            case .connecting:
                if autoConnecting {
                    // Couldn't reach the saved Apple TV: show it and retry.
                    errorMessage = "Couldn't reach \(deviceName): \(text)"
                    state = .disconnected
                    scheduleReconnect()
                } else {
                    scan() // let the user pick or pair again
                }
            case .pairStarting, .waitingForPIN, .pairing, .scanning:
                state = .choosing
            default:
                break
            }

        default:
            break
        }
    }

    /// The connection is broken: show it, forget unsent presses, retry soon.
    private func connectionProblem(_ message: String) {
        pending.removeAll()
        textFieldFocused = false
        errorMessage = message
        if state == .connected || state == .connecting {
            state = .disconnected
        }
        send(["cmd": "disconnect"])
        scheduleReconnect()
    }

    private func startWatchdog() {
        stopWatchdog()
        watchdog = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.checkPending() }
            }
        }
    }

    private func stopWatchdog() {
        watchdog?.invalidate()
        watchdog = nil
    }

    /// If a press hasn't been answered in time (for example the helper is
    /// stuck), stop treating the Apple TV as connected.
    private func checkPending() {
        guard state == .connected, let earliest = pending.values.min() else { return }
        // The helper always answers before its own time limit, so a much
        // longer silence means the helper itself is stuck.
        if Date() > earliest {
            connectionProblem("\(deviceName) isn't responding.")
        }
    }

    private func scheduleReconnect() {
        reconnectWork?.cancel()
        guard savedDeviceID != nil else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.state == .disconnected else { return }
                self.reconnect()
            }
        }
        reconnectWork = work
        // Try again almost at once, then every 5 seconds.
        let delay: TimeInterval = reconnectAttempts == 0 ? 1 : 5
        reconnectAttempts += 1
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    // MARK: - Setup actions

    func scan() {
        errorMessage = nil
        state = .scanning
        send(["cmd": "scan"])
    }

    func choose(_ device: AppleTVDevice) {
        errorMessage = nil
        if device.paired {
            connect(id: device.id)
        } else {
            state = .pairStarting
            send(["cmd": "pair_start", "id": device.id])
        }
    }

    func submitPIN(_ pin: String) {
        let digits = pin.filter(\.isNumber)
        guard !digits.isEmpty else { return }
        errorMessage = nil
        pinEntry = ""
        state = .pairing
        send(["cmd": "pair_pin", "pin": digits])
    }

    func cancelPairing() {
        pinEntry = ""
        send(["cmd": "pair_cancel"])
        state = .choosing
    }

    func connect(id: String, auto: Bool = false) {
        reconnectWork?.cancel()
        autoConnecting = auto
        pending.removeAll()
        state = .connecting
        send(["cmd": "connect", "id": id])
    }

    func reconnect() {
        if process == nil {
            startHelper() // "ready" will connect to the saved Apple TV
        } else if let id = savedDeviceID {
            connect(id: id, auto: true)
        } else {
            scan()
        }
    }

    func changeDevice() {
        savedDeviceID = nil
        send(["cmd": "disconnect"])
        scan()
    }

    // MARK: - Remote actions

    // Presses are only sent while connected. Each carries the time it was
    // pressed, so the helper drops it if it can't be sent within 3 seconds.

    func press(_ button: RemoteButton) {
        guard sendRemote(button.command) else { return }
        lastSent = button.label
    }

    func type(_ text: String) {
        guard sendRemote(["cmd": "text_append", "text": text]) else { return }
        lastSent = "Typed “\(text)”"
    }

    func backspace() {
        guard sendRemote(["cmd": "backspace"]) else { return }
        lastSent = "Delete"
    }

    func openApp(_ app: AppShortcut) {
        // Opening an app may take a few seconds (the helper allows 8).
        guard sendRemote(["cmd": "launch", "app": app.rawValue], waitUpTo: 13) else { return }
        lastSent = "Open \(app.label)"
    }

    private func sendRemote(_ command: [String: Any],
                            waitUpTo limit: TimeInterval = RemoteModel.responseTimeout + 5) -> Bool {
        guard state == .connected else { return false }
        let seq = nextSeq
        nextSeq += 1
        let now = Date()
        var message = command
        message["seq"] = seq
        message["t"] = now.timeIntervalSince1970
        pending[seq] = now.addingTimeInterval(limit)
        send(message)
        return true
    }
}
