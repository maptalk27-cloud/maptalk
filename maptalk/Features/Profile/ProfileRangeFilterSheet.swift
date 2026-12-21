import Combine
import SwiftUI

private struct ProfileTimelineSlider: View {
    let bins: [Int]
    @Binding var selection: Range<Int>
    let label: (Int) -> String
    private enum Part { case start, end, span }
    @State private var drag: (part: Part, origin: Range<CGFloat>, live: Range<CGFloat>)?

    private var days: Range<CGFloat> {
        CGFloat(selection.lowerBound)..<CGFloat(selection.upperBound)
    }

    var body: some View {
        GeometryReader { geo in
            let width = max(1, geo.size.width - 56)
            let step = width / CGFloat(bins.count)
            let display = drag?.live ?? days
            let left = 14 + step * display.lowerBound
            let right = 42 + step * display.upperBound
            ZStack(alignment: .topLeading) {
                Canvas { context, _ in
                    // Aggregate just the paint, never the day selection.
                    let count = min(bins.count, max(1, Int(width / 5)))
                    var ticks = Array(repeating: 0, count: count)
                    for i in bins.indices { ticks[i * count / bins.count] += bins[i] }
                    let peak = CGFloat(max(1, ticks.max() ?? 1))
                    for i in ticks.indices where ticks[i] > 0 {
                        let height = 3 + 10 * CGFloat(ticks[i]) / peak
                        let x = 28 + width * (CGFloat(i) + 0.5) / CGFloat(count)
                        let rect = CGRect(x: x - 1, y: 19 - height, width: 2, height: height)
                        context.fill(Path(roundedRect: rect, cornerRadius: 1),
                                     with: .color(.primary.opacity(x >= left + 14 && x <= right - 14 ? 0.28 : 0.09)))
                    }
                }
                Capsule().fill(.primary.opacity(0.12)).frame(height: 2).offset(y: 24)
                Capsule().fill(.primary).frame(width: right - left, height: 2).offset(x: left, y: 24)
                handle(start: true).position(x: left, y: 25)
                handle(start: false).position(x: right, y: 25)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    if drag == nil {
                        let x = value.startLocation.x
                        let edge = min(22, (right - left) / 3)
                        let part: Part = x <= left + edge ? .start : (x >= right - edge ? .end : .span)
                        drag = (part, days, days)
                    }
                    guard let drag else { return }
                    move(drag.part, from: drag.origin, by: value.translation.width / step)
                }
                .onEnded { _ in withAnimation(.easeOut(duration: 0.12)) { drag = nil } })
        }
        .frame(height: 50)
    }

    private func handle(start: Bool) -> some View {
        Circle().fill(Color(.systemBackground))
            .overlay { Circle().strokeBorder(.primary, lineWidth: 2) }
            .frame(width: 21, height: 21)
            .frame(width: 44, height: 44)
            .accessibilityElement()
            .accessibilityLabel(start ? "Start date" : "End date")
            .accessibilityValue(label(start ? selection.lowerBound : selection.upperBound - 1))
            .accessibilityAdjustableAction { direction in
                move(start ? .start : .end, from: days, by: direction == .increment ? 1 : -1)
            }
    }

    private func move(_ part: Part, from original: Range<CGFloat>, by offset: CGFloat) {
        let lower = original.lowerBound, upper = original.upperBound
        let next: Range<CGFloat>
        switch part {
        case .start: next = min(upper - 1, max(0, lower + offset))..<upper
        case .end: next = lower..<max(lower + 1, min(CGFloat(bins.count), upper + offset))
        case .span:
            let delta = min(CGFloat(bins.count) - upper, max(-lower, offset))
            next = (lower + delta)..<(upper + delta)
        }
        drag?.live = next
        let start = Int(next.lowerBound.rounded())
        let end = part == .span ? start + Int(upper - lower) : Int(next.upperBound.rounded())
        let snapped = start..<end
        if snapped != selection { selection = snapped }
    }
}

/// Calendar buckets use the same visit-local days as the archive. A half-open
/// range keeps the two handles distinct even when just one day is selected.
private final class ProfileTimeline: ObservableObject {
    struct Sample {
        let id: String
        let kind: ProfileKind
        let day: Int?
    }
    let boundaries: [Date]
    let counts: [Int]
    let samples: [Sample]
    let tree: ProfilePlaceTree
    var all: Range<Int> { counts.indices }

