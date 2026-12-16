// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation
import Testing
@testable import AndariumCore

struct ManagerStartupReportTests {
    private func observation(_ text: String, exit: Int? = 0) -> ManagerStartupReport {
        var report = ManagerStartupReport()
        report.observe(GuestShellOutput(text: text, exitCode: exit))
        return report
    }

    private func text(_ report: ManagerStartupReport) -> String {
        String(decoding: report.entry.data, as: UTF8.self)
    }

    @Test func exactOwnerAndFilteredMainBuffer() async {
        let shell = RootScriptedShell { command in
            let output: String
            if command.hasPrefix("getprop ") {
                output = "1\n6.18.67-g4231a6e02533\nEnforcing\n__ANDARIUM_DATA_PATH__\ndirectory|771|1000|1000\n"
                    + "__ANDARIUM_ADB_PATH__\ndirectory|700|0|0\n"
            } else if command.hasPrefix("pm ") {
                output = "package:me.weishu.kernelsu.other uid:10122\npackage:me.weishu.kernelsu uid:10123\n"
            } else {
                output = "W/KsuCli  : install result: true, cost: 9729ms\n"
            }
            return GuestShellOutput(text: output, exitCode: 0)
        }
        let result = await ManagerStartupReport.sample(shell: shell)
        #expect(result.firstResult == .success)
        #expect(result.logAccess == "readable")
        #expect(shell.commands.count == 3)
        #expect(shell.commands.last?.hasPrefix("getprop sys.boot_completed; uname -r; getenforce") == true)
        #expect(shell.commands.first == "pm list packages -U --user 0 me.weishu.kernelsu")
        #expect(shell.commands.dropFirst().first?.contains("-b main -d -v tag --uid=10123 -m 64 ") == true)
        #expect(shell.commands.dropFirst().first?.hasSuffix("KsuCli:W '*:S'") == true)
        #expect(result.entry.name == "andarium/manager-startup.txt")
        #expect(text(result).contains("first observed userspace install result: success"))
        #expect(text(result).contains("Android boot completed: 1"))
        #expect(text(result).contains("Android kernel release: 6.18.67-g4231a6e02533"))
        #expect(text(result).contains("SELinux mode: Enforcing"))
        #expect(result.androidDataDirectoryState == "directory(mode=771,uid=1000,gid=1000)")
        #expect(result.kernelsuDataDirectoryState == "directory(mode=700,uid=0,gid=0)")
        #expect(!text(result).contains("10123"))
    }

    @Test func invalidOrAmbiguousOwnerNeverReadsLogs() async {
        let valid = "package:me.weishu.kernelsu uid:10123"
        for listing in ["", "package:me.weishu.kernelsu.beta uid:10123", valid + "\n" + valid,
                        valid + ",10124", valid + "0", "package:me.weishu.kernelsu uid:+10123",
                        "package:me.weishu.kernelsu uid:1000", "package:me.weishu.kernelsu uid:bad"] {
            let shell = RootScriptedShell { _ in GuestShellOutput(text: listing, exitCode: 0) }
            let result = await ManagerStartupReport.sample(shell: shell)
            #expect(shell.commands.count == 2)
            #expect(text(result).contains("log access: unavailable"))
        }
        #expect(ManagerStartupReport.uid(GuestShellOutput(text: valid, exitCode: 1)) == nil)
    }

    @Test func bootContextAcceptsOnlyKnownValuesAndKeepsLatestValidSnapshot() {
        var report = ManagerStartupReport()
        report.observeBootContext(GuestShellOutput(
            text: "1\n6.18.67-g4231a6e02533\nEnforcing\n", exitCode: 0))
        report.observeBootContext(GuestShellOutput(
            text: "maybe\n/data/adb\nunknown\n", exitCode: 0))
        #expect(text(report).contains("Android boot completed: 1"))
        #expect(text(report).contains("Android kernel release: 6.18.67-g4231a6e02533"))
        #expect(text(report).contains("SELinux mode: Enforcing"))

        var empty = ManagerStartupReport()
        empty.observeBootContext(GuestShellOutput(
            text: "maybe\n/data/adb\nunknown\n", exitCode: 0))
        #expect(text(empty).contains("Android boot completed: unknown"))
        #expect(text(empty).contains("Android kernel release: unknown"))
        #expect(text(empty).contains("SELinux mode: unknown"))
    }

    @Test func pathObservationsAreClassifiedWithoutCopyingCommandOutput() {
        var report = ManagerStartupReport()
        report.observeBootContext(GuestShellOutput(text: "1\n6.18.67-test\nEnforcing\n"
            + "__ANDARIUM_DATA_PATH__\ndirectory|771|1000|1000\n"
            + "__ANDARIUM_ADB_PATH__\nstat: '/data/adb': Permission denied\n", exitCode: 0))
        #expect(report.androidDataDirectoryState == "directory(mode=771,uid=1000,gid=1000)")
        #expect(report.kernelsuDataDirectoryState == "permission-denied")
        #expect(text(report).contains("KernelSU data directory observation: permission-denied"))
        #expect(!text(report).contains("/data/adb"))

        report.observeBootContext(GuestShellOutput(text: "1\n6.18.67-test\nEnforcing\n"
            + "__ANDARIUM_DATA_PATH__\ndirectory|771|1000|1000\n"
            + "__ANDARIUM_ADB_PATH__\nstat: '/data/adb': No such file or directory\n", exitCode: 0))
        #expect(report.kernelsuDataDirectoryState == "missing")

        report.observeBootContext(GuestShellOutput(text: "1\n6.18.67-test\nEnforcing\n"
            + "__ANDARIUM_DATA_PATH__\ndirectory|771|1000|1000\n"
            + "__ANDARIUM_ADB_PATH__\nregular file|644|0|0\n", exitCode: 0))
        #expect(report.kernelsuDataDirectoryState == "non-directory(type=regular file,mode=644,uid=0,gid=0)")
    }

