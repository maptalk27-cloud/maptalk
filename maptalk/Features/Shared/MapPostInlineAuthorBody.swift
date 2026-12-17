import SwiftUI
import AVFoundation
import Combine
import CoreLocation

/// Caption typing and Bubble selection are independent: editing prose must not
/// delete an attachment, reset its members, or move the insertion point in UIKit.
struct MapPostAuthorPlainCaption: View {
    @Binding var document: MapInlineMemoryDocument
    var focus: Binding<Bool>?
    var albumStyle = false

    var body: some View {
        ZStack(alignment: .topLeading) {
            if document.plainCaption.isEmpty {
                Text("Write something…").font(albumStyle ? .body : .subheadline).foregroundStyle(.tertiary)
                    .padding(.top, 4).allowsHitTesting(false).accessibilityHidden(true)
            }
            text
        }
    }

    private var text: MapInlineMemoryText {
        let caption = Binding<MapInlineMemoryDocument>(
            get: { MapInlineMemoryDocument(text: document.plainCaption) },
            set: { document = document.replacingPlainCaption($0.plainCaption) }
        )
        var field = MapInlineMemoryText(document: caption, isEditable: true,
            bubbleBadge: { _, _, _ in nil }, onInsert: { _ in }, onBubble: { _ in })
        field.focus = focus
        field.textStyle = albumStyle ? .body : .subheadline
        if albumStyle { field.plainAlbumCaption = true }
        field.insertionAllowed = false
        field.accessibilityID = "maptalk.editable-post.caption"
        field.accessibilityName = "Post caption"
        return field
    }
}

private struct RemovePostMapMenu: ViewModifier {
    let remove: () -> Void
    @State private var confirming = false

    func body(content: Content) -> some View {
        content.contextMenu {
            Button("Remove Map", systemImage: "trash", role: .destructive) { confirming = true }
        }
        .alert("Remove this map from the post?", isPresented: $confirming) {
            Button("Cancel", role: .cancel) {}
            Button("Remove Map", role: .destructive, action: remove)
        } message: { Text("Your original check-ins will stay in your history.") }
    }
}

extension View {
    @ViewBuilder func postMapRemoval(_ action: (() -> Void)?) -> some View {
        if let action { modifier(RemovePostMapMenu(remove: action)) } else { self }
    }
}

/// Stays in the same corner in edit and preview. New posts have one optional
/// collection; old posts keep every previously authored group.
struct MapPostAuthorBubbleControl: View {
    let parentID: UUID
    let parentTitle: String?
    @Binding var document: MapInlineMemoryDocument
    let editing: Bool
    let canChange: Bool
    let dark: Bool
    var coordinate: CLLocationCoordinate2D?
    var onOpen: () -> Void = {}
    @Environment(\.appEnv) private var env
    @State private var covers: [UUID: MapPostInlineMember] = [:]
    @State private var route: Route?
    private struct Route: Identifiable {
        let page: OwnerPostBubbleSelection
        let index: Int
        let groups: [[UUID]]
        let offset: Int
        var id: UUID { page.id }
        func groups(with ids: [UUID]) -> [[UUID]] {
            Array(groups.prefix(index)) + (ids.isEmpty ? [] : [ids]) + Array(groups.dropFirst(index + 1))
        }
    }

    var body: some View {
        Group {
            if document.groups.isEmpty {
                if editing && canChange { addButton }
            } else if document.groups.count == 1 {
                pill(0)
            } else {
                ViewThatFits(in: .horizontal) {
                    pills.fixedSize(horizontal: true, vertical: false)
                    ScrollView(.horizontal) { pills }.scrollIndicators(.hidden)
                }
                .frame(height: 44)
            }
        }
        .onReceive(env.myMapArchive.privateSnapshots) { snapshot in refresh(snapshot) }
        .onChange(of: document.groups) { _, _ in refresh(env.myMapArchive.privateSnapshots.value) }
        .fullScreenCover(item: $route) { route in
            OwnerPostBubbleReplay(selection: route.page,
                parentIsCurrent: { document.groups == route.groups },
                authorImport: canChange && editing ? coordinate.map { anchor in
                    .init(coordinate: anchor, budget: min(MapPostInlineBubble.maxMembers,
                        MapPostInlineBubble.maxTotalMembers - route.groups(with: []).joined().count),
                        catalog: { catalog() }, isCurrent: { ids in
                            editing && canChange && env.currentUser.id == route.page.owner
                                && document.groups == route.groups(with: ids)
                        }, save: { previous, ids in
                            if previous.isEmpty {
                                _ = document.insert(ids, at: NSRange(location: route.offset, length: 0))
                            } else { _ = document.setGroup(ids, at: route.index) }
                        })
                } : nil)
        }
    }

