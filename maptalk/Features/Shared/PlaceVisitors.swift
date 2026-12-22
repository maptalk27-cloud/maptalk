import SwiftUI

private struct PlaceDiscussionHeader: View {
    @Environment(\.postCardPalette) private var palette
    var count = 0
    var composing = false
    var toggle: (() -> Void)?

    var body: some View {
        HStack(spacing: 7) {
            Text("Comments").font(.subheadline.weight(.semibold)).foregroundStyle(palette.primary)
            if count > 0 { Text("\(count)").font(.subheadline.monospacedDigit()) }
            Spacer()
            POICardActionButton(symbol: composing ? "xmark" : "bubble.left",
                label: composing ? "Close comment field" : "Write a comment",
                size: composing ? 15 : 21, action: toggle)
                .foregroundStyle(palette.primary)
                .padding(.vertical, -10)
        }
    }
}

private struct PlaceDiscussion: View {
    @Environment(\.postCardPalette) private var palette
    @ObservedObject var store: BackendStore
    let placeID: UUID
    let me: User
    @State private var sending = false
    @State private var failed = false
    @State private var draft = ""
    private enum Composer: Equatable { case comment, reply(UUID) }
    @State private var composer: Composer?
    @State private var openThreads: Set<UUID> = []
    @FocusState private var commentFocused: Bool

    var body: some View {
        discussion
            .disabled(sending)
            .task(id: placeID) {
                do { try await store.loadComments(for: .place(placeID)) }
                catch is CancellationError {}
                catch { if !Task.isCancelled { failed = true } }
            }
            .alert("Couldn’t update comments", isPresented: $failed) { Button("OK") {} }
    }

    private var discussion: some View {
        let visible = store.comments(for: .place(placeID))
        let people = Dictionary(visible.compactMap { item in
            store.user(for: item.userId).map { (item.userId, $0) }
        }, uniquingKeysWith: { first, _ in first }).merging([me.id: me]) { _, me in me }
        let threads = Dictionary(grouping: visible, by: \.rootID)
        let roots = (threads[nil] ?? []).reversed().filter { $0.deleted != true || threads[$0.id] != nil }
        let count = roots.reduce(0) { $0 + ($1.deleted == true ? 0 : 1) + (threads[$1.id]?.count ?? 0) }
        return LazyVStack(alignment: .leading, spacing: 16) {
            PlaceDiscussionHeader(count: count, composing: composer == .comment) {
                composer = composer == .comment ? nil : .comment
            }
            if composer == .comment { editor() }
            ForEach(roots) { root in
                let replies = threads[root.id] ?? []
                let open = openThreads.contains(root.id)
                VStack(alignment: .leading, spacing: 12) {
                    commentRow(root, people: people)
                    if !replies.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(replies.prefix(open ? replies.count : 2)) { reply in
                                commentRow(reply, people: people)
                            }
                            if replies.count > 2 {
                                Button(open ? "Show fewer replies" : "View all \(replies.count) replies") {
                                    if open {
                                        openThreads.remove(root.id)
                                        if case let .reply(id) = composer, replies.dropFirst(2).contains(where: { $0.id == id }) {
                                            composer = nil
                                        }
                                    } else { openThreads.insert(root.id) }
                                }
                                .font(.caption.weight(.medium)).padding(.vertical, 4)
                            }
                        }
                        .padding(.leading, 52)
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(palette == .black ? 0.052 : 0.034),
                            in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            }
        }
    }

    private func name(_ user: User) -> String { user.id == me.id ? "You" : user.handle }

