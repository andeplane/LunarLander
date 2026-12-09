import XCTest
@testable import QuietMoonCore

final class ContactTests: XCTestCase {
    /// The occlusion sphere passes through the footprint circle and tops out at the rock's height.
    func testContactCapMatchesFootprintAndHeight() {
        for (a, h) in [(0.5, 0.5), (0.5, 0.2), (2.0, 1.1), (0.17, 0.09)] {
            let cap = rockContactCap(footprintRadius: a, exposedHeight: h)
            XCTAssertEqual(cap.radius - cap.depth, h, accuracy: 1e-12, "top of the cap")
            XCTAssertEqual((a * a + cap.depth * cap.depth).squareRoot(), cap.radius, accuracy: 1e-12, "footprint circle")
        }
    }

    /// Tall rocks stay a hemisphere (no bulge past the footprint); slabs keep a minimum relief.
    func testContactCapClampsHeight() {
        let tall = rockContactCap(footprintRadius: 1, exposedHeight: 3)
        XCTAssertEqual(tall.radius, 1, accuracy: 1e-12)
        XCTAssertEqual(tall.depth, 0, accuracy: 1e-12)
        let flat = rockContactCap(footprintRadius: 1, exposedHeight: 0)
        XCTAssertEqual(flat.radius - flat.depth, 0.3, accuracy: 1e-12)
        XCTAssert(flat.radius.isFinite && flat.radius > 1)
    }
}
