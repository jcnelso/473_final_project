import Foundation

/// The signed-in user's workout history, from the server.
///
/// A finished run is written to disk before it's uploaded and removed once
/// the server has it. The backend is usually on the developer's Mac, which
/// the phone can't reach on a run outdoors, so runs wait there until the
/// next refresh that can reach it. Saved runs are kept per user, so they're
/// only uploaded to the account that recorded them.
@MainActor
final class WorkoutStore: ObservableObject {
    @Published private(set) var workouts: [WorkoutSummary] = []
    /// Runs recorded on this phone that the server doesn't have yet.
    @Published private(set) var pending: [WorkoutUpload] = []
    @Published private(set) var isLoading = false
    @Published var errorMessage: String?

    private let pendingDirectory: URL
    private var client: APIClient { APIClient(baseURL: AppConfig.apiBaseURL) }

    init(userId: Int) {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        pendingDirectory = support
            .appendingPathComponent("PendingWorkouts", isDirectory: true)
            .appendingPathComponent(String(userId), isDirectory: true)
        try? FileManager.default.createDirectory(at: pendingDirectory, withIntermediateDirectories: true)
        pending = loadPending()
    }

    /// Uploads any waiting runs, then reloads the list.
    func refresh() async {
        guard !isLoading else { return }
        guard let token = TokenStore.load() else { return }
        isLoading = true
        defer { isLoading = false }
        var uploadError: Error?
        for workout in pending {
            do {
                _ = try await client.upload(workout, token: token)
                removePending(workout)
            } catch {
                // Keep it for next time; one bad run shouldn't block the rest.
                uploadError = error
                if case APIError.unreachable = error { break }
            }
        }
        do {
            workouts = try await client.workouts(token: token)
            errorMessage = uploadError.map { "A saved run couldn't be uploaded: \($0.localizedDescription)" }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Keeps a finished run and tries to upload it. Returns the server's
    /// summary, or nil if the run is waiting to upload (errorMessage says why).
    func save(_ workout: WorkoutUpload) async -> WorkoutDetail? {
        do {
            try writePending(workout)
        } catch {
            errorMessage = "Couldn't save the run on this phone: \(error.localizedDescription)"
            return nil
        }
        guard let token = TokenStore.load() else { return nil }
        do {
            let detail = try await client.upload(workout, token: token)
            removePending(workout)
            workouts.removeAll { $0.id == detail.id }
            workouts.insert(detail.summary, at: 0)
            workouts.sort { $0.startedAt > $1.startedAt }
            errorMessage = nil
            return detail
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    func detail(for workout: WorkoutSummary) async throws -> WorkoutDetail {
        guard let token = TokenStore.load() else { throw APIError.server(status: 401, code: "unauthorized", message: "Sign in to continue.") }
        return try await client.workout(id: workout.id, token: token)
    }

    func delete(_ workout: WorkoutSummary) async {
        guard let token = TokenStore.load() else { return }
        do {
            try await client.deleteWorkout(id: workout.id, token: token)
            workouts.removeAll { $0.id == workout.id }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Deletes a run that hasn't been uploaded. It can't be recovered.
    func discardPending(_ workout: WorkoutUpload) {
        removePending(workout)
    }

    // MARK: Files

    private func fileURL(for workout: WorkoutUpload) -> URL {
        pendingDirectory.appendingPathComponent("\(workout.clientId).json")
    }

    private func writePending(_ workout: WorkoutUpload) throws {
        let data = try APIClient.encoder.encode(workout)
        try data.write(to: fileURL(for: workout), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        pending.removeAll { $0.clientId == workout.clientId }
        pending.append(workout)
        pending.sort { $0.startedAt > $1.startedAt }
    }

    private func removePending(_ workout: WorkoutUpload) {
        try? FileManager.default.removeItem(at: fileURL(for: workout))
        pending.removeAll { $0.clientId == workout.clientId }
    }

    private func loadPending() -> [WorkoutUpload] {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: pendingDirectory, includingPropertiesForKeys: nil
        )) ?? []
        return files
            .filter { $0.pathExtension == "json" }
            .compactMap { try? APIClient.decoder.decode(WorkoutUpload.self, from: Data(contentsOf: $0)) }
            .sorted { $0.startedAt > $1.startedAt }
    }
}
