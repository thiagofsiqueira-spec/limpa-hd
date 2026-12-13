import SwiftUI
import AppKit

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
struct LimpaHDApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup("Limpa HD") {
            ContentView()
                .environmentObject(model)
                .frame(minWidth: 1050, minHeight: 680)
                .onAppear { model.start() }
        }
        .defaultSize(width: 1200, height: 800)
        .commands { CommandGroup(replacing: .newItem) {} }
    }
}

// MARK: - Janela principal

struct ContentView: View {
    @EnvironmentObject var m: AppModel

    var body: some View {
        VStack(spacing: 0) {
            Header()
            TopBar()
            if m.needsFullDisk { FullDiskBanner() }
            TabBar()
            Divider()
            Group {
                switch m.aba {
                case .resumo: SummaryView()
                case .arquivos: FilesView()
                case .pastas: FoldersView()
                case .duplicados: DupsView()
                case .lixo: JunkView()
                case .nuvem: CloudView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .disabled(m.scanning)
            StatusBar()
        }
    }
}

/// Barra de abas própria (a TabView padrão some em algumas versões do macOS).
struct TabBar: View {
    @EnvironmentObject var m: AppModel
    static let abas: [(Aba, String, String)] = [
        (.resumo, "Resumo", "chart.bar"),
        (.arquivos, "Arquivos", "doc.on.doc"),
        (.pastas, "Pastas maiores", "folder"),
        (.duplicados, "Duplicados", "square.on.square"),
        (.lixo, "Lixo e temporários", "trash"),
        (.nuvem, "Nuvem", "icloud")
    ]

    var body: some View {
        HStack(spacing: 4) {
            ForEach(TabBar.abas, id: \.0) { item in
                let ativa = m.aba == item.0
                Button { m.aba = item.0 } label: {
                    Label(item.1, systemImage: item.2)
                        .padding(.horizontal, 14).padding(.vertical, 7)
                        .background(RoundedRectangle(cornerRadius: 8).fill(ativa ? Color.accentColor : Color.secondary.opacity(0.1)))
                        .foregroundStyle(ativa ? Color.white : Color.primary)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .disabled(m.scanning)
    }
}

struct Header: View {
    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "internaldrive.fill").font(.system(size: 30)).foregroundStyle(.white.opacity(0.9))
            VStack(alignment: .leading, spacing: 2) {
                Text("Limpa HD").font(.system(size: 24, weight: .semibold)).foregroundStyle(.white)
                Text("Descubra o que ocupa espaço no seu disco e libere com segurança (tudo vai para a Lixeira).")
                    .foregroundStyle(.white.opacity(0.75))
            }
            Spacer()
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
        .background(Color(red: 0.11, green: 0.18, blue: 0.31))
    }
}

struct TopBar: View {
    @EnvironmentObject var m: AppModel

    var body: some View {
        HStack(spacing: 10) {
            Text("Analisar:")
            Picker("", selection: $m.targetPath) {
                ForEach(m.targets) { t in Text(t.nome).tag(t.path) }
            }
            .labelsHidden()
            .frame(width: 420)
            .disabled(m.busy)
            Button("Escolher pasta…") { m.pickFolder() }.disabled(m.busy)
            Button { m.scan(m.targetPath) } label: { Label("Analisar", systemImage: "play.fill") }
                .buttonStyle(.borderedProminent).tint(.green).disabled(m.busy)
            Button("Cancelar") { m.cancel() }.disabled(!m.busy)
            Spacer()
            if m.busy { ProgressView().controlSize(.small) }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

struct FullDiskBanner: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        HStack {
            Image(systemName: "lock.shield").foregroundStyle(.orange)
            Text("Para ver TODAS as pastas, dê \"Acesso Total ao Disco\" ao Limpa HD (Ajustes do Sistema › Privacidade e Segurança) e abra o app de novo.")
                .font(.callout)
            Spacer()
            Button("Abrir ajustes") { m.openFullDiskSettings() }
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .background(Color.orange.opacity(0.12))
    }
}

struct StatusBar: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        HStack {
            Text(m.status).lineLimit(1).truncationMode(.middle).font(.callout)
            Spacer()
        }
        .padding(.horizontal, 16).padding(.vertical, 6)
        .background(Color(nsColor: .underPageBackgroundColor))
    }
}

/// Barra de botões que quebra linha quando não cabe.
struct ActionBar<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        HStack(spacing: 8) { content; Spacer(minLength: 0) }
            .padding(.horizontal, 10).padding(.vertical, 8)
    }
}

// MARK: - Resumo

struct SummaryView: View {
    @EnvironmentObject var m: AppModel

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if m.diskTotal > 0 { DiskBar() }
                    Text("O que está ocupando espaço").font(.title3.weight(.semibold)).padding(.top, 6)
                    if !m.caption.isEmpty { Text(m.caption).font(.caption).foregroundStyle(.secondary) }
                    let total = m.catSizes.reduce(0, +)
                    if total == 0 {
                        Text(m.scanning ? "Analisando, aguarde..." : "Escolha um disco ou pasta lá em cima e clique em \"Analisar\".")
                            .foregroundStyle(.secondary)
                    } else {
                        let maxV = max(1, m.catSizes.max() ?? 1)
                        let order = Cat.allCases.filter { m.catCounts[$0.rawValue] > 0 }.sorted { m.catSizes[$0.rawValue] > m.catSizes[$1.rawValue] }
                        ForEach(order) { c in
                            CatRow(cat: c, size: m.catSizes[c.rawValue], count: m.catCounts[c.rawValue], total: total, maxV: maxV)
                                .onTapGesture { if !m.scanning { m.showFiles(cat: c.rawValue) } }
                        }
                        Text("Dica: clique em uma categoria para ver e limpar os arquivos dela.").font(.caption).foregroundStyle(.secondary)
                        LocationSummary().padding(.top, 10)
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    Text("Atalhos:").foregroundStyle(.secondary)
                    Button("Maiores arquivos") { m.showFiles() }
                    Button("Mais de 1 GB") { m.showFiles(size: 5) }
                    Button("Vídeos") { m.showFiles(cat: Cat.videos.rawValue) }
                    Button("Instaladores antigos") { m.showFiles(cat: Cat.compactados.rawValue, age: 2) }
                    Button("Pastas maiores") { m.aba = .pastas }
                    Button("Procurar duplicados") { m.aba = .duplicados }
                    Button("Limpar temporários") { m.aba = .lixo }
                    Button("Analisar Downloads") { let d = Safety.home + "/Downloads"; m.selectTarget(d); m.scan(d) }
                    Button("Armazenamento do macOS") { m.openStorageSettings() }
                }
                .padding(.horizontal, 12).padding(.vertical, 10)
            }
        }
    }
}

