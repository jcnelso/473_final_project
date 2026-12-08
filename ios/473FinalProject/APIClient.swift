import Foundation

/// Settings read at request time, so a change on the login screen's
/// Development section or a scheme launch argument takes effect right away.
///
/// UserDefaults also reads launch arguments: `-ServerURL http://host:5000`
/// in the scheme's Arguments tab overrides the saved value.
enum AppConfig {
    static let defaultBaseURL = "http://localhost:5000"
    /// Renamed from "APIBaseURL" so a `.local` address saved by older builds
    /// is dropped and the default applies again.
    static let baseURLKey = "ServerURL"

    static var apiBaseURL: URL {
        let saved = UserDefaults.standard.string(forKey: baseURLKey)?
            .trimmingCharacters(in: .whitespaces)
        if let saved, !saved.isEmpty, let url = URL(string: saved), url.scheme != nil {
            return url
        }
        return URL(string: defaultBaseURL)!
    }
}

struct AccountUser: Codable, Equatable {
    let id: Int
    let email: String
    let displayName: String
    let createdAt: Date
    let updatedAt: Date
}

/// What sign-up and login return.
struct AuthSession: Codable, Equatable {
    let user: AccountUser
    let token: String
    let expiresAt: Date
}

enum APIError: LocalizedError {
    /// The backend's JSON error: {"error": code, "message": text}.
    case server(status: Int, code: String, message: String)
    /// A response that was not the expected JSON. `detail` says what the
    /// decoder couldn't read, when that's known.
    case badResponse(status: Int, detail: String? = nil)
    case unreachable(URL)

    var isUnauthorized: Bool {
        if case .server(401, _, _) = self { return true }
        return false
    }

    var errorDescription: String? {
        switch self {
        case .server(_, _, let message):
            return message
        case .badResponse(let status, let detail):
            let base = "The server sent an unexpected response (HTTP \(status))."
            return detail.map { "\(base) \($0)" } ?? base
        case .unreachable(let url):
            return "Couldn't reach the server at \(url.absoluteString)."
        }
    }
}

/// Calls the Flask API. See the Accounts and Workouts API tables in the README.
struct APIClient {
    var baseURL: URL

    func logIn(email: String, password: String) async throws -> AuthSession {
        try await send("POST", "api/sessions", body: ["email": email, "password": password])
    }

    func signUp(email: String, password: String, displayName: String) async throws -> AuthSession {
        try await send(
            "POST", "api/accounts",
            body: ["email": email, "password": password, "display_name": displayName]
        )
    }

    func currentUser(token: String) async throws -> AccountUser {
        let response: UserResponse = try await send("GET", "api/accounts/me", token: token)
        return response.user
    }

    func logOut(token: String) async throws {
        _ = try await data("DELETE", "api/sessions/current", body: nil, token: token)
    }

    func workouts(token: String) async throws -> [WorkoutSummary] {
        let response: WorkoutListResponse = try await send("GET", "api/workouts", token: token)
        return response.workouts
    }

    func workout(id: Int, token: String) async throws -> WorkoutDetail {
        let response: WorkoutResponse = try await send("GET", "api/workouts/\(id)", token: token)
        return response.workout
    }

    /// Safe to retry: the server keeps one copy per clientId.
    func upload(_ workout: WorkoutUpload, token: String) async throws -> WorkoutDetail {
        let response: WorkoutResponse = try await send(
            "POST", "api/workouts", body: workout, token: token, timeout: 60
        )
        return response.workout
    }

    func deleteWorkout(id: Int, token: String) async throws {
        _ = try await data("DELETE", "api/workouts/\(id)", body: nil, token: token)
    }

    private struct UserResponse: Decodable {
        let user: AccountUser
    }

    private struct WorkoutListResponse: Decodable {
        let workouts: [WorkoutSummary]
    }

    private struct WorkoutResponse: Decodable {
        let workout: WorkoutDetail
    }

    private struct ErrorResponse: Decodable {
        let error: String
        let message: String
    }

    /// The API's JSON: snake_case keys and ISO 8601 dates. Also used for
    /// workouts saved on the phone before upload.
    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private func send<Response: Decodable>(
        _ method: String, _ path: String, body: Encodable? = nil, token: String? = nil,
        timeout: TimeInterval = 10
    ) async throws -> Response {
        let (data, status) = try await data(method, path, body: body, token: token, timeout: timeout)
        do {
            return try Self.decoder.decode(Response.self, from: data)
        } catch let error as DecodingError {
            throw APIError.badResponse(status: status, detail: Self.describe(error))
        } catch {
            throw APIError.badResponse(status: status, detail: error.localizedDescription)
        }
    }

    /// Which field couldn't be decoded and why, e.g.
    /// "workout.analysis.feet: Expected Dictionary but found an array."
    private static func describe(_ error: DecodingError) -> String {
        func path(_ codingPath: [CodingKey]) -> String {
            let keys = codingPath.map { $0.intValue.map { "[\($0)]" } ?? $0.stringValue }
            return keys.isEmpty ? "(top level)" : keys.joined(separator: ".")
        }
        switch error {
        case .keyNotFound(let key, let context):
            return "\(path(context.codingPath + [key])): missing."
        case .typeMismatch(_, let context), .valueNotFound(_, let context),
             .dataCorrupted(let context):
            return "\(path(context.codingPath)): \(context.debugDescription)"
        @unknown default:
            return String(describing: error)
        }
    }

    /// Sends a request and returns the body of a 2xx response.
    private func data(
        _ method: String, _ path: String, body: Encodable?, token: String?,
        timeout: TimeInterval = 10
    ) async throws -> (Data, Int) {
        var request = URLRequest(url: baseURL.appendingPathComponent(path))
        request.httpMethod = method
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try Self.encoder.encode(body)
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch is URLError {
            throw APIError.unreachable(baseURL)
        }

        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            if let error = try? Self.decoder.decode(ErrorResponse.self, from: data) {
                throw APIError.server(status: status, code: error.error, message: error.message)
            }
            throw APIError.badResponse(status: status)
        }
        return (data, status)
    }
}
