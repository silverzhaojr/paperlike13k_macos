import SwiftUI
import AppKit
import ServiceManagement

class AppDelegate: NSObject, NSApplicationDelegate {
    var displayManager = DisplayManager()
    var shortcutManager = GlobalShortcutManager()
    
    func applicationDidFinishLaunching(_ notification: Notification) {
        DisplayDriverInitializer.applyInitOverrides()
        shortcutManager.onTrigger = { [weak self] action in
            // While disconnected nothing can be sent, so a shortcut must not change what the UI shows
            // or saves. (The menu's controls are disabled then; shortcuts are the only way in.)
            guard let self = self, self.displayManager.isConnected else { return }
            if let mode = action.mode {
                self.displayManager.updateMode(mode)
            } else {
                self.displayManager.forceRefresh()
            }
        }
        // This is called once the app and its event loop are ready
        print("App finished launching, managers initialized.")
    }
}

@main
struct PaperlikeControlApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        MenuBarExtra("Paperlike Control", systemImage: "display") {
            ContentView(manager: appDelegate.displayManager, shortcutManager: appDelegate.shortcutManager)
        }
        .menuBarExtraStyle(.window)
    }
}

// Custom Window Manager for Settings
class SettingsWindowManager {
    static let shared = SettingsWindowManager()
    private var window: NSWindow?

    private init() {
        NotificationCenter.default.addObserver(forName: .appLanguageDidChange, object: nil, queue: .main) { [weak self] _ in
            self?.window?.title = L("Settings")
        }
    }
    
    func showWindow(shortcutManager: GlobalShortcutManager) {
        if window == nil {
            let hostingController = NSHostingController(rootView: SettingsView(shortcutManager: shortcutManager))
            // Keep the window size under our control so SwiftUI does not clamp it to the content size.
            hostingController.sizingOptions = []
            let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 280, height: 340),
                               styleMask: [.titled, .closable, .resizable],
                               backing: .buffered,
                               defer: false)
            win.title = L("Settings")
            win.contentViewController = hostingController
            // Initial size. The window can be resized; the shortcut hints wrap to the width.
            win.setContentSize(NSSize(width: 280, height: 420))
            win.center()
            win.isReleasedWhenClosed = false
            self.window = win
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
    
    func owns(_ candidate: NSWindow?) -> Bool {
        candidate != nil && candidate === window
    }
}

/// Things a global shortcut can do.
enum ShortcutAction: String, CaseIterable, Identifiable {
    case refresh, mode1, mode2, mode3, mode4
    
    var id: String { rawValue }
    
    var title: String {
        switch self {
        case .refresh: return L("Refresh")
        case .mode1: return L("Mode Web")
        case .mode2: return L("Mode Text")
        case .mode3: return L("Mode Image")
        case .mode4: return L("Mode Active")
        }
    }
    
    /// Display mode to switch to, nil for refresh.
    var mode: Int? {
        switch self {
        case .refresh: return nil
        case .mode1: return 1
        case .mode2: return 2
        case .mode3: return 3
        case .mode4: return 4
        }
    }
    
    /// Carbon hotkey id (unique per action).
    var hotKeyID: UInt32 {
        UInt32((ShortcutAction.allCases.firstIndex(of: self) ?? 0) + 1)
    }
    
    /// UserDefaults key prefix. Refresh keeps the keys of older versions ("refreshKeyCode", ...).
    var defaultsPrefix: String { rawValue }
}

struct ShortcutBinding {
    var keyCode: UInt16
    var modifiers: NSEvent.ModifierFlags
}

// Global Shortcut Manager using Carbon hotkeys (no Accessibility permission needed)
class GlobalShortcutManager: ObservableObject {
    @Published var bindings: [ShortcutAction: ShortcutBinding] = [:]
    /// Why a shortcut is not active (registration refused by the system). Shown in the settings.
    @Published var failures: [ShortcutAction: OSStatus] = [:]
    var onTrigger: ((ShortcutAction) -> Void)?
    
    init() {
        for action in ShortcutAction.allCases {
            load(action)
        }
    }
    
    deinit {
        CarbonHotkeyManager.shared.unregisterAll()
    }
    
