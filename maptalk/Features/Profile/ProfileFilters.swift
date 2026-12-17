import SwiftUI

struct ProfileFilterState: Equatable {
    var cities: Set<String> = []
    var dates: Range<Date>?
    var hasConstraints: Bool { dates != nil || !cities.isEmpty }

    func filtered(entries: [ProfileEntry], section: ProfileKind?) -> [ProfileEntry] {
        if section == nil && !hasConstraints { return entries }
        return entries.filter { entry in
            if let section, entry.kind != section { return false }
            if let dates, entry.date == .distantPast || !dates.contains(Self.calendarDay(entry)) { return false }
            return cities.isEmpty || cities.contains(Self.city(entry))
        }
    }

    static func calendarDay(_ entry: ProfileEntry) -> Date {
        guard let key = entry.checkIn?.visitDay else { return entry.date }
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return entry.date }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12)) ?? entry.date
    }

    static func city(_ entry: ProfileEntry) -> String {
        let id = entry.post?.id ?? entry.poi?.poi.id ?? entry.placeID.flatMap(UUID.init(uuidString:))
        if let id, let label = PreviewData.locationLabel(for: id), let city = UserMapCity.city(from: label) { return city }
        guard let coordinate = entry.coordinate else { return "Unknown location" }
        return UserMapCity.label(for: coordinate)
    }
}

struct ProfileFilterBar: View {
    @Binding var state: ProfileFilterState
    let entries: [ProfileEntry]
    let section: ProfileKind
    @State private var showingFilters = false

    var body: some View {
        let filtered = state.hasConstraints
        Button { showingFilters = true } label: {
            Image(systemName: filtered ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease")
                .font(.system(size: filtered ? 19 : 16, weight: .medium))
                .foregroundStyle(filtered ? Color.primary : Color.secondary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Filter")
        .accessibilityValue(filtered ? "Filters applied" : "No filters")
        .accessibilityIdentifier("profile-c.filter")
        .sheet(isPresented: $showingFilters) {
            ProfileRangeFilterSheet(entries: entries.filter { $0.kind == section }, filters: $state)
                .presentationBackground(Color(.systemBackground))
                .presentationDetents([.height(410), .large])
                .presentationDragIndicator(.visible)
        }
        .onChange(of: section) { showingFilters = false }
        #if DEBUG && targetEnvironment(simulator)
        .onAppear {
            if MyMapLayoutComparisonPreview.isRequested && ProcessInfo.processInfo.arguments.contains("--compare-filter") {
                showingFilters = true
            }
        }
        #endif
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
    @Binding var filters: ProfileFilterState
    @Binding var layers: Set<ProfileKind>
    @Binding var editing: Bool
    let entries: [ProfileEntry]
    @Binding var showingFilters: Bool

    private var filtered: Bool { filters.hasConstraints || layers.count != ProfileKind.allCases.count }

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
