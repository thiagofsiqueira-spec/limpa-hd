import SwiftUI
import AppKit
import UniformTypeIdentifiers

enum Aba: Hashable { case resumo, arquivos, pastas, duplicados, lixo, nuvem }

@MainActor
final class AppModel: ObservableObject {
    // Alvo e estado geral
    @Published var targets: [Target] = []
    @Published var targetPath: String = "/"
    @Published var busy = false
    @Published var scanning = false
    @Published var status = "Pronto."
    @Published var aba: Aba = .resumo
    @Published var needsFullDisk = false

    // Resultado da análise
    var files: [FileEntry] = []
    var dirs: [String: DirStat] = [:]
    @Published var root: String?
    @Published var catSizes = [Int64](repeating: 0, count: Cat.allCases.count)
    @Published var catCounts = [Int](repeating: 0, count: Cat.allCases.count)
    @Published var caption = ""
    @Published var ondeLocal = [Int64](repeating: 0, count: Onde.allCases.count)
    @Published var ondeLogical = [Int64](repeating: 0, count: Onde.allCases.count)
    @Published var ondeCount = [Int](repeating: 0, count: Onde.allCases.count)
    @Published var diskTotal: Int64 = 0
    @Published var diskFree: Int64 = 0
    @Published var diskName = ""

    // Aba arquivos
    static let maxRows = 5000
    static let sizeValues: [Int64] = [0, 1 << 20, 10 << 20, 100 << 20, 500 << 20, 1 << 30, 5 << 30]
    static let sizeNames = ["Qualquer tamanho", "Maior que 1 MB", "Maior que 10 MB", "Maior que 100 MB", "Maior que 500 MB", "Maior que 1 GB", "Maior que 5 GB"]
    static let ageMonths = [0, 3, 6, 12, 24, 60]
    static let ageNames = ["Qualquer data", "Sem mexer há 3 meses", "Sem mexer há 6 meses", "Sem mexer há 1 ano", "Sem mexer há 2 anos", "Sem mexer há 5 anos"]
    private var holdFilter = false
    @Published var fCat = -1 { didSet { if !holdFilter { applyFilter() } } }
    @Published var fSize = 0 { didSet { if !holdFilter { applyFilter() } } }
    @Published var fAge = 0 { didSet { if !holdFilter { applyFilter() } } }
    @Published var fOnde = -1 { didSet { if !holdFilter { applyFilter() } } }
    @Published var fSearch = ""
    @Published var fFolder: String? { didSet { if !holdFilter { applyFilter() } } }
    @Published var sortOrder: [KeyPathComparator<FileEntry>] = [KeyPathComparator(\FileEntry.size, order: .reverse)] {
        didSet { if !holdFilter { applyFilter() } }
    }
    @Published var rows: [FileEntry] = []
    @Published var rowsCount = 0
    @Published var rowsSize: Int64 = 0
    @Published var selection = Set<Int>()

    // Aba pastas
    @Published var depth = 0 { didSet { buildFolders() } }
    @Published var folderRows: [FolderRow] = []
    @Published var folderSel = Set<String>()
    @Published var folderInfo = ""

    // Aba duplicados
    static let dupMins: [Int64] = [100 << 10, 1 << 20, 10 << 20, 100 << 20]
    static let dupNames = ["Maiores que 100 KB", "Maiores que 1 MB", "Maiores que 10 MB", "Maiores que 100 MB"]
    @Published var dupMin = 1
    @Published var dupGroups: [DupGroup] = []
    @Published var dupChecked = Set<String>()
    @Published var dupSearched = false

    // Aba lixo
    @Published var junk: [JunkLoc] = []
    private var junkLoaded = false

    private var progress: ScanProgress?
    private var timer: Timer?
    private var liveText: (() -> String)?

    // MARK: Início

    func start() {
        loadTargets()
        checkFullDisk()
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        scan(targetPath)
    }

