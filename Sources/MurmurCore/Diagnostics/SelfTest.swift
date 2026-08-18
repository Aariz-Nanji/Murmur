import AppKit
import Foundation
import MurmurKit

/// Drives Murmur's own UI programmatically, so failures that only appear on a real click can be
/// reproduced without a human at the keyboard.
///
/// Enabled only when `MURMUR_SELFTEST_CLICK` is set in the environment; it is never reachable
/// in a normal launch. It exists because a crash on a button press is otherwise impossible to
/// bisect from a headless session.
@MainActor
enum SelfTest {

    static func clickOnboardingButtons() {
        murmurLog(.info, Log.app, "selftest", "self-test enabled; will click onboarding buttons")

        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            MainActor.assumeIsolated {
                guard let window = NSApp.windows.first(where: { $0.title == "Welcome to Murmur" }),
                      let content = window.contentView else {
                    murmurLog(.error, Log.app, "selftest", "onboarding window not found")
                    exit(2)
                }

                let buttons = findButtons(in: content)
                murmurLog(.info, Log.app, "selftest",
                          "found \(buttons.count) buttons: \(buttons.map(\.title).joined(separator: ", "))")

                guard let target = buttons.first(where: { $0.title == "Continue" }) ?? buttons.first else {
                    murmurLog(.error, Log.app, "selftest", "no buttons found")
                    exit(3)
                }

                murmurLog(.info, Log.app, "selftest", "clicking '\(target.title)'")
                target.performClick(nil)
                murmurLog(.info, Log.app, "selftest", "click returned without crashing")

                DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                    MainActor.assumeIsolated {
                        murmurLog(.info, Log.app, "selftest", "still alive after click; exiting")
                        exit(0)
                    }
                }
            }
        }
    }

    private static func findButtons(in view: NSView) -> [NSButton] {
        var result: [NSButton] = []
        if let button = view as? NSButton { result.append(button) }
        for subview in view.subviews {
            result.append(contentsOf: findButtons(in: subview))
        }
        return result
    }
}
