import Foundation
import XCTest
import TingCore

extension MicroAppGalleryTests {
    /// The top-level `icon` key came in Ting 0.7.29; 0.7.28 rejects it as an unknown key.
    func testListingsWithTopLevelIconNeedTing0_7_29() throws {
        let folder = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs/micro-apps/gallery", isDirectory: true)
        let gallery = try MicroAppGallery.decode(Data(contentsOf: folder.appendingPathComponent("catalog.json")))
        var checked = 0
        for listing in gallery.listings {
            let yaml = try String(contentsOf: folder.appendingPathComponent(listing.fileName), encoding: .utf8)
            let hasIcon = yaml.split(separator: "\n", omittingEmptySubsequences: false)
                .contains { $0.hasPrefix("icon:") }
            guard hasIcon else { continue }
            checked += 1
            XCTAssertFalse(listing.supports(tingVersion: "0.7.28"),
                           "\(listing.id) uses the top-level icon key; minimumTingVersion must be at least 0.7.29, not \(listing.minimumTingVersion)")
        }
        XCTAssertGreaterThan(checked, 0, "Expected at least one gallery yaml with a top-level icon key")
    }
}
