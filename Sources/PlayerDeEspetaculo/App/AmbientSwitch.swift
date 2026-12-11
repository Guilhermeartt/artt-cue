import SwiftUI
import AppKit
import CoreAudio
import AudioToolbox
import PlayerCore

/// PROTÓTIPO — chave Espetáculo ⇄ Ambiente (como o crossfader de uma mesa de DJ).
///
/// O espetáculo é o som do ARTT Cue; o ambiente é um som de fora (Spotify, navegador).
/// Virar a chave faz uma transição suave: um lado desce enquanto o outro sobe.
/// O app não recebe o áudio de fora: ele só comanda o volume da fonte.
///   • Spotify (aplicativo): volume e tocar/pausar por Apple Events.
///   • Outra saída de áudio: volume do dispositivo (para o navegador tocando noutra saída).
enum AmbientSource: Hashable {
    case spotify
    case device(uid: String)
    case test // sem fonte: só o lado do espetáculo (para conferir a transição)

    var key: String {
        switch self {
        case .spotify: return "spotify"
        case .device(let uid): return "saida:" + uid
        case .test: return "teste"
        }
    }

    init(key: String) {
        if key.hasPrefix("saida:") { self = .device(uid: String(key.dropFirst(6))) }
        else if key == "teste" { self = .test }
        else { self = .spotify }
    }
}

@MainActor
final class AmbientSwitch: ObservableObject {
    /// Para onde a chave aponta: true = ambiente no ar.
    @Published private(set) var ambient = false
    /// Posição da transição: 0 = só espetáculo, 1 = só ambiente.
    @Published private(set) var x: Double = 0
    @Published var source: AmbientSource { didSet { UserDefaults.standard.set(source.key, forKey: "ambiente.fonte") } }
    @Published var seconds: Double { didSet { UserDefaults.standard.set(seconds, forKey: "ambiente.tempo") } }
    @Published private(set) var problem: String?

    weak var engine: PlaybackEngine?
    var say: ((String) -> Void)?
    var showOutput: (() -> AudioDeviceID?)?
    var log: ((String) -> Void)?

    /// Volume cheio da fonte (0…1), lembrado de quando o ambiente estava no ar.
    private var full: Double
    private var timer: Timer?
    private var last = Date()
    private let queue = DispatchQueue(label: "artt-cue.ambiente")
    private var busy = false
    private var lastSent: Int = -1

    init() {
        let d = UserDefaults.standard
        source = AmbientSource(key: d.string(forKey: "ambiente.fonte") ?? "spotify")
        let s = d.double(forKey: "ambiente.tempo")
        seconds = s > 0 ? s : 3
        let f = d.double(forKey: "ambiente.volume")
        full = f > 0 ? f : 0.7
    }

    var fading: Bool { timer != nil && x > 0 && x < 1 }

    var sourceName: String {
        switch source {
        case .spotify: return "Spotify"
        case .device(let uid): return AudioDevices.outputs().first { $0.uid == uid }?.name ?? "saída desconectada"
        case .test: return "sem fonte (teste)"
        }
    }

    func toggle() { set(ambient: !ambient) }

    func set(ambient on: Bool) {
        guard on != ambient else { return }
        problem = nil
        if on {
            // Antes de subir: confere a fonte e guarda o volume em que ela estava.
            switch source {
            case .spotify:
                guard Self.spotifyRunning else { fail("Abra o Spotify antes de virar a chave para o ambiente."); return }
            case .device(let uid):
                guard let id = Self.deviceID(uid) else { fail("A saída do ambiente não está conectada."); return }
                if showOutput?() == id { fail("O ambiente precisa de uma saída diferente da saída do espetáculo."); return }
            case .test: break
            }
            if x == 0 { prepareSource() }
        }
        ambient = on
        say?(on ? "Chave: AMBIENTE (\(sourceName)) em \(Self.fmt(seconds)) s. O espetáculo fica mudo."
                : "Chave: ESPETÁCULO em \(Self.fmt(seconds)) s.")
        start()
    }

    private func fail(_ text: String) {
        problem = text
        say?(text)
        log?("recusado: \(text)")
    }

