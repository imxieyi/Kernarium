// SPDX-License-Identifier: GPL-2.0-or-later

import Darwin
import Foundation
import Testing

@testable import AndariumCore

/// A pinned regular file is the only Manager source. The ROM manifest is not an installer.
struct RootReleaseTests {
    private func releaseFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("manager-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("kernelsu"), withIntermediateDirectories: true)
        try Data("app".utf8).write(to: RootRelease.manager.apkURL(in: folder))
        return folder
    }

    @Test func onlyThePinnedManagerIsCarried() throws {
        let folder = try releaseFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let release = try #require(RootRelease.carried(in: folder))
        #expect(release.versionName == "v3.3.2" && release.versionCode == 32767)
        #expect(release.apkPath == "kernelsu/Manager.apk")
        try FileManager.default.moveItem(at: release.apkURL(in: folder), to: folder.appendingPathComponent("other.apk"))
        for manifest in ["{}", "invalid", #"{"root":{"apk":{"path":"other.apk"}}}"#] {
            try Data(manifest.utf8).write(to: folder.appendingPathComponent("release-manifest.json"))
            #expect(RootRelease.carried(in: folder) == nil)
        }
    }

    @Test func neitherLinksNorSpecialFilesCanSupplyTheManager() throws {
        let folder = try releaseFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let fm = FileManager.default
        let apk = RootRelease.manager.apkURL(in: folder)
        let original = folder.appendingPathComponent("other.apk")
        try fm.moveItem(at: apk, to: original)
        try fm.createSymbolicLink(at: apk, withDestinationURL: original)
        #expect(RootRelease.carried(in: folder) == nil)
        try fm.removeItem(at: apk)
        try #require(mkfifo(apk.path, 0o600) == 0)
        #expect(RootRelease.carried(in: folder) == nil)
        try fm.removeItem(at: apk)
        try fm.createDirectory(at: apk, withIntermediateDirectories: false)
        #expect(RootRelease.carried(in: folder) == nil)
        try fm.removeItem(at: apk)
        try fm.moveItem(at: original, to: apk)
        let moved = folder.appendingPathComponent("moved")
        let directory = folder.appendingPathComponent("kernelsu")
        try fm.moveItem(at: directory, to: moved)
        try fm.createSymbolicLink(at: directory, withDestinationURL: moved)
        #expect(RootRelease.carried(in: folder) == nil)
        #expect(throws: POSIXError.self) { try RootRelease.manager.openApk(in: folder, capacity: 16) }
    }

    @Test func aComponentThatIsOnlyDotsToTheFilesystemNeverLeavesTheFolder() throws {
        let folder = try releaseFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("other".utf8).write(to: folder.appendingPathComponent("outside.apk"))
        for path in [
            "kernelsu/..\u{0}x/outside.apk", "kernelsu/Manager.apk\u{0}", "kernelsu/Man\u{0}ager.apk",
            "kernelsu/.\u{0}x/outside.apk", "kernelsu/./Manager.apk", "kernelsu/../outside.apk",
            "kernelsu//Manager.apk", "/kernelsu/Manager.apk", "kernelsu/", "",
        ] {
            var odd = RootRelease.manager
            odd.apkPath = path
            #expect(throws: POSIXError.self) { try odd.openApk(in: folder, capacity: 16) }
        }
        #expect(try RootRelease.manager.openApk(in: folder, capacity: 16).size == 3)
    }

    @Test func theAppIsUploadedFromTheFileThatWasOpenedAndChecked() throws {
        let folder = try releaseFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let release = try #require(RootRelease.carried(in: folder))
        let reader = try release.openApk(in: folder, capacity: 16)
        #expect(reader.size == 3)
        // The path is replaced after the open by a link to another file.
        let apk = release.apkURL(in: folder)
        let other = folder.appendingPathComponent("other.apk")
        try Data("not the release's app".utf8).write(to: other)
        try FileManager.default.removeItem(at: apk)
        try FileManager.default.createSymbolicLink(at: apk, withDestinationURL: other)
        #expect(try reader.read(upTo: 16) == Data("app".utf8))
        // A new open refuses the link, and so does a path of another shape.
        #expect(throws: POSIXError.self) { try release.openApk(in: folder, capacity: 16) }
        let escaping = RootRelease(versionName: "v3.3.2", versionCode: 32_767, apkPath: "root/../other.apk")
        #expect(throws: POSIXError.self) { try escaping.openApk(in: folder, capacity: 16) }
    }
}

