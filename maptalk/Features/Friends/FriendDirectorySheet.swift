import CoreImage
import SwiftUI

/// Only explicit requests and accepted relationships belong here. Never derive
/// the roster from the feed, cached profiles, conversations, or invite members.
struct FriendDirectorySheet: View {
    @ObservedObject var store: BackendStore
    let onChat: (User) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var supported: Bool?
    @State private var friends: [User] = []
    @State private var incoming: [User] = []
    @State private var revision = 0
    @State private var busy: Set<UUID> = []
    @State private var removing: User?
    @State private var issue: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if !store.isActive {
                        Text("Sign in to see your friends.").font(.subheadline).foregroundStyle(.secondary)
                    } else if supported == true {
                        NavigationLink {
                            FriendAddressEntry(store: store, allowsRequests: true, onChat: onChat)
                        } label: {
                            FriendDirectoryAction(title: "Add friends", icon: "person.badge.plus")
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("friends.add")

                        ForEach(rosterRows) { row in rosterRow(row) }
                    } else if supported == nil && issue == nil {
                        ProgressView().frame(maxWidth: .infinity).padding(.vertical, 32)
                            .accessibilityLabel("Loading friends")
                    } else {
                        // Continue to offer working private chat links on the
                        // older server, never a fallback roster from the map.
                        ShareLink(item: MapFlickChatLink.url(for: store.user.id)) {
                            FriendDirectoryAction(title: "Share my chat link", icon: "square.and.arrow.up", disclosure: false)
                        }
                        .accessibilityIdentifier("chat.share-link")
                        .buttonStyle(.plain)
                        FriendHairline()
                        NavigationLink {
                            FriendAddressEntry(store: store, allowsRequests: false, onChat: onChat)
                        } label: { FriendDirectoryAction(title: "Open a chat link", icon: "link") }
                        .buttonStyle(.plain)
                        if supported == false {
                            Text("Friend requests aren’t available on this server yet.")
                                .font(.footnote).foregroundStyle(.secondary).padding(.top, 20)
                        }
                    }
                    if let issue {
                        Text(issue).font(.footnote).foregroundStyle(.secondary).padding(.top, 16)
                        Button("Try again") { Task { await refresh() } }.padding(.vertical, 12)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20).padding(.vertical, 10)
            }
            .background(Color(.systemBackground))
            .navigationTitle("Friends")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }.accessibilityLabel("Close")
                }
            }
            .refreshable { await refresh() }
            .task(id: phase == .active) { if phase == .active { await refresh() } }
            .alert("Remove friend?", isPresented: Binding(
                get: { removing != nil }, set: { if !$0 { removing = nil } }
            ), presenting: removing) { person in
                Button("Remove", role: .destructive) { change(person, accepting: false) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in Text("Your conversation history will stay in Chats.") }
        }.tint(.primary)
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text).font(.headline).accessibilityAddTraits(.isHeader)
            .padding(.top, 26).padding(.bottom, 9)
    }

    // A request and its accepted contact are different controls, even though
    // they reference the same UUID. One independently keyed child per lazy row.
    private enum RosterRow: Identifiable {
        enum ID: Hashable { case requests, friends, empty, request(UUID), contact(UUID) }
        case requests, friends, empty, request(User, divided: Bool), contact(User, divided: Bool)
        var id: ID {
            switch self {
            case .requests: .requests
            case .friends: .friends
            case .empty: .empty
            case .request(let user, _): .request(user.id)
            case .contact(let user, _): .contact(user.id)
            }
        }
    }

    private var rosterRows: [RosterRow] {
        let requests = incoming.filter { store.canMessage($0.id) }
        let contacts = friends.filter { store.canMessage($0.id) }
        var rows: [RosterRow] = []
        if !requests.isEmpty {
            rows.append(.requests)
            rows += requests.map { .request($0, divided: $0.id != requests.last?.id) }
        }
        if !contacts.isEmpty {
            rows.append(.friends)
            rows += contacts.map { .contact($0, divided: $0.id != contacts.last?.id) }
        } else if requests.isEmpty && issue == nil {
            rows += [.friends, .empty]
        }
        return rows
    }

    @ViewBuilder private func rosterRow(_ row: RosterRow) -> some View {
        switch row {
        case .requests: sectionTitle("Requests")
        case .friends: sectionTitle("Your friends")
        case .empty:
            Text("People appear here once a friend request is accepted.")
                .font(.subheadline).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        case .request(let person, let divided):
            VStack(alignment: .leading, spacing: 0) {
                FriendRequestLine(person: person, accept: { change(person, accepting: true) },
                                  decline: { change(person, accepting: false) })
                    .disabled(busy.contains(person.id))
                if divided { FriendHairline() }
            }
        case .contact(let person, let divided):
            VStack(alignment: .leading, spacing: 0) {
                Button { onChat(person) } label: {
                    HStack(spacing: 12) {
                        FriendIdentityRow(user: person)
                        Spacer(minLength: 8)
                        Image(systemName: "bubble.left").font(.body).foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }.padding(.vertical, 8).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button("Remove friend", role: .destructive) { removing = person }
                }
                .accessibilityHint("Open chat")
                .accessibilityIdentifier("friend.chat.\(person.id.uuidString.lowercased())")
                if divided { FriendHairline() }
            }
        }
    }

    @MainActor private func refresh() async {
        revision &+= 1
        let nonce = revision
        do {
            let available = try await store.mutualFriendsAvailable()
            guard !Task.isCancelled, revision == nonce, store.isActive else { return }
            if !available {
                supported = false; incoming = []; friends = []; issue = nil
                return
            }
            async let roster = store.friends()
            async let pending = store.incomingFriendRequests()
            let (confirmed, requests) = try await (roster, pending)
            guard !Task.isCancelled, revision == nonce, store.isActive else { return }
            friends = confirmed
            incoming = requests
            supported = true
            issue = nil
        } catch {
            guard !Task.isCancelled, revision == nonce else { return }
            // Never retain previously visible contacts after an auth/read failure.
            incoming = []; friends = []
            issue = "Couldn’t load friends. Check your connection and try again."
        }
    }

    private func change(_ person: User, accepting: Bool) {
        guard !busy.contains(person.id) else { return }
        busy.insert(person.id)
        revision &+= 1
        Task {
            defer { busy.remove(person.id) }
            do {
                if accepting { try await store.acceptFriend(person.id) }
                else { try await store.removeFriend(person.id) }
                await refresh()
            } catch {
                await refresh()
                if !Task.isCancelled { issue = "Couldn’t update this request. Please try again." }
            }
        }
    }
}

