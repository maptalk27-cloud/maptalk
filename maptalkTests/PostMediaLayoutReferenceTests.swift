import CoreGraphics
import SwiftUI
import Testing
import UIKit
@testable import maptalk

@MainActor
struct PostMediaLayoutReferenceTests {
    @Test
    func resolvedCompactViewportWinsOverTransitionalMeasurement() {
        let compact = CGSize(width: 393, height: 402)
        let openingFrame = CGSize(width: 393, height: 820)
        #expect(PostMediaLayoutReference.resolvedCardSize(
            viewport: compact, recorded: openingFrame) == compact)
        // An expanded-first or recreated page needs no prior measurement.
        #expect(PostMediaLayoutReference.resolvedCardSize(
            viewport: compact, recorded: nil) == compact)
    }

    @Test
    func newHostDimensionsReplaceOldReferenceWithoutTraitInvalidation() {
        let portrait = CGSize(width: 393, height: 402)
        let landscape = CGSize(width: 759, height: 196)
        #expect(PostMediaLayoutReference.resolvedCardSize(
            viewport: landscape, recorded: portrait) == landscape)
    }

    @Test
    func unresolvedOrInvalidHostKeepsValidLegacyMeasurement() {
        let compact = CGSize(width: 393, height: 402)
        #expect(PostMediaLayoutReference.resolvedCardSize(
            viewport: .zero, recorded: compact) == compact)
        #expect(PostMediaLayoutReference.resolvedCardSize(
            viewport: CGSize(width: CGFloat.infinity, height: 402), recorded: compact) == compact)
        #expect(PostMediaLayoutReference.resolvedCardSize(
            viewport: nil, recorded: CGSize(width: 393, height: CGFloat.nan)) == nil)
    }

    @Test
    func privatePortraitKeepsItsRatioAndFollowsTheCaptionColumn() async throws {
        for expanded in [false, true] {
            for caption in [false, true] {
                let rows = try await photoRows(count: 1, caption: caption, expanded: expanded)
                let tile = try #require(rows.first?.first)
                #expect(abs(tile.width / tile.height - 0.75) < 0.02)
                let readingInset = PostReadingStyle.avatarSize + PostReadingStyle.avatarGap
                #expect(caption ? abs(tile.minX - readingInset) < 2 : abs(tile.midX - 150) < 2)
            }
        }
    }

    @Test
    func multiPhotoRowsFollowTheTextColumnWithoutGrowing() async throws {
        for expanded in [false, true] {
            // Five tests an incomplete mosaic row; seven adds a separate
            // continuation row below the first six when the card expands.
            for caption in [false, true] {
                let rows = try await photoRows(count: expanded ? 7 : 5, caption: caption, expanded: expanded)
                #expect(rows.count == (expanded ? 3 : 2))
                let readingInset = PostReadingStyle.avatarSize + PostReadingStyle.avatarGap
                let expectedSide = (300 - 2 * readingInset - 2 * 4) / 3
                for row in rows {
                    let first = try #require(row.first)
                    #expect(abs(first.minX - readingInset) < 2)
                    #expect(abs(first.width - expectedSide) < 2)
                    #expect(abs(first.height - expectedSide) < 2)
                }
            }
        }
    }

    @Test
    func revealingThirdRowDoesNotGrowOrShrinkATightTwoRowPreview() async throws {
        let compact = try await photoRows(count: 6, caption: true, expanded: false, referenceHeight: 210)
        let expanded = try await photoRows(count: 9, caption: true, expanded: true, referenceHeight: 210)
        let first = try #require(compact.first?.first)
        #expect(first.width < 60) // The height budget, not the width, constrains these squares.
        #expect(expanded.count == 3)
        for row in expanded {
            let tile = try #require(row.first)
            #expect(abs(tile.width - first.width) < 2)
            #expect(abs(tile.height - first.height) < 2)
        }
    }

    /// Scan the actual image pixels so the frame of a full-width layout
    /// cannot accidentally satisfy an alignment test for a narrower mosaic.
    private func photoRows(count: Int, caption: Bool, expanded: Bool, referenceHeight: CGFloat = 308) async throws -> [[CGRect]] {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("post-layout-\(UUID()).png")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let source = CGRect(x: 0, y: 0, width: 90, height: 120)
        try UIGraphicsImageRenderer(bounds: source, format: format).pngData { graphics in
            UIColor.magenta.setFill()
            graphics.fill(source)
        }.write(to: url)
        let visible = CGRect(x: 0, y: 0, width: 300, height: expanded ? 420 : 260)
        let photos = (0..<count).map { _ in MapEditablePostPhoto(url: url) }
        let owner = User(id: UUID(), handle: "author", avatarURL: nil)
        let card = MapPostReadingColumn(author: owner, createdAt: .now, pictures: photos, playingVideo: nil,
                hasCaption: caption, isExpanded: expanded, canvas: CGSize(width: 336, height: referenceHeight),
                onMediaTap: { _ in }, onRevealAll: {}, stopVideo: {}) {
                    Text("Header")
                } caption: { Text("Caption") }
                .frame(width: visible.width, height: visible.height, alignment: .topLeading)
                .background(.white)
        let host = UIHostingController(rootView: card)
        host.safeAreaRegions = []
        let window = UIWindow(frame: visible)
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        host.view.frame = visible
        for _ in 0..<20 {
            try await Task.sleep(for: .milliseconds(50))
            host.view.layoutIfNeeded()
            let shot = UIGraphicsImageRenderer(bounds: visible, format: format).image { _ in
                host.view.drawHierarchy(in: visible, afterScreenUpdates: true)
            }
            let cg = try #require(shot.cgImage)
            var bytes = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
            try bytes.withUnsafeMutableBytes { buffer in
                let ctx = try #require(CGContext(data: buffer.baseAddress, width: cg.width, height: cg.height,
                    bitsPerComponent: 8, bytesPerRow: cg.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue))
                ctx.draw(cg, in: visible)
            }
            func pink(_ x: Int, _ y: Int) -> Bool {
                let i = (y * cg.width + x) * 4
                return bytes[i] > 200 && bytes[i + 1] < 60 && bytes[i + 2] > 200
            }
            func runs(_ end: Int, _ matches: (Int) -> Bool) -> [Range<Int>] {
                var i = 0
                var found: [Range<Int>] = []
                while i < end {
                    if !matches(i) { i += 1; continue }
                    let start = i
                    while i < end && matches(i) { i += 1 }
                    found.append(start..<i)
                }
                return found
            }
            let rows = runs(cg.height) { y in (0..<cg.width).contains { pink($0, y) } }.map { ys in
                let y = ys.lowerBound + ys.count / 2
                return runs(cg.width) { pink($0, y) }.map { xs in
                    CGRect(x: xs.lowerBound, y: ys.lowerBound, width: xs.count, height: ys.count)
                }
            }
            if rows.reduce(0, { $0 + $1.count }) == count { return rows }
        }
        Issue.record("Not all \(count) photos rendered")
        return []
    }
}
