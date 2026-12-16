// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation

/// Switching to stock never invokes the package manager or modifies guest data.
public enum RootOffRule {
    public enum AppPolicy: Sendable { case keep }
    public static let appPolicy = AppPolicy.keep
}
