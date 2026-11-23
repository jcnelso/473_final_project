import Foundation
import Security

/// Who is using the app, and the login/logout actions. The login token is
/// kept in the Keychain so the user stays signed in across launches.
@MainActor
final class AuthStore: ObservableObject {
    enum State: Equatable {
        /// A saved token is being checked with the backend.
        case restoring
        case signedOut
        case signedIn(AccountUser)
    }

    @Published private(set) var state: State
    @Published var notice: String?

    private var client: APIClient { APIClient(baseURL: AppConfig.apiBaseURL) }

    init() {
        state = TokenStore.load() != nil ? .restoring : .signedOut
    }

    /// Checks a saved token on launch. Does nothing unless state is .restoring.
    func restore() async {
        guard state == .restoring, let token = TokenStore.load() else { return }
        do {
            state = .signedIn(try await client.currentUser(token: token))
        } catch let error as APIError where error.isUnauthorized {
            TokenStore.delete()
            notice = "Your session expired. Please sign in again."
            state = .signedOut
        } catch {
            // Keep the token: the server may just be down, and the next
            // launch can try again.
            notice = error.localizedDescription
            state = .signedOut
        }
    }

    func logIn(email: String, password: String) async throws {
        finish(try await client.logIn(email: email, password: password))
    }

    func signUp(email: String, password: String, displayName: String) async throws {
        finish(try await client.signUp(email: email, password: password, displayName: displayName))
    }

    /// Ends the session on the server if possible, and always locally.
    func signOut() {
        if let token = TokenStore.load() {
            let client = client
            Task { try? await client.logOut(token: token) }
        }
        TokenStore.delete()
        notice = nil
        state = .signedOut
    }

    private func finish(_ session: AuthSession) {
        TokenStore.save(session.token)
        notice = nil
        state = .signedIn(session.user)
    }
}

/// The bearer token in the Keychain, readable only on this device while it
/// is unlocked.
enum TokenStore {
    private static let service = Bundle.main.bundleIdentifier ?? "473FinalProject"
    private static let account = "session-token"

    private static var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    static func load() -> String? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data
        else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func save(_ token: String) {
        delete()
        var item = query
        item[kSecValueData as String] = Data(token.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        SecItemAdd(item as CFDictionary, nil)
    }

    static func delete() {
        SecItemDelete(query as CFDictionary)
    }
}