struct RootStateTests {
    private let host = HostDevice(
        name: "iPhone", processorCount: 6, memory: MemoryPolicy(maximumsMiB: [4096]), freeStorageBytes: 40_000_000_000
    )

    @Test func aGuestStoredBeforeTheSwitchHasRootOff() throws {
        let old = """
            {"cores":6,"memoryMiB":4096,"capacityGiB":8,"microphone":false,"includeInBackups":false}
            """
        let guest = try JSONDecoder().decode(Guest.self, from: Data(old.utf8))
        #expect(guest.root == RootState())
        #expect(!guest.root.on && !guest.root.startRooted && guest.root.attention == nil)
    }

    @Test func theStateIsKeptWithTheGuest() throws {
        var guest = Guest.fresh(on: host)
        guest.root.setOn(true)
        guest.root.startRooted = true
        guest.root.appVersionCode = 32_767
        guest.root.appEverHandled = true
        guest.root.attention = .stoppedStart
        let back = try JSONDecoder().decode(Guest.self, from: JSONEncoder().encode(guest))
        // The request of a start is not the guest's: it is never saved, so a
        // process that ends between the save and the runtime's start leaves
        // nothing that says a boot used the KernelSU kernel.
        var kept = guest.root
        kept.startRooted = false
        #expect(back.root == kept)
        #expect(!back.root.startRooted)
        #expect(!String(decoding: try JSONEncoder().encode(guest), as: UTF8.self).contains("ooted"))
        // A guest saved by an earlier build, which wrote the flag, reads it as no start.
        let earlier = """
            {"cores":6,"memoryMiB":4096,"capacityGiB":8,"microphone":false,"includeInBackups":false,
             "root":{"on":true,"rooted":true}}
            """
        let old = try JSONDecoder().decode(Guest.self, from: Data(earlier.utf8))
        #expect(old.root == RootState())
        // A stored value this reader does not know is no attention.
        let odd = """
            {"cores":6,"memoryMiB":4096,"capacityGiB":8,"microphone":false,"includeInBackups":false,
             "kernelSU":{"on":true,"attention":"something-new"}}
            """
        let read = try JSONDecoder().decode(Guest.self, from: Data(odd.utf8))
        #expect(read.root.on && read.root.attention == nil)
    }

    @Test func turningRootOffKeepsTheManagerAndClearsThePause() {
        var root = RootState()
        root.setOn(true)
        root.appVersionCode = 32_767
        root.appEverHandled = true
        root.attention = .failedStart
        root.setOn(false)
        #expect(!root.on && root.attention == nil && root.appVersionCode == 32_767)
        // The guest still has had the app.
        #expect(root.appEverHandled)
        root.attention = .failedStart
        root.tryAgain()
        #expect(root.on && root.attention == nil && !root.paused)
    }

    @Test func aStartBootsRootedOnlyWhenEverythingAllowsIt() {
        var guest = Guest.fresh(on: host)
        #expect(!guest.bootsRooted(mode: .normal, releaseCarriesRoot: true))
        guest.root.setOn(true)
        #expect(guest.bootsRooted(mode: .normal, releaseCarriesRoot: true))
        #expect(!guest.bootsRooted(mode: .normal, releaseCarriesRoot: false), "a release with no root")
        #expect(!guest.bootsRooted(mode: .recovery, releaseCarriesRoot: true), "recovery has its own ramdisk")
        #expect(!guest.bootsRooted(mode: .normal, releaseCarriesRoot: true, withoutRootOnce: true))
        guest.root.attention = .failedStart
        #expect(!guest.bootsRooted(mode: .normal, releaseCarriesRoot: true), "paused after a failed start")
        guest.root.attention = .stoppedStart
        #expect(guest.bootsRooted(mode: .normal, releaseCarriesRoot: true), "a stop is no failure")
        guest.root.attention = .turnedOffAfterFailure
        guest.root.on = false
        #expect(!guest.bootsRooted(mode: .normal, releaseCarriesRoot: true))
    }

