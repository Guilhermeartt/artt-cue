import SwiftUI
import AppKit
import PlayerCore

/// A ligação entre músicas do núcleo (não o Link de URL do SwiftUI).
typealias Link = PlayerCore.Link

extension ClipColor {
    var swiftUI: Color {
        self == .cinza ? Color(white: 0.5) : Color(hue: hue / 360, saturation: 0.6, brightness: 0.75)
    }
}

struct ColorSwatchLabel: View {
    let color: ClipColor
    var body: some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 3).fill(color.swiftUI).frame(width: 14, height: 14)
            Text(color.name)
        }
    }
}

struct ColorMenu: View {
    let current: ClipColor
    let choose: (ClipColor) -> Void
    var body: some View {
        Menu {
            ForEach(ClipColor.allCases, id: \.self) { c in
                Button { choose(c) } label: { Text(c.name) }
            }
        } label: {
            ColorSwatchLabel(color: current)
        }
        .fixedSize()
    }
}

// MARK: - Janela principal

struct MainView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            TransportBar(clock: model.clock)
            Divider()
            HStack(spacing: 0) {
                SongListPanel()
                    .frame(width: 230)
                Divider()
                TimelineRepresentable(model: model)
                    .frame(minWidth: 500, maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                InspectorPanel()
                    .frame(width: 300)
            }
            Divider()
            StatusBar()
        }
        .background(Color(white: 0.09))
        .sheet(isPresented: $model.showReport) { ReportSheet() }
        .sheet(isPresented: $model.showMediaSheet) { MediaSheet() }
        .sheet(isPresented: $model.showShortcuts) { ShortcutsSheet() }
        .background(AmbientSheetHost(sw: model.ambient))
        .sheet(isPresented: $model.showNoteTags) { NoteTagsSheet() }
        .sheet(item: Binding(get: { model.updatePlan.map(UpdatePlanBox.init) }, set: { model.updatePlan = $0?.plan })) { box in
            UpdateSheet(plan: box.plan)
        }
    }
}

struct UpdatePlanBox: Identifiable {
    let id = UUID()
    let plan: SessionUpdatePlan
}

// MARK: - Transporte

/// Botão de tocar/pausar com o mesmo desenho em qualquer versão do macOS.
struct PlayButtonStyle: ButtonStyle {
    var color: Color
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(enabled ? Color.white : Color.white.opacity(0.45))
            .frame(width: 70, height: 44)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(enabled ? color : Color(white: 0.28)))
            .brightness(configuration.isPressed ? -0.12 : 0)
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

struct TransportBar: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var clock: TransportClock

    var body: some View {
        HStack(spacing: 16) {
            Button(action: model.togglePlay) {
                Image(systemName: model.transport == .playing ? "pause.fill" : "play.fill")
                    .font(.system(size: 22, weight: .bold))
            }
            // Fundo próprio: no macOS 13/14 o botão do sistema tem altura fixa e o ícone sobrava.
            .buttonStyle(PlayButtonStyle(color: model.transport == .playing ? .orange : .green))
            .help("Espaço alterna tocar/pausar")
            .disabled(!model.canPlay && model.transport != .playing)

            VStack(alignment: .leading, spacing: 2) {
                LiveText(clock: clock, font: .monospacedSystemFont(ofSize: 28, weight: .semibold), color: .white) { [project = model.project] c in
                    Timecode.format(project.seconds(c.position))
                }
                .frame(width: 170, height: 34)
                Text("de \(Timecode.format(model.project.seconds(model.project.duration)))")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            .frame(width: 170, alignment: .leading)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    StatusPill(status: model.transport)
                    Text(clock.nowPlaying)
                        .font(.system(size: 15, weight: .semibold))
                        .lineLimit(1)
                        .foregroundStyle(.white)
                }
                LiveText(clock: clock, font: .monospacedSystemFont(ofSize: 11, weight: .regular), color: .secondaryLabelColor) { c in
                    c.remaining.isEmpty ? "" : "restam \(c.remaining) nesta música"
                }
                .frame(maxWidth: .infinity, minHeight: 14, maxHeight: 14)
                if let w = model.waitingText {
                    Text(w)
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.orange)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, minHeight: 14, maxHeight: 14, alignment: .leading)
                } else {
                    LiveText(clock: clock, font: .monospacedSystemFont(ofSize: 11, weight: .medium),
                             color: NSColor(red: 1, green: 0.85, blue: 0.35, alpha: 1)) { c in c.next }
                    .frame(maxWidth: .infinity, minHeight: 14, maxHeight: 14)
                }
            }
            .frame(minWidth: 180, maxWidth: .infinity, alignment: .leading)

            CueControl()
                .frame(width: 200)

            AmbientControl(sw: model.ambient)
                .frame(width: 230)

            Meter(clock: clock, clipped: clock.clipped) { model.engine.resetClip() }
                .frame(width: 130)

            VStack(alignment: .trailing, spacing: 4) {
                Picker("Saída", selection: Binding(get: { model.outputID ?? 0 }, set: { model.selectOutput($0) })) {
                    ForEach(model.outputs) { d in Text(d.name).tag(d.id) }
                }
                .frame(width: 240)
                HStack(spacing: 10) {
                    Toggle("Acompanhar", isOn: $model.follow).toggleStyle(.checkbox).fixedSize()
                    Button("Mostrar reprodução") { model.showPlayback() }.fixedSize()
                    Button { model.timeline?.zoom(by: 0.7) } label: { Image(systemName: "minus.magnifyingglass") }.help("Afastar (−)")
                    Button { model.timeline?.zoom(by: 1.4) } label: { Image(systemName: "plus.magnifyingglass") }.help("Aproximar (+)")
                    Button { model.timeline?.zoomToFit() } label: { Image(systemName: "arrow.left.and.right") }.help("Ver tudo")
                }
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color(white: 0.13))
    }
}

