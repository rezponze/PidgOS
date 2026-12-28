import Foundation

/// Pure logic behind draggable conversation tabs.
enum TabReorder {
    /// Index the dragged tab would land on if dropped now. A neighbour gives way once the dragged
    /// tab's leading edge passes the neighbour's midpoint.
    static func target(widths: [CGFloat], spacing: CGFloat, dragged: Int, translation: CGFloat) -> Int {
        guard widths.indices.contains(dragged) else { return dragged }
        var lefts: [CGFloat] = []
        var x: CGFloat = 0
        for w in widths { lefts.append(x); x += w + spacing }
        let left = lefts[dragged] + translation, right = left + widths[dragged]
        func mid(_ i: Int) -> CGFloat { lefts[i] + widths[i] / 2 }
        if translation > 0 {
            return widths.indices.last { $0 > dragged && right > mid($0) } ?? dragged
        }
        return widths.indices.first { $0 < dragged && left < mid($0) } ?? dragged
    }

    /// Updates the saved order after a drag. Closed conversations keep their place for when they reopen.
    static func merge(saved: [String], open: [String]) -> [String] {
        let isOpen = Set(open)
        let known = Set(saved)
        var next = open.makeIterator()
        return (saved + open.filter { !known.contains($0) }).map { isOpen.contains($0) ? next.next()! : $0 }
    }

    /// Where a newly opened conversation goes: its saved place, or the end if it has none.
    static func insertionIndex(for id: String, open: [String], saved: [String]) -> Int {
        guard let rank = saved.firstIndex(of: id) else { return open.count }
        return open.firstIndex { (saved.firstIndex(of: $0) ?? -1) > rank } ?? open.count
    }
}
