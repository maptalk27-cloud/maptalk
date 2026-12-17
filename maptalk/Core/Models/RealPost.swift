import CoreLocation
import Foundation

struct RealPost: Identifiable, Hashable {
    /// Existing Posts without a separate title use their first nonblank caption line.
    static func titleLine(in message: String?) -> String? {
        guard let line = message?.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: \.isNewline).first else { return nil }
        return String(line).trimmingCharacters(in: .whitespaces)
    }
    enum Visibility: Hashable {
        case publicAll
        case friendsOnly
        case anonymous
        case privateOnly
    }

    struct Attachment: Identifiable, Hashable {
        struct VideoMetadata: Hashable {
            let width: Int
            let height: Int
            let duration: TimeInterval

            var aspectRatio: Double {
                guard height > 0 else { return 0 }
                return Double(width) / Double(height)
            }

            var isStandardLandscape: Bool {
                guard width > height else { return false }
                return aspectRatio >= 1.2 && aspectRatio <= 1.8
            }
        }

        enum Kind: Hashable {
            case photo(URL)
            case video(url: URL, poster: URL?)
            case emoji(String)
        }

        let id: UUID
        var kind: Kind
        var videoMetadata: VideoMetadata?

        init(id: UUID = UUID(), kind: Kind, videoMetadata: VideoMetadata? = nil) {
            self.id = id
            self.kind = kind
            self.videoMetadata = videoMetadata
        }
    }

    struct Comment: Identifiable, Hashable {
        struct Reply: Identifiable, Hashable {
            let id: UUID
            let userId: UUID
            var text: String
            var createdAt: Date

            init(id: UUID = UUID(), userId: UUID, text: String, createdAt: Date = .init()) {
                self.id = id
                self.userId = userId
                self.text = text
                self.createdAt = createdAt
            }
        }

        let id: UUID
        let userId: UUID
        var text: String
        var createdAt: Date
        var replies: [Reply]

        init(
            id: UUID = UUID(),
            userId: UUID,
            text: String,
            createdAt: Date = .init(),
            replies: [Reply] = []
        ) {
            self.id = id
            self.userId = userId
            self.text = text
            self.createdAt = createdAt
            self.replies = replies
        }
    }

    struct Metrics: Hashable {
        var likeCount: Int
        var commentCount: Int
    }

    let id: UUID
    let userId: UUID
    var center: CLLocationCoordinate2D
    var radiusMeters: CLLocationDistance
    var message: String?
    var attachments: [Attachment]
    var capsuleId: UUID? = nil
    var likes: [UUID]
    var comments: [Comment]
    var visibility: Visibility
    var createdAt: Date
    var expiresAt: Date
    var publishedAt: Date? = nil
    var locationName: String? = nil
    /// Reusable Post subject identity; never a POI check-in foreign key.
    var locationID: UUID? = nil
    var postLike: PostLikeSummary? = nil
    var inlineBubbles: [MapPostInlineBubble]? = nil
    /// With inline refs, offsets are relative to this raw body, not the display message.
    var inlineBubbleBody: String? = nil

    // Display projection only; never infer a title from a geographic label.
    var albumTitle: String? = nil
    var albumBody: String? = nil
    var activityDate: Date { publishedAt ?? createdAt }

    /// Render the same entry in the reader and on Me. Never infer a title from a
    /// place label or alter the separately stored body when publishing.
    static func readerMessage(title: String?, body: String) -> String? {
        guard let title = PostCaption.visibleText(title) else { return body.isEmpty ? nil : body }
        guard let text = PostCaption.visibleText(body) else { return title }
        return title == titleLine(in: text) ? text : title + "\n" + text
    }

    var metrics: Metrics {
        Metrics(
            likeCount: postLike?.count ?? likes.count,
            commentCount: comments.count
        )
    }

    static func == (lhs: RealPost, rhs: RealPost) -> Bool {
        lhs.id == rhs.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}
