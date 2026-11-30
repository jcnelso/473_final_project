// xcode: set sdk=iOS

import Combine
import CoreBluetooth

private enum Board {
    // The service UUID is not advertised, so each board is found by its name
    // (see Shoe.advertisedName). Both boards offer the same service.
    static let service = CBUUID(string: "00000000-cc7a-482a-984a-7f2ed5b3e58f")
    static let notifyCharacteristic = CBUUID(string: "00000001-8e22-4541-9d4c-21edae82ed19")
}

enum Shoe: String, CaseIterable, Identifiable {
    case left = "Left"
    case right = "Right"

    var id: Self { self }

    var advertisedName: String {
        switch self {
        case .left: return "STMGoBlue_Left"
        case .right: return "STMGoBlue_Right"
        }
    }

    init?(advertisedName: String) {
        guard let shoe = Shoe.allCases.first(where: { $0.advertisedName == advertisedName }) else {
            return nil
        }
        self = shoe
    }
}

/// The connection state and latest data for one shoe's board. BLEManager
/// owns one per shoe and keeps both alive, so a shoe stays connected
/// whether or not its page is on screen.
final class ShoeConnection: ObservableObject {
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

    /// What a workout recorder sees of the stream, at the full packet rate.
    enum StreamEvent {
        case packet(SensorPacket)
        /// A new connection started; anything in progress is stale.
        case restarted
    }

    let shoe: Shoe

    /// Called on the main queue for every good packet. Set by WorkoutRecorder.
    var streamHandler: ((StreamEvent) -> Void)?

    @Published fileprivate(set) var status = Status.starting
    @Published fileprivate(set) var wantsConnection = true
    @Published fileprivate(set) var errorMessage: String?
    @Published private(set) var latestPacket: SensorPacket?
    @Published private(set) var averageContactMs: Double?
    @Published private(set) var packetCount = 0
    @Published private(set) var badPacketCount = 0
    @Published private(set) var lastBadPacketLength: Int?
    @Published private(set) var packetsPerSecond = 0.0

    /// Set from discovery until the connection is lost or cancelled.
    /// CoreBluetooth doesn't retain peripherals, so this keeps it alive.
    fileprivate var peripheral: CBPeripheral?

    // Packets arrive at about 100 Hz. They are collected here and copied to
    // the published properties at 10 Hz so SwiftUI isn't redrawing every packet.
    private var receivedPacket: SensorPacket?
    private var contactAverage = ContactTimeAverage()
    private var receivedCount = 0
    private var receivedBadCount = 0
    private var receivedBadLength: Int?
    private var rateWindowStart = Date()
    private var rateWindowCount = 0

    fileprivate init(shoe: Shoe) {
        self.shoe = shoe
    }

    fileprivate func resetStream() {
        receivedPacket = nil
        contactAverage = ContactTimeAverage()
        receivedCount = 0
        receivedBadCount = 0
        receivedBadLength = nil
        rateWindowStart = Date()
        rateWindowCount = 0
        streamHandler?(.restarted)
    }

    fileprivate func receive(_ data: Data) {
        receivedCount += 1
        if let packet = SensorPacket(data: data) {
            receivedPacket = packet
            contactAverage.add(packet)
            streamHandler?(.packet(packet))
        } else {
            receivedBadCount += 1
            receivedBadLength = data.count
        }
    }

    fileprivate func refreshScreen() {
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

/// Finds both shoe boards, subscribes to their notifications, and keeps each
/// shoe's latest data in its ShoeConnection. One scan runs while any shoe
/// that wants a connection hasn't been found. All CoreBluetooth callbacks
/// arrive on the main queue.
final class BLEManager: NSObject, ObservableObject {
    let left = ShoeConnection(shoe: .left)
    let right = ShoeConnection(shoe: .right)

    private var central: CBCentralManager!
    private var screenRefresh: AnyCancellable?

    private var shoes: [ShoeConnection] { [left, right] }

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: nil)
        screenRefresh = Timer.publish(every: 0.1, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in
                self?.left.refreshScreen()
                self?.right.refreshScreen()
            }
    }

    func connection(for shoe: Shoe) -> ShoeConnection {
        switch shoe {
        case .left: return left
        case .right: return right
        }
    }

    func connect(_ shoe: Shoe) {
        let connection = self.connection(for: shoe)
        connection.wantsConnection = true
        connection.errorMessage = nil
        updateScan()
    }

    func disconnect(_ shoe: Shoe) {
        let connection = self.connection(for: shoe)
        connection.wantsConnection = false
        if let peripheral = connection.peripheral {
            peripheral.delegate = nil
            central.cancelPeripheralConnection(peripheral)
        }
        connection.peripheral = nil
        if central.state == .poweredOn {
            connection.status = .disconnected
        }
        updateScan()
    }

