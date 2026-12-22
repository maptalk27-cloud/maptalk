import SwiftUI

extension RealPost {
    /// Feed and archive cards use the same first-publication clock. A memory
    /// that has never been published falls back to its original saved time.
    var cardDisplayDate: Date { activityDate }
}

// MARK: - Content data

extension ExperienceDetailView {
    func contentData(for mode: Mode) -> ContentData {
        switch mediaResolvedMode(mode) {
        case let .real(source, user):
            var real = source
            if let edit = editedCaptions[real.id] {
                real.message = RealPost.readerMessage(title: edit.title, body: edit.body)
                real.albumTitle = edit.title
                real.albumBody = edit.body
            }
            let accent = accentColor(for: real.visibility)
            let gradient = gradient(for: real.visibility)
            let badges = makeRealBadges(for: real)
            let message = real.message?.trimmingCharacters(in: .whitespacesAndNewlines)
            let highlight = highlightText(for: real, message: message)
            let secondary = secondaryText(for: real)
            let friendLikes = real.likes.compactMap { userId -> FriendEngagement? in
                guard let user = userProvider(userId) else { return nil }
                return FriendEngagement(
                    id: userId,
                    userId: userId,
                    kind: .like,
                    user: user,
                    message: "Reacted to this drop.",
                    badge: nil,
                    timestamp: nil,
                    replies: [],
                    endorsement: nil
                )
            }
            let friendComments = real.comments.compactMap { comment -> FriendEngagement? in
                guard let user = userProvider(comment.userId) else { return nil }
                let replies = comment.replies.compactMap { reply -> FriendEngagement? in
                    guard let replyUser = userProvider(reply.userId) else { return nil }
                    return FriendEngagement(
                        id: reply.id,
                        userId: reply.userId,
                        kind: .comment,
                        user: replyUser,
                        message: reply.text,
                        badge: nil,
                        timestamp: reply.createdAt,
                        replies: [],
                        endorsement: nil
                    )
                }
                return FriendEngagement(
                    id: comment.id,
                    userId: comment.userId,
                    kind: .comment,
                    user: user,
                    message: comment.text,
                    badge: nil,
                    timestamp: comment.createdAt,
                    replies: replies,
                    endorsement: nil
                )
            }
            let hero = HeroSectionModel(
                real: real,
                user: user,
                displayNameOverride: nil,
                avatarCategory: nil,
                suppressContent: false
            )
            return ContentData(
                hero: hero,
                journey: nil,
                badges: badges,
                story: nil,
                highlights: HighlightsSectionModel(
                    title: user?.handle ?? "Shared Real",
                    subtitle: "Posted \(real.cardDisplayDate.formatted(.relative(presentation: .named)))",
                    highlight: highlight,
                    secondary: secondary
                ),
                engagement: EngagementSectionModel(
                    friendLikesIconName: "heart",
                    friendLikesTitle: "Friend Likes",
                    friendLikes: friendLikes,
                    friendCommentsTitle: "Friend Comments",
                    friendComments: friendComments,
                    friendRatingsTitle: "Friend Ratings",
                    friendRatings: [],
                    storyContributors: []
                ),
                poiInfo: nil,
                poiStats: nil,
                accentColor: accent,
                backgroundGradient: gradient,
                recentSharers: []
            )
        case let .poi(rated):
            let accent = rated.poi.category.accentColor
            let friendCheckIns = checkInEngagements(for: rated)
            let friendComments = poiCommentEngagements(for: rated)
            let endorsementBadges = Self.poiEndorsementBadges(for: rated)
            let tagBadges = poiBadgeStrings(for: rated)
            let stories = poiStoryContributors(for: rated)
            let gallery = galleryItems(for: rated)
            let recentSharers = stories.filter { contributor in
                Date().timeIntervalSince(contributor.mostRecent) < StoryReadKeys.freshWindow
            }
            return ContentData(
                hero: nil,
                journey: nil,
                badges: tagBadges,
                story: gallery.isEmpty ? nil : StorySectionModel(galleryItems: gallery),
                highlights: HighlightsSectionModel(
                    title: "",
                    subtitle: nil,
                    highlight: nil,
                    secondary: nil
                ),
                engagement: EngagementSectionModel(
                    friendLikesIconName: "shoeprints.fill",
                    friendLikesTitle: "Friend Check-ins",
                    friendLikes: friendCheckIns,
                    friendCommentsTitle: "Friend Notes",
                    friendComments: friendComments,
                    friendRatingsTitle: "Endorsements",
                    friendRatings: [],
                    storyContributors: stories
                ),
                poiInfo: POIInfoModel(
                    name: rated.poi.name,
                    category: rated.poi.category,
                    endorsementBadges: endorsementBadges,
                    directionsDestination: MapDirectionsDestination(name: rated.poi.name,
                                                                     coordinate: rated.poi.coordinate),
                    placeID: rated.id
                ),
                poiStats: POIStatsModel(
                    checkIns: isOwnerPlaceHistory ? (rated.checkInPeople().first?.visitDayCount ?? 0) : rated.checkInPersonCount,
                    comments: isOwnerPlaceHistory ? friendComments.count : rated.comments.count,
                    favorites: rated.favoritesCount,
                    endorsements: rated.endorsements,
                    commentTarget: isOwnerPlaceHistory ? nil : .place(rated.id),
                    showsFavorites: !isOwnerPlaceHistory
                ),
                accentColor: accent,
                backgroundGradient: [Color.black, accent.opacity(0.25)],
                recentSharers: recentSharers
            )
        case let .road(road):
            return .init(hero: nil, journey: nil, badges: [], story: nil,
                highlights: .init(title: road.title, subtitle: nil, highlight: nil, secondary: nil),
                engagement: .init(friendLikesIconName: "heart", friendLikesTitle: "", friendLikes: [],
                    friendCommentsTitle: "", friendComments: [], friendRatingsTitle: "", friendRatings: [],
                    storyContributors: []), poiInfo: nil, poiStats: nil, accentColor: .teal,
                backgroundGradient: [.black], recentSharers: [])
        case let .journey(journey):
            let accent = Theme.neonPrimary
            let user = userProvider(journey.userId)
            let journeyGradient = [Color.black, accent.opacity(0.2)]
            let friendLikes = journey.likes.compactMap { userId -> FriendEngagement? in
                guard let user = userProvider(userId) else { return nil }
                return FriendEngagement(
                    id: userId,
                    userId: userId,
                    kind: .like,
                    user: user,
                    message: "Reacted to this journey.",
                    badge: nil,
                    timestamp: nil,
                    replies: [],
                    endorsement: nil
                )
            }
            let friendComments = journey.comments.compactMap { comment -> FriendEngagement? in
                guard let user = userProvider(comment.userId) else { return nil }
                return FriendEngagement(
                    id: comment.id,
                    userId: comment.userId,
                    kind: .comment,
                    user: user,
                    message: comment.text,
                    badge: nil,
                    timestamp: comment.createdAt,
                    replies: [],
                    endorsement: nil
                )
            }
            return ContentData(
                hero: nil,
                journey: JourneyCardModel(journey: journey, user: user),
                badges: [],
                story: nil,
                highlights: HighlightsSectionModel(
                    title: journey.title,
                    subtitle: "Journey",
                    highlight: nil,
                    secondary: nil
                ),
                engagement: EngagementSectionModel(
                    friendLikesIconName: "heart",
                    friendLikesTitle: "Friend Likes",
                    friendLikes: friendLikes,
                    friendCommentsTitle: "Friend Comments",
                    friendComments: friendComments,
                    friendRatingsTitle: "Friend Ratings",
                    friendRatings: [],
                    storyContributors: []
                ),
                poiInfo: nil,
                poiStats: nil,
                accentColor: accent,
                backgroundGradient: journeyGradient,
                recentSharers: []
            )
        }
    }

