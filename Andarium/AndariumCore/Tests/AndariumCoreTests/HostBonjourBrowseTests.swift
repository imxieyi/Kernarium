// SPDX-License-Identifier: GPL-2.0-or-later

import Darwin
import Foundation
import Testing

@testable import AndariumCore

@MainActor
struct HostBonjourBrowseTests {
    @Test func requiresOptInAndADeclaredType() {
        let declared = ["_coca-link._tcp"]
        #expect(HostBonjourBrowse.allowedType("_coca-link._tcp", enabled: false, declaredTypes: declared) == nil)
        #expect(HostBonjourBrowse.allowedType("_ssh._tcp", enabled: true, declaredTypes: declared) == nil)
        #expect(
            HostBonjourBrowse.allowedType("_COCA-LINK._TCP.", enabled: true, declaredTypes: declared) == "_coca-link._tcp"
        )
    }

    @Test(arguments: [
        "_services._dns-sd._udp", "_coca-link._tcp.local.", "\u{0}_coca-link._tcp",
        "_looooooong-service._tcp", "_-ssh._tcp", "_123._tcp", "_foo._icmp", "*",
    ])
    func refusesMetaQueriesAndMalformedTypes(_ type: String) {
        #expect(HostBonjourBrowse.allowedType(type, enabled: true, declaredTypes: [type]) == nil)
    }

    @Test func decodesAddressWithoutDNSOrOpeningAConnection() {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        #expect(inet_pton(AF_INET, "192.0.2.7", &address.sin_addr) == 1)
        let data = withUnsafeBytes(of: &address) { Data($0) }
        #expect(HostBonjourBrowse.numericAddress(data) == "192.0.2.7")
        #expect(HostBonjourBrowse.numericAddress(Data(data.dropLast())) == nil)
        #expect(HostBonjourBrowse.numericAddress(Data(data + Data([0]))) == nil)
    }
    @Test func rejectsHostScopedIPv6Addresses() {
        var address = sockaddr_in6()
        address.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        address.sin6_family = sa_family_t(AF_INET6)
        #expect(inet_pton(AF_INET6, "feb0::1", &address.sin6_addr) == 1)
        #expect(withUnsafeBytes(of: &address) { HostBonjourBrowse.numericAddress(Data($0)) } == nil)
        #expect(inet_pton(AF_INET6, "2001:db8::1", &address.sin6_addr) == 1)
        #expect(withUnsafeBytes(of: &address) { HostBonjourBrowse.numericAddress(Data($0)) } == "2001:db8::1")
    }
}
