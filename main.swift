// NotchFPS — screen FPS, ping and charger watts next to the MacBook notch.
//
// FPS    — what the display controller (DCP) really put on the screen during the last second, not an app timer.
//          Two counters are used: "swap" counts new window frames, "scanout" counts screen refreshes.
//          The cursor lives on its own layer: moving it shows up in scanout and barely in swap
//          (measured on a MacBook Pro M1 Pro: cursor only gives swap 35, scanout 114).
//          So: a game reads swap, a moving cursor reads scanout, everything else reads swap,
//          and when there is nothing to draw the pill says "idle" instead of inventing a number.
// Freeze — the screen did not refresh once for 0.25 s although the cursor was moving or the window server hung;
//          in a game — no new frames for that long.
// Watts  — what the Mac draws from the charger right now (SMC sensor PDTR). Hidden on battery.
// 80%    — time until the battery reaches 80%: present current plus a charging curve measured on this Mac model.
//          Models without a measured curve get no estimate at all.
// Ping   — ICMP to 1.1.1.1, like the ping command; if ICMP is blocked, TCP connect time.
import AppKit
import Darwin
import IOKit
import Network
import ServiceManagement

// MARK: - Language (English by default, Russian when macOS prefers it)

enum L {
    static var russian = Bundle.main.preferredLocalizations.first?.hasPrefix("ru") ?? false
    private static func pick(_ en: String, _ ru: String) -> String { russian ? ru : en }

    static var idle: String { pick("idle", "покой") }
    static var noPing: String { pick("no ping", "нет сети") }
    static func watts(_ w: Double) -> String { "\(Int(w.rounded())) " + pick("W", "Вт") }
    static func freeze(_ s: Double) -> String {
        let n = String(format: "%.1f", s)
        return russian ? "фриз \(n.replacingOccurrences(of: ".", with: ",")) с" : "freeze \(n) s"
    }
    static func timeTo80(_ minutes: Double) -> String {
        let m = max(1, Int(minutes.rounded())), h = pick("h", "ч")
        if m > 600 { return "80%: >10 \(h)" }
        return m < 60 ? "80%: \(m) " + pick("min", "мин") : "80%: \(m / 60) \(h) " + String(format: "%02d", m % 60)
    }
    static var openAtLogin: String { pick("Open at Login", "Запускать при входе") }
    static var quit: String { pick("Quit NotchFPS", "Завершить NotchFPS") }
    static var loginFailed: String { pick("Could not change the login item", "Не удалось изменить запуск при входе") }
    static var moveFirst: String {
        pick("Move NotchFPS to the Applications folder, open it from there and try again.",
             "Перенесите NotchFPS в папку «Программы», откройте оттуда и попробуйте снова.")
    }
}

// MARK: - Environment

enum Mac {
    /// Hardware model, for example "MacBookPro18,1"
    static let model: String = {
        if simulates("other-model") { return "Simulated1,1" }
        var size = 0
        guard sysctlbyname("hw.model", nil, &size, nil, 0) == 0, size > 0 else { return "" }
        var name = [CChar](repeating: 0, count: size)
        return sysctlbyname("hw.model", &name, &size, nil, 0) == 0 ? String(cString: name) : ""
    }()

    /// For testing on one Mac what another one would show: NOTCHFPS_SIMULATE=no-notch,no-sensor,no-counters,other-model
    static func simulates(_ what: String) -> Bool { simulated.contains(what) }
    private static let simulated = (ProcessInfo.processInfo.environment["NOTCHFPS_SIMULATE"] ?? "").components(separatedBy: ",")
}

extension NSScreen {
    var isBuiltIn: Bool {
        guard let id = deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return false }
        return CGDisplayIsBuiltin(id.uint32Value) != 0
    }
    /// The menu bar area to the left of the notch; nil when there is no notch
    var leftOfNotch: NSRect? { Mac.simulates("no-notch") ? nil : auxiliaryTopLeftArea }
}

// MARK: - Screen frames (IOReport, DCP group, swap and scanout subgroups)

final class FrameCounter {
    private typealias CopyInGroup = @convention(c) (CFString, CFString?, UInt64, UInt64, UInt64) -> Unmanaged<CFMutableDictionary>?
    private typealias Subscribe = @convention(c) (UnsafeRawPointer?, CFMutableDictionary, UnsafeMutablePointer<Unmanaged<CFMutableDictionary>?>, UInt64, CFTypeRef?) -> Unmanaged<CFTypeRef>?
    private typealias Sample = @convention(c) (CFTypeRef, CFMutableDictionary, CFTypeRef?) -> Unmanaged<CFDictionary>?
    private typealias IntValue = @convention(c) (CFDictionary, Int32) -> Int64

