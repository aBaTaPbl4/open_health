import AppIntents
import XCTest
@testable import OuraApp

final class SyncRingIntentTests: XCTestCase {
    func testShortcutDoesNotOpenTheApp() {
        XCTAssertEqual(OpenOuraShortcuts.appShortcuts.count, 1)
        XCTAssertFalse(SyncRingIntent.openAppWhenRun)
        if #available(iOS 26.0, *) {
            XCTAssertEqual(SyncRingIntent.supportedModes, .background)
        }
    }

    @MainActor
    func testLockedShortcutRequiresBackgroundAccess() throws {
        XCTAssertThrowsError(try BackgroundRingSync.checkShortcutAccess(
            unlocked: false, backgroundEnabled: false, busy: false, hasRing: true
        )) { XCTAssertEqual($0 as? BackgroundRingSync.ShortcutError, .locked) }
        try BackgroundRingSync.checkShortcutAccess(unlocked: false, backgroundEnabled: true, busy: false, hasRing: true)
        try BackgroundRingSync.checkShortcutAccess(unlocked: true, backgroundEnabled: false, busy: false, hasRing: true)
    }

    @MainActor
    func testShortcutSkipsBusyAndUnpairedRings() {
        XCTAssertThrowsError(try BackgroundRingSync.checkShortcutAccess(
            unlocked: true, backgroundEnabled: true, busy: true, hasRing: true
        )) { XCTAssertEqual($0 as? BackgroundRingSync.ShortcutError, .busy) }
        XCTAssertThrowsError(try BackgroundRingSync.checkShortcutAccess(
            unlocked: true, backgroundEnabled: true, busy: false, hasRing: false
        )) { XCTAssertEqual($0 as? BackgroundRingSync.ShortcutError, .unpaired) }
    }

    @MainActor
    func testCancelledShortcutLeavesTheScheduleAndResultsAlone() async {
        let scheduler = BackgroundRingSync.shared
        let next = scheduler.next
        let last = scheduler.lastSuccess
        let shortcut = scheduler.lastShortcutSyncAt
        let work = Task { @MainActor in
            _ = try await SyncRingIntent().perform()
        }
        work.cancel()
        do {
            try await work.value
            XCTFail("The cancelled shortcut reported success.")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertEqual(scheduler.next, next)
        XCTAssertEqual(scheduler.lastSuccess, last)
        XCTAssertEqual(scheduler.lastShortcutSyncAt, shortcut)
    }
}
