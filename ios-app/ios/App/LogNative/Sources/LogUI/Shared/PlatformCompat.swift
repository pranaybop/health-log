#if os(macOS)
import AppKit
import SwiftUI

// Lightweight macOS compatibility shims so shared SwiftUI screens in LogUI compile cleanly
// on macOS without scattering `#if os(iOS)` checks through every view file.

enum UIKeyboardType {
    case `default`, asciiCapable, numbersAndPunctuation, URL, numberPad, phonePad, namePhonePad, emailAddress, decimalPad
}

enum TextInputAutocapitalization {
    case never, words, sentences, characters
}

enum NavigationBarTitleDisplayModeShim {
    case automatic, inline, large
}

extension View {
    func keyboardType(_ type: UIKeyboardType) -> some View { self }
    func textInputAutocapitalization(_ autocapitalization: TextInputAutocapitalization?) -> some View { self }
    func navigationBarTitleDisplayMode(_ displayMode: NavigationBarTitleDisplayModeShim) -> some View { self }

    func fullScreenCover<Content: View>(
        isPresented: Binding<Bool>,
        onDismiss: (() -> Void)? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        sheet(isPresented: isPresented, onDismiss: onDismiss, content: content)
    }

    func fullScreenCover<Item: Identifiable, Content: View>(
        item: Binding<Item?>,
        onDismiss: (() -> Void)? = nil,
        @ViewBuilder content: @escaping (Item) -> Content
    ) -> some View {
        sheet(item: item, onDismiss: onDismiss, content: content)
    }
}

extension ToolbarItemPlacement {
    static var topBarLeading: ToolbarItemPlacement { .cancellationAction }
    static var topBarTrailing: ToolbarItemPlacement { .confirmationAction }
    static var navigationBarLeading: ToolbarItemPlacement { .cancellationAction }
    static var navigationBarTrailing: ToolbarItemPlacement { .confirmationAction }
}

struct UISelectionFeedbackGenerator {
    init() {}
    func prepare() {}
    func selectionChanged() {}
}

struct UIImpactFeedbackGenerator {
    enum FeedbackStyle { case light, medium, heavy, soft, rigid }
    init(style: FeedbackStyle = .medium) {}
    func prepare() {}
    func impactOccurred() {}
}

struct UINotificationFeedbackGenerator {
    enum FeedbackType { case success, warning, error }
    init() {}
    func prepare() {}
    func notificationOccurred(_ notificationType: FeedbackType) {}
}

enum UIAccessibility {
    enum Notification { case announcement }
    static func post(notification: Notification, argument: Any?) {
        guard let text = argument as? String, !text.isEmpty else { return }
        DispatchQueue.main.async {
            if let window = NSApp?.keyWindow {
                NSAccessibility.post(
                    element: window,
                    notification: .announcementRequested,
                    userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue]
                )
            }
        }
    }
}

enum UIResponder {
    static let keyboardWillShowNotification = Notification.Name("LogMacKeyboardWillShow")
    static let keyboardWillHideNotification = Notification.Name("LogMacKeyboardWillHide")
}

/// Public macOS sheet wrappers so LogMac can present Account and Meal logging from the toolbar
/// and menu bar shortcuts without modifying internal iOS screen declarations.
public struct MacAccountSheet: View {
    public init() {}
    public var body: some View {
        AccountSheet()
            .frame(minWidth: 520, idealWidth: 560, minHeight: 600, idealHeight: 680)
    }
}

public struct MacMealSheet: View {
    public init() {}
    public var body: some View {
        MealSheet()
            .frame(minWidth: 500, idealWidth: 540, minHeight: 540, idealHeight: 620)
    }
}

