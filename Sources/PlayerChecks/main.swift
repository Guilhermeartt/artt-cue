import Foundation
import AVFoundation
import PlayerCore

// Verificações do núcleo: geometria das transições, ganho, mixer (precisão de amostra),
// pausa/retomada no meio do envelope, gravação e leitura de projeto, importação SESX.
// Uso: swift run PlayerChecks [sessao.sesx ...]

var failures = 0
var passes = 0

func check(_ cond: @autoclosure () -> Bool, _ what: String, file: String = #file, line: Int = #line) {
    if cond() { passes += 1 } else { failures += 1; print("FALHA [\(line)]: \(what)") }
}

func near(_ a: Double, _ b: Double, _ tol: Double = 1e-4) -> Bool { abs(a - b) <= tol }
func near(_ a: Float, _ b: Double, _ tol: Double = 1e-4) -> Bool { abs(Double(a) - b) <= tol }

let sr = 1000.0 // taxa fictícia: 1 amostra = 1 ms, facilita conferir

func makeSequenceProject(lengthsSec: [Double], links: [(TransitionKind, Double)]) -> Project {
    var p = Project(name: "teste", sampleRate: sr, mode: .sequence)
    p.tracks = [Track(name: "A"), Track(name: "B")]
    for (i, l) in lengthsSec.enumerated() {
        let m = Media(path: "/tmp/m\(i).wav", sampleRate: sr, channels: 1, frames: Int64(l * sr), fileSize: 0, modified: nil)
        p.media.append(m)
        let c = Clip(name: "M\(i)", trackID: p.tracks[0].id, mediaID: m.id, start: 0, length: Int64(l * sr), sourceIn: 0, color: .azul)
        p.clips.append(c)
        p.songs.append(Song(name: "M\(i)", color: .azul, clipIDs: [c.id]))
    }
    for (i, l) in links.enumerated() {
        p.links.append(Link(fromSongID: p.songs[i].id, kind: l.0, duration: l.1))
    }
    p.applySequenceLayout()
    return p
}

// 1. Geometria: corte, crossfade e pausa
do {
    let p = makeSequenceProject(lengthsSec: [10, 8, 6, 5], links: [(.cut, 0), (.crossfade, 2), (.pause, 3)])
    let starts = p.sequenceClips().map(\.start)
    check(starts == [0, 10_000, 16_000, 25_000], "inícios corte/crossfade/pausa: \(starts)")
    check(p.duration == 30_000, "duração total \(p.duration)")
    let lanes = p.sequenceClips().map { c in p.tracks.firstIndex { $0.id == c.trackID }! }
    check(lanes == [0, 0, 1, 0], "trilhas empilhadas no crossfade: \(lanes)")
    check(p.sequenceClips()[1].fadeOut.length == 2000 && p.sequenceClips()[2].fadeIn.length == 2000, "fades do crossfade")
    check(p.sequenceClips()[1].fadeOut.curve == .equalPower, "curva de potência constante")
}

// 2. Crossfade maior que o material é recusado
do {
    let r = SequenceLayout.compute(lengths: [5000, 3000], links: [(.crossfade, 4000)])
    check(r.errors[0] != nil, "crossfade inválido sinalizado")
    check(r.starts[1] == 2000, "crossfade limitado ao material de B: \(r.starts)")
}

// 3. Prévia de deslocamento ao mudar a ligação
do {
    let p = makeSequenceProject(lengthsSec: [10, 8, 6], links: [(.cut, 0), (.cut, 0)])
    let shifts = p.previewLinkChange(Link(fromSongID: p.songs[0].id, kind: .pause, duration: 2))
    check(shifts.count == 2 && shifts.allSatisfy { $0.shift == 2000 }, "B e seguintes deslocadas +2 s: \(shifts)")
}

// 4. Envelope
do {
    let pts = [GainPoint(time: 0, db: 0), GainPoint(time: 1000, db: -20), GainPoint(time: 2000, db: Gain.silenceDB)]
    check(near(Gain.envelopeDB(pts, at: 500), -10, 1e-6), "interpolação linear em dB")
    check(near(Gain.envelopeDB(pts, at: -50), 0), "antes do primeiro ponto vale o primeiro")
    check(Gain.envelopeDB(pts, at: 5000) == Gain.silenceDB, "depois do último vale o último")
    let lin = Gain.envelopeLinear(times: pts.map(\.time), dbs: pts.map(\.db), at: 1500)
    check(near(lin, 0.05, 1e-9), "descida até o silêncio em ganho linear: \(lin)")
    check(Gain.envelopeLinear(times: [], dbs: [], at: 10) == 1, "sem pontos = 0 dB")
    check(near(Gain.linear(-6.0206), 0.5, 1e-4), "dB → linear")
}

// 5. Mixer: corte seco com precisão de amostra
do {
    var p = makeSequenceProject(lengthsSec: [1, 1], links: [(.cut, 0)])
    p.applySequenceLayout()
    let plan = MixPlan(project: p)
    let reader = MemoryClipReader(data: [Array(repeating: 0.5, count: 1000), Array(repeating: 0.25, count: 1000)])
    let out = Mixer.renderOffline(plan: plan, reader: reader, from: 0, frames: 2100, block: 333)
    check(near(out.left[999], 0.5) && near(out.left[1000], 0.25), "corte em 1000: \(out.left[999]) \(out.left[1000])")
    check(near(out.left[2050], 0), "silêncio após o fim")
}

// 6. Crossfade de potência constante
do {
    let p = makeSequenceProject(lengthsSec: [2, 2], links: [(.crossfade, 1)])
    let plan = MixPlan(project: p)
    let reader = MemoryClipReader(data: [Array(repeating: 1, count: 2000), Array(repeating: 1, count: 2000)])
    let out = Mixer.renderOffline(plan: plan, reader: reader, from: 0, frames: 3000)
    check(near(out.left[999], 1), "antes do crossfade só A")
    check(near(out.left[1000], 1, 1e-3), "início: A=1, B=0 → \(out.left[1000])")
    check(near(out.left[1500], 2 * sin(Double.pi / 4), 1e-3), "meio: 2·sen(π/4) → \(out.left[1500])")
    check(near(out.left[2500], 1), "depois só B")
}

// 7. Pausa temporizada gera silêncio na timeline
do {
    let p = makeSequenceProject(lengthsSec: [1, 1], links: [(.pause, 0.5)])
    let plan = MixPlan(project: p)
    let reader = MemoryClipReader(data: [Array(repeating: 1, count: 1000), Array(repeating: 1, count: 1000)])
    let out = Mixer.renderOffline(plan: plan, reader: reader, from: 0, frames: 2600)
    check(near(out.left[1200], 0) && near(out.left[1499], 0) && near(out.left[1500], 1), "silêncio de 0,5 s e entrada de B")
}

// 8. Retomada no meio de um envelope recupera o ganho certo
do {
    var p = makeSequenceProject(lengthsSec: [3], links: [])
    p.clips[0].envelope = [GainPoint(time: 1000, db: 0), GainPoint(time: 2000, db: -12)]
    p.clips[0].gainDB = -3
    let plan = MixPlan(project: p)
    let reader = MemoryClipReader(data: [Array(repeating: 1, count: 3000)])
    let full = Mixer.renderOffline(plan: plan, reader: reader, from: 0, frames: 3000)
    let resumed = Mixer.renderOffline(plan: plan, reader: reader, from: 1537, frames: 100)
    check(zip(full.left[1537..<1637], resumed.left).allSatisfy { $0 == $1 }, "retomada idêntica ao render contínuo")
    let expected = Gain.linear(-3) * Gain.linear(-6)
    check(near(full.left[1500], expected, 1e-4), "ganho base −3 dB + envelope −6 dB no meio: \(full.left[1500])")
}

