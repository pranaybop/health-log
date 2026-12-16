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
    var canStepPrevious: Bool = false
    var canStepNext: Bool = false
    var stepPrevious: (() -> Void)? = nil
    var stepNext: (() -> Void)? = nil

    struct StatusBadge: Equatable {
        let text: String
        let isError: Bool
    }

    private var dateLabel: some View {
        HStack(spacing: 4) {
            if dayLabel != dateText {
                Text(dateText).font(.subheadline.weight(.semibold)).foregroundStyle(LogColor.ink2)
                    .fixedSize(horizontal: true, vertical: false)
            }
            Image(systemName: "chevron.down").font(.caption.bold()).foregroundStyle(LogColor.ink2)
        }
    }

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Button(action: openMonth) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        Text(dayLabel).font(.title2.bold()).foregroundStyle(LogColor.ink)
                        dateLabel
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(dayLabel).font(.caption.weight(.medium)).foregroundStyle(LogColor.ink2)
                        dateLabel
                    }
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(dayLabel), \(dateText). Jump to a day")

            #if os(macOS)
            if let stepPrevious, let stepNext {
                HStack(spacing: 4) {
                    Button(action: stepPrevious) {
                        Image(systemName: "chevron.left")
                            .font(.subheadline.weight(.semibold))
                            .frame(width: 28, height: 28)
                            .background(LogColor.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(LogColor.cardBorder.opacity(0.65), lineWidth: 0.75))
                    }
                    .buttonStyle(.plain)
                    .disabled(!canStepPrevious)
                    .opacity(canStepPrevious ? 1 : 0.4)
                    .help("Previous day")
                    .accessibilityLabel("Previous day")

                    Button(action: stepNext) {
                        Image(systemName: "chevron.right")
                            .font(.subheadline.weight(.semibold))
                            .frame(width: 28, height: 28)
                            .background(LogColor.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(LogColor.cardBorder.opacity(0.65), lineWidth: 0.75))
                    }
                    .buttonStyle(.plain)
                    .disabled(!canStepNext)
                    .opacity(canStepNext ? 1 : 0.4)
                    .help("Next day")
                    .accessibilityLabel("Next day")
                }
            }
            #endif

            Spacer(minLength: 8)

            if !isToday {
                Button(action: jumpToday) {
                    Text("Today")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(LogColor.link)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(LogColor.accentSoft, in: Capsule())
                        .contentShape(Capsule())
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
                .overlay(Capsule().strokeBorder(LogColor.cardBorder.opacity(0.65), lineWidth: 0.75))
                .accessibilityElement(children: .combine)
            }

            #if os(iOS)
            Button(action: openAccount) {
                AccountAvatarBadge(displayName: displayName)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Account")
            #endif
        }
        #if os(macOS)
        .padding(.horizontal, 24)
        .padding(.top, 14)
        .padding(.bottom, 10)
        #else
        .padding(.horizontal, LogMetric.gutter)
        .padding(.top, 6)
        .padding(.bottom, 10)
        #endif
        .background(LogColor.bg)
        .animation(.snappy(duration: 0.25), value: dayLabel + dateText)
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
