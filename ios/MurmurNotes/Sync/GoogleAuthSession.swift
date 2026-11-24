import AuthenticationServices
import MurmurKit
import os
import UIKit

/// One trip through Google's sign-in or folder picker, in the system's web auth sheet.
///
/// `ASWebAuthenticationSession` rather than a `WKWebView` of our own, for two reasons. Google
/// refuses OAuth inside embedded web views, and the system sheet shares Safari's cookies, so a
/// person already signed in to Google is not asked for a password again. That is also why
/// `prefersEphemeralWebBrowserSession` is false.
///
/// **What comes back is not trusted.** The URL is only a sign that the browser is done; the caller
/// always follows with `DriveExporting.googleSession(id:)` and acts on that authenticated answer
/// (see `GoogleCallback`). No `Info.plist` URL scheme is registered either: the session intercepts
/// `murmur://` itself, so nothing else on the phone can be handed this redirect.
@MainActor
final class GoogleAuthSession: NSObject, ASWebAuthenticationPresentationContextProviding {

    /// Held so the session outlives `run`'s first suspension. A session nobody references is
    /// deallocated and its sheet closes the moment it opens.
    private var session: ASWebAuthenticationSession?

    /// The redirect URL, or nil when the person closed the sheet or it could not open.
    func run(authorizeUrl: URL) async -> URL? {
        await withCheckedContinuation { (continuation: CheckedContinuation<URL?, Never>) in
            // The completion handler and a failed `start()` can, in principle, both report the
            // end of one session; a continuation resumed twice is a crash, so the first one wins.
            let once = OSAllocatedUnfairLock(initialState: false)
            let finish: @Sendable (URL?) -> Void = { url in
                let first = once.withLock { done -> Bool in
                    defer { done = true }
                    return !done
                }
                if first { continuation.resume(returning: url) }
            }

            let completion: ASWebAuthenticationSession.CompletionHandler = { url, error in
                // Cancelling is an error (`canceledLogin`) with no URL. Every other error also
                // means there is nothing to read, and the session lookup says why if anything does.
                finish(error == nil ? url : nil)
            }

            let session: ASWebAuthenticationSession
            if #available(iOS 17.4, *) {
                session = ASWebAuthenticationSession(
                    url: authorizeUrl, callback: .customScheme(GoogleCallback.scheme),
                    completionHandler: completion
                )
            } else {
                session = ASWebAuthenticationSession(
                    url: authorizeUrl, callbackURLScheme: GoogleCallback.scheme,
                    completionHandler: completion
                )
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = false
            self.session = session

            if !session.start() { finish(nil) }
        }
    }

    // MARK: - ASWebAuthenticationPresentationContextProviding

    /// The key window, which is the window the tap that started this came from.
    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            if let key = scenes.flatMap(\.windows).first(where: \.isKeyWindow) {
                return key
            }
            if let scene = scenes.first {
                return scene.windows.first ?? UIWindow(windowScene: scene)
            }
            // No scene at all means no UI to have tapped from; the session fails to start and
            // `run` returns nil.
            return ASPresentationAnchor()
        }
    }
}
