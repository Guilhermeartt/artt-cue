import SwiftUI
import AppKit
import PlayerCore

// Painel de andamento (barra da direita): as informações da barra de cima em grande e em
// gráfico — música atual com anel e barra de progresso, contagem até a próxima música e o
// espetáculo inteiro em faixas coloridas. Liga e desliga pelo menu Reprodução (⌥⌘P) e cada
// quadro tem a sua opção. Como o relógio e o medidor (LiveReadouts), é desenhado em camadas
// próprias e atualizado direto pelo relógio, sem refazer o layout do SwiftUI a cada quadro.

enum DashboardPrefs {
    static let panel = "painel.andamento"
    static let current = "painel.musicaAtual"
    static let next = "painel.aSeguir"
    static let show = "painel.espetaculo"
    static let notes = "painel.roteiro"
}

extension ClipColor {
    var nsColor: NSColor {
        self == .cinza ? NSColor(white: 0.55, alpha: 1) : NSColor(hue: hue / 360, saturation: 0.6, brightness: 0.8, alpha: 1)
    }
}

extension NoteKind {
    /// Cor do tipo (linha, texto e marca da vista geral).
    var nsColor: NSColor {
        hue < 0 ? NSColor(white: 0.82, alpha: 1) : NSColor(hue: hue / 360, saturation: 0.62, brightness: 0.95, alpha: 1)
    }
    /// Fundo da etiqueta na faixa do roteiro.
    var flagFill: NSColor {
        hue < 0 ? NSColor(white: 0.30, alpha: 1) : NSColor(hue: hue / 360, saturation: 0.55, brightness: 0.40, alpha: 1)
    }
    /// Fundo da etiqueta da anotação atual (a última que já aconteceu).
    var flagBright: NSColor {
        hue < 0 ? NSColor(white: 0.45, alpha: 1) : NSColor(hue: hue / 360, saturation: 0.62, brightness: 0.60, alpha: 1)
    }
    var color: Color { Color(nsColor: nsColor) }
}

/// As músicas no tempo da timeline, na ordem em que começam.
struct ShowMap: Equatable {
    struct Span: Equatable {
        var name: String
        var color: ClipColor
        var start: Int64
        var end: Int64
        /// Como esta música entra depois da anterior ("corte", "crossfade 3.0 s", "pausa 3.0 s").
        var transitionIn: String
    }

    struct Note: Equatable {
        var time: Int64
        var kind: NoteKind
        /// Nome da situação (nil quando a anotação tem só o tipo).
        var situation: String?
        var text: String
        /// Para a música e espera o operador.
        var stops = false

        /// Situação e texto ("Deixa · quando a Clara sai"), ou só um deles.
        var title: String {
            switch (situation, text.isEmpty) {
            case (let s?, true): return s
            case (let s?, false): return "\(s) · \(text)"
            case (nil, true): return "(sem texto)"
            case (nil, false): return text
            }
        }
    }

    var spans: [Span] = []
    /// Anotações do roteiro em ordem de tempo.
    var notes: [Note] = []
    /// Onde a reprodução parou numa parada do roteiro, esperando o operador.
    var waitingAt: Int64?
    var duration: Int64 = 0
    var rate: Double = 48_000

    init() {}

