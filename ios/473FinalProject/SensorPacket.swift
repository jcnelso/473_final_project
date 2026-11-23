import Foundation

/// One notification from the board. All fields are big-endian.
struct SensorPacket: Equatable {
    static let byteCount = 46
    /// Raw value of an FSR reading when the ADC read failed.
    static let adcReadFailed: UInt16 = 0xFFFF

    /// FSR force in newtons; nil when the ADC read failed. The board sends
    /// tenths of a newton to avoid floating point on the chip.
    let fsrReadings: [Double?]
    /// Raw BMI270 counts.
    let imuReadings: [Int16]
    let stepCount: UInt32
    let lastContactMs: UInt32
    /// Steps per minute; 0 means not moving.
    let cadenceSpm: UInt32

    init?(data: Data) {
        guard data.count == Self.byteCount else { return nil }
        let bytes = [UInt8](data)

        func uint16(at offset: Int) -> UInt16 {
            UInt16(bytes[offset]) << 8 | UInt16(bytes[offset + 1])
        }

        func uint32(at offset: Int) -> UInt32 {
            UInt32(uint16(at: offset)) << 16 | UInt32(uint16(at: offset + 2))
        }

        fsrReadings = (0..<11).map {
            let raw = uint16(at: $0 * 2)
            return raw == Self.adcReadFailed ? nil : Double(raw) / 10
        }
        imuReadings = (0..<6).map { Int16(bitPattern: uint16(at: 22 + $0 * 2)) }
        stepCount = uint32(at: 34)
        lastContactMs = uint32(at: 38)
        cadenceSpm = uint32(at: 42)
    }
}

/// Running mean of the board's contact times, one sample per step.
///
/// The packet has no "foot down" flag, so steps are found from step_count.
/// When step_count goes up the foot has just come down, and last_contact_ms
/// still holds the length of the previous contact, which ended at the last
/// lift-off. That value is sampled once per step, since packets repeat it in
/// between and averaging every packet would overweight long gaps.
///
/// A sample is only taken once a previous foot-down has been seen during
/// this connection. Otherwise the first sample could be a contact that
/// ended before the app connected.
struct ContactTimeAverage {
    private var lastStepCount: UInt32?
    private var sawFootDown = false
    private var totalMs: UInt64 = 0
    private var sampleCount: UInt64 = 0

    /// Nil until the second foot-down after connecting.
    var averageMs: Double? {
        sampleCount > 0 ? Double(totalMs) / Double(sampleCount) : nil
    }

    mutating func add(_ packet: SensorPacket) {
        defer { lastStepCount = packet.stepCount }
        // The first packet only sets the baseline. A count that goes down
        // means the board rebooted, so start over from there.
        guard let last = lastStepCount, packet.stepCount > last else {
            if let last = lastStepCount, packet.stepCount < last { sawFootDown = false }
            return
        }
        if sawFootDown {
            totalMs += UInt64(packet.lastContactMs)
            sampleCount += 1
        }
        sawFootDown = true
    }
}