// 8b. Troca de pista (agulha B): só a música de B soa, e em volume cheio desde o 1º quadro
do {
    let p = makeSequenceProject(lengthsSec: [2, 2], links: [(.crossfade, 1)])
    let plan = MixPlan(project: p)
    let reader = MemoryClipReader(data: [Array(repeating: 1, count: 2000), Array(repeating: 1, count: 2000)])
    let bStart = p.clips[1].start // 1000: B entra cruzando com A
    let normal = Mixer.renderOffline(plan: plan, reader: reader, from: bStart, frames: 1200)
    check(normal.left[0] > 0.9 && normal.left[0] < 1.1, "sem máscara: no início de B ainda soa A (crossfade) → \(normal.left[0])")
    let mask = CueMask(plan: plan, silencing: [p.clips[0].id])
    check(mask.silenced == [true, false] && mask.dropFadeIn == [false, true], "máscara: A mudo; B sem o fade do crossfade")
    let cue = Mixer.renderOffline(plan: plan, reader: reader, from: bStart, frames: 1200, mask: mask)
    check(cue.left.allSatisfy { near($0, 1) }, "com máscara: só B, ganho 1 desde o primeiro quadro")
    var q = p
    q.clips[1].fadeIn = Fade(length: 300, curve: .linear)
    let plan2 = MixPlan(project: q)
    let mask2 = CueMask(plan: plan2, silencing: [])
    check(mask2.isEmpty && mask2.dropFadeIn == [false, false], "sem clipe silenciado, nenhum fade é tirado")
    let other = Mixer.renderOffline(plan: plan2, reader: reader, from: bStart, frames: 10, mask: mask)
    check(other.left[0] > 0.9, "máscara de outro plano é ignorada")
}

// 9. Gravar e reabrir
do {
    var p = makeSequenceProject(lengthsSec: [10, 8], links: [(.crossfade, 2)])
    p.clips[0].color = .violeta
    p.clips[0].envelope = [GainPoint(time: 500, db: -3)]
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("player-checks-\(UUID().uuidString)")
    try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let url = dir.appendingPathComponent("teste.espetaculo")
    let saved = try! ProjectStore.save(p, to: url)
    let saved2 = try! ProjectStore.save(saved, to: url)
    let back = try! ProjectStore.load(url)
    check(back == saved2, "projeto reaberto igual ao gravado")
    check(back.revision == 2, "revisão incrementada")
    check(FileManager.default.fileExists(atPath: ProjectStore.backupURL(for: url).path), "cópia da revisão anterior")
    try? FileManager.default.removeItem(at: dir)
}

// 10. Curva de fader do Audition
do {
    check(near(Gain.auditionFaderValueToDB(0.74), 0, 0.05), "fader 0,74 ≈ 0 dB")
    check(near(Gain.auditionFaderValueToDB(0.22), -24, 0.2), "fader 0,22 ≈ −24 dB")
    check(near(Gain.auditionFaderValueToDB(Gain.dbToAuditionFaderValue(-10)), -10, 1e-9), "ida e volta")
}

// 11. Sessões SESX reais passadas na linha de comando
func probe(_ url: URL) -> MediaInfo? {
    guard let f = try? AVAudioFile(forReading: url) else { return nil }
    return MediaInfo(sampleRate: f.fileFormat.sampleRate, channels: Int(f.fileFormat.channelCount), frames: f.length)
}

// Projeto de demonstração: swift run PlayerChecks --demo <pasta>
// Gera 4 músicas de teste (44,1 kHz, para exercitar a conversão para 48 kHz) e um projeto
// com corte, crossfade de 3 s, pausa de 2 s e um envelope de volume.
func writeDemo(to dir: URL) throws {
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let rate = 44_100.0
    let specs: [(String, Double, Double, Double)] = [ // nome, segundos, frequência, batida
        ("01 Abertura", 24, 220, 2), ("02 Valsa", 30, 330, 3), ("03 Solo", 20, 440, 4), ("04 Final", 26, 262, 1.5),
    ]
    var project = Project(name: "Demonstração", sampleRate: 48_000, mode: .sequence)
    project.tracks = [Track(name: "A"), Track(name: "B")]
    for (i, spec) in specs.enumerated() {
        let url = dir.appendingPathComponent("\(spec.0).wav")
        let fmt = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
        let file = try AVAudioFile(forWriting: url, settings: fmt.settings)
        let frames = AVAudioFrameCount(spec.1 * rate)
        let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: frames)!
        buf.frameLength = frames
        for n in 0..<Int(frames) {
            let t = Double(n) / rate
            let beat = 0.55 + 0.45 * pow(sin(.pi * t * spec.3 / 2), 8)
            let swell = min(1, t / 1.5) * min(1, (spec.1 - t) / 1.5)
            let v = Float(0.35 * beat * swell * (sin(2 * .pi * spec.2 * t) + 0.3 * sin(2 * .pi * spec.2 * 2.01 * t)))
            buf.floatChannelData![0][n] = v
            buf.floatChannelData![1][n] = v * 0.9
        }
        try file.write(from: buf)
        let attrs = MediaLocator.fileAttributes(url)
        let m = Media(path: url.path, sampleRate: rate, channels: 2, frames: Int64(frames), fileSize: attrs.size, modified: attrs.modified)
        project.media.append(m)
        let color = ClipColor.cycling(i)
        let c = Clip(name: spec.0, trackID: project.tracks[0].id, mediaID: m.id, start: 0,
                     length: Int64((Double(frames) * 48_000 / rate).rounded(.down)), sourceIn: 0, color: color)
        project.clips.append(c)
        project.songs.append(Song(name: spec.0, color: color, clipIDs: [c.id]))
    }
    project.links = [
        Link(fromSongID: project.songs[0].id, kind: .cut),
        Link(fromSongID: project.songs[1].id, kind: .crossfade, duration: 3),
        Link(fromSongID: project.songs[2].id, kind: .pause, duration: 2),
    ]
    project.clips[1].envelope = [GainPoint(time: 48_000 * 8, db: 0), GainPoint(time: 48_000 * 12, db: -12), GainPoint(time: 48_000 * 18, db: -12), GainPoint(time: 48_000 * 20, db: 0)]
    project.applySequenceLayout()
    try ProjectStore.save(project, to: dir.appendingPathComponent("Demonstração.espetaculo"))
    print("Demonstração em \(dir.path)")
}

/// Decodifica a mídia inteira na taxa da timeline (referência; só para verificação).
func decodeLeft(url: URL, sourceIn: Int64, length: Int64, rate: Double) throws -> [Float] {
    let file = try AVAudioFile(forReading: url)
    let inFmt = file.processingFormat
    let outFmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: inFmt.channelCount, interleaved: false)!
    file.framePosition = sourceIn
    var out: [Float] = []
    if inFmt.sampleRate == rate {
        let buf = AVAudioPCMBuffer(pcmFormat: inFmt, frameCapacity: AVAudioFrameCount(length))!
        try file.read(into: buf, frameCount: AVAudioFrameCount(length))
        out = Array(UnsafeBufferPointer(start: buf.floatChannelData![0], count: Int(buf.frameLength)))
    } else {
        let conv = AVAudioConverter(from: inFmt, to: outFmt)!
        let ob = AVAudioPCMBuffer(pcmFormat: outFmt, frameCapacity: AVAudioFrameCount(length))!
        var ended = false
        _ = conv.convert(to: ob, error: nil) { packets, st in
            if ended || file.framePosition >= file.length { ended = true; st.pointee = .endOfStream; return nil }
            let n = AVAudioFrameCount(min(Int64(packets), file.length - file.framePosition, 8192))
            let b = AVAudioPCMBuffer(pcmFormat: inFmt, frameCapacity: n)!
            try? file.read(into: b, frameCount: n)
            if b.frameLength == 0 { ended = true; st.pointee = .endOfStream; return nil }
            st.pointee = .haveData
            return b
        }
        out = Array(UnsafeBufferPointer(start: ob.floatChannelData![0], count: Int(ob.frameLength)))
    }
    if out.count < Int(length) { out += [Float](repeating: 0, count: Int(length) - out.count) }
    return out
}