struct DiskBar: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        let used = m.diskTotal - m.diskFree
        let ratio = Double(used) / Double(max(1, m.diskTotal))
        let color: Color = ratio > 0.9 ? .red : (ratio > 0.75 ? .orange : .blue)
        VStack(alignment: .leading, spacing: 8) {
            Text("Disco \(m.diskName)").font(.title3.weight(.semibold))
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 7).fill(Color.secondary.opacity(0.15))
                    RoundedRectangle(cornerRadius: 7).fill(color).frame(width: max(12, g.size.width * ratio))
                }
            }
            .frame(height: 22)
            Text("\(Fmt.size(used)) usados de \(Fmt.size(m.diskTotal))  ·  \(Fmt.size(m.diskFree)) livres (\(Int((1 - ratio) * 100))% livre)" +
                 (ratio > 0.9 ? "  —  disco quase cheio!" : ""))
                .foregroundStyle(.secondary)
        }
    }
}

struct CatRow: View {
    let cat: Cat
    let size: Int64
    let count: Int
    let total: Int64
    let maxV: Int64
    @State private var hover = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: cat.icone).foregroundStyle(cat.cor).frame(width: 20)
            Text(cat.nome).frame(width: 230, alignment: .leading)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.secondary.opacity(0.15))
                    Capsule().fill(cat.cor).frame(width: max(6, g.size.width * Double(size) / Double(maxV)))
                }
            }
            .frame(height: 12)
            Text("\(Fmt.size(size))  ·  \(Fmt.n(count)) itens  ·  \(Fmt.pct(100 * Double(size) / Double(max(1, total))))")
                .monospacedDigit()
                .frame(width: 290, alignment: .trailing)
        }
        .padding(.vertical, 7).padding(.horizontal, 8)
        .background(RoundedRectangle(cornerRadius: 8).fill(hover ? Color.secondary.opacity(0.08) : Color.clear))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
    }
}

