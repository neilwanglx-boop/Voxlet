// Draws the app icon designs.
//   make-icon <design> <out.iconset>          → iconset for `iconutil -c icns`
//   make-icon --sheet <out.png> [design ...]  → preview grid (all designs if none listed)
import AppKit

typealias Painter = (CGContext) -> Void

let designs: [(id: String, name: String, paint: Painter)] = [
    ("wave-text", "A  声波成文", paintWaveText),
    ("bubble", "B  对话气泡", paintBubble),
    ("cursor", "C  光标声波", paintCursor),
    ("orb", "D  极光球", paintOrb),
    ("hanzi", "E  汉字「声」", paintHanzi),
    ("keycap", "F  按键声波", paintKeycap),
    ("glass", "G  玻璃质感", paintGlass),
    ("caret", "H  声波光标", paintCaret),
    ("quote", "I  声波引号", paintQuote),
    ("monogram", "J  声波 V 字", paintMonogram),
]

// MARK: - Shared

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(
        srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
        green: CGFloat((hex >> 8) & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255,
        alpha: alpha
    )
}

func gradient(_ colors: [CGColor], _ locations: [CGFloat]? = nil) -> CGGradient {
    CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors as CFArray, locations: locations)!
}

/// macOS icon grid: 824×824 tile inside a 1024 canvas.
let tile = CGRect(x: 100, y: 100, width: 824, height: 824)

func tilePath() -> CGPath {
    CGPath(roundedRect: tile, cornerWidth: 186, cornerHeight: 186, transform: nil)
}

/// Shadowed tile filled with a vertical gradient (top colour first), plus a soft top sheen.
func drawTile(_ ctx: CGContext, top: CGColor, bottom: CGColor) {
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 30, color: color(0x000000, 0.35))
    ctx.addPath(tilePath())
    ctx.setFillColor(bottom)
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(tilePath())
    ctx.clip()
    ctx.drawLinearGradient(gradient([top, bottom]), start: CGPoint(x: 512, y: tile.maxY), end: CGPoint(x: 512, y: tile.minY), options: [])
    ctx.drawLinearGradient(
        gradient([color(0xFFFFFF, 0.16), color(0xFFFFFF, 0)]),
        start: CGPoint(x: 512, y: tile.maxY), end: CGPoint(x: 512, y: tile.midY), options: []
    )
    ctx.restoreGState()
}

func roundedBar(_ rect: CGRect) -> CGPath {
    let radius = min(rect.width, rect.height) / 2
    return CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

/// Fills `paths` with one gradient running from `from` to `to` across all of them.
func fill(_ ctx: CGContext, _ paths: [CGPath], with colors: [CGColor], from: CGPoint, to: CGPoint) {
    ctx.saveGState()
    for path in paths { ctx.addPath(path) }
    ctx.clip()
    ctx.drawLinearGradient(gradient(colors), start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.restoreGState()
}

// MARK: - A: waveform turning into lines of text

func paintWaveText(_ ctx: CGContext) {
    drawTile(ctx, top: color(0x232B63), bottom: color(0x0B0F26))

    let barWidth: CGFloat = 46
    let heights: [CGFloat] = [170, 330, 430, 250]
    let bars = heights.enumerated().map { index, height in
        roundedBar(CGRect(x: 214 + CGFloat(index) * 78, y: 512 - height / 2, width: barWidth, height: height))
    }
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 40, color: color(0x6F7BFF, 0.7))
    fill(ctx, bars, with: [color(0x48E5FF), color(0x7D7BFF), color(0xB46BFF)], from: CGPoint(x: 214, y: 0), to: CGPoint(x: 494, y: 0))
    ctx.restoreGState()

    let lines: [(y: CGFloat, width: CGFloat, alpha: CGFloat)] = [(618, 290, 1), (512, 232, 0.82), (406, 170, 0.6)]
    for line in lines {
        ctx.addPath(roundedBar(CGRect(x: 548, y: line.y - 23, width: line.width, height: 46)))
        ctx.setFillColor(color(0xFFFFFF, line.alpha))
        ctx.fillPath()
    }
}

// MARK: - B: speech bubble with a waveform

func paintBubble(_ ctx: CGContext) {
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 30, color: color(0x000000, 0.35))
    ctx.addPath(tilePath())
    ctx.setFillColor(color(0xE8337E))
    ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(tilePath())
    ctx.clip()
    ctx.drawLinearGradient(
        gradient([color(0xFF9A4D), color(0xFF4F7B), color(0x8F45F0)], [0, 0.55, 1]),
        start: CGPoint(x: tile.minX, y: tile.maxY), end: CGPoint(x: tile.maxX, y: tile.minY), options: []
    )
    ctx.restoreGState()

    let bubble = CGMutablePath()
    bubble.addRoundedRect(in: CGRect(x: 226, y: 338, width: 572, height: 420), cornerWidth: 150, cornerHeight: 150)
    bubble.move(to: CGPoint(x: 318, y: 372))
    bubble.addQuadCurve(to: CGPoint(x: 262, y: 236), control: CGPoint(x: 316, y: 282))
    bubble.addQuadCurve(to: CGPoint(x: 452, y: 346), control: CGPoint(x: 372, y: 262))
    bubble.closeSubpath()
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 30, color: color(0x5A1040, 0.35))
    ctx.addPath(bubble)
    ctx.setFillColor(color(0xFFFFFF))
    ctx.fillPath()
    ctx.restoreGState()

    let heights: [CGFloat] = [90, 190, 270, 190, 90]
    let bars = heights.enumerated().map { index, height in
        roundedBar(CGRect(x: 330 + CGFloat(index) * 82, y: 548 - height / 2, width: 46, height: height))
    }
    fill(ctx, bars, with: [color(0xFF8A3D), color(0xF0407F), color(0x8F45F0)], from: CGPoint(x: 330, y: 0), to: CGPoint(x: 694, y: 0))
}

