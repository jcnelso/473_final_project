import Combine
import CoreLocation
import Foundation

/// Records a run: GPS route, moving time, and one StepSample per foot-down
/// from each connected shoe. Recording carries on with the screen locked
/// (location and bluetooth-central background modes).
///
/// Indoors there's no GPS: distance is added up from each shoe's total
/// distance, which the board advances by each stride its IMU measures.
///
/// Like BLEManager, everything here runs on the main queue: CoreLocation and
/// CoreBluetooth both call back on it.
final class WorkoutRecorder: NSObject, ObservableObject {
    enum State: Equatable {
        case idle, recording, paused
    }

    /// Fixes less accurate than this, or older than maxFixAge, are dropped.
    private static let maxHorizontalAccuracyM = 25.0
    private static let maxFixAge: TimeInterval = 10
    /// Faster than this between fixes is a GPS jump, not running.
    private static let maxSpeedMps = 12.0
    /// A bigger jump in a shoe's total distance between two packets isn't a
    /// stride (or two, if a packet was lost), so it's ignored. In 0.1 m.
    private static let maxDistanceStepDm: UInt16 = 60

    @Published private(set) var state = State.idle
    /// Set when recording starts; fixed until it finishes.
    @Published private(set) var activity = WorkoutActivity.running
    /// Set when recording starts; fixed until it finishes.
    @Published private(set) var indoor = false
    @Published private(set) var authorization: CLAuthorizationStatus
    @Published private(set) var distanceM = 0.0
    /// The route so far, for the live map. One array per segment.
    @Published private(set) var segments: [[CLLocationCoordinate2D]] = []
    @Published private(set) var stepCount = 0
    /// Whether a usable GPS fix has arrived in the last few seconds.
    @Published private(set) var hasGPSFix = false

    private let location = CLLocationManager()
    private var startedAt: Date?
    /// Moving time from segments that have ended.
    private var finishedSegmentsSeconds: TimeInterval = 0
    /// When the current segment started; nil while paused.
    private var segmentStart: Date?
    private var route: [RoutePoint] = []
    private var steps: [StepSample] = []
    private var trackers = [Shoe: StepTracker]()
    /// For the workout's average pressure map. Packets while paused aren't
    /// counted, since only recording packets reach it.
    private var pressureAverages = [Shoe: StancePressureAverage]()
    private var connections: [ShoeConnection] = []
    /// Each shoe's total distance at its last packet, for indoor distance.
    /// Nil until the first packet after starting, resuming or reconnecting.
    private var lastTotalDistanceDm = [Shoe: UInt16]()
    private var lastFix: CLLocation?
    private var fixWatchdog: AnyCancellable?

    override init() {
        authorization = location.authorizationStatus
        super.init()
        location.delegate = self
        location.activityType = .fitness
        location.desiredAccuracy = kCLLocationAccuracyBest
        location.distanceFilter = 3
        location.pausesLocationUpdatesAutomatically = false
        location.allowsBackgroundLocationUpdates = true
        location.showsBackgroundLocationIndicator = true
    }

    /// Starts listening to both shoes' packets. Call once.
    func attach(_ ble: BLEManager) {
        connections = [ble.left, ble.right]
        for connection in connections {
            let shoe = connection.shoe
            trackers[shoe] = StepTracker(foot: shoe == .left ? .left : .right)
            connection.streamHandler = { [weak self] event in
                self?.handle(event, from: shoe)
            }
        }
    }

    /// Asks for location permission if it hasn't been asked yet.
    func requestLocationPermission() {
        if authorization == .notDetermined {
            location.requestWhenInUseAuthorization()
        }
    }

    var isActive: Bool { state != .idle }

    /// Seconds spent recording, not counting pauses.
    func movingSeconds(at now: Date = Date()) -> TimeInterval {
        finishedSegmentsSeconds + (segmentStart.map { now.timeIntervalSince($0) } ?? 0)
    }

    // Controls

