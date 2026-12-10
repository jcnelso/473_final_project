import SwiftUI

/// One force sensor's place on the insole.
struct FSRSite {
    let name: String
    /// Position on the left foot seen from above, as fractions of the
    /// outline's bounding box: x = 0 is the lateral edge and x = 1 the
    /// medial edge; y = 0 is the toe tip and y = 1 the back of the heel.
    let x: Double
    let y: Double
    /// Diameter of the active sensing area.
    let diameterMm: Double

    var areaMm2: Double {
        let radius = diameterMm / 2
        return .pi * radius * radius
    }
}

/// Where the sensors sit on the insole and the outline drawn around them.
/// Positions are estimates from the sensor names; adjust x/y here if the map
/// doesn't line up with the real insole.
enum FootLayout {
    /// Insole length used to draw the sensor circles to scale.
    static let lengthMm = 260.0
    /// Outline width / length.
    static let aspectRatio = 0.42

    /// Indexed like SensorPacket.fsrReadings: sensor N on the insole is
    /// FSR N-1 in the packet.
    static let sites: [FSRSite] = [
        FSRSite(name: "Posterior heel", x: 0.50, y: 0.91, diameterMm: 23),
        FSRSite(name: "Anterior lateral heel", x: 0.36, y: 0.78, diameterMm: 23),
        FSRSite(name: "Anterior medial heel", x: 0.64, y: 0.78, diameterMm: 23),
        FSRSite(name: "Lateral midfoot", x: 0.30, y: 0.58, diameterMm: 14.3),
        FSRSite(name: "Medial midfoot", x: 0.68, y: 0.56, diameterMm: 14.3),
        FSRSite(name: "4th/5th metatarsal", x: 0.28, y: 0.38, diameterMm: 23),
        FSRSite(name: "2nd/3rd metatarsal", x: 0.55, y: 0.32, diameterMm: 23),
        FSRSite(name: "1st metatarsal", x: 0.80, y: 0.30, diameterMm: 23),
        FSRSite(name: "Toes 4–5", x: 0.28, y: 0.20, diameterMm: 14.3),
        FSRSite(name: "Hallux", x: 0.80, y: 0.09, diameterMm: 14.3),
        FSRSite(name: "Toes 2–3", x: 0.52, y: 0.12, diameterMm: 14.3),
    ]

    /// Left insole outline, same coordinates as the sites, clockwise from
    /// the big toe. Smoothed into a curve when drawn.
    private static let outline: [(x: Double, y: Double)] = [
        (0.80, 0.00), (0.95, 0.08), (0.99, 0.28), (0.92, 0.50),
        (0.88, 0.70), (0.86, 0.88), (0.70, 0.98), (0.50, 1.00),
        (0.30, 0.98), (0.14, 0.88), (0.13, 0.70), (0.08, 0.52),
        (0.02, 0.36), (0.08, 0.20), (0.30, 0.06), (0.55, 0.01),
    ]

    /// The right foot is the left one mirrored, so its medial side is on
    /// the left.
    static func point(x: Double, y: Double, shoe: Shoe, in rect: CGRect) -> CGPoint {
        let mirroredX = shoe == .left ? x : 1 - x
        return CGPoint(x: rect.minX + mirroredX * rect.width, y: rect.minY + y * rect.height)
    }

    static func outlinePath(for shoe: Shoe, in rect: CGRect) -> Path {
        let points = outline.map { point(x: $0.x, y: $0.y, shoe: shoe, in: rect) }
        let n = points.count
        var path = Path()
        path.move(to: points[0])
        // Closed Catmull-Rom spline through the points.
        for i in 0..<n {
            let p0 = points[(i - 1 + n) % n], p1 = points[i]
            let p2 = points[(i + 1) % n], p3 = points[(i + 2) % n]
            path.addCurve(
                to: p2,
                control1: CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6),
                control2: CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6)
            )
        }
        path.closeSubpath()
        return path
    }

    /// kPa for each sensor; nil where the ADC read failed.
    /// N/mm² is MPa, so × 1000 gives kPa.
    static func pressures(fromForces forces: [Double?]) -> [Double?] {
        sites.indices.map { index in
            guard index < forces.count, let force = forces[index] else { return nil }
            return force / sites[index].areaMm2 * 1000
        }
    }
}

