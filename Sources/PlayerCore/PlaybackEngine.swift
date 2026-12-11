import Foundation
import AVFoundation
#if !ARTT_MACOS13
import Synchronization   // na versão para macOS 13, `Atomic` vem de AtomicShim.swift
#endif

// Motor de reprodução.
//
// - Um AVAudioSourceNode na taxa da timeline chama o Mixer do núcleo a cada buffer.
//   O AVAudioEngine converte para a taxa da saída.
// - O callback de áudio não lê disco, não aloca e não trava: lê blocos já decodificados
//   (ClipStream) e um plano imutável (PlaybackGraph) trocado por ponteiro atômico.
// - Um leitor em segundo plano (StreamLoader) decodifica blocos à frente da agulha e
//   libera os distantes. O espetáculo nunca fica inteiro em memória.
// - Play, pause e salto usam rampa técnica de 5 ms para evitar estalos. Transições,
//   envelopes e fades do projeto são aplicados por amostra, no relógio de áudio.

public let blockFrames = 32_768

/// Estado compartilhado entre a interface e o callback de áudio (somente atômicos).
public final class TransportShared: @unchecked Sendable {
    public let playRequest = Atomic<Bool>(false)
    public let seekRequest = Atomic<Int64>(-1)
    /// Máscara (CueMask, não retida) que entra junto com o próximo salto; nil = salto comum.
    public let seekMask = Atomic<UnsafeMutableRawPointer?>(nil)
    public let position = Atomic<Int64>(0)
    public let audible = Atomic<Bool>(false)
    public let finished = Atomic<Bool>(false)
    public let peakL = Atomic<UInt32>(0)
    public let peakR = Atomic<UInt32>(0)
    public let clipLatch = Atomic<Bool>(false)
    public let graph = Atomic<UnsafeMutableRawPointer?>(nil)
    /// Paradas do roteiro (`HoldList`): a reprodução para sozinha nesses pontos e espera o operador.
    public let holds = Atomic<UnsafeMutableRawPointer?>(nil)
    /// Ponto em que a reprodução parou numa parada do roteiro (-1: nenhum).
    public let held = Atomic<Int64>(-1)
    /// Contador de callbacks, para medir se o áudio está rodando.
    public let callbacks = Atomic<Int>(0)
    /// Ganho do canal do espetáculo e do canal secundário (chave Espetáculo ⇄ Ambiente), em Float.
    public let showGain = Atomic<UInt32>(Float(1).bitPattern)
    public let auxGain = Atomic<UInt32>(Float(0).bitPattern)
    /// Maior pico que cada canal mandou para a saída (já com o ganho da chave) desde a última leitura.
    public let showOutPeak = Atomic<UInt32>(0)
    public let auxOutPeak = Atomic<UInt32>(0)

    @inline(__always)
    func notePeak(aux: Bool, _ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, _ n: Int) {
        var pk: Float = 0
        for i in 0..<n { pk = max(pk, abs(l[i]), abs(r[i])) }
        if aux {
            if pk > Float(bitPattern: auxOutPeak.load(ordering: .relaxed)) { auxOutPeak.store(pk.bitPattern, ordering: .relaxed) }
        } else {
            if pk > Float(bitPattern: showOutPeak.load(ordering: .relaxed)) { showOutPeak.store(pk.bitPattern, ordering: .relaxed) }
        }
    }
}

// MARK: - Blocos decodificados

@inline(__always) func gcd(_ a: Int64, _ b: Int64) -> Int64 { b == 0 ? a : gcd(b, a % b) }

final class BlockSlot {
    /// 0 = vazio, 1 = pronto.
    let state = Atomic<Int>(0)
    var left: UnsafeMutablePointer<Float>?
    var right: UnsafeMutablePointer<Float>?
    var frames = 0
}

/// Fluxo de um clipe: blocos de `blockFrames` quadros na taxa da timeline, estéreo.
final class ClipStream {
    let key: String
    let url: URL
    let length: Int64
    let sourceIn: Int64
    let timelineRate: Double
    let mediaRate: Double
    let slots: [BlockSlot]

