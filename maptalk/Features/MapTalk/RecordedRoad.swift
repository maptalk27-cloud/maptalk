import AVFoundation
import Combine
import CoreLocation
import Observation
import SwiftUI

struct RecordedRoad: Identifiable {
    let id: UUID
    let ownerID: UUID
    let title: String
    let createdAt: Date
    let coordinates: [CLLocationCoordinate2D]
    let videoURL: URL?
}

/// Maps the signed-in account's authorized records to a selectable map layer.
@MainActor @Observable
final class RecordedRoadStore {
    private(set) var records: [RecordedRoad] = []
    private(set) var mapPlaybackID: UUID?
    private(set) var mapPlaybackRevision = 0
    private(set) var storyRoadID: UUID?
    private(set) var focusRequest = 0
    private var focusedID: UUID?
    @ObservationIgnored private var subscription: AnyCancellable?
    #if DEBUG && targetEnvironment(simulator)
    private let ownerID: UUID
    private let recordingsDirectory: URL

    static let seedID = UUID(uuidString: "86AC2E66-562B-4E11-8B49-000000000001")!
    static let isPreviewEnabled = ProcessInfo.processInfo.arguments.contains("--road-memory-demo")
    static var demoDirectory: URL {
        URL.cachesDirectory.appending(path: "MapFlickRoadDemo", directoryHint: .isDirectory)
    }
    static var sampleVideoURL: URL? {
        let scenery = demoDirectory.appending(path: "road-demo.mp4")
        if FileManager.default.fileExists(atPath: scenery.path) { return scenery }
        let name = "istockphoto-1467181036-640_adpp_is"
        return Bundle.main.url(forResource: name, withExtension: "mp4")
            ?? Bundle.main.url(forResource: name, withExtension: "mp4", subdirectory: "Mock")
    }

    #endif
    init(ownerID: UUID, backend: BackendStore?) {
        #if DEBUG && targetEnvironment(simulator)
        self.ownerID = ownerID
        recordingsDirectory = ProcessInfo.processInfo.arguments.contains("--road-memory-uitest")
            ? FileManager.default.temporaryDirectory.appending(path: "RoadTest-" + UUID().uuidString)
            : Self.demoDirectory
        #endif
        if let backend {
            subscription = backend.roadRecords.sink { [weak self] memories in
                guard let self else { return }
                let records = memories.compactMap(Self.mapRecord)
                self.records = records
                if self.mapPlaybackID != nil { self.mapPlaybackRevision &+= 1 }
                if let id = self.storyRoadID, !records.contains(where: { $0.id == id }) { self.storyRoadID = nil }
            }
            return
        }
        #if DEBUG && targetEnvironment(simulator)
        guard Self.isPreviewEnabled else { return }
        if let movie = Self.sampleVideoURL, let friend = PreviewData.sampleFriends.first {
            records.append(.init(id: Self.seedID, ownerID: friend.id, title: "Waterfront drive",
                createdAt: Date.now.addingTimeInterval(-5 * 60), coordinates: Self.track(friend: true), videoURL: movie))
        }
        // The private mock clips survive reopening the demo, but never leave this simulator.
        let files = (try? FileManager.default.contentsOfDirectory(at: recordingsDirectory,
            includingPropertiesForKeys: [.creationDateKey], options: [.skipsHiddenFiles])) ?? []
        for file in files where ["mov", "mp4", "m4v"].contains(file.pathExtension.lowercased()) {
            guard let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent) else { continue }
            records.append(ownRoad(id: id, movie: file, date: (try? file.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .now))
        }
        records.sort { $0.createdAt > $1.createdAt }
        focusedID = records.first?.id
        if ProcessInfo.processInfo.arguments.contains("--preview-selected-road"), road(id: Self.seedID) != nil {
            focusedID = Self.seedID
            mapPlaybackID = Self.seedID
        }
        if focusedID != nil { focusRequest = 1 }
        #endif
    }

    static func mapRecord(_ record: BackendMemory) -> RecordedRoad? {
        guard record.kind == "road", let trace = record.roadTrace, (2...128).contains(trace.count),
              record.media.count == 1, record.media[0].mimeType.hasPrefix("video/") else { return nil }
        let coordinates = trace.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
        guard coordinates.allSatisfy(CLLocationCoordinate2DIsValid) else { return nil }
        return .init(id: record.id, ownerID: record.ownerId,
                     title: record.caption.isEmpty ? "Recorded stretch" : record.caption,
                     createdAt: record.activityDate, coordinates: coordinates, videoURL: nil)
    }

