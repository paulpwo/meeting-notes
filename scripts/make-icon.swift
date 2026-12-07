// make-icon.swift
//
// Draws the app icon (Packaging/AppIcon-1024.png): a deep ink squircle with warm and violet glows,
// a white speech bubble and a waveform in the app's coral-to-violet accent. Regenerate with
//   swiftc -O -o /tmp/make-icon scripts/make-icon.swift && /tmp/make-icon Packaging/AppIcon-1024.png
// then build Packaging/AppIcon.icns with sips + iconutil (sizes 16-512, @1x and @2x).

import AppKit
import CoreGraphics
let size: CGFloat = 1024
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: Int(size), height: Int(size), bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
func c(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(colorSpace: cs, components: [r/255, g/255, b/255, a])! }
// Apple icon grid: 824 pt body centered, continuous corners.
let body = CGRect(x: 100, y: 100, width: 824, height: 824)
let squircle = CGPath(roundedRect: body, cornerWidth: 186, cornerHeight: 186, transform: nil)
// drop shadow
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 36, color: c(0,0,0,0.45))
ctx.addPath(squircle); ctx.setFillColor(c(14,12,22)); ctx.fillPath()
ctx.restoreGState()
// background: deep ink with a violet lift
ctx.saveGState(); ctx.addPath(squircle); ctx.clip()
let bg = CGGradient(colorsSpace: cs, colors: [c(38,26,64), c(16,13,26), c(9,9,14)] as CFArray, locations: [0, 0.55, 1])!
ctx.drawLinearGradient(bg, start: CGPoint(x: 200, y: 924), end: CGPoint(x: 824, y: 100), options: [])
// warm glow top-right
let glow = CGGradient(colorsSpace: cs, colors: [c(250,115,92,0.55), c(250,115,92,0)] as CFArray, locations: [0,1])!
ctx.drawRadialGradient(glow, startCenter: CGPoint(x: 760, y: 820), startRadius: 0, endCenter: CGPoint(x: 760, y: 820), endRadius: 430, options: [])
let glow2 = CGGradient(colorsSpace: cs, colors: [c(158,97,242,0.45), c(158,97,242,0)] as CFArray, locations: [0,1])!
ctx.drawRadialGradient(glow2, startCenter: CGPoint(x: 230, y: 230), startRadius: 0, endCenter: CGPoint(x: 230, y: 230), endRadius: 420, options: [])
// speech bubble
let br = CGRect(x: 232, y: 310, width: 560, height: 410)
let rr = CGPath(roundedRect: br, cornerWidth: 125, cornerHeight: 125, transform: nil)
let tail = CGMutablePath()
tail.move(to: CGPoint(x: 318, y: 360)); tail.addQuadCurve(to: CGPoint(x: 268, y: 236), control: CGPoint(x: 318, y: 280))
tail.addQuadCurve(to: CGPoint(x: 430, y: 330), control: CGPoint(x: 360, y: 250)); tail.closeSubpath()
let bubble = rr.union(tail)
ctx.addPath(bubble); ctx.setFillColor(c(255,255,255,0.10)); ctx.fillPath()
ctx.addPath(bubble); ctx.setStrokeColor(c(255,255,255,0.85)); ctx.setLineWidth(18); ctx.setLineJoin(.round); ctx.strokePath()
// waveform bars with the accent gradient
let heights: [CGFloat] = [70, 150, 240, 170, 290, 200, 120, 210, 90]
let barW: CGFloat = 30, gap: CGFloat = 20
let total = CGFloat(heights.count) * barW + CGFloat(heights.count - 1) * gap
var x = br.midX - total / 2
let bars = CGMutablePath()
for h in heights { bars.addRoundedRect(in: CGRect(x: x, y: br.midY - h/2, width: barW, height: h), cornerWidth: barW/2, cornerHeight: barW/2); x += barW + gap }
ctx.saveGState(); ctx.addPath(bars); ctx.clip()
let accent = CGGradient(colorsSpace: cs, colors: [c(250,115,92), c(236,100,150), c(158,97,242)] as CFArray, locations: [0, 0.5, 1])!
ctx.drawLinearGradient(accent, start: CGPoint(x: br.minX, y: br.maxY), end: CGPoint(x: br.maxX, y: br.minY), options: [])
ctx.restoreGState()
// inner hairline highlight on the squircle edge
ctx.addPath(squircle); ctx.setStrokeColor(c(255,255,255,0.10)); ctx.setLineWidth(4); ctx.strokePath()
ctx.restoreGState()
let img = ctx.makeImage()!
let rep = NSBitmapImageRep(cgImage: img)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
