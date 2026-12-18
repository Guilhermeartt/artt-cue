import SwiftUI
import AppKit
import CoreAudio
import AudioToolbox
import PlayerCore

/// Chave Espetáculo ⇄ Ambiente (como o crossfader de uma mesa de DJ).
///
/// Canal principal: o espetáculo (o som do ARTT Cue).
/// Canal secundário: o ambiente, um som de fora (navegador, Spotify, linha).
/// Virar a chave faz a transição suave: um canal desce enquanto o outro sobe.
///
/// O canal secundário pode chegar de três jeitos:
///   • Entrada de áudio: o som do outro programa entra no ARTT Cue por uma entrada (um aparelho
///     virtual como o BlackHole, ou uma entrada física) e é misturado na saída do espetáculo.
///     Vale para qualquer programa, inclusive o navegador.
///   • Spotify (aplicativo): o ARTT Cue comanda o volume e o tocar/pausar do Spotify.
///   • Volume de outra saída: o ARTT Cue comanda o volume de outra saída de áudio do Mac.
enum AmbientSource: Hashable {
    case none
    case input(uid: String)
    case spotify
    case device(uid: String)

    var key: String {
        switch self {
        case .none: return "nenhuma"
        case .input(let uid): return "entrada:" + uid
        case .spotify: return "spotify"
        case .device(let uid): return "saida:" + uid
        }
    }

    init(key: String) {
        if key.hasPrefix("entrada:") { self = .input(uid: String(key.dropFirst(8))) }
        else if key.hasPrefix("saida:") { self = .device(uid: String(key.dropFirst(6))) }
        else if key == "spotify" { self = .spotify }
        else { self = .none }
    }
}

/// Andamento da transição, à parte: muda 30 vezes por segundo e só a barrinha precisa redesenhar.
@MainActor
final class AmbientProgress: ObservableObject {
    @Published fileprivate(set) var x: Double = 0
}

@MainActor
final class AmbientSwitch: ObservableObject {
    /// Para onde a chave aponta: true = ambiente no ar.
    @Published private(set) var ambient = false
    /// Posição da transição: 0 = só espetáculo, 1 = só ambiente.
    private(set) var x: Double {
        get { progress.x }
        set {
            progress.x = newValue
            let f = newValue > 0 && newValue < 1
            if f != fading { fading = f }
        }
    }
    let progress = AmbientProgress()
    @Published private(set) var fading = false
    /// A chave virou, mas o Spotify ainda não confirmou que está tocando: o espetáculo segue cheio.
    @Published private(set) var calling = false
    private var callID = 0
    /// Autoteste: volume fixo e baixo, no lugar do volume do Spotify.
    var testFull: Double?
    @Published private(set) var source: AmbientSource
    /// O espetáculo estava tocando e a chave o pausou ao chegar no ambiente: na volta, ele retoma.
    @Published var showPausedBySwitch = false
    var showIsPlaying: (() -> Bool)?
    var pauseShow: (() -> Void)?
    var resumeShow: (() -> Void)?
    @Published var seconds: Double { didSet { store(seconds, forKey: "ambiente.tempo") } }
    /// Volume do canal secundário quando está no ar (0…1). Só para a fonte "entrada de áudio".
    @Published var level: Double { didSet { store(level, forKey: "ambiente.nivel"); if x > 0 { apply() } } }
    /// Situação do canal secundário, em palavras (nil = pronto).
    @Published private(set) var problem: String?
    /// Pico do som que chega pela entrada (0…1), para o medidor da configuração.
    @Published private(set) var inputPeak: Float = 0
    @Published var showSettings = false

    weak var engine: PlaybackEngine?
    var say: ((String) -> Void)?
    var showOutput: (() -> AudioDeviceID?)?
    var log: ((String) -> Void)?

    let capture = AmbientCapture()
    /// Volume cheio da fonte comandada (Spotify ou outra saída), lembrado de quando estava no ar.
    private var full: Double
    private var timer: Timer?
    private var monitor: Timer?
    private var last = Date()
    private let queue = DispatchQueue(label: "artt-cue.ambiente")
    private var busy = false
    private var lastSent = -1
    /// Volume do Spotify que chegou enquanto o anterior ainda ia: vai assim que ele terminar.
    private var pendingLevel: Int?
    private var lastCallbacks = -1
    private var stalled = 0

    init() {
        let d = UserDefaults.standard
        source = AmbientSource(key: d.string(forKey: "ambiente.fonte") ?? "nenhuma")
        let s = d.double(forKey: "ambiente.tempo")
        seconds = s > 0 ? s : 3
        let f = d.double(forKey: "ambiente.volume")
        full = f > 0 ? f : 0.7
        level = d.object(forKey: "ambiente.nivel") == nil ? 1 : d.double(forKey: "ambiente.nivel")
    }

