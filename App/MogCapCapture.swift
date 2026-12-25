import AVFoundation
import CoreGraphics
import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import WebKit

// MARK: - Swatch & Resolved Theme Palette Bridges

extension MogCapRGB {
    var uiColor: UIColor {
        UIColor(red: CGFloat(r), green: CGFloat(g), blue: CGFloat(b), alpha: 1)
    }

    var swiftUIColor: Color {
        Color(red: r, green: g, blue: b)
    }
}

extension Theme {
    /// Resolves Astra 6.3 Omarchy Theme-Aware colors (default) or optional cozy pixel MogNet colors
    /// (`pistachio`, `post`, or `ivalice`).
    func mogCapPalette(
        style: MogCapStyle,
        mogNetPalette: MogCapMogNetPalette = .pistachio
    ) -> MogCapResolvedThemePalette {
        MogCapResolvedThemePalette.resolve(style: style, palette: palette, mogNetPalette: mogNetPalette)
    }
}

extension View {
    /// Crisp 0px framed box matching Astra 6.3 (`.popup`/`.barbox`/`.tray` 2pt theme border) in `.omarchy`
    /// and cozy double-bevel pixel parchment frame (`#1e2230` ink + `#405f54` rim + hard offset shadow) in `.mognet`.
    func mogCapFramedBox(_ palette: MogCapResolvedThemePalette) -> some View {
        self
            .background {
                Rectangle()
                    .fill(palette.bg.swiftUIColor)
                    .shadow(
                        color: palette.isMogNet ? Color(red: 0x1e / 255.0, green: 0x22 / 255.0, blue: 0x30 / 255.0).opacity(0.32) : Color.black.opacity(0.22),
                        radius: palette.isMogNet ? 0 : 12,
                        x: palette.isMogNet ? 3 : 0,
                        y: palette.isMogNet ? 3 : 8
                    )
            }
            .overlay {
                Rectangle().strokeBorder(palette.border.swiftUIColor, lineWidth: 2)
            }
            .overlay {
                if let rim = palette.outerRim {
                    Rectangle()
                        .strokeBorder(rim.swiftUIColor, lineWidth: 2)
                        .padding(-2)
                }
            }
    }
}

extension MogCapColorSwatch {
    var uiColor: UIColor {
        UIColor(red: CGFloat(r), green: CGFloat(g), blue: CGFloat(b), alpha: 1)
    }

    var swiftUIColor: Color {
        Color(red: r, green: g, blue: b)
    }

    var pinForegroundUIColor: UIColor {
        let rgb = pinForegroundRGB
        return UIColor(red: CGFloat(rgb.r), green: CGFloat(rgb.g), blue: CGFloat(rgb.b), alpha: 1)
    }

    var pinForegroundSwiftUIColor: Color {
        let rgb = pinForegroundRGB
        return Color(red: rgb.r, green: rgb.g, blue: rgb.b)
    }

    var haloUIColor: UIColor {
        let rgba = haloRGBA
        return UIColor(red: CGFloat(rgba.r), green: CGFloat(rgba.g), blue: CGFloat(rgba.b), alpha: CGFloat(rgba.a))
    }

    var haloSwiftUIColor: Color {
        let rgba = haloRGBA
        return Color(red: rgba.r, green: rgba.g, blue: rgba.b).opacity(rgba.a)
    }
}

// MARK: - Baked Annotated Image & Video Contact Sheet Renderer

enum MogCapRenderer {
    private static let inkColor = UIColor(red: 0x1e / 255.0, green: 0x22 / 255.0, blue: 0x30 / 255.0, alpha: 1)
    private static let paperColor = UIColor(red: 0xfb / 255.0, green: 0xf7 / 255.0, blue: 0xef / 255.0, alpha: 1)
    private static let notesBgColor = UIColor(red: 0x14 / 255.0, green: 0x17 / 255.0, blue: 0x22 / 255.0, alpha: 1)
    private static let notesTextColor = UIColor(red: 0xf5 / 255.0, green: 0xf2 / 255.0, blue: 0xea / 255.0, alpha: 1)
    private static let notesMetaColor = UIColor(red: 0x9b / 255.0, green: 0xa8 / 255.0, blue: 0xc4 / 255.0, alpha: 1)
    private static let captionTextColor = UIColor(red: 0xde / 255.0, green: 0xee / 255.0, blue: 0xdf / 255.0, alpha: 1)
    private static let cellBorderColor = UIColor(red: 0x40 / 255.0, green: 0x5f / 255.0, blue: 0x54 / 255.0, alpha: 1)

    private struct MeasuredNoteRow {
        let pin: MogCapNumberedPin?
        let coordPrefix: String?
        let text: String
        let height: CGFloat
    }

    private struct MeasuredNotesStrip {
        let rows: [MeasuredNoteRow]
        let totalHeight: CGFloat
        let fontSize: CGFloat
        let badgeSize: CGFloat
        let padX: CGFloat
        let padY: CGFloat
        let rowGap: CGFloat
    }

