import Cocoa
import Carbon
import IOKit.hidsystem

final class Switcher: NSObject, NSApplicationDelegate, NSMenuDelegate {
    lazy var pi = Pi { [unowned self] in attached }
    lazy var settings = Settings(pi: pi, side: sideButtons) { [unowned self] in useSide($0) }
    var welcomed = false
    var names = ["", ui("Local")] + (2...5).map { ui("Slot ") + String($0) }
    var returningUntil: Double?
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    var capture: Capture?, link: Link?, standby: Link?
    // If AppKit stops servicing the tap, let the OS reclaim it and launchd restart us.
    var watchdog: DispatchSourceTimer?
    var lastReturn = -1.0, checked = 0.0
    var slot = 1
    var banner: NSPanel?, timer: Timer?
    var locked = false, inactive = false, asleep = false
    // Optional: back and forward on a mouse walk through the computers.
    var sideButtons = UserDefaults.standard.bool(forKey: "sideButtons")
    var sideTap: CFMachPort?
    var sidePressed = Set<Int64>()
    var steps = 0
    // What to put back on return: the program that was in front and its input source.
    var before: NSRunningApplication?, source: TISInputSource?
    var stray = Stray(), visitor: String?, quiet: UnsafeMutableRawPointer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let menu = NSMenu()
        for n in 1...5 {
            let m = menu.addItem(withTitle: "\(n)  \(names[n])", action: #selector(selectSlot), keyEquivalent: "")
            m.target = self
            m.tag = n
        }
        menu.addItem(withTitle: "", action: nil, keyEquivalent: "").tag = 6 // What is wrong with the Pi.
        menu.addItem(.separator())
        menu.addItem(withTitle: ui("Settings…"), action: #selector(openSettings), keyEquivalent: ",").target = self
        menu.addItem(withTitle: ui("Quit"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.delegate = self
        item.menu = menu
        item.button?.title = names[1]
        NSApp.mainMenu = mainMenu { [unowned self] in openSettings() }
        pi.changed = { [unowned self] in refreshed() }
        refreshed()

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
        // Under secure input keystrokes pass by the tap and end up in the front program, here.
        NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [unowned self] in
            guard link != nil else { return $0 }
            capture?.typed($0)
            return nil
        }
        let workspace = NSWorkspace.shared.notificationCenter
        for (name, change) in [(NSWorkspace.willSleepNotification, { self.asleep = true; self.home(ui("Sleeping")) }),
            (NSWorkspace.didWakeNotification, { self.asleep = false }),
            (NSWorkspace.sessionDidResignActiveNotification, { self.inactive = true; self.home(ui("Session changed")) }),
            (NSWorkspace.sessionDidBecomeActiveNotification, { self.inactive = false })] {
            workspace.addObserver(forName: name, object: nil, queue: .main) { _ in change() }
        }
        // Asking for the front program during a short visit still gives us.
        workspace.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) {
            let app = $0.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            if app != .current { self.visitor = app?.localizedName }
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
            self.pi.catchUp()
            self.welcome()
        }
        // Accessibility covers listening too. Ask for Input Monitoring only if it turns out not to.
        let trusted = AXIsProcessTrusted()
        if !trusted {
            _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary)
        } else if permission() != nil {
            _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
        }
        guard let reason = permission() else { show(ui("KM Switch ready")); welcome(); return }
        show(reason)
        item.button?.toolTip = reason
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { timer in
            let missing = permission()
            self.item.button?.toolTip = missing
            if missing == nil {
                timer.invalidate()
                self.watchSide()
                self.show(ui("KM Switch ready"))
                self.welcome()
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
        pi.poll()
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

    func menuWillOpen(_ menu: NSMenu) { pi.poll() }

    @objc func openSettings() { settings.show() }

    // Nothing paired yet: show where that is done. Once, and not on top of a permission question.
    func welcome() {
        guard !welcomed, pi.reply != nil, link == nil, !IsSecureEventInputEnabled(),
              (unsafeReason ?? permission()) == nil else { return }
        welcomed = true
        if pi.computers.isEmpty { settings.show() }
    }

    func refreshed() {
        let live = pi.problem == nil || pi.problem == .outdated
        for n in 2...5 {
            let c = pi.computer(n), m = item.menu?.item(withTag: n)
            names[n] = c?.name ?? ui("Slot ") + String(n)
            let state = switch c?.state {
            case .connected: "Connected"
            case .broken: "Needs pairing again"
            default: "Offline"
            }
            m?.title = "\(n)  \(names[n])" + (live ? "  ·  " + ui(state) : "")
            m?.isHidden = c == nil
        }
        let line = item.menu?.item(withTag: 6)
        line?.isHidden = pi.problem == nil
        line?.title = switch pi.problem {
        case .unplugged: ui("The Pi is not connected")
        case .silent: ui("The Pi does not answer")
        case .starting: ui("Bluetooth is starting")
        case .outdated: ui("The Pi needs an update")
        case nil: ""
        }
        if slot > 1 { item.button?.title = names[slot] }
        settings.update()
        welcome()
    }

    // The link only says that a computer is not there. Ask whether it wants pairing again.
    func away(_ n: Int) -> String {
        let broken = { [unowned self] in pi.computer(n)?.state == .broken }
        let text = { [unowned self] in names[n] + ui(broken() ? " needs pairing again" : " offline") }
        if !broken() {
            pi.refresh { [unowned self] in
                // Leave the warning alone until input is back on this Mac.
                DispatchQueue.main.asyncAfter(deadline: .now() + (link == nil ? 0 : 1)) { [unowned self] in
                    if broken() && link == nil { show(text()) }
                }
            }
        }
        return text()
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
        p.canHide = false
        p.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary]
        if let area = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame {
            p.setFrameOrigin(NSPoint(x: area.midX - p.frame.width / 2,
                                     y: area.maxY - area.height * 0.1 - p.frame.height))
        }
        p.orderFrontRegardless()
        banner = p
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { p.orderOut(nil) }
    }

    // While input is elsewhere KM Switch is the front program. A password field here then loses the focus,
    // and secure input that another program turns on meanwhile does not hide the keyboards from us.
    // macOS keeps a program that takes a password in front, unless the user asks for another one or the
    // other one takes passwords too. The user did ask for input to be elsewhere, but macOS cannot tell.
    func leave() {
        let secure = IsSecureEventInputEnabled()
        if capture == nil { // On the way out. Later calls only pass over what came to the front meanwhile.
            visitor = nil
            if let front = NSWorkspace.shared.frontmostApplication, front != .current {
                before = front
                // In a password field macOS picks a source of its own for the time being. Leave that alone.
                source = secure ? nil : TISCopyCurrentKeyboardInputSource()?.takeRetainedValue()
            } else if NSApp.keyWindow != nil { before = nil } // Our own settings.
            // Else a quick second trip: the last program is still on its way back to the front.
        }
        guard !NSApp.isActive else { return }
        if secure { EnableSecureEventInput() }
        NSApp.activate(ignoringOtherApps: true)
        if secure { DisableSecureEventInput() }
    }

    func comeBack() {
        let front = NSWorkspace.shared.frontmostApplication
        // Leave alone what came to the front meanwhile. After a quick return the old one is still listed.
        guard let old = before, front == nil || front == old || front == .current else { return }
        if let source { TISSelectInputSource(source) }
        if #available(macOS 14, *) { NSApp.yieldActivation(to: old) }
        if old.isTerminated || !old.activate(options: []) { NSApp.hide(nil) } // macOS picks the next one.
    }

    // Under secure input macOS acts on its own shortcuts before the front program sees them, and the tap
    // cannot stop that. The front program may turn them off, with every other program's.
    func hush(_ on: Bool) {
        if on, quiet == nil { quiet = PushSymbolicHotKeyMode(OptionBits(kHIHotKeyModeAllDisabled)) }
        if !on, let token = quiet {
            PopSymbolicHotKeyMode(token)
            quiet = nil
        }
    }

    // Under secure input keystrokes pass by the tap and go to the front program. When that is another one,
    // take its place. True if that does not last.
    func strays(_ now: Double) -> Bool {
        let other = capture != nil && IsSecureEventInputEnabled() && !NSApp.isActive
        if stray.update(now, other) {
            if other {
                link?.routing.gone(1, now) // Releases go there, too.
                leave()
            } else { capture?.adopt() }
        }
        return stray.total > 0.3
    }

    func lost(_ reason: String) {
        guard capture != nil else { home(reason); return }
        guard returningUntil == nil else { return } // Never push the way back further out.
        returningUntil = ProcessInfo.processInfo.systemUptime + 0.8
        link?.close() // The other computer lets go of every key at once.
        watchdog?.schedule(deadline: .now() + 1)
        show(reason + ui(" · Returning locally"))
    }

    func home(_ reason: String) {
        guard link != nil else { return }
        returningUntil = nil
        lastReturn = ProcessInfo.processInfo.systemUptime
        timer?.invalidate()
        let old = capture, stream = link
        (capture, link, stray) = (nil, nil, Stray())
        old?.stop()
        hush(false)
        comeBack()
        watchdog?.cancel()
        watchdog = nil
        stream?.close()
        prepare()
        slot = 1
        item.button?.title = names[1]
        show(reason.isEmpty ? ui("Back on Mac") : reason + ui(" · Back on Mac"))
    }

    @objc func selectSlot(_ sender: NSMenuItem) { choose(sender.tag) }

    func useSide(_ on: Bool) {
        sideButtons = on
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
        locked || inactive || asleep ? ui("Mac locked or asleep") : nil
    }

    func choose(_ requested: Int) {
        if returningUntil != nil { home(""); return }
        // Zero is Tab: back to this Mac, or to the computer used last.
        guard let n = requested != 0 ? requested : link != nil ? 1 : pi.back else {
            show(ui("Hold Control + Option and press the number. 1 is this Mac."))
            return
        }
        if n == 1 { home(""); return }
        guard let l = open() else { return }
        steps = 0
        l.target = n
    }

    func step(_ d: Int) {
        guard returningUntil == nil else { return }
        let fresh = link == nil
        // Not open() for a link we have: the way back to this Mac must not be blocked.
        guard let l = link ?? open() else { return }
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
        // A number may mean another computer than the one the menu names.
        if pi.unsure { pi.poll(); show(ui("Settings are being applied")); return nil }
        if link == nil {
            let plugged = attached
            if !plugged { standby?.close() } // It outlives the cable by some seconds.
            link = !plugged ? nil : standby?.alive == true ? standby : Link()
            standby = nil
            guard link != nil else { show(ui("Cannot connect to Pi")); return nil }
            leave()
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
        hush(capture != nil && NSApp.isActive) // Our own shortcuts still work until then.
        capture?.look()
        let strays = self.strays(now)
        if let until = returningUntil {
            if strays || now >= until { home("") }
            return
        }
        watchdog?.schedule(deadline: .now() + 2)
        if strays { home(String(format: ui("“%@” is asking for a password"), visitor ?? "macOS")); return }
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
                // The link was opened before a number changed.
                if pi.unsure { home(ui("Settings are being applied")); return }
                l.target = s.walk(from: l.target, steps)
                steps = 0
                if l.target == 1 { home(s.mask == 0 ? ui("No computer connected") : "") }
                else if !s.connected(l.target) { home(away(l.target)) }
                return
            }
            if s.refused != 0 { lost(away(s.refused)); return }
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
                pi.used(slot)
                item.button?.title = names[slot]
                show(ui("Input → ") + names[slot])
            }
        } catch Link.Failure.timeout { lost(ui("Pi timed out")) }
        catch { lost(ui("Pi disconnected")) }
    }

    func applicationWillTerminate(_ notification: Notification) { 
        home("")
        standby?.close()
        sideButtons = false
        watchSide() // No click may wait for the Pi.
        pi.finish()
    }
}

var noCore = rlimit(rlim_cur: 0, rlim_max: 0)
if setrlimit(RLIMIT_CORE, &noCore) != 0 { exit(1) }
signal(SIGPIPE, SIG_IGN)
let application = NSApplication.shared
let app = Switcher()
application.delegate = app
application.run()
