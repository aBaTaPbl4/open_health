import Security
import XCTest
@testable import OuraApp

final class BackgroundRingSyncTests: XCTestCase {
    @MainActor
    func testAppRegistersOneRefreshIdentifierAndKeepsBluetooth() {
        let bundle = Bundle.main
        XCTAssertEqual(bundle.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String],
                       [BackgroundRingSync.identifier])
        let modes = bundle.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String] ?? []
        XCTAssertTrue(modes.contains("fetch"))
        XCTAssertTrue(modes.contains("bluetooth-central"))
    }

    @MainActor
    func testNextLocalSlotAfterLateRunsAndExactBoundaries() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Kathmandu"))
        for (hour, minute, day, expectedHour) in [
            (0, 0, 19, 6), (5, 59, 19, 6), (6, 0, 19, 12), (6, 20, 19, 12),
            (11, 59, 19, 12), (12, 0, 19, 18), (17, 55, 19, 18), (18, 0, 20, 0), (23, 59, 20, 0)
        ] {
            let time = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 19,
                                                                       hour: hour, minute: minute, second: 0)))
            let expected = calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: expectedHour))
            XCTAssertEqual(BackgroundRingSync.nextDate(after: time, calendar: calendar), expected)
        }
    }

    @MainActor
    func testSixAMRemainsLocalAcrossBothClockChanges() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/Berlin"))
        for (month, day, hours) in [(3, 29, 5), (10, 25, 7)] {
            let midnight = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: month, day: day)))
            let next = try XCTUnwrap(BackgroundRingSync.nextDate(after: midnight, calendar: calendar))
            XCTAssertEqual(calendar.component(.hour, from: next), 6)
            XCTAssertEqual(next.timeIntervalSince(midnight), TimeInterval(hours * 3600))
        }
    }

    @MainActor
    func testDifferentTimeZonesUseDifferentLocalSlots() throws {
        let clock = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-19T10:20:05Z"))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/Berlin"))
        let berlin = try XCTUnwrap(BackgroundRingSync.nextDate(after: clock, calendar: calendar))
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        let tokyo = try XCTUnwrap(BackgroundRingSync.nextDate(after: clock, calendar: calendar))
        XCTAssertEqual(berlin.timeIntervalSince(clock), 2395)
        XCTAssertEqual(tokyo.timeIntervalSince(clock), 16795)
    }

    @MainActor
    func testDueSlotOverridesTheForegroundCooldown() {
        let now = Date()
        let success = now.addingTimeInterval(-120)
        XCTAssertFalse(RingSync.shouldSync(now: now, lastSuccess: success, lastAttempt: success,
                                           paused: false, incomplete: false, scheduled: false))
        XCTAssertTrue(RingSync.shouldSync(now: now, lastSuccess: success, lastAttempt: success,
                                          paused: false, incomplete: false, scheduled: true))
    }

    @MainActor
    func testBackgroundUsesOneAttemptAndPreservesForegroundLimits() {
        XCTAssertEqual(RingSync.Source.background.attempts, 1)
        XCTAssertEqual(RingSync.Source.automatic.attempts, 1)
        XCTAssertEqual(RingSync.Source.resume.attempts, 3)
        XCTAssertEqual(RingSync.Source.manual.attempts, 6)
        XCTAssertEqual(RingSync.automaticSyncCooldown, 180)
    }

    func testBackgroundSkipsAnOccupiedDatabaseAndCanRetry() async {
        let gate = WorkGate()
        await gate.acquire()
        let blocked = await gate.tryAcquire()
        XCTAssertFalse(blocked)
        await gate.release()
        let acquired = await gate.tryAcquire()
        XCTAssertTrue(acquired)
        await gate.release()
    }

    func testPairingKeyRequiresFirstUnlockForBackgroundSync() {
        XCTAssertEqual(Keychain.accessibility(background: true) as String, kSecAttrAccessibleAfterFirstUnlock as String)
        XCTAssertEqual(Keychain.accessibility(background: false) as String, kSecAttrAccessibleWhenUnlocked as String)
    }

    #if targetEnvironment(simulator)
    @MainActor
    func testChangingAccessPreservesExistingSimulatorKey() throws {
        guard Keychain.loadKey() == nil else {
            throw XCTSkip("Use an empty simulator for the pairing test.")
        }
        let value = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        XCTAssertEqual(Keychain.saveKey(value), errSecSuccess)
        defer { Keychain.clearKey() }
        for enabled in [false, true, true, false] {
            XCTAssertEqual(Keychain.setBackgroundAccess(enabled), errSecSuccess)
            XCTAssertTrue(Keychain.loadKey() == value)
        }
    }
    #endif
}