/// Motor real (streaming do disco, conversão de taxa, mixer, rampas) contra a referência.
func engineCheck(projectURL: URL) throws {
    let p = try ProjectStore.load(projectURL)
    let plan = MixPlan(project: p)
    let data = try plan.entries.map { e -> [Float] in
        try decodeLeft(url: p.media(e.mediaID)!.url, sourceIn: e.sourceIn, length: e.length, rate: p.sampleRate)
    }
    let total = Int(p.duration)
    let ref = Mixer.renderOffline(plan: plan, reader: MemoryClipReader(data: data), from: 0, frames: total + 4800).left

    let eng = PlaybackEngine()
    eng.install(project: p)
    try eng.enableOfflineRendering()
    let chunk: AVAudioFrameCount = 4096
    func render(_ frames: Int) throws -> [Float] {
        var out: [Float] = []
        while out.count < frames {
            eng.fillBuffersNow()
            let b = try eng.renderOffline(frames: chunk)
            out += UnsafeBufferPointer(start: b.floatChannelData![0], count: Int(b.frameLength))
        }
        return Array(out.prefix(frames))
    }

    // 1. Espetáculo inteiro do início
    eng.seek(to: 0)
    eng.play()
    let full = try render(total + 4800)
    let ramp = Int(0.005 * p.sampleRate) + 2
    var maxDiff: Float = 0, at = 0
    for i in ramp..<full.count where abs(full[i] - ref[i]) > maxDiff { maxDiff = abs(full[i] - ref[i]); at = i }
    print(String(format: "motor x referência: diferença máxima %.2e (em %.3f s)", maxDiff, Double(at) / p.sampleRate))
    check(maxDiff < 1e-4, "motor real igual ao mixer de referência (\(maxDiff))")
    check(eng.shared.finished.load(ordering: .relaxed), "fim do espetáculo sinalizado")
    check(eng.position == Int64(total), "posição final conservada (\(eng.position) vs \(total))")
    // Pausa temporizada: silêncio exato entre 03 e 04
    let seq = p.sequenceClips()
    if seq.count >= 4 {
        let a = Int(seq[2].end), b = Int(seq[3].start)
        check(full[(a + 10)..<(b - 10)].allSatisfy { $0 == 0 }, "silêncio exato na pausa temporizada")
        check(full[b + 4800] != 0, "música seguinte entra sozinha após a pausa")
    }

    // 2. Pausa e retomada no mesmo ponto (inclusive no meio do crossfade)
    let xfadeMid = Int64(seq.count > 2 ? (seq[2].start + seq[1].end) / 2 : 0)
    eng.seek(to: xfadeMid - 24_000)
    eng.play()
    _ = try render(24_000)
    eng.pause()
    _ = try render(8192)
    let paused = eng.position
    check(abs(paused - xfadeMid) < 4096 + Int64(ramp), "pausa no meio do crossfade conserva o instante (\(paused) vs \(xfadeMid))")
    _ = try render(48_000) // tempo parado
    check(eng.position == paused, "pausado não anda")
    eng.play()
    let resumed = try render(48_000)
    // Depois da rampa de entrada, idêntico à referência a partir do ponto pausado
    let base = Int(paused)
    var d2: Float = 0
    for i in (ramp + 64)..<resumed.count { d2 = max(d2, abs(resumed[i] - ref[base + i])) }
    check(d2 < 1e-4, "retomada continua do ponto pausado (diferença \(d2))")

    // 3. Salto deliberado preserva o estado tocando
    eng.seek(to: Int64(10 * p.sampleRate))
    _ = try render(9600)
    check(eng.isPlayRequested, "salto durante a reprodução continua tocando")
    check(abs(eng.position - Int64(10 * p.sampleRate) - 9600) < 4096, "salto aplicado na posição pedida (\(eng.position))")
    eng.pause()

    // 4. Paradas do roteiro: para no ponto exato, em silêncio, e só segue com uma nova ordem
    _ = try render(8192)
    if seq.count >= 4 {
        let sr = Int64(p.sampleRate)
        let h = seq[3].start // início da música 4, depois da pausa temporizada
        eng.setHolds([h])
        eng.seek(to: h - 3 * sr)
        eng.play()
        let before = try render(Int(4 * sr))
        check(eng.heldAt == h && eng.position == h && !eng.isPlayRequested, "para na parada do roteiro (\(eng.position) vs \(h))")
        let lead = Int(3 * sr)
        var d3: Float = 0
        var at3 = 0
        for i in (ramp + 64)..<(lead - ramp - 2) where abs(before[i] - ref[Int(h) - lead + i]) > d3 { d3 = abs(before[i] - ref[Int(h) - lead + i]); at3 = i }
        if d3 >= 1e-4 { print("detalhe da parada: i=\(at3) de \(lead), motor \(before[at3]) ref \(ref[Int(h) - lead + at3]), h=\(h), seq3.end=\(seq[2].end), primeiro não nulo \(before.firstIndex { $0 != 0 } ?? -1)") }
        check(d3 < 1e-4, "até a parada, igual à referência (\(d3))")
        check(before[lead...].allSatisfy { $0 == 0 }, "depois da parada, silêncio")
        _ = try render(48_000)
        check(eng.position == h && eng.heldAt == h, "parado na parada não anda")
        eng.play()
        let after = try render(48_000)
        check(eng.heldAt == nil && eng.isPlayRequested, "nova ordem segue depois da parada")
        var d4: Float = 0
        for i in (ramp + 64)..<after.count { d4 = max(d4, abs(after[i] - ref[Int(h) + i])) }
        check(d4 < 1e-4, "segue do ponto da parada, igual à referência (\(d4))")
        eng.pause()
        _ = try render(8192)
        // No meio da música: rampa curta até o ponto, sem estalo
        let h2 = seq[0].start + 10 * sr
        eng.setHolds([h2, h])
        eng.seek(to: h2 - sr)
        eng.play()
        let mid = try render(Int(2 * sr))
        let edge = Int(sr)
        let tail = mid[(edge - 8)..<edge].map { abs($0) }.max() ?? 1
        let body = mid[(edge - 4800)..<(edge - 2400)].map { abs($0) }.max() ?? 0
        check(eng.position == h2 && eng.heldAt == h2, "parada no meio da música")
        check(body > 0.05 && tail < body * 0.05, "chega à parada em rampa, sem estalo (fim \(tail), antes \(body))")
        check(mid[edge...].allSatisfy { $0 == 0 }, "silêncio depois da parada no meio da música")
        eng.seek(to: 0)
        check(eng.heldAt == nil, "salto tira o estado de parada")
        _ = try render(8192)
        // Sem paradas: passa direto
        eng.setHolds([])
        eng.seek(to: h2 - sr)
        eng.play()
        _ = try render(Int(2 * sr))
        check(eng.heldAt == nil && eng.isPlayRequested && eng.position > h2, "sem paradas, passa direto")
        eng.pause()
    }

    // 5. Fila ao vivo: a música 3 entra depois da 1 com a 1 tocando; o motor troca o plano sem parar
    //    e o som segue igual à referência do projeto novo (antes e depois do encaixe).
    _ = try render(8192)
    if seq.count >= 3 {
        let sr = Int64(p.sampleRate)
        eng.setHolds([])
        let t0 = seq[0].end - 6 * sr
        eng.seek(to: t0)
        eng.play()
        let first = try render(24 * Int(chunk)) // blocos inteiros: o render não descarta nada antes do encaixe
        var q = p
        LiveQueue.insert(&q, song: p.songs[2].id, at: eng.position)
        eng.install(project: q)
        let rest = try render(Int(10 * sr))
        let plan2 = MixPlan(project: q)
        let data2 = try plan2.entries.map { e -> [Float] in
            try decodeLeft(url: q.media(e.mediaID)!.url, sourceIn: e.sourceIn, length: e.length, rate: q.sampleRate)
        }
        let ref2 = Mixer.renderOffline(plan: plan2, reader: MemoryClipReader(data: data2), from: t0, frames: first.count + rest.count).left
        let got = first + rest
        var d5: Float = 0, at5 = 0
        for i in (ramp + 64)..<got.count where abs(got[i] - ref2[i]) > d5 { d5 = abs(got[i] - ref2[i]); at5 = i }
        print(String(format: "fila no motor: diferença máxima %.2e (em %.3f s depois do salto)", d5, Double(at5) / p.sampleRate))
        if d5 >= 1e-4 {
            print("  t0=\(t0) fimM1=\(seq[0].end) insert@\(Int64(first.count) + t0) spans=\(LiveQueue.spans(q).map { "\(q.song($0.songID)!.name)@\($0.start)-\($0.end)" })")
            for k in stride(from: max(0, at5 - 3), to: at5 + 4, by: 1) { print("  i=\(k) motor \(got[k]) ref \(ref2[k])") }
            let firstBad = (ramp + 64..<got.count).first { abs(got[$0] - ref2[$0]) > 1e-4 } ?? -1
            print("  primeira diferença em \(Double(firstBad) / p.sampleRate) s; motor nulo de lá por \((firstBad..<min(got.count, firstBad + 200000)).prefix { got[$0] == 0 }.count) amostras")
            print("  links: \(p.links.map { "\($0.kind)/\($0.duration)" }), mídias=\(q.media.count), entradas plano2=\(plan2.entries.count)")
        }
        check(d5 < 1e-4, "fila no motor: troca de plano tocando, sem corte, e a música pedida entra no fim da atual (\(d5))")
        let qStart = LiveQueue.spans(q).first { q.song($0.songID)?.queuedAt != nil }!.start
        check(qStart == seq[0].end || p.link(from: p.songs[0].id)?.kind != .cut, "fila no motor: entra onde a 2ª entraria")
        check(got[Int(qStart - t0) + 4800] != 0, "fila no motor: a música pedida soa")
        eng.pause()

        // 6. Tocar B no meio do crossfade (a música que saía fica muda) e fila em seguida:
        //    o silêncio continua valendo no plano novo; um salto comum o desfaz.
        eng.install(project: p) // volta ao projeto sem a fila do passo 5
        _ = try render(8192)
        let muted: Set<UUID> = [seq[1].id]
        let t1 = (seq[2].start + seq[1].end) / 2 - sr
        eng.seek(to: t1, silencing: muted)
        eng.play()
        let m1 = try render(8 * Int(chunk))
        var q2 = p
        LiveQueue.insert(&q2, song: p.songs[0].id, at: eng.position)
        eng.install(project: q2, silencing: muted)
        let m2 = try render(24 * Int(chunk))
        let plan3 = MixPlan(project: q2)
        let data3 = try plan3.entries.map { e -> [Float] in
            try decodeLeft(url: q2.media(e.mediaID)!.url, sourceIn: e.sourceIn, length: e.length, rate: q2.sampleRate)
        }
        let ref3 = Mixer.renderOffline(plan: plan3, reader: MemoryClipReader(data: data3), from: t1, frames: m1.count + m2.count,
                                       mask: CueMask(plan: plan3, silencing: muted)).left
        let got3 = m1 + m2
        var d6: Float = 0
        for i in (ramp + 64)..<got3.count { d6 = max(d6, abs(got3[i] - ref3[i])) }
        if d6 >= 1e-4 {
            let fb = ((ramp + 64)..<got3.count).first { abs(got3[$0] - ref3[$0]) > 1e-4 } ?? -1
            print("  d6: primeira diferença em \(fb) (m1=\(m1.count)), motor \(got3[fb]) ref \(ref3[fb]); t1=\(t1) seq1=\(seq[1].start)-\(seq[1].end) seq2=\(seq[2].start); pos=\(eng.position)")
        }
        check(d6 < 1e-4, "fila depois do Tocar B: a música silenciada continua muda no plano novo (\(d6))")
        // Salto comum: o silêncio trazido deixa de valer (a música volta a soar).
        let refOpen = Mixer.renderOffline(plan: plan3, reader: MemoryClipReader(data: data3), from: t1, frames: 8 * Int(chunk)).left
        eng.pause()
        _ = try render(8192)
        eng.seek(to: t1)
        eng.play()
        let open = try render(8 * Int(chunk))
        var d7: Float = 0
        for i in (ramp + 64)..<open.count { d7 = max(d7, abs(open[i] - refOpen[i])) }
        check(d7 < 1e-4, "salto comum depois disso desfaz o silêncio (\(d7))")
        eng.pause()
    }
}