    /// Falso nos autotestes: nada do teste fica gravado nas preferências.
    var persist = true
    private func store(_ value: Any, forKey key: String) { if persist { UserDefaults.standard.set(value, forKey: key) } }

    var configured: Bool { source != .none }

    var sourceName: String {
        switch source {
        case .none: return "não configurado"
        case .input(let uid): return AudioDevices.inputs().first { $0.uid == uid }?.name ?? "entrada desconectada"
        case .spotify: return "Spotify"
        case .device(let uid): return AudioDevices.outputs().first { $0.uid == uid }?.name ?? "saída desconectada"
        }
    }

    // MARK: Configuração

    /// Troca a fonte do canal secundário. Só com a chave no espetáculo.
    func setSource(_ s: AmbientSource) {
        guard x == 0, !ambient, s != source else { return }
        if systemRouted { routeSystem(false) } // devolve o som do Mac antes de largar o cabo virtual
        source = s
        store(s.key, forKey: "ambiente.fonte")
        activate()
    }

    /// Liga o que a fonte precisa (leitura da entrada) e confere se está pronta.
    func activate() {
        problem = nil
        guard case .input(let uid) = source else {
            stopInput()
            if case .device(let uid) = source {
                if let id = Self.outputID(uid) {
                    if showOutput?() == id { problem = "Escolha uma saída diferente da saída do espetáculo." }
                } else { problem = "A saída do ambiente não está conectada." }
            }
            return
        }
        guard let id = AudioDevices.inputs().first(where: { $0.uid == uid })?.id else {
            stopInput()
            problem = "A entrada do ambiente não está conectada."
            return
        }
        // Entrada e saída no mesmo aparelho virtual dariam microfonia (o som voltaria para si mesmo).
        if let out = showOutput?(), out == id, AudioDevices.isVirtual(id) {
            stopInput()
            problem = "A saída do espetáculo não pode ser o mesmo aparelho virtual da entrada do ambiente."
            return
        }
        if capture.isRunning && capture.deviceID == id { return }
        AmbientCapture.permission { [weak self] ok in
            MainActor.assumeIsolated {
                guard let self, case .input(let now) = self.source, now == uid else { return }
                guard ok else {
                    self.problem = "Sem permissão de Microfone. Em Ajustes do Sistema › Privacidade e Segurança › Microfone, ligue o ARTT Cue."
                    return
                }
                if let err = self.capture.start(device: id) {
                    self.problem = "Não foi possível ler a entrada: \(err)."
                    return
                }
                self.engine?.attachAux(ring: self.capture.ring, sampleRate: self.capture.sampleRate)
                self.lastCallbacks = -1
                self.stalled = 0
                self.startMonitor()
                self.apply()
                self.log?("entrada ligada: \(self.sourceName) a \(Int(self.capture.sampleRate)) Hz")
            }
        }
    }

    private func stopInput() {
        monitor?.invalidate()
        monitor = nil
        inputPeak = 0
        guard capture.isRunning else { return }
        engine?.detachAux()
        capture.stop()
    }

    // MARK: Som do Mac → canal secundário

    /// Nome da saída de som do Mac agora (para onde vão o navegador e os outros programas).
    @Published private(set) var systemOutputName = ""
    /// Saída do Mac de antes de o app mandar o som para o aparelho virtual (para devolver).
    private var previousSystemOutput: String?

    /// Verdadeiro quando o som do Mac já está indo para a entrada escolhida.
    var systemRouted: Bool {
        guard case .input(let uid) = source, let def = AudioDevices.defaultOutput() else { return false }
        return AudioDevices.outputs().first { $0.id == def }?.uid == uid
    }

    /// A entrada escolhida também é uma saída (aparelho virtual): dá para mandar o som do Mac para ela.
    var canRouteSystem: Bool {
        guard case .input(let uid) = source, let d = AudioDevices.outputs().first(where: { $0.uid == uid }) else { return false }
        return AudioDevices.isVirtual(d.id) && showOutput?() != d.id
    }

    func refreshSystemOutput() {
        let def = AudioDevices.defaultOutput()
        systemOutputName = AudioDevices.outputs().first { $0.id == def }?.name ?? "?"
    }

