import Foundation
#if !ARTT_MACOS13
import Synchronization
#endif

// Canal secundário (ambiente): som de fora do ARTT Cue (navegador, Spotify, linha) que entra
// por uma entrada de áudio e é misturado na saída do espetáculo.
//
// Um aparelho escreve (callback da entrada) e outro lê (callback da saída), cada um no seu
// relógio. A fila absorve a diferença: enquanto o nível fica perto do alvo, as amostras passam
// intactas; se os relógios se afastam, a leitura corre 0,2% mais rápida ou mais lenta, com
// interpolação, até voltar ao alvo. Nada aqui aloca nem trava.

public final class AuxRing: @unchecked Sendable {
    public let capacity: Int
    private let mask: Int
    private let l: UnsafeMutablePointer<Float>
    private let r: UnsafeMutablePointer<Float>
    private let w = Atomic<Int>(0)
    private let rd = Atomic<Int>(0)
    /// Maior pico lido desde a última consulta (medidor do canal).
    private let peak = Atomic<UInt32>(0)
    /// Vezes em que faltou som na fila (a entrada parou ou atrasou).
    public let underruns = Atomic<Int>(0)

    // Estado só do leitor
    private var primed = false
    private var frac: Double = 0
    private var ratio: Double = 1

    public init(capacityPow2 bits: Int = 16) {
        capacity = 1 << bits
        mask = capacity - 1
        l = .allocate(capacity: capacity)
        r = .allocate(capacity: capacity)
        l.initialize(repeating: 0, count: capacity)
        r.initialize(repeating: 0, count: capacity)
    }

    deinit { l.deallocate(); r.deallocate() }

    public var available: Int { w.load(ordering: .acquiring) - rd.load(ordering: .acquiring) }

    public func takePeak() -> Float { Float(bitPattern: peak.exchange(0, ordering: .relaxed)) }

    /// Escritor (callback da entrada). Se a fila encher, o que não cabe é descartado.
    public func write(_ inL: UnsafePointer<Float>, _ inR: UnsafePointer<Float>, count: Int) {
        let wi = w.load(ordering: .relaxed)
        let free = capacity - (wi - rd.load(ordering: .acquiring))
        let n = min(count, free)
        guard n > 0 else { return }
        for i in 0..<n {
            let k = (wi + i) & mask
            l[k] = inL[i]
            r[k] = inR[i]
        }
        w.store(wi + n, ordering: .releasing)
    }

    /// Leitor (callback da saída). Devolve sempre `count` amostras; silêncio se a fila secou.
    /// `target`: quantas amostras manter de folga (atraso do canal).
    public func read(_ outL: UnsafeMutablePointer<Float>, _ outR: UnsafeMutablePointer<Float>, count: Int, target: Int) {
        let ri = rd.load(ordering: .relaxed)
        var avail = w.load(ordering: .acquiring) - ri
        var start = ri
        if !primed {
            guard avail >= target else { silence(outL, outR, count); return }
            // Começa (ou recomeça) sempre com a folga do alvo, descartando o que sobrou de antes.
            start = ri + (avail - target)
            avail = target
            primed = true
            frac = 0
            ratio = 1
        }
        // Muito cheio (a leitura ficou parada um tempo): volta direto para o alvo.
        if avail > capacity * 3 / 4 {
            start += avail - target
            avail = target
            frac = 0
            ratio = 1
        }
        // Deriva dos relógios: corrige devagar e só enquanto estiver fora da faixa.
        if ratio == 1 {
            if avail > target * 2 { ratio = 1.002 } else if avail < target / 2 { ratio = 0.998 }
        } else if (ratio > 1 && avail <= target) || (ratio < 1 && avail >= target) {
            ratio = 1
            frac = 0
        }
        let need = Int(frac + Double(count) * ratio) + 2
        guard avail >= need else {
            underruns.add(1, ordering: .relaxed)
            primed = false
            rd.store(start, ordering: .releasing)
            silence(outL, outR, count)
            return
        }
        var pk: Float = 0
        if ratio == 1 && frac == 0 {
            for i in 0..<count {
                let k = (start + i) & mask
                outL[i] = l[k]
                outR[i] = r[k]
                pk = max(pk, abs(l[k]), abs(r[k]))
            }
            rd.store(start + count, ordering: .releasing)
        } else {
            var pos = frac
            for i in 0..<count {
                let j = Int(pos)
                let t = Float(pos - Double(j))
                let a = (start + j) & mask, b = (start + j + 1) & mask
                outL[i] = l[a] + (l[b] - l[a]) * t
                outR[i] = r[a] + (r[b] - r[a]) * t
                pk = max(pk, abs(outL[i]), abs(outR[i]))
                pos += ratio
            }
            let adv = Int(pos)
            frac = pos - Double(adv)
            rd.store(start + adv, ordering: .releasing)
        }
        if pk > Float(bitPattern: peak.load(ordering: .relaxed)) { peak.store(pk.bitPattern, ordering: .relaxed) }
    }

    private func silence(_ outL: UnsafeMutablePointer<Float>, _ outR: UnsafeMutablePointer<Float>, _ count: Int) {
        outL.update(repeating: 0, count: count)
        outR.update(repeating: 0, count: count)
    }
}

/// Ganho com rampa por amostra dentro do buffer (sem degraus audíveis).
public struct GainRamp {
    public var now: Float

    public init(_ start: Float = 1) { now = start }

    @inline(__always)
    public mutating func apply(_ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, count: Int, target: Float) {
        guard count > 0 else { return }
        if now == target {
            if target == 1 { return }
            for i in 0..<count { l[i] *= target; r[i] *= target }
            return
        }
        let step = (target - now) / Float(count)
        for i in 0..<count - 1 {
            let g = now + step * Float(i + 1)
            l[i] *= g
            r[i] *= g
        }
        l[count - 1] *= target // o fim do bloco cai exatamente no alvo (zero fica zero)
        r[count - 1] *= target
        now = target
    }
}

/// Curvas da chave Espetáculo ⇄ Ambiente (potência constante: a soma não afunda no meio).
public enum Crossfade {
    /// Onde o espetáculo deve retomar depois de sair do ar: volta o tempo da transição (o trecho que
    /// tocou descendo), sem passar do ponto em que esta reprodução começou (`floor`).
    public static func resumePoint(pausedAt: Int64, fade: Int64, floor: Int64) -> Int64 {
        guard floor <= pausedAt else { return pausedAt } // a timeline mudou: fica onde está
        return max(0, floor, pausedAt - max(0, fade))
    }

    /// `x`: 0 = só espetáculo, 1 = só ambiente.
    public static func gains(_ x: Double) -> (show: Float, ambient: Float) {
        let c = max(0, min(1, x))
        if c == 0 { return (1, 0) }
        if c == 1 { return (0, 1) }
        return (Float(cos(c * .pi / 2)), Float(sin(c * .pi / 2)))
    }
}
