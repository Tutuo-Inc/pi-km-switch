import Cocoa

// Builds the real settings window with a fake `km` and draws every state into PNG files.
// Nothing appears on the screen and nothing takes the focus.

private let fake = Bundle.main.bundlePath + "/Contents/Resources/"
private var out = "", plugged = true

private func write(_ name: String, _ text: String) {
    try! text.write(toFile: fake + name, atomically: true, encoding: .utf8)
}
private func log() -> [String] {
    let text = (try? String(contentsOfFile: fake + "log", encoding: .utf8)) ?? ""
    try? FileManager.default.removeItem(atPath: fake + "log")
    return text.split(separator: "\n").map(String.init)
}
private func check(_ ok: Bool, _ what: String, line: Int = #line) {
    if !ok { print("line \(line): \(what)"); exit(1) }
}
// A sheet asks the Pi where things stand before it asks for anything.
private func asked(_ pi: Pi, line: Int = #line) {
    wait("the command", line: line) { pi.pending == 0 && FileManager.default.fileExists(atPath: fake + "log") }
}
private func wait(_ what: String, line: Int = #line, _ until: () -> Bool) {
    let end = Date() + 10
    while !until() {
        check(Date() < end, "waited for " + what, line: line)
        RunLoop.main.run(mode: .default, before: Date() + 0.01)
    }
}
private func all<T: NSView>(_ type: T.Type, _ window: NSWindow) -> [T] {
    func walk(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(walk) }
    return walk(window.contentView!).compactMap { $0 as? T }
}
private func click(_ title: String, _ window: NSWindow, line: Int = #line) {
    let button = all(Button.self, window).first { $0.title == ui(title) }
    check(button?.isEnabled == true, "no button " + title, line: line)
    button!.performClick(nil)
}
private func draw(_ name: String, _ window: NSWindow) {
    let look = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua ? "light" : "dark"
    // A sheet has no title bar.
    let sheet = !window.styleMask.contains(.closable)
    let view = sheet ? window.contentView! : window.contentView!.superview!
    view.layoutSubtreeIfNeeded()
    let size = view.bounds.size
    let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    image.size = size
    if sheet {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
        NSColor.windowBackgroundColor.setFill()
        view.bounds.fill()
        NSGraphicsContext.restoreGraphicsState()
    }
    view.cacheDisplay(in: view.bounds, to: image)
    // Nothing may be cut or hang out of the view around it.
    for label in all(NSTextField.self, window) where !label.isHiddenOrHasHiddenAncestor && !label.stringValue.isEmpty {
        let need = label.cell!.cellSize(forBounds: NSRect(x: 0, y: 0, width: label.bounds.width, height: 1000))
        check(label.isEditable || label.bounds.width + 1 >= label.intrinsicContentSize.width || label.preferredMaxLayoutWidth > 0,
              "\(name): cut \"\(label.stringValue)\"")
        check(label.isEditable || need.height <= label.bounds.height + 1 && need.width <= label.bounds.width + 1,
              "\(name): clipped \"\(label.stringValue)\" \(need) in \(label.bounds.size)")
    }
    for view in all(NSView.self, window) where !(view is NSText) && !view.isHiddenOrHasHiddenAncestor {
        guard let parent = view.superview, parent is NSStackView || parent is NSBox || parent is NSGridView else { continue }
        let frame = view.alignmentRect(forFrame: view.frame) // Up to macOS 15 the frame of a button includes its shadow.
        check(parent.bounds.insetBy(dx: -3, dy: -3).contains(frame), "\(name): \(type(of: view)) \(frame) leaves \(parent.bounds)")
    }
    let path = "\(out)/\(name)-\(chinese ? "zh" : "en")-\(look).png"
    try! image.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
}

struct Desk {
    var hosts = [Int: (String, String, String)](), connected = [Int](), repair = [Int]()
    var bluez = true, old = false, pairing: Int?, seconds: Int?, asking = false, failed = false, paired: Int?
    var json: String {
        var all: [String: Any] = ["bluez": bluez, "address": "02:00:00:00:00:01", "inputs": 0, "active": 1, "unassigned": [],
            "hosts": Dictionary(uniqueKeysWithValues: hosts.map { (String($0), [$1.0, $1.1]) }),
            "connected": connected, "pairing": pairing as Any? ?? NSNull(), "passkey_requested": asking]
        if !old {
            all["types"] = Dictionary(uniqueKeysWithValues: hosts.map { (String($0), $1.2) })
            all["repair"] = repair
            all["seconds"] = seconds as Any? ?? NSNull()
            all["failed"] = failed
            all["paired"] = paired as Any? ?? NSNull()
        }
        return String(decoding: try! JSONSerialization.data(withJSONObject: all, options: .sortedKeys), as: UTF8.self)
    }
}

