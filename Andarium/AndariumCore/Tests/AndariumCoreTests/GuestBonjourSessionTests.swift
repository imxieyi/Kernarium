// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation
import Testing

@testable import AndariumCore

@MainActor
struct GuestBonjourSessionTests {
    private static let serviceType = "_demo._tcp"

    private func request(_ id: UInt8, _ type: String? = nil) -> Data {
        let body = type.map { Array($0.utf8) } ?? []
        let header: [UInt8] = [75, 78, 83, 68, 1, type == nil ? 2 : 1, 0, UInt8(body.count), 0, 0, 0, id]
        return Data(header + body)
    }

    @Test func deniedTypeAndDisabledSessionNeverBrowse() {
        var replies: [Data] = []
        let session = GuestBonjourSession(declaredTypes: [Self.serviceType], browse: { _, _ in
            Issue.record("Denied browse reached Bonjour")
            return nil
        }, send: { replies.append($0) })
        session.receive(request(1, "_ssh._tcp"), enabled: true)
        #expect(replies == [Data([75, 78, 83, 68, 1, 5, 0, 0, 0, 0, 0, 1])])
        session.receive(request(2, Self.serviceType), enabled: false)
        #expect(session.closed)
        #expect(replies.count == 1)
    }

    @Test func fragmentedAndCoalescedFramesRouteAndCancelIndependently() {
        var replies: [Data] = []
        var callbacks: [(HostBonjourBrowse.Event) -> Void] = []
        var stops: [Int] = []
        let session = GuestBonjourSession(declaredTypes: [Self.serviceType], browse: { type, event in
            #expect(type == Self.serviceType)
            let i = callbacks.count
            callbacks.append(event)
            return { stops.append(i) }
        }, send: { replies.append($0) })
        let first = request(1, "_DEMO._TCP.")
        session.receive(first.prefix(5), enabled: true)
        #expect(callbacks.isEmpty)
        session.receive(first.dropFirst(5) + request(2, Self.serviceType), enabled: true)
        #expect(callbacks.count == 2)
        callbacks[0](.found(.init(name: "Room", type: Self.serviceType, port: 258,
                                   addresses: ["192.0.2.1"], txtRecord: Data([2, 0x78, 0xFF]))))
        #expect(replies.first == Data([75, 78, 83, 68, 1, 3, 0, 23, 0, 0, 0, 1,
                                       4, 82, 111, 111, 109, 1, 2, 1, 9] + Array("192.0.2.1".utf8)
                                      + [0, 3, 2, 0x78, 0xFF]))
        session.receive(request(1), enabled: true)
        #expect(stops == [0])
        session.receive(request(1, Self.serviceType), enabled: true)
        callbacks[0](.lost(name: "Room"))
        #expect(replies.count == 1)
        callbacks[2](.lost(name: "Room"))
        #expect(replies.last == Data([75, 78, 83, 68, 1, 4, 0, 5, 0, 0, 0, 1, 4, 82, 111, 111, 109]))
        session.close()
        callbacks[1](.lost(name: "Another"))
        #expect(stops.sorted() == [0, 1, 2])
        #expect(replies.count == 2)
    }

    @Test func malformedAndDuplicateRequestsCloseTheSession() {
        for malformed in [request(0, Self.serviceType), Data([75, 78, 83, 68, 1, 1, 255, 255, 0, 0, 0, 2]),
                          request(1, Self.serviceType)] {
            var stopped = 0
            let session = GuestBonjourSession(declaredTypes: [Self.serviceType], browse: { _, _ in
                return { stopped += 1 }
            }, send: { _ in })
            session.receive(request(1, Self.serviceType), enabled: true)
            session.receive(malformed, enabled: true)
            #expect(session.closed && stopped == 1)
        }
    }

    @Test func systemBrowseFailureStopsRequestAndAllowsExplicitRetry() {
        var callbacks: [(HostBonjourBrowse.Event) -> Void] = []
        var stopped = 0
        var replies: [Data] = []
        let session = GuestBonjourSession(declaredTypes: [Self.serviceType], browse: { _, event in
            callbacks.append(event)
            return { stopped += 1 }
        }, send: { replies.append($0) })

        session.receive(request(1, Self.serviceType), enabled: true)
        callbacks[0](.failed)
        #expect(stopped == 1)
        #expect(replies == [Data([75, 78, 83, 68, 1, 5, 0, 0, 0, 0, 0, 1])])
        #expect(callbacks.count == 1) // No automatic permission retry.

        session.receive(request(1, Self.serviceType), enabled: true)
        #expect(callbacks.count == 2 && !session.closed)
        callbacks[0](.lost(name: "Outdated"))
        #expect(replies.count == 1)
        callbacks[1](.lost(name: "Available"))
        #expect(replies.count == 2)
        session.close()
        #expect(stopped == 2)
    }

    @Test func synchronousBrowserFailureCannotLeakAnActiveRequest() {
        var stops = 0
        var replies = 0
        let session = GuestBonjourSession(declaredTypes: [Self.serviceType], browse: { _, event in
            event(.failed)
            return { stops += 1 }
        }, send: { _ in replies += 1 })
        session.receive(request(1, Self.serviceType), enabled: true)
        session.receive(request(1, Self.serviceType), enabled: true)
        #expect(!session.closed && replies == 2 && stops == 2)
    }
}
