// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation
import Testing

@testable import AndariumCore

/// A guest that answers as the image's shell does, as measured on it: user 0
/// is unlocked after some asks, the resolver names the launcher activity, `am
/// start` takes or refuses it, and the focus check names the task in focus.
final class ManagerGuest: GuestShell, @unchecked Sendable {
    struct Script: Sendable {
        /// The answer to the package list.
        var presence = ""
        /// Asks of user 0's state answered `RUNNING_LOCKED` before the first
        /// `RUNNING_UNLOCKED` (`Int.max`: never).
        var lockedAsks = 0
        /// Asks of the resolver answered "No activity found".
        var unresolvedAsks = 0
        /// Starts answered with an error (`Int.max`: always).
        var refusedStarts = 0
        /// Focus checks answered with no task of the app.
        var unfocusedAsks = 0
        /// Every command of the opening throws, as a guest that cannot be asked.
        var unreachable = false
    }

    static let resolved =
        "priority=0 preferredOrder=0 match=0x108000 specificIndex=-1 isDefault=false\n"
        + "me.weishu.kernelsu/.ui.MainActivity\n"
    static let started =
        "Starting: Intent { act=android.intent.action.MAIN cat=[android.intent.category.LAUNCHER] "
        + "cmp=me.weishu.kernelsu/.ui.MainActivity }\n"
    static let refused =
        "Starting: Intent { act=android.intent.action.MAIN cat=[android.intent.category.LAUNCHER] "
        + "cmp=me.weishu.kernelsu/.ui.MainActivity }\nError type 3\n"
        + "Error: Activity class {me.weishu.kernelsu/me.weishu.kernelsu.ui.MainActivity} does not exist.\n"
    static let focused = "  topDisplayFocusedRootTask=Task{4125ccd #6 type=standard A=10126:me.weishu.kernelsu}\n"

    private struct Unreachable: Error {}
    private let lock = NSLock()
    private var script: Script
    private var asked: [String] = []

    init(_ script: Script = Script()) { self.script = script }

    var commands: [String] { lock.withLock { asked } }

    /// How often `command` was asked.
    func count(_ command: String) -> Int { commands.filter { $0 == command }.count }

    func run(_ command: String, limit: Duration) async throws -> GuestShellOutput {
        try lock.withLock {
            asked.append(command)
            if command == KernelSUManager.probeCommand {
                return GuestShellOutput(text: script.presence, exitCode: 0)
            }
            if script.unreachable { throw Unreachable() }
            switch command {
            case KernelSUManager.userStateCommand:
                if script.lockedAsks > 0 {
                    if script.lockedAsks != .max { script.lockedAsks -= 1 }
                    return GuestShellOutput(text: "RUNNING_LOCKED\n", exitCode: 0)
                }
                return GuestShellOutput(text: "RUNNING_UNLOCKED\n", exitCode: 0)
            case KernelSUManager.resolveCommand:
                if script.unresolvedAsks > 0 {
                    script.unresolvedAsks -= 1
                    return GuestShellOutput(text: "No activity found\n", exitCode: 0)
                }
                return GuestShellOutput(text: Self.resolved, exitCode: 0)
            case KernelSUManager.focusCommand:
                if script.unfocusedAsks > 0 {
                    script.unfocusedAsks -= 1
                    return GuestShellOutput(text: "", exitCode: 1)
                }
                return GuestShellOutput(text: Self.focused, exitCode: 0)
            default:
                guard command.hasPrefix("am start") else { return GuestShellOutput(text: "", exitCode: 0) }
                if script.refusedStarts > 0 {
                    if script.refusedStarts != .max { script.refusedStarts -= 1 }
                    return GuestShellOutput(text: Self.refused, exitCode: 1)
                }
                return GuestShellOutput(text: Self.started, exitCode: 0)
            }
        }
    }
}

/// The waits a test asked for instead of making them.
actor RecordedSleeps {
    private(set) var waits: [Duration] = []
    func add(_ duration: Duration) { waits.append(duration) }
}