// MARK: - Arquivos

struct FilesView: View {
    @EnvironmentObject var m: AppModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Picker("Tipo:", selection: $m.fCat) {
                    Text("Todos os tipos").tag(-1)
                    ForEach(Cat.allCases) { c in Text(c.nome).tag(c.rawValue) }
                }.frame(width: 260)
                Picker("Tamanho:", selection: $m.fSize) {
                    ForEach(0..<AppModel.sizeNames.count, id: \.self) { i in Text(AppModel.sizeNames[i]).tag(i) }
                }.frame(width: 230)
                Picker("Idade:", selection: $m.fAge) {
                    ForEach(0..<AppModel.ageNames.count, id: \.self) { i in Text(AppModel.ageNames[i]).tag(i) }
                }.frame(width: 240)
                Picker("Onde:", selection: $m.fOnde) {
                    Text("Qualquer lugar").tag(-1)
                    ForEach(Onde.allCases) { o in Text(o.nome).tag(o.rawValue) }
                }.frame(width: 250)
                TextField("Buscar nome (Enter)", text: $m.fSearch)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 180)
                    .onSubmit { m.applyFilter() }
                if let f = m.fFolder {
                    Text("Pasta: \(f)").lineLimit(1).truncationMode(.head).foregroundStyle(.blue)
                    Button("ver todas") { m.fFolder = nil }.buttonStyle(.link)
                }
                Spacer(minLength: 0)
            }
            .padding(10)

            Table(m.rows, selection: $m.selection, sortOrder: $m.sortOrder) {
                TableColumn("Nome", value: \.name) { e in
                    HStack(spacing: 6) {
                        Image(systemName: e.cat.icone).foregroundStyle(e.cat.cor).frame(width: 16)
                        Text(e.name).lineLimit(1)
                    }
                }
                .width(min: 180, ideal: 300)
                TableColumn("Ocupa no Mac", value: \.size) { e in
                    Text(Fmt.size(e.size)).monospacedDigit().frame(maxWidth: .infinity, alignment: .trailing)
                }
                .width(min: 80, ideal: 95)
                TableColumn("Tamanho real", value: \.logical) { e in
                    Text(Fmt.size(e.logical)).monospacedDigit().foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .trailing)
                }
                .width(min: 80, ideal: 95)
                TableColumn("Onde está", value: \.ondeTexto) { e in
                    HStack(spacing: 5) {
                        Image(systemName: e.onde.icone).foregroundStyle(e.onde.cor)
                        Text(e.ondeTexto).lineLimit(1)
                    }
                    .help(e.onde.dica)
                }
                .width(min: 120, ideal: 190)
                TableColumn("Tipo", value: \.catName).width(min: 90, ideal: 140)
                TableColumn("Modificado em", value: \.modified) { e in Text(Fmt.data.string(from: e.modified)) }
                    .width(min: 80, ideal: 100)
                TableColumn("Pasta", value: \.folder) { e in Text(e.folder).lineLimit(1).truncationMode(.head) }
                    .width(min: 150, ideal: 420)
            }
            .contextMenu(forSelectionType: Int.self) { ids in
                let fs = m.entries(for: ids)
                Button("Abrir") { m.open(fs.map { $0.path }) }
                Button("Mostrar no Finder") { m.reveal(fs.map { $0.path }) }
                Button("Ver só os arquivos desta pasta") { if let f = fs.first { m.fFolder = f.folder } }
                Divider()
                Button("Mover para…") { m.move(fs) }
                Button("Mover para o iCloud Drive") { m.moveToICloud(fs) }
                Button("Mover para o Google Drive") { m.moveToGoogleDrive(fs) }
                Button("Enviar para o Google Fotos (fotos e vídeos)") { m.sendToGooglePhotos(fs) }
                Button("Liberar espaço no Mac (deixar só na nuvem)") { m.freeLocal(fs) }
                Divider()
                Button("Mover para a Lixeira") { m.trash(fs) }
                Divider()
                Button("Copiar caminho") { m.copyPaths(fs.map { $0.path }) }
            } primaryAction: { ids in
                m.open(m.entries(for: ids).map { $0.path })
            }
            .onDeleteCommand { m.trash(m.selectedFiles) }

            HStack {
                let sel = m.selectedFiles
                Text("\(Fmt.n(m.rowsCount)) itens na lista  ·  \(Fmt.size(m.rowsSize))" +
                     (m.rowsCount > m.rows.count ? "  (mostrando os \(Fmt.n(m.rows.count)) primeiros)" : "") +
                     (sel.isEmpty ? "" : "      Selecionados: \(Fmt.n(sel.count)) (\(Fmt.size(sel.reduce(0) { $0 + $1.size })))"))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("⌘ ou ⇧ + clique seleciona vários · Delete manda para a Lixeira").font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12).padding(.top, 6)

            ActionBar {
                Button("Abrir") { m.open(m.selectedFiles.map { $0.path }) }
                Button("Mostrar no Finder") { m.reveal(m.selectedFiles.map { $0.path }) }
                Button("Mover para…") { m.move(m.selectedFiles) }
                Menu {
                    Button("iCloud Drive") { m.moveToICloud(m.selectedFiles) }
                    Button("Google Drive") { m.moveToGoogleDrive(m.selectedFiles) }
                    Button("Google Fotos (só fotos e vídeos)") { m.sendToGooglePhotos(m.selectedFiles) }
                    Divider()
                    Button("Liberar espaço no Mac (já está na nuvem)") { m.freeLocal(m.selectedFiles) }
                } label: { Label("Mandar para a nuvem", systemImage: "icloud.and.arrow.up") }
                .fixedSize()
                Button { m.freeLocal(m.selectedFiles) } label: { Label("Deixar só na nuvem", systemImage: "icloud") }
                    .help("Apaga a cópia do Mac de arquivos que já estão na nuvem (\"+ cópia no Mac\"). O arquivo continua na nuvem e no Finder.")
                Button { m.trash(m.selectedFiles) } label: { Label("Mover para a Lixeira", systemImage: "trash") }.tint(.red).buttonStyle(.borderedProminent)
                Button("Copiar caminho") { m.copyPaths(m.selectedFiles.map { $0.path }) }
                Button("Selecionar tudo") { m.selection = Set(m.rows.map { $0.id }) }
                Button("Exportar lista (CSV)") { m.exportFiles() }
            }
        }
    }
}

