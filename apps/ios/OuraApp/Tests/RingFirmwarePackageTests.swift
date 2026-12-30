import CryptoKit
import XCTest
@testable import OuraApp

final class RingFirmwarePackageTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var json: URL { directory.appendingPathComponent("manifest.json") }
    private var image: URL { directory.appendingPathComponent("sample.bin") }
    private let fields: [String: Any] = [
        "filename": "sample.bin", "size": 3,
        "sha256": "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
        "url": "https://example.invalid/unused"
    ]

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        try Data("abc".utf8).write(to: image)
        try write(fields)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    private func write(_ manifest: [String: Any]) throws {
        try JSONSerialization.data(withJSONObject: manifest).write(to: json)
    }

    private func inspect(_ files: [URL]) throws -> RingFirmwarePackage {
        try RingFirmwarePackage.inspect(files: files, target: RingFirmwareCatalog.minimumTarget, hardware: "ORE_07")
    }

    func testDoesNotInferMissingVersionOrHardwareFromSelection() throws {
        let result = try inspect([image, json])
        XCTAssertNil(result.declaredVersion)
        XCTAssertNil(result.declaredHardware)
        XCTAssertEqual(try Data(contentsOf: image), Data("abc".utf8))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).count, 2)
    }

    func testReadsMultipleChunksAndChecksDeclaredMetadata() throws {
        let bytes = Data(repeating: 83, count: 150_001)
        try bytes.write(to: image)
        let digest = SHA256.hash(data: bytes).map { String(format: "%02X", $0) }.joined()
        try write(["filename": "sample.bin", "size": bytes.count, "sha256": digest,
                   "version": "2.6.7", "type": "firmware_oreo", "hardware_id": "ORE_07"])
        let result = try inspect([json, image])
        XCTAssertEqual(result.declaredVersion, "2.6.7")
        XCTAssertEqual(result.declaredHardware, "ORE_07")
    }

    func testRejectsWrongMetadataAndMismatchedFiles() throws {
        let cases: [(String, Any, RingFirmwarePackage.Failure)] = [
            ("version", "2.14.0", .version), ("version", "2.6.2", .version),
            ("hardware_id", "ORE_06", .hardware), ("type", "other", .hardware),
            ("filename", "other.bin", .name), ("filename", "../sample.bin", .manifest),
            ("filename", "..\\sample.bin", .manifest), ("size", 0, .manifest),
            ("size", 4, .size), ("sha256", "abc", .manifest),
            ("sha256", String(repeating: "g", count: 64), .manifest),
            ("sha256", String(repeating: "0", count: 64), .digest)
        ]
        for (key, value, reason) in cases {
            var manifest = fields
            manifest[key] = value
            try write(manifest)
            XCTAssertThrowsError(try inspect([json, image])) { error in
                XCTAssertEqual(error as? RingFirmwarePackage.Failure, reason)
            }
        }
    }

    func testRejectsMissingInputsAndUnsupportedTargets() throws {
        for files in [[image], [json, json], [image, image], [image, json, image]] {
            XCTAssertThrowsError(try inspect(files))
        }
        let old = try XCTUnwrap(RingFirmware("2.6.6"))
        XCTAssertThrowsError(try RingFirmwarePackage.inspect(files: [json, image], target: old, hardware: "ORE_07"))
        XCTAssertThrowsError(try RingFirmwarePackage.inspect(files: [json, image], target: RingFirmwareCatalog.minimumTarget,
                                                           hardware: "COR_05"))
        try write(["filename": "sample.bin", "size": 3, "md5": "unused"])
        XCTAssertThrowsError(try inspect([image, json]))
        try Data(repeating: 32, count: 65_537).write(to: json)
        XCTAssertThrowsError(try inspect([image, json]))
    }
}
