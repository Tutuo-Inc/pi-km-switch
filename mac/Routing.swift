// All wire integers are big endian. Only one batch can be in flight.
struct Status {
    let generation: UInt32, slot: Int, mask: UInt8, refused: Int
    func connected(_ n: Int) -> Bool { mask & (1 << n) != 0 }

    // Only a switch requested on this Mac may redirect its subsequent input.
    func expected(current: Int, switching: Int) -> Bool {
        slot == (switching == 0 ? current : switching)
    }

    // This Mac and the connected computers form a ring in slot order.
    func walk(from slot: Int, _ steps: Int) -> Int {
        let ring = (1...5).filter { $0 == 1 || $0 == slot || connected($0) }
        let i = (ring.firstIndex(of: slot)! + steps) % ring.count
        return ring[i < 0 ? i + ring.count : i]
    }

    init?(_ bytes: [UInt8]) {
        guard bytes.count == 7, (1...5).contains(bytes[4]), bytes[6] <= 5 else { return nil }
        generation = bytes.prefix(4).reduce(0) { $0 << 8 | UInt32($1) }
        slot = Int(bytes[4])
        mask = bytes[5]
        refused = Int(bytes[6])
    }
}

struct Key: Hashable {
    let page: Int, usage: Int
    var motion: Bool { page == 1 && [48,49,56].contains(usage) || page == 12 && usage == 568 }
    var shiftOrCommand: Bool { page == 7 && [225,227,229,231].contains(usage) }
    var control: Bool { page == 7 && [224,228].contains(usage) }
    var option: Bool { page == 7 && [226,230].contains(usage) }
}

struct Routing {
    // Virtual key code (Carbon), keyboard usage (raw HID). Tab is index zero.
    static let shortcuts = [(48,43), (18,30), (19,31), (20,32), (21,33), (23,34)]
    // Carbon modifiers held at handoff still belong to local applications.
    var localModifiers = Set<Key>()
    private var held = [Key: Set<UInt>]()
    private var sent = Set<Key>(), pending = [Key]()
    private var events = [(Key,Int)](), motion = [Key:Int]()
    private var motionStart = 0.0
    var full: Bool { events.count > 96 }
    var dirty: Bool { !events.isEmpty || !motion.isEmpty }

    // A switch releases the old host. Physical ups still retire their old downs.
    mutating func switched() {
        sent.removeAll()
        pending.removeAll()
        events.removeAll()
        motion.removeAll()
    }

    mutating func input(_ device: UInt, _ k: Key, _ value: Int, _ now: Double) -> Int? {
        if k.motion {
            if now - motionStart > 0.05 { motion.removeAll() }
            if motion.isEmpty { motionStart = now }
            motion[k, default: 0] += Int(Int16(clamping: value))
            if k.page == 1 && k.usage != 56 { return nil }
        } else if value == 1 {
            guard held[k, default: []].insert(device).inserted, held[k]?.count == 1 else { return nil }
            if k.control || k.option {
                pending.append(k)
                return nil
            }
            if k.page == 7, (held.keys.contains(where: \.control) || localModifiers.contains(where: \.control)),
               (held.keys.contains(where: \.option) || localModifiers.contains(where: \.option)),
               !held.keys.contains(where: \.shiftOrCommand), !localModifiers.contains(where: \.shiftOrCommand),
               let target = Self.shortcuts.firstIndex(where: { $0.1 == k.usage }) {
                pending.removeAll()
                return target
            }
        } else {
            guard value == 0 else { return nil }
            localModifiers.remove(k)
            guard held[k]?.remove(device) != nil, held[k]?.isEmpty == true else { return nil }
            held[k] = nil
            if !pending.contains(k) && !sent.contains(k) { return nil }
        }
        // Hold potential shortcut modifiers until the first ordinary input.
        for mod in pending { events.append((mod,1)); sent.insert(mod) }
        pending.removeAll()
        if !k.motion {
            if value == 1 { sent.insert(k) } else { sent.remove(k) }
            events.append((k,value))
        }
        return nil
    }

    // A change of pointer source can strand a down on the old source.
    mutating func releaseButtons(_ now: Double, keeping mask: Int = 0) {
        for (key, devices) in held where key.page == 9 && mask & (1 << (key.usage-1)) == 0 {
            for device in devices { _ = input(device, key, 0, now) }
        }
    }

    // A device that left can no longer report its releases. A modifier not sent yet stays unsent.
    mutating func gone(_ device: UInt, _ now: Double) {
        localModifiers.removeAll()
        pending = pending.filter { held[$0] != [device] }
        for k in held.keys where held[k]?.contains(device) == true { _ = input(device, k, 0, now) }
    }

    mutating func packet(_ generation: UInt32, _ target: Int, _ now: Double) -> [UInt8] {
        var bytes = withUnsafeBytes(of: generation.bigEndian) { Array($0) }
        // Same-slot requests do not reset Router. Keep all outstanding releases
        // until a generation change confirms that the old host was released.
        if target != 0 { return bytes + [UInt8(clamping: target), 0] }
        if now - motionStart <= 0.05 { events.append(contentsOf: motion.map { ($0.key,$0.value) }) }
        motion.removeAll()
        bytes += [0, UInt8(clamping: events.count)]
        for (k,v) in events {
            bytes.append(UInt8(clamping: k.page))
            withUnsafeBytes(of: UInt16(clamping: k.usage).bigEndian) { bytes += $0 }
            withUnsafeBytes(of: Int16(clamping: v).bigEndian) { bytes += $0 }
        }
        events.removeAll()
        return bytes
    }
}
