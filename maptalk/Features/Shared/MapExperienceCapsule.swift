import Combine
import SwiftUI

/// The presentation lifecycle shared by every map content capsule.
///
/// A map surface owns *which* private or public item is selected. This object
/// owns the part that must never drift between surfaces: a new selection is
/// always shown compact instead of inheriting the previous large detent.
/// Hosts with a stable native detent bridge keep their sheet mounted; older
/// hosts retain the dismiss/reopen fallback until they adopt that bridge.
final class MapExperiencePresentation: ObservableObject {
    @Published private(set) var compactDetent: PresentationDetent

    // SwiftUI writes false when dismissal starts. The selected content still
    // belongs to the outgoing sheet until its onDismiss callback.
    private enum Phase { case closed, presented, closing }
    @Published private var phase: Phase = .closed
    var isMounted: Bool { phase != .closed }
    var isPresented: Bool {
        get { phase == .presented }
        set {
            if newValue { phase = .presented }
            else if isPresented { phase = .closing }
        }
    }
    @Published var detent: PresentationDetent
    @Published private(set) var contentRevision = 0
    @Published private(set) var isResettingPresentation = false

    private var resetToken = UUID()
    private var shouldReopenAfterDismiss = false
    private let keepsSheetMountedOnSelection: Bool

    init(compactDetent: PresentationDetent, keepsSheetMountedOnSelection: Bool = false) {
        self.compactDetent = compactDetent
        self.detent = compactDetent
        self.keepsSheetMountedOnSelection = keepsSheetMountedOnSelection
    }

    var isExpanded: Bool {
        detent == .large
    }

    /// Native sheet callbacks can arrive after the browsing flow has changed.
    /// Keep the old sheet from selecting a detent owned by the new flow.
    func nativeDetentSelection(expandedDetent: PresentationDetent = .large) -> Binding<PresentationDetent> {
        let compact = compactDetent
        let revision = contentRevision
        return Binding(
            get: { self.isExpanded ? expandedDetent : compact },
            set: { selection in
                guard self.compactDetent == compact,
                      self.contentRevision == revision,
                      !self.isResettingPresentation else { return }
                if selection == expandedDetent {
                    self.detent = .large
                } else if selection == compact {
                    self.detent = compact
                }
            }
        )
    }

    /// A scoped navigation header needs room in addition to the unchanged
    /// card. Changing that allowance must not collapse an expanded story.
    func configureCompactDetent(_ compactDetent: PresentationDetent) {
        guard self.compactDetent != compactDetent else { return }
        let wasCompact = !isExpanded
        self.compactDetent = compactDetent
        if wasCompact { detent = compactDetent }
    }

    /// Use when a pin, list entry, or pager changes the selected content.
    func presentNewContent() {
        resetToCompact(presentIfNeeded: true)
    }

    /// Posts opens the original expanded card directly. Invalidate any queued
    /// compact reset before showing it, just as dismiss invalidates old work.
    func presentExpandedContent() {
        resetToken = UUID()
        shouldReopenAfterDismiss = false
        isResettingPresentation = false
        detent = .large
        isPresented = true
    }

    /// Use when a host needs to return an already visible capsule to its
    /// compact state without creating a new selection.
    func collapseToCompact() {
        resetToCompact(presentIfNeeded: false)
    }

    func dismiss(preservingDetent: Bool = false) {
        resetToken = UUID()
        shouldReopenAfterDismiss = false
        isResettingPresentation = false
        if !preservingDetent { detent = compactDetent }
        isPresented = false
    }

    /// Opens the selected memory from its compact map capsule. The same
    /// action is shared by MapTalk and both private-map surfaces.
    func expand() {
        guard isPresented else { return }
        detent = .large
    }