    init(project p: Project, holds: Bool = true, waitingAt: Int64? = nil) {
        self.waitingAt = waitingAt
        rate = p.sampleRate
        duration = p.duration
        var list: [(Span, UUID?)] = []
        if !p.songs.isEmpty {
            for s in p.songs {
                let cs = s.clipIDs.compactMap { p.clip($0) }
                guard let a = cs.map(\.start).min(), let b = cs.map(\.end).max() else { continue }
                list.append((Span(name: s.name, color: s.color, start: a, end: b, transitionIn: ""), s.id))
            }
        } else {
            for c in p.clips {
                list.append((Span(name: c.name, color: c.color, start: c.start, end: c.end, transitionIn: ""), nil))
            }
        }
        list.sort { $0.0.start < $1.0.start }
        if p.mode == .sequence {
            for i in 1..<max(1, list.count) {
                guard let prev = list[i - 1].1 else { continue }
                let l = p.link(from: prev) ?? Link(fromSongID: prev)
                switch l.kind {
                case .cut: list[i].0.transitionIn = "corte"
                case .crossfade: list[i].0.transitionIn = String(format: "crossfade %.1f s", l.duration)
                case .pause: list[i].0.transitionIn = String(format: "após pausa %.1f s", l.duration)
                }
            }
        }
        spans = list.map(\.0)
        notes = p.timedNotes().map { Note(time: $0.time, kind: $0.note.kind, situation: p.noteTag($0.note.tag)?.name, text: $0.note.text,
                                          stops: holds && p.noteStops($0.note)) }
    }

    func seconds(_ s: Int64) -> Double { Double(s) / rate }

    /// A música que está soando (no crossfade, a que entrou por último).
    func current(at pos: Int64) -> Int? {
        var found: Int?
        for (i, s) in spans.enumerated() {
            if s.start > pos { break }
            if pos < s.end { found = i }
        }
        return found
    }

    func next(at pos: Int64) -> Int? { spans.firstIndex { $0.start > pos } }

    /// Fim da última música que terminou antes de `pos` (início de uma pausa).
    func previousEnd(before pos: Int64) -> Int64 {
        spans.filter { $0.end <= pos }.map(\.end).max() ?? 0
    }
}

private func clock(_ s: Double) -> String { Timecode.format(max(0, s), centis: false) }

// MARK: - Base dos quadros

class DashCard: NSView, LiveClockObserver {
    var map = ShowMap() {
        didSet { if map != oldValue { mapChanged(); needsLayout = true } }
    }
    private(set) var pos: Int64 = 0
    private let card = CALayer()
    private var texts: [CATextLayer] = []
    private static let noAnim: [String: CAAction] = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(),
                                                     "frame": NSNull(), "strokeEnd": NSNull(), "backgroundColor": NSNull(),
                                                     "strokeColor": NSNull(), "path": NSNull(), "hidden": NSNull()]

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        card.backgroundColor = NSColor(white: 0.155, alpha: 1).cgColor
        card.cornerRadius = 10
        card.borderWidth = 1
        card.borderColor = NSColor(white: 1, alpha: 0.06).cgColor
        card.actions = Self.noAnim
        layer?.addSublayer(card)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    func add<L: CALayer>(_ l: L) -> L {
        l.actions = Self.noAnim
        card.addSublayer(l)
        return l
    }

    func text(_ size: CGFloat, _ weight: NSFont.Weight = .regular, mono: Bool = false,
              color: NSColor = .white, align: CATextLayerAlignmentMode = .left) -> CATextLayer {
        let t = add(CATextLayer())
        let f = mono ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight) : NSFont.systemFont(ofSize: size, weight: weight)
        t.font = f
        t.fontSize = size
        t.foregroundColor = color.cgColor
        t.alignmentMode = align
        t.truncationMode = .end
        t.isWrapped = false
        t.contentsScale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        texts.append(t)
        return t
    }

    func set(_ t: CATextLayer, _ s: String) {
        if (t.string as? String) != s { t.string = s }
    }

    func rect(_ color: NSColor, radius: CGFloat = 0) -> CALayer {
        let l = add(CALayer())
        l.backgroundColor = color.cgColor
        l.cornerRadius = radius
        return l
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        let s = window?.backingScaleFactor ?? 2
        for t in texts { t.contentsScale = s }
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        card.frame = bounds
        place(width: bounds.width)
        refresh()
        CATransaction.commit()
    }

    private var lastMinuteStamp = -1

    func clockChanged(_ clock: TransportClock) {
        // O relógio chama 30 vezes por segundo mesmo parado: só redesenha quando a posição
        // muda ou quando vira o minuto (a previsão "termina às" anda com o relógio real).
        let stamp = Int(Date().timeIntervalSince1970 / 60)
        guard clock.position != pos || stamp != lastMinuteStamp else { return }
        lastMinuteStamp = stamp
        pos = clock.position
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        refresh()
        CATransaction.commit()
    }

    /// Posiciona as camadas (ao mudar o tamanho).
    func place(width: CGFloat) {}
    /// Atualiza valores a partir de `pos` e `map` (cada quadro do relógio).
    func refresh() {}
    func mapChanged() {}
}

