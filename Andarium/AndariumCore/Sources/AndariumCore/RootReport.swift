// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation

/// The root part of a bug report: one small text file inside Android's report,
/// so that whoever reads a report can tell a rooted virtual machine from a
/// stock one before looking at anything else. It holds no identifier, path or
/// package list.
public enum RootReport {
    /// The entry's name in the report's archive.
    public static let name = "andarium/root.txt"

    /// `lastBoot` is the kernel the last boot used as the runtime's record of
    /// that boot says (`SessionRecord.androidKernel`), nil when no record says.
    /// `safeStart` is that this process's last start was the person's "Start in
    /// safe mode"; the runtime's own start log carries what it did with it.
    public static func entry(
        state: RootState, release: RootRelease?, lastBoot: SessionRecord.AndroidKernel? = nil, safeStart: Bool = false
    ) -> BugReportArchive.Entry {
        .init(
            name: name,
            data: Data(text(state: state, release: release, lastBoot: lastBoot, safeStart: safeStart).utf8))
    }

    public static func text(
        state: RootState, release: RootRelease?, lastBoot: SessionRecord.AndroidKernel? = nil, safeStart: Bool = false
    ) -> String {
        let booted = lastBoot.map { $0 == .kernelsu ? "yes" : "no" } ?? "unknown"
        var lines = [
            "root switch: \(state.on ? "on" : "off")",
            "last start booted the KernelSU kernel: \(booted)",
        ]
        if safeStart { lines.append("last start: safe mode") }
        switch state.attention {
        case .failedStart?: lines.append("paused: a start with root ended before Android booted")
        case .turnedOffAfterFailure?: lines.append("turned off: a start with root ended before Android booted")
        case .stoppedStart?: lines.append("a start with root was stopped before Android booted")
        case nil: break
        }
        lines.append("bundled Manager: \(release.map { "KernelSU Manager \($0.versionName) (\($0.versionCode))" } ?? "no")")
        lines.append(
            "KernelSU Manager version code the application recorded: \(state.appVersionCode.map(String.init) ?? "none")")
        if let install = state.appInstall {
            let why: String
            switch install.reason {
            case .absent: why = "the app was not in the virtual machine"
            case .older: why = "the app there was older than the release's"
            case .notRecorded: why = "the app there was not recorded as put in by the application for this release"
            }
            lines.append("last KernelSU Manager install: \(install.installed ? "done" : "did not finish"), \(why)")
            if let opened = install.opened {
                lines.append("KernelSU Manager on the screen after that install: \(opened ? "yes" : "no")")
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
