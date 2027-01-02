import AppIntents
import Darwin
import Foundation
import Network

/// Diagnostic: everything the app can see about the network, to compare one
/// situation with another. It reports kinds of addresses, never the addresses.
struct NetworkReportIntent: AppIntent {
    static let title: LocalizedStringResource = "网络诊断"

    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { .background }

    @Parameter(title: "场景", requestValueDialog: "当前是什么场景？")
    var scene: String

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let links = NetworkStatus.links()
        var lines = ["=== 场景：\(scene) ==="]
        lines.append("检测返回：\(await CheckNetworkStateIntent.current(links))")
        lines.append(links.summary)
        lines.append("直连可用地址：" + (DirectLockdownTransport.candidates()
            .map(\.name).joined(separator: ",")))
        lines.append(await Self.path("默认", NWPathMonitor()))
        lines.append(await Self.path("Wi-Fi", NWPathMonitor(requiredInterfaceType: .wifi)))
        lines.append(await Self.path("蜂窝", NWPathMonitor(requiredInterfaceType: .cellular)))
        lines.append(contentsOf: Self.interfaces())

        let report = lines.joined(separator: "\n")
        Engine.shared.log(report)
        return .result(value: report, dialog: IntentDialog("\(report)"))
    }

    private static func path(_ label: String, _ monitor: NWPathMonitor) async -> String {
        defer { monitor.cancel() }
        let paths = AsyncStream<NWPath> { continuation in
            monitor.pathUpdateHandler = { continuation.yield($0) }
            monitor.start(queue: .global())
        }
        for await path in paths {
            let names = path.availableInterfaces.map(\.name).joined(separator: ",")
            return "路径 \(label)：\(path.status) [\(names)] 计费=\(path.isExpensive)"
        }
        return "路径 \(label)：无结果"
    }

    /// One line per interface: its flags and the kinds of address it holds.
    private static func interfaces() -> [String] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return ["读不到网卡"] }
        defer { freeifaddrs(list) }

        var flags: [String: Int32] = [:]
        var kinds: [String: Set<String>] = [:]
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let name = String(cString: pointer.pointee.ifa_name)
            if name.hasPrefix("lo") { continue }
            flags[name] = Int32(pointer.pointee.ifa_flags)
            guard let sa = pointer.pointee.ifa_addr else { continue }
            let family = Int32(sa.pointee.sa_family)
            guard family == AF_INET || family == AF_INET6 else { continue }

            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(sa, socklen_t(sa.pointee.sa_len), &buffer,
                              socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let host = String(cString: buffer)
            kinds[name, default: []].insert(family == AF_INET ? kind4(host) : kind6(host))
        }

        return flags.keys.sorted().map { name in
            let value = flags[name] ?? 0
            let up = value & IFF_UP != 0 ? "UP" : "DOWN"
            let running = value & IFF_RUNNING != 0 ? "RUN" : "-"
            let addresses = (kinds[name] ?? []).sorted().joined(separator: ",")
            return "\(name) \(up) \(running) \(addresses.isEmpty ? "无地址" : addresses)"
        }
    }

    private static func kind4(_ host: String) -> String {
        if host.hasPrefix("172.20.10.") { return "v4热点段" }
        if host.hasPrefix("169.254.") { return "v4本地链路" }
        let parts = host.split(separator: ".").compactMap { Int($0) }
        let isPrivate = parts.first == 10 || host.hasPrefix("192.168.")
            || (parts.count == 4 && parts[0] == 172 && (16...31).contains(parts[1]))
        return isPrivate ? "v4私网" : "v4其他"
    }

    private static func kind6(_ host: String) -> String {
        host.lowercased().hasPrefix("fe80") ? "v6本地链路" : "v6全局或私有"
    }
}