/// Barra de progresso com trilho, preenchimento e marcas.
final class ProgressBar {
    let track: CALayer
    let fill: CALayer
    private var ticks: [(CALayer, CGFloat)] = []
    private var frame = CGRect.zero
    private var lastWidth: CGFloat = -1

    init(in card: DashCard, ticks marks: [CGFloat] = [], radius: CGFloat = 4) {
        track = card.rect(NSColor(white: 1, alpha: 0.09), radius: radius)
        fill = card.rect(.systemBlue, radius: radius)
        for m in marks {
            let t = card.rect(NSColor(white: 1, alpha: m == 0.5 ? 0.55 : 0.25))
            ticks.append((t, m))
        }
    }

    func place(_ r: CGRect) {
        frame = r
        track.frame = r
        for (t, m) in ticks {
            let tall: CGFloat = m == 0.5 ? 6 : 2
            t.frame = CGRect(x: (r.minX + r.width * m).rounded() - 0.5, y: r.minY - tall / 2, width: 1, height: r.height + tall)
        }
        lastWidth = -1
    }

    func set(_ fraction: Double) {
        let w = (frame.width * CGFloat(max(0, min(1, fraction)))).rounded()
        guard w != lastWidth else { return }
        lastWidth = w
        fill.frame = CGRect(x: frame.minX, y: frame.minY, width: w, height: frame.height)
    }

    func color(_ c: NSColor) { fill.backgroundColor = c.cgColor }
}

// MARK: - Música atual

final class CurrentSongCard: DashCard {
    private lazy var title = text(10, .semibold, color: .secondaryLabelColor)
    private lazy var counter = text(10, .medium, mono: true, color: .secondaryLabelColor, align: .right)
    private lazy var swatch = rect(.gray, radius: 2)
    private lazy var name = text(16, .semibold)
    private lazy var ringTrack = add(CAShapeLayer())
    private lazy var ring = add(CAShapeLayer())
    private lazy var pct = text(15, .bold, mono: true, align: .center)
    private lazy var elapsedLabel = text(9, .medium, color: .tertiaryLabelColor)
    private lazy var elapsed = text(22, .semibold, mono: true)
    private lazy var remainLabel = text(9, .medium, color: .tertiaryLabelColor)
    private lazy var remain = text(22, .semibold, mono: true, color: NSColor(red: 1, green: 0.62, blue: 0.3, alpha: 1))
    private lazy var bar = ProgressBar(in: self, ticks: [0.25, 0.5, 0.75], radius: 5)
    private lazy var lStart = text(9, color: .tertiaryLabelColor)
    private lazy var lHalf = text(9, color: .tertiaryLabelColor, align: .center)
    private lazy var lEnd = text(9, color: .tertiaryLabelColor, align: .right)
    private var lastIndex: Int? = -1
    private var lastRing: Double = -1

    static let height: CGFloat = 168

