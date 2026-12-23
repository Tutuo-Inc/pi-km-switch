import Cocoa

private let chinese = Locale.preferredLanguages.first?.hasPrefix("zh-Hans") == true

private final class Check: NSPanel {
    let label = NSTextField(wrappingLabelWithString: "")
    var pointer = Pointer()
    var count = 0, clicks = Set<Int>(), moved = false, finished = false
    var raw = [0.0, 0.0], delta = [0, 0]
    var subtypes = Set<Int64>(), sources = Set<Int64>()
    var points = ["up":0, "down":0, "left":0, "right":0]
    lazy var steps = points
    // Pin the pointer as the app does, for the first two seconds of movement.
    var pin = CGPoint.zero, since = 0.0, pinned = 0

    func show(_ live: String) {
        let names = chinese ? ["移动","单击","右键单击","上","下","左","右"]
                            : ["Move","Click","Right-click","Up","Down","Left","Right"]
        let done = [moved, clicks.contains(1), clicks.contains(2)] +
            ["up","down","left","right"].map { steps[$0]! > 0 }
        let title = chinese ? "请在窗口内移动、单击、点右键，再向四个方向滚动。" :
            "Move, click, right-click and scroll all four ways inside this window."
        label.stringValue = title + "\n\n" + zip(names, done).map { ($1 ? "✓ " : "○ ") + $0 }.joined(separator: "   ")
            + "\n\nHID   " + live
        if done.allSatisfy({ $0 }) {
            finished = true
            let result: [String: Any] = ["events": count, "unaccelerated": raw, "ordinary": delta,
                "subtypes": subtypes.sorted(), "sourcePIDs": sources.sorted(),
                "continuousPoints": points, "steps": steps, "natural": Pointer.natural,
                "pinnedEvents": pinned]
            do {
                let data = try JSONSerialization.data(withJSONObject: result)
                try data.write(to: URL(fileURLWithPath: CommandLine.arguments[1]), options: .atomic)
                label.stringValue = chinese ? "检查完成，结果已保存。" : "Done. Results saved."
            } catch {
                label.stringValue = chinese ? "无法保存，请用新路径重试。" : "Could not save. Retry with a new path."
            }
        }
    }

    override func sendEvent(_ event: NSEvent) {
        defer { super.sendEvent(event) }
        guard !finished, let e = event.cgEvent else { return }
        switch e.type {
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            raw[0] += e.getDoubleValueField(Pointer.rawX)
            raw[1] += e.getDoubleValueField(Pointer.rawY)
            delta[0] += Int(e.getIntegerValueField(.mouseEventDeltaX))
            delta[1] += Int(e.getIntegerValueField(.mouseEventDeltaY))
            let now = ProcessInfo.processInfo.systemUptime
            if since == 0 { (pin, since) = (e.location, now) }
            if now - since < 2 {
                pinned += 1
                CGWarpMouseCursorPosition(pin)
                CGAssociateMouseAndMouseCursorPosition(1)
            }
        case .scrollWheel:
            if e.getIntegerValueField(.scrollWheelEventIsContinuous) == 1 {
                let sign = Pointer.natural ? -1 : 1
                let v = sign * Int(e.getIntegerValueField(.scrollWheelEventPointDeltaAxis1))
                let h = -sign * Int(e.getIntegerValueField(.scrollWheelEventPointDeltaAxis2))
                points[v > 0 ? "up":"down"]! += abs(v)
                points[h > 0 ? "right":"left"]! += abs(h)
            }
        case .leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseUp, .rightMouseUp, .otherMouseUp: break
        default: return
        }
        count += 1
        sources.insert(e.getIntegerValueField(.eventSourceUnixProcessID))
        subtypes.insert(e.getIntegerValueField(.mouseEventSubtype))
        let values = pointer.read(e, natural: Pointer.natural)
        for (key, value) in values {
            if key.page == 9 { if value == 1 { clicks.insert(key.usage) } }
            else if key.usage == 56 { steps[value > 0 ? "up":"down"]! += abs(value) }
            else if key.usage == 568 { steps[value > 0 ? "right":"left"]! += abs(value) }
            else { moved = true }
        }
        show(values.map { "\($0.page)/\($0.usage) = \($1)" }.joined(separator: "   "))
    }

    override func close() { NSApp.terminate(nil) }
}

@main struct TouchCheck {
    static func main() {
        guard CommandLine.arguments.count == 2 else { exit(2) }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let panel = Check(contentRect: NSRect(x: 0, y: 0, width: 580, height: 230),
                          styleMask: [.titled,.closable,.nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = chinese ? "键鼠切换触控检查" : "KM Switch touch check"
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.acceptsMouseMovedEvents = true
        let view = panel.contentView!
        view.addTrackingArea(NSTrackingArea(rect: view.bounds, options: [.activeAlways,.mouseMoved], owner: view))
        panel.label.frame = view.bounds.insetBy(dx: 24, dy: 30)
        panel.label.font = .systemFont(ofSize: 16)
        view.addSubview(panel.label)
        panel.show("")
        panel.center()
        panel.orderFrontRegardless()
        app.run()
    }
}
