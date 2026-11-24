import AppKit
import AuthenticationServices
import MurmurKit

/// The browser trip for connecting Google and for the Picker, on the Mac.
///
/// `ASWebAuthenticationSession` listens for the `murmur` scheme itself, so no URL-scheme
/// registration in Info.plist is needed, and `prefersEphemeralWebBrowserSession = false` lets the
/// person's existing Google sign-in be used.
///
/// What it answers is a hint only. `DriveSettingsModel` always follows it with
/// `googleSession(id:)`, because anything on the Mac can open a `murmur://` URL.
@MainActor
final class GoogleAuthSession: NSObject, ASWebAuthenticationPresentationContextProviding {

    /// Held while the sheet is up: an `ASWebAuthenticationSession` that is released is cancelled.
    private var session: ASWebAuthenticationSession?

    /// The URL the trip ended on, or nil when the person closed it or it could not start.
    func run(authorizeUrl: URL, callbackScheme: String = GoogleCallback.scheme) async -> URL? {
        await withCheckedContinuation { continuation in
            let session = ASWebAuthenticationSession(
                url: authorizeUrl, callbackURLScheme: callbackScheme
            ) { url, _ in
                // Cancelled and failed are the same answer here: the session route says which.
                continuation.resume(returning: url)
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = false
            self.session = session
            if !session.start() {
                self.session = nil
                continuation.resume(returning: nil)
            }
        }
    }

    /// The window that started the trip: the key window, which is Settings or the Library, since
    /// those are the only places a trip starts from.
    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            NSApp.keyWindow ?? NSApp.windows.first { $0.isVisible } ?? ASPresentationAnchor()
        }
    }
}
