// SPDX-License-Identifier: GPL-2.0-or-later

import Darwin
import Foundation

/// A host-side DNS-SD browse for one Android discovery request. This never
/// forwards raw multicast or advertises a guest service on the physical LAN.
@MainActor
public final class HostBonjourBrowse: NSObject {
    public struct Service: Equatable, Sendable {
        public let name: String
        public let type: String
        public let port: UInt16
        public let addresses: [String]
        /// The DNS-SD wire format: length-prefixed TXT entries, with binary values.
        public let txtRecord: Data?
    }

    public enum Event: Equatable, Sendable {
        case found(Service)
        case lost(name: String)
        case failed
    }

    private let type: String
    private var onEvent: ((Event) -> Void)?
    private let browser = NetServiceBrowser()
    private var resolving: [String: NetService] = [:]
    private var published: [String: Service] = [:]
    private static let maximumInstances = 64

    /// A trailing root dot is accepted from Android, but the normalized type
    /// must occur in the signed host's declared services. Only the local domain
    /// is browsed, and the host must enable the feature before creating a browse.
    public static func allowedType(
        _ requested: String, enabled: Bool, declaredTypes: [String]
    ) -> String? {
        guard enabled, let type = canonicalType(requested),
              declaredTypes.contains(where: { canonicalType($0) == type }) else { return nil }
        return type
    }

    private static func canonicalType(_ value: String) -> String? {
        let type = value.hasSuffix(".") ? String(value.dropLast()) : value
        let labels = type.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count == 2, labels[1].lowercased() == "_tcp" || labels[1].lowercased() == "_udp",
              labels[0].first == "_" else { return nil }
        let service = labels[0].dropFirst().utf8
        guard (1...15).contains(service.count), service.first != 45, service.last != 45,
              service.contains(where: { (65...90).contains($0) || (97...122).contains($0) }),
              service.allSatisfy({
                  (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45
              }) else { return nil }
        return type.lowercased()
    }

    public init?(
        requestedType: String, enabled: Bool, bundle: Bundle = .main, onEvent: @escaping (Event) -> Void
    ) {
        let declaredTypes = bundle.object(forInfoDictionaryKey: "NSBonjourServices") as? [String] ?? []
        guard let type = Self.allowedType(requestedType, enabled: enabled, declaredTypes: declaredTypes)
        else { return nil }
        self.type = type
        self.onEvent = onEvent
        super.init()
        browser.delegate = self
        // The first allowed foreground browse requests Local Network access
        // through iOS. No separate permission API or probe is needed.
        browser.searchForServices(ofType: type + ".", inDomain: "local.")
    }

    isolated deinit { stop() }

    public func stop() {
        onEvent = nil
        browser.delegate = nil
        browser.stop()
        for service in resolving.values {
            service.delegate = nil
            service.stop()
        }
        resolving.removeAll()
        published.removeAll()
    }

    private func fail() {
        let handler = onEvent
        stop()
        handler?(.failed)
    }

    private func remove(_ name: String) {
        if let service = resolving.removeValue(forKey: name) {
            service.delegate = nil
            service.stop()
        }
        if published.removeValue(forKey: name) != nil {
            onEvent?(.lost(name: name))
        }
    }

    static func numericAddress(_ data: Data) -> String? {
        guard data.count >= MemoryLayout<sockaddr>.size,
              data.count <= MemoryLayout<sockaddr_storage>.size else { return nil }
        var storage = sockaddr_storage()
        withUnsafeMutableBytes(of: &storage) { buffer in _ = data.copyBytes(to: buffer) }
        let length: Int
        switch Int32(storage.ss_family) {
        case AF_INET: length = MemoryLayout<sockaddr_in>.size
        case AF_INET6: length = MemoryLayout<sockaddr_in6>.size
        default: return nil
        }
        guard Int(storage.ss_len) == length, data.count == length else { return nil }

        if Int32(storage.ss_family) == AF_INET6 {
            let address = withUnsafePointer(to: &storage) {
                $0.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee.sin6_addr }
            }
            // The scope of fe80::/10 belongs to the host interface, not the guest.
            if withUnsafeBytes(of: address, { $0[0] == 0xfe && ($0[1] & 0xc0) == 0x80 }) { return nil }
        }

        var characters = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let status = withUnsafePointer(to: &storage) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getnameinfo($0, socklen_t(length), &characters, socklen_t(characters.count), nil, 0, NI_NUMERICHOST)
            }
        }
        guard status == 0 else { return nil }
        let host = String(decoding: characters.prefix(while: { $0 != 0 }).map(UInt8.init(bitPattern:)), as: UTF8.self)
        // A scope ID names an iOS interface, which cannot be passed to Android.
        guard !host.contains("%"), host != "::", host != "0.0.0.0" else { return nil }
        return host
    }
}

// Both objects are scheduled on the main run loop, where they were created.
extension HostBonjourBrowse: @preconcurrency NetServiceBrowserDelegate, @preconcurrency NetServiceDelegate {
    public func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch errorDict: [String: NSNumber]) {
        fail()
    }

    public func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        guard onEvent != nil, resolving.count < Self.maximumInstances, resolving[service.name] == nil,
              Self.canonicalType(service.type) == type, service.domain.lowercased() == "local."
        else { return }
        resolving[service.name] = service
        service.delegate = self
        service.resolve(withTimeout: 5)
    }

    public func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
        remove(service.name)
    }

    public func netServiceDidResolveAddress(_ sender: NetService) {
        guard resolving[sender.name] === sender, let port = UInt16(exactly: sender.port),
              port != 0 else { return }
        let addresses = Set((sender.addresses ?? []).compactMap(Self.numericAddress)).sorted()
        guard !addresses.isEmpty else { return }
        let service = Service(
            name: sender.name, type: type, port: port, addresses: addresses, txtRecord: sender.txtRecordData()
        )
        guard published[sender.name] != service else { return }
        published[sender.name] = service
        onEvent?(.found(service))
    }

    public func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
        guard resolving[sender.name] === sender else { return }
        remove(sender.name)
    }
}