@main struct SettingsCheck {
    static func main() {
        guard CommandLine.arguments.count == 2 else { print("Usage: SettingsCheck DIRECTORY"); exit(2) }
        signal(SIGPIPE, SIG_IGN)
        out = CommandLine.arguments[1]
        NSApplication.shared.setActivationPolicy(.prohibited)
        NSApp.finishLaunching()
        // Draw as the active window without being it.
        for name in ["hasKeyAppearance", "_hasActiveAppearance", "_hasActiveControls"] {
            guard let method = class_getInstanceMethod(NSWindow.self, NSSelectorFromString(name)) else { continue }
            method_setImplementation(method, imp_implementationWithBlock({ _ in true } as @convention(block) (AnyObject) -> Bool))
        }
        for zh in [false, true] {
            chinese = zh
            for look in [NSAppearance.Name.aqua, .darkAqua] {
                NSApp.appearance = NSAppearance(named: look)
                NSApp.effectiveAppearance.performAsCurrentDrawingAppearance { tour() }
            }
        }
        chinese = false
        orders()
        rules()
        Bench.scenarios()
        check(!NSApp.windows.contains { $0.isVisible }, "a window appeared")
    }

    static func desk() -> Desk {
        Desk(hosts: [2: ("02:00:00:00:00:0A", chinese ? "设计用 Mac" : "Design Mac", "mac"),
                     3: ("02:00:00:00:00:0B", chinese ? "笔记本" : "Laptop", "mac"),
                     4: ("02:00:00:00:00:0C", chinese ? "办公室 PC" : "Office PC", "pc")],
             connected: [2], repair: [4])
    }

    static func tour() {
        plugged = true
        _ = log()
        let pi = Pi { plugged }
        let settings = Settings(pi: pi, side: true) { _ in }
        pi.changed = { settings.update() }
        let main = settings.window
        func see(_ d: Desk) {
            write("status", d.json)
            var done = false
            pi.refresh { done = true }
            wait("status") { done }
        }
        draw("connecting", main)
        plugged = false
        see(Desk())
        draw("no-pi", main)
        plugged = true
        write("status", "")
        var done = false
        pi.refresh { done = true }
        wait("silence") { done }
        check(pi.problem == .silent, "silent")
        draw("silent", main)
        see(Desk(bluez: false))
        draw("starting", main)
        var d = desk()
        d.old = true
        see(d)
        check(!all(Button.self, main).contains { $0.isEnabled } && !all(NSPopUpButton.self, main).contains { $0.isEnabled }, "old Pi")
        draw("outdated", main)
        see(Desk())
        draw("empty", main)
        d = desk()
        see(d)
        draw("three", main)
        d.hosts[5] = ("02:00:00:00:00:0D", chinese ? "客厅里放电影的那台电脑" : "Living room media computer", "pc")
        see(d)
        check(all(Button.self, main).first { $0.title == ui("Add Computer…") }?.isEnabled == false, "limit")
        draw("four", main)

        // Closing the sheet ends pairing mode, and opening it again starts over.
        d = desk()
        see(d)
        click("Add Computer…", main)
        let sheet = settings.pairing!.window
        draw("add-form", sheet)
        check(all(Button.self, sheet).last?.isEnabled == false, "name needed")
        type(chinese ? "测试机" : " Test\u{7} Mac", settings)
        draw("add-form-filled", sheet)
        d.pairing = 5
        write("next", d.json)
        click("Continue", sheet)
        draw("preparing", sheet)
        asked(pi)
        check(settings.pairing!.step == .preparing, "opening")
        d.seconds = 112
        see(d)
        check(settings.pairing!.step == .waiting(hint: false), "waiting")
        draw("waiting-mac", sheet)
        check(log() == ["pair 5 mac " + (chinese ? "测试机" : "Test Mac")], "pair command")
        (d.pairing, d.seconds) = (nil, nil)
        write("next", d.json)
        click("Cancel", sheet)
        check(settings.pairing == nil, "closed")
        wait("cancel") { pi.pending == 0 }
        check(log() == ["cancel"], "cancel command")
        click("Add Computer…", main)
        type(chinese ? "测试机" : "Test PC", settings)
        pair(settings, pi, d, see)
        rest(settings, pi, see)
    }

