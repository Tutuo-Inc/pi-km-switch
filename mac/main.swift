import Cocoa
import Carbon
import IOKit.hidsystem

private let chinese = Locale.preferredLanguages.first?.hasPrefix("zh-Hans") == true
private let translations = [
    " offline": " 未连接",
    " · Back on Mac": "，已回到本机",
    " · Returning locally": "，即将回到本机",
    "Allow KM Switch in Privacy & Security → Accessibility": "请在隐私与安全性 → 辅助功能中开启 KM Switch",
    "Allow KM Switch in Privacy & Security → Input Monitoring": "请在隐私与安全性 → 输入监控中开启 KM Switch",
    "Back on Mac": "已回到本机",
    "Bluetooth disconnected": "蓝牙已断开",
    "Cannot capture input": "无法接管键鼠",
    "Cannot connect to Pi": "无法连接树莓派",
    "Cannot read input": "键鼠读取失败",
    "Capture disabled": "系统已停用拦截",
    "Input queue full": "传输拥堵",
    "Input → ": "键鼠 → ",
    "KM Switch ready": "键鼠切换已就绪",
    "Local": "本机",
    "Mac locked or asleep": "本机已锁定或休眠",
    "No computer connected": "没有已连接的电脑",
    "Pi disconnected": "树莓派连接中断",
    "Pi selected this Mac": "树莓派切回本机",
    "Pi timed out": "树莓派连接超时",
    "Quit": "退出",
    "Screen locked": "屏幕已锁定",
    "Secure input enabled": "安全输入已开启",
    "Session changed": "用户已切换",
    "Shortcut already in use": "快捷键冲突",
    "Side buttons switch computers": "鼠标侧键切换电脑",
    "Sleeping": "电脑休眠",
    "Slot ": "位置 ",
    "Target changed": "目标已变化",
]
func ui(_ en: String) -> String { chinese ? translations[en] ?? en : en }

final class Switcher: NSObject, NSApplicationDelegate, NSMenuDelegate {
    var names = ["", ui("Local")] + (2...5).map { ui("Slot ") + String($0) }
    var returningUntil: Double?
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    var capture: Capture?, link: Link?, standby: Link?
    // If AppKit stops servicing the tap, let the OS reclaim it and launchd restart us.
    var watchdog: DispatchSourceTimer?
    var lastReturn = -1.0, checked = 0.0
    var slot = 1, last = 2
    var banner: NSPanel?, timer: Timer?
    var locked = false, inactive = false, asleep = false
    // Optional: back and forward on a mouse walk through the computers.
    var sideButtons = UserDefaults.standard.bool(forKey: "sideButtons")
    var sideTap: CFMachPort?
    var sidePressed = Set<Int64>()
    var steps = 0

    func applicationDidFinishLaunching(_ notification: Notification) {
        let menu = NSMenu()
        for n in 1...5 {
            let m = menu.addItem(withTitle: "\(n)  \(names[n])", action: #selector(selectSlot), keyEquivalent: "")
            m.target = self
            m.tag = n
        }
        menu.addItem(.separator())
        let side = menu.addItem(withTitle: ui("Side buttons switch computers"), action: #selector(toggleSide), keyEquivalent: "")
        side.target = self
        side.state = sideButtons ? .on : .off
        menu.addItem(withTitle: ui("Quit"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.delegate = self
        item.menu = menu
        item.button?.title = names[1]

        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _,event,_ in
            var id = EventHotKeyID()
            if GetEventParameter(event, UInt32(kEventParamDirectObject), UInt32(typeEventHotKeyID),
                                 nil, MemoryLayout.size(ofValue: id), nil, &id) == noErr, id.signature == 0x4b4d5357 {
                if Int(id.id) != 0 || ProcessInfo.processInfo.systemUptime - app.lastReturn > 0.25 {
                    app.choose(Int(id.id))
                }
            }
            return noErr
        }, 1, &spec, nil, nil)
        for (n, shortcut) in Routing.shortcuts.enumerated() {
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: 0x4b4d5357, id: UInt32(n))
            if RegisterEventHotKey(UInt32(shortcut.0), UInt32(controlKey | optionKey), id,
                                   GetApplicationEventTarget(), 0, &ref) != noErr { show(ui("Shortcut already in use")) }
        }
        let workspace = NSWorkspace.shared.notificationCenter
        for (name, change) in [(NSWorkspace.willSleepNotification, { self.asleep = true; self.home(ui("Sleeping")) }),
            (NSWorkspace.didWakeNotification, { self.asleep = false }),
            (NSWorkspace.sessionDidResignActiveNotification, { self.inactive = true; self.home(ui("Session changed")) }),
            (NSWorkspace.sessionDidBecomeActiveNotification, { self.inactive = false })] {
            workspace.addObserver(forName: name, object: nil, queue: .main) { _ in change() }
        }
        for state in [true, false] {
            let name = Notification.Name("com.apple.screenIs" + (state ? "Locked" : "Unlocked"))
            DistributedNotificationCenter.default().addObserver(forName: name, object: nil, queue: .main) { _ in
                self.locked = state
                if state { self.home(ui("Screen locked")) }
            }
        }
        prepare()
        watchSide()
        Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { _ in
            self.prepare()
            self.watchSide()
        }
        // Accessibility covers listening too. Ask for Input Monitoring only if it turns out not to.
        let trusted = AXIsProcessTrusted()
        if !trusted {
            _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary)
        } else if permission() != nil {
            _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
        }
        guard let reason = permission() else { show(ui("KM Switch ready")); return }
        show(reason)
        item.button?.toolTip = reason
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { timer in
            let missing = permission()
            self.item.button?.toolTip = missing
            if missing == nil {
                timer.invalidate()
                self.watchSide()
                self.show(ui("KM Switch ready"))
            } else if !trusted && AXIsProcessTrusted() {
                exit(75) // This process may keep its old answer; launchd starts a fresh one.
            }
        }
    }