    // Só o leitor mexe nestes.
    private var file: AVAudioFile?
    private var converter: AVAudioConverter?
    private var outFormat: AVAudioFormat?
    private var nextContiguous = -1
    private(set) var failed = false

    init(key: String, url: URL, length: Int64, sourceIn: Int64, timelineRate: Double, mediaRate: Double) {
        self.key = key
        self.url = url
        self.length = length
        self.sourceIn = sourceIn
        self.timelineRate = timelineRate
        self.mediaRate = mediaRate
        let n = Int((length + Int64(blockFrames) - 1) / Int64(blockFrames))
        self.slots = (0..<max(n, 0)).map { _ in BlockSlot() }
    }

    deinit {
        for s in slots {
            s.left?.deallocate()
            s.right?.deallocate()
        }
    }

    // Chamado no callback de áudio.
    @inline(__always)
    func readRT(localFrame: Int64, count: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>) -> Bool {
        var done = 0
        var anyReady = false
        while done < count {
            let lf = localFrame + Int64(done)
            let k = Int(lf / Int64(blockFrames))
            let off = Int(lf % Int64(blockFrames))
            let n = min(count - done, blockFrames - off)
            if k >= 0, k < slots.count, slots[k].state.load(ordering: .acquiring) == 1,
               let l = slots[k].left, let r = slots[k].right {
                let avail = max(0, min(n, slots[k].frames - off))
                if avail > 0 {
                    (left + done).update(from: l + off, count: avail)
                    (right + done).update(from: r + off, count: avail)
                }
                if avail < n {
                    (left + done + avail).update(repeating: 0, count: n - avail)
                    (right + done + avail).update(repeating: 0, count: n - avail)
                }
                anyReady = true
            } else {
                (left + done).update(repeating: 0, count: n)
                (right + done).update(repeating: 0, count: n)
            }
            done += n
        }
        return anyReady
    }

    // MARK: Leitor (fila do StreamLoader)

    func isReady(_ k: Int) -> Bool { k >= 0 && k < slots.count && slots[k].state.load(ordering: .acquiring) == 1 }