    func start(_ activity: WorkoutActivity, indoor: Bool) {
        guard state == .idle else { return }
        resetRun()
        self.activity = activity
        self.indoor = indoor
        startedAt = Date()
        state = .recording
        beginSegment()
        guard !indoor else { return }
        location.startUpdatingLocation()
        fixWatchdog = Timer.publish(every: 2, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] now in self?.checkFix(now) }
    }

    func pause() {
        guard state == .recording, let start = segmentStart else { return }
        finishedSegmentsSeconds += Date().timeIntervalSince(start)
        segmentStart = nil
        state = .paused
        // Steps that straddle the pause would carry paused-time values, and
        // distance walked while paused isn't counted.
        resetTrackers()
    }

    func resume() {
        guard state == .paused else { return }
        state = .recording
        beginSegment()
    }

    /// Ends the run and returns it for saving. Nil if nothing was recorded.
    func finish() -> WorkoutUpload? {
        guard state != .idle, let startedAt else { return nil }
        let now = Date()
        let moving = movingSeconds(at: now)
        let left = pressureAverages[.left]?.averagesKpa
        let right = pressureAverages[.right]?.averagesKpa
        let upload = WorkoutUpload(
            clientId: UUID().uuidString,
            activity: activity,
            indoor: indoor,
            imuDistanceM: indoor ? distanceM : nil,
            startedAt: startedAt,
            endedAt: now,
            movingSeconds: moving,
            route: indoor ? [] : route,
            steps: steps,
            pressureKpa: left == nil && right == nil ? nil : FootPressures(left: left, right: right)
        )
        stop()
        return moving >= 1 ? upload : nil
    }

    /// Ends the run without keeping it.
    func discard() {
        stop()
    }

    private func stop() {
        location.stopUpdatingLocation()
        fixWatchdog = nil
        state = .idle
        resetRun()
    }

    private func resetRun() {
        startedAt = nil
        finishedSegmentsSeconds = 0
        segmentStart = nil
        route = []
        steps = []
        pressureAverages = [:]
        segments = []
        distanceM = 0
        stepCount = 0
        lastFix = nil
        hasGPSFix = false
        resetTrackers()
    }

    private func resetTrackers() {
        for shoe in trackers.keys {
            trackers[shoe]?.reset()
        }
        lastTotalDistanceDm = [:]
    }

    private func beginSegment() {
        segmentStart = Date()
        segments.append([])
        lastFix = nil
    }

    // Data

    private func handle(_ event: ShoeConnection.StreamEvent, from shoe: Shoe) {
        switch event {
        case .restarted:
            trackers[shoe]?.reset()
            lastTotalDistanceDm[shoe] = nil
        case .packet(let packet):
            guard state == .recording else { return }
            if indoor {
                addIMUDistance(packet, from: shoe)
            }
            pressureAverages[shoe, default: StancePressureAverage()].add(packet)
            if let step = trackers[shoe]?.add(packet, at: movingSeconds()) {
                steps.append(step)
                stepCount = steps.count
            }
        }
    }

    /// Each shoe's total distance covers the whole route (a stride is one
    /// foot's full cycle), so with both shoes streaming each one's progress
    /// counts half, and with one shoe it counts in full.
    private func addIMUDistance(_ packet: SensorPacket, from shoe: Shoe) {
        defer { lastTotalDistanceDm[shoe] = packet.totalDistanceDm }
        guard let last = lastTotalDistanceDm[shoe] else { return }
        // Wrapping subtraction, since the total wraps to 0 after 6553.5 m.
        let deltaDm = packet.totalDistanceDm &- last
        guard deltaDm > 0, deltaDm <= Self.maxDistanceStepDm else { return }
        let streaming = max(connections.filter { $0.status == .streaming }.count, 1)
        distanceM += Double(deltaDm) / 10 / Double(streaming)
    }

    private func add(_ fix: CLLocation) {
        guard state == .recording, let segmentStart,
              fix.horizontalAccuracy >= 0, fix.horizontalAccuracy <= Self.maxHorizontalAccuracyM,
              fix.timestamp >= segmentStart,
              -fix.timestamp.timeIntervalSinceNow <= Self.maxFixAge
        else { return }

        if let lastFix {
            let meters = fix.distance(from: lastFix)
            let seconds = fix.timestamp.timeIntervalSince(lastFix.timestamp)
            guard seconds > 0, meters / seconds <= Self.maxSpeedMps else { return }
            distanceM += meters
        }
        lastFix = fix
        hasGPSFix = true
        route.append(RoutePoint(
            segment: segments.count - 1,
            t: movingSeconds(at: fix.timestamp),
            lat: fix.coordinate.latitude,
            lon: fix.coordinate.longitude
        ))
        segments[segments.count - 1].append(fix.coordinate)
    }

    private func checkFix(_ now: Date) {
        let fresh = lastFix.map { now.timeIntervalSince($0.timestamp) < 10 } ?? false
        if hasGPSFix != fresh {
            hasGPSFix = fresh
        }
    }
}

extension WorkoutRecorder: CLLocationManagerDelegate {
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        authorization = manager.authorizationStatus
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        locations.forEach(add)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // kCLErrorLocationUnknown is temporary; CoreLocation keeps trying.
    }
}