    static func type(_ text: String, _ settings: Settings) {
        let field = all(NSTextField.self, settings.pairing!.window).first { $0.isEditable }!
        field.stringValue = text
        settings.pairing!.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
    }

    static func pair(_ settings: Settings, _ pi: Pi, _ start: Desk, _ see: (Desk) -> Void) {
        var d = start
        let sheet = settings.pairing!.window
        let kind = all(NSSegmentedControl.self, sheet)[0]
        kind.selectedSegment = 1
        _ = kind.sendAction(kind.action, to: kind.target)
        (d.pairing, d.seconds) = (5, 112)
        write("next", d.json)
        click("Continue", sheet)
        wait("window") { settings.pairing!.step == .waiting(hint: false) }
        draw("waiting-pc", sheet)
        d.asking = true
        see(d)
        check(settings.pairing!.step == .digits, "digits")
        draw("digits", sheet)
        type("12 34x", settings)
        check(all(Button.self, sheet).last?.isEnabled == false, "four digits")
        see(d) // The next status leaves the field alone.
        type("1234567", settings)
        check(all(NSTextField.self, sheet).first { $0.isEditable }!.stringValue == "123456", "six digits")
        draw("digits-filled", sheet)
        d.asking = false
        write("next", d.json)
        _ = log()
        click("Pair", sheet)
        wait("passkey") { pi.pending == 0 }
        check(log() == ["passkey 123456"] && settings.pairing!.step == .checking, "passkey command")
        draw("checking", sheet)
        d.failed = true
        see(d)
        check(settings.pairing!.step == .waiting(hint: true), "wrong digits")
        draw("wrong-digits", sheet)
        // The other computer cancels, then the digits come too late.
        (d.asking, d.failed) = (true, false)
        see(d)
        (d.asking, d.failed) = (false, true)
        see(d)
        check(settings.pairing!.step == .waiting(hint: true), "cancelled there")
        (d.asking, d.failed) = (true, false)
        see(d)
        type("654321", settings)
        (d.asking, d.failed) = (false, true)
        write("status", d.json)
        write("answer", "error: check command, slot and pairing state\n")
        click("Pair", sheet)
        wait("late digits") { settings.pairing!.step == .waiting(hint: true) }
        // Nobody comes in time. Try again, and it works.
        (d.pairing, d.seconds) = (nil, nil)
        see(d)
        check({ if case .failed = settings.pairing!.step { true } else { false } }(), "timeout")
        draw("failed", sheet)
        _ = log()
        (d.pairing, d.seconds, d.asking, d.failed) = (5, 120, true, false)
        write("next", d.json)
        click("Try Again", sheet)
        wait("second try") { settings.pairing!.step == .digits }
        check(log().map { $0.prefix(6) } == ["pair 5"], "one command")
        type("000000", settings)
        (d.pairing, d.seconds, d.asking, d.paired) = (nil, nil, false, 5)
        d.hosts[5] = ("02:00:00:00:00:0D", chinese ? "测试机" : "Test PC", "pc")
        write("next", d.json)
        click("Pair", sheet)
        wait("success") { settings.pairing!.step == .done }
        draw("done", sheet)
        _ = log()
        let done = all(Button.self, sheet).first { $0.title == ui("Done") }!
        done.performClick(nil)
        done.performClick(nil) // A second click while the sheet leaves.
        sheet.performClose(nil)
        check(settings.pairing == nil && pi.pending == 0 && log().isEmpty, "nothing left to cancel")
    }

