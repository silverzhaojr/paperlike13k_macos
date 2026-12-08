import Foundation
import Swift
#if os(macOS)
import IOKit
import IOKit.serial
#endif

class SerialPort {
    private var fileDescriptor: Int32 = -1
    let path: String
    
    init(path: String) {
        self.path = path
    }
    
    deinit {
        closePort()
    }
    
    func openPort() -> Bool {
        fileDescriptor = open(path, O_RDWR | O_NOCTTY | O_NONBLOCK)
        guard fileDescriptor != -1 else { return false }
        
        // Exclusive access: while this port is open, no other process (the command-line tool, another
        // Paperlike app) can open it. They fail with "Resource busy" instead of sharing it with us.
        if ioctl(fileDescriptor, TIOCEXCL) == -1 {
            let err = errno
            closePort()
            errno = err
            return false
        }
        
        // Prevent default echoing and special characters.
        var options = termios()
        if tcgetattr(fileDescriptor, &options) == -1 {
            closePort()
            return false
        }
        
        cfmakeraw(&options)
        
        options.c_cflag |= UInt(CS8)
        options.c_cflag &= ~UInt(PARENB)
        options.c_cflag &= ~UInt(CSTOPB)
        options.c_cflag &= ~UInt(CRTSCTS)
        options.c_cflag |= UInt(CREAD | CLOCAL)
        
        let speed = speed_t(B115200)
        cfsetspeed(&options, speed)
        
        // Timeout configuration
        options.c_cc.16 = 0 // VMIN
        options.c_cc.17 = 5 // VTIME (0.5 seconds timeout)
        
        if tcsetattr(fileDescriptor, TCSANOW, &options) == -1 {
            closePort()
            return false
        }
        
        // Clear DTR/RTS since Handshake is None (dsrdtr=False, rtscts=False)
        var status: Int32 = 0
        if ioctl(fileDescriptor, TIOCMGET, &status) != -1 {
            status &= ~TIOCM_DTR
            status &= ~TIOCM_RTS
            _ = ioctl(fileDescriptor, TIOCMSET, &status)
        }
        
        tcflush(fileDescriptor, TCIFLUSH)
        usleep(300_000) // 0.3s sleep as in python
        
        return true
    }
    
    func closePort() {
        if fileDescriptor != -1 {
            close(fileDescriptor)
            fileDescriptor = -1
        }
    }
    
    func writeString(_ string: String) {
        guard fileDescriptor != -1 else { return }
        let data = Array(string.utf8)
        data.withUnsafeBufferPointer { buffer in
            _ = write(fileDescriptor, buffer.baseAddress, buffer.count)
        }
    }
    
    func readAvailable() -> String {
        guard fileDescriptor != -1 else { return "" }
        var buffer = [UInt8](repeating: 0, count: 1024)
        let bytesRead = read(fileDescriptor, &buffer, buffer.count)
        if bytesRead > 0 {
            return String(bytes: buffer[0..<Int(bytesRead)], encoding: .ascii) ?? ""
        }
        return ""
    }
    
    func isOpen() -> Bool {
        return fileDescriptor != -1
    }
    
    /// False once the handle is dead (for example after the adapter was unplugged), even though this
    /// object still exists. Makes no change to the port and does no I/O.
    func isAlive() -> Bool {
        guard fileDescriptor != -1 else { return false }
        var options = termios()
        if tcgetattr(fileDescriptor, &options) == -1 {
            print("  Serial handle check failed: \(String(cString: strerror(errno)))")
            return false
        }
        return true
    }
    
    /// Serial ports of CH340 adapters (USB id 1A86:7523), sorted by path. Only if none is found by USB
    /// id, any `cu.usbserial*` / `cu.wchusbserial*` name is accepted. A CH340 is not necessarily the
    /// display's, so the caller still has to check that the controller answers.
    static func findCH340Ports() -> [String] {
        let byUSBID = findPortsByUSBID(vendor: 0x1A86, product: 0x7523)
        return byUSBID.isEmpty ? findPortsByName() : byUSBID
    }
    
