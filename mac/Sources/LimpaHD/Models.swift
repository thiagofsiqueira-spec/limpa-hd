import SwiftUI

// MARK: - Categorias

enum Cat: Int, CaseIterable, Identifiable {
    case imagens, videos, musicas, documentos, pdfs, compactados, programas, temporarios, sistema, outros

    var id: Int { rawValue }

    var nome: String {
        switch self {
        case .imagens: return "Imagens"
        case .videos: return "Vídeos"
        case .musicas: return "Músicas e áudio"
        case .documentos: return "Documentos"
        case .pdfs: return "PDFs"
        case .compactados: return "Compactados e imagens de disco"
        case .programas: return "Apps e instaladores"
        case .temporarios: return "Temporários e lixo"
        case .sistema: return "Sistema, apps e jogos"
        case .outros: return "Outros"
        }
    }

    var cor: Color {
        switch self {
        case .imagens: return Color(red: 0.18, green: 0.63, blue: 0.26)
        case .videos: return Color(red: 0.85, green: 0.21, blue: 0.20)
        case .musicas: return Color(red: 0.64, green: 0.44, blue: 0.97)
        case .documentos: return Color(red: 0.12, green: 0.44, blue: 0.92)
        case .pdfs: return Color(red: 0.94, green: 0.39, blue: 0.24)
        case .compactados: return Color(red: 0.75, green: 0.53, blue: 0.0)
        case .programas: return Color(red: 0.0, green: 0.59, blue: 0.67)
        case .temporarios: return Color(red: 0.59, green: 0.35, blue: 0.16)
        case .sistema: return Color(red: 0.27, green: 0.35, blue: 0.47)
        case .outros: return Color(red: 0.59, green: 0.62, blue: 0.65)
        }
    }

    var icone: String {
        switch self {
        case .imagens: return "photo"
        case .videos: return "film"
        case .musicas: return "music.note"
        case .documentos: return "doc.text"
        case .pdfs: return "doc.richtext"
        case .compactados: return "archivebox"
        case .programas: return "app.badge"
        case .temporarios: return "trash"
        case .sistema: return "gearshape"
        case .outros: return "doc"
        }
    }

    static let mapa: [String: Cat] = {
        var m = [String: Cat]()
        func add(_ c: Cat, _ exts: String) {
            for e in exts.split(separator: " ") { m[String(e)] = c }
        }
        add(.imagens, "jpg jpeg jpe png gif bmp tif tiff webp heic heif raw cr2 cr3 nef arw dng orf rw2 svg ico psd ai jfif avif photoslibrary")
        add(.videos, "mp4 mkv avi mov wmv flv webm m4v mpg mpeg 3gp ts mts m2ts vob ogv fcpbundle imovielibrary")
        add(.musicas, "mp3 wav flac aac ogg wma m4a opus aiff aif mid midi amr caf logicx band")
        add(.documentos, "doc docx odt rtf txt md xls xlsx xlsm ods csv ppt pptx odp pages numbers key epub mobi")
        add(.pdfs, "pdf")
        add(.compactados, "zip rar 7z tar gz tgz bz2 xz iso img dmg sparseimage sparsebundle cab")
        add(.programas, "app pkg mpkg exe msi apk ipa")
        add(.temporarios, "tmp temp log bak old dmp crdownload part partial cache download")
        add(.sistema, "dylib framework bundle plugin kext so a o dat db sqlite sqlite3 sqlite-wal sqlite-shm ldb bin pak vpk assets resources car nib xcassets json xml plist js cs py h c cpp m swift java class jar pyc node asar ttf otf ttc vmdk vdi vhd vhdx qcow2 utm pvm")
        return m
    }()

    static func of(_ name: String) -> Cat {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return .outros }
        let ext = name[name.index(after: dot)...].lowercased()
        return mapa[ext] ?? .outros
    }
}

// MARK: - Dados