/// Opening the KernelSU Manager after the install: the commands, what each answer
/// means, and the bounded wait and retries around them.
struct KernelSUManagerOpeningTests {
    private let component = "me.weishu.kernelsu/.ui.MainActivity"
    private let standard = KernelSUManagerOpening.Policy.standard

    private func output(_ text: String, exit: Int? = 0) -> GuestShellOutput { GuestShellOutput(text: text, exitCode: exit) }

    private func opened(_ script: ManagerGuest.Script) async -> (Bool, ManagerGuest, [Duration]) {
        let guest = ManagerGuest(script)
        let sleeps = RecordedSleeps()
        let result = await KernelSUManagerOpening.run(shell: guest, sleep: { await sleeps.add($0) })
        return (result, guest, await sleeps.waits)
    }

    // MARK: The commands

    @Test func theAppIsStartedByItsComponentAndNeverByTheLauncherIntent() {
        // `am start` resolves default activities only and the launcher filter has no default category.
        #expect(KernelSUManager.resolveCommand.hasPrefix("cmd package resolve-activity --brief --user 0"))
        #expect(KernelSUManager.resolveCommand.hasSuffix(" me.weishu.kernelsu"))
        let start = KernelSUManager.startCommand(component: component)
        #expect(start == "am start --user 0 -a android.intent.action.MAIN -c android.intent.category.LAUNCHER -n 'me.weishu.kernelsu/.ui.MainActivity'")
        #expect(!start.contains(" -p "))
        #expect(KernelSUManager.userStateCommand == "am get-started-user-state 0")
    }

