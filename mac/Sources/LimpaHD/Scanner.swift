import Foundation
import CryptoKit

/// Progresso compartilhado entre as threads de análise e a interface.
final class ScanProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var _files = 0
    private var _bytes: Int64 = 0
    private var _current = ""
    private var _errors = 0
    private var _cancel = false
    private var _catSizes = [Int64](repeating: 0, count: Cat.allCases.count)
    private var _catCounts = [Int](repeating: 0, count: Cat.allCases.count)
    private var _hashed: Int64 = 0
    private var _toHash: Int64 = 0
    private var _stage = ""

    func addFile(_ size: Int64, _ cat: Cat) {
        lock.lock()
        _files += 1
        _bytes += size
        _catSizes[cat.rawValue] += size
        _catCounts[cat.rawValue] += 1
        lock.unlock()
    }

    func setCurrent(_ s: String) { lock.lock(); _current = s; lock.unlock() }
    func addError() { lock.lock(); _errors += 1; lock.unlock() }
    func cancel() { lock.lock(); _cancel = true; lock.unlock() }
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return _cancel }
    var errors: Int { lock.lock(); defer { lock.unlock() }; return _errors }

    func addHashed(_ n: Int) { lock.lock(); _hashed += Int64(n); lock.unlock() }
    func setStage(_ s: String, toHash: Int64) { lock.lock(); _stage = s; _toHash = toHash; _hashed = 0; lock.unlock() }

    struct Snapshot {
        let files: Int, bytes: Int64, current: String
        let catSizes: [Int64], catCounts: [Int]
        let hashed: Int64, toHash: Int64, stage: String
    }

    func snapshot() -> Snapshot {
        lock.lock(); defer { lock.unlock() }
        return Snapshot(files: _files, bytes: _bytes, current: _current, catSizes: _catSizes, catCounts: _catCounts,
                        hashed: _hashed, toHash: _toHash, stage: _stage)
    }
}

struct ScanResult {
    var files: [FileEntry]
    var dirs: [String: DirStat]
    var root: String
    var errors: Int
}