    private func openIfNeeded() -> Bool {
        if file != nil { return true }
        if failed { return false }
        guard let f = try? AVAudioFile(forReading: url) else { failed = true; return false }
        file = f
        if f.processingFormat.sampleRate != timelineRate {
            let out = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: timelineRate,
                                    channels: f.processingFormat.channelCount, interleaved: false)!
            outFormat = out
            converter = AVAudioConverter(from: f.processingFormat, to: out)
        }
        return true
    }

    /// Decodifica o bloco `k`. Retorna false em caso de erro.
    @discardableResult
    func load(_ k: Int) -> Bool {
        guard k >= 0, k < slots.count, !isReady(k), openIfNeeded(), let file else { return false }
        let slot = slots[k]
        let localStart = Int64(k) * Int64(blockFrames)
        let frames = Int(min(Int64(blockFrames), length - localStart))
        guard frames > 0 else { return false }
        let ratio = mediaRate / timelineRate
        let mediaStart = sourceIn + Int64((Double(localStart) * ratio).rounded())

        let l = UnsafeMutablePointer<Float>.allocate(capacity: blockFrames)
        let r = UnsafeMutablePointer<Float>.allocate(capacity: blockFrames)
        l.initialize(repeating: 0, count: blockFrames)
        r.initialize(repeating: 0, count: blockFrames)

        var produced = 0
        if let converter, let outFormat {
            let inFormat = file.processingFormat
            var ended = false
            let pull: AVAudioConverterInputBlock = { packets, outStatus in
                if ended || file.framePosition >= file.length {
                    ended = true
                    outStatus.pointee = .endOfStream
                    return nil
                }
                let n = AVAudioFrameCount(min(Int64(packets), file.length - file.framePosition, 8192))
                guard let buf = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: n), (try? file.read(into: buf, frameCount: n)) != nil, buf.frameLength > 0 else {
                    ended = true
                    outStatus.pointee = .endOfStream
                    return nil
                }
                outStatus.pointee = .haveData
                return buf
            }
            if k != nextContiguous {
                // Recomeço (salto): a conversão volta a partir de um ponto em que as duas taxas
                // coincidem em amostras inteiras, um pouco antes do bloco, e descarta o aquecimento.
                // Assim a fase da conversão é a mesma de uma leitura contínua desde o início do clipe.
                converter.reset()
                let mr = Int64(mediaRate.rounded()), tr = Int64(timelineRate.rounded())
                if Double(mr) == mediaRate, Double(tr) == timelineRate, mr > 0, tr > 0 {
                    let g = gcd(mr, tr)
                    let stepIn = mr / g, stepOut = tr / g
                    let q = max(0, (localStart - 4096) / stepOut)
                    file.framePosition = max(0, min(sourceIn + q * stepIn, file.length))
                    let discard = localStart - q * stepOut
                    if discard > 0, let junk = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: AVAudioFrameCount(discard)) {
                        _ = converter.convert(to: junk, error: nil, withInputFrom: pull)
                    }
                } else {
                    file.framePosition = max(0, min(mediaStart, file.length))
                }
            }
            guard let out = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: AVAudioFrameCount(frames)) else { return false }
            let status = converter.convert(to: out, error: nil, withInputFrom: pull)
            if status != .error, let ch = out.floatChannelData {
                produced = Int(out.frameLength)
                copy(ch, channels: Int(outFormat.channelCount), frames: produced, l, r)
            }
            nextContiguous = k + 1
        } else {
            file.framePosition = max(0, min(mediaStart, file.length))
            let inFormat = file.processingFormat
            if let buf = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: AVAudioFrameCount(frames)),
               (try? file.read(into: buf, frameCount: AVAudioFrameCount(frames))) != nil,
               let ch = buf.floatChannelData {
                produced = Int(buf.frameLength)
                copy(ch, channels: Int(inFormat.channelCount), frames: produced, l, r)
            }
        }
        slot.left = l
        slot.right = r
        slot.frames = frames // o que faltar fica em silêncio (fim da mídia)
        _ = produced
        slot.state.store(1, ordering: .releasing)
        return true
    }

    private func copy(_ ch: UnsafePointer<UnsafeMutablePointer<Float>>, channels: Int, frames: Int,
                      _ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>) {
        let n = min(frames, blockFrames)
        l.update(from: ch[0], count: n)
        r.update(from: channels > 1 ? ch[1] : ch[0], count: n)
    }

    /// Tira o bloco de uso; a memória é devolvida para liberação posterior.
    func evict(_ k: Int, into pending: inout [UnsafeMutablePointer<Float>]) {
        guard isReady(k) else { return }
        let s = slots[k]
        s.state.store(0, ordering: .releasing)
        if let l = s.left { pending.append(l) }
        if let r = s.right { pending.append(r) }
        s.left = nil
        s.right = nil
        s.frames = 0
        if k + 1 == nextContiguous { nextContiguous = -1 }
    }

    var loadedBlocks: Int { slots.reduce(0) { $0 + ($1.state.load(ordering: .relaxed) == 1 ? 1 : 0) } }
}

/// Plano + fluxos, lido pelo callback como uma unidade.
public final class PlaybackGraph: ClipSampleReader {
    public let plan: MixPlan
    let streams: [ClipStream?]
    /// Silêncio da troca de pista (Tocar B) trazido do plano anterior quando o plano muda
    /// tocando (fila ao vivo); vale até o próximo salto comum.
    let carriedMask: CueMask?

    init(plan: MixPlan, streams: [ClipStream?], carriedMask: CueMask? = nil) {
        self.plan = plan
        self.streams = streams
        self.carriedMask = carriedMask
    }

    public func read(entry: Int, localFrame: Int64, count: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>) -> Bool {
        guard entry < streams.count, let s = streams[entry] else { return false }
        return s.readRT(localFrame: localFrame, count: count, left: left, right: right)
    }
}

// MARK: - Leitor em segundo plano

final class StreamLoader: @unchecked Sendable {
    let queue = DispatchQueue(label: "player.stream-loader", qos: .userInitiated)
    private var timer: DispatchSourceTimer?
    private var graph: PlaybackGraph?
    private var pendingFree: [UnsafeMutablePointer<Float>] = []
    private let shared: TransportShared

