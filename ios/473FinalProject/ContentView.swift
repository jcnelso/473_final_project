import SwiftUI

struct ContentView: View {
    // Both shoes' connections live in the manager, so switching pages only
    // changes which one is shown.
    @StateObject private var ble = BLEManager()
    @State private var selectedShoe = Shoe.left
    @EnvironmentObject private var auth: AuthStore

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
                        Button("Sign Out") {
                            auth.signOut()
                        }
                    }
                }
        }
        .tint(.indigo)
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
                    ImuCard(readings: packet.imuReadings)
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

private struct ImuCard: View {
    let readings: [Int16]

    var body: some View {
        Card(title: "IMU (raw counts)") {
            ForEach(readings.indices, id: \.self) { index in
                Reading(label: "IMU \(index)", value: "\(readings[index])")
            }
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
            Reading(label: "Cadence", value: "\(packet.cadenceSpm) spm")
        }
    }
}

private struct Reading: View {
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

private struct Card<Content: View>: View {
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
    ContentView()
        .environmentObject(AuthStore())
}