    @Test func aStepThatRanEarlierAddsOnlyTheAppsBookkeeping() {
        var learned = RootState()
        learned.on = true
        learned.startRooted = true
        learned.appVersionCode = 32_767
        learned.appEverHandled = true
        learned.appInstall = .init(reason: .absent, installed: true)
        // The state as it is now: the person turned KernelSU off and on again, and a start paused it.
        var now = RootState()
        now.on = true
        now.attention = .failedStart
        now.adoptApp(from: learned)
        #expect(now.on && now.attention == .failedStart && !now.startRooted)
        #expect(now.appVersionCode == 32_767 && now.appEverHandled && now.appInstall == learned.appInstall)
        // Root was turned off while the step ran: no period begins, and the switch stays off.
        var off = RootState()
        off.adoptApp(from: learned)
        #expect(!off.on && off.appVersionCode == nil && off.appInstall == nil)
        // Not even that the application ever put the app in: after off and on, that would suppress the install.
        #expect(!off.appEverHandled)
        // A newer code already recorded is not lowered.
        var newer = RootState()
        newer.on = true
        newer.appVersionCode = 33_000
        newer.adoptApp(from: learned)
        #expect(newer.appVersionCode == 33_000)
    }

    @Test func aFactoryResetKeepsTheChoiceAndForgetsTheApp() {
        var guest = Guest.fresh(on: host)
        guest.root.setOn(true)
        guest.root.startRooted = true
        guest.root.appVersionCode = 32_767
        guest.root.appEverHandled = true
        guest.root.appInstall = .init(reason: .absent, installed: true)
        guest.root.attention = .failedStart
        let erased = guest.erased
        #expect(erased.root.on)
        #expect(erased.root.attention == nil && erased.root.appVersionCode == nil && !erased.root.appEverHandled)
        #expect(erased.root.appInstall == nil, "the last install's note outlived the data it was about")
    }

    @Test func aSafeStartIsNeverSavedAndEndsWithAFailedStart() throws {
        var guest = Guest.fresh(on: host)
        guest.root.setOn(true)
        guest.root.startRooted = true
        guest.root.startSafe = true
        let text = String(decoding: try JSONEncoder().encode(guest), as: UTF8.self)
        #expect(!text.contains("startSafe"), "the request of one start is nobody's record")
        let back = try JSONDecoder().decode(Guest.self, from: JSONEncoder().encode(guest))
        #expect(!back.root.startSafe)
        // A start that ended before Android booted asks for nothing again.
        var root = guest.root
        #expect(RootFallbackRule.failed(&root))
        #expect(!root.startRooted && !root.startSafe)
    }

    @Test func theAppAbsentFlagAndTheClosedNoticeAreKeptWithTheGuest() throws {
        var guest = Guest.fresh(on: host)
        guest.root.setOn(true)
        guest.root.appAbsentKept = true
        guest.root.updateNoticeClosed = "lineage24-20261121-r29"
        let back = try JSONDecoder().decode(Guest.self, from: JSONEncoder().encode(guest))
        #expect(back.root == guest.root)
        #expect(back.root.appAbsentKept && back.root.updateNoticeClosed == "lineage24-20261121-r29")
        // A guest stored before the two says no to both.
        let earlier = """
            {"cores":6,"memoryMiB":4096,"capacityGiB":8,"microphone":false,"includeInBackups":false,
             "root":{"on":true,"appVersionCode":31100}}
            """
        let old = try JSONDecoder().decode(Guest.self, from: Data(earlier.utf8))
        #expect(old.root == RootState())
        // A value of another type is no value.
        let odd = """
            {"cores":6,"memoryMiB":4096,"capacityGiB":8,"microphone":false,"includeInBackups":false,
             "kernelSU":{"on":true,"appAbsentKept":"yes","updateNoticeClosed":7}}
            """
        let read = try JSONDecoder().decode(Guest.self, from: Data(odd.utf8))
        #expect(read.root.on && !read.root.appAbsentKept && read.root.updateNoticeClosed == nil)
    }