var args = Array(CommandLine.arguments.dropFirst())
if let i = args.firstIndex(of: "--engine"), i + 1 < args.count {
    do { try engineCheck(projectURL: URL(fileURLWithPath: args[i + 1])) } catch { failures += 1; print("FALHA motor: \(error)") }
    args.removeSubrange(i...(i + 1))
}
// --relocar <projeto>: abre como o app abre (achando as músicas ao lado do projeto) e confere cada uma.
if let i = args.firstIndex(of: "--relocar"), i + 1 < args.count {
    let url = URL(fileURLWithPath: args[i + 1])
    do {
        let loaded = try ProjectStore.load(url)
        let (p, found) = MediaRelocator.relocateMissing(loaded, near: url)
        let issues = MediaCheck.verify(p, probe: probe)
        print("relocar: \(p.media.count) mídias, \(found) achadas ao lado do projeto, \(issues.count) pendente(s)")
        for issue in issues { print("  pendente: \(issue.text)") }
        check(issues.isEmpty, "todas as mídias do projeto abrem")
    } catch { failures += 1; print("FALHA relocar: \(error)") }
    args.removeSubrange(i...(i + 1))
}
// Fila ao vivo ("Tocar a seguir"): referência encaixada depois da que toca; a agulha segue para frente.
do {
    func signal(_ seed: Int, _ n: Int64) -> [Float] { (0..<Int(n)).map { Float(sin(Double($0 + seed * 977) * 0.0137)) * 0.5 } }
    /// Leitor que entrega a mídia de cada entrada do plano (a mesma mídia para a original e a referência).
    func reader(_ p: Project, _ plan: MixPlan) -> MemoryClipReader {
        MemoryClipReader(data: plan.entries.map { e in
            let mi = p.media.firstIndex { $0.id == e.mediaID } ?? 0
            return Array(signal(mi, p.media[mi].frames)[Int(e.sourceIn)...])
        })
    }
    func starts(_ p: Project) -> [String] {
        LiveQueue.spans(p).map { sp in "\(p.song(sp.songID)!.queuedAt != nil ? "↻" : "")\(p.song(sp.songID)!.name)@\(sp.start)" }
    }
    // M0 0–10, M1 10–18, M2 16–22 (crossfade 2), pausa 3, M3 25–30
    let original = makeSequenceProject(lengthsSec: [10, 8, 6, 5], links: [(.cut, 0), (.crossfade, 2), (.pause, 3)])
    var p = original
    let q1 = LiveQueue.insert(&p, song: original.songs[2].id, at: 5_000)
    check(q1 != nil && p.songs.map(\.name) == ["M0", "M2", "M1", "M2", "M3"], "fila: a música entra logo depois da que toca")
    check(starts(p) == ["M0@0", "↻M2@10000", "M1@16000", "M2@22000", "M3@31000"], "fila: as seguintes andam para frente (\(starts(p)))")
    let qClip = p.song(q1!)!.clipIDs.first.flatMap { p.clip($0) }
    let srcClip = p.clip(original.songs[2].clipIDs[0])
    check(qClip?.mediaID == original.songs[2].clipIDs.first.flatMap { original.clip($0)?.mediaID } && p.media.count == original.media.count,
          "fila: referência ao mesmo arquivo, sem mídia nova")
    check(qClip?.fadeIn == Fade.none && qClip?.fadeOut == Fade.none && srcClip?.fadeIn.length == 2_000,
          "fila: a referência entra com a transição da música anterior (corte), a original mantém o crossfade")
    check(p.clip(original.songs[0].clipIDs[0]) == original.clip(original.songs[0].clipIDs[0]), "fila: a música que toca não muda")
    // O som antes do encaixe é idêntico; depois, toca a referência.
    let planA = MixPlan(project: original), planB = MixPlan(project: p)
    let before = Mixer.renderOffline(plan: planA, reader: reader(original, planA), from: 0, frames: 10_000)
    let after = Mixer.renderOffline(plan: planB, reader: reader(p, planB), from: 0, frames: 16_000)
    check(Array(after.left[0..<10_000]) == before.left, "fila: até o encaixe o som é o mesmo (amostra a amostra)")
    let m2 = original.media.firstIndex { $0.id == srcClip?.mediaID }!
    check(Array(after.left[10_000..<16_000]) == Array(signal(m2, 6_000)), "fila: depois do encaixe toca a música pedida")
    // Segunda pedida antes de a primeira começar: entra depois dela (ordem da fila).
    let q2 = LiveQueue.insert(&p, song: original.songs[3].id, at: 6_000)
    check(p.songs.map(\.name) == ["M0", "M2", "M3", "M1", "M2", "M3"], "fila: a segunda pedida entra depois da primeira")
    check(LiveQueue.anchor(p, at: 12_000) == q2, "fila: com a 1ª pedida tocando e a 2ª esperando, a próxima entra depois da 2ª")
    check(LiveQueue.anchor(p, at: 17_000) == q2, "fila: com a 2ª pedida tocando, a próxima entra depois dela")
    // Tirar da fila devolve a ordem desenhada exatamente.
    check(LiveQueue.designed(p) == original, "fila: voltar à ordem desenhada devolve o projeto igual")
    let rt = try ProjectStore.decode(ProjectStore.encode(p))
    check(rt.songs.filter { $0.queuedAt != nil }.count == 2, "fila: a marca da fila grava e lê")
    check(!LiveQueue.adoptingQueue(p).songs.contains { $0.queuedAt != nil }, "fila: salvar com a fila torna a ordem tocada a desenhada")
    // No meio do crossfade M1→M2 (17 s), a M2 já entrou: a pedida vem depois dela.
    var x = original
    LiveQueue.insert(&x, song: original.songs[0].id, at: 17_000)
    check(x.songs.map(\.name) == ["M0", "M1", "M2", "M0", "M3"], "fila: no crossfade, entra depois da música que já entrou")
    // Sessão importada: posições preservadas; as seguintes andam o tamanho da pedida.
    var imp = Project(name: "imp", sampleRate: sr, mode: .imported)
    imp.tracks = [Track(name: "1"), Track(name: "2")]
    for (i, (a, b)) in [(0, 10_000), (12_000, 20_000), (19_000, 25_000)].enumerated() {
        let m = Media(path: "/tmp/i\(i).wav", sampleRate: sr, channels: 1, frames: Int64(b - a), fileSize: 0, modified: nil)
        imp.media.append(m)
        let c = Clip(name: "I\(i)", trackID: imp.tracks[i % 2].id, mediaID: m.id, start: Int64(a), length: Int64(b - a), sourceIn: 0, color: .verde)
        imp.clips.append(c)
        imp.songs.append(Song(name: "I\(i)", color: .verde, clipIDs: [c.id]))
    }
    var y = imp
    LiveQueue.insert(&y, song: imp.songs[2].id, at: 5_000)
    check(starts(y) == ["I0@0", "↻I2@12000", "I1@20000", "I2@27000"], "fila importada: entra no lugar da próxima e o intervalo se mantém (\(starts(y)))")
    check(LiveQueue.designed(y) == imp, "fila importada: tirar devolve as posições")
    var z = imp
    LiveQueue.insert(&z, song: imp.songs[0].id, at: 13_000)
    check(starts(z) == ["I0@0", "I1@12000", "↻I0@20000", "I2@30000"], "fila importada: com sobreposição, entra quando a atual acaba (\(starts(z)))")
    check(LiveQueue.designed(z) == imp, "fila importada: tirar devolve as posições (sobreposição)")
    // Arrastar da lista e soltar na timeline: metade da música decide antes/depois.
    // original: M0 0–10, M1 10–18, M2 16–22, M3 25–30
    let d1 = LiveQueue.dropTarget(original, at: 3_000)
    check(d1.after == nil && d1.time == 0, "soltar na 1ª metade da primeira: entra no começo")
    let d2 = LiveQueue.dropTarget(original, at: 15_000)
    check(d2.after == original.songs[1].id && d2.time == 16_000, "soltar na 2ª metade: entra depois dela, onde a seguinte entraria")
    let d3 = LiveQueue.dropTarget(original, at: 23_500)
    check(d3.after == original.songs[2].id && d3.time == 25_000, "soltar na pausa: entra depois da que acabou")
    var dr = original
    let nd = LiveQueue.insert(&dr, song: original.songs[0].id, after: d3.after, queuedAt: nil)
    check(dr.songs.map(\.name) == ["M0", "M1", "M2", "M0", "M3"] && dr.song(nd!)?.queuedAt == nil, "soltar: entra na ordem sem marca de fila quando parado")
    check(dr.media.count == original.media.count, "soltar: referência ao mesmo arquivo")
    check(LiveQueue.unchangedBefore(original, dr, at: 20_000), "soltar depois da que toca: pode tocando")
    var early = original
    LiveQueue.insert(&early, song: original.songs[3].id, after: nil, queuedAt: nil)
    check(!LiveQueue.unchangedBefore(original, early, at: 5_000), "soltar antes da que toca: recusado tocando")
    // Remover da timeline: sequência fecha o espaço; tocando, só o que ainda não começou.
    var rm = original
    LiveQueue.remove(&rm, songs: [original.songs[1].id])
    check(rm.songs.map(\.name) == ["M0", "M2", "M3"] && starts(rm) == ["M0@0", "M2@10000", "M3@19000"], "remover da timeline: as seguintes fecham o espaço (\(starts(rm)))")
    check(rm.media.count == original.media.count - 1, "remover: mídia sem uso sai do projeto (o arquivo não é apagado)")
    check(!LiveQueue.unchangedBefore(original, rm, at: 12_000) && LiveQueue.unchangedBefore(original, rm, at: 9_000),
          "remover tocando: só a que ainda não começou")
    var rmi = imp
    LiveQueue.remove(&rmi, songs: [imp.songs[1].id])
    check(starts(rmi) == ["I0@0", "I2@19000"], "remover na sessão importada: as outras ficam no lugar")
    // Registro da execução em texto.
    var e = ExecutionEntry(song: "M2", number: 3, queued: true, entry: .queue, wallStart: Date(timeIntervalSince1970: 0), from: 0)
    e.wallEnd = Date(timeIntervalSince1970: 6); e.to = 6
    let txt = ExecutionReport.text(project: p, entries: [e])
    check(txt.contains("↻ M2") && txt.contains("fila") && txt.contains("Ordem final na timeline"), "registro da execução em texto")
}

