import AppKit

func drawMark() {
    let background = NSColor(white: 0.075, alpha: 1)
    let ink = NSColor(white: 0.92, alpha: 1)
    background.setFill()
    NSBezierPath(roundedRect: NSRect(x: 80, y: 80, width: 864, height: 864), xRadius: 194, yRadius: 194).fill()

    let feather = NSBezierPath()
    feather.move(to: NSPoint(x: 326, y: 322))
    feather.curve(to: NSPoint(x: 744, y: 782), controlPoint1: NSPoint(x: 272, y: 526), controlPoint2: NSPoint(x: 512, y: 804))
    feather.curve(to: NSPoint(x: 422, y: 338), controlPoint1: NSPoint(x: 734, y: 558), controlPoint2: NSPoint(x: 595, y: 346))
    feather.curve(to: NSPoint(x: 326, y: 322), controlPoint1: NSPoint(x: 390, y: 316), controlPoint2: NSPoint(x: 352, y: 312))
    feather.close()
    ink.setFill()
    feather.fill()

    let quill = NSBezierPath()
    quill.move(to: NSPoint(x: 282, y: 230))
    quill.curve(to: NSPoint(x: 612, y: 650), controlPoint1: NSPoint(x: 352, y: 352), controlPoint2: NSPoint(x: 480, y: 532))
    quill.lineWidth = 26
    quill.lineCapStyle = .round
    ink.setStroke()
    quill.stroke()

    let spine = NSBezierPath()
    spine.move(to: NSPoint(x: 348, y: 364))
    spine.curve(to: NSPoint(x: 661, y: 699), controlPoint1: NSPoint(x: 420, y: 470), controlPoint2: NSPoint(x: 556, y: 610))
    spine.lineWidth = 18
    spine.lineCapStyle = .round
    background.setStroke()
    spine.stroke()
    for (start, end) in [(NSPoint(x: 650, y: 512), NSPoint(x: 514, y: 540)), (NSPoint(x: 557, y: 398), NSPoint(x: 450, y: 455))] {
        let cut = NSBezierPath()
        cut.move(to: start)
        cut.line(to: end)
        cut.lineWidth = 22
        cut.lineCapStyle = .round
        cut.stroke()
    }
}

func png(size: Int) -> Data {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: size * 4, bitsPerPixel: 32)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    NSGraphicsContext.current?.cgContext.clear(CGRect(x: 0, y: 0, width: size, height: size))
    let transform = NSAffineTransform()
    transform.scale(by: CGFloat(size) / 1024)
    transform.concat()
    drawMark()
    NSGraphicsContext.restoreGraphicsState()
    return bitmap.representation(using: .png, properties: [:])!
}

let files = FileManager.default
let output = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "Resources", isDirectory: true)
let work = files.temporaryDirectory.appendingPathComponent("feather-icon-\(UUID().uuidString)", isDirectory: true)
let iconset = work.appendingPathComponent("AppIcon.iconset", isDirectory: true)
try files.createDirectory(at: iconset, withIntermediateDirectories: true)
try files.createDirectory(at: output, withIntermediateDirectories: true)
defer { try? files.removeItem(at: work) }
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let suffix = scale == 2 ? "@2x" : ""
        try png(size: points * scale).write(to: iconset.appendingPathComponent("icon_\(points)x\(points)\(suffix).png"))
    }
}
try png(size: 1024).write(to: output.appendingPathComponent("AppIcon.png"))
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", output.appendingPathComponent("AppIcon.icns").path]
try iconutil.run()
iconutil.waitUntilExit()
guard iconutil.terminationStatus == 0 else { exit(iconutil.terminationStatus) }
print("generated AppIcon.png and AppIcon.icns")