// MARK: - Pastas

struct FoldersView: View {
    @EnvironmentObject var m: AppModel
    var sel: String? { m.folderSel.first }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("Mostrar:", selection: $m.depth) {
                    Text("Todas as subpastas").tag(0)
                    Text("Só o 1º nível").tag(1)
                    Text("Até o 2º nível").tag(2)
                    Text("Até o 3º nível").tag(3)
                }.frame(width: 260)
                Text("As 500 pastas que mais ocupam espaço. Duplo clique mostra no Finder.").foregroundStyle(.secondary)
                Spacer()
            }
            .padding(10)

            Table(m.folderRows, selection: $m.folderSel) {
                TableColumn("Pasta") { r in Text(r.path).lineLimit(1).truncationMode(.head) }.width(min: 300, ideal: 640)
                TableColumn("Tamanho") { r in Text(Fmt.size(r.size)).monospacedDigit().frame(maxWidth: .infinity, alignment: .trailing) }.width(min: 70, ideal: 100)
                TableColumn("Itens") { r in Text(Fmt.n(r.files)).monospacedDigit().frame(maxWidth: .infinity, alignment: .trailing) }.width(min: 60, ideal: 90)
                TableColumn("% da análise") { r in Text(Fmt.pct(r.pct)).monospacedDigit().frame(maxWidth: .infinity, alignment: .trailing) }.width(min: 70, ideal: 100)
            }
            .contextMenu(forSelectionType: String.self) { ids in
                if let p = ids.first {
                    Button("Mostrar no Finder") { m.reveal([p]) }
                    Button("Ver arquivos desta pasta") { m.showFiles(folder: p) }
                    Button("Analisar só esta pasta") { m.selectTarget(p); m.scan(p) }
                    Divider()
                    Button("Mover para…") { m.moveFolder(p) }
                    Button("Mover pasta para o iCloud Drive") { m.moveFolderToICloud(p) }
                    Button("Mover pasta para a Lixeira") { m.trashFolder(p) }
                    Button("Copiar caminho") { m.copyPaths([p]) }
                }
            } primaryAction: { ids in m.reveal(Array(ids)) }

            Text(m.folderInfo).font(.callout).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12).padding(.top, 6)

            ActionBar {
                Button("Mostrar no Finder") { if let p = sel { m.reveal([p]) } else { m.hint() } }
                Button("Ver arquivos desta pasta") { if let p = sel { m.showFiles(folder: p) } else { m.hint() } }
                Button("Analisar só esta pasta") { if let p = sel { m.selectTarget(p); m.scan(p) } else { m.hint() } }
                Button("Mover para…") { if let p = sel { m.moveFolder(p) } else { m.hint() } }
                Button { if let p = sel { m.moveFolderToICloud(p) } else { m.hint() } } label: { Label("Mover para o iCloud", systemImage: "icloud.and.arrow.up") }
                Button { if let p = sel { m.trashFolder(p) } else { m.hint() } } label: { Label("Mover pasta para a Lixeira", systemImage: "trash") }
                    .tint(.red).buttonStyle(.borderedProminent)
                Button("Copiar caminho") { if let p = sel { m.copyPaths([p]) } else { m.hint() } }
                Button("Exportar lista (CSV)") { m.exportFolders() }
            }
        }
    }
}