    // SSH takes up to a second to connect. Keep an idle link ready so a switch takes effect at once.
    // Its far end waits for the first byte before it talks to the daemon.
    func prepare() {
        guard link == nil, !asleep, standby?.alive != true, attached else { return }
        standby = Link()
        refreshNames()
    }

    // Without its cable the Pi is not there. Do not ask for it on whatever network this Mac is on.
    var attached: Bool {
        let match = IOServiceMatching("IOUSBHostDevice") as NSMutableDictionary
        match["idVendor"] = gadget.vendor
        match["idProduct"] = gadget.product
        let pi = IOServiceGetMatchingService(kIOMainPortDefault, match)
        defer { IOObjectRelease(pi) }
        return pi != 0
    }

    func menuWillOpen(_ menu: NSMenu) { if attached { refreshNames() } }

    func refreshNames() {
        DispatchQueue.global().async {
            let task = Process(), pipe = Pipe()
            task.executableURL = URL(fileURLWithPath: Link.ssh)
            task.arguments = ["kmctl status"]
            task.standardOutput = pipe
            task.standardError = FileHandle.nullDevice
            do { try task.run() } catch { return }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            struct State: Decodable { let hosts: [String: [String]] }
            guard let state = try? JSONDecoder().decode(State.self, from: data) else { return }
            DispatchQueue.main.async {
                for n in 2...5 {
                    let label = state.hosts[String(n)]?.last ?? ""
                    self.names[n] = label.isEmpty ? ui("Slot ") + String(n) : label
                    self.item.menu?.item(withTag: n)?.title = "\(n)  \(self.names[n])"
                }
                if state.hosts[String(self.last)] == nil {
                    self.last = state.hosts.keys.compactMap { Int($0) }.min() ?? 2
                }
            }
        }
    }

