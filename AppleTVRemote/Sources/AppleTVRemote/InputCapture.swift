import AppKit
import ApplicationServices

/// While running, takes over the keyboard and trackpad and turns them into
/// Apple TV remote presses. Needs the Accessibility permission.
///
/// Keyboard: arrows move, Return selects, Esc = Back, Tab = Home,
/// Space = Play/Pause, + / − = volume, Mac volume keys = TV volume,
/// 1 / 2 / 3 = Netflix / HBO Max / RÚV (when not typing),
/// letters type into the TV's text field when one is focused, ⌘C exits.
/// Trackpad: two-finger swipe moves, click (outside the remote) selects.
/// Why the keyboard and trackpad can't be used as the remote.
enum CaptureProblem: Equatable {
    case accessibility    // Privacy & Security › Accessibility is off for this app
    case inputMonitoring  // macOS refused the keyboard tap (Input Monitoring)
}

@MainActor
final class InputCapture {
    var onButton: (RemoteButton) -> Void = { _ in }
    var onText: (String) -> Void = { _ in }
    var onBackspace: () -> Void = {}
    var onApp: (AppShortcut) -> Void = { _ in }
    var onExit: () -> Void = {}
    var isTextFieldFocused: () -> Bool = { false }
    var reverseSwipe: () -> Bool = { false }
    /// Screen areas (top-left origin) where clicks go through normally:
    /// the remote itself and the menu bar icon.
    var passThroughRects: () -> [CGRect] = { [] }

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var swipeX: CGFloat = 0
    private var swipeY: CGFloat = 0
    private var swallowMouseUp = false

    /// Distance in points a two-finger swipe travels for one move.
    private let swipeStep: CGFloat = 45

    var isRunning: Bool { tap != nil }