// MARK: - Duplicados

struct DupsView: View {
    @EnvironmentObject var m: AppModel

    func binding(_ path: String) -> Binding<Bool> {
        Binding(get: { m.dupChecked.contains(path) },
                set: { v in if v { m.dupChecked.insert(path) } else { m.dupChecked.remove(path) } })
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Picker("Procurar arquivos repetidos:", selection: $m.dupMin) {
                    ForEach(0..<AppModel.dupNames.count, id: \.self) { i in Text(AppModel.dupNames[i]).tag(i) }
                }.frame(width: 380)
                Button { m.findDuplicates() } label: { Label("Procurar duplicados", systemImage: "magnifyingglass") }.disabled(m.busy)
                Text("Compara o conteúdo real (SHA-256), não só o nome.").foregroundStyle(.secondary)
                Spacer()
            }
            .padding(10)

            if m.dupGroups.isEmpty {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: "doc.on.doc").font(.system(size: 40)).foregroundStyle(.secondary)
                    Text(m.dupSearched ? "Nenhum arquivo duplicado encontrado." : "Clique em \"Procurar duplicados\" para encontrar arquivos repetidos.")
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                List {
                    ForEach(m.dupGroups) { g in
                        Section {
                            ForEach(g.files, id: \.path) { f in
                                HStack {
                                    Toggle(isOn: binding(f.path)) {
                                        HStack(spacing: 6) {
                                            Image(systemName: f.cat.icone).foregroundStyle(f.cat.cor)
                                            Text(f.name).lineLimit(1)
                                        }
                                    }
                                    .toggleStyle(.checkbox)
                                    Spacer()
                                    Text(Fmt.data.string(from: f.modified)).foregroundStyle(.secondary)
                                    Text(f.folder).lineLimit(1).truncationMode(.head).foregroundStyle(.secondary).frame(width: 420, alignment: .leading)
                                    Button { m.reveal([f.path]) } label: { Image(systemName: "magnifyingglass") }.buttonStyle(.borderless).help("Mostrar no Finder")
                                }
                            }
                        } header: {
                            Text("Grupo \(g.id + 1)  —  \(g.files.count) cópias de \(Fmt.size(g.size))  ·  dá para liberar \(Fmt.size(g.waste))")
                        }
                    }
                }
            }

            Text("Espaço desperdiçado com cópias: \(Fmt.size(m.dupWaste)).   Marcados: \(Fmt.n(m.dupChecked.count)) (\(Fmt.size(m.dupCheckedSize))).   \"Marcar cópias\" mantém o arquivo com o caminho mais curto de cada grupo.")
                .font(.callout).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12).padding(.top, 6)

            ActionBar {
                Button { m.markCopies() } label: { Label("Marcar cópias (manter 1 de cada)", systemImage: "checkmark.circle") }
                Button("Desmarcar tudo") { m.dupChecked = [] }
                Button { m.trashCheckedDups() } label: { Label("Mover marcados para a Lixeira", systemImage: "trash") }
                    .tint(.red).buttonStyle(.borderedProminent)
            }
        }
    }
}

