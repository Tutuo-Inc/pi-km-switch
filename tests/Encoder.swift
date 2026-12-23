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
              status.connected(3), !status.connected(2), Status([0]) == nil else { exit(2) }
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