/// Pista B: botão de troca e onde a agulha B está.
struct CueControl: View {
    @EnvironmentObject var model: AppModel
    static let cyan = Color(red: 0.25, green: 0.82, blue: 1.0)

    var label: String {
        guard let c = model.cue else { return "B: clique nas faixas ou ⌥→" }
        return "B \(Timecode.format(model.project.seconds(c), centis: false)) · \(model.cueName)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button(action: model.playCue) {
                Label("Tocar B", systemImage: "forward.end.fill")
                    .font(.system(size: 12, weight: .bold))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(CueControl.cyan.opacity(model.cue == nil ? 0.35 : 1))
            .disabled(model.cue == nil)
            .help("Corta a música atual na hora e toca só a partir da agulha B")
            Text(label)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .lineLimit(1)
                .foregroundStyle(model.cue == nil ? Color.secondary : CueControl.cyan)
        }
    }
}

struct StatusPill: View {
    let status: TransportStatus
    var color: Color {
        switch status {
        case .playing: return .green
        case .paused, .ready: return .gray
        case .finished: return .blue
        case .waiting: return .orange
        case .preparing: return .yellow
        case .failed, .outputLost: return .red
        case .empty: return .gray
        }
    }
    var body: some View {
        Text(status.label.uppercased())
            .font(.system(size: 10, weight: .bold))
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 4).fill(color.opacity(0.85)))
            .foregroundStyle(.black)
    }
}

struct Meter: View {
    let clock: TransportClock
    let clipped: Bool
    let reset: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            VStack(spacing: 3) {
                MeterBars(clock: clock).frame(height: 17)
                HStack {
                    Text("−60").font(.system(size: 8)); Spacer(); Text("−12").font(.system(size: 8)); Spacer(); Text("0 dBFS").font(.system(size: 8))
                }.foregroundStyle(.secondary)
            }
            Button(action: reset) {
                Text("CLIP").font(.system(size: 9, weight: .bold))
                    .padding(3)
                    .background(RoundedRectangle(cornerRadius: 3).fill(clipped ? Color.red : Color(white: 0.25)))
                    .foregroundStyle(clipped ? .white : .secondary)
            }
            .buttonStyle(.plain)
            .help("Pico acima de 0 dBFS no master. Clique para zerar.")
        }
    }
}

// MARK: - Músicas

struct SongListPanel: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(model.project.mode == .sequence ? "Sequência" : "Músicas").font(.headline)
                Spacer()
                if model.project.mode == .sequence {
                    Button { model.addAudioFiles() } label: { Image(systemName: "plus") }.help("Adicionar músicas: entram depois da música selecionada (sem seleção, no fim)")
                }
            }
            .padding(10)
            if model.project.mode == .imported {
                Text("Associe clipes a músicas. A sessão do Audition define as posições.")
                    .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 10)
                HStack {
                    Button("Música da seleção") { model.createSongFromSelection() }
                    Button("Uma por clipe") { model.createSongPerClip() }
                }
                .controlSize(.small)
                .padding(10)
            }
            // Seleção nativa da lista: o clique responde na hora (sem esperar o duplo clique) e
            // o arraste fica livre para reordenar (dentro da lista) ou soltar na timeline.
            List(selection: selection) {
                ForEach(Array(model.project.songs.enumerated()), id: \.element.id) { i, s in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text("\(i + 1)").font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).frame(width: 18, alignment: .trailing)
                            RoundedRectangle(cornerRadius: 2).fill(s.color.swiftUI).frame(width: 10, height: 10)
                            Text(s.name).lineLimit(1)
                            if s.queuedAt != nil {
                                Text("↻ FILA").font(.system(size: 9, weight: .bold))
                                    .padding(.horizontal, 4).padding(.vertical, 1)
                                    .background(RoundedRectangle(cornerRadius: 3).fill(Color.yellow.opacity(0.85)))
                                    .foregroundStyle(.black)
                                    .help("Entrou pela fila nesta execução (referência à mesma música)")
                            }
                            Spacer(minLength: 4)
                            Text(startText(s)).font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary)
                        }
                        .help("Clique: seleciona · duplo clique: enquadra · arraste na lista: muda a ordem · arraste para a timeline: entra ali")
                        if model.project.mode == .sequence && i < model.project.songs.count - 1 {
                            linkButton(s)
                        }
                    }
                    // A linha inteira (nome, tempo e transição) é a área de clique e de arraste.
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 3)
                    .contentShape(Rectangle())
                    // Destaque discreto da música onde a agulha está.
                    .listRowBackground(playheadMark(s.id == model.playheadSong))
                    .tag(s.id)
                    // Arrastar para a timeline: a música entra onde for solta (TimelineView).
                    .itemProvider { dragItem(s.id) }
                }
                .onMove { from, to in
                    if model.project.mode == .sequence { model.moveSongs(from: from, to: to) }
                }
            }
            .listStyle(.sidebar)
            // Fundo sólido: no macOS 13 a lista lateral é translúcida e deixava ver a mesa por trás.
            .scrollContentBackground(.hidden)
            .background(Color(nsColor: .windowBackgroundColor))
            .contextMenu(forSelectionType: UUID.self) { ids in
                if let id = ids.first, let s = model.project.song(id) { songMenu(s) }
            } primaryAction: { ids in
                if let id = ids.first { model.frameSong(id) }
            }
        }
    }

    /// Música selecionada na lista = a que tem todos os clipes selecionados na timeline.
    var selection: Binding<UUID?> {
        Binding(get: {
            let sel = model.selectedClips
            guard !sel.isEmpty else { return nil }
            return model.project.songs.first { !$0.clipIDs.isEmpty && sel.isSuperset(of: $0.clipIDs) }?.id
        }, set: { id in
            guard let id else { return }
            model.selectSong(id)
            // O teclado volta para a timeline: setas seguem navegando a vista, não a lista.
            DispatchQueue.main.async { model.focusTimeline() }
        })
    }

    func linkButton(_ s: Song) -> some View {
        let l = model.project.link(from: s.id) ?? Link(fromSongID: s.id)
        let on = model.selectedLink == s.id
        return Button {
            model.selectLink(s.id)
        } label: {
            Text(linkText(l))
                .font(.system(size: 10, weight: .medium))
                .padding(.horizontal, 6).padding(.vertical, 1)
                .background(Capsule().fill(on ? Color.yellow.opacity(0.85) : Color(white: 0.22)))
                .foregroundStyle(on ? .black : .white)
        }
        .buttonStyle(.plain)
        .padding(.leading, 24)
    }

    @ViewBuilder
    func songMenu(_ s: Song) -> some View {
        let seq = model.project.mode == .sequence
        let idx = model.project.songIndex(s.id) ?? 0
        let last = model.project.songs.count - 1
        Button("Tocar a seguir (fila)") { model.queueSong(s.id) }
        if s.queuedAt != nil {
            Button("Tirar da fila") { model.unqueueSong(s.id) }
        }
        Divider()
        if seq {
            Button("Mover para cima") { model.moveSong(s.id, to: idx - 1) }.disabled(idx == 0)
            Button("Mover para baixo") { model.moveSong(s.id, to: idx + 1) }.disabled(idx >= last)
            Button("Mover para o início") { model.moveSong(s.id, to: 0) }.disabled(idx == 0)
            Button("Mover para o fim") { model.moveSong(s.id, to: last) }.disabled(idx >= last)
            Divider()
        }
        Button("Mostrar na timeline") { model.frameSong(s.id) }
        Button("Renomear…") { model.promptRenameSong(s.id) }
        Menu("Cor") {
            ForEach(ClipColor.allCases, id: \.self) { c in
                Button(c.name) { model.setSongColor(s.id, c) }
            }
        }
        Divider()
        if seq {
            Button("Remover da timeline", role: .destructive) { model.removeFromTimeline(s.id) }
        } else {
            Button("Desfazer associação", role: .destructive) { model.removeSong(s.id) }
        }
    }

    @ViewBuilder
    func playheadMark(_ on: Bool) -> some View {
        if on {
            HStack(spacing: 0) {
                RoundedRectangle(cornerRadius: 1.5).fill(Color(nsColor: Palette.playhead)).frame(width: 3)
                Rectangle().fill(Color.white.opacity(0.06))
            }
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .padding(.horizontal, 6)
        }
    }

    func dragItem(_ id: UUID) -> NSItemProvider {
        dragLog("dragItem chamado")
        model.draggedSong = id
        return NSItemProvider(object: (songDragPrefix + id.uuidString) as NSString)
    }

    func startText(_ s: Song) -> String {
        guard let start = s.clipIDs.compactMap({ model.project.clip($0)?.start }).min() else { return "" }
        return Timecode.format(model.project.seconds(start), centis: false)
    }

    func linkText(_ l: Link) -> String {
        switch l.kind {
        case .cut: return "↓ corte seco"
        case .crossfade: return String(format: "↓ crossfade %.1f s", l.duration)
        case .pause: return String(format: "↓ pausa %.1f s", l.duration)
        }
    }
}

