import SwiftUI
import UIKit

enum ProfileArchiveLayout {
    nonisolated static let tabHeight: CGFloat = 44
    nonisolated static let viewport = "profile.owner.archive.viewport"
    nonisolated static let period = "profile.owner.archive.period"
    static let placeThumbnailSide: CGFloat = 60
    static func placeTitleSpacing(for kind: ProfileATrialKind, simple: Bool) -> CGFloat {
        simple || kind == .visit ? 16 : 14
    }

    // The month follows the left-hand Post. A month boundary can fall between
    // two neighbours without forcing an empty right-hand tile.
    static func postMonthRanges(_ entries: [ProfileATrialEntry], calendar: Calendar) -> [Range<Int>] {
        guard !entries.isEmpty else { return [] }
        var ranges: [Range<Int>] = []
        var start = 0
        var month = calendar.dateInterval(of: .month, for: entries[0].date)
        for left in stride(from: 2, to: entries.count, by: 2) {
            let date = entries[left].date
            if let month, date >= month.start && date < month.end { continue }
            ranges.append(start..<left)
            start = left
            month = calendar.dateInterval(of: .month, for: date)
        }
        ranges.append(start..<entries.count)
        return ranges
    }
}

extension EnvironmentValues {
    @Entry var profilePinnedArchiveHeight: CGFloat = ProfileArchiveLayout.tabHeight
}

/// The archive fits into the ordinary profile's history slot. The profile owns
/// scrolling and the map owns navigation; this view never loads a second map.
struct PersonalProfileArchive: View {
    @ObservedObject var source: ProfileATrialSource
    let isGuest: Bool
    let usesSimpleProfile: Bool
    @Binding var section: ProfileATrialKind
    @Binding var filter: ProfileATrialFilterState
    let scroll: ScrollViewProxy
    @Binding var returningPostID: String?
    @State private var highlightedPostID: String?
    @State private var visiblePostIDs: Set<String> = []
    let onOpen: (ProfileATrialEntry, [ProfileATrialEntry]) -> Void
    @Environment(\.calendar) private var calendar
    @Environment(\.profilePinnedArchiveHeight) private var pinnedHeaderHeight
    @State private var today = Calendar.current.startOfDay(for: .now)
    @State private var visitToDelete: ProfileATrialEntry?
    @State private var demoVisitToEdit: ProfileATrialEntry?
    @State private var removingIDs: Set<String> = []
    @State private var removalIssue: String?