    /// Manda o som do Mac (navegador, Spotify…) para o aparelho virtual, ou devolve para onde estava.
    func routeSystem(_ on: Bool) {
        let outs = AudioDevices.outputs()
        if on {
            guard canRouteSystem, case .input(let uid) = source, let d = outs.first(where: { $0.uid == uid }) else { return }
            if !systemRouted {
                let def = AudioDevices.defaultOutput()
                previousSystemOutput = outs.first { $0.id == def }?.uid
                if !AudioDevices.setDefaultOutput(d.id) { problem = "Não foi possível trocar a saída de som do Mac."; return }
            }
            store(true, forKey: "ambiente.rotear")
            if let p = previousSystemOutput { store(p, forKey: "ambiente.saidaAnterior") }
        } else {
            store(false, forKey: "ambiente.rotear")
            guard systemRouted else { refreshSystemOutput(); return }
            let back = previousSystemOutput ?? UserDefaults.standard.string(forKey: "ambiente.saidaAnterior")
            let target = outs.first { $0.uid == back && !AudioDevices.isVirtual($0.id) }
                ?? outs.first { $0.id == showOutput?() }
                ?? outs.first { !AudioDevices.isVirtual($0.id) }
            if let t = target { AudioDevices.setDefaultOutput(t.id) }
        }
        refreshSystemOutput()
        log?("som do Mac: \(systemOutputName)")
    }

    /// Ao abrir o app: refaz o roteamento se ele estava ligado.
    func restoreRouting() {
        refreshSystemOutput()
        if UserDefaults.standard.bool(forKey: "ambiente.rotear"), canRouteSystem, !systemRouted {
            previousSystemOutput = AudioDevices.outputs().first { $0.id == AudioDevices.defaultOutput() }?.uid
            routeSystem(true)
        }
    }

    /// Ao fechar o app: devolve o som do Mac, para ele não ficar mudo (o roteamento volta ao abrir).
    func releaseRoutingOnQuit() {
        guard systemRouted, UserDefaults.standard.bool(forKey: "ambiente.rotear") else { return }
        let outs = AudioDevices.outputs()
        let back = previousSystemOutput ?? UserDefaults.standard.string(forKey: "ambiente.saidaAnterior")
        let target = outs.first { $0.uid == back && !AudioDevices.isVirtual($0.id) }
            ?? outs.first { $0.id == showOutput?() }
        if let t = target { AudioDevices.setDefaultOutput(t.id) }
    }

    /// Mudou a lista de aparelhos ou a saída do espetáculo: confere de novo.
    func devicesChanged() {
        if case .input(let uid) = source, capture.isRunning,
           AudioDevices.inputs().first(where: { $0.uid == uid })?.id != capture.deviceID {
            stopInput()
        }
        if configured { activate() }
        refreshSystemOutput()
    }

