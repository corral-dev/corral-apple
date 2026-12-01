// Small native helper for capture.py.
//   window-id <pid>      prints the largest on-screen layer-0 window id of that process
//   ocr <image>...       prints {"<path>": ["line", ...]} recognized by Vision (privacy gate)
//   frame <in> <bg> <light|dark> <out>  frames a window capture over a clean system wallpaper with shadow
import AppKit
import CoreGraphics
import Foundation
import Vision

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

func windowID(pid: Int32) -> Int? {
    let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        as? [[String: Any]] ?? []
    let candidates = info.filter {
        ($0[kCGWindowOwnerPID as String] as? Int32) == pid && ($0[kCGWindowLayer as String] as? Int) == 0
    }
    func area(_ window: [String: Any]) -> Double {
        let bounds = window[kCGWindowBounds as String] as? [String: Double] ?? [:]
        return (bounds["Width"] ?? 0) * (bounds["Height"] ?? 0)
    }
    return candidates.max { area($0) < area($1) }?[kCGWindowNumber as String] as? Int
}

func recognizedLines(_ path: String) -> [String] {
    guard let image = NSImage(contentsOfFile: path),
          let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
        fail("cannot read \(path)")
    }
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = false
    request.recognitionLanguages = ["en-US", "zh-Hans"]
    do {
        try VNImageRequestHandler(cgImage: cgImage).perform([request])
    } catch {
        fail("ocr failed for \(path): \(error)")
    }
    return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
}

func frameCapture(inputPath: String, bgPath: String, appearance: String, outputPath: String) {
    guard let winImage = NSImage(contentsOfFile: inputPath),
          let winCG = winImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
        fail("cannot read \(inputPath)")
    }
    let winW = CGFloat(winCG.width)
    let winH = CGFloat(winCG.height)
    let padX = (winW * 0.045).rounded()
    let padTop = (winW * 0.030).rounded()
    let padBottom = (winW * 0.042).rounded()
    let canvasW = Int(winW + padX * 2)
    let canvasH = Int(winH + padTop + padBottom)
    let isDark = appearance == "dark"

    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: canvasW,
        pixelsHigh: canvasH,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else {
        fail("cannot allocate output bitmap")
    }
    rep.size = NSSize(width: canvasW, height: canvasH)
    NSGraphicsContext.saveGraphicsState()
    guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else {
        fail("cannot create graphics context")
    }
    NSGraphicsContext.current = ctx
    let canvasRect = NSRect(x: 0, y: 0, width: canvasW, height: canvasH)

    if !bgPath.isEmpty, bgPath != "none",
       let bgImage = NSImage(contentsOfFile: bgPath),
       let bgCG = bgImage.cgImage(forProposedRect: nil, context: nil, hints: nil) {
        let bgW = CGFloat(bgCG.width)
        let bgH = CGFloat(bgCG.height)
        let scale = max(CGFloat(canvasW) / bgW, CGFloat(canvasH) / bgH)
        let drawW = bgW * scale
        let drawH = bgH * scale
        let drawRect = NSRect(
            x: (CGFloat(canvasW) - drawW) / 2,
            y: (CGFloat(canvasH) - drawH) / 2,
            width: drawW,
            height: drawH
        )
        NSImage(cgImage: bgCG, size: drawRect.size).draw(
            in: drawRect,
            from: .zero,
            operation: .copy,
            fraction: 1.0
        )
    } else {
        let start = isDark
            ? NSColor(srgbRed: 0.09, green: 0.11, blue: 0.13, alpha: 1)
            : NSColor(srgbRed: 0.90, green: 0.92, blue: 0.94, alpha: 1)
        let end = isDark
            ? NSColor(srgbRed: 0.05, green: 0.07, blue: 0.08, alpha: 1)
            : NSColor(srgbRed: 0.83, green: 0.86, blue: 0.90, alpha: 1)
        NSGradient(starting: start, ending: end)?.draw(in: canvasRect, angle: -35)
    }

    // Soft ambient shadow beneath the window; keep mask cleanly inset from transparent window corners.
    let winRect = NSRect(x: padX, y: padBottom, width: winW, height: winH)
    let cornerRadius = (winW * 0.011).rounded()
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(isDark ? 0.56 : 0.24)
    shadow.shadowBlurRadius = (winW * 0.015).rounded()
    shadow.shadowOffset = NSSize(width: 0, height: -(winW * 0.006).rounded())
    shadow.set()
    NSColor.black.withAlphaComponent(0.95).setFill()
    let shadowPath = NSBezierPath(roundedRect: winRect.insetBy(dx: 2, dy: 2),
                                  xRadius: cornerRadius, yRadius: cornerRadius)
    shadowPath.fill()
    NSGraphicsContext.restoreGraphicsState()

    NSImage(cgImage: winCG, size: winRect.size).draw(
        in: winRect,
        from: .zero,
        operation: .sourceOver,
        fraction: 1.0
    )
    NSGraphicsContext.restoreGraphicsState()

    guard let png = rep.representation(using: .png, properties: [:]) else {
        fail("cannot encode png")
    }
    do {
        try png.write(to: URL(fileURLWithPath: outputPath))
    } catch {
        fail("cannot write \(outputPath): \(error)")
    }
}

let arguments = Array(CommandLine.arguments.dropFirst())
switch arguments.first {
case "window-id":
    guard arguments.count == 2, let pid = Int32(arguments[1]) else { fail("usage: window-id <pid>") }
    guard let id = windowID(pid: pid) else { fail("no on-screen window for pid \(pid)") }
    print(id)
case "ocr":
    var result: [String: [String]] = [:]
    for path in arguments.dropFirst() { result[path] = recognizedLines(path) }
    let data = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
    FileHandle.standardOutput.write(data)
case "frame":
    guard arguments.count == 5 else { fail("usage: frame <in> <bg|none> <light|dark> <out>") }
    frameCapture(inputPath: arguments[1], bgPath: arguments[2], appearance: arguments[3], outputPath: arguments[4])
default:
    fail("usage: capture_helper window-id <pid> | ocr <image>... | frame <in> <bg|none> <light|dark> <out>")
}
