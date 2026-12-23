import Foundation

@main
struct LinkCheck {
    static func main() {
        signal(SIGPIPE, SIG_IGN)
        // Slots 3 and 4 connected, then none.
        let two = Status([0, 0, 0, 1, 1, 0b11000, 0])!, none = Status([0, 0, 0, 1, 1, 0, 0])!
        guard two.walk(from: 1, 1) == 3, two.walk(from: 3, 1) == 4, two.walk(from: 4, 1) == 1,
              two.walk(from: 1, -1) == 4, two.walk(from: 1, 5) == 4, two.walk(from: 1, -4) == 4,
              two.walk(from: 2, 0) == 2, two.walk(from: 2, 1) == 3,
              none.walk(from: 1, 1) == 1, none.walk(from: 4, 1) == 1 else { exit(9) }
        // The child only sees synthetic input. First poll answers, second stalls.
        guard let link = Link(["/bin/sh", "-c",
            #"printf '\000\000\000\001\003\030\000'; exec /bin/sleep 2"#])
        else { exit(1) }
        defer { link.close() }
        do {
            _ = try link.poll(1)
            for _ in 0..<1000 {
                if let s = try link.poll(1.3) { link.generation = s.generation; break }
                usleep(1000)
            }
            guard link.generation == 1 else { exit(2) }
            _ = link.routing.input(1, Key(page: 7, usage: 4), 1, 1)
            _ = try link.poll(1.31)
            _ = try link.poll(1.4)
        } catch { exit(8) }
        do {
            _ = try link.poll(2.4)
            exit(3)
        } catch Link.Failure.timeout {} catch { exit(4) }
        guard let eof = Link(["/usr/bin/true"]) else { exit(5) }
        defer { eof.close() }
        do {
            for _ in 0..<1000 { _ = try eof.poll(1); usleep(1000) }
            exit(6)
        } catch Link.Failure.disconnected {} catch { exit(7) }
    }
}
