// Desenha o ícone do app "ARTT Cue" (1024 × 1024) e grava em PNG.
// Uso: swift tools/icone.swift <saida.png>
// Palco com cortinas, foco de luz, onda da música e as duas agulhas (A vermelha, B azul-clara).
import AppKit

let S: CGFloat = 1024
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icone-1024.png"

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
            blue: CGFloat(hex & 0xff) / 255, alpha: a)
}

let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(S), pixelsHigh: Int(S), bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                           bytesPerRow: 0, bitsPerPixel: 0)!
let gctx = NSGraphicsContext(bitmapImageRep: rep)!
NSGraphicsContext.current = gctx
let ctx = gctx.cgContext
let space = CGColorSpace(name: CGColorSpace.sRGB)!

func linear(_ colors: [CGColor], _ locs: [CGFloat], from a: CGPoint, to b: CGPoint) {
    let g = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: locs)!
    ctx.drawLinearGradient(g, start: a, end: b, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}
func radial(_ colors: [CGColor], _ locs: [CGFloat], center: CGPoint, radius: CGFloat) {
    let g = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: locs)!
    ctx.drawRadialGradient(g, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [])
}

// Base do ícone (grade do macOS: 824 px com cantos contínuos)
let box = CGRect(x: 100, y: 100, width: 824, height: 824)
let shape = CGPath(roundedRect: box, cornerWidth: 186, cornerHeight: 186, transform: nil)

ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 30, color: rgb(0x000000, 0.45))
ctx.addPath(shape); ctx.setFillColor(rgb(0x141218)); ctx.fillPath()
ctx.restoreGState()

ctx.saveGState()
ctx.addPath(shape); ctx.clip()

// Fundo: noite do teatro
linear([rgb(0x2c2140), rgb(0x16131f), rgb(0x0d0c12)], [0, 0.55, 1],
       from: CGPoint(x: 512, y: 924), to: CGPoint(x: 512, y: 100))

// Foco de luz vindo de cima
ctx.saveGState()
let cone = CGMutablePath()
cone.move(to: CGPoint(x: 462, y: 940)); cone.addLine(to: CGPoint(x: 562, y: 940))
cone.addLine(to: CGPoint(x: 820, y: 230)); cone.addLine(to: CGPoint(x: 204, y: 230)); cone.closeSubpath()
ctx.addPath(cone); ctx.clip()
linear([rgb(0xfff2d0, 0.34), rgb(0xffe2a8, 0.10), rgb(0xffe2a8, 0.0)], [0, 0.6, 1],
       from: CGPoint(x: 512, y: 930), to: CGPoint(x: 512, y: 240))
ctx.restoreGState()

// Piso do palco
ctx.saveGState()
let floor = CGRect(x: 100, y: 100, width: 824, height: 150)
ctx.clip(to: floor)
linear([rgb(0x6a4327), rgb(0x2a1a10)], [0, 1], from: CGPoint(x: 512, y: 250), to: CGPoint(x: 512, y: 100))
ctx.restoreGState()
ctx.setFillColor(rgb(0xf3c879, 0.55)); ctx.fill(CGRect(x: 100, y: 248, width: 824, height: 4))
// Poça de luz no piso
ctx.saveGState()
ctx.translateBy(x: 512, y: 215); ctx.scaleBy(x: 1, y: 0.16)
radial([rgb(0xffe9b8, 0.55), rgb(0xffe9b8, 0.0)], [0, 1], center: .zero, radius: 330)
ctx.restoreGState()

