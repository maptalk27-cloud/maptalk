import SwiftUI

/// A lightweight folder of the place's own Posts, anchored by the parent map.
/// Each tile loads one small cover; it does not create a feed card or player.
struct MapEditablePostFolder: View {
    let records: [MapEditablePostRecord]
    let drag: MapEditablePostPinDrag
    var canEdit = false
    let groupTitle: String
    var originOnMap: CGPoint?
    var page: Binding<Int> = .constant(0)
    var previewID: UUID?
    var onRename: ((String) -> Void)?
    var onRequestDelete: ((MapEditablePostRecord) -> Void)?
    let onSelect: (UUID) -> Void
    let onClose: () -> Void
    @State private var editedName = ""
    @State private var isRenaming = false
    @State private var nameSelection: TextSelection?
    @FocusState private var naming: Bool
    @State private var revealed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var mapLabelScheme
    @Environment(\.colorSchemeContrast) private var contrast

    private var isPreviewing: Bool { previewID != nil }
    private var isExtracting: Bool { drag.isFolderLift && drag.hasExitedNotebookFolder }

    private static let notebookGap: CGFloat = 12
    private static let notebookRowGap: CGFloat = 14
    private static let gridSide = 3
    private static let notebookPageSize = gridSide * gridSide
    private static let sideInset: CGFloat = 13
    private static let topInset: CGFloat = 18
    // Reserve the same grid and footer even when there are only one or two entries.
    // Empty slots are space, not views or touch targets.
    private var panelWidth: CGFloat {
        CGFloat(Self.gridSide) * MapNotebookTile.width
            + CGFloat(Self.gridSide - 1) * Self.notebookGap + 2 * Self.sideInset
    }
    private var panelHeight: CGFloat {
        CGFloat(Self.gridSide) * MapNotebookTile.height + CGFloat(Self.gridSide - 1) * Self.notebookRowGap
            + Self.topInset + 44
    }

