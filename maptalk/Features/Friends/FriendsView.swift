import SwiftUI

extension EnvironmentValues {
    @Entry var chatSurfaceActive = true
}

struct FriendsView: View {
    private static let searchRevealHeight: CGFloat = 54
    private static let chatListStartID = "chats.list-start"

    @StateObject var viewModel: FriendsViewModel
    let isTabActive: Bool
    @Binding private var linkedPeer: User?
    @Environment(\.scenePhase) private var scenePhase
    @State private var showsFriends = false
    @State private var selectedChatUser: User?
    @State private var didPositionChatList = false
    @State private var hasFriendRequests = false
    @FocusState private var isSearchFocused: Bool

    init(viewModel: @autoclosure @escaping () -> FriendsViewModel, isTabActive: Bool = true,
         linkedPeer: Binding<User?> = .constant(nil)) {
        _viewModel = StateObject(wrappedValue: viewModel())
        self.isTabActive = isTabActive
        _linkedPeer = linkedPeer
    }

    private var shouldRefreshInbox: Bool {
        viewModel.usesBackend && isTabActive && scenePhase == .active
            && selectedChatUser == nil && !showsFriends
    }

    var body: some View {
        NavigationStack {
            GeometryReader { container in
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 0) {
                            chatSearchBar

                            Color.clear
                                .frame(height: 14)
                                .id(Self.chatListStartID)
                                .onAppear {
                                    guard didPositionChatList == false else { return }

                                    DispatchQueue.main.async {
                                        var transaction = Transaction()
                                        transaction.disablesAnimations = true
                                        withTransaction(transaction) {
                                            proxy.scrollTo(Self.chatListStartID, anchor: .top)
                                        }

                                        DispatchQueue.main.async {
                                            didPositionChatList = true
                                        }
                                    }
                                }

                            inbox
                        }
                        .padding(.horizontal, 20)
                        .frame(
                            minHeight: container.size.height + Self.searchRevealHeight,
                            alignment: .top
                        )
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .refreshable { await viewModel.loadConversations() }
                    .scrollIndicators(.hidden)
                    .background(Color(.systemBackground))
                    .opacity(didPositionChatList ? 1 : 0)
                }
            }
            .navigationTitle("Chats")
            .toolbarTitleDisplayMode(.inlineLarge)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    friendsButton
                }
            }
            .toolbarBackground(Color(.systemBackground), for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .task(id: shouldRefreshInbox) {
                guard shouldRefreshInbox else { return }
                await viewModel.loadConversations(quiet: !viewModel.conversations.isEmpty)
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(viewModel.issue == nil ? 18 : 45)) }
                    catch { return }
                    // Don't repeatedly request the first page while someone's
                    // paging through older conversations.
                    if !viewModel.isBrowsingOlderChats { await viewModel.loadConversations(quiet: true) }
                }
            }
            .task(id: shouldRefreshInbox) {
                // One private, account-scoped check on entry/return. No
                // directory request or ongoing second polling loop.
                guard shouldRefreshInbox, let store = viewModel.environment.backend else { return }
                do {
                    guard try await store.mutualFriendsAvailable() else {
                        if !Task.isCancelled { hasFriendRequests = false }
                        return
                    }
                    let incoming = try await store.incomingFriendRequests()
                    try Task.checkCancellation()
                    hasFriendRequests = !incoming.isEmpty
                } catch { if !Task.isCancelled { hasFriendRequests = false } }
            }
            .navigationDestination(item: $selectedChatUser) { user in
                ChatThreadView(user: user)
            }
            .sheet(isPresented: $showsFriends) {
                if let store = viewModel.environment.backend {
                    FriendDirectorySheet(store: store, onChat: openChat)
                        .id(store.user.id)
                } else {
                    DemoFriendsSheet(people: PreviewData.sampleFriends, onChat: openChat)
                }
            }
        }
        .environment(\.chatSurfaceActive, isTabActive)
        .onChange(of: isTabActive ? linkedPeer : nil, initial: true) { _, peer in
            guard let peer else { return }
            linkedPeer = nil
            guard let backend = viewModel.environment.backend, backend.canMessage(peer.id) else { return }
            showsFriends = false
            isSearchFocused = false
            selectedChatUser = peer
        }
    }

    private func openChat(_ user: User) {
        showsFriends = false
        DispatchQueue.main.async { selectedChatUser = user }
    }

    private var inbox: some View {
        let rows = viewModel.filteredConversations
        let searching = !viewModel.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return LazyVStack(spacing: 0) {
            if let issue = viewModel.issue {
                VStack(spacing: 8) {
                    Text(issue).font(.subheadline).foregroundStyle(.secondary)
                    Button("Try again") { Task { await viewModel.loadConversations() } }
                        .disabled(viewModel.isLoading)
                }
                .padding(.vertical, 16)
            }
            if rows.isEmpty {
                if viewModel.isLoading {
                    ProgressView().padding(.vertical, 28)
                } else if viewModel.issue == nil {
                    VStack(spacing: 10) {
                        Text(searching ? "No matching chats" : "No conversations yet")
                            .font(.title3.weight(.semibold))
                        Text(searching ? "Try a name or a word from your chats." : "Your messages with people you know will appear here.")
                            .font(.subheadline).foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        if !searching {
                            Button("Start a conversation") { showsFriends = true }
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color(.systemBackground))
                                .padding(.horizontal, 18)
                                .frame(minHeight: 44)
                                .background(Color.primary, in: Capsule())
                                .padding(.top, 6)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 12)
                    .padding(.top, 64)
                }
            }
            ForEach(rows) { row in
                VStack(spacing: 0) {
                    Button { isSearchFocused = false; selectedChatUser = row.user } label: {
                        ChatPreviewRow(conversation: row)
                    }
                    .buttonStyle(.plain)
                    if row.id != rows.last?.id { Divider().padding(.leading, 62) }
                }
            }
            if viewModel.hasMoreConversations {
                Button("Load older chats") { Task { await viewModel.loadConversations(more: true) } }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .frame(minHeight: 44)
                    .disabled(viewModel.isLoading)
            }
        }
    }

    private var chatSearchBar: some View {
        HStack(spacing: 9) {
            Image(systemName: "magnifyingglass")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)

            TextField("Search chats", text: $viewModel.searchText)
                .font(.subheadline)
                .focused($isSearchFocused)
                .submitLabel(.search)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityIdentifier("chats.search")

            if viewModel.searchText.isEmpty == false {
                Button {
                    viewModel.searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 38)
        .background(
            Color(.secondarySystemBackground),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .frame(height: Self.searchRevealHeight)
    }

    private var friendsButton: some View {
        Button {
            isSearchFocused = false
            showsFriends = true
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "person.2").accessibilityHidden(true)
                Text("Friends")
                if hasFriendRequests {
                    Circle().fill(.primary).frame(width: 6, height: 6)
                }
            }
            .font(.subheadline.weight(.medium))
            .padding(.horizontal, 4)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .tint(.primary)
        .accessibilityLabel(hasFriendRequests ? "Friends, pending requests" : "Friends")
        .accessibilityIdentifier("chats.friends")
    }
}

