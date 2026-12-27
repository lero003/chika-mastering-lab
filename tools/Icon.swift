import AppKit

let output = URL(filePath:CommandLine.arguments[1])
try FileManager.default.createDirectory(at:output, withIntermediateDirectories:true)

func color(_ hex:Int, _ alpha:CGFloat = 1) -> NSColor {
    NSColor(
        srgbRed:CGFloat((hex >> 16) & 255) / 255,
        green:CGFloat((hex >> 8) & 255) / 255,
        blue:CGFloat(hex & 255) / 255,
        alpha:alpha
    )
}

func strokeGradient(_ path:NSBezierPath, lineWidth:CGFloat, colors:[NSColor], from:CGPoint, to:CGPoint, blur:CGFloat) {
    let context = NSGraphicsContext.current!.cgContext
    let outline = path.cgPath.copy(
        strokingWithWidth:lineWidth,
        lineCap:.round,
        lineJoin:.round,
        miterLimit:10
    )
    context.saveGState()
    context.setShadow(
        offset:CGSize(width:0, height:-blur * 0.5),
        blur:blur,
        color:color(0x42E8B0, 0.22).cgColor
    )
    context.addPath(outline)
    context.setFillColor(color(0x5FEDBA).cgColor)
    context.fillPath()
    context.restoreGState()

    context.saveGState()
    context.addPath(outline)
    context.clip()
    let gradient = CGGradient(
        colorsSpace:CGColorSpaceCreateDeviceRGB(),
        colors:colors.map(\.cgColor) as CFArray,
        locations:[0, 0.55, 1]
    )!
    context.drawLinearGradient(gradient, start:from, end:to, options:[])
    context.restoreGState()
}

func fillGradient(_ path:NSBezierPath, colors:[NSColor], locations:[CGFloat], from:CGPoint, to:CGPoint) {
    let context = NSGraphicsContext.current!.cgContext
    context.saveGState()
    path.addClip()
    let gradient = CGGradient(
        colorsSpace:CGColorSpaceCreateDeviceRGB(),
        colors:colors.map(\.cgColor) as CFArray,
        locations:locations
    )!
    context.drawLinearGradient(gradient, start:from, end:to, options:[])
    context.restoreGState()
}

func drawCompact16() {
    let context = NSGraphicsContext.current!.cgContext
    context.saveGState()

    let tile = NSBezierPath(roundedRect:NSRect(x:1.15, y:1.15, width:13.7, height:13.7), xRadius:3.4, yRadius:3.4)
    color(0x0B1624).setFill()
    tile.fill()
    fillGradient(
        tile,
        colors:[color(0x1B3048), color(0x102138), color(0x09131F)],
        locations:[0, 0.46, 1],
        from:CGPoint(x:3, y:15),
        to:CGPoint(x:13, y:1)
    )
    tile.lineWidth = 0.22
    color(0x3A536B, 0.8).setStroke()
    tile.stroke()

    // Dedicated 16 px artwork: a wider opening, a slightly heavier C and
    // pixel-fitted waveform columns preserve the silhouette at Finder sizes.
    let cPath = NSBezierPath()
    cPath.appendArc(
        withCenter:CGPoint(x:5.85, y:8),
        radius:3.55,
        startAngle:-57,
        endAngle:57,
        clockwise:true
    )
    cPath.lineWidth = 1.95
    cPath.lineCapStyle = .round
    cPath.lineJoinStyle = .round
    strokeGradient(
        cPath,
        lineWidth:1.95,
        colors:[color(0x96F7D3), color(0x64EDBB), color(0x4BDBA9)],
        from:CGPoint(x:3, y:12),
        to:CGPoint(x:8, y:3),
        blur:0.45
    )

    let centers:[CGFloat] = [9.28, 10.15, 11.02, 11.89, 12.76]
    let heights:[CGFloat] = [1.8, 3.6, 6.2, 3.6, 1.8]
    let bars = NSBezierPath()
    for (index, height) in heights.enumerated() {
        bars.appendRoundedRect(
            NSRect(x:centers[index] - 0.29, y:8 - height / 2, width:0.58, height:height),
            xRadius:0.29,
            yRadius:0.29
        )
    }
    fillGradient(
        bars,
        colors:[color(0x8EF6D1), color(0x61ECB8), color(0x4BDCA9)],
        locations:[0, 0.52, 1],
        from:CGPoint(x:9, y:12),
        to:CGPoint(x:13, y:5)
    )
    context.restoreGState()
}

