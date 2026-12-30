import CoreGraphics
import Foundation

struct Pointer {
    // The process that input has to come from. Zero is hardware. Tests ask for their own.
    static var origin: Int64 = 0
    static func real(_ event: CGEvent) -> Bool { event.getIntegerValueField(.eventSourceUnixProcessID) == origin }

    static let rawX = CGEventField(rawValue: 170)!, rawY = CGEventField(rawValue: 171)!
    static var natural: Bool {
        UserDefaults.standard.object(forKey: "com.apple.swipescrolldirection") as? Bool ?? true
    }

    // The back and forward buttons: -1 and 1 when pressed, 0 when released.
    static func side(_ event: CGEvent) -> Int? {
        let button = event.getIntegerValueField(.mouseEventButtonNumber)
        guard event.type == .otherMouseDown || event.type == .otherMouseUp, button == 3 || button == 4,
              real(event) else { return nil }
        return event.type == .otherMouseUp ? 0 : button == 4 ? 1 : -1
    }

    private var x = 0.0, y = 0.0
    private var vertical: Int64 = 0, horizontal: Int64 = 0

    mutating func read(_ event: CGEvent, natural: Bool, wheels: Bool = false) -> [(Key, Int)] {
        guard Self.real(event) else { return [] }
        switch event.type {
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            // Cursor deltas include our warps. Keep fractional device movement.
            x += event.getDoubleValueField(Self.rawX)
            y += event.getDoubleValueField(Self.rawY)
            let dx = x.rounded(), dy = y.rounded()
            x -= dx
            y -= dy
            return [(Key(page: 1, usage: 48), Int(dx)), (Key(page: 1, usage: 49), Int(dy))]
                .filter { $0.1 != 0 }
        case .leftMouseDown, .rightMouseDown, .otherMouseDown,
             .leftMouseUp, .rightMouseUp, .otherMouseUp:
            let button = event.getIntegerValueField(.mouseEventButtonNumber)
            guard (0..<8).contains(button) else { return [] }
            let down = [.leftMouseDown,.rightMouseDown,.otherMouseDown].contains(event.type)
            return [(Key(page: 9, usage: Int(button)+1), down ? 1 : 0)]
        case .scrollWheel:
            // With natural scrolling off CG counts up and left. AC Pan counts right.
            let sign: Int64 = natural ? -1 : 1
            guard event.getIntegerValueField(.scrollWheelEventIsContinuous) == 1 else {
                guard wheels else { return [] } // Raw HID has them.
                return [(Key(page: 1, usage: 56), Int(sign * event.getIntegerValueField(.scrollWheelEventDeltaAxis1))),
                        (Key(page: 12, usage: 568), Int(-sign * event.getIntegerValueField(.scrollWheelEventDeltaAxis2)))]
                    .filter { $0.1 != 0 }
            }
            vertical += sign * event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1)
            horizontal -= sign * event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2)
            defer { vertical %= 10; horizontal %= 10 }
            return [(Key(page: 1, usage: 56), Int(vertical/10)),
                    (Key(page: 12, usage: 568), Int(horizontal/10))].filter { $0.1 != 0 }
        default:
            return []
        }
    }
}
