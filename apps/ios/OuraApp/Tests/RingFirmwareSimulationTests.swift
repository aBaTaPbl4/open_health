import XCTest
@testable import OuraApp

final class RingFirmwareSimulationTests: XCTestCase {
    private let original = RingFirmware("2.6.7")!
    private let latest = RingFirmware("2.14.0")!

    private func transfer(_ test: inout RingFirmwareSimulation) {
        for _ in 0..<test.total where test.phase == .transferring { test.advance() }
    }

    func testTransferNeedsBothFileAndVersionChecks() {
        for scenario in [RingFirmwareSimulation.Scenario.normal, .damaged, .unchanged] {
            var test = RingFirmwareSimulation(current: original, target: latest)
            test.start(scenario)
            transfer(&test)
            XCTAssertEqual(test.confirmed, test.total)
            XCTAssertEqual(test.phase, .verifying)
            XCTAssertNil(test.reportedVersion)
            test.advance()
            switch scenario {
            case .normal:
                XCTAssertEqual(test.phase, .complete)
                XCTAssertEqual(test.reportedVersion, latest)
            case .damaged:
                XCTAssertEqual(test.phase, .failed(.damaged))
                XCTAssertNil(test.reportedVersion)
            case .unchanged:
                XCTAssertEqual(test.phase, .failed(.unchanged))
                XCTAssertEqual(test.reportedVersion, original)
            default:
                XCTFail("Unexpected test scenario.")
            }
            XCTAssertFalse(test.active)
            XCTAssertEqual(test.current, original)
        }
    }

    func testDisconnectWaitsForVerifiedProgressAndResumesWithoutRepeatingBlocks() {
        var test = RingFirmwareSimulation(current: original, target: RingFirmware("2.9.2")!)
        test.start(.interruption)
        transfer(&test)
        XCTAssertEqual(test.phase, .disconnected)
        let before = test.confirmed
        XCTAssertGreaterThan(before, 0)
        XCTAssertLessThan(before, test.total)
        test.advance()
        test.start(.normal)
        XCTAssertEqual(test.phase, .disconnected)
        XCTAssertEqual(test.confirmed, before)
        test.reconnect()
        XCTAssertEqual(test.phase, .transferring)
        XCTAssertEqual(test.confirmed, before)
        for _ in before..<test.total { test.advance() }
        XCTAssertEqual(test.phase, .verifying)
        test.advance()
        XCTAssertEqual(test.phase, .complete)
        XCTAssertEqual(test.reportedVersion, test.target)
    }

    func testLostProgressRequiresAnotherAttempt() {
        var test = RingFirmwareSimulation(current: original, target: latest)
        test.start(.lostProgress)
        transfer(&test)
        XCTAssertEqual(test.phase, .disconnected)
        test.reconnect()
        test.advance()
        XCTAssertEqual(test.phase, .failed(.lostProgress))
        XCTAssertNil(test.reportedVersion)
        test.start(.normal)
        XCTAssertEqual(test.confirmed, 0)
        transfer(&test)
        test.advance()
        XCTAssertEqual(test.phase, .complete)
    }

    func testRollbackDenialSendsNothingAndDoesNotChangeTheVersion() {
        var test = RingFirmwareSimulation(current: latest, target: original)
        XCTAssertTrue(test.scenarios.contains(.declined))
        test.start(.declined)
        test.advance()
        XCTAssertEqual(test.phase, .failed(.declined))
        XCTAssertEqual(test.confirmed, 0)
        XCTAssertEqual(test.current, latest)
        XCTAssertNil(test.reportedVersion)
        XCTAssertFalse(RingFirmwareSimulation(current: original, target: latest).scenarios.contains(.declined))
    }

    func testCancellationStopsTransferRecoveryAndVerification() {
        for stage in [RingFirmwareSimulation.Phase.transferring, .disconnected, .verifying] {
            var test = RingFirmwareSimulation(current: latest, target: original)
            test.start(stage == .disconnected ? .interruption : .normal)
            if stage != .transferring { transfer(&test) }
            XCTAssertEqual(test.phase, stage)
            test.cancel()
            test.reconnect()
            test.advance()
            XCTAssertEqual(test.phase, .cancelled)
            XCTAssertNil(test.reportedVersion)
            test.start(.normal)
            XCTAssertEqual(test.confirmed, 0)
        }
    }

    func testRejectsOldAndUnchangedTargets() {
        for target in [original, RingFirmware("2.6.6")!] {
            var test = RingFirmwareSimulation(current: original, target: target)
            test.start(.normal)
            XCTAssertEqual(test.phase, .idle)
        }
    }
}