func drawIcon(size:Int, scale:Int) throws {
    let pixels = size * scale
    let rep = NSBitmapImageRep(
        bitmapDataPlanes:nil,
        pixelsWide:pixels,
        pixelsHigh:pixels,
        bitsPerSample:8,
        samplesPerPixel:4,
        hasAlpha:true,
        isPlanar:false,
        colorSpaceName:.deviceRGB,
        bytesPerRow:0,
        bitsPerPixel:0
    )!
    let context = NSGraphicsContext(bitmapImageRep:rep)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.cgContext.clear(CGRect(x:0, y:0, width:pixels, height:pixels))
    context.cgContext.interpolationQuality = .high
    context.cgContext.setShouldAntialias(true)
    if size == 16 && scale == 1 {
        drawCompact16()
        context.flushGraphics()
        try rep.representation(using:.png, properties:[:])!.write(to:output.appending(path:"icon_16x16.png"))
        NSGraphicsContext.restoreGraphicsState()
        return
    }
    context.cgContext.scaleBy(x:CGFloat(pixels) / 1024, y:CGFloat(pixels) / 1024)

    let small = size <= 32
    let pixelScale = CGFloat(pixels) / 1024
    let tileRect = NSRect(x:84, y:84, width:856, height:856)
    let tile = NSBezierPath(roundedRect:tileRect, xRadius:196, yRadius:196)

    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowBlurRadius = 20 * pixelScale
    shadow.shadowOffset = NSSize(width:0, height:-8 * pixelScale)
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.34)
    shadow.set()
    color(0x0B1624).setFill()
    tile.fill()
    NSGraphicsContext.restoreGraphicsState()

    fillGradient(
        tile,
        colors:[color(0x1B3048), color(0x102138), color(0x09131F)],
        locations:[0, 0.46, 1],
        from:CGPoint(x:250, y:910),
        to:CGPoint(x:790, y:135)
    )
    tile.lineWidth = 6
    color(0x314A63, 0.72).setStroke()
    tile.stroke()
    let innerHighlight = NSBezierPath(roundedRect:tileRect.insetBy(dx:11, dy:11), xRadius:186, yRadius:186)
    innerHighlight.lineWidth = 6
    NSColor.white.withAlphaComponent(0.075).setStroke()
    innerHighlight.stroke()

    // Deep navy tile with a rounded mint C. The arc opens to the right,
    // leaving a deliberate gap before the five-bar waveform.
    let cCenter = CGPoint(x:small ? 425 : 462, y:512)
    let cRadius:CGFloat = small ? 208 : 230
    let cStroke:CGFloat = small ? 156 : 120
    let cPath = NSBezierPath()
    cPath.appendArc(
        withCenter:cCenter,
        radius:cRadius,
        startAngle:small ? -60 : -56,
        endAngle:small ? 60 : 56,
        clockwise:true
    )
    cPath.lineWidth = cStroke
    cPath.lineCapStyle = .round
    cPath.lineJoinStyle = .round
    strokeGradient(
        cPath,
        lineWidth:cStroke,
        colors:[color(0x98F8D5), color(0x64EDBB), color(0x4BDBA9)],
        from:CGPoint(x:315, y:825),
        to:CGPoint(x:610, y:245),
        blur:max(0.45, 16 * pixelScale)
    )

    let barCenters:[CGFloat] = small ? [530, 608, 686, 764, 842] : [566, 624, 682, 740, 798]
    let barWidth:CGFloat = small ? 58 : 46
    let barHeights:[CGFloat] = small ? [108, 196, 284, 196, 108] : [116, 208, 310, 208, 116]
    let bars = NSBezierPath()
    for (index, height) in barHeights.enumerated() {
        bars.appendRoundedRect(
            NSRect(
                x:barCenters[index] - barWidth / 2,
                y:512 - height / 2,
                width:barWidth,
                height:height
            ),
            xRadius:barWidth / 2,
            yRadius:barWidth / 2
        )
    }
    fillGradient(
        bars,
        colors:[color(0x8EF6D1), color(0x61ECB8), color(0x4BDCA9)],
        locations:[0, 0.52, 1],
        from:CGPoint(x:530, y:700),
        to:CGPoint(x:820, y:330)
    )

    context.flushGraphics()
    let filename = "icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"
    try rep.representation(using:.png, properties:[:])!.write(to:output.appending(path:filename))
    NSGraphicsContext.restoreGraphicsState()
}

for size in [16, 32, 128, 256, 512] {
    for scale in 1...2 {
        try drawIcon(size:size, scale:scale)
    }
}
