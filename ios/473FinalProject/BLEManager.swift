import Combine
import CoreBluetooth

private enum Board {
    /// The service UUID is not advertised, so the board is found by this name.
    /// CBPeripheral.name can report the GAP name ("STM32WB") instead, so only
    /// the name in the advertisement data is compared.
    static let advertisedName = "STMGoBlue"
    static let service = CBUUID(string: "00000000-cc7a-482a-984a-7f2ed5b3e58f")
    static let notifyCharacteristic = CBUUID(string: "00000001-8e22-4541-9d4c-21edae82ed19")
}

/// Finds the board, subscribes to its notifications, and publishes the latest
/// packet. All CoreBluetooth callbacks arrive on the main queue.
final class BLEManager: NSObject, ObservableObject {
    enum Status: String {
        case starting = "Starting Bluetooth"
        case bluetoothOff = "Bluetooth is off"
        case unauthorized = "Bluetooth permission denied"
        case unsupported = "Bluetooth is unavailable"
        case disconnected = "Disconnected"
        case scanning = "Scanning"
        case connecting = "Connecting"
        case discovering = "Discovering services"
        case streaming = "Streaming"
    }

    @Published private(set) var status = Status.starting
    @Published private(set) var wantsConnection = true
    @Published private(set) var errorMessage: String?
    @Published private(set) var latestPacket: SensorPacket?
    @Published private(set) var averageContactMs: Double?
    @Published private(set) var packetCount = 0
    @Published private(set) var badPacketCount = 0
    @Published private(set) var lastBadPacketLength: Int?
    @Published private(set) var packetsPerSecond = 0.0

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var screenRefresh: AnyCancellable?

    // Packets arrive at about 100 Hz. They are collected here and copied to
    // the published properties at 10 Hz so SwiftUI isn't redrawing every packet.
    private var receivedPacket: SensorPacket?
    private var contactAverage = ContactTimeAverage()
    private var receivedCount = 0
    private var receivedBadCount = 0
    private var receivedBadLength: Int?
    private var rateWindowStart = Date()
    private var rateWindowCount = 0

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: nil)
        screenRefresh = Timer.publish(every: 0.1, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in self?.refreshScreen() }
    }

    func connect() {
        wantsConnection = true
        errorMessage = nil
        if central.state == .poweredOn && peripheral == nil {
            startScan()
        }
    }

    func disconnect() {
        wantsConnection = false
        central.stopScan()
        if let peripheral {
            peripheral.delegate = nil
            central.cancelPeripheralConnection(peripheral)
        }
        peripheral = nil
        if central.state == .poweredOn {
            status = .disconnected
        }
    }

    private func startScan() {
        status = .scanning
        // Filtering by service would find nothing; see Board.advertisedName.
        central.scanForPeripherals(withServices: nil, options: nil)
    }

    private func stop(withError message: String) {
        errorMessage = message
        disconnect()
    }

    private func connectionLost(_ error: Error?) {
        peripheral = nil
        errorMessage = error?.localizedDescription
        if wantsConnection {
            startScan()
        } else {
            status = .disconnected
        }
    }

    private func resetStream() {
        receivedPacket = nil
        contactAverage = ContactTimeAverage()
        receivedCount = 0
        receivedBadCount = 0
        receivedBadLength = nil
        rateWindowStart = Date()
        rateWindowCount = 0
    }

    private func refreshScreen() {
        if packetCount != receivedCount {
            latestPacket = receivedPacket
            averageContactMs = contactAverage.averageMs
            packetCount = receivedCount
            badPacketCount = receivedBadCount
            lastBadPacketLength = receivedBadLength
        }

        let elapsed = Date().timeIntervalSince(rateWindowStart)
        if elapsed >= 1 {
            let rate = Double(receivedCount - rateWindowCount) / elapsed
            if packetsPerSecond != rate {
                packetsPerSecond = rate
            }
            rateWindowStart = Date()
            rateWindowCount = receivedCount
        }
    }
}

extension BLEManager: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        // Connections don't survive leaving .poweredOn.
        peripheral = nil

        switch central.state {
        case .poweredOn:
            if wantsConnection {
                startScan()
            } else {
                status = .disconnected
            }
        case .poweredOff:
            status = .bluetoothOff
        case .unauthorized:
            status = .unauthorized
        case .unsupported:
            status = .unsupported
        default:
            status = .starting
        }
    }

    func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        guard name == Board.advertisedName else { return }

        central.stopScan()
        status = .connecting
        self.peripheral = peripheral // CoreBluetooth doesn't retain it.
        central.connect(peripheral, options: nil)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        status = .discovering
        errorMessage = nil
        resetStream()
        peripheral.delegate = self
        // Everything is discovered, not just our service, so that a UUID
        // mismatch can report what the board actually offers.
        peripheral.discoverServices(nil)
    }

    func centralManager(
        _ central: CBCentralManager,
        didFailToConnect peripheral: CBPeripheral,
        error: Error?
    ) {
        guard peripheral === self.peripheral else { return }
        connectionLost(error)
    }

    func centralManager(
        _ central: CBCentralManager,
        didDisconnectPeripheral peripheral: CBPeripheral,
        error: Error?
    ) {
        guard peripheral === self.peripheral else { return }
        connectionLost(error)
    }
}

extension BLEManager: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        if let error {
            stop(withError: "Service discovery failed: \(error.localizedDescription)")
            return
        }

        let services = peripheral.services ?? []
        guard let service = services.first(where: { $0.uuid == Board.service }) else {
            let found = services.map(\.uuid.uuidString).joined(separator: ", ")
            stop(withError: "Service not found. Board offers: \(found)")
            return
        }
        peripheral.discoverCharacteristics(nil, for: service)
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didDiscoverCharacteristicsFor service: CBService,
        error: Error?
    ) {
        if let error {
            stop(withError: "Characteristic discovery failed: \(error.localizedDescription)")
            return
        }

        let characteristics = service.characteristics ?? []
        guard let notify = characteristics.first(where: { $0.uuid == Board.notifyCharacteristic }) else {
            let found = characteristics.map(\.uuid.uuidString).joined(separator: ", ")
            stop(withError: "Notify characteristic not found. Service offers: \(found)")
            return
        }
        // Writes the CCCD; the board sends nothing until this happens.
        peripheral.setNotifyValue(true, for: notify)
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateNotificationStateFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        if let error {
            stop(withError: "Could not enable notifications: \(error.localizedDescription)")
        } else if characteristic.isNotifying {
            status = .streaming
        }
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        guard error == nil,
              characteristic.uuid == Board.notifyCharacteristic,
              let data = characteristic.value
        else { return }

        receivedCount += 1
        if let packet = SensorPacket(data: data) {
            receivedPacket = packet
            contactAverage.add(packet)
        } else {
            receivedBadCount += 1
            receivedBadLength = data.count
        }
    }
}