// Roteiro: anotações presas à música, leitura de projeto antigo e texto de importação.
do {
    var p = makeSequenceProject(lengthsSec: [10, 8, 6], links: [(.cut, 0), (.pause, 3)])
    // M0 0–10, M1 10–18, pausa 3, M2 21–27
    let a = p.placed(ShowNote(text: "Luz azul", kind: .luz), at: 12_000)      // 2 s dentro de M1
    let b = p.placed(ShowNote(text: "Fecha a cortina", kind: .cortina), at: 19_500) // na pausa → de M1
    let c = p.placed(ShowNote(text: "Abertura", kind: .inicio), at: 0)
    check(a.songID == p.songs[1].id && a.offset == 2_000, "anotação presa à música em que cai")
    check(b.songID == p.songs[1].id && b.offset == 9_500, "anotação na pausa fica com a música anterior")
    check(c.songID == p.songs[0].id && c.offset == 0, "anotação no início fica com a primeira música")
    p.noteList = [a, b, c]
    check(p.timedNotes().map(\.time) == [0, 12_000, 19_500], "anotações em ordem de tempo")
    // Pausa maior: a anotação da M2 acompanha; a da M1 não muda.
    let d = p.placed(ShowNote(text: "Cenário 2", kind: .cenario), at: 22_000)
    p.noteList.append(d)
    p.links[1].duration = 5
    p.applySequenceLayout()
    check(p.time(of: d) == 24_000 && p.time(of: a) == 12_000, "anotação anda junto quando a pausa muda")
    // Música removida: a anotação fica no tempo que tinha.
    let before = p
    p.songs.remove(at: 1)
    p.clips.removeAll { before.songs[1].clipIDs.contains($0.id) }
    p.reanchorNotes(previous: before)
    check(p.noteList.first { $0.id == a.id }?.songID == nil && p.noteList.first { $0.id == a.id }?.offset == 12_000,
          "música removida: anotação fica fixa no tempo")
    // Projeto sem roteiro grava sem a chave e projeto antigo (sem a chave) abre.
    let empty = makeSequenceProject(lengthsSec: [5], links: [])
    let json = String(data: try ProjectStore.encode(empty), encoding: .utf8) ?? ""
    check(!json.contains("\"notes\""), "projeto sem roteiro não grava a chave notes")
    check((try? ProjectStore.decode(Data(json.utf8)))?.noteList.isEmpty == true, "projeto antigo abre sem roteiro")
    let rt = try ProjectStore.decode(ProjectStore.encode(p))
    check(rt.noteList == p.noteList, "roteiro grava e lê igual")
    // Texto
    check(ScriptText.parseTime("03:09.50") == 189.5 && ScriptText.parseTime("1:02:03") == 3723 && ScriptText.parseTime("12,5") == 12.5,
          "tempo em mm:ss.cc, h:mm:ss e vírgula")
    check(ScriptText.parseTime("3:75") == nil && ScriptText.parseTime("abc") == nil, "tempo inválido recusado")
    let q = makeSequenceProject(lengthsSec: [10, 8], links: [(.cut, 0)])
    let r = ScriptText.parse("""
    # comentário
    00:00\tinício\tAbrem as cortinas
    2+00:03\tluz\tAzul geral
    00:15\t2+00:05\tCortina\tFecha
    00:17 cenário Troca rápida
    00:18 Aviso sem tipo
    xx\tluz\tinválida
    """)
    check(r.lines.count == 5 && r.errors.count == 1, "texto do roteiro: 5 linhas e 1 erro (\(r.errors))")
    let (ns, errs) = ScriptText.notes(from: r.lines, in: q)
    check(errs.isEmpty && ns.count == 5, "linhas viram anotações")
    var q2 = q; q2.noteList = ns
    check(q2.timedNotes().map { q2.seconds($0.time) } == [0, 13, 15, 17, 18], "tempos das anotações importadas")
    check(ns[3].kind == .cenario && ns[4].kind == .geral && ns[4].text == "Aviso sem tipo", "tipo com acento e linha sem tipo")
    let back = ScriptText.notes(from: ScriptText.parse(ScriptText.export(q2)).lines, in: q2).notes
    check(back.map(\.offset) == q2.noteList.map(\.offset) && back.map(\.songID) == q2.noteList.map(\.songID), "exportar e importar de volta dá o mesmo roteiro")
    check(ScriptText.notes(from: ScriptText.parse("9+00:01\tluz\tX").lines, in: q).errors.count == 1, "música inexistente vira erro")
    // Situações prontas e do espetáculo
    let cat = NoteTag.catalog
    check(Set(cat.map(\.id)).count == cat.count && Set(cat.map { foldName($0.name) }).count == cat.count, "situações prontas sem repetição")
    check(cat.allSatisfy { t in NoteKind.parse(t.name) == nil }, "nenhuma situação pronta tem nome de tipo")
    check(NoteTag.match("blackout", in: cat)?.id == "blecaute" && NoteTag.match("1o sinal", in: cat)?.id == "sinal-1"
          && NoteTag.matchName("1º SINAL", in: cat)?.id == "sinal-1" && NoteTag.match("stand by", in: cat)?.id == "posiciona",
          "situação por nome, sem acento e por outro nome")
    let sr = ScriptText.parse("""
    situação: Entrada do 9º ano = elenco
    00:05 Deixa: quando a Clara sai
    00:06 Posiciona a música
    00:07\t\tMúsica direto\t
    00:08 Entrada da Clara
    00:09 segue
    00:10 Fecha a cortina — troca para a neve
    00:11 Entrada do 9o ano
    00:12\t\tLuz\t
    """)
    let nt = sr.newTags.first
    check(sr.errors.isEmpty && sr.lines.count == 8 && sr.newTags.count == 1 && nt?.kind == .elenco, "texto com situações: 8 linhas e 1 situação nova (\(sr.errors))")
    check(sr.lines.map(\.tag) == ["deixa", "posiciona", "musica-direto", nil, "musica-direto", "fecha-cortina", nt?.id, nil],
          "situação reconhecida em cada linha (\(sr.lines.map { $0.tag ?? "-" }))")
    check(sr.lines.map(\.text) == ["quando a Clara sai", "", "", "Entrada da Clara", "", "troca para a neve", "", ""]
          && sr.lines[7].kind == .luz && sr.lines[0].kind == .musica, "texto livre fica livre e situação sem texto vale")
    var sp = q
    sp.noteTagList = sr.newTags
    sp.noteList = ScriptText.notes(from: sr.lines, in: sp).notes
    check(sp.noteChip(sp.noteList[0]) == "Deixa" && sp.noteChip(sp.noteList[3]) == nil && sp.noteChip(sp.noteList[7]) == "Luz"
          && sp.noteChip(ShowNote(text: "x", kind: .cortina, tag: "sumiu")) == "Cortina", "nome na etiqueta: situação, tipo ou nada")
    // Exportar e importar num projeto sem a situação própria: ela é recriada e as anotações batem.
    let exported = ScriptText.export(sp)
    let back2 = ScriptText.parse(exported, tags: q.allNoteTags)
    var sp2 = q
    sp2.noteTagList = back2.newTags
    sp2.noteList = ScriptText.notes(from: back2.lines, in: sp2).notes
    check(back2.errors.isEmpty && sp2.noteTagList.map(\.name) == ["Entrada do 9º ano"]
          && sp2.timedNotes().map { sp2.noteChip($0.note) ?? "" } == sp.timedNotes().map { sp.noteChip($0.note) ?? "" }
          && sp2.timedNotes().map(\.time) == sp.timedNotes().map(\.time), "exportar e importar leva as situações próprias")
    check(sp.noteTagNameProblem("deixa") != nil && sp.noteTagNameProblem("LUZ") != nil
          && sp.noteTagNameProblem("Entrada do 9o ano") != nil && sp.noteTagNameProblem("Entrada do 8º ano") == nil
          && sp.noteTagNameProblem("Entrada do 9º ano", excluding: nt?.id) == nil, "nome de situação nova conferido")
    if let id = nt?.id {
        sp.updateNoteTag(id, kind: .cenario)
        check(sp.noteList[6].kind == .cenario, "mudar o tipo da situação muda a cor das anotações dela")
        sp.removeNoteTag(id)
        check(sp.noteTagList.isEmpty && sp.noteList[6].tag == nil && sp.noteList[6].text == "Entrada do 9º ano",
              "apagar a situação deixa o nome no texto")
    }
    let rt2 = try ProjectStore.decode(ProjectStore.encode(sp2))
    check(rt2.noteTagList == sp2.noteTagList && rt2.noteList == sp2.noteList, "situações gravam e leem igual")
    // Paradas: a situação diz se para e espera o operador; a anotação pode mudar só para ela.
    var hp = q
    let deixa = hp.placed(ShowNote(text: "", kind: .musica, tag: "deixa"), at: 10_000)
    let posiciona = hp.placed(ShowNote(text: "", kind: .musica, tag: "posiciona"), at: 9_000)
    let pausa = hp.placed(ShowNote(text: "troca", kind: .pausa), at: 15_000)
    var direto = hp.placed(ShowNote(text: "", kind: .cortina, tag: "fecha-cortina"), at: 12_000)
    direto.stop = false
    let custom = NoteTag(name: "Troca para a neve", kind: .cenario, stops: true)
    hp.noteTagList = [custom]
    let neve = hp.placed(ShowNote(text: "", kind: .cenario, tag: custom.id), at: 16_000)
    hp.noteList = [deixa, posiciona, pausa, direto, neve]
    check(hp.noteStops(deixa) && !hp.noteStops(posiciona) && hp.noteStops(pausa) && !hp.noteStops(direto) && hp.noteStops(neve),
          "para: Deixa, Pausa e a do espetáculo; segue: Posiciona e Fecha a cortina marcada para seguir")
    check(hp.holdTimes() == [10_000, 15_000, 16_000], "tempos das paradas (\(hp.holdTimes()))")
    let ht = ScriptText.parse(ScriptText.export(hp), tags: q.allNoteTags)
    var hp2 = q
    hp2.noteTagList = ht.newTags
    hp2.noteList = ScriptText.notes(from: ht.lines, in: hp2).notes
    check(ht.errors.isEmpty && hp2.holdTimes() == hp.holdTimes() && hp2.noteTagList.first?.stops == true,
          "texto leva as paradas: (segue), (para) e a situação que para (\(ht.errors))")
    let sm = ScriptText.parse("00:05 Deixa (segue) quando a Clara sai\n00:06\t\tLuz geral (para)\t")
    check(sm.lines.map(\.stop) == [false, true] && sm.lines[0].text == "quando a Clara sai" && sm.lines[1].tag == "luz-geral",
          "(segue) e (para) no texto (\(sm.errors))")
} catch {
    failures += 1
    print("FALHA roteiro: \(error)")
}

