import CoreGraphics
import Foundation
#if canImport(MurmurKit)
// Absent when `Scripts/icon-art` compiles this file together with the catalogue as one module.
import MurmurKit
#endif

/// Draws Icon 4 from `AppIconVariant` with CoreGraphics.
///
/// The one renderer behind every raster of the icon: the iOS icon sets and the Mac `.icns`, which
/// `Scripts/icon-art` writes at build time, and the Dock image the Mac app swaps in at run time.
/// Nothing here imports AppKit, so the generator can compile it without an app around it.
public enum AppIconArtwork {

    public enum Style: Sendable, Equatable {
        /// Square, edge to edge, no corners: iOS masks the icon itself, and corners drawn into
        /// the art would show as a second, mismatched curve under the system's.
        case fullBleed
        /// The macOS icon grid: an 824-unit tile centred on a 1024 canvas, with the board's corner
        /// ratio and a soft shadow, because macOS draws app icons exactly as supplied.
        case macTile
    }

    /// The macOS grid: tile side as a fraction of the canvas (824 / 1024).
    static let macTileScale: CGFloat = 824.0 / 1024.0

    /// A square `pixels`-wide image of `variant`.
    ///
    /// Full-bleed images carry no alpha channel: App Store Connect rejects an iOS icon that has one,
    /// even a fully opaque one. The Mac tile needs alpha for its margins and shadow.
    public static func image(_ variant: AppIconVariant, pixels: Int, style: Style) -> CGImage? {
        let alpha: CGImageAlphaInfo = style == .fullBleed ? .noneSkipLast : .premultipliedLast
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                  space: space, bitmapInfo: alpha.rawValue
              )
        else { return nil }
        context.interpolationQuality = .high
        draw(variant, in: context, side: CGFloat(pixels), style: style)
        return context.makeImage()
    }

    /// Draws into a context whose origin is bottom left, filling a `side`-wide square.
    public static func draw(_ variant: AppIconVariant, in context: CGContext, side: CGFloat, style: Style) {
        let tileRect: CGRect
        switch style {
        case .fullBleed:
            tileRect = CGRect(x: 0, y: 0, width: side, height: side)
            context.setFillColor(color(variant.tile))
            context.fill(tileRect)
        case .macTile:
            let tileSide = side * macTileScale
            let inset = (side - tileSide) / 2
            tileRect = CGRect(x: inset, y: inset, width: tileSide, height: tileSide)
            let radius = tileSide * CGFloat(AppIconGeometry.tileCornerScale)
            let tile = CGPath(roundedRect: tileRect, cornerWidth: radius, cornerHeight: radius, transform: nil)
            context.saveGState()
            // Apple's grid shadow, scaled: it is what separates a white or charcoal tile from a
            // Dock or Finder window of the same colour.
            context.setShadow(
                offset: CGSize(width: 0, height: -side * 10 / 1024),
                blur: side * 20 / 1024,
                color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.28)
            )
            context.addPath(tile)
            context.setFillColor(color(variant.tile))
            context.fillPath()
            context.restoreGState()
        }

        drawMark(variant, in: context, tile: tileRect)
    }

    /// The four bars, centred on the tile at the board's 124 / 180.
    static func drawMark(_ variant: AppIconVariant, in context: CGContext, tile: CGRect) {
        let markSide = tile.width * CGFloat(AppIconGeometry.markScale)
        let unit = markSide / 100
        let origin = CGPoint(x: tile.midX - markSide / 2, y: tile.midY - markSide / 2)
        let bars = AppIconGeometry.bars(forTilePixels: Double(tile.width))
        for (index, bar) in bars.enumerated() {
            // The geometry is top-left origin; CoreGraphics is bottom-left.
            let rect = CGRect(
                x: origin.x + CGFloat(bar.x) * unit,
                y: origin.y + (100 - CGFloat(bar.y) - CGFloat(bar.height)) * unit,
                width: CGFloat(bar.width) * unit,
                height: CGFloat(bar.height) * unit
            )
            let radius = CGFloat(bar.cornerRadius) * unit
            context.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
            context.setFillColor(color(variant.bars[index]))
            context.fillPath()
        }
    }

    static func color(_ rgb: UInt32) -> CGColor {
        CGColor(
            srgbRed: CGFloat((rgb >> 16) & 0xFF) / 255,
            green: CGFloat((rgb >> 8) & 0xFF) / 255,
            blue: CGFloat(rgb & 0xFF) / 255,
            alpha: 1
        )
    }
}