    private static func measureNotesStrip(
        pins: [MogCapNumberedPin],
        strokes: [MogCapStroke],
        mediaWidth: Int,
        mediaHeight: Int,
        stripWidth: CGFloat,
        compact: Bool
    ) -> MeasuredNotesStrip {
        let scale = compact ? 1.0 : max(0.85, min(1.8, stripWidth / 1000.0))
        let fontSize = (compact ? 15.0 : 20.0 * scale).rounded()
        let badgeSize = (compact ? 22.0 : 28.0 * scale).rounded()
        let padX = (compact ? 14.0 : 22.0 * scale).rounded()
        let padY = (compact ? 12.0 : 18.0 * scale).rounded()
        let rowGap = (compact ? 8.0 : 12.0 * scale).rounded()

        let bodyFont = UIFont.monospacedSystemFont(ofSize: fontSize, weight: .medium)
        let textLead = badgeSize + (compact ? 10.0 : 14.0)
        let availableTextW = max(80, stripWidth - padX * 2 - textLead)
        let sketchAvailW = max(80, stripWidth - padX * 2)

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.lineSpacing = compact ? 3 : 4
        let bodyAttrs: [NSAttributedString.Key: Any] = [
            .font: bodyFont,
            .paragraphStyle: paragraph
        ]

        var rows: [MeasuredNoteRow] = []
        for item in pins {
            let px = item.pin.position.roundedPixels(width: mediaWidth, height: mediaHeight)
            let coord = "(\(px.x), \(px.y))"
            let noteBody = item.pin.text.isEmpty ? "[no note: look here]" : item.pin.text
            let combined = "\(coord)  \(noteBody)" as NSString
            let rect = combined.boundingRect(
                with: CGSize(width: availableTextW, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: bodyAttrs,
                context: nil
            )
            rows.append(
                MeasuredNoteRow(
                    pin: item,
                    coordPrefix: coord,
                    text: noteBody,
                    height: max(badgeSize, ceil(rect.height))
                )
            )
        }

        if !strokes.isEmpty {
            let summary = "Sketches: " + strokes.map { $0.descriptionText(mediaWidth: mediaWidth, mediaHeight: mediaHeight) }.joined(separator: " · ")
            let summaryFont = UIFont.monospacedSystemFont(ofSize: max(12, fontSize - 2), weight: .regular)
            let sketchAttrs: [NSAttributedString.Key: Any] = [
                .font: summaryFont,
                .paragraphStyle: paragraph
            ]
            let rect = (summary as NSString).boundingRect(
                with: CGSize(width: sketchAvailW, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: sketchAttrs,
                context: nil
            )
            rows.append(
                MeasuredNoteRow(
                    pin: nil,
                    coordPrefix: nil,
                    text: summary,
                    height: ceil(rect.height)
                )
            )
        }

        guard !rows.isEmpty else {
            return MeasuredNotesStrip(rows: [], totalHeight: 0, fontSize: fontSize, badgeSize: badgeSize, padX: padX, padY: padY, rowGap: rowGap)
        }

        let headerH: CGFloat = compact ? 0 : (fontSize + 10)
        let rowsH = rows.reduce(0) { $0 + $1.height } + CGFloat(max(0, rows.count - 1)) * rowGap
        let total = padY * 2 + headerH + rowsH
        return MeasuredNotesStrip(
            rows: rows,
            totalHeight: ceil(total),
            fontSize: fontSize,
            badgeSize: badgeSize,
            padX: padX,
            padY: padY,
            rowGap: rowGap
        )
    }

    private static func drawNotesStrip(
        _ strip: MeasuredNotesStrip,
        in rect: CGRect,
        cg: CGContext,
        headerTitle: String?,
        bgColor: UIColor,
        accentColor: UIColor,
        textColor: UIColor,
        metaColor: UIColor
    ) {
        guard strip.totalHeight > 0, !strip.rows.isEmpty else { return }

        cg.saveGState()
        // Theme-aware background (Astra 6.3 Omarchy theme bg or MogNet warm paper) with guaranteed WCAG legibility
        bgColor.setFill()
        cg.fill(rect)

        // Crisp 4px top accent divider (matches Astra 6.3 `c.fillStyle=palette.hi; c.fillRect(x,y+fh,fw,4)`)
        accentColor.setFill()
        cg.fill(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: 4))

        var cursorY = rect.minY + strip.padY + 2
        if let headerTitle, !headerTitle.isEmpty {
            let hdrFont = UIFont.monospacedSystemFont(ofSize: max(12, strip.fontSize - 3), weight: .bold)
            let hdrAttrs: [NSAttributedString.Key: Any] = [
                .font: hdrFont,
                .foregroundColor: accentColor
            ]
            (headerTitle as NSString).draw(at: CGPoint(x: rect.minX + strip.padX, y: cursorY), withAttributes: hdrAttrs)
            cursorY += strip.fontSize + 10
        }

        let bodyFont = UIFont.monospacedSystemFont(ofSize: strip.fontSize, weight: .medium)
        let coordFont = UIFont.monospacedSystemFont(ofSize: strip.fontSize, weight: .bold)
        let sketchFont = UIFont.monospacedSystemFont(ofSize: max(12, strip.fontSize - 2), weight: .regular)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.lineSpacing = strip.fontSize <= 16 ? 3 : 4

        let badgeGap: CGFloat = strip.fontSize <= 16 ? 10 : 14
        let textX = rect.minX + strip.padX + strip.badgeSize + badgeGap
        let textW = max(80, rect.width - strip.padX * 2 - strip.badgeSize - badgeGap)

        for row in strip.rows {
            if let numbered = row.pin {
                let swatch = numbered.pin.swatch
                let badgeRect = CGRect(x: rect.minX + strip.padX, y: cursorY, width: strip.badgeSize, height: strip.badgeSize)

                UIColor.white.setFill()
                cg.fill(badgeRect.insetBy(dx: -1.5, dy: -1.5))
                inkColor.setFill()
                cg.fill(badgeRect)
                swatch.uiColor.setFill()
                cg.fill(badgeRect.insetBy(dx: 2, dy: 2))

                let numStr = String(numbered.number) as NSString
                let numFont = UIFont.monospacedSystemFont(ofSize: max(12, (strip.badgeSize * 0.62).rounded()), weight: .bold)
                let numAttrs: [NSAttributedString.Key: Any] = [
                    .font: numFont,
                    .foregroundColor: swatch.pinForegroundUIColor
                ]
                let numSize = numStr.size(withAttributes: numAttrs)
                numStr.draw(
                    at: CGPoint(
                        x: badgeRect.minX + (badgeRect.width - numSize.width) / 2,
                        y: badgeRect.minY + (badgeRect.height - numSize.height) / 2
                    ),
                    withAttributes: numAttrs
                )

                let attributed = NSMutableAttributedString()
                if let coord = row.coordPrefix {
                    attributed.append(NSAttributedString(
                        string: "\(coord)  ",
                        attributes: [
                            .font: coordFont,
                            .foregroundColor: metaColor,
                            .paragraphStyle: paragraph
                        ]
                    ))
                }
                attributed.append(NSAttributedString(
                    string: row.text,
                    attributes: [
                        .font: bodyFont,
                        .foregroundColor: textColor,
                        .paragraphStyle: paragraph
                    ]
                ))
                attributed.draw(
                    with: CGRect(x: textX, y: cursorY, width: textW, height: row.height + 4),
                    options: [.usesLineFragmentOrigin, .usesFontLeading],
                    context: nil
                )
            } else {
                let sketchAttrs: [NSAttributedString.Key: Any] = [
                    .font: sketchFont,
                    .foregroundColor: metaColor,
                    .paragraphStyle: paragraph
                ]
                (row.text as NSString).draw(
                    with: CGRect(x: rect.minX + strip.padX, y: cursorY, width: max(80, rect.width - strip.padX * 2), height: row.height + 4),
                    options: [.usesLineFragmentOrigin, .usesFontLeading],
                    context: nil
                )
            }
            cursorY += row.height + strip.rowGap
        }
        cg.restoreGState()
    }

    private static func resolvedStripColors(
        theme: Theme?,
        style: MogCapStyle,
        mogNetPalette: MogCapMogNetPalette = .pistachio
    ) -> (bg: UIColor, accent: UIColor, text: UIColor, meta: UIColor, line: UIColor) {
        if style == .mognet {
            let p = MogCapResolvedThemePalette.mognet(palette: mogNetPalette)
            return (p.bg.uiColor, p.hi.uiColor, p.bfg.uiColor, p.soft.uiColor, p.line.uiColor)
        }
        if let theme {
            let p = theme.mogCapPalette(style: .omarchy)
            return (p.bg.uiColor, p.hi.uiColor, p.bfg.uiColor, p.soft.uiColor, p.line.uiColor)
        }
        return (notesBgColor, captionTextColor, notesTextColor, notesMetaColor, cellBorderColor)
    }

    /// Bakes all committed strokes, numbered pins, AND a crisp theme-aware word-wrapped Notes strip
    /// directly onto the bottom of `baseImage` as one self-contained PNG-ready UIImage.
    static func bakeAnnotatedImage(
        baseImage: UIImage,
        session: MogCapReviewSession,
        sourceName: String? = nil,
        theme: Theme? = nil,
        style: MogCapStyle = .omarchy,
        mogNetPalette: MogCapMogNetPalette = .pistachio
    ) -> UIImage {
        let pixelWidth = max(1, baseImage.cgImage?.width ?? Int((baseImage.size.width * baseImage.scale).rounded()))
        let pixelHeight = max(1, baseImage.cgImage?.height ?? Int((baseImage.size.height * baseImage.scale).rounded()))

        let annotatedStage = renderFrame(
            baseImage: baseImage,
            outputSize: CGSize(width: pixelWidth, height: pixelHeight),
            strokes: session.strokes,
            pins: session.numberedPins,
            pinScaleMultiplier: 1.0
        )

        let notesStrip = measureNotesStrip(
            pins: session.numberedPins,
            strokes: session.strokes,
            mediaWidth: session.mediaWidth,
            mediaHeight: session.mediaHeight,
            stripWidth: CGFloat(pixelWidth),
            compact: false
        )

        guard notesStrip.totalHeight > 0 else {
            return annotatedStage
        }

        let totalSize = CGSize(width: CGFloat(pixelWidth), height: CGFloat(pixelHeight) + notesStrip.totalHeight)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: totalSize, format: format)
        let colors = resolvedStripColors(theme: theme, style: style, mogNetPalette: mogNetPalette)
        let header: String
        if let sourceName, !sourceName.isEmpty {
            header = "Notes · \(sourceName) (\(session.mediaWidth)×\(session.mediaHeight))"
        } else {
            header = "Notes (\(session.mediaWidth)×\(session.mediaHeight))"
        }

        return renderer.image { ctx in
            annotatedStage.draw(in: CGRect(x: 0, y: 0, width: CGFloat(pixelWidth), height: CGFloat(pixelHeight)))
            drawNotesStrip(
                notesStrip,
                in: CGRect(x: 0, y: CGFloat(pixelHeight), width: CGFloat(pixelWidth), height: notesStrip.totalHeight),
                cg: ctx.cgContext,
                headerTitle: header,
                bgColor: colors.bg,
                accentColor: colors.accent,
                textColor: colors.text,
                metaColor: colors.meta
            )
        }
    }

    /// Bakes a self-contained video storyboard PNG: one annotated keyframe per marked timestamp WITH
    /// crisp per-frame timestamped word-wrapped notes baked directly beneath each panel.
    static func bakeVideoContactSheet(
        videoURL: URL?,
        fallbackFrame: UIImage?,
        session: MogCapReviewSession,
        theme: Theme? = nil,
        style: MogCapStyle = .omarchy,
        mogNetPalette: MogCapMogNetPalette = .pistachio
    ) async -> UIImage {
        let layout = session.contactSheetLayout()
        let frameW = MogCapContactSheetLayout.frameWidth
        let frameH = MogCapContactSheetLayout.frameHeight
        let capH = MogCapContactSheetLayout.captionHeight
        let cols = max(1, layout.columns)
        let rows = max(1, layout.rows)

        // Extract exact video frames when a real asset URL is present.
        var extractedFrames: [Int: UIImage] = [:]
        if let videoURL, FileManager.default.fileExists(atPath: videoURL.path) {
            let asset = AVURLAsset(url: videoURL)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            generator.maximumSize = CGSize(width: frameW * 2, height: frameH * 2)

            for moment in layout.moments {
                let cmTime = CMTime(seconds: moment.timestampSec, preferredTimescale: 600)
                if let cg = try? generator.copyCGImage(at: cmTime, actualTime: nil) {
                    extractedFrames[moment.frameIndex] = UIImage(cgImage: cg)
                }
            }
        }

        // Pre-measure per-panel word-wrapped notes so every row has uniform, non-clipping height.
        let panelStrips: [MeasuredNotesStrip] = layout.moments.map { moment in
            measureNotesStrip(
                pins: moment.pins,
                strokes: moment.strokes,
                mediaWidth: session.mediaWidth,
                mediaHeight: session.mediaHeight,
                stripWidth: CGFloat(frameW),
                compact: true
            )
        }

        var rowNoteHeights: [CGFloat] = Array(repeating: 0, count: rows)
        for (idx, strip) in panelStrips.enumerated() {
            let row = idx / cols
            if row < rowNoteHeights.count {
                rowNoteHeights[row] = max(rowNoteHeights[row], strip.totalHeight)
            }
        }

        var rowOriginsY: [CGFloat] = []
        var totalHeight: CGFloat = 0
        for row in 0..<rows {
            rowOriginsY.append(totalHeight)
            totalHeight += CGFloat(capH + frameH) + rowNoteHeights[row]
        }

        let canvasSize = CGSize(width: CGFloat(cols * frameW), height: max(CGFloat(capH + frameH), totalHeight))
        let colors = resolvedStripColors(theme: theme, style: style, mogNetPalette: mogNetPalette)
        let sheetBg = colors.bg
        let sheetBorder = colors.line
        let sheetTimeColor = colors.accent
        let sheetPinLabelColor = colors.text

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: canvasSize, format: format)