private struct ChatPreviewRow: View {
    let conversation: ChatPreview

    var body: some View {
        HStack(spacing: 14) {
            ChatAvatar(user: conversation.user, size: 48)
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(conversation.user.handle)
                        .font(.body.weight(.semibold)).lineLimit(1)
                    Spacer(minLength: 0)
                    Text(conversation.shortTimestamp)
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize()
                }
                HStack(spacing: 8) {
                    Text(conversation.lastMessage)
                        .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    Spacer(minLength: 0)
                    if conversation.unreadCount > 0 {
                        Circle().fill(.primary).frame(width: 8, height: 8)
                            .accessibilityLabel("\(conversation.unreadCount) unread")
                    }
                }
            }
        }
        .padding(.vertical, 12)
        .contentShape(Rectangle())
    }
}

struct ChatAvatar: View {
    let user: User
    let size: CGFloat

    var body: some View {
        ZStack {
            if let avatarURL = user.avatarURL {
                MapImage(url: avatarURL) { phase in
                    switch phase {
                    case let .success(image):
                        image
                            .resizable()
                            .scaledToFill()
                    default:
                        fallback
                    }
                }
            } else {
                fallback
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .accessibilityHidden(true)
    }

    private var fallback: some View {
        Text(String(user.handle.trimmingCharacters(in: CharacterSet(charactersIn: "@")).prefix(2)).uppercased())
            .font(.system(size: size * 0.34, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(.secondarySystemBackground))
    }
}

// Demo uses fixture friends only. A past chat alone never implies friendship.
private struct DemoFriendsSheet: View {
    @Environment(\.dismiss) private var dismiss
    let people: [User]
    let onChat: (User) -> Void

    var body: some View {
        NavigationStack {
            List(people) { person in
                Button { onChat(person) } label: {
                    HStack(spacing: 14) {
                        ChatAvatar(user: person, size: 44)
                        Text(person.handle).font(.body.weight(.medium))
                        Spacer()
                    }
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .listStyle(.plain)
            .navigationTitle("Friends")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                        .labelStyle(.iconOnly)
                }
            }
        }
    }
}

private extension ChatPreview {
    var shortTimestamp: String {
        let seconds = max(0, -updatedAt.timeIntervalSinceNow)
        switch seconds {
        case ..<60:
            return "now"
        case ..<3_600:
            return "\(Int(seconds / 60))m"
        case ..<86_400:
            return "\(Int(seconds / 3_600))h"
        case ..<604_800:
            return "\(Int(seconds / 86_400))d"
        default:
            return updatedAt.formatted(.dateTime.month(.abbreviated).day())
        }
    }
}