    /// Registers first and saves only if the system accepted it. On failure the previous
    /// shortcut (if any) stays active and the reason is published in `failures`.
    func save(_ action: ShortcutAction, keyCode: UInt16, modifiers: NSEvent.ModifierFlags) {
        let new = ShortcutBinding(keyCode: keyCode, modifiers: modifiers)
        let status = register(action, new)
        if status == noErr {
            bindings[action] = new
            failures[action] = nil
            UserDefaults.standard.set(Int(keyCode), forKey: action.defaultsPrefix + "KeyCode")
            UserDefaults.standard.set(modifiers.rawValue, forKey: action.defaultsPrefix + "Modifiers")
        } else {
            failures[action] = status
            // The failed attempt removed the old registration; put it back.
            if let old = bindings[action] {
                _ = register(action, old)
            }
        }
    }
    
    func clear(_ action: ShortcutAction) {
        bindings[action] = nil
        failures[action] = nil
        UserDefaults.standard.removeObject(forKey: action.defaultsPrefix + "KeyCode")
        UserDefaults.standard.removeObject(forKey: action.defaultsPrefix + "Modifiers")
        CarbonHotkeyManager.shared.unregister(id: action.hotKeyID)
    }
    
    /// A saved shortcut that cannot be registered now (e.g. another app took it) stays listed,
    /// with the reason, so the user can see it is inactive.
    private func load(_ action: ShortcutAction) {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: action.defaultsPrefix + "KeyCode") != nil else { return }
        let binding = ShortcutBinding(
            keyCode: UInt16(defaults.integer(forKey: action.defaultsPrefix + "KeyCode")),
            modifiers: NSEvent.ModifierFlags(rawValue: UInt(defaults.integer(forKey: action.defaultsPrefix + "Modifiers"))))
        bindings[action] = binding
        let status = register(action, binding)
        if status != noErr {
            failures[action] = status
        }
    }
    
    private func register(_ action: ShortcutAction, _ binding: ShortcutBinding) -> OSStatus {
        CarbonHotkeyManager.shared.register(id: action.hotKeyID, keyCode: binding.keyCode, modifiers: binding.modifiers) { [weak self] in
            self?.onTrigger?(action)
        }
    }
}

/// Launch at login, through the system login items (macOS 13+). The toggle shows the real
/// registration state instead of a value stored by the app.
enum LoginItem {
    /// Registered counts as on, including while macOS still asks the user to approve it.
    static var isEnabled: Bool {
        let status = SMAppService.mainApp.status
        return status == .enabled || status == .requiresApproval
    }
    
    static func setEnabled(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            print("Login item change failed: \(error)")
        }
    }
}

/// Observable copy of the login item state, so the toggle redraws after it changes. The system
/// status itself is not observable.
final class LoginItemState: ObservableObject {
    @Published var enabled = LoginItem.isEnabled
    
    func setEnabled(_ value: Bool) {
        LoginItem.setEnabled(value)
        enabled = LoginItem.isEnabled
    }
    
    /// Re-read the system state. Nothing notifies the app when the login item is changed from
    /// System Settings, so this runs whenever the settings window is shown.
    func refresh() {
        enabled = LoginItem.isEnabled
    }
}

/// Holds which shortcut is being recorded (nil = none). An ObservableObject is used instead of
/// `@State`, because `@State` is a macro that needs the SwiftUI macro plugin, which is missing with
/// only the Command Line Tools installed (no full Xcode).
final class RecordingState: ObservableObject {
    @Published var action: ShortcutAction?
}

struct SettingsView: View {
    @ObservedObject var shortcutManager: GlobalShortcutManager
    @ObservedObject private var language = LanguageState.shared
    @StateObject private var recording = RecordingState()
    @StateObject private var loginItem = LoginItemState()

