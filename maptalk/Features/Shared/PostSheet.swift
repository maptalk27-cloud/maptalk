import SwiftUI

/// Content never receives a detent binding. The sheet is the only writer.
struct PostSheetContent {
    let expanded: Bool
    let editing: Bool
    let expand: () -> Void
    let discardRequest: Binding<UUID?>
}

/// The only information the sheet needs from its content. No editor, store,
/// alert binding or per-keystroke value is retained by the sheet.
enum PostExit: Equatable, PreferenceKey {
    case free, editing, unsaved(UUID), blocked

    static let defaultValue = Self.free
    static func reduce(value: inout Self, nextValue: () -> Self) {
        let next = nextValue()
        if next != .free { value = next }
    }

    var preventsDismissal: Bool {
        switch self {
        case .free, .editing: false
        case .unsaved, .blocked: true
        }
    }
}

/// UIKit handles resizing and keyboard avoidance. Only content can veto dismissal.
struct PostSheet<Content: View>: View {
    @Binding var detent: PresentationDetent
    var blocked = false
    @ViewBuilder let content: (PostSheetContent) -> Content
    @Environment(\.mapDaylightScheme) private var daylight
    @Environment(\.colorScheme) private var colorScheme
    @State private var exit = PostExit.free
    @State private var discardRequest: UUID?
    private let compact = PresentationDetent.fraction(ProfileCardPagingLayout.postFraction)

    var body: some View {
        content(.init(expanded: detent == .large, editing: exit != .free,
                      expand: { detent = .large }, discardRequest: $discardRequest))
            .onPreferenceChange(PostExit.self) { exit = $0 }
            .background {
                if (daylight ?? colorScheme) == .dark {
                    PostCardPalette.black.background.ignoresSafeArea()
                }
                if !blocked, case .unsaved(let id) = exit {
                    CardDismissAttempt { discardRequest = id }
                }
            }
            .preferredColorScheme(daylight)
            .presentationDetents([compact, .large], selection: $detent)
            .presentationDragIndicator(.visible)
            .presentationCornerRadius(30)
            .presentationContentInteraction(.resizes)
            .presentationBackgroundInteraction(exit == .free ? .enabled : .disabled)
            .interactiveDismissDisabled(blocked || exit.preventsDismissal)
    }
}
