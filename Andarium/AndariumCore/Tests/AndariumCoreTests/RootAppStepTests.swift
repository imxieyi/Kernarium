// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation
import Testing

@testable import AndariumCore

/// The boot screen's KernelSU Manager step: what it asks the guest, when it
/// installs, and the shared deadline for checking, installing and opening it.
@Suite(.aheadOfTheBurst)
struct RootAppStepTests {
    private let release = RootRelease.manager
    private var rooted: RootState {
        var state = RootState()
        state.on = true
        return state
    }

    /// A wait that a cancel does not end and that holds no thread, so that a
    /// suite running beside others is not starved by it.
    private static func waitThatACancelDoesNotEnd(seconds: Double) async {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { continuation.resume() }
        }
    }

    /// What the opening does when it has to try again: no waits are made.
    private let noWait: @Sendable (Duration) async -> Void = { _ in }

    /// Whether `entered` was bumped within `seconds` of real time: a step that
    /// never reaches the command fails its test promptly instead of waiting for ever.
    private static func waitForEntry(_ entered: RootCounter, seconds: Double = 10) async -> Bool {
        let end = ContinuousClock.now.advanced(by: .seconds(seconds))
        while ContinuousClock.now < end {
            if await entered.value > 0 { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return await entered.value > 0
    }

    private func shell(_ probe: String, exit: Int = 0) -> RootScriptedShell {
        RootScriptedShell { command in
            switch command {
            case KernelSUManager.probeCommand: return GuestShellOutput(text: probe, exitCode: exit)
            case KernelSUManager.userStateCommand: return GuestShellOutput(text: "RUNNING_UNLOCKED\n", exitCode: 0)
            case KernelSUManager.resolveCommand: return GuestShellOutput(text: ManagerGuest.resolved, exitCode: 0)
            case KernelSUManager.focusCommand: return GuestShellOutput(text: ManagerGuest.focused, exitCode: 0)
            default:
                return command.hasPrefix("am start")
                    ? GuestShellOutput(text: ManagerGuest.started, exitCode: 0) : GuestShellOutput(text: "", exitCode: 0)
            }
        }
    }

    @Test func anAbsentAppIsInstalledAndOpened() async {
        let shell = shell("")
        let showed = RootCounter()
        let installed = RootCounter()
        let outcome = await RootAppStep.run(
            shell: shell, release: release, state: rooted,
            installing: { await showed.bump() }, install: { await installed.bump() })
        guard case .installed(let state) = outcome else { Issue.record("not installed: \(outcome)"); return }
        #expect(state.appVersionCode == 32_767 && state.appEverHandled && state.on)
        let shown = await showed.value
        let done = await installed.value
        #expect(shown == 1 && done == 1)
        #expect(state.appInstall == .init(reason: .absent, installed: true, opened: true))
        #expect(shell.commands == [
            KernelSUManager.probeCommand, KernelSUManager.userStateCommand, KernelSUManager.resolveCommand,
            KernelSUManager.startCommand(component: "me.weishu.kernelsu/.ui.MainActivity"), KernelSUManager.focusCommand,
        ])
    }

    @Test func anAppThatDoesNotOpenIsRecordedAndIsNoFailure() async {
        let guest = ManagerGuest(.init(refusedStarts: .max))
        let sleeps = RecordedSleeps()
        let outcome = await RootAppStep.run(
            shell: guest, release: release, state: rooted, installing: {}, install: {},
            sleep: { await sleeps.add($0) })
        guard case .installed(let state) = outcome else { Issue.record("an installed app was reported as \(outcome)"); return }
        #expect(!outcome.isFailure)
        #expect(state.appVersionCode == 32_767 && state.appEverHandled && state.on, "the install is recorded whatever the open did")
        #expect(state.appInstall == .init(reason: .absent, installed: true, opened: false))
        #expect(guest.count(KernelSUManager.startCommand(component: "me.weishu.kernelsu/.ui.MainActivity")) == KernelSUManagerOpening.Policy.standard.attempts)
        let waits = await sleeps.waits
        #expect(waits.count == KernelSUManagerOpening.Policy.standard.attempts - 1)
    }

    @Test func aLauncherActivityTheGuestCannotNameIsARecordedFailedOpenAndNothingIsStarted() async {
        // A package whose launcher the resolver does not know: the open fails, the install stands, the start goes on.
        let guest = ManagerGuest(.init(unresolvedAsks: .max))
        let outcome = await RootAppStep.run(
            shell: guest, release: release, state: rooted, installing: {}, install: {}, sleep: noWait)
        guard case .installed(let state) = outcome else { Issue.record("\(outcome)"); return }
        #expect(!outcome.isFailure)
        #expect(state.appInstall == .init(reason: .absent, installed: true, opened: false))
        #expect(!guest.commands.contains { $0.hasPrefix("am start") })
    }

    @Test func anUnrelatedPackageDoesNotTriggerReinstallationWithAReceipt() async {
        // A different package does not count as the Manager. The installation receipt survives.
        var state = rooted
        state.appVersionCode = 32_767
        let guest = ManagerGuest(.init(presence: "package:com.example.hidden versionCode:32767\n"))
        let outcome = await RootAppStep.run(
            shell: guest, release: release, state: state, installing: { Issue.record("installed again") },
            install: { Issue.record("installed again") }, sleep: noWait)
        #expect(outcome == .absentKept, "the absent app is what Home offers to put back")
        #expect(guest.commands == [KernelSUManager.probeCommand], "nothing is started or waited for")
    }

    @Test func anAppThatOpensOnlyAfterTheUnlockIsOpened() async {
        let guest = ManagerGuest(.init(lockedAsks: 4, refusedStarts: 1))
        let outcome = await RootAppStep.run(
            shell: guest, release: release, state: rooted, installing: {}, install: {}, sleep: noWait)
        guard case .installed(let state) = outcome else { Issue.record("\(outcome)"); return }
        #expect(state.appInstall?.opened == true)
        #expect(guest.count(KernelSUManager.userStateCommand) == 5)
    }

    @Test func thePolicyTheStepIsGivenIsTheOneTheOpeningUses() async {
        let guest = ManagerGuest(.init(refusedStarts: .max))
        let few = KernelSUManagerOpening.Policy(
            unlockPolls: 1, pollInterval: .milliseconds(1), attempts: 2, retryInterval: .milliseconds(1),
            commandLimit: .seconds(1))
        let outcome = await RootAppStep.run(
            shell: guest, release: release, state: rooted, installing: {}, install: {}, opening: few, sleep: noWait)
        guard case .installed(let state) = outcome else { Issue.record("\(outcome)"); return }
        #expect(state.appInstall?.opened == false)
        #expect(guest.count(KernelSUManager.resolveCommand) == 2)
    }

    @Test func anAppTheApplicationPutInForThisReleaseIsLeftAlone() async {
        var state = rooted
        state.appVersionCode = 32_767
        let shell = shell("package:me.weishu.kernelsu versionCode:32767\n")
        let showed = RootCounter()
        let outcome = await RootAppStep.run(
            shell: shell, release: release, state: state,
            installing: { await showed.bump() }, install: { Issue.record("installed a current app") })
        #expect(outcome == .appPresent)
        let shown = await showed.value
        #expect(shown == 0, "no step is shown for a boot that installs nothing")
        #expect(shell.commands == [KernelSUManager.probeCommand])
    }

    @Test func aPackageTheStateDoesNotSayWePutInIsInstalledOverNotRecordedAsOurs() async {
        // The same package name and version code as the release's: only its
        // signature says whose it is, and the package manager checks that.
        for line in ["package:me.weishu.kernelsu versionCode:32767\n"] {
            let shell = shell(line)
            let installed = RootCounter()
            let outcome = await RootAppStep.run(
                shell: shell, release: release, state: rooted,
                installing: {}, install: { await installed.bump() })
            guard case .installed(let state) = outcome else { Issue.record("\(line): \(outcome)"); continue }
            let done = await installed.value
            #expect(done == 1, Comment(rawValue: line))
            #expect(state.appInstall == .init(reason: .notRecorded, installed: true, opened: true), Comment(rawValue: line))
            #expect(state.appVersionCode == 32_767)
            #expect(!shell.commands.contains { $0.contains("uninstall") }, "the person's app is never removed")
        }
    }

    @Test func aNewerPackageTheStateDoesNotRecordIsLeftAloneAtEveryStart() async {
        // The person's newer official app, after root was turned off and on or a snapshot was restored:
        // Android would refuse the downgrade, so no install is tried and no alert would follow.
        for boot in 1...2 {
            let shell = shell("package:me.weishu.kernelsu versionCode:32768\n")
            let showed = RootCounter()
            let outcome = await RootAppStep.run(
                shell: shell, release: release, state: rooted,
                installing: { await showed.bump() }, install: { Issue.record("a newer app was installed over") })
            #expect(outcome == .appPresent, "boot \(boot)")
            let shown = await showed.value
            #expect(shown == 0, "boot \(boot)")
            #expect(shell.commands == [KernelSUManager.probeCommand], "boot \(boot)")
        }
    }

    @Test func aSignatureMismatchFailsTheInstallAndTheReasonIsKept() async {
        struct Incompatible: Error {}
        let outcome = await RootAppStep.run(
            shell: shell("package:me.weishu.kernelsu versionCode:32767\n"), release: release, state: rooted,
            installing: {}, install: { throw Incompatible() })
        guard case .failed(let state) = outcome else { Issue.record("\(outcome)"); return }
        #expect(state.appInstall == .init(reason: .notRecorded, installed: false))
        #expect(state.appVersionCode == nil, "a failed install records no version")
    }

    @Test func anOlderAppIsUpdated() async {
        let outcome = await RootAppStep.run(
            shell: shell("package:me.weishu.kernelsu versionCode:27000\n"), release: release, state: rooted,
            installing: {}, install: {})
        guard case .installed(let state) = outcome else { Issue.record("\(outcome)"); return }
        #expect(state.appVersionCode == 32_767)
        #expect(state.appInstall == .init(reason: .older, installed: true, opened: true))
    }

    @Test func anAppThePersonRemovedStaysRemovedWithinThePeriod() async {
        var state = rooted
        state.appVersionCode = 32_767
        let showed = RootCounter()
        let outcome = await RootAppStep.run(
            shell: shell(""), release: release, state: state,
            installing: { await showed.bump() }, install: { Issue.record("installed again") })
        #expect(outcome == .absentKept)
        let shown = await showed.value
        #expect(shown == 0)
    }

    @Test func aPresentAppOfAnyVersionIsFoundWhereverTheRuleLeavesItAlone() async {
        var state = rooted
        state.appVersionCode = 32_767
        for line in ["package:me.weishu.kernelsu versionCode:32767\n", "package:me.weishu.kernelsu versionCode:33000\n"] {
            let outcome = await RootAppStep.run(
                shell: shell(line), release: release, state: state,
                installing: { Issue.record("installed again") }, install: { Issue.record("installed again") })
            #expect(outcome == .appPresent, Comment(rawValue: line))
        }
    }

    @Test func aGuestThatCannotBeAskedIsNoFindingOfAnAbsentApp() async {
        // The flag says the last start found the app absent: an answer that is no answer finds nothing.
        var state = rooted
        state.appVersionCode = 32_767
        for exit in [1, 255] {
            let outcome = await RootAppStep.run(
                shell: shell("", exit: exit), release: release, state: state,
                installing: { Issue.record("installed again") }, install: { Issue.record("installed again") })
            #expect(outcome == .notNeeded, "exit \(exit)")
        }
        let garbled = await RootAppStep.run(
            shell: shell("not a package line\n"), release: release, state: state,
            installing: { Issue.record("installed again") }, install: { Issue.record("installed again") })
        #expect(garbled == .notNeeded)
    }

    @Test func anAbsentAppThatTheRuleInstallsIsNoAbsentKept() async {
        // Nothing recorded: the rule puts the app in, whatever the flag said.
        var state = rooted
        state.appAbsentKept = true
        let outcome = await RootAppStep.run(
            shell: shell(""), release: release, state: state, installing: {}, install: {})
        guard case .installed(let learned) = outcome else { Issue.record("\(outcome)"); return }
        #expect(!learned.appAbsentKept)
        #expect(learned.appVersionCode == 32_767)
    }

    @Test func aFailedInstallEndsTheStepAsAFailure() async {
        struct Refused: Error {}
        let shell = shell("")
        let outcome = await RootAppStep.run(
            shell: shell, release: release, state: rooted, installing: {}, install: { throw Refused() })
        #expect(outcome.isFailure)
        #expect(!shell.commands.contains { $0.hasPrefix("am start") }, "nothing is opened after a failure")
        #expect(!shell.commands.contains(KernelSUManager.userStateCommand), "and no wait for the unlock is made")
    }

    @Test func theBoundEndsAnInstallThatNeverFinishes() async {
        let started = ContinuousClock.now
        let outcome = await RootAppStep.run(
            shell: shell(""), release: release, state: rooted, installing: {},
            install: { try await Task.sleep(for: .seconds(60)) }, limit: .milliseconds(200))
        #expect(outcome.isFailure)
        #expect(ContinuousClock.now - started < .seconds(10))
    }

    @Test func theBoundIsReleasedEvenWhenTheWorkIgnoresItsCancellation() async {
        // The waits are long against the bound and the checks are loose: a
        // suite that runs beside others may hold the pool for seconds.
        let started = ContinuousClock.now
        let outcome = await RootAppStep.run(
            shell: shell(""), release: release, state: rooted, installing: {},
            install: { await Self.waitThatACancelDoesNotEnd(seconds: 40) },
            limit: .milliseconds(200))
        #expect(outcome.isFailure)
        #expect(ContinuousClock.now - started < .seconds(20))
    }

    @Test func openingTheAppIsInsideTheBoundAndSaysNothingOfTheInstall() async {
        // The guest is unlocked and names the launcher, so the start is reached and then hangs. The bound is
        // counted on a clock the test moves once the start is entered, so no load on this machine can end it
        // before the start is reached.
        let clock = ScriptedClock()
        let entered = RootCounter()
        let hungStart = RootScriptedShell { command in
            switch command {
            case KernelSUManager.userStateCommand: return GuestShellOutput(text: "RUNNING_UNLOCKED\n", exitCode: 0)
            case KernelSUManager.resolveCommand: return GuestShellOutput(text: ManagerGuest.resolved, exitCode: 0)
            default:
                if command.hasPrefix("am start") {
                    await entered.bump()
                    await Self.waitThatACancelDoesNotEnd(seconds: 40)
                }
                return GuestShellOutput(text: "", exitCode: 0)
            }
        }
        let release = release
        let state = rooted
        let clocking = clock.clocking
        let task = Task {
            await RootAppStep.run(
                shell: hungStart, release: release, state: state, installing: {}, install: {}, clocking: clocking)
        }
        let reached = await Self.waitForEntry(entered)
        if !reached { Issue.record("the hung start was never entered") }
        clock.advance(to: RootAppStep.limit)
        let started = ContinuousClock.now
        let outcome = await task.value
        guard case .installed(let learned) = outcome else { Issue.record("an installed app was reported as \(outcome)"); return }
        let enteredTimes = await entered.value
        #expect(enteredTimes == 1, "the hung start was entered once")
        #expect(learned.appInstall?.opened == false, "an open the bound ended is not an open")
        #expect(ContinuousClock.now - started < .seconds(20), "the open waited past the bound")
    }

    @Test func everyTimerOfTheStepEndsAtTheOriginalDeadlineWhateverTheClockDidMeanwhile() async {
        // Every read of the time costs a second, as a timer that starts late would find it.
        let clock = ScriptedClock(tick: .seconds(1))
        let outcome = await RootAppStep.run(
            shell: ManagerGuest(), release: release, state: rooted, installing: {}, install: {}, sleep: noWait,
            clocking: clock.clocking)
        guard case .installed(let state) = outcome else { Issue.record("\(outcome)"); return }
        #expect(state.appInstall?.opened == true)
        let deadline = clock.instant(at: RootAppStep.limit)
        // Both timer tasks register their wait when they first run, which may be after the step returned.
        let asked = await clock.requested(atLeast: 2)
        #expect(asked.count == 2, "one timer for the check and the install, one for the opening")
        #expect(asked.allSatisfy { $0 == deadline }, "a timer was set for another instant than the step's deadline")
    }

    @Test func aSilentGuestIsReleasedWhenTheClockReachesTheDeadlineAndNotBefore() async {
        // Leave only five seconds to open the app. The guest never answers the start.
        let clock = ScriptedClock()
        let entered = RootCounter()
        let hungStart = RootScriptedShell { command in
            switch command {
            case KernelSUManager.userStateCommand: return GuestShellOutput(text: "RUNNING_UNLOCKED\n", exitCode: 0)
            case KernelSUManager.resolveCommand: return GuestShellOutput(text: ManagerGuest.resolved, exitCode: 0)
            default:
                if command.hasPrefix("am start") {
                    await entered.bump()
                    await Self.waitThatACancelDoesNotEnd(seconds: 40)
                }
                return GuestShellOutput(text: "", exitCode: 0)
            }
        }
        let finished = RootCounter()
        let release = release
        let state = rooted
        let clocking = clock.clocking
        let task = Task { () -> RootAppStep.Outcome in
            let outcome = await RootAppStep.run(
                shell: hungStart, release: release, state: state, installing: {},
                install: { clock.advance(to: RootAppStep.limit - .seconds(5)) }, clocking: clocking)
            await finished.bump()
            return outcome
        }
        guard await Self.waitForEntry(entered) else {
            Issue.record("the hung start was never entered")
            clock.advance(to: RootAppStep.limit)
            _ = await task.value
            return
        }
        clock.advance(to: RootAppStep.limit - .seconds(1))
        try? await Task.sleep(for: .milliseconds(150))
        let early = await finished.value
        #expect(early == 0, "the step ended before its deadline")
        clock.advance(to: RootAppStep.limit)
        let outcome = await task.value
        guard case .installed(let learned) = outcome else { Issue.record("\(outcome)"); return }
        #expect(learned.appInstall?.opened == false)
    }

    @Test func theWaitsOfTheOpeningAreInsideTheBoundToo() async {
        // Every try is refused and the policy waits a minute between tries: the step still ends with the bound.
        let guest = ManagerGuest(.init(lockedAsks: .max, refusedStarts: .max))
        let slow = KernelSUManagerOpening.Policy(
            unlockPolls: 100, pollInterval: .seconds(60), attempts: 100, retryInterval: .seconds(60),
            commandLimit: .seconds(1))
        let started = ContinuousClock.now
        let outcome = await RootAppStep.run(
            shell: guest, release: release, state: rooted, installing: {}, install: {}, limit: .seconds(1), opening: slow)
        guard case .installed(let state) = outcome else { Issue.record("\(outcome)"); return }
        #expect(state.appInstall?.opened == false)
        #expect(ContinuousClock.now - started < .seconds(20))
    }

    @Test func aBoundThatEndsDuringTheInstallOpensNothing() async {
        let guest = ManagerGuest()
        let outcome = await RootAppStep.run(
            shell: guest, release: release, state: rooted, installing: {},
            install: { try? await Task.sleep(for: .milliseconds(300)) }, limit: .milliseconds(100))
        // The install itself ran past the bound: a failure, and nothing is opened.
        #expect(outcome.isFailure)
        #expect(!guest.commands.contains { $0.hasPrefix("am start") })
    }

    @Test func aCancelledCallerIsReleasedBeforeTheWorkEnds() async {
        let answered = RootCounter()
        let slowAnswer = RootScriptedShell { _ in
            await Self.waitThatACancelDoesNotEnd(seconds: 40)
            await answered.bump()
            return GuestShellOutput(text: "", exitCode: 0)
        }
        let release = release
        let state = rooted
        let task = Task {
            await RootAppStep.run(shell: slowAnswer, release: release, state: state, installing: {}, install: {})
        }
        while slowAnswer.commands.isEmpty { try? await Task.sleep(for: .milliseconds(5)) }
        task.cancel()
        let outcome = await task.value
        let answeredBefore = await answered.value
        #expect(outcome.isFailure)
        #expect(answeredBefore == 0, "a cancelled step kept its caller until the guest answered")
    }

    @Test func aCancelledStepInstallsNothingWhenTheGuestAnswersLate() async {
        let gate = RootCounter()
        let answered = RootCounter()
        let slowAnswer = RootScriptedShell { _ in
            while await gate.value == 0 { try? await Task.sleep(for: .milliseconds(5)) }
            await answered.bump()
            return GuestShellOutput(text: "", exitCode: 0)
        }
        let installed = RootCounter()
        let release = release
        let state = rooted
        let task = Task {
            await RootAppStep.run(
                shell: slowAnswer, release: release, state: state, installing: {}, install: { await installed.bump() })
        }
        while slowAnswer.commands.isEmpty { try? await Task.sleep(for: .milliseconds(5)) }
        task.cancel()
        _ = await task.value
        await gate.bump()
        var waited = 0
        while await answered.value == 0, waited < 4_000 { try? await Task.sleep(for: .milliseconds(5)); waited += 5 }
        try? await Task.sleep(for: .milliseconds(200))
        let done = await installed.value
        #expect(done == 0)
    }

    @Test func aSlowFirstInstallStillGetsItsReceiptAndOpensTheManager() async {
        let clock = ScriptedClock()
        let outcome = await RootAppStep.run(
            shell: shell(""), release: release, state: rooted, installing: {},
            install: { clock.advance(to: .seconds(75)) }, sleep: noWait, clocking: clock.clocking)
        guard case .installed(let state) = outcome else { Issue.record("\(outcome)"); return }
        #expect(state.appVersionCode == release.versionCode)
        #expect(state.appInstall == .init(reason: .absent, installed: true, opened: true))
        #expect(RootAppStep.limit == .seconds(180))
    }

    @Test func theSuiteRunsAheadOfTheRestOfThePackage() async {
        // Its checks are counted in real time, which a whole run's burst of other tests would use up.
        #expect(Task.currentPriority >= .userInitiated)
        let created = await Task { Task.currentPriority }.value
        #expect(created >= .userInitiated, "a task the step creates is ahead of the burst too")
    }

    @Test func aGuestThatCannotBeAskedGetsTheInstallAndItsFailureIsReported() async {
        struct Unreachable: Error {}
        let shell = RootScriptedShell { _ in throw Unreachable() }
        let outcome = await RootAppStep.run(
            shell: shell, release: release, state: rooted, installing: {}, install: { throw Unreachable() })
        #expect(outcome.isFailure)
    }

    @Test func theBootScreenHasAFifthStepOnlyForTheInstall() {
        #expect(BootSteps.count == 4 && BootSteps.countWithRootApp == 5)
        #expect(BootSteps.reportName(ofStep: BootSteps.rootAppStep, recovery: false) == "KernelSU Manager")
        #expect(BootSteps.reportName(ofStep: 3, recovery: false) == "Startup")
    }
}