        return renderer.image { ctx in
            let cg = ctx.cgContext
            sheetBg.setFill()
            cg.fill(CGRect(origin: .zero, size: canvasSize))

            let pinScaleMultiplier: CGFloat = Double(session.mediaWidth) / Double(frameW) > 1.5 ? 1.5 : 1.0

            for (index, moment) in layout.moments.enumerated() {
                let col = index % cols
                let row = index / cols
                let cellX = CGFloat(col * frameW)
                let cellY = rowOriginsY[row]
                let noteH = rowNoteHeights[row]
                let cellHeight = CGFloat(capH + frameH) + noteH
                let cellRect = CGRect(x: cellX, y: cellY, width: CGFloat(frameW), height: cellHeight)

                let frameBase = extractedFrames[moment.frameIndex] ?? fallbackFrame
                let bakedTile = renderFrame(
                    baseImage: frameBase,
                    outputSize: CGSize(width: frameW, height: frameH),
                    strokes: moment.strokes,
                    pins: moment.pins,
                    pinScaleMultiplier: pinScaleMultiplier,
                    fallbackBg: sheetBg
                )
                bakedTile.draw(in: CGRect(x: cellX, y: cellY + CGFloat(capH), width: CGFloat(frameW), height: CGFloat(frameH)))

                // Caption bar above panel: timestamp left, pin summary right.
                let timeString = "\(MogCapReviewSession.formatTimestamp(moment.timestampSec)) · Frame \(moment.frameIndex)" as NSString
                let timeFont = UIFont.monospacedSystemFont(ofSize: 18, weight: .bold)
                let timeAttrs: [NSAttributedString.Key: Any] = [
                    .font: timeFont,
                    .foregroundColor: sheetTimeColor
                ]
                let timeSize = timeString.size(withAttributes: timeAttrs)
                timeString.draw(
                    at: CGPoint(x: cellX + 14, y: cellY + (CGFloat(capH) - timeSize.height) / 2),
                    withAttributes: timeAttrs
                )

                if !moment.pins.isEmpty {
                    let prefix = moment.pins.count > 1 ? "pins " : "pin "
                    let pinList = moment.pins.map { String($0.number) }.joined(separator: ", ")
                    let rightText = (prefix + pinList) as NSString
                    let rightFont = UIFont.monospacedSystemFont(ofSize: 16, weight: .semibold)
                    let rightAttrs: [NSAttributedString.Key: Any] = [
                        .font: rightFont,
                        .foregroundColor: sheetPinLabelColor
                    ]
                    let rightSize = rightText.size(withAttributes: rightAttrs)
                    rightText.draw(
                        at: CGPoint(x: cellX + CGFloat(frameW) - 14 - rightSize.width, y: cellY + (CGFloat(capH) - rightSize.height) / 2),
                        withAttributes: rightAttrs
                    )
                }

                // Per-frame timestamped notes strip baked directly beneath this panel.
                if noteH > 0 {
                    let noteRect = CGRect(x: cellX, y: cellY + CGFloat(capH + frameH), width: CGFloat(frameW), height: noteH)
                    let strip = panelStrips[index]
                    if strip.totalHeight > 0 {
                        drawNotesStrip(
                            strip,
                            in: noteRect,
                            cg: cg,
                            headerTitle: nil,
                            bgColor: colors.bg,
                            accentColor: colors.accent,
                            textColor: colors.text,
                            metaColor: colors.meta
                        )
                    } else {
                        colors.bg.setFill()
                        cg.fill(noteRect)
                    }
                }

                // Crisp 1px divider around each moment cell.
                cg.setStrokeColor(sheetBorder.cgColor)
                cg.setLineWidth(1)
                cg.stroke(cellRect.insetBy(dx: 0.5, dy: 0.5))
            }
        }
    }

    static func renderFrame(
        baseImage: UIImage?,
        outputSize: CGSize,
        strokes: [MogCapStroke],
        pins: [MogCapNumberedPin],
        pinScaleMultiplier: CGFloat = 1.0,
        fallbackBg: UIColor = inkColor
    ) -> UIImage {
        let safeW = max(1, outputSize.width)
        let safeH = max(1, outputSize.height)
        let size = CGSize(width: safeW, height: safeH)
        let scaleK = max(0.5, safeW / 1280.0)

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: size, format: format)

        return renderer.image { ctx in
            let cg = ctx.cgContext
            fallbackBg.setFill()
            cg.fill(CGRect(origin: .zero, size: size))

            if let baseImage {
                let target = CaptureAnnotate.aspectFitRect(imageSize: baseImage.size, in: CGRect(origin: .zero, size: size))
                baseImage.draw(in: target)
            }

            for stroke in strokes {
                paintStroke(stroke, in: cg, size: size, scaleK: scaleK)
            }

            for numberedPin in pins {
                paintPin(numberedPin, in: cg, size: size, scaleK: scaleK * pinScaleMultiplier)
            }
        }
    }

    private static func buildStrokePath(_ stroke: MogCapStroke, size: CGSize, scaleK: CGFloat) -> CGPath {
        let path = CGMutablePath()
        let w = size.width
        let h = size.height

        switch stroke.shape {
        case .circle(let cx, let cy, let rx, let ry):
            let rect = CGRect(
                x: CGFloat(cx - rx) * w,
                y: CGFloat(cy - ry) * h,
                width: max(2, CGFloat(rx * 2) * w),
                height: max(2, CGFloat(ry * 2) * h)
            )
            path.addEllipse(in: rect)

        case .arrow(let from, let to):
            let a = CGPoint(x: CGFloat(from.x) * w, y: CGFloat(from.y) * h)
            let b = CGPoint(x: CGFloat(to.x) * w, y: CGFloat(to.y) * h)
            let angle = atan2(b.y - a.y, b.x - a.x)
            let wing = 24.0 * scaleK
            path.move(to: a)
            path.addLine(to: b)
            path.move(to: CGPoint(x: b.x - wing * cos(angle - 0.5), y: b.y - wing * sin(angle - 0.5)))
            path.addLine(to: b)
            path.addLine(to: CGPoint(x: b.x - wing * cos(angle + 0.5), y: b.y - wing * sin(angle + 0.5)))

        case .freehand:
            guard let first = stroke.points.first else { break }
            let pts = stroke.points.map { CGPoint(x: CGFloat($0.x) * w, y: CGFloat($0.y) * h) }
            path.move(to: CGPoint(x: CGFloat(first.x) * w, y: CGFloat(first.y) * h))
            if pts.count == 2 {
                path.addLine(to: pts[1])
            } else if pts.count > 2 {
                for i in 1..<(pts.count - 1) {
                    let mid = CGPoint(x: (pts[i].x + pts[i + 1].x) * 0.5, y: (pts[i].y + pts[i + 1].y) * 0.5)
                    path.addQuadCurve(to: mid, control: pts[i])
                }
                if let last = pts.last {
                    path.addLine(to: last)
                }
            }
        }
        return path
    }

    private static func paintStroke(_ stroke: MogCapStroke, in cg: CGContext, size: CGSize, scaleK: CGFloat) {
        let path = buildStrokePath(stroke, size: size, scaleK: scaleK)
        let swatch = stroke.swatch
        cg.saveGState()
        cg.setLineCap(.round)
        cg.setLineJoin(.round)

        // Contrast halo underneath
        cg.addPath(path)
        cg.setStrokeColor(swatch.haloUIColor.cgColor)
        cg.setLineWidth(9.0 * scaleK)
        cg.strokePath()

        // Crisp core ink
        cg.addPath(path)
        cg.setStrokeColor(swatch.uiColor.cgColor)
        cg.setLineWidth(5.0 * scaleK)
        cg.strokePath()
        cg.restoreGState()
    }

    private static func paintPin(_ item: MogCapNumberedPin, in cg: CGContext, size: CGSize, scaleK: CGFloat) {
        let side = max(24, (42.0 * scaleK).rounded())
        let px = CGFloat(item.pin.position.x) * size.width
        let py = CGFloat(item.pin.position.y) * size.height
        let left = max(4, min(size.width - side - 4, px - 3))
        let top = max(4, min(size.height - side - 4, py - side))
        let swatch = item.pin.swatch
        let border = max(2, (3.0 * scaleK).rounded())

        cg.saveGState()
        // Outer crisp white halo (matches Astra v3 paintPin)
        UIColor.white.setFill()
        cg.fill(CGRect(x: left - border, y: top - border, width: side + border * 2, height: side + border * 2))

        // Ink border
        inkColor.setFill()
        cg.fill(CGRect(x: left, y: top, width: side, height: side))

        // Swatch interior fill
        swatch.uiColor.setFill()
        cg.fill(CGRect(x: left + border, y: top + border, width: side - border * 2, height: side - border * 2))

        // Bottom-left anchor nib
        inkColor.setFill()
        cg.fill(CGRect(x: left, y: top + side, width: max(4, 6 * scaleK), height: max(3, 4 * scaleK)))

        // Centered bold numeral
        let text = String(item.number) as NSString
        let font = UIFont.monospacedSystemFont(ofSize: max(14, (24.0 * scaleK).rounded()), weight: .bold)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: swatch.pinForegroundUIColor
        ]
        let textSize = text.size(withAttributes: attrs)
        text.draw(
            at: CGPoint(x: left + (side - textSize.width) / 2, y: top + (side - textSize.height) / 2),
            withAttributes: attrs
        )
        cg.restoreGState()
    }
}

