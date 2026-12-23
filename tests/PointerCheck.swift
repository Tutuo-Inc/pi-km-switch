import Cocoa

// Pointer on synthetic events built in memory. Nothing is posted.
@main
struct PointerCheck {
    // Fixed exit codes, never format an input value on failure.
    static func main() {
        var code: Int32 = 0
        func expect(_ ok: Bool, _ n: Int32) { if !ok && code == 0 { code = n } }
        // Each want entry is (page, usage, value).
        func same(_ got: [(Key, Int)], _ want: [(Int, Int, Int)]) -> Bool {
            got.count == want.count && zip(got, want).allSatisfy { pair in
                pair.0.0.page == pair.1.0 && pair.0.0.usage == pair.1.1 && pair.0.1 == pair.1.2
            }
        }
        func move(_ x: Int64, _ y: Int64, pid: Int64 = 0) -> CGEvent {
            let event = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved,
                                mouseCursorPosition: .zero, mouseButton: .left)!
            event.setIntegerValueField(Pointer.rawX, value: x)
            event.setIntegerValueField(Pointer.rawY, value: y)
            event.setIntegerValueField(.eventSourceUnixProcessID, value: pid)
            return event
        }
        func button(_ type: CGEventType, _ number: Int64) -> CGEvent {
            let named: CGMouseButton = number == 0 ? .left : number == 1 ? .right : .center
            let event = CGEvent(mouseEventSource: nil, mouseType: type,
                                mouseCursorPosition: .zero, mouseButton: named)!
            event.setIntegerValueField(.mouseEventButtonNumber, value: number)
            event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
            return event
        }
        func scroll(_ vertical: Int64, _ horizontal: Int64, continuous: Bool = true, pid: Int64 = 0) -> CGEvent {
            let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                wheel1: 0, wheel2: 0, wheel3: 0)!
            event.setIntegerValueField(.scrollWheelEventIsContinuous, value: continuous ? 1 : 0)
            event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: vertical)
            event.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: horizontal)
            event.setIntegerValueField(.eventSourceUnixProcessID, value: pid)
            return event
        }

        // Movement is the unaccelerated delta, for both axes, and zero is not sent.
        var pointer = Pointer()
        expect(same(pointer.read(move(3, -2), natural: false), [(1, 48, 3), (1, 49, -2)]), 1)
        expect(same(pointer.read(move(0, 7), natural: false), [(1, 49, 7)]), 2)
        // Software makes events with a process ID. Those never count.
        expect(pointer.read(move(3, 3, pid: 42), natural: false).isEmpty, 3)
        expect(pointer.read(scroll(10, 0, pid: 42), natural: true).isEmpty, 4)
        // Buttons 0 to 7 become usages 1 to 8, buttons 8 and up are ignored.
        expect(same(pointer.read(button(.leftMouseDown, 0), natural: false), [(9, 1, 1)]), 5)
        expect(same(pointer.read(button(.leftMouseUp, 0), natural: false), [(9, 1, 0)]), 6)
        expect(same(pointer.read(button(.rightMouseDown, 1), natural: false), [(9, 2, 1)]), 7)
        expect(same(pointer.read(button(.otherMouseDown, 7), natural: false), [(9, 8, 1)]), 8)
        expect(pointer.read(button(.otherMouseDown, 8), natural: false).isEmpty, 9)
        // Back and forward can switch computers. The middle button cannot, nor can software.
        expect(Pointer.side(button(.otherMouseDown, 3)) == -1, 21)
        expect(Pointer.side(button(.otherMouseDown, 4)) == 1, 22)
        expect(Pointer.side(button(.otherMouseUp, 3)) == 0 && Pointer.side(button(.otherMouseUp, 4)) == 0, 23)
        expect(Pointer.side(button(.otherMouseDown, 2)) == nil && Pointer.side(button(.leftMouseDown, 0)) == nil, 24)
        let posted = button(.otherMouseDown, 4)
        posted.setIntegerValueField(.eventSourceUnixProcessID, value: 42)
        expect(Pointer.side(posted) == nil, 25)
        // Keys and other events do not reach the pointer.
        let key = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true)!
        expect(pointer.read(key, natural: false).isEmpty, 10)

        // Continuous scrolling: about ten points make a line, the rest waits for the next event.
        pointer = Pointer()
        expect(pointer.read(scroll(4, 0), natural: false).isEmpty, 11)
        expect(pointer.read(scroll(4, 0), natural: false).isEmpty, 12)
        expect(same(pointer.read(scroll(4, 0), natural: false), [(1, 56, 1)]), 13)
        expect(same(pointer.read(scroll(8, 0), natural: false), [(1, 56, 1)]), 14)
        expect(same(pointer.read(scroll(0, -25), natural: false), [(12, 568, 2)]), 15)
        expect(same(pointer.read(scroll(0, -5), natural: false), [(12, 568, 1)]), 16)
        // Ordinary wheels still come from raw HID, so their scroll events are not counted here.
        expect(pointer.read(scroll(0, 30, continuous: false), natural: false).isEmpty, 17)

        // Natural scrolling turns continuous deltas around, to what a turned wheel sends.
        pointer = Pointer()
        expect(same(pointer.read(scroll(10, 0), natural: true), [(1, 56, -1)]), 18)
        expect(same(pointer.read(scroll(0, 10), natural: true), [(12, 568, 1)]), 19)
        expect(same(pointer.read(scroll(-20, 0), natural: false), [(1, 56, -2)]), 20)

        exit(code)
    }
}