    override func place(width w: CGFloat) {
        let p: CGFloat = 12
        title.frame = CGRect(x: p, y: 10, width: 150, height: 13)
        counter.frame = CGRect(x: w - p - 90, y: 10, width: 90, height: 13)
        swatch.frame = CGRect(x: p, y: 29, width: 4, height: 18)
        name.frame = CGRect(x: p + 10, y: 27, width: w - 2 * p - 10, height: 21)
        let d: CGFloat = 68
        let ringRect = CGRect(x: p, y: 58, width: d, height: d)
        let path = CGPath(ellipseIn: ringRect.insetBy(dx: 4, dy: 4), transform: nil)
        // Começa no topo e anda no sentido horário (vista invertida em y).
        var t = CGAffineTransform(translationX: ringRect.midX, y: ringRect.midY).rotated(by: -.pi / 2).translatedBy(x: -ringRect.midX, y: -ringRect.midY)
        let rotated = path.copy(using: &t) ?? path
        for (l, c) in [(ringTrack, NSColor(white: 1, alpha: 0.09)), (ring, NSColor.systemBlue)] {
            l.path = rotated
            l.fillColor = nil
            l.lineWidth = 7
            l.lineCap = .round
            l.strokeColor = c.cgColor
        }
        ringTrack.strokeEnd = 1
        pct.frame = CGRect(x: p, y: 58 + d / 2 - 10, width: d, height: 20)
        let x = p + d + 14
        elapsedLabel.frame = CGRect(x: x, y: 58, width: w - x - p, height: 11)
        elapsed.frame = CGRect(x: x, y: 69, width: w - x - p, height: 27)
        remainLabel.frame = CGRect(x: x, y: 98, width: w - x - p, height: 11)
        remain.frame = CGRect(x: x, y: 109, width: w - x - p, height: 27)
        bar.place(CGRect(x: p, y: 142, width: w - 2 * p, height: 10))
        lStart.frame = CGRect(x: p, y: 154, width: 60, height: 11)
        lHalf.frame = CGRect(x: w / 2 - 30, y: 154, width: 60, height: 11)
        lEnd.frame = CGRect(x: w - p - 60, y: 154, width: 60, height: 11)
        set(title, "MÚSICA ATUAL")
        set(elapsedLabel, "DECORRIDO")
        set(remainLabel, "FALTA")
        set(lStart, "início")
        set(lHalf, "metade")
        set(lEnd, "fim")
        lastIndex = -1
        lastRing = -1
    }

    override func refresh() {
        let n = map.spans.count
        var fraction = 0.0
        var idx: Int?
        if let i = map.current(at: pos) {
            let s = map.spans[i]
            idx = i
            fraction = Double(pos - s.start) / Double(max(1, s.end - s.start))
            set(elapsed, clock(map.seconds(pos - s.start)))
            set(remain, "−" + clock(map.seconds(s.end - pos)))
            set(counter, "\(i + 1) / \(n)")
            set(name, s.name)
        } else if n > 0, let j = map.next(at: pos), pos > 0 {
            // Entre músicas: a pausa também anda.
            let from = map.previousEnd(before: pos)
            let to = map.spans[j].start
            fraction = Double(pos - from) / Double(max(1, to - from))
            set(elapsed, clock(map.seconds(pos - from)))
            set(remain, "−" + clock(map.seconds(to - pos)))
            set(counter, "pausa")
            set(name, "Pausa entre músicas")
        } else {
            fraction = n > 0 && pos >= map.duration ? 1 : 0
            set(elapsed, "--:--")
            set(remain, "--:--")
            set(counter, n > 0 ? "\(n) músicas" : "")
            set(name, n == 0 ? "Sem músicas" : (pos >= map.duration ? "Fim do espetáculo" : "—"))
        }
        if lastIndex != idx {
            lastIndex = idx
            let c = idx.map { map.spans[$0].color.nsColor } ?? NSColor(white: 0.5, alpha: 1)
            swatch.backgroundColor = c.cgColor
            ring.strokeColor = c.cgColor
            bar.color(c)
        }
        let f = max(0, min(1, fraction))
        if abs(f - lastRing) > 0.0005 {
            lastRing = f
            ring.strokeEnd = f
        }
        set(pct, "\(Int(f * 100))%")
        bar.set(f)
    }
}

// MARK: - A seguir

