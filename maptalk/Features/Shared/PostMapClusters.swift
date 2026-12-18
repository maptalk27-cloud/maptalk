import MapKit
import SwiftUI

/// One input per map cover. Keep media and actions out
/// of the cached layout so a filter or account change cannot reveal old Posts.
struct PostMapPin: Equatable {
    let id: UUID
    let latitude: Double
    let longitude: Double
    let count: Int
    var coordinate: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }

    init(id: UUID, coordinate: CLLocationCoordinate2D, count: Int) {
        self.id = id
        latitude = coordinate.latitude
        longitude = coordinate.longitude
        self.count = count
    }
}

struct PostMapClusters {
    // Camera callbacks run at display rate. Keep the sample clock out of
    // SwiftUI state updates; only a change of membership redraws the covers.
    final class FlightSampler {
        private var lastTime = -Double.infinity
        private(set) var distance: Double?

        func sample(_ camera: MapCamera, now: Double = CACurrentMediaTime()) -> Bool {
            guard now - lastTime >= 0.08 else { return false }
            lastTime = now
            distance = camera.distance
            return true
        }

        func reset() {
            lastTime = -.infinity
            distance = nil
        }
    }

    struct Stack: Identifiable {
        let anchor: PostMapPin
        var members: [PostMapPin]
        var bounds: CGRect
        var coordinate: CLLocationCoordinate2D
        var id: UUID { anchor.id }
        var markerKey: [UUID] { members.map(\.id) }
        var count: Int { members.reduce(0) { $0 + $1.count } }
    }

    private var pins: [PostMapPin] = []
    private(set) var stacks: [Stack] = []
    private(set) var hidden = Set<UUID>()

    // Keep the original annotations (and their loaded photos) alive until the
    // new cover has taken over. A stack and its first pin share an anchor ID.
    struct Motion {
        let id = UUID()
        var inFlight = false
        var starts: [[UUID]: CGSize] = [:]
        var ends: [[UUID]: CGSize] = [:]
        var outgoing: [Stack] = []
    }
    var motion: Motion?
    func displays(_ id: UUID) -> Bool { !hidden.contains(id) || motion?.ends[[id]] != nil }

    // One path in either direction: offsets relative to the compact cover are
    // the end of a merge and the start of a split, in the current projection.
    mutating func transition(from old: Self, expanding: Bool, project: (CLLocationCoordinate2D) -> CGPoint?) {
        let compact = expanding ? old : self
        let detail = expanding ? self : old
        guard pins == old.pins, !compact.stacks.isEmpty else { return }
        let groups = Dictionary(uniqueKeysWithValues: detail.stacks.map { ($0.id, $0) })
        var plan = Motion()
        for stack in compact.stacks {
            guard groups[stack.id]?.members != stack.members else { continue }
            let visible = stack.members.filter { !detail.hidden.contains($0.id) || groups[$0.id] != nil }
            guard visible.count > 1 else { continue }
            let center = expanding ? project(stack.coordinate) : CGPoint(x: stack.bounds.midX, y: stack.bounds.midY)
            guard let center else { continue }
            for pin in visible {
                let group = groups[pin.id]
                guard let point = project(group?.coordinate ?? pin.coordinate) else { continue }
                if !expanding, let group { plan.outgoing.append(group) }
                plan.ends[group?.markerKey ?? [pin.id]] = CGSize(width: center.x - point.x, height: center.y - point.y)
            }
            plan.starts[stack.markerKey] = .zero
            if expanding { plan.outgoing.append(stack) }
        }
        guard !plan.starts.isEmpty else { return }
        if expanding { swap(&plan.starts, &plan.ends) }
        motion = plan
    }

    func matching(_ current: [PostMapPin]) -> Self { pins == current ? self : .init() }

    func sameGroups(as other: Self) -> Bool {
        stacks.elementsEqual(other.stacks) { $0.members == $1.members }
    }

    // Start the newly visible pins at their real coordinates, so MapKit carries
    // them apart with the camera. Only preview the tapped stack; the normal
    // camera-end pass handles pitch, interrupted zooms and the final viewport.
    func expanding(_ stack: Stack, scale: CGFloat, size: CGSize,
                   unproject: (CGPoint) -> CLLocationCoordinate2D?,
                   project: (CLLocationCoordinate2D) -> CGPoint?) -> Self {
        let detail = Self(stack.members, size: size, scale: scale, unproject: unproject, project: project)
        var next = self
        next.motion = nil
        next.stacks.removeAll { $0.id == stack.id }
        next.stacks += detail.stacks
        next.hidden.subtract(stack.members.map(\.id))
        next.hidden.formUnion(detail.hidden)
        return next
    }

    static func zoomDuration(scale: Double) -> Double {
        min(0.82, 0.42 + 0.065 * log2(max(1, scale)))
    }