enum Scanner {
    static let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey,
                                         .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey,
                                         .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey,
                                         .contentModificationDateKey]
    static let keySet = Set(keys)
    static let dataVolume = "/System/Volumes/Data"

    /// Pastas que nunca entram na análise (outros discos, sistema somente-leitura, índices internos).
    static let skip: Set<String> = [
        "/System/Volumes/Data/Volumes", "/System/Volumes/Data/System", "/System/Volumes/Data/.Spotlight-V100",
        "/System/Volumes/Data/.fseventsd", "/System/Volumes/Data/.DocumentRevisions-V100",
        "/System/Volumes/Data/.MobileBackups", "/System/Volumes/Data/dev",
        "/Volumes", "/System", "/dev", "/.Spotlight-V100", "/.fseventsd"
    ]

    /// Descobre onde o arquivo está: só no Mac, na nuvem (com ou sem cópia no Mac) ou num HD externo.
    static func locate(_ path: String, _ v: URLResourceValues, local: Int64, logical: Int64) -> (Onde, String?) {
        if path.hasPrefix("/Volumes/") { return (.externo, nil) }
        var provider: String?
        if let r = path.range(of: "/Library/CloudStorage/") {
            let acc = path[r.upperBound...].split(separator: "/").first.map(String.init) ?? ""
            if acc.hasPrefix("GoogleDrive") { provider = "Google Drive" }
            else if acc.hasPrefix("OneDrive") { provider = "OneDrive" }
            else if acc.hasPrefix("Dropbox") { provider = "Dropbox" }
            else { provider = acc.split(separator: "-").first.map(String.init) ?? "Nuvem" }
        } else if v.isUbiquitousItem == true || path.contains("/Library/Mobile Documents/") {
            provider = "iCloud"
        }
        guard let p = provider else { return (.mac, nil) }
        let soNuvem = v.ubiquitousItemDownloadingStatus == URLUbiquitousItemDownloadingStatus.notDownloaded || (local == 0 && logical > 0)
        return (soNuvem ? .soNuvem : .nuvemComCopia, p)
    }

    static func makeEntry(_ path: String, _ name: String, _ local: Int64, _ v: URLResourceValues, _ cat: Cat, package: Bool) -> FileEntry {
        let logical = package ? local : Int64(v.fileSize ?? Int(local))
        let (onde, nuvem) = locate(path, v, local: local, logical: logical)
        return FileEntry(id: 0, path: path, name: name, size: local, logical: logical,
                         modified: v.contentModificationDate ?? Date.distantPast, cat: cat, onde: onde, nuvem: nuvem)
    }

    static func allocated(_ v: URLResourceValues) -> Int64 {
        Int64(v.totalFileAllocatedSize ?? v.fileAllocatedSize ?? v.fileSize ?? 0)
    }

    /// Tamanho total de um pacote (.app, biblioteca do Fotos...) contado como um item só.
    static func packageSize(_ url: URL, _ progress: ScanProgress) -> Int64 {
        var total: Int64 = 0
        guard let en = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys, options: [],
                                                      errorHandler: { _, _ in true }) else { return 0 }
        for case let u as URL in en {
            if progress.isCancelled { break }
            guard let v = try? u.resourceValues(forKeys: keySet) else { continue }
            if v.isDirectory == true || v.isSymbolicLink == true { continue }
            total += allocated(v)
        }
        return total
    }

    static func run(rootPath: String, progress: ScanProgress) -> ScanResult {
        let fm = FileManager.default
        var scanPath = rootPath
        var strip = ""
        if rootPath == "/" && fm.fileExists(atPath: dataVolume + "/Users") {
            // Analisa o volume de dados: evita contar duas vezes o que o macOS espelha (firmlinks)
            scanPath = dataVolume
            strip = dataVolume
        }
        func disp(_ p: String) -> String {
            if strip.isEmpty { return p }
            if p == strip { return "/" }
            return p.hasPrefix(strip + "/") ? String(p.dropFirst(strip.count)) : p
        }
        let rootDisp = disp(scanPath)

        let lock = NSLock()
        var allFiles = [FileEntry]()
        var allDirs = [String: DirStat]()
        allDirs[rootDisp] = DirStat()

        // Itens do primeiro nível: arquivos entram direto, pastas viram tarefas paralelas
        let rootURL = URL(fileURLWithPath: scanPath)
        let children = (try? fm.contentsOfDirectory(at: rootURL, includingPropertiesForKeys: keys, options: [])) ?? []
        var subdirs = [URL]()
        for u in children {
            if skip.contains(u.path) { continue }
            guard let v = try? u.resourceValues(forKeys: keySet) else { progress.addError(); continue }
            if v.isSymbolicLink == true { continue }
            if v.isDirectory == true {
                if v.isPackage == true {
                    let s = packageSize(u, progress)
                    let name = u.lastPathComponent
                    let cat = Cat.of(name)
                    allFiles.append(makeEntry(disp(u.path), name, s, v, cat, package: true))
                    allDirs[rootDisp]!.size += s
                    allDirs[rootDisp]!.files += 1
                    progress.addFile(s, cat)
                } else {
                    subdirs.append(u)
                }
            } else {
                let s = allocated(v)
                let name = u.lastPathComponent
                let cat = Cat.of(name)
                allFiles.append(makeEntry(disp(u.path), name, s, v, cat, package: false))
                allDirs[rootDisp]!.size += s
                allDirs[rootDisp]!.files += 1
                progress.addFile(s, cat)
            }
        }

        DispatchQueue.concurrentPerform(iterations: subdirs.count) { i in
            let top = subdirs[i]
            var files = [FileEntry]()
            var dirs = [String: DirStat]()
            dirs[disp(top.path)] = DirStat()
            let en = fm.enumerator(at: top, includingPropertiesForKeys: keys, options: [],
                                   errorHandler: { _, _ in progress.addError(); return true })
            var n = 0
            while let obj = en?.nextObject() {
                guard let u = obj as? URL else { continue }
                if progress.isCancelled { break }
                let path = u.path
                if skip.contains(path) { en?.skipDescendants(); continue }
                guard let v = try? u.resourceValues(forKeys: keySet) else { progress.addError(); continue }
                if v.isSymbolicLink == true { continue }
                let name = u.lastPathComponent
                if v.isDirectory == true {
                    if v.isPackage == true {
                        en?.skipDescendants()
                        let s = packageSize(u, progress)
                        let cat = Cat.of(name)
                        let d = disp(path)
                        files.append(makeEntry(d, name, s, v, cat, package: true))
                        let parent = (d as NSString).deletingLastPathComponent
                        let st = dirs[parent] ?? DirStat()
                        st.size += s; st.files += 1
                        dirs[parent] = st
                        progress.addFile(s, cat)
                    } else {
                        let d = disp(path)
                        if dirs[d] == nil { dirs[d] = DirStat() }
                        n += 1
                        if n % 64 == 0 { progress.setCurrent(d) }
                    }
                    continue
                }
                let s = allocated(v)
                let cat = Cat.of(name)
                let d = disp(path)
                files.append(makeEntry(d, name, s, v, cat, package: false))
                let parent = (d as NSString).deletingLastPathComponent
                let st = dirs[parent] ?? DirStat()
                st.size += s; st.files += 1
                dirs[parent] = st
                progress.addFile(s, cat)
            }
            lock.lock()
            allFiles.append(contentsOf: files)
            for (k, v) in dirs {
                if let ex = allDirs[k] { ex.size += v.size; ex.files += v.files } else { allDirs[k] = v }
            }
            lock.unlock()
        }

        // Soma o tamanho de cada pasta nas pastas acima dela
        let ordered = allDirs.keys.sorted { $0.count > $1.count }
        for k in ordered where k != rootDisp {
            let parent = (k as NSString).deletingLastPathComponent
            if let p = allDirs[parent], let c = allDirs[k] {
                p.size += c.size
                p.files += c.files
            }
        }

        // Já deixa ordenado do maior para o menor
        allFiles.sort { $0.size > $1.size }
        for i in allFiles.indices { allFiles[i].id = i }
        return ScanResult(files: allFiles, dirs: allDirs, root: rootDisp, errors: progress.errors)
    }

    // MARK: Duplicados

    static func hash(_ path: String, limit: Int64, progress: ScanProgress) -> String? {
        guard let h = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? h.close() }
        var hasher = SHA256()
        var read: Int64 = 0
        while read < limit {
            if progress.isCancelled { return nil }
            let chunk = Int(min(Int64(1 << 20), limit - read))
            guard let d = try? h.read(upToCount: chunk), !d.isEmpty else { break }
            hasher.update(data: d)
            read += Int64(d.count)
            progress.addHashed(d.count)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func findDuplicates(_ files: [FileEntry], minSize: Int64, progress: ScanProgress) -> [[FileEntry]] {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        let candidates = files.filter { f in
            f.size >= minSize && f.onde != .soNuvem && !Safety.isBlocked(f.path) &&
            fm.fileExists(atPath: f.path, isDirectory: &isDir) && !isDir.boolValue
        }
        let bySize = Dictionary(grouping: candidates, by: { $0.size }).values.filter { $0.count > 1 }

        progress.setStage("Etapa 1/2: comparando o começo dos arquivos", toHash: bySize.reduce(0) { $0 + $1.reduce(0) { $0 + min($1.size, 65536) } })
        var stage2 = [[FileEntry]]()
        for g in bySize {
            if progress.isCancelled { return [] }
            var sub = [String: [FileEntry]]()
            for f in g { if let h = hash(f.path, limit: 65536, progress: progress) { sub[h, default: []].append(f) } }
            stage2.append(contentsOf: sub.values.filter { $0.count > 1 })
        }

        progress.setStage("Etapa 2/2: confirmando o conteúdo completo", toHash: stage2.reduce(0) { $0 + $1.reduce(0) { $0 + $1.size } })
        var result = [[FileEntry]]()
        for g in stage2 {
            if progress.isCancelled { return [] }
            var sub = [String: [FileEntry]]()
            for f in g { if let h = hash(f.path, limit: Int64.max, progress: progress) { sub[h, default: []].append(f) } }
            result.append(contentsOf: sub.values.filter { $0.count > 1 })
        }
        return result
            .map { $0.sorted { $0.path.count == $1.path.count ? $0.modified < $1.modified : $0.path.count < $1.path.count } }
            .sorted { $0[0].size * Int64($0.count - 1) > $1[0].size * Int64($1.count - 1) }
    }

    // MARK: Tamanho de uma pasta (aba de lixo)

    static func measure(_ path: String) -> (Int64, Int) {
        var total: Int64 = 0
        var count = 0
        guard let en = FileManager.default.enumerator(at: URL(fileURLWithPath: path), includingPropertiesForKeys: keys,
                                                      options: [], errorHandler: { _, _ in true }) else { return (0, 0) }
        while let obj = en.nextObject() {
            guard let u = obj as? URL, let v = try? u.resourceValues(forKeys: keySet) else { continue }
            if v.isDirectory == true || v.isSymbolicLink == true { continue }
            total += allocated(v)
            count += 1
        }
        return (total, count)
    }
}

