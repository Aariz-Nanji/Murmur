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
    let gradient = NSGradient(
        colors: [
            NSColor(calibratedRed: 0.35, green: 0.36, blue: 0.95, alpha: 1),
            NSColor(calibratedRed: 0.55, green: 0.30, blue: 0.90, alpha: 1),
        ]
    )
    gradient?.draw(in: background, angle: -90)

    // Waveform bars, symmetric about the centre line.
    let heights: [CGFloat] = [0.22, 0.42, 0.68, 0.92, 0.68, 0.42, 0.22]
    let barWidth = body.width * 0.072
    let spacing = body.width * 0.042
    let totalWidth = CGFloat(heights.count) * barWidth + CGFloat(heights.count - 1) * spacing
    var x = body.midX - totalWidth / 2

    NSColor.white.setFill()
    for fraction in heights {
        let height = body.height * 0.52 * fraction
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