/// Pressures are kept in kPa (as stored on the server) and shown in psi.
enum PressureUnit {
    static let kpaPerPsi = 6.894757

    /// "63" from a kPa value.
    static func psiText(_ kpa: Double) -> String {
        String(format: "%.0f", kpa / kpaPerPsi)
    }
}

/// Each FSR's mean pressure in kPa over the packets where the foot was on
/// the ground, for a workout's average pressure map. Packets in the air
/// (most of a running stride) read about zero and would wash the map out,
/// so they're left out.
struct StancePressureAverage {
    /// Total force across the insole at which the foot counts as on the
    /// ground. Above the sensors' resting noise, well below body weight.
    static let stanceMinTotalN = 20.0
    /// Fewer stance packets than this (about half a second) is too little
    /// to show.
    static let minStancePackets = 50

    private var sums = [Double](repeating: 0, count: SensorPacket.fsrCount)
    private var counts = [Int](repeating: 0, count: SensorPacket.fsrCount)
    private var stancePackets = 0

    mutating func add(_ packet: SensorPacket) {
        let total = packet.fsrReadings.compactMap { $0 }.reduce(0, +)
        guard total >= Self.stanceMinTotalN else { return }
        stancePackets += 1
        for (index, pressure) in FootLayout.pressures(fromForces: packet.fsrReadings).enumerated() {
            if let pressure {
                sums[index] += pressure
                counts[index] += 1
            }
        }
    }

    /// kPa per sensor, sensor 1 first, with nil for a sensor that never
    /// read. Nil when the foot was on the ground too little.
    var averagesKpa: [Double?]? {
        guard stancePackets >= Self.minStancePackets else { return nil }
        return zip(sums, counts).map { sum, count in count > 0 ? sum / Double(count) : nil }
    }
}

/// Maps 0…1 to a blue → cyan → green → yellow → red pressure scale. The
/// stops are uneven so red covers the top quarter of the range instead of
/// only its very end.
enum PressureColorScale {
    private static let stops: [(at: Double, r: Double, g: Double, b: Double)] = [
        (0.00, 0.16, 0.27, 0.65),
        (0.16, 0.00, 0.65, 0.85),
        (0.34, 0.30, 0.78, 0.35),
        (0.55, 0.98, 0.80, 0.15),
        (0.75, 0.86, 0.15, 0.15),
        (1.00, 0.62, 0.05, 0.10),
    ]

    static func rgb(_ fraction: Double) -> (r: Double, g: Double, b: Double) {
        let t = min(max(fraction, 0), 1)
        let upper = stops.firstIndex { $0.at >= t }.map { max($0, 1) } ?? stops.count - 1
        let a = stops[upper - 1], b = stops[upper]
        let mix = (t - a.at) / (b.at - a.at)
        return (a.r + (b.r - a.r) * mix, a.g + (b.g - a.g) * mix, a.b + (b.b - a.b) * mix)
    }

    static var gradient: Gradient {
        Gradient(stops: stops.map { .init(color: Color(red: $0.r, green: $0.g, blue: $0.b), location: $0.at) })
    }
}

/// Pressure maps of both insoles side by side, with one shared legend: live
/// on the shoes page, and a workout's average in its summary.
struct PressureMapCard: View {
    /// kPa per FSR for each shoe, sensor 1 first; nil while that shoe has
    /// nothing to show.
    let left: [Double?]?
    let right: [Double?]?
    let title: String
    /// Shown before the highest sensor's value.
    let peakLabel: String
    /// Shown on a foot with no values.
    let emptyText: String
    let showsSensorValues: Bool
    /// Pressure shown fully red.
    let scaleMax: Double

    init(
        left: [Double?]?,
        right: [Double?]?,
        title: String = "Pressure (psi)",
        peakLabel: String = "Peak",
        emptyText: String = "Not connected",
        showsSensorValues: Bool = true,
        scaleMax: Double = PressureMapCard.liveScaleMax
    ) {
        // One value per site, whatever length came in (e.g. from the server).
        let fit: ([Double?]) -> [Double?] = { values in
            FootLayout.sites.indices.map { $0 < values.count ? values[$0] : nil }
        }
        self.left = left.map(fit)
        self.right = right.map(fit)
        self.title = title
        self.peakLabel = peakLabel
        self.emptyText = emptyText
        self.showsSensorValues = showsSensorValues
        self.scaleMax = scaleMax
    }

