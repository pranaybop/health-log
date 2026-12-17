import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import LogCore

// Building blocks for the Log tab's forms and the shared check-in form. Internal, prefixed "ML".

struct MLMessage: Equatable {
    var ok: Bool
    var text: String
}

/// A save, plus the raw log-write body (so a weigh-in can offer a photo for that row).
struct MLWriteOutcome {
    var message: MLMessage
    var body: [String: Any]
}

@MainActor
enum MLWrite {
    static func send(_ store: LogStore, _ action: String, _ payload: [String: Any], success: String) async -> MLMessage {
        await sendDetailed(store, action, payload, success: success).message
    }

    static func sendDetailed(_ store: LogStore, _ action: String, _ payload: [String: Any], success: String) async -> MLWriteOutcome {
        let outcome: MLWriteOutcome
        do {
            let r = action == "dose_log"
                ? try await store.recordDose(payload, now: TodayDebug.now ?? Date())
                : try await store.write(action, payload)
            if r.isEmpty {
                outcome = MLWriteOutcome(message: MLMessage(ok: false, text: SaveText.failure(code: "write_failed")), body: r)
            } else if let ok = r["ok"] as? Bool, ok == false {
                let text = SaveText.failure(code: (r["error"] as? String) ?? "write_failed", field: r["field"] as? String, action: action)
                outcome = MLWriteOutcome(message: MLMessage(ok: false, text: text), body: r)
            } else {
                outcome = MLWriteOutcome(message: MLMessage(ok: true, text: successText(success, action: action, result: r)), body: r)
            }
        } catch {
            outcome = MLWriteOutcome(message: MLMessage(ok: false, text: SaveText.failure(error, action: action)), body: [:])
        }
        let msg = outcome.message
        UIAccessibility.post(notification: .announcement, argument: msg.text)
        if msg.ok {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        } else {
            UINotificationFeedbackGenerator().notificationOccurred(.error)
        }
        return outcome
    }

    /// A queued save says it is still on this iPhone; a sent dose says what happened to the vial.
    static func successText(_ success: String, action: String, result r: [String: Any]) -> String {
        if r["queued"] as? Bool == true {
            return action == "dose_log" ? SaveText.queued + " Vial inventory is checked after it sends." : SaveText.queued
        }
        switch r["vial_inventory"] as? String {
        case "updated": return success + " Vial inventory updated."
        case "unassigned": return success + " Inventory unchanged. Check the available vials in Meds."
        default: return success
        }
    }
}

enum MLNum {
    static func text(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        guard !t.isEmpty, let v = Double(t), v.isFinite else { return "" }
        return t
    }
    static func double(_ s: String) -> Double? {
        let t = text(s)
        return t.isEmpty ? nil : Double(t)
    }
    // Both meal endpoints accept nil, but have different upper limits.
    static func validFiber(_ raw: String, max: Double) -> Bool {
        let input = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if input.isEmpty { return true }
        guard let value = double(input) else { return false }
        return (0...max).contains(value)
    }

    /// The whole-number part.
    static func int(_ s: String) -> Int? {
        guard let v = double(s), abs(v) < 1e15 else { return nil }
        return Int(v.rounded(.towardZero))
    }
    /// A stored value back into an input: 7 -> "7", 7.5 -> "7.5".
    static func plain(_ v: Double?) -> String {
        guard let v, v.isFinite else { return "" }
        if v.rounded() == v && abs(v) < 1e15 { return String(Int(v)) }
        return String(v)
    }
}

enum MLKeyboard {
    static func dismiss() {
        #if canImport(UIKit)
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        #elseif canImport(AppKit)
        NSApp.keyWindow?.makeFirstResponder(nil)
        #endif
    }
}

private struct MLKeyboardDoneKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// True inside a screen that already puts a Done button over the keyboard.
    var mlKeyboardDoneShown: Bool {
        get { self[MLKeyboardDoneKey.self] }
        set { self[MLKeyboardDoneKey.self] = newValue }
    }
}