// MARK: - Lixo

struct JunkView: View {
    @EnvironmentObject var m: AppModel

    var body: some View {
        VStack(spacing: 0) {
            Text("Locais que costumam acumular lixo. Marque o que quer limpar — itens em uso são pulados automaticamente.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)

            List {
                ForEach($m.junk) { $j in
                    HStack(alignment: .top, spacing: 10) {
                        Toggle("", isOn: $j.marcado).toggleStyle(.checkbox).labelsHidden().disabled(!j.limpavel)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(j.nome).fontWeight(.medium)
                            Text(j.desc).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(j.size >= 0 ? Fmt.size(j.size) : "…").monospacedDigit().frame(width: 90, alignment: .trailing)
                        Text("\(Fmt.n(j.count)) itens").monospacedDigit().foregroundStyle(.secondary).frame(width: 100, alignment: .trailing)
                        Button { m.reveal([j.path]) } label: { Image(systemName: "folder") }.buttonStyle(.borderless).help("Abrir no Finder")
                    }
                    .padding(.vertical, 4)
                }
            }

            Text("Total que pode ser liberado: \(Fmt.size(m.junkTotal)). Atenção: aqui a limpeza é definitiva (não vai para a Lixeira) — são só arquivos temporários.")
                .font(.callout).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12).padding(.top, 6)

            ActionBar {
                Button { m.refreshJunk() } label: { Label("Recalcular", systemImage: "arrow.clockwise") }.disabled(m.busy)
                Button { m.cleanJunk() } label: { Label("Limpar marcados", systemImage: "sparkles") }
                    .tint(.red).buttonStyle(.borderedProminent).disabled(m.busy)
                Button("Armazenamento do macOS") { m.openStorageSettings() }
                Button("Acesso Total ao Disco") { m.openFullDiskSettings() }
            }
        }
        .onAppear { m.loadJunkIfNeeded() }
    }
}

// MARK: - Nuvem