    /// Starts or stops the shared scan to match what the shoes need, and
    /// marks the shoes that are waiting on it as scanning.
    private func updateScan() {
        guard central.state == .poweredOn else { return }

        let waiting = shoes.filter { $0.wantsConnection && $0.peripheral == nil }
        for connection in waiting {
            connection.status = .scanning
        }

        if waiting.isEmpty {
            if central.isScanning {
                central.stopScan()
            }
        } else if !central.isScanning {
            // Filtering by service would find nothing; see Board.
            central.scanForPeripherals(withServices: nil, options: nil)
        }
    }

    private func connection(for peripheral: CBPeripheral) -> ShoeConnection? {
        shoes.first { $0.peripheral === peripheral }
    }

    private func stop(_ connection: ShoeConnection, withError message: String) {
        connection.errorMessage = message
        disconnect(connection.shoe)
    }

    private func connectionLost(_ connection: ShoeConnection, _ error: Error?) {
        connection.peripheral = nil
        connection.errorMessage = error?.localizedDescription
        if connection.wantsConnection {
            updateScan()
        } else {
            connection.status = .disconnected
        }
    }

    /// After a link drops, asks to connect to the same board again. Unlike a
    /// scan, a pending connection works with the app in the background
    /// (the scan can't, since the board doesn't advertise its service), so a
    /// run keeps recording when a shoe briefly goes out of range.
    private func reconnect(_ connection: ShoeConnection, _ peripheral: CBPeripheral, _ error: Error?) {
        connection.errorMessage = error?.localizedDescription
        connection.status = .connecting
        central.connect(peripheral, options: nil)
    }
}

extension BLEManager: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let status: ShoeConnection.Status
        switch central.state {
        case .poweredOn: status = .disconnected
        case .poweredOff: status = .bluetoothOff
        case .unauthorized: status = .unauthorized
        case .unsupported: status = .unsupported
        default: status = .starting
        }

        for connection in shoes {
            // Connections don't survive leaving .poweredOn.
            connection.peripheral = nil
            connection.status = status
        }
        updateScan()
    }

    func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        guard let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String,
              let shoe = Shoe(advertisedName: name)
        else { return }

        let connection = self.connection(for: shoe)
        guard connection.wantsConnection, connection.peripheral == nil else { return }

        connection.status = .connecting
        connection.peripheral = peripheral
        central.connect(peripheral, options: nil)
        updateScan() // Stops scanning once both shoes are found.
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard let connection = self.connection(for: peripheral) else { return }
        connection.status = .discovering
        connection.errorMessage = nil
        connection.resetStream()
        peripheral.delegate = self
        peripheral.discoverServices(nil)
    }

    func centralManager(
        _ central: CBCentralManager,
        didFailToConnect peripheral: CBPeripheral,
        error: Error?
    ) {
        guard let connection = self.connection(for: peripheral) else { return }
        connectionLost(connection, error)
    }

    func centralManager(
        _ central: CBCentralManager,
        didDisconnectPeripheral peripheral: CBPeripheral,
        error: Error?
    ) {
        guard let connection = self.connection(for: peripheral) else { return }
        if connection.wantsConnection {
            reconnect(connection, peripheral, error)
        } else {
            connectionLost(connection, error)
        }
    }
}

extension BLEManager: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let connection = self.connection(for: peripheral) else { return }
        if let error {
            stop(connection, withError: "Service discovery failed: \(error.localizedDescription)")
            return
        }

        let services = peripheral.services ?? []
        guard let service = services.first(where: { $0.uuid == Board.service }) else {
            let found = services.map(\.uuid.uuidString).joined(separator: ", ")
            stop(connection, withError: "Service not found. Board offers: \(found)")
            return
        }
        peripheral.discoverCharacteristics(nil, for: service)
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didDiscoverCharacteristicsFor service: CBService,
        error: Error?
    ) {
        guard let connection = self.connection(for: peripheral) else { return }
        if let error {
            stop(connection, withError: "Characteristic discovery failed: \(error.localizedDescription)")
            return
        }

        let characteristics = service.characteristics ?? []
        guard let notify = characteristics.first(where: { $0.uuid == Board.notifyCharacteristic }) else {
            let found = characteristics.map(\.uuid.uuidString).joined(separator: ", ")
            stop(connection, withError: "Notify characteristic not found. Service offers: \(found)")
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
        guard let connection = self.connection(for: peripheral) else { return }
        if let error {
            stop(connection, withError: "Could not enable notifications: \(error.localizedDescription)")
        } else if characteristic.isNotifying {
            connection.status = .streaming
        }
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        guard error == nil,
              characteristic.uuid == Board.notifyCharacteristic,
              let data = characteristic.value,
              let connection = self.connection(for: peripheral)
        else { return }

        connection.receive(data)
    }
}
