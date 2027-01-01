import AppIntents
import Darwin
import Foundation

/// Diagnostic: which of this iPhone's own addresses lockdownd answers on. It
/// sends only `QueryType`, which needs no pairing, and reports interface names
/// and kinds, never addresses.
enum ConnectionProbe {

    private struct Target {
        let label: String
        let address: in6_addr
        let scope: UInt32
    }

    static func run() -> String {
        let targets = targets()
        var lines: [String] = []
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: targets.count * 2) { i in
            let target = targets[i / 2]
            let bound = i % 2 == 0
            let line = "\(target.label) \(bound ? "lo0" : "plain"): \(ask(target, bound: bound))"
            lock.lock()
            lines.append(line)
            lock.unlock()
        }
        return lines.isEmpty ? "no addresses" : lines.sorted().joined(separator: "\n")
    }

    private static func targets() -> [Target] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }

        var found: [Target] = []
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            guard let sa = pointer.pointee.ifa_addr else { continue }
            let name = String(cString: pointer.pointee.ifa_name)
            if name.hasPrefix("lo") { continue }

            if sa.pointee.sa_family == sa_family_t(AF_INET) {
                let v4 = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
                var mapped = in6_addr()
                withUnsafeMutableBytes(of: &mapped) { bytes in
                    bytes[10] = 0xff
                    bytes[11] = 0xff
                    withUnsafeBytes(of: v4) {
                        UnsafeMutableRawBufferPointer(rebasing: bytes[12..<16]).copyMemory(from: $0)
                    }
                }
                found.append(Target(label: "\(name) v4", address: mapped, scope: 0))
            } else if sa.pointee.sa_family == sa_family_t(AF_INET6) {
                let v6 = sa.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee }
                var address = v6.sin6_addr
                var scope: UInt32 = 0
                var linkLocal = false
                withUnsafeMutableBytes(of: &address) { bytes in
                    if bytes[0] == 0xfe && (bytes[1] & 0xc0) == 0x80 {
                        linkLocal = true
                        // The kernel hands these out with the scope inside.
                        bytes[2] = 0
                        bytes[3] = 0
                    }
                }
                if linkLocal { scope = if_nametoindex(name) }
                found.append(Target(label: "\(name) v6\(linkLocal ? "-link" : "")",
                                    address: address, scope: scope))
            }
        }
        return found
    }

    private static func ask(_ target: Target, bound: Bool) -> String {
        let fd = socket(AF_INET6, SOCK_STREAM, 0)
        guard fd >= 0 else { return "socket \(errno)" }
        defer { close(fd) }

        var off: Int32 = 0
        _ = setsockopt(fd, IPPROTO_IPV6, IPV6_V6ONLY, &off, socklen_t(MemoryLayout<Int32>.size))
        var on: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        if bound {
            var lo = if_nametoindex("lo0")
            guard setsockopt(fd, IPPROTO_IPV6, IPV6_BOUND_IF, &lo,
                             socklen_t(MemoryLayout<UInt32>.size)) == 0 else { return "bind \(errno)" }
        }

        var destination = sockaddr_in6()
        destination.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        destination.sin6_family = sa_family_t(AF_INET6)
        destination.sin6_port = UInt16(62078).bigEndian
        destination.sin6_addr = target.address
        destination.sin6_scope_id = target.scope

        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        let started = withUnsafePointer(to: &destination) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size))
            }
        }
        if started != 0 {
            guard errno == EINPROGRESS else { return "connect \(errno)" }
            var wait = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            guard poll(&wait, 1, 2000) == 1 else { return "connect timeout" }
            var error: Int32 = 0
            var size = socklen_t(MemoryLayout<Int32>.size)
            _ = getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &size)
            guard error == 0 else { return "connect \(error)" }
        }
        _ = fcntl(fd, F_SETFL, 0)
        var timeout = timeval(tv_sec: 2, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        let request: [String: String] = ["Label": "SideInstaller", "Request": "QueryType"]
        guard let body = try? PropertyListSerialization.data(
            fromPropertyList: request, format: .xml, options: 0) else { return "encode" }
        var length = UInt32(body.count).bigEndian
        var message = Data(bytes: &length, count: 4)
        message.append(body)
        let sent = message.withUnsafeBytes { send(fd, $0.baseAddress, $0.count, 0) }
        guard sent == message.count else { return "send \(errno)" }

        var buffer = [UInt8](repeating: 0, count: 512)
        let got = recv(fd, &buffer, buffer.count, 0)
        return got > 0 ? "OK answered" : (got == 0 ? "closed" : "recv \(errno)")
    }
}

struct ProbeConnectionIntent: AppIntent {
    static let title: LocalizedStringResource = "Probe Direct Connection"

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let report = await Task.detached { ConnectionProbe.run() }.value
        await MainActor.run { Engine.shared.log("Connection probe:\n\(report)") }
        return .result(value: report, dialog: IntentDialog("\(report)"))
    }
}