final class NextSongCard: DashCard {
    private lazy var title = text(10, .semibold, color: .secondaryLabelColor)
    private lazy var transition = text(10, .medium, color: .secondaryLabelColor, align: .right)
    private lazy var swatch = rect(.gray, radius: 2)
    private lazy var name = text(15, .semibold)
    private lazy var inLabel = text(11, .medium, color: .tertiaryLabelColor)
    private lazy var countdown = text(26, .bold, mono: true, color: NSColor(red: 1, green: 0.85, blue: 0.35, alpha: 1))
    private lazy var at = text(10, mono: true, color: .tertiaryLabelColor, align: .right)
    private lazy var bar = ProgressBar(in: self, radius: 4)
    private var lastNext: Int? = -1

    static let height: CGFloat = 116

    override func place(width w: CGFloat) {
        let p: CGFloat = 12
        title.frame = CGRect(x: p, y: 10, width: 120, height: 13)
        transition.frame = CGRect(x: w - p - 150, y: 10, width: 150, height: 13)
        swatch.frame = CGRect(x: p, y: 29, width: 4, height: 17)
        name.frame = CGRect(x: p + 10, y: 27, width: w - 2 * p - 10, height: 20)
        inLabel.frame = CGRect(x: p, y: 63, width: 24, height: 14)
        countdown.frame = CGRect(x: p + 24, y: 52, width: w - 2 * p - 24 - 90, height: 32)
        at.frame = CGRect(x: w - p - 90, y: 64, width: 90, height: 13)
        bar.place(CGRect(x: p, y: 92, width: w - 2 * p, height: 8))
        set(title, "A SEGUIR")
        set(inLabel, "em")
        lastNext = -1
    }

    override func refresh() {
        guard !map.spans.isEmpty else {
            set(name, "—"); set(countdown, "--:--"); set(at, ""); set(transition, ""); bar.set(0)
            return
        }
        let cur = map.current(at: pos)
        let from = cur.map { map.spans[$0].start } ?? map.previousEnd(before: pos)
        if let j = map.next(at: pos) {
            let s = map.spans[j]
            if lastNext != j {
                lastNext = j
                set(name, s.name)
                set(transition, s.transitionIn)
                swatch.backgroundColor = s.color.nsColor.cgColor
                bar.color(s.color.nsColor.withAlphaComponent(0.9))
            }
            set(countdown, clock(map.seconds(s.start - pos)))
            set(at, "entra em " + clock(map.seconds(s.start)))
            bar.set(Double(pos - from) / Double(max(1, s.start - from)))
        } else {
            if lastNext != nil {
                lastNext = nil
                set(name, "Fim do espetáculo")
                set(transition, "")
                swatch.backgroundColor = NSColor(white: 0.85, alpha: 1).cgColor
                bar.color(NSColor(white: 0.85, alpha: 1))
            }
            set(countdown, clock(map.seconds(map.duration - pos)))
            set(at, "termina em " + clock(map.seconds(map.duration)))
            bar.set(Double(pos - from) / Double(max(1, map.duration - from)))
        }
    }
}

// MARK: - Espetáculo inteiro

final class ShowProgressCard: DashCard {
    private lazy var title = text(10, .semibold, color: .secondaryLabelColor)
    private lazy var pct = text(10, .semibold, mono: true, color: .secondaryLabelColor, align: .right)
    private lazy var remain = text(26, .bold, mono: true)
    private lazy var remainLabel = text(9, .medium, color: .tertiaryLabelColor)
    private lazy var elapsed = text(11, mono: true, color: .secondaryLabelColor, align: .right)
    private lazy var total = text(11, mono: true, color: .secondaryLabelColor, align: .right)
    private lazy var ends = text(10, mono: true, color: .tertiaryLabelColor)
    private lazy var counter = text(10, mono: true, color: .tertiaryLabelColor, align: .right)
    private lazy var barBack = rect(NSColor(white: 1, alpha: 0.06), radius: 4)
    private lazy var dim = rect(NSColor(white: 0.155, alpha: 0.72))
    private lazy var marker = rect(.white, radius: 1)
    private var segments: [CALayer] = []
    private var barRect = CGRect.zero
    private var lastX: CGFloat = -1
    private var lastMinute = -1

