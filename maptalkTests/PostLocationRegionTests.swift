import CoreLocation
import Foundation
import MapKit
import Testing
@testable import maptalk

@MainActor
struct PostLocationRegionTests {
    private let owner = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    private let other = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
    private let seattle = CLLocationCoordinate2D(latitude: 47.606, longitude: -122.332)
    private let hawaii = CLLocationCoordinate2D(latitude: 21.3, longitude: -157.85)

    @Test
    func manyNearbyVisitsBecomeOneRegionWithStableOrderAndIdentity() {
        let points = (0..<1_000).map { index in
            CLLocationCoordinate2D(latitude: seattle.latitude + Double(index % 20) * 0.001,
                                   longitude: seattle.longitude + Double(index / 20) * 0.001)
        } + [hawaii, hawaii]
        let forward = MapTalkPostLocationRegions.make(coordinates: points)
        let reverse = MapTalkPostLocationRegions.make(coordinates: Array(points.reversed()))
        #expect(forward.count == 2)
        #expect(forward.map(\.id) == reverse.map(\.id))
        #expect(forward.allSatisfy { $0.fallbackTitle.hasPrefix("Region · ") })
        #expect(forward.allSatisfy { $0.mapRegion.span.latitudeDelta < 2 })
    }

    @Test
    func nearbyChainsDoNotExpandIntoAnEntireCoast() {
        let regions = MapTalkPostLocationRegions.make(coordinates: [
            .init(latitude: 0, longitude: 0), .init(latitude: 0, longitude: 0.4),
            .init(latitude: 0, longitude: 0.8)
        ])
        #expect(MapTalkPostLocationRegions.groupingDistance == 50_000)
        #expect(regions.count == 2)
        #expect(PostLocationPolicy.radius == 5_000)
    }

