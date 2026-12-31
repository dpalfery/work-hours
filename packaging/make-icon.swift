#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

// Draws the Work Hours app icon: a clock face, in a light and a dark appearance.
// Usage: swift packaging/make-icon.swift [--appearance light|dark] [--output AppIcon.icns]

struct Options {
    var appearance = "light"
    var output = "AppIcon.icns"
}

func usage() -> Never {
    FileHandle.standardError.write(Data("usage: make-icon.swift [--appearance light|dark] [--output path.icns]\n".utf8))
    exit(2)
}

func parseOptions() -> Options {
    var options = Options()
    var args = Array(CommandLine.arguments.dropFirst())
    while !args.isEmpty {
        let arg = args.removeFirst()
        switch arg {
        case "--appearance":
            guard !args.isEmpty else { usage() }
            options.appearance = args.removeFirst()
        case "--output":
            guard !args.isEmpty else { usage() }
            options.output = args.removeFirst()
        case "-h", "--help":
            usage()
        default:
            FileHandle.standardError.write(Data("unknown argument: \(arg)\n".utf8))
            usage()
        }
    }
    guard options.appearance == "light" || options.appearance == "dark" else {
        FileHandle.standardError.write(Data("appearance must be light or dark\n".utf8))
        exit(2)
    }
    return options
}

struct Palette {
    let backgroundTop: CGColor
    let backgroundBottom: CGColor
    let ring: CGColor
    let face: CGColor
    let marks: CGColor
    let hands: CGColor
    let accent: CGColor

    static func forAppearance(_ appearance: String) -> Palette {
        if appearance == "dark" {
            return Palette(
                backgroundTop: CGColor(red: 0.22, green: 0.23, blue: 0.26, alpha: 1),
                backgroundBottom: CGColor(red: 0.10, green: 0.11, blue: 0.13, alpha: 1),
                ring: CGColor(red: 0.47, green: 0.49, blue: 0.54, alpha: 1),
                face: CGColor(red: 0.17, green: 0.18, blue: 0.21, alpha: 1),
                marks: CGColor(red: 0.86, green: 0.87, blue: 0.90, alpha: 1),
                hands: CGColor(red: 0.96, green: 0.96, blue: 0.97, alpha: 1),
                accent: CGColor(red: 1.00, green: 0.58, blue: 0.21, alpha: 1)
            )
        }
        return Palette(
            backgroundTop: CGColor(red: 0.99, green: 0.97, blue: 0.93, alpha: 1),
            backgroundBottom: CGColor(red: 0.90, green: 0.86, blue: 0.79, alpha: 1),
            ring: CGColor(red: 0.62, green: 0.56, blue: 0.48, alpha: 1),
            face: CGColor(red: 1.00, green: 1.00, blue: 1.00, alpha: 0.92),
            marks: CGColor(red: 0.25, green: 0.30, blue: 0.36, alpha: 1),
            hands: CGColor(red: 0.13, green: 0.17, blue: 0.22, alpha: 1),
            accent: CGColor(red: 0.90, green: 0.40, blue: 0.12, alpha: 1)
        )
    }
}

func point(center: CGPoint, degrees: CGFloat, radius: CGFloat) -> CGPoint {
    let radians = (degrees - 90) * .pi / 180
    return CGPoint(x: center.x + cos(radians) * radius, y: center.y + sin(radians) * radius)
}

func drawHand(in context: CGContext, center: CGPoint, degrees: CGFloat, radius: CGFloat, width: CGFloat, color: CGColor) {
    context.setStrokeColor(color)
    context.setLineWidth(width)
    context.setLineCap(.round)
    context.move(to: center)
    context.addLine(to: point(center: center, degrees: degrees, radius: radius))
    context.strokePath()
}