    private static func findPortsByUSBID(vendor: Int, product: Int) -> [String] {
        var iterator = io_iterator_t()
        let ret = IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOSerialBSDClient"), &iterator)
        guard ret == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        
        let options = IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)
        var paths: [String] = []
        while true {
            let service = IOIteratorNext(iterator)
            if service == IO_OBJECT_NULL { break }
            defer { IOObjectRelease(service) }
            
            guard let path = IORegistryEntryCreateCFProperty(service, "IOCalloutDevice" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? String else { continue }
            // The USB ids are properties of the device node above the serial node.
            func usbValue(_ key: String) -> Int? {
                IORegistryEntrySearchCFProperty(service, kIOServicePlane, key as CFString, kCFAllocatorDefault, options) as? Int
            }
            if usbValue("idVendor") == vendor && usbValue("idProduct") == product {
                paths.append(path)
            }
        }
        return paths.sorted()
    }
    
    private static func findPortsByName() -> [String] {
        guard let items = try? FileManager.default.contentsOfDirectory(atPath: "/dev") else { return [] }
        return items.sorted()
            .filter { $0.hasPrefix("cu.usbserial") || $0.hasPrefix("cu.wchusbserial") }
            .map { "/dev/" + $0 }
    }
}

enum DisplayDriverInitializer {
    static func applyInitOverrides() {
        setProperties(["enableDither": kCFBooleanFalse])
    }

    private static func setProperties(_ props: [String: CFTypeRef]) {
        var iterator = io_iterator_t()
        defer { IOObjectRelease(iterator) }

        let ret = IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOMobileFramebufferAP"), &iterator)
        guard ret == KERN_SUCCESS, iterator != IO_OBJECT_NULL else { return }

        while true {
            let service = IOIteratorNext(iterator)
            if service == IO_OBJECT_NULL { break }
            defer { IOObjectRelease(service) }

            for (key, value) in props {
                _ = IORegistryEntrySetCFProperty(service, key as CFString, value)
            }
        }
    }
}

// MARK: - Protocol Logic
struct PaperlikeProtocol {
    static func makePacket(cmd: UInt8, opt: UInt8) -> String {
        let cmdHex = String(format: "%02X", cmd)
        let optHex = String(format: "%02X", opt)
        return "5FF5\(cmdHex)\(optHex)000000000000A0FA"
    }
    
    static func parsePackets(_ data: String) -> [(cmd: UInt8, opt: UInt8, payload: String)] {
        var results: [(cmd: UInt8, opt: UInt8, payload: String)] = []
        let text = data.uppercased()
        var searchPos = text.startIndex
        
        while let range = text.range(of: "5FF5", options: [], range: searchPos..<text.endIndex) {
            let start = range.lowerBound
            if let end = text.index(start, offsetBy: 24, limitedBy: text.endIndex) {
                let pkt = String(text[start..<end])
                if pkt.hasSuffix("A0FA") {
                    let cmdStart = pkt.index(pkt.startIndex, offsetBy: 4)
                    let cmdEnd = pkt.index(pkt.startIndex, offsetBy: 6)
                    let optStart = pkt.index(pkt.startIndex, offsetBy: 6)
                    let optEnd = pkt.index(pkt.startIndex, offsetBy: 8)
                    let payloadStart = pkt.index(pkt.startIndex, offsetBy: 8)
                    let payloadEnd = pkt.index(pkt.startIndex, offsetBy: 20)
                    
                    if let cmd = UInt8(pkt[cmdStart..<cmdEnd], radix: 16),
                       let opt = UInt8(pkt[optStart..<optEnd], radix: 16) {
                        let payload = String(pkt[payloadStart..<payloadEnd])
                        results.append((cmd, opt, payload))
                        searchPos = end
                        continue
                    }
                }
            }
            searchPos = text.index(after: range.lowerBound)
        }
        return results
    }
}

/// Why the display cannot be used. The text is looked up when it is shown, so it follows the language.
enum ConnectionIssue: Equatable {
    case noSerialPort
    case controllerNotResponding
    /// The system's reason for failing to open the port, or nil if there is none.
    case openFailed(String?)
    case connectionLost

    var text: String {
        switch self {
        case .noSerialPort: return L("Display not found. Check the USB connection.")
        case .controllerNotResponding: return L("Display not responding. Unplug and reconnect the USB cable.")
        case .openFailed(let reason): return String(format: L("Failed to open port: %@"), reason ?? L("unknown error"))
        case .connectionLost: return L("USB serial connection lost")
        }
    }
}

