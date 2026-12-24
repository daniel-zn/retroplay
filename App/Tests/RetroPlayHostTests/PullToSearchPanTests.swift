// SPDX-License-Identifier: GPL-3.0-or-later
import UIKit
import XCTest
@testable import RetroPlayApp

final class PullToSearchPanTests: XCTestCase {
    private final class StubTouch: UITouch {
        var point: CGPoint

        init(_ point: CGPoint) {
            self.point = point
            super.init()
        }

        override func location(in view: UIView?) -> CGPoint { point }
    }

    /// Ensures a second finger landing below the first cannot shift the pan translation into a fake downward pull.
    @MainActor
    func testSecondFingerBelowFirstDoesNotProduceFakeDownwardPull() {
        let pan = DirectionalPanGestureRecognizer()
        XCTAssertEqual(pan.maximumNumberOfTouches, 1)

        let first = StubTouch(CGPoint(x: 180, y: 300))
        let second = StubTouch(CGPoint(x: 180, y: 430))
        let event = UIEvent()

        pan.touchesBegan([first], with: event)
        pan.touchesBegan([second], with: event)

        first.point = CGPoint(x: 180, y: 294)
        second.point = CGPoint(x: 180, y: 424)

        let total = pan.totalTranslation
        XCTAssertEqual(total.y, -6, accuracy: 0.01)
        XCTAssertEqual(total.x, 0, accuracy: 0.01)
    }
}
