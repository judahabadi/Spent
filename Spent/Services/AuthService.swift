import Foundation
import AuthenticationServices

// Authentication: Sign in with Apple only. Works on every device signed in to
// the same Apple ID, with no backend or passwords to manage.
@Observable
final class AuthService {
    var isSignedIn = false
    var userID: String?
    var email: String?
    var authError: String?

    private static let userIDKey = "spent.auth.userID"
    private static let emailKey = "spent.auth.email"

    init() {
        userID = UserDefaults.standard.string(forKey: Self.userIDKey)
        email = UserDefaults.standard.string(forKey: Self.emailKey)
        // Accounts from the removed email login ("email:" IDs) must sign in again with Apple.
        if userID?.hasPrefix("email:") == true {
            UserDefaults.standard.removeObject(forKey: Self.userIDKey)
            userID = nil
        }
        isSignedIn = userID != nil
    }

    // MARK: - Sign in with Apple

    func handleAppleSignIn(result: Result<ASAuthorization, Error>) {
        switch result {
        case .success(let auth):
            guard let credential = auth.credential as? ASAuthorizationAppleIDCredential else { return }
            authError = nil
            persist(userID: credential.user, email: credential.email)
        case .failure(let error):
            if (error as? ASAuthorizationError)?.code == .canceled { return }
            authError = error.localizedDescription
        }
    }

    /// Signs out if the Apple ID behind this session was revoked (e.g. the user
    /// removed Spent under Settings > Apple ID > Sign in with Apple).
    func verifyAppleCredential() async {
        guard let userID else { return }
        let state = await withCheckedContinuation { (cont: CheckedContinuation<ASAuthorizationAppleIDProvider.CredentialState, Never>) in
            ASAuthorizationAppleIDProvider().getCredentialState(forUserID: userID) { state, _ in
                cont.resume(returning: state)
            }
        }
        if state == .revoked || state == .notFound {
            await MainActor.run { self.signOut() }
        }
    }

    // MARK: - Session Management

    func signOut() {
        UserDefaults.standard.removeObject(forKey: Self.userIDKey)
        UserDefaults.standard.removeObject(forKey: Self.emailKey)
        userID = nil
        email = nil
        isSignedIn = false
    }

    func deleteAccount() async {
        await MainActor.run {
            signOut()
            UserDefaults.standard.removePersistentDomain(forName: Bundle.main.bundleIdentifier ?? "")
        }
    }

    // MARK: - Helpers

    private func persist(userID: String, email: String?) {
        UserDefaults.standard.set(userID, forKey: Self.userIDKey)
        if let email { UserDefaults.standard.set(email, forKey: Self.emailKey) }
        self.userID = userID
        self.email = email
        self.isSignedIn = true
    }
}
