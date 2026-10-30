import AppKit

let size = 1024
guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                   isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
                                   bitsPerPixel: 0) else { fatalError("Could not create icon bitmap") }
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
NSGraphicsContext.current?.imageInterpolation = .high
NSColor.clear.setFill()
NSRect(x: 0, y: 0, width: size, height: size).fill()

let tile = NSBezierPath(roundedRect: NSRect(x: 42, y: 42, width: 940, height: 940), xRadius: 220, yRadius: 220)
NSColor(calibratedRed: 0.19, green: 0.20, blue: 0.22, alpha: 1).setFill()
tile.fill()

let center = NSPoint(x: 512, y: 512)
let ring = NSBezierPath(ovalIn: NSRect(x: center.x - 278, y: center.y - 278,
                                      width: 556, height: 556))
ring.lineWidth = 64
NSColor.white.setStroke()
ring.stroke()
NSColor.white.setFill()
NSBezierPath(ovalIn: NSRect(x: center.x - 117, y: center.y - 117,
                          width: 234, height: 234)).fill()
NSGraphicsContext.restoreGraphicsState()
let destination = CommandLine.arguments[1]
try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: destination))