// MARK: - Display Manager
class DisplayManager: ObservableObject {
    @Published var mode: Int = 3
    @Published var speed: Int = 5
    @Published var brightness: Int = 32
    /// Color temperature 0...100 (0 = warm preset, 100 = cold preset).
    @Published var temperature: Int = 50
    @Published var frontLight: Int = 0
    @Published var isConnected: Bool = false
    /// Why the display cannot be used, or nil when it can. The text is translated when shown.
    @Published var lastIssue: ConnectionIssue?
    /// The panel family (0x13) and MCU version (0x10) read on connect. Shown under the title.
    @Published var panelFamily: UInt8?
    @Published var mcuVersion: UInt8?
    /// False only when the MCU version says the display has no front light (0x10/0x11). The controls
    /// for the front light are then hidden. Unknown MCU versions keep them.
    @Published var hasFrontLight: Bool = true
    /// Same as hasFrontLight, read on the serial queue (the published one is set on the main thread).
    private var deviceHasFrontLight = true
    
    private var serialPort: SerialPort?
    private var readBuffer: String = ""
    private let queue = DispatchQueue(label: "com.paperlike.serialQueue")
    private let modeDefaultsKey = "paperlikeMode"
    /// Last non-zero brightness set from this app. The device reports brightness 0 while the front
    /// light is off, so this is what the slider shows then.
    private let brightnessDefaultsKey = "lastBrightness"
    private var rememberBrightnessWork: DispatchWorkItem?
    /// Time of the last change made from this app (main thread). See readDeviceState().
    private var lastUserChange = Date.distantPast
    
    init() {
        // Only accept values that can be sent (1...4); older versions could store Heavy or readback codes.
        let storedMode = UserDefaults.standard.integer(forKey: modeDefaultsKey)
        if (1...4).contains(storedMode) { mode = storedMode }
        let storedBrightness = UserDefaults.standard.integer(forKey: brightnessDefaultsKey)
        if (1...100).contains(storedBrightness) { brightness = storedBrightness }
        queue.async {
            self.connectAndInit()
        }
    }
    
    private func connectAndInit() {
        let candidates = SerialPort.findCH340Ports()
        guard !candidates.isEmpty else {
            DispatchQueue.main.async {
                self.isConnected = false
                self.lastIssue = .noSerialPort
            }
            return
        }
        
        // Any CH340 adapter matches, not only the display's: use the first port whose controller answers.
        var openError: String?
        var openedAny = false
        for portPath in candidates {
            let port = SerialPort(path: portPath)
            guard port.openPort() else {
                openError = String(cString: strerror(errno))
                continue
            }
            openedAny = true
            self.serialPort = port
            print("Connected to \(portPath), draining...")
            _ = port.readAvailable()
            
            // An open port only means the USB serial adapter is there. Only a reply to a query shows
            // that the display's controller is answering. (A powered-off panel does not matter: the
            // controller stays reachable over USB and answers anyway.)
            guard let mcu = sendQuerySync(opt: 0x10) else {   // 0x10 = MCU version
                print("\(portPath) did not answer the MCU version query")
                closePortQuietly()
                continue
            }
            print("  - MCU version: \(mcu)")
            DispatchQueue.main.async {
                self.isConnected = true
                self.lastIssue = nil
            }
            
            // Query current settings
            queryExistingSettings(mcu: mcu)
            return
        }
        
        let issue: ConnectionIssue = openedAny ? .controllerNotResponding : .openFailed(openError)
        DispatchQueue.main.async {
            self.isConnected = false
            self.lastIssue = issue
        }
    }
    
    /// Close the port without changing what the status shows. Used when a connection is about to be
    /// replaced at once, so the user does not see a state that is only passing.
    private func closePortQuietly() {
        serialPort?.closePort()
        serialPort = nil
    }
    
    /// Close the port and show why. There is no background retry: the next connection attempt happens
    /// when the menu opens (see refreshFromDevice).
    private func dropPortLocked(_ issue: ConnectionIssue) {
        serialPort?.closePort()
        serialPort = nil
        DispatchQueue.main.async {
            self.isConnected = false
            self.lastIssue = issue
        }
    }
    
    /// Runs on the serial queue. False when there is no working connection. A handle that has died
    /// (for example after the adapter was unplugged) is dropped here, so the status shows why.
    private func connectionUsable() -> Bool {
        guard let port = serialPort else { return false }
        if port.isAlive() { return true }
        dropPortLocked(.connectionLost)
        return false
    }
    