    /// Medidor da entrada e vigia: se a leitura parar, avisa.
    private func startMonitor() {
        monitor?.invalidate()
        let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.capture.isRunning else { return }
                let pk = self.capture.ring.takePeak()
                let shown = max(pk, self.inputPeak * 0.8)
                if shown != self.inputPeak { self.inputPeak = shown < 0.0005 ? 0 : shown }
                let c = self.capture.callbacks
                self.stalled = c == self.lastCallbacks ? self.stalled + 1 : 0
                self.lastCallbacks = c
                if self.stalled == 20 { // 2 s sem leitura: tenta religar
                    self.log?("entrada parada: religando")
                    self.stopInput()
                    self.activate()
                }
            }
        }
        RunLoop.main.add(t, forMode: .common)
        monitor = t
    }

    // MARK: Chave

    func toggle() { set(ambient: !ambient) }

    func set(ambient on: Bool) {
        guard on != ambient else { return }
        if on {
            guard configured else {
                showSettings = true
                say?("Configure o canal secundário (ambiente) antes de virar a chave.")
                return
            }
            activate()
            switch source {
            case .spotify:
                guard Self.spotifyRunning else { fail("Abra o Spotify antes de virar a chave para o ambiente."); return }
            case .input, .device:
                if let p = problem { fail(p); return }
            case .none: break
            }
            if x == 0 {
                prepareSource()
                if case .spotify = source { // começa quando o Spotify confirmar (callSpotify)
                    ambient = true
                    calling = true
                    return
                }
            }
        } else if calling {
            // Desistiu antes de o Spotify responder: o espetáculo nem chegou a descer.
            calling = false
            callID += 1
            ambient = false
            finishSource()
            say?("Chave: segue o ESPETÁCULO.")
            return
        }
        ambient = on
        startFade()
    }

    private func startFade() {
        let on = ambient
        say?(on ? "Chave: AMBIENTE (\(sourceName)) em \(Self.fmt(seconds)) s." + (showIsPlaying?() == true ? " No fim, o espetáculo pausa." : "")
                : "Chave: ESPETÁCULO em \(Self.fmt(seconds)) s.")
        trace("chave para \(on ? "ambiente" : "espetáculo") · x=\(String(format: "%.2f", x)) · espetáculo \(showIsPlaying?() == true ? "tocando" : "parado") · pausado pela chave: \(showPausedBySwitch ? "sim" : "não")")
        if !on && x == 1 {
            // Voltou do ambiente: o espetáculo toca, sempre, já no começo da subida. Não importa quem
            // o pausou (a chave, o operador ou uma parada do roteiro): a chave o põe no ar.
            showPausedBySwitch = false
            if showIsPlaying?() == false {
                resumeShow?()
                trace("play na volta: " + (showIsPlaying?() == true ? "tocando" : "NÃO COMEÇOU"))
            }
        }
        last = Date()
        if timer == nil {
            let t = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }
    }

    /// Registro curto da chave (~/Library/Logs/ARTT Cue/chave.log), para entender depois o que houve.
    func trace(_ text: String) {
        log?(text)
        let now = Date().formatted(.iso8601)
        Self.traceQueue.async {
            let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/ARTT Cue")
            let url = dir.appendingPathComponent("chave.log")
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
            if size > 200_000 { try? FileManager.default.removeItem(at: url) } // não cresce sem fim
            if !FileManager.default.fileExists(atPath: url.path) { FileManager.default.createFile(atPath: url.path, contents: nil) }
            guard let h = try? FileHandle(forWritingTo: url) else { return }
            defer { try? h.close() }
            _ = try? h.seekToEnd()
            try? h.write(contentsOf: Data("\(now) \(text)\n".utf8))
        }
    }
    private nonisolated static let traceQueue = DispatchQueue(label: "chave.registro")

    private func fail(_ text: String) {
        trace("aviso: \(text)")
        problem = text
        say?(text)
        log?("recusado: \(text)")
    }

    private func tick() {
        let now = Date()
        let dt = min(0.2, now.timeIntervalSince(last))
        last = now
        let step = dt / max(0.05, seconds)
        x = ambient ? min(1, x + step) : max(0, x - step)
        apply()
        if x == (ambient ? 1 : 0) {
            if ambient {
                // Já está mudo: pausa, para o espetáculo não andar enquanto o ambiente toca.
                if showIsPlaying?() == true { pauseShow?(); showPausedBySwitch = true }
                trace("ambiente no ar · espetáculo " + (showPausedBySwitch ? "pausado pela chave" : "já estava parado"))
            } else {
                finishSource()
                trace("espetáculo no ar · " + (showIsPlaying?() == true ? "tocando" : "PARADO"))
            }
            timer?.invalidate()
            timer = nil
        }
    }

    private func apply() {
        let g = Crossfade.gains(x)
        switch source {
        case .input:
            engine?.setChannelGains(show: g.show, aux: g.ambient * Float(level))
        case .spotify, .device, .none:
            engine?.setChannelGains(show: g.show, aux: 0)
            send(level: Double(g.ambient) * (testFull ?? full))
        }
        log?(String(format: "x=%.2f espetaculo=%.3f ambiente=%.3f", x, g.show, g.ambient))
    }

    // MARK: Fontes comandadas (Spotify, volume de outra saída)

    /// Ao entrar no ambiente: se a fonte está com volume audível, esse é o volume cheio; começa do zero.
    private func prepareSource() {
        lastSent = -1
        pendingLevel = nil
        switch source {
        case .spotify:
            callSpotify()
        case .device(let uid):
            if let id = Self.outputID(uid), let v = Self.deviceVolume(id), v > 0.05 {
                full = Double(v)
                store(full, forKey: "ambiente.volume")
            }
        case .input, .none: break
        }
    }

    /// Manda o Spotify tocar no mudo e só então libera a transição. Se ele não responder ou não
    /// começar, a chave volta e o espetáculo segue: a sala nunca fica em silêncio por causa disso.
    private func callSpotify() {
        callID += 1
        let id = callID
        queue.async { [weak self] in
            let t0 = Date()
            let v = Self.spotify("sound volume").flatMap { Double($0) }
            var playing = false
            if v != nil {
                _ = Self.spotify(nil, command: "set sound volume to 0")
                _ = Self.spotify(nil, command: "play")
                for _ in 0..<12 {
                    let st = Self.spotify("player state") ?? ""
                    if st.contains("playing") || st.contains("kPSP") { playing = true; break }
                    Thread.sleep(forTimeInterval: 0.12)
                }
            }
            let took = Date().timeIntervalSince(t0)
            DispatchQueue.main.async {
                guard let self else { return }
                // O volume em que ele estava é o volume cheio. O Spotify costuma devolver 1 a menos do
                // que recebeu: sem a folga, o volume cairia um pouco a cada ida e volta da chave.
                if let v, v > 5, abs(v - self.full * 100) > 1.5 { self.full = v / 100; self.store(self.full, forKey: "ambiente.volume") }
                self.log?(String(format: "Spotify: volume %@, tocando %@, resposta em %.2f s", v.map { "\(Int($0))" } ?? "sem resposta", playing ? "sim" : "não", took))
                guard id == self.callID, self.calling else { return }
                if playing { self.calling = false; self.startFade(); return }
                self.giveUpCall(v == nil
                    ? "O Spotify não respondeu. Em Ajustes do Sistema › Privacidade e Segurança › Automação, permita que o ARTT Cue controle o Spotify."
                    : "O Spotify não começou a tocar. Escolha uma música nele e vire a chave de novo.", restore: v != nil)
            }
        }
        // Sem resposta nenhuma (Spotify travado ou pedido de permissão na tela): desiste.
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.calling, id == self.callID else { return }
                self.giveUpCall("O Spotify não respondeu a tempo. O espetáculo segue no ar; confira o Spotify e vire a chave de novo.", restore: true)
            }
        }
    }

    private func giveUpCall(_ text: String, restore: Bool) {
        calling = false
        callID += 1
        ambient = false
        if restore { finishSource() }
        fail(text)
    }

    /// Ao fechar o app: se a transição estava no meio, o Spotify não pode ficar com o volume baixo.
    func settleOnQuit() {
        guard case .spotify = source, calling || fading, Self.spotifyRunning else { return }
        let v = Int((full * 100).rounded()), stay = ambient && !calling
        let done = DispatchSemaphore(value: 0)
        queue.async {
            if !stay { _ = Self.spotify(nil, command: "pause") }
            _ = Self.spotify(nil, command: "set sound volume to \(v)")
            done.signal()
        }
        _ = done.wait(timeout: .now() + 2)
    }

    /// Ao voltar para o espetáculo: o Spotify pausa e o volume dele volta ao que era.
    private func finishSource() {
        let full = self.full
        pendingLevel = nil
        if case .spotify = source {
            queue.async {
                _ = Self.spotify(nil, command: "pause")
                _ = Self.spotify(nil, command: "set sound volume to \(Int((full * 100).rounded()))")
            }
        }
    }

    private func send(level: Double) {
        switch source {
        case .spotify:
            let v = Int((level * 100).rounded())
            guard v != lastSent else { pendingLevel = nil; return }
            if busy { pendingLevel = v } else { sendSpotify(v) }
        case .device(let uid):
            if let id = Self.outputID(uid) { Self.setDeviceVolume(id, Float(level)) }
        case .input, .none: break
        }
    }

    private func sendSpotify(_ v: Int) {
        lastSent = v
        busy = true
        queue.async { [weak self] in
            _ = Self.spotify(nil, command: "set sound volume to \(v)")
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                // Sem isto, o último passo da transição podia se perder.
                if let p = self.pendingLevel { self.pendingLevel = nil; if p != v { self.sendSpotify(p) } }
            }
        }
    }

    /// Confere se o Spotify responde (e dispara o pedido de permissão do macOS na primeira vez).
    func testSpotify() {
        guard Self.spotifyRunning else { problem = "O Spotify não está aberto."; return }
        problem = "Conferindo o Spotify…"
        queue.async { [weak self] in
            let v = Self.spotify("sound volume")
            let st = Self.spotify("player state")
            DispatchQueue.main.async {
                guard let self else { return }
                if let v, let st { self.problem = nil; self.say?("Spotify respondeu: volume \(v), estado \(st).") }
                else { self.problem = "O Spotify não respondeu. Em Ajustes do Sistema › Privacidade e Segurança › Automação, permita que o ARTT Cue controle o Spotify." }
            }
        }
    }

    /// Autoteste: estado e volume do Spotify agora.
    func readSpotify(_ done: @escaping @MainActor (String, String) -> Void) {
        queue.async {
            let st = Self.spotify("player state") ?? "sem resposta", v = Self.spotify("sound volume") ?? "?"
            DispatchQueue.main.async { MainActor.assumeIsolated { done(st, v) } }
        }
    }

    // MARK: Spotify (Apple Events)

    static var spotifyRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: "com.spotify.client").isEmpty
    }

    /// Lê uma propriedade ou executa um comando. Só fala com o Spotify se ele estiver aberto.
    private nonisolated static func spotify(_ property: String?, command: String? = nil) -> String? {
        let body = property.map { "return (\($0)) as text" } ?? command ?? ""
        let src = "if application id \"com.spotify.client\" is running then\ntell application id \"com.spotify.client\"\n\(body)\nend tell\nend if"
        var err: NSDictionary?
        let r = NSAppleScript(source: src)?.executeAndReturnError(&err)
        return err == nil ? (r?.stringValue ?? "") : nil
    }

    // MARK: Volume de uma saída (Core Audio)

    static func outputID(_ uid: String) -> AudioDeviceID? { AudioDevices.outputs().first { $0.uid == uid }?.id }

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

    /// Saídas sem controle de volume (várias interfaces USB e HDMI) não servem para esse modo.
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

