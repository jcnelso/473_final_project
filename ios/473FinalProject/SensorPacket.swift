import Foundation

/// One notification from the board. All fields are big-endian.
struct SensorPacket: Equatable {
    static let byteCount = 47
    /// Value of an FSR reading when the ADC read failed.
    static let adcReadFailed: UInt16 = 0xFFFF

    let fsrReadings: [UInt16]
    /// Raw BMI270 counts.
    let imuReadings: [Int16]
    let stepCount: UInt32
    let lastContactMs: UInt32
    /// Steps per minute; 0 means not moving.
    let cadenceSpm: UInt32
    /// 1 while the insole is being stepped on, 0 otherwise.
    let inContact: UInt8

    init?(data: Data) {
        guard data.count == Self.byteCount else { return nil }
        let bytes = [UInt8](data)

        func uint16(at offset: Int) -> UInt16 {
            UInt16(bytes[offset]) << 8 | UInt16(bytes[offset + 1])
        }

        func uint32(at offset: Int) -> UInt32 {
            UInt32(uint16(at: offset)) << 16 | UInt32(uint16(at: offset + 2))
        }

        fsrReadings = (0..<11).map { uint16(at: $0 * 2) }
        imuReadings = (0..<6).map { Int16(bitPattern: uint16(at: 22 + $0 * 2)) }
        stepCount = uint32(at: 34)
        lastContactMs = uint32(at: 38)
        cadenceSpm = uint32(at: 42)
        inContact = bytes[46]
    }
}

/// Running mean of the board's contact times, one sample per step. A sample
/// is taken each time inContact goes from 1 to 0 (the foot lifts off), since
/// that is when a contact has just finished. Packets repeat the previous
/// value in between, so averaging every packet would overweight long gaps.
struct ContactTimeAverage {
    private var lastInContact: UInt8?
    private var totalMs: UInt64 = 0
    private var sampleCount: UInt64 = 0

    /// Nil until the first lift-off after connecting.
    var averageMs: Double? {
        sampleCount > 0 ? Double(totalMs) / Double(sampleCount) : nil
    }

    mutating func add(_ packet: SensorPacket) {
        // The first packet only sets the baseline, so a lift-off is only
        // counted once we've seen the foot down during this connection.
        if lastInContact == 1, packet.inContact == 0 {
            totalMs += UInt64(packet.lastContactMs)
            sampleCount += 1
        }
        lastInContact = packet.inContact
    }
}
