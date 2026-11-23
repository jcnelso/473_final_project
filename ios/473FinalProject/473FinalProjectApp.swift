import SwiftUI

@main
struct FinalProjectApp: App {
    var body: some Scene {
        WindowGroup {
            RootView()
        }
    }
}

/// Shows the login screen until the user signs in.
struct RootView: View {
    @StateObject private var auth = AuthStore()

    var body: some View {
        Group {
            switch auth.state {
            case .restoring:
                ProgressView("Signing in…")
            case .signedOut:
                LoginView()
            case .signedIn:
                ContentView()
            }
        }
        .environmentObject(auth)
        .task { await auth.restore() }
    }
}