if let i = args.firstIndex(of: "--demo"), i + 1 < args.count {
    do { try writeDemo(to: URL(fileURLWithPath: args[i + 1])) } catch { failures += 1; print("FALHA demo: \(error)") }
    args.removeSubrange(i...(i + 1))
}

for path in args {
    let url = URL(fileURLWithPath: path)
    do {
        let p = try SESXImporter.importSession(url: url, probe: probe)
        print("\n== \(url.lastPathComponent)")
        print("taxa \(Int(p.sampleRate)) Hz · \(p.tracks.count) trilha(s) · \(p.clips.count) clipe(s) · \(p.media.count) mídia(s) · duração \(Timecode.format(p.seconds(p.duration)))")
        for c in p.clips.prefix(12) {
            print("  - \(c.name) [\(c.color.name)] \(Timecode.format(p.seconds(c.start)))–\(Timecode.format(p.seconds(c.end))) ganho \(String(format: "%.2f", c.gainDB)) dB, \(c.envelope.count) ponto(s), fades \(c.fadeIn.length)/\(c.fadeOut.length)")
        }
        for item in p.origin?.report.items ?? [] {
            print("  [\(item.status.label)] \(item.feature): \(item.detail)")
        }
        // Reimportar a mesma sessão não deve gerar diferenças.
        let again = try SESXImporter.importSession(url: url, probe: probe)
        let plan = SessionUpdater.prepare(current: p, imported: again)
        check(plan.changes.isEmpty && plan.conflicts.isEmpty, "reimportação sem diferenças em \(url.lastPathComponent): \(plan.changes.map(\.text))")
        check(Set(plan.newProject.clips.map(\.id)) == Set(p.clips.map(\.id)), "identidade dos clipes preservada")
    } catch {
        failures += 1
        print("FALHA ao importar \(path): \(error.localizedDescription)")
    }
}

