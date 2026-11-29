// Writes every raster and vector master of the app icon (Icon 4, "Four Stages").
//
// Compiled by Scripts/make-icon.sh together with the two files that define the icon, so the
// numbers exist once:
//   Sources/MurmurKit/AppIcon/AppIconVariant.swift   the colourways and the bar geometry
//   Sources/MurmurCore/UI/AppIconArtwork.swift       the CoreGraphics renderer
//
// Usage:
//   icon-art mac-iconset <dir.iconset>      the Default (Original) icon at every .icns size
//   icon-art ios-assets <Assets.xcassets>   one 1024 full-bleed icon set per variant
//   icon-art svg <dir>                      1024 SVG masters, full bleed and macOS tile
//   icon-art previews <dir>                 a PNG per variant at 1024, both styles (for review)

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("icon-art: \(message)\n".utf8))
    exit(1)
}

func writePNG(_ image: CGImage, to url: URL) {
    guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        fail("cannot write \(url.path)")
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { fail("cannot finish \(url.path)") }
}

func render(_ variant: AppIconVariant, _ pixels: Int, _ style: AppIconArtwork.Style) -> CGImage {
    guard let image = AppIconArtwork.image(variant, pixels: pixels, style: style) else {
        fail("cannot draw \(variant.rawValue) at \(pixels)")
    }
    return image
}

func makeDirectory(_ url: URL) {
    do { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
    catch { fail("cannot create \(url.path): \(error)") }
}

func hex(_ rgb: UInt32) -> String { String(format: "#%06X", rgb) }

/// The same drawing as `AppIconArtwork`, as SVG. Kept for designers and for checking the rasters
/// against an independent renderer.
func svg(_ variant: AppIconVariant, style: AppIconArtwork.Style) -> String {
    let side = 1024.0
    var tile: (x: Double, side: Double)
    var body = ""
    switch style {
    case .fullBleed:
        tile = (0, side)
        body += "  <rect width=\"1024\" height=\"1024\" fill=\"\(hex(variant.tile))\"/>\n"
    case .macTile:
        let tileSide = side * 824 / 1024
        tile = ((side - tileSide) / 2, tileSide)
        let radius = tileSide * AppIconGeometry.tileCornerScale
        body += "  <defs><filter id=\"s\" x=\"-10%\" y=\"-10%\" width=\"120%\" height=\"120%\">"
            + "<feDropShadow dx=\"0\" dy=\"10\" stdDeviation=\"10\" flood-color=\"#000\" flood-opacity=\"0.28\"/></filter></defs>\n"
        body += String(format: "  <rect x=\"%.2f\" y=\"%.2f\" width=\"%.2f\" height=\"%.2f\" rx=\"%.2f\" fill=\"%@\" filter=\"url(#s)\"/>\n",
                       tile.x, tile.x, tileSide, tileSide, radius, hex(variant.tile))
    }
    let markSide = tile.side * AppIconGeometry.markScale
    let offset = tile.x + (tile.side - markSide) / 2
    let scale = markSide / 100
    body += String(format: "  <g transform=\"translate(%.4f %.4f) scale(%.6f)\">\n", offset, offset, scale)
    for (index, bar) in AppIconGeometry.regular.enumerated() {
        body += String(format: "    <rect x=\"%g\" y=\"%g\" width=\"%g\" height=\"%g\" rx=\"%g\" fill=\"%@\"/>\n",
                       bar.x, bar.y, bar.width, bar.height, bar.cornerRadius, hex(variant.bars[index]))
    }
    body += "  </g>\n"
    return "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"1024\" height=\"1024\" viewBox=\"0 0 1024 1024\">\n"
        + "  <title>Murmur, Icon 4 Four Stages, \(variant.name)</title>\n" + body + "</svg>\n"
}

let arguments = CommandLine.arguments
guard arguments.count == 3 else { fail("usage: icon-art mac-iconset|ios-assets|svg|previews <dir>") }
let output = URL(fileURLWithPath: arguments[2])

switch arguments[1] {
case "mac-iconset":
    makeDirectory(output)
    // The ten files iconutil expects. 16 and 32 px get the board's small cut (AppIconGeometry).
    for points in [16, 32, 128, 256, 512] {
        for scale in [1, 2] {
            let name = scale == 1 ? "icon_\(points)x\(points).png" : "icon_\(points)x\(points)@2x.png"
            writePNG(render(.default, points * scale, .macTile), to: output.appendingPathComponent(name))
        }
    }

case "ios-assets":
    // One single-size (1024) set per variant: iOS 17 and later scale it for every place the icon
    // appears, and the smallest of those is 40 px, well above the board's small cut.
    for variant in AppIconVariant.allCases {
        let set = output.appendingPathComponent("\(variant.assetName).appiconset")
        makeDirectory(set)
        writePNG(render(variant, 1024, .fullBleed), to: set.appendingPathComponent("icon-1024.png"))
        let contents = """
            {
              "images" : [
                {
                  "filename" : "icon-1024.png",
                  "idiom" : "universal",
                  "platform" : "ios",
                  "size" : "1024x1024"
                }
              ],
              "info" : {
                "author" : "xcode",
                "version" : 1
              }
            }

            """
        do { try contents.write(to: set.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8) }
        catch { fail("cannot write Contents.json for \(variant.assetName): \(error)") }
    }

case "svg":
    makeDirectory(output)
    for variant in AppIconVariant.allCases {
        for (style, suffix) in [(AppIconArtwork.Style.fullBleed, "ios"), (.macTile, "mac")] {
            let url = output.appendingPathComponent("icon4-\(variant.rawValue)-\(suffix).svg")
            do { try svg(variant, style: style).write(to: url, atomically: true, encoding: .utf8) }
            catch { fail("cannot write \(url.path): \(error)") }
        }
    }

case "previews":
    makeDirectory(output)
    for variant in AppIconVariant.allCases {
        writePNG(render(variant, 1024, .fullBleed), to: output.appendingPathComponent("icon4-\(variant.rawValue)-ios.png"))
        writePNG(render(variant, 1024, .macTile), to: output.appendingPathComponent("icon4-\(variant.rawValue)-mac.png"))
    }

default:
    fail("unknown command \(arguments[1])")
}