/// A clock a test moves. Each read of the time can cost `tick`, and a wait
/// ends when the test moves the time to its instant or the waiter is cancelled.
final class ScriptedClock: @unchecked Sendable {
    private struct Waiter {
        var id: Int
        var deadline: ContinuousClock.Instant
        var continuation: CheckedContinuation<Void, Never>
    }

    private let lock = NSLock()
    private let base = ContinuousClock.now
    private let tick: Duration
    private var offset = Duration.zero
    private var waiters: [Waiter] = []
    private var nextID = 0
    private var asked: [ContinuousClock.Instant] = []

    init(tick: Duration = .zero) { self.tick = tick }

    /// The instants every wait was set for, once `count` waits have registered
    /// or `seconds` of real time have passed.
    func requested(atLeast count: Int, seconds: Double = 5) async -> [ContinuousClock.Instant] {
        let end = ContinuousClock.now.advanced(by: .seconds(seconds))
        while ContinuousClock.now < end, lock.withLock({ asked.count }) < count {
            try? await Task.sleep(for: .milliseconds(5))
        }
        return lock.withLock { asked }
    }

    func instant(at time: Duration) -> ContinuousClock.Instant { base.advanced(by: time) }

    func now() -> ContinuousClock.Instant {
        lock.withLock {
            let value = base.advanced(by: offset)
            offset += tick
            return value
        }
    }

