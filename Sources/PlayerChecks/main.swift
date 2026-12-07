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
}

var args = Array(CommandLine.arguments.dropFirst())
if let i = args.firstIndex(of: "--engine"), i + 1 < args.count {
    do { try engineCheck(projectURL: URL(fileURLWithPath: args[i + 1])) } catch { failures += 1; print("FALHA motor: \(error)") }
    args.removeSubrange(i...(i + 1))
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

print("\n\(passes) verificação(ões) ok, \(failures) falha(s).")
exit(failures == 0 ? 0 : 1)
