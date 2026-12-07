import Foundation

/// Regras de ganho do player.
///
/// - Ganho em dB; conversão para linear só no processamento.
/// - Valores em ou abaixo de `silenceDB` são silêncio (ganho linear 0).
/// - Envelope: interpolação linear em dB entre pontos; antes do primeiro ponto vale
///   o primeiro valor, depois do último vale o último; sem pontos vale 0 dB.
///   Quando uma das pontas é silêncio, o trecho é interpolado em ganho linear,
///   para que a descida até o silêncio seja contínua e sem degrau.
/// - Ganho efetivo de um clipe = linear(trilha dB + clipe dB) × envelope linear × fades.
///   Cada parcela entra uma única vez.
public enum Gain {
    public static let silenceDB: Double = -96

    @inline(__always)
    public static func linear(_ db: Double) -> Double {
        db <= silenceDB ? 0 : pow(10, db / 20)
    }

    public static func db(_ linear: Double) -> Double {
        linear <= pow(10, silenceDB / 20) ? silenceDB : 20 * log10(linear)
    }

    /// Ganho linear do envelope no instante `t` (relativo ao início do clipe).
    /// `times` e `dbs` vêm ordenados por tempo.
    public static func envelopeLinear(times: [SampleTime], dbs: [Double], at t: SampleTime) -> Double {
        let n = times.count
        if n == 0 { return 1 }
        if t <= times[0] { return linear(dbs[0]) }
        if t >= times[n - 1] { return linear(dbs[n - 1]) }
        // Busca binária do segmento.
        var lo = 0, hi = n - 1
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if times[mid] <= t { lo = mid } else { hi = mid }
        }
        let t0 = times[lo], t1 = times[hi]
        let x = t1 == t0 ? 1 : Double(t - t0) / Double(t1 - t0)
        let a = dbs[lo], b = dbs[hi]
        if a <= silenceDB || b <= silenceDB {
            return linear(a) + (linear(b) - linear(a)) * x
        }
        return linear(a + (b - a) * x)
    }

    public static func envelopeDB(_ points: [GainPoint], at t: SampleTime) -> Double {
        let sorted = points.sorted { $0.time < $1.time }
        return db(envelopeLinear(times: sorted.map(\.time), dbs: sorted.map(\.db), at: t))
    }

    /// Valor de uma curva de fade subindo de 0 a 1 em `x` ∈ [0, 1].
    @inline(__always)
    public static func fadeValue(_ curve: FadeCurve, _ x: Double) -> Double {
        let x = min(max(x, 0), 1)
        switch curve {
        case .linear: return x
        case .equalPower: return sin(x * .pi / 2)
        case .log: return log10(1 + 9 * x)
        case .sCurve: return (1 - cos(x * .pi)) / 2
        }
    }

    /// Multiplicador dos fades de entrada e saída no instante local `t` de um clipe de duração `length`.
    @inline(__always)
    public static func fades(fadeIn: Fade, fadeOut: Fade, length: SampleTime, at t: SampleTime) -> Double {
        var g = 1.0
        if fadeIn.length > 0 && t < fadeIn.length {
            g *= fadeValue(fadeIn.curve, Double(t) / Double(fadeIn.length))
        }
        let outStart = length - fadeOut.length
        if fadeOut.length > 0 && t >= outStart {
            g *= fadeValue(fadeOut.curve, Double(length - t) / Double(fadeOut.length))
        }
        return g
    }

    /// Valor do volume de clipe automatizado no Audition (escala de fader) para dB.
    ///
    /// Aproximação a partir da calibração de 28/11/2026 (Valsa dos Flocos de Neve):
    /// v ≈ 0,74 → 0 dB; v = 0,22 → −24 dB; v = 0,04 → −58 dB, que cabem em
    /// dB ≈ 45,7 · log10(v) + 5,98. Precisa de confirmação com a sessão do espetáculo.
    public static func auditionFaderValueToDB(_ v: Double) -> Double {
        if v <= 1e-6 { return silenceDB }
        return max(silenceDB, 45.7 * log10(v) + 5.98)
    }

    public static func dbToAuditionFaderValue(_ db: Double) -> Double {
        if db <= silenceDB { return 0 }
        return pow(10, (db - 5.98) / 45.7)
    }
}