    @ViewBuilder private func commentRow(_ comment: BackendComment, people: [UUID: User]) -> some View {
        if comment.deleted != true, let author = people[comment.userId] {
            let isReply = comment.rootID != nil
            Button {
                composer = .reply(comment.id)
                commentFocused = true
            } label: {
                HStack(alignment: .top, spacing: 10) {
                    PlainProfileAvatar(user: author, size: isReply ? 28 : 42)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 4) {
                            Text(name(author)).fontWeight(.semibold).foregroundStyle(palette.primary)
                            if let id = comment.replyingTo, let target = people[id] {
                                Text("→ \(name(target))")
                            }
                            Spacer(minLength: 2)
                            Text(comment.createdAt.formatted(.relative(presentation: .named))).font(.caption2)
                        }
                        .lineLimit(1)
                        Text(comment.text).foregroundStyle(palette.primary).fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.subheadline).multilineTextAlignment(.leading)
                }
                .contentShape(Rectangle())
            }
            .accessibilityHint("Reply to \(name(author))")
            .contextMenu {
                if author.id == me.id {
                    Button("Delete", systemImage: "trash", role: .destructive) { delete(comment) }
                }
            }
            if composer == .reply(comment.id) { editor(replyingTo: comment, name: name(author)) }
        } else {
            Text("Comment deleted").font(.subheadline)
        }
    }

    private func editor(replyingTo target: BackendComment? = nil, name: String = "") -> some View {
        HStack {
            TextField(target == nil ? "Write a comment…" : "Reply to \(name)…", text: $draft)
                .font(.subheadline).foregroundStyle(palette.primary)
                .focused($commentFocused)
                .onAppear { commentFocused = true }
                .submitLabel(.send)
                .onSubmit {
                    let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { return }
                    let root = target?.rootID ?? target?.id
                    perform {
                        try await store.addComment(to: .place(placeID), text: text, requestID: UUID(), replyTo: target?.id)
                        if let root { openThreads.insert(root) }
                        draft = ""
                        composer = nil
                        if target != nil { try await store.loadComments(for: .place(placeID)) }
                    }
                }
            if target != nil {
                Button { composer = nil } label: {
                    Image(systemName: "xmark").font(.caption).frame(width: 28, height: 44)
                }.accessibilityLabel("Cancel reply")
            }
        }
        .padding(.horizontal, 14).frame(minHeight: 44)
        .background(Color.primary.opacity(0.065), in: Capsule())
    }

    private func delete(_ comment: BackendComment) {
        guard comment.userId == me.id else { return }
        if composer == .reply(comment.id) { composer = nil }
        perform { try await store.deletePlaceComment(comment.id, at: placeID) }
    }

    private func perform(_ work: @escaping @MainActor () async throws -> Void) {
        guard !sending else { return }
        sending = true
        Task {
            defer { sending = false }
            do { try await work() }
            catch is CancellationError {}
            catch { failed = true }
        }
    }
}

struct PlaceMetrics {
    static let emoji: [RatedPOI.Endorsement: String] = [.hype: "😍", .solid: "🙂", .meh: "😐", .questionable: "🙁"]
    let visitors: Int
    let totalVisits: Int
    let returned: Int
    let feelings: [(emoji: String, count: Int)]

    init(mine: RatedPOI.CheckInPerson?, overview: BackendPlaceOverview?) {
        let days = (overview?.friends.map(\.visits) ?? []) + [mine?.visitDayCount ?? 0]
        visitors = days.count - 1
        totalVisits = days.reduce(0, +)
        returned = days.count { $0 > 1 }
        var counts: [String: Int] = [:]
        func add(_ emoji: String?, _ rating: RatedPOI.Endorsement?, _ count: Int) {
            if let value = emoji ?? rating.flatMap({ Self.emoji[$0] }) { counts[value, default: 0] += count }
        }
        for visit in mine?.checkIns ?? [] { add(visit.customEmoji, visit.endorsement, 1) }
        for item in overview?.feelings ?? [] {
            add(item.emoji, item.endorsement.flatMap(RatedPOI.Endorsement.init(rawValue:)), item.count)
        }
        feelings = counts.map { (emoji: $0.key, count: $0.value) }
            .sorted { $0.count == $1.count ? $0.emoji < $1.emoji : $0.count > $1.count }
    }
}