    static func rest(_ settings: Settings, _ pi: Pi, _ see: (Desk) -> Void) {
        // Pair again in one step, then lose the Pi.
        var d = desk()
        see(d)
        _ = log()
        (d.pairing, d.seconds) = (4, 118)
        write("next", d.json)
        click("Pair Again…", settings.window)
        var sheet = settings.pairing!.window
        wait("again") { settings.pairing!.step == .waiting(hint: false) }
        check(log() == ["pair 4"], "pair again command")
        draw("again", sheet)
        // It still has its old key, but nobody paired: no success.
        d.repair = []
        (d.pairing, d.seconds) = (nil, nil)
        see(d)
        check({ if case .failed = settings.pairing!.step { true } else { false } }(), "false success")
        // Meanwhile 4 went to another computer, and the sheet has not heard yet. Try Again must not touch it.
        d.hosts[4]!.0 = "02:00:00:00:00:0E"
        write("status", d.json)
        _ = log()
        click("Try Again", sheet)
        wait("moved") { settings.pairing!.step == .moved }
        check(log().isEmpty, "paired another computer")
        draw("moved", sheet)
        click("Close", sheet)
        d = desk()
        see(d)
        (d.pairing, d.seconds) = (4, 118)
        write("next", d.json)
        click("Pair Again…", settings.window)
        sheet = settings.pairing!.window
        wait("once more") { settings.pairing!.step == .waiting(hint: false) }
        _ = log()
        plugged = false
        see(d)
        draw("lost", sheet)
        plugged = true
        d = desk()
        write("status", d.json)
        click("Close", sheet)
        wait("cancel") { pi.pending == 0 }
        check(settings.pairing == nil && log() == ["cancel"], "cancel after losing the Pi")
        // The Pi says no.
        write("answer", "error: check command, slot and pairing state\n")
        click("Pair Again…", settings.window)
        wait("refusal") { if case .failed = settings.pairing!.step { true } else { false } }
        draw("refused", settings.pairing!.window)
        click("Close", settings.pairing!.window)
        wait("cancel") { pi.pending == 0 }
    }

    // What a picture cannot show.
    static func orders() {
        _ = log()
        plugged = true
        let pi = Pi { plugged }
        let settings = Settings(pi: pi, side: false) { _ in }
        pi.changed = { settings.update() }
        var d = desk()
        write("status", d.json)
        pi.refresh()
        wait("status") { pi.computers.count == 3 }

        // An old status that arrives late loses.
        write("delay", "0.6")
        pi.refresh()
        wait("slow one") { FileManager.default.fileExists(atPath: fake + "taken") }
        d.connected = [2, 3]
        write("status", d.json)
        pi.refresh()
        wait("quick one") { pi.computer(3)?.state == .connected }
        let end = Date() + 0.8
        wait("slow one to end") { Date() > end }
        check(pi.computer(3)?.state == .connected, "an old status won")

        // Menus: number, type, name. No second command while one is under way.
        func choose(_ path: [Int]) {
            var menu = all(NSPopUpButton.self, settings.window)[0].menu!
            for i in path.dropLast() { menu = menu.item(at: i)!.submenu! }
            menu.performActionForItem(at: path.last!)
        }
        let stale = all(NSPopUpButton.self, settings.window)[0].menu!
        (d.hosts[2], d.hosts[3]) = (d.hosts[3], d.hosts[2])
        write("next", d.json)
        write("delay", "0.3")
        let start = Date()
        choose([3, 1])
        check(Date().timeIntervalSince(start) < 0.1, "the main thread waited")
        check(!all(NSPopUpButton.self, settings.window).contains { $0.isEnabled }, "still enabled")
        stale.item(at: 2)!.submenu!.performActionForItem(at: 1)
        wait("move") { pi.pending == 0 }
        check(log() == ["move 2 3"] && pi.computer(3)?.name == "Design Mac", "move")
        stale.item(at: 2)!.submenu!.performActionForItem(at: 1) // It was Design Mac's, now 2 is Laptop.
        check(pi.pending == 0, "acted on another computer")
        d.hosts[2]!.2 = "pc"
        write("next", d.json)
        choose([2, 1])
        wait("type") { pi.pending == 0 }
        check(log() == ["type 2 pc"] && pi.computer(2)?.mac == false, "type")
        choose([1])
        check(!all(NSButton.self, settings.window).contains { $0.isEnabled && $0.isDescendant(of: settings.window.contentView!) }, "buttons while renaming")
        // Escape without a change, then the list lives on.
        let first = all(NSTextField.self, settings.window).first { $0.isEditable }!
        check(settings.control(first, textView: first.currentEditor() as! NSTextView, doCommandBy: #selector(NSResponder.cancelOperation)), "escape")
        d.connected = []
        write("status", d.json)
        pi.refresh()
        wait("list after escape") { all(NSTextField.self, settings.window).filter { $0.stringValue == "Offline" }.count == 2 }
        check(!all(NSTextField.self, settings.window).contains { $0.isEditable } && log().isEmpty, "escape saved something")
        choose([1])
        let field = all(NSTextField.self, settings.window).first { $0.isEditable }!
        draw("rename", settings.window)
        d.hosts[2]!.1 = "Travel"
        write("next", d.json)
        field.stringValue = "  Travel\n"
        settings.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification, object: field))
        wait("rename") { pi.computer(2)?.name == "Travel" && pi.pending == 0 }
        check(log() == ["rename 2 Travel"], "rename")

        check(cleaned(String(repeating: "é", count: 40)).unicodeScalars.count == 32 && cleaned(" \n\t") == "", "names")
        let keys = mainMenu {}.items.flatMap { $0.submenu!.items }.map(\.keyEquivalent)
        check(Set(["c", "v", "x", "a", "z", "w", "q", ","]).isSubset(of: keys), "shortcuts")
    }
}

