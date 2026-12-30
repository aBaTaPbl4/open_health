import CryptoKit
import Foundation

struct RingFirmwarePackage {
    let declaredVersion: String?
    let declaredHardware: String?

    private struct Manifest: Decodable {
        let filename: String
        let size: Int
        let sha256: String
        let version: String?
        let hardware_id: String?
        let type: String?
    }

    enum Failure: String, Error {
        case files = "Select one JSON manifest and its firmware file."
        case manifest = "The manifest is invalid. Check the filename, size and SHA-256 fields."
        case name = "The filename differs from the manifest. Choose the matching file."
        case version = "The manifest version differs from the target. Check your selection."
        case hardware = "The manifest lists a different device. Choose files for this ring."
        case size = "The file size differs from the manifest. Check both files."
        case digest = "The SHA-256 checksum differs from the manifest. Do not use this file."
    }

    static func inspect(files: [URL], target: RingFirmware, hardware: String) throws -> Self {
        guard files.count == 2, files.allSatisfy(\.isFileURL),
              let json = files.first(where: { $0.pathExtension.lowercased() == "json" }),
              let image = files.first(where: { $0.pathExtension.lowercased() != "json" }) else {
            throw Failure.files
        }
        let manifest = try readManifest(json)
        guard target >= RingFirmwareCatalog.minimumTarget else { throw Failure.version }
        if let version = manifest.version, RingFirmware(version) != target { throw Failure.version }
        guard RingFirmware.isRing4(hardware) else { throw Failure.hardware }
        if let revision = manifest.hardware_id, revision != hardware { throw Failure.hardware }
        if let type = manifest.type, type != "firmware_oreo" { throw Failure.hardware }
        guard manifest.filename == image.lastPathComponent else { throw Failure.name }
        try checkImage(image, manifest: manifest)
        return Self(declaredVersion: manifest.version, declaredHardware: manifest.hardware_id)
    }

    private static func readManifest(_ file: URL) throws -> Manifest {
        let scoped = file.startAccessingSecurityScopedResource()
        defer { if scoped { file.stopAccessingSecurityScopedResource() } }
        let limit = 64 * 1024
        let info = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard info.isRegularFile == true, let size = info.fileSize, (1...limit).contains(size) else {
            throw Failure.manifest
        }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        guard let data = try handle.read(upToCount: limit + 1), data.count == size,
              let manifest = try? JSONDecoder().decode(Manifest.self, from: data),
              !manifest.filename.isEmpty, !manifest.filename.contains("/"), !manifest.filename.contains("\\"),
              manifest.size > 0, manifest.sha256.utf8.count == 64,
              manifest.sha256.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { throw Failure.manifest }
        return manifest
    }

    private static func checkImage(_ file: URL, manifest: Manifest) throws {
        let scoped = file.startAccessingSecurityScopedResource()
        defer { if scoped { file.stopAccessingSecurityScopedResource() } }
        let info = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard info.isRegularFile == true, info.fileSize == manifest.size else { throw Failure.size }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var digest = SHA256()
        var count = 0
        while let chunk = try handle.read(upToCount: 64 * 1024), !chunk.isEmpty {
            try Task.checkCancellation()
            count += chunk.count
            guard count <= manifest.size else { throw Failure.size }
            digest.update(data: chunk)
        }
        guard count == manifest.size else { throw Failure.size }
        let actual = digest.finalize().map { String(format: "%02x", $0) }.joined()
        guard actual == manifest.sha256.lowercased() else { throw Failure.digest }
    }
}