// MARK: - Review Export Receipt & Folio / Clipboard Writer

struct MogCapExportReceipt: Equatable, Sendable {
    let annotatedImageURL: URL
    let originalMediaURL: URL
    let embeddedNote: MogCapEmbeddedNote
    let embeddedJSON: String
    let markdown: String
    let annotatedPNG: Data
    let pinCount: Int
    let strokeCount: Int
}

enum MogCapExporter {
    /// Exports ONE single self-contained `.png` (baked annotations + high-contrast word-wrapped Notes strip /
    /// per-frame storyboard notes + lossless UTF-8 `mogcap_note` PNG `iTXt` JSON chunk) into Folio `Documents/Captures/`
    /// (NO separate `.md` file!), and copies ONLY that single PNG image to the clipboard so pasting into any AI attaches it.
    @MainActor
    static func export(
        media: CapturedMedia,
        baseImage: UIImage?,
        session: MogCapReviewSession,
        documents: URL,
        theme: Theme? = nil,
        style: MogCapStyle = .omarchy,
        mogNetPalette: MogCapMogNetPalette = .pistachio,
        copyToClipboard: Bool = true
    ) async throws -> MogCapExportReceipt {
        let capturesDir = ScreenRecorderPolicy.capturesDirectory(in: documents)
        try FileManager.default.createDirectory(at: capturesDir, withIntermediateDirectories: true)

        // Ensure original media exists on disk in Documents/Captures/ without modifying it.
        let originalURL: URL
        if let existing = media.fileURL, FileManager.default.fileExists(atPath: existing.path) {
            originalURL = existing
        } else {
            let dest = capturesDir.appendingPathComponent(media.name)
            try media.data.write(to: dest, options: [.atomic, .completeFileProtection])
            originalURL = dest
        }

        let baseName = (media.name as NSString).deletingPathExtension
        let safeBase = baseName.isEmpty ? "capture" : baseName
        let annotatedFileName = session.isVideo ? "\(safeBase)-storyboard.png" : "\(safeBase)-ai-note.png"
        let annotatedURL = capturesDir.appendingPathComponent(annotatedFileName)

        let renderedImage: UIImage
        if session.isVideo {
            renderedImage = await MogCapRenderer.bakeVideoContactSheet(
                videoURL: originalURL,
                fallbackFrame: baseImage,
                session: session,
                theme: theme,
                style: style,
                mogNetPalette: mogNetPalette
            )
        } else {
            let source = baseImage ?? UIImage(data: media.data) ?? MogCapRenderer.renderFrame(
                baseImage: nil,
                outputSize: CGSize(width: session.mediaWidth, height: session.mediaHeight),
                strokes: [],
                pins: []
            )
            renderedImage = MogCapRenderer.bakeAnnotatedImage(
                baseImage: source,
                session: session,
                sourceName: media.name,
                theme: theme,
                style: style,
                mogNetPalette: mogNetPalette
            )
        }

        guard let rawPNG = renderedImage.pngData() else {
            throw CocoaError(.fileWriteUnknown)
        }

        let embeddedNote = session.embeddedNote(source: media.name)
        let embeddedJSON = try embeddedNote.encodeJSONString()
        let selfContainedPNG = try MogCapPNGMetadata.embed(note: embeddedNote, into: rawPNG)

        let relativeAnnotated = "Documents/Captures/\(annotatedFileName)"
        let relativeOriginal = "Documents/Captures/\(originalURL.lastPathComponent)"
        let markdown = session.generateReviewMarkdown(
            fileName: media.name,
            annotatedImagePath: relativeAnnotated,
            originalMediaPath: relativeOriginal
        )

        // Write ONLY the single self-contained PNG (no separate .md file).
        try selfContainedPNG.write(to: annotatedURL, options: [.atomic, .completeFileProtection])

        if copyToClipboard {
            // Copy ONLY the single self-contained PNG image so pasting into any AI attaches the single PNG!
            AppPasteboard.board.setItems([[UTType.png.identifier: selfContainedPNG]], options: [:])
        }

        return MogCapExportReceipt(
            annotatedImageURL: annotatedURL,
            originalMediaURL: originalURL,
            embeddedNote: embeddedNote,
            embeddedJSON: embeddedJSON,
            markdown: markdown,
            annotatedPNG: selfContainedPNG,
            pinCount: session.pins.count,
            strokeCount: session.strokes.count
        )
    }
}

// MARK: - MogCap Review Presentation & Controller

struct MogCapReviewPresentation: Identifiable, Equatable {
    let id = UUID()
    let media: CapturedMedia
    let initialImage: UIImage?
    let videoURL: URL?
    let durationSec: Double
    let mediaWidth: Int
    let mediaHeight: Int

    static func == (lhs: MogCapReviewPresentation, rhs: MogCapReviewPresentation) -> Bool {
        lhs.id == rhs.id && lhs.media == rhs.media && lhs.durationSec == rhs.durationSec
    }
}