    @Test func theLauncherActivityIsTheLastLineOfTheResolversAnswerForThisPackageOnly() {
        #expect(KernelSUManager.launcherComponent(in: output(ManagerGuest.resolved)) == component)
        #expect(KernelSUManager.launcherComponent(in: output("me.weishu.kernelsu/me.weishu.kernelsu.ui.MainActivity\r\n"))
            == "me.weishu.kernelsu/me.weishu.kernelsu.ui.MainActivity")
        #expect(KernelSUManager.launcherComponent(in: output("me.weishu.kernelsu/.ui.Main$Inner\n")) == "me.weishu.kernelsu/.ui.Main$Inner")
        for bad in [
            "No activity found\n", "", "\n",
            "com.example.other/.Main\n", "me.weishu.kernelsu.stub/.Main\n", "me.weishu.kernelsu\n",
            "me.weishu.kernelsu/\n", "me.weishu.kernelsu/.\n", "me.weishu.kernelsu/..Main\n",
            "me.weishu.kernelsu/.Main.\n", "me.weishu.kernelsu/.Ma in\n", "me.weishu.kernelsu/.Main;id\n",
            "me.weishu.kernelsu/.Main'\n", "me.weishu.kernelsu/1Main\n", "me.weishu.kernelsu/.a/b\n",
            "me.weishu.kernelsu/-Main\n",
        ] {
            #expect(KernelSUManager.launcherComponent(in: output(bad)) == nil, Comment(rawValue: bad))
        }
        #expect(KernelSUManager.launcherComponent(in: output(ManagerGuest.resolved, exit: 1)) == nil)
        #expect(KernelSUManager.launcherComponent(in: output(ManagerGuest.resolved, exit: nil)) == nil)
        let long = "me.weishu.kernelsu/." + String(repeating: "a", count: 300) + "\n"
        #expect(KernelSUManager.launcherComponent(in: output(long)) == nil)
    }

    @Test func aStartIsTakenOnlyWhenTheCommandEndedWellAndPrintedNoError() {
        #expect(KernelSUManager.startTaken(output(ManagerGuest.started)))
        // The activity manager brought a task that was there to the front.
        #expect(KernelSUManager.startTaken(output(ManagerGuest.started + "Warning: Activity not started, its current task has been brought to the front\n")))
        #expect(!KernelSUManager.startTaken(output(ManagerGuest.refused, exit: 1)))
        #expect(!KernelSUManager.startTaken(output(ManagerGuest.refused, exit: 0)), "the words decide as well as the status")
        #expect(!KernelSUManager.startTaken(output("Starting: Intent { act=android.intent.action.MAIN }\nError: Activity not started, unable to resolve Intent { act=android.intent.action.MAIN }\n", exit: 1)))
        #expect(!KernelSUManager.startTaken(output("Starting: Intent { cmp=me.weishu.kernelsu/.ui.MainActivity }\nException occurred while executing 'start':\njava.lang.IllegalStateException: Too early to start activity.\n")))
        #expect(!KernelSUManager.startTaken(output(ManagerGuest.started, exit: 255)))
        #expect(!KernelSUManager.startTaken(output(ManagerGuest.started, exit: nil)))
    }

    @Test func theFocusCheckNamesThePackageOfTheTaskInFocusAndNoOtherPackage() {
        #expect(KernelSUManager.hasFocus(output(ManagerGuest.focused)))
        #expect(KernelSUManager.hasFocus(output("topDisplayFocusedRootTask=Task{4125ccd #6 type=standard A=10126:me.weishu.kernelsu U=0}\n")))
        #expect(KernelSUManager.hasFocus(output("topDisplayFocusedRootTask=Task{4125ccd #6 type=standard A=10126:me.weishu.kernelsu")))
        #expect(!KernelSUManager.hasFocus(output("")))
        #expect(!KernelSUManager.hasFocus(output("topDisplayFocusedRootTask=Task{1 #2 type=home A=1000:com.android.launcher3}\n")))
        #expect(!KernelSUManager.hasFocus(output("topDisplayFocusedRootTask=Task{1 #2 type=home}\n")))
        #expect(!KernelSUManager.hasFocus(output("topDisplayFocusedRootTask=Task{1 #2 type=standard A=10126:me.weishu.kernelsu.stub}\n")))
        // The package alone in a line that is not the focus line (a task list) is no focus.
        #expect(!KernelSUManager.hasFocus(output("  * Task{a891373 #9 type=standard A=10126:me.weishu.kernelsu U=0 visible=true}\n")))
        #expect(!KernelSUManager.hasFocus(output("Can't find service: activity\n", exit: 1)))
    }

    @Test func aStaleLineBesideTheCurrentRecordIsNoFocus() {
        let home = "topDisplayFocusedRootTask=Task{1 #1 type=home}\n"
        let stale = "previous_topDisplayFocusedRootTask=Task{2 #9 type=standard A=10126:me.weishu.kernelsu}\n"
        // Home has the focus whatever order the lines come in.
        #expect(!KernelSUManager.hasFocus(output(home + stale)))
        #expect(!KernelSUManager.hasFocus(output(stale + home)))
        // A stale line is not a current record and counts for nothing: the app's own record is the one.
        #expect(KernelSUManager.hasFocus(output(ManagerGuest.focused + "previous_topDisplayFocusedRootTask=Task{1 #1 type=home}\n")))
        #expect(!KernelSUManager.hasFocus(output(stale)), "a stale line alone names no focus")
    }

    @Test func theAppsFieldMustBeInsideTheCurrentRecordsOwnValue() {
        // One line: Home is current, and the exact token belongs to the previous task after the current value closed.
        #expect(!KernelSUManager.hasFocus(output("topDisplayFocusedRootTask=Task{1 #1 type=home} previous_topDisplayFocusedRootTask=Task{2 #9 A=10126:me.weishu.kernelsu}\n")))
        #expect(!KernelSUManager.hasFocus(output("topDisplayFocusedRootTask=Task{1 #1 type=home}\tA=10126:me.weishu.kernelsu\n")))
        #expect(!KernelSUManager.hasFocus(output("  topDisplayFocusedRootTask=Task{1 #1 type=home} A=10126:me.weishu.kernelsu}\n")))
        // The same line the other way round: the app's own value closed first, a stale field follows.
        #expect(KernelSUManager.hasFocus(output("topDisplayFocusedRootTask=Task{2 #9 type=standard A=10126:me.weishu.kernelsu} previous_topDisplayFocusedRootTask=Task{1 #1 type=home}\n")))
        // A nested brace does not end the value early.
        #expect(KernelSUManager.hasFocus(output("topDisplayFocusedRootTask=Task{2 #9 x={1} type=standard A=10126:me.weishu.kernelsu}\n")))
        // A value that never closes counts only when no other current key follows in it.
        #expect(!KernelSUManager.hasFocus(output("topDisplayFocusedRootTask=Task{1 #1 type=home previous_topDisplayFocusedRootTask=Task{2 #9 A=10126:me.weishu.kernelsu\n")))
        // The record is a Task value.
        #expect(!KernelSUManager.hasFocus(output("topDisplayFocusedRootTask=A=10126:me.weishu.kernelsu\n")))
        #expect(!KernelSUManager.hasFocus(output("topDisplayFocusedRootTask= Task{2 #9 A=10126:me.weishu.kernelsu}\n")))
        // Leading spaces and tabs, as the dump indents.
        #expect(KernelSUManager.hasFocus(output("\t  \ttopDisplayFocusedRootTask=Task{2 #9 type=standard\tA=10126:me.weishu.kernelsu}\n")))
    }

    @Test func onlyAFieldAtTheRecordsOwnDepthCountsAndNeverOneInsideANestedValue() {
        // The launcher is current; the app's token sits in a nested value that belongs to another task.
        #expect(!KernelSUManager.hasFocus(output("topDisplayFocusedRootTask=Task{1 #1 type=home A=1000:com.android.launcher3 previous=Task{2 #9 A=10126:me.weishu.kernelsu U=0}}\n")))
        #expect(!KernelSUManager.hasFocus(output("topDisplayFocusedRootTask=Task{1 #1 type=home previous=Task{2 #9 A=10126:me.weishu.kernelsu}}\n")))
        // The real line a guest printed for the app in front.
        #expect(KernelSUManager.hasFocus(output("topDisplayFocusedRootTask=Task{a38ded #9 type=standard A=10126:me.weishu.kernelsu}\n")))
        // A nested value first, then the app's own token at the record's depth.
        #expect(KernelSUManager.hasFocus(output("topDisplayFocusedRootTask=Task{2 previous=Task{1 #1 type=home A=1000:com.android.launcher3} #9 type=standard A=10126:me.weishu.kernelsu}\n")))
        // A token that touches a nested value is no field of this record.
        #expect(!KernelSUManager.hasFocus(output("topDisplayFocusedRootTask=Task{2 #9 A=10126:me.weishu.kernelsu{x}}\n")))
        // Two fields at the record's depth are ambiguous whatever they name, so the app is not taken to be in front.
        #expect(!KernelSUManager.hasFocus(output("topDisplayFocusedRootTask=Task{2 #9 A=1000:com.android.launcher3 A=10126:me.weishu.kernelsu}\n")))
        #expect(!KernelSUManager.hasFocus(output("topDisplayFocusedRootTask=Task{2 #9 A=10126:me.weishu.kernelsu A=10126:me.weishu.kernelsu}\n")))
        // A field of another package at the record's depth and the app's only inside a nested value.
        #expect(!KernelSUManager.hasFocus(output("topDisplayFocusedRootTask=Task{2 #9 A=1000:com.android.launcher3 x=Task{3 A=10126:me.weishu.kernelsu}}\n")))
    }

    @Test func aQueryThatDidNotSucceedIsNoFocus() {
        #expect(!KernelSUManager.hasFocus(output(ManagerGuest.focused, exit: 1)))
        #expect(!KernelSUManager.hasFocus(output(ManagerGuest.focused, exit: 255)))
        #expect(!KernelSUManager.hasFocus(output(ManagerGuest.focused, exit: nil)))
    }

    @Test func moreThanOneCurrentRecordIsAmbiguousAndNoFocus() {
        let managerFocus = ManagerGuest.focused
        #expect(!KernelSUManager.hasFocus(output(managerFocus + managerFocus)))
        #expect(!KernelSUManager.hasFocus(output(managerFocus + "topDisplayFocusedRootTask=Task{1 #1 type=home}\n")))
        #expect(!KernelSUManager.hasFocus(output("topDisplayFocusedRootTask=Task{1 #1 type=home}\n" + managerFocus)))
    }

    @Test func theAppsFieldIsTheExactUidAndPackageField() {
        for bad in [
            "topDisplayFocusedRootTask=Task{1 #1 type=standard A=abc:me.weishu.kernelsu}\n",
            "topDisplayFocusedRootTask=Task{1 #1 type=standard A=:me.weishu.kernelsu}\n",
            "topDisplayFocusedRootTask=Task{1 #1 type=standard XA=10126:me.weishu.kernelsu}\n",
            "topDisplayFocusedRootTask=Task{1 #1 type=standard A=10126:other:me.weishu.kernelsu}\n",
            "topDisplayFocusedRootTask=Task{1 #1 type=standard B=10126:me.weishu.kernelsu}\n",
            "topDisplayFocusedRootTask=Task{1 #1 type=standard A=10126:Me.weishu.kernelsu}\n",
            "topDisplayFocusedRootTask=Task{1 #1 type=standard me.weishu.kernelsu}\n",
        ] {
            #expect(!KernelSUManager.hasFocus(output(bad)), Comment(rawValue: bad))
        }
    }

    @Test func userZeroIsUnlockedOnlyOnItsOwnWord() {
        #expect(KernelSUManager.isUnlocked(output("RUNNING_UNLOCKED\n")))
        #expect(KernelSUManager.isUnlocked(output("RUNNING_UNLOCKED\r\n")))
        for other in ["RUNNING_LOCKED\n", "RUNNING_UNLOCKING\n", "BOOTING\n", "", "Error: Unknown command: get-started-user-state\n",
            "cmd: Can't find service: activity\n"] {
            #expect(!KernelSUManager.isUnlocked(output(other)), Comment(rawValue: other))
        }
        #expect(!KernelSUManager.isUnlocked(output("RUNNING_UNLOCKED\n", exit: 1)))
        #expect(!KernelSUManager.isUnlocked(output("RUNNING_UNLOCKED\n", exit: nil)))
    }

    // MARK: The rule

    @Test func anUnlockedGuestIsAskedOnceThenTheAppIsStartedAndFoundInFocus() async {
        let (result, guest, sleeps) = await opened(.init())
        #expect(result)
        #expect(guest.commands == [
            KernelSUManager.userStateCommand, KernelSUManager.resolveCommand, KernelSUManager.startCommand(component: component),
            KernelSUManager.focusCommand,
        ])
        #expect(sleeps.isEmpty, "nothing waited for an unlocked guest")
    }

    @Test func aGuestNotUnlockedYetIsWaitedForAtItsPollIntervalAndOnlyThenOpened() async {
        let (result, guest, sleeps) = await opened(.init(lockedAsks: 3))
        #expect(result)
        #expect(sleeps == Array(repeating: standard.pollInterval, count: 3))
        let commands = guest.commands
        #expect(commands.prefix(4) == Array(repeating: KernelSUManager.userStateCommand, count: 4)[...])
        #expect(commands.dropFirst(4).first == KernelSUManager.resolveCommand, "nothing is opened before the unlock")
        #expect(guest.count(KernelSUManager.userStateCommand) == 4)
    }

    @Test func anUnlockThatNeverComesIsWaitedForABoundedTimeThenTheOpenIsStillTried() async {
        // The tries run even then: a start while locked fails and is recorded, or succeeds. A start by
        // component already works in the gap before the unlock is reported (measured).
        let (result, guest, sleeps) = await opened(.init(lockedAsks: .max))
        #expect(result)
        #expect(guest.count(KernelSUManager.userStateCommand) == standard.unlockPolls)
        #expect(sleeps == Array(repeating: standard.pollInterval, count: standard.unlockPolls - 1))
        #expect(guest.count(KernelSUManager.startCommand(component: component)) == 1)
    }

    @Test func aRefusedStartIsRetriedWithinTheBoundThenGivenUpWithoutMoreAsks() async {
        let (result, guest, sleeps) = await opened(.init(refusedStarts: .max))
        #expect(!result)
        #expect(guest.count(KernelSUManager.startCommand(component: component)) == standard.attempts)
        #expect(guest.count(KernelSUManager.resolveCommand) == standard.attempts)
        #expect(guest.count(KernelSUManager.focusCommand) == 0, "a start the guest refused is not checked for focus")
        #expect(sleeps == Array(repeating: standard.retryInterval, count: standard.attempts - 1))
        #expect(guest.count(KernelSUManager.userStateCommand) == 1)
    }

    @Test func aStartThatTheGuestTakesOnTheRetryOpensTheApp() async {
        let (result, guest, sleeps) = await opened(.init(refusedStarts: 2))
        #expect(result)
        #expect(guest.count(KernelSUManager.startCommand(component: component)) == 3)
        #expect(sleeps == [standard.retryInterval, standard.retryInterval])
    }

    @Test func anActivityTheResolverDoesNotKnowYetIsRetriedWithoutStartingAnything() async {
        let (result, guest, sleeps) = await opened(.init(unresolvedAsks: 2))
        #expect(result)
        #expect(guest.count(KernelSUManager.resolveCommand) == 3)
        #expect(guest.count(KernelSUManager.startCommand(component: component)) == 1)
        #expect(sleeps == [standard.retryInterval, standard.retryInterval])
    }

    @Test func aResolverThatNeverKnowsTheActivityGivesUpAfterTheAttempts() async {
        let (result, guest, _) = await opened(.init(unresolvedAsks: .max))
        #expect(!result)
        #expect(guest.count(KernelSUManager.resolveCommand) == standard.attempts)
        #expect(!guest.commands.contains { $0.hasPrefix("am start") })
    }

    @Test func aStartThatTheGuestTookButNoTaskOfTheAppHasInFocusIsTriedAgain() async {
        let (result, guest, sleeps) = await opened(.init(unfocusedAsks: 1))
        #expect(result)
        #expect(guest.count(KernelSUManager.startCommand(component: component)) == 2)
        #expect(guest.count(KernelSUManager.focusCommand) == 2)
        #expect(sleeps == [standard.retryInterval])
    }

    @Test func anAppThatNeverComesToFocusIsNotOpened() async {
        let (result, guest, _) = await opened(.init(unfocusedAsks: .max))
        #expect(!result)
        #expect(guest.count(KernelSUManager.focusCommand) == standard.attempts)
    }

    @Test func aGuestThatCannotBeAskedGivesUpAfterTheBoundedAsksAndDoesNotThrow() async {
        let (result, guest, sleeps) = await opened(.init(unreachable: true))
        #expect(!result)
        #expect(guest.count(KernelSUManager.userStateCommand) == standard.unlockPolls)
        #expect(guest.count(KernelSUManager.resolveCommand) == standard.attempts)
        #expect(sleeps.count == standard.unlockPolls - 1 + standard.attempts - 1)
    }

    @Test func aCancelledCallerAsksNothing() async {
        let guest = ManagerGuest(.init(refusedStarts: .max))
        let task = Task { () -> Bool in
            withUnsafeCurrentTask { $0?.cancel() }
            return await KernelSUManagerOpening.run(shell: guest, sleep: { _ in })
        }
        let result = await task.value
        #expect(!result)
        #expect(guest.commands.isEmpty)
    }

    @Test func aCancelDuringTheWaitEndsItAtTheNextLook() async {
        let guest = ManagerGuest(.init(lockedAsks: .max))
        let task = Task { () -> Bool in
            await KernelSUManagerOpening.run(
                shell: guest, sleep: { _ in withUnsafeCurrentTask { $0?.cancel() } })
        }
        let result = await task.value
        #expect(!result)
        #expect(guest.count(KernelSUManager.userStateCommand) == 1)
        #expect(!guest.commands.contains { $0.hasPrefix("am start") })
    }

    @Test func theStandardBoundsLeaveRoomInsideTheStepsBound() {
        let policy = KernelSUManagerOpening.Policy.standard
        #expect(policy.unlockPolls == 15 && policy.pollInterval == .seconds(1))
        #expect(policy.attempts == 5 && policy.retryInterval == .seconds(2))
        let waits = policy.pollInterval * (policy.unlockPolls - 1) + policy.retryInterval * (policy.attempts - 1)
        #expect(waits == .seconds(22))
        #expect(waits < RootAppStep.limit / 2, "the waits are well inside the step's bound")
    }
}