// MARK: - C: text cursor with sound waves

func paintCursor(_ ctx: CGContext) {
    drawTile(ctx, top: color(0x2BD6FF), bottom: color(0x3A4DFF))

    ctx.setFillColor(color(0xFFFFFF))
    ctx.addPath(roundedBar(CGRect(x: 489, y: 318, width: 46, height: 388)))
    ctx.addPath(roundedBar(CGRect(x: 432, y: 690, width: 160, height: 40)))
    ctx.addPath(roundedBar(CGRect(x: 432, y: 294, width: 160, height: 40)))
    ctx.fillPath()

    ctx.setLineCap(.round)
    ctx.setLineWidth(40)
    let center = CGPoint(x: 512, y: 512)
    for (radius, alpha) in [(CGFloat(170), CGFloat(0.95)), (CGFloat(262), CGFloat(0.55))] {
        ctx.setStrokeColor(color(0xFFFFFF, alpha))
        let spread = CGFloat.pi / 5
        ctx.addArc(center: center, radius: radius, startAngle: -spread, endAngle: spread, clockwise: false)
        ctx.strokePath()
        ctx.addArc(center: center, radius: radius, startAngle: .pi - spread, endAngle: .pi + spread, clockwise: false)
        ctx.strokePath()
    }
}

// MARK: - D: glowing orb crossed by a waveform

func paintOrb(_ ctx: CGContext) {
    drawTile(ctx, top: color(0x1A1A33), bottom: color(0x07070F))

    ctx.saveGState()
    ctx.addPath(tilePath())
    ctx.clip()
    let center = CGPoint(x: 512, y: 512)
    ctx.drawRadialGradient(
        gradient([color(0x7A5CFF, 0.55), color(0x7A5CFF, 0)]),
        startCenter: center, startRadius: 200, endCenter: center, endRadius: 420, options: []
    )
    ctx.addEllipse(in: CGRect(x: 512 - 262, y: 512 - 262, width: 524, height: 524))
    ctx.clip()
    ctx.drawRadialGradient(
        gradient([color(0xB9F6FF), color(0x5AA8FF), color(0x7A4DFF), color(0xD14BD8), color(0x3A126E)], [0, 0.25, 0.55, 0.8, 1]),
        startCenter: CGPoint(x: 430, y: 620), startRadius: 0, endCenter: center, endRadius: 300, options: [.drawsAfterEndLocation]
    )
    ctx.restoreGState()

    let wave = CGMutablePath()
    let steps = 120
    for step in 0...steps {
        let t = CGFloat(step) / CGFloat(steps)
        let x = 312 + t * 400
        let envelope = sin(t * .pi)
        let y = 512 + sin(t * .pi * 6) * 120 * envelope * envelope
        if step == 0 { wave.move(to: CGPoint(x: x, y: y)) } else { wave.addLine(to: CGPoint(x: x, y: y)) }
    }
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 24, color: color(0xFFFFFF, 0.8))
    ctx.addPath(wave)
    ctx.setStrokeColor(color(0xFFFFFF))
    ctx.setLineWidth(24)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.strokePath()
    ctx.restoreGState()
}

