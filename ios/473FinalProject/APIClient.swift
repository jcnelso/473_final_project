import Foundation

/// Settings read at request time, so a change on the login screen's
/// Development section or a scheme launch argument takes effect right away.
///
/// UserDefaults also reads launch arguments: `-APIBaseURL http://host:5000`
/// in the scheme's Arguments tab overrides the saved value.
enum AppConfig {
    static let defaultBaseURL = "http://localhost:5000"
    static let baseURLKey = "APIBaseURL"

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
    /// A response that was not the expected JSON.
    case badResponse(status: Int)
    case unreachable(URL)

    var isUnauthorized: Bool {
        if case .server(401, _, _) = self { return true }
        return false
    }

    var errorDescription: String? {
        switch self {
        case .server(_, _, let message):
            return message
        case .badResponse(let status):
            return "The server sent an unexpected response (HTTP \(status))."
        case .unreachable(let url):
            return "Couldn't reach the server at \(url.absoluteString)."
        }
    }
}

/// Calls the Flask accounts API. See the Accounts API table in the README.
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

    private struct UserResponse: Decodable {
        let user: AccountUser
    }

    private struct ErrorResponse: Decodable {
        let error: String
        let message: String
    }

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    private func send<Response: Decodable>(
        _ method: String, _ path: String, body: [String: String]? = nil, token: String? = nil
    ) async throws -> Response {
        let (data, status) = try await data(method, path, body: body, token: token)
        do {
            return try Self.decoder.decode(Response.self, from: data)
        } catch {
            throw APIError.badResponse(status: status)
        }
    }

    /// Sends a request and returns the body of a 2xx response.
    private func data(
        _ method: String, _ path: String, body: [String: String]?, token: String?
    ) async throws -> (Data, Int) {
        var request = URLRequest(url: baseURL.appendingPathComponent(path))
        request.httpMethod = method
        request.timeoutInterval = 10
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(body)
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
