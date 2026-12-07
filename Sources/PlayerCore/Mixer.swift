import Foundation

/// Fonte de amostras já preparadas (na taxa da timeline, estéreo) por clipe do plano.
/// Usada dentro do callback de áudio: não pode ler disco, alocar nem travar.
public protocol ClipSampleReader: AnyObject {
    /// Copia `count` quadros do clipe `entry` a partir do quadro local `localFrame`.
    /// Retorna `false` se os dados ainda não estiverem prontos (o mixer usa silêncio).
    func read(entry: Int, localFrame: Int64, count: Int,
              left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>) -> Bool
}

/// Representação imutável do projeto, preparada para reprodução.
/// O motor troca o plano inteiro de uma vez; nunca é alterado durante o render.
public final class MixPlan {
    public struct Entry {
        public let clipID: UUID
        public let mediaID: UUID
        public let start: SampleTime
        public let length: SampleTime
        public let sourceIn: Int64
        /// Trilha + clipe + master, já em linear.
        public let staticGain: Double
        public let envTimes: [SampleTime]
        public let envDBs: [Double]
        public let fadeIn: Fade
        public let fadeOut: Fade

        public var end: SampleTime { start + length }

        /// Ganho total no instante local `t`. `skipFadeIn`: troca de pista sem o par do crossfade.
        @inline(__always)
        public func gain(at t: SampleTime, skipFadeIn: Bool = false) -> Double {
            staticGain
                * Gain.envelopeLinear(times: envTimes, dbs: envDBs, at: t)
                * Gain.fades(fadeIn: skipFadeIn ? .none : fadeIn, fadeOut: fadeOut, length: length, at: t)
        }
    }

    public let entries: [Entry]
    public let total: SampleTime
    public let sampleRate: Double

    public init(project: Project) {
        let anySolo = project.tracks.contains { $0.solo }
        var list: [Entry] = []
        for c in project.clips {
            guard let tr = project.track(c.trackID), project.media(c.mediaID) != nil else { continue }
            if c.muted || tr.muted || (anySolo && !tr.solo) { continue }
            if c.length <= 0 { continue }
            let env = c.sortedEnvelope()
            let staticDB = tr.gainDB + c.gainDB + project.masterGainDB
            list.append(Entry(clipID: c.id, mediaID: c.mediaID, start: c.start, length: c.length,
                              sourceIn: c.sourceIn,
                              staticGain: Gain.linear(staticDB),
                              envTimes: env.map(\.time), envDBs: env.map(\.db),
                              fadeIn: c.fadeIn, fadeOut: c.fadeOut))
        }
        list.sort { $0.start < $1.start }
        self.entries = list
        self.total = project.duration
        self.sampleRate = project.sampleRate
    }

    /// Índices dos clipes que soam no instante `t`.
    public func active(at t: SampleTime) -> [Int] {
        entries.indices.filter { entries[$0].start <= t && t < entries[$0].end }
    }
}

/// Máscara da troca de pista (agulha B): a partir do salto, só a música de B soa.
/// Silencia os clipes indicados e tira o fade de entrada dos clipes de B que só existia
/// por cruzar com um clipe silenciado (crossfade sem par). Imutável; vale para um plano.
public final class CueMask {
    public let plan: MixPlan
    public let silenced: [Bool]
    public let dropFadeIn: [Bool]

    public init(plan: MixPlan, silencing clipIDs: Set<UUID>) {
        self.plan = plan
        let es = plan.entries
        let sil = es.map { clipIDs.contains($0.clipID) }
        silenced = sil
        dropFadeIn = es.indices.map { i in
            let e = es[i]
            guard !sil[i], e.fadeIn.length > 0 else { return false }
            let fadeEnd = e.start + e.fadeIn.length
            return es.indices.contains { j in sil[j] && es[j].start < fadeEnd && es[j].end > e.start }
        }
    }

    public var isEmpty: Bool { !silenced.contains(true) }
}

