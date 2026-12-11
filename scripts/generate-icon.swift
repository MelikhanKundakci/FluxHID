#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: generate-icon.swift <output_icns_path> [source_png_path]\n", stderr)
    exit(1)
}

let outputURL = URL(fileURLWithPath: CommandLine.arguments[1])
let sourceImageURL: URL? = CommandLine.arguments.count >= 3 ? URL(fileURLWithPath: CommandLine.arguments[2]) : nil
try FileManager.default.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)

let loadedSourceImage: CGImage? = {
    guard let url = sourceImageURL,
          FileManager.default.fileExists(atPath: url.path),
          let nsImage = NSImage(contentsOf: url),
          let tiff = nsImage.tiffRepresentation,
          let rep = NSBitmapImageRep(data: tiff) else {
        return nil
    }
    return rep.cgImage
}()

// Modern macOS ICNS PNG chunk types
let chunks: [(tag: String, px: Int)] = [
    ("ic11", 32),   // 16x16@2x
    ("ic12", 64),   // 32x32@2x
    ("ic07", 128),  // 128x128
    ("ic13", 256),  // 128x128@2x
    ("ic08", 256),  // 256x256
    ("ic14", 512),  // 256x256@2x
    ("ic09", 512),  // 512x512
    ("ic10", 1024)  // 512x512@2x
]

func renderIconPNG(size: Int) -> Data? {
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: size * 4,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return nil }

    let s = CGFloat(size)
    let inset = s * 0.08
    let rect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let cornerRadius = s * 0.22
    let squircle = CGPath(roundedRect: rect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

    if let sourceCG = loadedSourceImage {
        ctx.saveGState()
        ctx.addPath(squircle)
        ctx.clip()
        ctx.interpolationQuality = .high
        ctx.draw(sourceCG, in: rect)
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(squircle)
        ctx.setStrokeColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.14))
        ctx.setLineWidth(max(1.0, s * 0.012))
        ctx.strokePath()
        ctx.restoreGState()
    } else {
        ctx.saveGState()
        ctx.addPath(squircle)
        ctx.clip()
        let bgColors = [
            CGColor(red: 0.06, green: 0.08, blue: 0.14, alpha: 1.0),
            CGColor(red: 0.10, green: 0.14, blue: 0.24, alpha: 1.0)
        ] as CFArray
        if let bgGrad = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 1.0]) {
            ctx.drawLinearGradient(bgGrad, start: CGPoint(x: 0, y: s), end: CGPoint(x: s, y: 0), options: [])
        }
        ctx.restoreGState()

        let bolt = CGMutablePath()
        bolt.move(to: CGPoint(x: s * 0.56, y: s * 0.80))
        bolt.addLine(to: CGPoint(x: s * 0.30, y: s * 0.48))
        bolt.addLine(to: CGPoint(x: s * 0.47, y: s * 0.48))
        bolt.addLine(to: CGPoint(x: s * 0.42, y: s * 0.20))
        bolt.addLine(to: CGPoint(x: s * 0.70, y: s * 0.52))
        bolt.addLine(to: CGPoint(x: s * 0.52, y: s * 0.52))
        bolt.closeSubpath()

        ctx.saveGState()
        ctx.addPath(bolt)
        ctx.clip()
        let boltColors = [
            CGColor(red: 0.0, green: 0.88, blue: 1.0, alpha: 1.0),
            CGColor(red: 0.56, green: 0.36, blue: 0.98, alpha: 1.0)
        ] as CFArray
        if let boltGrad = CGGradient(colorsSpace: colorSpace, colors: boltColors, locations: [0.0, 1.0]) {
            ctx.drawLinearGradient(boltGrad, start: CGPoint(x: s * 0.3, y: s * 0.8), end: CGPoint(x: s * 0.7, y: s * 0.2), options: [])
        }
        ctx.restoreGState()
    }

    guard let cgImage = ctx.makeImage() else { return nil }
    let rep = NSBitmapImageRep(cgImage: cgImage)
    return rep.representation(using: .png, properties: [:])
}

func appendUInt32BE(_ value: UInt32, to data: inout Data) {
    var be = value.bigEndian
    withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
}

var bodyData = Data()
for item in chunks {
    guard let png = renderIconPNG(size: item.px) else { continue }
    let chunkSize = UInt32(8 + png.count)
    bodyData.append(contentsOf: item.tag.utf8.prefix(4))
    appendUInt32BE(chunkSize, to: &bodyData)
    bodyData.append(png)
}

var icnsData = Data()
icnsData.append(contentsOf: "icns".utf8)
appendUInt32BE(UInt32(8 + bodyData.count), to: &icnsData)
icnsData.append(bodyData)

try icnsData.write(to: outputURL, options: .atomic)
print("Generated \(outputURL.path) (\(icnsData.count) bytes, source=\(loadedSourceImage != nil ? "custom-png" : "fallback"))")