    /// Live maps from force in newtons per FSR, as in
    /// SensorPacket.fsrReadings.
    init(leftForces: [Double?]?, rightForces: [Double?]?) {
        self.init(
            left: leftForces.map(FootLayout.pressures(fromForces:)),
            right: rightForces.map(FootLayout.pressures(fromForces:))
        )
    }

    /// Live map's full red, in kPa: 110 psi. Running forefoot peaks are
    /// around 45–90 psi.
    static let liveScaleMax = 110 * PressureUnit.kpaPerPsi
    /// A workout's average stance pressure map's full red, in kPa: 50 psi.
    /// Averages over the whole contact run lower than live peaks, so they
    /// get a lower scale to use more of the colour range.
    static let averageScaleMax = 50 * PressureUnit.kpaPerPsi

    var body: some View {
        Card(title: title) {
            HStack(alignment: .top, spacing: 12) {
                FootPressureMap(pressures: left, shoe: .left, peakLabel: peakLabel, emptyText: emptyText, scaleMax: scaleMax)
                FootPressureMap(pressures: right, shoe: .right, peakLabel: peakLabel, emptyText: emptyText, scaleMax: scaleMax)
            }
            .padding(.vertical, 4)

            legend

            if showsSensorValues {
                DisclosureGroup("Sensor values") {
                    ComparisonTable(rows: FootLayout.sites.indices.map { index in
                        ComparisonRow(
                            label: "\(index + 1). \(FootLayout.sites[index].name)",
                            left: Self.valueText(left, index),
                            right: Self.valueText(right, index)
                        )
                    })
                    .padding(.top, 4)
                }
                .font(.subheadline)
            }
        }
    }

