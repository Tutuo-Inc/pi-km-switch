import Foundation

final class Link {
    private let process = Process(), input = Pipe(), output = Pipe()
    private var reply = [UInt8]()
    private var waiting = false, sent = 0.0
    var generation: UInt32?
    private(set) var status: Status?
    var target = 0
    var switching = 0
    var routing = Routing()

    static var ssh: String { Bundle.main.bundlePath + "/Contents/Resources/km" }

    init?(_ command: [String] = [Link.ssh, "/usr/bin/python3 -B /opt/km/feed.py"]) {
        guard let path = command.first else { return nil }
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = Array(command.dropFirst())
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        for handle in [input.fileHandleForWriting, output.fileHandleForReading] {
            guard fcntl(handle.fileDescriptor, F_SETFL, O_NONBLOCK) == 0 else { return nil }
        }
        do { try process.run() } catch { return nil }
    }

    var alive: Bool { process.isRunning }

    func close() {
        try? input.fileHandleForWriting.close()
        try? output.fileHandleForReading.close()
        if process.isRunning { process.terminate() }
    }

    enum Failure: Error { case disconnected, timeout }

    func poll(_ now: Double) throws -> Status? {
        guard process.isRunning else { throw Failure.disconnected }
        if generation != nil && now - sent >= 1 { throw Failure.timeout }
        if waiting {
            guard now - sent < 4 else { throw Failure.timeout }
            var buffer = [UInt8](repeating: 0, count: 7)
            let size = read(output.fileHandleForReading.fileDescriptor, &buffer, 7 - reply.count)
            if size == -1 && (errno == EAGAIN || errno == EINTR) { return nil }
            guard size > 0 else { throw Failure.disconnected }
            reply += buffer.prefix(size)
            guard reply.count == 7 else { return nil }
            guard let status = Status(reply) else { throw Failure.disconnected }
            if generation == nil { sent = now } // SSH setup has a separate deadline.
            waiting = false
            reply.removeAll()
            self.status = status
            return status
        }
        if generation != nil && target == 0 && !routing.dirty && now - sent < 0.032 { return nil }
        switching = generation == nil ? 0 : target
        if switching != 0 { target = 0 }
        let bytes = routing.packet(generation ?? 0, switching, now)
        // <= PIPE_BUF. A full pipe means the relay is unhealthy.
        guard write(input.fileHandleForWriting.fileDescriptor, bytes, bytes.count) == bytes.count
        else { throw Failure.disconnected }
        waiting = true
        sent = now
        return nil
    }
}