extension SettingsCheck {
    // When to switch, where Tab goes and what a sheet says after the Pi was slow, silent or changed.
    static func rules() {
        _ = log()
        plugged = true
        let pi = Pi { plugged }
        let settings = Settings(pi: pi, side: false) { _ in }
        pi.changed = { settings.update() }
        var d = desk()
        func see(_ status: String? = nil) {
            write("status", status ?? d.json)
            var done = false
            pi.refresh { done = true }
            wait("status") { done }
        }
        func idle() { wait("commands") { pi.pending == 0 } }
        see()

        // Tab: the first listed until one was used, then that computer wherever it goes.
        check(pi.back == 2, "default")
        pi.used(3)
        d.hosts[5] = d.hosts.removeValue(forKey: 3)
        see()
        check(pi.back == 5, "followed")
        let gone = d.hosts.removeValue(forKey: 5)!
        see()
        check(pi.back == nil, "another one after removal")
        d.hosts[5] = gone
        see()
        check(pi.back == nil, "remembered a removed one")
        pi.used(2)
        d.hosts[2]!.0 = "02:00:00:00:00:0E"
        see()
        check(pi.back == nil, "another computer on the number")

        // A change of numbers whose status is lost: the menu is old, so no switching until a new one is in.
        d = desk()
        see()
        for command in ["pair 5 mac Test", "forget 3", "move 2 5"] {
            write("answer", "\"ok\"\n")
            pi.send(command)
            check(pi.unsure, "not blocked: " + command)
            idle()
            check(pi.unsure, "trusts old names after " + command)
            pi.catchUp() // What the ten second timer does, with no window open.
            wait("a new status") { !pi.unsure }
        }
        write("answer", "error: refused\n")
        pi.send("forget 3")
        wait("refused") { !pi.unsure }
        for command in ["rename 2 Test", "type 2 pc", "passkey 123456", "cancel"] {
            write("answer", "\"ok\"\n")
            pi.send(command)
            check(!pi.unsure, "blocked by " + command)
            idle()
            check(!pi.unsure, "blocked after " + command)
        }

        // Without the cable nothing starts SSH, also not what waited in line.
        see()
        _ = log()
        plugged = false
        pi.send("rename 2 Test")
        idle()
        check(log().isEmpty, "asked without the Pi")
        plugged = true
        see()
        try? FileManager.default.removeItem(atPath: fake + "taken")
        write("delay", "0.5")
        pi.send("cancel")
        pi.send("rename 2 Test")
        wait("cancel under way") { FileManager.default.fileExists(atPath: fake + "taken") }
        plugged = false
        idle()
        check(log() == ["cancel"], "asked after the cable left")
        plugged = true
        see()

        var sheet: NSWindow { settings.pairing!.window }
        var step: Pairing.Step { settings.pairing!.step! }
        var failed: Bool { if case .failed = step { true } else { false } }
        func begin(_ name: String) {
            click("Add Computer…", settings.window)
            check(settings.pairing != nil, "no sheet")
            type(name, settings)
            click("Continue", sheet)
        }
        func silence() {
            for _ in 0..<3 { see("") }
            check(failed, "silent Pi")
        }
        var open = d
        (open.pairing, open.seconds) = (5, 100)
        var paired = d
        paired.hosts[5] = ("02:00:00:00:00:0D", "Test", "pc")
        paired.paired = 5

        // Closing returns at once. The next pairing waits for the slow cancel instead of failing.
        write("next", open.json)
        begin("Test")
        wait("window") { step == .waiting(hint: false) }
        try? FileManager.default.removeItem(atPath: fake + "taken")
        write("delay", "1.5")
        write("next", d.json)
        _ = log()
        var start = Date()
        click("Cancel", sheet)
        check(Date().timeIntervalSince(start) < 0.5 && settings.pairing == nil, "waited for the cancel")
        wait("cancel under way") { FileManager.default.fileExists(atPath: fake + "taken") }
        check(pi.pending == 1 && !pi.busy && !pi.unsure, "a cancel blocks")
        write("next", open.json)
        start = Date()
        begin("Test")
        let end = Date() + 0.5
        wait("half a second") { Date() > end }
        check(step == .preparing, "did not wait")
        wait("window after the cancel") { step == .waiting(hint: false) }
        check(Date().timeIntervalSince(start) > 0.5, "the cancel was not slow")
        check(log().last?.hasPrefix("pair 5 ") == true, "the new pairing came first")

        // The Pi goes silent. When it answers again the sheet goes on, or says that it is done.
        silence()
        see(open.json)
        check(step == .waiting(hint: false), "the window is still open")
        silence()
        _ = log()
        see(paired.json)
        check(step == .done && log().isEmpty, "finished on the Pi")
        click("Done", sheet)

        // Try Again before the sheet heard that it is done must not pair over it.
        see()
        write("next", open.json)
        begin("Test")
        wait("window") { step == .waiting(hint: false) }
        silence()
        idle()
        write("status", paired.json)
        _ = log()
        click("Try Again", sheet)
        wait("done after all") { step == .done }
        check(!log().contains { $0.hasPrefix("pair") }, "paired over a good pairing")
        click("Done", sheet)

        // "paired" from an earlier time is not news about a request the Pi refused.
        d.paired = 4
        see()
        write("answer", "error: refused\n")
        click("Pair Again…", settings.window)
        wait("refusal") { failed }
        see()
        check(failed, "success from an earlier time")
        // Gone altogether is another reason not to try again.
        d.hosts[4] = nil
        write("status", d.json)
        _ = log()
        click("Try Again", sheet)
        wait("removed") { step == .moved }
        check(!log().contains { $0.hasPrefix("pair") }, "paired a removed computer")
        click("Close", sheet)
        idle()
    }
}

