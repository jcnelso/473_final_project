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

    var areaIn2: Double {
        let radius = diameterMm / 2
        return .pi * radius * radius / FootLayout.mm2PerIn2
    }
}

/// Where the sensors sit on the insole and the outline drawn around them.
/// Positions are estimates from the sensor names; adjust x/y here if the map
/// doesn't line up with the real insole.
enum FootLayout {
    static let mm2PerIn2 = 645.16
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

    /// N/in² for each sensor; nil where the ADC read failed.
    static func pressures(fromForces forces: [Double?]) -> [Double?] {
        sites.indices.map { index in
            guard index < forces.count, let force = forces[index] else { return nil }
            return force / sites[index].areaIn2
        }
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

/// Live pressure maps of both insoles side by side, with one shared legend.
struct PressureMapCard: View {
    /// Force in newtons per FSR for each shoe, as in
    /// SensorPacket.fsrReadings; nil while that shoe has sent nothing.
    let left: [Double?]?
    let right: [Double?]?

    /// Pressure shown fully red. Running forefoot peaks are around
    /// 200–400 N/in².
    static let scaleMax = 500.0

    var body: some View {
        Card(title: "Pressure (N/in²)") {
            HStack(alignment: .top, spacing: 12) {
                FootPressureMap(readings: left, shoe: .left)
                FootPressureMap(readings: right, shoe: .right)
            }
            .padding(.vertical, 4)

            legend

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

    private var legend: some View {
        HStack(spacing: 8) {
            Text("0")
            Capsule()
                .fill(LinearGradient(gradient: PressureColorScale.gradient, startPoint: .leading, endPoint: .trailing))
                .frame(height: 8)
            Text("\(Int(Self.scaleMax))+ N/in²")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .monospacedDigit()
    }

    private static func valueText(_ readings: [Double?]?, _ index: Int) -> String {
        guard let readings else { return "--" }
        guard let pressure = FootLayout.pressures(fromForces: readings)[index] else { return "failed" }
        return String(format: "%.0f", pressure)
    }

    /// Inverse-distance-weighted pressure over a coarse grid, as a bitmap the
    /// size of the outline's bounding box. Drawn with smooth scaling, the
    /// grid cells blend into a continuous map. Nil when every read failed.
    static func heatmap(pressures: [Double?], shoe: Shoe, columns: Int = 42, rows: Int = 100) -> CGImage? {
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
    /// Nil while this shoe has sent nothing.
    let readings: [Double?]?
    let shoe: Shoe

    private var pressures: [Double?]? { readings.map(FootLayout.pressures(fromForces:)) }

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
        guard let peak else { return readings == nil ? "Not connected" : "No readings" }
        return "Peak \(Int(peak.value.rounded())) N/in²"
    }

    private var peakSiteText: String {
        peak.map { FootLayout.sites[$0.index].name } ?? " "
    }

    private func draw(in context: inout GraphicsContext, size: CGSize) {
        let rect = CGRect(origin: .zero, size: size)
        let outline = FootLayout.outlinePath(for: shoe, in: rect)

        if let pressures, let image = PressureMapCard.heatmap(pressures: pressures, shoe: shoe) {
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
    // Sample pressures in N/in², sensor 1 first, converted to the newtons
    // the board would send.
    let pressures: [Double] = [280, 200, 220, 150, 100, 250, 400, 350, 120, 300, 180]
    let forces: [Double?] = zip(pressures, FootLayout.sites).map { $0 * $1.areaIn2 }
    return ScrollView {
        VStack(spacing: 12) {
            PressureMapCard(left: forces, right: forces.enumerated().map { $0.offset == 3 ? nil : $0.element })
            PressureMapCard(left: forces, right: nil)
        }
        .padding()
    }
    .background(Color(uiColor: .systemGroupedBackground))
}