    @Test func theAppAbsentFlagGoesWithTheSwitchTheDiskTheFailureAndTheReinstall() {
        func flagged() -> RootState {
            var root = RootState()
            root.setOn(true)
            root.appVersionCode = 32_767
            root.appInstall = .init(reason: .absent, installed: true)
            root.appAbsentKept = true
            return root
        }
        var off = flagged()
        off.setOn(false)
        #expect(!off.appAbsentKept)
        var again = flagged()
        again.setOn(true)
        #expect(!again.appAbsentKept, "a new period has not found anything")
        var replaced = flagged()
        replaced.dataDiskReplaced()
        #expect(!replaced.appAbsentKept)
        var turnedOff = flagged()
        #expect(RootFallbackRule.failed(&turnedOff, behaviour: .turnOff))
        #expect(!turnedOff.appAbsentKept)
        #expect(turnedOff.appVersionCode == 32_767 && turnedOff.appInstall == flagged().appInstall)
        var paused = flagged()
        #expect(RootFallbackRule.failed(&paused))
        #expect(paused.appAbsentKept, "a pause is not the end of the period")
        var forgotten = flagged()
        forgotten.appEverHandled = true
        forgotten.forgetApp()
        #expect(forgotten.on && forgotten.appVersionCode == nil && forgotten.appInstall == nil && !forgotten.appAbsentKept)
        #expect(forgotten.appEverHandled, "the guest has had the app")
        // What the rule records after an install clears it too.
        #expect(!RootInstallRule.recorded(flagged(), versionCode: 32_767).appAbsentKept)
    }

    @Test func aStepThatRanEarlierNeverBringsTheAbsentFlagBack() {
        var learned = flagged(on: true)
        learned.appAbsentKept = true
        var now = flagged(on: true)
        now.appAbsentKept = false
        now.adoptApp(from: learned)
        #expect(!now.appAbsentKept, "the finding is the model's to apply, with its boot and period")
    }

    private func flagged(on: Bool) -> RootState {
        var root = RootState()
        root.on = on
        return root
    }
}

struct KernelSUManagerTests {
    private func output(_ text: String, exit: Int? = 0) -> GuestShellOutput { GuestShellOutput(text: text, exitCode: exit) }

    @Test func readsTheVersionCodeOfTheExactPackage() {
        #expect(KernelSUManager.presence(of: output("")) == .absent)
        #expect(KernelSUManager.presence(of: output("package:me.weishu.kernelsu versionCode:32767\n")) == .installed(versionCode: 32_767))
        #expect(KernelSUManager.presence(of: output("package:me.weishu.kernelsu.stub versionCode:1\n")) == .absent)
        #expect(
            KernelSUManager.presence(
                of: output("package:me.weishu.kernelsu.stub versionCode:1\npackage:me.weishu.kernelsu versionCode:27000\r\n"))
                == .installed(versionCode: 27_000))
    }

    @Test func anAnswerThatIsNotTheLineIsNoAnswer() {
        #expect(KernelSUManager.presence(of: output("", exit: 1)) == .unknown)
        #expect(KernelSUManager.presence(of: output("", exit: nil)) == .unknown)
        #expect(KernelSUManager.presence(of: output("Error: unknown option --show-versioncode")) == .unknown)
        #expect(KernelSUManager.presence(of: output("package:me.weishu.kernelsu\n")) == .unknown)
        #expect(KernelSUManager.presence(of: output("package:me.weishu.kernelsu versionCode:abc\n")) == .unknown)
        #expect(KernelSUManager.presence(of: output("package:me.weishu.kernelsu versionCode:-4\n")) == .unknown)
    }

    @Test func theCommandsNameOnlyThePackage() {
        #expect(KernelSUManager.probeCommand == "pm list packages --show-versioncode me.weishu.kernelsu")
        #expect(KernelSUManager.resolveCommand.hasSuffix(" me.weishu.kernelsu"))
    }
}