// MARK: - Inspetor

struct InspectorPanel: View {
    @EnvironmentObject var model: AppModel
    @AppStorage(DashboardPrefs.panel) private var panelOn = true

    var body: some View {
        VStack(spacing: 0) {
            if panelOn {
                ShowDashboard()
                    .padding(.horizontal, 12)
                    .padding(.top, 12)
                    .padding(.bottom, 10)
                Divider()
            }
            inspector
        }
        .background(Color(white: 0.11))
    }

    private var inspector: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let nid = model.selectedNote, let n = model.note(nid) {
                    NoteEditor(note: n).id(nid)
                } else if let songID = model.selectedLink, let i = model.project.songIndex(songID), i < model.project.songs.count - 1 {
                    LinkEditor(fromSongID: songID).id(songID)
                } else if let c = model.selectedClip {
                    ClipInspector(clip: c).id(c.id)
                } else if model.selectedClips.count > 1 {
                    Text("\(model.selectedClips.count) clipes selecionados").font(.headline)
                    LabeledContent("Cor") {
                        ColorMenu(current: model.project.clip(model.selectedClips.first!)?.color ?? .azul) { model.setClipColor(model.selectedClips, $0) }
                    }
                    if model.project.mode == .imported {
                        Button("Criar música com estes clipes") { model.createSongFromSelection() }
                    }
                } else {
                    ProjectInfo()
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onSubmit { model.focusTimeline() }
    }
}