// The settings window on the fake Pi, for what happens between two statuses.
private final class Bench {
    static func scenarios() {
        lateCancel(); oldList(); slowCancel(); lostReply(); othersWindow(); lastStatus(); cancelAgain()
    }

    let pi = Pi { plugged }
    let settings: Settings
    var d = SettingsCheck.desk()
    let other = "02:00:00:00:00:0E"

    init() {
        plugged = true
        for name in ["delay", "taken", "answer", "next", "log"] { try? FileManager.default.removeItem(atPath: fake + name) }
        settings = Settings(pi: pi, side: false) { _ in }
        pi.changed = { [unowned self] in settings.update() }
        see()
    }
    func see() {
        write("status", d.json)
        var done = false
        pi.refresh { done = true }
        wait("status") { done }
    }
    func idle() {
        wait("commands") { pi.pending == 0 }
        rest()
    }
    func rest(_ seconds: Double = 0.4) {
        let end = Date() + seconds
        while Date() < end { RunLoop.main.run(mode: .default, before: Date() + 0.01) }
    }
    func slow(_ seconds: String) { write("delay", seconds) }
    func underWay() { wait("a command") { FileManager.default.fileExists(atPath: fake + "taken") } }
    var sheet: NSWindow { settings.pairing!.window }
    var step: Pairing.Step? { settings.pairing?.step }
    var failed: Bool { if case .failed = step { true } else { false } }
    var canPairAgain: Bool { all(Button.self, settings.window).contains { $0.title == ui("Pair Again…") && $0.isEnabled } }
    func pairAgain() {
        click("Pair Again…", settings.window)
        check(settings.pairing != nil, "no sheet")
    }
    // 4 needs pairing again. Its sheet is waiting for the computer.
    func waiting() {
        var open = d
        (open.pairing, open.seconds) = (4, 100)
        write("next", open.json)
        pairAgain()
        wait("window") { step == .waiting(hint: false) }
    }

