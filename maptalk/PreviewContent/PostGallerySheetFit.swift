#if DEBUG
import Foundation

/// A single print keeps its aspect. A contact sheet picks the largest legible
/// tiles that fit *both* dimensions; it never needs a table keyed by photo count.
struct PostGallerySheetFit {
    let columns: Int
    let tile: CGSize
    let width: CGFloat

    static func resolve(in box: CGSize, count: Int, gap: CGFloat, original: CGSize?, preferFullRows: Bool = false) -> Self? {
        guard count > 0, box.width >= 1, box.height >= 1 else { return nil }
        if count == 1 {
            let source = original ?? CGSize(width: 1, height: 1)
            let aspect = max(1, source.width) / max(1, source.height)
            let width = min(box.width, box.height * aspect)
            return Self(columns: 1, tile: CGSize(width: width, height: width / aspect), width: width)
        }

        var best: Self?
        var bestScore: CGFloat = 0
        for columns in 1...min(3, count) {
            let rows = (count + columns - 1) / columns
            let w = (box.width - CGFloat(columns - 1) * gap) / CGFloat(columns)
            let h = (box.height - CGFloat(rows - 1) * gap) / CGFloat(rows)
            guard w >= 1, h >= 1 else { continue }
            // Permit a modest crop; a few photos should not turn into thin strips just to fill space.
            let tile = CGSize(width: min(w, h * 4 / 3), height: min(h, w * 4 / 3))
            let occupancy = preferFullRows ? CGFloat(count) / CGFloat(rows * columns) : 1
            let score = tile.width * tile.height * occupancy
            guard score > bestScore else { continue }
            bestScore = score
            best = Self(columns: columns, tile: tile, width: min(box.width, CGFloat(columns) * tile.width + CGFloat(columns - 1) * gap))
        }
        return best
    }
}
#endif
