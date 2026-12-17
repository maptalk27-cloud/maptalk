import SwiftUI

/// Sample references for the on-device writing experiment. Opening this preview
/// never reads account records, asks for Photos permission, or fetches media.
struct MapInlineMemoryItem: Identifiable, Hashable {
    enum Scene: Hashable { case coast, grove, ridge }
    enum Kind: String, Hashable { case visit = "Check-in", post = "Post" }

    let id: UUID
    let title: String
    let detail: String
    let moment: String
    let kind: Kind
    let scene: Scene
    let placeCategory: POICategory

    static let samples: [Self] = [
        .init(id: UUID(uuidString: "33E35000-9700-4191-8000-000000000001")!,
              title: "Hulopoʻe Bay", detail: "Left my sandals by the steps and followed the edge of the tide until the beach curved out of sight.",
              moment: "8:12 AM", kind: .visit, scene: .coast, placeCategory: .viewpoint),
        .init(id: UUID(uuidString: "33E35000-9700-4191-8000-000000000002")!,
              title: "Dole Park", detail: "Coffee on a bench under the Cook pines. We sat long enough to watch the patch of shade cross the path.",
              moment: "12:46 PM", kind: .post, scene: .grove, placeCategory: .viewpoint),
        .init(id: UUID(uuidString: "33E35000-9700-4191-8000-000000000003")!,
              title: "Keahiakawelo", detail: "For a few minutes before sunset the stones were brighter than the sky. We stayed until the red went quiet.",
              moment: "5:38 PM", kind: .visit, scene: .ridge, placeCategory: .viewpoint),
        .init(id: UUID(uuidString: "33E35000-9700-4191-8000-000000000004")!,
              title: "Island coffee stop", detail: "Two coffees to take back to the beach.",
              moment: "9:10 AM", kind: .visit, scene: .grove, placeCategory: .coffee),
        .init(id: UUID(uuidString: "33E35000-9700-4191-8000-000000000005")!,
              title: "Four Seasons Lānaʻi", detail: "Back on the terrace, just in time for the evening breeze.",
              moment: "6:24 PM", kind: .visit, scene: .coast, placeCategory: .hotel)
    ]

    // In the example Post, the author chose the bay, the coffee stop, then the hotel.
    static let sampleCollection = [samples[0].id, samples[3].id, samples[4].id]
}

/// A scalable local print, used for both thumbnail and reading surfaces. No map
/// tile lookups or image-loading views are necessary even on first launch.
struct MapInlineMemoryArtwork: View {
    let item: MapInlineMemoryItem

