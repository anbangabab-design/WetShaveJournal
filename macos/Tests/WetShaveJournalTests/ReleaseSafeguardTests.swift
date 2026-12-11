
import AppKit
import Foundation
import XCTest
@testable import WetShaveJournal

final class ReleaseSafeguardTests: XCTestCase {
    func testReleaseNumbersDoNotBypassUpdaterOrdering() {
        XCTAssertTrue(UpdateReleaseParser.isNewerVersion("1.5.1.2", than: "1.5.1"))
        XCTAssertFalse(UpdateReleaseParser.isNewerVersion("1.5.1.2", than: "1.5.2"))
        XCTAssertTrue(UpdateReleaseParser.isNewerVersion("1.5.1.3", than: "1.5.1.2"))
        XCTAssertFalse(UpdateReleaseParser.isNewerVersion("1.5.1.3", than: "1.5.2"))
    }

    func testLogoFetcherCapsDeclaredAndActuallyReceivedBytes() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FixtureLogoBodyProtocol.self]
        let fetcher = URLSessionLogoHTTPFetcher(configuration: config, responseByteLimit: 8)
        let fixture = try XCTUnwrap(URL(string: "https://logo-fixture.invalid"))

        let atLimit = await fetcher.fetch(url: fixture.appendingPathComponent("at-limit"))
        XCTAssertEqual(atLimit?.0, Data(repeating: 0x62, count: 8))

        let oversizedWithoutLength = await fetcher.fetch(url: fixture.appendingPathComponent("oversized"))
        XCTAssertNil(oversizedWithoutLength)

        let oversizedDeclared = await fetcher.fetch(url: fixture.appendingPathComponent("declared"))
        XCTAssertNil(oversizedDeclared)
    }

    func testLogoDecoderDownscalesPreviewAndRejectsOversizedDimensions() throws {
        func png(width: Int, height: Int) throws -> Data {
            let rep = try XCTUnwrap(NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
            ))
            let buffer = try XCTUnwrap(rep.bitmapData)
            memset(buffer, 0xFF, rep.bytesPerRow * height)
            return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        }
        let image = try XCTUnwrap(AILogoFinderService.decodeDownloadedLogo(
            png(width: 1600, height: 400), minDimension: 20
        ))
        XCTAssertEqual(image.representations.first?.pixelsWide, 1024)
        XCTAssertEqual(image.representations.first?.pixelsHigh, 256)
        let outOfBounds = try png(width: 8200, height: 30)
        XCTAssertNil(AILogoFinderService.decodeDownloadedLogo(outOfBounds, minDimension: 20))
        XCTAssertNil(AILogoFinderService.decodeDownloadedLogo(Data(repeating: 0, count: 250), minDimension: 20))
    }

    func testAIReviewDistinguishesMissingMetricsFromRealZero() {
        let journal = JournalDatabase()
        let missing = StatisticsEngine.buildDiagnosisStatsSummary(database: journal, catalog: .empty, snapshot: .empty)
        XCTAssertTrue(missing.contains("BBS rate: not recorded (n=0)"), missing)
        XCTAssertTrue(missing.contains("Comfort breakdown: not recorded (n=0)"), missing)

        var recorded = StatisticsSnapshot.empty
        recorded.validResultCount = 3
        recorded.validIrritationCount = 2
        recorded.irritationCountsByLevel = [.mild: 1, .stinging: 1]
        let realZero = StatisticsEngine.buildDiagnosisStatsSummary(database: journal, catalog: .empty, snapshot: recorded)
        XCTAssertTrue(realZero.contains("BBS rate: 0% (n=3)"), realZero)
        XCTAssertTrue(realZero.contains("Painless 0% (n=2), Mild 50% (n=2), Stinging 50% (n=2)"), realZero)
    }
}

private final class FixtureLogoBodyProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "logo-fixture.invalid"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        let path = url.lastPathComponent
        let expectedHeaders = path == "declared" ? ["Content-Length": "32"] : [:]
        guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: expectedHeaders)
        else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(repeating: 0x62, count: path == "at-limit" ? 8 : 9))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