    init(shared: TransportShared) {
        self.shared = shared
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: .milliseconds(25))
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }

    deinit { timer?.cancel() }

    func setGraph(_ g: PlaybackGraph) {
        queue.async { self.graph = g; self.tick() }
    }

    private func tick() {
        // Liberação adiada: blocos tirados de uso no ciclo anterior.
        for p in pendingFree { p.deallocate() }
        pendingFree.removeAll(keepingCapacity: true)
        guard let g = graph else { return }
        let pos = shared.position.load(ordering: .relaxed)
        // Destino de um salto recém-pedido: o callback ainda não moveu a agulha até lá, então os
        // blocos preparados em `prefetch` não podem ser liberados por estarem "longe" da posição antiga.
        var centers = [pos]
        if let t = seekTarget {
            if Date() < seekTargetUntil && t != pos { centers.insert(t, at: 0) } else { seekTarget = nil }
        }
        let playing = shared.playRequest.load(ordering: .relaxed)
        let sr = g.plan.sampleRate
        let ahead = Int64((playing ? 15.0 : 5.0) * sr)
        let behind = Int64(1.0 * sr)
        let keepAhead = Int64(30.0 * sr)
        let keepBehind = Int64(4.0 * sr)
        var budget = 12
        let B = Int64(blockFrames)
        for (i, e) in g.plan.entries.enumerated() {
            guard let s = g.streams[i] else { continue }
            // Carregar
            for c in centers {
                let lo = max(c - behind, e.start), hi = min(c + ahead, e.end)
                if lo < hi && budget > 0 {
                    let k0 = Int((lo - e.start) / B), k1 = Int((hi - 1 - e.start) / B)
                    for k in k0...k1 where budget > 0 && !s.isReady(k) {
                        s.load(k)
                        budget -= 1
                    }
                }
            }
            // Liberar o que está longe de todas as posições
            for k in s.slots.indices where s.isReady(k) {
                let bs = e.start + Int64(k) * B, be = bs + B
                if centers.allSatisfy({ be < $0 - keepBehind || bs > $0 + keepAhead }) { s.evict(k, into: &pendingFree) }
            }
        }
    }

    func fillNow() { queue.sync { tick() } }

    private var seekTarget: Int64?
    private var seekTargetUntil = Date.distantPast

    /// Prepara os primeiros blocos em `t` antes de um salto (chamado fora do áudio) e os protege
    /// até o callback chegar lá.
    func prefetch(at t: Int64) {
        queue.sync {
            seekTarget = t
            seekTargetUntil = Date().addingTimeInterval(1.0)
            guard let g = graph else { return }
            let B = Int64(blockFrames)
            for (i, e) in g.plan.entries.enumerated() where e.start <= t + B && t < e.end {
                guard let s = g.streams[i] else { continue }
                let k = Int(max(0, t - e.start) / B)
                s.load(k)
                s.load(k + 1)
            }
        }
    }

    func memoryInUse() -> Int {
        queue.sync {
            guard let g = graph else { return 0 }
            return g.streams.compactMap { $0?.loadedBlocks }.reduce(0, +) * blockFrames * 2 * 4
        }
    }
}

// MARK: - Paradas do roteiro

/// Pontos (amostras da timeline, em ordem) em que a reprodução para e espera o operador.
public final class HoldList: @unchecked Sendable {
    let points: [Int64]

    init(_ points: [Int64]) { self.points = points }

    /// Primeira parada depois de `p` (estritamente): quem parte de uma parada não para nela de novo.
    @inline(__always)
    func next(after p: Int64) -> Int64 {
        var lo = 0, hi = points.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if points[mid] <= p { lo = mid + 1 } else { hi = mid }
        }
        return lo < points.count ? points[lo] : .max
    }
}

// MARK: - Estado do callback