struct ProjectInfo: View {
    @EnvironmentObject var model: AppModel
    @AppStorage(DashboardPrefs.panel) private var panelOn = true

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(model.project.name).font(.title3.bold())
            LabeledContent("Modo", value: model.project.mode == .sequence ? "Sequência do player" : "Sessão do Audition")
            LabeledContent("Taxa da timeline", value: "\(Int(model.project.sampleRate)) Hz")
            LabeledContent("Músicas", value: "\(model.project.songs.count)")
            LabeledContent("Clipes", value: "\(model.project.clips.count)")
            LabeledContent("Duração", value: Timecode.format(model.project.seconds(model.project.duration)))
            LabeledContent("Revisão", value: "\(model.project.revision)")
            LabeledContent("Roteiro") {
                HStack(spacing: 6) {
                    Text("\(model.project.noteList.count) anotação(ões)")
                    Button { model.addNoteAtPlayhead() } label: { Image(systemName: "plus") }
                        .buttonStyle(.borderless).help("Nova anotação na agulha (⌥⌘N)")
                }
            }
            LabeledContent("Situações") {
                Button(model.project.noteTagList.isEmpty ? "Ver as prontas…" : "\(model.project.noteTagList.count) deste espetáculo…") { model.showNoteTags = true }
                    .buttonStyle(.link)
            }
            if let o = model.project.origin {
                Divider()
                Text("Origem").font(.headline)
                Text((o.path as NSString).lastPathComponent).font(.callout)
                Text("Importada em \(o.importedAt.formatted(date: .abbreviated, time: .shortened))").font(.caption).foregroundStyle(.secondary)
                let blocking = o.report.blocking.count
                Button(blocking > 0 ? "Relatório de compatibilidade (\(blocking) alerta(s))" : "Relatório de compatibilidade") { model.showReport = true }
                Button("Atualizar do Audition…") { model.updateFromAudition() }
            }
            if !panelOn {
                Button("Mostrar painel de andamento (⌥⌘P)") { panelOn = true }
            }
            Divider()
            Text("Clique na barra do nome de um clipe (ou na lista Sequência) para ajustar cor, ganho e volume; clique numa ligação entre músicas para escolher a transição; clique numa etiqueta da faixa Roteiro para editar a anotação.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// Anotação do roteiro: tipo, texto e tempo. Vale tocando (não mexe no som).
struct NoteEditor: View {
    @EnvironmentObject var model: AppModel
    let note: ShowNote
    @State private var text = ""
    @State private var timeText = ""
    @FocusState private var textFocused: Bool

    var body: some View {
        let p = model.project
        let t = p.time(of: note)
        VStack(alignment: .leading, spacing: 12) {
            let tag = p.noteTag(note.tag)
            HStack(spacing: 6) {
                Circle().fill(note.kind.color).frame(width: 9, height: 9)
                Text("Anotação do roteiro").font(.caption).foregroundStyle(.secondary)
            }
            LabeledContent("Situação") {
                Menu {
                    SituationMenuContent(project: p, pick: { k, t in model.setNoteSituation(note.id, kind: k, tag: t) },
                                         newTag: { model.newSituation(for: note.id) })
                } label: {
                    Text(tag?.name ?? (note.kind == .geral ? "Livre" : "\(note.kind.label) (só o tipo)"))
                }
                .help("Situações prontas por tipo, as deste espetáculo e “Nova situação…” (Roteiro › Situações… mostra todas)")
            }
            if let tag {
                Text((tag.isCustom ? "Deste espetáculo · \(tag.kind.label)" : tag.kind.groupTitle) + (tag.hint.map { " · " + $0 } ?? ""))
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            TextField(tag == nil ? "O que acontece (ex.: apaga a luz geral)" : "Detalhe, se quiser (ex.: quando a Clara sai)", text: $text)
                .textFieldStyle(.roundedBorder)
                .font(.body.weight(.semibold))
                .focused($textFocused)
                .onSubmit { commitText() }
            HStack(spacing: 6) {
                Text("Tempo")
                TextField("mm:ss.cc", text: $timeText)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12, design: .monospaced))
                    .frame(width: 96)
                    .onSubmit { commitTime() }
                Button("Agulha") { model.updateNote(note.id, time: model.clock.position) }
                    .help("Põe a anotação no ponto da agulha A")
            }
            HStack(spacing: 4) {
                ForEach([-1.0, -0.1, 0.1, 1.0], id: \.self) { d in
                    Button(d > 0 ? String(format: "+%.1f s", d) : String(format: "−%.1f s", -d)) {
                        model.updateNote(note.id, time: t + p.samples(d))
                    }
                }
            }
            .controlSize(.small)
            VStack(alignment: .leading, spacing: 2) {
                Toggle("Para a música e espera o operador", isOn: Binding(get: { p.noteStops(note) }, set: { model.setNoteStop(note.id, $0) }))
                Text(stopCaption(p))
                    .font(.caption).foregroundStyle(model.holdsEnabled ? Color.secondary : Color.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Toggle("Acompanha a música", isOn: Binding(get: { note.fixedTime != true }, set: { model.updateNote(note.id, fixed: !$0) }))
            Text(anchorText(p)).font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("Mostrar") { model.timeline?.showViewAt(seconds: p.seconds(t)) }
                    .help("Leva a vista até a anotação (a reprodução não muda)")
                Button("Agulha B aqui") { model.setCue(seconds: p.seconds(t)) }
                    .help("Prepara a agulha B no tempo da anotação")
                Spacer()
                Button(role: .destructive) { model.deleteNote(note.id) } label: { Image(systemName: "trash") }
                    .help("Apagar a anotação (Delete com a timeline em foco)")
            }
            Divider()
            Text("Arraste a etiqueta na faixa Roteiro para ajustar o tempo (ímã nos inícios das músicas e nas agulhas; ⌥ sem ímã). Botão direito na etiqueta troca a situação. Esc tira a seleção.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .onAppear {
            text = note.text
            timeText = Timecode.format(p.seconds(t))
            if model.focusNoteText == note.id { focusText() }
        }
        .onChangeValue(of: note) { n in
            if !textFocused { text = n.text }
            timeText = Timecode.format(model.project.seconds(model.project.time(of: n)))
        }
        .onChangeValue(of: model.focusNoteText) { id in if id == note.id { focusText() } }
        .onChangeValue(of: textFocused) { f in if !f { commitText() } }
        .onDisappear { commitText() }
    }

    private func focusText() {
        model.focusNoteText = nil
        DispatchQueue.main.async { textFocused = true }
    }

    private func commitText() {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let cur = model.note(note.id), s != cur.text { model.updateNote(note.id, text: s) }
    }

    private func commitTime() {
        let p = model.project
        if let (n, off) = ScriptText.parseSongRef(timeText), n <= p.songs.count, let start = p.songStart(p.songs[n - 1].id) {
            model.updateNote(note.id, time: start + p.samples(off))
        } else if let sec = ScriptText.parseTime(timeText), sec >= 0 {
            model.updateNote(note.id, time: p.samples(sec))
        } else {
            NSSound.beep()
            model.say("Tempo não reconhecido. Use mm:ss.cc, segundos, ou 7+00:12 (12 s depois do início da música 7).")
        }
        timeText = Timecode.format(model.project.seconds(model.project.time(of: model.note(note.id) ?? note)))
    }

    private func stopCaption(_ p: Project) -> String {
        if !model.holdsEnabled { return "As paradas estão desligadas: a música passa direto (Roteiro › Respeitar as paradas)." }
        let name = p.noteChip(note).map { "“\($0)”" } ?? "anotação livre"
        let def = p.defaultStops(note)
        let base = "Padrão de \(name): \(def ? "para" : "segue")."
        let what = p.noteStops(note) ? " Ao chegar aqui a música para; espaço continua." : ""
        return note.stop == nil ? base + what : base + " Mudado só nesta anotação." + what
    }

    private func anchorText(_ p: Project) -> String {
        if let s = note.songID, let i = p.songIndex(s) {
            let off = p.seconds(note.offset)
            let rel = off < 0 ? "\(Timecode.format(-off)) antes do início" : "\(Timecode.format(off)) depois do início"
            return "Presa à música \(i + 1) · \(p.songs[i].name), \(rel). Muda junto se a ordem ou as pausas mudarem."
        }
        return note.fixedTime == true ? "Fixa no tempo do espetáculo: não acompanha as músicas." : "No tempo do espetáculo (antes da primeira música)."
    }
}

struct ClipInspector: View {
    @EnvironmentObject var model: AppModel
    let clip: Clip
    @State private var name = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Clipe").font(.caption).foregroundStyle(.secondary)
            TextField("Nome", text: $name, onCommit: { model.renameClip(clip.id, name) })
                .textFieldStyle(.roundedBorder)
                .font(.title3.bold())
                .onAppear { name = clip.name }
            if let s = model.project.song(containing: clip.id) {
                LabeledContent("Música") {
                    HStack(spacing: 6) {
                        Text(s.name).lineLimit(1)
                        Button { model.promptRenameSong(s.id) } label: { Image(systemName: "pencil") }
                            .buttonStyle(.borderless).help("Renomear a música")
                    }
                }
            }
            LabeledContent("Cor") { ColorMenu(current: clip.color) { model.setClipColor([clip.id], $0) } }
            LabeledContent("Início", value: Timecode.format(model.project.seconds(clip.start)))
            LabeledContent("Duração", value: Timecode.format(model.project.seconds(clip.length)))
            if let m = model.project.media(clip.mediaID) {
                LabeledContent("Mídia") { Text(m.fileName).lineLimit(1).truncationMode(.middle) }
                LabeledContent("Formato", value: "\(m.channels) canal(is), \(Int(m.sampleRate)) Hz")
            }

            Divider()
            Text("Ganho base (clipe inteiro)").font(.headline)
            HStack {
                Slider(value: Binding(get: { max(-24, min(12, clip.gainDB)) }, set: { model.setGain(clip.id, ($0 * 2).rounded() / 2) }), in: -24...12)
                TextField("dB", value: Binding(get: { clip.gainDB }, set: { model.setGain(clip.id, $0) }),
                          format: .number.precision(.fractionLength(1)))
                    .frame(width: 56)
                    .textFieldStyle(.roundedBorder)
                Text("dB")
            }
            if clip.gainDB > 0 {
                Text("Aumento depende da margem da gravação: confira o medidor CLIP no ensaio.").font(.caption).foregroundStyle(.orange)
            }

            Divider()
            EnvelopeEditor(clip: clip)

            if model.project.mode == .imported || clip.fadeIn.length > 0 || clip.fadeOut.length > 0 {
                Divider()
                FadeEditor(clip: clip)
            }

            if let o = clip.origin {
                Divider()
                Text("Origem (Audition)").font(.headline)
                Text(String(format: "Ganho %+.1f dB · %d ponto(s) · fades %.2f s / %.2f s", o.gainDB, o.envelope.count,
                            model.project.seconds(o.fadeIn.length), model.project.seconds(o.fadeOut.length)))
                    .font(.caption).foregroundStyle(.secondary)
                if !clip.overrides.isEmpty {
                    Text("Ajustado no player: \(clip.overrides.sorted().map(overrideLabel).joined(separator: ", "))")
                        .font(.caption).foregroundStyle(.orange)
                    Button("Restaurar valores da origem") { model.restoreOrigin(clip.id) }
                }
            }
        }
    }

    func overrideLabel(_ s: String) -> String {
        ["gain": "ganho", "envelope": "volume", "fadeIn": "fade de entrada", "fadeOut": "fade de saída", "color": "cor", "name": "nome"][s] ?? s
    }
}

struct EnvelopeEditor: View {
    @EnvironmentObject var model: AppModel
    let clip: Clip

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Volume no tempo").font(.headline)
                Spacer()
                Toggle("Editar na timeline", isOn: $model.volumeMode).toggleStyle(.switch).controlSize(.mini)
            }
            Text(model.volumeMode ? "Clique no clipe para criar um ponto; arraste para mover; Delete remove." : "Ative para criar e mover pontos com o mouse.")
                .font(.caption).foregroundStyle(.secondary)
            let pts = clip.sortedEnvelope()
            if pts.isEmpty {
                Text("Sem pontos: 0 dB em todo o clipe.").font(.caption)
            } else {
                Grid(alignment: .leading, horizontalSpacing: 6, verticalSpacing: 4) {
                    GridRow {
                        Text("Tempo (s)").font(.caption2).foregroundStyle(.secondary)
                        Text("dB").font(.caption2).foregroundStyle(.secondary)
                        Text("")
                    }
                    ForEach(pts) { pt in
                        GridRow {
                            TextField("", value: Binding(get: { model.project.seconds(pt.time) },
                                                         set: { model.setPoint(clip.id, pt.id, time: model.project.samples($0)) }),
                                      format: .number.precision(.fractionLength(2)))
                                .frame(width: 80)
                            TextField("", value: Binding(get: { pt.db <= Gain.silenceDB ? -96 : pt.db },
                                                         set: { model.setPoint(clip.id, pt.id, db: $0) }),
                                      format: .number.precision(.fractionLength(1)))
                                .frame(width: 60)
                            Button { model.deletePoint(clip.id, pt.id) } label: { Image(systemName: "trash") }
                                .buttonStyle(.borderless)
                        }
                        .textFieldStyle(.roundedBorder)
                        .background(model.selectedPoint == pt.id ? Color.yellow.opacity(0.2) : .clear)
                    }
                }
            }
            Button("Ponto na posição da agulha") { model.addPointAtPlayhead() }
                .controlSize(.small)
            Text("Interpolação linear em dB; antes do 1º e depois do último ponto vale o valor da ponta. −96 dB = silêncio.")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }
}