/// Responsive 2-column desktop layout that fills the full window width on macOS
/// and collapses smoothly to a single column below `breakpoint`.
struct MacAdaptiveTwoColumnLayout: Layout {
    var breakpoint: CGFloat = 840
    var columnSpacing: CGFloat = 18
    var stackSpacing: CGFloat = LogMetric.stack

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? breakpoint
        guard subviews.count == 2 else {
            let sizes = subviews.map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)) }
            let h = sizes.reduce(0) { $0 + $1.height } + stackSpacing * CGFloat(max(0, sizes.count - 1))
            return CGSize(width: width, height: h)
        }
        if width >= breakpoint {
            let colW = floor((width - columnSpacing) / 2)
            let rightW = width - columnSpacing - colW
            let s0 = subviews[0].sizeThatFits(ProposedViewSize(width: colW, height: nil))
            let s1 = subviews[1].sizeThatFits(ProposedViewSize(width: rightW, height: nil))
            return CGSize(width: width, height: max(s0.height, s1.height))
        } else {
            let colProposal = ProposedViewSize(width: width, height: nil)
            let s0 = subviews[0].sizeThatFits(colProposal)
            let s1 = subviews[1].sizeThatFits(colProposal)
            return CGSize(width: width, height: s0.height + stackSpacing + s1.height)
        }
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else {
            var y = bounds.minY
            for v in subviews {
                let s = v.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
                v.place(at: CGPoint(x: bounds.minX, y: y), anchor: .topLeading, proposal: ProposedViewSize(width: bounds.width, height: s.height))
                y += s.height + stackSpacing
            }
            return
        }
        if bounds.width >= breakpoint {
            let colW = floor((bounds.width - columnSpacing) / 2)
            let rightW = bounds.width - columnSpacing - colW
            let s0 = subviews[0].sizeThatFits(ProposedViewSize(width: colW, height: nil))
            let s1 = subviews[1].sizeThatFits(ProposedViewSize(width: rightW, height: nil))
            subviews[0].place(
                at: CGPoint(x: bounds.minX, y: bounds.minY),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: colW, height: s0.height)
            )
            subviews[1].place(
                at: CGPoint(x: bounds.minX + colW + columnSpacing, y: bounds.minY),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: rightW, height: s1.height)
            )
        } else {
            let colProposal = ProposedViewSize(width: bounds.width, height: nil)
            let s0 = subviews[0].sizeThatFits(colProposal)
            let s1 = subviews[1].sizeThatFits(colProposal)
            subviews[0].place(
                at: CGPoint(x: bounds.minX, y: bounds.minY),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: bounds.width, height: s0.height)
            )
            subviews[1].place(
                at: CGPoint(x: bounds.minX, y: bounds.minY + s0.height + stackSpacing),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: bounds.width, height: s1.height)
            )
        }
    }
}

/// Responsive 4-up row on wide macOS windows that drops cleanly to 2x2 when narrowed.
struct MacAdaptiveFourUpLayout: Layout {
    var fourUpBreakpoint: CGFloat = 720
    var spacing: CGFloat = 12

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? fourUpBreakpoint
        let cols = width >= fourUpBreakpoint ? 4 : 2
        let rows = Int(ceil(Double(subviews.count) / Double(cols)))
        let cellW = floor((width - spacing * CGFloat(cols - 1)) / CGFloat(cols))
        var totalH: CGFloat = 0
        for r in 0..<rows {
            var rowH: CGFloat = 0
            for c in 0..<cols {
                let idx = r * cols + c
                guard idx < subviews.count else { break }
                rowH = max(rowH, subviews[idx].sizeThatFits(ProposedViewSize(width: cellW, height: nil)).height)
            }
            totalH += rowH
            if r > 0 { totalH += spacing }
        }
        return CGSize(width: width, height: totalH)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let cols = bounds.width >= fourUpBreakpoint ? 4 : 2
        let rows = Int(ceil(Double(subviews.count) / Double(cols)))
        let cellW = floor((bounds.width - spacing * CGFloat(cols - 1)) / CGFloat(cols))
        var y = bounds.minY
        for r in 0..<rows {
            var rowH: CGFloat = 0
            for c in 0..<cols {
                let idx = r * cols + c
                guard idx < subviews.count else { break }
                rowH = max(rowH, subviews[idx].sizeThatFits(ProposedViewSize(width: cellW, height: nil)).height)
            }
            for c in 0..<cols {
                let idx = r * cols + c
                guard idx < subviews.count else { break }
                let x = bounds.minX + CGFloat(c) * (cellW + spacing)
                let w = (c == cols - 1) ? (bounds.maxX - x) : cellW
                subviews[idx].place(
                    at: CGPoint(x: x, y: y),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(width: w, height: rowH)
                )
            }
            y += rowH + spacing
        }
    }
}