    private var legend: some View {
        HStack(spacing: 8) {
            Text("0")
            Capsule()
                .fill(LinearGradient(gradient: PressureColorScale.gradient, startPoint: .leading, endPoint: .trailing))
                .frame(height: 8)
            Text("\(PressureUnit.psiText(scaleMax))+ psi")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .monospacedDigit()
    }

    private static func valueText(_ pressures: [Double?]?, _ index: Int) -> String {
        guard let pressures else { return "--" }
        guard let pressure = pressures[index] else { return "failed" }
        return PressureUnit.psiText(pressure)
    }

    /// Inverse-distance-weighted pressure over a coarse grid, as a bitmap the
    /// size of the outline's bounding box. Drawn with smooth scaling, the
    /// grid cells blend into a continuous map. Nil when every read failed.
    static func heatmap(pressures: [Double?], shoe: Shoe, scaleMax: Double, columns: Int = 42, rows: Int = 100) -> CGImage? {
        let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        let samples: [(x: Double, y: Double, value: Double)] = FootLayout.sites.indices.compactMap { index in
            guard let value = pressures[index] else { return nil }
            let site = FootLayout.sites[index]
            let p = FootLayout.point(x: site.x, y: site.y, shoe: shoe, in: unit)
            return (p.x, p.y, value)
        }
        guard !samples.isEmpty else { return nil }

        var pixels = [UInt8](repeating: 255, count: columns * rows * 4)
        for row in 0..<rows {
            let y = (Double(row) + 0.5) / Double(rows)
            for column in 0..<columns {
                let x = (Double(column) + 0.5) / Double(columns)
                var weighted = 0.0, totalWeight = 0.0
                for sample in samples {
                    // Distances in units of foot length, so x is scaled by
                    // the outline's width.
                    let dx = (x - sample.x) * FootLayout.aspectRatio
                    let dy = y - sample.y
                    let weight = 1 / max(dx * dx + dy * dy, 1e-6)
                    weighted += weight * sample.value
                    totalWeight += weight
                }
                let color = PressureColorScale.rgb(weighted / totalWeight / scaleMax)
                let offset = (row * columns + column) * 4
                pixels[offset] = UInt8(color.r * 255)
                pixels[offset + 1] = UInt8(color.g * 255)
                pixels[offset + 2] = UInt8(color.b * 255)
            }
        }

        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(
            width: columns,
            height: rows,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: columns * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }
}

/// One insole's map: sensor pressures interpolated across the foot, with
/// each sensor's real footprint drawn on top.
private struct FootPressureMap: View {
    /// kPa per site; nil while this shoe has nothing to show.
    let pressures: [Double?]?
    let shoe: Shoe
    let peakLabel: String
    let emptyText: String
    let scaleMax: Double

    var body: some View {
        VStack(spacing: 6) {
            Text(shoe.rawValue)
                .font(.subheadline.weight(.semibold))

            VStack(spacing: 0) {
                Text(peakValueText)
                    .font(.caption.weight(.semibold))
                Text(peakSiteText)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.8)

            Canvas { context, size in
                draw(in: &context, size: size)
            }
            .aspectRatio(FootLayout.aspectRatio, contentMode: .fit)
            .frame(maxWidth: .infinity, maxHeight: 380)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(shoe.rawValue) foot pressure map")
        .accessibilityValue("\(peakValueText), \(peakSiteText)")
    }

    private var peak: (index: Int, value: Double)? {
        pressures?.enumerated()
            .compactMap { index, value in value.map { (index, $0) } }
            .max { $0.1 < $1.1 }
            .map { (index: $0.0, value: $0.1) }
    }

    private var peakValueText: String {
        guard let peak else { return pressures == nil ? emptyText : "No readings" }
        return "\(peakLabel) \(PressureUnit.psiText(peak.value)) psi"
    }

    private var peakSiteText: String {
        peak.map { FootLayout.sites[$0.index].name } ?? " "
    }

    private func draw(in context: inout GraphicsContext, size: CGSize) {
        let rect = CGRect(origin: .zero, size: size)
        let outline = FootLayout.outlinePath(for: shoe, in: rect)

        if let pressures, let image = PressureMapCard.heatmap(pressures: pressures, shoe: shoe, scaleMax: scaleMax) {
            var clipped = context
            clipped.clip(to: outline)
            clipped.draw(Image(decorative: image, scale: 1).interpolation(.high), in: rect)
        } else {
            context.fill(outline, with: .color(.gray.opacity(0.2)))
        }
        context.stroke(outline, with: .color(.primary.opacity(0.4)), lineWidth: 1.5)

        // Each sensor's active area, to scale, so it's clear which parts of
        // the map are measured and which are interpolated.
        let mmToPoints = rect.height / FootLayout.lengthMm
        let markColor: Color = pressures == nil ? .secondary : .white
        for (index, site) in FootLayout.sites.enumerated() {
            let center = FootLayout.point(x: site.x, y: site.y, shoe: shoe, in: rect)
            let radius = site.diameterMm / 2 * mmToPoints
            let circle = Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
            if let pressures, pressures[index] == nil {
                context.fill(circle, with: .color(.gray))
            }
            context.stroke(circle, with: .color(markColor.opacity(0.85)), lineWidth: 1.2)
            context.draw(
                Text("\(index + 1)").font(.caption2.bold()).foregroundColor(markColor),
                at: center
            )
        }
    }
}

#Preview {
    // Sample pressures in kPa, sensor 1 first, converted to the newtons
    // the board would send.
    let pressures: [Double] = [434, 310, 341, 233, 155, 388, 620, 543, 186, 465, 279]
    let forces: [Double?] = zip(pressures, FootLayout.sites).map { $0 / 1000 * $1.areaMm2 }
    return ScrollView {
        VStack(spacing: 12) {
            PressureMapCard(leftForces: forces, rightForces: forces.enumerated().map { $0.offset == 3 ? nil : $0.element })
            PressureMapCard(leftForces: forces, rightForces: nil)
            PressureMapCard(
                left: pressures.map { $0 * 0.6 },
                right: nil,
                title: "Average stance pressure (psi)",
                peakLabel: "Highest",
                emptyText: "No data",
                showsSensorValues: false,
                scaleMax: PressureMapCard.averageScaleMax
            )
        }
        .padding()
    }
    .background(Color(uiColor: .systemGroupedBackground))
}
