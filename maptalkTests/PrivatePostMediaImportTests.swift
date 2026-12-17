#if DEBUG && targetEnvironment(simulator)
import CoreLocation
import Foundation
import PhotosUI
import SwiftUI
import Testing
@testable import maptalk

extension PrivateMapPostEditorIntegrationTests {
    @Test
    func unavailablePickerItemDoesNotDiscardLaterSelectionsOrReorderThePost() async throws {
        let context = PrivateEditorContext()
        defer { context.finish() }
        let editor = context.editor
        editor.openNew(at: .init(latitude: 47, longitude: -122))
        let id = try #require(editor.selectedID)
        let items = ["first", "cloudOnly", "last"].map { PhotosPickerItem(itemIdentifier: $0) }
        let first = UUID(), last = UUID()
        editor.importMedia(items, recordID: id) { item, folder in
            let folder = try #require(folder)
            guard let name = item.itemIdentifier, name != "cloudOnly" else { throw URLError(.notConnectedToInternet) }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let mediaID = name == "first" ? first : last
            let file = folder.appendingPathComponent(mediaID.uuidString + ".jpg")
            try Data([255, 216, 255, 0]).write(to: file)
            return .init(id: mediaID, url: file)
        }
        editor.close() // Transfers must stay attached to their original entry.
        try await waitUntil { !editor.importingRecordIDs.contains(id) }
        #expect(editor.importIssue?.hasPrefix("1 of 3") == true)
        let record = try #require(try context.diskState().records.first { $0.id == id })
        #expect(record.photos.map(\.id) == [first, last])
        #expect(record.audience == .privateOnly)
    }
}

@MainActor
struct PrivatePostMediaRetentionTests {
    @Test
    func failedPosterCopyDoesNotLeaveANewMovieBehindOrEraseAnEarlierOne() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        let directory = root.appendingPathComponent("PrivateMapPostEditors/owner/Media", isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let movie = root.appendingPathComponent("source.mp4")
        try Data([1]).write(to: movie)
        let media = MapEditablePostPhoto(url: root.appendingPathComponent("missing-poster.jpg"), videoURL: movie)
        let kept = directory.appendingPathComponent(media.id.uuidString + ".mp4")
        await #expect(throws: (any Error).self) { try await MapEditablePostMediaImport.retain(media, in: directory) }
        #expect(!fm.fileExists(atPath: kept.path))
        try Data([2]).write(to: kept)
        await #expect(throws: (any Error).self) { try await MapEditablePostMediaImport.retain(media, in: directory) }
        #expect(try Data(contentsOf: kept) == Data([2]))
        #expect(try Data(contentsOf: movie) == Data([1]))
    }

    @Test
    func discardingUnacceptedMediaIsLimitedToTheSelectedAccountAndFreshMediaID() async throws {
        let fm = FileManager.default, id = UUID()
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        let a = root.appendingPathComponent("PrivateMapPostEditors/a/Media", isDirectory: true)
        let b = root.appendingPathComponent("PrivateMapPostEditors/b/Media", isDirectory: true)
        for d in [a,b] { try fm.createDirectory(at: d, withIntermediateDirectories: true) }
        let movie = a.appendingPathComponent(id.uuidString + ".mp4")
        let poster = a.appendingPathComponent(id.uuidString + "-poster.jpg")
        let foreign = b.appendingPathComponent(id.uuidString + ".mp4")
        let other = a.appendingPathComponent(UUID().uuidString + ".jpg")
        for f in [movie, poster, foreign, other] { try Data([1]).write(to: f) }
        await MapEditablePostMediaImport.discardUnaccepted(.init(id: id, url: other, videoURL: foreign), retainingIn: a)
        #expect(fm.fileExists(atPath: other.path) && fm.fileExists(atPath: foreign.path))
        await MapEditablePostMediaImport.discardUnaccepted(.init(id: id, url: poster, videoURL: movie), retainingIn: a)
        #expect(!fm.fileExists(atPath: movie.path) && !fm.fileExists(atPath: poster.path))
    }
}
#endif
