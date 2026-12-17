import SwiftUI

/// The private Post has one scroll view and one grid. Detents reveal rows; they don't replace the album.
struct PostAlbumNotebookContent<Caption: View, Grid: View, Footer: View>: View {
    let count: Int
    let editing: Bool
    let expanded: Bool
    let text: String
    @ViewBuilder var caption: () -> Caption
    @ViewBuilder var grid: (Int, CGFloat, Bool) -> Grid
    @ViewBuilder var footer: () -> Footer
    @State private var compactSize: CGSize?
    @State private var footerHeight: CGFloat = 47

    var body: some View {
        GeometryReader { space in
            let width = max(1, space.size.width - 32)
            let inset = min(3, space.safeAreaInsets.bottom)
            let budget = max(1, (compactSize ?? space.size).height - footerHeight + inset)
            let font = UIFont.preferredFont(forTextStyle: .body)
            let side = max(1, floor(min((width - 6) / 3, (budget - 2 * ceil(font.lineHeight) - 18) / 2)))
            let n = expanded ? count : min(count, 6)
            let append = editing && (expanded ? count < 9 : n < 6) &&
                (expanded || n != 3 || fitsWithAddRow(width: width, height: budget - 16 - 2 * side, font: font))
            let rows = (n + (append ? 1 : 0) + 2) / 3
            let gridHeight = CGFloat(rows) * side + CGFloat(max(0, rows - 1)) * 3
            MapNotebookVerticalScroll(allowsScrolling: expanded) {
                VStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: 8) {
                        caption()
                            .frame(maxHeight: expanded ? nil : max(1, budget - 13 - gridHeight), alignment: .topLeading)
                            .fixedSize(horizontal: false, vertical: true)
                        grid(n, side, append)
                    }
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .frame(minHeight: expanded ? nil : budget, alignment: .topLeading)
                    footer().frame(minHeight: 44).fixedSize(horizontal: false, vertical: true).padding(.top, 3)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { footerHeight = $0 }
                }
                .frame(width: width, alignment: .leading)
                .padding(.horizontal, 16)
            }
            .scrollIndicators(.hidden).scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: space.size, initial: true) { _, size in
                if !expanded, size.width > 0, size.height > 0, compactSize?.width != size.width { compactSize = size }
            }
        }
    }

    // Only three photos can spend an entire second row on the add tile.
    private func fitsWithAddRow(width: CGFloat, height: CGFloat, font: UIFont) -> Bool {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 2
        let bounds = (text as NSString).boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font, .paragraphStyle: paragraph], context: nil)
        return ceil(bounds.height) <= height
    }
}

/// The approved F matrix composition, shared by sample data and real Posts.
/// Callers own media loading, persistence and actions, not the grid measurement.
struct PostAlbumCompactBody<Caption: View, Grid: View, Tile: View>: View {
    let count: Int
    let editing: Bool
    let hasBody: Bool
    @ViewBuilder var caption: () -> Caption
    @ViewBuilder var grid: (Int, CGFloat, Bool) -> Grid
    @ViewBuilder var tile: (Int) -> Tile
    private let gap: CGFloat = 3

    var body: some View {
        GeometryReader { space in content(in: space.size) }
    }

    @ViewBuilder private func content(in size: CGSize) -> some View {
        let width: CGFloat = max(1, size.width)
        let line: CGFloat = ceil(UIFont.preferredFont(forTextStyle: .body).lineHeight)
        let availableHeight: CGFloat = size.height - (2 * line + 2) - 8 - 5 - gap
        let side: CGFloat = max(1, floor(min((width - 2 * gap) / 3, availableHeight / 2)))
        let n: Int = min(6, count)
        let rows: Int = max(1, (n + 2) / 3)
        let append: Bool = editing && n < 6
        let rowsWithAdd: Int = append ? (n + 3) / 3 : rows
        let overlayMayHelp = hasBody && rowsWithAdd > rows &&
            readableLines(rows, in: size.height, side: side, line: line) >
            readableLines(rowsWithAdd, in: size.height, side: side, line: line)
        if !editing && count == 0 {
            caption().padding(.vertical, 8)
                .frame(width: width, height: max(0, size.height), alignment: .leading)
        } else {
            Group {
                if !editing && (count == 2 || count == 3) {
                    pairOrTrio(side: side)
                } else if overlayMayHelp {
                    ViewThatFits(in: .vertical) {
                        column(n, side, rowsWithAdd, true).fixedSize(horizontal: false, vertical: true)
                        column(n, side, rows, false)
                    }
                } else {
                    column(n, side, rowsWithAdd, append)
                }
            }
            .padding(.bottom, 5)
            .frame(width: width, height: size.height, alignment: .topLeading)
        }
    }

    private func readableLines(_ rows: Int, in height: CGFloat, side: CGFloat, line: CGFloat) -> Int {
        let room: CGFloat = height - 5 - 8 - CGFloat(rows) * side - CGFloat(rows - 1) * gap
        return max(0, Int(floor((room + 2) / (line + 2))))
    }

    private func pairOrTrio(side: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            caption().layoutPriority(1)
            GeometryReader { remaining in
                if count == 3 {
                    PostRefinedPhotoLayout(prefersLargerTrioArea: true) {
                        ForEach(0..<3, id: \.self) { tile($0).clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous)) }
                    }
                } else {
                    let square = max(0, min((remaining.size.width - gap) / 2, remaining.size.height))
                    HStack(spacing: gap) {
                        tile(0).frame(width: square, height: square)
                        tile(1).frame(width: square, height: square)
                    }.clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }.frame(minHeight: side)
        }
    }

    private func column(_ n: Int, _ side: CGFloat, _ rows: Int, _ append: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            caption()
            grid(n, side, append)
                .frame(height: CGFloat(rows) * side + CGFloat(rows - 1) * gap, alignment: .topLeading)
        }
    }
}