struct MacTwoColumn<Leading: View, Trailing: View>: View {
    var breakpoint: CGFloat = 840
    @ViewBuilder var leading: () -> Leading
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        MacAdaptiveTwoColumnLayout(breakpoint: breakpoint) {
            VStack(alignment: .leading, spacing: LogMetric.stack) {
                leading()
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)

            VStack(alignment: .leading, spacing: LogMetric.stack) {
                trailing()
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

extension View {
    func macSheetSize(width: CGFloat = 520, height: CGFloat = 560) -> some View {
        frame(minWidth: width, idealWidth: width + 40, minHeight: height, idealHeight: height + 60)
    }

    func macHoverCard(accent: Color? = nil, cornerRadius: CGFloat = LogMetric.cardRadius) -> some View {
        modifier(MacHoverCardModifier(accent: accent, cornerRadius: cornerRadius))
    }
}

/// Interactive desktop card chrome with subtle elevation, border highlight on hover, and pointer cursor.
struct MacHoverCardModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @State private var hovered = false
    @State private var cursorPushed = false
    var accent: Color?
    var cornerRadius: CGFloat

    func body(content: Content) -> some View {
        let borderColor: Color = {
            if hovered {
                return (accent ?? LogColor.accent).opacity(colorScheme == .dark ? 0.55 : 0.45)
            }
            return LogColor.cardBorder.opacity(colorScheme == .dark ? 0.85 : 0.75)
        }()

        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(LogColor.surface)
                    .overlay(
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .fill((accent ?? LogColor.accent).opacity(hovered ? (colorScheme == .dark ? 0.06 : 0.03) : 0))
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: hovered ? 1.25 : 1)
            )
            .shadow(
                color: Color.black.opacity(hovered ? (colorScheme == .dark ? 0.30 : 0.08) : (colorScheme == .dark ? 0.20 : 0.04)),
                radius: hovered ? 10 : 6,
                x: 0,
                y: hovered ? 3 : 2
            )
            .animation(.easeOut(duration: 0.14), value: hovered)
            .onHover { isOver in
                hovered = isOver
                if isOver && !cursorPushed {
                    NSCursor.pointingHand.push()
                    cursorPushed = true
                } else if !isOver && cursorPushed {
                    NSCursor.pop()
                    cursorPushed = false
                }
            }
            .onDisappear {
                if cursorPushed {
                    NSCursor.pop()
                    cursorPushed = false
                }
            }
    }
}

/// Compact desktop pill button used in Today's header command bar instead of full-width mobile tiles.
struct MacQuickPillButton: View {
    @Environment(\.colorScheme) private var colorScheme
    @State private var hovered = false
    let title: String
    let icon: String
    var prominent: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(prominent ? Color.white : LogColor.ink)
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(prominent ? LogColor.accent : (hovered ? LogColor.surface2 : LogColor.surface))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(
                            prominent ? Color.clear : LogColor.cardBorder.opacity(hovered ? 1 : 0.8),
                            lineWidth: 1
                        )
                )
                .shadow(
                    color: Color.black.opacity(colorScheme == .dark ? 0.16 : 0.03),
                    radius: 3,
                    y: 1
                )
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .animation(.easeOut(duration: 0.12), value: hovered)
    }
}

/// Bridge so cross-tab taps inside LogUI (e.g. hero rings, Trends summary tiles) route cleanly
/// to the grouped macOS sidebar destination.
@MainActor
public enum MacWorkspaceRouter {
    public static var now: Date { TodayDebug.now ?? Date() }

    public static var onOpenTrendsSection: ((String, String?) -> Void)?
    public static var onOpenSleep: (() -> Void)?
    public static var onOpenMeds: (() -> Void)?
}

/// Public desktop Sleep & Recovery workspace view driven by the macOS sidebar.
public struct MacSleepWorkspaceScreen: View {
    public init() {}

    public var body: some View {
        ScreenScaffold("Sleep & Recovery") {
            SleepDetailContent()
        }
    }
}
#endif
