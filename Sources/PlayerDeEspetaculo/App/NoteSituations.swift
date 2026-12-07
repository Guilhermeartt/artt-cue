import AppKit
import SwiftUI
import PlayerCore

// Situações do roteiro nos menus (faixa, botão "+ na agulha" e painel da direita) e a janela
// que mostra as prontas e as deste espetáculo.

/// Item de menu que roda um bloco; o alvo fica guardado no próprio item.
final class MenuAction: NSObject {
    let run: () -> Void
    init(_ run: @escaping () -> Void) { self.run = run }
    @objc func fire(_ sender: Any?) { run() }
}

extension NSMenuItem {
    static func action(_ title: String, _ run: @escaping () -> Void) -> NSMenuItem {
        let a = MenuAction(run)
        let item = NSMenuItem(title: title, action: #selector(MenuAction.fire(_:)), keyEquivalent: "")
        item.target = a
        item.representedObject = a
        return item
    }

    static func label(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }
}

enum SituationMenu {
    /// Bolinha na cor do tipo, para os menus.
    static func swatch(_ k: NoteKind) -> NSImage {
        let img = NSImage(size: NSSize(width: 10, height: 10), flipped: false) { r in
            k.nsColor.setFill()
            NSBezierPath(ovalIn: r.insetBy(dx: 1, dy: 1)).fill()
            return true
        }
        img.isTemplate = false
        return img
    }

    /// Escolha da situação: um submenu por tipo (o tipo sozinho e as prontas), as deste
    /// espetáculo, "Livre" e "Nova situação…". `current` marca a escolha atual.
    static func items(_ p: Project, current: ShowNote? = nil,
                      pick: @escaping (NoteKind, String?) -> Void, newTag: @escaping () -> Void) -> [NSMenuItem] {
        var out: [NSMenuItem] = []
        for k in NoteKind.allCases where k != .geral {
            let sub = NSMenu()
            sub.autoenablesItems = false
            let generic = NSMenuItem.action("\(k.label) (só o tipo, texto livre)" + (k.stopsByDefault ? "  ⏸" : "")) { pick(k, nil) }
            if let c = current, c.tag == nil, c.kind == k { generic.state = .on }
            sub.addItem(generic)
            sub.addItem(.separator())
            for t in p.allNoteTags where t.kind == k {
                let it = NSMenuItem.action(t.menuTitle) { pick(t.kind, t.id) }
                it.toolTip = t.hint
                if current?.tag == t.id { it.state = .on }
                sub.addItem(it)
            }
            let head = NSMenuItem(title: k.groupTitle, action: nil, keyEquivalent: "")
            head.image = swatch(k)
            head.submenu = sub
            if current?.kind == k { head.state = .mixed }
            out.append(head)
        }
        let custom = p.noteTagList
        if !custom.isEmpty {
            out.append(.separator())
            out.append(.sectionHeader(title: "Deste espetáculo"))
            for t in custom {
                let it = NSMenuItem.action(t.menuTitle) { pick(t.kind, t.id) }
                it.image = swatch(t.kind)
                if current?.tag == t.id { it.state = .on }
                out.append(it)
            }
        }
        out.append(.separator())
        let free = NSMenuItem.action("Livre (sem situação)") { pick(.geral, nil) }
        free.image = swatch(.geral)
        if let c = current, c.tag == nil, c.kind == .geral { free.state = .on }
        out.append(free)
        out.append(.action("Nova situação…", newTag))
        return out
    }
}

extension NoteTag {
    /// Nome no menu, com ⏸ quando ela para a música e espera o operador.
    var menuTitle: String { stopsByDefault ? "\(name)  ⏸" : name }
}

/// Mesmo menu no SwiftUI (painel da direita).
struct SituationMenuContent: View {
    let project: Project
    let pick: (NoteKind, String?) -> Void
    let newTag: () -> Void