    func show(_ text: String) {
        banner?.orderOut(nil)
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 19, weight: .medium)
        label.sizeToFit()
        label.frame.origin = NSPoint(x: 25, y: 20)
        let p = NSPanel(contentRect: label.frame.insetBy(dx: -25, dy: -20), styleMask: [.borderless,.nonactivatingPanel],
                        backing: .buffered, defer: false)
        p.contentView?.addSubview(label)
        // Above everything else, and higher up than where alerts open.
        p.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.maximumWindow)))
        p.ignoresMouseEvents = true
        p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary]
        if let area = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame {
            p.setFrameOrigin(NSPoint(x: area.midX - p.frame.width / 2,
                                     y: area.maxY - area.height * 0.1 - p.frame.height))
        }
        p.orderFrontRegardless()
        banner = p
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { p.orderOut(nil) }
    }

    func lost(_ reason: String) {
        guard capture != nil else { home(reason); return }
        guard returningUntil == nil else { return } // Never push the way back further out.
        returningUntil = ProcessInfo.processInfo.systemUptime + 0.8
        watchdog?.schedule(deadline: .now() + 1)
        show(reason + ui(" · Returning locally"))
    }

    func home(_ reason: String) {
        guard link != nil else { return }
        returningUntil = nil
        lastReturn = ProcessInfo.processInfo.systemUptime
        timer?.invalidate()
        let old = capture, stream = link
        capture = nil
        link = nil
        old?.stop()
        watchdog?.cancel()
        watchdog = nil
        stream?.close()
        prepare()
        slot = 1
        item.button?.title = names[1]
        show(reason.isEmpty ? ui("Back on Mac") : reason + ui(" · Back on Mac"))
    }

    @objc func selectSlot(_ sender: NSMenuItem) { choose(sender.tag) }

    @objc func toggleSide(_ sender: NSMenuItem) {
        sideButtons.toggle()
        sender.state = sideButtons ? .on : .off
        UserDefaults.standard.set(sideButtons, forKey: "sideButtons")
        watchSide()
    }

    // At rest this tap sees middle and side clicks, nothing else. While forwarding, Capture's tap goes first.
    func watchSide() {
        if let sideTap {
            if sideButtons {
                CGEvent.tapEnable(tap: sideTap, enable: true)
                if CGEvent.tapIsEnabled(tap: sideTap) { return }
            }
            CFMachPortInvalidate(sideTap)
        }
        sideTap = nil
        guard sideButtons, let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
            options: .defaultTap, eventsOfInterest: [CGEventType.otherMouseDown, .otherMouseUp].reduce(0) { $0 | 1 << $1.rawValue },
            callback: { _,type,event,_ in
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput { app.watchSide() }
                else if app.side(event) { return nil }
                return Unmanaged.passUnretained(event)
            }, userInfo: nil) else { return }
        sideTap = tap
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
    }

    // True keeps the click from every other program. Without the Pi the buttons keep their usual job.
    func side(_ event: CGEvent) -> Bool {
        guard let d = Pointer.side(event) else { return false }
        let button = event.getIntegerValueField(.mouseEventButtonNumber)
        if d == 0 { // A release goes where its press went.
            guard sidePressed.remove(button) != nil else { return false }
            capture?.localButtons.remove(button)
            return true
        }
        guard sideButtons, link != nil || attached else { return false }
        sidePressed.insert(button)
        // On the way back to this Mac a press does nothing.
        if returningUntil == nil { DispatchQueue.main.async { self.step(d) } }
        return true
    }

    var unsafeReason: String? {
        if locked || inactive || asleep { return ui("Mac locked or asleep") }
        if IsSecureEventInputEnabled() { return ui("Secure input enabled") }
        return nil
    }

    func choose(_ requested: Int) {
        if returningUntil != nil { home(""); return }
        let n = requested == 0 ? (link == nil ? last : 1) : requested
        if n == 1 { home(""); return }
        guard let l = open() else { return }
        steps = 0
        l.target = n
    }

    func step(_ d: Int) {
        guard returningUntil == nil else { return }
        let fresh = link == nil
        guard let l = open() else { return }
        if fresh { (l.target, steps) = (1, 0) }
        // The first status tells which computers are connected. Until then count.
        guard let s = l.status else { steps += d; return }
        choose(s.walk(from: l.target != 0 ? l.target : l.switching != 0 ? l.switching : slot, d))
    }

    func open() -> Link? {
        if let reason = unsafeReason ?? permission() {
            if link != nil { home(reason) } else { show(reason) }
            return nil
        }
        if link == nil {
            let plugged = attached
            if !plugged { standby?.close() } // It outlives the cable by some seconds.
            link = !plugged ? nil : standby?.alive == true ? standby : Link()
            standby = nil
            guard link != nil else { show(ui("Cannot connect to Pi")); return nil }
            let t = Timer(timeInterval: 0.004, repeats: true) { _ in self.tick() }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }
        return link
    }

    func tick() {
        guard let l = link else { return }
        if let reason = unsafeReason { home(reason); return }
        let now = ProcessInfo.processInfo.systemUptime
        if let until = returningUntil {
            if now >= until { home("") }
            return
        }
        watchdog?.schedule(deadline: .now() + 2)
        if now - checked > 0.25 {
            checked = now
            capture?.checkSurface()
            if let reason = permission() { home(reason); return }
        }
        if let c = capture, !c.holding() { home(ui("Capture disabled")); return }
        do {
            guard let s = try l.poll(now) else { return }
            let first = l.generation == nil
            if l.generation != s.generation { l.routing.switched() }
            l.generation = s.generation
            if first {
                l.target = s.walk(from: l.target, steps)
                steps = 0
                if l.target == 1 { home(s.mask == 0 ? ui("No computer connected") : "") }
                else if !s.connected(l.target) { home(names[l.target] + ui(" offline")) }
                return
            }
            if s.refused != 0 { lost(names[s.refused] + ui(" offline")); return }
            if s.slot == 1 {
                if slot > 1 && !s.connected(slot) { lost(ui("Bluetooth disconnected")) }
                else { home(ui("Pi selected this Mac")) }
                return
            }
            if !s.connected(s.slot) { lost(ui("Bluetooth disconnected")); return }
            guard s.expected(current: slot, switching: l.switching) else {
                lost(ui("Target changed"))
                return
            }
            if capture == nil {
                let guardTimer = DispatchSource.makeTimerSource(queue: .global())
                guardTimer.setEventHandler { _exit(70) }
                guardTimer.schedule(deadline: .now() + 2)
                guardTimer.resume()
                watchdog = guardTimer
                capture = Capture()
                guard capture?.start() == true else { home(permission() ?? ui("Cannot capture input")); return }
            }
            if slot != s.slot {
                slot = s.slot
                last = slot
                item.button?.title = names[slot]
                show(ui("Input → ") + names[slot])
            }
        } catch Link.Failure.timeout { lost(ui("Pi timed out")) }
        catch { lost(ui("Pi disconnected")) }
    }

    func applicationWillTerminate(_ notification: Notification) { home(""); standby?.close() }
}

var noCore = rlimit(rlim_cur: 0, rlim_max: 0)
if setrlimit(RLIMIT_CORE, &noCore) != 0 { exit(1) }
signal(SIGPIPE, SIG_IGN)
let application = NSApplication.shared
let app = Switcher()
application.delegate = app
application.run()
