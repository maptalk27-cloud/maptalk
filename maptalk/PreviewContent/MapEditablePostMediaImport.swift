import AVFoundation
import CoreTransferable
import Foundation
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// App containers can move during simulator updates. Recover only an exact
/// imported UUID filename in this preview's own directory, never a substitute.
nonisolated enum MapEditablePostMediaPaths {
    static let directoryName = "MapEditablePostPreviewMedia"
    static var currentDirectory: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent(directoryName, isDirectory: true)
    }

    static func recoveredURL(_ url: URL, in directory: URL,
                             fileExists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) -> URL {
        guard url.isFileURL,
              url.deletingLastPathComponent().lastPathComponent == directoryName,
              url.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent == "Application Support",
              UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil else { return url }
        let candidate = directory.appendingPathComponent(url.lastPathComponent)
        guard candidate != url, !fileExists(url), fileExists(candidate) else { return url }
        return candidate
    }

    /// An app reinstall/update can move its container. A namespace match is
    /// mandatory: another account/server's files are never adopted implicitly.
    static func recoveredPrivateURL(_ url: URL, in directory: URL,
                                    fileExists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) -> URL {
        let parent = url.deletingLastPathComponent()
        let stem = url.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "-poster", with: "")
        guard url.isFileURL, parent.lastPathComponent == "Media",
              parent.deletingLastPathComponent().lastPathComponent == directory.deletingLastPathComponent().lastPathComponent,
              parent.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent == "PrivateMapPostEditors",
              UUID(uuidString: stem) != nil else { return url }
        let candidate = directory.appendingPathComponent(url.lastPathComponent)
        guard !fileExists(url), fileExists(candidate) else { return url }
        return candidate
    }
}

/// The picker-owned source is copied/normalized before its transfer ends.
/// Only app-owned local URLs cross from the worker actor to the editor.
nonisolated struct MapEditablePostImportedMedia: Transferable, Sendable {
    let url: URL
    let isVideo: Bool

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            try await MapEditablePostMediaProcessor.shared.copyMovie(from: received.file)
        }
        FileRepresentation(importedContentType: .image) { received in
            try await MapEditablePostMediaProcessor.shared.preparePhoto(from: received.file)
        }
    }
}

@MainActor
enum MapEditablePostMediaImport {
    static func load(_ item: PhotosPickerItem, retainingIn directory: URL? = nil) async throws -> MapEditablePostPhoto {
        try Task.checkCancellation()
        guard let imported = try await item.loadTransferable(type: MapEditablePostImportedMedia.self) else {
            throw MapEditablePostMediaImportError.unreadable
        }
        var poster: URL?
        do {
            try Task.checkCancellation()
            if let directory {
                let id = UUID()
                let retained = try await MapEditablePostMediaProcessor.shared.preparePrivate(imported, id: id, directory: directory)
                return .init(id: id, url: retained.url, videoURL: retained.videoURL)
            }
            if imported.isVideo {
                // A poster failure does not discard a playable original movie.
                poster = try? await MapEditablePostMediaProcessor.shared.makePoster(for: imported.url)
                try Task.checkCancellation()
                return .init(url: poster ?? imported.url, videoURL: imported.url)
            }
            return .init(url: imported.url)
        } catch {
            await MapEditablePostMediaProcessor.shared.remove([imported.url] + [poster].compactMap { $0 })
            throw error
        }
    }

    static func retain(_ media: MapEditablePostPhoto, in directory: URL) async throws -> MapEditablePostPhoto {
        let retained = try await MapEditablePostMediaProcessor.shared.retain(id: media.id,
            url: media.url, videoURL: media.videoURL, directory: directory)
        return .init(id: media.id, url: retained.url, videoURL: retained.videoURL)
    }

