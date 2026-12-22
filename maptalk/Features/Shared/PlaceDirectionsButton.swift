import SwiftUI

/// Routes directly to this POI using the navigation app selected in Profile settings.
struct PlaceDirectionsButton: View {
    let destination: MapDirectionsDestination
    var ink: Color = .white
    @Environment(\.openURL) private var openURL
    @Environment(\.friendStoryChildPresentationChanged) private var childPresentationChanged
    @AppStorage(MapDirectionsProvider.preferenceKey) private var provider: MapDirectionsProvider = .appleMaps
    @State private var presentationID = UUID()
    @State private var isOpeningMaps = false
    @State private var failedProvider: MapDirectionsProvider?

    private var hasPresentation: Bool {
        isOpeningMaps || failedProvider != nil
    }

    var body: some View {
        Button {
            openPlace(destination, using: provider)
        } label: {
            Image(systemName: "arrow.turn.up.right")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(ink.opacity(0.85))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isOpeningMaps)
        .accessibilityLabel("Directions to \(destination.name)")
        .accessibilityHint("Opens directions in \(provider.title)")
        .accessibilityIdentifier("place.directions")
        .alert("Couldn't open maps", isPresented: Binding(
            get: { failedProvider != nil },
            set: { if !$0 { failedProvider = nil } }
        )) {
            Button("OK", role: .cancel) { failedProvider = nil }
        } message: {
            Text("Try again, or change your navigation app in Profile settings.")
        }
        .onChangeCompat(of: hasPresentation) { presented in
            childPresentationChanged?(presentationID, presented)
        }
        .onDisappear {
            childPresentationChanged?(presentationID, false)
        }
    }

    private func openPlace(_ selected: MapDirectionsDestination, using provider: MapDirectionsProvider) {
        guard !isOpeningMaps else { return }
        isOpeningMaps = true
        openURL(selected.url(for: provider)) { accepted in
            // Acceptance only means the system handed off the URL, not that Maps found a match.
            if !accepted { failedProvider = provider }
            isOpeningMaps = false
        }
    }
}
