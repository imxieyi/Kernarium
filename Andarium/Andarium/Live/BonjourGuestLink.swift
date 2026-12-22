// SPDX-License-Identifier: GPL-2.0-or-later

#if DEBUG
import AndariumCore
import Foundation

private nonisolated struct BonjourGuestConnector: GuestStreamOpener {
    func openStream() throws -> Int32 {
        let descriptor = kernarium_runtime_loader_connect_vsock(GuestBonjourSession.guestPort, 250)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: -descriptor) ?? .EIO) }
        return descriptor
    }
}

/// Developer proof only, until an accepted rebuilt Android image contains
/// the privileged relay and the host has a user-facing, default-off opt-in.
@MainActor
final class BonjourGuestLink {
    private var allowed = false
    private var session: GuestBonjourSession?
    private lazy var stream = SpeechStream(
        opener: BonjourGuestConnector(),
        headerSize: GuestBonjourSession.headerSize,
        frameSize: { GuestBonjourSession.requestFrameSize($0) }
    ) { [weak self] event in
        self?.handle(event)
    }

    func update(allowed: Bool) {
        guard allowed != self.allowed else { return }
        self.allowed = allowed
        if allowed {
            stream.open()
        } else {
            endSession()
            stream.close()
        }
    }

    isolated deinit {
        endSession()
        stream.close()
    }

    private func endSession() {
        session?.close()
        session = nil
    }

    private func handle(_ event: SpeechStream.Event) {
        switch event {
        case .opened:
            guard allowed else { stream.close(); return }
            session = GuestBonjourSession { [weak self] frame in
                self?.stream.send(frame)
            }
        case .attemptFailed, .lost:
            endSession()
        case .frame(let frame):
            session?.receive(frame, enabled: allowed)
            if session?.closed == true {
                endSession()
                stream.close()
            }
        }
    }
}
#endif
