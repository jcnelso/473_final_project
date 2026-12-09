import SwiftUI

/// The signed-in app: Record Workout, History, and Live View tabs. The
/// Bluetooth connections and the recorder live here, so they keep running
/// whichever tab is showing.
struct ContentView: View {
    @StateObject private var ble = BLEManager()
    @StateObject private var recorder = WorkoutRecorder()
    @StateObject private var store: WorkoutStore

    init(user: AccountUser) {
        _store = StateObject(wrappedValue: WorkoutStore(userId: user.id))
    }

    var body: some View {
        TabView {
            RecordView(ble: ble, recorder: recorder, store: store)
                .tabItem { Label("Record Workout", systemImage: "figure.run") }
            HistoryView(store: store, canSignOut: !recorder.isActive)
                .tabItem { Label("History", systemImage: "list.bullet") }
            LiveView(ble: ble, canSignOut: !recorder.isActive)
                .tabItem { Label("Live View", systemImage: "waveform.path.ecg") }
        }
        .tint(.indigo)
        .onAppear { recorder.attach(ble) }
    }
}

/// Signing out mid-run would lose the run, so it's disabled while recording.
struct SignOutButton: View {
    let enabled: Bool
    @EnvironmentObject private var auth: AuthStore

    var body: some View {
        Button("Sign Out") {
            auth.signOut()
        }
        .disabled(!enabled)
    }
}

/// Both shoes' live readings on one page, left and right side by side.
private struct LiveView: View {
    let ble: BLEManager
    let canSignOut: Bool

    var body: some View {
        NavigationStack {
            LivePage(ble: ble, left: ble.connection(for: .left), right: ble.connection(for: .right))
                .navigationTitle("Live View")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        SignOutButton(enabled: canSignOut)
                    }
                }
        }
    }
}

private struct LivePage: View {
    let ble: BLEManager
    @ObservedObject var left: ShoeConnection
    @ObservedObject var right: ShoeConnection

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                Card(title: "Shoes") {
                    ShoeConnectionRow(ble: ble, connection: left)
                    Divider()
                    ShoeConnectionRow(ble: ble, connection: right)
                }

                // Shown once either shoe has sent data; the other shoe's
                // side reads "--" until it does too.
                if left.latestPacket != nil || right.latestPacket != nil {
                    PressureMapCard(leftForces: left.latestPacket?.fsrReadings, rightForces: right.latestPacket?.fsrReadings)
                    StrideSensorCard(left: left.latestPacket, right: right.latestPacket)
                    GaitCard(left: left, right: right)
                }
            }
            .padding(20)
        }
        .background(Color(uiColor: .systemGroupedBackground))
    }
}

private struct ShoeConnectionRow: View {
    let ble: BLEManager
    @ObservedObject var connection: ShoeConnection

    private var statusText: String {
        guard connection.packetCount > 0 else { return connection.status.rawValue }
        return "\(connection.status.rawValue) · \(Int(connection.packetsPerSecond.rounded())) Hz · \(connection.packetCount) packets"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(connection.shoe.advertisedName)
                            .font(.subheadline.weight(.semibold))
                        if let level = connection.latestPacket?.batteryLevel {
                            BatteryIcon(level: level)
                        }
                    }
                    Text(statusText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }

                Spacer()

