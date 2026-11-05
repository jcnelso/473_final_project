import SwiftUI

struct ContentView: View {
    @StateObject private var ble = BLEManager()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    ConnectionCard(ble: ble)

                    if let packet = ble.latestPacket {
                        ForceCard(readings: packet.fsrReadings)
                        ImuCard(readings: packet.imuReadings)
                        GaitCard(packet: packet, averageContactMs: ble.averageContactMs)
                    }
                }
                .padding(20)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("Home")
            .navigationBarTitleDisplayMode(.inline)
        }
        .tint(.indigo)
    }
}

private struct ConnectionCard: View {
    @ObservedObject var ble: BLEManager

    var body: some View {
        Card(title: "STMGoBlue") {
            HStack {
                Text(ble.status.rawValue)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                Spacer()

                Button(ble.wantsConnection ? "Disconnect" : "Connect") {
                    if ble.wantsConnection {
                        ble.disconnect()
                    } else {
                        ble.connect()
                    }
                }
                .buttonStyle(.bordered)
            }

            if ble.packetCount > 0 {
                Reading(label: "Packets", value: "\(ble.packetCount)")
                Reading(label: "Rate", value: "\(Int(ble.packetsPerSecond.rounded())) Hz")
            }

            if ble.badPacketCount > 0 {
                Reading(
                    label: "Bad packets",
                    value: "\(ble.badPacketCount) (last \(ble.lastBadPacketLength ?? 0) bytes)"
                )
            }

            if let errorMessage = ble.errorMessage {
                Text(errorMessage)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct ForceCard: View {
    let readings: [UInt16]

    var body: some View {
        Card(title: "Force sensors") {
            ForEach(readings.indices, id: \.self) { index in
                let reading = readings[index]
                Reading(
                    label: "FSR \(index)",
                    value: reading == SensorPacket.adcReadFailed ? "ADC failed" : "\(reading)"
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
}
