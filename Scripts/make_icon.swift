#!/usr/bin/env swift
//
// Draws the application icon of Classic Launchpad.
//
// The icon is a rounded square plate with a three by three grid of small
// colourful rounded squares — the same idea as the classic Launchpad grid.
// Everything is drawn from scratch with Core Graphics; no system icon and no
// Apple artwork is used.
//
// Usage:  swift Scripts/make_icon.swift <output directory>
//

import AppKit
import Foundation

let outputDirectory = URL(fileURLWithPath: CommandLine.arguments.count > 1
                           ? CommandLine.arguments[1]
                           : FileManager.default.currentDirectoryPath)

/// The colours of the nine tiles.
let tileColors: [(NSColor, NSColor)] = [
    (NSColor(srgbRed: 1.00, green: 0.37, blue: 0.34, alpha: 1),   // red
     NSColor(srgbRed: 0.85, green: 0.20, blue: 0.20, alpha: 1)),
    (NSColor(srgbRed: 1.00, green: 0.74, blue: 0.18, alpha: 1),   // yellow
     NSColor(srgbRed: 0.92, green: 0.55, blue: 0.05, alpha: 1)),
    (NSColor(srgbRed: 0.16, green: 0.78, blue: 0.25, alpha: 1),   // green
     NSColor(srgbRed: 0.04, green: 0.58, blue: 0.16, alpha: 1)),
    (NSColor(srgbRed: 0.04, green: 0.52, blue: 1.00, alpha: 1),   // blue
     NSColor(srgbRed: 0.00, green: 0.30, blue: 0.82, alpha: 1)),
    (NSColor(srgbRed: 0.75, green: 0.35, blue: 0.95, alpha: 1),   // purple
     NSColor(srgbRed: 0.52, green: 0.16, blue: 0.80, alpha: 1)),
    (NSColor(srgbRed: 0.39, green: 0.82, blue: 1.00, alpha: 1),   // cyan
     NSColor(srgbRed: 0.10, green: 0.58, blue: 0.88, alpha: 1)),
    (NSColor(srgbRed: 1.00, green: 0.62, blue: 0.04, alpha: 1),   // orange
     NSColor(srgbRed: 0.92, green: 0.36, blue: 0.02, alpha: 1)),
    (NSColor(srgbRed: 0.35, green: 0.78, blue: 0.98, alpha: 1),   // sky
     NSColor(srgbRed: 0.10, green: 0.52, blue: 0.88, alpha: 1)),
    (NSColor(srgbRed: 1.00, green: 0.23, blue: 0.37, alpha: 1),   // pink
     NSColor(srgbRed: 0.82, green: 0.10, blue: 0.28, alpha: 1))
]