struct FadeEditor: View {
    @EnvironmentObject var model: AppModel
    let clip: Clip

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Fades do clipe").font(.headline)
            fadeRow("Entrada", clip.fadeIn, isIn: true)
            fadeRow("Saída", clip.fadeOut, isIn: false)
            if model.project.mode == .sequence {
                Text("Na sequência, crossfades são definidos pela ligação entre músicas.").font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    func fadeRow(_ label: String, _ f: Fade, isIn: Bool) -> some View {
        HStack {
            Text(label).frame(width: 56, alignment: .leading)
            TextField("s", value: Binding(get: { model.project.seconds(f.length) },
                                          set: { model.setFade(clip.id, isIn: isIn, Fade(length: model.project.samples(max(0, $0)), curve: f.curve)) }),
                      format: .number.precision(.fractionLength(2)))
                .frame(width: 60).textFieldStyle(.roundedBorder)
            Text("s")
            Picker("", selection: Binding(get: { f.curve }, set: { model.setFade(clip.id, isIn: isIn, Fade(length: f.length, curve: $0)) })) {
                ForEach(FadeCurve.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .labelsHidden()
            .frame(width: 120)
        }
    }
}

struct LinkEditor: View {
    @EnvironmentObject var model: AppModel
    let fromSongID: UUID
    @State private var kind: TransitionKind = .cut
    @State private var duration: Double = 2
    @State private var loaded = false

    var body: some View {
        let p = model.project
        let i = p.songIndex(fromSongID) ?? 0
        let a = p.songs[i], b = p.songs[i + 1]
        let proposed = Link(fromSongID: fromSongID, kind: kind, duration: kind == .cut ? 0 : duration)
        let current = p.link(from: fromSongID) ?? Link(fromSongID: fromSongID)
        let shifts = p.previewLinkChange(proposed)
        let errors: [Int: String] = {
            var copy = p
            if let k = copy.links.firstIndex(where: { $0.fromSongID == fromSongID }) { copy.links[k] = proposed } else { copy.links.append(proposed) }
            return copy.computeSequenceLayout().errors
        }()

        return VStack(alignment: .leading, spacing: 12) {
            Text("Transição").font(.caption).foregroundStyle(.secondary)
            Text("\(a.name)  →  \(b.name)").font(.headline)
            Picker("Tipo", selection: $kind) {
                ForEach(TransitionKind.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.radioGroup)
            if kind != .cut {
                HStack {
                    Text(kind == .crossfade ? "Sobreposição" : "Silêncio")
                    TextField("s", value: $duration, format: .number.precision(.fractionLength(1)))
                        .frame(width: 60).textFieldStyle(.roundedBorder)
                    Text("s")
                    Stepper("", value: $duration, in: 0.1...600, step: 0.5).labelsHidden()
                }
            }
            Text(semantics).font(.caption).foregroundStyle(.secondary)
            if let err = errors[i] {
                Label(err, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.callout)
            }
            if proposed != current {
                Divider()
                Text("Prévia").font(.headline)
                if shifts.isEmpty {
                    Text("Nenhuma música muda de lugar.").font(.caption)
                } else {
                    ForEach(shifts, id: \.songID) { s in
                        Text("\(p.song(s.songID)?.name ?? "?"): \(s.shift > 0 ? "+" : "")\(String(format: "%.2f", p.seconds(s.shift))) s")
                            .font(.system(size: 11, design: .monospaced))
                    }
                }
                let newTotal = p.seconds(p.duration) + (shifts.last.map { p.seconds($0.shift) } ?? 0)
                Text("Duração total: \(Timecode.format(p.seconds(p.duration))) → \(Timecode.format(newTotal))").font(.caption)
                HStack {
                    Button("Aplicar") { model.applyLink(proposed) }
                        .keyboardShortcut(.defaultAction)
                        .disabled(errors[i] != nil)
                    Button("Descartar") { load(current) }
                }
                if model.isPlaying {
                    Text("Pause a reprodução para aplicar.").font(.caption).foregroundStyle(.orange)
                }
            }
        }
        .onAppear { if !loaded { load(current); loaded = true } }
    }

    var semantics: String {
        switch kind {
        case .cut: return "A próxima começa exatamente no fim desta, sem intervalo nem sobreposição."
        case .crossfade: return "A próxima começa antes do fim desta; as duas tocam juntas com curvas de potência constante."
        case .pause: return "Esta termina, o silêncio corre na timeline e a próxima começa sozinha. Espaço pausa também no silêncio."
        }
    }

    func load(_ l: Link) {
        kind = l.kind
        duration = l.kind == .cut ? 2 : l.duration
    }
}

// MARK: - Barra de estado

struct StatusBar: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        HStack(spacing: 12) {
            if let m = model.message {
                Text(m).lineLimit(1)
            } else if case .failed(let why) = model.transport {
                Text(why).foregroundStyle(.red)
            } else if case .outputLost(let why) = model.transport {
                Text(why).foregroundStyle(.red)
            } else {
                Text("Espaço: tocar/pausar · Régua: move a reprodução · Faixas: agulha B (ímã, ⌥ livre) · ⌥←/→: B música a música · ←/→ e vista geral: navegar · ⌘/: atalhos")
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if !model.mediaIssues.isEmpty {
                Button("\(model.mediaIssues.count) mídia(s) pendente(s)") { model.showMediaSheet = true }
                    .foregroundStyle(.red)
            }
            Text(model.fileURL?.lastPathComponent ?? "não salvo")
                .foregroundStyle(.secondary)
            if model.dirty { Text("●").foregroundStyle(.orange).help("Alterações não salvas") }
        }
        .font(.system(size: 11))
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(Color(white: 0.13))
    }
}

// MARK: - Folhas

struct ReportSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Compatibilidade da sessão").font(.title2.bold())
            if let o = model.project.origin {
                Text((o.path as NSString).lastPathComponent + " · \(Int(o.sessionSampleRate)) Hz" + (o.appVersion.map { " · Audition \($0)" } ?? ""))
                    .foregroundStyle(.secondary)
                List(o.report.items) { item in
                    HStack(alignment: .top, spacing: 10) {
                        Text(item.status.label)
                            .font(.system(size: 10, weight: .bold))
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(RoundedRectangle(cornerRadius: 4).fill(color(item.status)))
                            .foregroundStyle(.black)
                            .frame(width: 96, alignment: .leading)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.feature).bold()
                            Text(item.detail).font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 3)
                }
                .frame(minHeight: 300)
                if !o.report.blocking.isEmpty {
                    Text("Itens “Sem suporte” mudam o som em relação ao Audition. Itens “Ausente” precisam ser resolvidos antes de tocar. Consolide no Audition (mixdown por música ou stems) e use “Atualizar do Audition”.")
                        .font(.callout).foregroundStyle(.orange)
                }
            } else {
                Text("Projeto sem sessão de origem.")
            }
            HStack {
                Spacer()
                Button("Fechar") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 680, height: 520)
    }

