import AppKit
import ApplicationServices
import Carbon

func accessibilityTrusted() -> Bool {
    AXIsProcessTrusted()
}

func promptForAccessibility() {
    let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
    let options = [key: true] as CFDictionary
    AXIsProcessTrustedWithOptions(options)
}

struct RejectedHotkey: Equatable {
    var id: UInt32
    var status: Int32
}

let hotkeyClashInApp: Int32 = 1

private let hotKeyClass = OSType(0x686F746B)
private let hotKeyPressed = UInt32(5)
private let hotKeyReleased = UInt32(6)
private let hotKeyParameter = EventParamName(0x2D2D2D2D)
private let hotKeyParameterType = EventParamType(0x686B6964)

@MainActor
final class HotkeyCenter {
    static let shared = HotkeyCenter()
    private var installed = false
    private var flagsReady = false
    private var refs: [UInt32: EventHotKeyRef] = [:]
    private var press: [UInt32: () -> Void] = [:]
    private var releaseHandlers: [UInt32: () -> Void] = [:]
    private var monitors: [Any] = []
    private var talk: KeyChord?
    private var talkDown = false
    private var onTalk: ((Bool) -> Void)?

    func install() {
        if installed {
            return
        }
        if NSEvent.ModifierFlags.control.rawValue != KeyModifier.control.rawValue
            || NSEvent.ModifierFlags.option.rawValue != KeyModifier.option.rawValue
            || NSEvent.ModifierFlags.command.rawValue != KeyModifier.command.rawValue
            || NSEvent.ModifierFlags.shift.rawValue != KeyModifier.shift.rawValue {
            return
        }
        var spec = [
            EventTypeSpec(eventClass: hotKeyClass, eventKind: hotKeyPressed),
            EventTypeSpec(eventClass: hotKeyClass, eventKind: hotKeyReleased)
        ]
        ensureFlagsMonitor()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
            guard let event else { return OSStatus(eventNotHandledErr) }
            var hotKey = EventHotKeyID()
            let status = GetEventParameter(
                event,
                hotKeyParameter,
                hotKeyParameterType,
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hotKey)
            if status != noErr {
                return status
            }
            let pressed = GetEventKind(event) == hotKeyPressed
            let identifier = hotKey.id
            DispatchQueue.main.async {
                if pressed {
                    HotkeyCenter.shared.press[identifier]?()
                } else {
                    HotkeyCenter.shared.releaseHandlers[identifier]?()
                }
            }
            return noErr
        }, 2, &spec, nil, nil)
        installed = true
    }

    func ensureFlagsMonitor() {
        if flagsReady || !accessibilityTrusted() {
            return
        }
        let handler: (NSEvent) -> Void = { event in
            let flags = event.modifierFlags.rawValue
            Task { @MainActor in HotkeyCenter.shared.flags(flags) }
        }
        guard let global = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged, handler: handler) else {
            return
        }
        monitors.append(global)
        if let local = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged, handler: { event in
            handler(event)
            return event
        }) {
            monitors.append(local)
        }
        flagsReady = true
    }

    func replace(_ actions: [(id: UInt32, chord: KeyChord, press: () -> Void, release: (() -> Void)?)], talk: KeyChord?, onTalk: @escaping (Bool) -> Void) -> [RejectedHotkey] {
        install()
        clearKeys()
        self.talk = talk
        self.onTalk = onTalk
        talkDown = false
        var rejected: [RejectedHotkey] = []
        for action in actions {
            guard let keyCode = action.chord.keyCode else {
                continue
            }
            let hotKeyID = EventHotKeyID(signature: OSType(0x464F4E49), id: action.id)
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(keyCode, carbonModifiers(action.chord.modifiers), hotKeyID, GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref {
                refs[action.id] = ref
                press[action.id] = action.press
                releaseHandlers[action.id] = action.release
            } else if hotkeyWasRejected(status) {
                rejected.append(RejectedHotkey(id: action.id, status: status))
            }
        }
        return rejected
    }

    private func flags(_ raw: UInt) {
        guard let talk, talk.keyCode == nil else {
            return
        }
        let held = modifierChord(held: raw, wanted: talk.modifiers)
        if held == talkDown {
            return
        }
        talkDown = held
        onTalk?(held)
    }

    private func clearKeys() {
        for ref in refs.values {
            UnregisterEventHotKey(ref)
        }
        refs.removeAll()
        press.removeAll()
        releaseHandlers.removeAll()
    }

    private func carbonModifiers(_ raw: UInt) -> UInt32 {
        let flags = NSEvent.ModifierFlags(rawValue: raw)
        var carbon: UInt32 = 0
        if flags.contains(.command) { carbon |= UInt32(cmdKey) }
        if flags.contains(.shift) { carbon |= UInt32(shiftKey) }
        if flags.contains(.option) { carbon |= UInt32(optionKey) }
        if flags.contains(.control) { carbon |= UInt32(controlKey) }
        return carbon
    }
}

@MainActor
final class ChordCapture: ObservableObject {
    @Published private(set) var listening = false
    private var monitor: Any?
    private var finish: ((KeyChord?) -> Void)?

    func start(_ done: @escaping (KeyChord?) -> Void) {
        stop()
        listening = true
        finish = done
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            Task { @MainActor in self?.receive(event) }
            return nil
        }
    }

    func stop() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
        monitor = nil
        listening = false
        finish = nil
    }

    private func receive(_ event: NSEvent) {
        let done = finish
        stop()
        if event.keyCode == 53 {
            done?(nil)
            return
        }
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift]).rawValue
        let label = event.charactersIgnoringModifiers?.uppercased() ?? "Tecla"
        done?(KeyChord(keyCode: UInt32(event.keyCode), modifiers: modifiers, label: label))
    }
}
