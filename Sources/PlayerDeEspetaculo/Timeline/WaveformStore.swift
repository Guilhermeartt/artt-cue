import Foundation
import AVFoundation

/// Picos de uma mídia em vários níveis de detalhe (mín./máx. por bloco de quadros da mídia).
final class WaveformPeaks {
    /// Quadros por bin em cada nível (256, 1024, 4096, 16384, 65536).
    let levels: [Int]
    let mins: [[Float]]
    let maxs: [[Float]]
    let frames: Int64

    init(levels: [Int], mins: [[Float]], maxs: [[Float]], frames: Int64) {
        self.levels = levels
        self.mins = mins
        self.maxs = maxs
        self.frames = frames
    }

    /// Mín./máx. no intervalo de quadros da mídia [a, b).
    func range(_ a: Int64, _ b: Int64) -> (Float, Float) {
        let span = max(1, b - a)
        var li = 0
        while li + 1 < levels.count && Int64(levels[li + 1]) <= span { li += 1 }
        let bin = Int64(levels[li])
        let i0 = Int(max(0, a / bin)), i1 = Int(min(Int64(mins[li].count), (b + bin - 1) / bin))
        if i0 >= i1 { return (0, 0) }
        var lo: Float = 0, hi: Float = 0
        let mn = mins[li], mx = maxs[li]
        for i in i0..<i1 {
            lo = min(lo, mn[i])
            hi = max(hi, mx[i])
        }
        return (lo, hi)
    }
}

/// Calcula picos em segundo plano e avisa quando ficam prontos. Mantém só os picos em memória.
final class WaveformStore {
    private var peaks: [String: WaveformPeaks] = [:]
    private var pending: Set<String> = []
    private let queue = DispatchQueue(label: "player.waveforms", qos: .utility, attributes: .concurrent)
    private let limit = DispatchSemaphore(value: 2)
    var updated: (() -> Void)?

    func peaks(for path: String) -> WaveformPeaks? { peaks[path] }

    func request(path: String) {
        guard peaks[path] == nil, !pending.contains(path) else { return }
        pending.insert(path)
        queue.async { [weak self] in
            self?.limit.wait()
            let result = WaveformStore.compute(url: URL(fileURLWithPath: path))
            self?.limit.signal()
            DispatchQueue.main.async {
                guard let self else { return }
                self.pending.remove(path)
                if let result { self.peaks[path] = result }
                self.updated?()
            }
        }
    }

    func forget(path: String) { peaks[path] = nil }

    static func compute(url: URL) -> WaveformPeaks? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let base = 256
        let chunk: AVAudioFrameCount = 65_536
        guard let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: chunk) else { return nil }
        let channels = Int(file.processingFormat.channelCount)
        var mins: [Float] = []
        var maxs: [Float] = []
        mins.reserveCapacity(Int(file.length) / base + 1)
        maxs.reserveCapacity(Int(file.length) / base + 1)
        var curMin: Float = 0, curMax: Float = 0, count = 0
        while file.framePosition < file.length {
            do { try file.read(into: buf, frameCount: chunk) } catch { break }
            let n = Int(buf.frameLength)
            if n == 0 { break }
            guard let ch = buf.floatChannelData else { break }
            for i in 0..<n {
                var v: Float = ch[0][i]
                if channels > 1 {
                    // Mostra o canal de maior amplitude
                    let w = ch[1][i]
                    if abs(w) > abs(v) { v = w }
                }
                if v < curMin { curMin = v }
                if v > curMax { curMax = v }
                count += 1
                if count == base {
                    mins.append(curMin); maxs.append(curMax)
                    curMin = 0; curMax = 0; count = 0
                }
            }
        }
        if count > 0 { mins.append(curMin); maxs.append(curMax) }
        var levels = [base]
        var allMins = [mins], allMaxs = [maxs]
        while (allMins.last?.count ?? 0) > 64 {
            let pm = allMins.last!, px = allMaxs.last!
            var nm: [Float] = [], nx: [Float] = []
            nm.reserveCapacity(pm.count / 4 + 1)
            nx.reserveCapacity(pm.count / 4 + 1)
            var i = 0
            while i < pm.count {
                let j = min(i + 4, pm.count)
                nm.append(pm[i..<j].min() ?? 0)
                nx.append(px[i..<j].max() ?? 0)
                i = j
            }
            levels.append(levels.last! * 4)
            allMins.append(nm)
            allMaxs.append(nx)
        }
        return WaveformPeaks(levels: levels, mins: allMins, maxs: allMaxs, frames: file.length)
    }
}
