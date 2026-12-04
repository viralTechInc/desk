// Generates the iPhone app icon: the Mac icon's paper tile, ruled lines, time block and "desk."
// wordmark, drawn edge to edge and without transparency (iOS masks the corners itself).
// Usage: swift scripts/make-icon-ios.swift DeskiOS/Resources/Assets.xcassets/AppIcon.appiconset
import AppKit

let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "."
let size: CGFloat = 1024
let px = Int(size)

guard let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { fatalError("no context") }
NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)

let rect = CGRect(x: 0, y: 0, width: size, height: size)
ctx.setFillColor(NSColor(srgbRed: 0.98, green: 0.973, blue: 0.957, alpha: 1).cgColor)
ctx.fill(rect)

// Faint ruled lines
ctx.setStrokeColor(NSColor(srgbRed: 0.91, green: 0.894, blue: 0.867, alpha: 1).cgColor)
ctx.setLineWidth(size * 0.006)
var y = rect.minY + rect.height * 0.22
while y < rect.maxY - rect.height * 0.3 {
    ctx.move(to: CGPoint(x: rect.minX + rect.width * 0.14, y: y))
    ctx.addLine(to: CGPoint(x: rect.maxX - rect.width * 0.14, y: y))
    ctx.strokePath()
    y += rect.height * 0.13
}

// Coloured time block
let block = CGRect(x: rect.minX + rect.width * 0.14, y: rect.minY + rect.height * 0.22 + rect.height * 0.13 * 0.5,
                   width: rect.width * 0.5, height: rect.height * 0.13 * 1.6)
ctx.addPath(CGPath(roundedRect: block, cornerWidth: size * 0.02, cornerHeight: size * 0.02, transform: nil))
ctx.setFillColor(NSColor(srgbRed: 0.322, green: 0.498, blue: 0.788, alpha: 0.28).cgColor)
ctx.fillPath()
ctx.setFillColor(NSColor(srgbRed: 0.322, green: 0.498, blue: 0.788, alpha: 1).cgColor)
ctx.fill(CGRect(x: block.minX, y: block.minY, width: size * 0.018, height: block.height))

// Wordmark
let font = NSFont(descriptor: NSFontDescriptor.preferredFontDescriptor(forTextStyle: .title1).withDesign(.serif)!
    .withSymbolicTraits(.italic), size: size * 0.3) ?? NSFont.systemFont(ofSize: size * 0.3)
let text = NSAttributedString(string: "desk.", attributes: [
    .font: font, .foregroundColor: NSColor(srgbRed: 0.141, green: 0.141, blue: 0.141, alpha: 1),
])
let textSize = text.size()
text.draw(at: CGPoint(x: rect.minX + rect.width * 0.14, y: rect.maxY - rect.height * 0.2 - textSize.height))

guard let image = ctx.makeImage() else { fatalError("no image") }
let url = URL(fileURLWithPath: "\(outDir)/icon-1024.png")
guard let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else { fatalError("no destination") }
CGImageDestinationAddImage(dest, image, nil)
guard CGImageDestinationFinalize(dest) else { fatalError("could not write \(url.path)") }
print("icon written to \(url.path)")