/// Owns MogCap's remembered Quick Capture settings, active UI style (`.omarchy` default or `.mognet`),
/// MogNet palette (`pistachio`/`post`/`ivalice`), custom capture hotkey, unified Hold Menu state,
/// region-selection state, and active AI Note review overlay.
@MainActor
final class MogCapController: ObservableObject {
    @Published var memory: MogCapQuickCaptureMemory {
        didSet {
            if memory != oldValue {
                memory.save(to: defaults)
            }
        }
    }
    @Published var style: MogCapStyle {
        didSet {
            if style != oldValue {
                MogCapStyle.save(style, in: defaults)
            }
        }
    }
    @Published var mogNetPalette: MogCapMogNetPalette {
        didSet {
            if mogNetPalette != oldValue {
                MogCapMogNetPalette.save(mogNetPalette, in: defaults)
            }
        }
    }
    @Published var hotkey: MogCapHotkey {
        didSet {
            if hotkey != oldValue {
                MogCapHotkey.save(hotkey, in: defaults)
            }
        }
    }
    @Published var quickBarVisible: Bool = false
    @Published var holdMenu: MogCapHoldMenu?
    @Published var hotkeyPickerVisible: Bool = false
    @Published var draftHotkey: MogCapHotkey = .defaultHotkey
    @Published var regionSelectionActive: Bool = false
    @Published var regionSelectionKind: MogCapCaptureKind = .shot
    @Published var activeReview: MogCapReviewPresentation?
    @Published var reviewKeyEvent: (UUID, MogCapReviewKey)?
    @Published var isEditingReviewComment: Bool = false
    @Published var isReviewShowingExportSheet: Bool = false
    @Published var lastExport: MogCapExportReceipt?

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.memory = MogCapQuickCaptureMemory.load(from: defaults)
        self.style = MogCapStyle.stored(in: defaults)
        self.mogNetPalette = MogCapMogNetPalette.stored(in: defaults)
        let storedHotkey = MogCapHotkey.stored(in: defaults)
        self.hotkey = storedHotkey
        self.draftHotkey = storedHotkey
    }

    func setStyle(_ next: MogCapStyle) {
        style = next
    }

    func setMogNetPalette(_ next: MogCapMogNetPalette) {
        mogNetPalette = next
    }

    func setHotkey(_ next: MogCapHotkey) {
        guard next.isValid else { return }
        hotkey = next
        draftHotkey = next
    }

    @discardableResult
    func toggleStyle() -> MogCapStyle {
        let next = style.toggled
        style = next
        return next
    }

    func toggleQuickBar(isRecording: Bool = false) {
        if quickBarVisible {
            dismissQuickBar()
        } else {
            openHoldMenu(isRecording: isRecording)
        }
    }

    func openHoldMenu(kind: MogCapCaptureKind? = nil, isRecording: Bool = false) {
        var mem = memory
        if let kind { mem.kind = kind }
        memory = mem
        hotkeyPickerVisible = false
        holdMenu = MogCapHoldMenu(memory: mem, isRecording: isRecording)
        withAnimation(StockMotion.layersIn) {
            quickBarVisible = true
        }
    }

    func dismissQuickBar() {
        guard quickBarVisible else { return }
        withAnimation(StockMotion.layersOut) {
            quickBarVisible = false
            holdMenu = nil
        }
    }

    func openHotkeyPicker() {
        dismissQuickBar()
        draftHotkey = hotkey
        withAnimation(StockMotion.layersIn) {
            hotkeyPickerVisible = true
        }
    }

    func closeHotkeyPicker() {
        guard hotkeyPickerVisible else { return }
        withAnimation(StockMotion.layersOut) {
            hotkeyPickerVisible = false
        }
    }

    func setKind(_ kind: MogCapCaptureKind) {
        memory.kind = kind
        if kind == .record && !memory.target.supportsRecording {
            memory.target = .currentTile
        }
        if var menu = holdMenu {
            menu.setKind(kind)
            holdMenu = menu
        }
    }

    func setTarget(_ target: MogCapCaptureTarget) {
        memory.target = target
        if var menu = holdMenu {
            menu.selectedTarget = target
            holdMenu = menu
        }
    }

    func toggleRecordMic() {
        memory.recordMic.toggle()
        if var menu = holdMenu {
            menu.recordMic = memory.recordMic
            holdMenu = menu
        }
    }

    func toggleRecordSystemAudio() {
        memory.recordSystemAudio.toggle()
        if var menu = holdMenu {
            menu.recordSystemAudio = memory.recordSystemAudio
            holdMenu = menu
        }
    }

    func startRegionSelection(kind: MogCapCaptureKind = .shot) {
        quickBarVisible = false
        holdMenu = nil
        hotkeyPickerVisible = false
        regionSelectionKind = kind
        withAnimation(StockMotion.layersIn) {
            regionSelectionActive = true
        }
    }

    func cancelRegionSelection() {
        guard regionSelectionActive else { return }
        withAnimation(StockMotion.layersOut) {
            regionSelectionActive = false
            regionSelectionKind = .shot
        }
    }

    func dispatchReviewKey(_ key: MogCapReviewKey) {
        guard activeReview != nil else { return }
        reviewKeyEvent = (UUID(), key)
    }

    /// Opens the Astra v3 AI Review & Annotate overlay for a screenshot or video recording.
    func openReview(for media: CapturedMedia, documents: URL) {
        quickBarVisible = false
        regionSelectionActive = false

        if media.kind == .image {
            let image = UIImage(data: media.data)
            let w = media.width ?? image?.cgImage?.width ?? 1280
            let h = media.height ?? image?.cgImage?.height ?? 720
            let presentation = MogCapReviewPresentation(
                media: media,
                initialImage: image,
                videoURL: nil,
                durationSec: 0,
                mediaWidth: max(1, w),
                mediaHeight: max(1, h)
            )
            withAnimation(StockMotion.layersIn) {
                activeReview = presentation
            }
            return
        }

        // Video recording: ensure a readable file URL on disk, inspect natural dimensions & duration.
        let resolvedURL: URL?
        if let existing = media.fileURL, FileManager.default.fileExists(atPath: existing.path) {
            resolvedURL = existing
        } else {
            let capturesDir = ScreenRecorderPolicy.capturesDirectory(in: documents)
            try? FileManager.default.createDirectory(at: capturesDir, withIntermediateDirectories: true)
            let dest = capturesDir.appendingPathComponent(media.name)
            if (try? media.data.write(to: dest, options: [.atomic, .completeFileProtection])) != nil {
                resolvedURL = dest
            } else {
                resolvedURL = nil
            }
        }

        var durationSec: Double = 10.0
        var width = media.width ?? 1280
        var height = media.height ?? 720
        var poster: UIImage?

        if let resolvedURL {
            let asset = AVURLAsset(url: resolvedURL)
            let dur = CMTimeGetSeconds(asset.duration)
            if dur.isFinite && dur > 0.05 {
                durationSec = dur
            }
            if let track = asset.tracks(withMediaType: .video).first {
                let natural = track.naturalSize.applying(track.preferredTransform)
                if abs(natural.width) >= 1 && abs(natural.height) >= 1 {
                    width = Int(abs(natural.width).rounded())
                    height = Int(abs(natural.height).rounded())
                }
            }
            let gen = AVAssetImageGenerator(asset: asset)
            gen.appliesPreferredTrackTransform = true
            gen.maximumSize = CGSize(width: 1280, height: 720)
            if let cg = try? gen.copyCGImage(at: CMTime(seconds: 0.05, preferredTimescale: 600), actualTime: nil) {
                poster = UIImage(cgImage: cg)
            }
        }

        let presentation = MogCapReviewPresentation(
            media: media,
            initialImage: poster,
            videoURL: resolvedURL,
            durationSec: durationSec,
            mediaWidth: max(1, width),
            mediaHeight: max(1, height)
        )
        withAnimation(StockMotion.layersIn) {
            activeReview = presentation
        }
    }

    func closeReview() {
        guard activeReview != nil else { return }
        withAnimation(StockMotion.layersOut) {
            activeReview = nil
        }
    }
}

// MARK: - WindowManager Integration Helpers

