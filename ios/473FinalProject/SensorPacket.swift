import Foundation

/// One notification from a shoe's board. All multi-byte fields are
/// big-endian. See the packet byte map in the README.
struct SensorPacket: Equatable {
    static let byteCount = 46
    static let fsrCount = 11
    /// Raw value of an FSR reading when the ADC read failed.
    static let adcReadFailed: UInt16 = 0xFFFF
    /// The board's cadence counts one foot's steps, so a runner's cadence
    /// (both feet) is twice it. The backend has the same switch
    /// (CADENCE_IS_PER_FOOT in backend/app/analysis.py).
    static let cadenceIsPerFoot = true

    /// FSR force in newtons; nil when the ADC read failed. The board sends
    /// tenths of a newton to avoid floating point on the chip.
    let fsrReadings: [Double?]
    /// Updated on each accepted stride.
    let strideLengthCm: UInt16
    /// Tenths of a metre, updated on each accepted stride. Wraps to 0 after
    /// 6553.5 m.
    let totalDistanceDm: UInt16
    /// Updated while standing still.
    let mountingTiltDeg: Double
    /// Updated 150 ms after each foot-down, so on the packet where step
    /// count goes up it still holds the previous step's value.
    let impactPeakG: Double
    /// Updated on each foot-down.
    let swingSpeedDps: UInt16
    /// Updated on each foot-down. Positive means toes up.
    let strikeAngleDeg: Double
    /// This foot's steps.
    let stepCount: UInt32
    /// Updated on each foot-up, so on a foot-down it holds the contact that
    /// just ended (the previous step's).
    let lastContactMs: UInt32
    /// Battery level 1–4 (25 % steps); nil until the board has read it.
    let batteryLevel: UInt8?
    /// Byte 42 exactly as sent, including 0 (not read yet) and any value
    /// outside 1–4, for checking the board.
    let batteryRaw: UInt8
    /// Foot progression angle in whole degrees: how far the foot points away
    /// from the direction of walking. Positive is toe-out, negative toe-in.
    /// Firmware that predates it sends 0 here (the old spare byte).
    let footProgressionDeg: Int8
    /// Steps per minute for this foot; 0 after 3 s without a step. Sent as
    /// a uint16, widened to match step count.
    let cadenceSpm: UInt32

    /// 25, 50, 75 or 100; nil until the board has read the battery.
    var batteryPercent: Int? {
        batteryLevel.map { Int($0) * 25 }
    }

    init?(data: Data) {
        guard data.count == Self.byteCount else { return nil }
        let bytes = [UInt8](data)

        func uint16(at offset: Int) -> UInt16 {
            UInt16(bytes[offset]) << 8 | UInt16(bytes[offset + 1])
        }

        func int16(at offset: Int) -> Int16 {
            Int16(bitPattern: uint16(at: offset))
        }

        func uint32(at offset: Int) -> UInt32 {
            UInt32(uint16(at: offset)) << 16 | UInt32(uint16(at: offset + 2))
        }

        fsrReadings = (0..<Self.fsrCount).map {
            let raw = uint16(at: $0 * 2)
            return raw == Self.adcReadFailed ? nil : Double(raw) / 10
        }
        strideLengthCm = uint16(at: 22)
        totalDistanceDm = uint16(at: 24)
        mountingTiltDeg = Double(int16(at: 26)) / 10
        impactPeakG = Double(uint16(at: 28)) / 100
        swingSpeedDps = uint16(at: 30)
        strikeAngleDeg = Double(int16(at: 32)) / 10
        stepCount = uint32(at: 34)
        lastContactMs = uint32(at: 38)
        // 1–4 per the firmware; 0 means not read yet, and anything else
        // is treated the same way rather than shown as a bogus level.
        batteryRaw = bytes[42]
        batteryLevel = (1...4).contains(batteryRaw) ? batteryRaw : nil
        footProgressionDeg = Int8(bitPattern: bytes[43])
        cadenceSpm = UInt32(uint16(at: 44))
    }
}

/// One foot-down, as uploaded with a workout. Nil fields had no usable value.
struct StepSample: Codable, Equatable {
    enum Foot: String, Codable {
        case left, right
    }

    var foot: Foot
    /// Seconds of moving time when the foot came down.
    var t: Double
    var strikeAngleDeg: Double
    var impactG: Double?
    var swingSpeedDps: Double?
    var contactMs: Double?
    /// Set only when the board accepted a stride during this step.
    var strideLengthCm: Double?
    var cadenceSpm: Double?
}

/// Turns one shoe's packet stream into one StepSample per foot-down.
///
/// The packet has no "foot down" flag, so steps are found from step_count.
/// Some fields belong to the step that just started and some to the one
/// before it:
/// - strike angle, swing speed and cadence update at foot-down, so they are
///   read from the packet where step_count goes up;
/// - impact (150 ms after foot-down) and contact time (at foot-up) are only
///   ready later, so they are read at the next foot-down;
/// - stride length counts if total distance changed during the step.
///
struct StepTracker {
    private struct Pending {
        var t: Double
        var strikeAngleDeg: Double
        var swingSpeedDps: UInt16
        var cadenceSpm: UInt32
        var totalDistanceDm: UInt16
    }

    let foot: StepSample.Foot
    private var lastStepCount: UInt32?
    private var pending: Pending?

    init(foot: StepSample.Foot) {
        self.foot = foot
    }

    mutating func reset() {
        lastStepCount = nil
        pending = nil
    }

    /// Feeds one packet received at moving time `t`. Returns the step that
    /// this packet completes, if any.
    mutating func add(_ packet: SensorPacket, at t: Double) -> StepSample? {
        defer { lastStepCount = packet.stepCount }
        guard let last = lastStepCount, packet.stepCount != last else { return nil }
        guard packet.stepCount > last else {
            // The count went down: the board rebooted.
            pending = nil
            return nil
        }

        var finished: StepSample?
        // More than one step in a single packet gap means packets were lost;
        // the values in hand can't be matched to a step.
        if let step = pending, packet.stepCount == last + 1 {
            finished = StepSample(
                foot: foot,
                t: step.t,
                strikeAngleDeg: step.strikeAngleDeg,
                impactG: packet.impactPeakG > 0 ? packet.impactPeakG : nil,
                swingSpeedDps: step.swingSpeedDps > 0 ? Double(step.swingSpeedDps) : nil,
                contactMs: packet.lastContactMs > 0 ? Double(packet.lastContactMs) : nil,
                strideLengthCm: packet.totalDistanceDm != step.totalDistanceDm && packet.strideLengthCm > 0
                    ? Double(packet.strideLengthCm) : nil,
                cadenceSpm: step.cadenceSpm > 0 ? Double(step.cadenceSpm) : nil
            )
        }
        pending = Pending(
            t: t,
            strikeAngleDeg: packet.strikeAngleDeg,
            swingSpeedDps: packet.swingSpeedDps,
            cadenceSpm: packet.cadenceSpm,
            totalDistanceDm: packet.totalDistanceDm
        )
        return finished
    }
}

/// Running mean of the board's contact times, one sample per step.
///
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
