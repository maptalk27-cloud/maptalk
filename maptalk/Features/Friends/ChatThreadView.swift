import SwiftUI

struct ChatThreadView: View {
    @Environment(\.appEnv) private var environment
    let user: User
    let replyContext: BackendMessageContext?

    init(user: User, replyContext: BackendMessageContext? = nil) {
        self.user = user
        self.replyContext = replyContext
    }

    var body: some View {
        Group {
            if let backend = environment.backend {
                RealChatThreadView(store: backend, user: user, replyContext: replyContext)
                    .id("\(backend.user.id)-\(user.id)")
            } else {
                MockChatThreadView(user: user)
            }
        }
    }
}

private struct RealChatThreadView: View {
    @ObservedObject var store: BackendStore
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.chatSurfaceActive) private var surfaceActive
    let user: User
    @State private var draft = ""
    @State private var reference: BackendMessageContext?
    @State private var messages: [BackendDirectMessage] = []
    @State private var nextCursor: String?
    @State private var didLoad = false
    @State private var loadedOlderPages = false
    @State private var isLoading = false
    @State private var isSending = false
    @State private var issue: String?
    @State private var sendIssue: String?
    @State private var inaccessible = false
    @State private var pendingSend: PendingSend?
    @State private var nearBottom = true
    @State private var scrollTarget: UUID?
    @State private var localWrites = 0
    @State private var recentReferenceIDs: Set<UUID> = []
    @State private var canShowFriendCard = false
    @State private var showsFriendCard = false
    private var mayReceive: Bool { store.canMessage(user.id) && surfaceActive && scenePhase == .active }

    private struct PendingSend {
        let id: UUID
        let text: String
        let context: BackendMessageContext?
    }

    init(store: BackendStore, user: User, replyContext: BackendMessageContext?) {
        self.store = store
        self.user = user
        _reference = State(initialValue: replyContext)
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                let visibleMessages = messages
                LazyVStack(spacing: 0) {
                    if nextCursor != nil {
                        Button("Load older messages") { Task { await load(older: true) } }
                            .font(.footnote.weight(.medium))
                            .frame(minHeight: 44)
                            .disabled(isLoading)
                    }
                    if isLoading { ProgressView().padding(8) }
                    if let issue {
                        Text(issue).font(.footnote).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button("Try again") { Task { await load() } }.disabled(isLoading)
                    }
                    if didLoad && messages.isEmpty && !inaccessible {
                        ThreadGreeting(user: user)
                    }
                    ForEach(visibleMessages.enumerated(), id: \.element.id) { offset, message in
                        let previous = offset > 0 ? visibleMessages[offset - 1] : nil
                        VStack(spacing: 0) {
                            ThreadTimeBreak(date: message.createdAt, previous: previous?.createdAt)
                            messageBubble(message)
                                .padding(.top, previous?.senderId == message.senderId ? 4 : 10)
                        }
                        .id(message.id)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .background(Color(.systemBackground))
            .refreshable { await load() }
            .safeAreaInset(edge: .bottom) { composer }
            .onScrollGeometryChange(for: Bool.self) { g in
                g.contentSize.height - g.visibleRect.maxY < 90
            } action: { _, value in nearBottom = value }
            .onChange(of: scrollTarget) { old, id in
                guard let id else { return }
                if old == nil { proxy.scrollTo(id, anchor: .bottom) }
                else { withAnimation(.easeOut(duration: 0.16)) { proxy.scrollTo(id, anchor: .bottom) } }
            }
        }
        .navigationTitle("@\(user.handle)")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            if canShowFriendCard, !inaccessible, store.canMessage(user.id) {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showsFriendCard = true } label: {
                        ChatAvatar(user: user, size: 30)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Friend card")
                    .accessibilityIdentifier("chat.friend-card")
                }
            }
        }
        .task {
            let supported = try? await store.mutualFriendsAvailable()
            if !Task.isCancelled { canShowFriendCard = supported == true }
        }
        .sheet(isPresented: $showsFriendCard) {
            FriendContactCard(store: store, user: user)
        }
        .onChange(of: store.canMessage(user.id), initial: true) { _, allowed in
            if !allowed { invalidateThread() }
        }
        .task(id: mayReceive) {
            guard mayReceive else { return }
            await load(quiet: didLoad)
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(issue == nil ? 6 : 30)) }
                catch { return }
                if !inaccessible { await load(quiet: true) }
            }
        }
    }

    private func messageBubble(_ message: BackendDirectMessage) -> some View {
        let isMine = message.senderId == store.user.id
        return VStack(alignment: .leading, spacing: 8) {
            if let context = message.context {
                ChatMessageReference(store: store, context: context, showsThumbnail: recentReferenceIDs.contains(message.id))
            }
            if !message.text.isEmpty { Text(message.text).font(.body).textSelection(.enabled) }
            else if message.context == nil { Text("Attachment unavailable").font(.subheadline).italic() }
        }
        .modifier(ThreadBubbleStyle(isMine: isMine))
        .accessibilityHint(Text(message.createdAt.formatted(date: .abbreviated, time: .shortened)))
    }

    private var composer: some View {
        VStack(spacing: 8) {
            if let sendIssue {
                Text(sendIssue).font(.footnote).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if draft.trimmingCharacters(in: .whitespacesAndNewlines).utf16.count > 1_000 {
                Text("Messages can be up to 1,000 characters.").font(.footnote).foregroundStyle(.secondary)
            }
            if let reference {
                HStack(spacing: 10) {
                    ChatMessageReference(store: store, context: reference, isComposing: true)
                    Spacer()
                    Button { self.reference = nil } label: {
                        Image(systemName: "xmark").font(.footnote.weight(.medium))
                            .foregroundStyle(.secondary).frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                        .accessibilityLabel("Remove attachment")
                        .disabled(isSending)
                }
            }
            ThreadInputRow(draft: $draft, canSend: canSend, isSending: isSending,
                           canCompose: !inaccessible && store.canMessage(user.id)) {
                Task { await send() }
            }
        }
        .modifier(ThreadComposerStyle())
    }

    private var canSend: Bool {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        return store.canMessage(user.id) && !isSending && !inaccessible
            && text.utf16.count <= 1_000 && (!text.isEmpty || reference != nil)
    }

    @State private var reading = false
    private func load(older: Bool = false, quiet: Bool = false) async {
        guard !Task.isCancelled, mayReceive, !reading, !older || nextCursor != nil else { return }
        reading = true
        isLoading = !quiet
        defer { reading = false; isLoading = false }
        let writesAtStart = localWrites
        do {
            let cursor = older ? nextCursor : nil
            let page = try await store.loadDirectMessages(with: user.id, cursor: cursor)
            try Task.checkCancellation()
            guard mayReceive, writesAtStart == localWrites else { return }
            guard cursor == nil || page.nextCursor != cursor else {
                throw BackendClientError.message("Couldn't load older messages. Please retry.")
            }
            let incomingIDs = Set(page.items.map(\.id))
            let oldLast = messages.last?.id
            let followNewest = !older && (!didLoad || nearBottom)
            // If 50+ messages arrived while away, the old and new windows may
            // not overlap. Restart pagination rather than silently leaving a gap.
            let replacesWindow = !older && ChatMessageWindow.replacesHead(page: page, visible: messages)
            if replacesWindow {
                loadedOlderPages = false
            }
            if !older && recentReferenceIDs != incomingIDs { recentReferenceIDs = incomingIDs }
            merge(page.items, replacing: replacesWindow)
            if older || !loadedOlderPages { nextCursor = page.nextCursor }
            if older { loadedOlderPages = true }
            didLoad = true
            inaccessible = false
            issue = nil
            if followNewest && oldLast != messages.last?.id { scrollTarget = messages.last?.id }
        } catch is CancellationError { }
        catch {
            guard !Task.isCancelled else { return }
            if ChatServicePresentation.isAccessDenial(error) || !store.canMessage(user.id) { invalidateThread() }
            else { issue = ChatServicePresentation.errorMessage(error) }
        }
    }

    private func send() async {
        guard canSend else { return }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let request: PendingSend
        if let pendingSend, pendingSend.text == text, pendingSend.context == reference {
            request = pendingSend
        } else {
            request = PendingSend(id: UUID(), text: text, context: reference)
            pendingSend = request
        }
        isSending = true
        sendIssue = nil
        defer { isSending = false }
        do {
            let saved = try await store.sendDirectMessage(to: user.id, id: request.id,
                text: request.text, context: request.context)
            guard store.canMessage(user.id), !inaccessible else { return }
            localWrites += 1
            recentReferenceIDs.insert(saved.id)
            merge([saved])
            scrollTarget = saved.id
            draft = ""
            reference = nil
            pendingSend = nil
            issue = nil
        } catch is CancellationError { }
        catch {
            if request.context != nil, case .http(404, _, _) = error as? BackendClientError,
               store.canMessage(user.id) {
                // The same 404 protects a removed attachment and an unavailable
                // person. Verify the *thread*, without retrying or sending text.
                localWrites += 1
                reference = nil
                pendingSend = nil
                messages.removeAll()
                recentReferenceIDs.removeAll()
                nextCursor = nil
                loadedOlderPages = false
                didLoad = false
                inaccessible = true
                do {
                    let page = try await store.loadDirectMessages(with: user.id)
                    try Task.checkCancellation()
                    guard store.canMessage(user.id) else { invalidateThread(); return }
                    merge(page.items, replacing: true)
                    recentReferenceIDs = Set(page.items.map(\.id))
                    nextCursor = page.nextCursor
                    didLoad = true
                    inaccessible = false
                    issue = nil
                    scrollTarget = messages.last?.id
                    sendIssue = "That attachment is no longer available. Your message wasn’t sent."
                } catch {
                    if ChatServicePresentation.isAccessDenial(error) || !store.canMessage(user.id) { invalidateThread() }
                    else { issue = ChatServicePresentation.errorMessage(error) }
                }
            } else if ChatServicePresentation.isAccessDenial(error) || !store.canMessage(user.id) {
                invalidateThread()
            } else {
                // Keep the same ID for a retry after a lost response. Only a
                // server-confirmed message appears in the conversation.
                sendIssue = ChatServicePresentation.errorMessage(error)
            }
        }
    }

    private func invalidateThread() {
        localWrites += 1
        inaccessible = true
        messages.removeAll()
        recentReferenceIDs.removeAll()
        reference = nil
        pendingSend = nil
        nextCursor = nil
        loadedOlderPages = false
        didLoad = false
        scrollTarget = nil
        issue = "This conversation isn’t available."
    }

    private func merge(_ incoming: [BackendDirectMessage], replacing: Bool = false) {
        if let updated = ChatMessageWindow.updated(previous: messages, incoming: incoming, replacing: replacing) {
            messages = updated
        }
    }
}

/// Wire pages are newest first, presentation oldest first. Keep history during
/// normal head refreshes without ever showing a hidden attachment's old context.
enum ChatMessageWindow {
    static func replacesHead(page: BackendMessagePage, visible: [BackendDirectMessage]) -> Bool {
        guard page.nextCursor != nil else { return true }
        let headIDs = Set(page.items.map(\.id))
        return !visible.reversed().contains { headIDs.contains($0.id) }
    }

    static func updated(previous: [BackendDirectMessage], incoming: [BackendDirectMessage],
                        replacing: Bool = false) -> [BackendDirectMessage]? {
        // In the common quiet-poll case these are the very same head rows in
        // reverse order. Leave SwiftUI's timeline and scroll anchor alone.
        if incoming.count <= previous.count && (!replacing || previous.count == incoming.count)
            && zip(previous.reversed(), incoming).allSatisfy({ same($0.0, $0.1) }) { return nil }
        var byID = replacing ? [:] : Dictionary(previous.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        for message in incoming { byID[message.id] = message }
        return byID.values.sorted {
            $0.createdAt == $1.createdAt ? $0.id.uuidString < $1.id.uuidString : $0.createdAt < $1.createdAt
        }
    }

    private static func same(_ a: BackendDirectMessage, _ b: BackendDirectMessage) -> Bool {
        a.id == b.id && a.senderId == b.senderId && a.recipientId == b.recipientId
            && a.createdAt == b.createdAt && a.text == b.text && a.context == b.context
    }
}

private struct ThreadBubbleStyle: ViewModifier {
    let isMine: Bool

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .foregroundStyle(isMine ? Color(.systemBackground) : Color.primary)
            .background(isMine ? Color(.label) : Color(.secondarySystemBackground),
                        in: RoundedRectangle(cornerRadius: 19, style: .continuous))
            .padding(isMine ? .leading : .trailing, 38)
            .frame(maxWidth: .infinity, alignment: isMine ? .trailing : .leading)
    }
}

private struct ThreadTimeBreak: View {
    let date: Date
    let previous: Date?

    private var startsDay: Bool {
        previous.map { !Calendar.current.isDate($0, inSameDayAs: date) } ?? true
    }

    private var day: String {
        if Calendar.current.isDateInToday(date) { return String(localized: "Today") }
        if Calendar.current.isDateInYesterday(date) { return String(localized: "Yesterday") }
        return date.formatted(date: .abbreviated, time: .omitted)
    }

    var body: some View {
        if startsDay || previous.map({ date.timeIntervalSince($0) >= 20 * 60 }) == true {
            HStack(spacing: 5) {
                if startsDay {
                    Text(day)
                    Text("·").accessibilityHidden(true)
                }
                Text(date, style: .time)
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
            .accessibilityElement(children: .combine)
            .padding(.top, previous == nil ? 4 : 14)
            .padding(.bottom, 3)
            .frame(maxWidth: .infinity)
        }
    }
}

private struct ThreadGreeting: View {
    let user: User
    var body: some View {
        VStack(spacing: 12) {
            ChatAvatar(user: user, size: 54).accessibilityHidden(true)
            Text("Say hi to @\(user.handle)")
                .font(.headline)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, minHeight: 220)
    }
}

private struct ThreadComposerStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.leading, 16)
            .padding(.trailing, 10)
            .padding(.vertical, 7)
            .background(Color(.systemBackground))
            .overlay(alignment: .top) { Divider() }
    }
}