    /// Version and build number from the app's Info.plist (set in build.sh), e.g. "0.3 (3)".
    private var versionText: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "\(version) (\(build))"
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
        Text(L("Shortcuts"))
            .font(.headline)
        Form {
            Section {
                ForEach(ShortcutAction.allCases) { action in
                    shortcutRow(action)
                }
            }
            Text(L("A shortcut must include ⌘, ⌥, or ⌃. Shift can be added, but not used alone."))
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(L("Global shortcuts do not require Accessibility permission."))
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        Text(L("General"))
            .font(.headline)
            .padding(.top, 8)
        Form {
            Section {
                // Same layout as the shortcut rows: label on the left, control on the right.
                HStack {
                    Text(L("Launch at Login"))
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { loginItem.enabled },
                        set: { loginItem.setEnabled($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                HStack {
                    Text(L("Language"))
                    Spacer()
                    Picker("", selection: $language.language) {
                        Text(L("Follow System")).tag(AppLanguage.system)
                        Text(verbatim: "简体中文").tag(AppLanguage.simplifiedChinese)
                        Text(verbatim: "English").tag(AppLanguage.english)
                    }
                    .labelsHidden()
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        Text(L("About"))
            .font(.headline)
            .padding(.top, 8)
        Form {
            Section {
                HStack {
                    Text(L("Version"))
                    Spacer()
                    Text(verbatim: versionText)
                }
                HStack {
                    Text(verbatim: "GitHub")
                    Spacer()
                    Link("silverzhaojr/paperlike13k_macos", destination: URL(string: "https://github.com/silverzhaojr/paperlike13k_macos")!)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // Background listening for key events when recording
        .background(
            KeyEventHandlingView(action: $recording.action, shortcutManager: shortcutManager)
                .frame(width: 0, height: 0)
        )
        // The window is reused, so this fires every time it is opened or clicked, not only once.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            guard SettingsWindowManager.shared.owns(note.object as? NSWindow) else { return }
            loginItem.refresh()
        }
    }
    
    private func shortcutRow(_ action: ShortcutAction) -> some View {
        VStack(alignment: .leading, spacing: 2) {
        HStack {
            Text(verbatim: action.title)
            Spacer()
            Button(action: {
                // Clicking again while recording cancels it.
                recording.action = (recording.action == action) ? nil : action
            }) {
                if recording.action == action {
                    Text(L("Type Shortcut..."))
                        .foregroundColor(.red)
                } else {
                    Text(shortcutText(action))
                }
            }
            .buttonStyle(PlainButtonStyle())
            .padding(4)
            .background(Color.secondary.opacity(0.2))
            .cornerRadius(4)
            
            if shortcutManager.bindings[action] != nil {
                Button(action: {
                    shortcutManager.clear(action)
                }) {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundColor(.secondary)
                }
                .buttonStyle(PlainButtonStyle())
            }
        }
        if let status = shortcutManager.failures[action] {
            Text(CarbonHotkeyManager.failureText(status))
                .font(.caption)
                .foregroundColor(.red)
        }
        }
    }
    
    private func shortcutText(_ action: ShortcutAction) -> String {
        guard let binding = shortcutManager.bindings[action] else {
            return L("Click to Record")
        }
        
        var text = ""
        if binding.modifiers.contains(.control) { text += "⌃" }
        if binding.modifiers.contains(.option) { text += "⌥" }
        if binding.modifiers.contains(.shift) { text += "⇧" }
        if binding.modifiers.contains(.command) { text += "⌘" }
        text += CarbonHotkeyManager.keyName(binding.keyCode)
        return text
    }
}

// Invisible NSViewRepresentable to capture key events when recording
struct KeyEventHandlingView: NSViewRepresentable {
    @Binding var action: ShortcutAction?
    var shortcutManager: GlobalShortcutManager
    
    func makeNSView(context: Context) -> CustomKeyView {
        let view = CustomKeyView()
        view.onKeyDown = { event in
            guard let current = action else { return false }
            // Esc cancels the recording and keeps the current shortcut.
            if event.keyCode == 53 {
                action = nil
                return true
            }
            let modifiers = event.modifierFlags.intersection([.command, .shift, .control, .option])
            // The system rejects a hotkey whose only modifier is Shift (Shift-2 is just "@"),
            // so ⌘, ⌥, or ⌃ is required. Recording stays open until a valid combination is pressed.
            let acceptable = modifiers.contains(.command) || modifiers.contains(.option) || modifiers.contains(.control)
            if acceptable {
                shortcutManager.save(current, keyCode: event.keyCode, modifiers: modifiers)
                action = nil
                return true // Handled
            }
            return false // Not handled
        }
        DispatchQueue.main.async { view.window?.makeFirstResponder(view) }
        return view
    }
    
    func updateNSView(_ nsView: CustomKeyView, context: Context) {
        if action != nil {
            DispatchQueue.main.async { nsView.window?.makeFirstResponder(nsView) }
        }
    }
}

class CustomKeyView: NSView {
    var onKeyDown: ((NSEvent) -> Bool)?
    
    override var acceptsFirstResponder: Bool { true }
    
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let handler = onKeyDown, handler(event) {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
    
    // A plain key such as Esc may arrive here instead of performKeyEquivalent.
    override func keyDown(with event: NSEvent) {
        if let handler = onKeyDown, handler(event) { return }
        super.keyDown(with: event)
    }
}

struct ContentView: View {
    @ObservedObject var manager: DisplayManager
    @ObservedObject var shortcutManager: GlobalShortcutManager
    @ObservedObject private var language = LanguageState.shared
    private var modeOptions: [(value: Int, title: String)] {
        [(1, L("Web")), (2, L("Text")), (3, L("Image")), (4, L("Active"))]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Paperlike Control")
                        .font(.headline)
                    Spacer()
                    Circle()
                        .fill(manager.isConnected ? Color.green : Color.red)
                        .frame(width: 10, height: 10)
                }
                if manager.isConnected, let mcu = manager.mcuVersion {
                    Text(DisplayManager.panelDescription(family: manager.panelFamily, mcu: mcu))
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                if let issue = manager.lastIssue {
                    Text(issue.text)
                        .font(.caption)
                        .foregroundColor(.red)
                }
            }

            // Controls are disabled while the display does not answer (Refresh too, below); Settings and Quit stay enabled.
            Group {
            HStack(spacing: 6) {
                ForEach(modeOptions, id: \.value) { modeOption in
                    // The selected mode is the prominent (accent-coloured) system button.
                    if manager.mode == modeOption.value {
                        Button(modeOption.title) {
                            manager.updateMode(modeOption.value)
                        }
                        .buttonStyle(.borderedProminent)
                        .frame(maxWidth: .infinity)
                    } else {
                        Button(modeOption.title) {
                            manager.updateMode(modeOption.value)
                        }
                        .buttonStyle(.bordered)
                        .frame(maxWidth: .infinity)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(L("Contrast"))
                    Spacer()
                    Text("\(manager.speed)").monospacedDigit()
                }
                Slider(value: Binding(
                    get: { Double(manager.speed) },
                    set: { manager.updateSpeed(Int($0)) }
                ), in: 1...9, step: 1)
            }

            // Front light, brightness and color temperature are only there on a display with a front light.
            if manager.hasFrontLight {
            VStack(alignment: .leading, spacing: 4) {
                Text(L("Front Light"))
                Picker("", selection: Binding(
                    get: { manager.frontLight },
                    set: { manager.updateFrontLight($0) }
                )) {
                    Text(L("Off")).tag(0)
                    Text(L("Cold")).tag(1)
                    Text(L("Warm")).tag(2)
                    Text(L("Mix")).tag(3)
                }
                .pickerStyle(SegmentedPickerStyle())
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(L("Brightness"))
                    Spacer()
                    Text("\(manager.brightness)").monospacedDigit()
                }
                Slider(value: Binding(
                    get: { Double(manager.brightness) },
                    set: { manager.updateBrightness(Int($0)) }
                ), in: 0...100, step: 1)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(L("Color Temperature"))
                    Spacer()
                    Text("\(manager.temperature)").monospacedDigit()
                }
                Slider(value: Binding(
                    get: { Double(manager.temperature) },
                    set: { manager.updateTemperature(Int($0)) }
                ), in: 0...100, step: 1)
                HStack {
                    Text(L("Warm")).font(.caption2).foregroundColor(.secondary)
                    Spacer()
                    Text(L("Cold")).font(.caption2).foregroundColor(.secondary)
                }
            }
            }
            }
            .disabled(!manager.isConnected)

            Divider()

            HStack {
                Button(L("Refresh")) {
                    manager.forceRefresh()
                }
                .disabled(!manager.isConnected)
                Spacer()
                Button(L("Settings...")) {
                    SettingsWindowManager.shared.showWindow(shortcutManager: shortcutManager)
                }
                Button(L("Quit")) {
                    NSApplication.shared.terminate(nil)
                }
            }
        }
        .padding()
        .frame(width: 280)
        // The menu window becomes key every time it opens: re-read the device state, because the
        // display's own buttons can change the mode or front light behind the app's back.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            guard !SettingsWindowManager.shared.owns(note.object as? NSWindow) else { return }
            manager.refreshFromDevice()
        }
    }
}