    // Loaded once: counters are created again after every sleep and display change
    private static let library = dlopen("/usr/lib/libIOReport.dylib", RTLD_NOW)

    private let sample: Sample
    private let intValue: IntValue
    private let subscription: CFTypeRef   // released together with the counter
    private let channels: CFMutableDictionary

    /// group: "DCP" is the built-in display, "DCPEXT0", "DCPEXT1"… are external ones.
    init?(group: String, sub kind: String) {
        guard !Mac.simulates("no-counters"),
              let lib = Self.library,
              let copySym = dlsym(lib, "IOReportCopyChannelsInGroup"),
              let subSym = dlsym(lib, "IOReportCreateSubscription"),
              let sampleSym = dlsym(lib, "IOReportCreateSamples"),
              let valueSym = dlsym(lib, "IOReportSimpleGetIntegerValue") else { return nil }
        sample = unsafeBitCast(sampleSym, to: Sample.self)
        intValue = unsafeBitCast(valueSym, to: IntValue.self)
        guard let found = unsafeBitCast(copySym, to: CopyInGroup.self)(group as CFString, kind as CFString, 0, 0, 0)?.takeRetainedValue()
        else { return nil }
        var out: Unmanaged<CFMutableDictionary>?
        guard let sub = unsafeBitCast(subSym, to: Subscribe.self)(nil, found, &out, 0, nil)?.takeRetainedValue(),
              let subscribed = out?.takeRetainedValue() else { return nil }
        subscription = sub
        channels = subscribed
    }

    /// Frames since boot; nil when the counter is unavailable.
    func total() -> Int64? {
        guard let d = sample(subscription, channels, nil)?.takeRetainedValue() as NSDictionary?,
              let list = d["IOReportChannels"] as? [NSDictionary], !list.isEmpty else { return nil }
        return list.reduce(0) { $0 + intValue($1 as CFDictionary, 0) }
    }
}

// MARK: - Logic (no system calls, covered by --selftest)

struct Meter {
    enum Mood { case good, slow, bad, calm }
    /// fps == nil means idle: nothing is being drawn, so smoothness cannot be judged
    struct Reading { var fps: Int?; var mood: Mood; var freeze: Double? }
    struct Tick { var t: Double; var swaps: Int64; var scans: Int64; var moved = false; var scrolling = false; var game = false; var serverDelay = 0.0 }

    static let freezeLimit = 0.25     // this long without a screen refresh is a freeze
    static let freezeShown = 3.0      // how many seconds a past freeze stays visible
    static let smooth = 50

    private var points: [Tick] = []
    private var scanStuck: Double?    // since when the screen has not refreshed under a moving cursor
    private var lastScan = 0.0, lastSwap = 0.0, lastMove = 0.0
    private var gameWasLive = false   // the game was drawing steadily when its last frame came
    private var lastFreeze: (end: Double, length: Double)?

    mutating func reset() { self = Meter() }

    mutating func add(_ p: Tick) {
        // The counter was reset (sleep, display change): start over
        // Entering or leaving a game: frames of the previous app say nothing about the new one
        if let last = points.last, p.swaps < last.swaps || p.scans < last.scans || p.game != last.game { reset() }
        // The cursor rested: that time must not count as a freeze when it moves again
        if p.moved { if p.t - lastMove > Self.freezeLimit { scanStuck = nil }; lastMove = p.t }
        if let last = points.last {
            if p.scans != last.scans { scanStuck = nil; lastScan = p.t }
            else {
                if p.moved && scanStuck == nil { scanStuck = last.t }
                if let since = scanStuck, p.moved { note(length: p.t - since, end: p.t) }
                // A window server delay counts only if the screen stood still as well
                if p.serverDelay >= Self.freezeLimit { note(length: min(p.serverDelay, p.t - lastScan), end: p.t) }
            }
            if p.swaps != last.swaps {
                lastSwap = p.t
                gameWasLive = p.game && last.t - points[0].t >= 0.5 && rate(\.swaps) >= 15
            }
            // A game draws continuously: a pause after live frames is a stutter, a longer one is a static screen.
            // The rate is the one before the pause: during the pause it drops, and slow games would be missed
            else if gameWasLive && p.t - lastSwap <= 1 { note(length: p.t - lastSwap, end: p.t) }
        } else { lastScan = p.t; lastSwap = p.t }
        points.append(p)
        // One-second window: keep a single point older than that
        while points.count > 2, points[1].t <= p.t - 1.0 { points.removeFirst() }
    }

    private mutating func note(length: Double, end: Double) {
        guard length >= Self.freezeLimit else { return }
        if let f = lastFreeze, end - f.end < Self.freezeShown, f.length > length { return }
        lastFreeze = (end, length)
    }

