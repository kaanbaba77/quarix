import AppKit
// Draws the two shapes of Quarry's icon — a Q made of a lens (ring) with a crystal shard for its tail — as white
// layers of Resources/AppIcon.icon. Everything else is in that Icon Composer document's icon.json: the indigo
// background (light and dark shades), Liquid Glass, translucency, shadow and size. macOS 26+ renders it and switches
// with the system appearance; scripts/icon.sh compiles it, including a fixed icon for macOS 14–15.
//
//   swift scripts/make_icon.swift Resources/AppIcon.icon/Assets
let S = 1024
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Resources/AppIcon.icon/Assets"

// Geometry on an 824-pt design grid (offset 100), stretched to the full canvas.
let ctr = CGPoint(x: 470, y: 572), outer: CGFloat = 272, inner: CGFloat = 150
func along(_ r: CGFloat) -> CGPoint { CGPoint(x: ctr.x + 0.7071 * r, y: ctr.y - 0.7071 * r) }

func layer(_ name: String, _ draw: (CGContext) -> Void) {
    let c = CGContext(data: nil, width: S, height: S, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let k = CGFloat(S) / 824
    c.scaleBy(x: k, y: k); c.translateBy(x: -100, y: -100)
    draw(c)
    try! NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!
        .write(to: URL(fileURLWithPath: out + "/" + name))
}

func white(_ a: CGFloat = 1) -> CGColor { CGColor(srgbRed: 1, green: 1, blue: 1, alpha: a) }

layer("ring.png") { c in
    c.addEllipse(in: CGRect(x: ctr.x - outer, y: ctr.y - outer, width: 2 * outer, height: 2 * outer))
    c.addEllipse(in: CGRect(x: ctr.x - inner, y: ctr.y - inner, width: 2 * inner, height: 2 * inner))
    c.setFillColor(white()); c.fillPath(using: .evenOdd)
}

layer("shard.png") { c in
    // a long pointed shard starting under the ring; two facets, the far one a shade darker
    let a = along(178), b = along(540), halfWidth: CGFloat = 78
    let m = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
    let nx = 0.7071 * halfWidth, ny = 0.7071 * halfWidth   // perpendicular to the 45° axis
    func face(_ p: [CGPoint], _ color: CGColor) {
        c.move(to: p[0]); p.dropFirst().forEach { c.addLine(to: $0) }; c.closePath()
        c.setFillColor(color); c.fillPath()
    }
    face([a, CGPoint(x: m.x + nx, y: m.y + ny), b], white())
    face([a, b, CGPoint(x: m.x - nx, y: m.y - ny)], CGColor(srgbRed: 0.85, green: 0.86, blue: 0.92, alpha: 1))
}