final class RenderState {
    var position: Int64 = 0
    var showRamp = GainRamp(1)
    var ramp: Float = 0
    var pendingSeek: Int64 = -1
    var pendingMask: UnsafeMutableRawPointer?
    var activeMask: UnsafeMutableRawPointer?
    /// Plano cujo silêncio trazido (carriedMask) um salto comum já desfez.
    var carriedDropped: UnsafeMutableRawPointer?
    var lastGraph: UnsafeMutableRawPointer?
    let capacity = 4096
    let scratchL: UnsafeMutablePointer<Float>
    let scratchR: UnsafeMutablePointer<Float>

    init() {
        scratchL = .allocate(capacity: capacity)
        scratchR = .allocate(capacity: capacity)
        scratchL.initialize(repeating: 0, count: capacity)
        scratchR.initialize(repeating: 0, count: capacity)
    }

    @inline(__always)
    func render(frames n: Int, outL: UnsafeMutablePointer<Float>, outR: UnsafeMutablePointer<Float>,
                shared: TransportShared, rampStep: Float) {
        shared.callbacks.add(1, ordering: .relaxed)
        let seek = shared.seekRequest.exchange(-1, ordering: .acquiringAndReleasing)
        if seek >= 0 {
            pendingSeek = seek
            pendingMask = shared.seekMask.load(ordering: .acquiring)
        }
        let wantPlay = shared.playRequest.load(ordering: .acquiring)
        guard let raw = shared.graph.load(ordering: .acquiring) else {
            outL.update(repeating: 0, count: n)
            outR.update(repeating: 0, count: n)
            return
        }
        let graph = Unmanaged<PlaybackGraph>.fromOpaque(raw).takeUnretainedValue()
        if raw != lastGraph { lastGraph = raw; carriedDropped = nil }

        if pendingSeek >= 0 && ramp == 0 {
            position = pendingSeek
            pendingSeek = -1
            activeMask = pendingMask
            if pendingMask == nil { carriedDropped = raw }
            shared.finished.store(false, ordering: .relaxed)
        }
        let target: Float = (wantPlay && pendingSeek < 0) ? 1 : 0
        // Parada do roteiro à frente: a rampa de saída começa antes para chegar a zero no ponto exato.
        var hold = Int64.max
        if target == 1, let hraw = shared.holds.load(ordering: .acquiring) {
            hold = Unmanaged<HoldList>.fromOpaque(hraw).takeUnretainedValue().next(after: position)
        }
        let rampFrames = Int64((1 / rampStep).rounded(.up)) + 1
        let holdStart = hold == .max ? Int64.max : hold - rampFrames
        var hitHold = false
        if ramp == 0 && target == 0 {
            outL.update(repeating: 0, count: n)
            outR.update(repeating: 0, count: n)
            shared.audible.store(false, ordering: .relaxed)
            shared.position.store(position, ordering: .relaxed)
            return
        }

        var done = 0
        var pl: Float = 0, pr: Float = 0
        while done < n {
            let chunk = min(n - done, capacity)
            let l = outL + done, r = outR + done
            var mask = activeMask.map { Unmanaged<CueMask>.fromOpaque($0).takeUnretainedValue() }
            if mask == nil || mask!.plan !== graph.plan {
                mask = raw == carriedDropped ? nil : graph.carriedMask
            }
            Mixer.render(plan: graph.plan, reader: graph, position: position, frames: chunk,
                         outL: l, outR: r, scratchL: scratchL, scratchR: scratchR, mask: mask)
            var advanced = chunk
            for k in 0..<chunk {
                let tk: Float = (target == 1 && position + Int64(k) >= holdStart) ? 0 : target
                if ramp != tk {
                    ramp = tk > ramp ? min(tk, ramp + rampStep) : max(tk, ramp - rampStep)
                }
                l[k] *= ramp
                r[k] *= ramp
                pl = max(pl, abs(l[k]))
                pr = max(pr, abs(r[k]))
                if ramp == 0 && tk == 0 {
                    advanced = k + 1
                    if target == 1 { hitHold = true }
                    break
                }
            }
            position += Int64(advanced)
            if advanced < chunk {
                let rest = n - done - advanced
                (l + advanced).update(repeating: 0, count: rest)
                (r + advanced).update(repeating: 0, count: rest)
                break
            }
            done += chunk
        }
        if pendingSeek >= 0 && ramp == 0 {
            position = pendingSeek
            pendingSeek = -1
            activeMask = pendingMask
            if pendingMask == nil { carriedDropped = raw }
            shared.finished.store(false, ordering: .relaxed)
        }
        if hitHold {
            // Parou na parada: a agulha fica exatamente no ponto, e só a ação do operador continua.
            position = hold
            ramp = 0
            shared.playRequest.store(false, ordering: .relaxed)
            shared.held.store(hold, ordering: .releasing)
        } else if wantPlay && position >= graph.plan.total {
            position = graph.plan.total
            ramp = 0
            shared.playRequest.store(false, ordering: .relaxed)
            shared.finished.store(true, ordering: .relaxed)
        }
        if pl > 1 || pr > 1 { shared.clipLatch.store(true, ordering: .relaxed) }
        // O medidor lê e zera; aqui só acumula o maior pico desde a última leitura.
        shared.peakL.store(max(pl, Float(bitPattern: shared.peakL.load(ordering: .relaxed))).bitPattern, ordering: .relaxed)
        shared.peakR.store(max(pr, Float(bitPattern: shared.peakR.load(ordering: .relaxed))).bitPattern, ordering: .relaxed)
        shared.audible.store(ramp > 0, ordering: .relaxed)
        shared.position.store(position, ordering: .relaxed)
    }
}