    private func rate(_ key: KeyPath<Tick, Int64>) -> Double {
        guard let a = points.first, let b = points.last, b.t > a.t else { return 0 }
        return Double(b[keyPath: key] - a[keyPath: key]) / (b.t - a.t)
    }

    /// Used to pick the busiest external display: new frames in a game, screen refreshes otherwise
    var activity: Double { rate(points.last?.game == true ? \.swaps : \.scans) }

    func reading() -> Reading? {
        guard let a = points.first, let b = points.last, b.t - a.t >= 0.4 else { return nil }
        let swap = Int(rate(\.swaps).rounded()), scan = Int(rate(\.scans).rounded())
        let moving = Double(points.filter { $0.moved }.count) / Double(points.count) >= 0.8
        let freeze = lastFreeze.flatMap { b.t - $0.end < Self.freezeShown ? $0.length : nil }
        var fps: Int?, mood = Mood.calm
        if b.game { fps = swap; mood = Self.grade(swap) }
        else if moving { fps = max(swap, scan); mood = Self.grade(fps!) }
        else if swap >= Self.smooth { fps = swap; mood = .good }
        else if b.scrolling { fps = swap }   // the end of a page also yields few frames, so no red here
        if freeze != nil { mood = .bad }
        return Reading(fps: fps, mood: mood, freeze: freeze)
    }

    private static func grade(_ fps: Int) -> Mood { fps >= smooth ? .good : fps >= 25 ? .slow : .bad }
}

// MARK: - Charger (SMC sensor PDTR, watts entering the laptop)

final class Charger {
    private var conn: io_connect_t = 0
    private var size: [UInt8] = []
    private static let code = "PDTR".utf8.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }

    init?() {
        // Without a battery the sensor would not describe a charger
        guard !Mac.simulates("no-sensor"), Battery.isPresent else { return nil }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        guard IOServiceOpen(service, mach_task_self_, 0, &conn) == KERN_SUCCESS else { return nil }
        guard let info = call(command: 9), info[32..<36].elementsEqual("flt ".utf8.reversed()) else { IOServiceClose(conn); return nil }
        size = Array(info[28..<32])
    }

    deinit { IOServiceClose(conn) }

    // An SMC request is an 80-byte structure: key at 0..3, size at 28..31, result at 40, command at 42, data from 48
    private func call(command: UInt8) -> [UInt8]? {
        var q = [UInt8](repeating: 0, count: 80), out = q, n = 80
        withUnsafeBytes(of: Self.code) { for i in 0..<4 { q[i] = $0[i] } }
        for (i, v) in size.enumerated() { q[28 + i] = v }
        q[42] = command
        return IOConnectCallStructMethod(conn, 2, q, 80, &out, &n) == KERN_SUCCESS && out[40] == 0 ? out : nil
    }

    /// nil when no charger is connected or the sensor is unavailable
    func watts() -> Double? {
        guard let d = call(command: 5) else { return nil }
        let w = Double(d[48..<52].withUnsafeBytes { $0.loadUnaligned(as: Float.self) })
        return w.isFinite && w >= 0.5 && w < 500 ? w : nil
    }
}

// MARK: - Ping

enum Ping {
    static let host = "1.1.1.1"

    static func icmp(seq: UInt16, timeout: Double = 1.5) -> Double? {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_ICMP)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        inet_pton(AF_INET, host, &addr.sin_addr)

        let s = [UInt8(seq >> 8), UInt8(seq & 0xff)]
        let mark: [UInt8] = (0..<16).map { _ in UInt8.random(in: 0...255) }
        var packet: [UInt8] = [8, 0, 0, 0, 0x4e, 0x46] + s + mark
        var sum: UInt32 = 0
        for i in stride(from: 0, to: packet.count, by: 2) { sum += UInt32(packet[i]) << 8 | UInt32(packet[i + 1]) }
        while sum >> 16 != 0 { sum = (sum & 0xffff) + (sum >> 16) }
        packet[2] = UInt8(~sum >> 8 & 0xff); packet[3] = UInt8(~sum & 0xff)

        let start = CACurrentMediaTime()
        let sent = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                sendto(fd, packet, packet.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard sent == packet.count else { return nil }
        var buf = [UInt8](repeating: 0, count: 512)
        while true {
            let left = timeout - (CACurrentMediaTime() - start)
            guard left > 0 else { return nil }
            var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            guard poll(&p, 1, Int32(left * 1000) + 1) > 0 else { return nil }
            let n = recv(fd, &buf, buf.count, 0)
            let now = CACurrentMediaTime()
            guard n > 0 else { return nil }
            let head = buf[0] >> 4 == 4 ? Int(buf[0] & 0x0f) * 4 : 0   // macOS returns the IP header too
            // Is this our reply: type 0, same sequence number and marker
            if n >= head + packet.count, buf[head] == 0,
               Array(buf[(head + 6)..<(head + 8)]) == s,
               Array(buf[(head + 8)..<(head + 24)]) == mark { return (now - start) * 1000 }
        }
    }

