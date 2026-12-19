import HealthKit
import XCTest
@testable import OuraApp

/// Constructs samples only: no HealthKit permissions, queries, saves or deletes.
final class HealthExportTests: XCTestCase {
    func testRingRmssdIsNeverExportedAsSdnn() {
        var night = NightRow(ymd: "2026-10-10", start_ds: 100, start: "23:00", end: "07:00")
        night.hrv_ms = 72
        night.rhr = 50
        let samples = HealthExport.heartSamples(night, canShare: { _ in true })
            .compactMap { $0 as? HKQuantitySample }
        XCTAssertFalse(samples.contains { $0.quantityType.identifier == HKQuantityTypeIdentifier.heartRateVariabilitySDNN.rawValue })
        XCTAssertTrue(samples.contains { $0.quantityType.identifier == HKQuantityTypeIdentifier.restingHeartRate.rawValue })
        let hrv = samples.first { ($0.metadata?[HKMetadataKeySyncIdentifier] as? String)?.hasPrefix("openoura.hrv.") == true }
        if let expectedType = HealthExport.ringHRVType {
            XCTAssertEqual(hrv?.quantityType, expectedType)
            XCTAssertEqual(hrv?.quantity.doubleValue(for: .secondUnit(with: .milli)), 72)
            XCTAssertEqual(hrv?.metadata?[HKMetadataKeySyncIdentifier] as? String, "openoura.hrv.rmssd.100")
        } else {
            XCTAssertNil(hrv)
        }
        XCTAssertTrue(HealthExport.heartSamples(night, canShare: { _ in false }).isEmpty)
    }

    func testAuthorizationNeverRequestsSdnn() throws {
        let sdnn = try XCTUnwrap(HKObjectType.quantityType(forIdentifier: .heartRateVariabilitySDNN))
        XCTAssertFalse(HealthExport.shareTypes.contains(sdnn))
        XCTAssertFalse(HealthExport.reconciliationTypes(canShare: { _ in false }).contains(sdnn))
        XCTAssertTrue(HealthExport.reconciliationTypes(canShare: { $0 == sdnn }).contains(sdnn))
        if let rmssd = HealthExport.ringHRVType { XCTAssertTrue(HealthExport.shareTypes.contains(rmssd)) }
    }

    func testLegacyCleanupSelectsOnlyOurTaggedSdnnRecords() throws {
        let sdnn = try XCTUnwrap(HKObjectType.quantityType(forIdentifier: .heartRateVariabilitySDNN))
        let rhr = try XCTUnwrap(HKObjectType.quantityType(forIdentifier: .restingHeartRate))
        let at = Date(timeIntervalSince1970: 1_790_000_000)
        func sample(_ type: HKQuantityType, _ id: String?) -> HKQuantitySample {
            HKQuantitySample(type: type, quantity: HKQuantity(unit: type == sdnn ? .secondUnit(with: .milli) : .count().unitDivided(by: .minute()),
                                                           doubleValue: 60), start: at, end: at,
                             metadata: id.map { [HKMetadataKeySyncIdentifier: $0, HKMetadataKeySyncVersion: 1] })
        }
        let legacy = sample(sdnn, "openoura.hrv.100")
        let legitimate = sample(sdnn, "another-export.sdnn.100")
        let untagged = sample(sdnn, nil)
        let otherMetric = sample(rhr, "openoura.hrv.100")
        XCTAssertEqual(HealthExport.legacyHRVSamples([legacy, legitimate, untagged, otherMetric]).map(\.uuid), [legacy.uuid])
    }

    func testHrvMigrationInvalidatesOldExportFingerprint() {
        // Before this fix an empty summary had an empty fingerprint, so an
        // unchanged dataset could skip the cleanup forever after an app upgrade.
        XCTAssertNotEqual(HealthExport.fingerprint(Summary()), "")
        XCTAssertEqual(HealthExport.fingerprint(Summary()), HealthExport.fingerprint(Summary()))
    }

