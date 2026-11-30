// Checks SensorPacket decoding without an iPhone. Runs on Linux or macOS and
// is not part of the app target; see the README for the command.
import Foundation

var failures = 0

func check(_ ok: Bool, _ name: String) {
    print((ok ? "PASS " : "FAIL ") + name)
    if !ok { failures += 1 }
}

// Independent encoder written from the spec's table.
func be16(_ v: UInt16) -> [UInt8] { [UInt8(v >> 8), UInt8(v & 0xFF)] }
func be32(_ v: UInt32) -> [UInt8] { [UInt8(v >> 24), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)] }

struct Fields {
    var fsr: [UInt16] = [0, 1, 255, 256, 0x1234, 4095, 0x8000, 0xFFFE, 0xFFFF, 7, 0xABCD]
    var stride: UInt16 = 0
    var distance: UInt16 = 0
    var tilt: Int16 = 0
    var impact: UInt16 = 0
    var swing: UInt16 = 0
    var strike: Int16 = 0
    var steps: UInt32 = 0
    var contact: UInt32 = 0
    var cadence: UInt32 = 0

    var bytes: [UInt8] {
        var b: [UInt8] = []
        for v in fsr { b += be16(v) }
        b += be16(stride) + be16(distance) + be16(UInt16(bitPattern: tilt))
        b += be16(impact) + be16(swing) + be16(UInt16(bitPattern: strike))
        b += be32(steps) + be32(contact) + be32(cadence)
        return b
    }

    var packet: SensorPacket { SensorPacket(data: Data(bytes))! }
}

let fields = Fields(
    stride: 123, distance: 65535, tilt: -45, impact: 250, swing: 512, strike: -1234,
    steps: 0x01020304, contact: 0xFFFFFFFF, cadence: 120
)
let bytes = fields.bytes
check(bytes.count == 46, "encoder yields 46 bytes")

let p = SensorPacket(data: Data(bytes))
check(p != nil, "valid packet parses")
if let p {
    let expected: [Double?] = fields.fsr.map { $0 == 0xFFFF ? nil : Double($0) / 10 }
    check(p.fsrReadings == expected, "11 FSR values, big-endian, in newtons")
    check(p.fsrReadings[1] == 0.1 && p.fsrReadings[5] == 409.5, "FSR tenths of a newton divided by 10")
    check(p.strideLengthCm == 123, "stride length at offset 22")
    check(p.totalDistanceDm == 65535, "total distance at offset 24, full range")
    check(p.mountingTiltDeg == -4.5, "tilt at offset 26, signed tenths")
    check(p.impactPeakG == 2.5, "impact at offset 28, hundredths of g")
    check(p.swingSpeedDps == 512, "swing speed at offset 30")
    check(p.strikeAngleDeg == -123.4, "strike angle at offset 32, signed tenths")
    check(p.stepCount == 0x01020304, "step_count byte order at offset 34")
    check(p.lastContactMs == 0xFFFFFFFF, "last_contact_ms at offset 38, full range")
    check(p.cadenceSpm == 120, "cadence_spm at offset 42")
    check(p.fsrReadings[8] == nil, "0xFFFF is ADC failure")
    check(p.fsrReadings[7] == 6553.4, "0xFFFE is a real reading")
}

// Hand-written literal bytes, not via the encoder.
var raw = [UInt8](repeating: 0, count: 46)
raw[0] = 0x12; raw[1] = 0x34; raw[32] = 0xFF; raw[33] = 0xEC; raw[45] = 0x2A
let q = SensorPacket(data: Data(raw))
check(q?.fsrReadings[0] == 466.0, "literal bytes: first FSR (0x1234 = 4660 tenths)")
check(q?.strikeAngleDeg == -2.0, "literal bytes: negative strike angle (0xFFEC = -20 tenths)")
check(q?.cadenceSpm == 42, "literal bytes: cadence (last byte)")

for n in [0, 20, 45, 47, 50] {
    check(SensorPacket(data: Data(repeating: 0, count: n)) == nil, "rejects \(n) bytes")
}

// Data slice with a nonzero startIndex, as Data can be.
let padded = Data([0xAA, 0xBB] + bytes)
let slice = padded[2...]
check(slice.startIndex == 2, "slice has nonzero startIndex")
check(SensorPacket(data: slice) == p, "slice parses the same")