// Cortinas (bordô, com pregas)
func curtain(left: Bool) {
    let w: CGFloat = 150
    let x0: CGFloat = left ? 100 : 924 - w
    let p = CGMutablePath()
    if left {
        p.move(to: CGPoint(x: x0, y: 924)); p.addLine(to: CGPoint(x: x0 + w + 40, y: 924))
        p.addCurve(to: CGPoint(x: x0 + 70, y: 250), control1: CGPoint(x: x0 + w, y: 700), control2: CGPoint(x: x0 + 40, y: 420))
        p.addLine(to: CGPoint(x: x0, y: 250))
    } else {
        p.move(to: CGPoint(x: x0 + w, y: 924)); p.addLine(to: CGPoint(x: x0 - 40, y: 924))
        p.addCurve(to: CGPoint(x: x0 + w - 70, y: 250), control1: CGPoint(x: x0, y: 700), control2: CGPoint(x: x0 + w - 40, y: 420))
        p.addLine(to: CGPoint(x: x0 + w, y: 250))
    }
    p.closeSubpath()
    ctx.saveGState()
    ctx.addPath(p); ctx.clip()
    // pregas: faixas claras e escuras alternadas
    let folds: [CGFloat] = [0, 0.18, 0.33, 0.5, 0.66, 0.82, 1]
    let cols = folds.enumerated().map { i, _ in i % 2 == 0 ? rgb(0x4a0d1b) : rgb(0x9a2236) }
    linear(cols, folds, from: CGPoint(x: x0 - 40, y: 600), to: CGPoint(x: x0 + w + 40, y: 600))
    linear([rgb(0x000000, 0.0), rgb(0x000000, 0.45)], [0, 1], from: CGPoint(x: 0, y: 924), to: CGPoint(x: 0, y: 250))
    ctx.restoreGState()
}
curtain(left: true)
curtain(left: false)
// Bambolina (cortina de cima)
ctx.saveGState()
let valance = CGMutablePath()
valance.move(to: CGPoint(x: 100, y: 924)); valance.addLine(to: CGPoint(x: 924, y: 924)); valance.addLine(to: CGPoint(x: 924, y: 862))
for i in stride(from: 6, through: 0, by: -1) {
    let x1 = 100 + CGFloat(i) * 824 / 7
    valance.addQuadCurve(to: CGPoint(x: x1, y: 862), control: CGPoint(x: x1 + 824 / 14, y: 826))
}
valance.closeSubpath()
ctx.addPath(valance); ctx.clip()
linear([rgb(0xa8293f), rgb(0x5a1020)], [0, 1], from: CGPoint(x: 0, y: 924), to: CGPoint(x: 0, y: 826))
ctx.restoreGState()
ctx.setFillColor(rgb(0xf3c879, 0.8)); ctx.fill(CGRect(x: 100, y: 900, width: 824, height: 5))

// Onda da música
let left: CGFloat = 262, right: CGFloat = 762, mid: CGFloat = 520
let barW: CGFloat = 12, gap: CGFloat = 7
var x = left
var i = 0
while x + barW <= right {
    let t = (x - left) / (right - left)
    let env = sin(t * .pi) * 0.8 + 0.2
    let wob = 0.55 + 0.45 * abs(sin(Double(i) * 1.7) * cos(Double(i) * 0.63))
    let h = 300 * env * CGFloat(wob) + 16
    let r = CGRect(x: x, y: mid - h / 2, width: barW, height: h)
    ctx.addPath(CGPath(roundedRect: r, cornerWidth: barW / 2, cornerHeight: barW / 2, transform: nil))
    ctx.setFillColor(rgb(0xfff1d6, x < 390 ? 0.55 : 0.92))
    ctx.fillPath()
    x += barW + gap; i += 1
}

// Agulhas A e B
func needle(x: CGFloat, color: CGColor, letter: String) {
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 22, color: color.copy(alpha: 0.75))
    ctx.setFillColor(color)
    ctx.fill(CGRect(x: x - 6, y: 300, width: 12, height: 440))
    let tag = CGRect(x: x - 46, y: 730, width: 92, height: 80)
    ctx.addPath(CGPath(roundedRect: tag, cornerWidth: 20, cornerHeight: 20, transform: nil))
    ctx.fillPath()
    // bico apontando para baixo
    let tip = CGMutablePath()
    tip.move(to: CGPoint(x: x - 24, y: 734)); tip.addLine(to: CGPoint(x: x + 24, y: 734)); tip.addLine(to: CGPoint(x: x, y: 700))
    tip.closeSubpath()
    ctx.addPath(tip); ctx.fillPath()
    ctx.restoreGState()
    let font = NSFont.systemFont(ofSize: 62, weight: .heavy)
    let s = NSAttributedString(string: letter, attributes: [.font: font, .foregroundColor: NSColor(calibratedWhite: 0.06, alpha: 1)])
    let sz = s.size()
    s.draw(at: NSPoint(x: x - sz.width / 2, y: tag.midY - sz.height / 2 + 2))
}
needle(x: 390, color: rgb(0xff453a), letter: "A")
needle(x: 640, color: rgb(0x38d6f5), letter: "B")

ctx.restoreGState()

// Contorno sutil
ctx.addPath(shape); ctx.setStrokeColor(rgb(0xffffff, 0.10)); ctx.setLineWidth(3); ctx.strokePath()

NSGraphicsContext.current = nil
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("ok: \(out)")