    var body: some View {
        // Never build a guest row (including its thumbnail or its outgoing
        // queue) from a similarly named private entry.
        let kind: ProfileATrialKind = isGuest ? .post : section
        let allowed = isGuest ? source.guestEntries : (kind == .post ? source.ownerPostGrid : source.entries)
        let state = isGuest ? ProfileATrialFilterState() : filter
        let visible = state.filtered(entries: allowed, section: kind)
        LazyVStack(alignment: .leading, spacing: 0) {
            if visible.isEmpty, kind != .saved || source.savedIssue == nil {
                empty(kind, filtered: state.hasConstraints)
            }
            if usesSimpleProfile, kind == .post {
                profilePosts(visible)
            } else if kind == .post {
                ownerPosts(visible)
            } else {
                ownerTimeline(visible, kind: kind)
            }
            if !isGuest, kind == .saved {
                if let issue = source.savedIssue {
                    HStack {
                        Text(issue).foregroundStyle(.secondary)
                        Button("Try again") { Task { await source.refreshSaved() } }
                    }.font(.subheadline).padding(.vertical, 10)
                }
                if source.hasMoreSaved {
                    Button("Show more saved places") { Task { await source.loadMoreSaved() } }
                        .font(.subheadline).padding(.vertical, 12)
                }
            }
        }
        .onAppear { today = calendar.startOfDay(for: .now) }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            today = calendar.startOfDay(for: .now)
        }
        .alert(visitToDelete?.recordedRoad == nil ? "Delete this check-in?" : "Delete this recording?", isPresented: Binding(
            get: { visitToDelete != nil }, set: { if !$0 { visitToDelete = nil } }
        ), presenting: visitToDelete) { entry in
            Button(entry.recordedRoad == nil ? "Delete check-in" : "Delete recording", role: .destructive) { remove(entry) }
            Button("Cancel", role: .cancel) {}
        } message: { entry in
            if entry.recordedRoad != nil { Text("This removes the video and its road from your map.") }
            else { Text("Only this visit to \(entry.title) will be deleted. Other visits and saved places are kept.") }
        }
        .sheet(item: $demoVisitToEdit) { entry in
            if let visit = entry.checkIn { CheckInEditor(memoryID: visit.id) }
        }
        .alert("Couldn’t update your places", isPresented: Binding(
            get: { removalIssue != nil }, set: { if !$0 { removalIssue = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: { Text(verbatim: removalIssue ?? "") }
    }

    private enum Period: Hashable {
        case day(Date), month(Date), undated

        var start: Date {
            switch self {
            case .day(let date), .month(let date): date
            case .undated: .distantPast
            }
        }
        var showsRowDate: Bool {
            if case .month = self { return true }
            return false
        }
    }

    private func ownerTimeline(_ entries: [ProfileATrialEntry], kind: ProfileATrialKind) -> some View {
        let firstDay = calendar.date(byAdding: .day, value: -6, to: today) ?? today
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: today) ?? today
        var interval: DateInterval?
        var cachedComponent: Calendar.Component?
        let grouped = Dictionary(grouping: entries) { entry -> Period in
            guard entry.date != .distantPast else { return .undated }
            let date = ProfileATrialFilterState.calendarDay(entry)
            let component: Calendar.Component = date >= firstDay && date < tomorrow ? .day : .month
            if cachedComponent != component || interval.map({ date >= $0.start && date < $0.end }) != true {
                interval = calendar.dateInterval(of: component, for: date)
                cachedComponent = component
            }
            let start = interval?.start ?? date
            return component == .day ? .day(start) : .month(start)
        }
        let periods = grouped.keys.sorted { $0.start > $1.start }
        let dailyMonths = Set(periods.compactMap { period -> Date? in
            guard case let .day(day) = period else { return nil }
            return calendar.dateInterval(of: .month, for: day)?.start
        })
        return ForEach(periods, id: \.self) { period in
            let records = grouped[period] ?? []
            periodBlock(period, kind: kind, dailyMonths: dailyMonths) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(0..<((records.count + 7) / 8), id: \.self) { group in
                        placeGroup(group, entries: records, queue: entries, kind: kind, showsDate: period.showsRowDate)
                    }
                }
            }
        }
    }