    private func open(_ index: Int) {
        onOpen()
        let bubbles = document.inlineBubbles
        let offset = bubbles.indices.contains(index) ? bubbles[index].offset + index : document.text.utf16.count
        route = Route(page: .init(parentID: parentID, parentTitle: parentTitle, owner: env.currentUser.id,
            ids: document.groups.indices.contains(index) ? document.groups[index] : [], source: .linked),
            index: index, groups: document.groups, offset: offset)
    }

    private var addButton: some View {
        Button {
            open(0)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "plus").font(.caption)
                Text("Check-ins").font(.subheadline)
            }
            .foregroundStyle((dark ? PostCardPalette.black : .white).editorHint)
            .frame(minWidth: 44, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Add check-ins")
        .accessibilityIdentifier("maptalk.editable-post.add-bubble")
    }

    private var pills: some View {
        HStack(spacing: 4) {
            ForEach(document.groups.indices, id: \.self) { index in pill(index) }
        }
    }

    private func pill(_ index: Int) -> some View {
        let ids = document.groups[index]
        let baseID = "maptalk.editable-post.read-bubble"
        return Button { open(index) } label: {
            MapPostInlineMarkerStack(markers: ids.map { (id: $0, category: covers[$0]?.category ?? .other) }, dark: dark)
                .accessibilityHidden(true)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("View map, \(ids.count) memories")
        .accessibilityIdentifier(index == 0 ? baseID : "\(baseID).\(index)")
        .postMapRemoval(editing && canChange ? {
            guard document.groups.indices.contains(index), document.groups[index] == ids else { return }
            document.setGroup([], at: index)
        } : nil)
    }

    private func refresh(_ snapshot: MyMapArchiveStore.Snapshot) {
        let wanted = Set(document.groups.joined())
        if wanted.isEmpty {
            if !covers.isEmpty { covers = [:] }
            return
        }
        covers = Dictionary(uniqueKeysWithValues: catalog(snapshot: snapshot, only: wanted).map { ($0.id, $0) })
    }

    private func catalog(snapshot: MyMapArchiveStore.Snapshot? = nil,
                         only wanted: Set<UUID>? = nil) -> [MapPostInlineMember] {
        let owner = env.currentUser.id
        guard env.myMapArchive.currentUserID == owner else { return [] }
        let allowed: Set<UUID>?
        if let backend = env.backend {
            guard backend.isActive, backend.user.id == owner else { return [] }
            let confirmed = backend.ownInlineBubbleMemberIDs
            allowed = wanted.map { confirmed.intersection($0) } ?? confirmed
        } else { allowed = wanted }
        return MapPostInlineMember.ownItems(snapshot: snapshot ?? env.myMapArchive.privateSnapshots.value,
                                            owner: owner, excluding: parentID, confirmed: allowed)
    }
}

struct BubbleMemberSelectionButton: View {
    let id: UUID
    let title: String
    let budget: Int
    @Binding var selection: [UUID]

    var body: some View {
        let index = selection.firstIndex(of: id)
        Button {
            if let current = selection.firstIndex(of: id) { selection.remove(at: current) }
            else if selection.count < budget { selection.append(id) }
        } label: {
            ZStack {
                if let index {
                    Circle().fill(.primary)
                    Text("\(index + 1)").font(.caption.weight(.semibold)).monospacedDigit()
                        .foregroundStyle(Color(uiColor: .systemBackground))
                } else { Circle().strokeBorder(.secondary.opacity(0.45), lineWidth: 1) }
            }.frame(width: 24, height: 24)
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(index == nil && selection.count >= budget)
        .accessibilityLabel((index == nil ? "Select " : "Remove ") + title)
        .accessibilityAddTraits(index == nil ? [] : .isSelected)
        .accessibilityValue(index.map { String($0 + 1) } ?? "")
    }
}

struct MapInlineAuthorPicker: View {
    @Environment(\.postToolColorScheme) private var appAppearance
    @Environment(\.colorScheme) private var fallbackAppearance
    private let entries: [ProfileEntry]
    private let known: Set<UUID>
    private let existingTitles: [UUID: String]
    let budget: Int
    let source: OwnerPostBubbleSelection
    @Environment(\.appEnv) private var env
    let parentIsCurrent: () -> Bool
    let title: String?
    let requiresSelection: Bool
    let onSave: ([UUID]) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.calendar) private var calendar
    @State private var selection: [UUID]
    @State private var expandedID: UUID?
    @State private var filter = ProfileFilterState()
    @State private var searchText = ""
    @FocusState private var isSearchFocused: Bool
    @State private var showingFilters = false

    private var searchBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 9) {
                Image(systemName: "magnifyingglass")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)