    func highlightText(for real: RealPost, message: String?) -> String? {
        PostCaption.visibleText(message)
    }

    func secondaryText(for real: RealPost) -> String {
        let base = "Visibility • \(real.visibility.displayName)"
        guard let descriptor = Self.mediaDescriptor(for: real) else {
            return base
        }
        return "\(base) · \(descriptor)"
    }

    func browsingPOISelection(for ratedPOI: RatedPOI) -> POIStorySelection? {
        let ratedPOI = liveMediaHydrationEnabled
            ? Self.mergingMedia(into: ratedPOI, from: hydratedPlaces[ratedPOI.id]) : ratedPOI
        guard ratedPOI.id != poiOverviewID,
              ratedPOI.id != personalPOIOverviewID,
              let ownerID = poiBrowsingUserID else {
            return nil
        }
        if usesUpdatedPOIStyle {
            let slices = personalPOISlices(for: ratedPOI)
            guard let index = PersonalPOISliceSequence.index(in: slices,
                retaining: personalPOISliceCursor ?? personalPOICursors[ratedPOI.id]) else { return nil }
            return slices[index].selection
        }
        guard let visit = ratedPOI.checkInPeople().first(where: { $0.userID == ownerID })?.latest else { return nil }
        // A location-only visit stays location-only. Never borrow a previous
        // visit's photo, another person's media, or apply active-feed expiry.
        return POIStorySelection(checkIn: visit, media: visit.media.first)
    }