func renderPNG(size: Int, palette: Palette) -> Data? {
    let space = CGColorSpaceCreateDeviceRGB()
    guard let context = CGContext(
        data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return nil }

    let side = CGFloat(size)
    let center = CGPoint(x: side / 2, y: side / 2)
    context.setShouldAntialias(true)
    context.interpolationQuality = .high

    // Rounded-square background.
    let inset = side * 0.055
    let background = CGRect(x: inset, y: inset, width: side - inset * 2, height: side - inset * 2)
    let corner = side * 0.225
    let backgroundPath = CGPath(roundedRect: background, cornerWidth: corner, cornerHeight: corner, transform: nil)
    context.saveGState()
    context.addPath(backgroundPath)
    context.clip()
    if let gradient = CGGradient(
        colorsSpace: space, colors: [palette.backgroundTop, palette.backgroundBottom] as CFArray,
        locations: [0, 1]
    ) {
        context.drawLinearGradient(
            gradient,
            start: CGPoint(x: center.x, y: side - inset),
            end: CGPoint(x: center.x, y: inset),
            options: []
        )
    }
    context.restoreGState()

    // Clock face, ring and marks.
    let ringRadius = side * 0.32
    let faceRect = CGRect(x: center.x - ringRadius, y: center.y - ringRadius, width: ringRadius * 2, height: ringRadius * 2)
    context.setFillColor(palette.face)
    context.fillEllipse(in: faceRect)
    context.setStrokeColor(palette.ring)
    context.setLineWidth(side * 0.028)
    context.strokeEllipse(in: faceRect)

    context.setStrokeColor(palette.marks)
    context.setLineCap(.round)
    context.setLineWidth(side * 0.022)
    for hour in 0..<12 {
        let degrees = CGFloat(hour) * 30
        let outer = point(center: center, degrees: degrees, radius: side * 0.275)
        let inner = point(center: center, degrees: degrees, radius: side * (hour % 3 == 0 ? 0.235 : 0.25))
        context.move(to: inner)
        context.addLine(to: outer)
        context.strokePath()
    }

    // Hands at ten past ten, plus an orange second hand.
    drawHand(in: context, center: center, degrees: 300, radius: side * 0.155, width: side * 0.042, color: palette.hands)
    drawHand(in: context, center: center, degrees: 60, radius: side * 0.225, width: side * 0.030, color: palette.hands)
    drawHand(in: context, center: center, degrees: 190, radius: side * 0.25, width: side * 0.012, color: palette.accent)

    let hubRadius = side * 0.028
    context.setFillColor(palette.hands)
    context.fillEllipse(in: CGRect(x: center.x - hubRadius, y: center.y - hubRadius, width: hubRadius * 2, height: hubRadius * 2))
    context.setFillColor(palette.accent)
    let dotRadius = side * 0.014
    context.fillEllipse(in: CGRect(x: center.x - dotRadius, y: center.y - dotRadius, width: dotRadius * 2, height: dotRadius * 2))

    guard let image = context.makeImage() else { return nil }
    return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
}

let options = parseOptions()
let outputURL = URL(fileURLWithPath: options.output)
let outputDirectory = outputURL.deletingLastPathComponent()
let fileManager = FileManager.default
try fileManager.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

let iconsetURL = outputDirectory.appendingPathComponent("\(outputURL.deletingPathExtension().lastPathComponent).iconset")
try? fileManager.removeItem(at: iconsetURL)
try fileManager.createDirectory(at: iconsetURL, withIntermediateDirectories: true)

let palette = Palette.forAppearance(options.appearance)
let renders: [(name: String, size: Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
]

for item in renders {
    guard let data = renderPNG(size: item.size, palette: palette) else {
        FileHandle.standardError.write(Data("could not draw \(item.name)\n".utf8))
        exit(1)
    }
    try data.write(to: iconsetURL.appendingPathComponent(item.name))
}

let process = Process()
process.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
process.arguments = ["-c", "icns", "-o", outputURL.path, iconsetURL.path]
try process.run()
process.waitUntilExit()
try? fileManager.removeItem(at: iconsetURL)
guard process.terminationStatus == 0 else {
    FileHandle.standardError.write(Data("iconutil failed with status \(process.terminationStatus)\n".utf8))
    exit(1)
}
print("Wrote \(outputURL.path) (\(options.appearance))")
