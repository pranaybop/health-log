import AppKit
import SwiftUI
import LogActivity
import LogCore
import LogUI

struct MacMenuBarLabel: View {
    @Environment(LogStore.self) private var store

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "heart.text.clipboard")
            if !store.isLocked, let d = store.dashboard {
                let snap = WidgetSnapshot.make(d)
                if let target = snap.calorieTarget {
                    let left = Int((target - (snap.calories ?? 0)).rounded())
                    Text("\(left) kcal")
                        .monospacedDigit()
                }
            }
        }
    }
}

struct MacMenuBarView: View {
    var shell: MacShellState
    @Environment(LogStore.self) private var store
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Log")
                    .font(.headline)
                Spacer()
                if store.isRefreshing {
                    ProgressView().controlSize(.small)
                }
            }

            if store.isLocked || store.needsOnboarding {
                Text("Open Log to sign in to your account.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else if let d = store.dashboard {
                let snap = WidgetSnapshot.make(d)
                snapshotCard(snap)
            } else {
                Text("Loading today's summary…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Divider()

            HStack(spacing: 8) {
                Button("Open Log") {
                    openMainWindow()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                if !store.isLocked && !store.needsOnboarding {
                    Button("Log Meal") {
                        openMainWindow()
                        shell.showMealSheet = true
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                Spacer()

                Button {
                    shell.refreshNow()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .help("Refresh")

                Button("Quit") {
                    NSApp.terminate(nil)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(width: 280)
    }

    @ViewBuilder
    private func snapshotCard(_ s: WidgetSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let target = s.calorieTarget, target > 0 {
                let eaten = s.calories ?? 0
                let remain = target - eaten
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Calories left")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(Fmt.num(remain)) kcal")
                            .font(.subheadline.weight(.bold))
                            .monospacedDigit()
                    }
                    ProgressView(value: min(1, max(0, eaten / target)))
                        .tint(LogColor.ringCalories)
                }
            }

            if let pTarget = s.proteinTarget, pTarget > 0 {
                let protein = s.protein ?? 0
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Protein")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(Fmt.num(protein)) / \(Fmt.num(pTarget)) g")
                            .font(.subheadline.weight(.semibold))
                            .monospacedDigit()
                    }
                    ProgressView(value: min(1, max(0, protein / pTarget)))
                        .tint(LogColor.macroProtein)
                }
            }

            HStack(spacing: 12) {
                if let trend = s.trend {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Weight")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text("\(Fmt.num(trend, 1)) lb")
                            .font(.subheadline.weight(.bold))
                            .monospacedDigit()
                    }
                }
                if let r = s.readiness {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Readiness")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text("\(Fmt.num(r, 1)) · \(s.readinessBand ?? "")")
                            .font(.subheadline.weight(.semibold))
                            .monospacedDigit()
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }

    private func openMainWindow() {
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }
}
