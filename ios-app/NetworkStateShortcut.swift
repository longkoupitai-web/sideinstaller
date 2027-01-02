import AppIntents
import Darwin
import Foundation
import Network

/// Tells a shortcut how this iPhone can be refreshed right now, so it only
/// touches Wi-Fi and Personal Hotspot when it has to. The answers are fixed
/// words the shortcut's If actions compare against.
struct CheckNetworkStateIntent: AppIntent {
    static let title: LocalizedStringResource = "检查网络状态"
    static let description = IntentDescription(
        "返回：直连、蜂窝开（无线局域网开关开着）、蜂窝关（开关关着）或无网络。")

    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { .background }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let links = NetworkStatus.links()
        let state = await Self.current(links)
        if state == "无网络" {
            await RefreshNotifier.failed("没有 Wi-Fi，也没有蜂窝数据，本次未续签。")
        }
        Engine.shared.log("Network state for shortcut: \(state) (\(links.summary))")
        return .result(value: state)
    }

    /// The answer alone, with no notification.
    @MainActor
    static func current(_ links: NetworkStatus.Links) async -> String {
        // On Wi-Fi, or a hotspot that's up.
        if links.wifi || DirectLockdownTransport.isAvailable { return "直连" }
        if await cellularUsable() { return wifiSwitchSeemsOn() ? "蜂窝开" : "蜂窝关" }
        return "无网络"
    }

    /// Whether apps can send over mobile data now. The interface list can't
    /// tell: `pdp_ip` keeps an address with Cellular Data switched off.
    private static func cellularUsable() async -> Bool {
        let monitor = NWPathMonitor(requiredInterfaceType: .cellular)
        defer { monitor.cancel() }
        let paths = AsyncStream<NWPath> { continuation in
            monitor.pathUpdateHandler = { continuation.yield($0) }
            monitor.start(queue: .global())
        }
        // The first update is the state as it stands.
        for await path in paths {
            return path.status == .satisfied
        }
        return false
    }

    /// A guess: iOS has no public way to read the Wi-Fi switch. `awdl0`
    /// (AirDrop's link) is normally up only while the radio is on.
    private static func wifiSwitchSeemsOn() -> Bool {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return false }
        defer { freeifaddrs(list) }
        return sequence(first: first, next: { $0.pointee.ifa_next }).contains {
            let flags = Int32($0.pointee.ifa_flags)
            return String(cString: $0.pointee.ifa_name) == "awdl0"
                && flags & IFF_UP != 0 && flags & IFF_RUNNING != 0
        }
    }
}
