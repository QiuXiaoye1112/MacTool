import AppKit
import Foundation

let outputPath = CommandLine.arguments.dropFirst().first ?? "Resources/AppIcon-1024.png"
let size = NSSize(width: 1024, height: 1024)
let image = NSImage(size: size)

func color(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(calibratedRed: red / 255, green: green / 255, blue: blue / 255, alpha: alpha)
}

func roundedRect(_ rect: NSRect, radius: CGFloat) -> NSBezierPath {
    NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
}

func strokeLine(from start: NSPoint, to end: NSPoint, width: CGFloat, color: NSColor) {
    let path = NSBezierPath()
    path.move(to: start)
    path.line(to: end)
    path.lineCapStyle = .round
    path.lineJoinStyle = .round
    path.lineWidth = width
    color.setStroke()
    path.stroke()
}

image.lockFocus()

let bounds = NSRect(origin: .zero, size: size)

let bg = NSGradient(colors: [
    color(22, 116, 128),
    color(38, 173, 132),
    color(250, 190, 82)
])!
bg.draw(in: roundedRect(bounds.insetBy(dx: 52, dy: 52), radius: 220), angle: 135)

color(255, 255, 255, 0.16).setFill()
roundedRect(NSRect(x: 118, y: 682, width: 788, height: 94), radius: 47).fill()

let screenRect = NSRect(x: 190, y: 258, width: 644, height: 430)
color(16, 32, 42, 0.28).setFill()
roundedRect(screenRect.offsetBy(dx: 0, dy: -18), radius: 78).fill()

color(250, 255, 252).setFill()
roundedRect(screenRect, radius: 78).fill()

color(25, 92, 103).setStroke()
let screenStroke = roundedRect(screenRect.insetBy(dx: 23, dy: 23), radius: 58)
screenStroke.lineWidth = 28
screenStroke.stroke()

let displayInner = screenRect.insetBy(dx: 76, dy: 72)
let displayGradient = NSGradient(colors: [
    color(222, 255, 244),
    color(153, 220, 226)
])!
displayGradient.draw(in: roundedRect(displayInner, radius: 38), angle: 90)

let batteryRect = NSRect(x: 292, y: 424, width: 368, height: 136)
color(255, 255, 255).setFill()
roundedRect(batteryRect, radius: 42).fill()

color(22, 116, 128).setStroke()
let batteryStroke = roundedRect(batteryRect, radius: 42)
batteryStroke.lineWidth = 24
batteryStroke.stroke()

let capRect = NSRect(x: 660, y: 464, width: 48, height: 58)
color(22, 116, 128).setFill()
roundedRect(capRect, radius: 18).fill()

let fillRect = NSRect(x: 326, y: 459, width: 216, height: 66)
color(46, 190, 130).setFill()
roundedRect(fillRect, radius: 28).fill()

strokeLine(from: NSPoint(x: 452, y: 493), to: NSPoint(x: 514, y: 493), width: 18, color: color(250, 255, 252))
strokeLine(from: NSPoint(x: 483, y: 462), to: NSPoint(x: 483, y: 524), width: 18, color: color(250, 255, 252))

let clockCenter = NSPoint(x: 654, y: 338)
let clockRadius: CGFloat = 112
color(255, 255, 255, 0.96).setFill()
NSBezierPath(ovalIn: NSRect(x: clockCenter.x - clockRadius, y: clockCenter.y - clockRadius, width: clockRadius * 2, height: clockRadius * 2)).fill()

color(25, 92, 103).setStroke()
let clockOutline = NSBezierPath(ovalIn: NSRect(x: clockCenter.x - clockRadius, y: clockCenter.y - clockRadius, width: clockRadius * 2, height: clockRadius * 2))
clockOutline.lineWidth = 22
clockOutline.stroke()

strokeLine(from: clockCenter, to: NSPoint(x: clockCenter.x, y: clockCenter.y + 58), width: 20, color: color(25, 92, 103))
strokeLine(from: clockCenter, to: NSPoint(x: clockCenter.x + 50, y: clockCenter.y - 28), width: 20, color: color(25, 92, 103))

color(250, 190, 82).setFill()
NSBezierPath(ovalIn: NSRect(x: clockCenter.x - 18, y: clockCenter.y - 18, width: 36, height: 36)).fill()

image.unlockFocus()

guard let tiff = image.tiffRepresentation,
      let bitmap = NSBitmapImageRep(data: tiff),
      let png = bitmap.representation(using: .png, properties: [:]) else {
    fatalError("Could not render icon PNG")
}

try png.write(to: URL(fileURLWithPath: outputPath))
