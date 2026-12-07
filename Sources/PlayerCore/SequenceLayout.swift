import Foundation

/// Geometria da sequência simples.
///
/// Fim efetivo de A = `E`, duração escolhida = `d`.
/// Corte: B começa em `E`. Crossfade: em `E − d`. Pausa: em `E + d`.
public enum SequenceLayout {
    public struct Result: Equatable {
        public var starts: [SampleTime]
        public var lanes: [Int]
        public var total: SampleTime
        /// Problemas por ligação (índice da música de origem).
        public var errors: [Int: String]
    }

    public static func compute(lengths: [SampleTime], links: [(TransitionKind, SampleTime)]) -> Result {
        var starts: [SampleTime] = []
        var lanes: [Int] = []
        var errors: [Int: String] = [:]
        var incomingOverlap: SampleTime = 0
        for (i, len) in lengths.enumerated() {
            if i == 0 {
                starts.append(0)
                lanes.append(0)
                continue
            }
            let prevEnd = starts[i - 1] + lengths[i - 1]
            let (kind, rawD) = i - 1 < links.count ? links[i - 1] : (.cut, 0)
            var d = max(0, rawD)
            var start: SampleTime
            switch kind {
            case .cut:
                start = prevEnd
                incomingOverlap = 0
            case .pause:
                start = prevEnd + d
                incomingOverlap = 0
            case .crossfade:
                // A sobreposição não pode passar do material de A (descontada a entrada
                // que A já tem em crossfade com a anterior) nem do material de B.
                let availableA = lengths[i - 1] - incomingOverlap
                let limit = min(availableA, len)
                if d <= 0 {
                    errors[i - 1] = "Crossfade precisa de duração maior que zero."
                    d = 0
                } else if d > limit {
                    errors[i - 1] = "Crossfade maior que o material disponível."
                    d = max(0, limit)
                }
                start = prevEnd - d
                incomingOverlap = d
            }
            starts.append(start)
            let overlaps = start < prevEnd
            lanes.append(overlaps ? 1 - lanes[i - 1] : 0)
        }
        let total = zip(starts, lengths).map { $0 + $1 }.max() ?? 0
        return Result(starts: starts, lanes: lanes, total: total, errors: errors)
    }
}

extension Project {
    /// Clipe principal de cada música, na ordem da sequência.
    public func sequenceClips() -> [Clip] {
        songs.compactMap { s in s.clipIDs.first.flatMap { clip($0) } }
    }

    public func layoutLinks() -> [(TransitionKind, SampleTime)] {
        songs.dropLast().map { s in
            let l = link(from: s.id) ?? Link(fromSongID: s.id)
            return (l.kind, l.kind == .cut ? 0 : samples(l.duration))
        }
    }

    public func computeSequenceLayout() -> SequenceLayout.Result {
        SequenceLayout.compute(lengths: sequenceClips().map(\.length), links: layoutLinks())
    }

    /// Recalcula posições, trilhas e fades das transições no modo sequência.
    /// Fades vindos das ligações usam a curva de potência constante.
    public mutating func applySequenceLayout() {
        guard mode == .sequence else { return }
        while tracks.count < 2 {
            tracks.append(Track(name: tracks.isEmpty ? "A" : "B"))
        }
        let result = computeSequenceLayout()
        let seqClips = sequenceClips()
        let linkList = layoutLinks()
        for (i, c) in seqClips.enumerated() {
            guard let idx = clipIndex(c.id) else { continue }
            clips[idx].start = result.starts[i]
            clips[idx].trackID = tracks[result.lanes[i]].id
            // Entrada: crossfade vindo da anterior.
            if i > 0, linkList[i - 1].0 == .crossfade {
                let d = result.starts[i - 1] + seqClips[i - 1].length - result.starts[i]
                clips[idx].fadeIn = Fade(length: max(0, d), curve: .equalPower)
            } else if !clips[idx].overrides.contains("fadeIn") {
                clips[idx].fadeIn = .none
            }
            // Saída: crossfade para a seguinte.
            if i < seqClips.count - 1, linkList[i].0 == .crossfade {
                let d = result.starts[i] + c.length - result.starts[i + 1]
                clips[idx].fadeOut = Fade(length: max(0, d), curve: .equalPower)
            } else if !clips[idx].overrides.contains("fadeOut") {
                clips[idx].fadeOut = .none
            }
        }
    }

    /// Deslocamento proposto (em amostras) de cada música se a ligação a partir de
    /// `songID` passar a ser `newLink`. Usado para mostrar a prévia antes de aplicar.
    public func previewLinkChange(_ newLink: Link) -> [(songID: UUID, shift: SampleTime)] {
        let before = computeSequenceLayout()
        var copy = self
        if let i = copy.links.firstIndex(where: { $0.fromSongID == newLink.fromSongID }) {
            copy.links[i] = newLink
        } else {
            copy.links.append(newLink)
        }
        let after = copy.computeSequenceLayout()
        return songs.enumerated().compactMap { i, s in
            let shift = after.starts[i] - before.starts[i]
            return shift == 0 ? nil : (s.id, shift)
        }
    }
}