// MARK: - Text helper

/// Draws a single line of text centred on `center`, using the glyphs' ink bounds.
func drawText(_ ctx: CGContext, _ string: String, font: CTFont, color fillColor: CGColor, center: CGPoint) {
    let attributes: [NSAttributedString.Key: Any] = [
        NSAttributedString.Key(kCTFontAttributeName as String): font,
        NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
    ]
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: attributes))
    let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
    ctx.saveGState()
    ctx.textMatrix = .identity
    ctx.setFillColor(fillColor)
    ctx.textPosition = CGPoint(x: center.x - bounds.midX, y: center.y - bounds.midY)
    CTLineDraw(line, ctx)
    ctx.restoreGState()
}

func bars(heights: [CGFloat], width: CGFloat, step: CGFloat, center: CGPoint) -> [CGPath] {
    let total = step * CGFloat(heights.count - 1) + width
    return heights.enumerated().map { index, height in
        roundedBar(CGRect(x: center.x - total / 2 + CGFloat(index) * step, y: center.y - height / 2, width: width, height: height))
    }
}

// MARK: - E: the character 声 as a seal

func paintHanzi(_ ctx: CGContext) {
    drawTile(ctx, top: color(0xF5553F), bottom: color(0xB8182B))

    let inner = tile.insetBy(dx: 64, dy: 64)
    ctx.addPath(CGPath(roundedRect: inner, cornerWidth: 130, cornerHeight: 130, transform: nil))
    ctx.setStrokeColor(color(0xFFFFFF, 0.75))
    ctx.setLineWidth(12)
    ctx.strokePath()

    let font = (NSFont(name: "PingFangSC-Semibold", size: 430) ?? NSFont.systemFont(ofSize: 430, weight: .bold)) as CTFont
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -6), blur: 16, color: color(0x6A0010, 0.35))
    drawText(ctx, "声", font: font, color: color(0xFFFFFF), center: CGPoint(x: 512, y: 560))
    ctx.restoreGState()

    for path in bars(heights: [26, 50, 78, 50, 26, 50, 78, 50, 26], width: 16, step: 30, center: CGPoint(x: 512, y: 262)) {
        ctx.addPath(path)
    }
    ctx.setFillColor(color(0xFFFFFF, 0.85))
    ctx.fillPath()
}

// MARK: - F: a keycap printed with a waveform

func paintKeycap(_ ctx: CGContext) {
    drawTile(ctx, top: color(0x7470F5), bottom: color(0x3A32C4))

    let skirt = CGRect(x: 247, y: 236, width: 530, height: 530)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -26), blur: 44, color: color(0x10083A, 0.55))
    ctx.addPath(CGPath(roundedRect: skirt, cornerWidth: 110, cornerHeight: 110, transform: nil))
    ctx.setFillColor(color(0xB4B8CC))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(CGPath(roundedRect: skirt, cornerWidth: 110, cornerHeight: 110, transform: nil))
    ctx.clip()
    ctx.drawLinearGradient(gradient([color(0xDADCE8), color(0x9FA3B8)]), start: CGPoint(x: 512, y: skirt.maxY), end: CGPoint(x: 512, y: skirt.minY), options: [])
    ctx.restoreGState()

    let face = CGRect(x: 290, y: 312, width: 444, height: 432)
    let facePath = CGPath(roundedRect: face, cornerWidth: 84, cornerHeight: 84, transform: nil)
    ctx.saveGState()
    ctx.addPath(facePath)
    ctx.clip()
    ctx.drawLinearGradient(gradient([color(0xFFFFFF), color(0xECEEF5)]), start: CGPoint(x: 512, y: face.maxY), end: CGPoint(x: 512, y: face.minY), options: [])
    ctx.restoreGState()

    drawText(ctx, "⌥", font: NSFont.systemFont(ofSize: 74, weight: .semibold) as CTFont, color: color(0x9095AB), center: CGPoint(x: 362, y: 676))
    fill(ctx, bars(heights: [70, 150, 230, 150, 70], width: 34, step: 60, center: CGPoint(x: 512, y: 500)),
         with: [color(0x4F7BFF), color(0x8A5CFF), color(0xF0509B)], from: CGPoint(x: 392, y: 0), to: CGPoint(x: 632, y: 0))
}