    static let height: CGFloat = 128

    override func mapChanged() {
        for s in segments { s.removeFromSuperlayer() }
        segments = map.spans.map { rect($0.color.nsColor) }
        // Escurecimento e agulha por cima das faixas.
        dim.removeFromSuperlayer(); _ = add(dim)
        marker.removeFromSuperlayer(); _ = add(marker)
    }

    override func place(width w: CGFloat) {
        let p: CGFloat = 12
        title.frame = CGRect(x: p, y: 10, width: 120, height: 13)
        pct.frame = CGRect(x: w - p - 80, y: 10, width: 80, height: 13)
        remain.frame = CGRect(x: p, y: 26, width: 150, height: 32)
        remainLabel.frame = CGRect(x: p, y: 58, width: 150, height: 11)
        elapsed.frame = CGRect(x: w - p - 130, y: 31, width: 130, height: 14)
        total.frame = CGRect(x: w - p - 130, y: 47, width: 130, height: 14)
        barRect = CGRect(x: p, y: 78, width: w - 2 * p, height: 18)
        barBack.frame = barRect
        ends.frame = CGRect(x: p, y: 104, width: 150, height: 13)
        counter.frame = CGRect(x: w - p - 120, y: 104, width: 120, height: 13)
        set(title, "ESPETÁCULO")
        set(remainLabel, "FALTA PARA TERMINAR")
        if segments.count != map.spans.count { mapChanged() }
        let dur = Double(max(1, map.duration))
        for (i, s) in map.spans.enumerated() where i < segments.count {
            let x0 = barRect.minX + barRect.width * CGFloat(Double(s.start) / dur)
            let x1 = barRect.minX + barRect.width * CGFloat(Double(s.end) / dur)
            segments[i].frame = CGRect(x: x0.rounded(), y: barRect.minY, width: max(1, (x1 - x0).rounded() - 1), height: barRect.height)
        }
        lastX = -1
        lastMinute = -1
    }

    override func refresh() {
        let dur = max(1, map.duration)
        let f = Double(min(max(0, pos), dur)) / Double(dur)
        set(remain, clock(map.seconds(max(0, map.duration - pos))))
        set(elapsed, "decorrido " + clock(map.seconds(pos)))
        set(total, "total " + clock(map.seconds(map.duration)))
        set(pct, "\(Int(f * 100))% concluído")
        let n = map.spans.count
        if let i = map.current(at: pos) {
            set(counter, "música \(i + 1) de \(n)")
        } else if let j = map.next(at: pos) {
            set(counter, j == 0 ? "\(n) músicas" : "antes da \(j + 1) de \(n)")
        } else {
            set(counter, n > 0 ? "fim" : "")
        }
        // Previsão de término no relógio de verdade (muda de minuto em minuto).
        let left = map.seconds(max(0, map.duration - pos))
        let endDate = Date().addingTimeInterval(left)
        let minute = Int(endDate.timeIntervalSince1970 / 60)
        if minute != lastMinute {
            lastMinute = minute
            let fmt = DateFormatter()
            fmt.dateFormat = "HH:mm"
            set(ends, n > 0 ? "termina às \(fmt.string(from: endDate))" : "")
        }
        let x = (barRect.minX + barRect.width * CGFloat(f)).rounded()
        if x != lastX {
            lastX = x
            dim.frame = CGRect(x: x, y: barRect.minY, width: barRect.maxX - x, height: barRect.height)
            marker.frame = CGRect(x: x - 1, y: barRect.minY - 4, width: 2, height: barRect.height + 8)
        }
    }
}

// MARK: - Roteiro