extension WindowManager {
    /// Captures or records the user-selected region in window coordinates.
    func captureRegionRect(_ rect: CGRect, then: ((CapturedMedia) -> Void)? = nil) {
        let regionKind = mogCap.regionSelectionKind
        mogCap.cancelRegionSelection()
        guard let window = sceneWindow else {
            notifications.post(title: "Capture unavailable", kind: .warning)
            return
        }
        let clamped = rect.intersection(window.bounds).integral
        guard clamped.width >= 16, clamped.height >= 16 else {
            notifications.post(title: "Selection too small", kind: .info)
            return
        }
        if regionKind == .record {
            startLocalScreenRecording(cropRect: clamped)
            return
        }
        if CaptureAnnotate.containsSecureField(in: window, rect: clamped) {
            notifications.post(title: "Capture blocked on secure input", kind: .warning)
            return
        }
        var quiet = Transaction()
        quiet.disablesAnimations = true
        withTransaction(quiet) {
            if capturePreview.shape != .hidden { capturePreview.dismiss() }
            hiddenForShot = [.card, .toasts, .osd]
        }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(50))
            guard let self else { return }
            defer {
                withTransaction(quiet) { self.hiddenForShot = [] }
            }
            guard let image = CaptureAnnotate.captureRegion(in: window, rect: clamped),
                  let png = image.pngData(),
                  let cg = image.cgImage else {
                self.notifications.post(title: "Could not capture region", kind: .error)
                return
            }
            let fileName = CapturedMedia.fileName(kind: .image)
            let savedURL = self.persistCaptureMediaIfNeeded(data: png, fileName: fileName)
            let media = CapturedMedia(
                kind: .image,
                data: png,
                width: cg.width,
                height: cg.height,
                name: fileName,
                fileURL: savedURL
            )
            self.showCapture(media)
            then?(media)
        }
    }

    /// Executes the remembered MogCap Quick Capture choice (Shot: Tile/Desktop/Region/Scroll, or Record).
    func runMogCapQuickCapture() {
        let mem = mogCap.memory
        mogCap.dismissQuickBar()
        if mem.kind == .record {
            if screenRecorder.isRecording {
                screenRecorder.stop()
                return
            }
            switch mem.target {
            case .currentTile:
                startLocalScreenRecording(target: .currentTile)
            case .fullDesktop, .longScroll:
                startLocalScreenRecording(target: .fullDesktop)
            case .region:
                mogCap.startRegionSelection(kind: .record)
            }
            return
        }
        run(mem.actionName)
    }

    /// Starts native local screen recording cropped to the requested target (Focused Tile, Full Workspace, or explicit rect),
    /// attaching `[M] Mic` AAC audio when `mogCap.memory.recordMic` is enabled.
    func startLocalScreenRecording(target: MogCapCaptureTarget = .fullDesktop, cropRect: CGRect? = nil) {
        screenRecorder.onRecordingStateChanged = { [weak self] active, since in
            guard let self else { return }
            self.capturePreview.recording(active, at: since ?? Date())
        }
        screenRecorder.onFinished = { [weak self] media in
            guard let self else { return }
            self.notifications.post(title: "Screen recording saved", body: media.name, kind: .confirmation)
            self.showCapture(media)
        }
        screenRecorder.onError = { [weak self] message in
            self?.notifications.post(title: "Screen recording error", body: message, kind: .error)
        }
        guard !screenRecorder.isRecording else {
            screenRecorder.stop()
            return
        }
        let resolvedCrop: CGRect?
        if let cropRect {
            resolvedCrop = cropRect
        } else if target == .currentTile, let window = sceneWindow {
            resolvedCrop = focusedTileWindowRect(in: window)
        } else {
            resolvedCrop = nil
        }
        if capturePreview.shape != .hidden { capturePreview.dismiss() }
        let useMic = mogCap.memory.recordMic
        let focusedWebView: WKWebView? = (currentTile?.kind == .web)
            ? currentTile.flatMap { webSurfaces.object(forKey: $0.id as NSUUID)?.web }
            : nil
        if screenRecorder.start(window: sceneWindow, documents: documents, cropRect: resolvedCrop, recordMic: useMic, focusedWebView: focusedWebView) {
            let scope = target == .currentTile ? "focused tile" : (resolvedCrop != nil ? "region" : "workspace")
            let audioSuffix = screenRecorder.recordingMicActive ? " · Mic on" : (useMic ? " · Mic unavailable" : "")
            notifications.post(
                title: "Recording \(scope)\(audioSuffix)",
                body: "Press \(mogCap.hotkey.displayTitle) or tap ■ Stop",
                kind: .info
            )
        }
    }

    /// Resolves the focused tile's frame in window coordinates for cropped tile recording.
    private func focusedTileWindowRect(in window: UIWindow) -> CGRect? {
        guard let focusedID = desk.current.focus else { return nil }
        let top = barHidden ? 0 : ShellGeometry.waybarHeight
        let area = CGRect(
            x: ShellGeometry.outerGap,
            y: top + ShellGeometry.outerGap,
            width: max(1, window.bounds.width - ShellGeometry.outerGap * 2),
            height: max(1, window.bounds.height - top - ShellGeometry.outerGap * 2)
        )
        if let rect = desk.current.root?.layout(in: area, gap: ShellGeometry.innerGap)
            .first(where: { $0.0.id == focusedID })?.1,
           rect.width >= 16, rect.height >= 16 {
            return rect
        }
        return nil
    }

    /// Drives the unified MogCap Hold Menu from a hardware keyboard press (`↑`/`↓`, `←`/`→`/`Tab`, `W`/`F`/`D`/`L`, `R`, `A`/`M`, `1-4`, `Enter`, `Esc`, `H`).
    func handleMogCapHoldMenuKey(_ key: MogCapHoldMenu.Key) {
        var menu = mogCap.holdMenu ?? MogCapHoldMenu(memory: mogCap.memory, isRecording: isAnyRecordingActive)
        menu.isRecording = isAnyRecordingActive
        let outcome = menu.press(key)
        mogCap.holdMenu = menu
        mogCap.memory = MogCapQuickCaptureMemory(
            kind: menu.kind,
            target: menu.selectedTarget,
            recordMic: menu.recordMic,
            recordSystemAudio: menu.recordSystemAudio
        )
        switch outcome {
        case .stay:
            break
        case .cancel:
            mogCap.dismissQuickBar()
        case .runShot(let target):
            mogCap.setKind(.shot)
            mogCap.setTarget(target)
            runMogCapQuickCapture()
        case .startRecord(let target):
            mogCap.setKind(.record)
            mogCap.setTarget(target)
            runMogCapQuickCapture()
        case .stopRecord:
            mogCap.dismissQuickBar()
            stopActiveRecording()
        case .openHotkeyPicker:
            mogCap.openHotkeyPicker()
        }
    }

    var isAnyRecordingActive: Bool {
        if screenRecorder.isRecording { return true }
        return false
    }

    func stopActiveRecording() {
        if screenRecorder.isRecording {
            screenRecorder.stop()
            return
        }
    }

    /// Returns existing OPad keybinding signatures for live conflict checks in the Set Hotkey picker.
    func mogCapBindingSignatures() -> [(signature: String, action: String, title: String)] {
        func canonicalKey(_ input: String) -> String? {
            if input == " " { return "SPACE" }
            if input == "\r" { return "ENTER" }
            let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            guard trimmed.count == 1, trimmed.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || ",./[]\\".unicodeScalars.contains($0) }) else {
                return nil
            }
            return trimmed
        }
        var out: [(String, String, String)] = []
        for b in BindingKey.all {
            guard let key = canonicalKey(b.input), key.count == 1 else { continue }
            let eff = b.effectiveFlags(leader)
            let hk = MogCapHotkey(
                key: key,
                alternate: eff.contains(.alternate),
                shift: eff.contains(.shift),
                control: eff.contains(.control),
                command: eff.contains(.command)
            )
            out.append((hk.signature, b.action, KeybindingsCatalog.humanTitle(for: b.action)))
        }
        for b in SystemCaptureShortcut.keyCommands {
            guard let key = canonicalKey(b.input), key.count == 1 else { continue }
            let hk = MogCapHotkey(
                key: key,
                alternate: b.flags.contains(.alternate),
                shift: b.flags.contains(.shift),
                control: b.flags.contains(.control),
                command: b.flags.contains(.command)
            )
            out.append((hk.signature, b.action, KeybindingsCatalog.humanTitle(for: b.action)))
        }
        return out
    }

    /// Opens the Astra v3 Review & Annotate overlay for the current preview card's capture (or captures first if none).
    func openMogCapReview(for explicit: CapturedMedia? = nil) {
        if let media = explicit ?? capturePreview.current {
            capturePreview.dismiss()
            mogCap.openReview(for: media, documents: documents)
            return
        }
        captureAndAnnotate(wholeWorkspace: false) { [weak self] media in
            guard let self else { return }
            self.capturePreview.dismiss()
            self.mogCap.openReview(for: media, documents: self.documents)
        }
    }

    /// Copies the saved Folio path (or host path) of `media` to the clipboard.
    func copyCapturePath(for media: CapturedMedia) -> String {
        let path: String
        if let url = media.fileURL, FileManager.default.fileExists(atPath: url.path) {
            path = url.path
        } else if let saved = persistCaptureMediaIfNeeded(data: media.data, fileName: media.name) {
            path = saved.path
        } else {
            path = ScreenRecorderPolicy.capturesDirectory(in: documents)
                .appendingPathComponent(media.name).path
        }
        AppPasteboard.board.string = path
        _ = clipboard.record(path, source: .localCopy)
        notifications.post(title: "Copied capture path", body: URL(fileURLWithPath: path).lastPathComponent, kind: .confirmation)
        return path
    }

    /// Opens a captured screenshot directly in OPad's native `ViewerTile` (matching Omarchy's Open behavior),
    /// or opens recordings in Folio (`Documents/Captures/`).
    func openCaptureInViewer(_ media: CapturedMedia) {
        let capturesDir = ScreenRecorderPolicy.capturesDirectory(in: documents)
        try? FileManager.default.createDirectory(at: capturesDir, withIntermediateDirectories: true)
        let savedPath: String
        if let existing = media.fileURL, FileManager.default.fileExists(atPath: existing.path) {
            savedPath = existing.path
        } else if let persisted = persistCaptureMediaIfNeeded(data: media.data, fileName: media.name) {
            savedPath = persisted.path
        } else {
            savedPath = capturesDir.appendingPathComponent(media.name).path
        }
        capturePreview.dismiss()
        if media.kind == .image {
            _ = open(.viewer, savedPath, overflow: true)
        } else {
            _ = open(.files, capturesDir.path, overflow: true)
        }
    }

    /// Opens the captured image or recording in Folio (`Documents/Captures/`).
    func openCaptureInFolio(_ media: CapturedMedia) {
        let capturesDir = ScreenRecorderPolicy.capturesDirectory(in: documents)
        try? FileManager.default.createDirectory(at: capturesDir, withIntermediateDirectories: true)
        if media.fileURL == nil {
            _ = persistCaptureMediaIfNeeded(data: media.data, fileName: media.name)
        }
        capturePreview.dismiss()
        _ = open(.files, capturesDir.path, overflow: true)
    }

    /// Persists a capture into `Documents/Captures/` so Folio, Copy Path, and drag-and-drop always have a real file URL.
    @discardableResult
    func persistCaptureMediaIfNeeded(data: Data, fileName: String) -> URL? {
        let capturesDir = ScreenRecorderPolicy.capturesDirectory(in: documents)
        do {
            try FileManager.default.createDirectory(at: capturesDir, withIntermediateDirectories: true)
            let dest = capturesDir.appendingPathComponent(fileName)
            if !FileManager.default.fileExists(atPath: dest.path) {
                try data.write(to: dest, options: [.atomic, .completeFileProtection])
            }
            return dest
        } catch {
            return nil
        }
    }

    /// Builds an `NSItemProvider` for dragging a capture directly into OPad tiles or Folio.
    func dragItemProvider(for media: CapturedMedia) -> NSItemProvider {
        let url = media.fileURL ?? persistCaptureMediaIfNeeded(data: media.data, fileName: media.name)
        if media.kind == .image, let image = UIImage(data: media.data) {
            let provider = NSItemProvider(object: image)
            provider.suggestedName = media.name
            if let url {
                provider.registerFileRepresentation(forTypeIdentifier: UTType.png.identifier, visibility: .all) { completion in
                    completion(url, false, nil)
                    return nil
                }
            }
            return provider
        }
        if let url {
            let provider = NSItemProvider(contentsOf: url) ?? NSItemProvider()
            provider.suggestedName = media.name
            return provider
        }
        return NSItemProvider(object: media.name as NSString)
    }
}

// MARK: - Waybar MogCap Pill & Quick Capture Bar

/// Subtle Omarchy Waybar capture button: tap toggles Shot|Record Quick Capture bar; secondary-click fires remembered capture.
struct MogCapWaybarPill: View {
    @ObservedObject var wm: WindowManager
    @ObservedObject var mogCap: MogCapController
    let theme: Theme