/// Lightweight keyboard "Done" bar via safeAreaInset (avoids ToolbarItemGroup(placement: .keyboard)
/// layout deadlocks inside UITabBarController tabs on iOS 26).
struct MLKeyboardDoneOverlay: ViewModifier {
    @State private var keyboardVisible = false

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if keyboardVisible {
                    HStack {
                        Spacer()
                        Button("Done") { MLKeyboard.dismiss() }
                            .font(.body.weight(.semibold))
                            .foregroundStyle(LogColor.link)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.bar)
                    .overlay(alignment: .top) {
                        Rectangle().fill(LogColor.hairline).frame(height: 0.5)
                    }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                if !keyboardVisible { keyboardVisible = true }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                if keyboardVisible { keyboardVisible = false }
            }
    }
}

struct MLField<Content: View>: View {
    let label: String
    let content: Content
    init(_ label: String, @ViewBuilder content: () -> Content) {
        self.label = label
        self.content = content()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.subheadline).foregroundStyle(LogColor.ink2)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The filled input look.
struct MLInputStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(LogColor.surface2, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(LogColor.cardBorder.opacity(0.5), lineWidth: 0.75)
            )
    }
}

/// A text or number input with a label.
struct MLInput: View {
    let label: String
    @Binding var text: String
    var placeholder: String = ""
    var keyboard: UIKeyboardType = .default
    var maxLength: Int? = nil
    var big = false
    var identifier: String? = nil

    var body: some View {
        MLField(label) {
            TextField(placeholder, text: $text)
                .keyboardType(keyboard)
                .font(big ? .logNumber(28, weight: .semibold) : .body)
                .foregroundStyle(LogColor.ink)
                .autocorrectionDisabled(keyboard != .default)
                .submitLabel(.done)
                .modifier(MLInputStyle())
                .onChange(of: text) { _, new in
                    if let m = maxLength, new.count > m { text = String(new.prefix(m)) }
                }
                .accessibilityLabel(label)
                .modifier(MLIdentifier(id: identifier))
        }
    }
}

struct MLOption: Hashable {
    let value: String
    let label: String
}

/// Segmented for a few compounds; a menu once the list gets long.
struct MLCompoundPicker: View {
    let options: [MLOption]
    @Binding var selection: String