    // Compare against stationary covers, not the last neighbour: a line of
    // overlapping pins must not swallow a whole street. Only inspect nearby cells.
    init(_ pins: [PostMapPin] = [], size: CGSize = .zero, scale: CGFloat = 1,
         unproject: (CGPoint) -> CLLocationCoordinate2D? = { _ in nil },
         project: (CLLocationCoordinate2D) -> CGPoint? = { _ in nil }) {
        guard pins.count > 1, size.width > 0, size.height > 0 else { return }
        self.pins = pins
        let marker = PostPlaceMapMarker.markerSize
        // Shrinking the footprint previews the destination zoom in today's screen space.
        let width = (marker.width - 6) / scale
        let height = (marker.height - 6) / scale
        // A visible cover may be a full collision radius from its anchor;
        // another member can be just as far on the other side of that anchor.
        // Clip candidates beyond that neighbourhood, not at the screen edge.
        let candidates = CGRect(origin: .zero, size: size).insetBy(
            dx: -marker.width / 2 - 2 * width, dy: -marker.height - 2 * height)
        var cells = [SIMD2<Int>: Int]()
        var tips = [CGPoint]()
        var buckets = [Stack]()
        for pin in pins {
            guard let point = project(pin.coordinate), candidates.contains(point) else { continue }
            let x = Int(floor(point.x / width)), y = Int(floor(point.y / height))
            var nearest: Int?
            var best = CGFloat.infinity
            for i in (x-1)...(x+1) {
                for j in (y-1)...(y+1) {
                    guard let index = cells[.init(i, j)] else { continue }
                    let dx = abs(point.x - tips[index].x), dy = abs(point.y - tips[index].y)
                    let distance = dx * dx + dy * dy
                    if dx < width, dy < height, distance < best {
                        nearest = index
                        best = distance
                    }
                }
            }
            if let nearest {
                buckets[nearest].members.append(pin)
                buckets[nearest].bounds = buckets[nearest].bounds.union(CGRect(origin: point, size: .zero))
            } else {
                cells[.init(x, y)] = buckets.count
                tips.append(point)
                buckets.append(Stack(anchor: pin, members: [pin], bounds: CGRect(origin: point, size: .zero),
                                     coordinate: pin.coordinate))
            }
        }
        for var stack in buckets where stack.members.count > 1 {
            // Cover identity determines the photo, never the displayed location.
            // Screen bounds also handle map rotation and the date line.
            let center = CGPoint(x: stack.bounds.midX, y: stack.bounds.midY)
            stack.coordinate = unproject(center) ?? stack.anchor.coordinate
            stacks.append(stack)
            hidden.formUnion(stack.members.map(\.id))
        }
    }

    func covers(_ point: CGPoint, using proxy: MapProxy) -> Bool {
        stacks.contains { stack in
            guard let tip = proxy.convert(stack.coordinate, to: .global) else { return false }
            return MapEditablePostPinDrag.canPickUp(.init(postID: stack.id, tip: tip), at: point)
        }
    }
}

private struct PostCoverMotion: ViewModifier {
    let start: CGSize?
    let end: CGSize?
    let inFlight: Bool
    @State private var revealed = false

    func body(content: Content) -> some View {
        let offset = end ?? (revealed ? nil : start) ?? .zero
        return content
            .offset(offset)
            .animation(.timingCurve(0.32, 0, 0.18, 1, duration: inFlight ? 0.14 : 0.27), value: offset)
            .opacity(end != nil || (start != nil && !revealed) ? 0 : 1)
            .animation(.easeInOut(duration: inFlight ? 0.08 : 0.14).delay(inFlight ? 0.04 : 0.12), value: end)
            .animation(.easeInOut(duration: inFlight ? 0.08 : 0.14).delay(inFlight ? 0.02 : 0.09), value: revealed)
            .transaction { $0.disablesAnimations = false }
            .allowsHitTesting(end == nil)
            .accessibilityHidden(end != nil)
            .onAppear { if start != nil { revealed = true } }
    }
}

extension View {
    func postCoverMotion(_ motion: PostMapClusters.Motion?, key: [UUID], centered: Bool = false) -> some View {
        func offset(_ delta: CGSize) -> CGSize {
            CGSize(width: delta.width, height: delta.height - (centered ? PostPlaceMapMarker.markerSize.height / 2 : 0))
        }
        return modifier(PostCoverMotion(start: motion?.starts[key].map(offset), end: motion?.ends[key].map(offset),
                                        inFlight: motion?.inFlight == true))
    }
}

/// Both maps supply their existing, permission-filtered pins. Opening a real
/// place still belongs to its original editor or feed, not to the cluster.
@MainActor
struct PostMapLayer {
    let pins: [PostMapPin]
    let markers: [MapEditablePostRecord]
    let layout: PostMapClusters
    let selectedID: UUID?
    private let covers: [UUID: () -> RealPost]
    private let open: (UUID) -> Void

