import Combine
import CoreLocation
import SwiftUI

/// The form doesn't need a network record in order to edit a demo visit.
struct CheckInEditBaseline {
    let id: UUID
    let placeID: UUID?
    let name: String?
    let origin: CLLocationCoordinate2D?
    let visibility: String
    let feeling: String
    var live: BackendMemory? = nil
}

/// Edit one visit, not the landmark or all visits grouped under it.
struct CheckInEditor: View {
    var store: BackendStore? = nil
    let memoryID: UUID
    @Environment(\.appEnv) private var environment
    @Environment(\.dismiss) private var dismiss
    @State private var baseline: CheckInEditBaseline?
    @State private var place: POI?
    @State private var audience = "private"
    @State private var feeling = ""
    @State private var issue: String?
    @State private var saving = false
    @State private var confirmPublic = false
    private let ratings: [RatedPOI.Endorsement] = [.hype, .solid, .meh, .questionable]

    private func isChanged(_ memory: CheckInEditBaseline) -> Bool {
        (place != nil && place?.id != memory.placeID) || audience != memory.visibility || feeling != memory.feeling
    }

    var body: some View {
        NavigationStack {
            Group {
                if let memory = baseline {
                    Form {
                        Section("Place") {
                            NavigationLink {
                                if let origin = memory.origin {
                                    CheckInPlacePicker(store: store, origin: origin, selectedID: place?.id ?? memory.placeID) {
                                        place = $0.id == memory.placeID ? nil : $0
                                    }
                                }
                            } label: { Label(place?.name ?? memory.name ?? "Choose a place", systemImage: "mappin") }
                            .disabled(memory.origin == nil)
                        }
                        Section("Who can see this?") {
                            Picker("Visibility", selection: $audience) {
                                Text("Only me").tag("private")
                                Text("Public").tag("public")
                            }.pickerStyle(.segmented)
                        }
                        Section("Feeling") {
                            HStack(spacing: 4) {
                                ForEach(ratings, id: \.self) { rating in
                                    Button {
                                        feeling = feeling == rating.rawValue ? "" : rating.rawValue
                                    } label: {
                                        POIFeedbackIcon(endorsement: rating, set: .emoji, size: 27)
                                            .frame(maxWidth: .infinity, minHeight: 44)
                                            .background(feeling == rating.rawValue ? Color.primary.opacity(0.09) : .clear, in: Capsule())
                                    }.buttonStyle(.plain).accessibilityLabel(rating.rawValue)
                                     .accessibilityAddTraits(feeling == rating.rawValue ? .isSelected : [])
                                }
                                Menu {
                                    ForEach(POICustomFeeling.choices, id: \.self) { emoji in Button(emoji) { feeling = emoji } }
                                } label: {
                                    Group {
                                        if let emoji = POICustomFeeling.normalized(feeling) { Text(emoji).font(.title2) }
                                        else { Image(systemName: "face.smiling").foregroundStyle(.secondary) }
                                    }.frame(maxWidth: .infinity, minHeight: 44)
                                }.accessibilityLabel("Other feelings")
                            }
                            if !feeling.isEmpty { Button("Clear feeling") { feeling = "" } }
                        }
                        if let issue { Text(issue).font(.footnote).foregroundStyle(.secondary) }
                    }.disabled(saving)
                } else if let issue {
                    ContentUnavailableView {
                        Label("Can't edit this check-in", systemImage: "exclamationmark.circle")
                    } description: { Text(issue) } actions: { Button("Try again") { Task { await load() } } }
                } else { ProgressView() }
            }
            .navigationTitle("Edit check-in").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(saving) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if baseline?.visibility == "private" && audience == "public" { confirmPublic = true }
                        else { save() }
                    }.disabled(saving || baseline.map(isChanged) != true)
                }
            }
            .confirmationDialog("Make this check-in public?", isPresented: $confirmPublic, titleVisibility: .visible) {
                Button("Make public") { save() }
                Button("Cancel", role: .cancel) {}
            } message: { Text("Others will be able to see this visit and its photos or videos. Its original date stays the same.") }
        }
        .interactiveDismissDisabled(saving)
        .task { await load() }
    }

    private func load() async {
        issue = nil
        do {
            let record: CheckInEditBaseline
            if let store {
                let live = try await store.editableCheckIn(id: memoryID)
                record = .init(id: live.id, placeID: live.place?.id, name: live.place?.name,
                    origin: .init(latitude: live.location.latitude, longitude: live.location.longitude),
                    visibility: live.visibility, feeling: live.feedback?.endorsement ?? live.feedback?.customEmoji ?? "", live: live)
            } else {
                record = try environment.myMapArchive.demoEditableVisit(memoryID)
            }
            try Task.checkCancellation()
            audience = record.visibility
            feeling = record.feeling
            baseline = record
        } catch { if !Task.isCancelled { issue = error.localizedDescription } }
    }

    private func save() {
        guard let baseline, !saving else { return }
        saving = true
        Task {
            defer { saving = false }
            do {
                if let store, let live = baseline.live {
                    try await store.editCheckIn(live, newPlace: place, visibility: audience, feeling: feeling)
                } else {
                    try environment.myMapArchive.editDemoVisit(baseline, place: place, visibility: audience, feeling: feeling)
                }
                dismiss()
            }
            catch { issue = error.localizedDescription }
        }
    }
}