/// Próxima anotação do roteiro em grande, com a contagem e a barra desde a anterior.
final class NotesCard: DashCard {
    private lazy var title = text(10, .semibold, color: .secondaryLabelColor)
    private lazy var counter = text(10, .medium, mono: true, color: .secondaryLabelColor, align: .right)
    private lazy var chip = rect(.gray, radius: 3)
    private lazy var chipText = text(9, .bold, color: .black, align: .center)
    private lazy var name = text(15, .semibold)
    private lazy var inLabel = text(11, .medium, color: .tertiaryLabelColor)
    private lazy var countdown = text(26, .bold, mono: true)
    private lazy var at = text(10, mono: true, color: .tertiaryLabelColor, align: .right)
    private lazy var bar = ProgressBar(in: self, radius: 4)
    private lazy var now = text(10, color: .secondaryLabelColor)
    private var lastNext: Int? = -2
    private var lastCur: Int? = -2
    private var lastWaiting: Int64?? = nil
    private var width: CGFloat = 0

    static let height: CGFloat = 132

    override func mapChanged() { lastNext = -2; lastCur = -2; lastWaiting = nil }

    override func place(width w: CGFloat) {
        width = w
        let p: CGFloat = 12
        title.frame = CGRect(x: p, y: 10, width: 120, height: 13)
        counter.frame = CGRect(x: w - p - 120, y: 10, width: 120, height: 13)
        inLabel.frame = CGRect(x: p, y: 63, width: 24, height: 14)
        countdown.frame = CGRect(x: p + 24, y: 52, width: w - 2 * p - 24 - 104, height: 32)
        at.frame = CGRect(x: w - p - 104, y: 64, width: 104, height: 13)
        bar.place(CGRect(x: p, y: 92, width: w - 2 * p, height: 8))
        now.frame = CGRect(x: p, y: 108, width: w - 2 * p, height: 14)
        set(title, "ROTEIRO")
        lastWaiting = nil
        set(inLabel, "em")
        lastNext = -2
        lastCur = -2
    }


    private func showKind(_ k: NoteKind?) {
        let p: CGFloat = 12
        guard let k, k != .geral else {
            chip.isHidden = true
            chipText.isHidden = true
            name.frame = CGRect(x: p, y: 27, width: width - 2 * p, height: 20)
            return
        }
        let s = k.label.uppercased()
        let w = (s as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 9, weight: .bold)]).width + 12
        chip.isHidden = false
        chipText.isHidden = false
        chip.backgroundColor = k.nsColor.cgColor
        chip.frame = CGRect(x: p, y: 30, width: w, height: 15)
        chipText.frame = CGRect(x: p, y: 31.5, width: w, height: 12)
        set(chipText, s)
        name.frame = CGRect(x: p + w + 8, y: 27, width: width - 2 * p - w - 8, height: 20)
    }

    override func refresh() {
        let notes = map.notes
        guard !notes.isEmpty else {
            if lastNext != -1 {
                lastNext = -1
                showKind(nil)
                set(name, "Sem anotações")
                set(counter, "")
                set(countdown, "--:--")
                set(at, "")
                set(now, "Faixa Roteiro: duplo clique, ou ⌥⌘N na agulha.")
                bar.set(0)
            }
            return
        }
        var cur: Int?
        var nxt: Int?
        for (i, n) in notes.enumerated() {
            if n.time <= pos { cur = i } else { nxt = i; break }
        }
        // Parado numa parada do roteiro: o quadro vira o aviso de espera.
        if let w = map.waitingAt, let c = notes.lastIndex(where: { $0.time == w }) {
            if lastWaiting != .some(w) {
                lastWaiting = .some(w)
                lastNext = -2
                lastCur = -2
                let n = notes[c]
                showKind(n.kind)
                set(name, n.title)
                set(counter, "\(c + 1) de \(notes.count)")
                set(inLabel, "")
                set(countdown, "ESPERA")
                countdown.foregroundColor = NSColor.systemOrange.cgColor
                set(at, "espaço continua")
                bar.color(NSColor.systemOrange)
                bar.set(1)
                set(now, nxt.map { "depois: " + (notes[$0].stops ? "⏸ " : "") + notes[$0].title } ?? "última anotação do roteiro")
            }
            return
        }
        if lastWaiting != nil {
            lastWaiting = nil
            set(inLabel, "em")
        }
        if lastCur != cur {
            lastCur = cur
            if let c = cur {
                let n = notes[c]
                set(now, "agora: " + (n.situation == nil && n.kind != .geral ? n.kind.label.uppercased() + " · " : "") + n.title)
            } else {
                set(now, "antes da primeira anotação")
            }
        }
        let from = cur.map { notes[$0].time } ?? 0
        if let j = nxt {
            let n = notes[j]
            if lastNext != j {
                lastNext = j
                showKind(n.kind)
                set(name, n.title)
                set(counter, "\(j + 1) de \(notes.count)")
                countdown.foregroundColor = (n.kind == .geral ? NSColor(red: 1, green: 0.85, blue: 0.35, alpha: 1) : n.kind.nsColor).cgColor
                bar.color(n.kind.nsColor.withAlphaComponent(0.9))
                set(at, (n.stops ? "⏸ " : "") + "às " + clock(map.seconds(n.time)))
            }
            set(countdown, clock(map.seconds(n.time - pos)))
            bar.set(Double(pos - from) / Double(max(1, n.time - from)))
        } else if lastNext != nil {
            lastNext = nil
            showKind(nil)
            set(name, "Roteiro concluído")
            set(counter, "\(notes.count) de \(notes.count)")
            set(countdown, "--:--")
            set(at, "")
            bar.color(NSColor(white: 0.85, alpha: 1))
            bar.set(1)
        }
    }
}

