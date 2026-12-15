import Darwin
import Foundation

enum WebNetworkAddresses {
    static func lan() -> [String] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return [] }; defer { freeifaddrs(list) }
        var cursor = list; var addresses = Set<String>()
        while let item = cursor {
            defer { cursor = item.pointee.ifa_next }
            guard let address = item.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  item.pointee.ifa_flags & UInt32(IFF_UP) != 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                let ip = String(cString: host)
                if ip != "127.0.0.1", WebManagementRouter.validHost(ip + ":\(WebHTTPServer.port)", allowLAN: true) { addresses.insert("http://\(ip):\(WebHTTPServer.port)") }
            }
        }
        return addresses.sorted()
    }
}
