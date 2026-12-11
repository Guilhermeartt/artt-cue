import AppKit
import SwiftUI
import PlayerCore

/// Cores da interface (superfície escura discreta; foco em ondas, agulha e transições).
enum Palette {
    static let background = NSColor(calibratedWhite: 0.105, alpha: 1)
    static let laneA = NSColor(calibratedWhite: 0.13, alpha: 1)
    static let laneB = NSColor(calibratedWhite: 0.115, alpha: 1)
    static let header = NSColor(calibratedWhite: 0.16, alpha: 1)
    static let ruler = NSColor(calibratedRed: 0.20, green: 0.22, blue: 0.27, alpha: 1)
    static let rulerEdge = NSColor(calibratedRed: 0.98, green: 0.62, blue: 0.20, alpha: 1)
    static let overview = NSColor(calibratedWhite: 0.075, alpha: 1)
    static let text = NSColor(calibratedWhite: 0.92, alpha: 1)
    static let dim = NSColor(calibratedWhite: 0.62, alpha: 1)
    static let grid = NSColor(calibratedWhite: 1, alpha: 0.05)
    static let playhead = NSColor(calibratedRed: 1.0, green: 0.30, blue: 0.24, alpha: 1)
    static let ghost = NSColor(calibratedRed: 1.0, green: 0.85, blue: 0.35, alpha: 1)
    static let cue = NSColor(calibratedRed: 0.25, green: 0.82, blue: 1.0, alpha: 1)
    static let envelope = NSColor(calibratedRed: 1.0, green: 0.86, blue: 0.25, alpha: 1)
    static let notesLane = NSColor(calibratedWhite: 0.095, alpha: 1)
    static let notesStrip = NSColor(calibratedWhite: 0.06, alpha: 1)

    static func clipFill(_ c: ClipColor) -> NSColor {
        c == .cinza ? NSColor(calibratedWhite: 0.28, alpha: 1)
            : NSColor(calibratedHue: CGFloat(c.hue / 360), saturation: 0.55, brightness: 0.36, alpha: 1)
    }
    static func clipTitle(_ c: ClipColor) -> NSColor {
        c == .cinza ? NSColor(calibratedWhite: 0.4, alpha: 1)
            : NSColor(calibratedHue: CGFloat(c.hue / 360), saturation: 0.62, brightness: 0.58, alpha: 1)
    }
    static func wave(_ c: ClipColor) -> NSColor {
        c == .cinza ? NSColor(calibratedWhite: 0.85, alpha: 1)
            : NSColor(calibratedHue: CGFloat(c.hue / 360), saturation: 0.30, brightness: 0.97, alpha: 1)
    }
}

struct TimelineRepresentable: NSViewRepresentable {
    let model: AppModel

    func makeNSView(context: Context) -> TimelineNSView {
        let v = TimelineNSView()
        v.model = model
        model.timeline = v
        return v
    }

    func updateNSView(_ nsView: TimelineNSView, context: Context) {
        nsView.needsDisplay = true
    }
}

/// Marco de navegação: início de uma música (ou de um clipe, quando a sessão não tem músicas).
struct TimelineMarker {
    let sec: Double
    let number: Int
    let name: String
    let color: ClipColor
}

final class TimelineNSView: NSView {
    weak var model: AppModel?

    // Geometria
    let rulerHeight: CGFloat = 46
    let overviewHeight: CGFloat = 30
    /// Faixa do roteiro (anotações no tempo), entre as trilhas e a vista geral: no mínimo esta
    /// altura; ocupa todo o espaço que as trilhas deixam livre.
    let notesLaneHeight: CGFloat = 112
    /// Legenda (anotação atual e próxima): maior quando a faixa tem altura de sobra.
    var notesStripHeight: CGFloat { notesHeight >= 220 ? 44 : 28 }
    let headerWidth: CGFloat = 150
    private(set) var trackHeight: CGFloat = 116
    let titleHeight: CGFloat = 18
    let snapDistance: CGFloat = 8

    // Enquadramento visual (independente do transporte)
    private(set) var pxPerSec: CGFloat = 12
    private(set) var scrollSec: Double = 0
    private(set) var scrollY: CGFloat = 0

    // Gestos
    private var rulerDrag = false
    private var rulerCancelled = false
    private var cueDrag = false
    var isRulerDragging: Bool { rulerDrag }
    private var ghostSec: Double?
    private var ghostSnap: String?
    private var overviewDrag = false
    private var draggingPoint: (clip: UUID, point: UUID)?
    private var linkRects: [(UUID, NSRect)] = []
    // Roteiro
    private var noteRects: [(UUID, NSRect)] = []
    private var addNoteRect = NSRect.zero
    private var timedNotes: [(note: ShowNote, time: Int64)] = []
    private var currentNoteID: UUID?
    private var noteDrag: (id: UUID, grabDX: CGFloat, startX: CGFloat, began: Bool)?
    private var noteDragLabel: String?
    private let noteNowText = CATextLayer()
    private let noteNextText = CATextLayer()

    private let playheadLayer = CALayer()
    private let playheadHead = CAShapeLayer()
    private let overviewHead = CALayer()
    private let hoverLine = CALayer()
    private let hoverText = CATextLayer()
    private let edgeBadge = CATextLayer()
    private let cueLayer = CALayer()
    private let cueTag = CATextLayer()
    private let overviewCue = CALayer()
    private var trackingArea: NSTrackingArea?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    private var needsTrackFit = true

    /// Com a janela em segundo plano, o primeiro clique já navega e seleciona;
    /// na régua ele só ativa a janela, para nenhum salto acontecer sem intenção.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        guard let e = event else { return false }
        return convert(e.locationInWindow, from: nil).y >= rulerHeight
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = Palette.background.cgColor
        playheadLayer.backgroundColor = Palette.playhead.cgColor
        playheadLayer.zPosition = 10
        let tri = CGMutablePath()
        tri.move(to: CGPoint(x: -7, y: 0))
        tri.addLine(to: CGPoint(x: 7, y: 0))
        tri.addLine(to: CGPoint(x: 0, y: 10))
        tri.closeSubpath()
        playheadHead.path = tri
        playheadHead.fillColor = Palette.playhead.cgColor
        playheadHead.zPosition = 11
        overviewHead.backgroundColor = Palette.playhead.cgColor
        overviewHead.zPosition = 12

