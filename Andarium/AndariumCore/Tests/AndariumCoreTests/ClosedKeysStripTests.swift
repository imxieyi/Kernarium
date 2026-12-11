// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation
import Testing
@testable import AndariumCore

struct ClosedKeysStripTests {
    /// Under VoiceOver the closed keys are their whole edge below the
    /// clearance, and it holds the glass wherever a drag or a move left it.
    @Test func theStripIsTheEdgeBelowTheClearanceAndHoldsTheKeys() {
        let area = CGSize(width: 390, height: 800)
        for leading in [false, true] {
            for clearance: CGFloat in [0, 60] {
                let strip = ClosedKeysPlacement.voiceOverStrip(in: area, leading: leading, clearance: clearance)
                #expect(strip.width == ClosedKeysPlacement.voiceOverStripWidth)
                #expect(leading ? strip.minX == 0 : strip.maxX == area.width)
                #expect(strip.minY == clearance && strip.maxY == area.height)
                let fractions = ClosedKeysPlacement.fractions(inHeight: area.height, clearance: clearance)
                for fraction in [fractions.lowerBound, 0.5, fractions.upperBound] {
                    let keys = ClosedKeysPlacement.frame(in: area, leading: leading, fraction: fraction, clearance: clearance)
                    #expect(strip.contains(keys), "\(leading), \(clearance), \(fraction)")
                }
            }
        }
    }

    /// A frame narrower than the strip or shorter than its clearance gives a
    /// strip inside it.
    @Test func theStripStaysInsideASmallFrame() {
        let area = CGSize(width: 30, height: 40)
        let strip = ClosedKeysPlacement.voiceOverStrip(in: area, leading: false, clearance: 60)
        #expect(strip.width == 30 && strip.minX == 0)
        #expect(strip.height == 0 && strip.minY == 40)
    }
}
