import SwiftData
import XCTest
@testable import PulseLoop

/// When `WidgetSnapshotPublisher` writes the snapshot file and reloads the widgets, and when it may skip
/// both. Skipping too little wastes the reload budget; skipping too much leaves a stale widget.
@MainActor
final class WidgetSnapshotPublisherTests: XCTestCase {
    private var context: ModelContext!
    private var defaults: UserDefaults!
    private var directory: URL!
    private var stress: PulseLoop.Measurement!
    private var foreground = true
    private var reloads = 0
    private let suite = "widget-publisher-tests"
    private let timeZone = NSTimeZone.default

    override func setUp() async throws {
        context = try TestSupport.makeContext()
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        TestSupport.insertActivity(date: TestSupport.day(0), steps: 6841, calories: 388, distanceMeters: 4920, into: context)
        stress = TestSupport.insertMeasurement(kind: .stress, value: 41, timestamp: Date().addingTimeInterval(-3600), into: context)
    }

    override func tearDown() async throws {
        NSTimeZone.default = timeZone
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: directory)
    }

    private var file: URL { directory.appendingPathComponent("snapshot.json") }

    private func makePublisher() -> WidgetSnapshotPublisher {
        let publisher = WidgetSnapshotPublisher(context: context)
        publisher.fileURL = { [unowned self] in file }
        publisher.defaults = defaults
        publisher.isForeground = { [unowned self] in foreground }
        publisher.reloadWidgets = { [unowned self] in reloads += 1 }
        return publisher
    }

    /// What a widget would load right now.
    private func published() throws -> WidgetSnapshot {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try decoder.decode(WidgetSnapshot.self, from: Data(contentsOf: file))
    }

    private func publishedStress() throws -> String? { try published().metrics[MetricKind.stress.rawValue]?.valueText }

    private func expireThrottle() {
        defaults.set(Date().addingTimeInterval(-21 * 60), forKey: PulseWidgetStore.lastBackgroundReloadKey)
    }

    func testUnchangedDataIsWrittenAndReloadedOnce() throws {
        let publisher = makePublisher()
        publisher.publish(reason: .scenePhase)
        let first = try published().generatedAt
        for _ in 0..<20 { publisher.publish(reason: .dataChange) }

        XCTAssertEqual(reloads, 1)
        XCTAssertEqual(try published().generatedAt, first)
    }

    func testEmptyStoreIsWrittenAndReloadedOnce() throws {
        context = try TestSupport.makeContext()
        let publisher = makePublisher()
        for _ in 0..<5 { publisher.publish(reason: .dataChange) }

        XCTAssertEqual(reloads, 1)
        XCTAssertNil(try published().sleep)
    }

    /// The new value has as many digits as the old one, so the two encodings differ by one byte in the middle.
    func testOneChangedValueIsPublishedAndSoIsItsReturn() throws {
        let publisher = makePublisher()
        publisher.publish(reason: .dataChange)
        for (value, expectedReloads) in [(42.0, 2), (41.0, 3)] {
            stress.value = value
            publisher.publish(reason: .dataChange)
            XCTAssertEqual(try publishedStress(), "\(Int(value))")
            XCTAssertEqual(reloads, expectedReloads)
        }
    }

    func testThrottledBackgroundReloadIsSentByALaterUnchangedPublish() throws {
        foreground = false
        let publisher = makePublisher()
        publisher.publish(reason: .dataChange)
        stress.value = 42
        publisher.publish(reason: .dataChange)
        XCTAssertEqual(try publishedStress(), "42")
        XCTAssertEqual(reloads, 1, "the second reload falls inside the throttle window")

        publisher.publish(reason: .dataChange)
        XCTAssertEqual(reloads, 1, "still throttled")
        expireThrottle()
        publisher.publish(reason: .dataChange)
        XCTAssertEqual(reloads, 2)

        expireThrottle()
        publisher.publish(reason: .dataChange)
        XCTAssertEqual(reloads, 2, "sent once, so an unchanged snapshot spends no more budget")
    }

    func testOpeningTheAppRepeatsABackgroundReloadOnce() {
        foreground = false
        let publisher = makePublisher()
        publisher.publish(reason: .dataChange)
        foreground = true
        publisher.publish(reason: .scenePhase)
        XCTAssertEqual(reloads, 2, "WidgetKit may have held back the background one")
        publisher.publish(reason: .scenePhase)
        XCTAssertEqual(reloads, 2)
    }

    func testFailedWriteIsRetried() throws {
        let publisher = makePublisher()
        try FileManager.default.removeItem(at: directory)
        publisher.publish(reason: .dataChange)
        XCTAssertEqual(reloads, 0)

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        publisher.publish(reason: .dataChange)
        XCTAssertEqual(reloads, 1)
        XCTAssertEqual(try publishedStress(), "41")
    }

    func testFirstPublishAfterRelaunchWritesAndReloads() {
        makePublisher().publish(reason: .scenePhase)
        makePublisher().publish(reason: .scenePhase)
        XCTAssertEqual(reloads, 2)
    }

    /// `dayStart` is what tells the widget that yesterday's numbers are over.
    func testNewDayStartIsPublished() throws {
        NSTimeZone.default = try XCTUnwrap(TimeZone(identifier: "Pacific/Honolulu"))
        let publisher = makePublisher()
        publisher.publish(reason: .scenePhase)
        NSTimeZone.default = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        publisher.publish(reason: .scenePhase)

        XCTAssertEqual(reloads, 2)
        XCTAssertEqual(try published().dayStart, Calendar.current.startOfDay(for: Date()))
    }
}
