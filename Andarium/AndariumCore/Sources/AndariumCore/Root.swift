// SPDX-License-Identifier: GPL-2.0-or-later

import Darwin
import Foundation

/// The pinned, unmodified Manager is an app resource. The upstream Android
/// manifest is kept byte-identical for AOT, including its unused legacy metadata.
public struct RootRelease: Equatable, Sendable {
    public static let manager = RootRelease(
        versionName: "v3.3.2", versionCode: 32767, apkPath: "kernelsu/Manager.apk")
    public var versionName: String
    public var versionCode: Int
    public var apkPath: String

    public init(versionName: String, versionCode: Int, apkPath: String) {
        self.versionName = versionName
        self.versionCode = versionCode
        self.apkPath = apkPath
    }

    public static func carried(in folder: URL) -> RootRelease? {
        guard let descriptor = try? FileChunkReader.openRegularFile(manager.apkPath, under: folder) else { return nil }
        Darwin.close(descriptor)
        return manager
    }

    /// Opens the KernelSU Manager file of the release in `folder` for the upload:
    /// the file `carried` saw, reached without a link, checked as a regular
    /// file on the descriptor it was opened on and read from that descriptor.
    public func openApk(in folder: URL, capacity: Int) throws -> FileChunkReader {
        try FileChunkReader(regularFileAt: apkPath, under: folder, capacity: capacity)
    }

    /// The KernelSU Manager file inside the release `folder`.
    public func apkURL(in folder: URL) -> URL { folder.appendingPathComponent(apkPath) }
}

/// The guest's root: the person's switch, and what the application keeps so
/// that a start that cannot boot with KernelSU does not trap the person
/// (`RootFallbackRule`) and the KernelSU Manager is put in once and not forced back
/// (`RootInstallRule`). It belongs to the guest: erasing the guest returns it
/// to off.
public struct RootState: Equatable, Codable, Sendable {
    /// What Home says of a root the application changed or paused itself.
    public enum Attention: String, Codable, Sendable {
        /// A start with root ended before Android booted: starts are without
        /// root until the person decides.
        case failedStart
        /// The same, and the switch was turned off with it.
        case turnedOffAfterFailure
        /// The person stopped a start with root before Android booted.
        case stoppedStart
    }

    /// The person's switch. Off for a new guest and for one stored before the
    /// switch existed.
    public var on = false
    /// Per-start request only. The actual selection is reported by the runtime.
    public var startRooted = false
    /// The start that is being handed to the runtime is the person's "Start in
    /// safe mode": a start with root that asks the runtime for the one-shot
    /// safe-mode argument. Never saved, like `startRooted`, so that no later
    /// start repeats it.
    public var startSafe = false
    /// What Home owes the person, if anything.
    public var attention: Attention?
    /// The Manager version Andarium installed on this data disk. Merely seeing
    /// a package is not an installation receipt. Switching kernels preserves it.
    public var appVersionCode: Int?
    /// The application has put the KernelSU Manager in this guest at some time.
    /// Turning root off does not clear it.
    public var appEverHandled = false

    /// The last install of the KernelSU Manager the application ran, and why, for
    /// the bug report.
    public struct AppInstall: Equatable, Codable, Sendable {
        public enum Reason: String, Codable, Sendable {
            /// The guest said there was no app, or could not be asked.
            case absent
            /// The app there was older than the release's.
            case older
            /// An app of that package name was there and the state did not
            /// say the application put it in for this release.
            case notRecorded
        }

        public var reason: Reason
        /// The install ended well; false for one that failed or ran out of time.
        public var installed: Bool
        /// Whether the app was on Android's screen after that install
        /// (`KernelSUManagerOpening`); nil when no open was tried, as for an install
        /// that failed or one an older application recorded.
        public var opened: Bool?

        public init(reason: Reason, installed: Bool, opened: Bool? = nil) {
            self.reason = reason
            self.installed = installed
            self.opened = opened
        }
    }

    public var appInstall: AppInstall?

    /// The last KernelSU boot found no Manager despite an installation receipt.
    /// Home offers Reinstall until a new observation, switch or disk replacement.
    public var appAbsentKept = false

    /// The release the person closed the rooted update notice for (Home's
    /// "Root is on" card under "System image updated"): the card stays away
    /// for that update, a restored copy of it included.
    public var updateNoticeClosed: String?

    public init() {}

    /// Starts are without root while a failed start waits for the person.
    public var paused: Bool { attention == .failedStart }