        hoverLine.backgroundColor = NSColor(calibratedWhite: 1, alpha: 0.55).cgColor
        hoverLine.zPosition = 13
        hoverLine.isHidden = true
        for t in [hoverText, edgeBadge] {
            t.fontSize = 11
            t.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
            t.alignmentMode = .center
            t.cornerRadius = 4
            t.zPosition = 14
            t.isHidden = true
        }
        hoverText.foregroundColor = NSColor.white.cgColor
        hoverText.backgroundColor = NSColor(calibratedWhite: 0, alpha: 0.75).cgColor
        edgeBadge.foregroundColor = NSColor.black.cgColor
        edgeBadge.backgroundColor = Palette.playhead.withAlphaComponent(0.95).cgColor
        cueLayer.backgroundColor = Palette.cue.withAlphaComponent(0.9).cgColor
        cueLayer.zPosition = 9
        overviewCue.backgroundColor = Palette.cue.cgColor
        overviewCue.zPosition = 12
        cueTag.font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .bold)
        cueTag.fontSize = 10
        cueTag.foregroundColor = NSColor.black.cgColor
        cueTag.backgroundColor = Palette.cue.cgColor
        cueTag.cornerRadius = 3
        cueTag.alignmentMode = .center
        cueTag.zPosition = 11
        for l in [cueLayer, cueTag, overviewCue] { l.isHidden = true }
        for t in [noteNowText, noteNextText] {
            t.isWrapped = false
            t.truncationMode = .end
            t.zPosition = 8
            t.isHidden = true
            t.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "hidden": NSNull()]
            layer?.addSublayer(t)
        }
        noteNextText.alignmentMode = .right
        for l in [playheadLayer, playheadHead, overviewHead, hoverLine, hoverText, edgeBadge, cueLayer, cueTag, overviewCue] {
            layer?.addSublayer(l)
        }
        dropLine.backgroundColor = NSColor.systemYellow.cgColor
        dropLine.zPosition = 15
        dropText.fontSize = 11
        dropText.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        dropText.foregroundColor = NSColor.black.cgColor
        dropText.backgroundColor = NSColor.systemYellow.cgColor
        dropText.cornerRadius = 4
        dropText.alignmentMode = .center
        dropText.zPosition = 16
        for l in [dropLine, dropText] {
            l.isHidden = true
            l.actions = ["position": NSNull(), "bounds": NSNull(), "hidden": NSNull(), "contents": NSNull()]
            layer?.addSublayer(l)
        }
        registerForDraggedTypes([.string, listReorderType])
    }

    // MARK: Soltar música da lista Sequência

    private let dropLine = CALayer()
    private let dropText = CATextLayer()

    private func draggedSongID(_ info: NSDraggingInfo) -> UUID? {
        songID(in: info.draggingPasteboard)
    }

    /// Música que a área de arraste carrega (nil se o arraste não veio da lista Sequência).
    func songID(in pb: NSPasteboard) -> UUID? {
        if let str = pb.string(forType: .string), str.hasPrefix(songDragPrefix) {
            return UUID(uuidString: String(str.dropFirst(songDragPrefix.count)))
        }
        // macOS 13: a lista do SwiftUI põe no texto só o índice da linha ({"indexes":[n]}), não
        // o identificador. Vale então a linha indicada; sem isso, a música que começou o arraste.
        guard pb.types?.contains(listReorderType) == true, let m = model else { return nil }
        if let d = pb.string(forType: .string)?.data(using: .utf8),
           let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
           let i = (o["indexes"] as? [Int])?.first, m.project.songs.indices.contains(i) {
            return m.project.songs[i].id
        }
        return m.draggedSong.flatMap { m.project.song($0)?.id }
    }

    private func updateDropMarker(_ info: NSDraggingInfo) -> NSDragOperation {
        guard draggedSongID(info) != nil else { hideDropMarker(); return [] }
        let p = convert(info.draggingLocation, from: nil)
        // Só nas trilhas: régua, roteiro e vista geral não recebem música.
        guard p.y >= rulerHeight, p.y < tracksBottom else { hideDropMarker(); return [] }
        // Perto das bordas a vista anda sozinha, para alcançar um ponto fora da tela.
        let edge: CGFloat = 48
        if p.x > bounds.width - edge { pan(seconds: visibleSeconds * 0.04) }
        else if p.x < headerWidth + edge, p.x >= headerWidth, scrollSec > 0 { pan(seconds: -visibleSeconds * 0.04) }
        return showDropMarker(at: p) ? .copy : []
    }

    @discardableResult
    func showDropMarker(at p: NSPoint) -> Bool {
        guard let m = model else { return false }
        let pv = m.dropPreview(atSeconds: max(0, sec(p.x)))
        let x = self.x(pv.time).rounded()
        dropLine.frame = CGRect(x: x - 1.5, y: rulerHeight, width: 3, height: max(0, tracksBottom - rulerHeight))
        dropText.string = "  ⤓ \(pv.text)  "
        dropText.contentsScale = window?.backingScaleFactor ?? 2
        let w = (pv.text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 11, weight: .semibold)]).width + 34
        dropText.frame = CGRect(x: min(max(headerWidth, x - w / 2), bounds.width - w), y: rulerHeight + 4, width: w, height: 18)
        dropLine.isHidden = false
        dropText.isHidden = false
        return true
    }

    private func hideDropMarker() {
        dropLine.isHidden = true
        dropText.isHidden = true
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { updateDropMarker(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { updateDropMarker(sender) }
    override func draggingExited(_ sender: NSDraggingInfo?) { hideDropMarker() }
    override func draggingEnded(_ sender: NSDraggingInfo) { hideDropMarker() }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        hideDropMarker()
        guard let m = model, let id = draggedSongID(sender) else { return false }
        let p = convert(sender.draggingLocation, from: nil)
        guard p.y >= rulerHeight, p.y < tracksBottom else { return false }
        m.dropSong(id, atSeconds: max(0, sec(p.x)))
        return true
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        let scale = window?.backingScaleFactor ?? 2
        hoverText.contentsScale = scale
        edgeBadge.contentsScale = scale
        cueTag.contentsScale = scale
        noteNowText.contentsScale = scale
        noteNextText.contentsScale = scale
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = trackingArea { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(t)
        trackingArea = t
    }

    private var project: Project? { model?.project }
    private var sampleRate: Double { project?.sampleRate ?? 48_000 }

    // MARK: Conversões

    func x(_ sec: Double) -> CGFloat { headerWidth + CGFloat(sec - scrollSec) * pxPerSec }
    func sec(_ x: CGFloat) -> Double { scrollSec + Double((x - headerWidth) / pxPerSec) }
    func laneTop(_ i: Int) -> CGFloat { rulerHeight + CGFloat(i) * trackHeight - scrollY }
    var contentWidth: CGFloat { max(1, bounds.width - headerWidth) }
    var visibleSeconds: Double { Double(contentWidth / pxPerSec) }
    var overviewTop: CGFloat { bounds.height - overviewHeight }
    var notesHeight: CGFloat {
        guard model?.showNotesLane == true else { return 0 }
        // +20: a mesma folga de clampScroll e da roda comum (trilhas "cabem" na altura).
        let tracksH = CGFloat(project?.tracks.count ?? 0) * trackHeight + 20
        return max(notesLaneHeight, floor(overviewTop - rulerHeight - tracksH))
    }
    var notesTop: CGFloat { overviewTop - notesHeight }
    /// Base da área das trilhas (acima do roteiro e da vista geral).
    var tracksBottom: CGFloat { notesTop }
    var tracksAreaHeight: CGFloat { max(1, tracksBottom - rulerHeight) }
    var totalSeconds: Double { project.map { $0.seconds($0.duration) } ?? 0 }

    /// Escala da vista geral: o espetáculo inteiro na largura disponível.
    var overviewScale: CGFloat { contentWidth / CGFloat(max(totalSeconds * 1.02, 1)) }

    /// Escala do envelope: +12 dB no topo, −48 dB na base; abaixo disso, silêncio.
    func envY(_ db: Double, top: CGFloat, height: CGFloat) -> CGFloat {
        let clamped = max(-48, min(12, db))
        return top + height * CGFloat((12 - clamped) / 60)
    }

    func envDB(_ y: CGFloat, top: CGFloat, height: CGFloat) -> Double {
        let f = Double((y - top) / max(1, height))
        let db = 12 - f * 60
        return db <= -47.5 ? Gain.silenceDB : min(12, db)
    }

    // MARK: Marcos (músicas)

    func markers() -> [TimelineMarker] {
        guard let p = project else { return [] }
        if !p.songs.isEmpty {
            var out: [TimelineMarker] = []
            for (i, s) in p.songs.enumerated() {
                guard let start = s.clipIDs.compactMap({ p.clip($0)?.start }).min() else { continue }
                out.append(TimelineMarker(sec: p.seconds(start), number: i + 1, name: s.name, color: s.color))
            }
            return out.sorted { $0.sec < $1.sec }
        }
        return []
    }

    /// Pontos de encaixe do gesto na régua: músicas (ou clipes), início e fim.
    private func snapTargets() -> [(sec: Double, label: String)] {
        guard let p = project else { return [] }
        var t: [(Double, String)] = [(0, "início do espetáculo")]
        let ms = markers()
        if !ms.isEmpty {
            t += ms.map { ($0.sec, "início de \($0.number) · \($0.name)") }
        } else {
            var seen = Set<Int64>()
            for c in p.clips.sorted(by: { $0.start < $1.start }) where seen.insert(c.start).inserted {
                t.append((p.seconds(c.start), "início de \(c.name)"))
            }
        }
        if p.duration > 0 { t.append((p.seconds(p.duration), "fim do espetáculo")) }
        return t
    }

    private func setGhost(_ s: Double, free: Bool) {
        let r = snapped(s, free: free)
        ghostSec = r.0
        ghostSnap = r.1
    }

    private func snapped(_ s: Double, free: Bool) -> (Double, String?) {
        let clampedS = max(0, min(s, totalSeconds))
        guard !free else { return (clampedS, nil) }
        var best: (Double, String)?
        var bestDist = snapDistance
        for t in snapTargets() {
            let d = abs(x(t.sec) - x(clampedS))
            if d <= bestDist { bestDist = d; best = (t.sec, t.label) }
        }
        return best.map { ($0.0, $0.1) } ?? (clampedS, nil)
    }

    // MARK: Atualizações vindas do modelo

    func projectDidChange() {
        rebuildNoteCache()
        clampScroll()
        needsDisplay = true
        updatePlayhead(force: true)
    }

    /// Roteiro alterado (sem mudança no som).
    func notesDidChange() {
        rebuildNoteCache()
        needsDisplay = true
        updatePlayhead(force: true)
    }

    func notesLaneChanged() {
        fitTracks()
        clampScroll()
        needsDisplay = true
        updatePlayhead(force: true)
    }

    private func rebuildNoteCache() {
        timedNotes = project?.timedNotes() ?? []
        lastStripKey = ""
    }

    func zoomToFit() {
        guard let p = project, p.duration > 0 else { return }
        let total = p.seconds(p.duration)
        pxPerSec = max(0.2, min(2000, contentWidth / CGFloat(total * 1.04)))
        scrollSec = 0
        fitTracks()
        needsDisplay = true
        updatePlayhead(force: true)
    }

    /// Ajusta a altura das trilhas para caberem na janela (com limites de legibilidade).
    func fitTracks() {
        guard bounds.height > 200 else { needsTrackFit = true; return }
        needsTrackFit = false
        let n = CGFloat(max(1, project?.tracks.count ?? 1))
        let lane: CGFloat = model?.showNotesLane == true ? notesLaneHeight : 0
        trackHeight = max(64, min(200, floor((overviewTop - rulerHeight - lane - 4) / n)))
        scrollY = 0
        needsDisplay = true
    }

    func changeTrackHeight(by factor: CGFloat) {
        trackHeight = max(48, min(260, (trackHeight * factor).rounded()))
        clampScroll()
        needsDisplay = true
        updatePlayhead(force: true)
    }

    /// Enquadra um intervalo (em segundos) com uma pequena margem.
    func frame(from a: Double, to b: Double) {
        let len = max(0.5, b - a)
        pxPerSec = max(0.2, min(2000, contentWidth / CGFloat(len * 1.1)))
        scrollSec = a - len * 0.05
        clampScroll()
        needsDisplay = true
        updatePlayhead(force: true)
    }

    func reveal(seconds s: Double) {
        if s < scrollSec || s > scrollSec + visibleSeconds * 0.9 {
            scrollSec = max(0, s - visibleSeconds * 0.1)
            needsDisplay = true
        }
        updatePlayhead(force: true)
    }

    func revealPlayhead(center: Bool) {
        guard let m = model else { return }
        let s = m.project.seconds(m.clock.position)
        scrollSec = max(0, center ? s - visibleSeconds / 2 : s - visibleSeconds * 0.1)
        needsDisplay = true
        updatePlayhead(force: true)
    }

    /// Clique da roda do controle apertada e girada pelo Bluetooth (ControllerHID): anda a vista na horizontal, como
    /// a roda comum quando as faixas cabem na altura. `points` > 0 leva para o fim do espetáculo.
    func nudge(points: CGFloat) {
        scrollSec += Double(points / pxPerSec)
        clampScroll()
        needsDisplay = true
        updatePlayhead(force: true)
    }

    /// Move só a vista (nunca a reprodução).
    func pan(seconds d: Double) {
        scrollSec += d
        clampScroll()
        needsDisplay = true
        updatePlayhead(force: true)
    }

    func showViewAt(seconds s: Double) {
        scrollSec = s - visibleSeconds * 0.1
        clampScroll()
        needsDisplay = true
        updatePlayhead(force: true)
    }

    /// Vista na música anterior/seguinte em relação ao início da vista atual.
    func jumpViewToMarker(forward: Bool) {
        let ms = markers().map(\.sec)
        let targets = ms.isEmpty ? snapTargets().map(\.sec) : ms
        let ref = scrollSec + visibleSeconds * 0.1
        let next = forward ? targets.first { $0 > ref + 0.01 } : targets.last { $0 < ref - 0.01 }
        if let n = next { showViewAt(seconds: n) } else { NSSound.beep() }
    }

    private func clampScroll() {
        let total = totalSeconds
        let maxSec = max(0, total - visibleSeconds * 0.5)
        scrollSec = min(max(scrollSec, -visibleSeconds * 0.05), maxSec)
        let contentH = CGFloat(project?.tracks.count ?? 0) * trackHeight
        let maxY = max(0, contentH - tracksAreaHeight + 20)
        scrollY = min(maxY, max(0, scrollY))
    }

    private var lastPlayheadX: CGFloat = -1
    private var lastBadge = ""

    func updatePlayhead(force: Bool = false) {
        guard let m = model else { return }
        updateNoteStrip(m)
        let s = m.project.seconds(m.clock.position)
        if m.follow && m.isPlaying {
            // Acompanhamento por página: só redesenha o conteúdo ao virar a página.
            let px = x(s)
            if px > headerWidth + contentWidth * 0.92 || px < headerWidth {
                scrollSec = max(0, s - visibleSeconds * 0.08)
                needsDisplay = true
            }
        }
        let px = x(s)
        if !force && abs(px - lastPlayheadX) < 0.25 { return }
        lastPlayheadX = px
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let visible = px >= headerWidth - 1 && px <= bounds.width + 1
        playheadLayer.isHidden = !visible
        playheadHead.isHidden = !visible
        playheadLayer.frame = CGRect(x: px - 1, y: 0, width: 2, height: overviewTop)
        playheadHead.position = CGPoint(x: px, y: rulerHeight - 10)
        overviewHead.frame = CGRect(x: headerWidth + CGFloat(s) * overviewScale - 1, y: overviewTop + 1, width: 2, height: overviewHeight - 1)
        overviewHead.isHidden = m.project.clips.isEmpty

        // Agulha fora da vista: indicador na borda, que reenquadra ao clicar.
        if visible || m.project.clips.isEmpty {
            edgeBadge.isHidden = true
        } else {
            let right = px > bounds.width
            let label = right ? "agulha \(Timecode.format(s, centis: false)) ▶" : "◀ agulha \(Timecode.format(s, centis: false))"
            if label != lastBadge {
                edgeBadge.string = label
                lastBadge = label
            }
            let w: CGFloat = 128
            edgeBadge.frame = CGRect(x: right ? bounds.width - w - 6 : headerWidth + 6, y: rulerHeight + 6, width: w, height: 18)
            edgeBadge.isHidden = false
        }
        updateCueLayers(m)
        CATransaction.commit()
    }

    private var lastCueText = ""

    /// Agulha B: linha azul nas trilhas, etiqueta "B" na régua e marca na vista geral.
    private func updateCueLayers(_ m: AppModel) {
        guard let c = m.cue else {
            cueLayer.isHidden = true; cueTag.isHidden = true; overviewCue.isHidden = true
            return
        }
        let s = m.project.seconds(c)
        let cx = x(s)
        let visible = cx >= headerWidth - 1 && cx <= bounds.width + 1
        cueLayer.isHidden = !visible
        cueTag.isHidden = false
        cueLayer.frame = CGRect(x: cx - 1, y: rulerHeight - 2, width: 2, height: overviewTop - rulerHeight + 2)
        var label = "B \(Timecode.format(s, centis: false))"
        if !visible { label = cx > bounds.width ? "\(label) ▶" : "◀ \(label)" }
        if label != lastCueText { cueTag.string = label; lastCueText = label }
        let w: CGFloat = visible ? 64 : 76
        let tx = visible ? min(max(cx - w / 2, headerWidth + 2), bounds.width - w - 2)
                         : (cx > bounds.width ? bounds.width - w - 6 : headerWidth + 6)
        cueTag.frame = CGRect(x: tx, y: visible ? rulerHeight - 16 : rulerHeight + 28, width: w, height: 14)
        overviewCue.frame = CGRect(x: headerWidth + CGFloat(s) * overviewScale - 1, y: overviewTop + 1, width: 2, height: overviewHeight - 1)
        overviewCue.isHidden = false
    }

    override func layout() {
        super.layout()
        if needsTrackFit { fitTracks() }
        clampScroll()
        updatePlayhead(force: true)
    }

    // MARK: Desenho

    override func draw(_ dirtyRect: NSRect) {
        guard let p = project, let ctx = NSGraphicsContext.current?.cgContext else { return }
        Palette.background.setFill()
        bounds.fill()
        linkRects.removeAll()

        let contentRect = NSRect(x: headerWidth, y: rulerHeight, width: contentWidth, height: tracksAreaHeight)
        let ticks = tickSpacing()

        // Trilhas e clipes
        ctx.saveGState()
        ctx.clip(to: contentRect)
        for i in p.tracks.indices {
            let r = NSRect(x: headerWidth, y: laneTop(i), width: contentWidth, height: trackHeight)
            (i % 2 == 0 ? Palette.laneA : Palette.laneB).setFill()
            r.fill()
        }
        // grade
        Palette.grid.setFill()
        var t = (scrollSec / ticks.major).rounded(.down) * ticks.major
        while x(t) < bounds.width {
            NSRect(x: x(t), y: rulerHeight, width: 1, height: tracksAreaHeight).fill()
            t += ticks.major
        }
        // início das músicas: linha discreta em toda a altura
        for mk in markers() {
            Palette.clipTitle(mk.color).withAlphaComponent(0.35).setFill()
            NSRect(x: x(mk.sec), y: rulerHeight, width: 1, height: tracksAreaHeight).fill()
        }
        for c in p.clips {
            guard let lane = p.tracks.firstIndex(where: { $0.id == c.trackID }) else { continue }
            drawClip(c, lane: lane, project: p, ctx: ctx)
        }
        drawHoldLines(p)
        if p.mode == .sequence { drawLinks(p) }
        if p.clips.isEmpty { drawEmptyHint() }
        ctx.restoreGState()

        // Cabeçalhos das trilhas
        ctx.saveGState()
        ctx.clip(to: NSRect(x: 0, y: rulerHeight, width: headerWidth, height: tracksAreaHeight))
        for (i, tr) in p.tracks.enumerated() {
            let r = NSRect(x: 0, y: laneTop(i), width: headerWidth, height: trackHeight)
            Palette.header.setFill()
            r.fill()
            NSColor(calibratedWhite: 0, alpha: 0.4).setFill()
            NSRect(x: 0, y: r.maxY - 1, width: headerWidth, height: 1).fill()
            text(tr.name, at: NSPoint(x: 10, y: r.minY + 8), size: 12, weight: .semibold, color: Palette.text, maxWidth: headerWidth - 16)
            var flags: [String] = []
            if tr.muted { flags.append("Mudo") }
            if tr.solo { flags.append("Solo") }
            if abs(tr.gainDB) > 0.005 { flags.append(String(format: "%+.1f dB", tr.gainDB)) }
            if !flags.isEmpty { text(flags.joined(separator: " · "), at: NSPoint(x: 10, y: r.minY + 26), size: 11, color: Palette.dim) }
        }
        NSColor(calibratedWhite: 0, alpha: 0.5).setFill()
        NSRect(x: headerWidth - 1, y: rulerHeight, width: 1, height: tracksAreaHeight).fill()
        ctx.restoreGState()

        if notesHeight > 0 { drawNotesLane(p, ticks: ticks) }
        drawRuler(p, ticks: ticks)
        drawOverview(p)

        // Destino proposto durante o gesto na régua
        if let g = ghostSec {
            let gx = x(g)
            let path = NSBezierPath()
            path.move(to: NSPoint(x: gx, y: 0))
            path.line(to: NSPoint(x: gx, y: overviewTop))
            path.setLineDash([5, 4], count: 2, phase: 0)
            path.lineWidth = 1.5
            let gc = cueDrag ? Palette.cue : Palette.ghost
            gc.setStroke()
            path.stroke()
            var label = cueDrag ? "Agulha B em \(Timecode.format(g))" : "Ir para \(Timecode.format(g))"
            if let s = ghostSnap { label += " (\(s))" }
            label += cueDrag ? "  ·  solte para preparar (não toca), Esc cancela, ⌥ sem ímã"
                             : "  ·  solte para mover a reprodução, Esc cancela, ⌥ sem ímã"
            let size = (label as NSString).size(withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)])
            let bx = min(max(gx + 6, headerWidth + 4), bounds.width - size.width - 14)
            let box = NSRect(x: bx, y: rulerHeight + 6, width: size.width + 10, height: 18)
            NSColor(calibratedWhite: 0, alpha: 0.85).setFill()
            NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4).fill()
            text(label, at: NSPoint(x: box.minX + 5, y: box.minY + 2), size: 11, color: gc, mono: true)
        }
    }

    private func tickSpacing() -> (major: Double, minor: Double) {
        let candidates: [Double] = [0.1, 0.25, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1800]
        let major = candidates.first { CGFloat($0) * pxPerSec >= 90 } ?? 3600
        return (major, major / 5)
    }

    private func drawRuler(_ p: Project, ticks: (major: Double, minor: Double)) {
        let r = NSRect(x: 0, y: 0, width: bounds.width, height: rulerHeight)
        Palette.ruler.setFill()
        r.fill()
        Palette.rulerEdge.withAlphaComponent(0.9).setFill()
        NSRect(x: 0, y: rulerHeight - 2, width: bounds.width, height: 2).fill()
        // Canto: identifica a régua como controle de posição
        NSColor(calibratedWhite: 0, alpha: 0.25).setFill()
        NSRect(x: 0, y: 0, width: headerWidth, height: rulerHeight - 2).fill()
        text("▼ RÉGUA: AGULHA A", at: NSPoint(x: 10, y: 5), size: 10, weight: .bold, color: Palette.playhead)
        text("clique move a reprodução", at: NSPoint(x: 10, y: 19), size: 9, color: Palette.dim)
        text("faixas: prepara a agulha B", at: NSPoint(x: 10, y: 30), size: 9, color: Palette.cue)

        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        ctx.clip(to: NSRect(x: headerWidth, y: 0, width: contentWidth, height: rulerHeight))
        var t = max(0, (scrollSec / ticks.minor).rounded(.down) * ticks.minor)
        let end = scrollSec + visibleSeconds
        while t <= end {
            let px = x(t)
            let isMajor = abs((t / ticks.major).rounded() * ticks.major - t) < 1e-6
            Palette.dim.withAlphaComponent(isMajor ? 0.9 : 0.45).setFill()
            NSRect(x: px, y: isMajor ? rulerHeight - 10 : rulerHeight - 6, width: 1, height: isMajor ? 8 : 4).fill()
            if isMajor {
                text(Timecode.format(t, centis: ticks.major < 1), at: NSPoint(x: px + 3, y: 2), size: 10, color: Palette.text, mono: true)
            }
            t += ticks.minor
        }
        // Marcos das músicas: número e nome, na cor da música
        let ms = markers()
        for (i, mk) in ms.enumerated() {
            let mx = x(mk.sec)
            let nextX = i + 1 < ms.count ? x(ms[i + 1].sec) : bounds.width + 400
            guard nextX >= headerWidth, mx <= bounds.width else { continue }
            Palette.clipTitle(mk.color).setFill()
            NSRect(x: mx, y: 16, width: 2, height: rulerHeight - 18).fill()
            let label = "\(mk.number) \(mk.name)"
            let font = NSFont.systemFont(ofSize: 10, weight: .semibold)
            let w = min((label as NSString).size(withAttributes: [.font: font]).width + 8, nextX - mx - 3)
            guard w > 14 else { continue }
            let tag = NSRect(x: mx + 2, y: 16, width: w, height: 14)
            NSBezierPath(roundedRect: tag, xRadius: 3, yRadius: 3).fill()
            ctx.saveGState()
            ctx.clip(to: tag)
            text(label, at: NSPoint(x: tag.minX + 4, y: tag.minY + 1), size: 10, weight: .semibold, color: .white)
            ctx.restoreGState()
        }
        // Fim do espetáculo
        if p.duration > 0 {
            let ex = x(p.seconds(p.duration))
            Palette.text.setFill()
            NSRect(x: ex, y: 0, width: 2, height: rulerHeight).fill()
            text("FIM", at: NSPoint(x: ex + 4, y: 30), size: 9, weight: .bold, color: Palette.text)
        }
        ctx.restoreGState()
    }

    /// Vista geral: o espetáculo inteiro em miniatura; arrastar move só o enquadramento.
    private func drawOverview(_ p: Project) {
        let top = overviewTop
        Palette.overview.setFill()
        NSRect(x: 0, y: top, width: bounds.width, height: overviewHeight).fill()
        NSColor(calibratedWhite: 0, alpha: 0.6).setFill()
        NSRect(x: 0, y: top, width: bounds.width, height: 1).fill()
        text("VISTA GERAL", at: NSPoint(x: 10, y: top + 3), size: 9, weight: .bold, color: Palette.dim)
        text("arraste p/ navegar", at: NSPoint(x: 10, y: top + 15), size: 9, color: Palette.dim)
        guard !p.clips.isEmpty else { return }
        let scale = overviewScale
        let n = CGFloat(max(1, p.tracks.count))
        let rowH = max(2, (overviewHeight - 6) / n)
        for c in p.clips {
            guard let lane = p.tracks.firstIndex(where: { $0.id == c.trackID }) else { continue }
            let r = NSRect(x: headerWidth + CGFloat(p.seconds(c.start)) * scale, y: top + 3 + CGFloat(lane) * rowH,
                           width: max(1, CGFloat(p.seconds(c.length)) * scale), height: max(1.5, rowH - 1))
            Palette.clipTitle(c.color).setFill()
            r.fill()
        }
        // Anotações do roteiro: marcas finas no alto da vista geral
        for (n, t) in timedNotes {
            n.kind.nsColor.setFill()
            NSRect(x: headerWidth + CGFloat(p.seconds(t)) * scale - 0.5, y: top + 1, width: 1.5, height: 6).fill()
        }
        // Janela visível
        let vx0 = headerWidth + CGFloat(max(0, scrollSec)) * scale
        let vx1 = headerWidth + CGFloat(scrollSec + visibleSeconds) * scale
        let win = NSRect(x: vx0, y: top + 1.5, width: max(4, min(bounds.width, vx1) - vx0), height: overviewHeight - 3)
        NSColor(calibratedWhite: 1, alpha: 0.10).setFill()
        win.fill()
        NSColor(calibratedWhite: 1, alpha: 0.85).setStroke()
        let path = NSBezierPath(rect: win.insetBy(dx: 0.5, dy: 0.5))
        path.lineWidth = 1
        path.stroke()
    }

    private func drawClip(_ c: Clip, lane: Int, project p: Project, ctx: CGContext) {
        let x0 = x(p.seconds(c.start)), x1 = x(p.seconds(c.end))
        guard x1 >= headerWidth, x0 <= bounds.width else { return }
        let top = laneTop(lane) + 3
        let r = NSRect(x: x0, y: top, width: max(1, x1 - x0), height: trackHeight - 6)
        guard r.maxY >= rulerHeight, r.minY <= tracksBottom else { return }
        let selected = model?.selectedClips.contains(c.id) ?? false
        let media = p.media(c.mediaID)
        let missing = media == nil || media!.frames == 0 || (model?.mediaIssues.contains { $0.mediaID == c.mediaID } ?? false)

        let shape = NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4)
        Palette.clipFill(c.color).setFill()
        shape.fill()

        // Barra de título: nome + cor nomeada (+ música)
        ctx.saveGState()
        shape.addClip()
        Palette.clipTitle(c.color).setFill()
        NSRect(x: r.minX, y: r.minY, width: r.width, height: titleHeight).fill()
        var title = c.name
        if let s = p.song(containing: c.id), s.name != c.name { title = "\(s.name) — \(c.name)" }
        if p.song(containing: c.id)?.queuedAt != nil { title = "↻ FILA  " + title }
        let visibleX = max(r.minX, headerWidth) + 6
        text("\(title)  ·  \(c.color.name)", at: NSPoint(x: visibleX, y: r.minY + 2), size: 11, weight: .semibold, color: .white)
        if !c.overrides.isEmpty && c.origin != nil && r.width > 260 {
            text("ajustado no player", at: NSPoint(x: max(visibleX, r.maxX - 120), y: r.minY + 2), size: 9, color: NSColor(calibratedWhite: 1, alpha: 0.7))
        }

        let body = NSRect(x: r.minX, y: r.minY + titleHeight, width: r.width, height: r.height - titleHeight)
        if missing {
            NSColor(calibratedRed: 0.6, green: 0.1, blue: 0.1, alpha: 0.5).setFill()
            body.fill()
            text("Mídia ausente — Projeto › Mídias", at: NSPoint(x: visibleX, y: body.midY - 7), size: 11, weight: .semibold, color: .white)
        } else if let m = media {
            drawWave(c, media: m, body: body, project: p)
        }
        drawFades(c, body: body, project: p)
        drawEnvelope(c, body: body, project: p, selected: selected)
        ctx.restoreGState()

        if selected {
            NSColor.white.setStroke()
            shape.lineWidth = 2
            shape.stroke()
        }
    }

    private func drawWave(_ c: Clip, media m: Media, body: NSRect, project p: Project) {
        guard let peaks = model?.waveforms.peaks(for: m.path) else {
            text("calculando forma de onda…", at: NSPoint(x: max(body.minX, headerWidth) + 6, y: body.midY - 6), size: 10, color: Palette.dim)
            return
        }
        let ratio = m.sampleRate / p.sampleRate
        let mid = body.midY
        let half = body.height / 2 - 3
        let xa = max(body.minX, headerWidth), xb = min(body.maxX, bounds.width)
        guard xb > xa else { return }
        let path = NSBezierPath()
        var px = floor(xa)
        let clipStartSec = p.seconds(c.start)
        while px < xb {
            let s0 = sec(px) - clipStartSec, s1 = sec(px + 1) - clipStartSec
            let a = c.sourceIn + Int64(s0 * p.sampleRate * ratio), b = c.sourceIn + Int64(s1 * p.sampleRate * ratio)
            let (lo, hi) = peaks.range(max(a, c.sourceIn), max(b, a + 1))
            let y0 = mid - CGFloat(hi) * half, y1 = mid - CGFloat(lo) * half
            path.move(to: NSPoint(x: px + 0.5, y: y0))
            path.line(to: NSPoint(x: px + 0.5, y: max(y1, y0 + 1)))
            px += 1
        }
        Palette.wave(c.color).withAlphaComponent(0.85).setStroke()
        path.lineWidth = 1
        path.stroke()
    }

    private func drawFades(_ c: Clip, body: NSRect, project p: Project) {
        for (fade, isIn) in [(c.fadeIn, true), (c.fadeOut, false)] where fade.length > 0 {
            let w = CGFloat(p.seconds(fade.length)) * pxPerSec
            let x0 = isIn ? body.minX : body.maxX - w
            let path = NSBezierPath()
            let steps = max(8, Int(w / 3))
            let shade = NSBezierPath()
            shade.move(to: NSPoint(x: x0, y: body.minY))
            for i in 0...steps {
                let f = Double(i) / Double(steps)
                let g = Gain.fadeValue(fade.curve, isIn ? f : 1 - f)
                let pt = NSPoint(x: x0 + w * CGFloat(f), y: body.maxY - CGFloat(g) * body.height)
                if i == 0 { path.move(to: pt) } else { path.line(to: pt) }
                shade.line(to: pt)
            }
            shade.line(to: NSPoint(x: x0 + w, y: body.minY))
            shade.close()
            NSColor(calibratedWhite: 0, alpha: 0.35).setFill()
            shade.fill()
            NSColor(calibratedWhite: 1, alpha: 0.8).setStroke()
            path.lineWidth = 1.2
            path.stroke()
        }
    }

    private func drawEnvelope(_ c: Clip, body: NSRect, project p: Project, selected: Bool) {
        let showFlat = selected && (model?.volumeMode ?? false)
        guard !c.envelope.isEmpty || showFlat else { return }
        let pts = c.sortedEnvelope()
        let path = NSBezierPath()
        let startSec = p.seconds(c.start)
        func px(_ t: Int64) -> CGFloat { x(startSec + p.seconds(t)) }
        if pts.isEmpty {
            let y = envY(0, top: body.minY, height: body.height)
            path.move(to: NSPoint(x: body.minX, y: y))
            path.line(to: NSPoint(x: body.maxX, y: y))
        } else {
            path.move(to: NSPoint(x: body.minX, y: envY(pts[0].db, top: body.minY, height: body.height)))
            for pt in pts { path.line(to: NSPoint(x: px(pt.time), y: envY(pt.db, top: body.minY, height: body.height))) }
            path.line(to: NSPoint(x: body.maxX, y: envY(pts.last!.db, top: body.minY, height: body.height)))
        }
        Palette.envelope.withAlphaComponent(selected ? 1 : 0.75).setStroke()
        path.lineWidth = selected ? 2 : 1.4
        path.stroke()
        for pt in pts {
            let pr = NSRect(x: px(pt.time) - 4, y: envY(pt.db, top: body.minY, height: body.height) - 4, width: 8, height: 8)
            (model?.selectedPoint == pt.id ? NSColor.white : Palette.envelope).setFill()
            NSBezierPath(rect: pr).fill()
        }
        if selected {
            text(String(format: "Ganho base %+.1f dB", c.gainDB), at: NSPoint(x: max(body.minX, headerWidth) + 6, y: body.maxY - 16), size: 10, color: Palette.envelope)
        }
    }

    private func drawLinks(_ p: Project) {
        let seq = p.sequenceClips()
        guard seq.count > 1 else { return }
        for i in 0..<(seq.count - 1) {
            let a = seq[i], b = seq[i + 1]
            let l = p.link(from: p.songs[i].id) ?? Link(fromSongID: p.songs[i].id)
            let label: String
            let xs: CGFloat
            switch l.kind {
            case .cut:
                label = "| corte"
                xs = x(p.seconds(b.start))
            case .crossfade:
                label = String(format: "✕ %.1f s", l.duration)
                xs = (x(p.seconds(b.start)) + x(p.seconds(a.end))) / 2
            case .pause:
                label = String(format: "⏸ %.1f s", l.duration)
                xs = (x(p.seconds(a.end)) + x(p.seconds(b.start))) / 2
            }
            let font = NSFont.systemFont(ofSize: 11, weight: .semibold)
            let w = (label as NSString).size(withAttributes: [.font: font]).width + 14
            let laneB = p.tracks.firstIndex { $0.id == b.trackID } ?? 0
            let laneA = p.tracks.firstIndex { $0.id == a.trackID } ?? 0
            let y = laneTop(max(laneA, laneB)) + trackHeight - 26
            let rect = NSRect(x: xs - w / 2, y: y, width: w, height: 20)
            let selected = model?.selectedLink == p.songs[i].id
            (selected ? Palette.ghost : NSColor(calibratedWhite: 0.05, alpha: 0.9)).setFill()
            NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10).fill()
            NSColor(calibratedWhite: 1, alpha: 0.5).setStroke()
            NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10).stroke()
            text(label, at: NSPoint(x: rect.minX + 7, y: rect.minY + 3), size: 11, weight: .semibold, color: selected ? .black : .white)
            linkRects.append((p.songs[i].id, rect))
            if l.kind == .pause {
                let gap = NSRect(x: x(p.seconds(a.end)), y: laneTop(0), width: x(p.seconds(b.start)) - x(p.seconds(a.end)), height: trackHeight * CGFloat(p.tracks.count))
                NSColor(calibratedWhite: 1, alpha: 0.03).setFill()
                gap.fill()
            }
        }
    }

    private func drawEmptyHint() {
        let msg = "Arquivo › Importar sessão do Audition…  ou  Arquivo › Adicionar músicas…"
        text(msg, at: NSPoint(x: headerWidth + 24, y: rulerHeight + 40), size: 14, color: Palette.dim)
    }

    private func text(_ s: String, at p: NSPoint, size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor, mono: Bool = false, maxWidth: CGFloat? = nil) {
        let font = mono ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight) : NSFont.systemFont(ofSize: size, weight: weight)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        if let w = maxWidth {
            let para = NSMutableParagraphStyle()
            para.lineBreakMode = .byTruncatingTail
            var a = attrs
            a[.paragraphStyle] = para
            (s as NSString).draw(with: NSRect(x: p.x, y: p.y, width: w, height: size + 4), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: a)
        } else {
            (s as NSString).draw(at: p, withAttributes: attrs)
        }
    }

    // MARK: Roteiro (anotações no tempo)

    /// Faixa do roteiro: cada anotação é uma linha no tempo com etiqueta (tipo e texto); embaixo,
    /// a legenda viva com a anotação atual e a próxima (camadas atualizadas pelo relógio).
    private func drawNotesLane(_ p: Project, ticks: (major: Double, minor: Double)) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let top = notesTop, h = notesHeight
        let stripTop = top + h - notesStripHeight
        let lane = NSRect(x: headerWidth, y: top, width: contentWidth, height: h)
        Palette.notesLane.setFill()
        lane.fill()

        // Cabeçalho
        Palette.header.setFill()
        NSRect(x: 0, y: top, width: headerWidth, height: h).fill()
        text("ROTEIRO", at: NSPoint(x: 10, y: top + 8), size: 12, weight: .semibold, color: Palette.text)
        let n = timedNotes.count
        let holds = timedNotes.filter { p.noteStops($0.note) }.count
        var count = n == 0 ? "sem anotações" : (n == 1 ? "1 anotação" : "\(n) anotações")
        if holds > 0 { count += model?.holdsEnabled == true ? " · \(holds) ⏸" : " · paradas desligadas" }
        text(count, at: NSPoint(x: 10, y: top + 25), size: 10,
             color: holds > 0 && model?.holdsEnabled != true ? NSColor.systemOrange : Palette.dim, maxWidth: headerWidth - 16)
        addNoteRect = NSRect(x: 10, y: top + 44, width: headerWidth - 20, height: 20)
        NSColor(calibratedWhite: 1, alpha: 0.08).setFill()
        NSBezierPath(roundedRect: addNoteRect, xRadius: 5, yRadius: 5).fill()
        NSColor(calibratedWhite: 1, alpha: 0.25).setStroke()
        NSBezierPath(roundedRect: addNoteRect.insetBy(dx: 0.5, dy: 0.5), xRadius: 5, yRadius: 5).stroke()
        text("+ na agulha  ⌥⌘N", at: NSPoint(x: addNoteRect.minX + 8, y: addNoteRect.minY + 3), size: 11, weight: .medium, color: Palette.text)
        text("duplo clique: nova livre", at: NSPoint(x: 10, y: top + 70), size: 9, color: Palette.dim)
        text("botão direito: situações", at: NSPoint(x: 10, y: top + 82), size: 9, color: Palette.dim)
        text("arraste: ajusta o tempo", at: NSPoint(x: 10, y: top + 94), size: 9, color: Palette.dim)
        NSColor(calibratedWhite: 0, alpha: 0.6).setFill()
        NSRect(x: 0, y: top, width: bounds.width, height: 1).fill()
        NSRect(x: headerWidth - 1, y: top, width: 1, height: h).fill()

        ctx.saveGState()
        ctx.clip(to: lane)
        // grade e inícios das músicas, discretos
        Palette.grid.setFill()
        var t = (scrollSec / ticks.major).rounded(.down) * ticks.major
        while x(t) < bounds.width {
            NSRect(x: x(t), y: top + 1, width: 1, height: stripTop - top - 1).fill()
            t += ticks.major
        }
        for mk in markers() {
            Palette.clipTitle(mk.color).withAlphaComponent(0.3).setFill()
            NSRect(x: x(mk.sec), y: top + 1, width: 1, height: stripTop - top - 1).fill()
        }
        // faixa da legenda
        Palette.notesStrip.setFill()
        NSRect(x: headerWidth, y: stripTop, width: contentWidth, height: notesStripHeight).fill()

        // etiquetas, em até 3 linhas para não se sobreporem
        noteRects.removeAll()
        let rows = max(3, min(10, Int((stripTop - top - 8) / 24)))
        var rowEnd = [CGFloat](repeating: -.infinity, count: rows)
        let font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        for (note, nt) in timedNotes {
            let nx = x(p.seconds(nt))
            if nx > bounds.width + 2 { break }
            let label = flagLabel(note, p)
            let w = min(320, (label as NSString).size(withAttributes: [.font: font]).width + 14)
            if nx + w < headerWidth - 2 { continue }
            let row = rowEnd.firstIndex { $0 <= nx - 3 } ?? rowEnd.indices.min { rowEnd[$0] < rowEnd[$1] }!
            let rect = NSRect(x: nx, y: top + 6 + CGFloat(row) * 24, width: w, height: 20)
            rowEnd[row] = rect.maxX
            let selected = model?.selectedNote == note.id
            let current = currentNoteID == note.id
            note.kind.nsColor.withAlphaComponent(selected || current ? 1 : 0.75).setFill()
            NSRect(x: nx - 0.75, y: top + 1, width: 1.5, height: stripTop - top - 1).fill()
            let shape = NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4)
            (selected ? note.kind.nsColor : (current ? note.kind.flagBright : note.kind.flagFill)).setFill()
            shape.fill()
            if selected {
                NSColor.white.setStroke()
                shape.lineWidth = 1.5
                shape.stroke()
            }
            ctx.saveGState()
            ctx.clip(to: rect.insetBy(dx: 2, dy: 0))
            text(label, at: NSPoint(x: rect.minX + 7, y: rect.minY + 3), size: 11, weight: .semibold, color: selected ? .black : .white)
            ctx.restoreGState()
            noteRects.append((note.id, rect))
        }
        if let label = noteDragLabel {
            let size = (label as NSString).size(withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)])
            let box = NSRect(x: headerWidth + 8, y: stripTop + 5, width: size.width + 12, height: 18)
            NSColor(calibratedWhite: 0, alpha: 0.85).setFill()
            NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4).fill()
            text(label, at: NSPoint(x: box.minX + 6, y: box.minY + 2), size: 11, color: Palette.ghost, mono: true)
        }
        ctx.restoreGState()
    }

    /// A anotação para a música e espera o operador (e as paradas estão ligadas).
    private func stops(_ n: ShowNote, _ p: Project) -> Bool { model?.holdsEnabled == true && p.noteStops(n) }

    private func flagLabel(_ n: ShowNote, _ p: Project) -> String {
        let mark = stops(n, p) ? "⏸ " : ""
        guard let chip = p.noteChip(n) else { return mark + (n.text.isEmpty ? "(sem texto)" : n.text) }
        return mark + (n.text.isEmpty ? chip.uppercased() : "\(chip.uppercased())  \(n.text)")
    }

    /// Paradas do roteiro também nas faixas: linha tracejada onde a música para e espera.
    private func drawHoldLines(_ p: Project) {
        guard model?.holdsEnabled == true, notesHeight > 0 || !timedNotes.isEmpty else { return }
        for (n, t) in timedNotes where p.noteStops(n) {
            let hx = x(p.seconds(t))
            guard hx >= headerWidth - 2, hx <= bounds.width + 2 else { continue }
            let path = NSBezierPath()
            path.move(to: NSPoint(x: hx, y: rulerHeight))
            path.line(to: NSPoint(x: hx, y: tracksBottom))
            path.lineWidth = 1.5
            path.setLineDash([6, 4], count: 2, phase: 0)
            n.kind.nsColor.withAlphaComponent(0.9).setStroke()
            path.stroke()
        }
    }

    /// Legenda: nome da situação (ou tipo) na cor e o texto.
    private func stripText(_ n: ShowNote, _ p: Project, chipFont: NSFont, textFont: NSFont, textColor: NSColor) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let chip = p.noteChip(n)
        if let chip {
            out.append(NSAttributedString(string: chip.uppercased() + (n.text.isEmpty ? "" : "  "), attributes: [.font: chipFont, .foregroundColor: n.kind.nsColor]))
        }
        if !n.text.isEmpty || chip == nil {
            out.append(NSAttributedString(string: n.text.isEmpty ? "(sem texto)" : n.text, attributes: [.font: textFont, .foregroundColor: textColor]))
        }
        return out
    }

    private var lastStripKey = ""

    /// Legenda viva: a anotação que já aconteceu por último e a próxima, com a contagem.
    private func updateNoteStrip(_ m: AppModel) {
        let show = notesHeight > 0 && noteDragLabel == nil
        guard show else {
            if !noteNowText.isHidden { noteNowText.isHidden = true; noteNextText.isHidden = true }
            return
        }
        let pos = m.clock.position
        var cur: Int?
        var nxt: Int?
        for (i, e) in timedNotes.enumerated() {
            if e.time <= pos { cur = i } else { nxt = i; break }
        }
        let curID = cur.map { timedNotes[$0].note.id }
        if curID != currentNoteID {
            currentNoteID = curID
            needsDisplay = true
        }
        let p = m.project
        let since = cur.map { Int(p.seconds(pos - timedNotes[$0].time)) } ?? -1
        let until = nxt.map { Int(p.seconds(timedNotes[$0].time - pos)) } ?? -1 // como o painel e a barra de cima
        let waiting = m.transport == .waiting
        let key = "\(curID?.uuidString ?? "-")|\(since)|\(nxt ?? -1)|\(until)|\(bounds.width)|\(notesTop)|\(notesStripHeight)|\(waiting)|\(m.holdsEnabled)"
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let stripTop = notesTop + notesHeight - notesStripHeight
        let large = notesStripHeight >= 44
        let w = contentWidth
        noteNowText.frame = CGRect(x: headerWidth + 12, y: stripTop + (large ? 9 : 5), width: w * 0.6 - 18, height: large ? 26 : 18)
        noteNextText.frame = CGRect(x: headerWidth + w * 0.6, y: stripTop + (large ? 12 : 6), width: w * 0.4 - 12, height: large ? 22 : 18)
        noteNowText.isHidden = false
        noteNextText.isHidden = false
        if key != lastStripKey {
            lastStripKey = key
            let big = NSFont.systemFont(ofSize: large ? 18 : 13, weight: .semibold)
            let small = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
            let now = NSMutableAttributedString()
            if timedNotes.isEmpty {
                now.append(NSAttributedString(string: "Roteiro vazio: duplo clique nesta faixa, ou ⌥⌘N para criar uma anotação na agulha.",
                                              attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: Palette.dim]))
            } else if let c = cur {
                let n = timedNotes[c].note
                if waiting {
                    now.append(NSAttributedString(string: "⏸ ESPERA  ", attributes: [.font: big, .foregroundColor: NSColor.systemOrange]))
                }
                now.append(stripText(n, p, chipFont: big, textFont: big, textColor: .white))
                now.append(NSAttributedString(string: waiting ? "   espaço continua" : "   há " + Timecode.format(Double(since), centis: false),
                                              attributes: [.font: small, .foregroundColor: waiting ? NSColor.systemOrange : Palette.dim]))
            } else {
                now.append(NSAttributedString(string: "Antes da primeira anotação", attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: Palette.dim]))
            }
            noteNowText.string = now
            let next = NSMutableAttributedString()
            if let j = nxt {
                next.append(NSAttributedString(string: "em " + Timecode.format(Double(until), centis: false) + "   ", attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: large ? 15 : 12, weight: .bold), .foregroundColor: Palette.ghost]))
                if stops(timedNotes[j].note, p) {
                    next.append(NSAttributedString(string: "⏸ ", attributes: [.font: NSFont.systemFont(ofSize: large ? 13 : 11, weight: .bold), .foregroundColor: NSColor.systemOrange]))
                }
                next.append(stripText(timedNotes[j].note, p, chipFont: NSFont.systemFont(ofSize: large ? 13 : 11, weight: .bold),
                                      textFont: NSFont.systemFont(ofSize: large ? 14 : 12, weight: .medium), textColor: Palette.text))
            } else if !timedNotes.isEmpty {
                next.append(NSAttributedString(string: "fim do roteiro", attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: Palette.dim]))
            }
            noteNextText.string = next
        }
        CATransaction.commit()
    }

    private func noteTimeSec(_ id: UUID) -> Double? {
        guard let p = project, let e = timedNotes.first(where: { $0.note.id == id }) else { return nil }
        return p.seconds(e.time)
    }

    /// Ímã das anotações: inícios das músicas, início e fim, e as agulhas A e B.
    private func noteSnapped(_ s: Double, free: Bool) -> (Double, String?) {
        let clamped = max(0, s)
        guard !free, let m = model else { return (clamped, nil) }
        var targets = snapTargets()
        targets.append((m.project.seconds(m.clock.position), "agulha A"))
        if let c = m.cue { targets.append((m.project.seconds(c), "agulha B")) }
        var best: (Double, String)?
        var bestDist = snapDistance
        for t in targets {
            let d = abs(x(t.sec) - x(clamped))
            if d <= bestDist { bestDist = d; best = (t.sec, t.label) }
        }
        return best.map { ($0.0, $0.1) } ?? (clamped, nil)
    }

    private func notesMouseDown(_ event: NSEvent, at p: NSPoint, model m: AppModel) {
        if p.x < headerWidth {
            if addNoteRect.contains(p) { popUpNewNoteMenu(at: m.engine.position, model: m, below: addNoteRect) }
            return
        }
        if let hit = noteRects.reversed().first(where: { $0.1.contains(p) }) {
            m.selectNote(hit.0)
            if event.clickCount == 2 {
                m.focusNoteText = hit.0
                return
            }
            let nx = noteTimeSec(hit.0).map { x($0) } ?? p.x
            noteDrag = (hit.0, p.x - nx, p.x, false)
            needsDisplay = true
            return
        }
        if event.clickCount == 2 {
            let (s, _) = noteSnapped(sec(p.x), free: event.modifierFlags.contains(.option))
            m.addNote(at: m.project.samples(s))
            return
        }
        if m.selectedNote != nil { m.selectNote(nil) }
    }

    /// Menu para criar uma anotação no tempo `t`: livre, por situação ou uma situação nova.
    private func newNoteMenu(at t: Int64, model m: AppModel, title: String) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(.label(title))
        menu.addItem(.separator())
        for item in SituationMenu.items(m.project, pick: { k, tag in m.addNote(at: t, kind: k, tag: tag) },
                                        newTag: { m.newSituationNote(at: t) }) {
            menu.addItem(item)
        }
        return menu
    }

    private func popUpNewNoteMenu(at t: Int64, model m: AppModel, below r: NSRect) {
        let menu = newNoteMenu(at: t, model: m, title: "Nova anotação na agulha (\(Timecode.format(m.project.seconds(t))))")
        menu.popUp(positioning: nil, at: NSPoint(x: r.minX, y: r.maxY + 2), in: self)
    }

    /// Botão direito (ou ⌃ clique) na faixa do roteiro: na etiqueta, troca a situação ou apaga;
    /// no vazio, cria uma anotação ali já com a situação.
    override func menu(for event: NSEvent) -> NSMenu? {
        guard let m = model else { return nil }
        let p = convert(event.locationInWindow, from: nil)
        // Botão direito num clipe: fila ao vivo.
        if let (c, _) = clipAt(p), let s = m.project.song(containing: c.id) {
            let menu = NSMenu()
            menu.autoenablesItems = false
            menu.addItem(.label((s.queuedAt != nil ? "↻ " : "") + s.name))
            menu.addItem(.separator())
            menu.addItem(.action("Tocar a seguir (fila)") { m.queueSong(s.id) })
            if s.queuedAt != nil { menu.addItem(.action("Tirar da fila") { m.unqueueSong(s.id) }) }
            menu.addItem(.separator())
            menu.addItem(.action("Remover da timeline") { m.removeFromTimeline(s.id) })
            menu.addItem(.separator())
            menu.addItem(.action("Agulha B no início") {
                m.setCue(seconds: m.project.seconds(m.songSpans.first { $0.songID == s.id }?.start ?? c.start))
            })
            return menu
        }
        guard notesHeight > 0 else { return nil }
        guard p.y >= notesTop, p.y < overviewTop, p.x >= headerWidth else { return nil }
        let proj = m.project
        if let hit = noteRects.reversed().first(where: { $0.1.contains(p) }), let n = m.note(hit.0) {
            m.selectNote(n.id)
            let t = proj.time(of: n)
            let menu = NSMenu()
            menu.autoenablesItems = false
            menu.addItem(.label("\(Timecode.format(proj.seconds(t)))  ·  \(flagLabel(n, proj))"))
            menu.addItem(.separator())
            let sit = NSMenuItem(title: "Situação", action: nil, keyEquivalent: "")
            let sub = NSMenu()
            sub.autoenablesItems = false
            for item in SituationMenu.items(proj, current: n, pick: { k, tag in m.setNoteSituation(n.id, kind: k, tag: tag) },
                                            newTag: { m.newSituation(for: n.id) }) {
                sub.addItem(item)
            }
            sit.submenu = sub
            menu.addItem(sit)
            menu.addItem(.action("Editar o texto") { m.selectNote(n.id); m.focusNoteText = n.id })
            menu.addItem(.action("Agulha B aqui") { m.setCue(seconds: proj.seconds(t)) })
            menu.addItem(.separator())
            menu.addItem(.action("Apagar anotação") { m.deleteNote(n.id) })
            return menu
        }
        let (s, snap) = noteSnapped(sec(p.x), free: event.modifierFlags.contains(.option))
        return newNoteMenu(at: proj.samples(s), model: m,
                           title: "Nova anotação em \(Timecode.format(s))" + (snap.map { " (\($0))" } ?? ""))
    }

    private func notesMouseDragged(_ event: NSEvent, at p: NSPoint, model m: AppModel) {
        guard var d = noteDrag else { return }
        if !d.began {
            guard abs(p.x - d.startX) > 3 else { return }
            m.beginNoteGesture()
            d.began = true
            noteDrag = d
        }
        let (s, snap) = noteSnapped(sec(p.x - d.grabDX), free: event.modifierFlags.contains(.option))
        m.moveNoteLive(d.id, to: m.project.samples(s))
        var label = "Anotação em \(Timecode.format(s))"
        if let snap { label += " (\(snap))" }
        noteDragLabel = label + "  ·  ⌥ sem ímã, ⌘Z desfaz"
        autoscroll(with: event)
        needsDisplay = true
        updatePlayhead(force: true)
    }

    // MARK: Cursor e passagem do mouse

    override func resetCursorRects() {
        addCursorRect(NSRect(x: headerWidth, y: 0, width: contentWidth, height: rulerHeight), cursor: .crosshair)
        addCursorRect(NSRect(x: headerWidth, y: overviewTop, width: contentWidth, height: overviewHeight), cursor: .openHand)
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        updateHover(p, free: event.modifierFlags.contains(.option))
    }

    override func mouseExited(with event: NSEvent) {
        hideHover()
    }

    private func updateHover(_ p: NSPoint, free: Bool) {
        guard !rulerDrag, p.y < rulerHeight, p.x >= headerWidth, project?.clips.isEmpty == false else { hideHover(); return }
        let (s, snap) = snapped(sec(p.x), free: free)
        let hx = x(s)
        var label = Timecode.format(s)
        if let snap { label += "  \(snap)" }
        let w = (label as NSString).size(withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)]).width + 14
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hoverLine.frame = CGRect(x: hx, y: 0, width: 1, height: rulerHeight + 8)
        hoverText.string = label
        hoverText.frame = CGRect(x: min(max(hx + 6, headerWidth + 2), bounds.width - w - 4), y: rulerHeight + 4, width: w, height: 17)
        hoverLine.isHidden = false
        hoverText.isHidden = false
        CATransaction.commit()
    }

    private func hideHover() {
        guard !hoverLine.isHidden || !hoverText.isHidden else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hoverLine.isHidden = true
        hoverText.isHidden = true
        CATransaction.commit()
    }

    // MARK: Mouse — régua move a reprodução (A); faixas preparam a agulha B

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard let m = model else { return }
        let p = convert(event.locationInWindow, from: nil)
        let free = event.modifierFlags.contains(.option)
        if p.y < rulerHeight {
            guard p.x >= headerWidth, !m.project.clips.isEmpty else { return }
            // Régua = agulha A: o salto da reprodução acontece ao soltar.
            beginGhost(at: p, cue: false, free: free)
            return
        }
        if p.y >= overviewTop {
            guard p.x >= headerWidth else { return }
            overviewDrag = true
            NSCursor.closedHand.set()
            centerView(onOverviewX: p.x)
            return
        }
        if p.y >= notesTop {
            notesMouseDown(event, at: p, model: m)
            return
        }
        guard p.x >= headerWidth else { return }
        if !edgeBadge.isHidden && edgeBadge.frame.contains(p) {
            m.showPlayback()
            return
        }
        if !cueTag.isHidden && cueTag.frame.contains(p), let c = m.cue {
            showViewAt(seconds: m.project.seconds(c))
            return
        }
        let proj = m.project
        if let hit = linkRects.first(where: { $0.1.contains(p) }) {
            m.selectLink(hit.0)
            needsDisplay = true
            return
        }
        let extend = event.modifierFlags.contains(.command) || event.modifierFlags.contains(.shift)
        let hitClip = clipAt(p)
        // Faixas = agulha B: clique fora da barra do nome (e fora da edição de volume) prepara B.
        // A barra do nome seleciona a música; ⌘/⇧ clique no corpo também seleciona.
        let onTitle = hitClip.map { p.y < $0.1.minY } ?? false
        let editingVolume = m.volumeMode && (hitClip?.1.contains(p) ?? false)
        if !onTitle && !editingVolume && !extend {
            guard !m.project.clips.isEmpty else { return }
            beginGhost(at: p, cue: true, free: free)
            return
        }
        guard let (clip, body) = hitClip else { return }
        if m.volumeMode && body.contains(p) {
            if !m.selectedClips.contains(clip.id) || m.selectedClips.count != 1 { m.selectClip(clip.id) }
            // Ponto existente?
            let startSec = proj.seconds(clip.start)
            if let pt = clip.envelope.first(where: { pt in
                let px = x(startSec + proj.seconds(pt.time)), py = envY(pt.db, top: body.minY, height: body.height)
                return abs(px - p.x) <= 6 && abs(py - p.y) <= 6
            }) {
                m.selectedPoint = pt.id
                if event.clickCount == 2 { return }
                if m.beginGesture() { draggingPoint = (clip.id, pt.id) }
                needsDisplay = true
                return
            }
            if event.clickCount >= 2 { return }
            // Novo ponto onde clicou
            let t = proj.samples(sec(p.x) - startSec)
            let db = envDB(p.y, top: body.minY, height: body.height)
            // addPoint já registra o passo de desfazer; o arraste seguinte faz parte dele.
            if let id = m.addPoint(clip.id, time: t, db: db) {
                draggingPoint = (clip.id, id)
            }
            needsDisplay = true
            return
        }
        if event.clickCount == 2 && !extend {
            // Duplo clique: enquadra o clipe (só a vista).
            m.selectClip(clip.id)
            frame(from: proj.seconds(clip.start), to: proj.seconds(clip.end))
            return
        }
        m.selectClip(clip.id, extend: extend)
        needsDisplay = true
    }

    /// Começa o gesto de agulha (A na régua, B nas faixas): mostra o destino e age ao soltar.
    private func beginGhost(at p: NSPoint, cue: Bool, free: Bool) {
        rulerDrag = true
        rulerCancelled = false
        cueDrag = cue
        setGhost(sec(p.x), free: free)
        hideHover()
        needsDisplay = true
    }

    private func centerView(onOverviewX px: CGFloat) {
        let s = Double((px - headerWidth) / overviewScale)
        scrollSec = s - visibleSeconds / 2
        clampScroll()
        needsDisplay = true
        updatePlayhead(force: true)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let m = model else { return }
        let p = convert(event.locationInWindow, from: nil)
        if rulerDrag {
            setGhost(sec(p.x), free: event.modifierFlags.contains(.option))
            autoscroll(with: event)
            needsDisplay = true
            return
        }
        if overviewDrag {
            centerView(onOverviewX: p.x)
            return
        }
        if noteDrag != nil {
            notesMouseDragged(event, at: p, model: m)
            return
        }
        if let d = draggingPoint, let c = m.project.clip(d.clip),
           let lane = m.project.tracks.firstIndex(where: { $0.id == c.trackID }) {
            let top = laneTop(lane) + 3 + titleHeight
            let h = trackHeight - 6 - titleHeight
            let t = m.project.samples(sec(p.x) - m.project.seconds(c.start))
            m.movePointLive(d.clip, d.point, time: t, db: envDB(p.y, top: top, height: h))
            needsDisplay = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        if rulerDrag {
            rulerDrag = false
            if !rulerCancelled, let g = ghostSec {
                if cueDrag { model?.setCue(seconds: g) } else { model?.seek(toSeconds: g) }
            }
            cueDrag = false
            ghostSec = nil
            ghostSnap = nil
            needsDisplay = true
        }
        if overviewDrag {
            overviewDrag = false
            NSCursor.arrow.set()
        }
        draggingPoint = nil
        if noteDrag != nil {
            noteDrag = nil
            noteDragLabel = nil
            needsDisplay = true
            updatePlayhead(force: true)
        }
    }

    override func flagsChanged(with event: NSEvent) {
        // ⌥ liga/desliga o ímã durante o gesto de agulha (régua ou faixas).
        if rulerDrag, ghostSec != nil, let w = window {
            let p = convert(w.mouseLocationOutsideOfEventStream, from: nil)
            setGhost(sec(p.x), free: event.modifierFlags.contains(.option))
            needsDisplay = true
        }
        super.flagsChanged(with: event)
    }

    /// Teclas com a timeline em foco. Nenhuma delas move a reprodução.
    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .option, .shift, .control])
        switch event.keyCode {
        case 53: // Esc
            if rulerDrag {
                rulerCancelled = true
                ghostSec = nil
                ghostSnap = nil
                needsDisplay = true
            } else {
                model?.selectClip(nil)
                needsDisplay = true
            }
        case 51, 117: // Delete
            if model?.selectedNote != nil { model?.deleteSelectedNote() } else { model?.deleteSelectedPoint() }
        case 123, 124: // ← →
            let forward = event.keyCode == 124
            // ⌥/⌘ ← → movem a agulha B (tratados no teclado global do modelo).
            if mods.isEmpty || mods == .shift {
                let step = visibleSeconds * (mods == .shift ? 0.9 : 0.25)
                pan(seconds: forward ? step : -step)
            } else {
                super.keyDown(with: event)
            }
        case 126, 125: // ↑ ↓
            guard mods.isEmpty else { super.keyDown(with: event); return }
            scrollY += event.keyCode == 125 ? trackHeight : -trackHeight
            clampScroll()
            needsDisplay = true
        case 115: // Home
            showViewAt(seconds: -visibleSeconds)
        case 119: // End
            showViewAt(seconds: totalSeconds)
        default:
            super.keyDown(with: event)
        }
    }

    private func clipAt(_ p: NSPoint) -> (Clip, NSRect)? {
        guard let proj = project, p.y >= rulerHeight, p.y < tracksBottom else { return nil }
        for c in proj.clips.reversed() {
            guard let lane = proj.tracks.firstIndex(where: { $0.id == c.trackID }) else { continue }
            let top = laneTop(lane) + 3
            let r = NSRect(x: x(proj.seconds(c.start)), y: top, width: x(proj.seconds(c.end)) - x(proj.seconds(c.start)), height: trackHeight - 6)
            if r.contains(p) {
                return (c, NSRect(x: r.minX, y: r.minY + titleHeight, width: r.width, height: r.height - titleHeight))
            }
        }
        return nil
    }

    // MARK: Rolagem e zoom — só o enquadramento visual

    override func scrollWheel(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if event.modifierFlags.contains(.command) || event.modifierFlags.contains(.option) {
            let dy = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 8
            zoom(by: exp(dy * 0.01), around: p.x)
            return
        }
        var dx = event.scrollingDeltaX, dy = event.scrollingDeltaY
        if !event.hasPreciseScrollingDeltas {
            dx *= 10
            dy *= 10
        }
        // ⇧ + roda, roda sobre a régua/vista geral, ou roda comum (mouse, botão giratório de
        // controle externo) quando as faixas cabem inteiras na altura: rolagem horizontal.
        let fitsVertically = CGFloat(project?.tracks.count ?? 0) * trackHeight + 20 <= tracksAreaHeight
        let plainWheel = !event.hasPreciseScrollingDeltas && event.scrollingDeltaX == 0 && fitsVertically
        if plainWheel || event.modifierFlags.contains(.shift) || p.y < rulerHeight || p.y >= tracksBottom {
            if dx == 0 { dx = dy }
            dy = 0
        }
        if dx != 0 {
            scrollSec -= Double(dx / pxPerSec)
        }
        if dy != 0 { scrollY -= dy }
        clampScroll()
        needsDisplay = true
        updatePlayhead(force: true)
    }

    override func magnify(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        zoom(by: 1 + event.magnification, around: p.x)
    }

    /// Zoom pelos botões/menu: ancora na agulha quando ela está na vista; senão, no centro.
    func zoom(by factor: CGFloat, around px: CGFloat? = nil) {
        var anchorX = px ?? (headerWidth + contentWidth / 2)
        if px == nil, let m = model {
            let ph = x(m.project.seconds(m.clock.position))
            if ph >= headerWidth && ph <= bounds.width { anchorX = ph }
        }
        let anchorSec = sec(anchorX)
        pxPerSec = max(0.2, min(2000, pxPerSec * factor))
        scrollSec = anchorSec - Double((anchorX - headerWidth) / pxPerSec)
        clampScroll()
        needsDisplay = true
        updatePlayhead(force: true)
    }
}