                Button(connection.wantsConnection ? "Disconnect" : "Connect") {
                    if connection.wantsConnection {
                        ble.disconnect(connection.shoe)
                    } else {
                        ble.connect(connection.shoe)
                    }
                }
                .buttonStyle(.bordered)
            }

            if connection.badPacketCount > 0 {
                Text("Bad packets: \(connection.badPacketCount) (last \(connection.lastBadPacketLength ?? 0) bytes)")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            if let errorMessage = connection.errorMessage {
                Text(errorMessage)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// The board reports battery in quarters, so the icon shows exactly that.
private struct BatteryIcon: View {
    /// 1–4 quarters, as the board sends it.
    let level: UInt8

    var body: some View {
        Image(systemName: "battery.\(Int(level) * 25)")
            .font(.subheadline)
            .foregroundStyle(level <= 1 ? Color.red : Color.secondary)
            .accessibilityLabel("Battery \(description)")
    }

    private var description: String {
        switch level {
        case 4: return "full"
        case 3: return "three quarters full"
        case 2: return "half full"
        default: return "a quarter full"
        }
    }
}

/// The IMU's per-stride values as the board sends them. This tab is for
/// checking the hardware; the workout summary reports these only as
/// patterns and changes from baseline.
private struct StrideSensorCard: View {
    let left: SensorPacket?
    let right: SensorPacket?

    var body: some View {
        Card(title: "Stride & foot motion") {
            ComparisonTable(rows: [
                row("Stride length") { "\($0.strideLengthCm) cm" },
                row("Total distance") { String(format: "%.1f m", Double($0.totalDistanceDm) / 10) },
                row("Mounting tilt") { String(format: "%.1f°", $0.mountingTiltDeg) },
                row("Impact peak") { String(format: "%.2f g", $0.impactPeakG) },
                row("Swing speed") { "\($0.swingSpeedDps) °/s" },
                row("Strike angle") { String(format: "%.1f°", $0.strikeAngleDeg) },
            ])
        }
    }

    private func row(_ label: String, _ format: (SensorPacket) -> String) -> ComparisonRow {
        ComparisonRow(label: label, left: left.map(format) ?? "--", right: right.map(format) ?? "--")
    }
}

private struct GaitCard: View {
    @ObservedObject var left: ShoeConnection
    @ObservedObject var right: ShoeConnection

    var body: some View {
        Card(title: "Gait") {
            ComparisonTable(rows: [
                row("Steps", combined: sum(\.stepCount).map { "\($0)" }) {
                    $0.latestPacket.map { "\($0.stepCount)" }
                },
                row("Avg. contact", combined: "") {
                    $0.averageContactMs.map { "\(Int($0.rounded())) ms" }
                },
                // Each board counts its own foot's steps, so a runner's
                // cadence is the two feet added together.
                row("Cadence", combined: sum(\.cadenceSpm).map { "\($0) spm" }) {
                    $0.latestPacket.map { "\($0.cadenceSpm) spm" }
                },
            ])
        }
    }

    /// Left + right; nil until both shoes have sent data.
    private func sum(_ field: KeyPath<SensorPacket, UInt32>) -> UInt32? {
        guard let l = left.latestPacket, let r = right.latestPacket else { return nil }
        return l[keyPath: field] + r[keyPath: field]
    }

    private func row(_ label: String, combined: String?, _ format: (ShoeConnection) -> String?) -> ComparisonRow {
        ComparisonRow(label: label, left: format(left) ?? "--", right: format(right) ?? "--", combined: combined ?? "--")
    }
}

struct ComparisonRow {
    let label: String
    let left: String
    let right: String
    /// Value for a "Both" column; the column is shown when any row has one.
    var combined: String? = nil
}

/// Rows of label, left value, right value, under a Left / Right header.
struct ComparisonTable: View {
    let rows: [ComparisonRow]

    private var showsCombined: Bool { rows.contains { $0.combined != nil } }

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
            GridRow {
                Text("")
                Text("Left").gridColumnAlignment(.trailing)
                Text("Right").gridColumnAlignment(.trailing)
                if showsCombined {
                    Text("Both").gridColumnAlignment(.trailing)
                }
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)

            ForEach(rows.indices, id: \.self) { index in
                GridRow {
                    Text(rows[index].label)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(rows[index].left)
                    Text(rows[index].right)
                    if showsCombined {
                        Text(rows[index].combined ?? "")
                            .fontWeight(.semibold)
                    }
                }
                .font(.subheadline)
                .monospacedDigit()
                .lineLimit(1)
            }
        }
    }
}

struct Reading: View {
    let label: String
    let value: String

    var body: some View {
        HStack {
            Text(label)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .monospacedDigit()
        }
        .font(.subheadline)
    }
}

struct Card<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.headline)
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
    }
}

#Preview {
    ContentView(user: AccountUser(id: 0, email: "preview@example.com", displayName: "Preview", createdAt: .now, updatedAt: .now))
        .environmentObject(AuthStore())
}
