#!/usr/bin/env swift
import AppKit
import Foundation

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let art = root.appendingPathComponent("art", isDirectory: true)
let catalog = root.appendingPathComponent("ios/CanvasApp/Assets.xcassets", isDirectory: true)
let files = FileManager.default
let size = 1024

func png(from svg: URL) throws -> Data {
    let bounds = NSRect(x: 0, y: 0, width: size, height: size)
    guard let image = NSImage(contentsOf: svg),
          let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
                                       bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                       colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
          let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
        throw CocoaError(.fileReadCorruptFile, userInfo: [NSURLErrorKey: svg])
    }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.cgContext.clear(bounds)
    image.draw(in: bounds, from: .zero, operation: .copy, fraction: 1)
    NSGraphicsContext.restoreGraphicsState()
    guard let data = bitmap.representation(using: .png, properties: [:]) else {
        throw CocoaError(.fileWriteUnknown, userInfo: [NSURLErrorKey: svg])
    }
    return data
}

let awards = try files.contentsOfDirectory(at: art, includingPropertiesForKeys: nil)
    .filter { $0.lastPathComponent.hasPrefix("award-") && $0.pathExtension == "svg" }
    .sorted { $0.lastPathComponent < $1.lastPathComponent }

for svg in awards {
    let base = svg.deletingPathExtension()
    try png(from: svg).write(to: base.appendingPathExtension("png"), options: .atomic)

    let imageSet = catalog.appendingPathComponent(base.lastPathComponent + ".imageset", isDirectory: true)
    try files.createDirectory(at: imageSet, withIntermediateDirectories: true)
    try Data(contentsOf: svg).write(to: imageSet.appendingPathComponent(svg.lastPathComponent), options: .atomic)
    let contents = """
    {
      "images" : [ { "filename" : "\(svg.lastPathComponent)", "idiom" : "universal" } ],
      "info" : { "author" : "xcode", "version" : 1 },
      "properties" : { "preserves-vector-representation" : true }
    }
    """
    try (contents + "\n").write(to: imageSet.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)
}