    init(editor: MapPostEditor?, layout: PostMapClusters, feed: [PostPlaceGroup] = [],
         selected: UUID? = nil, openFeed: @escaping (UUID) -> Void = { _ in }) {
        let organizing = editor.map { $0.drag.isEditingMap || $0.drag.isActive } ?? false
        let snapshot = editor?.snapshot()
        markers = snapshot?.records ?? []
        selectedID = editor?.previewID()
        guard let editor, !organizing else {
            pins = []; self.layout = .init(); covers = [:]; open = { _ in }
            return
        }
        var items = [PostMapPin]()
        var artwork = [UUID: () -> RealPost]()
        let owner = editor.ownerID
        for cover in markers where cover.id != selectedID {
            items.append(.init(id: cover.id, coordinate: cover.coordinate, count: 1))
            artwork[cover.id] = { cover.mapPost(ownerID: owner) }
        }
        var feedIDs = Set<UUID>()
        for group in feed where !group.posts.contains(where: { $0.id == selected }) {
            let post = group.latestPost
            items.append(.init(id: post.id, coordinate: post.center, count: group.count))
            artwork[post.id] = { post }
            feedIDs.insert(post.id)
        }
        pins = items
        covers = artwork
        self.layout = layout.matching(items)
        open = { id in
            if feedIDs.contains(id) { openFeed(id) } else { editor.select(id) }
        }
    }

    func resolve(using proxy: MapProxy, size: CGSize) -> PostMapClusters {
        PostMapClusters(pins, size: size, unproject: { proxy.convert($0, from: .local) },
                       project: { proxy.convert($0, to: .local) })
    }

    func update(using proxy: MapProxy, size: CGSize, from camera: MapCamera?, to target: MapCamera,
                sampler: PostMapClusters.FlightSampler, flying: Bool = false,
                reduceMotion: Bool, clusters: Binding<PostMapClusters>) {
        let distance = sampler.distance ?? camera?.distance
        if flying {
            guard pins.count > 1, sampler.sample(target) else { return }
        } else {
            sampler.reset()
        }
        let next = resolve(using: proxy, size: size)
        let previous = clusters.wrappedValue
        if (flying || previous.motion?.inFlight == true), next.sameGroups(as: previous) { return }
        guard !reduceMotion, let distance, abs(target.distance - distance) > distance * 0.01 else {
            clusters.wrappedValue = next
            return
        }
        apply(next, expanding: target.distance < distance, proxy: proxy, clusters: clusters, flying: flying)
    }

    private func apply(_ layout: PostMapClusters, expanding: Bool, proxy: MapProxy,
                       clusters: Binding<PostMapClusters>, flying: Bool = false) {
        var next = layout
        next.transition(from: clusters.wrappedValue, expanding: expanding, project: { proxy.convert($0, to: .local) })
        next.motion?.inFlight = flying
        clusters.wrappedValue = next
        guard let id = next.motion?.id else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(flying ? 160 : 300))
            if clusters.wrappedValue.motion?.id == id { clusters.wrappedValue.motion = nil }
        }
    }

    func annotations(proxy: MapProxy, camera: MapCamera?, viewport: MapCameraViewport,
                     clusters: Binding<PostMapClusters>, reduceMotion: Bool,
                     zoom: @escaping (MapCameraPosition) -> Void) -> some MapContent {
        ForEach(layout.stacks + (layout.motion?.outgoing ?? []), id: \.markerKey) { stack in
            Annotation("", coordinate: stack.coordinate, anchor: .bottom) {
                if let post = covers[stack.id]?() {
                    let marker = PostPlaceMapMarker(post: post, count: stack.count, isSelected: false, firstMediaOnly: true)
                        .postCoverMotion(layout.motion, key: stack.markerKey)
                    Button {
                        guard let camera, camera.distance > 150, stack.bounds.width > 0 || stack.bounds.height > 0 else {
                            open(stack.id)
                            return
                        }
                        let points = stack.members.compactMap { proxy.convert($0.coordinate, to: .local) }
                        guard let first = points.first else { return }
                        let rect = points.reduce(CGRect(origin: first, size: .zero)) { $0.union(CGRect(origin: $1, size: .zero)) }
                        let usableHeight = max(120, viewport.size.height - viewport.topInset - viewport.bottomInset)
                        let fit = max(1.8, min(viewport.size.width / max(1, rect.width), usableHeight / max(1, rect.height)) * 0.56)
                        let distance = max(100, camera.distance / fit)
                        let scale = camera.distance / distance
                        // Keep the newly separated pins in the exposed map above the sheet.
                        let center = CGPoint(x: rect.midX, y: rect.midY + (viewport.bottomInset - viewport.topInset) / (2 * scale))
                        guard let coordinate = proxy.convert(center, from: .local) else { return }
                        let target = MapCameraPosition.camera(.init(centerCoordinate: coordinate, distance: distance,
                                                                   heading: camera.heading, pitch: camera.pitch))
                        guard !reduceMotion else { zoom(target); return }
                        let expanded = layout.expanding(stack, scale: scale, size: viewport.size,
                            unproject: { proxy.convert($0, from: .local) }, project: { proxy.convert($0, to: .local) })
                        let duration = PostMapClusters.zoomDuration(scale: scale)
                        apply(expanded, expanding: true, proxy: proxy, clusters: clusters)
                        withMapCameraAnimation(.timingCurve(0.25, 0.1, 0.25, 1, duration: duration)) {
                            zoom(target)
                        }
                    } label: { marker }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(stack.count) posts")
                    .accessibilityIdentifier("maptalk.posts.cluster.\(stack.id)")
                }
            }
            .annotationTitles(.hidden)
        }
    }
}
