import Cocoa
import Carbon

// The real Capture during secure input, with everything around it replaced. This posts keystrokes, clicks
// and movement, so it only runs on a Mac that nobody uses: CI.
final class Connection { var routing = Routing() }
final class Harness {
    var link: Connection? = Connection(), capture: Capture?, returningUntil: Double?
    let sideButtons = false
    var calls = [String]()
    func home(_ reason: String) { (link, calls) = (nil, calls + ["home"]) }
    func lost(_ reason: String) { calls.append("lost: " + reason) }
    func choose(_ n: Int) { calls.append("choose \(n)") }
    func side(_ event: CGEvent) -> Bool { false }
}
let app = Harness()

@main
struct CaptureCheck {
    static let source = CGEventSource(stateID: .hidSystemState)
    static let masks: [Int: UInt64] = [kVK_Command: 0x100008, kVK_RightCommand: 0x100010, kVK_Shift: 0x20002,
                                       kVK_Control: 0x40001, kVK_Option: 0x80020]
    static var failed = false, sent = [[Int]]()

    // Collects what the app would send to the Pi, and as often. Old movement is dropped.
    static func run(_ seconds: Double) {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if let event = NSApp.nextEvent(matching: .any, until: Date().addingTimeInterval(0.004), inMode: .default,
                                           dequeue: true) { NSApp.sendEvent(event) }
            guard let now = app.link?.routing.packet(0, 0, ProcessInfo.processInfo.systemUptime) else { continue }
            let bytes = now.dropFirst(6).map(Int.init)
            for i in stride(from: 0, to: bytes.count, by: 5) {
                let usage = bytes[i+1] * 256 + bytes[i+2], value = bytes[i+3] * 256 + bytes[i+4]
                sent.append([bytes[i], usage, value > 32767 ? value - 65536 : value])
            }
        }
    }

    static func post(_ event: CGEvent) {
        event.post(tap: .cghidEventTap)
        run(0.04)
    }

    // Down in this order, up in reverse.
    static func press(_ keys: Int...) {
        var flags: UInt64 = 0
        for (key, down) in keys.map({ ($0, true) }) + keys.reversed().map({ ($0, false) }) {
            if let mask = masks[key] { flags = down ? flags | mask : flags & ~mask }
            let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(key), keyDown: down)!
            event.flags = CGEventFlags(rawValue: flags)
            post(event)
        }
    }

    static func point(_ type: CGEventType, _ x: Double = 0, _ y: Double = 0) {
        let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: CGPoint(x: 5, y: 500),
                            mouseButton: .left)!
        event.setDoubleValueField(Pointer.rawX, value: x)
        event.setDoubleValueField(Pointer.rawY, value: y)
        post(event)
    }

    static func expect(_ title: String, _ want: [[Int]], calls: [String] = [], _ act: () -> Void) {
        (app.link, app.calls, sent) = (app.link ?? Connection(), [], [])
        act()
        run(0.1)
        let ok = sent == want && app.calls == calls && NSApp.isActive
        failed = failed || !ok
        print(ok ? "ok   " : "FAIL ", title, ok ? "" : "got \(sent) \(app.calls), want \(want) \(calls), in front \(NSApp.isActive)")
    }

    static func main() {
        setvbuf(stdout, nil, _IOLBF, 0)
        if CommandLine.arguments.last == "hold" { // Another program with a password field.
            EnableSecureEventInput()
            _ = readLine()
            DisableSecureEventInput()
            return
        }
        Pointer.origin = Int64(getpid())
        _ = NSApplication.shared.setActivationPolicy(.accessory)
        NSApp.finishLaunching()
        var stray = 0
        NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) {
            stray += 1
            app.capture?.typed($0)
            return nil
        }
        let other = Process(), pipe = Pipe()
        other.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        other.arguments = ["hold"]
        other.standardInput = pipe
        try! other.run()
        while !IsSecureEventInputEnabled() { run(0.05) }
        EnableSecureEventInput()
        NSApp.activate(ignoringOtherApps: true)
        DisableSecureEventInput()
        run(0.8)
        app.capture = Capture()
        guard app.capture!.start() else { print("cannot capture:", permission() ?? "no keyboard"); exit(1) }
        Timer.scheduledTimer(withTimeInterval: 0.004, repeats: true) { _ in app.capture?.look() }
        let quiet = PushSymbolicHotKeyMode(OptionBits(kHIHotKeyModeAllDisabled))
        run(0.1)
        print("keyboards:", app.capture!.letters.count, "hidden:", app.capture!.hidden, "in front:", NSApp.isActive)
        guard app.capture!.hidden, NSApp.isActive else { exit(1) }

        expect("a letter", [[7,4,1],[7,4,0]]) { press(kVK_ANSI_A) }
        expect("Shift and a letter", [[7,225,1],[7,5,1],[7,5,0],[7,225,0]]) { press(kVK_Shift, kVK_ANSI_B) }
        expect("Command Tab", [[7,227,1],[7,43,1],[7,43,0],[7,227,0]]) { press(kVK_Command, kVK_Tab) }
        expect("Command Space", [[7,231,1],[7,44,1],[7,44,0],[7,231,0]]) { press(kVK_RightCommand, kVK_Space) }
        expect("Control Right", [[7,224,1],[7,79,1],[7,79,0],[7,224,0]]) { press(kVK_Control, kVK_RightArrow) }
        expect("a lone Option", [[7,226,1],[7,226,0]]) { press(kVK_Option) }
        expect("Control Option 3", [], calls: ["choose 3"]) { press(kVK_Control, kVK_Option, kVK_ANSI_3) }
        expect("Control Option 1", [], calls: ["home"]) { press(kVK_Control, kVK_Option, kVK_ANSI_1) }
        expect("a click", [[9,1,1],[9,1,0]]) {
            point(.leftMouseDown)
            point(.leftMouseUp)
        }
        expect("movement to the right", [[1,48,7]]) { point(.mouseMoved, 7) }
        expect("movement up", [[1,49,-3]]) { point(.mouseMoved, 0, -3) }
        expect("a wheel", [[1,56,2]]) {
            let event = CGEvent(scrollWheelEvent2Source: source, units: .line, wheelCount: 1, wheel1: Pointer.natural ? -2 : 2,
                                wheel2: 0, wheel3: 0)!
            post(event)
        }
        expect("Caps Lock", [[7,57,1],[7,57,0]]) {
            post(CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_CapsLock), keyDown: true)!)
            if sent != [[7,57,1]] { sent.append([]) } // Not that short.
            run(0.2)
        }
        Pointer.origin = 0
        expect("a keystroke that software made", []) { press(kVK_ANSI_A) }
        Pointer.origin = Int64(getpid())

        expect("the end, with a key held down", [[7,22,1],[7,22,0]]) {
            post(CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_S), keyDown: true)!)
            try? pipe.fileHandleForWriting.close()
            other.waitUntilExit()
            run(0.3)
            post(CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_S), keyDown: false)!)
        }
        if app.capture!.hidden { print("FAIL  still hidden"); failed = true }
        stray = 0
        // These keystrokes have no keyboard behind them, so nothing may come out.
        expect("afterwards the tap keeps events", []) { press(kVK_Shift, kVK_ANSI_A) }
        if stray != 0 { print("FAIL  \(stray) events passed the tap"); failed = true }
        PopSymbolicHotKeyMode(quiet)
        app.capture!.stop()
        exit(failed ? 1 : 0)
    }
}