    var body: some View {
        Button {
            mogCap.toggleQuickBar(isRecording: wm.isAnyRecordingActive)
        } label: {
            NerdIcon(BarGlyph.camera, size: 13)
                .foregroundStyle(Color(mogCap.quickBarVisible ? theme.accent : theme.fg))
                .frame(width: 27, height: ShellGeometry.waybarHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(BarPressStyle())
        .barSecondaryClick { wm.runMogCapQuickCapture() }
        .accessibilityLabel("MogCap Capture")
        .accessibilityValue("\(mogCap.memory.kind.label) \(mogCap.memory.target.label)")
        .accessibilityIdentifier("waybar-mogcap-pill")
    }
}

/// Unified Astra 6.3 Omarchy Theme-Aware Hold Menu (default) with optional cozy pixel MogNet styling
/// (`pistachio`, `post`, `ivalice`): `264pt` wide, segmented `Shot` | `● Record` tabs, `W`/`F`/`D`/`L` targets,
/// `[A] System` & `[M] Mic` audio toggles in Record mode, and clickable `[Hotkey]` chip in footer.
struct MogCapQuickCaptureBar: View {
    @ObservedObject var wm: WindowManager
    @ObservedObject var mogCap: MogCapController
    @ObservedObject var recorder: ScreenRecorderController
    let theme: Theme

    private func font(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        StockAppearance.font(size: size, weight: weight)
    }

    private var activeTargets: [MogCapCaptureTarget] {
        MogCapCaptureTarget.targets(for: mogCap.memory.kind)
    }

    var body: some View {
        if mogCap.quickBarVisible {
            let p = theme.mogCapPalette(style: mogCap.style, mogNetPalette: mogCap.mogNetPalette)
            let isRecord = mogCap.memory.kind == .record
            let recording = wm.isAnyRecordingActive
            let hostEnabled = wm.config.capture?.hostEnabled == true

            VStack(alignment: .leading, spacing: 0) {
                // Astra 6.3 segmented tabs: [ Shot ] | [ ● Record ]
                HStack(spacing: 0) {
                    ForEach(MogCapCaptureKind.allCases, id: \.self) { kind in
                        let active = mogCap.memory.kind == kind
                        if kind == .record {
                            p.line.swiftUIColor.frame(width: 1)
                        }
                        Button { mogCap.setKind(kind) } label: {
                            HStack(spacing: 6) {
                                if kind == .record {
                                    Circle()
                                        .fill(p.warn.swiftUIColor)
                                        .frame(width: 7, height: 7)
                                }
                                Text(kind.label)
                                    .font(font(12, active ? .bold : .regular))
                                    .foregroundStyle(
                                        active
                                            ? (kind == .record ? p.hot.swiftUIColor : p.strong.swiftUIColor)
                                            : p.fg.swiftUIColor
                                    )
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(active ? p.sel.swiftUIColor : Color.clear)
                            .overlay(alignment: .bottom) {
                                if active {
                                    (kind == .record ? p.warn.swiftUIColor : p.accent.swiftUIColor)
                                        .frame(height: 2)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .hoverEffectDisabled(true)
                        .accessibilityIdentifier("mogcap-kind-\(kind.rawValue)")
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .overlay(alignment: .bottom) { p.line.swiftUIColor.frame(height: 1) }

                // Target rows with 22×22 square kbd keycaps (`W` Tile, `F` Workspace, `D` Region, `L` Scroll in Shot)
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(activeTargets, id: \.self) { target in
                        let selected = mogCap.memory.target == target
                        Button {
                            mogCap.setTarget(target)
                            wm.runMogCapQuickCapture()
                        } label: {
                            HStack(spacing: 10) {
                                Text(target.key)
                                    .font(font(11, .bold))
                                    .foregroundStyle(selected ? p.focus.swiftUIColor : p.bfg.swiftUIColor)
                                    .frame(width: 22, height: 22)
                                    .background(p.normal.swiftUIColor)
                                    .overlay {
                                        Rectangle().strokeBorder(
                                            selected ? p.accent.swiftUIColor : p.edge.swiftUIColor,
                                            lineWidth: 1
                                        )
                                    }
                                Text(target.title)
                                    .font(font(12, selected ? .semibold : .regular))
                                    .foregroundStyle(selected ? p.strong.swiftUIColor : p.fg.swiftUIColor)
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 4)
                            .background(selected ? p.sel.swiftUIColor : Color.clear)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .hoverEffectDisabled(true)
                        .accessibilityIdentifier("mogcap-target-\(target.rawValue)")
                    }

                    if recording {
                        Button {
                            mogCap.dismissQuickBar()
                            wm.stopActiveRecording()
                        } label: {
                            HStack(spacing: 10) {
                                Text("R")
                                    .font(font(11, .bold))
                                    .foregroundStyle(p.warn.swiftUIColor)
                                    .frame(width: 22, height: 22)
                                    .background(p.normal.swiftUIColor)
                                    .overlay { Rectangle().strokeBorder(p.warn.swiftUIColor, lineWidth: 1) }
                                Text("Stop Recording")
                                    .font(font(12, .semibold))
                                    .foregroundStyle(p.warn.swiftUIColor)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .hoverEffectDisabled(true)
                        .accessibilityIdentifier("mogcap-stop-recording")
                    }
                }
                .padding(6)

                // Audio source toggles when Record tab is active and idle (matches Astra 6.3 `.audio`)
                if isRecord && !recording {
                    HStack(spacing: 6) {
                        audioToggleButton(
                            key: "A",
                            label: hostEnabled ? "System" : "Host Audio",
                            active: mogCap.memory.recordSystemAudio,
                            palette: p,
                            id: "mogcap-audio-system"
                        ) {
                            mogCap.toggleRecordSystemAudio()
                        }
                        .help(hostEnabled ? "Record Omarchy host system audio (A)" : "System audio forwards to connected Omarchy host over SSH; iPadOS sandboxing blocks local system audio")

                        audioToggleButton(
                            key: "M",
                            label: "Mic",
                            active: mogCap.memory.recordMic,
                            palette: p,
                            id: "mogcap-audio-mic"
                        ) {
                            mogCap.toggleRecordMic()
                        }
                        .help("Record microphone audio into .mp4 (M)")
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .overlay(alignment: .top) { p.line.swiftUIColor.frame(height: 1) }
                }

                // Primary action button (preserves accessibilityIdentifier("mogcap-quick-run"))
                Button { wm.runMogCapQuickCapture() } label: {
                    HStack(spacing: 6) {
                        NerdIcon(isRecord ? BarGlyph.recordDot : BarGlyph.camera, size: 12)
                        Text(primaryActionTitle(isRecord: isRecord, recording: recording))
                            .font(font(11, .bold))
                    }
                    .foregroundStyle(p.onPrimary.swiftUIColor)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                    .background(isRecord ? p.warn.swiftUIColor : p.hi.swiftUIColor)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .hoverEffectDisabled(true)
                .overlay(alignment: .top) { p.line.swiftUIColor.frame(height: 1) }
                .accessibilityIdentifier("mogcap-quick-run")

                // Footer strip: `r/tab record` left + clickable `[⌥⇧C] Hotkey` chip & `esc` right
                HStack(spacing: 6) {
                    Text(recording ? "r stop rec" : (isRecord ? "r/tab shot" : "r/tab record"))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button { mogCap.openHotkeyPicker() } label: {
                        Text("[\(mogCap.hotkey.badge)] Hotkey")
                            .font(font(10, .semibold))
                            .foregroundStyle(p.hi.swiftUIColor)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(p.normal.swiftUIColor)
                            .overlay { Rectangle().strokeBorder(p.edge.swiftUIColor, lineWidth: 1) }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .hoverEffectDisabled(true)
                    .accessibilityLabel("Set capture hotkey")
                    .accessibilityIdentifier("mogcap-hotkey-chip")

                    Button { mogCap.dismissQuickBar() } label: {
                        Text("esc")
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .hoverEffectDisabled(true)
                    .accessibilityLabel("Close MogCap bar")
                }
                .font(font(10))
                .foregroundStyle(p.soft.swiftUIColor)
                .padding(.horizontal, 8)
                .padding(.vertical, 7)
                .overlay(alignment: .top) { p.line.swiftUIColor.frame(height: 1) }
            }
            .frame(width: 264, alignment: .leading)
            .mogCapFramedBox(p)
            .transition(StockLayerTransition())
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("mogcap-quick-bar")
        }
    }

    private func primaryActionTitle(isRecord: Bool, recording: Bool) -> String {
        if isRecord {
            return recording ? "Stop Recording" : "Record \(mogCap.memory.target.title)"
        }
        return "Capture \(mogCap.memory.target.title)"
    }

    private func audioToggleButton(
        key: String,
        label: String,
        active: Bool,
        palette p: MogCapResolvedThemePalette,
        id: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(key)
                    .font(font(10, .bold))
                    .foregroundStyle(active ? p.good.swiftUIColor : p.bfg.swiftUIColor)
                    .frame(width: 19, height: 19)
                    .background(active ? p.bg.swiftUIColor : p.normal.swiftUIColor)
                    .overlay {
                        Rectangle().strokeBorder(active ? p.good.swiftUIColor : p.edge.swiftUIColor, lineWidth: 1)
                    }
                Text(label)
                    .font(font(11, active ? .semibold : .regular))
                    .foregroundStyle(active ? p.strong.swiftUIColor : p.fg.swiftUIColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Spacer(minLength: 2)
                Circle()
                    .fill(active ? p.good.swiftUIColor : p.edge.swiftUIColor)
                    .frame(width: 6, height: 6)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
            .background(active ? p.sel.swiftUIColor : p.normal.swiftUIColor)
            .overlay {
                Rectangle().strokeBorder(active ? p.good.swiftUIColor : p.line.swiftUIColor, lineWidth: 1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffectDisabled(true)
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityIdentifier(id)
    }
}

// MARK: - Floating Set Hotkey Picker with Conflict Checker

struct MogCapHotkeyPickerView: View {
    @ObservedObject var wm: WindowManager
    @ObservedObject var mogCap: MogCapController
    let theme: Theme

    private func font(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        StockAppearance.font(size: size, weight: weight)
    }

    var body: some View {
        let p = theme.mogCapPalette(style: mogCap.style, mogNetPalette: mogCap.mogNetPalette)
        let conflicts = mogCap.draftHotkey.conflicts(in: wm.mogCapBindingSignatures())

        VStack(alignment: .leading, spacing: 10) {
            HStack {
                NerdIcon(BarGlyph.keyboard, size: 13)
                    .foregroundStyle(p.hi.swiftUIColor)
                Text("Set Capture Hotkey")
                    .font(font(12, .bold))
                    .foregroundStyle(p.bfg.swiftUIColor)
                Spacer(minLength: 8)
                Button { mogCap.closeHotkeyPicker() } label: {
                    NerdIcon(BarGlyph.close, size: 11)
                        .foregroundStyle(p.soft.swiftUIColor)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .hoverEffectDisabled(true)
                .accessibilityLabel("Close hotkey picker")
            }
            .padding(.bottom, 2)
            .overlay(alignment: .bottom) { p.line.swiftUIColor.frame(height: 1) }

            // Live pressed chord preview + conflict status
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(mogCap.draftHotkey.displayTitle)
                        .font(font(15, .bold))
                        .foregroundStyle(p.bfg.swiftUIColor)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(p.normal.swiftUIColor)
                        .overlay { Rectangle().strokeBorder(p.accent.swiftUIColor, lineWidth: 1.5) }
                        .accessibilityIdentifier("mogcap-hotkey-preview")

                    Spacer(minLength: 4)

                    if conflicts.isEmpty {
                        Text("Available")
                            .font(font(11, .bold))
                            .foregroundStyle(p.good.swiftUIColor)
                            .accessibilityIdentifier("mogcap-hotkey-status")
                    } else {
                        Text("Conflict: \(conflicts[0])")
                            .font(font(10, .bold))
                            .foregroundStyle(p.warn.swiftUIColor)
                            .lineLimit(1)
                            .accessibilityIdentifier("mogcap-hotkey-status")
                    }
                }

                Text("Press any modifier + key chord on your keyboard, or pick a preset:")
                    .font(font(10))
                    .foregroundStyle(p.soft.swiftUIColor)
            }

            // Preset chips grid
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
                ForEach(MogCapHotkey.presets, id: \.self) { preset in
                    let selected = mogCap.draftHotkey == preset
                    Button { mogCap.draftHotkey = preset } label: {
                        Text(preset.displayTitle)
                            .font(font(11, selected ? .bold : .regular))
                            .foregroundStyle(selected ? p.strong.swiftUIColor : p.fg.swiftUIColor)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(selected ? p.sel.swiftUIColor : p.normal.swiftUIColor)
                            .overlay {
                                Rectangle().strokeBorder(selected ? p.accent.swiftUIColor : p.edge.swiftUIColor, lineWidth: 1)
                            }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .hoverEffectDisabled(true)
                }
            }

            // Actions row
            HStack(spacing: 6) {
                Button {
                    mogCap.draftHotkey = .defaultHotkey
                } label: {
                    Text("Reset")
                        .font(font(11, .semibold))
                        .foregroundStyle(p.fg.swiftUIColor)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(p.normal.swiftUIColor)
                        .overlay { Rectangle().strokeBorder(p.edge.swiftUIColor, lineWidth: 1) }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .hoverEffectDisabled(true)

                Spacer(minLength: 4)

                Button { mogCap.closeHotkeyPicker() } label: {
                    Text("Cancel")
                        .font(font(11, .semibold))
                        .foregroundStyle(p.fg.swiftUIColor)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(p.normal.swiftUIColor)
                        .overlay { Rectangle().strokeBorder(p.edge.swiftUIColor, lineWidth: 1) }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .hoverEffectDisabled(true)

                Button {
                    mogCap.setHotkey(mogCap.draftHotkey)
                    mogCap.closeHotkeyPicker()
                    wm.notifications.post(title: "Capture hotkey set to \(mogCap.hotkey.displayTitle)", kind: .confirmation)
                } label: {
                    Text("Apply")
                        .font(font(11, .bold))
                        .foregroundStyle(p.onPrimary.swiftUIColor)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(conflicts.isEmpty ? p.hi.swiftUIColor : p.warn.swiftUIColor)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .hoverEffectDisabled(true)
                .disabled(!conflicts.isEmpty || !mogCap.draftHotkey.isValid)
                .accessibilityIdentifier("mogcap-hotkey-apply")
            }
        }
        .padding(12)
        .frame(width: 316)
        .mogCapFramedBox(p)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("mogcap-hotkey-picker")
    }
}

// MARK: - Interactive Region Selector Overlay

struct MogCapRegionSelectorOverlay: View {
    @ObservedObject var wm: WindowManager
    @ObservedObject var mogCap: MogCapController
    let theme: Theme

    @State private var dragStart: CGPoint?
    @State private var dragCurrent: CGPoint?

    private var selectionRect: CGRect? {
        guard let a = dragStart, let b = dragCurrent else { return nil }
        return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
    }

    var body: some View {
        let p = theme.mogCapPalette(style: mogCap.style, mogNetPalette: mogCap.mogNetPalette)
        let isRecordingRegion = mogCap.regionSelectionKind == .record
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                Color.black.opacity(0.32)
                    .ignoresSafeArea()

                if let rect = selectionRect, rect.width >= 2, rect.height >= 2 {
                    Rectangle()
                        .fill((isRecordingRegion ? p.warn : p.hi).swiftUIColor.opacity(0.14))
                        .overlay {
                            Rectangle().strokeBorder((isRecordingRegion ? p.warn : p.border).swiftUIColor, lineWidth: 2)
                        }
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)

                    Text("\(Int(rect.width.rounded())) × \(Int(rect.height.rounded()))")
                        .font(StockAppearance.font(size: 11, weight: .bold))
                        .foregroundStyle(p.onPrimary.swiftUIColor)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background((isRecordingRegion ? p.warn : p.hi).swiftUIColor)
                        .position(
                            x: min(max(44, rect.minX + 44), geo.size.width - 44),
                            y: max(22, rect.minY - 14)
                        )
                }

                // Top instruction bar
                HStack(spacing: 10) {
                    NerdIcon(isRecordingRegion ? BarGlyph.recordDot : BarGlyph.crop, size: 12)
                        .foregroundStyle((isRecordingRegion ? p.warn : p.hi).swiftUIColor)
                    Text(isRecordingRegion ? "Drag to record region" : "Drag to capture region")
                        .font(StockAppearance.font(size: 12, weight: .semibold))
                        .foregroundStyle(p.bfg.swiftUIColor)
                    Button { mogCap.cancelRegionSelection() } label: {
                        Text("Cancel")
                            .font(StockAppearance.font(size: 11, weight: .bold))
                            .foregroundStyle(p.bfg.swiftUIColor)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(p.normal.swiftUIColor)
                            .overlay { Rectangle().strokeBorder(p.edge.swiftUIColor, lineWidth: 1) }
                    }
                    .buttonStyle(.plain)
                    .hoverEffectDisabled(true)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .mogCapFramedBox(p)
                .position(x: geo.size.width / 2, y: 54)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 2, coordinateSpace: .global)
                    .onChanged { value in
                        if dragStart == nil { dragStart = value.startLocation }
                        dragCurrent = value.location
                    }
                    .onEnded { value in
                        let start = dragStart ?? value.startLocation
                        let end = value.location
                        let rect = CGRect(
                            x: min(start.x, end.x),
                            y: min(start.y, end.y),
                            width: abs(end.x - start.x),
                            height: abs(end.y - start.y)
                        )
                        dragStart = nil
                        dragCurrent = nil
                        wm.captureRegionRect(rect)
                    }
            )
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("mogcap-region-selector")
    }
}

/// Hosts MogCap's Quick Capture bar, Region Selector overlay, and full-screen Astra v3 AI Review surface
/// without causing unnecessary `ShellView` redraws.
struct MogCapShellOverlays: View {
    @ObservedObject var wm: WindowManager
    @ObservedObject var mogCap: MogCapController
    let theme: Theme

    var body: some View {
        ZStack {
            if mogCap.quickBarVisible {
                Color.clear
                    .contentShape(Rectangle())
                    .ignoresSafeArea()
                    .onTapGesture { mogCap.dismissQuickBar() }
                    .zIndex(91)

                VStack {
                    HStack {
                        Spacer(minLength: 0)
                        MogCapQuickCaptureBar(
                            wm: wm,
                            mogCap: mogCap,
                            recorder: wm.screenRecorder,
                            theme: theme
                        )
                        .padding(.top, ShellGeometry.waybarHeight + 8)
                        .padding(.trailing, ShellGeometry.outerGap + 8)
                    }
                    Spacer(minLength: 0)
                }
                .zIndex(92)
            }

            if mogCap.hotkeyPickerVisible {
                Color.black.opacity(0.28)
                    .contentShape(Rectangle())
                    .ignoresSafeArea()
                    .onTapGesture { mogCap.closeHotkeyPicker() }
                    .zIndex(93)

                MogCapHotkeyPickerView(wm: wm, mogCap: mogCap, theme: theme)
                    .transition(StockLayerTransition())
                    .zIndex(94)
            }

            if mogCap.regionSelectionActive {
                MogCapRegionSelectorOverlay(wm: wm, mogCap: mogCap, theme: theme)
                    .transition(StockLayerTransition())
                    .zIndex(93)
            }

            if let presentation = mogCap.activeReview {
                MogCapReviewView(wm: wm, presentation: presentation, theme: theme)
                    .transition(StockLayerTransition())
                    .accessibilityElement(children: .contain)
                    .accessibilityAddTraits(.isModal)
                    .zIndex(95)
            }
        }
    }
}