    func color(_ s: CompatibilityReport.Status) -> Color {
        switch s {
        case .faithful: return .green
        case .transformed: return .yellow
        case .unsupported: return .orange
        case .missing: return .red
        }
    }
}

struct MediaSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Mídias").font(.title2.bold())
            if model.mediaIssues.isEmpty {
                Label("Todas as mídias usadas foram encontradas e conferidas.", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else {
                Text("Resolva cada vínculo antes de tocar. O projeto não é alterado até você escolher o arquivo.").foregroundStyle(.secondary)
                List(model.mediaIssues) { issue in
                    HStack {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        VStack(alignment: .leading) {
                            Text(issue.text)
                            if let m = model.project.media(issue.mediaID) {
                                Text(m.originalPath ?? m.path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            }
                        }
                        Spacer()
                        Button("Localizar…") { model.relink(issue.mediaID) }
                    }
                }
                .frame(minHeight: 220)
            }
            HStack {
                Button("Conferir de novo") { model.verifyMedia() }
                Spacer()
                Button("Fechar") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 640, height: 420)
    }
}

struct UpdateSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss
    let plan: SessionUpdatePlan

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Atualizar do Audition").font(.title2.bold())
            if plan.isEmpty {
                Label("A sessão salva é igual à versão carregada.", systemImage: "checkmark.circle")
            } else {
                Text("\(plan.changes.count) diferença(s) · \(plan.keptOverrides) ajuste(s) local(is) mantido(s)").foregroundStyle(.secondary)
                List {
                    if !plan.conflicts.isEmpty {
                        Section("Conflitos para revisar") {
                            ForEach(plan.conflicts, id: \.self) { Label($0, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                        }
                    }
                    Section("Diferenças") {
                        ForEach(plan.changes) { c in Text(c.text) }
                    }
                }
                .frame(minHeight: 260)
            }
            let blocking = plan.newProject.origin?.report.blocking ?? []
            if !blocking.isEmpty {
                Text("A nova versão tem \(blocking.count) alerta(s) de compatibilidade. Confira o relatório depois de aplicar.")
                    .font(.callout).foregroundStyle(.orange)
            }
            Text("A versão nova já está preparada. A troca acontece de uma vez, com a reprodução pausada; o projeto é salvo como nova revisão e a anterior fica guardada.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancelar") { model.updatePlan = nil; dismiss() }
                Button("Aplicar nova versão") { model.applyUpdate(plan); dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(plan.isEmpty || model.isPlaying)
            }
        }
        .padding(20)
        .frame(width: 660, height: 500)
    }
}