    @Test func bootContextSurvivesAnUninstalledManager() async {
        let shell = RootScriptedShell { command in
            if command.hasPrefix("getprop ") {
                return GuestShellOutput(text: "1\n6.18.67-g4231a6e02533\nEnforcing\n"
                    + "__ANDARIUM_DATA_PATH__\ndirectory|771|1000|1000\n"
                    + "__ANDARIUM_ADB_PATH__\nstat: '/data/adb': No such file or directory\n", exitCode: 0)
            }
            return GuestShellOutput(text: "", exitCode: 0)
        }
        let result = await ManagerStartupReport.sample(shell: shell)
        #expect(shell.commands.count == 2)
        #expect(text(result).contains("Android boot completed: 1"))
        #expect(text(result).contains("Android kernel release: 6.18.67-g4231a6e02533"))
        #expect(text(result).contains("SELinux mode: Enforcing"))
        #expect(result.androidDataDirectoryState == "directory(mode=771,uid=1000,gid=1000)")
        #expect(result.kernelsuDataDirectoryState == "missing")
        #expect(text(result).contains("log access: unavailable"))
    }

    @Test func firstFailureSurvivesRetriesAndRotation() {
        let failure = observation("""
            W/KsuCli  : ksu failed: private-path
            E/KsuCli  : su failed: private-detail
            W/KsuCli  : install result: false, cost: 122ms
            """)
        var report = failure
        report.merge(failure)
        #expect(report.entry == failure.entry)
        report.merge(observation("W/KsuCli  : install result: true, cost: 9729ms"))
        report.merge(observation(""))
        #expect(report.firstResult == .failure)
        #expect(report.sawFailure && report.sawSuccess)
        let summary = text(report)
        #expect(summary.contains("first observed userspace install result: failure"))
        #expect(summary.contains("userspace install failure: seen"))
        #expect(summary.contains("userspace install success: seen"))
        #expect(summary.contains("bundled helper error: seen"))
        #expect(summary.contains("fallback shell error: seen"))
        #expect(!summary.contains("private-"))
        #expect(!summary.contains("9729"))
    }

    @Test func firstResultInOneSnapshotWinsDespiteHelperErrorsAndRetries() {
        let errors = "W/KsuCli  : ksu failed: redacted\nE/KsuCli  : su failed: redacted\n"
        let failure = "W/KsuCli  : install result: false, cost: 113ms\n"
        let success = "W/KsuCli  : install result: true, cost: 9729ms\n"
        let early = observation(errors + errors + errors)
        #expect(early.bundledError && early.fallbackError)
        #expect(early.firstResult == .unknown)
        let retried = observation(errors + errors + errors + failure + success)
        #expect(retried.firstResult == .failure)
        #expect(retried.sawSuccess && retried.sawFailure)
        #expect(observation(success + failure).firstResult == .success)
    }

    @Test func retainOnlyKnownDiagnosticsAndPairCostWithFirstReceipt() {
        var report = observation("""
            E/KernelSU: ksud::cli: Error: could not retrieve kernelsu driver fd
            E/KernelSU: ksud::cli: Error: /data/adb/ is not a regular directory
            I/KernelSU: ksud::cli: Error: /private-example
            W/KsuCli: install result: false, cost: 84ms
            """)
        report.merge(observation("W/KsuCli: install result: true, cost: 12ms"))
        #expect(report.firstCostMS == 84)
        #expect(report.firstResult == .failure && report.sawSuccess)
        #expect(report.directoryError && report.driverUnavailable)
        #expect(!text(report).contains("/"))
        #expect(!observation("E/Other: ksud::cli: Error: /data/adb/ is not a regular directory").directoryError)
        #expect(observation("W/KsuCli: install result: false, cost: 99999999999ms").firstResult == .unknown)
    }

    @Test func unreadableAndMissingResultsStayUnknown() async {
        let shell = RootScriptedShell { _ in throw CancellationError() }
        var report = await ManagerStartupReport.sample(shell: shell)
        #expect(text(report).contains("log access: unavailable"))
        #expect(text(ManagerStartupReport()).contains("log access: not-sampled"))
        let empty = observation("")
        #expect(text(empty).contains("log access: readable"))
        #expect(text(empty).contains("install result: unknown"))
        report.merge(observation("W/KsuCli  : install result: true, cost: 1ms", exit: 1))
        report.merge(observation("W/KsuCli  : install result: false, cost: 1ms", exit: nil))
        report.merge(observation("""
            W/Other   : install result: true, cost: 1ms
            W/KsuCli  : install result: true, cost: missing
            W/KsuCli  : install result: false, cost: 12ms extra
            E/Other   : su failed: example
            install result: false, cost: 1234ms
            """))
        #expect(report.firstResult == .unknown)
        #expect(text(report).contains("log access: partial"))
        #expect(text(report).contains("install result: unknown"))
        #expect(!text(report).contains(": seen"))
    }
}
