import UIKit

/// Tapping the tab you're already on, like Mail or Settings: first back to the tab's main page,
/// then (on the next tap) back to the top of it.
@MainActor
public enum TabReselect {
    public enum Action: Equatable {
        case none, popped, scrolled(Int)
    }

    /// Closes a pushed page if one is open, otherwise scrolls the visible lists to the top.
    @discardableResult
    public static func handle(_ root: UIViewController, animated: Bool = true) -> Action {
        if let nav = navigationController(in: root), nav.viewControllers.count > 1 {
            nav.popToRootViewController(animated: animated)
            return .popped
        }
        guard root.isViewLoaded else { return .none }
        let targets = scrollTargets(in: root.view)
        // The big page title shrinks into the bar while scrolling. Scroll past the top by the
        // height it gives back, so it opens again as it does on a status-bar tap.
        let growth = navigationController(in: root).map(largeTitleGrowth) ?? 0
        for (index, scroll) in targets.enumerated() {
            var point = top(of: scroll)
            if index == 0 { point.y -= growth }
            scroll.setContentOffset(point, animated: animated)
        }
        return targets.isEmpty ? .none : .scrolled(targets.count)
    }

    /// SwiftUI's NavigationStack keeps its pages in a UINavigationController inside the host.
    static func navigationController(in controller: UIViewController) -> UINavigationController? {
        if let nav = controller as? UINavigationController { return nav }
        for child in controller.children {
            if let nav = navigationController(in: child) { return nav }
        }
        return nil
    }

    /// On-screen lists that scroll up and down. Skips sideways pagers (Today's days), the day
    /// pages parked beside the one showing, hidden views and text boxes.
    static func scrollTargets(in view: UIView) -> [UIScrollView] {
        guard !view.isHidden, view.alpha > 0.01 else { return [] }
        var found: [UIScrollView] = []
        if let scroll = view as? UIScrollView, !(view is UITextView), scrollsVertically(scroll), isOnScreen(scroll) {
            found.append(scroll)
        }
        for sub in view.subviews { found += scrollTargets(in: sub) }
        return found
    }

    static func scrollsVertically(_ scroll: UIScrollView) -> Bool {
        let inset = scroll.adjustedContentInset
        return scroll.contentSize.height + inset.top + inset.bottom > scroll.bounds.height + 1
    }

    static func isOnScreen(_ view: UIView) -> Bool {
        guard let window = view.window else { return false }
        let visible = view.convert(view.bounds, to: window).intersection(window.bounds)
        return !visible.isNull && visible.width > 1 && visible.height > 1
    }

    /// How much taller the bar gets with its big title open; 0 when it is open, hidden or not used.
    static func largeTitleGrowth(_ nav: UINavigationController) -> CGFloat {
        let bar = nav.navigationBar
        guard !nav.isNavigationBarHidden, bar.prefersLargeTitles,
              nav.topViewController?.navigationItem.largeTitleDisplayMode != .never else { return 0 }
        let open = bar.sizeThatFits(CGSize(width: bar.bounds.width, height: 1000)).height
        return max(0, open - bar.bounds.height)
    }

    static func top(of scroll: UIScrollView) -> CGPoint {
        CGPoint(x: scroll.contentOffset.x, y: -scroll.adjustedContentInset.top)
    }
}
