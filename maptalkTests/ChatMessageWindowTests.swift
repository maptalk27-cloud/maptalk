import Foundation
import Testing
@testable import maptalk

@MainActor
struct ChatMessageWindowTests {
    let me = UUID(), peer = UUID()

    private func message(_ tick: Double, id: UUID = UUID(), context: BackendMessageContext? = nil) -> BackendDirectMessage {
        .init(id: id, senderId: peer, recipientId: me, text: "Hi", createdAt: Date(timeIntervalSince1970: tick), context: context)
    }

    @Test func refreshKeepsOlderRowsAndDoesNotRewriteAnUnchangedTimeline() {
        let a = message(1), b = message(2), c = message(3), d = message(4)
        let previous = [a, b, c]
        #expect(!ChatMessageWindow.replacesHead(page: .init(items: [d, c], nextCursor: "older"), visible: previous))
        #expect(ChatMessageWindow.updated(previous: previous, incoming: [c, b]) == nil)
        let changed = ChatMessageWindow.updated(previous: previous, incoming: [d, c])
        #expect(changed?.map(\.id) == [a.id, b.id, c.id, d.id])
        let disconnected = BackendMessagePage(items: [d], nextCursor: "before-d")
        #expect(ChatMessageWindow.replacesHead(page: disconnected, visible: [a, b]))
        #expect(ChatMessageWindow.updated(previous: [a, b], incoming: [d], replacing: true)?.map(\.id) == [d.id])
    }

    @Test func serverRedactionReplacesOldAttachmentEvenWhenMessageIDIsTheSame() {
        let visible = message(1, context: .init(memoryId: UUID(), mediaId: UUID()))
        let redacted = message(1, id: visible.id)
        let changed = ChatMessageWindow.updated(previous: [visible], incoming: [redacted])
        #expect(changed?.count == 1)
        #expect(changed?.first?.context == nil)
        #expect(ChatMessageWindow.updated(previous: [visible], incoming: [], replacing: true)?.isEmpty == true)
    }

    @Test func accessDenialsArentPresentedAsServerUpgradesOrOfflineErrors() {
        #expect(ChatServicePresentation.isAccessDenial(BackendClientError.http(status: 404, message: "")))
        #expect(!ChatServicePresentation.isAccessDenial(URLError(.notConnectedToInternet)))
        #expect(!ChatServicePresentation.errorMessage(BackendClientError.unauthorized).contains("update"))
    }
}
