import SwiftUI

struct POICardActionButton: View {
    let symbol: String
    let label: String
    let size: CGFloat
    var action: (() -> Void)?
    @State private var unavailable = false

    var body: some View {
        Button {
            if let action { action() } else { unavailable = true }
        } label: {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .regular))
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel(label)
        .alert("Not available right now", isPresented: $unavailable) { Button("OK") {} }
    }

    static func forward(action: (() -> Void)? = nil) -> some View {
        Self(symbol: "paperplane", label: "Forward media", size: 20, action: action)
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.55), radius: 1.5, y: 1)
    }
}

extension EnvironmentValues {
    /// Only an actual personal archive opts into showing the author's chosen audience.
    @Entry var privateCheckInViewerID: UUID? = nil
}

struct POIPrivateVisitLock: View {
    var body: some View {
        Image(systemName: "lock.fill")
            .font(.caption2.weight(.medium))
            .accessibilityLabel("Only you")
    }
}

/// Shared place chrome for real check-ins. Persistence and optional actions
/// belong to the caller; this view never invents save or social state.
struct POIStoryPlaceHeading: View {
    let place: RatedPOI
    var onOpen: (() -> Void)? = nil
    var trailingAction: AnyView? = nil
    var palette: PostCardPalette? = nil
    @Environment(\.allowsPersonalPOIPinning) private var allowsPinning
    @Environment(\.appEnv) private var environment

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            if let onOpen {
                Button(action: onOpen) { placeIdentity }
                    .accessibilityLabel("View place: \(place.poi.name)")
                    .accessibilityIdentifier("poi.story.place.open.\(place.id.uuidString)")
            } else {
                placeIdentity
            }
            if let trailingAction { trailingAction }
        }
        .buttonStyle(.plain)
        .frame(minHeight: 44)
        .padding(.leading, -4)
        .offset(y: -4)
    }

    private var placeIdentity: some View {
        HStack(spacing: 11) {
            Group {
                if onOpen == nil, palette != nil, allowsPinning {
                    PersonalPOIPinButton(placeID: environment.backend?.canonicalPlaceID(for: place.id) ?? place.id, category: place.poi.category, pins: environment.personalPOIPins,
                                         archive: environment.myMapArchive)
                } else {
                    ExperienceDetailView.POIAvatar(category: place.poi.category,
                        accentColor: place.poi.category.accentColor, size: 30)
                        .accessibilityHidden(true)
                }
            }
            .frame(width: 46, height: 46)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(place.poi.name)
                        .font(.system(size: 16, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if onOpen != nil {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.7))
                            .accessibilityHidden(true)
                    }
                }
                HStack(spacing: 5) {
                    Text(place.poi.category.displayName)
                    if palette == nil && onOpen == nil {
                        ForEach(ExperienceDetailView.poiEndorsementBadges(for: place)) { badge in
                            ExperienceDetailView.POIBadgeSummaryPill(badge: badge)
                        }
                    }
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(palette == .white ? Color.primary.opacity(0.65) : (palette?.secondary ?? .white.opacity(0.72)))
                .lineLimit(1)
            }
            .foregroundStyle(palette?.primary ?? .white)
            .shadow(color: palette == nil ? .black.opacity(0.4) : .clear, radius: 3, y: 1)

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// The selected visit owns its timestamp and directions. Optional real
/// interaction controls can be supplied without changing the pager's anchor.
struct POIStoryPlaybackFooter: View {
    var place: RatedPOI? = nil
    let publishedAt: Date
    var showsPrivateLock = false
    var showsDirections = true
    var trailingActions: AnyView? = nil

    var body: some View {
        ZStack(alignment: .trailing) {
            Color.clear.frame(height: 44).allowsHitTesting(false)
            if let trailingActions { trailingActions }
        }
        .frame(maxWidth: .infinity)
        .overlay(alignment: .leading) {
            if showsDirections, let place, let destination = MapDirectionsDestination(name: place.poi.name,
                   coordinate: place.poi.coordinate) {
                PlaceDirectionsButton(destination: destination)
                    .shadow(color: .black.opacity(0.55), radius: 1.5, y: 1)
            }
        }
        .overlay(alignment: .topLeading) {
            HStack(spacing: 4) {
                if showsPrivateLock { POIPrivateVisitLock() }
                Text(publishedAt.formatted(.relative(presentation: .named)))
                    .accessibilityIdentifier("poi.story.visit.timestamp")
            }
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.white.opacity(0.7))
                .lineLimit(1)
                .shadow(color: .black.opacity(0.65), radius: 2, y: 1)
                .offset(y: showsDirections ? -14 : 0)
                .allowsHitTesting(false)
        }
    }
}