// MARK: - G: frosted glass over colour blobs

func paintGlass(_ ctx: CGContext) {
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 30, color: color(0x000000, 0.3))
    ctx.addPath(tilePath())
    ctx.setFillColor(color(0x6A5CFF))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(tilePath())
    ctx.clip()
    let blobs: [(CGPoint, CGFloat, UInt32)] = [
        (CGPoint(x: 280, y: 780), 440, 0x34E0FF),
        (CGPoint(x: 800, y: 760), 420, 0xFF5FA8),
        (CGPoint(x: 360, y: 250), 470, 0x3E64FF),
        (CGPoint(x: 820, y: 300), 380, 0xB45CFF),
    ]
    for (center, radius, hex) in blobs {
        ctx.drawRadialGradient(gradient([color(hex), color(hex, 0)]), startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [])
    }
    ctx.setFillColor(color(0xFFFFFF, 0.12))
    ctx.fill(tile)
    ctx.drawLinearGradient(gradient([color(0xFFFFFF, 0.38), color(0xFFFFFF, 0)]), start: CGPoint(x: 512, y: tile.maxY), end: CGPoint(x: 512, y: 560), options: [])
    ctx.restoreGState()

    ctx.addPath(CGPath(roundedRect: tile.insetBy(dx: 4, dy: 4), cornerWidth: 182, cornerHeight: 182, transform: nil))
    ctx.setStrokeColor(color(0xFFFFFF, 0.45))
    ctx.setLineWidth(6)
    ctx.strokePath()

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 26, color: color(0x1A1060, 0.35))
    for path in bars(heights: [130, 250, 370, 470, 370, 250, 130], width: 50, step: 82, center: CGPoint(x: 512, y: 512)) {
        ctx.addPath(path)
    }
    ctx.setFillColor(color(0xFFFFFF))
    ctx.fillPath()
    ctx.restoreGState()
}

// MARK: - H: a waveform that ends in a text caret

func paintCaret(_ ctx: CGContext) {
    drawTile(ctx, top: color(0x2C2C31), bottom: color(0x09090B))

    fill(ctx, bars(heights: [110, 220, 340, 250, 150], width: 46, step: 80, center: CGPoint(x: 445, y: 512)),
         with: [color(0xFFFFFF), color(0xA9AEBD)], from: CGPoint(x: 0, y: 700), to: CGPoint(x: 0, y: 320))

    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 46, color: color(0x0A84FF, 0.95))
    ctx.addPath(roundedBar(CGRect(x: 690, y: 262, width: 42, height: 500)))
    ctx.setFillColor(color(0x0A84FF))
    ctx.fillPath()
    ctx.restoreGState()
}

// MARK: - I: quotation marks around a waveform

func paintQuote(_ ctx: CGContext) {
    drawTile(ctx, top: color(0xFFC46B), bottom: color(0xFF5F5F))

    let font = (NSFont(name: "Georgia-Bold", size: 400) ?? NSFont.boldSystemFont(ofSize: 400)) as CTFont
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 20, color: color(0x8A2010, 0.3))
    drawText(ctx, "\u{201C}", font: font, color: color(0xFFFFFF), center: CGPoint(x: 268, y: 650))
    drawText(ctx, "\u{201D}", font: font, color: color(0xFFFFFF), center: CGPoint(x: 756, y: 374))
    for path in bars(heights: [150, 280, 150], width: 42, step: 76, center: CGPoint(x: 512, y: 512)) {
        ctx.addPath(path)
    }
    ctx.setFillColor(color(0xFFFFFF, 0.95))
    ctx.fillPath()
    ctx.restoreGState()
}