    func road(id: UUID) -> RecordedRoad? { records.first { $0.id == id } }
    var activeRoadID: UUID? { storyRoadID }
    var focusedRoad: RecordedRoad? { focusedID.flatMap { road(id: $0) } }
    func focusSaved(_ id: UUID) {
        guard road(id: id) != nil else { return }
        clearMapSelection()
        focusedID = id; focusRequest += 1
    }

    #if DEBUG && targetEnvironment(simulator)
    private static func track(friend: Bool) -> [CLLocationCoordinate2D] {
        // Two short, sampled demo traces, not inferred real-world GPS or a route between POIs.
        let pairs = friend
            ? [(47.61387,-122.35303),(47.61395,-122.35317),(47.61402,-122.35332),(47.61408,-122.35352),
               (47.61412,-122.35375),(47.61416,-122.35391),(47.61423,-122.35402),(47.61434,-122.35412),
               (47.61446,-122.35419),(47.61457,-122.35427),(47.61467,-122.35441)]
            : [(47.60977,-122.34449),(47.60987,-122.34460),(47.60998,-122.34473),(47.61009,-122.34487),
               (47.61020,-122.34502),(47.61030,-122.34518),(47.61037,-122.34535),(47.61043,-122.34554),
               (47.61048,-122.34574),(47.61055,-122.34591),(47.61065,-122.34606)]
        return pairs.map { .init(latitude: $0.0, longitude: $0.1) }
    }

    private func ownRoad(id: UUID, movie: URL, date: Date) -> RecordedRoad {
        .init(id: id, ownerID: ownerID, title: "Recorded stretch", createdAt: date,
              coordinates: Self.track(friend: false), videoURL: movie)
    }

    @discardableResult func addCapturedVideo(_ url: URL) throws -> UUID {
        let id = UUID()
        let ext = url.pathExtension.isEmpty ? "mov" : url.pathExtension
        let movie = recordingsDirectory.appending(path: id.uuidString).appendingPathExtension(ext)
        try FileManager.default.createDirectory(at: recordingsDirectory, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: url, to: movie)
        records.insert(ownRoad(id: id, movie: movie, date: .now), at: 0)
        mapPlaybackID = nil; storyRoadID = nil
        focusedID = id; focusRequest += 1
        return id
    }
    #endif

    func play(_ id: UUID) {
        guard road(id: id) != nil else { return }
        mapPlaybackID = id
        focusedID = id; focusRequest += 1
    }
    func clearMapSelection() {
        mapPlaybackID = nil
    }
    func setStoryRoad(_ id: UUID?) {
        guard storyRoadID != id else { return }
        storyRoadID = id
    }
}

/// Only the selected video owns playback. The map highlights the entire road
/// independently and never redraws in response to the video clock.
struct RecordedRoadVideo: View {
    let road: RecordedRoad
    let isActive: Bool
    var onMediaTap: (() -> Void)? = nil
    @Environment(\.appEnv) private var environment
    @State private var resolved: (id: UUID, url: URL)?
    @State private var failed = false
    @State private var attempt = 0
    @Environment(\.scenePhase) private var phase
    @Environment(\.friendStoryPlaybackEnabled) private var parentPlaying
    @Environment(\.friendStoryOnMediaReady) private var onReady
    private var playsHere: Bool { isActive && phase == .active && parentPlaying }
    var body: some View {
        Color.black.overlay {
            if playsHere {
                if let url = road.videoURL ?? (resolved?.id == road.id ? resolved?.url : nil) {
                    RoadMovieSurface(road: road, url: url, onReady: onReady).id(road.id)
                        .overlay {
                            if let onMediaTap {
                                Button(action: onMediaTap) { Color.clear.contentShape(Rectangle()) }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("Expand check-in card")
                            }
                        }
                } else if failed {
                    Button("Retry video") { failed = false; attempt += 1 }.foregroundStyle(.white)
                } else {
                    ProgressView().tint(.white)
                }
            }
        }
        .onChange(of: playsHere) { _, visible in if !visible { resolved = nil } }
        .onDisappear { resolved = nil }
        .task(id: "\(road.id):\(playsHere):\(attempt)") {
            guard playsHere, road.videoURL == nil, let backend = environment.backend else { return }
            failed = false
            do {
                let url = try await backend.roadVideoURL(for: road.id)
                try Task.checkCancellation()
                resolved = (road.id, url)
            } catch { if !Task.isCancelled { failed = true } }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("road-memory.video." + road.id.uuidString)
        .modifier(RecordedRoadOwnerMenu(id: road.id, store: environment.recordedRoads))
    }
}

private struct RoadMovieSurface: UIViewRepresentable {
    let road: RecordedRoad
    let url: URL
    let onReady: (() -> Void)?
    typealias VideoView = ExperienceDetailView.LoopingVideoPlayerView.PlayerContainerView
    final class Coordinator { var token: Any?; var player: AVPlayer? }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> VideoView {
        let view = VideoView()
        view.isAccessibilityElement = true
        view.accessibilityIdentifier = "road-memory.playing." + road.id.uuidString
        view.accessibilityLabel = "Recorded road video"
        view.onReady = onReady
        view.configure(with: url, muted: false, videoGravity: .resizeAspectFill)
        // UI tests check that actual frames advance. Normal playback installs
        // no time observer; nothing consumes playback progress on the map.
        if ProcessInfo.processInfo.arguments.contains("--road-memory-uitest"),
           let player = (view.layer as? AVPlayerLayer)?.player {
            context.coordinator.player = player
            context.coordinator.token = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 3),
                queue: .main) { [weak player, weak view] time in
                    MainActor.assumeIsolated {
                        guard let duration = player?.currentItem?.duration.seconds, duration.isFinite,
                              duration > 0, time.seconds.isFinite else { return }
                        let fraction = min(1, max(0, time.seconds / duration))
                        view?.accessibilityValue = "\(Int((fraction * 100).rounded()))%"
                    }
                }
        }
        view.setPlaying(true)
        return view
    }
    func updateUIView(_ view: VideoView, context: Context) { view.onReady = onReady }
    static func dismantleUIView(_ view: VideoView, coordinator: Coordinator) {
        if let token = coordinator.token { coordinator.player?.removeTimeObserver(token) }
        coordinator.token = nil; coordinator.player = nil
        view.cleanup()
    }
}

