import XCTest

final class PhotosAndWebFilePickerTests: XCTestCase {
    func testPhotosVirtualPathParsesRootSmartFoldersAlbumsAndAssets() {
        XCTAssertEqual(PhotosVirtualPath.parse("/"), .root)
        XCTAssertEqual(PhotosVirtualPath.parse("/Recents"), .smart(.recents))
        XCTAssertEqual(PhotosVirtualPath.parse("/Screenshots"), .smart(.screenshots))
        XCTAssertEqual(PhotosVirtualPath.parse("/Videos"), .smart(.videos))
        XCTAssertEqual(PhotosVirtualPath.parse("/Favorites"), .smart(.favorites))
        XCTAssertEqual(PhotosVirtualPath.parse("/Albums"), .albumsRoot)
        XCTAssertEqual(PhotosVirtualPath.parse("/Albums/Trips"), .album(name: "Trips"))
        XCTAssertEqual(PhotosVirtualPath.parse("/Recents/IMG_0001.HEIC"), .asset(folderPath: "/Recents", filename: "IMG_0001.HEIC"))
        XCTAssertEqual(PhotosVirtualPath.parse("/Albums/Trips/clip.mov"), .asset(folderPath: "/Albums/Trips", filename: "clip.mov"))
        XCTAssertTrue(PhotosVirtualPath.isPhotos(PhotosVirtualPath.defaultLocation()))
        XCTAssertEqual(PhotosVirtualPath.webCompatibleFilename("IMG_1234.HEIC", convertHEIC: true), "IMG_1234.jpg")
        XCTAssertEqual(PhotosVirtualPath.webCompatibleFilename("shot.png", convertHEIC: true), "shot.png")
    }

    func testWebFilePickerAcceptMatchingHandlesWildcardsExtensionsAndHEIC() {
        XCTAssertTrue(WebFilePicker.matches(filename: "photo.png", accept: ""))
        XCTAssertTrue(WebFilePicker.matches(filename: "photo.png", accept: "*/*"))
        XCTAssertTrue(WebFilePicker.matches(filename: "photo.png", accept: "image/*"))
        XCTAssertTrue(WebFilePicker.matches(filename: "IMG_01.HEIC", accept: "image/jpeg,image/png"))
        XCTAssertTrue(WebFilePicker.matches(filename: "IMG_01.HEIC", accept: ".jpg,.png"))
        XCTAssertFalse(WebFilePicker.matches(filename: "notes.txt", accept: "image/*"))
        XCTAssertTrue(WebFilePicker.matches(filename: "clip.mp4", accept: "image/*,video/*"))
        XCTAssertEqual(WebFilePicker.parse(["accept": "image/*", "multiple": true]),
                       WebFilePicker.Request(accept: "image/*", multiple: true))
        XCTAssertEqual(WebFilePicker.parse(["accept": "image/*", "multiple": true, "txId": "tx-1"]),
                       WebFilePicker.Request(accept: "image/*", multiple: true, txId: "tx-1"))
    }
}
