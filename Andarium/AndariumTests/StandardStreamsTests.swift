// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import Testing
@testable import Andarium

/// A `print` to a pipe that nobody reads returns once the pipe is full, instead
/// of blocking the main thread.
struct StandardStreamsTests {
    @Test func printReturnsWhenStandardOutputIsFull() async {
        fflush(stdout)
        let saved = dup(STDOUT_FILENO)
        var ends: [Int32] = [0, 0]
        guard saved >= 0, pipe(&ends) == 0 else { Issue.record("no pipe"); return }
        dup2(ends[1], STDOUT_FILENO)
        close(ends[1])
        let flags = fcntl(STDOUT_FILENO, F_GETFL)
        StandardStreams.dropWhenFull()
        let finished = await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                let line = String(repeating: "x", count: 1023)
                for _ in 0..<200 { print(line) }
                return true
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(10))
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
        fcntl(STDOUT_FILENO, F_SETFL, flags)
        dup2(saved, STDOUT_FILENO)
        close(saved)
        close(ends[0])
        #expect(finished)
    }
}
