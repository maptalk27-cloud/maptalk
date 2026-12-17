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
private struct ProfileTimeline {
    struct Group: Hashable {
        let city: String
        let kind: ProfileATrialKind
    }
    let boundaries: [Date]
    let counts: [Int]
    let cities: [String]
    let dated: [Group: [Int: Int]]
    let undated: [Group: Int]
    var all: Range<Int> { counts.indices }

    init(entries: [ProfileATrialEntry], calendar: Calendar = .current) {
        let samples = entries.map { entry in
            (Group(city: ProfileATrialFilterState.city(entry), kind: entry.kind),
             entry.date == .distantPast ? nil : ProfileATrialFilterState.calendarDay(entry))
        }
        let dates = samples.compactMap { $0.1 }
        let first = dates.min() ?? .now
        let last = dates.max() ?? first
        let origin = calendar.startOfDay(for: first)
        let length = dates.isEmpty ? 0 : 1 + (calendar.dateComponents([.day], from: origin, to: last).day ?? 0)
        boundaries = (0...length).map { calendar.date(byAdding: .day, value: $0, to: origin) ?? origin }
        var totals = Array(repeating: 0, count: length)
        var dated: [Group: [Int: Int]] = [:]
        var undated: [Group: Int] = [:]
        for (group, date) in samples {
            guard let date else { undated[group, default: 0] += 1; continue }
            let index = calendar.dateComponents([.day], from: origin, to: date).day ?? 0
            totals[index] += 1
            dated[group, default: [:]][index, default: 0] += 1
        }
        counts = totals
        self.dated = dated
        self.undated = undated
        cities = Set(samples.map { $0.0.city }).sorted()
    }

    func selection(for filters: UserMapHomeView.FilterState) -> Range<Int> {
        guard filters.datePreset == .custom, !counts.isEmpty else { return all }
        let lower = boundaries.lastIndex { $0 <= filters.customStartDate } ?? 0
        let upper = boundaries.firstIndex { $0 > filters.customEndDate } ?? counts.count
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
    @Binding private var filters: UserMapHomeView.FilterState
    @State private var selectedCities: Set<String>
    @State private var selectedLayers: Set<ProfileATrialKind>
    private let layers: Binding<Set<ProfileATrialKind>>?
    @State private var selection: Range<Int>?
    private let timeline: ProfileTimeline

    init(entries: [ProfileATrialEntry], filters: Binding<UserMapHomeView.FilterState>,
         layers: Binding<Set<ProfileATrialKind>>? = nil) {
        let data = ProfileTimeline(entries: entries)
        timeline = data
        _filters = filters
        self.layers = layers
        _selectedLayers = State(initialValue: layers?.wrappedValue ?? Set(ProfileATrialKind.allCases))
        _selectedCities = State(initialValue: filters.wrappedValue.cities)
        _selection = State(initialValue: filters.wrappedValue.datePreset == .custom
            ? data.selection(for: filters.wrappedValue) : nil)
    }

    private var range: Range<Int> {
        guard let selection, selection.upperBound <= timeline.counts.count else { return timeline.all }
        return selection
    }

    private func includes(_ group: ProfileTimeline.Group) -> Bool {
        selectedLayers.contains(group.kind) && (selectedCities.isEmpty || selectedCities.contains(group.city))
    }

    private var allLayers: Bool { selectedLayers.count == ProfileATrialKind.allCases.count }

    private var histogram: [Int] {
        guard !selectedCities.isEmpty || !allLayers else { return timeline.counts }
        return timeline.dated.reduce(into: Array(repeating: 0, count: timeline.counts.count)) { bins, item in
            guard includes(item.key) else { return }
            for (index, count) in item.value { bins[index] += count }
        }
    }

    var body: some View {
        let bins = histogram
        let undated = timeline.undated.reduce(0) { count, item in
            count + (includes(item.key) ? item.value : 0)
        }
        let total = bins[range].reduce(0, +) + (range == timeline.all ? undated : 0)
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text(layers != nil ? "Type" : (bins.isEmpty ? "Where" : "When")).font(.headline)
                Spacer()
                Button("Reset") {
                    selectedLayers = Set(ProfileATrialKind.allCases)
                    selectedCities = []; selection = nil
                }
                    .font(.subheadline)
                    .disabled(allLayers && selectedCities.isEmpty && range == timeline.all)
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
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 8)], spacing: 8) {
                    cityButton("All", selected: selectedCities.isEmpty) { selectedCities = [] }
                    ForEach(timeline.cities, id: \.self) { city in
                        cityButton(city, selected: selectedCities.contains(city)) {
                            if !selectedCities.insert(city).inserted { selectedCities.remove(city) }
                        }
                    }
                }
            }
            Button {
                var result = UserMapHomeView.FilterState()
                result.cities = selectedCities
                if range != timeline.all {
                    result.datePreset = .custom
                    result.customStartDate = timeline.boundaries[range.lowerBound]
                    result.customEndDate = timeline.endDate(range)
                }
                filters = result
                layers?.wrappedValue = selectedLayers
                dismiss()
            } label: {
                Text(total == 1 ? "Show 1 result" : "Show \(total) results")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 46)
                    .foregroundStyle(.white)
                    .background(Color.black, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 22)
        .padding(.top, 28)
        .padding(.bottom, 12)
    }

    private func typeButton(_ kind: ProfileATrialKind, _ title: LocalizedStringKey) -> some View {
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

    private func cityButton(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(verbatim: title).font(.subheadline).lineLimit(1).minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, minHeight: 38)
                .foregroundStyle(selected ? Color.primary : .secondary)
                .background(Color.primary.opacity(selected ? 0.1 : 0.035), in: Capsule())
                .overlay { if selected { Capsule().strokeBorder(.primary.opacity(0.45)) } }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