    private func profilePosts(_ entries: [ProfileATrialEntry]) -> some View {
        let column = GridItem(.flexible(minimum: 0), spacing: 10, alignment: .topLeading)
        return LazyVGrid(columns: [column, column], spacing: 18) {
            ForEach(entries) { entry in
                Button { onOpen(entry, entries) } label: {
                    ProfilePostTile(entry: entry, showsLock: !isGuest && entry.isPrivate,
                                    highlighted: highlightedPostID == entry.id)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("profile-b.row." + entry.id)
                .modifier(OwnerMemoryActions(entry: entry, enabled: !isGuest))
                .id(entry.id)
                .onScrollVisibilityChange(threshold: 0.5) { visible in
                    if visible { visiblePostIDs.insert(entry.id) }
                    else { visiblePostIDs.remove(entry.id) }
                }
            }
        }
        .onChange(of: returningPostID) { _, id in
            guard let id, !visiblePostIDs.contains(id), entries.contains(where: { $0.id == id }) else { return }
            var jump = Transaction()
            jump.disablesAnimations = true
            withTransaction(jump) { scroll.scrollTo(id, anchor: .center) }
        }
        .task(id: returningPostID) {
            highlightedPostID = nil
            guard let id = returningPostID else { return }
            // Position the grid immediately, but let the map dismiss before pulsing the cover.
            do {
                try await Task.sleep(for: .milliseconds(300))
                guard returningPostID == id else { return }
                withAnimation(.smooth(duration: 0.22)) { highlightedPostID = id }
                try await Task.sleep(for: .milliseconds(280))
            } catch { return }
            guard returningPostID == id else { return }
            withAnimation(.smooth(duration: 0.46)) { highlightedPostID = nil }
            returningPostID = nil
        }
    }

    private func ownerPosts(_ entries: [ProfileATrialEntry]) -> some View {
        ForEach(ProfileArchiveLayout.postMonthRanges(entries, calendar: calendar), id: \.lowerBound) { range in
            let date = entries[range.lowerBound].date
            let period: Period = date == .distantPast ? .undated : .month(calendar.dateInterval(of: .month, for: date)?.start ?? date)
            periodBlock(period, kind: .post, dailyMonths: []) {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12, alignment: .topLeading),
                                    GridItem(.flexible(), alignment: .topLeading)], spacing: 20) {
                    ForEach(entries[range]) { entry in
                        ownerPostCell(entry) { onOpen(entry, entries) }
                    }
                }
            }
        }
    }

    private func periodTitle(_ period: Period, kind: ProfileATrialKind, dailyMonths: Set<Date>) -> Text {
        switch period {
        case .undated:
            let fallback: LocalizedStringKey = kind == .post ? "Posts" : (kind == .saved ? "Saved places" : "Check-ins")
            return Text(fallback)
        case .day(let day):
            if day == today { return Text("Today") }
            if day == calendar.date(byAdding: .day, value: -1, to: today) { return Text("Yesterday") }
            return Text(day, format: .dateTime.weekday(.abbreviated).month(.abbreviated).day())
        case .month(let month):
            let format: Date.FormatStyle = calendar.isDate(month, equalTo: today, toGranularity: .year)
                ? .dateTime.month(.wide) : .dateTime.month(.wide).year()
            return dailyMonths.contains(month) ? Text("Earlier in \(month, format: format)") : Text(month, format: format)
        }
    }

    private func periodBlock<Content: View>(_ period: Period, kind: ProfileATrialKind, dailyMonths: Set<Date>,
                                             @ViewBuilder content: () -> Content) -> some View {
        let pinOffset = pinnedHeaderHeight
        let heading = periodTitle(period, kind: kind, dailyMonths: dailyMonths)
            .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 10).padding(.bottom, 7)
        return VStack(spacing: 0) {
            // Reserve the real text height (including Dynamic Type) without a duplicate label.
            heading.hidden().accessibilityHidden(true)
            content()
        }
        .overlay(alignment: .topLeading) {
            heading.background { Color(.systemBackground) }
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("profile-b.\(kind.rawValue)-period.\(Int(period.start.timeIntervalSinceReferenceDate))")
                .allowsHitTesting(false)
                .visualEffect { effect, geometry in
                    let top = geometry.frame(in: .named(ProfileArchiveLayout.viewport)).minY
                    let bottom = geometry.bounds(of: .named(ProfileArchiveLayout.period))?.maxY ?? geometry.size.height
                    // The next day or month replaces the current label in the same slot.
                    return effect.offset(y: min(max(0, pinOffset - top),
                                                max(0, bottom - geometry.size.height)))
                }
        }
        .coordinateSpace(name: ProfileArchiveLayout.period)
    }

    private func ownerPostCell(_ entry: ProfileATrialEntry, open: @escaping () -> Void) -> some View {
        let published = entry.isPublishedPost
        let hasDate = entry.date != .distantPast
        let dateFormat: Date.FormatStyle = calendar.isDate(entry.date, equalTo: today, toGranularity: .year)
            ? .dateTime.month(.abbreviated).day() : .dateTime.month(.abbreviated).day().year()
        return Button(action: open) {
            VStack(alignment: .leading, spacing: 7) {
                ProfileBPostCover(entry: entry)
                Text(verbatim: entry.title)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if hasDate || published {
                    HStack(spacing: 6) {
                        if hasDate { Text(entry.date, format: dateFormat) }
                        if published {
                            Text("Published")
                                .padding(.horizontal, 5)
                                .overlay { Capsule().strokeBorder(.secondary.opacity(0.4), lineWidth: 0.5) }
                        }
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: entry.title))
        .accessibilityValue(hasDate
            ? (published ? Text("Published, \(entry.date, format: .dateTime.month().day().year())")
                             : Text(entry.date, format: .dateTime.month().day().year()))
            : (published ? Text("Published") : Text(verbatim: "")))
        .accessibilityIdentifier("profile-b.row." + entry.id)
        .modifier(OwnerMemoryActions(entry: entry, enabled: true))
    }

    private struct CountRequest: Hashable {
        let places: [String]
        let revision: Int
    }

    private func placeGroup(_ group: Int, entries: [ProfileATrialEntry], queue: [ProfileATrialEntry],
                            kind: ProfileATrialKind, showsDate: Bool) -> some View {
        let start = group * 8
        let batch = entries[start..<min(start + 8, entries.count)]
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(batch) { entry in
                ProfilePlaceActionRow(entry: entry, visitCount: usesSimpleProfile ? nil : source.visitCount(for: entry),
                    showsDate: showsDate, simpleRow: usesSimpleProfile,
                    endsPeriod: entry.id == entries.last?.id,
                    open: { onOpen(entry, queue) },
                    edit: { demoVisitToEdit = entry },
                    remove: {
                        if kind == .saved { remove(entry) }
                        else { visitToDelete = entry }
                    })
                    .disabled(removingIDs.contains(entry.id))
            }
        }
        .task(id: CountRequest(places: batch.compactMap(\.placeID), revision: source.visitCountRevision)) {
            guard !usesSimpleProfile else { return }
            await source.loadVisitCounts(for: Array(batch))
        }
    }

    private func remove(_ entry: ProfileATrialEntry) {
        guard !isGuest, removingIDs.insert(entry.id).inserted else { return }
        Task { @MainActor in
            defer { removingIDs.remove(entry.id) }
            do { try await source.removePlaceRow(entry) }
            catch is CancellationError { }
            catch { removalIssue = poiInteractionError(error) }
        }
    }

    private func empty(_ kind: ProfileATrialKind, filtered: Bool) -> some View {
        let title: String
        if filtered { title = "No matching memories" }
        else {
            title = switch kind {
            case .post: isGuest ? "No shared posts yet." : "No posts yet."
            case .visit: "No check-ins yet."
            case .saved: "No saved places yet."
            }
        }
        return VStack(alignment: .leading, spacing: 8) {
            Text(title).foregroundStyle(.secondary)
            if filtered { Button(usesSimpleProfile ? "Clear filters" : "Clear search and filters") { filter = .init() } }
        }.font(.subheadline).padding(.vertical, 14)
    }
}