// MARK: - J: short bars laid out as a V

func paintMonogram(_ ctx: CGContext) {
    drawTile(ctx, top: color(0x21D4A6), bottom: color(0x1B4FD6))

    let step: CGFloat = 64, width: CGFloat = 44, height: CGFloat = 170
    let count = 9
    let startX = 512 - (step * CGFloat(count - 1) + width) / 2
    let paths = (0..<count).map { index -> CGPath in
        let distance = CGFloat(abs(index - count / 2))
        let centerY = 330 + distance * 92
        return roundedBar(CGRect(x: startX + CGFloat(index) * step, y: centerY - height / 2, width: width, height: height))
    }
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 22, color: color(0x0B2A6E, 0.4))
    fill(ctx, paths, with: [color(0xFFFFFF), color(0xD6F5FF)], from: CGPoint(x: 0, y: 760), to: CGPoint(x: 0, y: 240))
    ctx.restoreGState()
}

// MARK: - Output

func render(_ paint: Painter, pixels: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!
    let context = NSGraphicsContext(bitmapImageRep: rep)!
    let ctx = context.cgContext
    ctx.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
    paint(ctx)
    context.flushGraphics()
    return rep
}

func writePNG(_ rep: NSBitmapImageRep, to url: URL) throws {
    try rep.representation(using: .png, properties: [:])!.write(to: url)
}

func writeIconset(_ paint: Painter, to directory: URL) throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let sizes: [(String, Int)] = [
        ("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64),
        ("128x128", 128), ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512),
        ("512x512", 512), ("512x512@2x", 1024),
    ]
    for (name, pixels) in sizes {
        try writePNG(render(paint, pixels: pixels), to: directory.appendingPathComponent("icon_\(name).png"))
    }
}

func writeSheet(to url: URL, ids: [String]) throws {
    let chosen = ids.isEmpty ? designs : designs.filter { ids.contains($0.id) }
    let columns = min(chosen.count, chosen.count > 4 ? 3 : 4)
    let rows = (chosen.count + columns - 1) / columns
    let cell = 300, small = 64, gap = 40, labelHeight = 40
    let rowHeight = cell + labelHeight + small + 24
    let width = columns * cell + (columns + 1) * gap
    let height = rows * rowHeight + (rows + 1) * gap
    let sheet = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: sheet)
    NSColor(white: 0.95, alpha: 1).setFill()
    NSRect(x: 0, y: 0, width: width, height: height).fill()

    let label: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 22, weight: .semibold),
        .foregroundColor: NSColor(white: 0.15, alpha: 1),
    ]
    for (index, design) in chosen.enumerated() {
        let x = gap + (index % columns) * (cell + gap)
        let top = height - gap - (index / columns) * (rowHeight + gap)
        let big = NSImage(size: NSSize(width: cell, height: cell))
        big.addRepresentation(render(design.paint, pixels: cell * 2))
        big.draw(in: NSRect(x: x, y: top - cell, width: cell, height: cell))

        let title = NSAttributedString(string: design.name, attributes: label)
        title.draw(at: NSPoint(x: CGFloat(x) + (CGFloat(cell) - title.size().width) / 2, y: CGFloat(top - cell - labelHeight + 4)))

        // Small size, as it appears in Finder lists and the menu bar.
        let tiny = NSImage(size: NSSize(width: small, height: small))
        tiny.addRepresentation(render(design.paint, pixels: small * 2))
        tiny.draw(in: NSRect(x: x + (cell - small) / 2, y: top - rowHeight, width: small, height: small))
    }
    NSGraphicsContext.restoreGraphicsState()
    try writePNG(sheet, to: url)
}

let args = CommandLine.arguments
guard args.count >= 3 else {
    print("usage: make-icon <\(designs.map(\.id).joined(separator: "|"))> <out.iconset> | --sheet <out.png> [design ...]")
    exit(1)
}
if args[1] == "--sheet" {
    try writeSheet(to: URL(fileURLWithPath: args[2]), ids: Array(args.dropFirst(3)))
} else if let design = designs.first(where: { $0.id == args[1] }) {
    try writeIconset(design.paint, to: URL(fileURLWithPath: args[2]))
} else {
    print("unknown design \(args[1])")
    exit(1)
}
