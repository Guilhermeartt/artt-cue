import SwiftUI
import AppKit

/// Leituras que mudam a cada quadro (relógio, tempo restante, "a seguir", medidor).
/// Ficam fora do SwiftUI: cada uma é uma camada própria de tamanho fixo, atualizada
/// direto pelo relógio, para não refazer o layout da janela inteira 30 vezes por segundo.
protocol LiveClockObserver: AnyObject {
    func clockChanged(_ clock: TransportClock)
}

// MARK: - Texto vivo

final class LiveTextNSView: NSView, LiveClockObserver {
    private let textLayer = CATextLayer()
    var value: (TransportClock) -> String = { _ in "" }
    private var current = ""

    init(font: NSFont, color: NSColor) {
        super.init(frame: .zero)
        wantsLayer = true
        textLayer.font = font
        textLayer.fontSize = font.pointSize
        textLayer.foregroundColor = color.cgColor
        textLayer.alignmentMode = .left
        textLayer.truncationMode = .end
        textLayer.isWrapped = false
        textLayer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        layer?.addSublayer(textLayer)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric) }

    override func layout() {
        super.layout()
        textLayer.frame = bounds
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        textLayer.contentsScale = window?.backingScaleFactor ?? 2
    }

    func clockChanged(_ clock: TransportClock) {
        let s = value(clock)
        guard s != current else { return }
        current = s
        textLayer.string = s
    }
}

struct LiveText: NSViewRepresentable {
    let clock: TransportClock
    let font: NSFont
    let color: NSColor
    let value: (TransportClock) -> String

    func makeNSView(context: Context) -> LiveTextNSView {
        let v = LiveTextNSView(font: font, color: color)
        v.value = value
        clock.addObserver(v)
        v.clockChanged(clock)
        return v
    }

    func updateNSView(_ v: LiveTextNSView, context: Context) {
        v.value = value
        v.clockChanged(clock)
    }
}

// MARK: - Medidor

final class MeterBarsNSView: NSView, LiveClockObserver {
    private let backs = [CALayer(), CALayer()]
    private let fills = [CAGradientLayer(), CAGradientLayer()]
    private let masks = [CALayer(), CALayer()]
    private var levels: [CGFloat] = [-1, -1]

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        for i in 0..<2 {
            backs[i].backgroundColor = NSColor(white: 0.2, alpha: 1).cgColor
            fills[i].colors = [NSColor.systemGreen, .systemGreen, .systemYellow, .systemRed].map(\.cgColor)
            fills[i].startPoint = CGPoint(x: 0, y: 0.5)
            fills[i].endPoint = CGPoint(x: 1, y: 0.5)
            masks[i].backgroundColor = NSColor.black.cgColor
            fills[i].mask = masks[i]
            for l in [backs[i], fills[i], masks[i]] as [CALayer] {
                l.actions = ["bounds": NSNull(), "position": NSNull(), "frame": NSNull()]
            }
            layer?.addSublayer(backs[i])
            layer?.addSublayer(fills[i])
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        let h: CGFloat = 7, gap: CGFloat = 3
        for i in 0..<2 {
            let r = CGRect(x: 0, y: CGFloat(i) * (h + gap), width: bounds.width, height: h)
            backs[i].frame = r
            fills[i].frame = r
        }
        levels = [-1, -1]
    }

    static func fraction(_ v: Float) -> CGFloat {
        guard v > 0 else { return 0 }
        let db = 20 * log10(Double(v))
        return CGFloat(max(0, min(1, (db + 60) / 60)))
    }

    func clockChanged(_ clock: TransportClock) {
        let vals = [clock.peakL, clock.peakR]
        for i in 0..<2 {
            let w = (MeterBarsNSView.fraction(vals[i]) * bounds.width).rounded()
            guard w != levels[i] else { continue }
            levels[i] = w
            masks[i].frame = CGRect(x: 0, y: 0, width: w, height: fills[i].bounds.height)
        }
    }
}

struct MeterBars: NSViewRepresentable {
    let clock: TransportClock
    func makeNSView(context: Context) -> MeterBarsNSView {
        let v = MeterBarsNSView(frame: .zero)
        clock.addObserver(v)
        return v
    }
    func updateNSView(_ v: MeterBarsNSView, context: Context) { v.clockChanged(clock) }
}