    func loadTargets() {
        var t = [Target]()
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]
        for v in fm.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? [] {
            guard let r = try? v.resourceValues(forKeys: Set(keys)) else { continue }
            let path = v.path
            if path.hasPrefix("/System/Volumes") { continue }
            let nome = r.volumeName ?? path
            let livre = Int64(r.volumeAvailableCapacityForImportantUsage ?? 0)
            let total = Int64(r.volumeTotalCapacity ?? 0)
            t.append(Target(nome: "\(path == "/" ? "Disco" : "Volume") \(nome) — \(Fmt.size(livre)) livres de \(Fmt.size(total))", path: path))
        }
        let home = Safety.home
        t.append(Target(nome: "Minha pasta de usuário", path: home))
        for (n, p) in [("Downloads", "Downloads"), ("Documentos", "Documents"), ("Mesa", "Desktop"), ("Imagens", "Pictures"), ("Filmes", "Movies"), ("Música", "Music")] {
            t.append(Target(nome: n, path: home + "/" + p))
        }
        t.append(Target(nome: "Aplicativos", path: "/Applications"))
        if let cur = targets.first(where: { $0.path == targetPath }), !t.contains(cur) { t.append(Target(nome: "Pasta: " + cur.path, path: cur.path)) }
        targets = t
    }

    func checkFullDisk() {
        // Só dá para ler esta pasta com "Acesso Total ao Disco"
        needsFullDisk = (try? FileManager.default.contentsOfDirectory(atPath: "/Library/Application Support/com.apple.TCC")) == nil
    }

    func openFullDiskSettings() {
        if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") { NSWorkspace.shared.open(u) }
    }

    func openStorageSettings() {
        if let u = URL(string: "x-apple.systempreferences:com.apple.settings.Storage") { NSWorkspace.shared.open(u) }
    }

    func pickFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.allowsMultipleSelection = false
        p.message = "Escolha a pasta que você quer analisar"
        p.prompt = "Escolher"
        if p.runModal() == .OK, let u = p.url { selectTarget(u.path) }
    }

    func selectTarget(_ path: String) {
        if !targets.contains(where: { $0.path == path }) { targets.append(Target(nome: "Pasta: " + path, path: path)) }
        targetPath = path
    }

    private func tick() {
        // aba iCloud aberta: atualiza o andamento do envio a cada ~5 s
        cloudTicks += 1
        if (aba == .nuvem || (autoLiberar && !cloudPaths.isEmpty)) && cloudTicks % 20 == 0 && !cloudRefreshing { refreshCloud() }
        guard let p = progress else { return }
        let s = p.snapshot()
        if scanning {
            catSizes = s.catSizes
            catCounts = s.catCounts
            caption = "Analisando... já encontrei \(Fmt.size(s.bytes)) em \(Fmt.n(s.files)) arquivos (resultado parcial — aguarde terminar)"
            status = "Analisando...  \(Fmt.n(s.files)) arquivos  ·  \(Fmt.size(s.bytes))  ·  \(s.current)"
        } else if let lt = liveText {
            status = lt()
        }
    }

    func cancel() { progress?.cancel() }

    // MARK: Análise

    func scan(_ path: String) {
        guard !busy else { return }
        guard FileManager.default.fileExists(atPath: path) else { alert("Pasta não encontrada", path); return }
        let p = ScanProgress()
        progress = p
        busy = true
        scanning = true
        aba = .resumo
        updateDisk(path)
        let started = Date()
        Task.detached(priority: .userInitiated) {
            let r = Scanner.run(rootPath: path, progress: p)
            await MainActor.run { self.finishScan(r, cancelled: p.isCancelled, started: started) }
        }
    }

    private func finishScan(_ r: ScanResult, cancelled: Bool, started: Date) {
        scanning = false
        busy = false
        progress = nil
        if cancelled {
            status = "Análise cancelada. Clique em Analisar para começar de novo."
            if root == nil { catSizes = Array(repeating: 0, count: Cat.allCases.count); catCounts = Array(repeating: 0, count: Cat.allCases.count); caption = "" }
            else { recountCats() }
            return
        }
        files = r.files
        dirs = r.dirs
        root = r.root
        dupGroups = []
        dupChecked = []
        dupSearched = false
        holdFilter = true
        fFolder = nil
        holdFilter = false
        recountCats()
        applyFilter()
        buildFolders()
        let secs = Int(Date().timeIntervalSince(started))
        let tempo = secs >= 60 ? "\(secs / 60)min \(secs % 60)s" : "\(max(secs, 1))s"
        status = "Análise de \(r.root) concluída em \(tempo): \(Fmt.n(files.count)) itens, \(Fmt.size(catSizes.reduce(0, +)))." +
            (r.errors > 0 ? "  (\(Fmt.n(r.errors)) pastas sem permissão foram puladas)" : "")
        checkFullDisk()
    }

    func updateDisk(_ path: String) {
        let keys: Set<URLResourceKey> = [.volumeNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]
        if let r = try? URL(fileURLWithPath: path).resourceValues(forKeys: keys) {
            diskTotal = Int64(r.volumeTotalCapacity ?? 0)
            diskFree = Int64(r.volumeAvailableCapacityForImportantUsage ?? 0)
            diskName = r.volumeName ?? ""
        }
    }

    private func recountCats() {
        var s = [Int64](repeating: 0, count: Cat.allCases.count)
        var c = [Int](repeating: 0, count: Cat.allCases.count)
        var ol = [Int64](repeating: 0, count: Onde.allCases.count)
        var og = [Int64](repeating: 0, count: Onde.allCases.count)
        var oc = [Int](repeating: 0, count: Onde.allCases.count)
        for f in files {
            s[f.cat.rawValue] += f.size; c[f.cat.rawValue] += 1
            ol[f.onde.rawValue] += f.size; og[f.onde.rawValue] += f.logical; oc[f.onde.rawValue] += 1
        }
        catSizes = s
        catCounts = c
        ondeLocal = ol
        ondeLogical = og
        ondeCount = oc
        if let r = root { caption = "Em \(r): \(Fmt.size(s.reduce(0, +))) em \(Fmt.n(files.count)) itens" }
    }

    // MARK: Filtros da aba Arquivos

    func showFiles(cat: Int = -1, size: Int = 0, age: Int = 0, folder: String? = nil, onde: Int = -1) {
        guard root != nil else { alert("Faça uma análise primeiro", "Escolha um disco ou pasta e clique em Analisar."); return }
        holdFilter = true
        fCat = cat; fSize = size; fAge = age; fFolder = folder; fSearch = ""; fOnde = onde
        sortOrder = [KeyPathComparator(\FileEntry.size, order: .reverse)]
        holdFilter = false
        applyFilter()
        aba = .arquivos
    }

    func applyFilter() {
        let min = AppModel.sizeValues[max(0, fSize)]
        let months = AppModel.ageMonths[max(0, fAge)]
        let before = months > 0 ? Calendar.current.date(byAdding: .month, value: -months, to: Date())! : Date.distantFuture
        let q = fSearch.trimmingCharacters(in: .whitespaces)
        let pre = fFolder.map { $0.hasSuffix("/") ? $0 : $0 + "/" }
        let cat = fCat
        let onde = fOnde
        let bySizeDesc = sortOrder.first.map { ($0.keyPath as AnyKeyPath) == (\FileEntry.size as AnyKeyPath) && $0.order == .reverse } ?? true

        var out = [FileEntry]()
        var count = 0
        var total: Int64 = 0
        for f in files {
            if cat >= 0 && f.cat.rawValue != cat { continue }
            if onde >= 0 && f.onde.rawValue != onde { continue }
            if f.size < min { continue }
            if f.modified > before { continue }
            if let pre = pre, !f.path.hasPrefix(pre) { continue }
            if !q.isEmpty && f.name.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) == nil { continue }
            count += 1
            total += f.size
            // a lista já vem do maior para o menor: nesse caso basta guardar os primeiros
            if !bySizeDesc || out.count < AppModel.maxRows { out.append(f) }
        }
        if !bySizeDesc {
            out.sort(using: sortOrder)
            if out.count > AppModel.maxRows { out = Array(out.prefix(AppModel.maxRows)) }
        }
        rows = out
        rowsCount = count
        rowsSize = total
        selection = []
    }

    var selectedFiles: [FileEntry] { rows.filter { selection.contains($0.id) } }

    func entries(for ids: Set<Int>) -> [FileEntry] { rows.filter { ids.contains($0.id) } }

    // MARK: Pastas

    func buildFolders() {
        guard let r = root else { folderRows = []; return }
        let rootSlash = r == "/" ? "/" : r + "/"
        let total = Double(max(1, catSizes.reduce(0, +)))
        let ordered = dirs.filter { k, v in
            guard v.size > 0, k.hasPrefix(rootSlash), k.count > rootSlash.count else { return false }
            if depth == 0 { return true }
            let rel = k.dropFirst(rootSlash.count)
            return rel.filter { $0 == "/" }.count + 1 <= depth
        }.sorted { $0.value.size > $1.value.size }

        var shown = [String: Int64]()
        var out = [FolderRow]()
        var hidden = 0
        for (k, v) in ordered {
            if out.count >= 500 { break }
            // não repete a mesma pasta grande em vários níveis (Jogo › game › Data › ...)
            let parent = (k as NSString).deletingLastPathComponent
            if let ps = shown[parent], Double(v.size) >= Double(ps) * 0.9 {
                shown[k] = v.size
                hidden += 1
                continue
            }
            shown[k] = v.size
            out.append(FolderRow(path: k, size: v.size, files: v.files, pct: 100 * Double(v.size) / total))
        }
        folderRows = out
        folderInfo = "\(Fmt.n(dirs.count)) pastas analisadas. O tamanho de cada pasta já inclui tudo o que tem dentro dela." +
            (hidden > 0 ? " Subpastas que repetiam a pasta de cima foram escondidas." : "")
    }

    // MARK: Ações

    func open(_ paths: [String]) {
        guard !paths.isEmpty else { return hint() }
        if paths.count > 5 && !confirm("Abrir \(paths.count) itens de uma vez?", "", button: "Abrir") { return }
        for p in paths { NSWorkspace.shared.open(URL(fileURLWithPath: p)) }
    }

    func reveal(_ paths: [String]) {
        guard !paths.isEmpty else { return hint() }
        NSWorkspace.shared.activateFileViewerSelecting(paths.prefix(20).map { URL(fileURLWithPath: $0) })
    }

    func copyPaths(_ paths: [String]) {
        guard !paths.isEmpty else { return hint() }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(paths.joined(separator: "\n"), forType: .string)
        status = "Caminho copiado."
    }

    func trash(_ list: [FileEntry]) {
        guard !list.isEmpty else { return hint() }
        let blocked = list.filter { Safety.isBlocked($0.path) }
        let ok = list.filter { !Safety.isBlocked($0.path) }
        if !blocked.isEmpty {
            alert("Itens do sistema ignorados", "\(blocked.count) item(ns) são do sistema e não podem ser apagados (ex.: \(blocked[0].name)).")
        }
        guard !ok.isEmpty else { return }
        let total = ok.reduce(Int64(0)) { $0 + $1.size }
        var txt = ok.prefix(8).map { "•  \($0.name)  (\(Fmt.size($0.size)))" }.joined(separator: "\n")
        if ok.count > 8 { txt += "\n•  ... e mais \(Fmt.n(ok.count - 8))" }
        txt += "\n\nVocê pode recuperar pela Lixeira se mudar de ideia. O espaço só é liberado quando você esvaziar a Lixeira."
        if ok.contains(where: { $0.onde == .nuvemComCopia || $0.onde == .soNuvem }) {
            txt += "\n\n☁️ Alguns itens estão na NUVEM: eles serão apagados também da nuvem (o iCloud guarda em \"Apagados Recentemente\" por 30 dias)."
        }
        if ok.contains(where: { Safety.isSensitive($0.path) }) {
            txt += "\n\n⚠️ ATENÇÃO: alguns itens estão em pastas de apps (Library / Aplicativos). Apagar pode estragar apps instalados. Para remover um app, mande o app inteiro para a Lixeira."
        }
        guard confirm("Mover \(Fmt.n(ok.count)) item(ns) (\(Fmt.size(total))) para a Lixeira?", txt, button: "Mover para a Lixeira") else { return }
        runWork("Movendo para a Lixeira...") {
            var done = Set<String>()
            var fail = 0
            for f in ok {
                do { try FileManager.default.trashItem(at: URL(fileURLWithPath: f.path), resultingItemURL: nil); done.insert(f.path) }
                catch { fail += 1 }
            }
            return (done, fail)
        } completion: { done, fail in
            let freed = ok.filter { done.contains($0.path) }.reduce(Int64(0)) { $0 + $1.size }
            self.removeEntries(done)
            self.status = "\(Fmt.n(done.count)) item(ns) movidos para a Lixeira (\(Fmt.size(freed)))." +
                (fail > 0 ? " \(fail) não puderam ser movidos (em uso ou sem permissão)." : "")
        }
    }

    func trashFolder(_ path: String) {
        if Safety.isBlocked(path) {
            alert("Pasta protegida", "Por segurança, esta pasta não pode ser apagada:\n\(path)\n\nEla é do sistema ou é uma pasta principal (Usuários, Library, Documentos...). Você pode apagar o que tem dentro dela.")
            return
        }
        let st = dirs[path]
        var txt = "\(path)\n\(st.map { Fmt.size($0.size) } ?? "?") em \(st.map { Fmt.n($0.files) } ?? "?") itens\n\nVocê pode recuperar pela Lixeira se mudar de ideia."
        if Safety.isSensitive(path) { txt += "\n\n⚠️ ATENÇÃO: esta pasta é de apps/configurações. Apagar pode estragar apps instalados." }
        guard confirm("Mover a pasta inteira para a Lixeira?", txt, button: "Mover para a Lixeira") else { return }
        runWork("Movendo pasta para a Lixeira...") {
            do { try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil); return (Set([path]), 0) }
            catch { return (Set<String>(), 1) }
        } completion: { done, _ in
            if done.isEmpty { self.status = "Não foi possível mover a pasta (algum arquivo em uso ou sem permissão)." }
            else { self.removeDirectory(path); self.status = "Pasta movida para a Lixeira: \(path)" }
        }
    }

    private func askDestination(_ what: String) -> String? {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.canCreateDirectories = true
        p.message = "Para onde mover \(what)? (ex.: um HD externo)"
        p.prompt = "Mover para cá"
        return p.runModal() == .OK ? p.url?.path : nil
    }

    nonisolated private static func uniqueDest(_ folder: String, _ name: String) -> String {
        let fm = FileManager.default
        var dest = (folder as NSString).appendingPathComponent(name)
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var i = 2
        while fm.fileExists(atPath: dest) {
            dest = (folder as NSString).appendingPathComponent(ext.isEmpty ? "\(base) (\(i))" : "\(base) (\(i)).\(ext)")
            i += 1
        }
        return dest
    }

    func move(_ list: [FileEntry]) {
        let ok = list.filter { !Safety.isBlocked($0.path) }
        guard !ok.isEmpty else { return list.isEmpty ? hint() : alert("Itens protegidos", "Esses itens são do sistema e não podem ser movidos.") }
        guard let dest = askDestination("\(ok.count) item(ns)") else { return }
        runWork("Movendo...") {
            var done = Set<String>()
            var fail = 0
            for f in ok {
                do { try FileManager.default.moveItem(atPath: f.path, toPath: AppModel.uniqueDest(dest, f.name)); done.insert(f.path) }
                catch { fail += 1 }
            }
            return (done, fail)
        } completion: { done, fail in
            self.removeEntries(done)
            self.status = "\(done.count) item(ns) movidos para \(dest)." + (fail > 0 ? " \(fail) falharam." : "")
        }
    }

    func moveFolder(_ path: String) {
        guard !Safety.isBlocked(path) else { return alert("Pasta protegida", "Por segurança, esta pasta não pode ser movida.") }
        guard let dest = askDestination("a pasta \"\((path as NSString).lastPathComponent)\"") else { return }
        if dest == path || dest.hasPrefix(path + "/") { return alert("Não dá", "Não é possível mover uma pasta para dentro dela mesma.") }
        runWork("Movendo pasta... (pode demorar se for para outro disco)") {
            do { try FileManager.default.moveItem(atPath: path, toPath: AppModel.uniqueDest(dest, (path as NSString).lastPathComponent)); return (Set([path]), 0) }
            catch { return (Set<String>(), 1) }
        } completion: { done, _ in
            if done.isEmpty { self.alert("Erro ao mover", "Não foi possível mover a pasta.") }
            else { self.removeDirectory(path); self.status = "Pasta movida para \(dest)" }
        }
    }

    /// Executa um trabalho pesado fora da interface e depois atualiza a tela.
    private func runWork(_ msg: String, _ work: @escaping () -> (Set<String>, Int), completion: @escaping (Set<String>, Int) -> Void) {
        busy = true
        status = msg
        Task.detached(priority: .userInitiated) {
            let (done, fail) = work()
            await MainActor.run {
                self.busy = false
                completion(done, fail)
            }
        }
    }

    // MARK: Atualizar dados sem analisar de novo

    private func subtract(from dir: String, size: Int64, count: Int) {
        var d = dir
        while let st = dirs[d] {
            st.size -= size
            st.files -= count
            if d == root { break }
            let p = (d as NSString).deletingLastPathComponent
            if p == d { break }
            d = p
        }
    }

    func removeEntries(_ paths: Set<String>) {
        guard !paths.isEmpty else { return }
        for f in files where paths.contains(f.path) { subtract(from: f.folder, size: f.size, count: 1) }
        files.removeAll { paths.contains($0.path) }
        afterRemoval(paths)
    }

    func removeDirectory(_ path: String) {
        if let st = dirs[path] { subtract(from: (path as NSString).deletingLastPathComponent, size: st.size, count: st.files) }
        let pre = path + "/"
        for k in dirs.keys where k == path || k.hasPrefix(pre) { dirs.removeValue(forKey: k) }
        let gone = Set(files.filter { $0.path.hasPrefix(pre) }.map { $0.path })
        files.removeAll { $0.path.hasPrefix(pre) }
        if let ff = fFolder, ff == path || ff.hasPrefix(pre) { holdFilter = true; fFolder = nil; holdFilter = false }
        afterRemoval(gone)
    }

    private func afterRemoval(_ gone: Set<String>) {
        for i in files.indices { files[i].id = i }
        dupGroups = dupGroups.compactMap { g in
            let left = g.files.filter { !gone.contains($0.path) }
            return left.count > 1 ? DupGroup(id: g.id, files: left) : nil
        }
        dupChecked.subtract(gone)
        recountCats()
        applyFilter()
        buildFolders()
        updateDisk(root ?? "/")
    }

    // MARK: Exportar

    func exportCSV(_ header: String, _ lines: [String], name: String) {
        let p = NSSavePanel()
        p.allowedContentTypes = [.commaSeparatedText]
        p.nameFieldStringValue = name + ".csv"
        guard p.runModal() == .OK, let url = p.url else { return }
        let text = "\u{FEFF}" + header + "\n" + lines.joined(separator: "\n")
        do { try text.write(to: url, atomically: true, encoding: .utf8); status = "Lista exportada para \(url.path) (abre no Excel/Numbers)." }
        catch { alert("Erro ao exportar", error.localizedDescription) }
    }

    static func csv(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }

    func exportFiles() {
        guard !rows.isEmpty else { return hint() }
        exportCSV("Nome;Tamanho (bytes);Tamanho;Tipo;Modificado em;Caminho",
                  rows.map { [AppModel.csv($0.name), String($0.size), AppModel.csv(Fmt.size($0.size)), AppModel.csv($0.catName),
                              Fmt.data.string(from: $0.modified), AppModel.csv($0.path)].joined(separator: ";") }, name: "arquivos")
    }

    func exportFolders() {
        guard !folderRows.isEmpty else { return hint() }
        exportCSV("Pasta;Tamanho (bytes);Tamanho;Itens",
                  folderRows.map { [AppModel.csv($0.path), String($0.size), AppModel.csv(Fmt.size($0.size)), String($0.files)].joined(separator: ";") }, name: "pastas")
    }

    // MARK: Duplicados

    func findDuplicates() {
        guard !busy else { return }
        guard root != nil else { return alert("Faça uma análise primeiro", "Clique em Analisar lá em cima.") }
        let p = ScanProgress()
        progress = p
        busy = true
        let snapshot = files
        let min = AppModel.dupMins[dupMin]
        liveText = {
            let s = p.snapshot()
            return "Procurando duplicados — \(s.stage): \(Fmt.size(s.hashed)) de \(Fmt.size(s.toHash))"
        }
        Task.detached(priority: .userInitiated) {
            let groups = Scanner.findDuplicates(snapshot, minSize: min, progress: p)
            let cancelled = p.isCancelled
            await MainActor.run {
                self.busy = false
                self.progress = nil
                self.liveText = nil
                if cancelled { self.status = "Busca de duplicados cancelada."; return }
                self.dupGroups = groups.prefix(1500).enumerated().map { DupGroup(id: $0.offset, files: $0.element) }
                self.dupChecked = []
                self.dupSearched = true
                self.status = groups.isEmpty ? "Nenhum arquivo duplicado encontrado." :
                    "\(Fmt.n(groups.count)) grupos de arquivos duplicados encontrados" + (groups.count > 1500 ? " (mostrando os 1.500 que mais ocupam)." : ".")
            }
        }
    }

    var dupWaste: Int64 { dupGroups.reduce(0) { $0 + $1.waste } }
    var dupCheckedSize: Int64 { dupGroups.flatMap { $0.files }.filter { dupChecked.contains($0.path) }.reduce(0) { $0 + $1.size } }

    func markCopies() {
        var s = Set<String>()
        for g in dupGroups { for f in g.files.dropFirst() { s.insert(f.path) } }
        dupChecked = s
    }

    func trashCheckedDups() {
        var list = [FileEntry]()
        var skipped = 0
        for g in dupGroups {
            let chk = g.files.filter { dupChecked.contains($0.path) }
            if chk.isEmpty { continue }
            if chk.count == g.files.count { skipped += 1; continue } // nunca apagar todas as cópias
            list.append(contentsOf: chk)
        }
        if skipped > 0 {
            alert("Grupos ignorados", "Em \(skipped) grupo(s) você marcou TODAS as cópias. Eles foram ignorados para você não perder o arquivo — deixe pelo menos 1 desmarcado.")
        }
        if list.isEmpty { if skipped == 0 { alert("Nada marcado", "Marque as cópias que quer apagar (ou use \"Marcar cópias\").") }; return }
        trash(list)
    }

    // MARK: Lixo e temporários

    func junkLocations() -> [JunkLoc] {
        let h = Safety.home
        let all = [
            JunkLoc(nome: "Lixeira", path: h + "/.Trash", desc: "Arquivos que você já apagou. Só liberam espaço quando a Lixeira é esvaziada.", limpavel: true),
            JunkLoc(nome: "Caches de apps", path: h + "/Library/Caches", desc: "Cópias temporárias de apps e navegadores (Chrome, Safari, Spotify...). Os apps recriam o que precisarem.", limpavel: true),
            JunkLoc(nome: "Logs", path: h + "/Library/Logs", desc: "Registros antigos de apps. Seguro limpar.", limpavel: true),
            JunkLoc(nome: "Xcode — DerivedData", path: h + "/Library/Developer/Xcode/DerivedData", desc: "Compilações temporárias do Xcode. Seguro limpar.", limpavel: true),
            JunkLoc(nome: "Xcode — Archives", path: h + "/Library/Developer/Xcode/Archives", desc: "Versões antigas de apps compiladas. Limpe só se não precisar delas.", limpavel: true),
            JunkLoc(nome: "Xcode — iOS DeviceSupport", path: h + "/Library/Developer/Xcode/iOS DeviceSupport", desc: "Arquivos de suporte de iPhones conectados ao Xcode. O Xcode baixa de novo se precisar.", limpavel: true),
            JunkLoc(nome: "Simuladores — caches", path: h + "/Library/Developer/CoreSimulator/Caches", desc: "Caches dos simuladores do iOS. Seguro limpar.", limpavel: true),
            JunkLoc(nome: "Cache do npm", path: h + "/.npm/_cacache", desc: "Pacotes baixados pelo npm. Ele baixa de novo se precisar.", limpavel: true),
            JunkLoc(nome: "Anexos do Mail baixados", path: h + "/Library/Containers/com.apple.mail/Data/Library/Mail Downloads", desc: "Anexos que você abriu no Mail. Continuam no e-mail original.", limpavel: true),
            JunkLoc(nome: "Backups de iPhone/iPad", path: h + "/Library/Application Support/MobileSync/Backup", desc: "NÃO é limpo automaticamente. Abra a pasta e veja; prefira apagar pelo Finder ao conectar o aparelho.", limpavel: false)
        ]
        return all.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    func loadJunkIfNeeded() { if !junkLoaded { junkLoaded = true; refreshJunk() } }

    func refreshJunk() {
        guard !busy else { return }
        let locs = junkLocations()
        busy = true
        status = "Calculando o tamanho dos locais de lixo..."
        Task.detached(priority: .userInitiated) {
            var out = [JunkLoc]()
            for var j in locs {
                let (s, c) = Scanner.measure(j.path)
                j.size = s; j.count = c; j.marcado = j.limpavel && s > 0
                out.append(j)
            }
            let result = out
            await MainActor.run {
                self.busy = false
                self.junk = result
                self.status = "Locais de lixo calculados."
            }
        }
    }

    var junkTotal: Int64 { junk.filter { $0.limpavel && $0.size > 0 }.reduce(0) { $0 + $1.size } }

    func cleanJunk() {
        let locs = junk.filter { $0.marcado && $0.limpavel }
        guard !locs.isEmpty else { return alert("Nada marcado", "Marque pelo menos um local na lista.") }
        var txt = locs.map { "•  \($0.nome)  (\($0.size >= 0 ? Fmt.size($0.size) : "?"))" }.joined(separator: "\n")
        txt += "\n\nEsses arquivos são apagados DEFINITIVAMENTE (não vão para a Lixeira). Itens em uso são pulados. Feche os navegadores antes para limpar o cache por completo."
        guard confirm("Limpar definitivamente estes locais?", txt, button: "Limpar") else { return }
        busy = true
        status = "Limpando..."
        Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            var freed: Int64 = 0
            var skipped = 0
            for j in locs {
                let items = (try? fm.contentsOfDirectory(atPath: j.path)) ?? []
                for name in items {
                    let p = (j.path as NSString).appendingPathComponent(name)
                    let (s, _) = Scanner.measure(p)
                    var isDir: ObjCBool = false
                    _ = fm.fileExists(atPath: p, isDirectory: &isDir)
                    let single: Int64 = isDir.boolValue ? s : Int64((try? URL(fileURLWithPath: p).resourceValues(forKeys: [.totalFileAllocatedSizeKey]))?.totalFileAllocatedSize ?? 0)
                    do { try fm.removeItem(atPath: p); freed += single } catch { skipped += 1 }
                }
            }
            let f = freed, sk = skipped
            await MainActor.run {
                self.busy = false
                self.alert("Limpeza concluída!", "Espaço liberado: \(Fmt.size(f))" + (sk > 0 ? "\n\(Fmt.n(sk)) item(ns) estavam em uso ou protegidos e foram pulados." : ""))
                self.updateDisk(self.root ?? "/")
                self.loadTargets()
                self.refreshJunk()
            }
        }
    }

    // MARK: iCloud Drive

    nonisolated static let iCloudRoot = Safety.home + "/Library/Mobile Documents/com~apple~CloudDocs"
    nonisolated static let iCloudFolder = iCloudRoot + "/Limpa HD"
    private static let cloudKey = "itensNoICloud"

    @Published var cloudItems: [CloudItem] = []
    private var cloudTicks = 0
    private var cloudRefreshing = false

    var iCloudAvailable: Bool { FileManager.default.fileExists(atPath: AppModel.iCloudRoot) }

    private var cloudPaths: [String] {
        get { UserDefaults.standard.stringArray(forKey: AppModel.cloudKey) ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: AppModel.cloudKey) }
    }

    private func checkICloud() -> Bool {
        if iCloudAvailable { return true }
        alert("iCloud Drive não encontrado",
              "Ative o iCloud Drive em Ajustes do Sistema › [seu nome] › iCloud › iCloud Drive (\"Sincronizar este Mac\") e tente de novo.")
        return false
    }

    private func cloudExplanation(_ what: String, _ size: Int64) -> String {
        "\(what) (\(Fmt.size(size))) vão para a pasta \"Limpa HD\" no seu iCloud Drive.\n\n" +
        "• Mover é instantâneo e não gasta espaço extra.\n" +
        "• O envio para a nuvem acontece aos poucos (vídeos grandes podem levar horas). Acompanhe na aba iCloud.\n" +
        "• Depois de enviado, use \"Liberar espaço no Mac\": o arquivo fica só na nuvem e continua aparecendo no Finder — é só abrir que ele baixa de novo.\n\n" +
        "Confira se o seu plano do iCloud tem espaço livre suficiente."
    }

    func moveToICloud(_ list: [FileEntry]) {
        guard !list.isEmpty else { return hint() }
        guard checkICloud() else { return }
        let ok = list.filter { !Safety.isBlocked($0.path) && ($0.onde == .mac || $0.onde == .externo) }
        guard !ok.isEmpty else { return alert("Nada para mover", "Esses itens são do sistema ou já estão no iCloud Drive.") }
        let total = ok.reduce(Int64(0)) { $0 + $1.size }
        guard confirm("Mover \(Fmt.n(ok.count)) item(ns) para o iCloud Drive?", cloudExplanation("Os itens", total), button: "Mover para o iCloud") else { return }
        runWork("Movendo para o iCloud Drive...") {
            var done = Set<String>()
            var fail = 0
            var dests = [String]()
            var origins = [String: String]()
            let fm = FileManager.default
            for f in ok {
                let folder = AppModel.iCloudFolder + "/" + f.cat.nome
                do {
                    try fm.createDirectory(atPath: folder, withIntermediateDirectories: true)
                    let dest = AppModel.uniqueDest(folder, f.name)
                    try fm.moveItem(atPath: f.path, toPath: dest)
                    done.insert(f.path)
                    dests.append(dest)
                    origins[dest] = f.path
                } catch { fail += 1 }
            }
            let saved = dests, orig = origins
            Task { @MainActor in self.addCloudPaths(saved, origins: orig) }
            return (done, fail)
        } completion: { done, fail in
            self.removeEntries(done)
            self.status = "\(done.count) item(ns) movidos para o iCloud Drive. O envio continua em segundo plano." + (fail > 0 ? " \(fail) falharam." : "")
            self.aba = .nuvem
        }
    }

    func moveFolderToICloud(_ path: String) {
        guard !Safety.isBlocked(path) else { return alert("Pasta protegida", "Por segurança, esta pasta não pode ser movida. Você pode mover o que tem dentro dela.") }
        guard checkICloud() else { return }
        if path.hasPrefix(AppModel.iCloudRoot) { return alert("Já está no iCloud", "Esta pasta já está no iCloud Drive.") }
        let size = dirs[path]?.size ?? 0
        guard confirm("Mover a pasta \"\((path as NSString).lastPathComponent)\" para o iCloud Drive?", cloudExplanation("A pasta e tudo dentro dela", size), button: "Mover para o iCloud") else { return }
        runWork("Movendo pasta para o iCloud Drive...") {
            let fm = FileManager.default
            do {
                try fm.createDirectory(atPath: AppModel.iCloudFolder, withIntermediateDirectories: true)
                let dest = AppModel.uniqueDest(AppModel.iCloudFolder, (path as NSString).lastPathComponent)
                try fm.moveItem(atPath: path, toPath: dest)
                Task { @MainActor in self.addCloudPaths([dest], origins: [dest: path]) }
                return (Set([path]), 0)
            } catch { return (Set<String>(), 1) }
        } completion: { done, _ in
            if done.isEmpty { self.alert("Erro ao mover", "Não foi possível mover a pasta (algum arquivo em uso ou sem permissão).") }
            else { self.removeDirectory(path); self.status = "Pasta movida para o iCloud Drive. O envio continua em segundo plano."; self.aba = .nuvem }
        }
    }

    private static let originKey = "origemNuvem"
    private var cloudOrigins: [String: String] {
        get { (UserDefaults.standard.dictionary(forKey: AppModel.originKey) as? [String: String]) ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: AppModel.originKey) }
    }

    private func addCloudPaths(_ paths: [String], origins: [String: String] = [:]) {
        var o = cloudOrigins
        for (k, v) in origins { o[k] = v }
        cloudOrigins = o
        var p = cloudPaths
        for x in paths where !p.contains(x) { p.append(x) }
        cloudPaths = p
        refreshCloud()
    }

    func forgetCloud(_ ids: Set<String>) {
        cloudPaths = cloudPaths.filter { !ids.contains($0) }
        cloudItems.removeAll { ids.contains($0.path) }
    }

    /// Lê o estado de envio de cada item (arquivo ou pasta) no iCloud.
    nonisolated static func cloudStatus(_ path: String) -> CloudItem {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .ubiquitousItemIsUploadedKey, .ubiquitousItemIsUploadingKey,
                                         .ubiquitousItemDownloadingStatusKey, .ubiquitousItemUploadingErrorKey,
                                         .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey]
        var item = CloudItem(path: path)
        guard fm.fileExists(atPath: path) else { item.missing = true; return item }
        func account(_ u: URL) {
            guard let v = try? u.resourceValues(forKeys: keys), v.isDirectory != true else { return }
            item.files += 1
            item.logical += Int64(v.fileSize ?? 0)
            let local = Int64(v.totalFileAllocatedSize ?? v.fileAllocatedSize ?? 0)
            let onlyCloud = v.ubiquitousItemDownloadingStatus == URLUbiquitousItemDownloadingStatus.notDownloaded
            if !onlyCloud { item.local += local }
            if v.ubiquitousItemIsUploaded == true || onlyCloud { item.uploaded += 1 }
            if onlyCloud { item.evicted += 1 }
            if v.ubiquitousItemUploadingError != nil { item.error = true }
        }
        let url = URL(fileURLWithPath: path)
        var isDir: ObjCBool = false
        _ = fm.fileExists(atPath: path, isDirectory: &isDir)
        if isDir.boolValue {
            if let en = fm.enumerator(at: url, includingPropertiesForKeys: Array(keys), options: [], errorHandler: { _, _ in true }) {
                while let o = en.nextObject() { if let u = o as? URL { account(u) } }
            }
        } else {
            account(url)
        }
        return item
    }

    /// Liga/desliga: apagar a cópia do Mac sozinho quando o envio termina.
    @Published var autoLiberar: Bool = UserDefaults.standard.object(forKey: "autoLiberar") as? Bool ?? true {
        didSet { UserDefaults.standard.set(autoLiberar, forKey: "autoLiberar"); if autoLiberar { refreshCloud() } }
    }
    private var autoEvicting = false

    /// Tira a cópia local de todos os arquivos já enviados dentro destes itens. Devolve os arquivos liberados.
    nonisolated static func evictUploadedFiles(_ paths: [String]) -> [String] {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .ubiquitousItemIsUploadedKey, .ubiquitousItemDownloadingStatusKey]
        var freed = [String]()
        func one(_ u: URL) {
            guard let v = try? u.resourceValues(forKeys: keys), v.isDirectory != true,
                  v.ubiquitousItemIsUploaded == true,
                  v.ubiquitousItemDownloadingStatus != URLUbiquitousItemDownloadingStatus.notDownloaded else { return }
            if evictOne(u) { freed.append(u.path) }
        }
        for path in paths {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                if let en = fm.enumerator(at: URL(fileURLWithPath: path), includingPropertiesForKeys: Array(keys), options: [], errorHandler: { _, _ in true }) {
                    while let o = en.nextObject() { if let u = o as? URL { one(u) } }
                }
            } else { one(URL(fileURLWithPath: path)) }
        }
        return freed
    }

    private func autoEvict() {
        guard autoLiberar, !autoEvicting else { return }
        let paths = cloudItems.filter { !$0.missing && $0.uploaded > $0.evicted }.map { $0.path }
        guard !paths.isEmpty else { return }
        autoEvicting = true
        Task.detached(priority: .utility) {
            let freed = AppModel.evictUploadedFiles(paths)
            await MainActor.run {
                self.autoEvicting = false
                guard !freed.isEmpty else { return }
                self.status = "☁️ \(Fmt.n(freed.count)) arquivo(s) terminaram de subir e agora estão só na nuvem (espaço liberado no Mac)."
                self.markEvicted(Set(freed))
            }
        }
    }

    func refreshCloud() {
        guard !cloudRefreshing else { return }
        cloudRefreshing = true
        let paths = cloudPaths
        Task.detached(priority: .utility) {
            let items = paths.map { AppModel.cloudStatus($0) }
            await MainActor.run {
                self.cloudItems = items
                self.cloudRefreshing = false
                self.autoEvict()
            }
        }
    }

    var cloudLocalUploaded: Int64 { cloudItems.filter { $0.files > 0 && $0.uploaded == $0.files }.reduce(0) { $0 + $1.local } }

    /// Tira a cópia local dos arquivos que já estão na nuvem (continuam visíveis no Finder).
    func evictUploaded() {
        let paths = cloudItems.filter { $0.uploaded > $0.evicted }.map { $0.path }
        guard !paths.isEmpty else {
            return alert("Nada para liberar ainda", "Os itens ainda estão sendo enviados para o iCloud ou já estão só na nuvem. Espere o envio terminar e tente de novo.")
        }
        guard confirm("Liberar espaço no Mac?",
                      "Os arquivos que JÁ foram enviados ficam só no iCloud. Eles continuam aparecendo no Finder (com um ícone de nuvem) e baixam de novo quando você abrir.\n\nArquivos ainda não enviados não são mexidos.",
                      button: "Liberar espaço") else { return }
        busy = true
        status = "Liberando espaço no Mac..."
        Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let keys: Set<URLResourceKey> = [.isDirectoryKey, .ubiquitousItemIsUploadedKey, .ubiquitousItemDownloadingStatusKey]
            var count = 0
            var fail = 0
            func evict(_ u: URL) {
                guard let v = try? u.resourceValues(forKeys: keys), v.isDirectory != true,
                      v.ubiquitousItemIsUploaded == true,
                      v.ubiquitousItemDownloadingStatus != URLUbiquitousItemDownloadingStatus.notDownloaded else { return }
                do { try fm.evictUbiquitousItem(at: u); count += 1 }
                catch {
                    // plano B: ferramenta do próprio macOS
                    let p = Process()
                    p.executableURL = URL(fileURLWithPath: "/usr/bin/brctl")
                    p.arguments = ["evict", u.path]
                    if (try? p.run()) != nil { p.waitUntilExit(); if p.terminationStatus == 0 { count += 1 } else { fail += 1 } } else { fail += 1 }
                }
            }
            for path in paths {
                let url = URL(fileURLWithPath: path)
                var isDir: ObjCBool = false
                _ = fm.fileExists(atPath: path, isDirectory: &isDir)
                if isDir.boolValue {
                    if let en = fm.enumerator(at: url, includingPropertiesForKeys: Array(keys), options: [], errorHandler: { _, _ in true }) {
                        while let o = en.nextObject() { if let u = o as? URL { evict(u) } }
                    }
                } else { evict(url) }
            }
            let c = count, f = fail
            await MainActor.run {
                self.busy = false
                self.status = "\(Fmt.n(c)) arquivo(s) agora estão só na nuvem." + (f > 0 ? " \(f) não puderam ser liberados ainda (tente mais tarde)." : "") +
                    " O espaço livre pode levar alguns segundos para aparecer."
                self.refreshCloud()
                Task { @MainActor in try? await Task.sleep(nanoseconds: 5_000_000_000); self.updateDisk(self.root ?? "/"); self.loadTargets() }
            }
        }
    }

    func openICloudFolder() {
        let p = FileManager.default.fileExists(atPath: AppModel.iCloudFolder) ? AppModel.iCloudFolder : AppModel.iCloudRoot
        NSWorkspace.shared.open(URL(fileURLWithPath: p))
    }

    func openICloudSettings() {
        if let u = URL(string: "x-apple.systempreferences:com.apple.systempreferences.AppleIDSettings") { NSWorkspace.shared.open(u) }
    }

    // MARK: Liberar espaço / apagar da nuvem / trazer de volta

    /// Tira a cópia local de um arquivo que já está na nuvem.
    nonisolated static func evictOne(_ u: URL) -> Bool {
        do { try FileManager.default.evictUbiquitousItem(at: u); return true }
        catch {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/brctl")
            p.arguments = ["evict", u.path]
            if (try? p.run()) != nil { p.waitUntilExit(); return p.terminationStatus == 0 }
            return false
        }
    }

    /// Para arquivos que já estão na nuvem com cópia no Mac: deixa só na nuvem.
    func freeLocal(_ list: [FileEntry]) {
        let ok = list.filter { $0.onde == .nuvemComCopia }
        guard !ok.isEmpty else {
            return alert("Nada para liberar", "Escolha arquivos que já estão na nuvem e têm cópia no Mac (coluna \"Onde está\" com \"+ cópia no Mac\"). Arquivos \"Só no Mac\" precisam ser mandados para a nuvem primeiro.")
        }
        let total = ok.reduce(Int64(0)) { $0 + $1.size }
        guard confirm("Liberar \(Fmt.size(total)) no Mac?",
                      "\(Fmt.n(ok.count)) arquivo(s) continuam salvos na nuvem e aparecendo no Finder. Só a cópia do Mac é removida — ela baixa de novo quando você abrir o arquivo.",
                      button: "Liberar espaço") else { return }
        runWork("Liberando espaço no Mac...") {
            var done = Set<String>()
            var fail = 0
            for f in ok { if AppModel.evictOne(URL(fileURLWithPath: f.path)) { done.insert(f.path) } else { fail += 1 } }
            return (done, fail)
        } completion: { done, fail in
            let freed = ok.filter { done.contains($0.path) }.reduce(Int64(0)) { $0 + $1.size }
            self.markEvicted(done)
            self.status = "\(Fmt.n(done.count)) arquivo(s) agora estão só na nuvem (\(Fmt.size(freed)) liberados)." +
                (fail > 0 ? " \(fail) ainda não puderam (provavelmente ainda estão sendo enviados — tente mais tarde)." : "")
        }
    }

    /// Atualiza a lista depois de liberar espaço: os arquivos continuam existindo, mas não ocupam mais o Mac.
    func markEvicted(_ paths: Set<String>) {
        guard !paths.isEmpty else { return }
        for i in files.indices where paths.contains(files[i].path) {
            let f = files[i]
            subtract(from: f.folder, size: f.size, count: 0)
            files[i] = FileEntry(id: f.id, path: f.path, name: f.name, size: 0, logical: f.logical,
                                 modified: f.modified, cat: f.cat, onde: .soNuvem, nuvem: f.nuvem)
        }
        files.sort { $0.size > $1.size }
        afterRemoval([])
        refreshCloud()
        Task { @MainActor in try? await Task.sleep(nanoseconds: 4_000_000_000); self.updateDisk(self.root ?? "/"); self.loadTargets() }
    }

    /// Apaga itens que foram mandados para a nuvem (vão para a Lixeira).
    func cloudTrash(_ ids: Set<String>) {
        let paths = Array(ids)
        guard !paths.isEmpty else { return hint() }
        guard confirm("Apagar \(paths.count) item(ns) da nuvem?",
                      "Eles vão para a Lixeira do Mac e são apagados da nuvem.\n\nSe se arrepender: dá para recuperar pela Lixeira do Mac (até esvaziá-la) e, no iCloud, em iCloud.com › Drive › Apagados Recentemente por 30 dias.",
                      button: "Apagar") else { return }
        runWork("Apagando...") {
            let fm = FileManager.default
            var done = Set<String>()
            var fail = 0
            for p in paths {
                if !fm.fileExists(atPath: p) { done.insert(p); continue }
                do { try fm.trashItem(at: URL(fileURLWithPath: p), resultingItemURL: nil); done.insert(p) } catch { fail += 1 }
            }
            return (done, fail)
        } completion: { done, fail in
            self.forgetCloud(done)
            for p in done where self.dirs[p] != nil { self.removeDirectory(p) }
            self.removeEntries(done)
            self.status = "\(done.count) item(ns) apagados da nuvem (estão na Lixeira)." + (fail > 0 ? " \(fail) não puderam ser apagados." : "")
        }
    }

    /// Tira da nuvem e devolve para a pasta de onde o item saiu.
    func cloudBringBack(_ ids: Set<String>) {
        let items = cloudItems.filter { ids.contains($0.path) && !$0.missing }
        guard !items.isEmpty else { return hint() }
        updateDisk("/")
        let need = items.reduce(Int64(0)) { $0 + max(0, $1.logical - $1.local) }
        if need > diskFree {
            return alert("Falta espaço no Mac",
                         "Para trazer de volta é preciso baixar \(Fmt.size(need)), mas o Mac só tem \(Fmt.size(diskFree)) livres. Libere espaço antes ou traga menos itens.")
        }
        let origins = cloudOrigins
        guard confirm("Trazer \(items.count) item(ns) de volta para o Mac?",
                      "Eles saem da nuvem e voltam para a pasta de onde vieram (ou para Downloads, se ela não existir mais). Vai baixar \(Fmt.size(need)) e eles voltam a ocupar espaço no Mac.",
                      button: "Trazer de volta") else { return }
        runWork("Trazendo de volta da nuvem... (baixando, pode demorar)") {
            let fm = FileManager.default
            var done = Set<String>()
            var fail = 0
            for it in items {
                let src = it.path
                let name = (src as NSString).lastPathComponent
                var target = AppModel.uniqueDest(Safety.home + "/Downloads", name)
                if let o = origins[src] {
                    let parent = (o as NSString).deletingLastPathComponent
                    var isDir: ObjCBool = false
                    if fm.fileExists(atPath: parent, isDirectory: &isDir), isDir.boolValue {
                        target = fm.fileExists(atPath: o) ? AppModel.uniqueDest(parent, name) : o
                    }
                }
                do {
                    if it.servico == "iCloud" {
                        try fm.setUbiquitous(false, itemAt: URL(fileURLWithPath: src), destinationURL: URL(fileURLWithPath: target))
                    } else {
                        try fm.moveItem(atPath: src, toPath: target)
                    }
                    done.insert(src)
                } catch { fail += 1 }
            }
            return (done, fail)
        } completion: { done, fail in
            self.forgetCloud(done)
            var o = self.cloudOrigins
            for p in done { o.removeValue(forKey: p) }
            self.cloudOrigins = o
            self.status = "\(done.count) item(ns) voltaram para o Mac. Clique em Analisar para ver a lista atualizada." +
                (fail > 0 ? " \(fail) não puderam voltar." : "")
        }
    }

    // MARK: Google Drive e Google Fotos

    /// Pasta "Meu Drive" do app Google Drive para computador, se estiver instalado.
    var googleDriveRoot: String? {
        let base = Safety.home + "/Library/CloudStorage"
        let fm = FileManager.default
        guard let accounts = try? fm.contentsOfDirectory(atPath: base) else { return nil }
        for a in accounts.sorted() where a.hasPrefix("GoogleDrive") {
            let acc = base + "/" + a
            for name in ["Meu Drive", "My Drive"] where fm.fileExists(atPath: acc + "/" + name) { return acc + "/" + name }
        }
        return nil
    }

    func moveToGoogleDrive(_ list: [FileEntry]) {
        guard !list.isEmpty else { return hint() }
        guard let drive = googleDriveRoot else {
            if confirm("Google Drive para computador não encontrado",
                       "Para mover arquivos para o Google Drive, instale o app gratuito \"Google Drive para computador\", entre com sua conta do Google e escolha a opção \"Transmitir arquivos\" (assim os arquivos ficam só na nuvem e não ocupam espaço no Mac).",
                       button: "Abrir página de download") {
                if let u = URL(string: "https://www.google.com/drive/download/") { NSWorkspace.shared.open(u) }
            }
            return
        }
        let ok = list.filter { !Safety.isBlocked($0.path) && ($0.onde == .mac || $0.onde == .externo) }
        guard !ok.isEmpty else { return alert("Nada para mover", "Esses itens são do sistema ou já estão em uma nuvem.") }
        let total = ok.reduce(Int64(0)) { $0 + $1.size }
        guard confirm("Mover \(Fmt.n(ok.count)) item(ns) (\(Fmt.size(total))) para o Google Drive?",
                      "Eles vão para a pasta \"Limpa HD\" no seu Google Drive. No modo \"Transmitir arquivos\" do Google Drive, depois do envio eles deixam de ocupar espaço no Mac sozinhos.\n\nConfira se a sua conta do Google tem espaço livre suficiente.",
                      button: "Mover para o Google Drive") else { return }
        runWork("Movendo para o Google Drive... (pode demorar: o Google Drive copia os arquivos)") {
            var done = Set<String>()
            var fail = 0
            var dests = [String]()
            var origins = [String: String]()
            let fm = FileManager.default
            for f in ok {
                let folder = drive + "/Limpa HD/" + f.cat.nome
                do {
                    try fm.createDirectory(atPath: folder, withIntermediateDirectories: true)
                    let dest = AppModel.uniqueDest(folder, f.name)
                    try fm.moveItem(atPath: f.path, toPath: dest)
                    done.insert(f.path)
                    dests.append(dest)
                    origins[dest] = f.path
                } catch { fail += 1 }
            }
            let saved = dests, orig = origins
            Task { @MainActor in self.addCloudPaths(saved, origins: orig) }
            return (done, fail)
        } completion: { done, fail in
            self.removeEntries(done)
            self.status = "\(done.count) item(ns) movidos para o Google Drive." + (fail > 0 ? " \(fail) falharam." : "")
            self.aba = .nuvem
        }
    }

    /// Google Fotos só aceita fotos e vídeos e não deixa apps de Mac enviarem direto:
    /// mostramos os arquivos no Finder e abrimos o Google Fotos para arrastar.
    func sendToGooglePhotos(_ list: [FileEntry]) {
        guard !list.isEmpty else { return hint() }
        let ok = list.filter { $0.cat == .imagens || $0.cat == .videos }
        let skipped = list.count - ok.count
        guard !ok.isEmpty else {
            return alert("Tipo não compatível", "O Google Fotos só aceita fotos e vídeos. Para outros arquivos, use \"Mover para o iCloud\" ou \"Mover para o Google Drive\".")
        }
        let total = ok.reduce(Int64(0)) { $0 + $1.size }
        let txt = "Vou mostrar \(Fmt.n(ok.count)) foto(s)/vídeo(s) (\(Fmt.size(total))) selecionados no Finder e abrir o Google Fotos no navegador.\n\n" +
            "1. Arraste os arquivos selecionados do Finder para a página do Google Fotos.\n" +
            "2. Espere o envio terminar (aparece \"Concluído\" no Google Fotos).\n" +
            "3. Volte aqui e mande os mesmos arquivos para a Lixeira.\n\n" +
            (skipped > 0 ? "\(skipped) item(ns) que não são fotos/vídeos ficaram de fora.\n\n" : "") +
            "Dica: escolha \"Qualidade original\" no Google Fotos para não perder qualidade."
        guard confirm("Enviar para o Google Fotos", txt, button: "Continuar") else { return }
        NSWorkspace.shared.activateFileViewerSelecting(ok.prefix(500).map { URL(fileURLWithPath: $0.path) })
        if let u = URL(string: "https://photos.google.com/") { NSWorkspace.shared.open(u) }
        status = "Arraste os arquivos selecionados no Finder para o Google Fotos. Depois do envio, mande-os para a Lixeira aqui."
    }

    // MARK: Diálogos

    func hint() { alert("Selecione um item", "Selecione um item na lista primeiro.") }

    func alert(_ title: String, _ text: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.addButton(withTitle: "OK")
        a.runModal()
    }

    func confirm(_ title: String, _ text: String, button: String) -> Bool {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.alertStyle = .warning
        a.addButton(withTitle: button)
        a.addButton(withTitle: "Cancelar")
        return a.runModal() == .alertFirstButtonReturn
    }
}
