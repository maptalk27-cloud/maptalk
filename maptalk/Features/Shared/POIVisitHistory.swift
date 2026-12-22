import SwiftUI

struct POIVisitHistory: View {
    let place: POI
    let visits: [RatedPOI.CheckIn]
    let mediaIDs: [UUID: [UUID]]
    let current: UUID?
    let zoom: Namespace.ID
    let play: (UUID) -> Void
    @Environment(\.dismiss) private var dismiss

    private func moment(_ entry: RatedPOI.CheckIn) -> some View {
        let firstID = mediaIDs[entry.id]?.first ?? entry.media.first?.id
        let media = entry.media.first { $0.id == firstID }
        return HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 7) {
                    Text(entry.activityDate, style: .time).font(.subheadline).foregroundStyle(.secondary)
                    if let mood = entry.customEmoji ?? entry.endorsement.flatMap({ PlaceMetrics.emoji[$0] }) { Text(mood) }
                }
                if let note = entry.comment, !note.isEmpty { Text(note).font(.body) }
            }
            Spacer(minLength: 0)
            if let firstID {
                Button { play(firstID) } label: {
                    ZStack {
                        if let media, let url = ProfileArchiveSource.poster([media]) {
                            MapImage(url: url, thumbnailSize: CGSize(width: 58, height: 58)) { image in
                                image.resizable().scaledToFill()
                            } placeholder: { Color.secondary.opacity(0.1) }
                        } else {
                            Color.secondary.opacity(0.12)
                            if media == nil { Image(systemName: "icloud.and.arrow.down").foregroundStyle(.secondary) }
                        }
                        if case .video = media?.kind {
                            Image(systemName: "play.fill").foregroundStyle(.white).shadow(radius: 3)
                        }
                    }
                    .frame(width: 58, height: 58)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
                .matchedTransitionSource(id: entry.id, in: zoom)
                .accessibilityLabel("Open check-in media")
            }
        }
    }

    var body: some View {
        let days = Dictionary(grouping: visits) { POIVisitDay.key(for: $0, coordinate: place.coordinate) }
        let dates = days.keys.sorted(by: >)
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(dates, id: \.self) { day in
                            VStack(alignment: .leading, spacing: 14) {
                                Text(ProfileFilterState.visitDate(day) ?? days[day]?.first?.activityDate ?? .now, format: .dateTime.month(.wide).day().year())
                                    .font(.headline).accessibilityAddTraits(.isHeader)
                                ForEach(days[day] ?? []) { entry in
                                    moment(entry).id(entry.id)
                                }
                            }
                            .padding(.leading, 23).padding(.bottom, 32)
                            .background(alignment: .topLeading) {
                                VStack(spacing: 4) {
                                    Circle().fill(day == dates.first ? Color.teal : Color.secondary.opacity(0.5))
                                        .frame(width: 9, height: 9)
                                    if day != dates.last {
                                        Rectangle().fill(.quaternary).frame(width: 1)
                                    }
                                }
                                .padding(.top, 6)
                            }
                        }
                    }
                    .padding(22)
                }
                .onChange(of: current) { _, id in
                    if let id { proxy.scrollTo(id) }
                }
            }
            .foregroundStyle(Color.primary)
            .navigationTitle(place.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                }
            }
        }
    }
}
