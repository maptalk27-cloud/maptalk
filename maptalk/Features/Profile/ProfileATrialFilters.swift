import SwiftUI

struct ProfileATrialFilterState: Equatable {
    var query = ""
    var facets = UserMapHomeView.FilterState()
    var hasConstraints: Bool { !facets.isDefault || !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    func filtered(entries: [ProfileATrialEntry], section: ProfileATrialKind?) -> [ProfileATrialEntry] {
        if section == nil && !hasConstraints { return entries }
        return filtered(entries: entries, section: section, using: facets)
    }

    fileprivate func filtered(entries: [ProfileATrialEntry], section: ProfileATrialKind?,
                              using draft: UserMapHomeView.FilterState) -> [ProfileATrialEntry] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let now = Date.now
        return entries.filter { entry in
            if let section, entry.kind != section { return false }
            if draft.datePreset != .anyTime {
                guard entry.date != .distantPast else { return false }
                // Exact day boundaries refer to the day at the place. Rolling windows
                // use the actual instant, just like MyMap.
                let dayBased = draft.datePreset == .custom || draft.datePreset == .today
                guard draft.includes(dayBased ? Self.calendarDay(entry) : entry.date, now: now) else { return false }
            }
            if !draft.cities.isEmpty && !draft.cities.contains(Self.city(entry)) { return false }
            if needle.isEmpty { return true }
            return entry.title.localizedCaseInsensitiveContains(needle)
                || entry.subtitle.localizedCaseInsensitiveContains(needle)
                || (entry.post?.message?.localizedCaseInsensitiveContains(needle) ?? false)
                || Self.city(entry).localizedCaseInsensitiveContains(needle)
        }
    }

    static func calendarDay(_ entry: ProfileATrialEntry) -> Date {
        guard let key = entry.checkIn?.visitDay else { return entry.date }
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return entry.date }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12)) ?? entry.date
    }

    static func city(_ entry: ProfileATrialEntry) -> String {
        let id = entry.post?.id ?? entry.poi?.poi.id ?? entry.placeID.flatMap(UUID.init(uuidString:))
        if let id, let label = PreviewData.locationLabel(for: id), let city = UserMapCity.city(from: label) { return city }
        guard let coordinate = entry.coordinate else { return "Unknown location" }
        return UserMapCity.label(for: coordinate)
    }
}

struct ProfileATrialFilterBar: View {
    @Binding var state: ProfileATrialFilterState
    let entries: [ProfileATrialEntry]
    /// The map searches the entire visible collection, never an implicit tab.
    let section: ProfileATrialKind?
    var active = true
    var horizontalInset: CGFloat = 16
    var identifier: String? = nil
    var filterOnly = false
    @State private var draft = UserMapHomeView.FilterState()
    @State private var presentation: UserMapHomeView.FilterPresentation?
    @FocusState private var focused: Bool

    private var scoped: [ProfileATrialEntry] {
        guard let section else { return entries }; return entries.filter { $0.kind == section }
    }
    private var searchPlaceholder: LocalizedStringKey {
        switch section {
        case .visit: "Search check-ins"
        case .post: "Search posts"
        case .saved: "Search saved places"
        case nil: "Search memories"
        }
    }
    private var cities: [String] { Set(scoped.map { ProfileATrialFilterState.city($0) }).sorted() }
    private var months: [Date] {
        Set(scoped.filter { $0.date != .distantPast }.compactMap {
            Calendar.current.dateInterval(of: .month, for: ProfileATrialFilterState.calendarDay($0))?.start
        }).sorted(by: >)
    }
    private func present(_ facet: UserMapHomeView.FilterPresentation) {
        focused = false
        draft = state.facets
        presentation = facet
    }
    private var dateTitle: String {
        guard state.facets.datePreset == .custom else { return state.facets.datePreset.rawValue }
        let start = min(state.facets.customStartDate,state.facets.customEndDate)
        let end = max(state.facets.customStartDate,state.facets.customEndDate)
        let cal = Calendar.current
        if let month = cal.dateInterval(of: .month, for: start),
           cal.isDate(month.start,inSameDayAs:start),
           cal.isDate(month.end.addingTimeInterval(-1),inSameDayAs:end) {
            return start.formatted(.dateTime.year().month(.wide))
        }
        return start.formatted(date: .abbreviated,time: .omitted) + " – " + end.formatted(date: .abbreviated,time: .omitted)
    }
    private var cityTitle: String {
        let labels=state.facets.cities.sorted()
        return (labels.first ?? "Places") + (labels.count > 1 ? " + \(labels.count-1)" : "")
    }
    var body: some View {
        controls
            .sheet(item: $presentation) { facet in
                if filterOnly {
                    ProfileRangeFilterSheet(entries: scoped, filters: $state.facets)
                        .presentationBackground(Color(.systemBackground))
                        .presentationDetents([.height(410), .large])
                        .presentationDragIndicator(.visible)
                } else {
                    UserMapFilterSheet(presentation: facet, cities: cities, filters: $draft,
                                       resultCount: state.filtered(entries: entries, section: section, using: draft).count,
                                       includesTypeFacet: false, archiveMonths: section == .visit || section == nil ? months : nil,
                                       onApply: { state.facets = draft })
                        .presentationDetents([.medium, .large])
                        .presentationDragIndicator(.visible)
                }
            }
            .onChange(of: section) { _, _ in focused = false; presentation = nil }
            .onChange(of: active) { _, visible in if !visible { focused = false; presentation = nil } }
    }

