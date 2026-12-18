import SwiftUI

enum PostCardPalette {
    case white, black

    var colorScheme: ColorScheme { self == .black ? .dark : .light }
    var background: Color {
        self == .black ? Color(red: 24 / 255, green: 27 / 255, blue: 25 / 255) : .white
    }
    var backgroundTop: Color {
        self == .black ? Color(red: 31 / 255, green: 34 / 255, blue: 31 / 255) : .white
    }
    var primary: Color {
        self == .black ? Color(red: 241 / 255, green: 238 / 255, blue: 229 / 255) : .primary
    }
    var secondary: Color {
        self == .black ? Color(red: 165 / 255, green: 170 / 255, blue: 162 / 255) : .secondary
    }
    var editorHint: Color { secondary.opacity(0.6) }
    var accent: Color { Color(red: 226 / 255, green: 215 / 255, blue: 190 / 255) }
}

extension EnvironmentValues {
    // A full-bleed cover can override the ink without changing the system appearance.
    @Entry private var postPaletteOverride: PostCardPalette? = nil
    var postCardPalette: PostCardPalette {
        get { postPaletteOverride ?? (colorScheme == .dark ? .black : .white) }
        set { postPaletteOverride = newValue }
    }
}

struct PostCardPaletteScope: ViewModifier {
    @Environment(\.postCardPalette) private var palette

    func body(content: Content) -> some View {
        content.presentationBackground(palette.background)
    }
}

extension View {
    /// A notebook record has the same sheet size and gesture stops regardless
    /// of whether its owner opened it from a map pin or the profile grid.
    func mapNotebookSheet(detent: Binding<PresentationDetent>, isLifting: Bool = false, isEditing: Bool = false) -> some View {
        modifier(PostCardPaletteScope())
            .presentationDetents([.fraction(ProfileCardPagingLayout.postFraction), .large], selection: detent)
            .presentationDragIndicator(.visible)
            .presentationCornerRadius(30)
            .presentationContentInteraction(.resizes)
            .presentationBackgroundInteraction(isEditing ? .disabled : .enabled)
            .interactiveDismissDisabled(detent.wrappedValue == .large || isLifting || isEditing)
    }
}

struct PostCardBackdrop: View {
    @Environment(\.postCardPalette) private var palette

    var body: some View {
        LinearGradient(colors: [palette.backgroundTop, palette.background],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}