private struct ThreadInputRow: View {
    @Binding var draft: String
    let canSend: Bool
    let isSending: Bool
    var canCompose = true
    var submitsWithReturn = false
    let send: () -> Void

    var body: some View {
        HStack(alignment: .bottom, spacing: 4) {
            TextField("Message", text: $draft, axis: .vertical)
                .accessibilityIdentifier("chat.message-input")
                .lineLimit(1...4)
                .padding(.horizontal, 15)
                .padding(.vertical, 9)
                .frame(minHeight: 44)
                .background(Color(.secondarySystemBackground),
                            in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .disabled(isSending || !canCompose)
                .onSubmit { if submitsWithReturn && canSend { send() } }
            Button(action: send) {
                ZStack {
                    Circle()
                        .fill(canSend || isSending ? Color(.label) : Color(.tertiarySystemFill))
                        .frame(width: 34, height: 34)
                    if isSending {
                        ProgressView().controlSize(.small).tint(Color(.systemBackground))
                    } else {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(canSend ? Color(.systemBackground) : Color(.secondaryLabel))
                    }
                }
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
            .accessibilityLabel("Send message")
            .accessibilityIdentifier("chat.send")
        }
    }
}

private struct ChatMessageReference: View {
    @ObservedObject var store: BackendStore
    let context: BackendMessageContext
    var showsThumbnail = true
    var isComposing = false

    private var thumbnail: URL? {
        guard showsThumbnail else { return nil }
        let snapshot = store.cachedSnapshot(for: [context.memoryId], publicOnly: true)
        guard let visit = snapshot.pois.flatMap(\.checkIns).first(where: { $0.id == context.memoryId }),
              let media = visit.media.first(where: { $0.id == context.mediaId }) else { return nil }
        switch media.kind {
        case let .photo(url): return url
        case let .video(_, poster): return poster
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 1)
                .frame(width: 2, height: 30)
                .opacity(0.4)
                .accessibilityHidden(true)
            if let thumbnail {
                MapImage(url: thumbnail, thumbnailSize: CGSize(width: 34, height: 34)) { phase in
                    if case let .success(image) = phase { image.resizable().scaledToFill() }
                    else { Image(systemName: "photo") }
                }
                .frame(width: 34, height: 34)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .accessibilityHidden(true)
            } else {
                Image(systemName: "photo.on.rectangle")
                    .font(.callout).accessibilityHidden(true)
            }
            Text(isComposing ? "Replying to a check-in" : "Check-in attachment")
                .font(.caption.weight(.medium))
        }
        .accessibilityElement(children: .combine)
    }
}

enum ChatServicePresentation {
    static func isAccessDenial(_ error: Error) -> Bool {
        guard let error = error as? BackendClientError else { return false }
        switch error {
        case .unauthorized: return true
        case .http(let status, _, _): return [401, 403, 404, 410].contains(status)
        default: return false
        }
    }

