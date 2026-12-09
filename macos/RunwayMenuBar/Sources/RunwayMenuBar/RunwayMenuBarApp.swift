import Foundation
import RunwaySnapshotCore
import SwiftUI

final class SnapshotStore: ObservableObject {
    @Published private(set) var state: SnapshotState
    let snapshotPath: String
    private var timer: Timer?

    init(snapshotPath: String = SnapshotLoader.defaultSnapshotPath()) {
        self.snapshotPath = snapshotPath
        self.state = SnapshotLoader.load(from: snapshotPath)
        self.timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            self?.refresh()
        }
    }

    func refresh() {
        state = SnapshotLoader.load(from: snapshotPath)
    }
}

@main
struct RunwayMenuBarApp: App {
    @StateObject private var store = SnapshotStore()

    var body: some Scene {
        MenuBarExtra {
            SnapshotPopoverView(store: store)
        } label: {
            Label(store.state.menuBarTitle, systemImage: store.state.symbolName)
                .labelStyle(.titleAndIcon)
                .accessibilityLabel(store.state.accessibilitySummary)
        }
        .menuBarExtraStyle(.window)
    }
}

struct SnapshotPopoverView: View {
    @ObservedObject var store: SnapshotStore

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(store.state.badgeText, systemImage: store.state.symbolName)
                    .font(.headline)
                    .foregroundStyle(statusColor)
                Spacer()
                Button("Refresh") {
                    store.refresh()
                }
                .buttonStyle(.borderless)
            }

            Divider()

            switch store.state {
            case .ok(let snap), .warning(let snap), .stop(let snap):
                SnapshotMetricsView(snapshot: snap)
            case .stale(let snap, let expiredSeconds):
                Text("Snapshot expired \(max(1, expiredSeconds / 60))m ago. Check your scheduled runway snapshot job.")
                    .font(.caption)
                    .foregroundStyle(.orange)
                SnapshotMetricsView(snapshot: snap)
            case .missing(let path):
                Text("No snapshot file found at:")
                    .font(.caption)
                Text(path)
                    .font(.caption2.monospaced())
                    .textSelection(.enabled)
                Text("Run `runway snapshot --out \"\(path)\" ...` to populate local usage.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            case .invalid(let path, let reason):
                Text("Invalid snapshot at \(path):")
                    .font(.caption)
                Text(reason)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.red)
            }

            Divider()

            HStack {
                Text("Local file only • No credentials")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Quit") {
                    NSApplication.shared.terminate(nil)
                }
                .buttonStyle(.borderless)
            }
        }
        .padding(12)
        .frame(width: 310)
    }

    private var statusColor: Color {
        switch store.state {
        case .ok:
            return .green
        case .warning, .stale:
            return .orange
        case .stop, .invalid:
            return .red
        case .missing:
            return .secondary
        }
    }
}

struct SnapshotMetricsView: View {
    let snapshot: UsageSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            MetricRow(label: "Source", value: "\(snapshot.source) (\(snapshot.unit))")
            MetricRow(label: "Used / Budget", value: "\(formatNum(snapshot.used)) / \(formatNum(snapshot.budget)) \(snapshot.unit)")
            MetricRow(label: "Remaining", value: "\(formatNum(snapshot.remaining)) \(snapshot.unit)")
            MetricRow(label: "Forecast", value: "\(formatNum(snapshot.forecastPercent))% (\(formatNum(snapshot.forecast)) \(snapshot.unit))")
            MetricRow(
                label: "Exhaustion",
                value: snapshot.exhaustionDate.isEmpty ? "Within budget" : snapshot.exhaustionDate
            )
            MetricRow(label: "Refreshed", value: snapshot.generatedAt)
            MetricRow(label: "Source updated", value: snapshot.sourceUpdatedAt)

            if let scopes = snapshot.scopes, !scopes.isEmpty {
                Divider()
                Text("Scopes")
                    .font(.caption.bold())
                ForEach(scopes.prefix(5)) { scope in
                    HStack {
                        Text(scope.id)
                            .font(.caption.monospaced())
                        Spacer()
                        Text("\(scope.statusLabel) \(Int(scope.forecastPercent.rounded()))%")
                            .font(.caption)
                    }
                }
            }
        }
    }

    private func formatNum(_ v: Double) -> String {
        String(format: "%.2f", v)
    }
}

struct MetricRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(.caption.monospacedDigit())
        }
    }
}