    var body: some View {
        if options.count <= 3 {
            Picker("Compound", selection: $selection) {
                ForEach(options, id: \.self) { o in Text(o.label).tag(o.value) }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
        } else {
            Picker("Compound", selection: $selection) {
                ForEach(options, id: \.self) { o in Text(o.label).tag(o.value) }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .tint(LogColor.link)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct MLChips: View {
    let options: [MLOption]
    @Binding var value: String
    var grid = false

    var body: some View {
        if grid {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                ForEach(options, id: \.self) { o in chip(o, radius: 12, fill: LogColor.surface2) }
            }
        } else {
            HStack(spacing: 2) {
                ForEach(options, id: \.self) { o in chip(o, radius: 9, fill: Color.clear) }
            }
            .padding(3)
            .background(LogColor.surface2, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    private func chip(_ o: MLOption, radius: CGFloat, fill: Color) -> some View {
        let on = value == o.value
        return Button {
            value = o.value
            UISelectionFeedbackGenerator().selectionChanged()
        } label: {
            Text(o.label)
                .font(.subheadline.weight(.semibold))
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.85)
                .foregroundStyle(on ? Color.white : LogColor.ink)
                .frame(maxWidth: .infinity, minHeight: 36)
                .padding(.horizontal, 4)
                .padding(.vertical, 2)
                .background(on ? LogColor.accent : fill, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

struct MLScale: View {
    let label: String
    @Binding var value: Int?
    var savedValue: Int? = nil
    var low = "Low"
    var high = "High"
    var expanded: Binding<String?>? = nil
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                : AnyLayout(HStackLayout(spacing: 8))
            layout {
                if let expanded {
                    Button {
                        expanded.wrappedValue = expanded.wrappedValue == label ? nil : label
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: expanded.wrappedValue == label ? "chevron.down" : "chevron.right")
                                .font(.caption.bold()).foregroundStyle(LogColor.link)
                            Text(label).font(.body.weight(.medium)).foregroundStyle(LogColor.ink)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(label)
                    .accessibilityValue(value.map { "\($0) of 10" } ?? "Not set")
                    .accessibilityHint(expanded.wrappedValue == label ? "Hide choices" : "Show choices")
                } else {
                    Text(label).font(.body.weight(.medium)).foregroundStyle(LogColor.ink)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if value != savedValue {
                    Button {
                        value = savedValue
                    } label: {
                        Text(savedValue == nil ? "Clear" : "Reset")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(LogColor.link)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(savedValue.map { "Reset \(label) to \($0)" } ?? "Clear \(label)")
                }
                Text(value.map { "\($0) of 10" } ?? "Not set")
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .foregroundStyle(value == nil ? LogColor.ink2 : LogColor.ink)
            }
            .frame(minHeight: 44)

            if expanded == nil || expanded?.wrappedValue == label {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8),
                                         count: typeSize.isAccessibilitySize ? 2 : 5), spacing: 8) {
                    ForEach(1...10, id: \.self) { n in
                        let on = value == n
                        Button {
                            value = n
                        } label: {
                            Text("\(n)")
                                .font(.body.weight(.semibold).monospacedDigit())
                                .foregroundStyle(on ? Color.white : LogColor.ink)
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .background(on ? LogColor.accent : LogColor.surface2, in: RoundedRectangle(cornerRadius: 8))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(label), \(n) of 10" + (n == 1 ? ", \(low)" : n == 10 ? ", \(high)" : ""))
                        .accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
                .sensoryFeedback(.selection, trigger: value)
                HStack(alignment: .firstTextBaseline) {
                    Text("1  \(low)")
                    Spacer()
                    Text("10  \(high)")
                }
                .font(.footnote)
                .foregroundStyle(LogColor.ink2)
                .accessibilityHidden(true)
            }
        }
    }
}

/// The save button: full width, disabled while saving.
struct MLSaveButton: View {
    let title: String
    let busy: Bool
    var identifier: String? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if busy { ProgressView().tint(.white) }
                Text(title).font(.headline)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
        .tint(LogColor.accent)
        .disabled(busy)
        .modifier(MLIdentifier(id: identifier))
    }
}

private struct MLIdentifier: ViewModifier {
    var id: String?
    func body(content: Content) -> some View {
        if let id {
            content.accessibilityIdentifier(id)
        } else {
            content
        }
    }
}

struct MLMessageView: View {
    let message: MLMessage?
    var body: some View {
        if let m = message {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: m.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.subheadline.weight(.semibold))
                    .accessibilityHidden(true)
                Text(m.text)
                    .font(.subheadline.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(m.ok ? LogColor.goodInk : LogColor.critInk)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(m.ok ? LogColor.goodSoft : LogColor.critSoft, in: RoundedRectangle(cornerRadius: LogMetric.innerRadius, style: .continuous))
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("form.message")
            .transition(.opacity)
        }
    }
}

struct MLFold<Content: View>: View {
    let title: String
    let hint: String?
    let icon: String?
    @Binding var open: Bool
    let content: () -> Content

    init(_ title: String, hint: String?, icon: String? = nil, open: Binding<Bool>, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.hint = hint
        self.icon = icon
        self._open = open
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Button {
                UISelectionFeedbackGenerator().selectionChanged()
                withAnimation(.snappy(duration: 0.25)) { open.toggle() }
            } label: {
                HStack(alignment: .center, spacing: 12) {
                    if let icon {
                        Image(systemName: icon)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(open ? Color.white : LogColor.link)
                            .frame(width: 34, height: 34)
                            .background(open ? LogColor.accent : LogColor.accentSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .accessibilityHidden(true)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.system(size: 18, weight: .semibold, design: .rounded)).foregroundStyle(LogColor.ink)
                        if let hint { Text(hint).font(.footnote).foregroundStyle(LogColor.ink2).multilineTextAlignment(.leading) }
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.down")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(LogColor.ink2)
                        .rotationEffect(.degrees(open ? 180 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(.isHeader)
            .accessibilityValue(open ? "Expanded" : "Collapsed")
            if open {
                content()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(LogMetric.cardPad)
        .background(LogColor.surface, in: RoundedRectangle(cornerRadius: LogMetric.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: LogMetric.cardRadius, style: .continuous)
                .strokeBorder(LogColor.cardBorder.opacity(0.65), lineWidth: 0.75)
        )
    }
}

/// Clears a success message after a few seconds (errors stay until the next save).
struct MLAutoClear: ViewModifier {
    @Binding var message: MLMessage?
    func body(content: Content) -> some View {
        content.task(id: message) {
            guard let m = message, m.ok, !TodayDebug.flag("-sampleMessages"), !TodayDebug.flag("-samplePhoto") else { return }
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            if message == m { withAnimation { message = nil } }
        }
    }
}