private struct RecordedRoadOwnerMenu: ViewModifier {
    let id: UUID
    let store: RecordedRoadStore
    @Environment(\.appEnv) private var environment
    private enum Action { case withdraw, delete }
    @State private var pendingAction: Action?
    @State private var targetID: UUID?
    @State private var busy = false
    @State private var errorText: String?

    func body(content: Content) -> some View {
        if store.mapPlaybackID == id, let record = confirmedOwnRoad(id) {
            content.contextMenu {
                if record.visibility == "public" {
                    Button("Make private", systemImage: "lock") { request(.withdraw, for: id) }
                        .disabled(busy)
                }
                Button("Delete recording", systemImage: "trash", role: .destructive) { request(.delete, for: id) }
                    .disabled(busy)
            }
            .confirmationDialog(pendingAction == .delete ? "Delete this recording?" : "Make this recording private?",
                isPresented: Binding(get: { pendingAction != nil && targetID == id }, set: { if !$0 { pendingAction = nil } }),
                titleVisibility: .visible, presenting: pendingAction) { action in
                if action == .delete {
                    Button("Delete recording", role: .destructive) { perform(.delete, id: id) }
                } else {
                    Button("Make private") { perform(.withdraw, id: id) }
                }
                Button("Cancel", role: .cancel) {}
            } message: { action in
                Text(action == .delete ? "This removes the video and its road from your map."
                                       : "Only you will be able to see the video and its road.")
            }
            .alert("Couldn't update this recording", isPresented: Binding(get: { errorText != nil },
                set: { if !$0 { errorText = nil } })) {
                Button("OK") { errorText = nil }
            } message: { Text(errorText ?? "") }
        } else { content }
    }

    /// No menu for other people's clips, simulator samples, or uncertain outbox
    /// records. Check the live signed-in account again when confirming an action.
    private func confirmedOwnRoad(_ id: UUID) -> BackendMemory? {
        guard let backend = environment.backend, backend.isActive, backend.user.id == environment.currentUser.id else { return nil }
        return backend.roadRecords.value.first {
            $0.id == id && $0.kind == "road" && $0.ownerId == backend.user.id && $0.moderationStatus != "local_pending"
        }
    }

    private func request(_ action: Action, for id: UUID) {
        guard !busy, store.mapPlaybackID == id, confirmedOwnRoad(id) != nil else { return }
        targetID = id
        pendingAction = action
    }

    private func perform(_ action: Action, id: UUID) {
        guard !busy, targetID == id, store.mapPlaybackID == id, let record = confirmedOwnRoad(id),
              let backend = environment.backend else { return }
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                switch action {
                case .delete: try await backend.deletePost(memoryID: record.id)
                case .withdraw:
                    guard record.visibility == "public" else { return }
                    try await backend.makePrivate(memoryID: record.id)
                }
            } catch {
                if backend.isActive, store.mapPlaybackID == id { errorText = error.localizedDescription }
            }
        }
    }
}