    /// Only for a fresh picker result that was never accepted by an entry.
    /// Synced/cached assets or files referenced by an in-flight edit must not use this path.
    static func discardUnaccepted(_ media: MapEditablePostPhoto, retainingIn directory: URL?) async {
        let urls = [media.url] + [media.videoURL].compactMap { $0 }
        if let directory {
            await MapEditablePostMediaProcessor.shared.removeUnacceptedPrivate(urls, id: media.id, in: directory)
        } else {
            await MapEditablePostMediaProcessor.shared.remove(urls)
        }
    }
}

nonisolated private struct MapEditablePostRetainedPaths: Sendable {
    let url: URL
    let videoURL: URL?
}

nonisolated private enum MapEditablePostMediaImportError: LocalizedError {
    case unreadable
    case tooLarge
    case insufficientSpace

    var errorDescription: String? {
        switch self {
        case .unreadable: "This photo or video couldn't be opened. Please choose another item."
        case .tooLarge: "This video is too large to import. Choose a video smaller than 2 GB."
        case .insufficientSpace: "There isn't enough free space to keep this media locally."
        }
    }
}

/// Serial file work stays off the UI actor and never uses MapTalkMediaStorage,
/// the real archive, publish normalization cache, or an upload outbox.
private actor MapEditablePostMediaProcessor {
    static let shared = MapEditablePostMediaProcessor()

    func preparePrivate(_ imported: MapEditablePostImportedMedia, id: UUID,
                        directory: URL) async throws -> MapEditablePostRetainedPaths {
        var normalized: URL?
        var poster: URL?
        defer {
            remove([imported.url] + [poster].compactMap { $0 })
            // The normalizer transfers ownership of this newly-created file;
            // it is not an archive/cache source and has already been copied.
            if let normalized { try? FileManager.default.removeItem(at: normalized) }
        }
        if imported.isVideo {
            normalized = try await PublishVideoNormalizer.prepare(sourceURL: imported.url)
            try Task.checkCancellation()
            guard let normalized else { throw MapEditablePostMediaImportError.unreadable }
            poster = try? await makePoster(for: normalized)
            return try retain(id: id, url: poster ?? normalized, videoURL: normalized, directory: directory)
        }
        return try retain(id: id, url: imported.url, videoURL: nil, directory: directory)
    }

    func retain(id: UUID, url: URL, videoURL: URL?, directory: URL) throws -> MapEditablePostRetainedPaths {
        guard directory.lastPathComponent == "Media",
              directory.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent == "PrivateMapPostEditors"
        else { throw MapEditablePostMediaImportError.unreadable }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700,
                .protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        var created: [URL] = []
        func copy(_ source: URL, suffix: String = "") throws -> URL {
            try Task.checkCancellation()
            guard source.isFileURL, FileManager.default.fileExists(atPath: source.path) else {
                throw MapEditablePostMediaImportError.unreadable
            }
            let destination = directory.appendingPathComponent(id.uuidString + suffix)
                .appendingPathExtension(source.pathExtension.isEmpty ? "jpg" : source.pathExtension)
            if destination == source || FileManager.default.fileExists(atPath: destination.path) { return destination }
            let bytes = try source.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            let capacity = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
                .volumeAvailableCapacityForImportantUsage
            if let capacity, capacity < Int64(bytes) + 20 * 1_024 * 1_024 {
                throw MapEditablePostMediaImportError.insufficientSpace
            }
            // Copy to a temporary sibling first so a terminated import cannot
            // leave a partial file masquerading as an accepted durable asset.
            let staging = directory.appendingPathComponent(".\(UUID().uuidString).import")
            defer { try? FileManager.default.removeItem(at: staging) }
            try FileManager.default.copyItem(at: source, to: staging)
            try FileManager.default.setAttributes(
                [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: staging.path)
            try Task.checkCancellation()
            try FileManager.default.moveItem(at: staging, to: destination)
            created.append(destination)
            return destination
        }
        do {
            if let videoURL {
                let movie = try copy(videoURL)
                let poster = url == videoURL ? movie : try copy(url, suffix: "-poster")
                return .init(url: poster, videoURL: movie)
            }
            return .init(url: try copy(url), videoURL: nil)
        } catch {
            // The poster is the second file. A failure/cancellation must not
            // strand a movie or remove files already owned by another caller.
            for file in created { try? FileManager.default.removeItem(at: file) }
            throw error
        }
    }

    func preparePhoto(from source: URL) throws -> MapEditablePostImportedMedia {
        try Task.checkCancellation()
        guard source.isFileURL else { throw MapEditablePostMediaImportError.unreadable }
        // This pure normalizer downsamples/orients safely and strips metadata;
        // its returned bytes are written only into the preview's own directory.
        let photo = try PublishPhotoNormalizer.prepare(at: source)
        let url = try destination(extension: "jpg", requiredBytes: photo.jpegData.count)
        do {
            try Task.checkCancellation()
            try photo.jpegData.write(to: url, options: .atomic)
            try Task.checkCancellation()
            return .init(url: url, isVideo: false)
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    func copyMovie(from source: URL) throws -> MapEditablePostImportedMedia {
        try Task.checkCancellation()
        guard source.isFileURL else { throw MapEditablePostMediaImportError.unreadable }
        let bytes = try source.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard bytes > 0 else { throw MapEditablePostMediaImportError.unreadable }
        guard bytes <= PublishVideoNormalizer.maximumSourceBytes else {
            throw MapEditablePostMediaImportError.tooLarge
        }
        let fileExtension = source.pathExtension.isEmpty ? "mov" : source.pathExtension
        let url = try destination(extension: fileExtension, requiredBytes: bytes)
        do {
            // Original media stays in Photos. Only its picker-exported file is
            // copied; no transcode, playback, or upload is started here.
            try FileManager.default.copyItem(at: source, to: url)
            try Task.checkCancellation()
            return .init(url: url, isVideo: true)
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    func makePoster(for movieURL: URL) async throws -> URL {
        try Task.checkCancellation()
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: movieURL))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 960, height: 960)
        let frame = try await generator.image(at: .zero)
        try Task.checkCancellation()
        guard let data = UIImage(cgImage: frame.image).jpegData(compressionQuality: 0.86) else {
            throw MapEditablePostMediaImportError.unreadable
        }
        let url = try destination(extension: "jpg", requiredBytes: data.count)
        do {
            try data.write(to: url, options: .atomic)
            try Task.checkCancellation()
            return url
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    func remove(_ urls: [URL]) {
        guard let directory = try? self.directory().resolvingSymlinksInPath().standardizedFileURL else { return }
        for url in Set(urls) where url.isFileURL {
            let resolved = url.resolvingSymlinksInPath().standardizedFileURL
            guard resolved.deletingLastPathComponent() == directory else { continue }
            try? FileManager.default.removeItem(at: resolved)
        }
    }

    func removeUnacceptedPrivate(_ urls: [URL], id: UUID, in directory: URL) {
        guard directory.isFileURL, directory.lastPathComponent == "Media",
              directory.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent == "PrivateMapPostEditors"
        else { return }
        let root = directory.resolvingSymlinksInPath().standardizedFileURL
        for url in Set(urls) where url.isFileURL {
            let file = url.resolvingSymlinksInPath().standardizedFileURL
            let stem = file.deletingPathExtension().lastPathComponent
            guard file.deletingLastPathComponent() == root,
                  stem == id.uuidString || stem == id.uuidString + "-poster" else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }

    private func destination(extension fileExtension: String, requiredBytes: Int) throws -> URL {
        let directory = try self.directory()
        let capacity = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage
        // A small reserve leaves room for the poster and the local metadata save.
        if let capacity, capacity < Int64(requiredBytes) + 20 * 1_024 * 1_024 {
            throw MapEditablePostMediaImportError.insufficientSpace
        }
        return directory.appendingPathComponent(UUID().uuidString).appendingPathExtension(fileExtension)
    }

    private func directory() throws -> URL {
        guard var directory = MapEditablePostMediaPaths.currentDirectory else {
            throw CocoaError(.fileNoSuchFile)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
        return directory
    }
}
