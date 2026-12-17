#if DEBUG && targetEnvironment(simulator)
import MapKit
import SwiftUI

/// A disposable, two-visit map. Controls in this lab never reach the archive.
struct VisitRemovalDesignPreview: View {
    private enum Design: Int, CaseIterable {
        case floating, minus, press, reverse, negatives
        var title: String { ["悬浮", "卡内", "长按", "翻面", "底片"][rawValue] }
        var hint: String { ["轻点减号，只移除这次打卡", "轻点减号，只移除这次打卡", "按住照片，试试系统菜单", "点照片右下的折角，翻到背面", "往上拉底片条，再把其中一张向上划走"][rawValue] }
    }
    private static let photos = ["lake", "falls"].map { name in
        Bundle.main.url(forResource: name, withExtension: "jpg").flatMap { UIImage(contentsOfFile: $0.path) }
    }
    private let dates = ["Yesterday · 6:42 PM", "Sunday · 9:18 AM"]
    private let place = RatedPOI.bookmarkedLandmark(.init(id: UUID(), name: "Kirkland Waterfront",
        coordinate: .init(latitude: 47.6767, longitude: -122.2083), category: .viewpoint))
    @State private var design: Design = .floating
    @State private var items = [0, 1]
    @State private var current = 0
    @State private var last: Int?
    @State private var flipped = false
    @State private var stripOpen = false
    @State private var dragging: Int?
    @State private var lift: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .bottom) {
                Map(initialPosition: .region(.init(center: place.poi.coordinate,
                    latitudinalMeters: 3600, longitudinalMeters: 3600))) {
                    if !items.isEmpty { Marker(place.poi.name, coordinate: place.poi.coordinate) }
                }.ignoresSafeArea()
                VStack(spacing: 8) {
                    Picker("Variant", selection: $design) {
                        ForEach(Design.allCases, id: \.self) { Text($0.title).tag($0) }
                    }.pickerStyle(.segmented)
                    Text(design.hint).font(.caption).foregroundStyle(.secondary)
                }.padding(10).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 17))
                    .padding(.horizontal, 14).padding(.top, 4).frame(maxHeight: .infinity, alignment: .top)

                VStack(spacing: 8) {
                    if let last {
                        HStack { Text("Check-in removed"); Spacer(); Button("Undo") { restore(last) }.bold() }
                            .font(.subheadline).padding(.horizontal, 18).frame(height: 45)
                            .background(.regularMaterial, in: Capsule()).padding(.horizontal, 12)
                    }
                    if !items.isEmpty {
                        VStack(spacing: 0) {
                            if design == .press {
                                front.contextMenu {
                                    Button("Remove this check-in", systemImage: "minus.circle", role: .destructive) { remove(current) }
                                }
                            } else if design == .reverse {
                                ZStack {
                                    front.opacity(flipped ? 0 : 1).allowsHitTesting(!flipped).accessibilityHidden(flipped)
                                    back.rotation3DEffect(.degrees(180), axis: (0,1,0))
                                        .opacity(flipped ? 1 : 0).allowsHitTesting(flipped).accessibilityHidden(!flipped)
                                }.rotation3DEffect(.degrees(flipped ? 180 : 0), axis: (0,1,0))
                            } else if design == .negatives { front; strip }
                            else { front }
                        }
                        .frame(height: geo.size.height * 0.35 + (design == .negatives ? (stripOpen ? 112 : 42) : 0))
                        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
                        .padding(.top, design == .floating ? 44 : 0)
                        .overlay(alignment: .topTrailing) {
                            if design == .floating || design == .minus {
                                Button { remove(current) } label: {
                                    Image(systemName: "minus.circle.fill")
                                        .symbolRenderingMode(.palette).foregroundStyle(.white, .red)
                                        .font(.system(size: 26))
                                        .shadow(color: .black.opacity(design == .floating ? 0.18 : 0), radius: 2, y: 1)
                                        .frame(width: 44, height: 44).contentShape(Rectangle())
                                }
                                .buttonStyle(.plain).accessibilityLabel("Remove this check-in")
                                .padding(.top, design == .floating ? 0 : 26)
                                .padding(.trailing, design == .floating ? 18 : 52)
                            }
                        }
                        .padding(.horizontal, 6)
                    }
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: flipped)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: stripOpen)
            .onChange(of: design) { _, _ in
                items = [0, 1]; current = 0; flipped = false; stripOpen = false; last = nil; dragging = nil; lift = 0
            }
        }
    }

    private func artwork(_ id: Int) -> some View {
        Color.black.overlay {
            if let image = Self.photos[id] { Image(uiImage: image).resizable().scaledToFill() }
        }.clipped()
    }

    private var front: some View {
        artwork(current)
            .overlay { LinearGradient(colors: [.black.opacity(0.37), .clear, .black.opacity(0.48)], startPoint: .top, endPoint: .bottom) }
            .overlay(alignment: .top) {
                POIStoryPlaceHeading(place: place, trailingAction: AnyView(Image(systemName: "bookmark").font(.title3)))
                    .padding(.horizontal, 18).padding(.top, 22)
            }
            .overlay(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(dates[current]).font(.caption2)
                    HStack(spacing: 14) {
                        Image(systemName: "arrowshape.turn.up.right"); Spacer()
                        Image(systemName: "bubble.left"); Image(systemName: "heart")
                    }.font(.title3)
                }.padding(.leading, 20).padding(.trailing, design == .reverse ? 52 : 20).padding(.bottom, 15)
            }
            .overlay(alignment: .bottomTrailing) {
                if design == .reverse {
                    Button { flipped = true } label: {
                        Path { p in p.move(to: .init(x: 44,y: 0)); p.addLine(to: .init(x: 44,y: 44))
                            p.addLine(to: .init(x: 0,y: 44)); p.closeSubpath() }
                            .fill(.linearGradient(colors: [.white.opacity(0.95), .gray], startPoint: .topLeading, endPoint: .bottomTrailing))
                            .frame(width: 44,height: 44).contentShape(Rectangle())
                    }.accessibilityLabel("Turn over check-in")
                }
            }
            .foregroundStyle(.white).contentShape(Rectangle())
            .simultaneousGesture(DragGesture(minimumDistance: 28).onEnded { v in
                guard abs(v.translation.width) > abs(v.translation.height), items.count > 1 else { return }
                current = items.first { $0 != current } ?? current
            })
    }

    private var back: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("FIELD NOTE").font(.caption2.weight(.medium)).tracking(2)
                Spacer(); Button { flipped = false } label: { Image(systemName: "arrow.uturn.backward").frame(width: 44,height: 44) }
                    .accessibilityLabel("Back to photo")
            }
            Text(place.poi.name).font(.system(.title2, design: .serif))
            Text(dates[current]).font(.subheadline).foregroundStyle(.secondary)
            Spacer()
            Divider()
            Button("Remove this check-in") { remove(current) }.font(.subheadline).frame(minHeight: 40)
        }.padding(.horizontal, 22).padding(.vertical, 12).foregroundStyle(.black)
            .background(Color(red: 0.97, green: 0.96, blue: 0.93)).environment(\.colorScheme, .light)
    }

    private var strip: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { stripOpen.toggle() } label: {
                HStack {
                    Image(systemName: "film"); Text("Check-ins").font(.subheadline.weight(.medium))
                    Spacer(); Text("\(items.count)").monospacedDigit()
                    Image(systemName: stripOpen ? "chevron.down" : "chevron.up").font(.caption2)
                }.contentShape(Rectangle()).frame(height: 42)
            }
            .simultaneousGesture(DragGesture(minimumDistance: 12).onEnded { stripOpen = $0.translation.height < 0 })
            if stripOpen {
                HStack(spacing: 10) {
                    ForEach(items, id: \.self) { id in
                        artwork(id).frame(width: 74,height: 48).clipShape(RoundedRectangle(cornerRadius: 4))
                            .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(.white.opacity(current == id ? 1 : 0.25), lineWidth: 2) }
                            .offset(y: dragging == id ? lift : 0)
                            .onTapGesture { current = id }
                            .gesture(DragGesture(minimumDistance: 8).onChanged { dragging = id; lift = min(0, $0.translation.height) }
                                .onEnded { v in dragging = nil; lift = 0; if v.translation.height < -32 { remove(id) } })
                            .accessibilityLabel(dates[id])
                            .accessibilityAction(named: "Remove this check-in") { remove(id) }
                    }
                }.padding(.bottom, 12)
            }
        }.padding(.horizontal, 18).foregroundStyle(.white).background(Color(white: 0.11))
    }

    private func remove(_ id: Int) {
        items.removeAll { $0 == id }; last = id; flipped = false
        if current == id { current = items.first ?? 0 }
    }
    private func restore(_ id: Int) { items = Array(Set(items + [id])).sorted(); current = id; last = nil }
}
#endif
