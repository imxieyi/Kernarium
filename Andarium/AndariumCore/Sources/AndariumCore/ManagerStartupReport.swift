// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation

/// Best-effort observations of Manager's own startup, scoped to one guest boot.
/// Never keep command output, identifiers or paths, or use this as authorization evidence.
public struct ManagerStartupReport: Sendable {
    public enum InstallResult: String, Sendable {
        case unknown, success, failure
    }

    private var readable = false
    private var readFailed = false
    public private(set) var bundledError = false
    public private(set) var fallbackError = false
    public private(set) var firstResult: InstallResult = .unknown
    public private(set) var firstCostMS: UInt32?
    public private(set) var directoryError = false
    public private(set) var driverUnavailable = false
    public private(set) var sawSuccess = false
    public private(set) var sawFailure = false
    private var androidBootCompleted: String?
    private var androidKernelRelease: String?
    private var selinuxMode: String?
    private var androidDataDirectory: String?
    private var kernelsuDataDirectory: String?

    public init() {}

    /// Restrict logcat to the exact Manager package for user 0, even if there
    /// are other packages matching the substring that pm accepts as a filter.
    static func uid(_ listing: GuestShellOutput) -> UInt32? {
        guard listing.exitCode == 0 else { return nil }
        let prefix = "package:\(KernelSUManager.package) uid:"
        let matches = listing.text.split(whereSeparator: \.isNewline).filter { $0.hasPrefix(prefix) }
        guard matches.count == 1 else { return nil }
        let digits = matches[0].dropFirst(prefix.count)
        guard let value = UInt32(digits), (10000...19999).contains(value),
              digits == String(value) else { return nil }
        return value
    }

    public static func sample(shell: any GuestShell) async -> ManagerStartupReport {
        var result = ManagerStartupReport()
        guard !Task.isCancelled else { return result }
        result = await sampleLogs(shell: shell)
        guard !Task.isCancelled else { return result }
        let boot = try? await shell.run("""
            getprop sys.boot_completed; uname -r; getenforce
            printf '\\n__ANDARIUM_DATA_PATH__\\n'
            stat -c '%F|%a|%u|%g' /data 2>&1 || true
            printf '\\n__ANDARIUM_ADB_PATH__\\n'
            stat -c '%F|%a|%u|%g' /data/adb 2>&1 || true
            """, limit: .seconds(3))
        result.observeBootContext(boot)
        return result
    }

    private static func sampleLogs(shell: any GuestShell) async -> ManagerStartupReport {
        var result = ManagerStartupReport()
        let listing = try? await shell.run("pm list packages -U --user 0 \(KernelSUManager.package)", limit: .seconds(5))
        guard let listing, let owner = uid(listing), !Task.isCancelled else {
            result.readFailed = true
            return result
        }
        // KsuCli logs these messages from the Manager process, including when
        // its helper fails. Limit the snapshot and never clear the guest log.
        let command = "logcat -b main -d -v tag --uid=\(owner) -m 64 "
            + "-e '^(ksu failed:|su failed:|install result:|ksud::cli: Error:)' KernelSU:I KsuCli:W '*:S'"
        result.observe(try? await shell.run(command, limit: .seconds(5)))
        return result
    }

    /// Keep only bounded, known-shaped values from read-only guest commands.
    mutating func observeBootContext(_ output: GuestShellOutput?) {
        guard let output, output.exitCode == 0 else { return }
        let lines = output.text.split(whereSeparator: \.isNewline).map(String.init)
        guard lines.count >= 3 else { return }
        if lines[0] == "0" || lines[0] == "1" { androidBootCompleted = lines[0] }
        let release = lines[1]
        if release.utf8.count <= 64,
           release.range(of: #"^[0-9]+\.[0-9]+\.[0-9]+([-+][a-zA-Z0-9._+-]*)?$"#, options: .regularExpression) != nil {
            androidKernelRelease = release
        }
        if ["Enforcing", "Permissive", "Disabled"].contains(lines[2]) { selinuxMode = lines[2] }
        if let marker = lines.firstIndex(of: "__ANDARIUM_DATA_PATH__"), lines.indices.contains(marker + 1) {
            androidDataDirectory = Self.directoryObservation(lines[marker + 1])
        }
        if let marker = lines.firstIndex(of: "__ANDARIUM_ADB_PATH__"), lines.indices.contains(marker + 1) {
            kernelsuDataDirectory = Self.directoryObservation(lines[marker + 1])
        }
    }