// MARK: - Interface

/// Chave na barra de transporte: uma faixa com os dois lados e um botão que desliza de um para o
/// outro. O botão responde na hora ao clique; o andamento do som aparece na barrinha de baixo.
struct AmbientControl: View {
    @ObservedObject var sw: AmbientSwitch
    @State private var hover = false

    /// Nome curto do lado do ambiente: a fonte escolhida.
    private var ambientLabel: String {
        switch sw.source {
        case .none: return "Ambiente"
        case .input(let uid):
            // Cabo virtual: o que entra por ele é o som do Mac (navegador, players), não "BlackHole".
            if let d = AudioDevices.inputs().first(where: { $0.uid == uid }), AudioDevices.isVirtual(d.id) { return "Som do Mac" }
            return sw.sourceName
        case .spotify, .device: return sw.sourceName
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Button { sw.toggle() } label: {
                    AmbientTrack(p: sw.ambient ? 1 : 0, ambientLabel: ambientLabel, hover: hover)
                        .animation(.spring(response: 0.42, dampingFraction: 0.74), value: sw.ambient)
                        .contentShape(Capsule())
                }
                .buttonStyle(AmbientPress())
                .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hover = h } }
                .help("Chave Espetáculo ⇄ Ambiente (⌥⌘A): transição suave entre o canal do espetáculo e o canal secundário (\(sw.sourceName))")
                Button { sw.showSettings = true } label: { Image(systemName: "slider.horizontal.3") }
                    .buttonStyle(.borderless)
                    .help("Canais: configurar o canal secundário (ambiente)")
            }
            HStack(spacing: 6) {
                Text(sw.problem ?? status)
                    .font(.system(size: 9))
                    .foregroundStyle(sw.problem == nil ? Color.secondary : Color.orange)
                    .lineLimit(1)
                    .help(sw.problem ?? "")
                if sw.fading { AmbientFadeBar(progress: sw.progress, ambient: sw.ambient).transition(.opacity) }
            }
            .frame(height: 12)
            .animation(.easeOut(duration: 0.2), value: sw.fading)
        }
    }

    private var status: String {
        if !sw.configured { return "ambiente: não configurado" }
        if sw.calling { return "chamando o Spotify…" }
        if sw.fading { return sw.ambient ? "passando para o ambiente" : "voltando ao espetáculo" }
        if sw.ambient { return "AMBIENTE NO AR · espetáculo " + (sw.showPausedBySwitch ? "pausado" : "mudo") }
        return "espetáculo no ar · transição de \(AmbientSwitch.fmt(sw.seconds)) s"
    }
}

