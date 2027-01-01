import AppKit
import Foundation

// Build with: swift scripts/make_icon.swift App/Assets.xcassets/AppIcon.appiconset
let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
var images: [[String: String]] = []
let space = CGColorSpace(name: CGColorSpace.sRGB)!
// Keep the colors and angles in sync with GradientRing.png and DaylineMark.
func rgb(_ hex: Int) -> CGColor {
    let rgb = [16, 8, 0].map { CGFloat((hex >> $0) & 255) / 255 }
    return CGColor(colorSpace: space, components: rgb + [1])!
}
let blue = rgb(0x4285F4)
let red = rgb(0xEA4335)
let yellow = rgb(0xFBBC05)
let green = rgb(0x34A853)
let white = rgb(0xFFFFFF)

// The macOS tile is inset by 25 points. iOS applies the corner mask itself.
func tilePath() -> CGPath {
    let path = CGMutablePath()
    path.move(to: CGPoint(x: 128, y: 25))
    for i in 0..<4 {
        let rotation = CGAffineTransform(translationX: 128, y: 128)
            .rotated(by: CGFloat(i) * .pi / 2).translatedBy(x: -128, y: -128)
        path.addLine(to: CGPoint(x: 167, y: 25), transform: rotation)
        path.addCurve(to: CGPoint(x: 218.8, y: 37.2), control1: CGPoint(x: 194, y: 25),
                      control2: CGPoint(x: 207.9, y: 26.3), transform: rotation)
        path.addCurve(to: CGPoint(x: 231, y: 89), control1: CGPoint(x: 229.7, y: 48.1),
                      control2: CGPoint(x: 231, y: 62), transform: rotation)
    }
    path.closeSubpath()
    return path
}

func draw(_ c: CGContext, mac: Bool, pixels: Int, layer: Bool = false) {
    let unit = CGFloat(pixels) / (mac ? 256 : 206)
    c.translateBy(x: 0, y: CGFloat(pixels))
    c.scaleBy(x: unit, y: -unit)
    if !mac { c.translateBy(x: -25, y: -25) }
    let tile = mac ? tilePath() : CGPath(rect: CGRect(x: 24, y: 24, width: 208, height: 208), transform: nil)
    if !layer {
        c.addPath(tile)
        c.setFillColor(white)
        c.fillPath()
    }
    // Original 2.0 ring and check paths. Each colour keeps a solid interval.
    let center = CGPoint(x: 128.25, y: 128.25)
    let ring = CGMutablePath()
    ring.addArc(center: center, radius: 62.85, startAngle: 0, endAngle: 1.5 * .pi, clockwise: false)
    c.saveGState()
    c.addPath(ring.copy(strokingWithWidth: 15.8, lineCap: .butt, lineJoin: .round, miterLimit: 2))
    c.clip()
    let stops: [(CGFloat, CGColor)] = [(0,blue), (20,blue), (70,green), (130,green),
                                      (180,yellow), (188,yellow), (232,red), (270,red)]
    for (left, right) in zip(stops, stops.dropFirst()) {
        // Slight overlap prevents subpixel seams. Each stop boundary shares the same colour.
        let a = left.0 * .pi / 180
        let b = right.0 * .pi / 180
        func point(_ t: CGFloat) -> CGPoint {
            CGPoint(x: center.x + 62.85 * cos(t), y: center.y + 62.85 * sin(t))
        }
        c.saveGState()
        c.move(to: center)
        c.addArc(center: center, radius: 80, startAngle:a - 0.02, endAngle:b + 0.02, clockwise:false)
        c.closePath()
        c.clip()
        let g = CGGradient(colorsSpace:space, colors:[left.1, right.1] as CFArray, locations:[0,1])!
        c.drawLinearGradient(g, start:point(a), end:point(b),
                             options:[.drawsBeforeStartLocation,.drawsAfterEndLocation])
        c.restoreGState()
    }
    c.restoreGState()

    c.setStrokeColor(blue)
    c.setLineCap(.butt)
    c.setLineJoin(.round)
    c.setLineWidth(18.8)
    c.move(to: CGPoint(x: 101.65, y: 118.65))
    c.addLine(to: CGPoint(x: 129.15, y: 141.45))
    c.addLine(to: CGPoint(x: 179.45, y: 78.8))
    c.strokePath()
}

func render(_ pixels: Int, name: String) throws {
    let mac = name.hasPrefix("mac-")
    let alpha: CGImageAlphaInfo = mac ? .premultipliedLast : .noneSkipLast
    let c = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                      bytesPerRow: 0, space: space, bitmapInfo: alpha.rawValue)!
    draw(c, mac: mac, pixels: pixels)
    let image = NSBitmapImageRep(cgImage: c.makeImage()!)
    try image.representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent(name))
}

for size in [16,32,128,256,512] {
    for scale in [1,2] {
        let file = "mac-\(size)@\(scale)x.png"
        try render(size * scale, name: file)
        images.append(["idiom":"mac", "size":"\(size)x\(size)", "scale":"\(scale)x", "filename":file])
    }
}
try render(1024, name: "ios-1024.png")
images.append(["idiom":"universal", "platform":"ios", "size":"1024x1024", "filename":"ios-1024.png"])
let manifest: [String: Any] = ["images": images, "info": ["author":"xcode", "version":1]]
try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys]).write(to: folder.appendingPathComponent("Contents.json"))

if CommandLine.arguments.count > 2 {
    let c = CGContext(data:nil,width:1024,height:1024,bitsPerComponent:8,bytesPerRow:0,space:space,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
    draw(c,mac:false,pixels:1024,layer:true)
    let rep = NSBitmapImageRep(cgImage:c.makeImage()!)
    try rep.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:CommandLine.arguments[2]))
}