struct CloudView: View {
    @EnvironmentObject var m: AppModel
    @State private var sel = Set<String>()

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Guarde na nuvem o que você não quer apagar").font(.title3.weight(.semibold))
                Text("Nas abas Arquivos ou Pastas, selecione e use \"Mandar para a nuvem\". Os itens aparecem aqui com o andamento do envio. Quando estiverem enviados, clique em \"Liberar espaço no Mac\": eles ficam só na nuvem, continuam visíveis no Finder e baixam de novo quando você abrir.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 16) {
                    Label(m.iCloudAvailable ? "iCloud Drive: ativo" : "iCloud Drive: desativado",
                          systemImage: m.iCloudAvailable ? "checkmark.icloud" : "xmark.icloud")
                        .foregroundStyle(m.iCloudAvailable ? Color.green : Color.orange)
                    Label(m.googleDriveRoot != nil ? "Google Drive: instalado" : "Google Drive: não instalado",
                          systemImage: m.googleDriveRoot != nil ? "checkmark.circle" : "minus.circle")
                        .foregroundStyle(m.googleDriveRoot != nil ? Color.green : Color.secondary)
                    Label("Google Fotos: envio pelo navegador (só fotos e vídeos)", systemImage: "photo.on.rectangle")
                        .foregroundStyle(.secondary)
                }
                .font(.callout)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)

            if m.cloudItems.isEmpty {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: "icloud.and.arrow.up").font(.system(size: 40)).foregroundStyle(.secondary)
                    Text("Nada enviado ainda pelo Limpa HD.").foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                Table(m.cloudItems, selection: $sel) {
                    TableColumn("Item") { c in
                        HStack(spacing: 6) {
                            Image(systemName: c.servico == "iCloud" ? "icloud" : "externaldrive.badge.icloud")
                            Text(c.name).lineLimit(1)
                        }
                    }.width(min: 180, ideal: 280)
                    TableColumn("Nuvem") { c in Text(c.servico) }.width(min: 70, ideal: 100)
                    TableColumn("Tamanho") { c in Text(Fmt.size(c.logical)).monospacedDigit() }.width(min: 70, ideal: 90)
                    TableColumn("Ocupa no Mac") { c in Text(Fmt.size(c.local)).monospacedDigit() }.width(min: 80, ideal: 100)
                    TableColumn("Situação") { c in
                        Text(c.situacao)
                            .foregroundStyle(c.error || c.missing ? Color.red : (c.uploaded == c.files && c.files > 0 ? Color.green : Color.orange))
                    }.width(min: 200, ideal: 330)
                }
                .contextMenu(forSelectionType: String.self) { ids in
                    Button("Mostrar no Finder") { m.reveal(Array(ids)) }
                    Button("Trazer de volta para o Mac") { m.cloudBringBack(ids) }
                    Button("Apagar (Lixeira)") { m.cloudTrash(ids); sel = [] }
                    Divider()
                    Button("Tirar da lista (não apaga nada)") { m.forgetCloud(ids); sel = [] }
                } primaryAction: { ids in m.reveal(Array(ids)) }
            }

            Text("Ainda ocupando espaço no Mac (já enviado, pronto para liberar): \(Fmt.size(m.cloudLocalUploaded)).  A lista atualiza sozinha a cada poucos segundos.")
                .font(.callout).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12).padding(.top, 6)

            ActionBar {
                Button { m.evictUploaded() } label: { Label("Liberar espaço no Mac", systemImage: "icloud.and.arrow.down.fill") }
                    .buttonStyle(.borderedProminent).disabled(m.busy)
                Toggle("Liberar sozinho quando terminar de enviar", isOn: $m.autoLiberar)
                    .toggleStyle(.checkbox)
                    .help("Quando um arquivo que você mandou termina de subir, o app apaga a cópia do Mac automaticamente (ele continua na nuvem).")
                Button { if sel.isEmpty { m.hint() } else { m.cloudBringBack(sel) } } label: { Label("Trazer de volta para o Mac", systemImage: "arrow.uturn.backward") }
                Button { if sel.isEmpty { m.hint() } else { m.cloudTrash(sel); sel = [] } } label: { Label("Apagar", systemImage: "trash") }
                    .tint(.red).buttonStyle(.borderedProminent)
                Button { m.refreshCloud() } label: { Label("Atualizar", systemImage: "arrow.clockwise") }
                Button("Abrir pasta no iCloud Drive") { m.openICloudFolder() }
                Button("Abrir Google Fotos") { if let u = URL(string: "https://photos.google.com/") { NSWorkspace.shared.open(u) } }
                Button("Ajustes do iCloud") { m.openICloudSettings() }
            }
        }
        .onAppear { m.refreshCloud() }
    }
}


// MARK: - Onde estão os arquivos (resumo)

struct LocationSummary: View {
    @EnvironmentObject var m: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Onde estão os seus arquivos").font(.title3.weight(.semibold))
            Text("Clique para ver a lista. Use isso para decidir: apagar, manter ou mandar para a nuvem.")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(Onde.allCases) { o in
                if m.ondeCount[o.rawValue] > 0 {
                    HStack(spacing: 12) {
                        Image(systemName: o.icone).foregroundStyle(o.cor).frame(width: 20)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(o.nome).fontWeight(.medium)
                            Text(o.dica).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 1) {
                            Text("Ocupa no Mac: \(Fmt.size(m.ondeLocal[o.rawValue]))").monospacedDigit()
                            Text("\(Fmt.n(m.ondeCount[o.rawValue])) itens · \(Fmt.size(m.ondeLogical[o.rawValue])) no total")
                                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                    .padding(.vertical, 6).padding(.horizontal, 8)
                    .background(RoundedRectangle(cornerRadius: 8).fill(o.cor.opacity(0.07)))
                    .contentShape(Rectangle())
                    .onTapGesture { if !m.scanning { m.showFiles(onde: o.rawValue) } }
                }
            }
        }
    }
}
