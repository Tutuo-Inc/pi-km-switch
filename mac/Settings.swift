import Cocoa

// MARK: Pieces

private func text(_ string: String, _ size: CGFloat = 13, _ weight: NSFont.Weight = .regular,
                  _ color: NSColor = .labelColor, wrap: CGFloat = 400) -> NSTextField {
    let label = NSTextField(wrappingLabelWithString: string)
    label.font = .systemFont(ofSize: size, weight: weight)
    label.textColor = color
    label.isSelectable = false
    label.preferredMaxLayoutWidth = wrap
    return label
}

private func symbol(_ name: String, _ size: CGFloat, _ color: NSColor = .secondaryLabelColor) -> NSImageView {
    let view = NSImageView()
    view.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
    view.symbolConfiguration = .init(pointSize: size, weight: .regular)
    view.contentTintColor = color
    view.setContentHuggingPriority(.required, for: .horizontal)
    return view
}

private func stack(_ views: [NSView], _ way: NSUserInterfaceLayoutOrientation = .horizontal,
                   _ spacing: CGFloat = 8) -> NSStackView {
    let stack = NSStackView(views: views)
    stack.orientation = way
    stack.alignment = way == .vertical ? .leading : .centerY
    stack.spacing = spacing
    return stack
}

// The insets of a stack view give way when it is tight. These do not.
private func padded(_ view: NSView, _ y: CGFloat, _ x: CGFloat = 12) -> NSView {
    let pad = NSView()
    pad.addSubview(view)
    view.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
        view.topAnchor.constraint(equalTo: pad.topAnchor, constant: y), view.bottomAnchor.constraint(equalTo: pad.bottomAnchor, constant: -y),
        view.leadingAnchor.constraint(equalTo: pad.leadingAnchor, constant: x), view.trailingAnchor.constraint(equalTo: pad.trailingAnchor, constant: -x)])
    return pad
}

private func gap() -> NSView {
    let view = NSView()
    view.setContentHuggingPriority(.init(1), for: .horizontal)
    return view
}

private func wheel() -> NSProgressIndicator {
    let wheel = NSProgressIndicator()
    wheel.style = .spinning
    wheel.controlSize = .small
    wheel.startAnimation(nil)
    return wheel
}

