import SwiftUI

struct MapFlickWordmark: View {
    var body: some View {
        Image(.mapFlickWordmark)
            .renderingMode(.template)
            .resizable()
            .scaledToFit()
            .frame(width: 90)
            .accessibilityLabel(AppBrand.name)
    }
}