/// Never attach owner controls to a friend preview or a saved-place row.
private struct OwnerMemoryActions: ViewModifier {
    let entry: ProfileATrialEntry
    let enabled: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if enabled, let post = entry.post {
            content.backendPostActions(for: .reel(post.id), ownerID: post.userId, memoryID: post.id)
        } else if enabled, let visit = entry.checkIn, let place = entry.poi {
            content.backendPostActions(for: .poi(place.poi.id), ownerID: visit.userId, memoryID: visit.id)
        } else { content }
    }
}

private struct ProfilePlaceActionRow: View {
    let entry: ProfileATrialEntry
    let visitCount: Int?
    let showsDate: Bool
    let simpleRow: Bool
    let endsPeriod: Bool
    let open: () -> Void
    let edit: () -> Void
    let remove: () -> Void
    @Environment(\.appEnv) private var environment
    @Environment(\.displayScale) private var displayScale

    private var isSaved: Bool { entry.kind == .saved }
    private var actionName: LocalizedStringKey {
        if entry.recordedRoad != nil { return "Delete recording" }
        return isSaved ? "Unsave" : "Delete check-in"
    }

    var body: some View {
        let row = Button(action: open) {
            ProfileBPlaceRow(entry: entry, visitCount: visitCount, showsDate: showsDate,
                simpleRow: simpleRow,
                showsPrivateLock: !simpleRow && !entry.isGuestProjection && entry.kind == .visit &&
                    (entry.checkIn?.isPrivate(to: environment.currentUser.id) == true ||
                     (entry.recordedRoad?.ownerID == environment.currentUser.id && entry.isPrivate && !entry.isPendingRoad)))
        }
        .buttonStyle(ArchiveRecordButtonStyle())
        .accessibilityIdentifier("profile-b.row." + entry.id)
        .overlay(alignment: .bottomLeading) {
            if !endsPeriod {
                Color(.separator)
                    .frame(height: 1 / displayScale)
                    .padding(.leading, ProfileArchiveLayout.placeThumbnailSide + ProfileArchiveLayout.placeTitleSpacing(for: entry.kind, simple: simpleRow))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        if let road = entry.recordedRoad {
            if environment.backend != nil, !entry.isGuestProjection, road.ownerID == environment.currentUser.id {
                row.contextMenu { Button(actionName, systemImage: "trash", role: .destructive, action: remove) }
                    .accessibilityAction(named: Text(actionName), remove)
            } else { row }
        } else if !isSaved, environment.backend != nil {
            // Keep the live visit's existing owner actions, including visibility and retry.
            row.modifier(OwnerMemoryActions(entry: entry, enabled: true))
                .accessibilityAction(named: Text(actionName), remove)
        } else {
            row.contextMenu {
                if !isSaved, !entry.isGuestProjection, entry.checkIn?.userId == environment.currentUser.id {
                    Button("Edit check-in", systemImage: "pencil", action: edit)
                }
                Button(actionName, systemImage: isSaved ? "bookmark.slash" : "trash", role: .destructive,
                       action: remove)
            }.accessibilityAction(named: Text(actionName), remove)
        }
    }
}

struct ProfileBPlaceRow: View {
    let entry: ProfileATrialEntry
    let visitCount: Int?
    let showsDate: Bool
    let simpleRow: Bool
    let showsPrivateLock: Bool
    private let side = ProfileArchiveLayout.placeThumbnailSide
    @ScaledMetric(relativeTo: .body) private var feelingSize: CGFloat = 17
    @ScaledMetric(relativeTo: .footnote) private var tallySize: CGFloat = 14
    @Environment(\.calendar) private var calendar
    private var category: POICategory { entry.poi?.poi.category ?? entry.savedCategory ?? .other }

    var body: some View {
        let hasDate = showsDate && entry.date != .distantPast
        let isVisit = entry.kind == .visit
        let detail = entry.subtitle
        let leadingGap = ProfileArchiveLayout.placeTitleSpacing(for: entry.kind, simple: simpleRow)
        HStack(spacing: 0) {
            thumbnail.padding(.trailing, leadingGap)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: entry.title)
                    .font(.body.weight(.medium))
                    .foregroundStyle(.primary).lineLimit(2)
                if simpleRow || isVisit {
                    if !simpleRow, let note = entry.checkIn?.comment?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty {
                        Text(verbatim: note).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                    }
                    placeMetadata
                } else if hasDate || !detail.isEmpty || showsPrivateLock {
                    HStack(spacing: 5) {
                        if showsPrivateLock { POIPrivateVisitLock() }
                        if hasDate {
                            Text(ProfileATrialFilterState.calendarDay(entry), format: .dateTime.month(.abbreviated).day()).fixedSize()
                        }
                        if hasDate && !detail.isEmpty { Text("·").accessibilityHidden(true) }
                        if !detail.isEmpty { Text(verbatim: detail).lineLimit(1) }
                    }.font(.footnote).foregroundStyle(.secondary)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 8) {
                if !isVisit, let visitCount, visitCount > 1 {
                    POIVisitCountMark(number: String(visitCount), iconSize: tallySize - 2,
                                      numberSize: tallySize, iconColor: .secondary, numberColor: .secondary)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("\(visitCount) visits to this place")
                }
                if !simpleRow, let visit = entry.checkIn, visit.endorsement != nil || visit.customEmoji != nil {
                    ZStack {
                        if let feeling = visit.endorsement {
                            POIFeedbackIcon(endorsement: feeling, set: .emoji, size: feelingSize)
                        } else if let emoji = visit.customEmoji {
                            POICustomFeelingIcon(emoji: emoji, size: feelingSize)
                        }
                    }
                    .frame(width: feelingSize + 5)
                }
            }
            .fixedSize()
            .padding(.leading, simpleRow ? 0 : (isVisit ? 8 : leadingGap))
        }
        .padding(.vertical, simpleRow || isVisit ? 9 : 8)
        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
        .multilineTextAlignment(.leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    /// Use the original instant for the clock, never the synthetic noon used to group place-local days.
    @ViewBuilder private var placeMetadata: some View {
        let known = entry.date != .distantPast
        let day = ProfileATrialFilterState.calendarDay(entry)
        let showTime = known && calendar.isDate(entry.date, inSameDayAs: day)
        if (known && showsDate) || showTime || showsPrivateLock || entry.isPendingRoad || (visitCount ?? 0) > 1 {
            HStack(spacing: 8) {
                if known && showsDate {
                    Text(day, format: .dateTime.month(.abbreviated).day())
                }
                if showTime { Text(entry.date, style: .time) }
                if let visitCount, visitCount > 1 {
                    POIVisitCountMark(number: String(visitCount), iconSize: tallySize - 2, numberSize: tallySize - 1,
                                      iconColor: .secondary, numberColor: .secondary)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("\(visitCount) visits to this place")
                }
                if showsPrivateLock { POIPrivateVisitLock() }
                if entry.isPendingRoad { Text("Not synced") }
            }
            .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var thumbnail: some View {
        Group {
            if let url = entry.thumbnailURL {
                MapImage(url: url, thumbnailSize: CGSize(width: side, height: side)) { phase in
                    if case let .success(image) = phase {
                        image.resizable().scaledToFill()
                            .frame(width: side, height: side)
                            .clipped()
                            .overlay(alignment: .bottomTrailing) {
                                if !simpleRow && entry.kind == .saved {
                                    UserMapMarker(category: category)
                                        .scaleEffect(0.84)
                                        .frame(width: 24, height: 24)
                                        .padding(2)
                                } else if entry.recordedRoad != nil {
                                    Image(systemName: "play.fill")
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(.white).shadow(radius: 2)
                                        .padding(6)
                                }
                            }
                    } else { standaloneMarker }
                }
            } else { standaloneMarker }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: simpleRow || entry.kind == .visit ? 10 : 8, style: .continuous))
        .accessibilityHidden(true)
    }

    @ViewBuilder private var standaloneMarker: some View {
        if entry.recordedRoad != nil {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.teal.opacity(0.10))
                .overlay {
                    Image(systemName: "point.topleft.down.to.point.bottomright.curvepath.fill")
                        .font(.system(size: 24, weight: .medium)).foregroundStyle(.teal)
                }
        } else if simpleRow || entry.kind == .visit {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(category.accentColor.opacity(0.09))
                RoundedDiamond(cornerRadius: 6)
                    .fill(LinearGradient(colors: category.markerGradientColors,
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 33, height: 33)
                Image(systemName: category.symbolName)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
            }
        } else { UserMapMarker(category: category).scaleEffect(1.24) }
    }
}

/// A Post has the same cover in both profiles. Only the owner can see
/// private tiles; the presence of a lock is not used for access control.
private struct ProfilePostTile: View {
    let entry: ProfileATrialEntry
    let showsLock: Bool
    let highlighted: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let textOnly = !(entry.post?.attachments.contains {
            if case .emoji = $0.kind { return false }
            return true
        } ?? false)
        let title = PostCaption.visibleText(entry.post?.albumTitle) ?? RealPost.titleLine(in: entry.post?.message)
        let date = entry.post?.activityDate ?? entry.date
        let dateFormat: Date.FormatStyle = Calendar.current.isDate(date, equalTo: .now, toGranularity: .year)
            ? .dateTime.month(.abbreviated).day().hour().minute()
            : .dateTime.year().month(.abbreviated).day()
        VStack(alignment: .leading, spacing: 7) {
            Group {
                if textOnly {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color(.secondarySystemBackground))
                        .aspectRatio(1, contentMode: .fit)
                        .overlay(alignment: .leading) {
                            Text(verbatim: title ?? "")
                                .font(.body.weight(.medium))
                                .lineLimit(4)
                                .padding(.horizontal, 14)
                                .padding(.top, showsLock ? 42 : 30)
                                .padding(.bottom, showsLock ? 18 : 30)
                        }
                } else {
                    ProfileBPostCover(entry: entry)
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(LinearGradient(colors: [.white.opacity(0.22), .white.opacity(0.04)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .opacity(highlighted ? 1 : 0)
                    .allowsHitTesting(false)
            }
            .overlay(alignment: .topLeading) {
                if showsLock {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 24, height: 24)
                        .background(.black.opacity(0.60), in: Circle())
                        .padding(8)
                }
            }
            .background {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(.black)
                    .shadow(color: .black.opacity(0.24), radius: 8, y: 4)
                    .opacity(highlighted ? 1 : 0)
            }
            .scaleEffect(highlighted && !reduceMotion ? 1.025 : 1)
            if !textOnly, let title {
                Text(verbatim: title)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if date != .distantPast {
                Text(date, format: dateFormat)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: [title, date == .distantPast ? nil : date.formatted(dateFormat)]
            .compactMap { $0 }.joined(separator: ", ")))
        .accessibilityValue(showsLock ? Text("Only me") : Text("Friends"))
    }
}

private enum ProfileBCoverSource: Hashable {
    case image(URL)
    case localVideo(URL)
}

private struct ProfileBPostCover: View {
    let entry: ProfileATrialEntry

    var body: some View {
        let media = (entry.post?.attachments ?? []).filter { if case .emoji = $0.kind { return false }; return true }
        let video = media.first.map { if case .video = $0.kind { return true }; return false } ?? false
        Color(.secondarySystemBackground)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if media.isEmpty {
                    Image(systemName: "text.quote").font(.title3).foregroundStyle(.tertiary)
                } else {
                    let sources = Self.sources(media)
                    ProfileBMediaPoster(sources: sources, isVideo: video, isStack: media.count > 1)
                        .id(sources)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
            .accessibilityHidden(true)
    }

    private static func sources(_ media: [RealPost.Attachment]) -> [ProfileBCoverSource] {
        var result: [ProfileBCoverSource] = []
        var seen: Set<ProfileBCoverSource> = []
        func append(_ source: ProfileBCoverSource) {
            if seen.insert(source).inserted { result.append(source) }
        }
        for item in media {
            switch item.kind {
            case let .photo(url): append(.image(url))
            case let .video(movie, poster):
                if let poster { append(.image(poster)) }
                if movie.isFileURL { append(.localVideo(movie)) }
            case .emoji: break
            }
        }
        return result
    }
}

/// Tries the current Post's own assets one at a time. A movie is never
/// streamed just to fill a thumbnail. Cancelled/offscreen cells discard work.
private struct ProfileBMediaPoster: View {
    let sources: [ProfileBCoverSource]
    let isVideo: Bool
    let isStack: Bool
    @State private var index = 0
    @State private var localFrame: UIImage?

    var body: some View {
        GeometryReader { geo in
            if index < sources.count {
                let source = sources[index]
                switch source {
                case .image(let url):
                    MapImage(url: url, thumbnailSize: geo.size) { phase in
                        switch phase {
                        case let .success(image): loaded(image, size: geo.size)
                        case .failure:
                            slate.task { advance(from: source) }
                        default: slate
                        }
                    }
                    .id(url)
                    .frame(width: geo.size.width, height: geo.size.height)
                case .localVideo(let url):
                    Group {
                        if let localFrame { loaded(Image(uiImage: localFrame), size: geo.size) }
                        else { slate }
                    }
                    .task(id: source) {
                        guard localFrame == nil else { return }
                        let data = try? await PublishVideoNormalizer.posterJPEG(at: url)
                        guard !Task.isCancelled else { return }
                        if let data, let image = UIImage(data: data) { localFrame = image }
                        else { advance(from: source) }
                    }
                }
            } else { slate }
        }
    }

    private func advance(from source: ProfileBCoverSource) {
        guard !Task.isCancelled, index < sources.count, sources[index] == source else { return }
        index += 1
    }

    private func loaded(_ image: Image, size: CGSize) -> some View {
        image.resizable().scaledToFill()
            .frame(width: size.width, height: size.height).clipped()
            .overlay(alignment: .topTrailing) {
                if isStack || isVideo {
                    Image(systemName: isStack ? "square.fill.on.square.fill" : "play.fill")
                        .font(.footnote.weight(.semibold)).foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.5), radius: 2, y: 1).padding(9)
                }
            }
    }

    private var slate: some View {
        Color(.secondarySystemBackground)
            .overlay {
                Image(systemName: isVideo ? "play.fill" : isStack ? "square.stack" : "photo")
                    .font(.title3).foregroundStyle(.tertiary)
            }
    }
}