    var body: some View {
        ForEach(NoteKind.allCases.filter { $0 != .geral }, id: \.self) { k in
            Menu(k.groupTitle) {
                Button("\(k.label) (só o tipo, texto livre)" + (k.stopsByDefault ? "  ⏸" : "")) { pick(k, nil) }
                Divider()
                ForEach(project.allNoteTags.filter { $0.kind == k }) { t in
                    Button(t.menuTitle) { pick(t.kind, t.id) }
                }
            }
        }
        if !project.noteTagList.isEmpty {
            Divider()
            Section("Deste espetáculo") {
                ForEach(project.noteTagList) { t in
                    Button(t.menuTitle) { pick(t.kind, t.id) }
                }
            }
        }
        Divider()
        Button("Livre (sem situação)") { pick(.geral, nil) }
        Button("Nova situação…") { newTag() }
    }
}

/// Roteiro › Situações…: as deste espetáculo (editáveis) e as prontas, por tipo.
struct NoteTagsSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let p = model.project
        VStack(alignment: .leading, spacing: 12) {
            Text("Situações do roteiro").font(.title2.bold())
            Text("Escolha a situação de cada anotação no painel da direita ou com o botão direito na faixa Roteiro. As prontas valem em qualquer espetáculo; as deste espetáculo ficam gravadas no projeto. O texto da anotação completa a situação (ex.: Deixa — quando a Clara sai). As marcadas com ⏸ param a música ali e esperam o operador (espaço continua); cada anotação pode mudar isso no painel da direita.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Text("Deste espetáculo").font(.headline)
                        Spacer()
                        Button("Nova situação…") { _ = model.promptNewNoteTag() }
                    }
                    if p.noteTagList.isEmpty {
                        Text("Nenhuma ainda. Crie as que se repetem neste espetáculo (ex.: Entrada do 9º ano, Troca para a neve).")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    ForEach(p.noteTagList) { t in
                        CustomTagRow(tag: t, uses: p.noteTagUses(t.id)).id(t.id)
                    }
                    Divider()
                    Text("Prontas").font(.headline)
                    ForEach(NoteKind.allCases.filter { $0 != .geral }, id: \.self) { k in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Circle().fill(k.color).frame(width: 9, height: 9)
                                Text(k.groupTitle).font(.subheadline.bold())
                            }
                            ForEach(NoteTag.catalog.filter { $0.kind == k }) { t in
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Text(t.menuTitle).frame(width: 190, alignment: .leading)
                                    Text(t.hint ?? "").font(.caption).foregroundStyle(.secondary)
                                    Spacer(minLength: 0)
                                }
                                .padding(.leading, 15)
                            }
                        }
                    }
                }
                .padding(.trailing, 8)
            }
            HStack {
                Spacer()
                Button("Fechar") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 620, height: 640)
    }
}

private struct CustomTagRow: View {
    @EnvironmentObject var model: AppModel
    let tag: NoteTag
    let uses: Int
    @State private var name = ""

    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(tag.kind.color).frame(width: 9, height: 9)
            TextField("Nome", text: $name)
                .textFieldStyle(.roundedBorder)
                .frame(width: 190)
                .onSubmit { commit() }
            Picker("", selection: Binding(get: { tag.kind }, set: { model.setNoteTagKind(tag.id, $0) })) {
                ForEach(NoteKind.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .labelsHidden()
            .frame(width: 120)
            Toggle("⏸ para", isOn: Binding(get: { tag.stopsByDefault }, set: { model.setNoteTagStops(tag.id, $0) }))
                .toggleStyle(.checkbox)
                .help("Ao chegar numa anotação desta situação, a música para e espera o operador")
            Text(uses == 0 ? "sem uso" : (uses == 1 ? "1 anotação" : "\(uses) anotações"))
                .font(.caption).foregroundStyle(.secondary)
            Spacer()
            Button(role: .destructive) { model.deleteNoteTag(tag.id) } label: { Image(systemName: "trash") }
                .buttonStyle(.borderless)
                .help("Apagar a situação (as anotações dela ficam com o tipo e o nome no texto)")
        }
        .onAppear { name = tag.name }
        .onChange(of: tag.name) { _, n in name = n }
        .onDisappear { commit() }
    }

    private func commit() {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard n != tag.name else { return }
        if !model.renameNoteTag(tag.id, n) { name = tag.name }
    }
}
