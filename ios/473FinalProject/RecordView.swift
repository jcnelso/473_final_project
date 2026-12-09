import CoreLocation
import SwiftUI

/// Start, pause, and finish a run, with live stats and, outdoors, a live map.
struct RecordView: View {
    @ObservedObject var ble: BLEManager
    @ObservedObject var recorder: WorkoutRecorder
    @ObservedObject var store: WorkoutStore

    @State private var confirmingFinish = false
    @State private var isSaving = false
    @State private var savedWorkout: WorkoutDetail?
    @State private var saveNotice: String?
    /// Remembered between workouts.
    @AppStorage("workoutActivity") private var activity = WorkoutActivity.running
    /// Remembered between workouts. Indoors there's no GPS or map, and
    /// distance comes from the shoes.
    @AppStorage("workoutIndoor") private var indoor = false

    /// While recording, whatever the workout started with; otherwise the
    /// toggle.
    private var isIndoor: Bool { recorder.isActive ? recorder.indoor : indoor }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if isIndoor {
                    badges
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Spacer(minLength: 0)
                } else {
                    RouteMapView(segments: recorder.segments, followsUser: true)
                        .ignoresSafeArea(edges: .horizontal)
                        .overlay(alignment: .topLeading) { badges }
                }

                VStack(spacing: 16) {
                    if let warning = locationWarning {
                        Text(warning)
                            .font(.footnote)
                            .foregroundStyle(.orange)
                            .multilineTextAlignment(.center)
                    }

                    LiveStats(left: ble.left, right: ble.right, recorder: recorder)

                    controls

                    if let saveNotice {
                        Text(saveNotice)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                }
                .padding(20)
                .background(Color(uiColor: .systemGroupedBackground))
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .onAppear { recorder.requestLocationPermission() }
            .confirmationDialog("Finish this \(recorder.activity.noun)?", isPresented: $confirmingFinish, titleVisibility: .visible) {
                Button("Save \(recorder.activity.label)") { save() }
                Button("Discard \(recorder.activity.label)", role: .destructive) { recorder.discard() }
                Button("Keep Going", role: .cancel) {}
            }
            .sheet(item: $savedWorkout) { workout in
                NavigationStack {
                    WorkoutDetailView(workout: workout)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Done") { savedWorkout = nil }
                            }
                        }
                }
            }
        }
    }

    private var badges: some View {
        HStack(spacing: 6) {
            ShoeBadge(connection: ble.left)
            ShoeBadge(connection: ble.right)
            if recorder.isActive && !recorder.indoor {
                Badge(
                    text: recorder.hasGPSFix ? "GPS" : "No GPS",
                    systemImage: "location.fill",
                    ok: recorder.hasGPSFix
                )
            }
        }
        .padding(10)
    }

    private var title: String {
        let label = recorder.activity.label(indoor: recorder.indoor)
        switch recorder.state {
        case .idle: return "Record Workout"
        case .recording: return "Recording \(label)"
        case .paused: return "\(label) Paused"
        }
    }

    private var locationWarning: String? {
        guard !isIndoor else { return nil }
        switch recorder.authorization {
        case .denied, .restricted:
            return "Location access is off, so this workout won't have a map, distance, or pace. Turn it on in Settings."
        default:
            return nil
        }
    }

    @ViewBuilder
    private var controls: some View {
        switch recorder.state {
        case .idle:
            VStack(spacing: 12) {
                Picker("Activity", selection: $activity) {
                    ForEach(WorkoutActivity.allCases) { activity in
                        Label(activity.label, systemImage: activity.systemImage).tag(activity)
                    }
                }
                .pickerStyle(.segmented)

                Picker("Location", selection: $indoor) {
                    Label("Outdoor", systemImage: "sun.max").tag(false)
                    Label("Indoor", systemImage: "house").tag(true)
                }
                .pickerStyle(.segmented)

                Button {
                    saveNotice = nil
                    recorder.start(activity, indoor: indoor)
                } label: {
                    Label("Start \(activity.label(indoor: indoor))", systemImage: "play.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(isSaving)
            }
        case .recording, .paused:
            HStack(spacing: 12) {
                if recorder.state == .recording {
                    Button {
                        recorder.pause()
                    } label: {
                        Label("Pause", systemImage: "pause.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                } else {
                    Button {
                        recorder.resume()
                    } label: {
                        Label("Resume", systemImage: "play.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                }

                Button {
                    confirmingFinish = true
                } label: {
                    Label("Finish", systemImage: "stop.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(.red)
            }
            .controlSize(.large)
        }
    }

    private func save() {
        guard let upload = recorder.finish() else {
            saveNotice = "Nothing was recorded."
            return
        }
        isSaving = true
        saveNotice = "Saving…"
        Task {
            if let detail = await store.save(upload) {
                saveNotice = nil
                savedWorkout = detail
            } else {
                saveNotice = "Saved on this phone. It will upload from History once the server is reachable."
                    + (store.errorMessage.map { "\n\($0)" } ?? "")
            }
            isSaving = false
        }
    }
}

/// Time, distance, pace, cadence, and steps while recording.
private struct LiveStats: View {
    @ObservedObject var left: ShoeConnection
    @ObservedObject var right: ShoeConnection
    @ObservedObject var recorder: WorkoutRecorder

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let seconds = recorder.movingSeconds(at: context.date)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                Stat(label: "Time", value: RunFormat.duration(seconds))
                Stat(label: "Distance", value: RunFormat.distance(recorder.distanceM))
                Stat(label: "Avg pace", value: RunFormat.pace(seconds: seconds, meters: recorder.distanceM))
                Stat(label: "Cadence", value: RunFormat.cadence(liveCadence))
            }
        }
    }

    /// Runner's cadence (both feet) from the latest packets.
    private var liveCadence: Double? {
        var perFoot: [Double] = []
        for shoe in [left, right] where shoe.status == .streaming {
            if let cadence = shoe.latestPacket?.cadenceSpm, cadence > 0 {
                perFoot.append(Double(cadence))
            }
        }
        guard !perFoot.isEmpty else { return nil }
        let mean = perFoot.reduce(0, +) / Double(perFoot.count)
        return SensorPacket.cadenceIsPerFoot ? mean * 2 : mean
    }
}

struct Stat: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title2.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }
}

private struct ShoeBadge: View {
    @ObservedObject var connection: ShoeConnection

    var body: some View {
        Badge(
            text: connection.shoe.rawValue,
            systemImage: connection.status == .streaming ? "shoeprints.fill" : "antenna.radiowaves.left.and.right.slash",
            ok: connection.status == .streaming
        )
    }
}

private struct Badge: View {
    let text: String
    let systemImage: String
    let ok: Bool

    var body: some View {
        Label(text, systemImage: systemImage)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .foregroundStyle(ok ? Color.primary : Color.orange)
            .background(.regularMaterial, in: Capsule())
    }
}