    func personalPOISlices(for ratedPOI: RatedPOI) -> [PersonalPOISliceSequence.Slice] {
        guard let ownerID = poiBrowsingUserID else { return [] }
        let place = liveMediaHydrationEnabled
            ? Self.mergingMedia(into: ratedPOI, from: hydratedPlaces[ratedPOI.id]) : ratedPOI
        return PersonalPOISliceSequence.slices(in: place, ownerID: ownerID,
            metadataMediaIDs: personalPOIMediaMetadata(for: place, ownerID: ownerID))
    }

    private func compactPOISelection(for ratedPOI: RatedPOI) -> POIStorySelection? {
        poiStorySelection ?? (isExpanded && !usesUpdatedPOIStyle ? nil : browsingPOISelection(for: ratedPOI))
    }

    func galleryItems(for ratedPOI: RatedPOI) -> [MediaDisplayItem] {
        if let selection = compactPOISelection(for: ratedPOI) {
            return selection.media.map { [mediaDisplayItem($0)] } ?? []
        }
        return ratedPOI.media.map(mediaDisplayItem)
    }

    /// Only the media/people interaction is scoped. Counts, comments, category
    /// and endorsements continue to describe the original shared place.
    func poiStoryCheckIns(for ratedPOI: RatedPOI) -> [RatedPOI.CheckIn] {
        guard let selection = compactPOISelection(for: ratedPOI) else { return ratedPOI.checkIns }
        var visit = selection.checkIn
        visit.media = selection.media.map { [$0] } ?? []
        return [visit]
    }

    func mediaDisplayItem(_ media: RatedPOI.Media) -> MediaDisplayItem {
        switch media.kind {
        case let .photo(url):
            return MediaDisplayItem(content: .photo(url))
        case let .video(url, poster):
            return MediaDisplayItem(content: .video(url: url, poster: poster, metadata: nil))
        }
    }

    func poiBadgeStrings(for ratedPOI: RatedPOI) -> [String] {
        ratedPOI.tags.map { "\($0.tag.emoji) \($0.tag.displayName) · \($0.count)" }
    }