struct PlaceVisitors: View {
    @Environment(\.postCardPalette) private var palette
    let me: User
    let friends: [User]
    let metrics: PlaceMetrics
    let myVisitCount: Int
    let unread: Set<UUID>
    let active: Set<UUID>
    let expanded: Bool
    let expand: (() -> Void)?
    let showHistory: () -> Void
    let select: (User) -> Void
    let store: BackendStore?
    let placeID: UUID
    let transition: Namespace.ID

    var body: some View {
        VStack(alignment: .leading, spacing: expanded ? 24 : 20) {
            visitorSummary.frame(minHeight: expanded ? 0 : 97, alignment: .top)
            if expanded {
                if metrics.totalVisits > 0 { metricsPanel }
                if let store { PlaceDiscussion(store: store, placeID: placeID, me: me) }
                else { PlaceDiscussionHeader() }
            } else if !metrics.feelings.isEmpty {
                Button { expand?() } label: {
                    PlaceMoodRow(metrics: metrics)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12).padding(.vertical, 9)
                        .background(Color.primary.opacity(0.045),
                                    in: RoundedRectangle(cornerRadius: 17, style: .continuous))
                }.accessibilityHint("Show place details")
            }
        }
        .foregroundStyle(palette.secondary)
        .buttonStyle(.plain)
    }

    private var visitorSummary: some View {
        VStack(spacing: 30) {
            HStack(alignment: !expanded ? .top : .bottom, spacing: 6) {
                myVisits
                if expanded && myVisitCount > 0 {
                    Button(action: showHistory) {
                        HStack(spacing: 5) {
                            Text("History").font(.subheadline.weight(.medium))
                            Image(systemName: "chevron.right").font(.caption2.bold())
                        }
                        .padding(.horizontal, 8).frame(height: 44).contentShape(Rectangle())
                    }
                    .frame(height: 68)
                }
                Spacer(minLength: 2)
                if !expanded && !friends.isEmpty {
                    VStack(spacing: 9) {
                        HStack(spacing: 12) {
                            ForEach(friends.prefix(3)) { friend in
                                visitor(friend, size: 56)
                                    .frame(width: 56, height: 68)
                            }
                        }
                        Button { expand?() } label: {
                            HStack(spacing: 5) {
                                countLabel
                                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                            }
                            .frame(maxWidth: .infinity, minHeight: 20)
                            .contentShape(Rectangle())
                        }
                    }
                    .frame(maxWidth: 228)
                }
            }
            if expanded && !friends.isEmpty {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 17) {
                    ForEach(friends) { friend in
                        VStack(spacing: 6) {
                            visitor(friend, size: 54).frame(height: 62)
                            Text(friend.handle).font(.caption.weight(.medium))
                                .foregroundStyle(palette.primary).lineLimit(1)
                        }
                    }
                }
            }
        }
    }

    private var metricsPanel: some View {
        let stats = metrics
        let friends = stats.visitors == 1 ? "1 Friend" : "\(stats.visitors) Friends"
        let visits = stats.totalVisits == 1 ? "1 Total Visit" : "\(stats.totalVisits) Total Visits"
        return VStack(alignment: .leading, spacing: 12) {
            if !stats.feelings.isEmpty {
                PlaceMoodRow(metrics: stats)
            }
            Text("\(friends)  ·  \(visits)  ·  \(stats.returned) Returned")
                .font(.footnote.weight(.medium))
                .foregroundStyle(Color.primary.opacity(0.64))
                .lineLimit(1).minimumScaleFactor(0.85)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color.primary.opacity(palette == .black ? 0.052 : 0.034),
                    in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private var countLabel: some View {
        HStack(spacing: 5) {
            Text(friends.count == 1 ? "1 friend visited" : "\(friends.count) friends visited")
        }.font(.caption.weight(.medium)).lineLimit(1).minimumScaleFactor(0.9)
    }

    private func visitor(_ friend: User, size: CGFloat) -> some View {
        Button { select(friend) } label: {
            PlainProfileAvatar(user: friend, size: size)
                .matchedTransitionSource(id: ExperienceDetailView.POIRecentSharersRow.TransitionID(placeID: placeID, userID: friend.id), in: transition)
                .overlay {
                    if unread.contains(friend.id) {
                        StoryStatusCircleRing(diameter: size + 7, isUnseen: true, unreadLineWidth: 2, unreadShadowRadius: 2)
                    }
                }.frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }.accessibilityLabel(active.contains(friend.id) ? "Watch \(friend.handle)" : "View \(friend.handle)’s profile")
    }

    private var myPortrait: some View {
        PlainProfileAvatar(user: me, size: 68)
            .matchedTransitionSource(id: ExperienceDetailView.POIRecentSharersRow.TransitionID(placeID: placeID, userID: me.id), in: transition)
            .opacity(myVisitCount == 0 ? 0.42 : 1)
            .overlay {
                if unread.contains(me.id) {
                    Circle().strokeBorder(Theme.unreadRingGradient, lineWidth: 2)
                        .frame(width: 76, height: 76)
                }
            }
    }

    private var countedPortrait: some View {
        myPortrait
            .overlay(alignment: .bottomTrailing) {
                if myVisitCount > 0 {
                    Text("\(myVisitCount)").font(.caption2.bold())
                        .foregroundStyle(.white)
                        .frame(width: 23, height: 20)
                        .background(Color(white: 0.15), in: Capsule())
                        .overlay(Capsule().strokeBorder(.white.opacity(0.25)))
                        .offset(x: 4, y: 2)
                }
            }
    }

    private var myVisits: some View {
        let canPlayMine = active.contains(me.id)
        return Button { select(me) } label: {
            VStack(spacing: 9) {
                countedPortrait
                if myVisitCount == 0 {
                    Text(!expanded ? "Not visited" : "Not yet")
                        .font(.caption.weight(.semibold)).foregroundStyle(palette.primary)
                        .lineLimit(1).minimumScaleFactor(0.85)
                }
            }.frame(width: expanded && myVisitCount > 0 ? 84 : 76)
        }
        .allowsHitTesting(canPlayMine)
        .accessibilityLabel(canPlayMine ? "Play my memories" : "\(myVisitCount) visits")
        .accessibilityRemoveTraits(canPlayMine ? [] : .isButton)
    }

}

struct PlaceMoodRow: View {
    @Environment(\.postCardPalette) private var palette
    let metrics: PlaceMetrics

    var body: some View {
        let ink = palette.primary
        return MoodFlow {
            ForEach(metrics.feelings, id: \.emoji) { feeling in
                HStack(spacing: 4) {
                    Text(feeling.emoji).font(.system(size: 16))
                    Text("\(feeling.count)")
                }
                .padding(.horizontal, 7).frame(height: 30)
            }
        }
        .font(.system(size: 12, weight: .medium).monospacedDigit())
        .foregroundStyle(ink.opacity(0.78))
    }

    private struct MoodFlow: Layout {
        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            arrange(subviews, width: proposal.width ?? .infinity)
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            _ = arrange(subviews, width: bounds.width, origin: bounds.origin)
        }

        private func arrange(_ items: Subviews, width: CGFloat, origin: CGPoint? = nil) -> CGSize {
            var x: CGFloat = 0, y: CGFloat = 0
            for item in items {
                let w = item.sizeThatFits(.unspecified).width
                if x > 0 && x + w > width {
                    x = 0
                    y += 36
                }
                if let origin {
                    item.place(at: CGPoint(x: origin.x + x, y: origin.y + y), anchor: .topLeading, proposal: .unspecified)
                }
                x += w + 4
            }
            return CGSize(width: width.isFinite ? width : max(0, x - 4), height: y + 30)
        }
    }
}
