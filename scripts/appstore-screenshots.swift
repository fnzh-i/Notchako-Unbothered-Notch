#!/usr/bin/env swift
// Turns normal Mac screenshots (Cmd+Shift+3) into the 2880×1800 size the
// Mac App Store accepts. Keeps the top of the screen, where the notch is.
//
//   swift scripts/appstore-screenshots.swift ~/Desktop/Screenshot*.png
//   → build/AppStore/Screenshots/01.png, 02.png, …
import AppKit

let args = Array(CommandLine.arguments.dropFirst())
guard !args.isEmpty else {
    print("Usage: swift scripts/appstore-screenshots.swift <screenshot.png> [more…]")
    exit(1)
}
let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let out = root.appendingPathComponent("build/AppStore/Screenshots")
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

for (i, path) in args.enumerated() {
    guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
        print("Skipped (not an image): \(path)")
        continue
    }
    // Largest 16:10 area, centred left-to-right and anchored to the top.
    let w = image.width, h = image.height
    let cw = w * 10 > h * 16 ? h * 16 / 10 : w
    let ch = cw * 10 / 16
    guard let cropped = image.cropping(to: CGRect(x: (w - cw) / 2, y: 0, width: cw, height: ch)),
          let ctx = CGContext(data: nil, width: 2880, height: 1800, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { continue }
    ctx.interpolationQuality = .high
    ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: 2880, height: 1800))
    let dst = out.appendingPathComponent(String(format: "%02d.png", i + 1))
    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    try rep.representation(using: .png, properties: [:])!.write(to: dst)
    print(dst.path)
}