    /// Call from the sheet's `onDismiss`. During an internal compact reset the
    /// sheet is momentarily dismissed on purpose, so host selection must stay.
    ///
    /// Returns `true` when the dismissal belongs to that internal reset. Hosts
    /// should then keep their selected map item intact.
    @discardableResult
    func didDismiss() -> Bool {
        guard phase == .closing else { return true }
        phase = .closed
        if isResettingPresentation {
            isResettingPresentation = false
            detent = compactDetent

            let shouldReopen = shouldReopenAfterDismiss
            shouldReopenAfterDismiss = false
            if shouldReopen {
                let token = resetToken
                DispatchQueue.main.async { [weak self] in
                    guard let self,
                          self.resetToken == token,
                          self.isResettingPresentation == false else {
                        return
                    }
                    self.isPresented = true
                }
            }
            return true
        }

        resetToken = UUID()
        detent = compactDetent
        return false
    }

    private func resetToCompact(presentIfNeeded: Bool) {
        if keepsSheetMountedOnSelection {
            // The home sheet's native bridge can resize in place. A plain
            // collapse keeps its content identity; a new selection still
            // invalidates callbacks belonging to the previous content.
            resetToken = UUID()
            shouldReopenAfterDismiss = false
            isResettingPresentation = false
            if presentIfNeeded { contentRevision &+= 1 }
            detent = compactDetent
            if presentIfNeeded { isPresented = true }
            return
        }

        // A Journey route can request a compact reset and replace the capsule
        // content in the same run loop. Keep that native close/reopen alive so
        // the new content never inherits the previous expanded sheet.
        if isResettingPresentation {
            contentRevision &+= 1
            detent = compactDetent
            shouldReopenAfterDismiss = true
            return
        }

        let token = UUID()
        let needsNativeSheetReset = isPresented && isExpanded

        resetToken = token
        contentRevision &+= 1
        detent = compactDetent

        DispatchQueue.main.async { [weak self] in
            guard let self, self.resetToken == token else { return }
            self.detent = self.compactDetent
        }

        guard needsNativeSheetReset else {
            if presentIfNeeded {
                isPresented = true
            }
            return
        }

        isResettingPresentation = true
        shouldReopenAfterDismiss = true
        DispatchQueue.main.async { [weak self] in
            guard let self, self.resetToken == token else { return }
            self.isPresented = false
        }
    }
}

extension View {
    /// The native sheet owns the transition. Hosts only release their selection
    /// after the animation finishes, even when a pull and a close overlap.
    func mapCardSheet<Sheet: View>(_ presentation: MapExperiencePresentation,
                                   enabled: Bool = true,
                                   onUserDismiss: @escaping () -> Void = {},
                                   onDismiss: @escaping () -> Void,
                                   @ViewBuilder content: @escaping () -> Sheet) -> some View {
        sheet(isPresented: Binding(
            get: { enabled && presentation.isPresented },
            set: { presented in
                guard enabled, !presented, presentation.isPresented else { return }
                onUserDismiss()
                presentation.dismiss(preservingDetent: true)
            }
        ), onDismiss: {
            if !presentation.didDismiss() { onDismiss() }
        }, content: content)
    }
}

/// The canonical content capsule used on both the public map and MyMap.
///
/// A compact capsule opens its full interaction with a tap while retaining
/// the pager and controls inside the preview.
struct MapExperienceCapsule: View {
    let pager: ExperienceDetailView.SequencePager
    @Binding private var selection: UUID
    let isExpanded: Bool
    let usesClassicPostPreview: Bool
    let usesUpdatedPOIStyle: Bool
    let poiBrowsingUserID: UUID?
    let poiOverviewID: UUID?
    let onCollapsedTap: (() -> Void)?
    let journeyProvider: (UUID) -> JourneyPost?
    let userProvider: (UUID) -> User?
    let onJourneyAvatarStackTap: ((JourneyPost) -> Void)?
    let onPOIContributorViewed: ([String]) -> Void
    let isPOIContributorUnseen: ([String]) -> Bool
    let postPlaceGroups: [PostPlaceGroup]