    @ViewBuilder private var controls: some View {
        if filterOnly {
            let filtered = !state.facets.isDefault
            Button { present(.all) } label: {
                Image(systemName: filtered ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease")
                    .font(.system(size: filtered ? 19 : 16, weight: .medium))
                    .foregroundStyle(filtered ? Color.primary : Color.secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Filter")
            .accessibilityValue(filtered ? "Filters applied" : "No filters")
            .accessibilityIdentifier(identifier ?? "profile-c.filter")
            #if DEBUG && targetEnvironment(simulator)
            .onAppear {
                if section != nil, MyMapLayoutComparisonPreview.isRequested,
                   ProcessInfo.processInfo.arguments.contains("--compare-filter") {
                    present(.all)
                }
            }
            #endif
        } else {
            searchControls
        }
    }

    private var searchControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            ArchiveSearchFilterRow(searchText: $state.query, isSearchFocused: $focused,
                                   hasActiveFilters: !state.facets.isDefault, identifier: identifier ?? (section == nil ? "profile-a.map" : "profile-a"),
                                   placeholder: searchPlaceholder, onFilter: { present(.all) })
                .onSubmit(of: .search) { focused = false }
            if !state.facets.isDefault {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        if state.facets.datePreset != .anyTime {
                            ArchiveActiveFilterToken(title: dateTitle, onOpen: {present(.date)},
                                                     onClear: { state.facets.datePreset = .anyTime })
                        }
                        if !state.facets.cities.isEmpty {
                            ArchiveActiveFilterToken(title: cityTitle, onOpen: {present(.city)},
                                                     onClear: { state.facets.cities.removeAll() })
                        }
                        Button("Clear") { state.facets = .init() }
                            .font(.caption.weight(.medium)).foregroundStyle(.secondary).buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(.horizontal, horizontalInset).padding(.vertical, 8)
    }
}

struct ProfileMapGlass: ViewModifier {
    func body(content: Content) -> some View {
        content.background {
            Capsule()
                .fill(.regularMaterial)
                .overlay { Capsule().fill(Color(.secondarySystemGroupedBackground).opacity(0.72)) }
                .overlay { Capsule().strokeBorder(.white.opacity(0.32), lineWidth: 0.6) }
                .shadow(color: .black.opacity(0.12), radius: 7, y: 3)
        }
    }
}

struct ProfileOwnerMapTools: View {
    @Binding var filters: UserMapHomeView.FilterState
    @Binding var layers: Set<ProfileATrialKind>
    @Binding var editing: Bool
    let entries: [ProfileATrialEntry]
    @Binding var showingFilters: Bool

    private var filtered: Bool { !filters.isDefault || layers.count != ProfileATrialKind.allCases.count }

    var body: some View {
        HStack(spacing: 0) {
            if !editing {
                Button { showingFilters = true } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 17, weight: .medium))
                        .frame(width: 48, height: 44)
                        .overlay(alignment: .topTrailing) {
                            if filtered {
                                Circle().fill(.teal).frame(width: 8, height: 8)
                                    .overlay { Circle().stroke(.background, lineWidth: 1.5) }
                                    .padding(.top, 8).padding(.trailing, 8)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Filter map")
                .accessibilityValue(filtered ? "Filters applied" : "No filters")
                .accessibilityIdentifier("profile-c.map.filter")
                Rectangle().fill(.primary.opacity(0.16)).frame(width: 1, height: 17)
            }
            Button { editing.toggle() } label: {
                HStack(spacing: 6) {
                    if !editing { Image(systemName: "pencil").font(.system(size: 17, weight: .medium)) }
                    Text(editing ? "Done" : "Edit")
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(editing ? Color(.systemBackground) : Color.primary)
                .padding(.leading, editing ? 19 : 13).padding(.trailing, editing ? 19 : 17)
                .frame(minHeight: 44)
                .background(editing ? Color.primary : Color.clear, in: Capsule())
                .contentShape(Rectangle())
            }
            .accessibilityIdentifier("profile-c.map.edit")
        }
        .buttonStyle(.plain)
        .modifier(ProfileMapGlass())
        .sheet(isPresented: $showingFilters) {
            ProfileRangeFilterSheet(entries: entries, filters: $filters, layers: $layers)
                .presentationBackground(Color(.systemBackground))
                .presentationDetents([.height(498), .large])
                .presentationDragIndicator(.visible)
        }
        #if DEBUG && targetEnvironment(simulator)
        .onAppear {
            if MyMapLayoutComparisonPreview.isRequested,
               ProcessInfo.processInfo.arguments.contains("--compare-map-filter") {
                showingFilters = true
            }
        }
        #endif
    }
}

/// Only the owner can unfold tools. The friend sees the original Profile
/// identity badge, with no disabled button or private filter state.
struct ProfileATrialMapTools<Footer: View>: View {
    let user: User
    let canFilter: Bool
    @Binding var filters: ProfileATrialFilterState
    @Binding var layers: Set<ProfileATrialKind>
    let entries: [ProfileATrialEntry]
    @State private var expanded = false
    @ViewBuilder let footer: () -> Footer
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var hasSelection: Bool {
        filters.hasConstraints || layers.count != ProfileATrialKind.allCases.count
    }
    var body: some View {
        VStack(spacing:4) {
            if canFilter {
                Button {
                    withAnimation(reduceMotion ? nil : .easeOut(duration:0.16)) { expanded.toggle() }
                } label: {
                    ProfileMapIdentityBadge(user:user, accessorySymbol:expanded ? "chevron.up"
                        : hasSelection ? "line.3.horizontal.decrease.circle.fill" : "slider.horizontal.3")
                        .frame(minHeight:44).contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("@\(user.handle), search and filter map")
                .accessibilityValue(expanded ? "Expanded" : hasSelection ? "Filtered" : "Collapsed")
                .accessibilityIdentifier("profile-a.map-tools")
            } else {
                ProfileMapIdentityBadge(user:user).frame(minHeight:44).allowsHitTesting(false)
            }
            if canFilter && expanded {
                VStack(spacing:0) {
                    ProfileATrialFilterBar(state:$filters,entries:entries,section:nil)
                    HStack(spacing:6) {
                        layer(.visit, title:"POI", symbol:"mappin")
                        layer(.post, title:"Post", symbol:"photo.on.rectangle")
                        layer(.saved, title:"Saved", symbol:"bookmark")
                    }
                    .padding(.horizontal,16).padding(.bottom,6)
                    footer()
                }
                .padding(.top,4)
                .frame(maxWidth:348)
                .background(.regularMaterial,in:RoundedRectangle(cornerRadius:21,style:.continuous))
                .shadow(color:.black.opacity(0.10),radius:8,y:3)
                .transition(.opacity)
            }
        }
        .onChange(of:canFilter) { _, enabled in if !enabled { expanded=false } }
    }
    private func layer(_ kind:ProfileATrialKind,title:String,symbol:String)->some View {
        let selected=layers.contains(kind)
        return Button {
            if selected { layers.remove(kind) } else { layers.insert(kind) }
        } label: {
            HStack(spacing:5) {
                Image(systemName:symbol)
                Text(title)
                if selected { Image(systemName:"checkmark").font(.caption2.bold()) }
            }
            .font(.caption.weight(.semibold)).lineLimit(1)
            .foregroundStyle(selected ? Color.primary : Color.secondary)
            .frame(maxWidth:.infinity,minHeight:31)
            .background(Color.primary.opacity(selected ? 0.105 : 0.035),in:Capsule())
            .frame(minHeight:44).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(title)
            .accessibilityAddTraits(selected ? [.isSelected] : [])
            .accessibilityIdentifier("profile-a.layer."+kind.rawValue)
    }
}