final class Button: NSButton {
    private var run = {}
    convenience init(_ title: String, key: String = "", enabled: Bool = true, _ run: @escaping () -> Void) {
        self.init(title: title, target: nil, action: #selector(fire))
        (target, self.run, keyEquivalent, isEnabled) = (self, run, key, enabled)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }
    @objc private func fire() { run() }
}

final class Item: NSMenuItem {
    private var run = {}
    convenience init(_ title: String, on: Bool = false, _ run: @escaping () -> Void) {
        self.init(title: title, action: #selector(fire), keyEquivalent: "")
        (target, self.run, state) = (self, run, on ? .on : .off)
    }
    convenience init(_ title: String, _ items: [NSMenuItem]) {
        self.init(title: title, action: nil, keyEquivalent: "")
        submenu = NSMenu()
        submenu?.items = items
    }
    @objc private func fire() { run() }
}

// The Pi takes 32 characters without control characters. Count as it does.
func cleaned(_ name: String) -> String {
    var name = name.components(separatedBy: .whitespacesAndNewlines.union(.controlCharacters.subtracting(.init(charactersIn: "\u{200d}"))))
        .filter { !$0.isEmpty }.joined(separator: " ")
    while name.unicodeScalars.count > 32 { name.removeLast() }
    return name.trimmingCharacters(in: .whitespaces)
}

// An accessory app shows no main menu, but its shortcuts work only with one.
func mainMenu(settings: @escaping () -> Void) -> NSMenu {
    func item(_ title: String, _ action: Selector, _ key: String) -> NSMenuItem {
        NSMenuItem(title: ui(title), action: action, keyEquivalent: key)
    }
    let open = Item(ui("Settings…"), settings)
    open.keyEquivalent = ","
    let menu = NSMenu()
    for (title, items) in [
        ("KM Switch", [open, item("Quit", #selector(NSApplication.terminate), "q")]),
        ("Edit", [item("Undo", Selector(("undo:")), "z"), item("Redo", Selector(("redo:")), "Z"), .separator(),
                  item("Cut", #selector(NSText.cut), "x"), item("Copy", #selector(NSText.copy(_:)), "c"),
                  item("Paste", #selector(NSText.paste), "v"), item("Select All", #selector(NSText.selectAll), "a")]),
        ("Window", [item("Close Window", #selector(NSWindow.performClose), "w"),
                    item("Minimize", #selector(NSWindow.performMiniaturize), "m")]),
    ] {
        let part = Item(ui(title), items)
        part.submenu?.title = ui(title)
        menu.addItem(part)
    }
    return menu
}

// MARK: Settings window

final class Settings: NSObject, NSWindowDelegate, NSTextFieldDelegate, NSMenuDelegate {
    let pi: Pi
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 300),
                          styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: true)
    let side = NSSwitch()
    private(set) var pairing: Pairing?
    private let list = stack([], .vertical, 0), foot = text("", 11, .regular, .secondaryLabelColor), busy = wheel()
    private var add: Button!
    private let sideChanged: (Bool) -> Void
    private var timer: Timer?, ticks = 0
    private var menuOpen = false, renaming: (field: NSTextField, computer: Computer)?

    // What the list shows. Rebuild it only when this changes.
    private struct Shown: Equatable { var computers: [Computer], problem: Pi.Problem?, loading: Bool, busy: Bool }
    private var drawn: Shown?

    init(pi: Pi, side on: Bool, sideChanged: @escaping (Bool) -> Void) {
        self.pi = pi
        self.sideChanged = sideChanged
        super.init()
        window.title = ui("KM Switch Settings")
        window.isReleasedWhenClosed = false
        window.collectionBehavior = .moveToActiveSpace
        window.delegate = self

        add = Button(ui("Add Computer…")) { [unowned self] in pair(nil) }
        foot.setContentHuggingPriority(.init(1), for: .horizontal)
        side.state = on ? .on : .off
        side.target = self
        side.action = #selector(toggleSide)
        side.setAccessibilityLabel(ui("Side buttons switch computers"))
        let about = stack([text(ui("Side buttons switch computers")), text(
            ui("The forward button goes to the next connected computer, the back button to the previous one."),
            11, .regular, .secondaryLabelColor, wrap: 430)], .vertical, 2)
        let mouse = stack([about, gap(), side], .horizontal, 16)

        let page = stack([text(ui("Computers"), 13, .semibold), box(list), stack([foot, busy, add]),
                          text(ui("Mouse"), 13, .semibold), box(padded(mouse, 10))], .vertical, 8)
        page.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        page.setCustomSpacing(20, after: page.arrangedSubviews[2])
        page.widthAnchor.constraint(equalToConstant: 560).isActive = true
        for i in [1, 2, 4] { page.arrangedSubviews[i].widthAnchor.constraint(equalToConstant: 520).isActive = true }
        window.contentView = page
        update()
    }

    private func box(_ view: NSView) -> NSBox {
        let box = NSBox()
        box.titlePosition = .noTitle
        box.contentViewMargins = .zero
        box.contentView = view
        view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: box.topAnchor), view.bottomAnchor.constraint(equalTo: box.bottomAnchor),
            view.leadingAnchor.constraint(equalTo: box.leadingAnchor), view.trailingAnchor.constraint(equalTo: box.trailingAnchor)])
        return box
    }

    func show() {
        if !window.isVisible { window.center() }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        pi.poll()
        guard timer == nil else { return }
        let t = Timer(timeInterval: 1, repeats: true) { [unowned self] _ in tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func windowWillClose(_ notification: Notification) {
        endRename()
        timer?.invalidate()
        timer = nil
        if NSApp.isActive { NSApp.hide(nil) } // Or the keyboard goes nowhere until a click.
    }

    // Hidden behind other windows it asks for nothing, unless a computer is pairing.
    private func tick() {
        ticks += 1
        pairing?.tick()
        if pairing != nil || ticks % 2 == 0 && window.occlusionState.contains(.visible) { pi.poll() }
    }

    func update() {
        pairing?.update()
        guard !menuOpen, renaming == nil else { return }
        let new = Shown(computers: pi.computers, problem: pi.problem, loading: pi.reply == nil && pi.problem == nil,
                        busy: pi.stale)
        guard new != drawn else { return }
        drawn = new
        let usable = new.problem == nil && !new.loading && !new.busy
        add.isEnabled = usable && new.computers.count < 4
        busy.isHidden = !new.busy
        foot.stringValue = new.problem != nil || new.loading || new.computers.isEmpty ? "" :
            ui(new.computers.count == 4 ? "Four computers are the limit. Remove one to add another."
                                        : "Hold Control + Option and press the number. 1 is this Mac.")
        var rows = [NSView]()
        switch new.problem {
        case .unplugged: rows = [notice("cable.connector", "The Pi is not connected",
                                        "Connect the Raspberry Pi to this Mac with the USB-C data cable.")]
        case .silent: rows = [notice("exclamationmark.triangle", "The Pi does not answer",
            "After it is plugged in, the Pi takes up to a minute to start. If this message stays, allow KM Switch under System Settings → Privacy & Security → Local Network, or try another data cable.")]
        case .starting: rows = [notice("hourglass", "Bluetooth is starting", "This takes a few seconds.")]
        case .outdated: rows = [notice("arrow.down.circle", "The Pi needs an update",
            "With the project folder open in Terminal, run ./deploy.sh. Until then you cannot change anything here.")]
            + new.computers.map { row($0, false) }
        case nil where new.loading: rows = [notice("hourglass", "Connecting to the Pi…", "")]
        case nil where new.computers.isEmpty: rows = [notice("desktopcomputer", "No computer yet",
            "Up to four computers can be paired. They need no software.")]
        case nil: rows = new.computers.map { row($0, usable) }
        }
        list.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (i, view) in rows.enumerated() {
            if i > 0 {
                let line = NSBox()
                line.boxType = .separator
                list.addArrangedSubview(line)
                line.widthAnchor.constraint(equalTo: list.widthAnchor, constant: -24).isActive = true
                line.leadingAnchor.constraint(equalTo: list.leadingAnchor, constant: 12).isActive = true
            }
            list.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: list.widthAnchor).isActive = true
        }
        fit(window)
    }

    private func notice(_ icon: String, _ title: String, _ detail: String) -> NSView {
        let words = [text(ui(title), 13, .semibold)] + (detail.isEmpty ? [] : [text(ui(detail), 12, .regular, .secondaryLabelColor, wrap: 440)])
        let image = symbol(icon, 24)
        image.widthAnchor.constraint(equalToConstant: 34).isActive = true
        let view = stack([image, stack(words, .vertical, 3), gap()], .horizontal, 12)
        view.heightAnchor.constraint(greaterThanOrEqualToConstant: 34).isActive = true
        return padded(view, 12)
    }

    private func row(_ c: Computer, _ usable: Bool) -> NSView {
        let key = NSBox(), number = text(String(c.number), 13, .medium)
        key.boxType = .custom
        key.cornerRadius = 5
        key.borderColor = .tertiaryLabelColor
        key.fillColor = .controlBackgroundColor
        key.addSubview(number)
        for view in [key, number] { view.translatesAutoresizingMaskIntoConstraints = false }
        let icon = symbol(c.mac == nil ? "desktopcomputer" : c.mac! ? "laptopcomputer" : "pc", 17)
        NSLayoutConstraint.activate([key.widthAnchor.constraint(equalToConstant: 24), key.heightAnchor.constraint(equalToConstant: 24),
            number.centerXAnchor.constraint(equalTo: key.centerXAnchor), number.centerYAnchor.constraint(equalTo: key.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 28)])

        let name = NSTextField(string: c.name)
        (name.isEditable, name.isBordered, name.drawsBackground, name.isSelectable) = (false, false, false, false)
        name.lineBreakMode = .byTruncatingTail
        name.setContentCompressionResistancePriority(.init(490), for: .horizontal)
        let kind = c.mac.map { text(ui($0 ? "Mac" : "Windows or Linux"), 11, .regular, .secondaryLabelColor) }
        let names = stack([name] + (kind.map { [$0] } ?? []), .vertical, 1)

        let (dot, color, state): (String, NSColor, String) = switch c.state {
        case .connected: ("circle.fill", .systemGreen, "Connected")
        case .offline: ("circle.fill", .tertiaryLabelColor, "Offline")
        case .broken: ("exclamationmark.triangle.fill", .systemOrange, "Needs pairing again")
        }
        let status = text(ui(state), 12, .regular, .secondaryLabelColor)
        status.setContentCompressionResistancePriority(.required, for: .horizontal)
        var views: [NSView] = [key, icon, names, gap(), symbol(dot, c.state == .broken ? 12 : 8, color), status]
        if c.state == .broken { views.append(Button(ui("Pair Again…"), enabled: usable) { [unowned self] in pair(c) }) }

        let more = NSPopUpButton(frame: .zero, pullsDown: true)
        more.isBordered = false
        (more.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
        more.isEnabled = usable
        more.setAccessibilityLabel(ui("More for “%@”", c.name))
        let face = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        more.imagePosition = .imageOnly
        face.image = NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .regular))
        more.menu?.items = [face] + menu(c, name)
        more.menu?.delegate = self
        views.append(more)

        let row = stack(views, .horizontal, 10)
        row.setCustomSpacing(5, after: views[4])
        row.heightAnchor.constraint(greaterThanOrEqualToConstant: 32).isActive = true
        return padded(row, 8)
    }

    private func menu(_ c: Computer, _ name: NSTextField) -> [NSMenuItem] {
        [Item(ui("Rename")) { [unowned self] in rename(c, name) },
         Item(ui("Type"), [("Mac", true), ("Windows or Linux", false)].map { title, mac in
             Item(ui(title), on: c.mac == mac) { [unowned self] in
                 if c.mac != mac { edit(c, "type \(c.number) \(mac ? "mac" : "pc")") }
             }
         }),
         Item(ui("Number"), (2...5).map { n in
             let owner = pi.computer(n)
             return Item(n == c.number || owner == nil ? String(n) : ui("%d (swap with %@)", n, owner!.name), on: n == c.number) {
                 [unowned self] in if n != c.number { edit(c, "move \(c.number) \(n)") }
             }
         }),
         .separator(),
         Item(ui("Pair Again…")) { [unowned self] in
             if c.state != .connected { pair(c); return }
             ask(ui("“%@” is already connected", c.name), ui("Pairing again removes its current pairing."), ui("Pair again")) {
                 [unowned self] in pair(c)
             }
         },
         Item(ui("Remove…")) { [unowned self] in
             ask(ui("Remove “%@”?", c.name),
                 ui("You can no longer use it from this Mac. Remove kmswitch in its Bluetooth settings too."), ui("Remove")) {
                 [unowned self] in edit(c, "forget \(c.number)")
             }
         }]
    }

    func menuWillOpen(_ menu: NSMenu) { menuOpen = true }
    func menuDidClose(_ menu: NSMenu) {
        menuOpen = false
        DispatchQueue.main.async { self.update() } // After the chosen item has done its work.
    }

    private func ask(_ title: String, _ detail: String, _ yes: String, _ then: @escaping () -> Void) {
        let alert = NSAlert()
        (alert.messageText, alert.informativeText) = (title, detail)
        alert.addButton(withTitle: yes).hasDestructiveAction = true
        alert.addButton(withTitle: ui("Cancel"))
        alert.beginSheetModal(for: window) { if $0 == .alertFirstButtonReturn { then() } }
    }

    // The list can be older than a change made elsewhere. Never act on another computer.
    private func same(_ c: Computer) -> Bool {
        !pi.stale && pi.problem == nil && pi.computer(c.number)?.address == c.address
    }

    private func edit(_ c: Computer, _ command: String) {
        guard same(c) else { pi.refresh(); return }
        pi.send(command) { [weak self] ok in
            guard let self, !ok, window.isVisible, window.attachedSheet == nil else { return }
            let alert = NSAlert()
            (alert.messageText, alert.informativeText) = (ui("The Pi did not accept the change"), ui("Try again in a moment."))
            alert.addButton(withTitle: ui("OK"))
            alert.beginSheetModal(for: window)
        }
    }

    private func rename(_ c: Computer, _ field: NSTextField) {
        (field.isEditable, field.isBezeled, field.drawsBackground) = (true, true, true)
        field.cell?.isScrollable = true
        field.widthAnchor.constraint(greaterThanOrEqualToConstant: 160).isActive = true
        field.delegate = self
        // Clicking a button would not end this, so there is none to click.
        func still(_ view: NSView) {
            (view as? NSButton)?.isEnabled = false
            view.subviews.forEach(still)
        }
        still(list)
        add.isEnabled = false
        renaming = (field, c)
        window.makeFirstResponder(field)
    }

    private func endRename() {
        window.makeFirstResponder(nil)
        renamed() // In case the field did not say so.
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        guard command == #selector(NSResponder.cancelOperation), let renaming else { return false }
        textView.string = renaming.computer.name
        endRename()
        return true
    }

    func controlTextDidEndEditing(_ notification: Notification) { renamed() }

    private func renamed() {
        guard let (field, c) = renaming else { return }
        renaming = nil
        drawn = nil
        let name = cleaned(field.stringValue)
        if !name.isEmpty && name != c.name { edit(c, "rename \(c.number) \(name)") }
        DispatchQueue.main.async { self.update() } // The field is still busy ending.
    }

    func pair(_ again: Computer?) {
        guard pairing == nil, again.map(same) ?? (!pi.stale && pi.problem == nil && pi.computers.count < 4) else { return }
        let sheet = Pairing(pi: pi, again: again) { [unowned self] in
            if let sheet = pairing?.window, sheet.sheetParent != nil { window.endSheet(sheet) }
            pairing = nil
        }
        pairing = sheet
        if window.isVisible { window.beginSheet(sheet.window) }
        sheet.begin()
    }

    @objc private func toggleSide() { sideChanged(side.state == .on) }
}

private func fit(_ window: NSWindow) {
    guard let view = window.contentView else { return }
    view.layoutSubtreeIfNeeded()
    var frame = window.frameRect(forContentRect: NSRect(origin: .zero, size: view.fittingSize))
    frame.origin = NSPoint(x: window.frame.minX, y: window.frame.maxY - frame.height)
    window.setFrame(frame, display: true)
}

// MARK: Pairing sheet

private final class Sheet: NSWindow {
    var cancel = {}
    override func performClose(_ sender: Any?) { cancel() }
    override func cancelOperation(_ sender: Any?) { cancel() }
    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        item.action == #selector(performClose) || super.validateUserInterfaceItem(item)
    }
}

final class Pairing: NSObject, NSTextFieldDelegate {
    enum Step: Equatable { case form, preparing, waiting(hint: Bool), digits, checking, done, failed(String, String), moved }
    private(set) var step: Step?
    let window: NSWindow
    private let pi: Pi, again: Computer?, closed: () -> Void
    private var number: Int, name: String, mac: Bool
    // Open from asking for pairing mode until the Pi says that it ended.
    private var open = false
    private var busy = false, sent = false
    // Set once a request is on its way: what the Pi called paired before it, which is not news.
    private var before: Int??
    private var worked: Bool { if let before, pi.reply?.paired == number { before != number } else { false } }
    // The number still belongs to whom this sheet was opened for. A new computer's number to nobody.
    private var ours: Bool { pi.computer(number)?.address == again?.address }
    private var failed: Bool { if case .failed = step { true } else { false } }
    private var end = 0.0
    private let clock = text("", 12, .regular, .secondaryLabelColor)
    private var field: NSTextField?, go: Button?

    init(pi: Pi, again: Computer?, closed: @escaping () -> Void) {
        (self.pi, self.again, self.closed) = (pi, again, closed)
        (number, name, mac) = (again?.number ?? 2, again?.name ?? "", again?.mac ?? true)
        let sheet = Sheet(contentRect: NSRect(x: 0, y: 0, width: 440, height: 200), styleMask: .titled, backing: .buffered, defer: true)
        sheet.isReleasedWhenClosed = false
        sheet.preventsApplicationTerminationWhenModal = false
        window = sheet
        super.init()
        sheet.cancel = { [weak self] in self?.close() }
        clock.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
    }

    func begin() { again == nil ? show(.form) : start() }

    func close() {
        let was = open
        (open, step) = (false, nil)
        if was { pi.cancel() }
        closed()
    }

    // Continue, Pair Again and Try Again. What waits in line goes first, then the Pi says where things stand:
    // the number may have another computer by now, or the last attempt may have worked after all.
    private func start() {
        let retry = failed
        busy = true
        show(.preparing)
        pi.settle { [weak self] in
            guard let self, step == .preparing else { return }
            busy = false
            if pi.misses > 0 { silent() }
            else if retry && (worked || pi.reply?.pairing == number && ours) {
                open = true
                update()
            } else { ask() }
        }
    }

    private func ask() {
        if again == nil {
            guard let free = (2...5).first(where: { pi.computer($0) == nil }) else { close(); return }
            number = free
        } else if !ours {
            open = false
            show(.moved)
            return
        }
        busy = true
        // Pairing mode can be left over, from a keyboard on the Pi or an app that crashed.
        if open || pi.reply?.pairing != nil { pi.cancel(1) }
        (open, sent, before) = (true, false, .some(pi.reply?.paired))
        pi.send(again == nil ? "pair \(number) \(mac ? "mac" : "pc") \(name)" : "pair \(number)") { [weak self] ok in
            guard let self, open else { return }
            busy = false
            if ok {
                before = .some(nil)
                update()
            } else { show(.failed(ui("The Pi could not start pairing"), ui("Try again in a moment."))) }
        }
    }

    private func silent() {
        show(.failed(ui("The Pi stopped answering"), ui("Check the USB-C cable and try again.")))
    }

    // A failed sheet follows the Pi too: it may have finished, or still be waiting.
    func update() {
        guard !busy, open || failed else { return }
        if pi.problem == .unplugged || pi.misses > 2 {
            if !failed { silent() }
            return
        }
        guard pi.misses == 0, let r = pi.reply else { return }
        if r.bluez && r.pairing == number && ours {
            (open, before) = (true, .some(nil))
            end = ProcessInfo.processInfo.systemUptime + Double(r.seconds ?? 0)
            if r.passkey_requested { show(.digits) }
            else if r.seconds == nil { show(.preparing) }
            else if sent && r.failed != true { show(.checking) }
            else { show(.waiting(hint: sent || r.failed == true)) }
            tick()
        } else if worked {
            open = false
            show(.done)
        } else if again != nil && !ours {
            open = false
            show(.moved)
        } else if !failed {
            open = false
            show(.failed(ui("No computer paired in time"),
                         ui("Make sure Bluetooth is on there and the computer is near the Pi. Then try again.")))
        }
    }

    func tick() {
        let left = max(0, Int((end - ProcessInfo.processInfo.systemUptime).rounded()))
        clock.stringValue = ui("Time left: %@", String(format: "%d:%02d", left / 60, left % 60))
    }

    private func submit() {
        guard let digits = field?.stringValue, digits.count == 6, !busy else { return }
        (busy, sent) = (true, true)
        show(.checking)
        let next = { [weak self] in
            self?.busy = false
            self?.update()
        }
        // Refused digits came too late, or it was cancelled over there. A new status says which.
        pi.send("passkey \(digits)") { [pi] ok in ok ? next() : pi.refresh(then: next) }
    }

    // Build a step once. The field must survive the next status.
    private func show(_ new: Step) {
        guard new != step else { return }
        step = new
        (field, go) = (nil, nil)
        let cancel = Button(ui("Cancel"), key: "\u{1b}") { [weak self] in self?.close() }
        var title = ui(again == nil ? "Add a computer" : "Pair again with “%@”", name)
        var body = [NSView](), buttons = [cancel]
        func say(_ line: String) { body.append(text(line)) }
        switch new {
        case .form:
            let input = NSTextField(string: name)
            input.delegate = self
            input.widthAnchor.constraint(equalToConstant: 340).isActive = true
            let kind = NSSegmentedControl(labels: [ui("Mac"), ui("Windows or Linux")], trackingMode: .selectOne,
                                          target: self, action: #selector(choose))
            kind.selectedSegment = mac ? 0 : 1
            let next = (2...5).first { pi.computer($0) == nil } ?? 2
            let grid = NSGridView(views: [[text(ui("Name")), input], [text(ui("Type")), kind], [text(ui("Number")), text(String(next))]])
            (grid.rowSpacing, grid.columnSpacing) = (12, 10)
            grid.rowAlignment = .firstBaseline
            grid.column(at: 0).width = 50
            body = [grid]
            let button = Button(ui("Continue"), key: "\r", enabled: !name.isEmpty) { [weak self] in self?.start() }
            buttons.append(button)
            (field, go) = (input, button)
        case .preparing:
            body = [stack([wheel(), text(ui("Getting the Pi ready…"))])]
            body.append(text(ui("Other computers may disconnect for a few seconds."), 12, .regular, .secondaryLabelColor))
        case .waiting(let hint):
            if hint {
                body.append(stack([symbol("exclamationmark.triangle.fill", 13, .systemOrange),
                                   text(ui("That did not work. Choose kmswitch on that computer again."), wrap: 375)]))
            }
            var steps = [ui(mac ? "On “%@”, open System Settings → Bluetooth."
                                : "On “%@”, open the Bluetooth settings. Windows 11: Settings → Bluetooth & devices → Add device → Bluetooth.", name),
                         ui(mac ? "Wait for kmswitch to appear and click Connect." : "Wait for kmswitch to appear and select it.")]
            if again != nil && !hint {
                steps.insert(ui("If kmswitch is still listed in its Bluetooth settings, remove it there first."), at: 0)
            }
            let grid = NSGridView(views: steps.enumerated().map { [text("\($0.offset + 1).", 13, .regular, .secondaryLabelColor), text($0.element, wrap: 375)] })
            (grid.rowSpacing, grid.columnSpacing) = (8, 4)
            grid.column(at: 0).width = 18
            body += [grid, stack([wheel(), clock])]
        case .digits:
            title = ui("The computer shows six digits")
            say(ui("Type them here within 30 seconds."))
            let input = NSTextField(string: "")
            input.font = .monospacedDigitSystemFont(ofSize: 26, weight: .medium)
            input.alignment = .center
            input.delegate = self
            input.setAccessibilityLabel(title)
            input.widthAnchor.constraint(equalToConstant: 160).isActive = true
            body.append(input)
            let button = Button(ui("Pair"), key: "\r", enabled: false) { [weak self] in self?.submit() }
            buttons.append(button)
            (field, go) = (input, button)
            sent = false
        case .checking:
            body = [stack([wheel(), text(ui("Checking the digits…"))]),
                    text(ui("Confirm on “%@” if it asks.", name), 12, .regular, .secondaryLabelColor)]
        case .done:
            title = ui("“%@” is paired", name)
            say(ui("It connects by itself in a few seconds."))
            say(ui("Hold Control + Option and press %d to use it.", number))
            buttons = [Button(ui("Done"), key: "\r") { [weak self] in self?.close() }]
        case .failed(let reason, let advice):
            title = reason
            say(advice)
            cancel.title = ui("Close")
            buttons.append(Button(ui("Try Again"), key: "\r") { [weak self] in self?.start() })
        case .moved:
            title = ui("“%@” is no longer number %d", name, number)
            say(ui("Nothing was changed. Close this and choose again in the list."))
            cancel.title = ui("Close")
        }
        let head = text(title, 15, .semibold)
        let icon: NSView? = switch new {
        case .done: symbol("checkmark.circle.fill", 20, .systemGreen)
        case .failed, .moved: symbol("exclamationmark.triangle.fill", 20, .systemOrange)
        default: nil
        }
        let bar = stack([gap()] + buttons)
        let page = stack([icon.map { stack([$0, head]) } ?? head] + body + [bar], .vertical, 12)
        page.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        page.setCustomSpacing(20, after: page.arrangedSubviews[page.arrangedSubviews.count - 2])
        page.widthAnchor.constraint(equalToConstant: 440).isActive = true
        bar.widthAnchor.constraint(equalToConstant: 400).isActive = true
        window.contentView = page
        tick()
        fit(window)
        if let field { window.makeFirstResponder(field) }
    }

    @objc private func choose(_ sender: NSSegmentedControl) { mac = sender.selectedSegment == 0 }

    func controlTextDidChange(_ notification: Notification) {
        guard let field else { return }
        if step == .digits {
            let digits = String(field.stringValue.filter { ("0"..."9").contains($0) }.prefix(6))
            if digits != field.stringValue { field.stringValue = digits }
            go?.isEnabled = field.stringValue.count == 6
        } else {
            name = cleaned(field.stringValue)
            go?.isEnabled = !name.isEmpty
        }
    }
}