/// Quanto do som já trocou.
struct AmbientFadeBar: View {
    @ObservedObject var progress: AmbientProgress
    let ambient: Bool

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.14))
                Capsule().fill(AmbientTrack.tint(ambient ? 1 : 0))
                    .frame(width: g.size.width * (ambient ? progress.x : 1 - progress.x))
            }
        }
        .frame(height: 3)
    }
}

/// O clique afunda de leve.
struct AmbientPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// A faixa e o botão, desenhados para uma posição `p` (0 = espetáculo, 1 = ambiente). `p` é animável:
/// o SwiftUI redesenha a cada quadro, e cor, forma e texto andam juntos.
struct AmbientTrack: View, Animatable {
    var p: Double
    let ambientLabel: String
    let hover: Bool

    var animatableData: Double {
        get { p }
        set { p = newValue }
    }

    /// Verde no espetáculo, âmbar no ambiente.
    static func tint(_ p: Double) -> Color {
        let t = max(0, min(1, p))
        return Color(red: 0.24 + 0.75 * t, green: 0.80 - 0.04 * t, blue: 0.42 - 0.24 * t)
    }

    var body: some View {
        let knob = AmbientKnob(p: p)
        ZStack {
            Capsule().fill(Color.black.opacity(0.4))
            Capsule().strokeBorder(Color.white.opacity(hover ? 0.28 : 0.14), lineWidth: 1)
            labels(Color.white.opacity(hover ? 0.75 : 0.55))
            Self.tint(p)
                .overlay(LinearGradient(colors: [.white.opacity(0.32), .clear, .black.opacity(0.10)],
                                        startPoint: .top, endPoint: .bottom))
                .mask(knob)
                .shadow(color: Self.tint(p).opacity(0.45), radius: 5)
                .shadow(color: .black.opacity(0.4), radius: 1.5, y: 1)
            // O mesmo texto, escuro, só onde o botão está passando.
            labels(Color.black.opacity(0.85)).mask(knob)
        }
        .frame(height: 24)
    }

