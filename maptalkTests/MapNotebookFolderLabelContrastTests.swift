#if DEBUG && targetEnvironment(simulator)
import SwiftUI
import Testing
import UIKit
@testable import maptalk

@MainActor
struct MapNotebookFolderLabelContrastTests {
    @Test func gridCaptionInkFollowsTheMapAppearance() async throws {
        let light = try await captionInk(.light)
        let dark = try await captionInk(.dark)
        #expect(light < 65 && dark > 190, "Folder glyph luminance (0…255): light map \(light), dark map \(dark)")
    }

    private func captionInk(_ scheme: ColorScheme) async throws -> UInt8 {
        // Three full blocks give the real caption a solid center, independent of
        // antialiasing/halo. The constant mid-gray backdrop cannot satisfy either assertion.
        let record = MapEditablePostRecord(id: UUID(), locationID: UUID(), latitude: 47, longitude: -122,
            placeName: "", title: "███", caption: "", photos: [], audience: .privateOnly, createdAt: Date())
        let drag = MapEditablePostPinDrag()
        let folder = MapEditablePostFolder(records: [record], drag: drag,
            groupTitle: "Test folder", onSelect: { _ in }, onClose: {})
        let host = UIHostingController(rootView: folder.background(Color(white: 0.5)).environment(\.colorScheme, scheme))
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.windowLevel = .init(rawValue: UIWindow.Level.normal.rawValue - 1)
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(400)) // let the 0.24s folder entrance settle
        host.view.layoutIfNeeded()
        let panel = host.view.convert(drag.folderFrame, from: window)
        #expect(!panel.isEmpty)
        // Even one entry occupies the first slot of the full nine-slot folder.
        #expect(panel.width >= 3 * MapNotebookTile.width)
        #expect(panel.height >= 3 * MapNotebookTile.height)
        let x = panel.minX + 13 + MapNotebookTile.width / 2
        let y = panel.minY + 18 + MapNotebookTile.height - 9
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        let image = UIGraphicsImageRenderer(bounds: host.view.bounds, format: format).image { _ in
            host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
        }
        let glyph = try #require(image.cgImage?.cropping(to: CGRect(x: x - 2, y: y - 2, width: 4, height: 4).integral))
        var gray: UInt8 = 0
        try withUnsafeMutablePointer(to: &gray) { data in
            let context = try #require(CGContext(data: data, width: 1, height: 1, bitsPerComponent: 8,
                bytesPerRow: 1, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
            context.interpolationQuality = .high
            context.draw(glyph, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        return gray
    }
}
#endif
