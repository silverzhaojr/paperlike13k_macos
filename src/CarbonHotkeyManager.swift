import Foundation
import AppKit
import Carbon

/// Registers global hotkeys through Carbon (no Accessibility permission needed).
/// Several hotkeys can be registered at the same time; each one has its own id.
class CarbonHotkeyManager {
    static let shared = CarbonHotkeyManager()
    
    private var hotKeyRefs: [UInt32: EventHotKeyRef] = [:]
    private var handlers: [UInt32: HotKeyHandler] = [:]
    private var eventHandler: EventHandlerRef?
    
    typealias HotKeyHandler = () -> Void
    
    init() {
        setupEventHandler()
    }
    
    deinit {
        unregisterAll()
        if let eventHandler = eventHandler {
            RemoveEventHandler(eventHandler)
        }
    }
    
    private func setupEventHandler() {
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        
        let ptr = UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque())
        
        let status = InstallEventHandler(GetApplicationEventTarget(), { (nextHandler, event, userData) -> OSStatus in
            guard let userData = userData else { return OSStatus(eventNotHandledErr) }
            let manager = Unmanaged<CarbonHotkeyManager>.fromOpaque(userData).takeUnretainedValue()
            
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(event,
                                          EventParamName(kEventParamDirectObject),
                                          EventParamType(typeEventHotKeyID),
                                          nil,
                                          MemoryLayout<EventHotKeyID>.size,
                                          nil,
                                          &hotKeyID)
            
            if status == noErr && hotKeyID.signature == manager.hotKeySignature,
               let handler = manager.handlers[hotKeyID.id] {
                handler()
                return noErr
            }
            
            return CallNextEventHandler(nextHandler, event)
        }, 1, &eventType, ptr, &eventHandler)
        
        if status != noErr {
            print("Failed to install event handler: \(status)")
        }
    }
    
    private let hotKeySignature = OSType(0x504C5246) // 'PLRF' (Paperlike Refresh)
    
    /// Register (or replace) the hotkey with the given id. Returns the system status (noErr on
    /// success); on failure the id is left unregistered.
    @discardableResult
    func register(id: UInt32, keyCode: UInt16, modifiers: NSEvent.ModifierFlags, handler: @escaping HotKeyHandler) -> OSStatus {
        unregister(id: id)
        
        var carbonModifiers: UInt32 = 0
        if modifiers.contains(.command) { carbonModifiers |= UInt32(cmdKey) }
        if modifiers.contains(.option) { carbonModifiers |= UInt32(optionKey) }
        if modifiers.contains(.control) { carbonModifiers |= UInt32(controlKey) }
        if modifiers.contains(.shift) { carbonModifiers |= UInt32(shiftKey) }
        
        let hotKeyID = EventHotKeyID(signature: hotKeySignature, id: id)
        var ref: EventHotKeyRef?
        
        let status = RegisterEventHotKey(UInt32(keyCode),
                                        carbonModifiers,
                                        hotKeyID,
                                        GetApplicationEventTarget(),
                                        0,
                                        &ref)
        
        if status == noErr, let ref = ref {
            hotKeyRefs[id] = ref
            handlers[id] = handler
        }
        return status
    }
    
    /// Human-readable reason for a failed registration, including the system error code.
    static func failureText(_ status: OSStatus) -> String {
        if status == OSStatus(eventHotKeyExistsErr) {
            return String(format: L("Already in use by another shortcut or app (error %d)."), status)
        }
        if status == OSStatus(eventHotKeyInvalidErr) {
            return String(format: L("The system rejected this key combination (error %d)."), status)
        }
        return String(format: L("Could not register this shortcut (error %d)."), status)
    }
    
    func unregister(id: UInt32) {
        if let ref = hotKeyRefs[id] {
            UnregisterEventHotKey(ref)
            hotKeyRefs[id] = nil
        }
        handlers[id] = nil
    }
    
    func unregisterAll() {
        for id in Array(hotKeyRefs.keys) {
            unregister(id: id)
        }
    }

    /// Name to show for a key code: the current keyboard layout for printable keys, and a fixed
    /// name for keys that produce no character (Esc, arrows, function keys).
    static func keyName(_ code: UInt16) -> String {
        if let name = specialKeys[code] { return name }
        if let character = keyCharacter(code) { return character }
        return String(format: "Key%d", code)
    }

    /// Keys that produce no printable character, so the keyboard layout cannot name them.
    private static let specialKeys: [UInt16: String] = [
        36: "↩", 48: "⇥", 49: "Space", 51: "⌫", 53: "⎋", 117: "⌦",
        115: "Home", 119: "End", 116: "PgUp", 121: "PgDn",
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6",
        98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12",
        123: "←", 124: "→", 125: "↓", 126: "↑",
    ]

    /// Translate a key code through the current keyboard layout. No Shift is applied, so the
    /// "1" key stays "1" instead of becoming "!".
    private static func keyCharacter(_ code: UInt16) -> String? {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else { return nil }
        guard let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue()
        guard let bytes = CFDataGetBytePtr(data) else { return nil }

        var deadKeyState: UInt32 = 0
        var chars = [UniChar](repeating: 0, count: 4)
        var length = 0
        let status = bytes.withMemoryRebound(to: UCKeyboardLayout.self, capacity: 1) { layout in
            UCKeyTranslate(
                layout, code, UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKeyState,
                chars.count, &length, &chars
            )
        }
        guard status == noErr, length > 0 else { return nil }
        let text = String(utf16CodeUnits: chars, count: length).uppercased()
        guard let scalar = text.unicodeScalars.first, scalar.value >= 32 else { return nil }
        return text
    }
}
