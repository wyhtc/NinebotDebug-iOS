import XCTest
@testable import NinebotDebug

private final class FirmwareResponse: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        XCTAssertEqual(url.scheme, "https")
        var body = Data([1, 2, 3])
        var status = 200
        var origin = url
        if url.lastPathComponent == "catalog.json" {
            XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-cache")
            switch url.host {
            case "raw.githubusercontent.com":
                XCTAssertTrue(url.path.hasSuffix("/main/Resources/FirmwareIndex/catalog.json"))
                body = Data("<html>login</html>".utf8)
            case "api.github.com":
                XCTAssertEqual(url.query, "ref=main")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/vnd.github.raw+json")
                body = Data(#"{"version":1}"#.utf8)
            default:
                XCTFail("Catalog requested from \(url)")
            }
        } else {
            XCTAssertNil(request.value(forHTTPHeaderField: "Cache-Control"))
            let cdn = url.host == "cdn.jsdelivr.net"
            let revision = String(repeating: "a", count: 40)
            let repo = "wyhtc/NinebotDebug-iOS"
            if !cdn { XCTAssertEqual(url.host, "raw.githubusercontent.com") }
            let base = cdn ? "/gh/\(repo)@\(revision)" : "/\(repo)/\(revision)"
            XCTAssertEqual(url.path, "\(base)/Resources/Firmware/\(url.lastPathComponent)")
            switch url.lastPathComponent {
            case "fast.bin": XCTAssertTrue(cdn)
            case "recover.bin": if cdn { body = Data([1, 2, 0]) }
            case "slow.bin":
                if cdn {
                    client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
                    return
                }
            case "corrupt.bin": body = Data([1, 2, 0])
            case "truncated.bin": body.removeLast()
            case "oversized.bin": body.append(4)
            case "missing.bin": status = 404
            case "other.bin": origin = URL(string: "https://example.com/other.bin")!
            default: XCTFail("Unexpected URL \(url)")
            }
        }
        // No Content-Length so the client must also bound the actual stream.
        let response = HTTPURLResponse(url: origin, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class FirmwareDownloadClientTests: XCTestCase {
    private let revision = String(repeating: "a", count: 40)
    private let payload = Data([1, 2, 3])

    func testOnlyPinnedResourcePathsAreAllowed() {
        let digest = sha256Hex(payload)
        let path = "Resources/Firmware/F2Z_110MAX_DIS_2401_stock.fw"
        XCTAssertTrue(FirmwareDownloadClient.valid(revision: revision, path: path, size: 3, sha256: digest))
        XCTAssertTrue(FirmwareDownloadClient.valid(revision: revision, path: "Resources/Market8/M-2.6.2.bin", size: 3, sha256: digest))
        for bad in ["../file.bin", "/file.bin", "a%2fb.bin", "a\\x.bin", "a?b.bin", "a#b.bin", ".fw", "test.txt"] {
            XCTAssertFalse(FirmwareDownloadClient.valid(revision: revision, path: "Resources/Firmware/" + bad, size: 3, sha256: digest))
        }
        XCTAssertFalse(FirmwareDownloadClient.valid(revision: "main", path: path, size: 3, sha256: digest))
        XCTAssertFalse(FirmwareDownloadClient.valid(revision: revision, path: path, size: 3, sha256: "abc"))
        XCTAssertFalse(FirmwareDownloadClient.valid(revision: revision, path: path, size: Int.max, sha256: digest))
    }

    func testCDNHasShorterTotalDeadlineEvenWhileReceivingBytes() {
        XCTAssertEqual(FirmwareDownloadClient.configuration(accelerated: true).timeoutIntervalForResource, 12)
        XCTAssertEqual(FirmwareDownloadClient.configuration(accelerated: false).timeoutIntervalForResource, 60)
    }

    func testGitHubCatalogFallback() async throws {
        let session = stub()
        defer { session.invalidateAndCancel() }
        let data = try await FirmwareDownloadClient.index(session: session)
        XCTAssertEqual(data, Data(#"{"version":1}"#.utf8))
    }

    func testCDNThenVerifiedDirectFallback() async throws {
        let session = stub()
        defer { session.invalidateAndCancel() }
        for name in ["fast", "recover", "slow"] {
            let data = try await download(name, session)
            XCTAssertEqual(data, payload)
        }
    }

    func testInvalidDataIsNeverReturned() async {
        let session = stub()
        defer { session.invalidateAndCancel() }
        for name in ["corrupt", "truncated", "oversized", "missing", "other"] {
            do {
                _ = try await download(name, session)
                XCTFail("Unexpectedly accepted \(name)")
            } catch {
                XCTAssertTrue(error is URLError)
            }
        }
    }

    private func stub() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FirmwareResponse.self]
        return URLSession(configuration: config)
    }

    private func download(_ name: String, _ session: URLSession) async throws -> Data {
        try await FirmwareDownloadClient.file(revision: revision, path: "Resources/Firmware/\(name).bin",
                                              size: payload.count, sha256: sha256Hex(payload), session: session)
    }
}