    // The collection uses the actual map tile, not a grid-sized approximation.
    // Only padding and inter-item space belong to the bubble.
    private var notebookPageCount: Int { max(1, (records.count + Self.notebookPageSize - 1) / Self.notebookPageSize) }
    private var activePage: Int { min(max(0, page.wrappedValue), notebookPageCount - 1) }
    var body: some View {
        GeometryReader { geometry in
            let compactHeight = geometry.size.height < panelHeight + 95
            let frame = geometry.frame(in: .global)
            // Fit all nine tiles above the same native compact Post detent on
            // either map. Keep the original TabView alive through selection.
            let previewTop = max(0, 62 - frame.minY) + 40
            let previewBottom = geometry.size.height * (1 - ProfileCardPagingLayout.postFraction) - 12
            let usableHeight = isPreviewing ? previewBottom - previewTop
                : geometry.size.height - (compactHeight ? 58 : 0)
            let mid = CGPoint(x: geometry.size.width / 2, y: isPreviewing
                ? (previewTop + previewBottom) / 2 : geometry.size.height / 2 + (compactHeight ? 18 : 10))
            let scale = max(0.01, min(1, usableHeight / panelHeight, (geometry.size.width - 16) / panelWidth))
            let start = originOnMap.map { CGPoint(x: $0.x - frame.minX, y: $0.y - frame.minY - MapNotebookTile.height / 2) } ?? mid
            let panelTop = mid.y - panelHeight * scale / 2
            let coverInset = (Self.sideInset + (MapNotebookTile.width - MapNotebookTile.coverSide) / 2) * scale
            // Keep the actual roads and labels sharp. Glass belongs to the
            // folder, not to the entire map behind it.
            Color.black.opacity(0.07)
                .opacity(isExtracting || !revealed ? 0 : 1)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            if isPreviewing {
                Color.clear.contentShape(Rectangle()).onTapGesture(perform: onClose)
            }
            collectionHeading
                .frame(width: panelWidth * scale - 2 * coverInset, alignment: .leading)
                .opacity(isExtracting || !revealed ? 0 : 1)
                .position(x: mid.x, y: max(22, panelTop - (isPreviewing ? 19 : 23)))
            notebookPanel
                .simultaneousGesture(TapGesture().onEnded { naming = false }, isEnabled: naming)
                .scaleEffect(scale * (revealed || reduceMotion ? 1 : MapNotebookTile.coverSide / panelWidth))
                .offset(x: revealed || reduceMotion ? 0 : start.x - mid.x, y: revealed || reduceMotion ? 0 : start.y - mid.y)
                .opacity(revealed ? 1 : 0)
                .frame(width: panelWidth * scale, height: panelHeight * scale)
                .background(MapEditablePostSheetFrameReader { drag.folderFrame = $0 })
                .position(mid)
        }
        .onAppear {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.24)) { revealed = true }
        }
        .onChange(of: notebookPageCount, initial: true) { _, _ in
            if page.wrappedValue != activePage { page.wrappedValue = activePage }
        }
        .onChange(of: previewID) { _, id in
            guard let id, let index = records.firstIndex(where: { $0.id == id }) else { return }
            let next = index / Self.notebookPageSize
            if next != activePage { page.wrappedValue = next }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.26), value: isPreviewing)
        .accessibilityElement(children: .contain)
        .accessibilityAction(.escape) { if !drag.isActive { onClose() } }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isExtracting)
        .accessibilityIdentifier("maptalk.post-folder")
    }

    private var collectionHeading: some View {
        Group {
            if canEdit, !isPreviewing, let onRename {
                if isRenaming {
                    TextField("Folder name", text: $editedName, selection: $nameSelection)
                        .textFieldStyle(.plain)
                        .focused($naming)
                        .submitLabel(.done)
                        .onAppear { naming = true }
                        .onChange(of: naming) { _, focused in
                            if focused {
                                nameSelection = TextSelection(range: editedName.startIndex..<editedName.endIndex)
                            } else { finishRename(onRename) }
                        }
                        .onSubmit { finishRename(onRename) }
                        .onDisappear { finishRename(onRename) }
                } else {
                    Button {
                        editedName = groupTitle
                        isRenaming = true
                    } label: {
                        Text(verbatim: groupTitle).frame(minWidth: 44, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Rename folder")
                }
            } else {
                Text(verbatim: groupTitle).accessibilityAddTraits(.isHeader)
            }
        }
        .disabled(drag.isActive)
        .font(.system(size: isPreviewing ? 18 : 25, weight: .semibold))
        .foregroundStyle(.primary)
        .lineLimit(1)
        .frame(minHeight: 44)
        .accessibilityIdentifier("maptalk.post-folder.title")
        .background(MapEditablePostSheetFrameReader { drag.notebookTitleFrame = $0 })
    }

    private func finishRename(_ rename: (String) -> Void) {
        guard isRenaming else { return }
        isRenaming = false
        nameSelection = nil
        let next = editedName.trimmingCharacters(in: .whitespacesAndNewlines)
        if next != groupTitle { rename(next) }
    }

    private var notebookPanel: some View {
        ZStack(alignment: .top) {
            let shape = RoundedRectangle(cornerRadius: 27, style: .continuous)
            Group {
                if reduceTransparency {
                    shape.fill(Color(uiColor: .secondarySystemBackground))
                } else if contrast == .increased {
                    shape.fill(.regularMaterial)
                } else {
                    Color.clear.glassEffect(.regular, in: shape)
                }
            }
            .overlay {
                if drag.isFolderLift && !isExtracting {
                    shape.strokeBorder(Color.white.opacity(0.91), lineWidth: 2)
                }
            }
            .opacity(isExtracting ? 0 : 1)
            .allowsHitTesting(false)
            VStack(spacing: 0) {
                if notebookPageCount > 1 {
                    TabView(selection: page) {
                        ForEach(0..<notebookPageCount, id: \.self) { index in
                            notebookGrid(index).tag(index)
                        }
                    }
                    .tabViewStyle(.page(indexDisplayMode: .never))
                } else {
                    notebookGrid(0)
                }
                if notebookPageCount > 1 { notebookDots.opacity(isExtracting ? 0 : 1) }
            }
            .padding(.horizontal, Self.sideInset)
            .padding(.bottom, notebookPageCount > 1 ? 0 : 16)
        }
        .frame(width: panelWidth, height: panelHeight)
    }

    private func notebookGrid(_ index: Int) -> some View {
        let entries = records.dropFirst(index * Self.notebookPageSize).prefix(Self.notebookPageSize)
        return LazyVGrid(columns: Array(repeating: GridItem(.fixed(MapNotebookTile.width), spacing: Self.notebookGap),
                                        count: Self.gridSide),
                         alignment: .leading, spacing: Self.notebookRowGap) {
            ForEach(entries) { record in
                let isLifted = drag.isFolderLift && drag.record?.id == record.id
                let resolvedTitle = record.notebookTitle ?? RealPost.titleLine(in: record.caption)
                MapNotebookTile(record: record, resolvedTitle: resolvedTitle, isSelected: record.id == previewID)
                    .modifier(MapPostWiggle(id: record.id, drag: drag, enabled: !isPreviewing))
                    // Only the finger's lifted copy should be visible. Keep this
                    // slot in the grid, but leave its photo and caption fully clear.
                    .opacity(isLifted || isExtracting ? 0 : 1)
                    .overlay { folderTouchSurface(record, isLifted: isLifted) }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(record.folderEntryTitle(resolvedTitle: resolvedTitle))
                    .accessibilityAddTraits(record.id == previewID ? .isSelected : [])
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { if !drag.isActive { onSelect(record.id) } }
                    .accessibilityIdentifier("maptalk.post-folder.post.\(record.id)")
                    .overlay(alignment: .topLeading) {
                        MapEditablePostRemoveAffordance(record: record, drag: drag, onRequest: canEdit && !isPreviewing ? onRequestDelete : nil)
                            .offset(x: -4, y: -12)
                    }
            }
        }
        // Inside the page, so a native pager doesn't clip the corner badges.
        .padding(.top, Self.topInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var notebookDots: some View {
        let ink: UIColor = mapLabelScheme == .dark ? .white : .black
        return MapPostPageControl(count: notebookPageCount, page: activePage,
            activeColor: ink.withAlphaComponent(0.90),
            inactiveColor: ink.withAlphaComponent(0.42),
            accessibilityID: "maptalk.post-folder.pages") { index, scrubbing in
            guard !drag.isActive, index != activePage, (0..<notebookPageCount).contains(index) else { return }
            withAnimation(scrubbing || reduceMotion ? nil : .easeInOut(duration: 0.24)) {
                page.wrappedValue = index
            }
        }
        .frame(height: 44)
        .allowsHitTesting(!drag.isActive)
        .accessibilityIdentifier("maptalk.post-folder.pages")
    }

    @ViewBuilder private func folderTouchSurface(_ record: MapEditablePostRecord, isLifted: Bool) -> some View {
        if !isPreviewing && canEdit {
            liftSurface(record, isLifted: isLifted)
        } else {
            Color.clear.contentShape(Rectangle()).onTapGesture { onSelect(record.id) }
        }
    }

    private func liftSurface(_ record: MapEditablePostRecord, isLifted: Bool) -> some View {
        MapEditablePostFolderTouchSurface(lift: MapEditablePostCardLiftGesture(
            isEnabled: !drag.isActive || isLifted,
            tracksOriginalPress: true,
            onOrganizingHold: drag.startEditing,
            onChanged: { point in drag.cardLiftChanged?(point) },
            onEnded: { point in drag.cardLiftEnded?(point) },
            onCancelled: { point in drag.cardLiftCancelled?(point) }
        ) { point, window, sourceFrame in
            drag.folderLiftBegan?(record.id, point, window, sourceFrame)
        }, isOrganizing: drag.isEditingMap, pagesHorizontally: notebookPageCount > 1, onTap: {
            if !drag.isActive { onSelect(record.id) }
        })
    }

}