    var body: some View {
        Canvas { context, size in
            let width = size.width, height = size.height
            guard width > 0, height > 0 else { return }
            let scene = item.scene
            let colors: (sky: UInt32, glow: UInt32, back: UInt32, mid: UInt32, front: UInt32)
            switch scene {
            case .coast: colors = (0x9FCAC9, 0xEEF0CA, 0x7EA29C, 0x5D9C9C, 0x336F72)
            case .grove: colors = (0xB3C2AD, 0xE7DAB8, 0x9AAD8D, 0x758F74, 0x45675B)
            case .ridge: colors = (0xCCA59A, 0xF5D1A8, 0xBB8F85, 0xAA705B, 0x854E44)
            }
            func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { .init(x: x * width, y: y * height) }
            func ink(_ n: UInt32) -> Color {
                Color(red: Double((n >> 16) & 255) / 255, green: Double((n >> 8) & 255) / 255,
                      blue: Double(n & 255) / 255)
            }
            func fill(_ color: UInt32, _ outline: (inout Path) -> Void) {
                var path = Path(); outline(&path); path.closeSubpath()
                context.fill(path, with: .color(ink(color)))
            }
            let bounds = CGRect(origin: .zero, size: size)
            context.fill(Path(bounds), with: .linearGradient(Gradient(colors: [ink(colors.sky), ink(colors.glow)]),
                                                              startPoint: .zero, endPoint: p(0.2, 1)))
            let diameter = min(width, height) * 0.19
            let sunPosition = p(scene == .ridge ? 0.32 : 0.74, 0.32)
            let sun = CGRect(x: sunPosition.x - diameter / 2, y: sunPosition.y - diameter / 2,
                             width: diameter, height: diameter)
            context.fill(Path(ellipseIn: sun), with: .color(ink(0xFFF0CB).opacity(0.85)))

            fill(colors.back) { land in
                land.move(to: p(0, 0.49)); land.addQuadCurve(to: p(0.28, 0.49), control: p(0.09, 0.36))
                land.addQuadCurve(to: p(0.57, 0.53), control: p(0.45, 0.57))
                land.addQuadCurve(to: p(1, 0.47), control: p(0.79, 0.37))
                land.addLine(to: p(1, 1)); land.addLine(to: p(0, 1))
            }
            switch scene {
            case .coast:
                fill(colors.mid) { sea in
                    sea.move(to: p(0, 0.57)); sea.addLine(to: p(1, 0.57)); sea.addLine(to: p(1, 1)); sea.addLine(to: p(0, 1))
                }
                fill(0xDECEAA) { shore in
                    shore.move(to: p(0, 0.62)); shore.addQuadCurve(to: p(0.40, 0.70), control: p(0.09, 0.71))
                    shore.addQuadCurve(to: p(0.56, 0.78), control: p(0.74, 0.71))
                    shore.addQuadCurve(to: p(0.49, 1), control: p(0.23, 0.92)); shore.addLine(to: p(0, 1))
                }
                var ripples = Path()
                for (x, y, length): (CGFloat, CGFloat, CGFloat) in [(0.63, 0.64, 0.1), (0.79, 0.70, 0.13), (0.72, 0.85, 0.19)] {
                    ripples.move(to: p(x, y)); ripples.addQuadCurve(to: p(x + length, y), control: p(x + length / 2, y + 0.012))
                }
                context.stroke(ripples, with: .color(.white.opacity(0.55)), lineWidth: max(1, height * 0.006))
            case .grove:
                fill(colors.mid) { meadow in
                    meadow.move(to: p(0, 0.73)); meadow.addQuadCurve(to: p(1, 0.66), control: p(0.65, 0.56))
                    meadow.addLine(to: p(1, 1)); meadow.addLine(to: p(0, 1))
                }
                func pine(_ x: CGFloat, _ top: CGFloat, _ bottom: CGFloat) {
                    let span = min(width * 0.078, height * (bottom - top) * 0.22)
                    let cx = width * x, topY = height * top, h = (bottom - top) * height
                    fill(colors.front) { tree in
                        tree.move(to: .init(x: cx, y: topY))
                        for (dx, dy): (CGFloat, CGFloat) in [(0.58, 0.43), (0.28, 0.40), (0.78, 0.66), (0.44, 0.62), (1, 0.88), (0.10, 0.83), (0.10, 1), (-0.1, 1), (-0.1, 0.83), (-1, 0.88), (-0.45, 0.62), (-0.78, 0.66), (-0.27, 0.40), (-0.58, 0.43)] {
                            tree.addLine(to: .init(x: cx + span * dx, y: topY + h * dy))
                        }
                    }
                }
                pine(0.13, 0.12, 0.93); pine(0.28, 0.28, 0.86); pine(0.86, 0.22, 0.88)
            case .ridge:
                fill(colors.mid) { ridge in
                    ridge.move(to: p(0, 0.66)); ridge.addLine(to: p(0.14, 0.59)); ridge.addLine(to: p(0.26, 0.61))
                    ridge.addLine(to: p(0.37, 0.54)); ridge.addLine(to: p(0.51, 0.61)); ridge.addLine(to: p(0.65, 0.57)); ridge.addLine(to: p(1, 0.72))
                    ridge.addLine(to: p(1, 1)); ridge.addLine(to: p(0, 1))
                }
                fill(colors.front) { rocks in
                    rocks.move(to: p(0, 0.80)); rocks.addLine(to: p(0.24, 0.84)); rocks.addLine(to: p(0.47, 0.77))
                    rocks.addLine(to: p(0.54, 0.76)); rocks.addLine(to: p(0.55, 0.68)); rocks.addLine(to: p(0.60, 0.62)); rocks.addLine(to: p(0.67, 0.62)); rocks.addLine(to: p(0.71, 0.74)); rocks.addLine(to: p(1, 0.77))
                    rocks.addLine(to: p(1, 1)); rocks.addLine(to: p(0, 1))
                }
            }
        }
        .accessibilityHidden(true)
    }
}

