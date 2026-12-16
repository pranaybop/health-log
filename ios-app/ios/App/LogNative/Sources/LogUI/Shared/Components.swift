import SwiftUI
import LogCore

public struct LogCard<Content: View, Accessory: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    let title: String?
    let accessory: Accessory
    let content: Content

    public init(_ title: String? = nil, @ViewBuilder accessory: () -> Accessory, @ViewBuilder content: () -> Content) {
        self.title = title
        self.accessory = accessory()
        self.content = content()
    }

    public var body: some View {
        #if os(macOS)
        VStack(alignment: .leading, spacing: 10) {
            if title != nil || !(accessory is EmptyView) {
                HStack(alignment: .firstTextBaseline) {
                    if let title { Text(title).font(.logCardTitle).foregroundStyle(LogColor.ink).accessibilityAddTraits(.isHeader) }
                    Spacer(minLength: 8)
                    accessory
                }
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(LogMetric.cardPad)
        .background(LogColor.surface, in: RoundedRectangle(cornerRadius: LogMetric.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: LogMetric.cardRadius, style: .continuous)
                .strokeBorder(LogColor.cardBorder.opacity(colorScheme == .dark ? 0.85 : 0.75), lineWidth: 1)
        )
        .shadow(
            color: Color.black.opacity(colorScheme == .dark ? 0.22 : 0.045),
            radius: colorScheme == .dark ? 8 : 6,
            x: 0,
            y: 2
        )
        #else
        VStack(alignment: .leading, spacing: 12) {
            if title != nil || !(accessory is EmptyView) {
                HStack(alignment: .firstTextBaseline) {
                    if let title { Text(title).font(.logCardTitle).foregroundStyle(LogColor.ink).accessibilityAddTraits(.isHeader) }
                    Spacer(minLength: 8)
                    accessory
                }
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(LogMetric.cardPad)
        .background(LogColor.surface, in: RoundedRectangle(cornerRadius: LogMetric.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: LogMetric.cardRadius, style: .continuous)
                .strokeBorder(LogColor.cardBorder.opacity(0.65), lineWidth: 0.75)
        )
        #endif
    }
}

extension LogCard where Accessory == EmptyView {
    public init(_ title: String? = nil, @ViewBuilder content: () -> Content) {
        self.init(title, accessory: { EmptyView() }, content: content)
    }
}

/// A small caption under a card's content.
public struct Caption: View {
    let text: String
    var color: Color = LogColor.ink2
    public init(_ text: String, color: Color = LogColor.ink2) {
        self.text = text
        self.color = color
    }
    public var body: some View {
        Text(text).font(.footnote).foregroundStyle(color).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Shared status pill tones across Today, Meds, Trends, and Labs.
public enum LogBadgeTone: Sendable {
    case good, watch, steady, crit, quiet

    public var ink: Color {
        switch self {
        case .good: return LogColor.goodInk
        case .watch: return LogColor.warnInk
        case .steady: return LogColor.link
        case .crit: return LogColor.critInk
        case .quiet: return LogColor.ink2
        }
    }

    public var soft: Color {
        switch self {
        case .good: return LogColor.goodSoft
        case .watch: return LogColor.warnSoft
        case .steady: return LogColor.accentSoft
        case .crit: return LogColor.critSoft
        case .quiet: return LogColor.surface2
        }
    }
}

/// Unified capsule status badge.
public struct LogBadge: View {
    public var text: String
    public var tone: LogBadgeTone
    public init(_ text: String, tone: LogBadgeTone) {
        self.text = text
        self.tone = tone
    }
    public init(_ text: String, _ tone: LogBadgeTone) {
        self.text = text
        self.tone = tone
    }
    public var body: some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(tone.ink)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(tone.soft, in: Capsule())
    }
    public static func ink(_ tone: LogBadgeTone) -> Color { tone.ink }
    public static func soft(_ tone: LogBadgeTone) -> Color { tone.soft }
}

/// Thin 1 pt divider in the app hairline color.
public struct LogHairline: View {
    public init() {}
    public var body: some View { Rectangle().fill(LogColor.hairline).frame(height: 1) }
}

/// Key/value rows separated by hairlines.
public struct PropList: View {
    public var rows: [(String, String)]
    public init(rows: [(String, String)]) { self.rows = rows }
    public var body: some View {
        VStack(spacing: 0) {
            ForEach(0..<rows.count, id: \.self) { i in
                if i > 0 { LogHairline() }
                PropRow(rows[i].0, rows[i].1)
            }
        }
    }
}

public struct PropRow: View {
    let label: String
    let value: String
    @Environment(\.dynamicTypeSize) private var typeSize
    public init(_ label: String, _ value: String) { self.label = label; self.value = value }
    public var body: some View {
        // At accessibility text sizes the label sits above the value, so neither wraps word by word.
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 2) {
                Text(label).foregroundStyle(LogColor.ink2)
                Text(value).foregroundStyle(LogColor.ink)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .font(.subheadline)
            .padding(.vertical, 8)
            .accessibilityElement(children: .combine)
        } else {
            row
        }
    }

    private var row: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label).foregroundStyle(LogColor.ink2)
            Spacer(minLength: 8)
            Text(value).foregroundStyle(LogColor.ink).multilineTextAlignment(.trailing)
        }
        .font(.subheadline)
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }
}

/// An empty state inside a card: what's missing and what fills it.
public struct EmptyNote: View {
    let text: String
    public init(_ text: String) { self.text = text }
    public var body: some View {
        Text(text).font(.subheadline).foregroundStyle(LogColor.ink2).fixedSize(horizontal: false, vertical: true)
    }
}