    private func start() {
        last = Date()
        guard timer == nil else { return }
        let t = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func tick() {
        let now = Date()
        let dt = min(0.2, now.timeIntervalSince(last))
        last = now
        let step = dt / max(0.05, seconds)
        let target: Double = ambient ? 1 : 0
        x = ambient ? min(1, x + step) : max(0, x - step)
        apply()
        if x == target {
            if !ambient { finishSource() }
            // Com o ambiente no ar o relógio segue: garante o espetáculo mudo se a saída for trocada.
            if !ambient { timer?.invalidate(); timer = nil }
        }
    }

    /// Curvas de potência constante: a soma dos dois lados não afunda no meio da transição.
    private func apply() {
        let show = cos(x * .pi / 2), amb = sin(x * .pi / 2)
        engine?.engine.mainMixerNode.outputVolume = Float(show)
        send(level: amb * full)
        log?(String(format: "x=%.2f espetaculo=%.2f ambiente=%.2f", x, show, amb * full))
    }

    // MARK: Fonte

    /// Ao entrar no ambiente: se a fonte está com volume audível, esse é o volume cheio; começa do zero.
    private func prepareSource() {
        lastSent = -1
        switch source {
        case .spotify:
            queue.async { [weak self] in
                let v = Self.spotify("sound volume").flatMap { Double($0) }
                DispatchQueue.main.async {
                    guard let self else { return }
                    if let v, v > 5 { self.full = v / 100; UserDefaults.standard.set(self.full, forKey: "ambiente.volume") }
                    else if v == nil { self.problem = "O Spotify não respondeu. Em Ajustes do Sistema › Privacidade e Segurança › Automação, permita que o ARTT Cue controle o Spotify." ; self.say?(self.problem!) }
                }
                _ = Self.spotify(nil, command: "set sound volume to 0")
                _ = Self.spotify(nil, command: "play")
            }
        case .device(let uid):
            if let id = Self.deviceID(uid), let v = Self.deviceVolume(id), v > 0.05 {
                full = Double(v)
                UserDefaults.standard.set(full, forKey: "ambiente.volume")
            }
        case .test: break
        }
    }

    /// Ao voltar para o espetáculo: o Spotify pausa e o volume dele volta ao que era.
    private func finishSource() {
        let full = self.full
        switch source {
        case .spotify:
            queue.async {
                _ = Self.spotify(nil, command: "pause")
                _ = Self.spotify(nil, command: "set sound volume to \(Int((full * 100).rounded()))")
            }
        case .device, .test: break // a saída fica em zero: não dá para pausar o que toca nela
        }
    }

    private func send(level: Double) {
        switch source {
        case .spotify:
            let v = Int((level * 100).rounded())
            guard v != lastSent, !busy else { return }
            lastSent = v
            busy = true
            queue.async { [weak self] in
                _ = Self.spotify(nil, command: "set sound volume to \(v)")
                DispatchQueue.main.async { self?.busy = false }
            }
        case .device(let uid):
            if let id = Self.deviceID(uid) { Self.setDeviceVolume(id, Float(level)) }
        case .test: break
        }
    }

    // MARK: Spotify (Apple Events)

    static var spotifyRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: "com.spotify.client").isEmpty
    }

    /// Lê uma propriedade (`get`) ou executa um comando. Só fala com o Spotify se ele estiver aberto.
    private nonisolated static func spotify(_ property: String?, command: String? = nil) -> String? {
        let body = property.map { "return (\($0)) as text" } ?? command ?? ""
        let src = "if application id \"com.spotify.client\" is running then\ntell application id \"com.spotify.client\"\n\(body)\nend tell\nend if"
        var err: NSDictionary?
        let r = NSAppleScript(source: src)?.executeAndReturnError(&err)
        return err == nil ? (r?.stringValue ?? "") : nil
    }

    // MARK: Volume de uma saída (Core Audio)

    static func deviceID(_ uid: String) -> AudioDeviceID? { AudioDevices.outputs().first { $0.uid == uid }?.id }

    private static func volumeAddresses() -> [AudioObjectPropertyAddress] {
        [AudioObjectPropertyAddress(mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                                    mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)]
        + [0, 1, 2].map { AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeScalar,
                                                     mScope: kAudioDevicePropertyScopeOutput, mElement: $0) }
    }

    static func deviceVolume(_ id: AudioDeviceID) -> Float? {
        for var a in volumeAddresses() where AudioObjectHasProperty(id, &a) {
            var v = Float32(0)
            var size = UInt32(MemoryLayout<Float32>.size)
            if AudioObjectGetPropertyData(id, &a, 0, nil, &size, &v) == noErr { return v }
        }
        return nil
    }

    /// Saídas sem controle de volume (várias interfaces USB e HDMI) não servem como fonte de ambiente.
    static func deviceHasVolume(_ id: AudioDeviceID) -> Bool {
        for var a in volumeAddresses() where AudioObjectHasProperty(id, &a) {
            var settable: DarwinBoolean = false
            if AudioObjectIsPropertySettable(id, &a, &settable) == noErr, settable.boolValue { return true }
        }
        return false
    }

    static func setDeviceVolume(_ id: AudioDeviceID, _ value: Float) {
        var v = Float32(max(0, min(1, value)))
        var main = volumeAddresses()[0]
        if AudioObjectHasProperty(id, &main),
           AudioObjectSetPropertyData(id, &main, 0, nil, UInt32(MemoryLayout<Float32>.size), &v) == noErr { return }
        for var a in volumeAddresses().dropFirst() where AudioObjectHasProperty(id, &a) {
            AudioObjectSetPropertyData(id, &a, 0, nil, UInt32(MemoryLayout<Float32>.size), &v)
        }
    }

    static func fmt(_ s: Double) -> String { s == s.rounded() ? String(Int(s)) : String(format: "%.1f", s) }
}