    static func hasPermission(prompt: Bool) -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        return AXIsProcessTrustedWithOptions([key: prompt] as CFDictionary)
    }

    static var hasInputMonitoring: Bool { CGPreflightListenEventAccess() }

    /// Starts capturing. Returns nil on success, otherwise what is missing.
    func start() -> CaptureProblem? {
        if tap != nil { return nil }
        guard Self.hasPermission(prompt: false) else { return .accessibility }

        var mask: CGEventMask = 0
        let types: [CGEventType] = [.keyDown, .keyUp, .scrollWheel, .leftMouseDown, .leftMouseUp]
        for type in types { mask |= CGEventMask(1) << CGEventMask(type.rawValue) }
        mask |= CGEventMask(1) << 14 // NX_SYSDEFINED: volume and play media keys

        guard let newTap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: inputCaptureCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return .inputMonitoring }

        let runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, newTap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        CGEvent.tapEnable(tap: newTap, enable: true)
        tap = newTap
        source = runLoopSource
        swipeX = 0
        swipeY = 0
        swallowMouseUp = false
        return nil
    }

    func stop() {
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let source {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        tap = nil
        source = nil
    }

    // MARK: - Event handling

    /// Return nil to swallow the event, or the event to let it through.
    fileprivate func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)

        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return pass
        }

        switch type {
        case .keyDown: return handleKeyDown(event) ? nil : pass
        case .keyUp: return isShortcut(event) ? pass : nil
        case .scrollWheel: return handleScroll(event) ? nil : pass
        case .leftMouseDown: return handleMouseDown(event) ? nil : pass
        case .leftMouseUp:
            if swallowMouseUp {
                swallowMouseUp = false
                return nil
            }
            return pass
        default:
            if type.rawValue == 14 { return handleMediaKey(event) ? nil : pass }
            return pass
        }
    }

    private func isShortcut(_ event: CGEvent) -> Bool {
        event.flags.contains(.maskCommand) || event.flags.contains(.maskControl)
    }

    private func handleKeyDown(_ event: CGEvent) -> Bool {
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        let typing = isTextFieldFocused()

        // ⌘C leaves remote mode.
        if event.flags.contains(.maskCommand) && keyCode == 8 {
            if !isRepeat { onExit() }
            return true
        }
        // Other ⌘ / ⌃ shortcuts keep working on the Mac.
        if isShortcut(event) { return false }

        switch keyCode {
        case 126: onButton(.up)
        case 125: onButton(.down)
        case 123: onButton(.left)
        case 124: onButton(.right)
        case 36, 76: if !isRepeat { onButton(.select) }   // Return, keypad Enter
        case 53: if !isRepeat { onButton(.back) }         // Esc
        case 48: if !isRepeat { onButton(.home) }         // Tab
        case 51, 117: if typing { onBackspace() }          // Delete, forward delete
        case 49:                                          // Space
            if typing { onText(" ") } else if !isRepeat { onButton(.playPause) }
        case 24, 69:                                      // = / +, keypad +
            if typing { typeCharacters(event) } else { onButton(.volumeUp) }
        case 27, 78:                                      // - , keypad -
            if typing { typeCharacters(event) } else { onButton(.volumeDown) }
        case 18, 83:                                      // 1, keypad 1
            if typing { typeCharacters(event) } else if !isRepeat { onApp(.netflix) }
        case 19, 84:                                      // 2, keypad 2
            if typing { typeCharacters(event) } else if !isRepeat { onApp(.hbo) }
        case 20, 85:                                      // 3, keypad 3
            if typing { typeCharacters(event) } else if !isRepeat { onApp(.ruv) }
        default:
            if typing { typeCharacters(event) }
        }
        return true // every other key is kept away from the Mac while active
    }

    private func typeCharacters(_ event: CGEvent) {
        var length = 0
        var chars = [UniChar](repeating: 0, count: 8)
        event.keyboardGetUnicodeString(maxStringLength: chars.count,
                                       actualStringLength: &length,
                                       unicodeString: &chars)
        let text = String(utf16CodeUnits: chars, count: length)
        let printable = text.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) }
        if !text.isEmpty && printable { onText(text) }
    }

    private func handleMediaKey(_ event: CGEvent) -> Bool {
        guard let nsEvent = NSEvent(cgEvent: event), nsEvent.subtype.rawValue == 8 else { return false }
        let data = nsEvent.data1
        let key = (data & 0xFFFF0000) >> 16
        let isDown = ((data & 0xFF00) >> 8) == 0x0A
        let button: RemoteButton
        switch key {
        case 0: button = .volumeUp     // NX_KEYTYPE_SOUND_UP
        case 1: button = .volumeDown   // NX_KEYTYPE_SOUND_DOWN
        case 16: button = .playPause   // NX_KEYTYPE_PLAY
        default: return false
        }
        if isDown { onButton(button) }
        return true
    }

    private func handleScroll(_ event: CGEvent) -> Bool {
        // Only the trackpad; a mouse wheel scrolls the Mac as usual.
        guard event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0 else { return false }

        // Ignore the coasting after the fingers lift.
        if event.getIntegerValueField(.scrollWheelEventMomentumPhase) != 0 { return true }

        // A new swipe starts from zero.
        if event.getIntegerValueField(.scrollWheelEventScrollPhase) == 1 {
            swipeX = 0
            swipeY = 0
        }

        let dy = CGFloat(event.getDoubleValueField(.scrollWheelEventPointDeltaAxis1))
        let dx = CGFloat(event.getDoubleValueField(.scrollWheelEventPointDeltaAxis2))

        // Work out which way the fingers moved, whatever the Mac's
        // "Natural scrolling" setting is.
        let natural = NSEvent(cgEvent: event)?.isDirectionInvertedFromDevice ?? true
        var fingersUp = natural ? -dy : dy
        var fingersRight = natural ? dx : -dx
        if reverseSwipe() {
            fingersUp = -fingersUp
            fingersRight = -fingersRight
        }

        swipeY += fingersUp
        swipeX += fingersRight

        if abs(swipeY) >= swipeStep && abs(swipeY) >= abs(swipeX) {
            onButton(swipeY > 0 ? .up : .down)
            swipeX = 0
            swipeY = 0
        } else if abs(swipeX) >= swipeStep {
            onButton(swipeX > 0 ? .right : .left)
            swipeX = 0
            swipeY = 0
        }
        return true
    }

    private func handleMouseDown(_ event: CGEvent) -> Bool {
        let location = event.location
        if passThroughRects().contains(where: { $0.contains(location) }) {
            return false // clicks on the remote's buttons and the menu bar icon work normally
        }
        onButton(.select)
        swallowMouseUp = true
        return true
    }
}

/// C callback for the event tap. The tap is added to the main run loop,
/// so this always runs on the main thread.
private func inputCaptureCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    refcon: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    let capture = Unmanaged<InputCapture>.fromOpaque(refcon).takeUnretainedValue()
    var result: Unmanaged<CGEvent>? = Unmanaged.passUnretained(event)
    MainActor.assumeIsolated {
        result = capture.handle(type: type, event: event)
    }
    return result
}