    private func labels(_ color: Color) -> some View {
        HStack(spacing: 0) {
            side("theatermasks.fill", "Espetáculo")
            side("dot.radiowaves.left.and.right", ambientLabel)
        }
        .foregroundStyle(color)
    }

    private func side(_ icon: String, _ text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 9, weight: .bold))
            Text(text).font(.system(size: 10.5, weight: .bold)).lineLimit(1).truncationMode(.tail)
        }
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity)
    }
}

/// O botão: no caminho a borda da frente sai antes e a de trás vem depois, então ele estica e
/// recolhe. Quando a mola passa do ponto, ele se aperta contra a ponta da faixa.
struct AmbientKnob: Shape {
    let p: Double

    func path(in r: CGRect) -> Path {
        let t = max(0, min(1, p))
        let back = pow(t, 1.7) + max(0, p - 1)
        let front = 1 - pow(1 - t, 1.7) + min(0, p)
        let half = r.width / 2
        let x0 = r.minX + CGFloat(back) * half
        let x1 = r.minX + half + CGFloat(front) * half
        let box = CGRect(x: x0, y: r.minY, width: x1 - x0, height: r.height).insetBy(dx: 2, dy: 2)
        return Capsule().path(in: box)
    }
}

/// Itens do menu Reprodução.
struct AmbientMenu: View {
    @ObservedObject var sw: AmbientSwitch

    var body: some View {
        Button(sw.ambient ? "Chave: voltar para o Espetáculo" : "Chave: passar para o Ambiente") { sw.toggle() }
            .keyboardShortcut("a", modifiers: [.command, .option])
        Button("Canais (espetáculo e ambiente)…") { sw.showSettings = true }
    }
}