// Projetos recentes (Arquivo › Abrir recente)
do {
    var r: [String] = []
    r = RecentProjects.adding("/a/Ensaio.espetaculo", to: r)
    r = RecentProjects.adding("/b/Show.espetaculo", to: r)
    r = RecentProjects.adding("/a/./Ensaio.espetaculo", to: r)
    check(r == ["/a/./Ensaio.espetaculo", "/b/Show.espetaculo"], "recente vai para o topo sem repetir")
    let many = (0..<14).reduce([String]()) { RecentProjects.adding("/p/\($1).espetaculo", to: $0) }
    check(many.count == RecentProjects.limit && many.first == "/p/13.espetaculo", "lista de recentes limitada a \(RecentProjects.limit)")
    check(RecentProjects.removing("/b/Show.espetaculo", from: r) == ["/a/./Ensaio.espetaculo"], "tirar da lista")
    let t = RecentProjects.titles(["/x/2025/audio/Ensaio.espetaculo", "/x/2026/audio/Ensaio.espetaculo", "/y/Show.espetaculo"])
    check(t == ["Ensaio — 2025/audio", "Ensaio — 2026/audio", "Show"], "nomes iguais ganham a pasta que os distingue: \(t)")
    check(RecentProjects.titles(["/m/A/Show.espetaculo", "/n/B/Show.espetaculo"]) == ["Show — A", "Show — B"], "pasta de cima basta")
}

// Roda do controle pelo Bluetooth: a mesma aceleração que o macOS dá à roda no cabo
do {
    var a = WheelAcceleration()
    check(a.step(at: 10, sign: 1) == 0.1, "clique isolado vale 0,1 linha, como no cabo")
    // Giro rápido (33 ms entre cliques): no cabo, 0,1 → 0,8 → 3,1 → 4,6 → 5,6 … → ~8,3.
    let fast = (1...14).map { a.step(at: 10 + Double($0) * 0.033, sign: 1) }
    check(abs(fast[0] - 0.85) < 0.2 && abs(fast[1] - 3.1) < 0.4 && abs(fast[3] - 5.7) < 0.4, "começo do giro rápido como no cabo: \(fast.prefix(4).map { String(format: "%.2f", $0) })")
    check(abs(fast[13] - 8.5) < 0.3, "giro rápido chega a ~8,4 linhas por clique")
    // Giro devagar (60 ms): no cabo, estabiliza em ~6,3.
    var b = WheelAcceleration()
    let slow = (0...20).map { b.step(at: Double($0) * 0.06, sign: -1) }
    check(slow.allSatisfy { $0 < 0 } && abs(slow[20] + 6.3) < 0.3, "giro devagar para a esquerda estabiliza em ~6,3 linhas")
    check(b.step(at: 20 * 0.06 + 0.2, sign: -1) == -0.1, "pausa de 0,2 s recomeça devagar")
    check(b.step(at: 20 * 0.06 + 0.23, sign: 1) == 0.1, "trocar o sentido recomeça devagar")
}

// Teclas + e − sozinhas: zoom, como no Audition
do {
    check(ZoomKeys.factor(for: "+") == 1.25 && ZoomKeys.factor(for: "=") == 1.25, "+ e = aproximam")
    check(ZoomKeys.factor(for: "-") == 0.8 && ZoomKeys.factor(for: "_") == 0.8, "− afasta, também com ⇧")
    check(ZoomKeys.factor(for: "+")! * ZoomKeys.factor(for: "-")! == 1, "+ e − são inversos: a vista volta igual")
    check([nil, "", " ", "0", "e", "++"].allSatisfy { ZoomKeys.factor(for: $0) == nil }, "outras teclas não dão zoom")
}