    private static func directoryObservation(_ line: String?) -> String {
        guard let line else { return "unknown" }
        let fields = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        if fields.count == 4,
           ["directory", "regular file", "symbolic link", "character special file", "block special file", "fifo", "socket"].contains(fields[0]),
           !fields[1].isEmpty, fields[1].utf8.count <= 4,
           fields[1].utf8.allSatisfy({ (48...55).contains($0) }),
           [fields[2], fields[3]].allSatisfy({ !$0.isEmpty && $0.utf8.count <= 10 && $0.utf8.allSatisfy({ (48...57).contains($0) }) }) {
            if fields[0] == "directory" {
                return "directory(mode=\(fields[1]),uid=\(fields[2]),gid=\(fields[3]))"
            }
            return "non-directory(type=\(fields[0]),mode=\(fields[1]),uid=\(fields[2]),gid=\(fields[3]))"
        }
        let message = line.lowercased()
        if message.contains("no such file or directory") { return "missing" }
        if message.contains("permission denied") || message.contains("operation not permitted") {
            return "permission-denied"
        }
        if message.contains("not a directory") { return "parent-not-directory" }
        return "other-error"
    }

    mutating func observe(_ output: GuestShellOutput?) {
        guard let output, output.exitCode == 0 else { readFailed = true; return }
        readable = true
        for line in output.text.split(whereSeparator: \.isNewline) {
            // -v tag pads short tags. Reject unrelated tags, stack traces and partial lines.
            guard let colon = line.firstIndex(of: ":") else { continue }
            let tag = line[..<colon].trimmingCharacters(in: .whitespaces)
            let message = line[line.index(after: colon)...].drop(while: { $0 == " " })
            if ["E/KernelSU", "W/KernelSU", "I/KernelSU"].contains(tag) {
                if message == "ksud::cli: Error: /data/adb/ is not a regular directory" { directoryError = true }
                if message == "ksud::cli: Error: could not retrieve kernelsu driver fd" { driverUnavailable = true }
                continue
            }
            if tag == "E/KsuCli", message.hasPrefix("su failed:") { fallbackError = true }
            guard tag == "W/KsuCli" else { continue }
            if message.hasPrefix("ksu failed:") { bundledError = true }
            let success = message.hasPrefix("install result: true, cost: ")
            let prefix = success ? "install result: true, cost: " : "install result: false, cost: "
            guard message.hasPrefix(prefix), message.hasSuffix("ms") else { continue }
            let cost = message.dropFirst(prefix.count).dropLast(2)
            guard !cost.isEmpty, cost.utf8.allSatisfy({ (48...57).contains($0) }) else { continue }
            guard let millis = UInt32(cost) else { continue }
            if firstResult == .unknown {
                firstResult = success ? .success : .failure
                firstCostMS = millis
            }
            if success { sawSuccess = true } else { sawFailure = true }
        }
    }

    /// Snapshots may overlap or rotate. Record presence, never inferred counts.
    public mutating func merge(_ later: Self) {
        readable = readable || later.readable
        readFailed = readFailed || later.readFailed
        bundledError = bundledError || later.bundledError
        fallbackError = fallbackError || later.fallbackError
        directoryError = directoryError || later.directoryError
        driverUnavailable = driverUnavailable || later.driverUnavailable
        if let value = later.androidBootCompleted { androidBootCompleted = value }
        if let value = later.androidKernelRelease { androidKernelRelease = value }
        if let value = later.selinuxMode { selinuxMode = value }
        if let value = later.androidDataDirectory { androidDataDirectory = value }
        if let value = later.kernelsuDataDirectory { kernelsuDataDirectory = value }
        if firstResult == .unknown {
            firstResult = later.firstResult
            firstCostMS = later.firstCostMS
        }
        sawSuccess = sawSuccess || later.sawSuccess
        sawFailure = sawFailure || later.sawFailure
    }

    public var logAccess: String {
        readable ? (readFailed ? "partial" : "readable") : (readFailed ? "unavailable" : "not-sampled")
    }

    public var androidDataDirectoryState: String { androidDataDirectory ?? "unknown" }
    public var kernelsuDataDirectoryState: String { kernelsuDataDirectory ?? "unknown" }

    public var entry: BugReportArchive.Entry {
        let lines = [
            "scope: current guest run, Manager logs and read-only Android boot and path metadata",
            "Android boot completed: \(androidBootCompleted ?? "unknown")",
            "Android kernel release: \(androidKernelRelease ?? "unknown")",
            "SELinux mode: \(selinuxMode ?? "unknown")",
            "Android data directory observation: \(androidDataDirectoryState)",
            "KernelSU data directory observation: \(kernelsuDataDirectoryState)",
            "log access: \(logAccess)",
            "bundled helper error: \(bundledError ? "seen" : "not-observed")",
            "fallback shell error: \(fallbackError ? "seen" : "not-observed")",
            "first observed userspace install result: \(firstResult.rawValue)",
            "first observed userspace install cost ms: \(firstCostMS.map { String($0) } ?? "unknown")",
            "directory check error: \(directoryError ? "seen" : "not-observed")",
            "driver handle unavailable: \(driverUnavailable ? "seen" : "not-observed")",
            "userspace install failure: \(sawFailure ? "seen" : "not-observed")",
            "userspace install success: \(sawSuccess ? "seen" : "not-observed")",
        ]
        return .init(name: "andarium/manager-startup.txt", data: Data((lines.joined(separator: "\n") + "\n").utf8))
    }
}
