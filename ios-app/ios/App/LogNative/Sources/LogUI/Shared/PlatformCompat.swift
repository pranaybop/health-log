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
            .frame(minWidth: 500, idealWidth: 540, minHeight: 580, idealHeight: 660)
    }
}

public struct MacMealSheet: View {
    public init() {}
    public var body: some View {
        MealSheet()
            .frame(minWidth: 480, idealWidth: 520, minHeight: 520, idealHeight: 600)
    }
}
#endif
