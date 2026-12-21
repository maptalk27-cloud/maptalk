import SwiftUI
import Combine
import CoreLocation
import UIKit

struct AppRouter: View {
    private enum Tab: Hashable { case map, chats, profile }

    @Environment(\.appEnv) private var environment
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.displayScale) private var displayScale
    @Environment(\.mapFlickChatRequest) private var pendingChat
    @Environment(\.consumeMapFlickChatRequest) private var consumeChat
    @State private var linkedPeer: User?
    @State private var linkedFriend: User?
    @State private var chatLinkIssue: String?
#if DEBUG && targetEnvironment(simulator)
    @State private var selectedTab: Tab = (ProcessInfo.processInfo.arguments.contains("--profile-b-trial") || MyMapLayoutComparisonPreview.isRequested) ? .profile : .map
#else
    @State private var selectedTab: Tab = .map
#endif
    @AppStorage("maptalk.map-layer") private var mapLayer: MapTalkMapLayer = .standard
    @State private var tabAvatarURL: URL?
    @State private var tabAvatar: UIImage?

    private var usesSatelliteChrome: Bool {
        selectedTab == .map && mapLayer == .satellite
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            MapTalkView(viewModel: .init(environment: environment), isTabActive: selectedTab == .map)
                .environment(\.chatSurfaceActive, selectedTab == .map)
                // Adapt only the native bar, not the map's cards or publishers.
                .toolbarColorScheme(usesSatelliteChrome ? .dark : nil, for: .tabBar)
                .toolbarBackgroundVisibility(usesSatelliteChrome ? .visible : .automatic, for: .tabBar)
                .tabItem { Label(AppBrand.name, systemImage: "map") }
                .tag(Tab.map)

            FriendsView(viewModel: .init(environment: environment), isTabActive: selectedTab == .chats,
                        linkedPeer: $linkedPeer)
                .tabItem { Label("Chats", systemImage: "message") }
                .tag(Tab.chats)

            personalTab
                .environment(\.chatSurfaceActive, selectedTab == .profile)
                .tabItem {
                    Label {
                        Text("Me")
                    } icon: {
                        profileTabIcon.renderingMode(.original)
                    }
                    .labelStyle(.iconOnly)
                    .accessibilityLabel("Me")
                }
                .tag(Tab.profile)
        }
        .tint(usesSatelliteChrome ? .white : Color(uiColor: .label))
        .modifier(MapDaylight(enabled: selectedTab == .map))
        .task(id: scenePhase, priority: .utility) {
            guard scenePhase == .active, let backend = environment.backend else { return }
            let snapshots = environment.myMapArchive.privateSnapshots
                .combineLatest(backend.$savedPlaces)
                .debounce(for: .seconds(1), scheduler: RunLoop.main)
                .buffer(size: 1, prefetch: .keepFull, whenFull: .dropOldest)
            for await (archive, saved) in snapshots.values {
                guard !Task.isCancelled, backend.isActive else { return }
                let points = archive.pois.map(\.poi.coordinate) + archive.reels.map(\.center)
                await CityResolver.shared.fill(points + saved.map {
                    .init(latitude: $0.place.coordinate.latitude, longitude: $0.place.coordinate.longitude)
                })
            }
        }
        .task(id: pendingChat?.id) {
            guard let request = pendingChat else { return }
            defer { consumeChat(request.id) }
            guard let store = environment.backend, store.isActive else { return }
            MapFlickChatLink.logResolution()
            chatLinkIssue = nil
            do {
                if request.destination == .friendCard {
                    guard try await store.mutualFriendsAvailable() else {
                        if !Task.isCancelled { chatLinkIssue = "Friend cards aren’t available right now." }
                        return
                    }
                    if request.peerID == store.user.id {
                        if !Task.isCancelled { chatLinkIssue = "This is your own friend card." }
                        return
                    }
                }
                let peer = try await store.resolveChatContact(request.peerID)
                try Task.checkCancellation()
                guard store.isActive, peer.id == request.peerID, store.canMessage(peer.id) else { return }
                selectedTab = .chats
                switch request.destination {
                case .chat:
                    linkedFriend = nil
                    linkedPeer = peer
                case .friendCard:
                    // Deliberately only present; no request or message is sent.
                    linkedPeer = nil
                    linkedFriend = peer
                }
                MapFlickChatLink.logOpened()
            } catch {
                guard !Task.isCancelled, store.isActive else { return }
                chatLinkIssue = error is URLError
                    ? "Couldn't connect. Open the link again when you're online."
                    : (request.destination == .friendCard ? "This friend card isn’t available." : "This chat isn't available.")
            }
        }
        .sheet(item: $linkedFriend) { peer in
            if let store = environment.backend {
                FriendContactCard(store: store, user: peer)
                    .id(peer.id)
            }
        }
        .alert("MapFlick", isPresented: Binding(get: { chatLinkIssue != nil },
                                                set: { if !$0 { chatLinkIssue = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(chatLinkIssue ?? "") }
        .onReceive(environment.backend?.$user.eraseToAnyPublisher()
            ?? Just(environment.currentUser).eraseToAnyPublisher()) { user in
            guard tabAvatarURL != user.avatarURL else { return }
            tabAvatar = nil
            tabAvatarURL = user.avatarURL
        }
        .task(id: tabAvatarURL) {
            guard environment.backend != nil, let url = tabAvatarURL, url.isFileURL else { return }
            do {
                let decoded = try await LocalMapImageLoader.shared.image(at: url,
                    thumbnailSize: CGSize(width: 30, height: 30), displayScale: displayScale)
                try Task.checkCancellation()
                guard tabAvatarURL == url else { return }
                tabAvatar = ProfileTabAvatar.image(from: UIImage(cgImage: decoded.image))
            } catch is CancellationError { }
            catch {
                guard !Task.isCancelled, tabAvatarURL == url else { return }
                tabAvatar = nil
            }
        }
    }

    private var personalTab: some View {
        PersonalProfileView(viewModel: .init(environment: environment, context: .me))
    }

    // TabView reads icon metadata rather than rendering an ordinary view. Keep
    // a concrete Image here so conditional wrappers cannot hide its color mode.
    private var profileTabIcon: Image {
        if environment.backend == nil { return Image("MeTabAvatar") }
        if let tabAvatar { return Image(uiImage: tabAvatar) }
        return Image(systemName: "person.circle")
    }
}

enum ProfileTabAvatar {
    static func image(from source: UIImage) -> UIImage {
        let size = CGSize(width: 30, height: 30)
        let image = UIGraphicsImageRenderer(size: size).image { _ in
            let bounds = CGRect(origin: .zero, size: size)
            UIBezierPath(ovalIn: bounds).addClip()
            let scale = max(size.width / source.size.width, size.height / source.size.height)
            let drawnSize = CGSize(width: source.size.width * scale, height: source.size.height * scale)
            source.draw(in: CGRect(x: (size.width - drawnSize.width) / 2,
                y: (size.height - drawnSize.height) / 2, width: drawnSize.width, height: drawnSize.height))
        }
        // UITabBar must keep the photo's colors, not tint its opaque circle like a symbol.
        // Set this on UIImage as well as SwiftUI.Image for both tab selection states.
        return image.withRenderingMode(.alwaysOriginal)
    }
}