// MARK: - Segurança

enum Safety {
    static let home = FileManager.default.homeDirectoryForCurrentUser.path

    static let blockedPrefixes = ["/System/", "/Library/", "/usr/", "/bin/", "/sbin/", "/private/", "/cores/",
                                  "/Applications/Utilities/", "/.vol/", "/dev/"]
    static let blockedExact: Set<String> = ["/", "/System", "/Library", "/usr", "/bin", "/sbin", "/private", "/Users",
                                            "/Applications", "/Volumes", "/opt", "/etc", "/var", "/tmp", "/cores"]

    /// Itens que o app nunca deixa mover ou apagar.
    static func isBlocked(_ p: String) -> Bool {
        if blockedExact.contains(p) { return true }
        for b in blockedPrefixes where p.hasPrefix(b) { return true }
        if p == home { return true }
        // pastas que contêm a pasta do usuário
        if home.hasPrefix(p.hasSuffix("/") ? p : p + "/") { return true }
        // pastas principais do usuário (pode apagar o que tem dentro, não a pasta em si)
        for sub in ["Library", "Desktop", "Documents", "Downloads", "Pictures", "Movies", "Music", "Applications", "Public"]
        where p == home + "/" + sub { return true }
        return false
    }

    /// Itens que podem estragar apps se forem apagados.
    static func isSensitive(_ p: String) -> Bool {
        p.hasPrefix(home + "/Library/") || p.hasPrefix("/Applications/") || p.hasPrefix("/opt/")
    }
}