// MARK: - SwiftUI

struct DashCardView<V: DashCard>: NSViewRepresentable {
    let clock: TransportClock
    let map: ShowMap
    let make: () -> V

    func makeNSView(context: Context) -> V {
        let v = make()
        v.map = map
        clock.addObserver(v)
        v.clockChanged(clock)
        return v
    }

    func updateNSView(_ v: V, context: Context) {
        v.map = map
        v.clockChanged(clock)
    }
}

struct ShowDashboard: View {
    @EnvironmentObject var model: AppModel
    @AppStorage(DashboardPrefs.panel) private var panelOn = true
    @AppStorage(DashboardPrefs.current) private var showCurrent = true
    @AppStorage(DashboardPrefs.next) private var showNext = true
    @AppStorage(DashboardPrefs.show) private var showShow = true
    @AppStorage(DashboardPrefs.notes) private var showNotes = true

    var body: some View {
        let map = ShowMap(project: model.project, holds: model.holdsEnabled,
                          waitingAt: model.transport == .waiting ? model.engine.heldAt : nil)
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Andamento").font(.headline)
                Spacer()
                Menu {
                    Toggle("Música atual", isOn: $showCurrent)
                    Toggle("A seguir", isOn: $showNext)
                    Toggle("Espetáculo", isOn: $showShow)
                    Toggle("Roteiro", isOn: $showNotes)
                    Divider()
                    Button("Ocultar painel (⌥⌘P)") { panelOn = false }
                } label: {
                    Image(systemName: "slider.horizontal.3")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Escolher os quadros do painel")
            }
            if showCurrent {
                DashCardView(clock: model.clock, map: map) { CurrentSongCard(frame: .zero) }
                    .frame(height: CurrentSongCard.height)
            }
            if showNext {
                DashCardView(clock: model.clock, map: map) { NextSongCard(frame: .zero) }
                    .frame(height: NextSongCard.height)
            }
            if showShow {
                DashCardView(clock: model.clock, map: map) { ShowProgressCard(frame: .zero) }
                    .frame(height: ShowProgressCard.height)
            }
            if showNotes {
                DashCardView(clock: model.clock, map: map) { NotesCard(frame: .zero) }
                    .frame(height: NotesCard.height)
            }
            if !showCurrent && !showNext && !showShow && !showNotes {
                Text("Nenhum quadro escolhido. Use o botão ao lado de \"Andamento\".")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
