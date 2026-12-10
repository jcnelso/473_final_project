import CoreLocation
import Foundation

/// A GPS fix in a recorded run. A new segment starts after each pause; the
/// map and distance don't join segments.
struct RoutePoint: Codable, Equatable {
    var segment: Int
    /// Seconds of moving time.
    var t: Double
    var lat: Double
    var lon: Double

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: lat, longitude: lon)
    }
}

/// Running or walking. Walks get their own suggestions and impact baseline
/// on the server (backend/app/analysis.py).
enum WorkoutActivity: String, Codable, CaseIterable, Identifiable {
    case running, walking

    var id: Self { self }

    /// "Run" / "Walk"
    var label: String {
        switch self {
        case .running: return "Run"
        case .walking: return "Walk"
        }
    }

    /// "run" / "walk", for use mid-sentence.
    var noun: String { label.lowercased() }

    /// "Indoor Run" / "Run"
    func label(indoor: Bool) -> String {
        indoor ? "Indoor \(label)" : label
    }

    var systemImage: String {
        switch self {
        case .running: return "figure.run"
        case .walking: return "figure.walk"
        }
    }
}

/// Each FSR's mean stance pressure in kPa for one workout, sensor 1 first
/// (StancePressureAverage). A foot is nil when it had too little data.
struct FootPressures: Codable, Equatable {
    var left: [Double?]?
    var right: [Double?]?
}

/// What the phone uploads when a run finishes, and keeps on disk until the
/// upload succeeds. The server works out the summary from it.
struct WorkoutUpload: Codable, Identifiable, Equatable {
    /// Lets the server ignore a repeated upload of the same run.
    var clientId: String
    var activity: WorkoutActivity
    /// Treadmill or indoor track: no route, and the distance comes from the
    /// shoes' stride lengths (imuDistanceM).
    var indoor: Bool
    /// Set only on indoor workouts.
    var imuDistanceM: Double?
    var startedAt: Date
    var endedAt: Date
    var movingSeconds: Double
    var route: [RoutePoint]
    var steps: [StepSample]
    /// Nil when neither foot had enough data.
    var pressureKpa: FootPressures?

    var id: String { clientId }

    /// Same rule as the server's: pauses aren't counted.
    var distanceM: Double {
        if indoor { return imuDistanceM ?? 0 }
        return zip(route, route.dropFirst()).reduce(0) { total, pair in
            guard pair.0.segment == pair.1.segment else { return total }
            let a = CLLocation(latitude: pair.0.lat, longitude: pair.0.lon)
            let b = CLLocation(latitude: pair.1.lat, longitude: pair.1.lon)
            return total + a.distance(from: b)
        }
    }
}

extension WorkoutUpload {
    /// Runs saved on the phone before walks or indoor mode existed have no
    /// activity or indoor flag.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        clientId = try container.decode(String.self, forKey: .clientId)
        activity = try container.decodeIfPresent(WorkoutActivity.self, forKey: .activity) ?? .running
        indoor = try container.decodeIfPresent(Bool.self, forKey: .indoor) ?? false
        imuDistanceM = try container.decodeIfPresent(Double.self, forKey: .imuDistanceM)
        startedAt = try container.decode(Date.self, forKey: .startedAt)
        endedAt = try container.decode(Date.self, forKey: .endedAt)
        movingSeconds = try container.decode(Double.self, forKey: .movingSeconds)
        route = try container.decode([RoutePoint].self, forKey: .route)
        steps = try container.decode([StepSample].self, forKey: .steps)
        pressureKpa = try container.decodeIfPresent(FootPressures.self, forKey: .pressureKpa)
    }
}

/// A row in the history list.
struct WorkoutSummary: Decodable, Identifiable, Equatable {
    let id: Int
    let clientId: String
    let activity: WorkoutActivity
    let indoor: Bool
    let startedAt: Date
    let endedAt: Date
    let movingSeconds: Double
    /// From GPS outdoors, from the shoes' stride lengths indoors.
    let distanceM: Double
    /// Nil on runs too short for GPS pace to mean anything.
    let paceSPerKm: Double?
    let stepCount: Int
    let cadenceSpm: Double?
}

/// A run with its route and summary.
struct WorkoutDetail: Decodable, Identifiable {
    let summary: WorkoutSummary
    /// Segments of [latitude, longitude] pairs.
    let route: [[[Double]]]
    let analysis: WorkoutAnalysis
    /// Nil for workouts recorded before the average map existed, or
    /// without enough pressure data.
    let pressureKpa: FootPressures?

    var id: Int { summary.id }
    
    var routeSegments: [[CLLocationCoordinate2D]] {
        route.map { segment in
            segment.compactMap { pair in
                pair.count == 2 ? CLLocationCoordinate2D(latitude: pair[0], longitude: pair[1]) : nil
            }
        }
    }

    private enum CodingKeys: String, CodingKey {
        case route, analysis, pressureKpa
    }