struct RootRulesTests {
    private func state(period: Int? = nil, ever: Bool = false) -> RootState {
        var state = RootState()
        state.on = true
        state.appVersionCode = period
        state.appEverHandled = ever
        return state
    }

    @Test func anAbsentAppIsInstalledOnlyWithoutAReceiptByDefault() {
        #expect(RootInstallRule.policy == .unlessPreviouslyInstalled)
        #expect(RootInstallRule.opensAppAfterInstall)
        #expect(RootInstallRule.decide(presence: .absent, carriedVersionCode: 32_767, state: state()) == .install)
        #expect(RootInstallRule.decide(presence: .unknown, carriedVersionCode: 32_767, state: state()) == .install)
        // The person removed it after the application put it in: it stays removed.
        #expect(RootInstallRule.decide(presence: .absent, carriedVersionCode: 32_767, state: state(period: 32_767)) == .none)
        // An older app is updated whatever the period says.
        #expect(RootInstallRule.decide(presence: .installed(versionCode: 27_000), carriedVersionCode: 32_767, state: state(period: 27_000)) == .install)
        // An app the state says the application put in for this release is left alone.
        #expect(RootInstallRule.decide(presence: .installed(versionCode: 32_767), carriedVersionCode: 32_767, state: state(period: 32_767)) == .none)
        #expect(RootInstallRule.decide(presence: .installed(versionCode: 33_000), carriedVersionCode: 32_767, state: state(period: 32_767)) == .none)
        // One of the carried version that the state does not say it put in is installed over.
        #expect(RootInstallRule.decide(presence: .installed(versionCode: 32_767), carriedVersionCode: 32_767, state: state()) == .install)
        // A newer one is left alone, recorded or not: Android refuses the downgrade.
        #expect(RootInstallRule.decide(presence: .installed(versionCode: 33_000), carriedVersionCode: 32_767, state: state()) == .none)
        #expect(RootInstallRule.decide(presence: .installed(versionCode: 33_000), carriedVersionCode: 32_767, state: state(period: 27_000)) == .none)
        #expect(RootInstallRule.decide(presence: .installed(versionCode: 32_767), carriedVersionCode: 32_768, state: state(period: 32_767)) == .install)
        #expect(RootInstallRule.decide(presence: .installed(versionCode: 32_768), carriedVersionCode: 32_768, state: state(period: 32_767)) == .install)
    }

    @Test func theOtherChoicesOfTheDecisionAreOneConstantAway() {
        for (policy, period, ever, expected) in [
            (RootInstallRule.Policy.everyRootedBoot, 32_767 as Int?, true, RootInstallRule.Action.install),
            (.oncePerGuest, nil, false, .install),
            (.oncePerGuest, nil, true, .none),
            (.oncePerGuest, 32_767, true, .none),
            (.unlessPreviouslyInstalled, nil, true, .install),
        ] {
            #expect(
                RootInstallRule.decide(
                    presence: .absent, carriedVersionCode: 32_767, state: state(period: period, ever: ever), policy: policy)
                    == expected, "\(policy) \(String(describing: period)) \(ever)")
        }
    }

    @Test func theRuleRemembersWhatItPutIn() {
        let first = RootInstallRule.recorded(state(), versionCode: 32_767)
        #expect(first.appVersionCode == 32_767 && first.appEverHandled)
        // A lower code seen later does not lower the memory.
        #expect(RootInstallRule.recorded(first, versionCode: 27_000).appVersionCode == 32_767)
    }

    @Test func switchingKernelsPreservesTheManagerReceipt() throws {
        var stored = state(period: 32767, ever: true)
        stored.appInstall = .init(reason: .absent, installed: true, opened: true)
        let receipt = stored.appInstall
        for enabled in [false, true] {
            stored.setOn(enabled)
            stored = try JSONDecoder().decode(RootState.self, from: JSONEncoder().encode(stored))
            #expect(stored.on == enabled && stored.appVersionCode == 32767 && stored.appEverHandled)
            #expect(stored.appInstall == receipt)
            #expect(!stored.startRooted && !stored.startSafe)
        }
        #expect(RootInstallRule.decide(presence: .installed(versionCode: 32767), carriedVersionCode: 32767, state: stored) == .none)
    }

    @Test func switchingOffAndOnDoesNotReinstallARemovedManager() {
        var stored = state(period: 32_767, ever: true)
        stored.setOn(false)
        stored.setOn(true)
        #expect(RootInstallRule.decide(presence: .absent, carriedVersionCode: 32_767, state: stored) == .none)
        stored.forgetApp()
        #expect(RootInstallRule.decide(presence: .absent, carriedVersionCode: 32_767, state: stored) == .install)
    }

    @Test func aFailedStartPausesRootByDefault() {
        #expect(RootFallbackRule.behaviour == .bootStockOnce)
        var root = state()
        root.startRooted = true
        #expect(RootFallbackRule.failed(&root))
        #expect(root.on && !root.startRooted && root.paused && root.attention == .failedStart)
        var other = state()
        #expect(RootFallbackRule.failed(&other, behaviour: .turnOff))
        #expect(!other.on && other.attention == .turnedOffAfterFailure)
        var none = state()
        #expect(!RootFallbackRule.failed(&none, behaviour: .none))
        #expect(none.on && none.attention == nil)
    }

    @Test func aStopBeforeBootOffersAStartWithoutRoot() {
        var root = state()
        RootFallbackRule.stopped(&root)
        #expect(root.attention == .stoppedStart && root.on)
        // It never replaces a decision that waits.
        var paused = state()
        paused.attention = .failedStart
        RootFallbackRule.stopped(&paused)
        #expect(paused.attention == .failedStart)
    }
}