    init(entries: [ProfileEntry], calendar: Calendar = .current) {
        tree = ProfilePlaceTree(entries: entries, regions: CityResolver.shared.regions)
        let days = entries.map { $0.date == .distantPast ? nil : ProfileFilterState.calendarDay($0) }
        let dates = days.compactMap { $0 }
        let first = dates.min() ?? .now
        let last = dates.max() ?? first
        let origin = calendar.startOfDay(for: first)
        let length = dates.isEmpty ? 0 : 1 + (calendar.dateComponents([.day], from: origin, to: last).day ?? 0)
        boundaries = (0...length).map { calendar.date(byAdding: .day, value: $0, to: origin) ?? origin }
        var totals = Array(repeating: 0, count: length)
        samples = zip(entries, days).map { entry, date in
            let day = date.map { calendar.dateComponents([.day], from: origin, to: $0).day ?? 0 }
            if let day { totals[day] += 1 }
            return Sample(id: entry.id, kind: entry.kind, day: day)
        }
        counts = totals
    }

    func selection(for filters: ProfileFilterState) -> Range<Int> {
        guard let dates = filters.dates, !counts.isEmpty else { return all }
        let lower = boundaries.lastIndex { $0 <= dates.lowerBound } ?? 0
        let upper = boundaries.firstIndex { $0 >= dates.upperBound } ?? counts.count
        return min(lower, counts.count - 1)..<max(min(lower + 1, counts.count), upper)
    }

    func endDate(_ range: Range<Int>) -> Date {
        boundaries[range.upperBound].addingTimeInterval(-1)
    }

    func label(_ date: Date) -> String {
        date.formatted(.dateTime.month(.abbreviated).day().year())
    }
}

