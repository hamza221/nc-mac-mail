// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import CoreGraphics
import Testing

@testable import NextcloudMail

/// Moving the crop square without a pointer stays inside the picture.
@MainActor
@Suite("Contact photo crop")
struct ContactPhotoCropTests {
    private let landscape = CGSize(width: 1000, height: 600)

    @Test func thePositionsRunFromEdgeToEdge() {
        var crop = ContactPhotoCrop(imageSize: landscape)
        crop.zoom = 2
        crop.horizontal = 0
        crop.vertical = 1
        #expect(crop.rect == CGRect(x: 0, y: 300, width: 300, height: 300))
        #expect(crop.horizontal == 0 && crop.vertical == 1)
        crop.horizontal = 1.5
        #expect(crop.rect.maxX == 1000)
    }

    @Test func anArrowMovesByAStepAndStopsAtTheEdge() {
        var crop = ContactPhotoCrop(imageSize: landscape)
        #expect(crop.rect.minX == 200)
        crop.nudge(.right)
        #expect(crop.rect.minX == 230)
        crop.nudge(.left)
        #expect(crop.rect.minX == 200)
        for _ in 0..<50 { crop.nudge(.left) }
        #expect(crop.rect.minX == 0)
        // Presses past the edge are not saved up: the first one back moves.
        crop.nudge(.right)
        #expect(crop.rect.minX == 30)
    }

    @Test func aPictureItAlreadySpansHasNowhereToGo() {
        var crop = ContactPhotoCrop(imageSize: landscape)
        #expect(crop.travel == CGSize(width: 400, height: 0))
        #expect(crop.vertical == 0.5)
        crop.nudge(.down)
        #expect(crop.rect.minY == 0)
    }

    @Test func resetReturnsToTheCentredSquare() {
        var crop = ContactPhotoCrop(imageSize: landscape)
        crop.zoom = 3
        crop.nudge(.up)
        #expect(!crop.isReset)
        crop.reset()
        #expect(crop.isReset)
        #expect(crop.rect == CGRect(x: 200, y: 0, width: 600, height: 600))
    }
}