// Projeto levado para outro computador: as músicas são achadas ao lado do projeto
do {
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent("relocar-\(UUID().uuidString)")
    let musicas = dir.appendingPathComponent("Músicas")
    try! fm.createDirectory(at: musicas, withIntermediateDirectories: true)
    try! Data(repeating: 1, count: 100).write(to: musicas.appendingPathComponent("01 Abertura.mp3"))
    try! Data(repeating: 2, count: 50).write(to: musicas.appendingPathComponent("02 Valsa.mp3"))
    try! Data(repeating: 3, count: 70).write(to: dir.appendingPathComponent("03 Final.mp3"))
    let presente = musicas.appendingPathComponent("02 Valsa.mp3").path
    var p = Project(name: "Levado", sampleRate: 48_000, mode: .sequence)
    p.media = [
        Media(path: "/Volumes/OutroDisco/show/01 Abertura.mp3", sampleRate: 48_000, channels: 2, frames: 10, fileSize: 100, modified: nil),
        Media(path: presente, sampleRate: 48_000, channels: 2, frames: 10, fileSize: 50, modified: nil),
        Media(path: "/Volumes/OutroDisco/show/03 Final.mp3", sampleRate: 48_000, channels: 2, frames: 10, fileSize: 70, modified: nil),
        Media(path: "/Volumes/OutroDisco/show/04 Outra.mp3", sampleRate: 48_000, channels: 2, frames: 10, fileSize: 999, modified: nil),
        // mesmo nome, tamanho diferente: não é a mesma música
        Media(path: "/Volumes/OutroDisco/velho/01 Abertura.mp3", sampleRate: 48_000, channels: 2, frames: 10, fileSize: 123, modified: nil),
    ]
    let (r, found) = MediaRelocator.relocateMissing(p, near: dir.appendingPathComponent("Show.espetaculo"))
    check(found == 2, "duas músicas achadas ao lado do projeto: \(found)")
    let real = { (path: String) in URL(fileURLWithPath: path).resolvingSymlinksInPath().path } // /var → /private/var
    check(real(r.media[0].path) == real(musicas.appendingPathComponent("01 Abertura.mp3").path), "achada na subpasta Músicas")
    check(r.media[1].path == presente, "música presente não muda")
    check(real(r.media[2].path) == real(dir.appendingPathComponent("03 Final.mp3").path), "achada na pasta do projeto")
    check(r.media[3].path.hasPrefix("/Volumes/OutroDisco"), "música ausente continua pendente")
    check(r.media[4].path.hasPrefix("/Volumes/OutroDisco"), "mesmo nome com outro tamanho não é aceito")
    try? fm.removeItem(at: dir)
}

// MARK: Canal secundário (ambiente) e chave Espetáculo ⇄ Ambiente
do {
    // Simula entrada e saída com relógios próprios: `inRate` amostras entram por segundo e
    // `outRate` saem, em blocos de tamanhos diferentes. Devolve o que saiu e as faltas.
    func run(inRate: Double, outRate: Double, seconds: Double, target: Int = 2880) -> (out: [Float], under: Int, maxFill: Int) {
        let ring = AuxRing()
        var out: [Float] = []
        var phase = 0.0
        var tIn = 0.0, tOut = 0.0
        let inBlock = 512, outBlock = 470
        var l = [Float](repeating: 0, count: 2048), r = [Float](repeating: 0, count: 2048)
        var ol = [Float](repeating: 0, count: 2048), or = [Float](repeating: 0, count: 2048)
        var maxFill = 0
        while tOut < seconds {
            if tIn <= tOut {
                for i in 0..<inBlock { l[i] = Float(sin(phase)); r[i] = l[i]; phase += 2 * .pi * 440 / 48_000 }
                ring.write(l, r, count: inBlock)
                tIn += Double(inBlock) / inRate
            } else {
                ring.read(&ol, &or, count: outBlock, target: target)
                out.append(contentsOf: ol[0..<outBlock])
                tOut += Double(outBlock) / outRate
                maxFill = max(maxFill, ring.available)
            }
        }
        return (out, ring.underruns.load(ordering: .relaxed), maxFill)
    }
    // Maior salto entre amostras vizinhas depois do começo: um seno de 440 Hz anda no máximo
    // 0,058 por amostra; um corte ou repetição apareceria como salto maior.
    func maxJump(_ x: [Float]) -> Float {
        guard let first = x.firstIndex(where: { $0 != 0 }) else { return 9 }
        var m: Float = 0
        for i in (first + 1)..<x.count { m = max(m, abs(x[i] - x[i - 1])) }
        return m
    }
    let same = run(inRate: 48_000, outRate: 48_000, seconds: 20)
    check(same.under == 0, "canal secundário: relógios iguais, sem faltas (\(same.under))")
    check(maxJump(same.out) < 0.06, "canal secundário: som contínuo com relógios iguais (\(maxJump(same.out)))")
    // 500 ppm de diferença é dez vezes o pior caso entre dois aparelhos reais.
    let fast = run(inRate: 48_024, outRate: 48_000, seconds: 120)
    check(fast.under == 0 && fast.maxFill < 12_000, "canal secundário: entrada mais rápida não acumula atraso (fila máx. \(fast.maxFill), faltas \(fast.under))")
    check(maxJump(fast.out) < 0.065, "canal secundário: correção de deriva sem estalo (\(maxJump(fast.out)))")
    let slow = run(inRate: 47_976, outRate: 48_000, seconds: 120)
    check(slow.under == 0, "canal secundário: entrada mais lenta não seca a fila (faltas \(slow.under))")
    check(maxJump(slow.out) < 0.065, "canal secundário: entrada lenta sem estalo (\(maxJump(slow.out)))")

    // Entrada que para e volta: silêncio enquanto falta, e retoma com a folga do alvo.
    let ring = AuxRing()
    var one = [Float](repeating: 0.5, count: 4096), o1 = [Float](repeating: 9, count: 1024), o2 = [Float](repeating: 9, count: 1024)
    ring.read(&o1, &o2, count: 1024, target: 2880)
    check(o1.allSatisfy { $0 == 0 }, "canal secundário: fila vazia dá silêncio")
    ring.write(one, one, count: 4096)
    ring.read(&o1, &o2, count: 1024, target: 2880)
    check(o1.allSatisfy { $0 == 0.5 } && ring.available == 2880 - 1024, "canal secundário: começa com a folga do alvo (\(ring.available))")
    ring.read(&o1, &o2, count: 1024, target: 2880)
    ring.read(&o1, &o2, count: 1024, target: 2880)
    check(o1.allSatisfy { $0 == 0 } && ring.underruns.load(ordering: .relaxed) == 1, "canal secundário: entrada parada vira silêncio, sem lixo")
    one = [Float](repeating: 0.25, count: 4096)
    ring.write(one, one, count: 4096)
    ring.read(&o1, &o2, count: 1024, target: 2880)
    check(o1.allSatisfy { $0 == 0.25 }, "canal secundário: retoma só com som novo")
    check(abs(ring.takePeak() - 0.5) < 1e-6 && ring.takePeak() == 0, "canal secundário: medidor lê e zera")

    // Rampa de ganho: chega ao alvo no fim do bloco, sem degrau maior que o passo.
    var g = GainRamp(1)
    var a = [Float](repeating: 1, count: 480), b = [Float](repeating: 1, count: 480)
    g.apply(&a, &b, count: 480, target: 0)
    var step: Float = 0
    for i in 1..<480 { step = max(step, abs(a[i] - a[i - 1])) }
    check(a[479] == 0 && step < 1.0 / 400, "rampa de ganho: desce suave até zero (passo \(step))")
    a = [Float](repeating: 1, count: 480)
    g.apply(&a, &b, count: 480, target: 0)
    check(a.allSatisfy { $0 == 0 }, "rampa de ganho: fica no alvo")

    // Chave: extremos exatos e potência constante no caminho.
    check(Crossfade.gains(0) == (1, 0) && Crossfade.gains(1) == (0, 1), "chave: nos extremos um lado fica totalmente mudo")
    var worst: Float = 0
    for i in 0...100 { let q = Crossfade.gains(Double(i) / 100); worst = max(worst, abs(q.show * q.show + q.ambient * q.ambient - 1)) }
    check(Crossfade.resumePoint(pausedAt: 480_000, fade: 96_000, floor: 0) == 384_000, "volta do ambiente: recua o tempo da transição")
    check(Crossfade.resumePoint(pausedAt: 480_000, fade: 96_000, floor: 450_000) == 450_000, "volta do ambiente: não passa do começo desta reprodução (Tocar B, parada)")
    check(Crossfade.resumePoint(pausedAt: 40_000, fade: 96_000, floor: 0) == 0, "volta do ambiente: não passa do início do espetáculo")
    check(Crossfade.resumePoint(pausedAt: 100, fade: 96_000, floor: 500) == 100, "volta do ambiente: começo desconhecido não move a agulha")
    check(worst < 1e-5, "chave: potência constante na transição (\(worst))")
}

print("\n\(passes) verificação(ões) ok, \(failures) falha(s).")
exit(failures == 0 ? 0 : 1)
