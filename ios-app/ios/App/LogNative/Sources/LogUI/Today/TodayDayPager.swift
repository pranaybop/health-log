import Foundation
import LogCore

/// Computes a bounded, contiguous slice of day offsets around the selected day so the
/// horizontal LazyHStack pager starts instantly on Today (0) and shifts smoothly when
/// paging deep into history or jumping via the month calendar.
enum TodayPagerWindow {
    static let defaultRadius = 21

    /// Returns a clamped offset range `[lower...upper]` inside `[minOffset...0]` that always
    /// includes `selected` and expands symmetrically up to `radius` days on either side.
    static func range(minOffset: Int, selected: Int, radius: Int = defaultRadius) -> ClosedRange<Int> {
        let floor = min(0, minOffset)
        let clamped = max(floor, min(0, selected))
        let r = max(1, radius)
        let lower = max(floor, clamped - r)
        let upper = min(0, clamped + r)
        return lower...upper
    }

    /// True when `selected` is close enough to an expandable edge of `current` that the
    /// pager window should re-center around `selected`.
    static func needsShift(current: ClosedRange<Int>, minOffset: Int, selected: Int, margin: Int = 5) -> Bool {
        let floor = min(0, minOffset)
        let clamped = max(floor, min(0, selected))
        if clamped < current.lowerBound || clamped > current.upperBound { return true }
        if current.lowerBound > floor && clamped <= current.lowerBound + margin { return true }
        if current.upperBound < 0 && clamped >= current.upperBound - margin { return true }
        return false
    }
}