// MARK: - Motor

public final class PlaybackEngine {
    public let engine = AVAudioEngine()
    public let shared = TransportShared()
    private let renderState = RenderState()
    private(set) lazy var loader = StreamLoader(shared: shared)
    private var source: AVAudioSourceNode?
    private(set) var sampleRate: Double = 48_000
    private var streamCache: [String: ClipStream] = [:]
    /// Planos substituídos ficam retidos por alguns segundos: o callback pode estar lendo.
    private var retired: [(Unmanaged<PlaybackGraph>, Date)] = []
    public private(set) var currentGraph: PlaybackGraph?
    public var configurationChanged: (() -> Void)?
    private var configObserver: NSObjectProtocol?

    public init() {
        configObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            self?.configurationChanged?()
        }
    }

    /// (Re)cria o nó de origem na taxa da timeline.
    public func configure(sampleRate: Double) {
        guard source == nil || sampleRate != self.sampleRate else { return }
        let wasRunning = engine.isRunning
        if wasRunning { engine.stop() }
        if let s = source { engine.detach(s) }
        self.sampleRate = sampleRate
        let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 2, interleaved: false)!
        let rs = renderState, sh = shared
        let step = Float(1.0 / (0.005 * sampleRate))
        let node = AVAudioSourceNode(format: fmt) { _, _, frameCount, abl -> OSStatus in
            let bufs = UnsafeMutableAudioBufferListPointer(abl)
            guard bufs.count >= 2,
                  let l = bufs[0].mData?.assumingMemoryBound(to: Float.self),
                  let r = bufs[1].mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            rs.render(frames: Int(frameCount), outL: l, outR: r, shared: sh, rampStep: step)
            rs.showRamp.apply(l, r, count: Int(frameCount), target: Float(bitPattern: sh.showGain.load(ordering: .relaxed)))
            sh.notePeak(aux: false, l, r, Int(frameCount))
            return noErr
        }
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: fmt)
        source = node
        if wasRunning { try? engine.start() }
    }

    // MARK: Canal secundário (ambiente)

    private var auxNode: AVAudioSourceNode?
    public private(set) var auxRing: AuxRing?

    /// Liga uma fila de som de fora (entrada de áudio) à saída, com ganho próprio (`shared.auxGain`).
    /// `delay`: folga da fila, em segundos (atraso do canal).
    public func attachAux(ring: AuxRing, sampleRate rate: Double, delay: Double = 0.06) {
        detachAux()
        let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 2, interleaved: false)!
        let sh = shared
        let target = max(512, Int(rate * delay))
        var ramp = GainRamp(0)
        let node = AVAudioSourceNode(format: fmt) { _, _, frameCount, abl -> OSStatus in
            let bufs = UnsafeMutableAudioBufferListPointer(abl)
            guard bufs.count >= 2,
                  let l = bufs[0].mData?.assumingMemoryBound(to: Float.self),
                  let r = bufs[1].mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            ring.read(l, r, count: Int(frameCount), target: target)
            ramp.apply(l, r, count: Int(frameCount), target: Float(bitPattern: sh.auxGain.load(ordering: .relaxed)))
            sh.notePeak(aux: true, l, r, Int(frameCount))
            return noErr
        }
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: fmt)
        auxNode = node
        auxRing = ring
    }

    public func detachAux() {
        if let n = auxNode { engine.detach(n) }
        auxNode = nil
        auxRing = nil
    }

    /// Picos mandados à saída por canal desde a última chamada (lê e zera).
    public func takeChannelPeaks() -> (show: Float, aux: Float) {
        (Float(bitPattern: shared.showOutPeak.exchange(0, ordering: .relaxed)),
         Float(bitPattern: shared.auxOutPeak.exchange(0, ordering: .relaxed)))
    }

    public func setChannelGains(show: Float, aux: Float) {
        shared.showGain.store(show.bitPattern, ordering: .relaxed)
        shared.auxGain.store(aux.bitPattern, ordering: .relaxed)
    }

    public func start() throws {
        if !engine.isRunning {
            engine.prepare()
            try engine.start()
        }
    }

    public var isRunning: Bool { engine.isRunning }

    /// Monta o plano a partir do projeto e troca de uma vez.
    /// `silencing`: clipes que a troca de pista (Tocar B) mantinha mudos; seguem mudos no plano novo.
    public func install(project: Project, silencing clipIDs: Set<UUID> = []) {
        configure(sampleRate: project.sampleRate)
        let plan = MixPlan(project: project)
        var used: [String: ClipStream] = [:]
        let streams: [ClipStream?] = plan.entries.map { e in
            guard let m = project.media(e.mediaID), m.frames > 0 else { return nil }
            // Um fluxo por clipe: a mesma música duas vezes na timeline (fila) não divide os blocos.
            let key = "\(e.clipID)|\(m.path)|\(e.sourceIn)|\(e.length)|\(project.sampleRate)|\(m.modified?.timeIntervalSince1970 ?? 0)"
            let s = streamCache[key] ?? ClipStream(key: key, url: m.url, length: e.length, sourceIn: e.sourceIn,
                                                   timelineRate: project.sampleRate, mediaRate: m.sampleRate)
            used[key] = s
            return s
        }
        streamCache = used
        let carried = clipIDs.isEmpty ? nil : CueMask(plan: plan, silencing: clipIDs)
        let g = PlaybackGraph(plan: plan, streams: streams, carriedMask: carried.flatMap { $0.isEmpty ? nil : $0 })
        let um = Unmanaged.passRetained(g)
        let old = shared.graph.exchange(um.toOpaque(), ordering: .acquiringAndReleasing)
        if let old { retired.append((Unmanaged<PlaybackGraph>.fromOpaque(old), Date())) }
        currentGraph = g
        loader.setGraph(g)
        releaseRetired()
    }

    public func releaseRetired() {
        let now = Date()
        retired.removeAll { item in
            if now.timeIntervalSince(item.1) > 3 { item.0.release(); return true }
            return false
        }
    }

    public var position: Int64 { shared.position.load(ordering: .relaxed) }
    public var isPlayRequested: Bool { shared.playRequest.load(ordering: .relaxed) }

    public func play() {
        shared.finished.store(false, ordering: .relaxed)
        shared.held.store(-1, ordering: .relaxed)
        shared.playRequest.store(true, ordering: .releasing)
    }

    /// Ponto em que a reprodução parou numa parada do roteiro, se parou.
    public var heldAt: Int64? {
        let h = shared.held.load(ordering: .acquiring)
        return h >= 0 ? h : nil
    }

    private var holdPoints: [Int64] = []
    /// Listas substituídas ficam retidas por alguns segundos: o callback pode estar lendo.
    private var retiredHolds: [(Unmanaged<HoldList>, Date)] = []

    /// Paradas do roteiro (tempos em amostras). Lista vazia: toca direto.
    public func setHolds(_ points: [Int64]) {
        let sorted = Array(Set(points.filter { $0 > 0 })).sorted()
        guard sorted != holdPoints else { return }
        holdPoints = sorted
        let raw: UnsafeMutableRawPointer? = sorted.isEmpty ? nil : Unmanaged.passRetained(HoldList(sorted)).toOpaque()
        let old = shared.holds.exchange(raw, ordering: .acquiringAndReleasing)
        let now = Date()
        if let old { retiredHolds.append((Unmanaged<HoldList>.fromOpaque(old), now)) }
        retiredHolds.removeAll { item in
            if now.timeIntervalSince(item.1) > 3 { item.0.release(); return true }
            return false
        }
    }
    public func pause() { shared.playRequest.store(false, ordering: .releasing) }

    /// Máscaras já entregues ao callback: ficam vivas até o fim da sessão (são pequenas),
    /// para o callback nunca ler uma máscara liberada.
    private var masks: [CueMask] = []

    /// Salto deliberado: prepara a mídia no destino e só então move a agulha.
    /// `silencing`: troca de pista (agulha B); esses clipes ficam mudos a partir do salto.
    /// Um salto comum (sem ela) desfaz a máscara anterior.
    public func seek(to t: Int64, silencing clipIDs: Set<UUID> = []) {
        let total = currentGraph?.plan.total ?? 0
        let clamped = max(0, min(t, total))
        loader.prefetch(at: clamped)
        var raw: UnsafeMutableRawPointer?
        if !clipIDs.isEmpty, let plan = currentGraph?.plan {
            let m = CueMask(plan: plan, silencing: clipIDs)
            if !m.isEmpty {
                masks.append(m)
                raw = Unmanaged.passUnretained(m).toOpaque()
            }
        }
        shared.seekMask.store(raw, ordering: .releasing)
        shared.held.store(-1, ordering: .relaxed)
        if !engine.isRunning {
            shared.position.store(clamped, ordering: .relaxed)
        }
        shared.seekRequest.store(clamped, ordering: .releasing)
    }

    /// Picos desde a última leitura (para o medidor).
    public func takePeaks() -> (Float, Float, Bool) {
        let l = Float(bitPattern: shared.peakL.exchange(0, ordering: .relaxed))
        let r = Float(bitPattern: shared.peakR.exchange(0, ordering: .relaxed))
        return (l, r, shared.clipLatch.load(ordering: .relaxed))
    }

    public func resetClip() { shared.clipLatch.store(false, ordering: .relaxed) }

    // MARK: Render offline (verificações)

    /// Põe o motor em modo de render manual (sem dispositivo), para conferir o caminho real
    /// de streaming, conversão de taxa, mixer e rampas.
    public func enableOfflineRendering(maxFrames: AVAudioFrameCount = 4096) throws {
        engine.stop()
        let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 2, interleaved: false)!
        try engine.enableManualRenderingMode(.offline, format: fmt, maximumFrameCount: maxFrames)
        try engine.start()
    }

    /// Carrega já os blocos da janela atual (no uso normal isso roda a cada 25 ms).
    public func fillBuffersNow() { loader.fillNow() }

    public func renderOffline(frames: AVAudioFrameCount) throws -> AVAudioPCMBuffer {
        let buf = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: frames)!
        _ = try engine.renderOffline(frames, to: buf)
        return buf
    }

    // MARK: Saída

    public func setOutputDevice(_ id: AudioDeviceID) -> Bool {
        guard let au = engine.outputNode.audioUnit else { return false }
        let wasRunning = engine.isRunning
        if wasRunning { engine.stop() }
        var dev = id
        let st = AudioUnitSetProperty(au, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                      &dev, UInt32(MemoryLayout<AudioDeviceID>.size))
        if wasRunning { try? start() }
        return st == noErr
    }

    public func currentOutputDevice() -> AudioDeviceID? {
        guard let au = engine.outputNode.audioUnit else { return nil }
        var dev = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let st = AudioUnitGetProperty(au, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &dev, &size)
        return st == noErr ? dev : nil
    }
}
