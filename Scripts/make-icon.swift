#!/usr/bin/env swift
//
// Draws Murmur's app icon and writes the PNG sizes `iconutil` needs.
//
// Generating the icon in code rather than committing a binary asset keeps the repo text-only
// and means there's no asset catalog to compile — which matters here, because Murmur builds
// without Xcode and `actool` isn't part of a plain toolchain.

import AppKit
import Foundation

let outputDirectory = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "build/Murmur.iconset")
try? FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

/// One waveform glyph on a rounded-rectangle background, drawn at whatever size is asked for.
func drawIcon(size: CGFloat) -> NSImage {
    let image = NSImage(size: NSSize(width: size, height: size))
    image.lockFocus()
    defer { image.unlockFocus() }

    let rect = NSRect(x: 0, y: 0, width: size, height: size)
    // macOS icon grid: the art sits inside ~80% of the canvas with rounded corners.
    let inset = size * 0.08
    let body = rect.insetBy(dx: inset, dy: inset)
    let corner = body.width * 0.2237 // Apple's continuous-corner ratio for app icons

    let background = NSBezierPath(roundedRect: body, xRadius: corner, yRadius: corner)
    // Terracotta, the one accent the whole product is built on — `MurmurPalette.accent` on iOS
    // and `--color-accent` in the design file. The icon predated that palette and was blue.
    let gradient = NSGradient(
        colors: [
            NSColor(calibratedRed: 0.760, green: 0.357, blue: 0.243, alpha: 1), // #C25B3E
            NSColor(calibratedRed: 0.647, green: 0.294, blue: 0.196, alpha: 1), // #A54B32
        ]
    )
    gradient?.draw(in: background, angle: -90)

    // The frost: a soft light wash falling from the top edge. It is what keeps a flat terracotta
    // square from reading as a solid colour swatch at 512px, and it survives down to 16px as a
    // barely-there lift rather than turning to mud.
    background.setClip()
    let frost = NSGradient(
        colors: [
            NSColor(calibratedWhite: 1, alpha: 0.22),
            NSColor(calibratedWhite: 1, alpha: 0),
        ]
    )
    frost?.draw(in: NSRect(x: body.minX, y: body.midY, width: body.width, height: body.height / 2),
                angle: -90)

    // An M drawn as a waveform: two tall outer strokes with the valley between them, sampled
    // left to right. Symmetric, so it reads as a letter at large sizes and as sound at small
    // ones — which is the whole idea, and why it is bars rather than a typeset glyph.
    // Tall, down, low, *up*, low, down, tall. The centre bar rising again is what makes this an
    // M and not a plain waveform pinched in the middle: the letter's middle vertex comes back up
    // between two valleys, and without it the glyph reads as a V.
    let heights: [CGFloat] = [1.0, 0.66, 0.40, 0.80, 0.40, 0.66, 1.0]
    let barWidth = body.width * 0.076
    let spacing = body.width * 0.040
    let totalWidth = CGFloat(heights.count) * barWidth + CGFloat(heights.count - 1) * spacing
    var x = body.midX - totalWidth / 2

    // Warm ink, not pure white — the same #F5F1EC the app writes every word in.
    NSColor(calibratedRed: 0.961, green: 0.945, blue: 0.925, alpha: 1).setFill()
    for fraction in heights {
        let height = body.height * 0.54 * fraction
        let bar = NSRect(x: x, y: body.midY - height / 2, width: barWidth, height: height)
        NSBezierPath(roundedRect: bar, xRadius: barWidth / 2, yRadius: barWidth / 2).fill()
        x += barWidth + spacing
    }

    return image
}

func writePNG(_ image: NSImage, pixels: Int, name: String) throws {
    guard let tiff = image.tiffRepresentation,
          let bitmap = NSBitmapImageRep(data: tiff) else { return }
    bitmap.size = NSSize(width: pixels, height: pixels)
    guard let data = bitmap.representation(using: .png, properties: [:]) else { return }
    try data.write(to: outputDirectory.appendingPathComponent(name))
}

// The exact set `iconutil` expects in an .iconset directory.
let sizes: [(points: Int, scale: Int)] = [
    (16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2),
]

for (points, scale) in sizes {
    let pixels = points * scale
    let image = drawIcon(size: CGFloat(pixels))
    let suffix = scale == 1 ? "" : "@2x"
    try writePNG(image, pixels: pixels, name: "icon_\(points)x\(points)\(suffix).png")
}

print("Wrote \(sizes.count) icon sizes to \(outputDirectory.path)")