struct RootFallbackRecordTests {
    private func record(
        end: String, status: Int = 0, boot: String? = "unfinished", running: Bool = false,
        ramdisk: String? = "stock", kernel: String? = "kernelsu"
    ) throws -> SessionRecord {
        var text = "uml-session 8\nstate \(running ? "running" : "ended")\nend \(end)\nstatus \(status)\npid 1\n"
        if let boot { text += "boot \(boot)\nrestarts 0\n" }
        if let kernel { text += "android-kernel \(kernel)\n" }
        if let ramdisk { text += "ramdisk \(ramdisk)\n" }
        return try #require(SessionRecord(text: text))
    }

    @Test func aKernelThatEndedTheStartBeforeAndroidBootedIsAFailedStart() throws {
        #expect(RootFallbackRule.endedBeforeBoot(try record(end: "guest-panic")))
        #expect(RootFallbackRule.endedBeforeBoot(try record(end: "kernel-abort")))
        #expect(RootFallbackRule.endedBeforeBoot(try record(end: "kernel-exit", status: 1)))
    }

    @Test func aRootedStartThatPanickedBeforeInitSaidAnythingIsAFailedStartToo() throws {
        // A ramdisk with no /init, or an init that dies before AOSP's
        // first stage: the runtime saw no output of init, so the boot is "unobserved".
        for end in ["guest-panic", "kernel-abort"] {
            let ended = try record(end: end, boot: "unobserved")
            #expect(ended.bootProgress == .unobserved && ended.bootFinished == nil)
            #expect(RootFallbackRule.endedBeforeBoot(ended), "\(end)")
        }
        #expect(RootFallbackRule.endedBeforeBoot(try record(end: "kernel-exit", status: 2, boot: "unobserved")))
    }

    @Test func onlyABootThatTheRecordSaysUsedTheKernelSUKernelCounts() throws {
        // A restart in place into recovery, or a stock start: whatever the application asked for.
        #expect(!RootFallbackRule.endedBeforeBoot(try record(end: "guest-panic", ramdisk: "recovery")))
        #expect(!RootFallbackRule.endedBeforeBoot(try record(end: "guest-panic", boot: "unobserved", ramdisk: "recovery")))
        for kernel in ["stock", "unknown", nil] as [String?] {
            #expect(!RootFallbackRule.endedBeforeBoot(try record(end: "guest-panic", kernel: kernel)))
        }
        let legacy = try record(end: "guest-panic", ramdisk: "root", kernel: nil)
        #expect(legacy.ramdisk == .root && legacy.androidKernel == nil && !legacy.usedKernelSU)
        #expect(!RootFallbackRule.endedBeforeBoot(legacy))
        #expect(!RootFallbackRule.endedBeforeBoot(try record(end: "guest-panic", ramdisk: "root")))
        // A record that names no ramdisk (an earlier runtime, a boot never begun) is no rooted boot.
        #expect(!RootFallbackRule.endedBeforeBoot(try record(end: "guest-panic", ramdisk: nil)))
        #expect(!RootFallbackRule.endedBeforeBoot(try record(end: "guest-panic", boot: "unobserved", ramdisk: nil)))
        // A record with no boot evidence at all, even one that names the ramdisk.
        #expect(!RootFallbackRule.endedBeforeBoot(try record(end: "guest-panic", boot: nil)))
    }