/// Botão da chave na barra de transporte.
struct AmbientControl: View {
    @ObservedObject var sw: AmbientSwitch

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Button { sw.toggle() } label: {
                HStack(spacing: 6) {
                    Image(systemName: sw.ambient ? "dot.radiowaves.left.and.right" : "theatermasks.fill")
                    Text(sw.ambient ? "AMBIENTE NO AR" : "Espetáculo no ar")
                        .font(.system(size: 11, weight: .bold))
                }
                .frame(maxWidth: .infinity, minHeight: 20)
                .padding(.horizontal, 6)
                .background(RoundedRectangle(cornerRadius: 5)
                    .fill(sw.ambient ? Color.yellow.opacity(0.9) : Color.white.opacity(0.1)))
                .foregroundStyle(sw.ambient ? Color.black : Color.white)
            }
            .buttonStyle(.plain)
            .help("Chave Espetáculo ⇄ Ambiente (⌥⌘A): transição suave entre o som do ARTT Cue e o som de fora (\(sw.sourceName))")
            // Posição da chave: esquerda = espetáculo, direita = ambiente.
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.12))
                    Capsule().fill(Color.yellow.opacity(0.85)).frame(width: max(0, g.size.width * sw.x))
                }
            }
            .frame(height: 3)
            Text(sw.problem ?? "ambiente: \(sw.sourceName) · \(AmbientSwitch.fmt(sw.seconds)) s")
                .font(.system(size: 9))
                .foregroundStyle(sw.problem == nil ? Color.secondary : Color.orange)
                .lineLimit(1)
        }
    }
}

/// Itens do menu Reprodução.
struct AmbientMenu: View {
    @ObservedObject var sw: AmbientSwitch
    let outputs: [OutputDevice]
    let showOutput: AudioDeviceID?

    var body: some View {
        Button(sw.ambient ? "Chave: voltar para o Espetáculo" : "Chave: passar para o Ambiente") { sw.toggle() }
            .keyboardShortcut("a", modifiers: [.command, .option])
        Menu("Ambiente (protótipo)") {
            Picker("Fonte", selection: $sw.source) {
                Text("Spotify (aplicativo)").tag(AmbientSource.spotify)
                ForEach(outputs.filter { $0.id != showOutput && AmbientSwitch.deviceHasVolume($0.id) }) { d in
                    Text("Saída: \(d.name)").tag(AmbientSource.device(uid: d.uid))
                }
                Text("Sem fonte (teste da transição)").tag(AmbientSource.test)
            }
            .disabled(sw.x > 0)
            Picker("Tempo da transição", selection: $sw.seconds) {
                ForEach([1.0, 2, 3, 5, 8, 12], id: \.self) { s in Text("\(AmbientSwitch.fmt(s)) s").tag(s) }
            }
        }
    }
}