// MARK: - Atalhos

struct ShortcutsSheet: View {
    @Environment(\.dismiss) var dismiss

    let groups: [(String, [(String, String)])] = [
        ("Reprodução", [
            ("Espaço", "Tocar / pausar (uma vez por toque; segurar não repete; em campo de texto, digita)"),
            ("Clique ou arraste na régua", "Move a reprodução (agulha A); o salto acontece ao soltar"),
            ("⌥ durante o arraste", "Desliga o ímã nos inícios das músicas"),
            ("Esc durante o arraste", "Cancela"),
            ("⌘L", "Mostrar reprodução (leva a vista até a agulha)"),
            ("Acompanhar (caixa no alto)", "Ligado, a vista segue a agulha em tudo; desligado, fica onde você deixar. Só você muda"),
        ]),
        ("Agulha B (troca de pista, estilo mesa de DJ)", [
            ("⌥→ ou ⌘→", "Prepara a agulha B no início da próxima música; repita para avançar música por música"),
            ("⌥← ou ⌘←", "Agulha B na música anterior"),
            ("Clique ou arraste nas faixas", "Põe a agulha B ali (ímã nos inícios e no fim, ⌥ livre); não mexe no som"),
            ("Botão “Tocar B” (só na tela)", "Corta a música atual na hora e toca só a música da agulha B"),
            ("⌥⌘F", "Tocar a seguir (fila): a música selecionada entra depois da que toca, como referência ao mesmo arquivo; as seguintes andam para frente e a agulha segue"),
            ("⌥⌘↑ / ⌥⌘↓", "Move a música selecionada uma posição na ordem (tocando, só as que ainda não começaram)"),
            ("Arrastar na lista Sequência", "Dentro da lista muda a ordem; solta na timeline, a música entra ali (linha amarela mostra onde)"),
            ("Botão direito no clipe", "Tocar a seguir, Remover da timeline, Agulha B no início"),
            ("⌥⌘S", "Salvar execução: a timeline como tocou e o registro com as horas (.txt)"),
            ("Esc", "Limpa a agulha B (sem seleção ativa)"),
        ]),
        ("Vista (nunca muda a reprodução)", [
            ("← / →", "Rola um quarto de tela (com ⇧: uma tela)"),
            ("Home / End", "Início / fim do espetáculo"),
            ("↑ / ↓", "Rola as trilhas"),
            ("Roda ou trackpad", "Rola; roda comum (mouse, botão giratório), ⇧ + roda ou roda sobre a régua rolam na horizontal"),
            ("⌘ ou ⌥ + roda, pinça", "Zoom no ponto do mouse"),
            ("⌃← / ⌃→", "Zoom (controle Bluetooth de navegação; desligue o atalho \"Mover um espaço\" do macOS)"),
            ("+ / −  ·  ⌘= / ⌘−", "Aproximar / afastar, como no Audition (na agulha, se ela estiver na vista); segurar continua. O + vale sem ⇧ e no teclado numérico"),
            ("⌘0", "Ver tudo e ajustar a altura das trilhas"),
            ("⌥⌘P", "Mostrar ou ocultar o painel de andamento (barra da direita)"),
            ("⌘Espaço · apertar o botão giratório", "Ver tudo (no app, o Spotlight fica desligado)"),
            ("Girar a roda de cima do controle · ⌃⌥⌘← / ⌃⌥⌘→", "Anda a vista, pelo cabo e pelo Bluetooth (com a roda reprogramada para mandar essas teclas)"),
            ("Apertar e girar a roda de cima", "Volume do Mac; com a opção de Reprodução ligada, anda a vista pelo Bluetooth"),
            ("⌥⌘= / ⌥⌘−", "Trilhas mais altas / mais baixas"),
            ("Vista geral (faixa de baixo)", "Clique ou arraste para levar a vista até lá"),
            ("Duplo clique na barra do nome ou na música", "Enquadra o clipe ou a música"),
        ]),
        ("Edição (com a reprodução pausada)", [
            ("Clique na barra do nome do clipe", "Seleciona o clipe (⌘ ou ⇧ clique no clipe soma à seleção)"),
            ("⌘E", "Liga / desliga edição de volume na timeline"),
            ("⌘K", "Ponto de volume na posição da agulha"),
            ("Delete", "Apaga o ponto de volume selecionado (timeline em foco)"),
            ("⌘Z / ⇧⌘Z", "Desfazer / refazer (em campo de texto, só o texto)"),
            ("Esc", "Limpa a seleção (timeline em foco)"),
            ("Return num campo", "Confirma e devolve o foco à timeline"),
        ]),
        ("Roteiro (anotações no tempo; vale também tocando)", [
            ("⌥⌘N", "Nova anotação na posição da agulha A"),
            ("Duplo clique na faixa Roteiro", "Nova anotação livre ali (ímã nos inícios das músicas e nas agulhas, ⌥ livre)"),
            ("Botão direito na faixa Roteiro", "Nova anotação ali já com a situação (Deixa, Música direto, Fecha a cortina…)"),
            ("Botão direito na etiqueta", "Troca a situação, edita o texto ou apaga"),
            ("+ na agulha (cabeçalho da faixa)", "Escolhe a situação da anotação nova na agulha"),
            ("Arrastar a etiqueta", "Ajusta o tempo da anotação (⌥ sem ímã, ⌘Z desfaz)"),
            ("Clique / duplo clique na etiqueta", "Seleciona / edita o texto no painel da direita"),
            ("Delete", "Apaga a anotação selecionada (timeline em foco)"),
            ("⌥⌘R", "Mostrar ou ocultar a faixa do roteiro"),
            ("Roteiro › Situações…", "As prontas, por tipo, e as deste espetáculo (criar, renomear, mudar a cor)"),
            ("Situação com ⏸ (Deixa, Fecha a cortina, Troca de cortina ou de cenário, Intervalo, Aplausos, Espera o apresentador, Pausa)", "A música para ali e espera; espaço continua do mesmo ponto"),
            ("Roteiro › Respeitar as paradas", "Liga ou desliga todas as paradas (ensaio corrido)"),
            ("Menu Roteiro", "Importar, colar, copiar e exportar o roteiro em texto"),
        ]),
        ("Arquivo", [
            ("⌘N / ⌘O", "Novo / abrir projeto"),
            ("⌘S / ⇧⌘S", "Salvar / salvar como"),
            ("⌘I", "Importar sessão do Audition"),
            ("⇧⌘U", "Atualizar do Audition"),
            ("⇧⌘A", "Adicionar músicas"),
            ("⌘/", "Esta lista"),
        ]),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Atalhos do teclado").font(.title2.bold())
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(groups, id: \.0) { g in
                        Text(g.0).font(.headline)
                        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 5) {
                            ForEach(g.1, id: \.0) { row in
                                GridRow {
                                    Text(row.0).font(.system(size: 12, weight: .semibold, design: .monospaced)).frame(width: 230, alignment: .leading)
                                    Text(row.1).font(.system(size: 12)).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Spacer()
                Button("Fechar") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 720, height: 600)
    }
}

/// Apresenta a folha dos canais (a chave publica quando abrir).
struct AmbientSheetHost: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var sw: AmbientSwitch

    var body: some View {
        Color.clear.sheet(isPresented: $sw.showSettings) { AmbientSettingsSheet(sw: sw).environmentObject(model) }
    }
}
