import Combine
import Foundation

@MainActor
final class FriendsViewModel: ObservableObject {
    let environment: AppEnvironment
    @Published var searchText = ""
    @Published private(set) var isLoading = false
    @Published private(set) var issue: String?
    private(set) var isBrowsingOlderChats = false
    private var inboxObservation: AnyCancellable?
    @Published private(set) var conversations: [ChatPreview] = []

    var usesBackend: Bool { environment.backend != nil }

    var hasMoreConversations: Bool { environment.backend?.hasMoreConversations == true }

    init(environment: AppEnvironment) {
        self.environment = environment
        guard let backend = environment.backend else {
            conversations = PreviewData.sampleChatPreviews
            return
        }
        inboxObservation = backend.$conversations.sink { [weak self] rows in
            self?.updateInbox(rows)
        }
    }

    private func updateInbox(_ rows: [BackendConversation]) {
        guard let backend = environment.backend else { return }
        let next = rows.map { row in
            ChatPreview(user: backend.user(for: row.peer.id) ?? row.peer.user,
                lastMessage: row.lastMessage.text.isEmpty
                    ? (row.lastMessage.context == nil ? "Attachment unavailable" : "Photo or video")
                    : row.lastMessage.text,
                updatedAt: row.updatedAt, unreadCount: 0)
        }
        if conversations != next { conversations = next }
    }

    private var isReading = false
    func loadConversations(more: Bool = false, quiet: Bool = false) async {
        guard let backend = environment.backend, !isReading, !Task.isCancelled else { return }
        isReading = true
        isLoading = !quiet
        defer { isReading = false; isLoading = false }
        do {
            try await backend.loadConversations(more: more)
            try Task.checkCancellation()
            updateInbox(backend.conversations) // A peer’s cached avatar may have changed since the last page.
            isBrowsingOlderChats = more
            issue = nil
        } catch is CancellationError { }
        catch { issue = ChatServicePresentation.errorMessage(error) }
    }

    var filteredConversations: [ChatPreview] {
        let query = normalizedSearchQuery
        guard query.isEmpty == false else { return conversations }

        return conversations.filter {
            $0.user.handle.localizedCaseInsensitiveContains(query)
                || $0.lastMessage.localizedCaseInsensitiveContains(query)
        }
    }

    private var normalizedSearchQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
