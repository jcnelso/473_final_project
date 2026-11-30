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

/// Raw readings from one shoe at a time.
private struct LiveView: View {
    // Both shoes' connections live in the manager, so switching pages only
    // changes which one is shown.
    let ble: BLEManager
    let canSignOut: Bool
    @State private var selectedShoe = Shoe.left

    var body: some View {
        NavigationStack {
            ShoePage(ble: ble, connection: ble.connection(for: selectedShoe))
                .safeAreaInset(edge: .top, spacing: 0) {
                    Picker("Shoe", selection: $selectedShoe) {
                        ForEach(Shoe.allCases) { shoe in
                            Text(shoe.rawValue).tag(shoe)
                        }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 8)
                    .background(.bar)
                }
                .navigationTitle("\(selectedShoe.rawValue) Shoe")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        SignOutButton(enabled: canSignOut)
                    }
                }
        }
    }
}

private struct ShoePage: View {
    let ble: BLEManager
    @ObservedObject var connection: ShoeConnection

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                ConnectionCard(ble: ble, connection: connection)

                if let packet = connection.latestPacket {
                    ForceCard(readings: packet.fsrReadings)
                    StrideSensorCard(packet: packet)
                    GaitCard(packet: packet, averageContactMs: connection.averageContactMs)
                }
            }
            .padding(20)
        }
        .background(Color(uiColor: .systemGroupedBackground))
    }
}

private struct ConnectionCard: View {
    let ble: BLEManager
    @ObservedObject var connection: ShoeConnection

    var body: some View {
        Card(title: connection.shoe.advertisedName) {
            HStack {
                Text(connection.status.rawValue)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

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

            if connection.packetCount > 0 {
                Reading(label: "Packets", value: "\(connection.packetCount)")
                Reading(label: "Rate", value: "\(Int(connection.packetsPerSecond.rounded())) Hz")
            }

            if connection.badPacketCount > 0 {
                Reading(
                    label: "Bad packets",
                    value: "\(connection.badPacketCount) (last \(connection.lastBadPacketLength ?? 0) bytes)"
                )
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

private struct ForceCard: View {
    let readings: [Double?]

    var body: some View {
        Card(title: "Force sensors (N)") {
            ForEach(readings.indices, id: \.self) { index in
                Reading(
                    label: "FSR \(index)",
                    value: readings[index].map { String(format: "%.1f N", $0) } ?? "ADC failed"
                )
            }
        }
    }
}

/// The IMU's per-stride values as the board sends them. This tab is for
/// checking the hardware; the workout summary reports these only as
/// patterns and changes from baseline.
private struct StrideSensorCard: View {
    let packet: SensorPacket

    var body: some View {
        Card(title: "IMU (raw)") {
            Reading(label: "Stride length", value: "\(packet.strideLengthCm) cm")
            Reading(label: "Total distance", value: String(format: "%.1f m", Double(packet.totalDistanceDm) / 10))
            Reading(label: "Mounting tilt", value: String(format: "%.1f°", packet.mountingTiltDeg))
            Reading(label: "Impact peak", value: String(format: "%.2f g", packet.impactPeakG))
            Reading(label: "Swing speed", value: "\(packet.swingSpeedDps) °/s")
            Reading(label: "Strike angle", value: String(format: "%.1f°", packet.strikeAngleDeg))
        }
    }
}

private struct GaitCard: View {
    let packet: SensorPacket
    let averageContactMs: Double?

    var body: some View {
        Card(title: "Gait") {
            Reading(label: "Steps", value: "\(packet.stepCount)")
            Reading(
                label: "Average contact time",
                value: averageContactMs.map { "\(Int($0.rounded())) ms" } ?? "--"
            )
            Reading(label: "Cadence (this foot)", value: "\(packet.cadenceSpm) spm")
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
