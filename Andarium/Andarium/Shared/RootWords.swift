// SPDX-License-Identifier: GPL-2.0-or-later

import AndariumCore
import SwiftUI

/// Every word of the root switch, in one place. The UI says "Android" or
/// "virtual machine", and names KernelSU because the person grants root there.
enum RootWords {
    // MARK: Home

    static let sectionTitle: LocalizedStringKey = "Root"
    static let rowTitle = String(localized: "Root access (KernelSU)")
    static let note = String(localized: "Enable KernelSU to manage app permissions in Android. Turning it off boots the stock kernel and keeps Manager and its settings.")
    /// The line under the switch while a failed start has paused root.
    static let paused = String(localized: "Paused after a failed start")

    static let reopenTitle = String(localized: "Reopen Andarium to switch kernels")
    static let reopenMessage = String(localized: "Fully close Andarium, then open it and start Android again. For recovery, choose Recovery after reopening. This keeps your Android data.")
    // MARK: The warning before root is turned on

    static let warningTitle = String(localized: "Enable KernelSU for Android?")
    static let warningBody = String(localized: "The next start installs the official KernelSU Manager if needed. Authorized apps can read and change other apps’ data in Android. Previous grants may become active again.")

    // MARK: The boot screen's Manager step

    static let stepTitle = String(localized: "KernelSU Manager")
    static let stepDetail = String(localized: "Installs the official KernelSU Manager")
    static let appFailedTitle = String(localized: "KernelSU Manager not installed")
    static let appFailedMessage = String(localized: "Andarium will retry on the next KernelSU start. Switch to the stock kernel to disable root.")

    // MARK: Home's cards after a start with root that did not finish

    static let pausedTitle = String(localized: "Root is paused")
    static let pausedText = String(
        localized:
            "Starting with root didn’t finish. Until you choose, Android starts without root."
    )
    static let tryAgain = String(localized: "Try with root again")
    static let turnOff = String(localized: "Turn off root")
    static let turnedOffTitle = String(localized: "Root turned off")
    static let turnedOffText = String(
        localized:
            "Starting with root didn’t finish. Turn it on again under Root."
    )
    static let stoppedTitle = String(localized: "Start was stopped")
    static let stoppedText = String(
        localized:
            "If root is the problem, start once without it."
    )
    static let startWithoutRoot = String(localized: "Start without root")

    // MARK: Start in safe mode

    static let safeStart = String(localized: "Start in safe mode")
    static let safeStartTitle = String(localized: "Start in safe mode?")
    static let safeStartMessage = stoppedText
    static let pausedTextSafe = pausedText
    static let stoppedTextSafe = stoppedText
    static let unfinishedSafe = stoppedText

    // MARK: Home's card before an update of a rooted guest

    static let updateTitle = String(localized: "Root is on")
    static let updateText = String(localized: "Take a snapshot before updating Android with KernelSU enabled.")
    static let takeSnapshot = String(localized: "Take snapshot…")

    // MARK: Reinstalling a removed Manager

    /// The line under the row's title: the official app is not in Android.
    static let appAbsent = String(localized: "Not in Android")
    static let reinstall = String(localized: "Reinstall")
    /// What VoiceOver says for the row's button, and what it does.
    static let reinstallName = String(localized: "Reinstall KernelSU Manager")
    static let reinstallHint = String(localized: "Starts Android and installs the official KernelSU Manager")
}