struct ProfileRangeFilterSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Binding private var filters: ProfileFilterState
    static let detents: Set<PresentationDetent> = [.height(480), .large]
    static let mapDetents: Set<PresentationDetent> = [.height(558), .large]

    @State private var draft: ProfileFilterState
    @State private var selectedLayers: Set<ProfileKind>
    private let layers: Binding<Set<ProfileKind>>?
    @State private var selection: Range<Int>?
    @State private var query = ""
    @State private var expanded: Set<Int> = []
    @FocusState private var searching: Bool
    @StateObject private var timeline: ProfileTimeline

    init(entries: [ProfileEntry], filters: Binding<ProfileFilterState>,
         layers: Binding<Set<ProfileKind>>? = nil) {
        _timeline = StateObject(wrappedValue: ProfileTimeline(entries: entries))
        _filters = filters
        self.layers = layers
        _selectedLayers = State(initialValue: layers?.wrappedValue ?? Set(ProfileKind.allCases))
        _draft = State(initialValue: filters.wrappedValue)
    }

    private var range: Range<Int> { selection ?? timeline.all }
    private var selectedIDs: Set<String> { draft.placeRecordIDs }
    private var allLayers: Bool { selectedLayers.count == ProfileKind.allCases.count }

    var body: some View {
        let scope = timeline.samples.filter { selectedLayers.contains($0.kind) }
        let eligible = Set(scope.compactMap { item in
            (item.day.map(range.contains) ?? (range == timeline.all)) ? item.id : nil
        })
        let bins = selectedIDs.isEmpty && allLayers ? timeline.counts :
            scope.reduce(into: Array(repeating: 0, count: timeline.counts.count)) { bins, sample in
                if let day = sample.day, selectedIDs.isEmpty || selectedIDs.contains(sample.id) { bins[day] += 1 }
            }
        let total = selectedIDs.isEmpty ? eligible.count : eligible.intersection(selectedIDs).count
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(layers != nil ? "Type" : (bins.isEmpty ? "Where" : "When")).font(.headline)
                Spacer()
                Button("Reset") {
                    selectedLayers = Set(ProfileKind.allCases)
                    draft = .init(); selection = nil
                    query = ""; expanded = []; searching = false
                }
                    .font(.subheadline)
                    .disabled(allLayers && selectedIDs.isEmpty && range == timeline.all && query.isEmpty)
            }
            if layers != nil {
                HStack(spacing: 8) {
                    typeButton(.post, "Posts")
                    typeButton(.visit, "Visits")
                    typeButton(.saved, "Saved")
                }
                Text(bins.isEmpty ? "Where" : "When").font(.headline)
            }
            if !bins.isEmpty {
                VStack(spacing: 8) {
                    HStack {
                        Text(timeline.label(timeline.boundaries[range.lowerBound]))
                        Spacer()
                        if range.count > 1 { Text(timeline.label(timeline.endDate(range))) }
                    }
                    .font(.subheadline.monospacedDigit())
                    if bins.count > 1 {
                        ProfileTimelineSlider(bins: bins, selection: Binding(
                            get: { range }, set: { selection = $0 == timeline.all ? nil : $0 }),
                            label: { timeline.label(timeline.boundaries[$0]) })
                    }
                }
                Text("Where").font(.headline)
            }
            placePicker(eligible: eligible)
            Button { dismiss() } label: {
                Text(total == 1 ? "Show 1 result" : "Show \(total) results")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 46)
                    .foregroundStyle(Color(.systemBackground))
                    .background(Color.primary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 22)
        .padding(.top, 28)
        .padding(.bottom, 12)
        .onAppear {
            if filters.dates != nil { selection = timeline.selection(for: filters) }
        }
        .onDisappear {
            var result = draft
            result.dates = range == timeline.all ? nil :
                timeline.boundaries[range.lowerBound]..<timeline.boundaries[range.upperBound]
            if filters != result { filters = result }
            if let layers, layers.wrappedValue != selectedLayers { layers.wrappedValue = selectedLayers }
        }
    }

    private func typeButton(_ kind: ProfileKind, _ title: LocalizedStringKey) -> some View {
        let selected = selectedLayers.contains(kind)
        return Button {
            if selected { selectedLayers.remove(kind) } else { selectedLayers.insert(kind) }
        } label: {
            HStack(spacing: 7) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 17, weight: .medium))
                Text(title).font(.subheadline.weight(.medium)).lineLimit(1)
            }
            .foregroundStyle(selected ? Color.primary : Color.secondary)
            .frame(maxWidth: .infinity, minHeight: 40)
            .background(Color.primary.opacity(selected ? 0.075 : 0.025), in: Capsule())
            .frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(selected && selectedLayers.count == 1)
        .accessibilityLabel(Text(title))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("profile-c.map.layer." + kind.rawValue)
    }

    private func placePicker(eligible: Set<String>) -> some View {
        let rows = timeline.tree.rows(query: query, expanded: expanded)
        let isSearch = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return VStack(spacing: 4) {
            HStack(spacing: 9) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search countries, regions or cities", text: $query)
                    .textFieldStyle(.plain).font(.callout)
                    .autocorrectionDisabled().submitLabel(.search)
                    .focused($searching).onSubmit { searching = false }
                    .accessibilityIdentifier("profile.filter.search")
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.leading, 13).padding(.trailing, query.isEmpty ? 12 : 0)
            .frame(height: 44)
            .background(Color(.secondarySystemFill), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(rows) { row in
                        placeRow(row, eligible: eligible, isSearch: isSearch)
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .id(isSearch)
            .overlay {
                if rows.isEmpty {
                    Text(isSearch ? "No matching regions or cities" : "No regions or cities yet")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }
        }
        .buttonStyle(.plain)
    }

    private func placeRow(_ row: ProfilePlaceTree.Row, eligible: Set<String>, isSearch: Bool) -> some View {
        let node = timeline.tree.nodes[row.id]
        let all = node.records.isSubset(of: selectedIDs)
        let partial = !all && !selectedIDs.isDisjoint(with: node.records)
        let opens = !isSearch && !node.children.isEmpty
        let open = expanded.contains(node.id)
        let count = node.records.intersection(eligible).count
        func toggle() { draft.toggle(node, in: timeline.tree) }
        return HStack(spacing: 0) {
            Button(action: toggle) {
                Image(systemName: all ? "checkmark.circle.fill" : partial ? "minus.circle.fill" : "circle")
                    .font(.system(size: 20, weight: .regular))
                    .foregroundStyle(all || partial ? Color.primary : Color(.tertiaryLabel))
                    .frame(width: 44, height: 46).contentShape(Rectangle())
            }
            .accessibilityLabel(node.title)
            .accessibilityValue(all ? "Selected" : partial ? "Partially selected" : "Not selected")
            .accessibilityAddTraits(all ? .isSelected : [])
            Button {
                if opens {
                    withAnimation(.easeInOut(duration: 0.19)) {
                        if !expanded.insert(node.id).inserted { expanded.remove(node.id) }
                    }
                } else { toggle() }
            } label: {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: node.title).font(.body.weight(row.depth == 0 ? .medium : .regular))
                            .lineLimit(2).multilineTextAlignment(.leading)
                        if isSearch && !node.context.isEmpty {
                            Text(verbatim: node.context).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                    Text(count, format: .number).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                    if !isSearch {
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary).rotationEffect(.degrees(open ? 90 : 0))
                            .opacity(opens ? 1 : 0).frame(width: 14)
                    }
                }
                .padding(.vertical, 5).frame(minHeight: 46).contentShape(Rectangle())
            }
            .accessibilityHint(opens ? (open ? "Collapse" : "Expand") : "Toggle selection")
        }
        .padding(.leading, CGFloat(row.depth) * 17)
        .transition(.opacity)
    }
}
