// SPDX-FileCopyrightText: 2026 HEARTU2
// SPDX-License-Identifier: GPL-3.0-only
import AppKit

// Draws the background of the disk image's window: where to drag the app, and what to do
// the first time it is opened. Usage: make-dmg-background.swift <output folder>
//
// It writes background.pdf, which the image uses, and background.png, a 1x preview.
// Finder sizes a bitmap background by its pixels and ignores its resolution, so a 2x
// bitmap fills the window at twice its size; a PDF keeps its width x height in points and
// is sharp on every display. The window's content area is width x height points.
guard CommandLine.arguments.count == 2 else {
    FileHandle.standardError.write(Data("Usage: make-dmg-background.swift <output folder>\n".utf8))
    exit(2)
}
let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let width: CGFloat = 680, height: CGFloat = 540

let ink = NSColor(red: 0.13, green: 0.17, blue: 0.24, alpha: 1)
let quiet = NSColor(red: 0.33, green: 0.38, blue: 0.47, alpha: 1)
let accent = NSColor(red: 0.12, green: 0.43, blue: 0.78, alpha: 1)

func text(_ string: String, size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor = ink,
          in rect: NSRect, alignment: NSTextAlignment = .left, lineSpacing: CGFloat = 3) {
    let style = NSMutableParagraphStyle()
    style.alignment = alignment
    style.lineSpacing = lineSpacing
    NSAttributedString(string: string, attributes: [
        .font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color, .paragraphStyle: style,
    ]).draw(with: rect, options: [.usesLineFragmentOrigin])
}

// y counts down from the top of the window, as Finder's icon positions do.
func draw() {
    NSGradient(colors: [NSColor(red: 0.97, green: 0.98, blue: 0.99, alpha: 1),
                        NSColor(red: 0.89, green: 0.92, blue: 0.96, alpha: 1)])!
        .draw(in: NSRect(x: 0, y: 0, width: width, height: height), angle: 90)

    text("Install Classic webOS", size: 28, weight: .semibold, in: NSRect(x: 0, y: 24, width: width, height: 36), alignment: .center)
    text("Drag Classic webOS into your Applications folder.", size: 14, color: quiet,
         in: NSRect(x: 0, y: 64, width: width, height: 20), alignment: .center)

    // The arrow runs between the two icons, which Finder centers at y = 150.
    accent.setStroke()
    accent.setFill()
    let arrow = NSBezierPath()
    arrow.lineWidth = 4
    arrow.lineCapStyle = .round
    arrow.move(to: NSPoint(x: 262, y: 150))
    arrow.line(to: NSPoint(x: 394, y: 150))
    arrow.stroke()
    let head = NSBezierPath()
    head.move(to: NSPoint(x: 414, y: 150))
    head.line(to: NSPoint(x: 390, y: 135))
    head.line(to: NSPoint(x: 390, y: 165))
    head.close()
    head.fill()

    let panel = NSRect(x: 32, y: 224, width: 616, height: 164)
    let shape = NSBezierPath(roundedRect: panel, xRadius: 14, yRadius: 14)
    NSColor.white.withAlphaComponent(0.78).setFill()
    shape.fill()
    accent.withAlphaComponent(0.28).setStroke()
    shape.lineWidth = 1
    shape.stroke()

    text("The first time you open it", size: 13, weight: .semibold, in: NSRect(x: 52, y: 238, width: 576, height: 18))
    text("Apple has not notarized Classic webOS, so macOS asks you to approve it once.", size: 12, color: quiet,
         in: NSRect(x: 52, y: 259, width: 576, height: 18))
    let steps = [
        "1   Open it from Applications. When macOS says it cannot check the app, click Done.",
        "2   Open System Settings \u{203A} Privacy & Security, scroll to Security and click Open Anyway.",
        "3   Enter the name and password of an administrator of this Mac, then confirm.",
    ]
    for (index, step) in steps.enumerated() {
        text(step, size: 12, in: NSRect(x: 52, y: 288 + CGFloat(index) * 24, width: 576, height: 20))
    }
    text("Do not move it to the Trash. The full steps are in Read Me First.txt.", size: 11, color: quiet,
         in: NSRect(x: 52, y: 364, width: 576, height: 18))

    text("Also in this image", size: 12, weight: .medium, color: quiet,
         in: NSRect(x: 0, y: 394, width: width, height: 18), alignment: .center)
}

func render(scale: CGFloat) throws -> Data {
    guard let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(width * scale), pixelsHigh: Int(height * scale),
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { throw CocoaError(.fileWriteUnknown) }
    bitmap.size = NSSize(width: width, height: height)
    guard let context = NSGraphicsContext(bitmapImageRep: bitmap) else { throw CocoaError(.fileWriteUnknown) }
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    let cg = context.cgContext
    cg.translateBy(x: 0, y: height * scale)
    cg.scaleBy(x: scale, y: -scale)
    NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
    draw()
    guard let data = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
    return data
}

func renderPDF(to url: URL) throws {
    var box = CGRect(x: 0, y: 0, width: width, height: height)
    guard let cg = CGContext(url as CFURL, mediaBox: &box, nil) else { throw CocoaError(.fileWriteUnknown) }
    cg.beginPDFPage(nil)
    NSGraphicsContext.saveGraphicsState()
    cg.translateBy(x: 0, y: height)
    cg.scaleBy(x: 1, y: -1)
    NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
    draw()
    NSGraphicsContext.restoreGraphicsState()
    cg.endPDFPage()
    cg.closePDF()
}

do {
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    try render(scale: 1).write(to: output.appendingPathComponent("background.png"))
    try renderPDF(to: output.appendingPathComponent("background.pdf"))
} catch {
    FileHandle.standardError.write(Data("Could not draw the background: \(error)\n".utf8))
    exit(1)
}
