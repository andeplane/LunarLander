// The preference stores: the real one, and the one headless runs use so that
// they never write the player's settings.

import XCTest
@testable import QuietMoonCore

final class PreferenceStoreTests: XCTestCase {
    private var suite = ""
    private var defaults = UserDefaults.standard

    override func setUpWithError() throws {
        // A private suite: the player's own preferences are never touched by the tests
        suite = "quietmoon.tests.\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
    }

    func testDefaultsStoreRoundTrips() {
        let store = DefaultsStore(defaults: defaults)
        XCTAssertNil(store.data("d"))
        XCTAssertNil(store.integer("i"))
        XCTAssertFalse(store.flag("f"))
        store.setData(Data([1, 2, 3]), "d")
        store.setInteger(0, "i")
        store.setFlag(true, "f")
        XCTAssertEqual(store.data("d"), Data([1, 2, 3]))
        // A stored zero is not the same as nothing stored
        XCTAssertEqual(store.integer("i"), 0)
        XCTAssertTrue(store.flag("f"))
        store.remove("i")
        store.remove("f")
        XCTAssertNil(store.integer("i"))
        XCTAssertFalse(store.flag("f"))
        // Written to the suite it was given
        XCTAssertEqual(defaults.data(forKey: "d"), Data([1, 2, 3]))
    }

    func testInMemoryStoreStartsEmpty() {
        // A headless run begins from the defaults: no settings, no tips seen, sound on
        let store = InMemoryPreferenceStore()
        XCTAssertEqual(store.count, 0)
        XCTAssertNil(store.data("quietmoon.settings"))
        XCTAssertNil(store.integer("quietmoon.tipsShown.explore"))
        XCTAssertFalse(store.flag("quietmoon.tipsSeen.explore"))
        XCTAssertFalse(store.flag("lander.audio.muted"))
    }

    func testInMemoryStoreRoundTrips() {
        let store = InMemoryPreferenceStore()
        store.setData(Data([4, 4]), "d")
        store.setInteger(0, "i")
        store.setFlag(true, "f")
        XCTAssertEqual(store.data("d"), Data([4, 4]))
        XCTAssertEqual(store.integer("i"), 0)
        XCTAssertTrue(store.flag("f"))
        XCTAssertEqual(store.count, 3)
        // One key holds one kind of value
        XCTAssertNil(store.data("i"))
        XCTAssertNil(store.integer("f"))
        XCTAssertFalse(store.flag("d"))
        store.setFlag(false, "f")
        XCTAssertFalse(store.flag("f"))
        store.remove("d")
        store.remove("i")
        store.remove("never stored")
        XCTAssertNil(store.data("d"))
        XCTAssertNil(store.integer("i"))
        XCTAssertEqual(store.count, 1)
    }

    func testInMemoryStoresShareNothing() {
        // Two runs, or two tests, never see each other's values
        let a = InMemoryPreferenceStore()
        let b = InMemoryPreferenceStore()
        a.setInteger(3, "quietmoon.tipsShown.rover")
        XCTAssertNil(b.integer("quietmoon.tipsShown.rover"))
    }

    func testInMemoryStoreNeverTouchesUserDefaults() {
        // Everything the front end stores in a headless run, under the real key names
        let before = defaults.persistentDomain(forName: suite).map { NSDictionary(dictionary: $0) }
        let standardBefore = UserDefaults.standard.dictionaryRepresentation().keys.filter { $0.hasPrefix("quietmoon.") || $0.hasPrefix("lander.") }.sorted()
        let store = InMemoryPreferenceStore()
        store.setData(Data([1]), "quietmoon.settings")
        store.setFlag(true, "lander.audio.muted")
        let tips = TipProgress(store: store)
        tips.markSeen(3, mode: "explore", total: 3)
        tips.reset(modes: ["explore", "lander", "rover"])
        XCTAssertEqual(defaults.persistentDomain(forName: suite).map { NSDictionary(dictionary: $0) }, before)
        let standardAfter = UserDefaults.standard.dictionaryRepresentation().keys.filter { $0.hasPrefix("quietmoon.") || $0.hasPrefix("lander.") }.sorted()
        XCTAssertEqual(standardAfter, standardBefore)
    }
}