/// Draws the icon at the given edge length in pixels.
func drawIcon(pixels: Int) -> CGImage {
    let size = CGFloat(pixels)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    guard let context = CGContext(data: nil,
                                  width: pixels,
                                  height: pixels,
                                  bitsPerComponent: 8,
                                  bytesPerRow: 0,
                                  space: colorSpace,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
        fatalError("could not create the drawing context")
    }
    context.setShouldAntialias(true)
    context.interpolationQuality = .high

    // The plate leaves a small transparent margin, like the system icons do.
    let margin = size * 0.035
    let plate = CGRect(x: margin, y: margin, width: size - margin * 2, height: size - margin * 2)
    let plateRadius = plate.width * 0.2237

    // Plate: a blue to violet gradient.
    let platePath = CGPath(roundedRect: plate, cornerWidth: plateRadius,
                            cornerHeight: plateRadius, transform: nil)
    context.saveGState()
    context.addPath(platePath)
    context.clip()
    let plateGradient = CGGradient(colorsSpace: colorSpace,
                                   colors: [NSColor(srgbRed: 0.24, green: 0.42, blue: 0.82, alpha: 1).cgColor,
                                            NSColor(srgbRed: 0.47, green: 0.29, blue: 0.76, alpha: 1).cgColor]
                                   as CFArray,
                                   locations: [0, 1])!
    context.drawLinearGradient(plateGradient,
                               start: CGPoint(x: plate.minX, y: plate.maxY),
                               end: CGPoint(x: plate.maxX, y: plate.minY),
                               options: [])
    // A soft light in the upper left corner.
    let sheen = CGGradient(colorsSpace: colorSpace,
                           colors: [NSColor.white.withAlphaComponent(0.28).cgColor,
                                    NSColor.white.withAlphaComponent(0.0).cgColor] as CFArray,
                           locations: [0, 1])!
    context.drawRadialGradient(sheen,
                               startCenter: CGPoint(x: plate.minX + plate.width * 0.25,
                                                    y: plate.maxY - plate.height * 0.2),
                               startRadius: 0,
                               endCenter: CGPoint(x: plate.minX + plate.width * 0.25,
                                                  y: plate.maxY - plate.height * 0.2),
                               endRadius: plate.width * 0.85,
                               options: [])
    context.restoreGState()

    // A thin light edge on the plate.
    context.saveGState()
    context.addPath(platePath)
    context.setStrokeColor(NSColor.white.withAlphaComponent(0.22).cgColor)
    context.setLineWidth(max(1, size * 0.006))
    context.strokePath()
    context.restoreGState()

    // The grid of tiles.
    let tileSide = size * 0.158
    let gap = size * 0.052
    let gridWidth = tileSide * 3 + gap * 2
    let originX = (size - gridWidth) / 2
    let originY = (size - gridWidth) / 2

    for row in 0..<3 {
        for column in 0..<3 {
            let index = row * 3 + column
            let colors = tileColors[index]
            let rect = CGRect(x: originX + CGFloat(column) * (tileSide + gap),
                              y: originY + CGFloat(row) * (tileSide + gap),
                              width: tileSide,
                              height: tileSide)
            let tilePath = CGPath(roundedRect: rect, cornerWidth: tileSide * 0.26,
                                   cornerHeight: tileSide * 0.26, transform: nil)

            // Shadow below the tile.
            context.saveGState()
            context.setShadow(offset: CGSize(width: 0, height: -tileSide * 0.035),
                              blur: tileSide * 0.16,
                              color: NSColor.black.withAlphaComponent(0.35).cgColor)
            context.addPath(tilePath)
            context.setFillColor(colors.1.cgColor)
            context.fillPath()
            context.restoreGState()

            // The tile itself, with a small gradient.
            context.saveGState()
            context.addPath(tilePath)
            context.clip()
            let gradient = CGGradient(colorsSpace: colorSpace,
                                      colors: [colors.0.cgColor, colors.1.cgColor] as CFArray,
                                      locations: [0, 1])!
            context.drawLinearGradient(gradient,
                                       start: CGPoint(x: rect.minX, y: rect.maxY),
                                       end: CGPoint(x: rect.minX, y: rect.minY),
                                       options: [])
            // A highlight across the upper part.
            let gloss = CGGradient(colorsSpace: colorSpace,
                                   colors: [NSColor.white.withAlphaComponent(0.35).cgColor,
                                            NSColor.white.withAlphaComponent(0.0).cgColor] as CFArray,
                                   locations: [0, 1])!
            context.drawLinearGradient(gloss,
                                       start: CGPoint(x: rect.minX, y: rect.maxY),
                                       end: CGPoint(x: rect.minX, y: rect.midY),
                                       options: [])
            context.restoreGState()
        }
    }

    return context.makeImage()!
}

/// Writes a PNG.
func write(_ image: CGImage, to url: URL) {
    let rep = NSBitmapImageRep(cgImage: image)
    rep.size = NSSize(width: image.width, height: image.height)
    guard let data = rep.representation(using: .png, properties: [:]) else {
        fatalError("could not encode \(url.lastPathComponent)")
    }
    try! data.write(to: url)
}

// The icon set that `iconutil` turns into the .icns file.
let iconset = outputDirectory.appendingPathComponent("AppIcon.iconset")
try! FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

let variants: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

for (name, pixels) in variants {
    // Every size is drawn on its own — nothing is enlarged.
    write(drawIcon(pixels: pixels), to: iconset.appendingPathComponent(name))
}

// The master image.
write(drawIcon(pixels: 1024), to: outputDirectory.appendingPathComponent("AppIcon-1024.png"))

print("icon written to \(outputDirectory.path)")
