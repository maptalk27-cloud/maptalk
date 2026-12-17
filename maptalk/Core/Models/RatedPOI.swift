import Foundation

/// A small, text-only palette. These express a visit, not a place rating.
nonisolated enum POICustomFeeling {
    static let choices = ["🫠", "🥹", "😂", "😎", "🥱", "🤯", "🤤", "🤩", "🥲", "😌", "🙃", "🫶",
                          "☕️", "🍜", "🌧️", "🌅", "✨", "💀"]
    private static let supported = Set(choices)

    static func normalized(_ value: String?) -> String? {
        guard let value, supported.contains(value) else { return nil }
        return value
    }
}

enum VisitTag: String, CaseIterable, Codable, Hashable {
    case dine
    case social
    case date
    case unwind
    case premium
    case explore
    case entertainment
    case express
    case study
    case detour

    var displayName: String {
        switch self {
        case .dine:
            return "Dining"
        case .social:
            return "Social"
        case .date:
            return "Date Night"
        case .unwind:
            return "Unwind"
        case .premium:
            return "Premium"
        case .explore:
            return "Explore"
        case .entertainment:
            return "Entertainment"
        case .express:
            return "Express"
        case .study:
            return "Study"
        case .detour:
            return "Detour"
        }
    }

    var emoji: String {
        switch self {
        case .dine:
            return "🍽️"
        case .social:
            return "🗣️"
        case .date:
            return "💞"
        case .unwind:
            return "🌿"
        case .premium:
            return "💎"
        case .explore:
            return "🧭"
        case .entertainment:
            return "🎉"
        case .express:
            return "🎨"
        case .study:
            return "📚"
        case .detour:
            return "🚶"
        }
    }
}

struct RatedPOI: Identifiable, Hashable {
    enum Endorsement: String, Codable, Hashable {
        case hype
        case solid
        case meh
        case questionable
    }

    struct Media: Identifiable, Hashable {
        enum Kind: Hashable {
            case photo(URL)
            case video(url: URL, poster: URL?)
        }

        let id: UUID
        var kind: Kind

        init(id: UUID = UUID(), kind: Kind) {
            self.id = id
            self.kind = kind
        }
    }

    struct CheckIn: Identifiable, Hashable {
        let id: UUID
        let userId: UUID
        var createdAt: Date
        var endorsement: Endorsement?
        var media: [Media]
        var tag: VisitTag?
        var publishedAt: Date?
        var comment: String?
        var customEmoji: String?
        /// The audience chosen for this specific visit; nil means not known.
        var ownerOnly: Bool?
        func isPrivate(to ownerID: UUID?) -> Bool {
            ownerOnly == true && userId == ownerID
        }
        /// Server-resolved calendar day at the place, independent of the viewer.
        var visitDay: String?
        var activityDate: Date { publishedAt ?? createdAt }

        init(
            id: UUID = UUID(),
            userId: UUID,
            createdAt: Date = .init(),
            endorsement: Endorsement? = nil,
            media: [Media] = [],
            tag: VisitTag? = nil,
            publishedAt: Date? = nil,
            comment: String? = nil,
            visitDay: String? = nil,
            customEmoji: String? = nil,
            ownerOnly: Bool? = nil
        ) {
            self.id = id
            self.userId = userId
            self.createdAt = createdAt
            self.endorsement = endorsement
            self.media = media
            self.tag = tag
            self.publishedAt = publishedAt
            self.comment = comment
            self.visitDay = visitDay
            self.customEmoji = endorsement == nil ? POICustomFeeling.normalized(customEmoji) : nil
            self.ownerOnly = ownerOnly
        }
    }

    struct Comment: Identifiable, Hashable {
        enum Content: Hashable {
            case text(String)
            case photo(URL)
            case video(url: URL, poster: URL?)
        }

        let id: UUID
        let userId: UUID
        var content: Content
        var createdAt: Date

        init(id: UUID = UUID(), userId: UUID, content: Content, createdAt: Date = .init()) {
            self.id = id
            self.userId = userId
            self.content = content
            self.createdAt = createdAt
        }
    }

    struct TagStat: Identifiable, Hashable {
        let tag: VisitTag
        var count: Int

        var id: VisitTag { tag }
    }

    struct EndorsementSummary: Hashable {
        var hype: Int
        var solid: Int
        var meh: Int
        var questionable: Int
    }

    let poi: POI
    var highlight: String?
    var secondary: String?
    var media: [Media]
    var checkIns: [CheckIn]
    var comments: [Comment]
    var endorsements: EndorsementSummary
    var tags: [TagStat]
    var isFavoritedByCurrentUser: Bool
    var favoritesCount: Int

    var id: UUID { poi.id }

    /// An unrated visit does not invent a vote or erase an earlier real rating.
    /// Count only each person's latest rated visit to this place.
    mutating func refreshEndorsementSummary() {
        var seen = Set<UUID>()
        var summary = EndorsementSummary(hype: 0, solid: 0, meh: 0, questionable: 0)
        for visit in checkIns.sorted(by: { $0.activityDate == $1.activityDate
            ? $0.id.uuidString < $1.id.uuidString : $0.activityDate > $1.activityDate }) {
            guard let endorsement = visit.endorsement, seen.insert(visit.userId).inserted else { continue }
            switch endorsement {
            case .hype: summary.hype += 1
            case .solid: summary.solid += 1
            case .meh: summary.meh += 1
            case .questionable: summary.questionable += 1
            }
        }
        endorsements = summary
    }
}