/// Onde o arquivo está guardado.
enum Onde: Int, CaseIterable, Identifiable {
    case mac, nuvemComCopia, soNuvem, externo
    var id: Int { rawValue }
    var nome: String {
        switch self {
        case .mac: return "Só no Mac"
        case .nuvemComCopia: return "Na nuvem + cópia no Mac"
        case .soNuvem: return "Só na nuvem"
        case .externo: return "HD externo"
        }
    }
    var icone: String {
        switch self {
        case .mac: return "laptopcomputer"
        case .nuvemComCopia: return "icloud.and.arrow.down"
        case .soNuvem: return "icloud"
        case .externo: return "externaldrive"
        }
    }
    var cor: Color {
        switch self {
        case .mac: return .orange
        case .nuvemComCopia: return .blue
        case .soNuvem: return .green
        case .externo: return .purple
        }
    }
    var dica: String {
        switch self {
        case .mac: return "Só existe neste Mac: se apagar, perde. Se quiser guardar, mande para a nuvem."
        case .nuvemComCopia: return "Já está salvo na nuvem e tem cópia ocupando espaço no Mac: dá para liberar o espaço sem perder nada."
        case .soNuvem: return "Está só na nuvem: não ocupa espaço no Mac (baixa quando você abre)."
        case .externo: return "Está em um HD externo: não ocupa espaço no Mac."
        }
    }
}

struct FileEntry: Identifiable {
    var id: Int
    let path: String
    let name: String
    let size: Int64      // espaço que ocupa no disco deste Mac
    let logical: Int64   // tamanho real do arquivo
    let modified: Date
    let cat: Cat
    let onde: Onde
    let nuvem: String?   // "iCloud", "Google Drive"...

    var catName: String { cat.nome }
    var ondeTexto: String {
        switch onde {
        case .mac, .externo: return onde.nome
        case .nuvemComCopia: return "\(nuvem ?? "Nuvem") + cópia no Mac"
        case .soNuvem: return "Só no \(nuvem ?? "nuvem")"
        }
    }
    var folder: String { (path as NSString).deletingLastPathComponent }
}

final class DirStat {
    var size: Int64 = 0
    var files: Int = 0
}

struct FolderRow: Identifiable {
    var id: String { path }
    let path: String
    let size: Int64
    let files: Int
    let pct: Double
}

struct DupGroup: Identifiable {
    let id: Int
    let files: [FileEntry]
    var size: Int64 { files.first?.size ?? 0 }
    var waste: Int64 { size * Int64(max(0, files.count - 1)) }
}

struct JunkLoc: Identifiable {
    var id: String { nome }
    let nome: String
    let path: String
    let desc: String
    let limpavel: Bool
    var size: Int64 = -1
    var count: Int = 0
    var marcado = false
}

/// Item que o app mandou para a nuvem (iCloud Drive ou Google Drive).
struct CloudItem: Identifiable {
    var id: String { path }
    let path: String
    var files = 0        // arquivos dentro (1 se for arquivo)
    var uploaded = 0     // já enviados
    var evicted = 0      // só na nuvem (sem cópia no Mac)
    var local: Int64 = 0 // espaço que ainda ocupa no Mac
    var logical: Int64 = 0
    var error = false
    var missing = false

    init(path: String) { self.path = path }

    var name: String { (path as NSString).lastPathComponent }
    var servico: String { path.contains("/CloudStorage/GoogleDrive") ? "Google Drive" : "iCloud" }

    var situacao: String {
        if missing { return "Não encontrado (foi movido ou apagado)" }
        if error { return "Erro no envio — veja o iCloud nos Ajustes" }
        if files == 0 { return "Vazio" }
        if evicted == files { return "Só na nuvem ✓ (não ocupa espaço no Mac)" }
        if uploaded == files { return "Enviado ✓ — pode liberar o espaço no Mac" }
        return "Enviando… \(uploaded) de \(files) arquivo(s)"
    }
}

struct Target: Identifiable, Hashable {
    var id: String { path }
    let nome: String
    let path: String
}

// MARK: - Formatação

enum Fmt {
    static func size(_ b: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: b, countStyle: .file)
    }

    static let numero: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.locale = Locale(identifier: "pt_BR")
        return f
    }()

    static func n(_ i: Int) -> String { numero.string(from: NSNumber(value: i)) ?? "\(i)" }

    static let data: DateFormatter = {
        let d = DateFormatter()
        d.dateFormat = "dd/MM/yyyy"
        return d
    }()

    static func pct(_ v: Double) -> String { String(format: "%.1f%%", v).replacingOccurrences(of: ".", with: ",") }
}