    func testBackgroundChangesExcludeSavedNightsAndDays() throws {
        let steps = try XCTUnwrap(HKObjectType.quantityType(forIdentifier: .stepCount))
        let sleep = try XCTUnwrap(HKObjectType.categoryType(forIdentifier: .sleepAnalysis))
        let types: Set<HKSampleType> = [steps, sleep]
        let night = NightRow(ymd: "2026-10-10", start_ds: 100, start: "23:00", end: "07:00")
        var saved = Summary(nights: [night])
        saved.activity_daily["2026-10-10"] = DailyStat(steps: 700)
        let fingerprint = HealthExport.exportFingerprint(saved, types: types)
        var next = saved
        next.activity_daily["2026-10-11"] = DailyStat(steps: 300)
        let delta = HealthExport.backgroundChanges(next, previous: fingerprint, types: types)
        XCTAssertTrue(delta.nights.isEmpty)
        XCTAssertEqual(Array(delta.activity_daily.keys), ["2026-10-11"])
        XCTAssertEqual(HealthExport.buildSamples(delta, types: types).count, 1)

        let repeated = HealthExport.backgroundChanges(saved, previous: fingerprint + "|pending", types: types)
        XCTAssertTrue(HealthExport.buildSamples(repeated, types: types).isEmpty)
    }

    func testNewPermissionExportsUnchangedDataOnlyForAllowedTypes() throws {
        let steps = try XCTUnwrap(HKObjectType.quantityType(forIdentifier: .stepCount))
        let energy = try XCTUnwrap(HKObjectType.quantityType(forIdentifier: .activeEnergyBurned))
        var summary = Summary()
        summary.activity_daily["2026-10-10"] = DailyStat(active_kcal: 125, steps: 700)
        let previous = HealthExport.exportFingerprint(summary, types: [energy])
        let changes = HealthExport.backgroundChanges(summary, previous: previous, types: [steps])
        let samples = HealthExport.buildSamples(changes, types: [steps])
        XCTAssertEqual(samples.count, 1)
        XCTAssertEqual((samples.first as? HKQuantitySample)?.quantityType, steps)
        XCTAssertTrue(HealthExport.buildSamples(summary, types: []).isEmpty)
        XCTAssertTrue(HealthExport.reconciliationTypes(canShare: { _ in false }).isEmpty)
    }

    func testDailyStepIncreaseUpdatesOneRecordAndIgnoresRetries() throws {
        let steps = try XCTUnwrap(HKObjectType.quantityType(forIdentifier: .stepCount))
        func stepSample(_ value: Double) throws -> HKObject {
            var summary = Summary()
            summary.activity_daily["2026-10-10"] = DailyStat(steps: value)
            return try XCTUnwrap(HealthExport.buildSamples(summary, types: [steps]).first)
        }
        let first = try stepSample(700)
        let later = try stepSample(800)
        let repeatLater = try stepSample(800)
        for sample in [first, later, repeatLater] {
            XCTAssertEqual(sample.metadata?[HKMetadataKeySyncIdentifier] as? String, "openoura.steps.2026-10-10")
        }
        let oldVersion = try XCTUnwrap(first.metadata?[HKMetadataKeySyncVersion] as? Int)
        let newVersion = try XCTUnwrap(later.metadata?[HKMetadataKeySyncVersion] as? Int)
        XCTAssertGreaterThan(newVersion, oldVersion)
        XCTAssertEqual(HealthExport.samplesToSave([later, repeatLater], existing: [first]).map(\.uuid), [later.uuid])
        XCTAssertTrue(HealthExport.samplesToSave([first, repeatLater], existing: [later]).isEmpty)
    }

    func testCancelledJobCannotStartAQueuedHealthExport() async {
        let success = await HealthExport.shared.pushInBackground(Summary()) { false }
        XCTAssertFalse(success)
    }

    func testIncompleteSummaryCannotRemoveSavedSleepStages() throws {
        let type = try XCTUnwrap(HKObjectType.categoryType(forIdentifier: .sleepAnalysis))
        var night = NightRow(ymd: "2026-10-10", start_ds: 100, start: "23:00", end: "07:00")
        night.stages = [1, 2]
        let saved = HealthExport.buildSamples(Summary(nights: [night]), types: [type])
        XCTAssertEqual(saved.count, 3)
        let wanted: Set<String> = ["openoura.sleep.inbed.100", "openoura.sleep.100.0.2"]
        func stale(_ summary: Summary) -> [HKObject] {
            HealthExport.staleSamples(saved, wantedIDs: wanted, summary: summary)
        }
        XCTAssertTrue(stale(Summary()).isEmpty)
        night.stages = [1, 0]
        XCTAssertTrue(stale(Summary(nights: [night])).isEmpty)
        night.stages = [1, 1]
        var full = Summary(nights: [night])
        XCTAssertEqual(stale(full).count, 2)
        var other = night
        other.ymd = "2026-10-12"
        XCTAssertTrue(stale(Summary(nights: [other])).isEmpty)
        XCTAssertTrue(stale(Summary(nights: [night, other])).isEmpty)
        full.modelErrors = ["Missing sleep data"]
        XCTAssertTrue(stale(full).isEmpty)
    }
}