struct MapInlineMemoryPicker: View {
    let items: [MapInlineMemoryItem]
    let insertsOnSelection: Bool
    let onSave: ([UUID]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selection: [UUID]

    init(items: [MapInlineMemoryItem], selectedIDs: [UUID], insertsOnSelection: Bool = false,
         onSave: @escaping ([UUID]) -> Void) {
        self.items = items
        self.insertsOnSelection = insertsOnSelection
        self.onSave = onSave
        let available = Set(items.map(\.id))
        _selection = State(initialValue: selectedIDs.filter { available.contains($0) })
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text(insertsOnSelection ? "Tap a memory to insert it here." : "Select memories in the order you want to read them.")
                        .font(.subheadline).foregroundStyle(.secondary)
                        .padding(.bottom, 16)
                    ForEach(items) { item in
                        row(item)
                        Divider()
                    }
                }
                .frame(maxWidth: 640).padding(.horizontal, 24).padding(.top, 10).padding(.bottom, 24)
            }
            .navigationTitle(insertsOnSelection ? "Insert a memory" : "Edit memories")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                if !insertsOnSelection {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { finish(selection) } }
                }
            }
        }
    }

    private func row(_ item: MapInlineMemoryItem) -> some View {
        let position = selection.firstIndex(of: item.id)
        return Button { toggle(item) } label: {
            HStack(spacing: 13) {
                MapInlineMemoryArtwork(item: item)
                    .frame(width: 60, height: 56)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 5) {
                    Text(item.title).font(.headline)
                    Text("\(item.kind.rawValue) · \(item.moment)").font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                indicator(position)
            }
            .padding(.vertical, 10).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(item.title), \(item.kind.rawValue), \(item.moment)")
        .accessibilityValue(Text(position.map { "Selected, number \($0 + 1)" } ?? ""))
        .accessibilityAddTraits(position != nil ? .isSelected : [])
        .accessibilityIdentifier("inline-memory-picker.row.\(item.id.uuidString)")
    }

    @ViewBuilder private func indicator(_ position: Int?) -> some View {
        if insertsOnSelection {
            Image(systemName: "plus.circle").font(.title3).foregroundStyle(.secondary)
        } else if let position {
            Text("\(position + 1)").font(.caption.weight(.bold)).monospacedDigit()
                .foregroundStyle(.background).frame(width: 25, height: 25).background(.primary, in: Circle())
        } else {
            Circle().strokeBorder(.secondary.opacity(0.45), lineWidth: 1.5).frame(width: 25, height: 25)
        }
    }

    private func toggle(_ item: MapInlineMemoryItem) {
        if insertsOnSelection { finish([item.id]); return }
        if let index = selection.firstIndex(of: item.id) { selection.remove(at: index) }
        else { selection.append(item.id) }
    }

    private func finish(_ ids: [UUID]) { onSave(ids); dismiss() }
}

struct MapInlineMemoryReader: View {
    let items: [MapInlineMemoryItem]
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var page = 0
    @State private var isPlaying = false

    private struct PlaybackStep: Equatable { let page: Int; let active: Bool }

    var body: some View {
        NavigationStack {
            Group {
                if items.isEmpty {
                    ContentUnavailableView("No memories", systemImage: "bookmark")
                } else {
                    VStack(spacing: 0) {
                        TabView(selection: $page) {
                            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                                ScrollView {
                                    VStack(alignment: .leading, spacing: 0) {
                                        MapInlineMemoryArtwork(item: item).aspectRatio(1.65, contentMode: .fit)
                                            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                                            .padding(.bottom, 22)
                                        Text("\(item.kind.rawValue) · \(item.moment)")
                                            .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                                        Text(item.title).font(.system(.largeTitle, design: .serif).weight(.medium))
                                            .padding(.top, 6).padding(.bottom, 12)
                                        Text(item.detail).font(.body).lineSpacing(4)
                                    }
                                    .frame(maxWidth: 640, alignment: .leading).padding(.horizontal, 24).padding(.vertical, 12)
                                }
                                .tag(index)
                            }
                        }
                        .tabViewStyle(.page(indexDisplayMode: .never))
                        if items.count > 1 { controls }
                    }
                }
            }
            .navigationTitle(items.count == 1 ? "Memory" : "Memories")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Close") { dismiss() } }
            }
        }
        .task(id: PlaybackStep(page: page, active: isPlaying && scenePhase == .active)) {
            guard isPlaying, scenePhase == .active else { return }
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            guard !Task.isCancelled, isPlaying, scenePhase == .active else { return }
            if page + 1 < items.count { move(to: page + 1) } else { isPlaying = false }
        }
        .onChange(of: scenePhase) { _, phase in if phase != .active { isPlaying = false } }
        .onDisappear { isPlaying = false }
    }

    private var controls: some View {
        HStack(spacing: 16) {
            Text("\(page + 1) of \(items.count)").font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
            Spacer()
            Button {
                isPlaying = false; move(to: page - 1)
            } label: { Image(systemName: "chevron.left").frame(width: 44, height: 44) }
            .accessibilityLabel("Previous memory").disabled(page == 0)
            Button {
                if !isPlaying && page == items.count - 1 { move(to: 0) }
                isPlaying.toggle()
            } label: {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill").frame(width: 44, height: 44)
                    .background(.thinMaterial, in: Circle())
            }
            .accessibilityLabel(isPlaying ? "Pause memories" : "Play memories")
            Button {
                isPlaying = false; move(to: page + 1)
            } label: { Image(systemName: "chevron.right").frame(width: 44, height: 44) }
            .accessibilityLabel("Next memory").disabled(page == items.count - 1)
        }
        .buttonStyle(.plain).padding(.horizontal, 24).padding(.vertical, 8)
    }

    private func move(to index: Int) {
        guard items.indices.contains(index) else { return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.23)) { page = index }
    }
}
