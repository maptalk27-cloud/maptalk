import SwiftUI
import PhotosUI
import CoreTransferable
import ImageIO
import UniformTypeIdentifiers

struct UserProfileView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var viewModel: UserProfileViewModel
    @State private var isEditingProfile = false
    private let showsCloseButton: Bool
    private let showsSettingsButton: Bool

    @State private var explainingFriendPreview = false
    @State private var ownerHeaderOffscreen = false
    @State private var archiveHeaderHeight = ProfileArchiveLayout.tabHeight
    /// Supplied by the owner tab only. Other people's profiles keep their
    /// published-profile navigation and never construct a private archive.
    struct PersonalArchive {
        let isGuest: Bool
        let usesSimpleProfile: Bool
        let section: Binding<ProfileATrialKind>
        let counts: [ProfileATrialKind: Int]
        let toggleAudience: () -> Void
        let openMap: () -> Void
        let filterBar: ProfileATrialFilterBar?
        let archive: (ScrollViewProxy) -> PersonalProfileArchive
    }
    private var personalArchive: PersonalArchive? = nil

    init(viewModel: @autoclosure @escaping () -> UserProfileViewModel, personalArchive: PersonalArchive) {
        _viewModel = StateObject(wrappedValue: viewModel())
        self.personalArchive = personalArchive
        showsCloseButton = false
        showsSettingsButton = true
    }

    init(
        viewModel: @autoclosure @escaping () -> UserProfileViewModel,
        showsCloseButton: Bool = false,
        showsSettingsButton: Bool = false
    ) {
        _viewModel = StateObject(wrappedValue: viewModel())
        self.showsCloseButton = showsCloseButton
        self.showsSettingsButton = showsSettingsButton
    }

    var body: some View {
        profileChrome
            .task { await viewModel.refreshFromBackend(force: false) }
            .alert("Profile", isPresented: Binding(
                get: { viewModel.issue != nil },
                set: { if $0 == false { viewModel.issue = nil } }
            )) {
                Button("OK", role: .cancel) { viewModel.issue = nil }
            } message: {
                Text(viewModel.issue ?? "")
            }
            .sheet(isPresented: $isEditingProfile) {
                if viewModel.hasConnectedAccount {
                    ConnectedEditProfileSheet(user: viewModel.user) { handle, avatar in
                        try await viewModel.saveConnectedProfile(handle: handle, avatarData: avatar)
                    }
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
                } else {
                    EditProfileSheet(draft: viewModel.makeDraft()) { draft in
                        viewModel.saveProfile(draft)
                    }
                    .presentationDetents([.medium])
                }
            }
    }

    @ViewBuilder
    private var profileChrome: some View {
        if let personalArchive, !personalArchive.isGuest {
            ownerArchiveScroll(personalArchive)
                .toolbar(.hidden, for: .navigationBar)
        } else if showsCloseButton {
            profileContent
                .overlay(alignment: .topLeading) {
                    profileBackButton { dismiss() }
                }
                .toolbar(.hidden, for: .navigationBar)
        } else if showsSettingsButton {
            profileContent
                .overlay(alignment: .topTrailing) {
                    if personalArchive?.isGuest != true {
                        settingsButton
                            .padding(.top, 8)
                            .padding(.trailing, 20)
                    }
                }
                .overlay(alignment: .topLeading) {
                    if let personalArchive, personalArchive.isGuest {
                        profileBackButton(action: personalArchive.toggleAudience)
                            .accessibilityIdentifier("profile-b.audience")
                    }
                }
                .toolbar(.hidden, for: .navigationBar)
        } else {
            profileContent
                .navigationTitle(viewModel.navigationTitle)
                .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func profileBackButton(action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "chevron.left")
                .font(.system(size: 16, weight: .semibold)).foregroundStyle(.primary)
                .frame(width: 36, height: 36)
                .background(.thinMaterial, in: Circle())
                .overlay { Circle().stroke(Color(.separator).opacity(0.3), lineWidth: 1) }
        }
        .buttonStyle(.plain).accessibilityLabel("Back")
        .padding(.top,12).padding(.leading,24)
    }

    private var settingsButton: some View {
        NavigationLink {
            MySettingsView()
        } label: {
            profileToolIcon("gearshape")
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Settings")
        .accessibilityIdentifier("profile.settings")
    }

    private enum ArchiveAnchor { case start }

    private func ownerArchiveScroll(_ profile: PersonalArchive) -> some View {
        GeometryReader { viewport in
            ScrollViewReader { proxy in
                ScrollView(showsIndicators: !profile.usesSimpleProfile) {
                    LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Spacer()
                                settingsButton
                            }
                            .padding(.horizontal, 20)
                            if profile.usesSimpleProfile {
                                simpleProfileHeader(profile).padding(.horizontal, 24)
                            } else {
                                profileHeader.padding(.horizontal, 24)
                            }
                        }
                        .padding(.top, 8)
                        .padding(.bottom, profile.usesSimpleProfile ? 23 : 33)
                        .onScrollVisibilityChange(threshold: 0.01) { ownerHeaderOffscreen = !$0 }
                        // Anchor the natural start, not the floating position of a pinned header.
                        Color.clear.frame(height: 1).id(ArchiveAnchor.start).accessibilityHidden(true)
                        Section {
                            profile.archive(proxy)
                                .environment(\.profilePinnedArchiveHeight, archiveHeaderHeight)
                                .padding(.horizontal, 24)
                                .padding(.top, profile.usesSimpleProfile ? 12 : 0)
                                .padding(.bottom, profile.usesSimpleProfile ? 40 : 80)
                                .frame(minHeight: max(0, viewport.size.height - archiveHeaderHeight), alignment: .topLeading)
                        } header: {
                            VStack(spacing: 0) {
                                let beforeSwitch = {
                                    if ownerHeaderOffscreen { proxy.scrollTo(ArchiveAnchor.start, anchor: .top) }
                                }
                                if profile.usesSimpleProfile {
                                    simpleProfileTabs(profile, beforeSwitch: beforeSwitch)
                                } else {
                                    archiveTabs(profile, beforeSwitch: beforeSwitch)
                                    profile.filterBar
                                }
                            }
                            .padding(.horizontal, 24)
                            .frame(maxWidth: .infinity)
                            .background { Color(.systemBackground) }
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { archiveHeaderHeight = $0 }
                        }
                    }
                }
                .refreshable { await viewModel.refreshFromBackend() }
            }
        }
        .clipped()
        .coordinateSpace(name: ProfileArchiveLayout.viewport)
        // This is in front of the scroll view, not a background behind its rows.
        // Only the paint extends above the viewport; the system owns the status icons.
        .overlay(alignment: .top) {
            Color.clear.frame(height: 1)
                .background(.background, ignoresSafeAreaEdges: .top)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .background(Color(.systemBackground))
    }

    private func profileToolIcon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(.primary)
            .frame(width: 36, height: 36)
            .background(.thinMaterial, in: Circle())
            .overlay { Circle().stroke(Color(.separator).opacity(0.3), lineWidth: 1) }
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }

    private var usesArchiveLayout: Bool {
        personalArchive?.usesSimpleProfile == false
    }

    private var profileContent: some View {
        ScrollViewReader { proxy in profileScroll(proxy) }
    }

    private func profileScroll(_ proxy: ScrollViewProxy) -> some View {
        ScrollView(showsIndicators: false) {
            if let profile = personalArchive {
                VStack(alignment: .leading, spacing: 28) {
                    simpleProfileHeader(profile)
                    profile.archive(proxy)
                }
                .padding(.horizontal, 24)
                .padding(.top, 64)
                .padding(.bottom, 40)
            } else {
                VStack(alignment: .leading, spacing: 28) {
                    profileHeader
                    statsRow
                    actionRow
                    historySection
                }
                .padding(.horizontal, 24)
                .padding(.top, showsCloseButton || showsSettingsButton ? 64 : 24)
                .padding(.bottom, 40)
            }
        }
        .coordinateSpace(name: ProfileArchiveLayout.viewport)
        .refreshable { await viewModel.refreshFromBackend() }
        .background(Color(.systemBackground))
    }

    private func simpleProfileHeader(_ profile: PersonalArchive) -> some View {
        VStack(alignment: .leading, spacing: 28) {
            profileHeader
            publicStatsRow(.init(poi: profile.counts[.visit, default: 0], reels: profile.counts[.post, default: 0]))
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier(profile.isGuest ? "profile-b.friend-stats" : "profile-c.owner-stats")
            VStack(spacing: 10) {
                if profile.isGuest {
                    Button { explainingFriendPreview = true } label: {
                        ProfileActionLabel(title: "Message", systemImage: "message.fill", style: .quiet)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("profile-b.friend-message")
                    .alert("Friend view", isPresented: $explainingFriendPreview) {
                        Button("OK", role: .cancel) {}
                    } message: { Text("This is a preview of your own profile.") }
                }
                Button(action: profile.openMap) {
                    ProfileActionLabel(title: "View Map", systemImage: "map", style: .primary)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("profile-b.open-map")
            }
        }
    }

    private func simpleProfileTabs(_ profile: PersonalArchive, beforeSwitch: @escaping () -> Void) -> some View {
        let selection = profile.section
        return HStack(spacing: 0) {
            ForEach([ProfileATrialKind.post, .visit, .saved], id: \.self) { kind in
                let title: String = switch kind {
                case .post: "Posts"
                case .visit: "Visits"
                case .saved: "Saved"
                }
                let selected = selection.wrappedValue == kind
                Button {
                    guard !selected else { return }
                    beforeSwitch()
                    selection.wrappedValue = kind
                } label: {
                    HStack(spacing: 4) {
                        Text(title)
                            .font(.subheadline.weight(selected ? .medium : .regular))
                            .foregroundStyle(selected ? Color.primary : Color.secondary)
                        if kind != .post {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary.opacity(0.65))
                        }
                    }
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .overlay(alignment: .bottom) {
                        if selected {
                            Capsule().fill(.primary.opacity(0.72)).frame(width: 24, height: 1.5)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(title)
                .accessibilityValue(kind == .post ? "" : "Only you can see this list")
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("profile-c.tab." + kind.rawValue)
            }
            profile.filterBar
                .onChange(of: profile.filterBar?.state.facets) { _, _ in beforeSwitch() }
        }
    }

    private var profileHeader: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center, spacing: 16) {
                profileAvatar

                VStack(alignment: .leading, spacing: usesArchiveLayout ? 0 : 5) {
                    profileName
                    if let personalArchive, !personalArchive.usesSimpleProfile { archiveStats(personalArchive) }
                    else { headerCity }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if !viewModel.persona.bio.isEmpty {
                Text(viewModel.persona.bio)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private var headerCity: some View {
        if !viewModel.persona.baseCity.isEmpty {
            Text(viewModel.persona.baseCity)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    @ViewBuilder private var profileName: some View {
        let name = Text("@\(viewModel.user.handle)")
            .font(.title3.weight(.semibold))
            .foregroundStyle(.primary)
            .lineLimit(1)
        if usesArchiveLayout, viewModel.canEditProfile {
            HStack(spacing: 0) {
                name
                Button { isEditingProfile = true } label: {
                    Image(systemName: "pencil")
                        .font(.system(size: 15, weight: .regular))
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Edit profile")
                .accessibilityIdentifier("profile.edit")
            }
        } else { name }
    }

    @ViewBuilder private var profileAvatar: some View {
        let avatar = PlainProfileAvatar(user: viewModel.user, size: 78)
        if let personalArchive, !personalArchive.isGuest {
            Button(action: personalArchive.toggleAudience) { avatar.contentShape(Circle()) }
                .buttonStyle(.plain)
                .accessibilityLabel("View profile as a friend")
                .accessibilityIdentifier("profile-b.audience")
        } else { avatar }
    }

    private var statsRow: some View {
        publicStatsRow(viewModel.stats)
    }

    private func publicStatsRow(_ stats: UserProfileViewModel.ProfileStats) -> some View {
        return HStack(spacing: 0) {
            ProfileStatCell(value: stats.poi, title: "POI")
            ProfileStatDivider()
            ProfileStatCell(value: stats.reels, title: "Posts")
        }
        .padding(.vertical, 4)
    }

    private func archiveStats(_ profile: PersonalArchive) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { archiveStatLabels(profile) }
                .fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 3) { archiveStatLabels(profile) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("profile-b.owner-stats")
    }

    @ViewBuilder private func archiveStatLabels(_ profile: PersonalArchive) -> some View {
        archiveStat(profile.counts[.post], "Published")
        archiveStat(profile.counts[.visit], "Check-ins")
    }

    private func archiveStat(_ count: Int?, _ title: String) -> some View {
        HStack(spacing: 3) {
            Text(count?.formatted() ?? "—").foregroundStyle(.primary)
            Text(title).foregroundStyle(.secondary)
        }
        .font(.footnote)
        .accessibilityElement(children: .combine)
    }

    private func archiveTabs(_ profile: PersonalArchive, beforeSwitch: @escaping () -> Void) -> some View {
        HStack(spacing: 0) {
            ForEach([ProfileATrialKind.visit, .post, .saved], id: \.self) { kind in
                let label: String = switch kind {
                case .post: "Posts"
                case .visit: "Check-ins"
                case .saved: "Saved"
                }
                let selected = kind == profile.section.wrappedValue
                Button {
                    guard !selected else { return }
                    beforeSwitch()
                    profile.section.wrappedValue = kind
                } label: {
                    Group {
                        switch kind {
                        case .visit:
                            Image(systemName: "sparkles")
                        case .post:
                            Image(systemName: selected ? "square.grid.2x2.fill" : "square.grid.2x2")
                        case .saved:
                            Image(systemName: selected ? "bookmark.fill" : "bookmark")
                        }
                    }
                        .font(.system(size: 19, weight: .medium))
                        .frame(width: 24, height: 24)
                        .foregroundStyle(selected ? Color.primary : .secondary)
                        .frame(maxWidth: .infinity, minHeight: ProfileArchiveLayout.tabHeight)
                        .overlay(alignment: .bottom) {
                            if selected {
                                Capsule().fill(.primary)
                                    .frame(height: 2)
                                    .scaleEffect(x: 0.48, y: 1)
                                    .allowsHitTesting(false)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(label)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("profile-b.tab." + kind.rawValue)
            }
        }
    }

    @ViewBuilder private var managementActions: some View {
        if viewModel.canEditProfile {
            Button {
                isEditingProfile = true
            } label: {
                ProfileActionLabel(title: "Edit", systemImage: "square.and.pencil", style: .quiet)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("profile.edit")
        } else if let recipient = viewModel.messageRecipient, let store = viewModel.environment.backend {
            HStack(spacing: 12) {
                NavigationLink {
                    ChatThreadView(user: recipient)
                        .appEnvironment(viewModel.environment)
                } label: {
                    ProfileActionLabel(title: "Message", systemImage: "message.fill", style: .quiet)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("profile.message")
                FriendRelationshipAction(store: store, user: recipient, placement: .profile)
                    .id(recipient.id)
            }
        } else if !viewModel.hasConnectedAccount {
            friendActions()
        }
    }

    private func friendActions() -> some View {
        HStack(spacing: 12) {
            NavigationLink {
                ChatThreadView(user: viewModel.user)
            } label: {
                ProfileActionLabel(title: "Message", systemImage: "message.fill", style: .quiet)
            }
            .buttonStyle(.plain)
            if PreviewData.sampleFriends.contains(where: { $0.id == viewModel.user.id }) {
                ProfileActionLabel(title: "Friends", systemImage: "person.2", style: .quiet)
                    .accessibilityIdentifier("profile.friend-status")
            }
        }
    }

    private var actionRow: some View {
        VStack(spacing: 10) {
            managementActions
            NavigationLink {
                ProfileMapDestination(
                    environment: viewModel.environment,
                    context: viewModel.context,
                    initialStoryId: nil,
                    browsingMode: .allMemories
                )
            } label: {
                ProfileActionLabel(title: "View Map", systemImage: "map", style: viewModel.isCurrentUser ? .primary : .quiet)
            }
            .buttonStyle(.plain)
        }
    }

    private var historySection: some View {
        // Each publication keeps its own row; place grouping belongs to the map.
        let activities = viewModel.postActivities
        let lastActivityID = activities.last?.id

        return VStack(alignment: .leading, spacing: 10) {
            if activities.isEmpty {
                if viewModel.isRefreshing {
                    ProgressView()
                        .padding(.vertical, 12)
                } else if viewModel.hasLoadFailure {
                    Button("Couldn't load posts. Try again") {
                        Task { await viewModel.refreshFromBackend() }
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 12)
                } else {
                    Text("No posts yet. Explore the map.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 12)
                }
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(activities) { item in
                        VStack(spacing: 0) {
                            NavigationLink {
                                ProfileMapDestination(
                                    environment: viewModel.environment,
                                    context: viewModel.context,
                                    initialStoryId: item.id,
                                    browsingMode: .posts
                                )
                            } label: {
                                HistoryActivityRow(item: item)
                            }
                            .buttonStyle(.plain)
                            .backendPostActions(for: .reel(item.id), ownerID: viewModel.user.id)

                            if item.id != lastActivityID {
                                Rectangle()
                                    .fill(Color(.separator).opacity(0.35))
                                    .frame(height: 1)
                                    .padding(.leading, ProfileHistoryLayout.textInset)
                            }
                        }
                    }
                }
            }
        }
    }

}

struct PlainProfileAvatar: View {
    let user: User
    let size: CGFloat

    var body: some View {
        ZStack {
            if let url = user.avatarURL {
                MapImage(url: url, thumbnailSize: CGSize(width: size, height: size)) { phase in
                    switch phase {
                    case let .success(image):
                        image.resizable().scaledToFill()
                    case .empty:
                        ProgressView()
                    default:
                        placeholder
                    }
                }
            } else {
                placeholder
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay {
            Circle()
                .stroke(Color(.separator).opacity(0.45), lineWidth: 1)
        }
    }

    private var placeholder: some View {
        Text(String(user.handle.prefix(2)).uppercased())
            .font(.title3.weight(.semibold))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(.secondarySystemBackground))
    }
}

private struct ProfileStatCell: View {
    let value: Int?
    let title: String

    var body: some View {
        VStack(spacing: 4) {
            Text(value?.formatted() ?? "—")
                .font(.headline.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)

            Text(title)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.72)
        }
        .frame(maxWidth: .infinity)
    }
}

private struct ProfileStatDivider: View {
    var body: some View {
        Rectangle()
            .fill(Color(.separator).opacity(0.35))
            .frame(width: 1, height: 26)
    }
}

struct ProfileActionLabel: View {
    enum Style {
        case primary
        case quiet
    }

    let title: String
    let systemImage: String
    let style: Style

    var body: some View {
        Label(title, systemImage: systemImage)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(style == .primary ? Color.white : Color.primary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(background, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(style == .primary ? Color.clear : Color(.separator).opacity(0.45), lineWidth: 1)
            }
    }

    private var background: Color {
        switch style {
        case .primary:
            return Color.black
        case .quiet:
            return Color(.secondarySystemBackground)
        }
    }
}

private enum ProfileHistoryLayout {
    static let coverSide: CGFloat = 92
    static let spacing: CGFloat = 12
    static let textInset = coverSide + spacing
}

struct HistoryActivityRow: View {
    let item: UserProfileViewModel.HistoryActivity
    private let showsCover: Bool
    private let reservesSubtitle: Bool

    init(item: UserProfileViewModel.HistoryActivity) {
        self.item = item
        showsCover = true
        reservesSubtitle = true
    }

    #if DEBUG && targetEnvironment(simulator)
    init(item: UserProfileViewModel.HistoryActivity, showsCover: Bool) {
        self.item = item
        self.showsCover = showsCover
        reservesSubtitle = false
    }
    #endif

    var body: some View {
        HStack(spacing: ProfileHistoryLayout.spacing) {
            if showsCover { RecentPreview(preview: item.preview) }

            VStack(alignment: .leading, spacing: 4) {
                Text(item.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)

                if reservesSubtitle || !item.subtitle.isEmpty {
                    Text(item.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Text(item.timestamp.formatted(.relative(presentation: .named)))
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.tertiary)
            }

            Spacer(minLength: 6)
        }
        .padding(.vertical, 12)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

private struct RecentPreview: View {
    let preview: UserProfileViewModel.HistoryActivity.Preview

    var body: some View {
        ZStack {
            switch preview {
            case let .post(attachments):
                PostMediaCover(attachments: attachments, side: ProfileHistoryLayout.coverSide)
            case let .image(url):
                MapImage(url: url, thumbnailSize: CGSize(width: ProfileHistoryLayout.coverSide,
                                                        height: ProfileHistoryLayout.coverSide)) { phase in
                    switch phase {
                    case let .success(image):
                        image.resizable().scaledToFill()
                    case .empty:
                        ProgressView()
                    default:
                        fallbackIcon("photo.fill")
                    }
                }
            case let .video(poster):
                if let poster {
                    MapImage(url: poster, thumbnailSize: CGSize(width: ProfileHistoryLayout.coverSide,
                                                               height: ProfileHistoryLayout.coverSide)) { phase in
                        switch phase {
                        case let .success(image):
                            image.resizable().scaledToFill()
                        case .empty:
                            ProgressView()
                        default:
                            fallbackIcon("play.fill")
                        }
                    }
                } else {
                    fallbackIcon("play.fill")
                }

                Image(systemName: "play.fill")
                    .font(.caption.weight(.heavy))
                    .foregroundStyle(.white)
                    .padding(7)
                    .background(Color.black.opacity(0.52), in: Circle())
            case let .category(category):
                ZStack {
                    LinearGradient(
                        colors: category.markerGradientColors,
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    Image(systemName: category.symbolName)
                        .font(.title3.weight(.bold))
                        .foregroundStyle(.white)
                }
            }
        }
        .frame(width: ProfileHistoryLayout.coverSide, height: ProfileHistoryLayout.coverSide)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(Color(.separator).opacity(0.35), lineWidth: 1)
        }
    }

    private func fallbackIcon(_ systemName: String) -> some View {
        ZStack {
            Color(.secondarySystemBackground)
            Image(systemName: systemName)
                .font(.headline.weight(.semibold))
                .foregroundStyle(.secondary)
        }
    }
}

/// Connected accounts only edit the two fields supported by the server.
struct ConnectedEditProfileSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var handle: String
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var avatarDraft = ProfileAvatarDraft()
    @State private var isImporting = false
    @State private var isSaving = false
    @State private var issue: String?
    @State private var importGeneration = UUID()
    @State private var saveTask: Task<Void, Never>?
    private let originalUser: User
    private let onSave: @MainActor (String, Data?) async throws -> Void

    init(user: User, onSave: @escaping @MainActor (String, Data?) async throws -> Void) {
        originalUser = user
        _handle = State(initialValue: user.handle)
        self.onSave = onSave
    }

    private var cleanHandle: String {
        handle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private var canSave: Bool {
        !isSaving && !isImporting && avatarDraft.source == nil
            && cleanHandle.range(of: "^[a-z0-9_]{3,32}$", options: .regularExpression) != nil
            && (cleanHandle != originalUser.handle || avatarDraft.photo != nil)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button("Cancel") { dismiss() }
                    .frame(width: 64, alignment: .leading)
                    .disabled(isSaving)
                    .accessibilityIdentifier("profile.edit.cancel")
                Spacer()
                Text("Edit Profile").font(.headline)
                Spacer()
                Button {
                    saveTask = Task { await save() }
                } label: {
                    Group {
                        if isSaving { ProgressView().tint(.black) }
                        else { Text("Save").fontWeight(.semibold) }
                    }
                    .frame(width: 64, alignment: .trailing)
                }
                .disabled(!canSave)
                .accessibilityIdentifier("profile.edit.save")
            }
            .font(.subheadline)
            .frame(height: 52)
            .padding(.horizontal, 24)
            .padding(.top, 12)

            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    PhotosPicker(selection: $selectedPhoto, matching: .images,
                        preferredItemEncoding: .compatible) {
                        VStack(spacing: 10) {
                            ZStack {
                                if let photo = avatarDraft.photo {
                                    Image(uiImage: UIImage(cgImage: photo.preview.image))
                                        .resizable().scaledToFill()
                                        .frame(width: 88, height: 88)
                                        .clipShape(Circle())
                                } else {
                                    PlainProfileAvatar(user: originalUser, size: 88)
                                }
                                if isImporting {
                                    Circle().fill(.black.opacity(0.25))
                                    ProgressView().tint(.white)
                                }
                            }
                            .frame(width: 88, height: 88)
                            Text(isImporting ? "Preparing photo…" : "Change photo")
                                .font(.subheadline.weight(.medium))
                        }
                        .frame(maxWidth: .infinity)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(isSaving || isImporting)
                    .accessibilityIdentifier("profile.edit.photo")

                    VStack(alignment: .leading, spacing: 10) {
                        Text("Username").font(.subheadline.weight(.semibold))
                        HStack(spacing: 6) {
                            Text("@").foregroundStyle(.secondary)
                            TextField("Username", text: $handle)
                                .textContentType(.username)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .submitLabel(.done)
                                .disabled(isSaving)
                                .accessibilityIdentifier("profile.edit.username")
                        }
                        .padding(14)
                        .background(Color(.secondarySystemBackground),
                            in: RoundedRectangle(cornerRadius: 12))
                        Text("3–32 letters, numbers or underscores.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }

                    if let issue {
                        Text(issue)
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("profile.edit.error")
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 14)
                .padding(.bottom, 28)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .background(Color(.systemBackground))
        .tint(.primary)
        .interactiveDismissDisabled(isSaving)
        .task(id: selectedPhoto) { await importPhoto() }
        .fullScreenCover(item: $avatarDraft.source) { source in
            ProfileAvatarCropView(source: source, onCancel: {
                avatarDraft.cancelCrop()
            }, onConfirm: { photo in
                avatarDraft.confirm(photo)
            })
        }
        .onDisappear { saveTask?.cancel() }
    }

    private func importPhoto() async {
        guard let selectedPhoto else { return }
        let generation = UUID()
        importGeneration = generation
        isImporting = true
        issue = nil
        defer {
            if importGeneration == generation {
                isImporting = false
                self.selectedPhoto = nil
            }
        }
        do {
            guard let imported = try await selectedPhoto.loadTransferable(type: ImportedProfilePhoto.self) else {
                throw ProfilePhotoImportError.unreadable
            }
            try Task.checkCancellation()
            guard importGeneration == generation else { return }
            avatarDraft.begin(imported.source)
        } catch is CancellationError { }
        catch {
            guard !Task.isCancelled, importGeneration == generation else { return }
            issue = error.localizedDescription
        }
    }

    private func save() async {
        guard canSave else { return }
        isSaving = true
        issue = nil
        defer { isSaving = false }
        do {
            try await submitProfile(handle: cleanHandle, avatarData: avatarDraft.photo?.jpegData)
            try Task.checkCancellation()
            dismiss()
        } catch is CancellationError { }
        catch { issue = error.localizedDescription }
    }

    // Keep the callback's actor isolation explicit across its stored-function
    // boundary. Tests exercise this same path as the Save button.
    @MainActor
    func submitProfile(handle: String, avatarData: Data?) async throws {
        try await onSave(handle, avatarData)
    }
}

nonisolated private enum ProfilePhotoImportError: LocalizedError {
    case unreadable
    case tooLarge

    var errorDescription: String? {
        switch self {
        case .unreadable: return "This photo couldn't be opened. Please choose another photo."
        case .tooLarge: return "This photo is too large. Please choose a smaller photo."
        }
    }
}

nonisolated private struct ImportedProfilePhoto: Transferable, Sendable {
    let source: ProfileAvatarCropSource

    static var transferRepresentation: some TransferRepresentation {
        // Import a file rather than loading an unbounded original into main-thread memory.
        // The picker-owned URL stays valid until this awaited import has finished.
        FileRepresentation(importedContentType: .image) { received in
            let source = try await ProfileAvatarProcessor.shared.prepareSource(at: received.file)
            return ImportedProfilePhoto(source: source)
        }
    }
}

private struct EditProfileSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: UserProfileViewModel.ProfileDraft
    let onSave: (UserProfileViewModel.ProfileDraft) -> Void

    init(
        draft: UserProfileViewModel.ProfileDraft,
        onSave: @escaping (UserProfileViewModel.ProfileDraft) -> Void
    ) {
        _draft = State(initialValue: draft)
        self.onSave = onSave
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Identity") {
                    TextField("Handle", text: $draft.handle)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    TextField("Base city", text: $draft.baseCity)
                }

                Section("Profile") {
                    TextField("Bio", text: $draft.bio, axis: .vertical)
                        .lineLimit(3...5)
                }
            }
            .navigationTitle("Edit Profile")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        onSave(draft)
                        dismiss()
                    }
                }
            }
        }
    }
}

private struct ProfileMapDestination: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var viewModel: MapTalkViewModel
    private let initialStoryId: UUID?
    private let browsingMode: ProfileMapBrowsingMode

    init(
        environment: AppEnvironment,
        context: UserMapViewModel.Context,
        initialStoryId: UUID?,
        browsingMode: ProfileMapBrowsingMode
    ) {
        self.initialStoryId = initialStoryId
        self.browsingMode = browsingMode
        _viewModel = StateObject(
            wrappedValue: MapTalkViewModel(
                environment: environment,
                scope: .user(context.isCurrentUser ? environment.currentUser : context.user)
            )
        )
    }

    var body: some View {
        MapTalkView(viewModel: viewModel, initialStoryId: initialStoryId,
                    profileBrowsingMode: browsingMode)
            .overlay(alignment: .topLeading) {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.primary)
                        .frame(width: 36, height: 36)
                        .background(.thinMaterial, in: Circle())
                        .overlay {
                            Circle()
                                .stroke(Color(.separator).opacity(0.3), lineWidth: 1)
                        }
                }
                .buttonStyle(.plain)
                .padding(.top, 12)
                .padding(.leading, 18)
            }
            .navigationBarBackButtonHidden(true)
            .toolbar(.hidden, for: .navigationBar)
            .toolbar(.hidden, for: .tabBar)
    }
}