    @Test func everyOtherEndTakesTheOrdinaryPaths() throws {
        // Android had booted, or the record does not say.
        #expect(!RootFallbackRule.endedBeforeBoot(try record(end: "guest-panic", boot: "completed")))
        #expect(!RootFallbackRule.endedBeforeBoot(try record(end: "guest-panic", boot: nil)))
        // A kernel's clean exit, a stop, a power-off.
        #expect(!RootFallbackRule.endedBeforeBoot(try record(end: "kernel-exit", status: 0)))
        for end in ["powered-off", "restarted", "stopped", "host-fault", "hibernation-restore-failed", "process-exit", "failed"] {
            let ended = try record(end: end, status: 1)
            #expect(!RootFallbackRule.endedBeforeBoot(ended), "\(end)")
            #expect(!RootFallbackRule.endedBeforeBoot(try record(end: end, status: 1, boot: "unobserved")), "\(end) unobserved")
        }
        // The system or the person ended the process: the record is still running.
        #expect(!RootFallbackRule.endedBeforeBoot(try record(end: "running", running: true)))
        #expect(!RootFallbackRule.endedBeforeBoot(try record(end: "guest-panic", running: true)))
    }

    @Test func aRestartLoopBeforeBootIsAFailedStartToo() {
        #expect(RootFallbackRule.endedBeforeBoot(RunEnd(result: -100, restartedInALoop: true), bootCompleted: false))
        #expect(!RootFallbackRule.endedBeforeBoot(RunEnd(result: -100, restartedInALoop: true), bootCompleted: true))
        #expect(!RootFallbackRule.endedBeforeBoot(RunEnd(result: -101, memoryRefusedMiB: 4096), bootCompleted: false))
        #expect(!RootFallbackRule.endedBeforeBoot(RunEnd(result: 0, stoppedByUser: true), bootCompleted: false))
    }
}

/// A guest shell that answers by command and remembers what it was asked.
final class RootScriptedShell: GuestShell, @unchecked Sendable {
    private let lock = NSLock()
    private var asked: [String] = []
    private let answer: @Sendable (String) async throws -> GuestShellOutput

    init(_ answer: @escaping @Sendable (String) async throws -> GuestShellOutput) { self.answer = answer }

    var commands: [String] { lock.withLock { asked } }

    func run(_ command: String, limit: Duration) async throws -> GuestShellOutput {
        lock.withLock { asked.append(command) }
        return try await answer(command)
    }
}

actor RootCounter {
    private(set) var value = 0
    func bump() { value += 1 }
}

@Suite struct RootReportTests {
    private let release = RootRelease.manager

    @Test func aStockGuestSaysSoInFourLines() {
        let text = RootReport.text(state: RootState(), release: nil, lastBoot: .stock)
        #expect(text.split(separator: "\n").count == 4)
        #expect(text.contains("root switch: off"))
        #expect(text.contains("bundled Manager: no"))
    }

    @Test func theLastBootsKernelIsWhatTheRecordSaysAndNotWhatWasAskedFor() {
        var state = RootState()
        state.on = true
        // A failed rooted start pauses root and asks for none: the report still says what booted.
        state.attention = .failedStart
        #expect(RootReport.text(state: state, release: release, lastBoot: .kernelsu).contains("booted the KernelSU kernel: yes"))
        #expect(RootReport.text(state: state, release: release, lastBoot: .stock).contains("booted the KernelSU kernel: no"))
        #expect(RootReport.text(state: state, release: release, lastBoot: nil).contains("booted the KernelSU kernel: unknown"))
    }