    func updateMode(_ newValue: Int) {
        let changedAt = Date()
        lastUserChange = changedAt
        mode = newValue
        UserDefaults.standard.set(newValue, forKey: modeDefaultsKey)
        queue.async {
            guard self.connectionUsable() else { return }
            self.sendCommand(cmd: 0x02, opt: UInt8(newValue))
            // The device keeps a separate speed (contrast) per mode: read the new mode's value back so
            // the slider follows. Skipped if the user changed something else in the meantime.
            if let val = self.sendQuerySync(opt: 0x01, drainFirst: false) {
                DispatchQueue.main.async {
                    if self.lastUserChange == changedAt { self.speed = Int(val) }
                }
            }
        }
    }
    
    func updateSpeed(_ newValue: Int) {
        lastUserChange = Date()
        speed = newValue
        queue.async {
            guard self.connectionUsable() else { return }
            self.sendCommand(cmd: 0x01, opt: UInt8(newValue))
        }
    }
    
    private var brightnessWork: DispatchWorkItem?
    
    func updateBrightness(_ newValue: Int) {
        lastUserChange = Date()
        brightness = newValue
        // Only a value the slider has rested on for a second is remembered, so the values passed
        // while dragging down to 0 (...3, 2, 1) are not.
        rememberBrightnessWork?.cancel()
        rememberBrightnessWork = nil
        if newValue > 0 {
            let key = brightnessDefaultsKey
            let work = DispatchWorkItem { UserDefaults.standard.set(newValue, forKey: key) }
            rememberBrightnessWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: work)
        }
        // A slider drag produces many values: only the one the slider rests on is sent.
        brightnessWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            self.queue.async {
                guard self.connectionUsable() else { return }
                self.sendCommand(cmd: 0x09, opt: UInt8(newValue))
            }
        }
        brightnessWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }
    
    func updateFrontLight(_ newValue: Int) {
        let changedAt = Date()
        lastUserChange = changedAt
        frontLight = newValue
        queue.async {
            guard self.connectionUsable() else { return }
            self.sendCommand(cmd: 0x07, opt: UInt8(newValue))
            // The device sets the color temperature itself when the light mode changes (cold = 100,
            // warm = 0, mix = the last custom value): read it back so the slider follows.
            // Not when switching off: the device then reports 70, which is not a real setting.
            guard newValue != 0, let val = self.sendQuerySync(opt: 0x08, drainFirst: false) else { return }
            DispatchQueue.main.async {
                if self.lastUserChange == changedAt { self.temperature = Int(val) }
            }
        }
    }
    
    private var temperatureWork: DispatchWorkItem?
    
    func updateTemperature(_ newValue: Int) {
        let changedAt = Date()
        lastUserChange = changedAt
        temperature = newValue
        // A slider drag produces many values: only the one the slider rests on is sent.
        temperatureWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            self.queue.async {
                guard self.connectionUsable() else { return }
                self.sendCommand(cmd: 0x08, opt: UInt8(newValue))
                // The device switches to (and turns on) mix mode when the temperature is set:
                // read the light mode back so the picker follows.
                if let val = self.sendQuerySync(opt: 0x07) {
                    DispatchQueue.main.async {
                        if self.lastUserChange == changedAt { self.frontLight = Int(val) }
                    }
                }
            }
        }
        temperatureWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }
    
    func forceRefresh() {
        queue.async {
            guard self.connectionUsable() else { return }
            self.sendCommand(cmd: 0x03, opt: 0x01)
        }
    }
    
    /// Sends a command and waits for the device to acknowledge it (`F0 <cmd> …`), for at most 300 ms.
    /// The firmware does not always acknowledge, so a missing acknowledgement is not an error and the
    /// command is not sent again. At least 100 ms pass before the next command in any case.
    /// Whatever else arrives meanwhile, such as the values the device pushes after a change, stays in
    /// `readBuffer` for the caller. Must run on the serial queue.
    private func sendCommand(cmd: UInt8, opt: UInt8) {
        guard let port = serialPort, port.isOpen() else { return }
        let packet = PaperlikeProtocol.makePacket(cmd: cmd, opt: opt)
        // Drop leftovers (late replies, old pushes) first: they must not be taken for this command's
        // acknowledgement, and what arrives afterwards is only about this change.
        _ = port.readAvailable()
        readBuffer = ""
        
        let start = Date()
        port.writeString(packet)
        var acknowledged = false
        while !acknowledged && Date().timeIntervalSince(start) < 0.3 {
            usleep(10_000)
            let incoming = port.readAvailable()
            if incoming.isEmpty { continue }
            readBuffer += incoming
            acknowledged = PaperlikeProtocol.parsePackets(readBuffer).contains {
                $0.cmd == 0xF0 && $0.opt == cmd
            }
        }
        if !acknowledged {
            print("  No acknowledgement for command \(String(format: "%02X", cmd))")
        }
        
        let elapsed = Date().timeIntervalSince(start)
        if elapsed < 0.1 {
            usleep(UInt32((0.1 - elapsed) * 1_000_000))
        }
    }
    
    /// The mode number the device reports differs from the one that is set (1...4).
    /// Observed on a 13KF: Web = 6, Text = 2, Image = 3, Active = 7. Unknown values are ignored.
    /// Only ever SEND 1...4: other values garble the screen.
    static func modeFromDevice(_ raw: UInt8) -> Int? {
        switch raw {
        case 6: return 1   // Web
        case 7: return 4   // Active
        case 1...4: return Int(raw)
        default: return nil
        }
    }

    private func queryExistingSettings(mcu: UInt8) {
        print("Querying device configuration...")
        
        // The MCU version (0x10) has just been read by connectAndInit. 0x13 gives the panel:
        // 0x01 = 13K color, 0x02 = 13K monochrome.
        let family = sendQuerySync(opt: 0x13)
        if let family = family { print("  - Panel (raw): \(family)") }
        let hasLight = DisplayManager.frontLightPresent(mcu: mcu)
        deviceHasFrontLight = hasLight
        DispatchQueue.main.async {
            self.panelFamily = family
            self.mcuVersion = mcu
            self.hasFrontLight = hasLight
        }
        
        readDeviceState()
    }
    
    /// MCU 0x30/0x31 has a front light, 0x10/0x11 has none. Other values: assume it has one.
    static func frontLightPresent(mcu: UInt8) -> Bool {
        (mcu & 0xFE) != 0x10
    }
    
    /// "13K Monochrome, front light". MCU 0x30/0x31 has a front light, 0x10/0x11 has none.
    static func panelDescription(family: UInt8?, mcu: UInt8) -> String {
        let panel: String
        switch family {
        case 0x01?: panel = L("13K Color")
        case 0x02?: panel = L("13K Monochrome")
        case let value?: panel = String(format: L("13K (model 0x%02X)"), value)
        case nil: panel = L("13K")
        }
        switch mcu & 0xFE {
        case 0x30: return String(format: L("%@, front light"), panel)
        case 0x10: return String(format: L("%@, no front light"), panel)
        default: return panel
        }
    }
    
    /// Re-read the state from the device (the display's own buttons can change it behind our back).
    /// Called when the menu opens; there is no polling.
    func refreshFromDevice() {
        queue.async { [weak self] in
            guard let self = self else { return }
            // A handle that has died (for example the adapter was unplugged) is closed now. The status is
            // not touched here: connecting again follows at once, and it sets the real state.
            if let port = self.serialPort, !port.isAlive() {
                self.closePortQuietly()
            }
            // No port held (not connected, or closed just now): connect. Connecting also reads the
            // settings, so there is nothing more to do on success.
            guard self.serialPort != nil else {
                self.connectAndInit()
                return
            }
            // An open port is not enough (see connectAndInit): the display controller has to answer.
            guard self.sendQuerySync(opt: 0x10) != nil else {
                // The held connection is dead: close it and connect again right away. This is one
                // attempt in this menu open, not a retry loop.
                self.closePortQuietly()
                self.connectAndInit()
                return
            }
            self.readDeviceState()
        }
    }
    
    /// Read the settings that can be changed on the display itself and show them.
    /// Must run on the serial queue.
    private func readDeviceState() {
        // A value read from the device is only shown if the user did not change anything in the
        // meantime: the commands of a change sit behind this read, so the read would be stale.
        let startedAt = Date()
        func show(_ update: @escaping () -> Void) {
            DispatchQueue.main.async {
                if self.lastUserChange < startedAt { update() }
            }
        }
        
        // Mode
        if let val = sendQuerySync(opt: 0x02) {
            print("  - Mode (raw): \(val)")
            if let mode = DisplayManager.modeFromDevice(val) {
                show {
                    self.mode = mode
                    UserDefaults.standard.set(mode, forKey: self.modeDefaultsKey)
                }
            }
        }
        // Speed
        if let val = sendQuerySync(opt: 0x01) {
            print("  - Speed: \(val)")
            show { self.speed = Int(val) }
        }
        // Front Light first: with the light off the device reports brightness 0, which is not the
        // user's brightness, so the brightness slider is then left alone.
        // No front light: 0x07, 0x08 and 0x09 are not asked at all.
        guard deviceHasFrontLight else { return }
        var lightIsOn = false
        if let val = sendQuerySync(opt: 0x07) {
            print("  - Front Light: \(val)")
            lightIsOn = (val != 0)
            show { self.frontLight = Int(val) }
        }
        // Brightness
        if lightIsOn, let val = sendQuerySync(opt: 0x09) {
            print("  - Brightness: \(val)")
            show { self.brightness = Int(val) }
        }
        // Color temperature: with the light off the device reports 70, which is not a real setting.
        if lightIsOn, let val = sendQuerySync(opt: 0x08) {
            print("  - Color Temperature: \(val)")
            show { self.temperature = Int(val) }
        }
    }
    
    /// Parameters the device also pushes on its own as `<param-id> <value>` packets whenever they
    /// change (speed/contrast, mode, color temperature, brightness).
    private static let pushedParams: Set<UInt8> = [0x01, 0x02, 0x08, 0x09]
    
    /// `drainFirst`: drop anything still waiting (e.g. the acknowledgement of a command sent just
    /// before), so it is not taken for the reply to this query. Pass false right after a state change
    /// made with `sendCommand`: what the device pushed meanwhile is then still in `readBuffer`.
    private func sendQuerySync(opt: UInt8, drainFirst: Bool = true) -> UInt8? {
        guard let port = serialPort, port.isOpen() else { return nil }
        let packet = PaperlikeProtocol.makePacket(cmd: 0x0A, opt: opt)
        if drainFirst {
            _ = port.readAvailable()
            // Clear local buffer for this sync query to avoid stale responses
            self.readBuffer = ""
        }
        print("  TX Query [\(String(format: "%02X", opt))]: \(packet)")
        port.writeString(packet)
        
        let param = String(format: "%02X", opt)
        let acceptsPush = DisplayManager.pushedParams.contains(opt)
        
        // Wait up to 1.5s for response (30 * 50ms)
        for i in 0..<30 {
            usleep(50_000)
            let incoming = port.readAvailable()
            if !incoming.isEmpty {
                self.readBuffer += incoming
                print("  RX Raw [\(i)]: \(incoming)")
            }
            // Also look at what an earlier sendCommand left in the buffer, even if nothing new came in.
            if !self.readBuffer.isEmpty {
                let packets = PaperlikeProtocol.parsePackets(self.readBuffer)
                
                // Query replies look like `F0 0A <param> <value>`. Set acknowledgements look like
                // `F0 <cmd> 00...` and must not be mistaken for a reply (they would read as 0).
                if let reply = packets.first(where: {
                    $0.cmd == 0xF0 && $0.opt == 0x0A && $0.payload.hasPrefix(param)
                }), reply.payload.count >= 4 {
                    let start = reply.payload.index(reply.payload.startIndex, offsetBy: 2)
                    let end = reply.payload.index(reply.payload.startIndex, offsetBy: 4)
                    if let val = UInt8(reply.payload[start..<end], radix: 16) {
                        self.readBuffer = ""
                        return val
                    }
                }
                
                // Right after a state change the query reply is slow, but the device has already pushed
                // the new value (`<param-id> <value>`): use the latest one.
                if acceptsPush, let push = packets.last(where: { $0.cmd == opt }) {
                    print("  Pushed value for opt \(param): \(push.opt)")
                    self.readBuffer = ""
                    return push.opt
                }
            }
        }
        print("  Query timeout for opt \(param)")
        return nil
    }
    
    deinit {
        serialPort?.closePort()
    }
}