/// The frame every native tab uses: large title, scrolling cards on the grouped background,
/// pull to refresh (which also syncs Apple Health), and an Account button.
public struct ScreenScaffold<Content: View>: View {
    @Environment(LogStore.self) private var store
    @State private var showAccount = false
    let title: String
    let subtitle: String?
    let content: Content

    public init(_ title: String, subtitle: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self.content = content()
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: LogMetric.stack) {
                #if os(macOS)
                // On macOS the title and sync status live natively in the window titlebar/subtitle
                // instead of repeating a large iOS header inside the scroll canvas.
                #else
                if subtitle != nil || statusLine != nil {
                    VStack(alignment: .leading, spacing: 2) {
                        if let subtitle {
                            Text(subtitle).font(.subheadline).foregroundStyle(LogColor.ink2)
                        }
                        if let line = statusLine {
                            Text(line).font(.subheadline).foregroundStyle(store.refreshFailed ? LogColor.critInk : LogColor.ink2)
                        }
                    }
                    .padding(.horizontal, 4)
                }
                #endif
                RejectedSavesNotice()
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            #if os(macOS)
            .padding(.horizontal, 24)
            .padding(.top, 16)
            .padding(.bottom, 28)
            #else
            .padding(.horizontal, LogMetric.gutter)
            .padding(.bottom, 24)
            #endif
        }
        .scrollDismissesKeyboard(.interactively)
        .background(LogColor.bg.ignoresSafeArea())
        .navigationTitle(title)
        #if os(macOS)
        .navigationSubtitle(macNavigationSubtitle)
        #endif
        #if os(iOS)
        .navigationBarTitleDisplayMode(.large)
        .refreshable { await store.refresh(syncHealth: true) }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showAccount = true } label: {
                    ZStack {
                        if let letters = TodayPinnedHeader.initials(for: store.dashboard?.profile?.displayName) {
                            Text(letters)
                                .font(.system(size: 13, weight: .bold, design: .rounded))
                                .foregroundStyle(LogColor.link)
                        } else {
                            Image(systemName: "person.fill")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(LogColor.link)
                        }
                    }
                    .frame(width: 24, height: 24)
                }
                .accessibilityLabel("Account")
            }
        }
        .sheet(isPresented: $showAccount) { AccountSheet().environment(store) }
        #endif
    }

    #if os(macOS)
    private var macNavigationSubtitle: String {
        [subtitle, statusLine].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }
    #endif

    private var statusLine: String? {
        guard let line = baseStatus else { return nil }
        let n = store.pendingCount
        return n > 0 ? "\(line) \(n == 1 ? "1 log is" : "\(n) logs are") waiting for a connection." : line
    }

    private var baseStatus: String? {
        guard let t = store.dataTime else { return nil }
        if store.refreshFailed { return "Couldn’t refresh. Showing data from \(LogTime.time(t))." }
        if store.fromCache && store.isRefreshing { return "Saved data from \(LogTime.time(t)), refreshing…" }
        if store.isRefreshing { return "Refreshing…" }
        return "Updated \(LogTime.time(t))"
    }
}

/// Offline saves the log turned down when they were finally sent. Stays until dismissed, so a
/// save never disappears without a word.
struct RejectedSavesNotice: View {
    @Environment(LogStore.self) private var store

    var body: some View {
        let items = store.rejectedSaves
        if !items.isEmpty {
            LogCard {
                Text(Self.message(items))
                    .font(.subheadline).foregroundStyle(LogColor.ink).fixedSize(horizontal: false, vertical: true)
                Button("Dismiss") { store.dismissRejectedSaves() }
                    .buttonStyle(.bordered)
                    .tint(LogColor.ink2)
                    .font(.subheadline.weight(.semibold))
            }
            .accessibilityIdentifier("rejectedSaves")
        }
    }

    /// "A weigh-in saved offline (Dec 9) wasn't accepted…"
    static func message(_ items: [LogStore.RejectedSave]) -> String {
        func name(_ item: LogStore.RejectedSave) -> String {
            item.loggedAt.map { "\(item.label) (\(LogTime.shortDate($0)))" } ?? item.label
        }
        guard items.count > 1 else {
            let one = items.first.map(name) ?? "entry"
            let article = one.first.map { "aeiou".contains($0) } == true ? "An" : "A"
            let next = items.first.flatMap(reason) ?? "Log it again if you still need it."
            return "\(article) \(one) saved offline wasn’t accepted by your log, so it isn’t there. \(next)"
        }
        let shown = items.prefix(3).map(name).joined(separator: ", ")
        let more = items.count > 3 ? " and \(items.count - 3) more" : ""
        return "\(items.count) entries saved offline weren’t accepted by your log, so they aren’t there: \(shown)\(more). Log them again if you still need them."
    }

    /// Why the log turned a save down, in plain words. Nil when it gave no specific reason.
    static func reason(_ item: LogStore.RejectedSave) -> String? {
        guard !item.reason.isEmpty, item.reason != "rejected" else { return nil }
        let text = SaveText.failure(code: item.reason, action: item.action)
        return text == SaveText.failure(code: "write_failed") ? nil : text
    }
}

/// Shared monogram / person avatar badge used in top bars across all tabs.
struct AccountAvatarBadge: View {
    let displayName: String?

    var body: some View {
        let letters = TodayPinnedHeader.initials(for: displayName)
        ZStack {
            Circle()
                .fill(LogColor.surface)
                .overlay(Circle().strokeBorder(LogColor.cardBorder.opacity(0.75), lineWidth: 0.75))
            if let letters {
                Text(letters)
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .foregroundStyle(LogColor.link)
            } else {
                Image(systemName: "person.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(LogColor.link)
            }
        }
        .frame(width: 34, height: 34)
        .contentShape(Circle())
    }
}
