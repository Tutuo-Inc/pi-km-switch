import Foundation

struct Computer: Equatable {
    enum State { case connected, offline, broken }
    let number: Int, address: String, name: String, mac: Bool?, state: State
}

// What the Pi last said. Each call takes up to some seconds, so `km` runs in the background.
// Everything else here belongs to the main thread.
final class Pi {
    struct Reply: Decodable {
        let bluez: Bool, hosts: [String: [String]], connected: [Int]
        let pairing: Int?, passkey_requested: Bool
        let types: [String: String]?, repair: [Int]?, seconds: Int?, failed: Bool?, paired: Int? // Missing on an older Pi.
    }
    enum Problem { case unplugged, silent, starting, outdated }

    let attached: () -> Bool
    var changed = {}
    private(set) var reply: Reply?, problem: Problem?
    private(set) var pending = 0, misses = 0
    // A command after which a number can mean another computer has no newer status yet.
    private(set) var unsure = false
    private var cancels = 0, changing = 0
    // Ending pairing mode can take long and changes no number, so nothing waits for it.
    var busy: Bool { pending > cancels }
    // Nothing may act on a number while the list may be old.
    var stale: Bool { busy || unsure }
    // Where Tab goes from this Mac: 0 until a computer was used, nil once that one was removed.
    private var last: Int? = 0
    var back: Int? { last == 0 ? computers.first?.number ?? 2 : last }
    func used(_ n: Int) { last = n }
    private(set) var open = false // Pairing mode, from asking for it until the Pi says that it ended.
    private var asked = 0, shown = 0, polls = 0
    private let commands = DispatchQueue(label: "km") // In order: a cancel must follow its pair.

    init(attached: @escaping () -> Bool) { self.attached = attached }

    var computers: [Computer] {
        guard let r = reply else { return [] }
        return (2...5).compactMap { n in
            guard let host = r.hosts[String(n)], let address = host.first, let label = host.last else { return nil }
            return Computer(number: n, address: address, name: label.isEmpty ? ui("Slot ") + String(n) : label,
                            mac: r.types?[String(n)].map { $0 == "mac" },
                            state: r.connected.contains(n) ? .connected : r.repair?.contains(n) == true ? .broken : .offline)
        }
    }
    func computer(_ n: Int) -> Computer? { computers.first { $0.number == n } }

    private static func run(_ command: String, _ line: String?) -> String {
        let task = Process(), input = Pipe(), output = Pipe()
        task.executableURL = URL(fileURLWithPath: Link.ssh)
        task.arguments = [command]
        task.standardInput = input
        task.standardOutput = output
        task.standardError = FileHandle.nullDevice
        do { try task.run() } catch { return "" }
        if let line { try? input.fileHandleForWriting.write(contentsOf: Data((line + "\n").utf8)) }
        try? input.fileHandleForWriting.close()
        return String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    }

    // Unless one is already under way.
    func poll() { if polls == 0 && !busy { refresh() } }

    // What the app has to learn even with no window open. Pairing can end with a computer in place.
    func catchUp() { if reply == nil || unsure || open { poll() } }

    // Asks for a status once everything waiting in line has been done.
    func settle(then: @escaping () -> Void) {
        commands.async {
            DispatchQueue.main.async { self.pending > 0 ? self.settle(then: then) : self.refresh(then: then) }
        }
    }

    func refresh(then: @escaping () -> Void = {}) {
        asked += 1
        let n = asked
        guard attached() else { take(n, ""); then(); return }
        polls += 1
        DispatchQueue.global().async {
            let text = Pi.run("kmctl status", nil)
            DispatchQueue.main.async {
                self.polls -= 1
                // A command under way brings a newer one.
                if !self.busy { self.take(n, text) }
                then()
            }
        }
    }

    // Names and digits go through standard input, never through arguments. The new status comes back
    // with the answer, so that a number never keeps the name of its former computer.
    func send(_ command: String, then: @escaping (Bool) -> Void = { _ in }) {
        let cancel = command == "cancel"
        let renumbers = ["pair ", "forget ", "move "].contains { command.hasPrefix($0) }
        pending += 1
        if cancel { cancels += 1 }
        if renumbers { (changing, unsure) = (changing + 1, true) }
        if command.hasPrefix("pair ") { open = true }
        asked += 1
        let early = asked // A cancel can take long: statuses asked for meanwhile are newer than the one it brings.
        changed()
        commands.async {
            // Asked now, not when queued: the cable may have gone while an earlier command ran.
            let text = self.attached() ? Pi.run("kmctl - && kmctl status", command) : ""
            DispatchQueue.main.async {
                let ok = text.hasPrefix("\"ok\"")
                self.pending -= 1
                if cancel { self.cancels -= 1 }
                if renumbers { self.changing -= 1 }
                self.asked += 1 // Statuses asked for earlier may be older than this change.
                if ok {
                    self.take(cancel ? early : self.asked, text)
                    // Who paired last is not in yet.
                    if cancel && self.open && self.pending == 0 { self.refresh() }
                } else {
                    self.shown = self.asked
                    self.changed()
                    self.refresh()
                }
                then(ok)
            }
        }
    }

    func cancel(_ attempts: Int = 3) {
        send("cancel") { if !$0 && attempts > 1 && self.attached() { self.cancel(attempts - 1) } }
    }

    // Only when quitting, with this Mac back in control: wait, or pairing could stay open.
    func finish() {
        guard open, attached() else { return }
        let done = DispatchSemaphore(value: 0)
        commands.async {
            _ = Pi.run("kmctl -", "cancel")
            done.signal()
        }
        _ = done.wait(timeout: .now() + 8)
    }

    private func take(_ n: Int, _ text: String) {
        guard n > shown else { return }
        shown = n
        let line = text.split(separator: "\n").last.map { Data($0.utf8) } ?? Data()
        if let new = try? JSONDecoder().decode(Reply.self, from: line) {
            let old = computers
            (reply, misses) = (new, 0)
            if changing == 0 { unsure = false }
            // Follow the computer used last to its new number.
            if let n = last, n != 0 {
                if let address = old.first(where: { $0.number == n })?.address {
                    last = computers.first { $0.address == address }?.number
                } else { last = computer(n)?.number }
            }
            if pending == 0 && new.pairing == nil { open = false }
            problem = new.types == nil ? .outdated : new.bluez ? nil : .starting
        } else {
            misses += 1
            if !attached() { problem = .unplugged }
            else if misses > 1 || reply == nil || problem == .unplugged { problem = .silent }
        }
        changed()
    }
}