    static func poiEndorsementBadges(for ratedPOI: RatedPOI) -> [EndorsementBadge] {
        let summary = ratedPOI.endorsements
        let entries: [(RatedPOI.Endorsement, Int)] = [
            (.hype, summary.hype),
            (.solid, summary.solid),
            (.meh, summary.meh),
            (.questionable, summary.questionable)
        ]
        return entries.compactMap { endorsement, count in
            guard count > 0 else { return nil }
            return EndorsementBadge(
                iconName: Self.endorsementIconName(for: endorsement),
                count: count,
                tint: Self.endorsementColor(for: endorsement)
            )
        }
    }

    func poiStoryContributors(for ratedPOI: RatedPOI) -> [POIStoryContributor] {
        let isStoryEligibleMedia: (RatedPOI.Media) -> Bool = { media in
            switch media.kind {
            case .photo, .video:
                return true
            }
        }

        let mediaCheckIns = poiStoryCheckIns(for: ratedPOI).filter { checkIn in
            checkIn.media.contains(where: isStoryEligibleMedia)
        }
        guard mediaCheckIns.isEmpty == false else { return [] }

        let grouped = Dictionary(grouping: mediaCheckIns, by: { $0.userId })
        let contributors: [POIStoryContributor] = grouped.compactMap { userId, entries -> POIStoryContributor? in
            let sortedEntries = entries.sorted {
                if $0.activityDate != $1.activityDate { return $0.activityDate > $1.activityDate }
                return $0.id.uuidString < $1.id.uuidString
            }
            let items: [POIStoryContributor.Item] = sortedEntries.flatMap { checkIn in
                checkIn.media.compactMap { media -> POIStoryContributor.Item? in
                    guard isStoryEligibleMedia(media) else { return nil }
                    return POIStoryContributor.Item(
                        id: media.id,
                        media: mediaDisplayItem(media),
                        timestamp: checkIn.activityDate,
                        readKey: StoryReadKeys.poiStoryPage(
                            poiId: ratedPOI.id,
                            checkInId: checkIn.id,
                            mediaId: media.id,
                            timestamp: checkIn.activityDate
                        )
                    )
                }
            }
            guard items.isEmpty == false else { return nil }
            let mostRecent = sortedEntries.map(\.activityDate).max() ?? Date()
            return POIStoryContributor(
                id: userId,
                userId: userId,
                user: userProvider(userId),
                items: items,
                mostRecent: mostRecent
            )
        }

        return contributors.sorted {
            if $0.mostRecent != $1.mostRecent { return $0.mostRecent > $1.mostRecent }
            return $0.userId.uuidString < $1.userId.uuidString
        }
    }

    func checkInEngagements(for ratedPOI: RatedPOI) -> [FriendEngagement] {
        var peopleSource = ratedPOI
        peopleSource.checkIns = poiStoryCheckIns(for: ratedPOI)
        return peopleSource.checkInPeople().map { person in
            let checkIn = person.latest
            let endorsement = checkIn.endorsement
            let kind: FriendEngagement.Kind = endorsement == nil ? .like : .rating
            return FriendEngagement(
                id: person.userID,
                userId: checkIn.userId,
                kind: kind,
                user: userProvider(checkIn.userId),
                message: checkIn.comment ?? endorsementMessage(for: endorsement),
                badge: nil,
                timestamp: checkIn.activityDate,
                replies: [],
                endorsement: checkIn.endorsement,
                customEmoji: checkIn.customEmoji
            )
        }
    }

    func poiCommentEngagements(for ratedPOI: RatedPOI) -> [FriendEngagement] {
        // Authored feedback stays attached to its visible visit. Reuse the
        // existing notes display without creating an unrelated place comment.
        let visitNotes: [FriendEngagement] = poiStoryCheckIns(for: ratedPOI).compactMap { visit in
            guard let text = visit.comment, !text.isEmpty else { return nil }
            return FriendEngagement(
                id: visit.id,
                userId: visit.userId,
                kind: .comment,
                user: userProvider(visit.userId),
                message: text,
                badge: nil,
                timestamp: visit.activityDate,
                replies: [],
                endorsement: visit.endorsement,
                customEmoji: visit.customEmoji
            )
        }
        return visitNotes + ratedPOI.comments.map { comment in
            FriendEngagement(
                id: comment.id,
                userId: comment.userId,
                kind: .comment,
                user: userProvider(comment.userId),
                message: commentMessage(for: comment.content),
                badge: nil,
                timestamp: comment.createdAt,
                replies: [],
                endorsement: nil
            )
        }
    }

