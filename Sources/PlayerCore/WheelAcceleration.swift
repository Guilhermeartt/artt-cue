import Foundation

/// Aceleração de uma roda que chega como cliques soltos, calibrada pelo registro do controle
/// MINI_KEYBOARD no cabo, onde o macOS acelera a roda de mouse: um clique isolado vale 0,1 linha;
/// num giro contínuo os passos sobem (0,8 → 3,1 → 4,7 → 5,7 …) até ~8,4 linhas com ~33 ms entre
/// cliques, ~6,3 com ~60 ms e ~5 com ~80 ms, e voltam a 0,1 depois de uma pausa de ~0,13 s.
/// Pelo Bluetooth só chega a mesma roda apertada e girada, como teclas (Volume + / −, remapeadas
/// pelo app), sem aceleração nenhuma; esta conta devolve o mesmo deltaY que a roda teria no cabo.
public struct WheelAcceleration: Sendable {
    /// Pausa (s) depois da qual o giro recomeça devagar.
    public static let restart: Double = 0.13
    /// Fração da velocidade alvo em cada clique de um giro contínuo (o macOS começa devagar).
    static let ramp: [Double] = [0.012, 0.1, 0.37, 0.55, 0.67, 0.74, 0.79, 0.84, 0.9, 0.95]

    private var last: Double = -.infinity
    private var sign = 0
    private var count = 0
    private var value = 0.0

    public init() {}

    /// Um clique da roda no instante `time` (s), no sentido `sign` (+1 ou −1). Devolve as linhas
    /// com sinal, como o deltaY de uma roda de mouse sem precisão.
    public mutating func step(at time: Double, sign s: Int) -> Double {
        let dir = s >= 0 ? 1 : -1
        let gap = time - last
        last = time
        if !(gap >= 0 && gap <= Self.restart) || dir != sign {
            sign = dir
            count = 0
            value = 0.1
        } else {
            count += 1
            let target = min(8.5, 8.5 * (0.033 / max(gap, 0.015)).squareRoot())
            let want = target * (count < Self.ramp.count ? Self.ramp[count] : 1)
            value = want >= value ? want : value + (want - value) * 0.35
        }
        return Double(dir) * value
    }
}
