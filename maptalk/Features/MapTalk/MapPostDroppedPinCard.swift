import Foundation
import SwiftUI

/// Homepage chrome for a selected map pin. The parent owns its placement,
/// eligibility and transition into the Post composer.
struct MapPostDroppedPinCard: View {
    let isAllowed: Bool
    let hasLiveLocation: Bool
    let asksForPlaceName: Bool
    @Binding var name: String
    let onRecord: () -> Void
    let onCancel: () -> Void

    @FocusState private var isNaming: Bool
    private let mint = Color(red: 0.17, green: 0.49, blue: 0.38)

    private var canRecord: Bool {
        isAllowed && (!asksForPlaceName || PostLocationPolicy.normalizedName(name) != nil)
    }

    private var needsName: Bool {
        asksForPlaceName && name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var canContinue: Bool { isAllowed && (needsName || canRecord) }

    private var blockedExplanation: String? {
        if !isAllowed {
            return hasLiveLocation
                ? "Choose within 5 km of you or a POI you've checked in to."
                : "No current location. Use a past Post place or a checked-in area."
        }
        guard asksForPlaceName,
              !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              PostLocationPolicy.normalizedName(name) == nil else { return nil }
        return name.trimmingCharacters(in: .whitespacesAndNewlines).utf16.count > PostLocationPolicy.maximumNameLength
            ? "Keep the title to 80 characters."
            : "Use a single-line title."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "mappin.circle.fill")
                    .font(.system(size: 25, weight: .regular))
                    .foregroundStyle(mint)
                    .accessibilityHidden(true)

                if !asksForPlaceName {
                    Text(isAllowed ? "Write here" : "Outside your area")
                        .font(.headline)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    TextField("Title", text: $name)
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(.black)
                        .tint(mint)
                        .focused($isNaming)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                        .onTapGesture { isNaming = true }
                        .submitLabel(.done)
                        .onSubmit { isNaming = false }
                        .accessibilityLabel("Title")
                        .accessibilityIdentifier("maptalk.post.dropped-pin-name")
                }

                Button {
                    isNaming = false
                    onCancel()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.black.opacity(0.6))
                        .frame(width: 28, height: 28)
                        .background(Color.black.opacity(0.055), in: Circle())
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Cancel selected pin")
                .accessibilityIdentifier("maptalk.post.dropped-pin-cancel")
            }
            .frame(minHeight: 44)

            if let blockedExplanation {
                Text(blockedExplanation)
                    .font(.system(size: 12))
                    .foregroundStyle(Color.black.opacity(0.56))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("maptalk.post.dropped-pin-reason")
            }

            if isAllowed || asksForPlaceName {
                Button {
                    if isAllowed && needsName {
                        isNaming = true
                        return
                    }
                    guard canRecord else { return }
                    isNaming = false
                    onRecord()
                } label: {
                    Text(asksForPlaceName ? (needsName ? "Add a title" : "Record here") : "Start writing")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(canContinue ? Color.white : mint.opacity(0.5))
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .background(canContinue ? mint : mint.opacity(0.10),
                                    in: RoundedRectangle(cornerRadius: 13))
                }
                .buttonStyle(.plain)
                .disabled(!canContinue)
                .accessibilityIdentifier("maptalk.post.dropped-pin-record")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22))
        .overlay {
            RoundedRectangle(cornerRadius: 22)
                .strokeBorder(Color.white.opacity(0.7), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
        .shadow(color: .black.opacity(0.09), radius: 16, y: 4)
        .environment(\.colorScheme, .light)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("maptalk.post.dropped-pin-card")
    }
}