// Contact time average.
func gaitPacket(steps: UInt32, contactMs: UInt32) -> SensorPacket {
    Fields(steps: steps, contact: contactMs).packet
}

var average = ContactTimeAverage()
check(average.averageMs == nil, "average: empty before any packet")
average.add(gaitPacket(steps: 10, contactMs: 900))
check(average.averageMs == nil, "average: first packet is only a baseline")
for _ in 0..<50 { average.add(gaitPacket(steps: 10, contactMs: 900)) }
check(average.averageMs == nil, "average: no new step adds nothing")
average.add(gaitPacket(steps: 11, contactMs: 900))
check(average.averageMs == nil, "average: first foot-down skips the pre-connect contact")
average.add(gaitPacket(steps: 11, contactMs: 200))
for _ in 0..<50 { average.add(gaitPacket(steps: 11, contactMs: 200)) }
check(average.averageMs == nil, "average: lift-off alone adds nothing")
average.add(gaitPacket(steps: 12, contactMs: 200))
for _ in 0..<50 { average.add(gaitPacket(steps: 12, contactMs: 200)) }
check(average.averageMs == 200, "average: next foot-down counts once")
average.add(gaitPacket(steps: 13, contactMs: 300))
check(average.averageMs == 250, "average: mean of two contacts")
average.add(gaitPacket(steps: 14, contactMs: 300))
check(abs(average.averageMs! - 800.0 / 3.0) < 0.001, "average: equal contact times both count")

var reboot = ContactTimeAverage()
reboot.add(gaitPacket(steps: 50, contactMs: 0))
reboot.add(gaitPacket(steps: 51, contactMs: 0))
reboot.add(gaitPacket(steps: 0, contactMs: 0))
reboot.add(gaitPacket(steps: 1, contactMs: 700))
check(reboot.averageMs == nil, "average: board reboot resets the baseline")
reboot.add(gaitPacket(steps: 2, contactMs: 400))
check(reboot.averageMs == 400, "average: counts again after reboot")


// Step tracker.
var tracker = StepTracker(foot: .left)
var f = Fields(impact: 300, swing: 400, strike: 50, steps: 7, contact: 999, cadence: 80)
check(tracker.add(f.packet, at: 0) == nil, "tracker: first packet is a baseline")
f.steps = 8; f.strike = 120; f.swing = 410; f.cadence = 85; f.distance = 100
check(tracker.add(f.packet, at: 1) == nil, "tracker: first foot-down only starts a step")
f.impact = 220  // this step's impact, 150 ms later
check(tracker.add(f.packet, at: 1.15) == nil, "tracker: no step until the next foot-down")
f.contact = 240; f.stride = 118; f.distance = 112  // foot-up and accepted stride
_ = tracker.add(f.packet, at: 1.3)
f.steps = 9; f.strike = -30; f.swing = 0; f.cadence = 0
let s1 = tracker.add(f.packet, at: 1.7)
check(s1 == StepSample(foot: .left, t: 1, strikeAngleDeg: 12, impactG: 2.2, swingSpeedDps: 410,
                       contactMs: 240, strideLengthCm: 118, cadenceSpm: 85),
      "tracker: step combines foot-down and later fields")
f.steps = 10
let s2 = tracker.add(f.packet, at: 2.4)
check(s2?.strikeAngleDeg == -3 && s2?.t == 1.7, "tracker: next step uses its own foot-down values")
check(s2?.strideLengthCm == nil, "tracker: no stride when distance didn't change")
check(s2?.swingSpeedDps == nil && s2?.cadenceSpm == nil, "tracker: zero values become nil")
f.steps = 12
check(tracker.add(f.packet, at: 3) == nil, "tracker: skipped step (lost packets) is dropped")
f.steps = 13
check(tracker.add(f.packet, at: 3.5)?.t == 3, "tracker: recovers after a skipped step")
f.steps = 2
check(tracker.add(f.packet, at: 4) == nil, "tracker: reboot drops the step in progress")
f.steps = 3
check(tracker.add(f.packet, at: 4.5) == nil, "tracker: after reboot, first foot-down only starts a step")
tracker.reset()
f.steps = 4
check(tracker.add(f.packet, at: 5) == nil, "tracker: reset needs a new baseline")

print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
exit(failures == 0 ? 0 : 1)