struct FriendIdentityRow: View {
    let user: User
    var body: some View {
        HStack(spacing: 12) {
            ChatAvatar(user: user, size: 44).accessibilityHidden(true)
            Text("@\(user.handle)").font(.body.weight(.medium)).foregroundStyle(.primary)
                .lineLimit(2).truncationMode(.middle)
        }
    }
}

private struct FriendHairline: View {
    var body: some View { Divider().padding(.leading, 56).accessibilityHidden(true) }
}

private struct FriendDirectoryAction: View {
    let title: String
    let icon: String
    var disclosure = true
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.body.weight(.medium))
                .frame(width: 44, height: 44).background(Color(.secondarySystemBackground), in: Circle())
            Text(title).font(.body.weight(.medium))
            Spacer()
            if disclosure { Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.tertiary) }
        }.foregroundStyle(.primary).padding(.vertical, 8).contentShape(Rectangle())
    }
}

private struct FriendRequestLine: View {
    let person: User
    let accept: () -> Void
    let decline: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                                                  : AnyLayout(HStackLayout(spacing: 6))
        layout {
            FriendIdentityRow(user: person).frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 2) {
                Button(action: accept) {
                    Text("Accept").font(.subheadline.weight(.semibold)).padding(.horizontal, 14)
                        .padding(.vertical, 7).foregroundStyle(Color(.systemBackground))
                        .background(Color.primary, in: Capsule()).frame(minHeight: 44)
                }.accessibilityLabel("Accept @\(person.handle)")
                Button(action: decline) {
                    Image(systemName: "xmark").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                }.accessibilityLabel("Decline @\(person.handle)")
            }
            .buttonStyle(.plain).fixedSize(horizontal: true, vertical: false)
            .padding(.leading, typeSize.isAccessibilitySize ? 56 : 0)
        }.padding(.vertical, 8)
    }
}

private struct FriendAddressEntry: View {
    @ObservedObject var store: BackendStore
    let allowsRequests: Bool
    let onChat: (User) -> Void
    @State private var address = ""
    @State private var work: String?
    @State private var information: String?
    @State private var cardUser: User?
    @FocusState private var editing: Bool

