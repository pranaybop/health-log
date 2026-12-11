import UIKit
import XCTest
@testable import LogUI

@MainActor
final class TabReselectTests: XCTestCase {
    private var window: UIWindow?

    override func tearDown() {
        window?.isHidden = true
        window = nil
        super.tearDown()
    }

    private func host(_ build: (UIView) -> Void) -> UIViewController {
        let controller = UIViewController()
        let win = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 800))
        win.rootViewController = controller
        win.isHidden = false
        window = win
        controller.view.frame = win.bounds
        build(controller.view)
        return controller
    }

    private func list(_ frame: CGRect, content: CGSize, offset: CGPoint = .zero) -> UIScrollView {
        let scroll = UIScrollView(frame: frame)
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.contentSize = content
        scroll.contentOffset = offset
        return scroll
    }

    func testScrolledListGoesBackToTop() {
        let feed = list(CGRect(x: 0, y: 0, width: 400, height: 800), content: CGSize(width: 400, height: 3000), offset: CGPoint(x: 0, y: 1200))
        let root = host { $0.addSubview(feed) }

        XCTAssertEqual(TabReselect.handle(root, animated: false), .scrolled(1))
        XCTAssertEqual(feed.contentOffset.y, 0)
    }

    func testTopRespectsTheInsetUnderTheTitleBar() {
        let feed = list(CGRect(x: 0, y: 0, width: 400, height: 800), content: CGSize(width: 400, height: 3000), offset: CGPoint(x: 0, y: 600))
        feed.contentInset.top = 96
        _ = host { $0.addSubview(feed) }

        XCTAssertEqual(TabReselect.top(of: feed), CGPoint(x: 0, y: -96))
    }

    func testSidewaysPagerKeepsItsDayButThePageShowingScrollsUp() {
        let pager = list(CGRect(x: 0, y: 0, width: 400, height: 800), content: CGSize(width: 1248, height: 800), offset: CGPoint(x: 832, y: 0))
        let yesterday = list(CGRect(x: 416, y: 0, width: 400, height: 800), content: CGSize(width: 400, height: 3000), offset: CGPoint(x: 0, y: 500))
        let today = list(CGRect(x: 832, y: 0, width: 400, height: 800), content: CGSize(width: 400, height: 3000), offset: CGPoint(x: 0, y: 900))
        let root = host { view in
            view.addSubview(pager)
            pager.addSubview(yesterday)
            pager.addSubview(today)
        }

        XCTAssertEqual(TabReselect.scrollTargets(in: root.view), [today])
        TabReselect.handle(root, animated: false)
        XCTAssertEqual(pager.contentOffset.x, 832, "the day shown stays put")
        XCTAssertEqual(today.contentOffset.y, 0)
        XCTAssertEqual(yesterday.contentOffset.y, 500, "off-screen pages are left alone")
    }

    func testShortListsHiddenListsAndTextBoxesAreLeftAlone() {
        let short = list(CGRect(x: 0, y: 0, width: 400, height: 300), content: CGSize(width: 400, height: 200))
        let hidden = list(CGRect(x: 0, y: 300, width: 400, height: 300), content: CGSize(width: 400, height: 900), offset: CGPoint(x: 0, y: 200))
        hidden.isHidden = true
        let note = UITextView(frame: CGRect(x: 0, y: 600, width: 400, height: 100))
        note.text = String(repeating: "line\n", count: 80)
        let root = host { view in
            view.addSubview(short)
            view.addSubview(hidden)
            view.addSubview(note)
        }

        XCTAssertEqual(TabReselect.handle(root, animated: false), .none)
        XCTAssertEqual(hidden.contentOffset.y, 200)
    }

    func testOpenPageClosesBeforeAnyScrolling() {
        let main = UIViewController()
        let detail = UIViewController()
        let nav = UINavigationController(rootViewController: main)
        nav.pushViewController(detail, animated: false)
        let root = UIViewController()
        root.addChild(nav)
        nav.didMove(toParent: root)

        XCTAssertTrue(TabReselect.navigationController(in: root) === nav)
        XCTAssertEqual(TabReselect.handle(root, animated: false), .popped)
        XCTAssertEqual(nav.viewControllers.count, 1)
    }

    func testBarsWithoutABigTitleNeedNoExtraScroll() {
        let plain = UINavigationController(rootViewController: UIViewController())
        XCTAssertEqual(TabReselect.largeTitleGrowth(plain), 0)

        let hidden = UINavigationController(rootViewController: UIViewController())
        hidden.navigationBar.prefersLargeTitles = true
        hidden.setNavigationBarHidden(true, animated: false)
        XCTAssertEqual(TabReselect.largeTitleGrowth(hidden), 0, "Today hides its bar")

        let inline = UIViewController()
        inline.navigationItem.largeTitleDisplayMode = .never
        let detail = UINavigationController(rootViewController: inline)
        detail.navigationBar.prefersLargeTitles = true
        XCTAssertEqual(TabReselect.largeTitleGrowth(detail), 0)
    }

    func testNothingLoadedDoesNothing() {
        XCTAssertEqual(TabReselect.handle(UIViewController(), animated: false), .none)
    }
}
