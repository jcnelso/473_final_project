import SwiftUI

struct LoginView: View {
    private enum Mode: String, CaseIterable, Identifiable {
        case signIn = "Sign In"
        case createAccount = "Create Account"
        var id: Self { self }
    }

    private enum Field {
        case displayName, email, password
    }

    @EnvironmentObject private var auth: AuthStore
    @State private var mode = Mode.signIn
    @State private var displayName = ""
    @State private var email = ""
    @State private var password = ""
    @State private var isSubmitting = false
    @State private var errorMessage: String?
    @FocusState private var focus: Field?

    private var trimmedEmail: String { email.trimmingCharacters(in: .whitespaces) }
    private var trimmedName: String { displayName.trimmingCharacters(in: .whitespaces) }

    private var canSubmit: Bool {
        guard !isSubmitting, !trimmedEmail.isEmpty, !password.isEmpty else { return false }
        return mode == .signIn || !trimmedName.isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Mode", selection: $mode) {
                        ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }

                Section {
                    if mode == .createAccount {
                        TextField("Name", text: $displayName)
                            .textContentType(.name)
                            .focused($focus, equals: .displayName)
                            .submitLabel(.next)
                            .onSubmit { focus = .email }
                    }
                    TextField("Email", text: $email)
                        .textContentType(.username)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($focus, equals: .email)
                        .submitLabel(.next)
                        .onSubmit { focus = .password }
                    SecureField("Password", text: $password)
                        .textContentType(mode == .signIn ? .password : .newPassword)
                        .focused($focus, equals: .password)
                        .submitLabel(.go)
                        .onSubmit(submit)
                } footer: {
                    if mode == .createAccount {
                        Text("Password must be at least 8 characters.")
                    }
                }

                if let message = errorMessage ?? auth.notice {
                    Section {
                        Text(message)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }

                Section {
                    Button(action: submit) {
                        HStack {
                            Spacer()
                            if isSubmitting {
                                ProgressView()
                            } else {
                                Text(mode.rawValue).bold()
                            }
                            Spacer()
                        }
                    }
                    .disabled(!canSubmit)
                }

                #if DEBUG
                DevelopmentSection()
                #endif
            }
            .navigationTitle(mode == .signIn ? "Sign In" : "Create Account")
            .onChange(of: mode) { _ in errorMessage = nil }
        }
        .tint(.indigo)
    }

    private func submit() {
        guard canSubmit else { return }
        focus = nil
        errorMessage = nil
        isSubmitting = true
        Task {
            defer { isSubmitting = false }
            do {
                switch mode {
                case .signIn:
                    try await auth.logIn(email: trimmedEmail, password: password)
                case .createAccount:
                    try await auth.signUp(
                        email: trimmedEmail, password: password, displayName: trimmedName
                    )
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

#if DEBUG
/// Only in Debug builds: pick the backend.
private struct DevelopmentSection: View {
    @AppStorage(AppConfig.baseURLKey) private var baseURL = AppConfig.defaultBaseURL

    var body: some View {
        Section {
            TextField("Server URL", text: $baseURL)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.footnote.monospaced())
            if baseURL != AppConfig.defaultBaseURL {
                Button("Reset to \(AppConfig.defaultBaseURL)") {
                    baseURL = AppConfig.defaultBaseURL
                }
                .font(.footnote)
            }
        } header: {
            Text("Development")
        } footer: {
            Text(
                "Sign In and Create Account send requests to this server. "
                    + "Hidden in Release builds."
            )
        }
    }
}
#endif

#Preview {
    LoginView()
        .environmentObject(AuthStore())
}
