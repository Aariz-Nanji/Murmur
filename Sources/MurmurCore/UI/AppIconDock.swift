import AppKit
import MurmurKit

/// Puts the chosen Icon 4 colourway on the running app: the Dock tile, ⌘-Tab, and the icon in
/// alerts and the About panel.
///
/// **Only `applicationIconImage`, never the bundle.** `NSWorkspace.setIcon(_:forFile:)` on the app
/// would write a custom icon into Murmur.app, which breaks the Developer ID signature and with it
/// notarization and every TCC grant tied to that signature. The price is that Finder, Launchpad
/// and the Dock show the bundle's icon (Default, Original) whenever Murmur is not running. Settings
/// says so in `AppIconText.macFootnote`.
@MainActor
public enum AppIconDock {

    /// The pixel sizes an `.icns` carries. Each is drawn separately, so 16 and 32 px get the
    /// board's small cut rather than a downscaled 1024.
    static let pixelSizes = [16, 32, 64, 128, 256, 512, 1024]

    /// Drawn once per variant: Settings shows all eight on every redraw.
    private static var cache: [AppIconVariant: NSImage] = [:]

    /// Applies `variant`. Default hands the Dock back to the bundle's own icon.
    public static func apply(_ variant: AppIconVariant) {
        NSApp.applicationIconImage = variant.isDefault ? nil : image(for: variant)
        murmurLog(.info, Log.app, "app", "app icon: \(variant.rawValue)")
    }

    /// What a click in Settings › App icon does: store it, then show it.
    public static func choose(_ variant: AppIconVariant, settings: AppSettings) {
        settings.appIcon = variant
        apply(variant)
    }

    /// A multi-resolution image of `variant` on the macOS icon grid.
    public static func image(for variant: AppIconVariant) -> NSImage {
        if let cached = cache[variant] { return cached }
        let image = NSImage(size: NSSize(width: 512, height: 512))
        defer { cache[variant] = image }
        for pixels in pixelSizes {
            guard let cgImage = AppIconArtwork.image(variant, pixels: pixels, style: .macTile) else { continue }
            let rep = NSBitmapImageRep(cgImage: cgImage)
            // Point size fixed at 512 so every rep describes the same image at a different density.
            rep.size = NSSize(width: 512, height: 512)
            image.addRepresentation(rep)
        }
        return image
    }
}
