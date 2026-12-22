import SwiftUI

/// Both maps, the place card and the picker draw the same artwork for a saved pin ID.
struct PersonalPOIPinGlyph: View {
    let icon: String
    let size: CGFloat

    static func assetName(for icon: String) -> String? {
        switch icon {
        case PersonalPOIPinStore.gymIconID: "PersonalPinGymClub"
        case PersonalPOIPinStore.golfIconID: "PersonalPinGolfClub"
        default: nil
        }
    }

    var body: some View {
        if let assetName = Self.assetName(for: icon) {
            Image(decorative: assetName)
                .renderingMode(.original)
                .resizable().scaledToFit()
                .frame(width: size, height: size)
        } else {
            Text(verbatim: icon).font(.system(size: size))
        }
    }
}

extension EnvironmentValues {
    /// Deliberately opt in only at an owner-facing place card, never a
    /// friend's profile preview, a frozen Bubble, or the check-in composer.
    @Entry var allowsPersonalPOIPinning = false
}

/// Pinning belongs to the map, bookmarking belongs to Saved. Each has its own
/// tap target; tapping Pin immediately sets a star, then offers customization.
struct POIPlaceOwnerActions: View {
    let place: RatedPOI
    @Environment(\.allowsPersonalPOIPinning) private var allowsPinning
    @Environment(\.appEnv) private var environment

    var body: some View {
        HStack(spacing: 0) {
            if allowsPinning {
                let id = environment.backend?.canonicalPlaceID(for: place.id) ?? place.id
                PersonalPOIPinButton(placeID: id, pins: environment.personalPOIPins,
                                     archive: environment.myMapArchive)
                    .id(id)
            }
            POIStorySaveButton(place: place)
        }
    }
}

struct PersonalPOIPinButton: View {
    let placeID: UUID
    var category: POICategory? = nil
    let pins: PersonalPOIPinStore
    @ObservedObject var archive: MyMapArchiveStore
    @State private var showsIcons = false
    @State private var showsError = false

    var body: some View {
        let current = pins.icon(for: placeID)
        let visited = pins.canPin(placeID, in: archive.privatePOIs)
        // A previously authorized pin can outlive the cached (or deleted)
        // visit. Removing it never needs evidence of a new check-in.
        if current != nil || visited {
            Button {
                showsIcons = true
            } label: {
                Group {
                    if let current {
                        PersonalPOIPinGlyph(icon: current, size: category == nil ? 20 : 30)
                    } else if let category {
                        ExperienceDetailView.POIAvatar(category: category, accentColor: category.accentColor, size: 30)
                    } else {
                        Label("Pin", systemImage: "pin")
                            .font(.caption.weight(.semibold))
                            .labelStyle(.titleAndIcon)
                            .fixedSize()
                    }
                }
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.55), radius: 2, y: 1)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(current == nil ? "Pin on my map" : "Change map pin")
            .accessibilityValue(PersonalPOIPinStore.iconChoices.first { $0.emoji == current }?.label ?? "")
            .accessibilityIdentifier("poi.personal-pin.\(placeID)")
            .popover(isPresented: $showsIcons) {
                iconPicker(current: current, canChangeIcon: visited)
                    .presentationCompactAdaptation(.popover)
            }
            .alert("Couldn't change map pin", isPresented: $showsError) {
                Button("OK", role: .cancel) {}
            } message: { Text("Please try again.") }
        } else if let category {
            ExperienceDetailView.POIAvatar(category: category, accentColor: category.accentColor, size: 30)
        }
    }

    private func iconPicker(current: String?, canChangeIcon: Bool) -> some View {
        VStack(spacing: 6) {
            if canChangeIcon {
                Text("Map icon").font(.subheadline.weight(.semibold))
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(44), spacing: 2), count: 4), spacing: 2) {
                    ForEach(PersonalPOIPinStore.iconChoices, id: \.emoji) { choice in
                        let icon = choice.emoji
                        Button {
                            if set(icon) { showsIcons = false }
                        } label: {
                            PersonalPOIPinGlyph(icon: icon, size: 24)
                                .frame(width: 44, height: 44)
                                .background {
                                    if icon == current {
                                        Circle().fill(.secondary.opacity(0.16))
                                    }
                                }
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text(verbatim: choice.label))
                        .accessibilityIdentifier("poi.personal-pin.icon.\(icon)")
                        .accessibilityAddTraits(icon == current ? .isSelected : [])
                    }
                }
                Divider()
            }
            Button {
                showsIcons = false
                do { try pins.remove(placeID) } catch { showsError = true }
            } label: {
                Label("Unpin from my map", systemImage: "pin.slash")
                    .font(.footnote.weight(.medium))
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("poi.personal-pin.remove")
        }
        .foregroundStyle(.primary)
        .frame(width: 182)
        .padding(.horizontal, 12)
        .padding(.top, canChangeIcon ? 14 : 2)
        .padding(.bottom, 2)
        .fixedSize(horizontal: false, vertical: true)
    }

    @discardableResult
    private func set(_ icon: String) -> Bool {
        do {
            try pins.setIcon(icon, for: placeID, in: archive.privatePOIs)
            return true
        } catch {
            showsIcons = false
            showsError = true
            return false
        }
    }
}
