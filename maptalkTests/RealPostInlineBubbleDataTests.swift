import Foundation
import Testing
@testable import maptalk

@MainActor
struct RealPostInlineBubbleDataTests {
    private func draft(_ caption: String = "🚲 café") -> MapEditablePostRecord {
        .init(id: UUID(), locationID: UUID(), latitude: 47, longitude: -122, placeName: "",
              title: "Afternoon", caption: caption, photos: [], audience: .privateOnly, createdAt: Date())
    }

    @Test func oldAndExplicitClearRemainDistinctOnWireAndAfterRelaunch() throws {
        var edit = BackendPrivatePostEdit(id: UUID(), expectedRevision: 1, location: .init(latitude: 0, longitude: 0),
            locationId: UUID(), locationName: "", caption: "hello", mediaIds: [], capturedAt: "2026-01-01T01:00:00Z")
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        func wire(_ edit: BackendPrivatePostEdit) throws -> [String: Any] {
            try #require(JSONSerialization.jsonObject(with: encoder.encode(edit)) as? [String: Any])
        }
        #expect(try wire(edit)["inlineBubbles"] == nil)
        edit.inlineBubbles = []
        let explicitClear = try wire(edit)
        #expect((explicitClear["inlineBubbles"] as? [Any])?.isEmpty == true)
        let groups = [MapPostInlineBubble(offset: 2, memberIds: [UUID(), UUID()]), .init(offset: 2, memberIds: [UUID()])]
        edit.inlineBubbles = groups
        let restored = try decoder.decode(BackendPrivatePostEdit.self, from: encoder.encode(edit))
        #expect(restored.inlineBubbles == groups)
    }

    @Test func contentChangeWithoutTextChangeIsDirtyAndSourceBodyNeverIncludesTitle() throws {
        let base = draft()
        var rich = base
        rich.inlineBubbles = [.init(offset: 2, memberIds: [UUID()])]
        let restored = try JSONDecoder().decode(MapEditablePostRecord.self, from: JSONEncoder().encode(rich))
        #expect(restored == rich)
        var queue = PrivateMapPostSyncQueue()
        queue.acknowledged[base.id] = .init(record: base, revision: 3)
        #expect(queue.needsSync(rich))
        #expect(!queue.samePublicationContent(base, rich))
        let projection = restored.mapPost(ownerID: UUID())
        #expect(projection.inlineBubbles == rich.inlineBubbles)
        #expect(projection.inlineBubbleBody == base.caption)
        #expect(projection.message == "Afternoon\n🚲 café")
        #expect(PrivatePostTextIssue.issue(in: rich) == nil)
        rich.inlineBubbles?[0].offset = 1
        #expect(PrivatePostTextIssue.issue(in: rich) != nil, "Cannot anchor inside a UTF-16 surrogate pair")
        rich.inlineBubbles = [.init(offset: 0, memberIds: [rich.id])]
        #expect(PrivatePostTextIssue.issue(in: rich) != nil, "Self references have no valid page")
    }

    @Test func freshViewerGroupsNeverCombineOrRevealOtherGroupMembers() {
        let a = UUID(), b = UUID(), c = UUID(), hidden = UUID()
        let visible = [MapPostInlineBubble(offset: 2, memberIds: [a]), .init(offset: 2, memberIds: [c, b])]
        #expect(BackendStore.inlineMemberIDs(in: visible, at: 2, matching: [a, hidden]) == [a])
        #expect(BackendStore.inlineMemberIDs(in: visible, at: 2, matching: [c, b]) == [c, b])
        #expect(BackendStore.inlineMemberIDs(in: visible, at: 2, matching: [hidden]).isEmpty)
        #expect(BackendStore.inlineMemberIDs(in: visible, at: 3, matching: [a]).isEmpty)
        #expect(BackendStore.inlineMemberIDs(in: visible, at: 2, matching: [a, b]) == [a])
    }
}