    init(from decoder: Decoder) throws {
        summary = try WorkoutSummary(from: decoder)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        route = try container.decode([[[Double]]].self, forKey: .route)
        analysis = try container.decode(WorkoutAnalysis.self, forKey: .analysis)
        pressureKpa = try container.decodeIfPresent(FootPressures.self, forKey: .pressureKpa)
    }
}

/// The server's summary of a run (backend/app/analysis.py). Impact is only
/// ever relative to the runner's baseline, and strike only a pattern.
struct WorkoutAnalysis: Decodable {
    enum StrikePattern: String, Decodable {
        case heel, midfoot, forefoot

        var label: String {
            switch self {
            case .heel: return "Heel"
            case .midfoot: return "Midfoot"
            case .forefoot: return "Forefoot"
            }
        }
    }

    struct Strike: Decodable {
        let pattern: StrikePattern?
        let heelPct: Double?
        let midfootPct: Double?
        let forefootPct: Double?
    }

    /// Averages for the whole run or for one foot. Nil when there were too
    /// few steps.
    struct Metrics: Decodable {
        let stepCount: Int
        let impactVsBaselinePct: Double?
        let contactMs: Double?
        let swingSpeedDps: Double?
        let strideLengthCm: Double?
        let strike: Strike
    }

    struct Suggestion: Decodable, Identifiable {
        let id: String
        let text: String
    }

    let overall: Metrics
    /// Steps per minute, both feet.
    let cadenceSpm: Double?
    /// False on a first run, which sets the baseline.
    let hasBaseline: Bool
    let left: Metrics?
    let right: Metrics?
    let suggestions: [Suggestion]

    private enum CodingKeys: String, CodingKey {
        case cadenceSpm, hasBaseline, feet, suggestions
    }

    private enum FootKeys: String, CodingKey {
        case left, right
    }

    init(from decoder: Decoder) throws {
        overall = try Metrics(from: decoder)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        cadenceSpm = try container.decodeIfPresent(Double.self, forKey: .cadenceSpm)
        hasBaseline = try container.decode(Bool.self, forKey: .hasBaseline)
        suggestions = try container.decode([Suggestion].self, forKey: .suggestions)
        let feet = try container.nestedContainer(keyedBy: FootKeys.self, forKey: .feet)
        left = try feet.decodeIfPresent(Metrics.self, forKey: .left)
        right = try feet.decodeIfPresent(Metrics.self, forKey: .right)
    }
}

/// Distance, pace, and time as shown in the app. Miles outside metric locales.
enum RunFormat {
    private static var usesMiles: Bool {
        Locale.current.measurementSystem != .metric
    }

    private static var unitMeters: Double { usesMiles ? 1609.344 : 1000 }
    private static var unitLabel: String { usesMiles ? "mi" : "km" }

    static func distance(_ meters: Double) -> String {
        String(format: "%.2f %@", meters / unitMeters, unitLabel)
    }

    /// "8:15 /mi", or "--" when there's no pace.
    static func pace(secondsPerKm: Double?) -> String {
        guard let secondsPerKm, secondsPerKm.isFinite, secondsPerKm > 0 else { return "--" }
        let perUnit = Int((secondsPerKm * unitMeters / 1000).rounded())
        return String(format: "%d:%02d /%@", perUnit / 60, perUnit % 60, unitLabel)
    }

    /// Pace from a time and distance; nil below 50 m, like the server.
    static func pace(seconds: Double, meters: Double) -> String {
        pace(secondsPerKm: meters >= 50 ? seconds / (meters / 1000) : nil)
    }

    /// "1:02:03" or "12:03".
    static func duration(_ seconds: Double) -> String {
        let total = Int(seconds.rounded(.down))
        let h = total / 3600, m = total / 60 % 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    static func cadence(_ spm: Double?) -> String {
        spm.map { "\(Int($0.rounded())) spm" } ?? "--"
    }

    /// "6.5 mph" from a pace, or "--" when there's no pace.
    static func speed(secondsPerKm: Double?) -> String {
        guard let secondsPerKm, secondsPerKm.isFinite, secondsPerKm > 0 else { return "--" }
        return speedMph(metersPerSecond: 1000 / secondsPerKm)
    }

    static func speedMph(metersPerSecond: Double) -> String {
        String(format: "%.1f mph", metersPerSecond * 3600 / 1609.344)
    }

    /// "45.3 in"
    static func strideInches(cm: Double) -> String {
        String(format: "%.1f in", cm / 2.54)
    }

    /// "+12% vs baseline"
    static func impact(_ pct: Double?, hasBaseline: Bool) -> String {
        guard hasBaseline else { return "Baseline set" }
        guard let pct else { return "--" }
        let rounded = Int(pct.rounded())
        if rounded == 0 { return "Same as baseline" }
        return "\(rounded > 0 ? "+" : "−")\(abs(rounded))% vs baseline"
    }
}
