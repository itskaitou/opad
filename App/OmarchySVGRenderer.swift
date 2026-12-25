import CoreGraphics
import Foundation
import UIKit

/// Renders Omarchy 4.6 `.svg.tpl` app icons (`Resources/Icons/{papercraft,arcade}/`) directly via
/// CoreGraphics with zero external dependencies and caches the resulting `UIImage` per
/// `(set, iconName, paletteKey, pixelSize)` so 120 Hz scrolling does zero SVG parsing.
enum OmarchyThemedIcons {
    private static let imageCache = NSCache<NSString, UIImage>()
    private static let templateCache = NSCache<NSString, NSString>()

    static func forgetAll() {
        imageCache.removeAllObjects()
    }

    static func templateSource(name: String, set: OmarchyIconSet, in bundle: Bundle = .main) -> String? {
        let key = "\(set.rawValue)/\(name)" as NSString
        if let hit = templateCache.object(forKey: key) { return hit as String }
        guard let url = OmarchyIconCatalog.templateURL(name: name, set: set, in: bundle),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        templateCache.setObject(text as NSString, forKey: key)
        return text
    }

    static func image(
        name: String,
        set: OmarchyIconSet,
        palette: OmarchyIconPalette,
        side: CGFloat,
        scale: CGFloat,
        in bundle: Bundle = .main
    ) -> UIImage? {
        let px = max(16, Int((side * max(scale, 1)).rounded(.up)))
        let key = "\(set.rawValue)/\(name)@\(px)#\(palette.cacheKey)" as NSString
        if let hit = imageCache.object(forKey: key) { return hit }
        guard let tpl = templateSource(name: name, set: set, in: bundle) else { return nil }
        let svg = palette.render(template: tpl)
        guard let rendered = OmarchySVGRenderer.render(svg: svg, pixelSize: px, scale: max(scale, 1)) else { return nil }
        imageCache.setObject(rendered, forKey: key)
        return rendered
    }
}

/// Lightweight, spec-faithful CoreGraphics renderer covering every element & attribute used across
/// Omarchy 4.6's 182 Papercraft and 182 Arcade `.svg.tpl` icons.
enum OmarchySVGRenderer {
    struct GradientStop {
        let offset: CGFloat
        let color: UIColor
    }

    struct LinearGradientDef {
        let x1: CGFloat
        let y1: CGFloat
        let x2: CGFloat
        let y2: CGFloat
        let userSpace: Bool
        let stops: [GradientStop]
    }

    struct PatternDef {
        let x: CGFloat
        let y: CGFloat
        let width: CGFloat
        let height: CGFloat
        let children: [SVGNode]
    }

    final class SVGNode {
        let tag: String
        let attrs: [String: String]
        var children: [SVGNode] = []
        init(tag: String, attrs: [String: String]) {
            self.tag = tag
            self.attrs = attrs
        }
    }

    struct DrawStyle {
        var fill: String? = "#000000"
        var fillOpacity: CGFloat = 1
        var fillRule: CGPathFillRule = .winding
        var stroke: String? = nil
        var strokeWidth: CGFloat = 1
        var strokeOpacity: CGFloat = 1
        var lineCap: CGLineCap = .butt
        var lineJoin: CGLineJoin = .miter
        var opacity: CGFloat = 1
        var crispEdges: Bool = false

        func applying(_ attrs: [String: String]) -> DrawStyle {
            var s = self
            if let f = attrs["fill"] { s.fill = (f == "none" ? nil : f) }
            if let fo = attrs["fill-opacity"], let v = Double(fo) { s.fillOpacity *= CGFloat(v) }
            if let fr = attrs["fill-rule"] { s.fillRule = (fr == "evenodd" ? .evenOdd : .winding) }
            if let st = attrs["stroke"] { s.stroke = (st == "none" ? nil : st) }
            if let sw = attrs["stroke-width"], let v = Double(sw) { s.strokeWidth = CGFloat(v) }
            if let so = attrs["stroke-opacity"], let v = Double(so) { s.strokeOpacity *= CGFloat(v) }
            if let lc = attrs["stroke-linecap"] {
                switch lc {
                case "round": s.lineCap = .round
                case "square": s.lineCap = .square
                default: s.lineCap = .butt
                }
            }
            if let lj = attrs["stroke-linejoin"] {
                switch lj {
                case "round": s.lineJoin = .round
                case "bevel": s.lineJoin = .bevel
                default: s.lineJoin = .miter
                }
            }
            if let op = attrs["opacity"], let v = Double(op) { s.opacity *= CGFloat(v) }
            if let sr = attrs["shape-rendering"] { s.crispEdges = (sr == "crispEdges") }
            return s
        }
    }