/// Configuração dos canais.
struct AmbientSettingsSheet: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var sw: AmbientSwitch
    @State private var inputs: [OutputDevice] = []
    @State private var outputs: [OutputDevice] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Canais").font(.title2.bold())
            Text("A chave Espetáculo ⇄ Ambiente troca, com transição suave, entre o som do ARTT Cue e um som de fora (música ambiente no navegador ou no Spotify).")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)

            GroupBox("Canal principal · Espetáculo") {
                VStack(alignment: .leading, spacing: 6) {
                    Picker("Saída", selection: Binding(get: { model.outputID ?? 0 }, set: { model.selectOutput($0); refresh(); sw.devicesChanged() })) {
                        ForEach(model.outputs) { d in Text(d.name).tag(d.id) }
                    }
                    Text("É por aqui que o som vai para a mesa. O canal secundário sai pela mesma saída.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(6).frame(maxWidth: .infinity, alignment: .leading)
            }

            GroupBox("Canal secundário · Ambiente") {
                VStack(alignment: .leading, spacing: 8) {
                    Picker("Fonte", selection: Binding(get: { sw.source }, set: { sw.setSource($0) })) {
                        Text("Nenhuma").tag(AmbientSource.none)
                        Section("Entrada de áudio (navegador ou qualquer programa)") {
                            ForEach(inputs) { d in
                                Text(d.name + (AudioDevices.isVirtual(d.id) ? " · virtual" : "")).tag(AmbientSource.input(uid: d.uid))
                            }
                        }
                        Section("Comandar o programa") {
                            Text("Spotify (aplicativo)").tag(AmbientSource.spotify)
                        }
                        Section("Comandar o volume de outra saída") {
                            ForEach(outputs.filter { $0.id != model.outputID && AmbientSwitch.deviceHasVolume($0.id) }) { d in
                                Text(d.name).tag(AmbientSource.device(uid: d.uid))
                            }
                        }
                    }
                    .disabled(sw.x > 0)
                    if sw.x > 0 {
                        Text("Volte a chave para o Espetáculo para trocar a fonte.").font(.caption).foregroundStyle(.orange)
                    }
                    explanation
                    if case .input = sw.source {
                        HStack(spacing: 8) {
                            Text("Chegando").font(.caption).frame(width: 62, alignment: .leading)
                            LevelBar(value: sw.inputPeak)
                            Text(sw.inputPeak > 0.001 ? String(format: "%.0f dB", 20 * log10(Double(sw.inputPeak))) : "silêncio")
                                .font(.system(size: 10, design: .monospaced)).frame(width: 54, alignment: .trailing)
                        }
                        HStack(spacing: 8) {
                            Text("Volume").font(.caption).frame(width: 62, alignment: .leading)
                            Slider(value: $sw.level, in: 0...1)
                            Text("\(Int((sw.level * 100).rounded()))%").font(.system(size: 10, design: .monospaced)).frame(width: 54, alignment: .trailing)
                        }
                    }
                    if case .spotify = sw.source {
                        Button("Testar o Spotify") { sw.testSpotify() }.controlSize(.small)
                    }
                    if let p = sw.problem {
                        Label(p, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    } else if sw.configured {
                        Label("Pronto: \(sw.sourceName)", systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(.green)
                    }
                }
                .padding(6).frame(maxWidth: .infinity, alignment: .leading)
            }

            GroupBox("Chave") {
                VStack(alignment: .leading, spacing: 8) {
                    Picker("Tempo da transição", selection: $sw.seconds) {
                        ForEach([1.0, 2, 3, 5, 8, 12], id: \.self) { s in Text("\(AmbientSwitch.fmt(s)) s").tag(s) }
                    }
                    .frame(width: 260)
                    HStack {
                        Button(sw.ambient ? "Voltar para o Espetáculo" : "Passar para o Ambiente") { sw.toggle() }
                        Text("⌥⌘A").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Text(sw.ambient ? (sw.fading ? "subindo o ambiente…" : "AMBIENTE NO AR") : (sw.fading ? "voltando ao espetáculo…" : "Espetáculo no ar"))
                            .font(.caption.bold()).foregroundStyle(sw.ambient ? Color.yellow : Color.secondary)
                    }
                }
                .padding(6).frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack { Spacer(); Button("Fechar") { sw.showSettings = false }.keyboardShortcut(.defaultAction) }
        }
        .padding(18)
        .frame(width: 560)
        .onAppear { refresh(); sw.refreshSystemOutput() }
    }

    private func refresh() {
        inputs = AudioDevices.inputs()
        outputs = AudioDevices.outputs()
    }

    @ViewBuilder private var explanation: some View {
        switch sw.source {
        case .none:
            note("Escolha de onde vem a música ambiente.")
        case .input(let uid):
            if let d = inputs.first(where: { $0.uid == uid }), AudioDevices.isVirtual(d.id) {
                note("\"\(d.name)\" é um cabo virtual: o som que o Mac toca (navegador, Spotify) entra por ele no ARTT Cue e só vai para a mesa quando a chave está no Ambiente. A saída do espetáculo, acima, continua sendo a saída de verdade.")
                HStack(spacing: 8) {
                    Text("Som do Mac sai por: \(sw.systemOutputName)").font(.caption)
                    Spacer()
                    if sw.systemRouted {
                        Button("Devolver o som do Mac") { sw.routeSystem(false) }.controlSize(.small)
                    } else {
                        Button("Mandar o som do Mac para \(d.name)") { sw.routeSystem(true) }.controlSize(.small).disabled(!sw.canRouteSystem)
                    }
                }
                note(sw.systemRouted ? "Ligado. Ao fechar o ARTT Cue, o som do Mac volta sozinho para a saída de antes; ao abrir, entra de novo no canal."
                                     : "Aperte o botão para o navegador e os outros programas entrarem no canal secundário.")
            } else {
                note("O som que chegar por esta entrada (um cabo vindo de outro aparelho, por exemplo) é o canal secundário.")
            }
        case .spotify:
            note("O ARTT Cue sobe e desce o volume do Spotify e manda tocar e pausar. O Spotify continua saindo pela saída de som do Mac. Na primeira vez o macOS pede a permissão para controlar o Spotify.")
        case .device:
            note("O programa do ambiente precisa estar tocando nessa outra saída, e ela também precisa chegar na mesa. O ARTT Cue só sobe e desce o volume dela.")
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

struct LevelBar: View {
    let value: Float

    var body: some View {
        GeometryReader { g in
            // Escala em dB: -60 dB à esquerda, 0 dB à direita.
            let db = value > 0 ? 20 * log10(Double(value)) : -90
            let w = max(0, min(1, (db + 60) / 60))
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.12))
                Capsule().fill(db > -3 ? Color.red : Color.green).frame(width: g.size.width * w)
            }
        }
        .frame(height: 6)
    }
}