    // A cancel's status is older than one asked for while it was on its way.
    static func lateCancel() {
        let b = Bench()
        b.pi.used(2)
        b.slow("1")
        b.pi.cancel()
        b.underWay()
        (b.d.hosts[2], b.d.hosts[3]) = (b.d.hosts[3], b.d.hosts[2])
        b.see()
        check(b.pi.back == 3, "followed")
        b.idle()
        check(b.pi.back == 3 && b.pi.computer(3)?.name == "Design Mac", "an old status came back")
    }

    // With the status of a change lost, nothing may act on the list.
    static func oldList() {
        let b = Bench()
        write("answer", "\"ok\"\n")
        b.pi.send("move 4 3")
        (b.d.hosts[3], b.d.hosts[4]) = (b.d.hosts[4], b.d.hosts[3])
        b.d.repair = [3]
        write("status", b.d.json)
        b.idle()
        check(!b.canPairAgain && !all(NSPopUpButton.self, b.settings.window).contains { $0.isEnabled },
              "acts on an old list")
        b.pi.catchUp()
        wait("a new status") { b.canPairAgain }
    }

    // Pair Again behind a slow cancel: it goes by what is true when its turn comes, and not at all once closed.
    static func slowCancel() {
        for close in [false, true] {
            let b = Bench()
            b.waiting()
            var taken = b.d
            taken.hosts[4] = (b.other, "Other", "pc")
            taken.repair = []
            b.slow("1")
            write("next", (close ? b.d : taken).json)
            _ = log()
            click("Cancel", b.sheet)
            b.underWay()
            b.pairAgain()
            if close { click("Cancel", b.sheet) }
            b.idle()
            check(!log().contains("pair 4"), close ? "paired after closing" : "paired over another computer")
            if !close { check(b.step == .moved, "did not say that it moved") }
        }
    }

    // The whole answer to "pair" is lost and the pairing works all the same.
    static func lostReply() {
        for retry in [false, true] {
            let b = Bench()
            write("answer", "")
            b.pairAgain()
            wait("no answer") { b.failed }
            b.idle()
            b.d.paired = 4
            b.d.repair = []
            _ = log()
            if retry {
                write("status", b.d.json)
                click("Try Again", b.sheet)
            } else { b.see() }
            wait("done") { b.step == .done }
            check(!log().contains("pair 4"), "paired over a good pairing")
        }
    }

    // 4 now is another computer, and the window open for it is that one's.
    static func othersWindow() {
        let b = Bench()
        b.waiting()
        b.see() // The window ended without a computer.
        check(b.failed, "timeout")
        b.d.hosts[4] = (b.other, "Other", "pc")
        (b.d.pairing, b.d.seconds, b.d.asking) = (4, 100, true)
        b.see()
        check(b.step == .moved, "took another computer's window")
        _ = log()
        click("Close", b.sheet)
        b.idle()
        check(log().isEmpty, "ended another computer's window")
    }

    // Another computer pairs just as the sheet closes, and the status of the cancel is lost.
    static func lastStatus() {
        let b = Bench()
        b.pi.used(4)
        b.waiting()
        b.d.hosts[4] = (b.other, "Other", "pc")
        (b.d.paired, b.d.repair) = (4, [])
        write("status", b.d.json)
        write("answer", "\"ok\"\n")
        click("Cancel", b.sheet)
        wait("who has 4 now") { b.pi.computer(4)?.address == b.other }
        check(b.pi.back == nil, "Tab leads to the other computer")
    }

    // A failed cancel is tried again, whatever waits behind it, but never behind a new pairing.
    static func cancelAgain() {
        let b = Bench()
        write("answer", "error: refused\n")
        b.pi.cancel()
        b.pi.send("type 2 pc")
        b.idle()
        check(log() == ["cancel", "type 2 pc", "cancel"], "gave up on ending pairing mode")
        b.see()
        b.waiting()
        _ = log()
        write("answer", "error: refused\n")
        click("Cancel", b.sheet)
        b.pairAgain()
        wait("the new window") { b.step == .waiting(hint: false) }
        b.idle()
        check(log().last == "pair 4", "a cancel followed the new pairing")
    }
}