                TextField("Search memories", text: $searchText)
                    .font(.subheadline)
                    .focused($isSearchFocused)
                    .submitLabel(.search)
                    .accessibilityIdentifier("inline-bubble.search")

                if searchText.isEmpty == false {
                    Button { searchText = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 38)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            Button {
                isSearchFocused = false
                showingFilters = true
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(filter.hasConstraints ? Color.white : Color.primary)
                    .frame(width: 38, height: 38)
                    .background(filter.hasConstraints ? Color.black : Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Filter records")
            .accessibilityIdentifier("inline-bubble.filters")
        }
    }


    init(items: [MapPostInlineMember], initial: [UUID], budget: Int,
         title: String? = nil, requiresSelection: Bool = false,
         source: OwnerPostBubbleSelection, parentIsCurrent: @escaping () -> Bool,
         onSave: @escaping ([UUID]) -> Void) {
        entries = items.compactMap(\.pickerEntry).sorted { $0.date == $1.date ? $0.id < $1.id : $0.date > $1.date }
        known = Set(entries.compactMap { $0.checkIn?.id })
        let initialIDs = Set(initial)
        existingTitles = Dictionary(items.filter { initialIDs.contains($0.id) }.map { ($0.id, $0.title) },
                                    uniquingKeysWith: { first, _ in first })
        self.budget = budget
        self.source = source
        self.parentIsCurrent = parentIsCurrent
        self.title = title
        self.requiresSelection = requiresSelection
        self.onSave = onSave
        _selection = State(initialValue: initial)
    }

    var body: some View {
        let needle = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtering = filter.hasConstraints || !needle.isEmpty
        let scoped = filter.filtered(entries: entries, section: nil)
        let matches = needle.isEmpty ? scoped : scoped.filter {
            $0.title.localizedCaseInsensitiveContains(needle)
                || $0.subtitle.localizedCaseInsensitiveContains(needle)
                || ProfileFilterState.city($0).localizedCaseInsensitiveContains(needle)
        }
        let groups = Dictionary(grouping: matches) {
            calendar.startOfDay(for: ProfileFilterState.calendarDay($0))
        }
        let unavailable = selection.filter { !known.contains($0) }
        let days = groups.keys.sorted(by: >)
        return NavigationStack {
            VStack(spacing: 0) {
                searchBar
                    .padding(.horizontal, 16)
                    .onSubmit(of: .search) { isSearchFocused = false }
                    .sheet(isPresented: $showingFilters) {
                        ProfileRangeFilterSheet(entries: entries, filters: $filter)
                            .presentationDetents([.height(410), .large])
                            .presentationDragIndicator(.visible)
                    }
                List {
                    if !filtering && !unavailable.isEmpty {
                        Section("Previously selected") {
                            ForEach(unavailable, id: \.self) { id in
                                HStack {
                                    Text(verbatim: existingTitles[id] ?? "Unavailable memory").foregroundStyle(.secondary)
                                    Spacer()
                                    Button { selection.removeAll { $0 == id } } label: {
                                        Image(systemName: "minus.circle").frame(width: 44, height: 44)
                                    }.buttonStyle(.plain).accessibilityLabel("Remove " + (existingTitles[id] ?? "unavailable memory"))
                                }
                            }
                        }
                    }
                    ForEach(days, id: \.self) { day in
                        Section {
                            ForEach(groups[day] ?? []) { entry in
                                if let id = UUID(uuidString: entry.id) {
                                    row(entry, id: id)
                                }
                            }
                        } header: {
                            Text(day, format: .dateTime.year().month(.abbreviated).day())
                                .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                        }.textCase(nil)
                    }
                }
                .listStyle(.plain)
                .scrollDismissesKeyboard(.immediately)
                .overlay {
                    if groups.isEmpty && (filtering || unavailable.isEmpty) {
                        ContentUnavailableView(filtering ? "No matching memories" : "No memories to add",
                                               systemImage: filtering ? "magnifyingglass" : "photo.on.rectangle")
                        .allowsHitTesting(false)
                    }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                    VStack(spacing: 8) {
                        Text("People only see memories already shared with them.")
                            .font(.caption).foregroundStyle(.secondary)
                        Button { onSave(selection); dismiss() } label: {
                            Text(requiresSelection ? (selection.isEmpty ? "Add" : "Add \(selection.count)") : "Save Changes")
                                .font(.body.weight(.semibold)).frame(maxWidth: .infinity).frame(height: 46)
                                .foregroundStyle(Color(uiColor: .systemBackground))
                                .background(Color(uiColor: .label), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(requiresSelection && selection.isEmpty)
                        .opacity(requiresSelection && selection.isEmpty ? 0.35 : 1)
                        .accessibilityIdentifier("inline-bubble.confirm")
                    }
                    .padding(.horizontal, 16).padding(.vertical, 8)
                    .background(Color(uiColor: .systemBackground))
            }
            .navigationTitle(title ?? "Edit Bubble")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .environment(\.colorScheme, appAppearance ?? fallbackAppearance)
        .preferredColorScheme(appAppearance ?? fallbackAppearance)
    }

    private func backendRow(_ id: UUID) -> BackendMemory? {
        guard let b = env.backend, b.isActive, b.user.id == source.owner else { return nil }
        if source.originalIDs.contains(id) {
            guard let parent = b.ownedMemories[source.parentID], b.readableOwnerLegacyMemberIDs(in: parent) != nil else { return nil }
            return parent.cluster?.members.first { $0.id == id }
        }
        return b.ownedMemories[id]
    }

    private func row(_ entry: ProfileEntry, id: UUID) -> some View {
        let media = entry.checkIn?.media.first
        let hasMedia = media != nil || backendRow(id)?.media.isEmpty == false
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 0) {
                Button {
                    expandedID = expandedID == id ? nil : id
                } label: {
                    HStack(spacing: 10) {
                        MapImage(url: entry.thumbnailURL, thumbnailSize: .init(width: 48, height: 48)) {
                            $0.resizable().scaledToFill()
                        } placeholder: { UserMapMarker(category: entry.poi?.poi.category ?? .other) }
                        .frame(width: 48, height: 48).clipShape(RoundedRectangle(cornerRadius: 8))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: entry.title).font(.body.weight(.medium)).lineLimit(2)
                            Text(entry.date, style: .time).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .disabled(!hasMedia)
                .accessibilityLabel(entry.title)
                .accessibilityHint(hasMedia ? "Show or hide media preview" : "")
                .accessibilityIdentifier("inline-bubble.preview." + entry.id)
                BubbleMemberSelectionButton(id: id, title: entry.title, budget: budget, selection: $selection)
                    .accessibilityIdentifier("inline-bubble.member." + entry.id)
            }
            if expandedID == id, hasMedia, parentIsCurrent() {
                CheckInInlinePreview(load: {
                    guard parentIsCurrent() else { return nil }
                    guard let b = env.backend else { return media }
                    guard b.isActive, b.user.id == source.owner else { return nil }
                    let rows: [MapPostInlineMember]
                    if source.originalIDs.contains(id) {
                        try await b.hydrateOwnerLegacyPage(parentID: source.parentID, memberID: id)
                        rows = b.ownerLegacyBubbleItems(parentID: source.parentID, memberIDs: [id])
                    } else {
                        guard try await b.hydrateOwnerInlinePage(parentID: source.parentID, memberID: id) else { return nil }
                        rows = b.ownerInlineBubbleItems(parentID: source.parentID, memberIDs: [id])
                    }
                    return parentIsCurrent() ? rows.first?.pickerEntry?.checkIn?.media.first : nil
                })
                .id(id).accessibilityIdentifier("inline-bubble.media." + entry.id)
            }
        }
        .padding(.vertical, 4).buttonStyle(.plain)
        .listRowInsets(.init(top: 0, leading: 16, bottom: 0, trailing: 16))
    }
}

private struct CheckInInlinePreview: View {
    let load: () async throws -> RatedPOI.Media?
    @State private var media: RatedPOI.Media?
    @State private var loading = true
    @State private var videoAspect: CGFloat?
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    private var heightLimit: CGFloat { verticalSizeClass == .compact ? 200 : 340 }
    var body: some View {
        Group {
            if let media {
                switch media.kind {
                case .photo(let url):
                    MapImage(url: url) { $0.resizable().scaledToFit() } placeholder: { Image(systemName: "photo") }
                        .frame(maxHeight: heightLimit)
                case .video(let url, let poster):
                    ExperienceDetailView.AutoPlayVideoView(url: url, poster: poster, accentColor: .secondary, mode: .card,
                                      showsPlaceholderBadge: false, usesAspectFit: true, blendsWithBackground: true)
                        .aspectRatio(videoAspect ?? 1, contentMode: .fit)
                        .frame(maxHeight: heightLimit)
                        .task(id: url) {
                            let asset = AVURLAsset(url: url)
                            guard let track = try? await asset.loadTracks(withMediaType: .video).first,
                                  let size = try? await track.load(.naturalSize),
                                  let transform = try? await track.load(.preferredTransform) else { return }
                            let bounds = CGRect(origin: .zero, size: size).applying(transform).standardized
                            guard !Task.isCancelled, bounds.width > 0, bounds.height > 0 else { return }
                            videoAspect = bounds.width / bounds.height
                        }
                }
            } else if loading { ProgressView() }
            else { Text("Media unavailable").font(.caption).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity)
        .task {
            let result = try? await load()
            guard !Task.isCancelled else { return }
            media = result; loading = false
        }
    }
}