    static func tcp(timeout: Double = 1.5) -> Double? {
        let c = NWConnection(host: NWEndpoint.Host(host), port: 443, using: .tcp)
        let queue = DispatchQueue(label: "notchfps.tcp")   // ms is touched only here
        let done = DispatchSemaphore(value: 0)
        var ms: Double?
        let start = CACurrentMediaTime()
        c.stateUpdateHandler = {
            switch $0 {
            case .ready: ms = (CACurrentMediaTime() - start) * 1000; done.signal()
            case .failed: done.signal()
            default: break
            }
        }
        c.start(queue: queue)
        let answered = done.wait(timeout: .now() + timeout) == .success
        c.cancel()
        return queue.sync { answered ? ms : nil }
    }

    static func text(_ ms: Double?) -> String {
        guard let ms else { return L.noPing }
        return ms < 1 ? "<1 ms" : "\(Int(ms.rounded())) ms"
    }
}

// MARK: - Time to 80%

struct ChargeTime {
    static let goal = 80.0
    private var speed: Double?   // smoothed speed, % per minute
    private let curve: ((Double) -> Double)?

    /// How fast a Mac model really charges, % per minute at a given charge level. Only measured models belong here:
    /// another battery and charger follow another curve, and a borrowed one would give a confident wrong number.
    static let curves: [String: (Double) -> Double] = [
        // MacBook Pro 16" M1 Pro with the 140 W charger, 10 charges in December 2026:
        // a flat 1.8 up to 45%, then a steady decline
        "MacBookPro18,1": { $0 < 45 ? 1.8 : max(0.25, 1.8 - 1.55 * ($0 - 45) / 50) },
    ]

    init(model: String = Mac.model) { curve = Self.curves[model] }

    /// Minutes to the goal; nil when this model has no curve, the Mac is not charging, the goal is reached
    /// or the current has not ramped up yet
    mutating func update(percent: Double, charging: Bool, milliamps: Double, capacity: Double) -> Double? {
        let now = capacity > 0 ? milliamps / capacity * 100 / 60 : 0
        guard let usual = curve, charging, percent < Self.goal, now > 0.05 else { speed = nil; return nil }
        let v = speed.map { $0 + (now - $0) * 0.1 } ?? now
        speed = v
        // Faster than usual: scale the whole curve. Slower (weak charger, heavy load): the present current is the limit
        let boost = max(1, v / usual(percent))
        var minutes = 0.0, p = percent
        while p < Self.goal {
            let step = min(0.5, Self.goal - p)
            minutes += step / min(v, boost * usual(p + step / 2))
            p += step
        }
        return minutes
    }
}

enum Battery {
    static var isPresent: Bool {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        if service != 0 { IOObjectRelease(service) }
        return service != 0
    }

    static func read() -> (percent: Double, charging: Bool, milliamps: Double, capacity: Double)? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        func value(_ key: String) -> Any? {
            IORegistryEntryCreateCFProperty(service, key as CFString, nil, 0)?.takeRetainedValue()
        }
        guard let p = value("CurrentCapacity") as? NSNumber, let c = value("IsCharging") as? NSNumber,
              let a = value("InstantAmperage") as? NSNumber,
              let full = (value("BatteryData") as? [String: Any])?["AppleRawMaxCapacity"] as? NSNumber else { return nil }
        return (p.doubleValue, c.boolValue, Double(a.int64Value), full.doubleValue)
    }
}

// MARK: - Window

