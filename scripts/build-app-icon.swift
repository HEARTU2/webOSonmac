// SPDX-FileCopyrightText: 2026 HEARTU2
// SPDX-License-Identifier: GPL-3.0-only
// Writes the macOS icon sizes from one square image. Build time only.
//   swift build-app-icon.swift <source.png> <destination.iconset>
import ImageIO
import UniformTypeIdentifiers
import Foundation

let arguments = CommandLine.arguments
guard arguments.count == 3,
      let input = CGImageSourceCreateWithURL(URL(fileURLWithPath: arguments[1]) as CFURL, nil),
      let artwork = CGImageSourceCreateImageAtIndex(input, 0, nil),
      artwork.width == artwork.height, artwork.width >= 1024 else {
    fatalError("usage: build-app-icon.swift <square PNG of at least 1024 pixels> <destination.iconset>")
}
let destination = URL(fileURLWithPath: arguments[2], isDirectory: true)
try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let size = points * scale
        let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.interpolationQuality = .high
        context.draw(artwork, in: CGRect(x: 0, y: 0, width: size, height: size))
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        let writer = CGImageDestinationCreateWithURL(destination.appendingPathComponent(name) as CFURL,
                                                     UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(writer, context.makeImage()!, nil)
        guard CGImageDestinationFinalize(writer) else { fatalError("icon encoding failed") }
    }
}
