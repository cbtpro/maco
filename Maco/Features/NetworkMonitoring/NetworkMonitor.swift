import Foundation
import Network

/// Snapshot of which physical interfaces the system currently sees.
struct NetworkInterfaceInfo: Equatable {
    var hasWiFi: Bool = false
    var hasEthernet: Bool = false

    /// True when at least one physical interface is present.
    var hasAnyInterface: Bool { hasWiFi || hasEthernet }
}

class NetworkMonitor {
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "NetworkMonitor.queue")

    private(set) var currentPath: NWPath?
    private(set) var isOnline: Bool? = nil
    private(set) var interfaceInfo = NetworkInterfaceInfo()

    /// Fires on the first callback and on every meaningful state transition.
    var onPathChange: ((Bool, NetworkInterfaceInfo) -> Void)?

    func start() {
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            self.currentPath = path

            // Determine which physical interfaces are visible
            var info = NetworkInterfaceInfo()
            for iface in path.availableInterfaces {
                switch iface.type {
                case .wifi:           info.hasWiFi = true
                case .wiredEthernet:  info.hasEthernet = true
                default: break
                }
            }
            let previousInfo = self.interfaceInfo
            self.interfaceInfo = info

            let online = (path.status == .satisfied)
            let previous = self.isOnline
            self.isOnline = online

            // Report on first callback or actual state transition
            if previous == nil || online != previous || info != previousInfo {
                self.onPathChange?(online, info)
            }
        }
        monitor.start(queue: queue)
    }

    func cancel() {
        monitor.cancel()
    }
}
