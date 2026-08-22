#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

let dim = 1024
let colorSpace = CGColorSpaceCreateDeviceRGB()
guard let ctx = CGContext(
    data: nil,
    width: dim,
    height: dim,
    bitsPerComponent: 8,
    bytesPerRow: dim * 4,
    space: colorSpace,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
) else {
    fputs("error: could not create bitmap context\n", stderr)
    exit(1)
}

ctx.setAllowsAntialiasing(true)
ctx.setShouldAntialias(true)

let bgTop = CGColor(srgbRed: 0.05, green: 0.055, blue: 0.07, alpha: 1)
let bgBot = CGColor(srgbRed: 0.09, green: 0.13, blue: 0.18, alpha: 1)
let colors = [bgTop, bgBot] as CFArray
let locs: [CGFloat] = [0, 1]
if let gradient = CGGradient(colorsSpace: colorSpace, colors: colors, locations: locs) {
    ctx.drawLinearGradient(
        gradient,
        start: CGPoint(x: 0, y: CGFloat(dim)),
        end: CGPoint(x: 0, y: 0),
        options: []
    )
}

let silver = CGColor(srgbRed: 0.86, green: 0.88, blue: 0.90, alpha: 1)
let playFill = CGColor(srgbRed: 0.93, green: 0.92, blue: 0.89, alpha: 1)

let tvW: CGFloat = 430
let tvH: CGFloat = 278
let tvX = (CGFloat(dim) - tvW) / 2
let tvY: CGFloat = 392
let radius: CGFloat = 34
let stroke: CGFloat = 22

let tv = CGRect(x: tvX, y: tvY, width: tvW, height: tvH)
let tvPath = CGPath(roundedRect: tv, cornerWidth: radius, cornerHeight: radius, transform: nil)
ctx.setStrokeColor(silver)
ctx.setLineWidth(stroke)
ctx.setLineJoin(.round)
ctx.setLineCap(.round)
ctx.addPath(tvPath)
ctx.strokePath()

// Neck
ctx.setFillColor(silver)
let neckW: CGFloat = 22
let neckH: CGFloat = 36
ctx.fill(CGRect(x: CGFloat(dim) / 2 - neckW / 2, y: tvY - neckH, width: neckW, height: neckH + 4))

// Base
let baseW: CGFloat = 168
let baseH: CGFloat = 18
let baseRect = CGRect(x: CGFloat(dim) / 2 - baseW / 2, y: tvY - neckH - 8, width: baseW, height: baseH)
ctx.addPath(CGPath(roundedRect: baseRect, cornerWidth: 9, cornerHeight: 9, transform: nil))
ctx.fillPath()

// Play triangle, optically centered
let playW: CGFloat = 92
let playH: CGFloat = 108
let cx = CGFloat(dim) / 2 + 8
let cy = tvY + tvH / 2
ctx.setFillColor(playFill)
ctx.beginPath()
ctx.move(to: CGPoint(x: cx - playW * 0.42, y: cy - playH / 2))
ctx.addLine(to: CGPoint(x: cx - playW * 0.42, y: cy + playH / 2))
ctx.addLine(to: CGPoint(x: cx + playW * 0.58, y: cy))
ctx.closePath()
ctx.fillPath()

guard let cgImage = ctx.makeImage() else {
    fputs("error: could not export image\n", stderr)
    exit(1)
}

let bitmap = NSBitmapImageRep(cgImage: cgImage)
guard let png = bitmap.representation(using: .png, properties: [:]) else {
    fputs("error: could not encode PNG\n", stderr)
    exit(1)
}

let out = CommandLine.arguments.dropFirst().first ?? "icon-1024.png"
try png.write(to: URL(fileURLWithPath: out))
print("Wrote \(out)")