public enum Mixer {
    /// Mistura `frames` quadros a partir de `position` em `outL`/`outR` (sobrescreve).
    /// `scratchL`/`scratchR` precisam ter ao menos `frames` posições.
    /// Retorna quantos clipes contribuíram.
    @discardableResult
    public static func render(plan: MixPlan, reader: ClipSampleReader, position: SampleTime, frames: Int,
                              outL: UnsafeMutablePointer<Float>, outR: UnsafeMutablePointer<Float>,
                              scratchL: UnsafeMutablePointer<Float>, scratchR: UnsafeMutablePointer<Float>,
                              mask: CueMask? = nil) -> Int {
        let m = (mask != nil && mask!.plan === plan) ? mask : nil
        outL.update(repeating: 0, count: frames)
        outR.update(repeating: 0, count: frames)
        let blockEnd = position + SampleTime(frames)
        var contributors = 0
        for (i, e) in plan.entries.enumerated() {
            if e.start >= blockEnd { break } // ordenado por início
            if e.end <= position { continue }
            var noFadeIn = false
            if let m {
                if m.silenced[i] { continue }
                noFadeIn = m.dropFadeIn[i]
            }
            let from = max(position, e.start)
            let to = min(blockEnd, e.end)
            let n = Int(to - from)
            if n <= 0 { continue }
            let local = from - e.start
            let offset = Int(from - position)
            guard reader.read(entry: i, localFrame: local, count: n, left: scratchL, right: scratchR) else { continue }
            contributors += 1
            let simpleGain = e.envTimes.isEmpty
                && (noFadeIn || e.fadeIn.length == 0 || local >= e.fadeIn.length)
                && (e.fadeOut.length == 0 || local + SampleTime(n) <= e.length - e.fadeOut.length)
            if simpleGain {
                let g = Float(e.staticGain)
                for k in 0..<n {
                    outL[offset + k] += scratchL[k] * g
                    outR[offset + k] += scratchR[k] * g
                }
            } else {
                for k in 0..<n {
                    let g = Float(e.gain(at: local + SampleTime(k), skipFadeIn: noFadeIn))
                    outL[offset + k] += scratchL[k] * g
                    outR[offset + k] += scratchR[k] * g
                }
            }
        }
        return contributors
    }

    /// Render offline (verificações e exportação de teste).
    public static func renderOffline(plan: MixPlan, reader: ClipSampleReader, from: SampleTime, frames: Int, block: Int = 512,
                                     mask: CueMask? = nil) -> (left: [Float], right: [Float]) {
        var left = [Float](repeating: 0, count: frames)
        var right = [Float](repeating: 0, count: frames)
        let sl = UnsafeMutablePointer<Float>.allocate(capacity: block)
        let sr = UnsafeMutablePointer<Float>.allocate(capacity: block)
        let ol = UnsafeMutablePointer<Float>.allocate(capacity: block)
        let or = UnsafeMutablePointer<Float>.allocate(capacity: block)
        defer { sl.deallocate(); sr.deallocate(); ol.deallocate(); or.deallocate() }
        var done = 0
        while done < frames {
            let n = min(block, frames - done)
            render(plan: plan, reader: reader, position: from + SampleTime(done), frames: n,
                   outL: ol, outR: or, scratchL: sl, scratchR: sr, mask: mask)
            for k in 0..<n {
                left[done + k] = ol[k]
                right[done + k] = or[k]
            }
            done += n
        }
        return (left, right)
    }
}

/// Leitor em memória, para verificações e prévias curtas.
public final class MemoryClipReader: ClipSampleReader {
    /// Amostras mono por entrada do plano (copiadas nos dois canais).
    public var data: [[Float]]

    public init(data: [[Float]]) { self.data = data }

    public func read(entry: Int, localFrame: Int64, count: Int,
                     left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>) -> Bool {
        guard entry < data.count else { return false }
        let src = data[entry]
        for k in 0..<count {
            let idx = Int(localFrame) + k
            let v: Float = idx < src.count ? src[idx] : 0
            left[k] = v
            right[k] = v
        }
        return true
    }
}