    static func errorMessage(_ error: Error) -> String {
        if isAccessDenial(error) { return "This conversation isn’t available." }
        if let urlError = error as? URLError, [.notConnectedToInternet, .networkConnectionLost, .timedOut].contains(urlError.code) {
            return "Couldn’t connect. Check your connection and try again."
        }
        return error.localizedDescription
    }
}

private struct MockChatThreadView: View {
    let user: User

    @State private var draft = ""
    @State private var sentMessages: [SentMessage] = []

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                let visibleMessages = sentMessages
                if visibleMessages.isEmpty {
                    ThreadGreeting(user: user)
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(visibleMessages.enumerated(), id: \.element.id) { offset, message in
                            let previous = offset > 0 ? visibleMessages[offset - 1] : nil
                            VStack(spacing: 0) {
                                ThreadTimeBreak(date: message.createdAt, previous: previous?.createdAt)
                                Text(message.text)
                                    .font(.body)
                                    .modifier(ThreadBubbleStyle(isMine: true))
                                    .padding(.top, previous == nil ? 10 : 4)
                            }
                            .id(message.id)
                        }
                    }
                    .padding(16)
                }
            }
            .background(Color(.systemBackground))
            .safeAreaInset(edge: .bottom) {
                composer
            }
            .onChange(of: sentMessages.count) { _, _ in
                guard let lastID = sentMessages.last?.id else { return }
                withAnimation {
                    proxy.scrollTo(lastID, anchor: .bottom)
                }
            }
        }
        .navigationTitle("@\(user.handle)")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                ChatAvatar(user: user, size: 30).accessibilityHidden(true)
            }
        }
    }

    private var composer: some View {
        ThreadInputRow(draft: $draft, canSend: !draftIsEmpty, isSending: false,
                       submitsWithReturn: true, send: send)
            .modifier(ThreadComposerStyle())
    }

    private var draftIsEmpty: Bool {
        draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.isEmpty == false else { return }
        sentMessages.append(.init(text: text))
        draft = ""
    }
}

private struct SentMessage: Identifiable {
    let id = UUID()
    let text: String
    let createdAt = Date()
}