final class Panel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private static let font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
    private static func size(_ endings: [String]) -> NSSize {
        let widest = endings.map { (("120 FPS · " + $0) as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        return NSSize(width: ceil(widest) + 27, height: 22)
    }
    private static let pings = ["100 ms", L.noPing]
    private static let pingsAndWatts = pings.map { $0 + " · " + L.watts(140) }
    private let narrow = size(pings)
    private let wide = size(pingsAndWatts)
    private let widest = size(pingsAndWatts.flatMap { [$0 + " · " + L.timeTo80(59), $0 + " · " + L.timeTo80(119)] })
    private var size: NSSize { timeText != nil ? widest : wattText != nil ? wide : narrow }
    private var panel: Panel!
    private var statusItem: NSStatusItem!
    private let menu = NSMenu()
    private let loginItem = NSMenuItem(title: L.openAtLogin, action: #selector(toggleLogin), keyEquivalent: "")
    private var pill = NSView()
    private var dot = NSView()
    private var label = NSTextField(labelWithString: "…")
    private var fpsText = "… FPS"
    private var pingText = "… ms"
    private var wattText: String?
    private var timeText: String?
    private var mood = Meter.Mood.calm
    private var freeze: Double?

    private let lock = NSLock()
    private var needsReset = true
    private var useBuiltIn = true
    private var centred = false   // no notch on the screen that carries the pill
    private var gameInFront = false
    private var windowID: CGWindowID = 0
    private let logging = ProcessInfo.processInfo.environment["NOTCHFPS_LOG"] != nil

    func applicationDidFinishLaunching(_ n: Notification) {
        buildPanel()
        buildMenu()
        place()
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.screensDidWakeNotification, NSWorkspace.screensDidSleepNotification,
                     NSWorkspace.didWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            ws.addObserver(self, selector: #selector(screensChanged), name: name, object: nil)
        }
        ws.addObserver(self, selector: #selector(appChanged), name: NSWorkspace.didActivateApplicationNotification, object: nil)
        appChanged()
        start("notchfps.frames", .userInteractive) { [weak self] in self?.frameLoop() }
        start("notchfps.ping", .utility) { [weak self] in self?.pingLoop() }
    }

    private func start(_ name: String, _ qos: QualityOfService, _ body: @escaping () -> Void) {
        let t = Thread(block: body)
        t.name = name; t.qualityOfService = qos; t.start()
    }

    // The pill ignores the mouse so it never blocks clicks; the menu bar icon is the way to control the app
    private func buildMenu() {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        menu.addItem(NSMenuItem(title: "NotchFPS \(version)", action: nil, keyEquivalent: ""))
        menu.addItem(.separator())
        loginItem.target = self
        menu.addItem(loginItem)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: L.quit, action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        menu.delegate = self
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "speedometer", accessibilityDescription: "NotchFPS")
        statusItem.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) { loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off }

    // A crowded menu bar can hide the icon behind the notch: opening the app again shows the same menu under the pill
    func applicationShouldHandleReopen(_ app: NSApplication, hasVisibleWindows: Bool) -> Bool {
        DispatchQueue.main.async { [self] in
            NSApp.activate(ignoringOtherApps: true)
            // Below the menu bar, otherwise the first line of the menu gets clipped
            let top = (panel.screen ?? NSScreen.main)?.visibleFrame.maxY ?? panel.frame.minY
            menu.popUp(positioning: nil, at: NSPoint(x: panel.frame.minX, y: min(top, panel.frame.minY) - 8), in: nil)
        }
        return false
    }

    @objc private func toggleLogin() {
        // macOS runs a freshly downloaded app from a temporary copy; a login item for that copy would break
        if Bundle.main.bundlePath.contains("/AppTranslocation/") { return alert(L.moveFirst) }
        let service = SMAppService.mainApp
        do {
            switch service.status {
            case .enabled: try service.unregister()
            case .requiresApproval: SMAppService.openSystemSettingsLoginItems()   // switched off in System Settings
            default:
                try service.register()
                if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
            }
        } catch { alert(error.localizedDescription) }
    }

    private func alert(_ text: String) {
        let a = NSAlert()
        a.messageText = L.loginFailed
        a.informativeText = text
        NSApp.activate(ignoringOtherApps: true)
        a.runModal()
    }

    private func buildPanel() {
        let rect = NSRect(origin: .zero, size: size)
        panel = Panel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.maximumWindow)))
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false

        pill.frame = rect
        pill.wantsLayer = true
        pill.layer?.backgroundColor = NSColor(white: 0.08, alpha: 0.78).cgColor
        pill.layer?.cornerRadius = size.height / 2
        pill.layer?.borderWidth = 0.75
        dot.frame = NSRect(x: 8, y: (size.height - 6) / 2, width: 6, height: 6)
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 3
        label.font = Self.font
        label.alignment = .center
        label.frame = NSRect(x: 15, y: 3, width: size.width - 17, height: 16)
        label.autoresizingMask = .width
        pill.addSubview(dot)
        pill.addSubview(label)
        panel.contentView = pill
        panel.orderFrontRegardless()
        windowID = CGWindowID(panel.windowNumber)
        render()
    }

    private func place() {
        let builtIn = NSScreen.screens.first { $0.isBuiltIn }
        lock.lock(); useBuiltIn = builtIn != nil; needsReset = true; lock.unlock()
        guard let screen = builtIn ?? NSScreen.main ?? NSScreen.screens.first else { return }
        var origin = NSPoint(x: screen.frame.midX - size.width / 2, y: screen.frame.maxY - size.height - 4)
        if let left = screen.leftOfNotch {
            origin = NSPoint(x: left.maxX - size.width - 6, y: left.minY + (left.height - size.height) / 2)
        }
        centred = screen.leftOfNotch == nil
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        panel.orderFrontRegardless()
    }

    @objc private func screensChanged() { place() }

    // A game is in front: count only its frames, not cursor refreshes
    @objc private func appChanged() {
        let app = NSWorkspace.shared.frontmostApplication
        let kind = app?.bundleURL.flatMap { Bundle(url: $0)?.object(forInfoDictionaryKey: "LSApplicationCategoryType") as? String } ?? ""
        let game = kind.contains("games") || app?.bundleIdentifier == "com.roblox.RobloxPlayer"
            || app?.bundleURL?.path.contains("/steamapps/") == true
        lock.lock(); gameInFront = game; lock.unlock()
    }

    // A separate thread: a stuck app window does not disturb the measurement
    private func frameLoop() {
        // One meter per display: adding up two monitors would inflate the number
        var displays: [(swap: FrameCounter, scan: FrameCounter, meter: Meter)] = []
        var cursor = CGPoint.zero
        var quietUntil = 0.0, shownAt = 0.0, openedAt = 0.0
        while true {
            autoreleasepool {
                lock.lock(); let reset = needsReset, builtIn = useBuiltIn, game = gameInFront; needsReset = false; lock.unlock()
                if reset {
                    let groups = builtIn ? ["DCP"] : ["DCP"] + (0..<8).map { "DCPEXT\($0)" }
                    displays = groups.compactMap { group in
                        guard let swap = FrameCounter(group: group, sub: "swap"), swap.total() != nil,
                              let scan = FrameCounter(group: group, sub: "scanout"), scan.total() != nil else { return nil }
                        return (swap, scan, Meter())
                    }
                    openedAt = CACurrentMediaTime()
                    quietUntil = openedAt + 1.5   // a hiccup after sleep or a display change is normal
                }
                // How fast the window server answers
                let asked = CACurrentMediaTime()
                _ = CGWindowListCopyWindowInfo(.optionIncludingWindow, windowID)
                let delay = CACurrentMediaTime() - asked
                let place = CGEvent(source: nil)?.location ?? cursor
                let moved = place != cursor
                cursor = place
                let scrolling = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .scrollWheel) < 0.3
                let now = CACurrentMediaTime()
                if now < quietUntil { return }
                var measured = false
                for i in displays.indices {
                    guard let swapped = displays[i].swap.total(), let scanned = displays[i].scan.total() else { continue }
                    measured = true
                    displays[i].meter.add(.init(t: CACurrentMediaTime(), swaps: swapped, scans: scanned, moved: moved,
                                                scrolling: scrolling, game: game, serverDelay: delay))
                }
                guard measured else {
                    // The counters may not answer right after wake-up: try again instead of showing "? FPS" forever
                    if now - openedAt > 10 { lock.lock(); needsReset = true; lock.unlock() }
                    if now - shownAt >= 0.5 { shownAt = now; show(nil) }
                    return
                }
                // The built-in display is always the only one here; among external ones the busiest wins
                if now - shownAt >= 0.5, let r = displays.max(by: { $0.meter.activity < $1.meter.activity })?.meter.reading() {
                    shownAt = now
                    show(r)
                    if logging { print("fps=\(r.fps.map(String.init) ?? "idle") \(r.mood) freeze=\(r.freeze.map { String(format: "%.2f", $0) } ?? "-") moved=\(moved) game=\(game) server=\(String(format: "%.1f", delay * 1000))ms"); fflush(stdout) }
                }
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
    }

    private func show(_ r: Meter.Reading?) {
        DispatchQueue.main.async { [self] in
            fpsText = r.map { $0.fps.map { "\($0) FPS" } ?? L.idle } ?? "? FPS"
            mood = r?.mood ?? .calm
            freeze = r?.freeze
            render()
        }
    }

    private func pingLoop() {
        let charger = Charger()
        var charge = ChargeTime()
        var seq: UInt16 = 0, icmpFails = 0
        while true {
            autoreleasepool {
                let watts = charger?.watts().map(L.watts)
                let battery = Battery.read()
                let left = battery.flatMap { charge.update(percent: $0.percent, charging: $0.charging, milliamps: $0.milliamps, capacity: $0.capacity) }
                let time = left.map(L.timeTo80)
                if logging {
                    // Charge level and current are what a charging curve for a new model is made of
                    let b = battery.map { "percent=\(Int($0.percent)) charging=\($0.charging) mA=\(Int($0.milliamps)) capacity=\(Int($0.capacity))" } ?? "battery=-"
                    print("watts=\(watts ?? "-") time=\(time ?? "-") \(b)"); fflush(stdout)
                }
                DispatchQueue.main.async { [self] in
                    let before = size
                    wattText = watts; timeText = time
                    if size != before { resize() }
                    render()
                }
                seq &+= 1
                var ms = Ping.icmp(seq: seq), way = "icmp"
                icmpFails = ms == nil ? icmpFails + 1 : 0
                // Some VPNs and networks drop ICMP: measure a TCP connection instead
                if ms == nil && icmpFails >= 2 { ms = Ping.tcp(); way = "tcp" }
                if logging { print("ping=\(Ping.text(ms)) \(way)"); fflush(stdout) }
                if ms != nil || icmpFails >= 2 {
                    let text = Ping.text(ms)
                    DispatchQueue.main.async { [self] in pingText = text; render() }
                }
            }
            Thread.sleep(forTimeInterval: 2)
        }
    }

    /// With a notch the right edge stays put and the pill grows to the left; without one it stays centred
    private func resize() {
        var f = panel.frame
        f.origin.x = centred ? f.midX - size.width / 2 : f.maxX - size.width
        f.size = size
        panel.setFrame(f, display: true)
    }

    private func render() {
        let text = freeze.map(L.freeze)
            ?? ([fpsText, pingText] + [wattText, timeText].compactMap { $0 }).joined(separator: " · ")
        let color: NSColor
        switch mood {
        case .good: color = .systemGreen
        case .slow: color = .systemYellow
        case .bad: color = .systemRed
        case .calm: color = NSColor(white: 0.78, alpha: 1)
        }
        // Redraw only on change, so as not to add frames of our own
        if label.stringValue != text { label.stringValue = text }
        if label.textColor != color {
            label.textColor = color
            dot.layer?.backgroundColor = color.cgColor
            pill.layer?.borderColor = color.withAlphaComponent(0.35).cgColor
        }
    }
}