    private final class TreeBuilder: NSObject, XMLParserDelegate {
        var root: SVGNode?
        private var stack: [SVGNode] = []

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes attributeDict: [String: String]) {
            let node = SVGNode(tag: elementName, attrs: attributeDict)
            if let parent = stack.last {
                parent.children.append(node)
            } else {
                root = node
            }
            stack.append(node)
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            _ = stack.popLast()
        }
    }

    private struct DocumentIndex {
        var gradients: [String: LinearGradientDef] = [:]
        var clipPaths: [String: SVGNode] = [:]
        var patterns: [String: PatternDef] = [:]
        var masks: [String: SVGNode] = [:]
        var nodesByID: [String: SVGNode] = [:]

        mutating func collect(_ node: SVGNode) {
            if let id = node.attrs["id"], !id.isEmpty {
                nodesByID[id] = node
                switch node.tag {
                case "linearGradient":
                    let x1 = parseCoord(node.attrs["x1"], defaultValue: 0)
                    let y1 = parseCoord(node.attrs["y1"], defaultValue: 0)
                    let x2 = parseCoord(node.attrs["x2"], defaultValue: 1)
                    let y2 = parseCoord(node.attrs["y2"], defaultValue: 0)
                    let userSpace = node.attrs["gradientUnits"] == "userSpaceOnUse"
                    let stops: [GradientStop] = node.children.filter { $0.tag == "stop" }.compactMap { st in
                        let off = parseCoord(st.attrs["offset"], defaultValue: 0)
                        guard let col = parseColor(st.attrs["stop-color"]) else { return nil }
                        let op = CGFloat(Double(st.attrs["stop-opacity"] ?? "1") ?? 1)
                        return GradientStop(offset: off, color: col.withAlphaComponent(op))
                    }
                    gradients[id] = LinearGradientDef(x1: x1, y1: y1, x2: x2, y2: y2, userSpace: userSpace, stops: stops)
                case "clipPath":
                    clipPaths[id] = node
                case "pattern":
                    let x = CGFloat(Double(node.attrs["x"] ?? "0") ?? 0)
                    let y = CGFloat(Double(node.attrs["y"] ?? "0") ?? 0)
                    let w = CGFloat(Double(node.attrs["width"] ?? "16") ?? 16)
                    let h = CGFloat(Double(node.attrs["height"] ?? "16") ?? 16)
                    patterns[id] = PatternDef(x: x, y: y, width: max(1, w), height: max(1, h), children: node.children)
                case "mask":
                    masks[id] = node
                default:
                    break
                }
            }
            for child in node.children { collect(child) }
        }
    }

    static func render(svg: String, pixelSize: Int, scale: CGFloat) -> UIImage? {
        guard let data = svg.data(using: .utf8) else { return nil }
        let parser = XMLParser(data: data)
        let builder = TreeBuilder()
        parser.delegate = builder
        guard parser.parse(), let root = builder.root, root.tag == "svg" else { return nil }

        var index = DocumentIndex()
        index.collect(root)

        let viewBox = parseViewBox(root.attrs)
        let ptSide = CGFloat(pixelSize) / max(scale, 1)
        let format = UIGraphicsImageRendererFormat()
        format.scale = max(scale, 1)
        format.opaque = false

        let renderer = UIGraphicsImageRenderer(size: CGSize(width: ptSide, height: ptSide), format: format)
        return renderer.image { uiCtx in
            let ctx = uiCtx.cgContext
            let sx = ptSide / max(viewBox.width, 1)
            let sy = ptSide / max(viewBox.height, 1)
            let s = min(sx, sy)
            let ox = (ptSide - viewBox.width * s) * 0.5 - viewBox.minX * s
            let oy = (ptSide - viewBox.height * s) * 0.5 - viewBox.minY * s
            ctx.translateBy(x: ox, y: oy)
            ctx.scaleBy(x: s, y: s)

            let baseStyle = DrawStyle().applying(root.attrs)
            if baseStyle.crispEdges {
                ctx.setShouldAntialias(false)
                ctx.interpolationQuality = .none
            }
            for child in root.children {
                draw(node: child, in: ctx, style: baseStyle, index: index, viewBox: viewBox)
            }
        }
    }

    private static func draw(node: SVGNode, in ctx: CGContext, style parentStyle: DrawStyle, index: DocumentIndex, viewBox: CGRect) {
        switch node.tag {
        case "defs", "title", "desc", "linearGradient", "clipPath", "pattern", "mask", "metadata":
            return
        default:
            break
        }

        let style = parentStyle.applying(node.attrs)
        ctx.saveGState()
        defer { ctx.restoreGState() }

        if style.crispEdges {
            ctx.setShouldAntialias(false)
        }

        if let tr = node.attrs["transform"], !tr.isEmpty {
            ctx.concatenate(parseTransform(tr))
        }

        if let clipRef = extractUrlID(node.attrs["clip-path"]), let clipNode = index.clipPaths[clipRef] {
            let clipPath = CGMutablePath()
            for child in clipNode.children {
                if let p = buildPath(for: child) {
                    var t = child.attrs["transform"].map(parseTransform) ?? .identity
                    clipPath.addPath(p, transform: t)
                }
            }
            if !clipPath.isEmpty {
                ctx.addPath(clipPath)
                ctx.clip()
            }
        }

        let maskNode: SVGNode? = extractUrlID(node.attrs["mask"]).flatMap { index.masks[$0] }
        if maskNode != nil {
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        }

        switch node.tag {
        case "g":
            for child in node.children {
                draw(node: child, in: ctx, style: style, index: index, viewBox: viewBox)
            }
        case "use":
            if let href = node.attrs["href"] ?? node.attrs["xlink:href"], href.hasPrefix("#") {
                let targetID = String(href.dropFirst())
                if let target = index.nodesByID[targetID] {
                    let ux = CGFloat(Double(node.attrs["x"] ?? "0") ?? 0)
                    let uy = CGFloat(Double(node.attrs["y"] ?? "0") ?? 0)
                    if ux != 0 || uy != 0 { ctx.translateBy(x: ux, y: uy) }
                    draw(node: target, in: ctx, style: style, index: index, viewBox: viewBox)
                }
            }
        default:
            if let path = buildPath(for: node) {
                paint(path: path, in: ctx, style: style, index: index, viewBox: viewBox)
            }
        }

        if let maskNode {
            // Accumulate all mask children (including tiled patterns) onto a nested normal-blend layer,
            // then composite the entire mask with destinationIn in one atomic pass.
            ctx.saveGState()
            ctx.setBlendMode(.destinationIn)
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
            ctx.setBlendMode(.normal)
            let maskStyle = DrawStyle(fill: "#ffffff", fillOpacity: 1, fillRule: .winding, stroke: nil,
                                      strokeWidth: 1, strokeOpacity: 1, lineCap: .butt, lineJoin: .miter,
                                      opacity: 1, crispEdges: style.crispEdges)
            for child in maskNode.children {
                draw(node: child, in: ctx, style: maskStyle, index: index, viewBox: viewBox)
            }
            ctx.endTransparencyLayer()
            ctx.restoreGState()
            ctx.endTransparencyLayer()
        }
    }

    private static func paint(path: CGPath, in ctx: CGContext, style: DrawStyle, index: DocumentIndex, viewBox: CGRect) {
        let totalFillAlpha = style.fillOpacity * style.opacity
        if let fill = style.fill, totalFillAlpha > 0 {
            if let gradID = extractUrlID(fill), let grad = index.gradients[gradID] {
                drawLinearGradient(grad, clippedTo: path, rule: style.fillRule, alpha: totalFillAlpha, in: ctx)
            } else if let patID = extractUrlID(fill), let pat = index.patterns[patID] {
                drawPattern(pat, clippedTo: path, rule: style.fillRule, alpha: totalFillAlpha, in: ctx, index: index, viewBox: viewBox)
            } else if let col = parseColor(fill) {
                ctx.saveGState()
                ctx.setFillColor(col.withAlphaComponent(totalFillAlpha).cgColor)
                ctx.addPath(path)
                ctx.fillPath(using: style.fillRule)
                ctx.restoreGState()
            }
        }

        let totalStrokeAlpha = style.strokeOpacity * style.opacity
        if let stroke = style.stroke, style.strokeWidth > 0, totalStrokeAlpha > 0 {
            if let gradID = extractUrlID(stroke), let grad = index.gradients[gradID] {
                ctx.saveGState()
                ctx.setLineWidth(style.strokeWidth)
                ctx.setLineCap(style.lineCap)
                ctx.setLineJoin(style.lineJoin)
                ctx.addPath(path)
                ctx.replacePathWithStrokedPath()
                if let stroked = ctx.path {
                    ctx.beginPath()
                    drawLinearGradient(grad, clippedTo: stroked, rule: .winding, alpha: totalStrokeAlpha, in: ctx)
                }
                ctx.restoreGState()
            } else if let col = parseColor(stroke) {
                ctx.saveGState()
                ctx.setStrokeColor(col.withAlphaComponent(totalStrokeAlpha).cgColor)
                ctx.setLineWidth(style.strokeWidth)
                ctx.setLineCap(style.lineCap)
                ctx.setLineJoin(style.lineJoin)
                ctx.addPath(path)
                ctx.strokePath()
                ctx.restoreGState()
            }
        }
    }

    private static func drawLinearGradient(_ def: LinearGradientDef, clippedTo path: CGPath, rule: CGPathFillRule, alpha: CGFloat, in ctx: CGContext) {
        guard !def.stops.isEmpty else { return }
        let box = path.boundingBoxOfPath
        guard box.width > 0 || box.height > 0 else { return }
        let colors = def.stops.map { $0.color.withAlphaComponent($0.color.cgColor.alpha * alpha).cgColor } as CFArray
        var locs = def.stops.map { $0.offset }
        guard let cgGrad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: &locs) else { return }

        let start: CGPoint
        let end: CGPoint
        if def.userSpace {
            start = CGPoint(x: def.x1, y: def.y1)
            end = CGPoint(x: def.x2, y: def.y2)
        } else {
            start = CGPoint(x: box.minX + def.x1 * box.width, y: box.minY + def.y1 * box.height)
            end = CGPoint(x: box.minX + def.x2 * box.width, y: box.minY + def.y2 * box.height)
        }

        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip(using: rule)
        ctx.drawLinearGradient(cgGrad, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        ctx.restoreGState()
    }

    private static func drawPattern(_ pat: PatternDef, clippedTo path: CGPath, rule: CGPathFillRule, alpha: CGFloat,
                                    in ctx: CGContext, index: DocumentIndex, viewBox: CGRect) {
        let box = path.boundingBoxOfPath
        guard box.width > 0 && box.height > 0 else { return }
        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip(using: rule)
        let startCol = Int(floor((box.minX - pat.x) / pat.width))
        let endCol = Int(ceil((box.maxX - pat.x) / pat.width))
        let startRow = Int(floor((box.minY - pat.y) / pat.height))
        let endRow = Int(ceil((box.maxY - pat.y) / pat.height))
        let patStyle = DrawStyle(fill: "#ffffff", fillOpacity: alpha)
        for r in startRow...endRow {
            for c in startCol...endCol {
                ctx.saveGState()
                ctx.translateBy(x: pat.x + CGFloat(c) * pat.width, y: pat.y + CGFloat(r) * pat.height)
                for child in pat.children {
                    draw(node: child, in: ctx, style: patStyle, index: index, viewBox: viewBox)
                }
                ctx.restoreGState()
            }
        }
        ctx.restoreGState()
    }

    private static func buildPath(for node: SVGNode) -> CGPath? {
        switch node.tag {
        case "path":
            guard let d = node.attrs["d"] else { return nil }
            return parseSVGPath(d)
        case "rect":
            let x = CGFloat(Double(node.attrs["x"] ?? "0") ?? 0)
            let y = CGFloat(Double(node.attrs["y"] ?? "0") ?? 0)
            let w = CGFloat(Double(node.attrs["width"] ?? "0") ?? 0)
            let h = CGFloat(Double(node.attrs["height"] ?? "0") ?? 0)
            guard w > 0 && h > 0 else { return nil }
            let rxRaw = node.attrs["rx"].flatMap(Double.init)
            let ryRaw = node.attrs["ry"].flatMap(Double.init)
            let rx = min(w * 0.5, CGFloat(rxRaw ?? ryRaw ?? 0))
            let ry = min(h * 0.5, CGFloat(ryRaw ?? rxRaw ?? 0))
            let rect = CGRect(x: x, y: y, width: w, height: h)
            if rx > 0 || ry > 0 {
                return CGPath(roundedRect: rect, cornerWidth: rx, cornerHeight: ry, transform: nil)
            }
            return CGPath(rect: rect, transform: nil)
        case "circle":
            let cx = CGFloat(Double(node.attrs["cx"] ?? "0") ?? 0)
            let cy = CGFloat(Double(node.attrs["cy"] ?? "0") ?? 0)
            let r = CGFloat(Double(node.attrs["r"] ?? "0") ?? 0)
            guard r > 0 else { return nil }
            return CGPath(ellipseIn: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2), transform: nil)
        case "ellipse":
            let cx = CGFloat(Double(node.attrs["cx"] ?? "0") ?? 0)
            let cy = CGFloat(Double(node.attrs["cy"] ?? "0") ?? 0)
            let rx = CGFloat(Double(node.attrs["rx"] ?? "0") ?? 0)
            let ry = CGFloat(Double(node.attrs["ry"] ?? "0") ?? 0)
            guard rx > 0 && ry > 0 else { return nil }
            return CGPath(ellipseIn: CGRect(x: cx - rx, y: cy - ry, width: rx * 2, height: ry * 2), transform: nil)
        case "polygon", "polyline":
            guard let ptsStr = node.attrs["points"] else { return nil }
            let nums = parseNumbers(ptsStr)
            guard nums.count >= 4 else { return nil }
            let path = CGMutablePath()
            path.move(to: CGPoint(x: nums[0], y: nums[1]))
            var i = 2
            while i + 1 < nums.count {
                path.addLine(to: CGPoint(x: nums[i], y: nums[i + 1]))
                i += 2
            }
            if node.tag == "polygon" { path.closeSubpath() }
            return path
        case "line":
            let x1 = CGFloat(Double(node.attrs["x1"] ?? "0") ?? 0)
            let y1 = CGFloat(Double(node.attrs["y1"] ?? "0") ?? 0)
            let x2 = CGFloat(Double(node.attrs["x2"] ?? "0") ?? 0)
            let y2 = CGFloat(Double(node.attrs["y2"] ?? "0") ?? 0)
            let path = CGMutablePath()
            path.move(to: CGPoint(x: x1, y: y1))
            path.addLine(to: CGPoint(x: x2, y: y2))
            return path
        default:
            return nil
        }
    }

    // MARK: - Attribute & Color Parsing

    private static func parseViewBox(_ attrs: [String: String]) -> CGRect {
        if let vb = attrs["viewBox"] {
            let nums = parseNumbers(vb)
            if nums.count == 4, nums[2] > 0, nums[3] > 0 {
                return CGRect(x: nums[0], y: nums[1], width: nums[2], height: nums[3])
            }
        }
        let w = CGFloat(Double(attrs["width"] ?? "512") ?? 512)
        let h = CGFloat(Double(attrs["height"] ?? "512") ?? 512)
        return CGRect(x: 0, y: 0, width: w, height: h)
    }

    private static func parseCoord(_ raw: String?, defaultValue: CGFloat) -> CGFloat {
        guard let raw else { return defaultValue }
        let s = raw.trimmingCharacters(in: .whitespaces)
        if s.hasSuffix("%"), let v = Double(s.dropLast()) { return CGFloat(v / 100.0) }
        return CGFloat(Double(s) ?? Double(defaultValue))
    }

    private static func extractUrlID(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let s = raw.trimmingCharacters(in: .whitespaces)
        guard s.hasPrefix("url(#"), s.hasSuffix(")") else { return nil }
        return String(s.dropFirst(5).dropLast())
    }

    private static func parseColor(_ raw: String?) -> UIColor? {
        guard let raw else { return nil }
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if s == "none" || s.isEmpty { return nil }
        if s == "white" { return .white }
        if s == "black" { return .black }
        guard s.hasPrefix("#") else { return nil }
        let hex = String(s.dropFirst())
        if hex.count == 3, let n = UInt32(hex, radix: 16) {
            let r = CGFloat(((n >> 8) & 0xF) * 17) / 255.0
            let g = CGFloat(((n >> 4) & 0xF) * 17) / 255.0
            let b = CGFloat((n & 0xF) * 17) / 255.0
            return UIColor(red: r, green: g, blue: b, alpha: 1)
        }
        if hex.count == 6, let n = UInt32(hex, radix: 16) {
            let r = CGFloat((n >> 16) & 0xFF) / 255.0
            let g = CGFloat((n >> 8) & 0xFF) / 255.0
            let b = CGFloat(n & 0xFF) / 255.0
            return UIColor(red: r, green: g, blue: b, alpha: 1)
        }
        return nil
    }

    private static func parseNumbers(_ s: String) -> [CGFloat] {
        var out: [CGFloat] = []
        let bytes = Array(s.utf8)
        var i = 0
        while i < bytes.count {
            let b = bytes[i]
            if b == 32 || b == 9 || b == 10 || b == 13 || b == 44 { i += 1; continue }
            if let (val, next) = scanNumber(bytes, from: i) {
                out.append(val)
                i = next
            } else {
                i += 1
            }
        }
        return out
    }

    private static func scanNumber(_ bytes: [UInt8], from start: Int) -> (CGFloat, Int)? {
        var i = start
        let n = bytes.count
        while i < n && (bytes[i] == 32 || bytes[i] == 9 || bytes[i] == 10 || bytes[i] == 13 || bytes[i] == 44) { i += 1 }
        guard i < n else { return nil }
        let begin = i
        if bytes[i] == 43 || bytes[i] == 45 { i += 1 } // + or -
        var hasDigits = false
        var hasDot = false
        while i < n {
            let c = bytes[i]
            if c >= 48 && c <= 57 { hasDigits = true; i += 1 }
            else if c == 46 && !hasDot { hasDot = true; i += 1 }
            else { break }
        }
        guard hasDigits else { return nil }
        if i < n && (bytes[i] == 101 || bytes[i] == 69) { // e / E
            let expStart = i
            i += 1
            if i < n && (bytes[i] == 43 || bytes[i] == 45) { i += 1 }
            var expDigits = false
            while i < n && bytes[i] >= 48 && bytes[i] <= 57 { expDigits = true; i += 1 }
            if !expDigits { i = expStart }
        }
        guard let str = String(bytes: bytes[begin..<i], encoding: .ascii), let v = Double(str) else { return nil }
        return (CGFloat(v), i)
    }

    private static func parseTransform(_ s: String) -> CGAffineTransform {
        var result = CGAffineTransform.identity
        let pattern = #"([a-zA-Z]+)\s*\(([^)]*)\)"#
        guard let re = try? NSRegularExpression(pattern: pattern) else { return result }
        let ns = s as NSString
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            let fn = ns.substring(with: m.range(at: 1))
            let nums = parseNumbers(ns.substring(with: m.range(at: 2)))
            var t = CGAffineTransform.identity
            switch fn {
            case "translate":
                let tx = nums.count >= 1 ? nums[0] : 0
                let ty = nums.count >= 2 ? nums[1] : 0
                t = CGAffineTransform(translationX: tx, y: ty)
            case "scale":
                let sx = nums.count >= 1 ? nums[0] : 1
                let sy = nums.count >= 2 ? nums[1] : sx
                t = CGAffineTransform(scaleX: sx, y: sy)
            case "rotate":
                let rad = (nums.count >= 1 ? nums[0] : 0) * .pi / 180.0
                if nums.count >= 3 {
                    let cx = nums[1], cy = nums[2]
                    t = CGAffineTransform(translationX: cx, y: cy)
                        .rotated(by: rad)
                        .translatedBy(x: -cx, y: -cy)
                } else {
                    t = CGAffineTransform(rotationAngle: rad)
                }
            case "matrix" where nums.count == 6:
                t = CGAffineTransform(a: nums[0], b: nums[1], c: nums[2], d: nums[3], tx: nums[4], ty: nums[5])
            default:
                continue
            }
            // In SVG, `transform="A B"` applies B first then A, matching `t.concatenating(result)`.
            result = t.concatenating(result)
        }
        return result
    }

    // MARK: - Complete SVG Path Data Parser (incl. W3C Appendix F.6.5 Elliptical Arcs)

    private static func parseSVGPath(_ d: String) -> CGPath {
        let path = CGMutablePath()
        let bytes = Array(d.utf8)
        let n = bytes.count
        var i = 0
        var cmd: UInt8 = 0
        var cur = CGPoint.zero
        var startPt = CGPoint.zero
        var lastCtrl = CGPoint.zero
        var lastCmd: UInt8 = 0

        func skipSep() {
            while i < n && (bytes[i] == 32 || bytes[i] == 9 || bytes[i] == 10 || bytes[i] == 13 || bytes[i] == 44) { i += 1 }
        }
        func nextNum() -> CGFloat? {
            guard let (v, next) = scanNumber(bytes, from: i) else { return nil }
            i = next
            return v
        }
        func nextFlag() -> Bool? {
            skipSep()
            guard i < n else { return nil }
            if bytes[i] == 48 { i += 1; return false }
            if bytes[i] == 49 { i += 1; return true }
            return nil
        }

        while i < n {
            skipSep()
            guard i < n else { break }
            let ch = bytes[i]
            if (ch >= 65 && ch <= 90) || (ch >= 97 && ch <= 122) {
                cmd = ch
                i += 1
            } else if cmd == 0 {
                i += 1
                continue
            }

            switch cmd {
            case 77, 109: // M / m
                guard let x = nextNum(), let y = nextNum() else { break }
                let rel = (cmd == 109)
                cur = rel ? CGPoint(x: cur.x + x, y: cur.y + y) : CGPoint(x: x, y: y)
                path.move(to: cur)
                startPt = cur
                lastCtrl = cur
                lastCmd = cmd
                cmd = rel ? 108 : 76 // subsequent pairs are L / l
            case 76, 108: // L / l
                guard let x = nextNum(), let y = nextNum() else { break }
                cur = (cmd == 108) ? CGPoint(x: cur.x + x, y: cur.y + y) : CGPoint(x: x, y: y)
                path.addLine(to: cur)
                lastCtrl = cur
                lastCmd = cmd
            case 72, 104: // H / h
                guard let x = nextNum() else { break }
                cur = CGPoint(x: (cmd == 104) ? cur.x + x : x, y: cur.y)
                path.addLine(to: cur)
                lastCtrl = cur
                lastCmd = cmd
            case 86, 118: // V / v
                guard let y = nextNum() else { break }
                cur = CGPoint(x: cur.x, y: (cmd == 118) ? cur.y + y : y)
                path.addLine(to: cur)
                lastCtrl = cur
                lastCmd = cmd
            case 67, 99: // C / c
                guard let x1 = nextNum(), let y1 = nextNum(),
                      let x2 = nextNum(), let y2 = nextNum(),
                      let x = nextNum(), let y = nextNum() else { break }
                let rel = (cmd == 99)
                let p1 = rel ? CGPoint(x: cur.x + x1, y: cur.y + y1) : CGPoint(x: x1, y: y1)
                let p2 = rel ? CGPoint(x: cur.x + x2, y: cur.y + y2) : CGPoint(x: x2, y: y2)
                let p = rel ? CGPoint(x: cur.x + x, y: cur.y + y) : CGPoint(x: x, y: y)
                path.addCurve(to: p, control1: p1, control2: p2)
                lastCtrl = p2
                cur = p
                lastCmd = cmd
            case 83, 115: // S / s
                guard let x2 = nextNum(), let y2 = nextNum(),
                      let x = nextNum(), let y = nextNum() else { break }
                let rel = (cmd == 115)
                let reflect = (lastCmd == 67 || lastCmd == 99 || lastCmd == 83 || lastCmd == 115)
                let p1 = reflect ? CGPoint(x: 2 * cur.x - lastCtrl.x, y: 2 * cur.y - lastCtrl.y) : cur
                let p2 = rel ? CGPoint(x: cur.x + x2, y: cur.y + y2) : CGPoint(x: x2, y: y2)
                let p = rel ? CGPoint(x: cur.x + x, y: cur.y + y) : CGPoint(x: x, y: y)
                path.addCurve(to: p, control1: p1, control2: p2)
                lastCtrl = p2
                cur = p
                lastCmd = cmd
            case 81, 113: // Q / q
                guard let x1 = nextNum(), let y1 = nextNum(),
                      let x = nextNum(), let y = nextNum() else { break }
                let rel = (cmd == 113)
                let p1 = rel ? CGPoint(x: cur.x + x1, y: cur.y + y1) : CGPoint(x: x1, y: y1)
                let p = rel ? CGPoint(x: cur.x + x, y: cur.y + y) : CGPoint(x: x, y: y)
                path.addQuadCurve(to: p, control: p1)
                lastCtrl = p1
                cur = p
                lastCmd = cmd
            case 84, 116: // T / t
                guard let x = nextNum(), let y = nextNum() else { break }
                let rel = (cmd == 116)
                let reflect = (lastCmd == 81 || lastCmd == 113 || lastCmd == 84 || lastCmd == 116)
                let p1 = reflect ? CGPoint(x: 2 * cur.x - lastCtrl.x, y: 2 * cur.y - lastCtrl.y) : cur
                let p = rel ? CGPoint(x: cur.x + x, y: cur.y + y) : CGPoint(x: x, y: y)
                path.addQuadCurve(to: p, control: p1)
                lastCtrl = p1
                cur = p
                lastCmd = cmd
            case 65, 97: // A / a
                guard let rx = nextNum(), let ry = nextNum(), let rot = nextNum(),
                      let largeArc = nextFlag(), let sweep = nextFlag(),
                      let x = nextNum(), let y = nextNum() else { break }
                let end = (cmd == 97) ? CGPoint(x: cur.x + x, y: cur.y + y) : CGPoint(x: x, y: y)
                addSVGArc(to: path, from: cur, to: end, rx: rx, ry: ry, xAxisRotationDeg: rot, largeArc: largeArc, sweep: sweep)
                cur = end
                lastCtrl = cur
                lastCmd = cmd
            case 90, 122: // Z / z
                path.closeSubpath()
                cur = startPt
                lastCtrl = cur
                lastCmd = cmd
                cmd = 0
            default:
                cmd = 0
            }
        }
        return path
    }

    /// W3C SVG 1.1 Appendix F.6.5 endpoint-to-center elliptical arc conversion into cubic Beziers.
    private static func addSVGArc(
        to path: CGMutablePath, from p1: CGPoint, to p2: CGPoint,
        rx rxIn: CGFloat, ry ryIn: CGFloat, xAxisRotationDeg: CGFloat,
        largeArc: Bool, sweep: Bool
    ) {
        if p1 == p2 { return }
        var rx = abs(rxIn), ry = abs(ryIn)
        if rx < 1e-6 || ry < 1e-6 {
            path.addLine(to: p2)
            return
        }
        let phi = xAxisRotationDeg * .pi / 180.0
        let cosPhi = cos(phi), sinPhi = sin(phi)
        let dx2 = (p1.x - p2.x) * 0.5
        let dy2 = (p1.y - p2.y) * 0.5
        let x1p = cosPhi * dx2 + sinPhi * dy2
        let y1p = -sinPhi * dx2 + cosPhi * dy2

        let rxSq = rx * rx, rySq = ry * ry
        let x1pSq = x1p * x1p, y1pSq = y1p * y1p
        let lambda = x1pSq / rxSq + y1pSq / rySq
        if lambda > 1 {
            let scale = sqrt(lambda)
            rx *= scale
            ry *= scale
        }

        let rx2 = rx * rx, ry2 = ry * ry
        let num = max(0, rx2 * ry2 - rx2 * y1pSq - ry2 * x1pSq)
        let den = rx2 * y1pSq + ry2 * x1pSq
        let coef = (largeArc == sweep ? -1.0 : 1.0) * sqrt(den > 1e-12 ? num / den : 0)
        let cxp = coef * (rx * y1p / ry)
        let cyp = coef * -(ry * x1p / rx)

        let cx = cosPhi * cxp - sinPhi * cyp + (p1.x + p2.x) * 0.5
        let cy = sinPhi * cxp + cosPhi * cyp + (p1.y + p2.y) * 0.5

        func vecAngle(_ ux: CGFloat, _ uy: CGFloat, _ vx: CGFloat, _ vy: CGFloat) -> CGFloat {
            let dot = ux * vx + uy * vy
            let len = sqrt((ux * ux + uy * uy) * (vx * vx + vy * vy))
            let ratio = max(-1, min(1, len > 1e-12 ? dot / len : 1))
            let ang = acos(ratio)
            return (ux * vy - uy * vx < 0) ? -ang : ang
        }

        let ux = (x1p - cxp) / rx, uy = (y1p - cyp) / ry
        let vx = (-x1p - cxp) / rx, vy = (-y1p - cyp) / ry
        let theta1 = vecAngle(1, 0, ux, uy)
        var dTheta = vecAngle(ux, uy, vx, vy)
        if !sweep && dTheta > 0 { dTheta -= 2 * .pi }
        else if sweep && dTheta < 0 { dTheta += 2 * .pi }

        let segs = max(1, Int(ceil(abs(dTheta) / (.pi / 2.0))))
        let delta = dTheta / CGFloat(segs)
        let alpha = (4.0 / 3.0) * tan(delta / 4.0)

        for k in 0..<segs {
            let t0 = theta1 + CGFloat(k) * delta
            let t1 = t0 + delta
            let cos0 = cos(t0), sin0 = sin(t0)
            let cos1 = cos(t1), sin1 = sin(t1)
            let q1x = cos0 - alpha * sin0, q1y = sin0 + alpha * cos0
            let q2x = cos1 + alpha * sin1, q2y = sin1 - alpha * cos1

            func mapPt(_ px: CGFloat, _ py: CGFloat) -> CGPoint {
                CGPoint(x: cx + cosPhi * rx * px - sinPhi * ry * py,
                        y: cy + sinPhi * rx * px + cosPhi * ry * py)
            }
            path.addCurve(to: mapPt(cos1, sin1), control1: mapPt(q1x, q1y), control2: mapPt(q2x, q2y))
        }
    }
}
