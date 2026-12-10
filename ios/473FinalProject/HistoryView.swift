import SwiftUI

/// Past runs and walks, newest first, plus any still waiting to upload.
struct HistoryView: View {
    @ObservedObject var store: WorkoutStore
    let canSignOut: Bool

    @State private var showingHelp = false
    @State private var discarding: WorkoutUpload?

    var body: some View {
        NavigationStack {
            List {
                if let error = store.errorMessage {
                    Section {
                        Text(error)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }

                if !store.pending.isEmpty {
                    Section {
                        ForEach(store.pending) { workout in
                            WorkoutRow(
                                activity: workout.activity,
                                indoor: workout.indoor,
                                date: workout.startedAt,
                                distanceM: workout.distanceM,
                                movingSeconds: workout.movingSeconds,
                                pace: RunFormat.pace(seconds: workout.movingSeconds, meters: workout.distanceM)
                            )
                            .swipeActions {
                                Button("Discard", role: .destructive) { discarding = workout }
                            }
                        }
                    } header: {
                        Text("Waiting to upload")
                    } footer: {
                        Text("These workouts are saved on this phone. Pull to refresh once the server is reachable.")
                    }
                }

                Section {
                    ForEach(store.workouts) { workout in
                        NavigationLink {
                            WorkoutLoader(store: store, summary: workout)
                        } label: {
                            WorkoutRow(
                                activity: workout.activity,
                                indoor: workout.indoor,
                                date: workout.startedAt,
                                distanceM: workout.distanceM,
                                movingSeconds: workout.movingSeconds,
                                pace: RunFormat.pace(secondsPerKm: workout.paceSPerKm)
                            )
                        }
                    }
                    .onDelete { offsets in
                        let doomed = offsets.map { store.workouts[$0] }
                        Task {
                            for workout in doomed {
                                await store.delete(workout)
                            }
                        }
                    }
                } footer: {
                    if store.workouts.isEmpty && store.pending.isEmpty && !store.isLoading {
                        Text("No workouts yet. Record one from the Record Workout tab.")
                    }
                }
            }
            .overlay {
                if store.isLoading && store.workouts.isEmpty {
                    ProgressView()
                }
            }
            .refreshable { await store.refresh() }
            .task { await store.refresh() }
            .navigationTitle("History")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        showingHelp = true
                    } label: {
                        Label("About your summary", systemImage: "questionmark.circle")
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    SignOutButton(enabled: canSignOut)
                }
            }
            .sheet(isPresented: $showingHelp) {
                SummaryHelpView()
            }
            .confirmationDialog(
                "Discard this \(discarding?.activity.noun ?? "workout")? It hasn't been uploaded, so it can't be recovered.",
                isPresented: Binding(get: { discarding != nil }, set: { if !$0 { discarding = nil } }),
                titleVisibility: .visible
            ) {
                Button("Discard", role: .destructive) {
                    if let discarding { store.discardPending(discarding) }
                }
            }
        }
    }
}

private struct WorkoutRow: View {
    let activity: WorkoutActivity
    let indoor: Bool
    let date: Date
    let distanceM: Double
    let movingSeconds: Double
    let pace: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label {
                Text(date, format: .dateTime.weekday(.wide).month().day().hour().minute())
            } icon: {
                Image(systemName: activity.systemImage)
                    .foregroundStyle(.tint)
                    .accessibilityLabel(activity.label(indoor: indoor))
            }
            .font(.headline)
            HStack(spacing: 16) {
                if indoor {
                    Label("Indoor", systemImage: "house")
                        .labelStyle(.titleAndIcon)
                        .accessibilityHidden(true)
                }
                Text(RunFormat.distance(distanceM))
                Text(RunFormat.duration(movingSeconds))
                Text(pace)
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .monospacedDigit()
        }
        .padding(.vertical, 2)
    }
}

/// Fetches a run's route and summary, then shows it.
private struct WorkoutLoader: View {
    let store: WorkoutStore
    let summary: WorkoutSummary

