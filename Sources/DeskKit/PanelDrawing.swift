import AppKit
import CoreText
import CoreVideo

/// Draws the panels that are not windows. Safe off the main thread.
public enum PanelDrawing {
    public static let metricsSize = CGSize(width: 440, height: 300)
    public static let logSize = CGSize(width: 900, height: 560)
    static let scale: CGFloat = 2

    public static func makePixelBuffer(width: Int, height: Int) -> CVPixelBuffer? {
        var out: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, [
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
            kCVPixelBufferMetalCompatibilityKey: true,
        ] as CFDictionary, &out)
        return out
    }

    /// Runs `body` in points with the origin at the bottom left.
    static func image(_ size: CGSize, _ body: (CGContext) -> Void) -> CVPixelBuffer? {
        guard let pb = makePixelBuffer(width: Int(size.width * scale), height: Int(size.height * scale)) else { return nil }
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        guard let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pb), width: CVPixelBufferGetWidth(pb), height: CVPixelBufferGetHeight(pb),
                                  bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pb), space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        ctx.scaleBy(x: scale, y: scale)
        ctx.setFillColor(CGColor(srgbRed: 0.055, green: 0.063, blue: 0.082, alpha: 1))
        ctx.fill(CGRect(origin: .zero, size: size))
        body(ctx)
        return pb
    }

    private static let bright = CGColor(srgbRed: 0.93, green: 0.95, blue: 0.98, alpha: 1)
    private static let dim = CGColor(srgbRed: 0.58, green: 0.63, blue: 0.71, alpha: 1)
    private static let accent = CGColor(srgbRed: 0.36, green: 0.67, blue: 1, alpha: 1)

    private static func attributed(_ s: String, _ font: NSFont, _ color: CGColor) -> NSAttributedString {
        NSAttributedString(string: s, attributes: [
            .font: font, NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
        ])
    }

    private static func text(_ ctx: CGContext, _ s: String, x: CGFloat, y: CGFloat, font: NSFont, color: CGColor, alignRight: Bool = false) {
        let line = CTLineCreateWithAttributedString(attributed(s, font, color))
        let w: CGFloat = alignRight ? CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)) : 0
        ctx.textPosition = CGPoint(x: x - w, y: y)
        CTLineDraw(line, ctx)
    }

    public static func metrics(_ m: SystemMetrics, cpuHistory: [Double], date: Date = Date()) -> CVPixelBuffer? {
        let size = metricsSize
        return image(size) { ctx in
            let f = DateFormatter()
            f.locale = Locale(identifier: "zh_CN")
            f.dateFormat = "HH:mm:ss"
            let left: CGFloat = 26, right = size.width - 26
            text(ctx, f.string(from: date), x: left, y: 232, font: .monospacedDigitSystemFont(ofSize: 46, weight: .medium), color: bright)
            f.dateFormat = "M月d日 EEEE"
            text(ctx, f.string(from: date), x: right, y: 234, font: .systemFont(ofSize: 17), color: dim, alignRight: true)

            func bar(_ y: CGFloat, _ name: String, _ value: String, _ fraction: Double) {
                text(ctx, name, x: left, y: y, font: .systemFont(ofSize: 17), color: dim)
                text(ctx, value, x: right, y: y, font: .monospacedDigitSystemFont(ofSize: 17, weight: .medium), color: bright, alignRight: true)
                let track = CGRect(x: left, y: y - 16, width: right - left, height: 6)
                ctx.setFillColor(CGColor(srgbRed: 0.16, green: 0.18, blue: 0.23, alpha: 1))
                ctx.addPath(CGPath(roundedRect: track, cornerWidth: 3, cornerHeight: 3, transform: nil)); ctx.fillPath()
                let w = max(6, track.width * min(max(fraction, 0), 1))
                ctx.setFillColor(fraction > 0.9 ? CGColor(srgbRed: 1, green: 0.55, blue: 0.35, alpha: 1) : accent)
                ctx.addPath(CGPath(roundedRect: CGRect(x: track.minX, y: track.minY, width: w, height: 6), cornerWidth: 3, cornerHeight: 3, transform: nil)); ctx.fillPath()
            }
            bar(188, "处理器", String(format: "%.0f%%", m.cpu * 100), m.cpu)
            let gb = 1_073_741_824.0
            bar(142, "内存", String(format: "%.1f / %.0f GB", Double(m.memoryUsed) / gb, Double(m.memoryTotal) / gb),
                m.memoryTotal > 0 ? Double(m.memoryUsed) / Double(m.memoryTotal) : 0)

            if cpuHistory.count > 1 {
                let box = CGRect(x: left, y: 62, width: right - left, height: 48)
                ctx.setStrokeColor(accent); ctx.setLineWidth(1.5); ctx.setLineJoin(.round)
                for (i, v) in cpuHistory.enumerated() {
                    let p = CGPoint(x: box.minX + box.width * CGFloat(i) / CGFloat(cpuHistory.count - 1), y: box.minY + box.height * min(max(v, 0), 1))
                    if i == 0 { ctx.move(to: p) } else { ctx.addLine(to: p) }
                }
                ctx.strokePath()
            }
            text(ctx, "网络", x: left, y: 26, font: .systemFont(ofSize: 17), color: dim)
            text(ctx, "↓ \(SystemMetrics.rate(m.down))   ↑ \(SystemMetrics.rate(m.up))", x: right, y: 26,
                 font: .monospacedDigitSystemFont(ofSize: 17, weight: .medium), color: bright, alignRight: true)
        }
    }

    public static func log(_ lines: [String], title: String, exists: Bool) -> CVPixelBuffer? {
        let size = logSize
        return image(size) { ctx in
            let left: CGFloat = 20, width = size.width - 40, top = size.height - 48
            text(ctx, title, x: left, y: size.height - 30, font: .systemFont(ofSize: 15, weight: .semibold), color: exists ? bright : dim)
            guard exists else {
                text(ctx, "文件不存在，等待它出现…", x: left, y: top - 24, font: .systemFont(ofSize: 17), color: dim)
                return
            }
            // Newest line at the bottom; wrap long ones; fill upwards until the panel is full.
            let font = NSFont.monospacedSystemFont(ofSize: 15, weight: .regular), step: CGFloat = 20
            var y: CGFloat = 16
            outer: for line in lines.reversed() {
                let typesetter = CTTypesetterCreateWithAttributedString(attributed(line.isEmpty ? " " : line, font, bright))
                let length = max(1, (line as NSString).length)
                var pieces: [CTLine] = [], start = 0
                while start < length, pieces.count < 40 {
                    let n = max(1, CTTypesetterSuggestLineBreak(typesetter, start, Double(width)))
                    pieces.append(CTTypesetterCreateLine(typesetter, CFRange(location: start, length: min(n, length - start))))
                    start += n
                }
                for piece in pieces.reversed() {
                    guard y + step <= top else { break outer }
                    ctx.textPosition = CGPoint(x: left, y: y)
                    CTLineDraw(piece, ctx)
                    y += step
                }
            }
        }
    }

    /// Shown until a window's first picture arrives, or after it has closed.
    public static func placeholder(_ message: String, size: CGSize) -> CVPixelBuffer? {
        let s = CGSize(width: max(size.width, 320), height: max(size.height, 200))
        return image(s) { ctx in
            let line = CTLineCreateTruncatedLine(CTLineCreateWithAttributedString(attributed(message, .systemFont(ofSize: 18), dim)), Double(s.width - 40), .end, nil)
            guard let line else { return }
            let textWidth = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            ctx.textPosition = CGPoint(x: (s.width - textWidth) / 2, y: s.height / 2 - 6)
            CTLineDraw(line, ctx)
        }
    }
}
