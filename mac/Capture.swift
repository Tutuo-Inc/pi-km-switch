import Cocoa
import Carbon
import IOKit.hid
import IOKit.hidsystem

// How the Pi shows up on USB, see pi/gadget.sh.
let gadget = (vendor: 0x1d6b, product: 0x0104)

func permission() -> String? {
    if !AXIsProcessTrusted() { return ui("Allow KM Switch in Privacy & Security → Accessibility") }
    if IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) != kIOHIDAccessTypeGranted {
        return ui("Allow KM Switch in Privacy & Security → Input Monitoring")
    }
    return nil
}

final class Capture {
    let manager = IOHIDManagerCreate(nil, IOHIDManagerOptions.independentDevices.rawValue)
    var tap: CFMachPort?
    var began = UInt64.max
    var caps: Bool?, pointer = CGPoint.zero
    var system: io_connect_t = 0
    var devices = [IOHIDDevice](), letters = [IOHIDDevice: IOHIDElement]()
    var localKeys = Set<CGKeyCode>(), localButtons = Set<Int64>()

    private var touch = false, decoder = Pointer()
    private var natural = Pointer.natural

    func checkSurface() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleMultitouchDevice"))
        let present = service != 0
        if present {
            IOObjectRelease(service)
            natural = Pointer.natural
        }
        if present != touch {
            app.link?.routing.releaseButtons(ProcessInfo.processInfo.systemUptime)
            decoder = Pointer()
            touch = present
        }
    }

    private func point(_ event: CGEvent) {
        guard touch || hidden, app.returningUntil == nil, let link = app.link else { return }
        for (key, value) in decoder.read(event, natural: natural, wheels: hidden) {
            // Device pointers are nonzero. The tap combines all pointing devices.
            _ = link.routing.input(0, key, value, ProcessInfo.processInfo.systemUptime)
        }
        if link.routing.full { app.lost(ui("Input queue full")) }
    }

    // Escape even if raw HID fails or the modifiers predate capture. Software may press this, too: for
    // someone who controls this Mac from afar it is the only way back.
    private func escape(_ event: CGEvent) -> Bool {
        guard event.type == .keyDown, event.flags.contains([.maskControl,.maskAlternate]),
              event.flags.intersection([.maskShift,.maskCommand]).isEmpty,
              Routing.shortcuts.prefix(2).contains(where: {
                  $0.0 == Int(event.getIntegerValueField(.keyboardEventKeycode)) }),
              event.getIntegerValueField(.keyboardEventAutorepeat) == 0 else { return false }
        app.home("")
        return true
    }

    func start() -> Bool {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOHIDSystem"))
        guard service != 0 else { return false }
        defer { IOObjectRelease(service) }
        var lock = false
        guard IOServiceOpen(service, mach_task_self_, UInt32(kIOHIDParamConnectType), &system) == 0,
              IOHIDGetModifierLockState(system, Int32(kIOHIDCapsLockState), &lock) == 0 else { return false }
        caps = lock
        pointer = CGEvent(source: nil)?.location ?? .zero
        let matches = [(1,6), (1,2), (1,7), (12,1)].map {
            ["DeviceUsagePage": $0.0, "DeviceUsage": $0.1]
        }
        IOHIDManagerSetDeviceMatchingMultiple(manager, matches as CFArray)
        IOHIDManagerRegisterDeviceMatchingCallback(manager, { _,_,_,dev in app.capture?.add(dev) }, nil)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, { _,_,_,dev in app.capture?.remove(dev) }, nil)
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        guard IOHIDManagerOpen(manager, 0) == 0 else { return false }
        for dev in IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> ?? [] { add(dev) }
        // Some mice also claim keyboard conformance. Require actual typing keys.
        guard !letters.isEmpty else { return false }

        adopt()
        checkSurface()
        // Buttons 0 to 7. Remember releases still owed to the local Mac.
        for i in 0..<8 where NSEvent.pressedMouseButtons & (1 << i) != 0 { localButtons.insert(Int64(i)) }
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
            options: .defaultTap, eventsOfInterest: ~0, callback: { _,type,event,_ in
                guard let c = app.capture else { return Unmanaged.passUnretained(event) }
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    if !c.holding() { app.home(ui("Capture disabled")) }
                    return Unmanaged.passUnretained(event)
                }
                if app.side(event) { return nil }
                let key = CGKeyCode(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
                if c.escape(event) { return nil }
                if (type == .keyUp || type == .flagsChanged) && c.localKeys.remove(key) != nil {
                    return Unmanaged.passUnretained(event)
                }
                // Modifiers pass here even during secure input. Keep them in line with the other keys.
                if c.hidden, [.keyDown,.keyUp,.flagsChanged].contains(type) { return Unmanaged.passUnretained(event) }
                if [.leftMouseUp,.rightMouseUp,.otherMouseUp].contains(type),
                   c.localButtons.remove(event.getIntegerValueField(.mouseEventButtonNumber)) != nil {
                    return Unmanaged.passUnretained(event)
                }
                c.point(event)
                // The window server moves the pointer before any tap sees the event.
                if [.mouseMoved,.leftMouseDragged,.rightMouseDragged,.otherMouseDragged].contains(type) {
                    CGWarpMouseCursorPosition(c.pointer)
                    // After a warp macOS can freeze pointing devices for 0.25 seconds. Where the tap
                    // is the only source of movement, end that at once.
                    if c.touch || c.hidden { CGAssociateMouseAndMouseCursorPosition(1) }
                }
                return nil
            }, userInfo: nil) else { return false }
        tap = port
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, port, 0), .commonModes)
        began = mach_absolute_time()
        CGEvent.tapEnable(tap: port, enable: true)
        return CGEvent.tapIsEnabled(tap: port)
    }

    // Keys held right now went to local applications. Only their releases may pass the tap.
    func adopt() {
        localKeys = Set((0...127).filter { CGEventSource.keyState(.hidSystemState, key: $0) })
        localKeys.remove(57) // Caps Lock is latched, not a reliable physical down.
        for code in Key.sides.keys where localKeys.contains(CGKeyCode(code)) {
            app.link?.routing.localModifiers.insert(Key(virtual: code)!)
        }
    }

    // A busy Mac may pause the tap for a moment. Resume it; false means it is lost.
    func holding() -> Bool {
        guard let tap else { return false }
        if !CGEvent.tapIsEnabled(tap: tap) { CGEvent.tapEnable(tap: tap, enable: true) }
        return CGEvent.tapIsEnabled(tap: tap)
    }

    // Secure input that began before KM Switch came to the front hides the keyboards until it ends, and
    // with them any mouse that also claims to be a keyboard. Secure input alone says little, so try.
    private var unreadable: Bool {
        guard IsSecureEventInputEnabled() else { return false }
        let value = UnsafeMutablePointer<Unmanaged<IOHIDValue>>.allocate(capacity: 1)
        defer { value.deallocate() }
        return letters.contains { IOHIDDeviceGetValue($0.key, $0.value, value) == kIOReturnNotPermitted }
    }

    // Then all input comes as events: the pointer through the tap, and keystrokes the way macOS hands
    // them to the front program, which is us.
    private(set) var hidden = false

    func look() {
        guard unreadable != hidden else { return }
        hidden.toggle()
        natural = Pointer.natural
        // Neither way reports the releases of what the other one saw pressed.
        app.link?.routing.letGo(ProcessInfo.processInfo.systemUptime)
        adopt()
    }

    func typed(_ event: NSEvent) {
        look() // Secure input may have begun since the last time.
        let code = Int(event.keyCode)
        guard let original = event.cgEvent, !escape(original), hidden, Pointer.real(original),
              event.type == .flagsChanged || !event.isARepeat, let key = Key(virtual: code) else { return }
        if code == 57 { // One event each time the lock changes. macOS ignores shorter presses than this.
            take(1, key, 1)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                if app.capture === self { self.take(1, key, 0) }
            }
            return
        }
        let down = event.type == .flagsChanged ? event.modifierFlags.rawValue & Key.sides[code, default: 0] != 0
                                               : event.type == .keyDown
        if !down { localKeys.remove(CGKeyCode(code)) }
        take(1, key, down ? 1 : 0)
    }

    private func take(_ device: UInt, _ key: Key, _ value: Int) {
        guard app.returningUntil == nil, let link = app.link else { return }
        if let n = link.routing.input(device, key, value, ProcessInfo.processInfo.systemUptime) {
            if n < 2 {
                // Let the tap swallow this same key-down first. Raw fallback
                // still works if another tap consumed the CG event.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) {
                    if app.capture === self { app.home("") }
                }
            } else { app.choose(n) }
        } else if link.routing.full { app.lost(ui("Input queue full")) }
    }

    // Discover through the manager, open only individually vetted physical devices.
    func add(_ dev: IOHIDDevice) {
        func prop(_ name: String) -> AnyObject? { IOHIDDeviceGetProperty(dev, name as CFString) }
        guard !devices.contains(dev), let transport = prop("Transport") as? String,
              !transport.isEmpty, transport != "Virtual", prop("VirtualHIDevice") as? Bool != true,
              !(prop("VendorID") as? Int == gadget.vendor && prop("ProductID") as? Int == gadget.product),
              IOHIDDeviceOpen(dev, 0) == 0 else { return }
        devices.append(dev)
        let letter = ["UsagePage": 7, "Usage": 4] as CFDictionary
        letters[dev] = (IOHIDDeviceCopyMatchingElements(dev, letter, 0) as? [IOHIDElement])?.first
        IOHIDDeviceRegisterInputValueCallback(dev, { _,result,_,value in
            guard result == 0 else { app.lost(ui("Cannot read input")); return }
            let d = IOHIDElementGetDevice(IOHIDValueGetElement(value))
            guard app.returningUntil == nil, let c = app.capture, c.devices.contains(d),
                  IOHIDValueGetTimeStamp(value) >= c.began
            else { return }
            let e = IOHIDValueGetElement(value)
            let k = Key(page: Int(IOHIDElementGetUsagePage(e)), usage: Int(IOHIDElementGetUsage(e)))
            // Keyboard usages from 4, buttons 1 to 8, consumer usages, and the wheels.
            guard k.page == 7 && (4...255).contains(k.usage) || k.page == 9 && (1...8).contains(k.usage)
                    || k.page == 12 && (1...0x3ff).contains(k.usage) || k.motion,
                  !k.motion || IOHIDElementIsRelative(e), IOHIDValueGetLength(value) <= 4 else { return }
            // The tap supplies the pointer then, see point().
            if k.page == 9 || k.motion, c.hidden || c.touch && ![56,568].contains(k.usage) { return }
            if app.sideButtons && k.page == 9 && (4...5).contains(k.usage) { return } // The tap has these.
            c.take(UInt(bitPattern: Unmanaged.passUnretained(d).toOpaque()), k, IOHIDValueGetIntegerValue(value))
        }, nil)
        IOHIDDeviceScheduleWithRunLoop(dev, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
    }

    // Wireless keyboards and mice leave when they sleep and return through add().
    // Forwarding goes on, and the tap keeps their first strokes away from this Mac.
    func remove(_ dev: IOHIDDevice) {
        guard let i = devices.firstIndex(of: dev) else { return }
        let gone = devices.remove(at: i), time = ProcessInfo.processInfo.systemUptime
        app.link?.routing.gone(UInt(bitPattern: Unmanaged.passUnretained(gone).toOpaque()), time)
        // Events do not tell which keyboard they came from.
        if letters.removeValue(forKey: gone) != nil { app.link?.routing.gone(1, time) }
        if (touch || hidden) && IOHIDDeviceConformsTo(gone, 1, 2) {
            // An unrelated wireless mouse can sleep during a trackpad drag.
            app.link?.routing.releaseButtons(time, keeping: NSEvent.pressedMouseButtons)
        }
        release(gone)
    }

    private func release(_ dev: IOHIDDevice) {
        IOHIDDeviceUnscheduleFromRunLoop(dev, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        IOHIDDeviceClose(dev, 0)
    }

    func stop() {
        if let tap { CFMachPortInvalidate(tap) }
        CGAssociateMouseAndMouseCursorPosition(1) // Ends the short freeze after a warp.
        IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        IOHIDManagerClose(manager, 0)
        devices.forEach(release)
        if system != 0 {
            if let caps { IOHIDSetModifierLockState(system, Int32(kIOHIDCapsLockState), caps) }
            IOServiceClose(system)
        }
    }
}
