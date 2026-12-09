import XCTest
@testable import QuietMoonCore

final class ContactTests: XCTestCase {
    /// The contact map's level follows the eye's height in octaves and stops at 4 m.
    func testContactMapLevelFollowsAltitude() {
        XCTAssertEqual(contactMapLevel(altitude: 0.05, current: nil), 0)
        XCTAssertEqual(contactMapLevel(altitude: 0.5, current: nil), 0)
        XCTAssertEqual(contactMapLevel(altitude: 0.9, current: nil), 1)
        XCTAssertEqual(contactMapLevel(altitude: 1.7, current: nil), 2)
        XCTAssertEqual(contactMapLevel(altitude: 3.9, current: nil), 3)
        XCTAssertNil(contactMapLevel(altitude: 4.1, current: nil))
        XCTAssertNil(contactMapLevel(altitude: 300, current: 3))
        XCTAssertEqual(contactMapLevel(altitude: -0.2, current: nil), 0, "an eye below the sampled ground")
    }

    /// A level is kept until the eye is 15 % outside its band.
    func testContactMapLevelHasHysteresis() {
        XCTAssertEqual(contactMapLevel(altitude: 2.1, current: 2), 2)
        XCTAssertEqual(contactMapLevel(altitude: 2.4, current: 2), 3)
        XCTAssertEqual(contactMapLevel(altitude: 1.9, current: 3), 3)
        XCTAssertEqual(contactMapLevel(altitude: 1.6, current: 3), 2)
        XCTAssertEqual(contactMapLevel(altitude: 4.5, current: 3), 3)
        XCTAssertNil(contactMapLevel(altitude: 4.7, current: 3))
        XCTAssertEqual(contactMapLevel(altitude: 0.56, current: 0), 0)
        XCTAssertEqual(contactMapLevel(altitude: 0.44, current: 1), 1)
    }
}