    func commentMessage(for content: RatedPOI.Comment.Content) -> String {
        switch content {
        case let .text(text):
            return text
        case .photo:
            return "Shared a photo"
        case .video:
            return "Shared a video"
        }
    }

    func endorsementMessage(for endorsement: RatedPOI.Endorsement?) -> String {
        guard let endorsement else { return "Checked in" }
        switch endorsement {
        case .hype:
            return "Loved this spot"
        case .solid:
            return "Liked this spot"
        case .meh:
            return "Thought it was okay"
        case .questionable:
            return "Not for them"
        }
    }

    func makeRealBadges(for real: RealPost) -> [String] {
        let expiry = real.expiresAt.formatted(.relative(presentation: .named))
        var badges = [real.visibility.displayName, "Expires \(expiry)"]

        if real.metrics.likeCount > 0 {
            badges.append("❤️ \(Self.formatCount(real.metrics.likeCount))")
        }
        if real.metrics.commentCount > 0 {
            badges.append("💬 \(Self.formatCount(real.metrics.commentCount))")
        }

        return badges
    }

    func accentColor(for visibility: RealPost.Visibility) -> Color {
        switch visibility {
        case .publicAll:
            return Theme.neonPrimary
        case .friendsOnly:
            return Theme.neonAccent
        case .anonymous:
            return Theme.neonWarning
        case .privateOnly:
            return Color.white.opacity(0.82)
        }
    }

    func gradient(for visibility: RealPost.Visibility) -> [Color] {
        switch visibility {
        case .publicAll:
            return [Color.black, Theme.neonPrimary.opacity(0.25)]
        case .friendsOnly:
            return [Color.black, Theme.neonAccent.opacity(0.28)]
        case .anonymous:
            return [Color.black, Theme.neonWarning.opacity(0.28)]
        case .privateOnly:
            return [Color.black, Color.white.opacity(0.12)]
        }
    }
}

extension ExperienceDetailView {
    static func formatCount(_ value: Int) -> String {
        guard value >= 1000 else { return "\(value)" }
        let doubleValue = Double(value)
        if value >= 1_000_000 {
            return trimmedCount(doubleValue / 1_000_000) + "M"
        } else {
            return trimmedCount(doubleValue / 1_000) + "K"
        }
    }

    static func trimmedCount(_ value: Double) -> String {
        let formatted = String(format: "%.1f", value)
        if formatted.hasSuffix(".0") {
            return String(formatted.dropLast(2))
        }
        return formatted
    }

    static func endorsementIconName(for endorsement: RatedPOI.Endorsement) -> String {
        switch endorsement {
        case .hype:
            return "heart.fill"
        case .solid:
            return "hand.thumbsup.fill"
        case .meh:
            return "face.smiling.fill"
        case .questionable:
            return "questionmark.circle.fill"
        }
    }

    static func endorsementColor(for endorsement: RatedPOI.Endorsement) -> Color {
        switch endorsement {
        case .hype:
            return Theme.neonPrimary
        case .solid:
            return Theme.neonAccent
        case .meh:
            return Color.yellow.opacity(0.9)
        case .questionable:
            return Theme.neonWarning
        }
    }

    enum ExperienceSheetLayout {
        static let horizontalInset: CGFloat = 16
        static let panelHorizontalPadding: CGFloat = 0
        static let detailContentInset: CGFloat = 16
        static let engagementHorizontalInset: CGFloat = 22
    }
}