// MARK: - Self-test of the logic

func selftest() -> Never {
    var failed = 0
    func check(_ name: String, _ ok: Bool, _ r: Meter.Reading?) {
        print(ok ? "ok  " : "FAIL", name, r.map { "fps=\($0.fps.map(String.init) ?? "idle") \($0.mood) freeze=\($0.freeze ?? 0)" } ?? "nil")
        if !ok { failed += 1 }
    }
    func run(_ secs: Double, swap: Double, scan: Double, moved: Bool = false, scroll: Bool = false, game: Bool = false,
             server: Double = 0.001, from m0: Meter = Meter(), t0: Double = 0, f0: Double = 0) -> Meter {
        var m = m0
        for i in 0...Int(secs / 0.05) {
            let t = Double(i) * 0.05
            m.add(.init(t: t0 + t, swaps: Int64(f0 + t * swap), scans: Int64(f0 + t * scan), moved: moved, scrolling: scroll, game: game, serverDelay: server))
        }
        return m
    }
    var r = run(2, swap: 2, scan: 116, moved: true).reading(); check("cursor over a static page is smooth, not a freeze", r?.fps == 116 && r?.mood == .good && r?.freeze == nil, r)
    r = run(2, swap: 118, scan: 120).reading(); check("animation at 118", r?.fps == 118 && r?.mood == .good, r)
    r = run(2, swap: 35, scan: 45).reading(); check("tiny animations are idle", r != nil && r?.fps == nil && r?.mood == .calm && r?.freeze == nil, r)
    r = run(2, swap: 0, scan: 0).reading(); check("static screen is idle, not a freeze", r != nil && r?.fps == nil && r?.freeze == nil, r)
    r = run(2, swap: 30, scan: 40, moved: true).reading(); check("40 while moving is yellow", r?.fps == 40 && r?.mood == .slow, r)
    r = run(2, swap: 1, scan: 1, moved: true).reading(); check("screen stuck while moving is a freeze", r?.mood == .bad && (r?.freeze ?? 0) > 0.8, r)
    r = run(1, swap: 0, scan: 0, server: 0.4).reading(); check("window server hangs, screen stuck: freeze", r?.mood == .bad && r?.freeze == 0.4, r)
    r = run(1, swap: 100, scan: 120, server: 0.4).reading(); check("window server slow, screen alive: no freeze", r?.mood == .good && r?.freeze == nil, r)
    r = run(2, swap: 40, scan: 120, moved: true, game: true).reading(); check("game at 40 is not inflated by the cursor", r?.fps == 40 && r?.mood == .slow, r)
    let played = run(2, swap: 60, scan: 120, game: true)
    r = { var m = played; for i in 1...8 { m.add(.init(t: 2 + Double(i) * 0.05, swaps: 120, scans: 240 + Int64(i * 6), game: true)) }; return m.reading() }()
    check("game stuck for 0.4 s is a freeze", (r?.freeze ?? 0) >= 0.35, r)
    for fps in [16.0, 18, 30] {
        var m = run(3, swap: fps, scan: 120, game: true); let n = Int64(3 * fps)
        for i in 1...8 { m.add(.init(t: 3 + Double(i) * 0.05, swaps: n, scans: 360 + Int64(i * 6), game: true)) }
        r = m.reading(); check("game at \(Int(fps)) FPS stuck for 0.4 s is a freeze", (r?.freeze ?? 0) >= 0.3, r)
    }
    r = { var m = Meter(); for i in 0...16 { m.add(.init(t: Double(i) * 0.05, swaps: i == 0 ? 0 : 1, scans: Int64(i * 6), game: true)) }; return m.reading() }()
    check("a single frame of a loading game is not a freeze", r != nil && r?.freeze == nil, r)
    r = run(3, swap: 0, scan: 60, game: true).reading(); check("game on a static title screen is not a freeze", r?.freeze == nil, r)
    let stuck = run(1.2, swap: 1, scan: 1, moved: true)
    r = run(4, swap: 120, scan: 120, moved: true, from: stuck, t0: 1.25, f0: 10).reading(); check("freeze is over: green", r?.mood == .good && r?.freeze == nil, r)
    r = run(1, swap: 120, scan: 120, from: run(2, swap: 120, scan: 120, f0: 9999), t0: 2.05).reading(); check("counter reset", r?.fps == 120, r)
    r = { var m = run(2, swap: 118, scan: 120)
        for i in 1...10 { m.add(.init(t: 2 + Double(i) * 0.05, swaps: 236, scans: 240 + Int64(i * 6), game: true)) }; return m.reading() }()
    check("switching from an animation to a loading game is not a freeze", r != nil && r?.freeze == nil, r)
    r = { var m = Meter()
        for (t, scans, moved) in [(0, 100, true), (0.05, 100, true), (2, 100, false), (2.05, 100, true), (2.1, 106, true), (2.5, 154, true)] as [(Double, Int64, Bool)] {
            m.add(.init(t: t, swaps: 5, scans: scans, moved: moved)) }; return m.reading() }()
    check("cursor moves after a rest: the rest is not a freeze", r != nil && r?.freeze == nil, r)
    func time(_ p: Double, _ ma: Double, charging: Bool = true, model: String = "MacBookPro18,1") -> Double? {
        var c = ChargeTime(model: model); return c.update(percent: p, charging: charging, milliamps: ma, capacity: 7069)
    }
    func checkTime(_ name: String, _ m: Double?, _ ok: (Double?) -> Bool) {
        print(ok(m) ? "ok  " : "FAIL", name, m.map(L.timeTo80) ?? "nil"); if !ok(m) { failed += 1 }
    }
    checkTime("25% at full current: about 41 min", time(25, 7634)) { abs(($0 ?? 0) - 41) < 3 }
    checkTime("weak 2 A charger from 20%: about 2 h", time(20, 2000)) { abs(($0 ?? 0) - 127) < 5 }
    checkTime("already at 80%: hidden", time(80, 3000)) { $0 == nil }
    checkTime("not charging: hidden", time(50, 5000, charging: false)) { $0 == nil }
    checkTime("discharging: hidden", time(50, -1500)) { $0 == nil }
    checkTime("Mac model without a measured curve: hidden", time(25, 7634, model: "Mac99,9")) { $0 == nil }
    func checkText(_ got: String, _ want: String) { print(got == want ? "ok  " : "FAIL", "text", got); if got != want { failed += 1 } }
    L.russian = false
    checkText(L.freeze(0.42), "freeze 0.4 s"); checkText(L.timeTo80(34), "80%: 34 min"); checkText(L.timeTo80(125), "80%: 2 h 05")
    checkText(L.watts(67.6), "68 W"); checkText(Ping.text(nil), "no ping"); checkText(Ping.text(0.4), "<1 ms")
    L.russian = true
    checkText(L.freeze(0.42), "фриз 0,4 с"); checkText(L.timeTo80(34), "80%: 34 мин"); checkText(L.timeTo80(999), "80%: >10 ч")
    print(failed == 0 ? "All checks passed" : "\(failed) checks FAILED")
    exit(failed == 0 ? 0 : 1)
}

if CommandLine.arguments.contains("--selftest") { selftest() }
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
