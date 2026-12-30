import Foundation

struct RingFirmware: Comparable, CustomStringConvertible {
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
}

final class RingFirmwareChecker: NSObject, URLSessionTaskDelegate {
    static let page = URL(string: "https://support.ouraring.com/hc/en-us/articles/34036777934227-Oura-Device-Firmware-Versions")!

    static func latest() async throws -> RingFirmware {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForResource = 20
        let session = URLSession(configuration: configuration, delegate: RingFirmwareChecker(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(from: page)
        return try version(data: data, response: response)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    static func version(data: Data, response: URLResponse) throws -> RingFirmware {
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.url == page, http.mimeType == "text/html",
              data.count <= 512 * 1024, let html = String(data: data, encoding: .utf8) else {
            throw URLError(.badServerResponse)
        }
        // Read only the first entry under the Ring 4 heading. Never skip an unknown release.
        let heading = #"<h2\b[^>]*>\s*(?:<strong>)?Oura Ring 4 Firmware Versions(?:</strong>)?\s*</h2>"#
        let first = #"\s*<p>\s*<strong>\s*([0-9.]+)\s*</strong>"#
        let pattern = try NSRegularExpression(pattern: heading + first, options: .caseInsensitive)
        guard let match = pattern.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
              let range = Range(match.range(at: 1), in: html),
              let version = RingFirmware(String(html[range])) else {
            throw URLError(.cannotParseResponse)
        }
        return version
    }
}