    @Test func aRootedGuestNamesTheKernelSUVersionAndWhatTheApplicationRecorded() {
        var state = RootState()
        state.on = true
        state.appVersionCode = 32767
        let text = RootReport.text(state: state, release: release, lastBoot: .kernelsu)
        #expect(text.contains("root switch: on"))
        #expect(text.contains("booted the KernelSU kernel: yes"))
        #expect(text.contains("KernelSU Manager v3.3.2 (32767)"))
        #expect(text.contains("version code the application recorded: 32767"))
    }

    @Test func theLastInstallAndItsReasonAreInTheReport() {
        var state = RootState()
        state.on = true
        for (reason, words) in [
            (RootState.AppInstall.Reason.absent, "not in the virtual machine"),
            (.older, "older than the release's"),
            (.notRecorded, "not recorded as put in by the application for this release"),
        ] {
            state.appInstall = .init(reason: reason, installed: reason != .older)
            let text = RootReport.text(state: state, release: release)
            #expect(text.contains("last KernelSU Manager install: \(reason == .older ? "did not finish" : "done"), the app "))
            #expect(text.contains(words), "\(reason)")
        }
        // The note is kept with the guest, and switching to stock preserves it.
        let decoded = try? JSONDecoder().decode(RootState.self, from: JSONEncoder().encode(state))
        #expect(decoded?.appInstall == state.appInstall)
        state.setOn(false)
        #expect(state.appInstall == decoded?.appInstall)
    }

    @Test func theOpenAfterTheLastInstallIsInTheReportWhenOneWasTried() {
        var state = RootState()
        state.on = true
        state.appInstall = .init(reason: .absent, installed: true)
        #expect(!RootReport.text(state: state, release: release).contains("on the screen"), "no open was tried: no line")
        state.appInstall = .init(reason: .absent, installed: true, opened: true)
        #expect(RootReport.text(state: state, release: release).contains("KernelSU Manager on the screen after that install: yes\n"))
        state.appInstall = .init(reason: .absent, installed: true, opened: false)
        #expect(RootReport.text(state: state, release: release).contains("KernelSU Manager on the screen after that install: no\n"))
        // Kept with the guest, and a state an older application saved reads back with no open recorded.
        let decoded = try? JSONDecoder().decode(RootState.self, from: JSONEncoder().encode(state))
        #expect(decoded?.appInstall == .init(reason: .absent, installed: true, opened: false))
        let older = #"{"on":true,"appInstall":{"reason":"absent","installed":true}}"#
        let read = try? JSONDecoder().decode(RootState.self, from: Data(older.utf8))
        #expect(read?.appInstall == .init(reason: .absent, installed: true, opened: nil))
    }

    @Test func aSafeStartIsOneLineOfTheReportAndOnlyWhenItWas() {
        var state = RootState()
        state.on = true
        let ordinary = RootReport.text(state: state, release: release, lastBoot: .kernelsu)
        #expect(!ordinary.contains("safe mode"))
        let safe = RootReport.text(state: state, release: release, lastBoot: .kernelsu, safeStart: true)
        #expect(safe.contains("last start: safe mode\n"))
        #expect(safe.split(separator: "\n").count == ordinary.split(separator: "\n").count + 1)
        #expect(!safe.contains("/"))
        let entry = RootReport.entry(state: state, release: release, lastBoot: .kernelsu, safeStart: true)
        #expect(String(decoding: entry.data, as: UTF8.self) == safe)
    }

    @Test func aPausedGuestSaysWhy() {
        var state = RootState()
        state.on = true
        state.attention = .failedStart
        #expect(RootReport.text(state: state, release: release).contains("paused: a start with root ended before Android booted"))
    }

    @Test func theEntryIsNamedForTheReportAndCarriesNoPathOrIdentifier() {
        let entry = RootReport.entry(state: RootState(), release: nil)
        #expect(entry.name == "andarium/root.txt")
        let text = String(decoding: entry.data, as: UTF8.self)
        #expect(!text.contains("/"))
    }
}
