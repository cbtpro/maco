import Darwin
import Foundation

enum ICMPProbe {
    /// Uses an unprivileged datagram socket, which works with the network-client sandbox entitlement.
    static func ping(host: String, timeout: Int, diagnostic: ((String) -> Void)? = nil) -> Double? {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_DGRAM
        var addresses: UnsafeMutablePointer<addrinfo>?
        let resolution = getaddrinfo(host, nil, &hints, &addresses)
        guard resolution == 0, let first = addresses else {
            diagnostic?("getaddrinfo: \(resolution)")
            return nil
        }
        defer { freeaddrinfo(first) }

        var current: UnsafeMutablePointer<addrinfo>? = first
        while let address = current {
            if address.pointee.ai_family == AF_INET || address.pointee.ai_family == AF_INET6 {
                return ping(address: address.pointee, timeout: timeout, diagnostic: diagnostic)
            }
            current = address.pointee.ai_next
        }
        return nil
    }

    private static func ping(address: addrinfo, timeout: Int, diagnostic: ((String) -> Void)?) -> Double? {
        let isIPv6 = address.ai_family == AF_INET6
        let socketFD = socket(address.ai_family, SOCK_DGRAM, isIPv6 ? IPPROTO_ICMPV6 : IPPROTO_ICMP)
        guard socketFD >= 0, let destination = address.ai_addr else { diagnostic?("socket: \(errno)"); return nil }
        defer { close(socketFD) }

        let nonce = (0..<16).map { _ in UInt8.random(in: 0...255) }
        var packet: [UInt8] = [isIPv6 ? 128 : 8, 0, 0, 0, 0, 0, 0, 1] + nonce
        if !isIPv6 {
            let checksum = checksum(packet)
            packet[2] = UInt8(checksum >> 8)
            packet[3] = UInt8(checksum & 0xff)
        }

        let start = ProcessInfo.processInfo.systemUptime
        guard connect(socketFD, destination, address.ai_addrlen) == 0 else {
            diagnostic?("connect: \(errno)")
            return nil
        }
        let sent = packet.withUnsafeBytes {
            send(socketFD, $0.baseAddress, $0.count, 0)
        }
        guard sent == packet.count else { diagnostic?("send: \(sent), errno \(errno)"); return nil }

        let deadline = start + Double(max(1, timeout))
        while true {
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0 else { diagnostic?("timeout"); return nil }
            var receiveTimeout = timeval(
                tv_sec: Int(remaining),
                tv_usec: Int32(max(1, (remaining - remaining.rounded(.down)) * 1_000_000))
            )
            guard setsockopt(socketFD, SOL_SOCKET, SO_RCVTIMEO, &receiveTimeout, socklen_t(MemoryLayout<timeval>.size)) == 0 else {
                diagnostic?("setsockopt: \(errno)")
                return nil
            }
            var response = [UInt8](repeating: 0, count: 2048)
            let length = recv(socketFD, &response, response.count, 0)
            guard length > 0 else { diagnostic?("recv: \(length), errno \(errno)"); return nil }

            var offset = 0
            if response[0] >> 4 == 4 {
                offset = Int(response[0] & 0x0f) * 4
            } else if response[0] >> 4 == 6 {
                offset = 40
            }
            if length >= offset + 8 + nonce.count,
               response[offset] == (isIPv6 ? 129 : 0),
               response[offset + 6] == 0, response[offset + 7] == 1,
               Array(response[(offset + 8)..<(offset + 8 + nonce.count)]) == nonce {
                return (ProcessInfo.processInfo.systemUptime - start) * 1000
            }
        }
    }

    private static func checksum(_ bytes: [UInt8]) -> UInt16 {
        var sum: UInt32 = 0
        for index in stride(from: 0, to: bytes.count, by: 2) {
            let high = UInt32(bytes[index]) << 8
            let low = index + 1 < bytes.count ? UInt32(bytes[index + 1]) : 0
            sum += high | low
        }
        while sum >> 16 != 0 {
            sum = (sum & 0xffff) + (sum >> 16)
        }
        return ~UInt16(sum)
    }
}
