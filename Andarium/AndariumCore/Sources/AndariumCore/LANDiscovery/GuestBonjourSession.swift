// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation

/// One bounded request stream for a privileged guest relay. App permission
/// checks and listener ownership belong to Android before it sends a request.
/// This layer never listens on the LAN, accepts a destination, or forwards packets.
@MainActor
public final class GuestBonjourSession {
    typealias Event = HostBonjourBrowse.Event
    typealias Stop = @MainActor () -> Void
    typealias Browse = @MainActor (_ type: String, _ event: @escaping (Event) -> Void) -> Stop?

    private struct Active {
        let token = UUID()
        var stop: Stop?
    }

    private let declaredTypes: [String]
    private let browse: Browse
    private let send: @MainActor (Data) -> Void
    private var active: [UInt32: Active] = [:]
    private var decoder = GuestBonjourWire.Decoder()
    public private(set) var closed = false

    init(declaredTypes: [String], browse: @escaping Browse, send: @escaping @MainActor (Data) -> Void) {
        self.declaredTypes = declaredTypes
        self.browse = browse
        self.send = send
    }

    public convenience init(bundle: Bundle = .main, send: @escaping @MainActor (Data) -> Void) {
        let types = bundle.object(forInfoDictionaryKey: "NSBonjourServices") as? [String] ?? []
        self.init(declaredTypes: types, browse: { type, event in
            guard let browser = HostBonjourBrowse(
                requestedType: type, enabled: true, bundle: bundle, onEvent: event
            ) else { return nil }
            return { browser.stop() }
        }, send: send)
    }

    public nonisolated static let guestPort: UInt32 = 5565
    public static let headerSize = 12

    /// A complete frame size, validating the untrusted header before I/O buffers its body.
    public static func requestFrameSize(_ header: Data) -> Int? {
        GuestBonjourWire.requestFrameSize(Array(header))
    }

    isolated deinit { close() }

    /// The caller must pass the current user opt-in state on the first frame and
    /// close this session on opt-out, background suspension or transport loss.
    public func receive(_ data: Data, enabled: Bool) {
        guard !closed, enabled, data.count <= 8_192 else { close(); return }
        let requests: [GuestBonjourWire.Request]
        do {
            requests = try decoder.consume(data)
        } catch {
            close()
            return
        }
        for request in requests {
            guard !closed else { return }
            switch request {
            case let .start(id, type):
                start(id: id, type: type)
            case let .stop(id):
                active.removeValue(forKey: id)?.stop?()
            }
        }
    }

    public func close() {
        guard !closed else { return }
        closed = true
        let current = active
        active.removeAll()
        for request in current.values { request.stop?() }
    }

    private func start(id: UInt32, type: String) {
        // A duplicate is a protocol error. Never replace a live request or let
        // a rejected duplicate masquerade as an error for its existing owner.
        guard active[id] == nil else { close(); return }
        guard active.count < 8,
              let type = HostBonjourBrowse.allowedType(type, enabled: true, declaredTypes: declaredTypes)
        else {
            if let frame = GuestBonjourWire.frame(id: id, event: .failed) { send(frame) }
            return
        }
        let request = Active()
        active[id] = request
        let stop = browse(type) { [weak self] event in
            self?.forward(event, id: id, token: request.token)
        }
        guard active[id]?.token == request.token else { stop?(); return }
        guard let stop else { forward(.failed, id: id, token: request.token); return }
        active[id]?.stop = stop
    }

    private func forward(_ event: Event, id: UInt32, token: UUID) {
        guard !closed, active[id]?.token == token else { return }
        if event == .failed {
            active.removeValue(forKey: id)?.stop?()
        }
        if let frame = GuestBonjourWire.frame(id: id, event: event) {
            send(frame)
        }
    }
}

enum GuestBonjourWire {
    // All integers are unsigned big endian. "KNSD", version, opcode, UInt16
    // payload size and nonzero UInt32 Android request ID.
    private static let prefix: [UInt8] = [75, 78, 83, 68, 1]
    private static let headerSize = 12
    private static let maximumResponsePayload = 4_096

    static func requestFrameSize(_ header: [UInt8]) -> Int? {
        guard header.count == headerSize, header.prefix(prefix.count).elementsEqual(prefix),
              header[8..<12].contains(where: { $0 != 0 }) else { return nil }
        let length = Int(header[6]) << 8 | Int(header[7])
        guard (header[5] == 1 && (1...24).contains(length)) || (header[5] == 2 && length == 0)
        else { return nil }
        return headerSize + length
    }

    enum Request: Equatable {
        case start(UInt32, String)
        case stop(UInt32)
    }

    enum Malformed: Error { case request }

    struct Decoder {
        // Only one request's bytes are buffered, even for coalesced reads.
        private var frame: [UInt8] = []
        private var expected = headerSize

        mutating func consume(_ data: Data) throws -> [Request] {
            var requests: [Request] = []
            for byte in data {
                frame.append(byte)
                if frame.count == headerSize {
                    guard let size = requestFrameSize(frame) else { throw Malformed.request }
                    expected = size
                }
                guard frame.count == expected else { continue }
                let id = frame[8..<12].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
                guard id != 0 else { throw Malformed.request }
                let request: Request
                if frame[5] == 1 {
                    guard let type = String(bytes: frame.dropFirst(headerSize), encoding: .ascii) else {
                        throw Malformed.request
                    }
                    request = .start(id, type)
                } else {
                    request = .stop(id)
                }
                frame.removeAll(keepingCapacity: true)
                expected = headerSize
                requests.append(request)
            }
            return requests
        }
    }

    static func frame(id: UInt32, event: HostBonjourBrowse.Event) -> Data? {
        var payload = Data()
        let opcode: UInt8
        switch event {
        case let .found(service):
            opcode = 3
            // The request supplies the type; each name and numeric address is
            // byte-length prefixed. TXT bytes remain binary and unmodified.
            guard append(service.name, maximum: 63, to: &payload), service.port != 0,
                  (1...16).contains(service.addresses.count)
            else { return nil }
            append(service.port, to: &payload)
            payload.append(UInt8(service.addresses.count))
            for address in service.addresses {
                guard append(address, maximum: 45, to: &payload) else { return nil }
            }
            let txt = service.txtRecord ?? Data()
            guard txt.count <= 1_300 else { return nil }
            append(UInt16(txt.count), to: &payload)
            payload.append(txt)
        case let .lost(name):
            opcode = 4
            guard append(name, maximum: 63, to: &payload) else { return nil }
        case .failed:
            opcode = 5
        }
        guard id != 0, payload.count <= maximumResponsePayload else { return nil }
        var result = Data(prefix)
        result.append(opcode)
        append(UInt16(payload.count), to: &result)
        append(id, to: &result)
        result.append(payload)
        return result
    }

    private static func append<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        withUnsafeBytes(of: value.bigEndian) { data.append(contentsOf: $0) }
    }

    private static func append(_ value: String, maximum: Int, to data: inout Data) -> Bool {
        let bytes = value.utf8
        guard (1...maximum).contains(bytes.count), !bytes.contains(0) else { return false }
        data.append(UInt8(bytes.count))
        data.append(contentsOf: bytes)
        return true
    }
}
