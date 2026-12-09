import XCTest
@testable import WetShaveJournal

final class PhotoPresentationRegressionTests: XCTestCase {
    func testSwitchingSelectionDoesNotRenderPreviousPhotoWhileNewPhotoLoads() {
        var options = SOTDShareCardOptions()
        options.selectedPhotoHash = "A"
        let a = SOTDSharePhotoRequest.resolve(options: options, hashes: ["A", "B"], reload: 4)
        XCTAssertTrue(a.canRender(loaded: a, hasImage: true))

        options.selectedPhotoHash = "B"
        let b = SOTDSharePhotoRequest.resolve(options: options, hashes: ["A", "B"], reload: 4)
        XCTAssertEqual(b, .photo(hash: "B", reload: 4))
        XCTAssertFalse(b.canRender(loaded: a, hasImage: true))
        XCTAssertFalse(b.canRender(loaded: nil, hasImage: false))
        XCTAssertFalse(b.canRender(loaded: b, hasImage: false))
        XCTAssertTrue(b.canRender(loaded: b, hasImage: true))
    }

    func testRemovedSelectionRequiresExplicitTextOnlyOrAnotherPhoto() {
        var options = SOTDShareCardOptions()
        options.selectedPhotoHash = "missing"
        let removed = SOTDSharePhotoRequest.resolve(options: options, hashes: ["other"], reload: 1)
        XCTAssertEqual(removed, .unavailable)
        XCTAssertFalse(removed.canRender(loaded: nil, hasImage: false))
        XCTAssertEqual(SOTDSharePhotoRequest.resolve(options: options, hashes: [], reload: 1), .unavailable)

        options.forceTextOnly = true
        let explicitTextOnly = SOTDSharePhotoRequest.resolve(options: options, hashes: ["other"], reload: 1)
        XCTAssertEqual(explicitTextOnly, .textOnly)
        XCTAssertTrue(explicitTextOnly.canRender(loaded: nil, hasImage: false))
        XCTAssertEqual(SOTDSharePhotoRequest.resolve(options: SOTDShareCardOptions(), hashes: [], reload: 1), .textOnly)
    }

    func testEvenTheSamePhotoAwaitsFreshLoadAfterSync() {
        let options = SOTDShareCardOptions()
        let old = SOTDSharePhotoRequest.resolve(options: options, hashes: ["A"], reload: 1)
        let current = SOTDSharePhotoRequest.resolve(options: options, hashes: ["A"], reload: 2)
        XCTAssertFalse(current.canRender(loaded: old, hasImage: true))
        XCTAssertTrue(current.canRender(loaded: current, hasImage: true))
    }

    func testPrivacyAndDisplayChangesInvalidateRenderedCardKey() {
        let payload = SOTDShareCardPayload(entryID: "fixture", date: "2026-12-09",
            intervalText: nil, resultText: nil, resultIsBBS: false, irritationText: nil,
            gearRows: [], prepSummary: "", passesSummary: "", freeNote: "synthetic note")
        var options = SOTDShareCardOptions()
        options.includeFreeNote = true
        let visibleNote = SOTDShareRenderKey(request: .textOnly, options: options, payload: payload, logoRevision: 0)
        options.includeFreeNote = false
        let hiddenNote = SOTDShareRenderKey(request: .textOnly, options: options, payload: payload, logoRevision: 0)
        XCTAssertNotEqual(visibleNote, hiddenNote)
        options.theme = .darkFilm
        XCTAssertNotEqual(hiddenNote, SOTDShareRenderKey(request: .textOnly, options: options, payload: payload, logoRevision: 0))
    }

    func testActualSizeMapsImagePixelsToBackingPixels() {
        XCTAssertEqual(PhotoZoomGeometry.actualScale(pixelWidth: 1600, fittedWidth: 800, displayScale: 2), 1)
        XCTAssertEqual(PhotoZoomGeometry.actualScale(pixelWidth: 1600, fittedWidth: 800, displayScale: 1), 2)
        XCTAssertEqual(PhotoZoomGeometry.actualScale(pixelWidth: 1600, fittedWidth: 1000, displayScale: 2), 0.8, accuracy: 1e-9)
        XCTAssertEqual(PhotoZoomGeometry.actualScale(pixelWidth: 100, fittedWidth: 1000, displayScale: 2), 0.05, accuracy: 1e-9)
    }
}