    @State private var detail: WorkoutDetail?
    @State private var error: String?

    var body: some View {
        Group {
            if let detail {
                WorkoutDetailView(workout: detail)
            } else if let error {
                VStack(spacing: 12) {
                    Text(error)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button("Try Again") { Task { await load() } }
                }
                .padding()
            } else {
                ProgressView()
            }
        }
        .task { await load() }
    }

    private func load() async {
        error = nil
        do {
            detail = try await store.detail(for: summary)
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// One run or walk: map, totals, form averages, left/right comparison, suggestions.
struct WorkoutDetailView: View {
    let workout: WorkoutDetail
    @State private var showingHelp = false

    private var summary: WorkoutSummary { workout.summary }
    private var analysis: WorkoutAnalysis { workout.analysis }

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                if !summary.indoor, workout.routeSegments.contains(where: { !$0.isEmpty }) {
                    RouteMapView(segments: workout.routeSegments)
                        .frame(height: 260)
                        .clipShape(RoundedRectangle(cornerRadius: 18))
                }

                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                    Stat(label: "Distance", value: RunFormat.distance(summary.distanceM))
                    Stat(label: "Moving time", value: RunFormat.duration(summary.movingSeconds))
                    Stat(label: "Avg pace", value: RunFormat.pace(secondsPerKm: summary.paceSPerKm))
                    Stat(label: "Avg speed", value: RunFormat.speed(secondsPerKm: summary.paceSPerKm))
                    Stat(label: "Avg cadence", value: RunFormat.cadence(analysis.cadenceSpm))
                }

                suggestions

                Card(title: "Form") {
                    FormReadings(metrics: analysis.overall, hasBaseline: analysis.hasBaseline)
                    Reading(label: "Steps", value: "\(summary.stepCount)")
                }

                if let pressure = workout.pressureKpa, pressure.left != nil || pressure.right != nil {
                    PressureMapCard(
                        left: pressure.left,
                        right: pressure.right,
                        title: "Average stance pressure (psi)",
                        peakLabel: "Highest",
                        emptyText: "No data",
                        showsSensorValues: false,
                        scaleMax: PressureMapCard.averageScaleMax
                    )
                }

                if analysis.left != nil || analysis.right != nil {
                    FootComparison(left: analysis.left, right: analysis.right, hasBaseline: analysis.hasBaseline)
                }
            }
            .padding(20)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle(Text("\(summary.activity.label(indoor: summary.indoor)) · ") + Text(summary.startedAt, format: .dateTime.month().day().hour().minute()))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    showingHelp = true
                } label: {
                    Label("About your summary", systemImage: "questionmark.circle")
                }
            }
        }
        .sheet(isPresented: $showingHelp) {
            SummaryHelpView()
        }
    }

    private var noun: String { summary.activity.noun }

    /// R7 and W7 ("looks good") and W3 (heel-first walking) are positive
    /// feedback rather than cues.
    private func isAllGood(_ suggestion: WorkoutAnalysis.Suggestion) -> Bool {
        ["R7", "W7", "W3"].contains(suggestion.id)
    }

    @ViewBuilder
    private var suggestions: some View {
        if !analysis.suggestions.isEmpty {
            Card(title: "Suggestions") {
                ForEach(analysis.suggestions) { suggestion in
                    Label {
                        Text(suggestion.text)
                            .fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: isAllGood(suggestion) ? "checkmark.circle.fill" : "lightbulb.fill")
                            .foregroundStyle(isAllGood(suggestion) ? .green : .yellow)
                    }
                    .font(.subheadline)
                }
            }
        } else {
            // No rule fired: say so rather than leave the card out, so a run
            // never ends without feedback.
            Card(title: "Suggestions") {
                Text(analysis.hasBaseline
                    ? "No form issues stood out on this \(noun). Keep it up."
                    : "No form issues stood out on this \(noun). It also sets your impact baseline for \(noun)s, so suggestions that compare impact start from your next \(noun).")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct FormReadings: View {
    let metrics: WorkoutAnalysis.Metrics
    let hasBaseline: Bool

    var body: some View {
        Reading(label: "Strike pattern", value: strike)
        Reading(label: "Impact", value: RunFormat.impact(metrics.impactVsBaselinePct, hasBaseline: hasBaseline))
        Reading(label: "Contact time", value: metrics.contactMs.map { "\(Int($0.rounded())) ms" } ?? "--")
        Reading(label: "Swing speed", value: metrics.swingSpeedDps.map { "\(Int($0.rounded())) °/s" } ?? "--")
        Reading(label: "Stride length", value: metrics.strideLengthCm.map { RunFormat.strideInches(cm: $0) } ?? "--")
    }

    private var strike: String {
        let s = metrics.strike
        guard let pattern = s.pattern else { return "--" }
        let pct: Double?
        switch pattern {
        case .heel: pct = s.heelPct
        case .midfoot: pct = s.midfootPct
        case .forefoot: pct = s.forefootPct
        }
        return pct.map { "\(pattern.label) (\(Int($0.rounded()))% of steps)" } ?? pattern.label
    }
}

private struct FootComparison: View {
    let left: WorkoutAnalysis.Metrics?
    let right: WorkoutAnalysis.Metrics?
    let hasBaseline: Bool

    var body: some View {
        Card(title: "Left vs right") {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                GridRow {
                    Text("")
                    Text("Left").font(.subheadline.weight(.semibold))
                    Text("Right").font(.subheadline.weight(.semibold))
                }
                row("Strike") { $0.strike.pattern?.label }
                row("Impact") { m in
                    guard hasBaseline, let pct = m.impactVsBaselinePct else { return nil }
                    let rounded = Int(pct.rounded())
                    return rounded == 0 ? "±0%" : "\(rounded > 0 ? "+" : "−")\(abs(rounded))%"
                }
                row("Contact") { $0.contactMs.map { "\(Int($0.rounded())) ms" } }
                row("Swing") { $0.swingSpeedDps.map { "\(Int($0.rounded())) °/s" } }
                row("Stride") { $0.strideLengthCm.map { RunFormat.strideInches(cm: $0) } }
                row("Steps") { "\($0.stepCount)" }
            }
            .font(.subheadline)
            .monospacedDigit()
            if hasBaseline {
                Text("Impact is the change from your baseline.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func row(_ label: String, _ value: @escaping (WorkoutAnalysis.Metrics) -> String?) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            Text(left.flatMap(value) ?? "--")
            Text(right.flatMap(value) ?? "--")
        }
    }
}

/// The one place the app explains what its summary does and doesn't claim.
struct SummaryHelpView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("Suggestions are coaching cues for running and walking form. They are not medical advice, and they don't predict injury.")
                }
                Section("What the summary shows") {
                    help("Strike pattern", "Whether most steps landed on the heel, midfoot, or forefoot.")
                    help("Impact", "How hard your landings were compared with your own baseline: the average of your previous \(baselineRunCount) workouts of the same type. Runs and walks have separate baselines, and your first of each sets it.")
                    help("Cadence", "Steps per minute, counting both feet.")
                    help("Contact time", "How long each foot stays on the ground.")
                    help("Swing speed", "How fast your leg swings forward before landing.")
                    help("Average stance pressure", "Each sensor's average pressure while that foot was on the ground. Its colour scale tops out at \(PressureUnit.psiText(PressureMapCard.averageScaleMax)) psi, lower than the live map's, since averages run lower than peaks.")
                    help("Distance and pace", "Outdoors, from your phone's GPS. Indoors, from the stride lengths your shoes measure. Paused time isn't counted.")
                }
            }
            .navigationTitle("About your summary")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    /// Matches BASELINE_RUN_COUNT in backend/app/analysis.py.
    private let baselineRunCount = 5

    private func help(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline)
            Text(text).font(.subheadline).foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }
}