    /// Moves the time to `time` from the start and ends every wait it reaches.
    func advance(to time: Duration) {
        let due: [Waiter] = lock.withLock {
            offset = time
            let reached = base.advanced(by: time)
            let ready = waiters.filter { $0.deadline <= reached }
            waiters.removeAll { $0.deadline <= reached }
            return ready
        }
        due.forEach { $0.continuation.resume() }
    }

    func wait(until deadline: ContinuousClock.Instant) async {
        let id = lock.withLock { () -> Int in
            asked.append(deadline)
            nextID += 1
            return nextID
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                lock.lock()
                // A cancel that came before the waiter was registered finds nobody to end, so it is seen here.
                if Task.isCancelled || deadline <= base.advanced(by: offset) {
                    lock.unlock()
                    continuation.resume()
                } else {
                    waiters.append(Waiter(id: id, deadline: deadline, continuation: continuation))
                    lock.unlock()
                }
            }
        } onCancel: {
            let waiter = lock.withLock { () -> Waiter? in
                guard let index = waiters.firstIndex(where: { $0.id == id }) else { return nil }
                return waiters.remove(at: index)
            }
            waiter?.continuation.resume()
        }
    }

    var clocking: RootAppStep.Clocking {
        RootAppStep.Clocking(now: { self.now() }, wait: { await self.wait(until: $0) })
    }
}
