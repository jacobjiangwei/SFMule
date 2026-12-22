#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

let outDir = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".", isDirectory: true)
let width: CGFloat = 660
let height: CGFloat = 400

func color(_ hex: UInt32, alpha: CGFloat = 1.0) -> NSColor {
    NSColor(
        srgbRed: CGFloat((hex >> 16) & 0xFF) / 255.0,
        green: CGFloat((hex >> 8) & 0xFF) / 255.0,
        blue: CGFloat(hex & 0xFF) / 255.0,
        alpha: alpha
    )
}

func drawCanvas() {
    let bounds = NSRect(x: 0, y: 0, width: width, height: height)

    // 1. Warm studio paper gradient
    let bgGradient = NSGradient(colors: [color(0xF7F2E8), color(0xEAE1D0)])!
    bgGradient.draw(in: bounds, angle: 90)

    // 2. Soft centered studio spotlight
    if let ctx = NSGraphicsContext.current?.cgContext,
       let glow = CGGradient(
           colorsSpace: CGColorSpaceCreateDeviceRGB(),
           colors: [
               color(0xFFFDF8, alpha: 0.72).cgColor,
               color(0xF7F2E8, alpha: 0.0).cgColor,
           ] as CFArray,
           locations: [0.0, 1.0]
       ) {
        ctx.drawRadialGradient(
            glow,
            startCenter: CGPoint(x: width * 0.5, y: height * 0.48),
            startRadius: 10,
            endCenter: CGPoint(x: width * 0.5, y: height * 0.48),
            endRadius: 340,
            options: [.drawsAfterEndLocation]
        )
    }

    // 3. Subtle architectural dot grid (faded toward edges)
    let spacing: CGFloat = 22
    let cols = Int(width / spacing)
    let rows = Int(height / spacing)
    for row in 1..<rows {
        for col in 1..<cols {
            let px = CGFloat(col) * spacing
            let py = CGFloat(row) * spacing
            let dx = (px - width * 0.5) / (width * 0.5)
            let dy = (py - height * 0.5) / (height * 0.5)
            let dist = sqrt(dx * dx + dy * dy)
            let alpha = max(0, (1.0 - dist * 0.92)) * 0.16
            if alpha > 0.01 {
                color(0x8E7F6B, alpha: alpha).setFill()
                NSBezierPath(ovalIn: NSRect(x: px - 0.85, y: py - 0.85, width: 1.7, height: 1.7)).fill()
            }
        }
    }

    // 4. Top subtle accent hairline
    color(0xDD8B62, alpha: 0.55).setFill()
    NSBezierPath(rect: NSRect(x: 0, y: 0, width: width, height: 3)).fill()

    // 5. Editorial brand wordmark: "SFMule." + subtitle
    let titleFont = NSFont.systemFont(ofSize: 22, weight: .bold)
    let titleStr = NSMutableAttributedString(
        string: "SFMule",
        attributes: [
            .font: titleFont,
            .foregroundColor: color(0x25293E),
            .kern: -0.6,
        ]
    )
    titleStr.append(NSAttributedString(
        string: ".",
        attributes: [
            .font: titleFont,
            .foregroundColor: color(0xDD8B62),
        ]
    ))
    let titleSize = titleStr.size()
    titleStr.draw(at: NSPoint(x: (width - titleSize.width) * 0.5, y: 30))

    let subFont = NSFont.systemFont(ofSize: 12.5, weight: .regular)
    let subStr = NSAttributedString(
        string: "Good work, carried together.",
        attributes: [
            .font: subFont,
            .foregroundColor: color(0x746D63),
            .kern: 0.1,
        ]
    )
    let subSize = subStr.size()
    subStr.draw(at: NSPoint(x: (width - subSize.width) * 0.5, y: 60))

    // 6. Left source card (for SFMule.app at center x=180, y=196)
    let cardWidth: CGFloat = 178
    let cardHeight: CGFloat = 198
    let cardY: CGFloat = 108
    let cardRadius: CGFloat = 26

    let leftRect = NSRect(x: 180 - cardWidth * 0.5, y: cardY, width: cardWidth, height: cardHeight)
    let leftPath = NSBezierPath(roundedRect: leftRect, xRadius: cardRadius, yRadius: cardRadius)

    NSGraphicsContext.saveGraphicsState()
    let cardShadow = NSShadow()
    cardShadow.shadowColor = color(0x25293E, alpha: 0.08)
    cardShadow.shadowBlurRadius = 18
    cardShadow.shadowOffset = NSSize(width: 0, height: -6) // flipped context: negative draws downward
    cardShadow.set()
    color(0xFCF8F0, alpha: 0.96).setFill()
    leftPath.fill()
    NSGraphicsContext.restoreGraphicsState()

    color(0xDFD6C7, alpha: 0.95).setStroke()
    leftPath.lineWidth = 1.15
    leftPath.stroke()

    // 7. Right drop-target card (for Applications at center x=480, y=196)
    let rightRect = NSRect(x: 480 - cardWidth * 0.5, y: cardY, width: cardWidth, height: cardHeight)
    let rightPath = NSBezierPath(roundedRect: rightRect, xRadius: cardRadius, yRadius: cardRadius)

    color(0xECE3D3, alpha: 0.65).setFill()
    rightPath.fill()

    color(0xC2AC92, alpha: 0.95).setStroke()
    rightPath.lineWidth = 1.65
    rightPath.lineCapStyle = .round
    let dash: [CGFloat] = [6, 5.5]
    rightPath.setLineDash(dash, count: dash.count, phase: 0)
    rightPath.stroke()

    // 8. Center drag indicator (centered at x=330, y=196)
    let arrowCenter = NSPoint(x: 330, y: 196)

    // Subtle trailing motion dots on the left of the badge
    let dotOffsets: [(CGFloat, CGFloat, CGFloat)] = [(-44, 2.2, 0.35), (-34, 2.7, 0.62)]
    for (dx, r, a) in dotOffsets {
        color(0xB87353, alpha: a).setFill()
        NSBezierPath(ovalIn: NSRect(x: arrowCenter.x + dx - r, y: arrowCenter.y - r, width: r * 2, height: r * 2)).fill()
    }

    // Elevated terracotta circular arrow medallion
    let badgeR: CGFloat = 24
    let badgeRect = NSRect(x: arrowCenter.x - badgeR, y: arrowCenter.y - badgeR, width: badgeR * 2, height: badgeR * 2)
    let badgePath = NSBezierPath(ovalIn: badgeRect)

    NSGraphicsContext.saveGraphicsState()
    let badgeShadow = NSShadow()
    badgeShadow.shadowColor = color(0xA65838, alpha: 0.30)
    badgeShadow.shadowBlurRadius = 14
    badgeShadow.shadowOffset = NSSize(width: 0, height: -5)
    badgeShadow.set()
    color(0xD9825A).setFill()
    badgePath.fill()
    NSGraphicsContext.restoreGraphicsState()

    // Subtle inner top-to-bottom sheen gradient on badge
    NSGraphicsContext.saveGraphicsState()
    badgePath.addClip()
    NSGradient(colors: [color(0xE3926B), color(0xC66B44)])!.draw(in: badgeRect, angle: 90)
    NSGraphicsContext.restoreGraphicsState()

    // Crisp white rightward arrow inside medallion
    let arrowPath = NSBezierPath()
    arrowPath.lineWidth = 2.6
    arrowPath.lineCapStyle = .round
    arrowPath.lineJoinStyle = .round
    arrowPath.move(to: NSPoint(x: arrowCenter.x - 9, y: arrowCenter.y))
    arrowPath.line(to: NSPoint(x: arrowCenter.x + 8.5, y: arrowCenter.y))
    arrowPath.move(to: NSPoint(x: arrowCenter.x + 2, y: arrowCenter.y - 6.5))
    arrowPath.line(to: NSPoint(x: arrowCenter.x + 9, y: arrowCenter.y))
    arrowPath.line(to: NSPoint(x: arrowCenter.x + 2, y: arrowCenter.y + 6.5))
    NSColor.white.setStroke()
    arrowPath.stroke()

    // Subtle leading chevron hint on the right of the badge
    let hintPath = NSBezierPath()
    hintPath.lineWidth = 1.9
    hintPath.lineCapStyle = .round
    hintPath.lineJoinStyle = .round
    hintPath.move(to: NSPoint(x: arrowCenter.x + 34, y: arrowCenter.y - 4.5))
    hintPath.line(to: NSPoint(x: arrowCenter.x + 39, y: arrowCenter.y))
    hintPath.line(to: NSPoint(x: arrowCenter.x + 34, y: arrowCenter.y + 4.5))
    color(0xB87353, alpha: 0.55).setStroke()
    hintPath.stroke()

    // 9. Bottom minimal install hint pill
    let hintFont = NSFont.systemFont(ofSize: 12.5, weight: .medium)
    let hintStr = NSAttributedString(
        string: "Drag SFMule into Applications",
        attributes: [
            .font: hintFont,
            .foregroundColor: color(0x5A544B),
            .kern: 0.15,
        ]
    )
    let hintSize = hintStr.size()
    let pillW = hintSize.width + 32
    let pillH: CGFloat = 28
    let pillRect = NSRect(x: (width - pillW) * 0.5, y: 342, width: pillW, height: pillH)
    let pillPath = NSBezierPath(roundedRect: pillRect, xRadius: pillH * 0.5, yRadius: pillH * 0.5)
    color(0xFAF6EE, alpha: 0.85).setFill()
    pillPath.fill()
    color(0xDED5C6, alpha: 0.9).setStroke()
    pillPath.lineWidth = 1.0
    pillPath.stroke()
    hintStr.draw(at: NSPoint(x: (width - hintSize.width) * 0.5, y: pillRect.minY + (pillH - hintSize.height) * 0.5 - 0.5))
}

func render(scale: Int, filename: String) throws {
    let pixelW = Int(width) * scale
    let pixelH = Int(height) * scale
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixelW,
        pixelsHigh: pixelH,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else {
        throw CocoaError(.fileWriteUnknown)
    }
    rep.size = NSSize(width: width, height: height)

    guard let rawCtx = NSGraphicsContext(bitmapImageRep: rep) else {
        throw CocoaError(.fileWriteUnknown)
    }
    let cgCtx = rawCtx.cgContext
    cgCtx.translateBy(x: 0, y: height)
    cgCtx.scaleBy(x: 1, y: -1)

    let flippedCtx = NSGraphicsContext(cgContext: cgCtx, flipped: true)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = flippedCtx
    drawCanvas()
    NSGraphicsContext.restoreGraphicsState()

    guard let png = rep.representation(using: .png, properties: [:]) else {
        throw CocoaError(.fileWriteUnknown)
    }
    try png.write(to: outDir.appendingPathComponent(filename))
}

try render(scale: 1, filename: "background.png")
try render(scale: 2, filename: "background@2x.png")
