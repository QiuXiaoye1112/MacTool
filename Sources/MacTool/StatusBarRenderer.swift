import AppKit
import CoreGraphics
import Foundation

struct StatusBarMetrics: Equatable, Sendable {
    let iconWidth: CGFloat
    let powerWidth: CGFloat
    let networkWidth: CGFloat
    let spacing: CGFloat
    let metricSpacing: CGFloat
    let horizontalPadding: CGFloat
    let canvasHeight: CGFloat
}

struct StatusBarLayoutFrames: Equatable, Sendable {
    let totalWidth: CGFloat
    let iconFrame: CGRect?
    let powerFrame: CGRect?
    let networkFrame: CGRect?

    static func compute(
        for state: StatusBarRenderState,
        metrics: StatusBarMetrics
    ) -> StatusBarLayoutFrames {
        let showsIcon = state.symbolName != nil
        let showsPower = state.powerText != nil
        let showsNetwork = state.downloadText != nil && state.uploadText != nil

        var contentWidth: CGFloat = 0
        if showsIcon {
            contentWidth += metrics.iconWidth
        }
        if showsPower {
            if showsIcon {
                contentWidth += metrics.spacing
            }
            contentWidth += metrics.powerWidth
        }
        if showsNetwork {
            if showsPower {
                contentWidth += metrics.metricSpacing
            } else if showsIcon {
                contentWidth += metrics.spacing
            }
            contentWidth += metrics.networkWidth
        }

        guard contentWidth > 0 else {
            return StatusBarLayoutFrames(
                totalWidth: 0,
                iconFrame: nil,
                powerFrame: nil,
                networkFrame: nil
            )
        }

        let totalWidth = ceil(contentWidth) + metrics.horizontalPadding
        var cursorX = (totalWidth - contentWidth) / 2

        let iconFrame: CGRect?
        if showsIcon {
            let iconY = (metrics.canvasHeight - metrics.iconWidth) / 2
            iconFrame = CGRect(
                x: cursorX,
                y: iconY,
                width: metrics.iconWidth,
                height: metrics.iconWidth
            )
            cursorX += metrics.iconWidth
            if showsPower || showsNetwork {
                cursorX += metrics.spacing
            }
        } else {
            iconFrame = nil
        }

        let powerFrame: CGRect?
        if showsPower {
            powerFrame = CGRect(
                x: cursorX,
                y: 0,
                width: metrics.powerWidth,
                height: metrics.canvasHeight
            )
            cursorX += metrics.powerWidth
            if showsNetwork {
                cursorX += metrics.metricSpacing
            }
        } else {
            powerFrame = nil
        }

        let networkFrame: CGRect?
        if showsNetwork {
            networkFrame = CGRect(
                x: cursorX,
                y: 0,
                width: metrics.networkWidth,
                height: metrics.canvasHeight
            )
        } else {
            networkFrame = nil
        }

        return StatusBarLayoutFrames(
            totalWidth: totalWidth,
            iconFrame: iconFrame,
            powerFrame: powerFrame,
            networkFrame: networkFrame
        )
    }
}

@MainActor
final class StatusBarImageRenderer {
    let metrics: StatusBarMetrics

    private let powerAttributes: [NSAttributedString.Key: Any]
    private let networkAttributes: [NSAttributedString.Key: Any]
    private let powerLineHeight: CGFloat
    private let networkLineHeight: CGFloat
    private var rotatedSymbolCache: [String: NSImage] = [:]

    init(
        iconWidth: CGFloat = 15,
        networkWidth: CGFloat = 24,
        spacing: CGFloat = 3,
        metricSpacing: CGFloat = 4,
        horizontalPadding: CGFloat = 4,
        canvasHeight: CGFloat = 22
    ) {
        let powerFont = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        let networkFont = NSFont.monospacedDigitSystemFont(ofSize: 8, weight: .semibold)

        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .left
        paragraph.lineBreakMode = .byClipping

        self.powerAttributes = [
            .font: powerFont,
            .foregroundColor: NSColor.black,
            .paragraphStyle: paragraph
        ]
        self.networkAttributes = [
            .font: networkFont,
            .foregroundColor: NSColor.black,
            .paragraphStyle: paragraph
        ]

        let powerSampleSize = ("99.9W" as NSString).size(withAttributes: [.font: powerFont])
        let networkSampleSize = ("↓0B" as NSString).size(withAttributes: [.font: networkFont])
        let measuredNetworkWidth = ceil(("↓999M" as NSString).size(withAttributes: [.font: networkFont]).width)

        self.powerLineHeight = ceil(powerSampleSize.height)
        self.networkLineHeight = ceil(networkSampleSize.height)
        self.metrics = StatusBarMetrics(
            iconWidth: iconWidth,
            powerWidth: ceil(powerSampleSize.width),
            networkWidth: max(networkWidth, measuredNetworkWidth),
            spacing: spacing,
            metricSpacing: metricSpacing,
            horizontalPadding: horizontalPadding,
            canvasHeight: canvasHeight
        )
    }

