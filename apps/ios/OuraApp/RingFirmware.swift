import Foundation

struct RingFirmware: Comparable, Hashable, CustomStringConvertible {
    private let parts: [UInt8]

    init?(_ text: String) {
        let fields = text.split(separator: ".", omittingEmptySubsequences: false)
        let numbers = fields.compactMap { UInt8($0) }
        guard fields.count == 3, numbers.count == 3,
              numbers.map(String.init).joined(separator: ".") == text else { return nil }
        parts = numbers
    }

    var description: String { parts.map(String.init).joined(separator: ".") }

    static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.parts.lexicographicallyPrecedes(rhs.parts)
    }

    static func isRing4(_ hardware: String) -> Bool {
        hardware.range(of: #"\A(?:KTH|ORE|JAD)_[0-9]{2}\z"#, options: .regularExpression) != nil
    }

    enum Change {
        case upgrade, same, rollback
    }

    func change(from current: Self) -> Change {
        if self == current { return .same }
        return self > current ? .upgrade : .rollback
    }
}

struct RingFirmwareCatalog {
    // An ORE_07 owner reported this version in open_health issue 70. Oura omits it from the public list.
    static let minimumTarget = RingFirmware("2.6.7")!

    let current: RingFirmware
    let hardware: String
    private let key: String
    private let defaults: UserDefaults
    private(set) var target: RingFirmware?
    private(set) var previous: Set<RingFirmware>
    var published: [RingFirmware] = []
    var backup: RingFirmware?

    init(serial: String, hardware: String, current: RingFirmware, defaults: UserDefaults) {
        let key = "ring.firmware.\(hardware).\(serial)"
        self.key = key
        self.defaults = defaults
        self.current = current
        self.hardware = hardware
        let saved = defaults.string(forKey: key + ".target").flatMap(RingFirmware.init)
        if let saved, saved >= Self.minimumTarget {
            target = saved
        } else {
            if saved != nil { defaults.removeObject(forKey: key + ".target") }
            target = current >= Self.minimumTarget ? current : nil
        }
        previous = Set((defaults.stringArray(forKey: key + ".history") ?? []).compactMap(RingFirmware.init))
    }

    mutating func record(_ versions: Set<RingFirmware>) {
        let combined = previous.union(versions).union([current])
        guard combined != previous else { return }
        previous = combined
        defaults.set(previous.sorted().map(\.description), forKey: key + ".history")
    }

    mutating func select(_ version: RingFirmware) {
        guard version >= Self.minimumTarget else { return }
        target = version
        defaults.set(version.description, forKey: key + ".target")
    }

    mutating func clearTarget() {
        target = nil
        defaults.removeObject(forKey: key + ".target")
    }

    var choices: [RingFirmware] {
        var all = previous.union(published).union([current, Self.minimumTarget])
        if let target { all.insert(target) }
        if let backup { all.insert(backup) }
        return all.filter { $0 >= Self.minimumTarget }.sorted(by: >)
    }

    func source(for version: RingFirmware) -> String {
        if version == current { return "Last known on this ring" }
        if previous.contains(version) { return "Recorded for this ring" }
        if version == backup { return "From the selected backup" }
        if published.contains(version) { return "Oura release notes" }
        if version == Self.minimumTarget { return "Reported on ORE_07" }
        return "Saved choice"
    }
}

struct RingFirmwareReadings {
    struct Reading {
        let version: RingFirmware
        let first: Date
        let last: Date
    }

    private static let key = "ring.firmware.readings"
    let latest: Reading?
    let previous: Reading?

    init(serial: String, hardware: String, defaults: UserDefaults) {
        let records = defaults.dictionary(forKey: Self.key)?[hardware + "." + serial] as? [[String: Any]]
        func reading(_ values: [String: Any]?) -> Reading? {
            guard let values, let text = values["version"] as? String, let version = RingFirmware(text),
                  let first = values["first"] as? Double, let last = values["last"] as? Double else { return nil }
            return Reading(version: version, first: Date(timeIntervalSince1970: first), last: Date(timeIntervalSince1970: last))
        }
        latest = reading(records?.first)
        previous = reading(records?.dropFirst().first)
    }

    func confirmed(_ version: RingFirmware, at sync: Date?) -> Bool {
        guard let latest, let sync else { return false }
        return latest.version == version && latest.last.timeIntervalSince1970 == sync.timeIntervalSince1970
    }

    static func record(_ result: DeviceSyncReport, at date: Date, defaults: UserDefaults) {
        let serial = result.report.serial
        guard !serial.isEmpty, serial != "unknown", let hardware = result.hardwareId,
              RingFirmware.isRing4(hardware), let version = result.firmware.flatMap(RingFirmware.init) else { return }
        let device = hardware + "." + serial
        var all = defaults.dictionary(forKey: key) ?? [:]
        var records = all[device] as? [[String: Any]] ?? []
        let timestamp = date.timeIntervalSince1970
        if records.first?["version"] as? String == version.description {
            records[0]["last"] = timestamp
        } else {
            if records.count == 2 { records.removeLast() }
            records.insert(["version": version.description, "first": timestamp, "last": timestamp], at: 0)
        }
        all[device] = records
        defaults.set(all, forKey: key)
    }

    static func clear(defaults: UserDefaults) {
        defaults.removeObject(forKey: key)
    }
}

final class RingFirmwareChecker: NSObject, URLSessionTaskDelegate {
    static let page = URL(string: "https://support.ouraring.com/hc/en-us/articles/34036777934227-Oura-Device-Firmware-Versions")!

    static func releases() async throws -> [RingFirmware] {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForResource = 20
        let session = URLSession(configuration: configuration, delegate: RingFirmwareChecker(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(from: page)
        return try versions(data: data, response: response)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    static func versions(data: Data, response: URLResponse) throws -> [RingFirmware] {
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.url == page, http.mimeType == "text/html",
              data.count <= 512 * 1024, let html = String(data: data, encoding: .utf8) else {
            throw URLError(.badServerResponse)
        }
        let heading = #"<h2\b[^>]*>\s*(?:<strong>)?Oura Ring 4 Firmware Versions(?:</strong>)?\s*</h2>"#
        guard let start = html.range(of: heading, options: [.regularExpression, .caseInsensitive]) else {
            throw URLError(.cannotParseResponse)
        }
        let rest = html[start.upperBound...]
        let stop = rest.range(of: #"<(?:h[1-6]|hr|/article|/section)\b"#, options: [.regularExpression, .caseInsensitive])
        let section = String(rest[..<(stop?.lowerBound ?? rest.endIndex)]).trimmingCharacters(in: .whitespacesAndNewlines)
        let entry = try NSRegularExpression(pattern: #"<p\b[^>]*>\s*<strong>\s*([0-9.]+)\s*</strong>"#, options: .caseInsensitive)
        let range = NSRange(section.startIndex..., in: section)
        let matches = entry.matches(in: section, range: range)
        // A new paragraph format must not make an older version look like the latest one.
        let paragraphs = try NSRegularExpression(pattern: #"<p\b"#, options: .caseInsensitive)
        guard matches.first?.range.location == 0,
              matches.count == paragraphs.numberOfMatches(in: section, range: range) else {
            throw URLError(.cannotParseResponse)
        }
        let versions = try matches.map { match in
            guard let field = Range(match.range(at: 1), in: section),
                  let version = RingFirmware(String(section[field])) else {
                throw URLError(.cannotParseResponse)
            }
            return version
        }
        return Set(versions).filter { $0 >= RingFirmwareCatalog.minimumTarget }.sorted(by: >)
    }
}