private struct CheckInPlacePicker: View {
    let store: BackendStore?
    let origin: CLLocationCoordinate2D
    let selectedID: UUID?
    let select: (POI) -> Void
    @Environment(\.appEnv) private var environment
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var places: [POI] = []
    @State private var loading = false
    @State private var unavailable = false

    var body: some View {
        List {
            Section {
                ForEach(places) { poi in
                    Button {
                        select(store?.canonicalPlaceForSelection(poi) ?? poi); dismiss()
                    } label: {
                        HStack {
                            Text(poi.name)
                            Spacer()
                            Text("\(Int(POISelectionPolicy.distance(from: origin, to: poi.coordinate))) m")
                                .font(.caption).foregroundStyle(.secondary)
                            if (store?.canonicalPlaceID(for: poi.id) ?? poi.id) == selectedID {
                                Image(systemName: "checkmark").accessibilityLabel("Selected")
                            }
                        }
                    }.foregroundStyle(.primary)
                }
                if loading { ProgressView() }
                else if unavailable { Text("Place search is unavailable. Try again later.").foregroundStyle(.secondary) }
                else if places.isEmpty { Text("No matching places nearby.").foregroundStyle(.secondary) }
            } header: { Text("Within 500 m of your original check-in") }
        }
        .navigationTitle("Correct place").navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "Search places")
        .task(id: query) {
            let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
            let anchor = origin
            @MainActor func ranked(_ rows: [POI]) -> [POI] {
                var seen = Set<UUID>()
                return rows.filter {
                    (term.isEmpty || $0.name.localizedStandardContains(term))
                        && POISelectionPolicy.distance(from: anchor, to: $0.coordinate) <= POISelectionPolicy.searchRadius
                        && seen.insert(store?.canonicalPlaceID(for: $0.id) ?? $0.id).inserted
                }.sorted { POISelectionPolicy.distance(from: anchor, to: $0.coordinate) < POISelectionPolicy.distance(from: anchor, to: $1.coordinate) }
            }
            let publicPlaces = store?.ownPublicPOIs ?? PreviewData.sampleRatedPOIs
            let history = ranked(environment.myMapArchive.privatePOIs.map(\.poi) + publicPlaces.map(\.poi))
            places = history
            loading = true; unavailable = false
            if !term.isEmpty { try? await Task.sleep(for: .milliseconds(220)) }
            guard !Task.isCancelled else { return }
            let repo = environment.nearbyPOIRepo
            let search = term.isEmpty ? repo.nearResult(anchor) : repo.searchResult(term, near: anchor)
            for await result in search.values {
                guard !Task.isCancelled else { return }
                places = ranked(history + result.places.map(\.poi))
                unavailable = result.issue != nil
                loading = false
            }
        }
    }
}