    /// A power-cycle changes the kernel only. Keep the Manager installation receipt.
    public mutating func setOn(_ on: Bool) {
        self.on = on
        attention = nil
        appAbsentKept = false
        if !on {
            startRooted = false
            startSafe = false
        }
    }

    /// The data disk was replaced by another (a snapshot restored), which may
    /// not have the KernelSU Manager the application put in: what it remembers of
    /// the app is forgotten, as in a new guest, and the next start with root
    /// asks the guest again. The switch stays.
    public mutating func dataDiskReplaced() {
        appVersionCode = nil
        appEverHandled = false
        appInstall = nil
        appAbsentKept = false
    }

    /// "Reinstall" beside the KernelSU Manager row: what the application remembers of
    /// the app is forgotten, so that the next start with root puts it in
    /// (`RootInstallRule`), and the row goes. The switch stays.
    public mutating func forgetApp() {
        appVersionCode = nil
        appInstall = nil
        appAbsentKept = false
    }

    /// What a KernelSU Manager step that began earlier learned of the app, added to
    /// the state as it is now. Only the app's own bookkeeping changes: the
    /// switch, the pause and what Home owes are the person's and this
    /// start's to change, and a step that ran while root was turned off
    /// meanwhile starts no period and records nothing at all.
    public mutating func adoptApp(from learned: RootState) {
        guard on else { return }
        appEverHandled = appEverHandled || learned.appEverHandled
        if let code = learned.appVersionCode { appVersionCode = max(appVersionCode ?? 0, code) }
        if let install = learned.appInstall { appInstall = install }
    }

    /// "Try with root again": the pause ends and the start that follows boots
    /// KernelSU (`AppModel.tryRootAgain` makes it at once).
    public mutating func tryAgain() {
        on = true
        attention = nil
    }

    private enum CodingKeys: String, CodingKey {
        case on, attention, appVersionCode, appEverHandled, appInstall, appAbsentKept, updateNoticeClosed
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        on = try values.decodeIfPresent(Bool.self, forKey: .on) ?? false
        attention = try? values.decodeIfPresent(Attention.self, forKey: .attention)
        appVersionCode = try values.decodeIfPresent(Int.self, forKey: .appVersionCode)
        appEverHandled = try values.decodeIfPresent(Bool.self, forKey: .appEverHandled) ?? false
        appInstall = try? values.decodeIfPresent(AppInstall.self, forKey: .appInstall)
        appAbsentKept = (try? values.decodeIfPresent(Bool.self, forKey: .appAbsentKept)) ?? false
        updateNoticeClosed = try? values.decodeIfPresent(String.self, forKey: .updateNoticeClosed)
    }
}

extension Guest {
    /// Whether a start in `mode` boots the KernelSU kernel: a normal start, with
    /// the switch on, in a release that carries root, and no failed start
    /// waiting for the person. `withoutRootOnce` is the person's "Start without
    /// root" for this start alone.
    public func bootsRooted(mode: StartMode, releaseCarriesRoot: Bool, withoutRootOnce: Bool = false) -> Bool {
        mode == .normal && root.on && releaseCarriesRoot && !root.paused && !withoutRootOnce
    }
}

/// The KernelSU Manager and how the guest is asked about it.
public enum KernelSUManager {
    public static let package = "me.weishu.kernelsu"

    /// One line per package whose name contains the filter:
    /// `package:me.weishu.kernelsu versionCode:32767`.
    static let probeCommand = "pm list packages --show-versioncode \(package)"
    /// What the guest says of the app.
    public enum Presence: Equatable, Sendable {
        case absent
        case installed(versionCode: Int)
        /// The guest could not be asked, or its answer was not the line.
        case unknown
    }

    /// The presence an answer states. Only the exact package counts, and a
    /// line that is not `package:<name> versionCode:<digits>` is no answer.
    static func presence(of output: GuestShellOutput) -> Presence {
        guard output.exitCode == 0 else { return .unknown }
        var found: Presence = .absent
        for line in output.text.split(whereSeparator: \.isNewline) {
            let words = line.split(separator: " ")
            guard words.count >= 2, words[0].hasPrefix("package:") else { return .unknown }
            guard words[0].dropFirst("package:".count) == package else { continue }
            guard words[1].hasPrefix("versionCode:"),
                let code = Int(words[1].dropFirst("versionCode:".count)), code >= 0
            else { return .unknown }
            found = .installed(versionCode: code)
        }
        return found
    }

    public static func presence(shell: any GuestShell, limit: Duration) async -> Presence {
        guard let output = try? await shell.run(probeCommand, limit: limit) else { return .unknown }
        return presence(of: output)
    }
}
