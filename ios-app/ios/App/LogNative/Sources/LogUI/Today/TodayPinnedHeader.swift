import SwiftUI
import LogCore

/// Pinned compact top bar for Today: tappable date selector on the left ("Today / Dec 4 v")
/// and status / return-to-today / account monogram button on the right. Stays anchored while
/// the day canvases slide horizontally underneath.
struct TodayPinnedHeader: View {
    let dayLabel: String
    let dateText: String
    let isToday: Bool
    let statusBadge: StatusBadge?
    let displayName: String?
    let openMonth: () -> Void
    let jumpToday: () -> Void
    let openAccount: () -> Void

    struct StatusBadge: Equatable {
        let text: String
        let isError: Bool
    }

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Button(action: openMonth) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(dayLabel)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(LogColor.ink2)
                        .lineLimit(1)
                    HStack(spacing: 4) {
                        Text(dateText)
                            .font(.title3.weight(.bold))
                            .foregroundStyle(LogColor.ink)
                            .contentTransition(.numericText())
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(LogColor.ink2)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(dayLabel), \(dateText). Jump to a day")

            Spacer(minLength: 8)

            if !isToday {
                Button(action: jumpToday) {
                    Text("Today")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(LogColor.link)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(LogColor.accentSoft, in: Capsule())
                }
                .buttonStyle(.plain)
                .transition(.scale(scale: 0.9).combined(with: .opacity))
                .accessibilityLabel("Back to today")
            } else if let statusBadge {
                HStack(spacing: 5) {
                    Circle()
                        .fill(statusBadge.isError ? LogColor.crit : LogColor.accent)
                        .frame(width: 6, height: 6)
                    Text(statusBadge.text)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(statusBadge.isError ? LogColor.critInk : LogColor.ink2)
                        .lineLimit(1)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(LogColor.surface, in: Capsule())
                .accessibilityElement(children: .combine)
            }

            Button(action: openAccount) {
                avatarView
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Account")
        }
        .padding(.horizontal, LogMetric.gutter)
        .padding(.top, 6)
        .padding(.bottom, 10)
        .background(LogColor.bg)
        .animation(.snappy(duration: 0.25), value: dayLabel + dateText)
    }

    @ViewBuilder private var avatarView: some View {
        let letters = Self.initials(for: displayName)
        ZStack {
            Circle()
                .fill(LogColor.surface)
                .overlay(Circle().strokeBorder(LogColor.hairline.opacity(0.6), lineWidth: 0.75))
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
    }

    /// Two-letter monogram from displayName ("Pranay Boppana" -> "PB", "Pranay" -> "P"), or nil when blank.
    static func initials(for name: String?) -> String? {
        let parts = (name ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0.isWhitespace })
        guard let first = parts.first?.first else { return nil }
        if parts.count >= 2, let last = parts.last?.first {
            return "\(first)\(last)".uppercased()
        }
        return String(first).uppercased()
    }
}