    private var input: String { address.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var url: URL? { URL(string: input) }
    private var chatID: UUID? { url.flatMap(MapFlickChatLink.peerID(from:)) }
    private var cardID: UUID? { allowsRequests ? url.flatMap(MapFlickFriendLink.peerID(from:)) : nil }
    private var handle: String? {
        let raw = input.hasPrefix("@") ? String(input.dropFirst()) : input
        guard allowsRequests, (3...32).contains(raw.utf8.count),
              raw.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0)
                || (48...57).contains($0) || $0 == 95 }) else { return nil }
        return raw.lowercased()
    }
    private var canSubmit: Bool { cardID != nil || chatID != nil || handle != nil }
    private var buttonTitle: String { chatID != nil ? "Open chat" : cardID != nil ? "Open friend card" : allowsRequests ? "Send request" : "Open chat" }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text(allowsRequests ? "Add by username or link" : "Paste a chat link")
                    .font(.headline).accessibilityAddTraits(.isHeader)
                HStack(spacing: 8) {
                    Image(systemName: allowsRequests ? "at" : "link")
                        .foregroundStyle(.secondary).accessibilityHidden(true)
                    TextField(allowsRequests ? "Exact username or link" : "Chat link", text: $address)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .focused($editing).submitLabel(.go).onSubmit(begin)
                    .accessibilityIdentifier("friends.address")
                    Button(action: begin) {
                        Group {
                            if work != nil { ProgressView().controlSize(.small) }
                            else { Image(systemName: "arrow.right").font(.body.weight(.semibold)) }
                        }
                        .frame(width: 32, height: 32)
                        .foregroundStyle(canSubmit ? Color(.systemBackground) : Color.secondary)
                        .background(canSubmit ? Color.primary : Color.clear, in: Circle())
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel(buttonTitle)
                    .accessibilityIdentifier(chatID != nil || !allowsRequests ? "chat.open-link" : "friends.send-request")
                    .disabled(!canSubmit || work != nil)
                }
                .padding(.leading, 12).padding(.trailing, 4).padding(.vertical, 2)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 13))
                if let information {
                    Text(information).font(.subheadline).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("friends.request-status")
                }
                if allowsRequests && store.isActive {
                    MyFriendCard(user: store.user).id(store.user.id).padding(.top, 16)
                    ShareLink(item: MapFlickChatLink.url(for: store.user.id)) {
                        Text("Share a chat link instead").font(.footnote).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }.buttonStyle(.plain).accessibilityIdentifier("chat.share-link")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20).padding(.vertical, 18)
        }
        .background(Color(.systemBackground)).scrollDismissesKeyboard(.interactively)
        .navigationTitle(allowsRequests ? "Add friends" : "Chat link").navigationBarTitleDisplayMode(.inline)
        .onChange(of: address) { _, _ in information = nil; work = nil }
        .sheet(item: $cardUser) { user in FriendContactCard(store: store, user: user) }
        .task(id: work) {
            guard let key = work, key == input else { return }
            let chat = chatID, card = cardID, name = handle
            defer { if work == key { work = nil } }
            do {
                if let id = chat ?? card {
                    guard id != store.user.id else { information = "That link is yours."; return }
                    let user = try await store.resolveChatContact(id)
                    guard !Task.isCancelled, input == key, store.canMessage(user.id), user.id == id else { return }
                    if chat != nil { onChat(user) } else { cardUser = user }
                } else if let name {
                    guard name != store.user.handle.lowercased() else { information = "That’s your username."; return }
                    try await store.requestFriend(handle: name)
                    guard !Task.isCancelled, input == key else { return }
                    // Exact handle submissions deliberately never confirm beta membership.
                    information = "If this person can receive a request, they’ll see it in Friends."
                }
            } catch {
                guard !Task.isCancelled, input == key else { return }
                information = chat != nil || card != nil ? "This link couldn’t be opened." : "Couldn’t send. Please try again later."
            }
        }
    }

    private func begin() {
        guard canSubmit, work == nil else { return }
        editing = false; information = nil; work = input
    }
}

struct FriendPassIdentity: View {
    let user: User
    let caption: String
    var body: some View {
        HStack(spacing: 12) {
            ChatAvatar(user: user, size: 50).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(caption).font(.subheadline).foregroundStyle(.secondary)
                Text("@\(user.handle)").font(.headline).foregroundStyle(.primary)
                    .lineLimit(2).truncationMode(.middle)
            }
            Spacer(minLength: 0)
        }
    }
}

private struct MyFriendCard: View {
    let user: User
    @State private var code: UIImage?
    private var url: URL { MapFlickFriendLink.url(for: user.id) }

    var body: some View {
        VStack(spacing: 16) {
            FriendPassIdentity(user: user, caption: "My friend card")
                .accessibilityElement(children: .combine).accessibilityIdentifier("friends.my-card")
            Group {
                if let code { Image(uiImage: code).interpolation(.none).resizable() }
                else { ProgressView().tint(.black) }
            }
            .frame(width: 156, height: 156)
            // Keep a true white four-module quiet zone even in dark mode.
            .padding(22)
            .background(.white, in: RoundedRectangle(cornerRadius: 16))
            .accessibilityLabel("Friend card QR code")
            .accessibilityIdentifier("friends.qr")
            ShareLink(item: url) {
                Label("Share my card", systemImage: "square.and.arrow.up")
                    .font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 44)
                    .foregroundStyle(Color(.systemBackground)).background(Color.primary, in: Capsule())
            }.buttonStyle(.plain).accessibilityIdentifier("friends.share-card")
        }
        .padding(18).frame(maxWidth: .infinity)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .accessibilityElement(children: .contain)
        .task(id: url) {
            let image = await FriendQRRenderer.shared.render(url)
            guard !Task.isCancelled, let image else { return }
            code = UIImage(cgImage: image)
        }
    }
}

private actor FriendQRRenderer {
    static let shared = FriendQRRenderer()
    private let context = CIContext()

    func render(_ address: URL) -> CGImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(address.absoluteString.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage?.transformed(by: .init(scaleX: 8, y: 8)) else { return nil }
        return context.createCGImage(output, from: output.extent)
    }
}
