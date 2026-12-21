import SwiftUI
import PhotosUI
import CoreTransferable
import ImageIO
import UniformTypeIdentifiers

struct UserProfileView: View {
    @ObservedObject var viewModel: UserMapViewModel
    let personalArchive: PersonalArchive
    @State private var explainingFriendPreview = false
    @State private var summaryHeight: CGFloat = 0
    @State private var archiveHeaderHeight = ProfileArchiveLayout.tabHeight
    @State private var archivePage: ProfileKind? = .post
    @State private var motion = ArchiveMotion()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    struct PersonalArchive {
        let isGuest: Bool
        let section: Binding<ProfileKind>
        let counts: [ProfileKind: Int]
        let toggleAudience: () -> Void
        let openMap: () -> Void
        let filterBar: ProfileFilterBar?
        let archive: (ScrollViewProxy, ProfileKind) -> PersonalProfileArchive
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
    }

    @ViewBuilder private var profileChrome: some View {
        if personalArchive.isGuest {
            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 28) {
                        profileSummary(personalArchive)
                        personalArchive.archive(proxy, .post)
                    }
                    .padding(.horizontal, 24)
                    .padding(.top, 64)
                    .padding(.bottom, 40)
                }
                .coordinateSpace(name: ProfileArchiveLayout.viewport)
                .refreshable { await viewModel.refreshFromBackend() }
                .background(Color(.systemBackground))
            }
            .overlay(alignment: .topLeading) {
                profileBackButton(action: personalArchive.toggleAudience)
                    .accessibilityIdentifier("profile-b.audience")
            }
        } else {
            ownerArchiveScroll(personalArchive)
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
            MySettingsView(profile: viewModel)
        } label: {
            profileToolIcon("gearshape")
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Settings")
        .accessibilityIdentifier("profile.settings")
    }

    // Keep the three native scroll positions alive. Only the indicator reads
    // fractional horizontal progress; list layout never depends on it.
    @Observable fileprivate final class ArchiveMotion {
        var progress: CGFloat = 0
        let pages = ProfileKind.allCases.map { Page($0) }

        @Observable final class Page: Identifiable {
            let id: ProfileKind
            var position = ScrollPosition()
            @ObservationIgnored var y: CGFloat = 0

            init(_ id: ProfileKind) { self.id = id }
        }

        func align(to current: ProfileKind, header: CGFloat) {
            guard let active = pages.first(where: { $0.id == current }) else { return }
            let collapse = min(header, max(0, active.y))
            for page in pages where page !== active {
                // Keep a deeper list's place if both headers are already pinned.
                if min(header, page.y) != collapse { page.position.scrollTo(y: collapse) }
            }
        }
    }

    private func ownerArchiveScroll(_ profile: PersonalArchive) -> some View {
        let kinds = ProfileKind.allCases
        let selection = profile.section
        return GeometryReader { viewport in
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    ForEach(motion.pages) { page in
                        archiveColumn(profile, page: page, size: viewport.size)
                            .frame(width: viewport.size.width, height: viewport.size.height)
                            .zIndex(selection.wrappedValue == page.id ? 1 : 0)
                            .id(page.id)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollIndicators(.hidden)
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: $archivePage, anchor: .leading)
            .onAppear { archivePage = selection.wrappedValue }
            .onScrollGeometryChange(for: CGFloat.self) { scroll in
                let x = scroll.contentOffset.x + scroll.contentInsets.leading
                return min(CGFloat(kinds.count - 1), max(0, x / max(1, scroll.containerSize.width)))
            } action: { _, progress in
                motion.progress = progress
            }
            .onScrollPhaseChange { _, phase, context in
                if phase == .interacting { motion.align(to: selection.wrappedValue, header: summaryHeight) }
                guard phase == .idle, context.geometry.containerSize.width > 0 else { return }
                let geometry = context.geometry
                let index = Int(((geometry.contentOffset.x + geometry.contentInsets.leading) / geometry.containerSize.width).rounded())
                guard kinds.indices.contains(index), kinds[index] != selection.wrappedValue else { return }
                selection.wrappedValue = kinds[index]
            }
        }
        .clipped()
        .coordinateSpace(name: ProfileArchiveLayout.viewport)
        .background(Color(.systemBackground))
    }

    private func archiveColumn(_ profile: PersonalArchive, page: ArchiveMotion.Page, size: CGSize) -> some View {
        @Bindable var page = page
        let active = profile.section.wrappedValue == page.id
        let header = summaryHeight
        return ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                profile.archive(proxy, page.id)
                    .environment(\.profilePinnedArchiveHeight, archiveHeaderHeight)
                    .padding(.horizontal, 24)
                    .padding(.top, 12)
                    .padding(.bottom, 40)
                    .frame(maxWidth: .infinity, minHeight: max(0, size.height - archiveHeaderHeight), alignment: .topLeading)
                    .padding(.top, header + archiveHeaderHeight)
                    .overlay(alignment: .top) {
                        if active {
                            // Stay in the native scroll surface so a drag starting
                            // on the header also scrolls. Pin only the tab strip.
                            archiveHeader(profile, page: page)
                                .visualEffect { effect, geometry in
                                    let frame = geometry.frame(in: .named(ProfileArchiveLayout.viewport))
                                    return effect.offset(x: -frame.minX, y: max(0, -frame.minY - header))
                                }
                        }
                    }
            }
            .scrollClipDisabled()
            .scrollPosition($page.position)
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top }
                action: { _, y in page.y = y }
            .refreshable { await viewModel.refreshFromBackend() }
        }
        .accessibilityHidden(!active)
        .allowsHitTesting(active)
    }

    private func archiveHeader(_ profile: PersonalArchive, page: ArchiveMotion.Page) -> some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Spacer()
                    settingsButton
                }
                .padding(.horizontal, 20)
                profileSummary(profile).padding(.horizontal, 24)
            }
            .padding(.top, 8)
            .padding(.bottom, 24)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { summaryHeight = $0 }
            VStack(spacing: 0) {
                profileTabs(profile)
                if let bar = profile.filterBar {
                    ProfileFilterChips(filters: bar.$state)
                }
            }
                .padding(.horizontal, 24)
                .frame(maxWidth: .infinity)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { archiveHeaderHeight = $0 }
                .onChange(of: profile.filterBar?.state) { _, _ in
                    if page.y > summaryHeight { page.position.scrollTo(y: summaryHeight) }
                }
        }
        .fixedSize(horizontal: false, vertical: true)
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

    private func profileSummary(_ profile: PersonalArchive) -> some View {
        VStack(alignment: .leading, spacing: 28) {
            profileHeader
            publicStatsRow(.init(poi: profile.counts[.visit, default: 0], reels: profile.counts[.post, default: 0]))
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier(profile.isGuest ? "profile-b.friend-stats" : "profile-c.owner-stats")
            VStack(spacing: 10) {
                if profile.isGuest {
                    if viewModel.isCurrentUser {
                        Button { explainingFriendPreview = true } label: {
                            ProfileActionLabel(title: "Message", systemImage: "message.fill", style: .quiet)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("profile-b.friend-message")
                        .alert("Friend view", isPresented: $explainingFriendPreview) {
                            Button("OK", role: .cancel) {}
                        } message: { Text("This is a preview of your own profile.") }
                    } else if let recipient = viewModel.hasConnectedAccount ? viewModel.messageRecipient : viewModel.user {
                        NavigationLink {
                            ChatThreadView(user: recipient).appEnvironment(viewModel.environment)
                        } label: {
                            ProfileActionLabel(title: "Message", systemImage: "message.fill", style: .quiet)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("profile.message")
                    }
                }
                Button(action: profile.openMap) {
                    ProfileActionLabel(title: "View Map", systemImage: "map", style: .primary)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("profile-b.open-map")
            }
        }
    }

    private func profileTabs(_ profile: PersonalArchive) -> some View {
        let selection = profile.section
        return HStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(ProfileKind.allCases, id: \.self) { kind in
                    let title: String = switch kind {
                    case .post: "Posts"
                    case .visit: "Visits"
                    case .saved: "Saved"
                    }
                    let selected = selection.wrappedValue == kind
                    Button {
                        guard !selected else { return }
                        motion.align(to: selection.wrappedValue, header: summaryHeight)
                        selection.wrappedValue = kind
                        withAnimation(reduceMotion ? nil : .smooth(duration: 0.3)) { archivePage = kind }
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
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(title)
                    .accessibilityValue(kind == .post ? "" : "Only you can see this list")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("profile-c.tab." + kind.rawValue)
                }
            }
            .overlay(alignment: .bottom) {
                GeometryReader { geometry in
                    let step = geometry.size.width / CGFloat(ProfileKind.allCases.count)
                    Capsule().fill(.primary.opacity(0.72))
                        .frame(width: 24, height: 1.5)
                        .position(x: (motion.progress + 0.5) * step, y: 0.75)
                }
                .frame(height: 1.5)
                .allowsHitTesting(false)
            }
            profile.filterBar
        }
    }

    private var profileHeader: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center, spacing: 16) {
                profileAvatar

                VStack(alignment: .leading, spacing: 5) {
                    profileName
                    headerCity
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
        Text("@\(viewModel.user.handle)")
            .font(.title3.weight(.semibold))
            .foregroundStyle(.primary)
            .lineLimit(1)
    }

    @ViewBuilder private var profileAvatar: some View {
        let avatar = PlainProfileAvatar(user: viewModel.user, size: 78)
        if !personalArchive.isGuest {
            Button(action: personalArchive.toggleAudience) { avatar.contentShape(Circle()) }
                .buttonStyle(.plain)
                .accessibilityLabel("View profile as a friend")
                .accessibilityIdentifier("profile-b.audience")
        } else { avatar }
    }

    private func publicStatsRow(_ stats: UserMapViewModel.ProfileStats) -> some View {
        return HStack(spacing: 0) {
            ProfileStatCell(value: stats.poi, title: "POI")
            ProfileStatDivider()
            ProfileStatCell(value: stats.reels, title: "Posts")
        }
        .padding(.vertical, 4)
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

struct EditProfileSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: UserMapViewModel.ProfileDraft
    let onSave: (UserMapViewModel.ProfileDraft) -> Void

    init(
        draft: UserMapViewModel.ProfileDraft,
        onSave: @escaping (UserMapViewModel.ProfileDraft) -> Void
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