#if DEBUG
extension TimelineNSView {
    /// Teste dos menus do roteiro sem abrir menus na tela: monta o menu do botão direito como o
    /// AppKit faria e aciona os itens (só na compilação de depuração, com PLAYER_TESTE_MENUS=1).
    func selfTestNotesMenus() -> [String] {
        guard let m = model, let win = window else { return ["FALHA: sem modelo ou janela"] }
        var out: [String] = []
        func ok(_ c: Bool, _ what: String) { out.append((c ? "ok    " : "FALHA ") + what) }
        func event(at p: NSPoint) -> NSEvent? {
            NSEvent.mouseEvent(with: .rightMouseDown, location: convert(p, to: nil), modifierFlags: [], timestamp: 0,
                               windowNumber: win.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        }
        func find(_ menu: NSMenu?, _ path: [String]) -> NSMenuItem? {
            var cur = menu
            var item: NSMenuItem?
            for t in path {
                item = cur?.items.first { $0.title == t }
                cur = item?.submenu
            }
            return item
        }
        func fire(_ item: NSMenuItem?) -> Bool {
            guard let item, let a = item.action, let t = item.target else { return false }
            return NSApp.sendAction(a, to: t, from: item)
        }
        display()
        guard let first = noteRects.first else { return ["FALHA: nenhuma etiqueta desenhada"] }
        // 1. Botão direito numa etiqueta: Situação › Música (operação) › Deixa
        let menu1 = event(at: NSPoint(x: first.1.midX, y: first.1.midY)).flatMap { menu(for: $0) }
        out.append("menu da etiqueta: " + (menu1?.items.map { $0.isSeparatorItem ? "—" : $0.title }.joined(separator: " | ") ?? "nenhum"))
        let sit = find(menu1, ["Situação"])?.submenu
        out.append("submenu Situação: " + (sit?.items.map { $0.isSeparatorItem ? "—" : $0.title }.joined(separator: " | ") ?? "nenhum"))
        out.append("Música (operação): " + (find(sit, ["Música (operação)"])?.submenu?.items.map { $0.isSeparatorItem ? "—" : $0.title + ($0.state == .on ? " ✓" : "") }.joined(separator: " | ") ?? "nenhum"))
        ok(fire(find(sit, ["Música (operação)", "Deixa"])), "acionar Deixa")
        ok(m.note(first.0)?.tag == "deixa" && m.note(first.0)?.kind == .musica, "etiqueta virou Deixa (tipo Música)")
        // 2. Botão direito no vazio: cria já com a situação
        display()
        let count = m.project.noteList.count
        let y = notesTop + 8
        var x = bounds.width - 40
        while x > headerWidth + 20 && noteRects.contains(where: { $0.1.minX - 4 <= x && x <= $0.1.maxX + 4 }) { x -= 30 }
        let menu2 = event(at: NSPoint(x: x, y: y)).flatMap { menu(for: $0) }
        out.append("menu no vazio: " + (menu2?.items.map { $0.isSeparatorItem ? "—" : $0.title }.joined(separator: " | ") ?? "nenhum"))
        ok(fire(find(menu2, ["Cortina", "Fecha a cortina"])), "acionar Fecha a cortina no vazio")
        let added = m.project.noteList.last
        ok(m.project.noteList.count == count + 1 && added?.tag == "fecha-cortina" && added?.kind == .cortina, "anotação nova com a situação")
        ok(m.focusNoteText == nil, "com situação, o teclado fica com a timeline")
        // 3. Situação do espetáculo, se houver
        if let custom = m.project.noteTagList.first {
            ok(fire(find(menu2, [custom.name])), "acionar a situação do espetáculo “\(custom.name)”")
            ok(m.project.noteList.last?.tag == custom.id, "anotação nova com a situação do espetáculo")
        }
        // 4. Livre: cursor no texto
        ok(fire(find(menu2, ["Livre (sem situação)"])), "acionar Livre")
        ok(m.project.noteList.last?.tag == nil && m.focusNoteText != nil, "livre põe o cursor no texto")
        // 5. Trocar para só o tipo e desfazer
        ok(fire(find(sit, ["Luz", "Luz (só o tipo, texto livre)"])), "acionar Luz (só o tipo)")
        ok(m.note(first.0)?.tag == nil && m.note(first.0)?.kind == .luz, "etiqueta ficou só com o tipo Luz")
        m.undoCommand()
        ok(m.note(first.0)?.tag == "deixa", "⌘Z volta para Deixa")
        display()
        return out
    }
}
#endif

/// Texto que a lista Sequência põe no arraste de uma música (seguido do id).
let songDragPrefix = "artt-cue-song:"
let listReorderType = NSPasteboard.PasteboardType("com.apple.SwiftUI.listReorder")