    @Test
    func regionsCrossDateLineAndPolesWithoutWorldSpanningDateLineViewport() throws {
        let dateline = try #require(MapTalkPostLocationRegions.make(coordinates: [
            .init(latitude: 0, longitude: 179.9), .init(latitude: 0, longitude: -179.9),
            .init(latitude: .nan, longitude: 0), .init(latitude: 91, longitude: 0)
        ]).only)
        #expect(abs(dateline.mapRegion.center.longitude) > 179)
        #expect(dateline.mapRegion.span.longitudeDelta < 1)
        let pole = MapTalkPostLocationRegions.make(coordinates: [
            .init(latitude: 89.99, longitude: 0), .init(latitude: 89.99, longitude: 180)
        ])
        #expect(pole.count == 1)
        #expect(pole.first?.mapRegion.span.longitudeDelta == 360)
    }

    @Test
    func regionsIncludeOwnedPostPointsButCannotExpandEligibility() {
        let ownVisit = place(at: seattle, userID: owner)
        let foreignVisit = place(at: .init(latitude: 51.5, longitude: -0.1), userID: other)
        let ownPost = RealPost(id: UUID(), userId: owner, center: hawaii, radiusMeters: 220,
            message: nil, attachments: [], likes: [], comments: [], visibility: .privateOnly,
            createdAt: .distantPast, expiresAt: .distantPast)
        let library = MapTalkPostLocationLibrary(ownPosts: [ownPost], visitedPlaces: [ownVisit, foreignVisit],
                                                currentUserID: owner)
        #expect(library.regions.count == 2)
        #expect(library.coverage.areas.count == 1)
        #expect(!library.coverage.contains(hawaii, currentLocation: nil))
        #expect(library.coverage.contains(seattle, currentLocation: nil))
        #expect(!library.regions.contains { $0.coordinate.latitude == foreignVisit.poi.coordinate.latitude })
    }

    @Test
    func regionNameLookupsAreSerializedDeduplicatedAndCached() async throws {
        let regions = MapTalkPostLocationRegions.make(coordinates: [seattle, hawaii])
        var calls = 0
        var active = 0
        var maximumActive = 0
        let resolver = CityResolver(spacing: .zero, defaults: nil) { coordinate in
            calls += 1
            active += 1
            maximumActive = max(maximumActive, active)
            await Task.yield()
            active -= 1
            return coordinate.latitude > 30 ? PlaceRegion(countryCode: "US", state: "WA", city: "Seattle")
                : PlaceRegion(countryCode: "US", state: "HI", city: "Honolulu")
        }
        let first = try #require(regions.first)
        let second = try #require(regions.last)
        #expect((resolver.name(at: first.coordinate) ?? first.fallbackTitle) == first.fallbackTitle)
        let one = resolver.resolve(first.coordinate)
        let duplicate = resolver.resolve(first.coordinate)
        let two = resolver.resolve(second.coordinate)
        await one.value
        await duplicate.value
        await two.value
        await resolver.resolve(first.coordinate).value
        #expect(calls == 2)
        #expect(maximumActive == 1)
        #expect((resolver.name(at: first.coordinate) ?? first.fallbackTitle) == "Honolulu, HI")
        #expect((resolver.name(at: second.coordinate) ?? second.fallbackTitle) == "Seattle, WA")
    }

    @Test
    func historyUsesExactCoordinatesAndReusesDirectoryCityWithoutLookup() async {
        let bellevue = CLLocationCoordinate2D(latitude: 47.61, longitude: -122.20)
        #expect(MapTalkPostLocationRegions.make(coordinates: [seattle, bellevue]).count == 1)
        var calls = 0
        let resolver = CityResolver(spacing: .zero, defaults: nil) { _ in
            calls += 1
            return PlaceRegion(countryCode: "US", state: "WA", city: "Bellevue")
        }
        resolver.resolve(seattle, hint: PlaceRegion(countryCode: "US", state: "WA", city: "Seattle"))
        #expect(resolver.name(at: bellevue) == nil)
        await resolver.fill([seattle, bellevue, seattle, bellevue, kCLLocationCoordinate2DInvalid])
        await resolver.fill([bellevue, seattle])
        #expect(calls == 1)
        #expect(resolver.name(at: seattle) == "Seattle, WA")
        #expect(resolver.name(at: bellevue) == "Bellevue, WA")
        #expect(resolver.name(at: kCLLocationCoordinate2DInvalid) == nil)
    }

    @Test
    func failedRegionNamingRetainsHonestFallbackWithoutRepeatedRequests() async throws {
        let region = try #require(MapTalkPostLocationRegions.make(coordinates: [seattle]).first)
        var calls = 0
        let resolver = CityResolver(spacing: .zero, defaults: nil) { _ in
            calls += 1
            return nil
        }
        await resolver.resolve(region.coordinate).value
        await resolver.resolve(region.coordinate).value
        #expect(calls == 1)
        #expect((resolver.name(at: region.coordinate) ?? region.fallbackTitle) == region.fallbackTitle)
        resolver.resolve(region.coordinate, hint: PlaceRegion(countryCode: "US", state: "WA", city: "Seattle"))
        #expect(resolver.name(at: region.coordinate) == "Seattle, WA")
        #expect(calls == 1)
    }

    @Test
    func localTreeSkipsSharedCountryAndStateButSearchFindsBoth() throws {
        let kirkland = CLLocationCoordinate2D(latitude: 47.68, longitude: -122.2)
        let entries = [row("a", "Waterfront", seattle), row("b", "Waterfront", kirkland),
                       row("c", "Park", kirkland)]
        let tree = ProfilePlaceTree(entries: entries, regions: [
            CityResolver.key(seattle): .init(countryCode: "US", state: "WA", city: "Seattle"),
            CityResolver.key(kirkland): .init(countryCode: "US", state: "WA", city: "Kirkland")
        ])
        #expect(tree.rows(query: "", expanded: []).map { tree.nodes[$0.id].title } == ["Kirkland", "Seattle"])
        let state = try #require(tree.rows(query: "WA", expanded: []).only)
        #expect(tree.nodes[state.id].records == Set(["a","b","c"]))
        #expect(tree.rows(query: "United States", expanded: []).count == 1)
        let city = try #require(tree.rows(query: "Kirkland", expanded: []).only)
        #expect(tree.nodes[city.id].records == ["b", "c"])
        #expect(tree.nodes[city.id].children.isEmpty)
        #expect(tree.rows(query: "", expanded: [city.id]).count == 2)
        #expect(tree.rows(query: "waterfront", expanded: []).isEmpty)
    }

    @Test
    func unresolvedLandmarksStayInArchiveWithoutFlatteningStateRoots() throws {
        let pending = CLLocationCoordinate2D(latitude: 47.61, longitude: -122.20)
        let entries = [row("wa", "Market", seattle), row("hi", "Beach", hawaii),
                       row("pending", "Bellevue Park", pending)]
        var regions = [CityResolver.key(seattle): PlaceRegion(countryCode: "US", state: "WA", city: "Seattle"),
                       CityResolver.key(hawaii): PlaceRegion(countryCode: "US", state: "HI", city: "Honolulu")]
        let index = ProfilePlaceTree(entries: entries, regions: regions)
        #expect(index.rows(query: "", expanded: []).map { index.nodes[$0.id].title } == ["HI", "WA"])
        #expect(index.rows(query: "Bellevue Park", expanded: []).isEmpty)
        #expect(ProfileFilterState().filtered(entries: entries, section: .visit).count == 3)
        let cold = ProfilePlaceTree(entries: entries, regions: [:])
        #expect(cold.rows(query: "", expanded: []).isEmpty)
        #expect(cold.nodes.isEmpty)
        regions[CityResolver.key(pending)] = .init(countryCode: "US", state: "WA", city: "Bellevue")
        let refreshed = ProfilePlaceTree(entries: entries, regions: regions)
        let wa = try #require(refreshed.rows(query: "WA", expanded: []).only)
        #expect(refreshed.nodes[wa.id].records == ["wa", "pending"])
        #expect(refreshed.rows(query: "Bellevue", expanded: []).count == 1)
        #expect(index.rows(query: "Bellevue", expanded: []).isEmpty)
    }

    @Test
    func internationalTreeCombinesSelectionsWithoutDuplication() throws {
        let hangzhou = CLLocationCoordinate2D(latitude: 30.27, longitude: 120.15)
        let entries = [row("wa", "Market", seattle), row("hi", "Beach", hawaii),
                       row("cn", "West Lake", hangzhou)]
        let tree = ProfilePlaceTree(entries: entries, regions: [
            CityResolver.key(seattle): .init(countryCode: "US", state: "WA", city: "Seattle"),
            CityResolver.key(hawaii): .init(countryCode: "US", state: "HI", city: "Honolulu"),
            CityResolver.key(hangzhou): .init(countryCode: "CN", state: "Zhejiang", city: "Hangzhou")
        ])
        let roots = tree.rows(query: "", expanded: [])
        #expect(roots.count == 2)
        let us = try #require(roots.first { tree.nodes[$0.id].alias == "US" })
        let children = tree.rows(query: "", expanded: [us.id]).filter { $0.depth == 1 }
        #expect(children.map { tree.nodes[$0.id].title } == ["HI", "WA"])
        let hi = try #require(children.first)
        var filter = ProfileFilterState()
        filter.toggle(tree.nodes[hi.id], in: tree)
        filter.toggle(tree.nodes[us.id], in: tree)
        #expect(filter.places.map(\.title) == [tree.nodes[us.id].title])
        #expect(filter.filtered(entries: entries, section: .visit).map(\.id) == ["wa", "hi"])
        filter.toggle(tree.nodes[hi.id], in: tree)
        #expect(filter.places.map(\.title) == ["WA"])
        #expect(filter.filtered(entries: entries, section: nil).map(\.id) == ["wa"])
        filter.dates = Date.distantPast..<Date(timeIntervalSince1970: 0)
        #expect(filter.filtered(entries: entries, section: nil).isEmpty)
    }

    private func row(_ id: String, _ title: String, _ coordinate: CLLocationCoordinate2D) -> ProfileEntry {
        .init(id: id, kind: .visit, title: title, subtitle: "", date: .now, coordinate: coordinate,
              placeID: nil, thumbnailURL: nil, isPrivate: true)
    }

    private func place(at coordinate: CLLocationCoordinate2D, userID: UUID) -> RatedPOI {
        RatedPOI(poi: .init(id: UUID(), name: "A visit", coordinate: coordinate, category: .coffee),
            highlight: nil, secondary: nil, media: [], checkIns: [.init(userId: userID)], comments: [],
            endorsements: .init(hype: 0, solid: 0, meh: 0, questionable: 0),
            tags: [], isFavoritedByCurrentUser: false, favoritesCount: 0)
    }
}

private extension Array {
    var only: Element? { count == 1 ? first : nil }
}