    func render(
        state: StatusBarRenderState,
        backingScale: CGFloat
    ) -> (image: NSImage, width: CGFloat)? {
        let frames = StatusBarLayoutFrames.compute(for: state, metrics: metrics)
        guard frames.totalWidth > 0 else {
            return nil
        }

        let scale = max(2.0, backingScale)
        let pixelWidth = max(1, Int(ceil(frames.totalWidth * scale)))
        let pixelHeight = max(1, Int(ceil(metrics.canvasHeight * scale)))

        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let cgContext = CGContext(
                  data: nil,
                  width: pixelWidth,
                  height: pixelHeight,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else {
            return nil
        }

        cgContext.scaleBy(x: scale, y: scale)
        cgContext.setAllowsAntialiasing(true)
        cgContext.setShouldAntialias(true)
        cgContext.setShouldSmoothFonts(false)

        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        let graphicsContext = NSGraphicsContext(cgContext: cgContext, flipped: false)
        NSGraphicsContext.current = graphicsContext

        if let symbolName = state.symbolName,
           let iconFrame = frames.iconFrame,
           let icon = rotatedStatusSymbol(symbolName, scale: scale) {
            let iconSize = icon.size
            let fitScale = min(
                iconFrame.width / max(1, iconSize.width),
                iconFrame.height / max(1, iconSize.height),
                1
            )
            let drawWidth = iconSize.width * fitScale
            let drawHeight = iconSize.height * fitScale
            let drawRect = NSRect(
                x: iconFrame.minX + (iconFrame.width - drawWidth) / 2,
                y: iconFrame.minY + (iconFrame.height - drawHeight) / 2,
                width: drawWidth,
                height: drawHeight
            )
            icon.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1.0)
        }

        if let powerText = state.powerText, let powerFrame = frames.powerFrame {
            let y = (metrics.canvasHeight - powerLineHeight) / 2
            (powerText as NSString).draw(
                in: NSRect(
                    x: powerFrame.minX,
                    y: y,
                    width: powerFrame.width,
                    height: powerLineHeight
                ),
                withAttributes: powerAttributes
            )
        }

        if let downloadText = state.downloadText,
           let uploadText = state.uploadText,
           let networkFrame = frames.networkFrame {
            let lineSpacing: CGFloat = -1
            let blockHeight = networkLineHeight * 2 + lineSpacing
            let bottomY = (metrics.canvasHeight - blockHeight) / 2
            (uploadText as NSString).draw(
                in: NSRect(
                    x: networkFrame.minX,
                    y: bottomY,
                    width: networkFrame.width,
                    height: networkLineHeight
                ),
                withAttributes: networkAttributes
            )
            (downloadText as NSString).draw(
                in: NSRect(
                    x: networkFrame.minX,
                    y: bottomY + networkLineHeight + lineSpacing,
                    width: networkFrame.width,
                    height: networkLineHeight
                ),
                withAttributes: networkAttributes
            )
        }

        guard let cgImage = cgContext.makeImage() else {
            return nil
        }
        let image = NSImage(
            cgImage: cgImage,
            size: NSSize(width: frames.totalWidth, height: metrics.canvasHeight)
        )
        image.isTemplate = true
        return (image: image, width: frames.totalWidth)
    }

    private func rotatedStatusSymbol(_ name: String, scale: CGFloat) -> NSImage? {
        if let cached = rotatedSymbolCache[name] {
            return cached
        }
        guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil) else {
            return nil
        }
        symbol.isTemplate = true
        let configured = symbol.withSymbolConfiguration(.init(pointSize: 13, weight: .medium)) ?? symbol
        let sourceSize = configured.size
        let rotatedSize = NSSize(width: sourceSize.height, height: sourceSize.width)
        guard rotatedSize.width > 0, rotatedSize.height > 0 else {
            return nil
        }

        let pixelWidth = max(1, Int(ceil(rotatedSize.width * scale)))
        let pixelHeight = max(1, Int(ceil(rotatedSize.height * scale)))
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let cgContext = CGContext(
                  data: nil,
                  width: pixelWidth,
                  height: pixelHeight,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else {
            return nil
        }

        cgContext.scaleBy(x: scale, y: scale)
        cgContext.translateBy(x: rotatedSize.width, y: 0)
        cgContext.rotate(by: .pi / 2)

        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: cgContext, flipped: false)

        configured.draw(
            in: NSRect(origin: .zero, size: sourceSize),
            from: .zero,
            operation: .sourceOver,
            fraction: 1.0
        )

        guard let cgImage = cgContext.makeImage() else {
            return nil
        }
        let rotated = NSImage(cgImage: cgImage, size: rotatedSize)
        rotated.isTemplate = true
        rotatedSymbolCache[name] = rotated
        return rotated
    }
}
