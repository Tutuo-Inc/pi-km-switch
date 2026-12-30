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

    // Keyboard usages of the virtual key codes 0 to 127. Zero: none.
    static let usages: [UInt8] = [
        4,22,7,9,11,10,29,27,6,25,100,5,20,26,8,21,     28,23,30,31,32,33,35,34,46,38,36,45,37,39,48,18,
        24,47,12,19,40,15,13,52,14,51,49,54,56,17,16,55, 43,44,53,42,0,41,231,227,225,57,226,224,229,230,228,0,
        108,99,0,85,0,87,0,83,128,129,127,84,88,0,86,109, 110,103,98,89,90,91,92,93,94,95,111,96,97,137,135,133,
        62,63,64,60,65,66,145,68,144,104,107,105,0,67,101,69, 0,106,73,74,75,76,61,77,59,78,58,80,79,81,82,0]
    // Which side of a modifier is down, by virtual key code (NX_DEVICE masks).
    static let sides: [Int: UInt] = [59: 1, 56: 2, 60: 4, 55: 8, 54: 0x10, 58: 0x20, 61: 0x40, 62: 0x2000]
}

extension Key {
    init?(virtual code: Int) {
        guard Self.usages.indices.contains(code), Self.usages[code] != 0 else { return nil }
        self.init(page: 7, usage: Int(Self.usages[code]))
    }
}

// How long another program was in front during secure input. It gets the keystrokes then. Short visits add
// up until there were none for three seconds.
struct Stray {
    private(set) var total = 0.0
    private var out = false, last: Double?, seen = 0.0

    // True when a visit begins or ends. It may have begun right after the last look.
    mutating func update(_ now: Double, _ other: Bool) -> Bool {
        if other {
            total += now - (last ?? now)
            seen = now
        } else if now - seen > 3 { total = 0 }
        last = now
        defer { out = other }
        return other != out
    }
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

    // Everything at once, when input starts to come another way. A modifier not sent yet stays unsent.
    mutating func letGo(_ now: Double) {
        localModifiers.removeAll()
        pending.removeAll()
        for (key, devices) in held { for device in devices { _ = input(device, key, 0, now) } }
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