    init(
        pager: ExperienceDetailView.SequencePager,
        selection: Binding<UUID>,
        isExpanded: Bool,
        usesClassicPostPreview: Bool = false,
        usesUpdatedPOIStyle: Bool = false,
        poiBrowsingUserID: UUID? = nil,
        poiOverviewID: UUID? = nil,
        onCollapsedTap: (() -> Void)? = nil,
        journeyProvider: @escaping (UUID) -> JourneyPost? = { PreviewData.journey(for: $0) },
        userProvider: @escaping (UUID) -> User? = { _ in nil },
        onJourneyAvatarStackTap: ((JourneyPost) -> Void)? = nil,
        onPOIContributorViewed: @escaping ([String]) -> Void = { _ in },
        isPOIContributorUnseen: @escaping ([String]) -> Bool = { _ in true },
        postPlaceGroups: [PostPlaceGroup] = []
    ) {
        self.pager = pager
        _selection = selection
        self.isExpanded = isExpanded
        self.usesClassicPostPreview = usesClassicPostPreview
        self.usesUpdatedPOIStyle = usesUpdatedPOIStyle
        self.poiBrowsingUserID = poiBrowsingUserID
        self.poiOverviewID = poiOverviewID
        self.onCollapsedTap = onCollapsedTap
        self.journeyProvider = journeyProvider
        self.userProvider = userProvider
        self.onJourneyAvatarStackTap = onJourneyAvatarStackTap
        self.onPOIContributorViewed = onPOIContributorViewed
        self.isPOIContributorUnseen = isPOIContributorUnseen
        self.postPlaceGroups = postPlaceGroups
    }

    var body: some View {
        ExperienceDetailView(
            sequencePager: pager,
            selection: $selection,
            isExpanded: isExpanded,
            usesClassicPostPreview: usesClassicPostPreview,
            usesUpdatedPOIStyle: usesUpdatedPOIStyle,
            poiBrowsingUserID: poiBrowsingUserID,
            poiOverviewID: poiOverviewID,
            onCollapsedTap: onCollapsedTap,
            onJourneyAvatarStackTap: onJourneyAvatarStackTap,
            journeyProvider: journeyProvider,
            userProvider: userProvider,
            onPOIContributorViewed: onPOIContributorViewed,
            isPOIContributorUnseen: isPOIContributorUnseen
        )
        .fixedPostPlaceChrome(groups: postPlaceGroups, selectedID: selection, isExpanded: isExpanded)
    }
}

/// The folder state when a Journey has not collected any memories yet.
struct MapJourneyEmptyCapsule: View {
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "folder")
                .font(.title3.weight(.medium))
                .foregroundStyle(Theme.neonPrimary)
            Text("No memories yet")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black)
    }
}

extension View {
    /// Keep the native detent modifier subscribed to its owner even when the
    /// sheet's type-erased child updates independently (for example a story).
    func mapExperienceSheetChrome(presentation: MapExperiencePresentation) -> some View {
        modifier(ObservedMapExperienceSheetChrome(presentation: presentation))
    }

    /// Keeps the public and private map capsule chrome in lockstep.
    func mapExperienceSheetChrome(
        compactDetent: PresentationDetent,
        expandedDetent: PresentationDetent = .large,
        selection: Binding<PresentationDetent>,
        background: some ShapeStyle = Material.thin
    ) -> some View {
        presentationDetents([compactDetent, expandedDetent], selection: selection)
            .presentationContentInteraction(.resizes)
            // The zoom dismissal gesture must not bypass the compact stop.
            // Keep native resizing available, and permit dismissal only after
            // the sheet has returned to compact. Single-detent readers may exit.
            .interactiveDismissDisabled(compactDetent != expandedDetent
                && selection.wrappedValue == expandedDetent)
            .presentationBackground(background)
            .presentationCompactAdaptation(.none)
            .applyBackgroundInteractionIfAvailable()
    }
}

private struct ObservedMapExperienceSheetChrome: ViewModifier {
    @ObservedObject var presentation: MapExperiencePresentation

    func body(content: Content) -> some View {
        content.mapExperienceSheetChrome(
            compactDetent: presentation.compactDetent,
            selection: presentation.nativeDetentSelection()
        )
    }
}
