import AppKit
import CoreGraphics

// Builds a macOS .icns from the squircle artwork centered in Assets/tagtrail-logo.jpg.
// Crops the outer slate padding to the squircle bounds and places it within Apple's
// standard 824/1024 macOS icon grid with transparent corners and subtle elevation shadow.

let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let source = root.appendingPathComponent("Assets/tagtrail-logo.jpg")
let output = root.appendingPathComponent("Assets/TagTrail.icns")
let work = FileManager.default.temporaryDirectory.appendingPathComponent("TagTrailIcon.iconset")

let cornerFraction = 0.2237
let marginFraction = 100.0 / 1024.0
let artworkCrop = CGRect(x: 236, y: 236, width: 550, height: 550)

guard let nsImage = NSImage(contentsOf: source),
      let baseCG = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil),
      let cropped = baseCG.cropping(to: artworkCrop) else {
    fatalError("Failed to load or crop source logo")
}

func render(size: Int) -> CGImage? {
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    guard let context = CGContext(
        data: nil, width: size, height: size, bitsPerComponent: 8,
        bytesPerRow: 0, space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return nil }

    let side = Double(size)
    let inset = side * marginFraction
    let targetRect = CGRect(x: inset, y: inset, width: side - inset * 2, height: side - inset * 2)
    let cornerRadius = targetRect.width * cornerFraction
    let squircle = CGPath(roundedRect: targetRect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

    context.clear(CGRect(x: 0, y: 0, width: size, height: size))

    if size >= 32 {
        context.saveGState()
        context.setShadow(
            offset: CGSize(width: 0, height: -side * 0.014),
            blur: side * 0.032,
            color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.42)
        )
        context.addPath(squircle)
        context.setFillColor(CGColor(red: 0.09, green: 0.12, blue: 0.18, alpha: 1))
        context.fillPath()
        context.restoreGState()
    }

    context.saveGState()
    context.addPath(squircle)
    context.clip()
    context.interpolationQuality = .high
    context.draw(cropped, in: targetRect)
    context.restoreGState()
    return context.makeImage()
}

try? FileManager.default.removeItem(at: work)
try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)

let variants: [(String, Int)] = [
    ("icon_16x16", 16), ("icon_16x16@2x", 32),
    ("icon_32x32", 32), ("icon_32x32@2x", 64),
    ("icon_128x128", 128), ("icon_128x128@2x", 256),
    ("icon_256x256", 256), ("icon_256x256@2x", 512),
    ("icon_512x512", 512), ("icon_512x512@2x", 1024),
]
for (name, size) in variants {
    guard let rendered = render(size: size),
          let data = NSBitmapImageRep(cgImage: rendered).representation(using: .png, properties: [:]) else {
        fatalError("icon render failed at \(size)")
    }
    try data.write(to: work.appendingPathComponent("\(name).png"))
}

let process = Process()
process.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
process.arguments = ["-c", "icns", work.path, "-o", output.path]
try process.run()
process.waitUntilExit()
guard process.terminationStatus == 0 else { fatalError("iconutil failed") }
try? FileManager.default.removeItem(at: work)
print("Wrote \(output.path)")
