import Foundation

@main
struct Encoder {
    // Fixed exit codes, never format an input value on failure.
    static func main() {
        var route = Routing()
        let ctrl = Key(page: 7, usage: 224), alt = Key(page: 7, usage: 226)
        let button = Key(page: 9, usage: 1), x = Key(page: 1, usage: 48)
        func input(_ key: Key, _ v: Int, _ id: UInt = 1, _ action: Int? = nil) {
            if route.input(id, key, v, 0) != action { exit(1) }
        }
        func send(_ generation: UInt32, _ target: Int = 0) {
            FileHandle.standardOutput.write(Data(route.packet(generation, target, 0)))
        }
        guard let status = Status([0,0,1,2,3,24,0]), status.generation == 258,
              status.expected(current: 3, switching: 0), status.expected(current: 4, switching: 3),
              !status.expected(current: 4, switching: 0), !status.expected(current: 4, switching: 5),
              status.connected(3), !status.connected(2), Status([0]) == nil else { exit(2) }
        // Additional modifiers belong to the remote application.
        for usage in [225,227,229,231] {
            for digit in [30,32,43] {
                var chord = Routing()
                for u in [usage,224,226,digit] {
                    if chord.input(1, Key(page: 7, usage: u), 1, 0) != nil { exit(16) }
                }
                if chord.packet(0,0,0).count != 26 { exit(17) }
            }
        }
        route.localModifiers = [ctrl, alt]
        input(Key(page: 7, usage: 30), 1, 1, 1)
        input(ctrl, 0)
        input(alt, 0)
        if route.dirty || !route.localModifiers.isEmpty { exit(8) }
        input(button, 0) // held before capture
        input(ctrl, 1)
        input(alt, 1)
        input(x, 123)
        input(Key(page: 7, usage: 43), 1, 1, 0)
        input(ctrl, 0)
        input(alt, 0)
        if route.packet(0,0,0.1).count != 6 { exit(3) }
        input(button, 1)
        input(button, 1, 2)
        if route.packet(0,0,0).count != 11 { exit(4) }
        input(button, 0)
        if route.dirty { exit(5) }
        input(button, 0, 2)
        if route.packet(0,3,0).count != 6 || route.packet(0,0,0).count != 11 { exit(6) }
        input(button, 1)
        route.switched()
        input(button, 0)
        if route.dirty { exit(7) }
        input(button, 1)
        route.gone(1, 0) // asleep with the button down
        if route.packet(0,0,0).count != 16 { exit(9) }
        route.gone(1, 0)
        input(button, 0)
        if route.dirty { exit(10) }
        route.localModifiers = [ctrl, alt]
        route.gone(1, 0) // switched off with the shortcut still down
        if !route.localModifiers.isEmpty { exit(11) }
        input(alt, 1)
        route.gone(1, 0) // a lone Option would open a menu on Windows
        input(alt, 0)
        if route.dirty { exit(18) }
        input(button, 1)
        input(ctrl, 1)
        route.gone(1, 0)
        guard route.packet(0,0,0).dropFirst(6).elementsEqual([9,0,1,0,1, 9,0,1,0,0]) else { exit(19) }

        let iso = Key(page: 7, usage: 50), eighth = Key(page: 9, usage: 8)
        input(iso,1,1)
        input(eighth,1,3)
        input(iso,1,2)
        input(button,1,4)
        input(x,15,3)
        input(x,-10,4)
        route.gone(1,0)
        guard route.packet(0,0,0).dropFirst(6).elementsEqual([
            7,0,50,0,1, 9,0,8,0,1, 9,0,1,0,1, 1,0,48,0,5]) else { exit(12) }
        route.releaseButtons(0, keeping: 1)
        guard route.packet(0,0,0).suffix(5).elementsEqual([9,0,8,0,0]) else { exit(13) }
        route.releaseButtons(0)
        guard route.packet(0,0,0).suffix(5).elementsEqual([9,0,1,0,0]) else { exit(15) }
        input(iso,0,2)
        guard route.packet(0,0,0).suffix(5).elementsEqual([7,0,50,0,0]) else { exit(14) }
        input(button,1,5)
        input(alt,1)
        route.letGo(0) // Option would change where a drag ends up
        guard route.packet(0,0,0).dropFirst(6).elementsEqual([9,0,1,0,1, 9,0,1,0,0]) else { exit(20) }
        input(alt,0)
        input(button,0,5)
        if route.dirty { exit(21) }

        // Another program in front of this one, for so long and so often. When is it too much?
        func limit(_ visit: Double, every period: Double) -> Double? {
            var stray = Stray()
            for time in stride(from: 0, to: 60, by: 0.004) {
                _ = stray.update(1000 + time, time.truncatingRemainder(dividingBy: period) < visit)
                if stray.total > 0.3 { return time }
            }
            return nil
        }
        guard let once = limit(60, every: 60), once < 0.35, let fight = limit(0.19, every: 0.2), fight < 0.5,
              let nagging = limit(0.01, every: 0.2), nagging < 10, limit(0.05, every: 4) == nil else { exit(22) }

        for slot in [3,4] {
            let epoch = UInt32(slot - 2)
            send(epoch - 1, slot)
            route.switched()
            for usage in [227,226,231,230,4] {
                let k = Key(page: 7, usage: usage)
                input(k,1)
                input(k,0)
            }
            input(button,1)
            input(x,200)
            input(x,120)
            input(Key(page: 12, usage: 233),1)
            send(epoch)
            if slot == 3 {
                input(Key(page: 12, usage: 233),0)
                input(button,0)
                send(epoch)
            }
        }
    }
}
