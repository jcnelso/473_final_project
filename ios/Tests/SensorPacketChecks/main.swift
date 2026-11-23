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

let fsr: [UInt16] = [0, 1, 255, 256, 0x1234, 4095, 0x8000, 0xFFFE, 0xFFFF, 7, 0xABCD]
let imu: [Int16] = [0, 1, -1, 32767, -32768, -1234]
var bytes: [UInt8] = []
for v in fsr { bytes += be16(v) }
for v in imu { bytes += be16(UInt16(bitPattern: v)) }
bytes += be32(0x01020304)
bytes += be32(0xFFFFFFFF)
bytes += be32(120)
check(bytes.count == 46, "encoder yields 46 bytes")

let p = SensorPacket(data: Data(bytes))
check(p != nil, "valid packet parses")
if let p {
    let expected: [Double?] = fsr.map { $0 == 0xFFFF ? nil : Double($0) / 10 }
    check(p.fsrReadings == expected, "11 FSR values, big-endian, in newtons")
    check(p.fsrReadings[1] == 0.1 && p.fsrReadings[5] == 409.5, "FSR tenths of a newton divided by 10")
    check(p.imuReadings == imu, "6 IMU values, signed incl. min/max")
    check(p.stepCount == 0x01020304, "step_count byte order at offset 34")
    check(p.lastContactMs == 0xFFFFFFFF, "last_contact_ms at offset 38, full range")
    check(p.cadenceSpm == 120, "cadence_spm at offset 42")
    check(p.fsrReadings[8] == nil, "0xFFFF is ADC failure")
    check(p.fsrReadings[7] == 6553.4, "0xFFFE is a real reading")
}

// Hand-written literal bytes, not via the encoder.
var raw = [UInt8](repeating: 0, count: 46)
raw[0] = 0x12; raw[1] = 0x34; raw[22] = 0xFF; raw[23] = 0xFE; raw[45] = 0x2A
let q = SensorPacket(data: Data(raw))
check(q?.fsrReadings[0] == 466.0, "literal bytes: first FSR (0x1234 = 4660 tenths)")
check(q?.imuReadings[0] == -2, "literal bytes: negative IMU")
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
    var raw = [UInt8](repeating: 0, count: 34)
    raw += be32(steps)
    raw += be32(contactMs)
    raw += be32(0)
    return SensorPacket(data: Data(raw))!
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

print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
exit(failures == 0 ? 0 : 1)
