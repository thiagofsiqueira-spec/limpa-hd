// Limpa HD - analisador e limpador de disco para Windows
// Compilado com o csc.exe do .NET Framework 4 (C# 5) - veja compilar.bat
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Forms;

[assembly: System.Reflection.AssemblyTitle("Limpa HD")]
[assembly: System.Reflection.AssemblyProduct("Limpa HD")]
[assembly: System.Reflection.AssemblyVersion("1.0.0.0")]

namespace LimpaHD
{
    static class Program
    {
        [DllImport("user32.dll")]
        static extern bool SetProcessDPIAware();

        [STAThread]
        static void Main()
        {
            try { SetProcessDPIAware(); } catch { }
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            Application.Run(new MainForm());
        }
    }

    // ------------------------------------------------------------------ dados

    enum Cat { Imagens, Videos, Musicas, Documentos, PDFs, Compactados, Programas, Temporarios, Sistema, Outros }

    static class Cats
    {
        public const int Count = 10;
        public static readonly string[] Names = {
            "Imagens", "Vídeos", "Músicas e áudio", "Documentos", "PDFs",
            "Compactados e ISOs", "Programas e instaladores", "Temporários e lixo", "Sistema, apps e jogos", "Outros" };
        public static readonly Color[] Colors = {
            Color.FromArgb(46, 160, 67), Color.FromArgb(218, 54, 51), Color.FromArgb(163, 113, 247),
            Color.FromArgb(31, 111, 235), Color.FromArgb(207, 34, 46), Color.FromArgb(191, 135, 0),
            Color.FromArgb(9, 105, 218), Color.FromArgb(130, 80, 223), Color.FromArgb(70, 90, 120), Color.FromArgb(150, 157, 165) };
        static readonly Dictionary<string, Cat> map = new Dictionary<string, Cat>(StringComparer.OrdinalIgnoreCase);

        static Cats()
        {
            Colors[4] = Color.FromArgb(240, 100, 60);
            Colors[6] = Color.FromArgb(0, 150, 170);
            Colors[7] = Color.FromArgb(150, 90, 40);
            Add(Cat.Imagens, ".jpg .jpeg .jpe .png .gif .bmp .tif .tiff .webp .heic .heif .raw .cr2 .cr3 .nef .arw .dng .orf .rw2 .svg .ico .psd .ai .jfif .avif");
            Add(Cat.Videos, ".mp4 .mkv .avi .mov .wmv .flv .webm .m4v .mpg .mpeg .3gp .ts .mts .m2ts .vob .ogv");
            Add(Cat.Musicas, ".mp3 .wav .flac .aac .ogg .wma .m4a .opus .aiff .mid .midi .amr");
            Add(Cat.Documentos, ".doc .docx .odt .rtf .txt .md .xls .xlsx .xlsm .ods .csv .ppt .pptx .odp .pages .numbers .key .epub .mobi .xps");
            Add(Cat.PDFs, ".pdf");
            Add(Cat.Compactados, ".zip .rar .7z .tar .gz .tgz .bz2 .xz .iso .img .cab .dmg");
            Add(Cat.Programas, ".exe .msi .msix .msixbundle .appx .apk .bat .cmd");
            Add(Cat.Temporarios, ".tmp .temp .log .bak .old .dmp .crdownload .part .partial .cache .chk .etl .~tmp");
            Add(Cat.Sistema, ".dll .sys .drv .ocx .mui .winmd .cpl .efi .vhd .vhdx .vmdk .vdi .avhdx .wim .esd .pak .bin .dat .db .sqlite .ldb .edb .mdb .accdb .pf .jar .class .pyd .pyc .so .node .asar .lib .pdb .obj .blob .bundle .ucas .utoc .vpk .assetbundle .resources .assets .ttf .otf .msp .manifest .cat .nls .ttc .json .xml .js .cs .py .h .cpp .java .html .css");
        }

        static void Add(Cat c, string exts)
        {
            foreach (var e in exts.Split(new[] { ' ' }, StringSplitOptions.RemoveEmptyEntries)) map[e] = c;
        }

        public static Cat Of(string name)
        {
            int i = name.LastIndexOf('.');
            if (i < 0) return Cat.Outros;
            Cat c;
            return map.TryGetValue(name.Substring(i), out c) ? c : Cat.Outros;
        }
    }

    class FileEntry
    {
        public string Path;
        public string Name;
        public long Size;
        public DateTime Modified;
        public Cat Cat;
        public string Folder { get { return Util.Parent(Path); } }
    }

    class DirStat { public long Size; public int Files; }

    class ScanResult
    {
        public List<FileEntry> Files;
        public Dictionary<string, DirStat> Dirs;
        public string Root;
        public int Errors;
    }

    // Análise rápida: várias threads ao mesmo tempo + FindFirstFileEx (LARGE_FETCH)
    class Scanner
    {
        int fileCount;
        public int FileCount { get { return Volatile.Read(ref fileCount); } }
        public volatile string Current = "";
        int errors;
        public readonly long[] CatSizes = new long[Cats.Count];   // parcial, para mostrar ao vivo
        public readonly int[] CatCounts = new int[Cats.Count];
        long bytes;
        public long Bytes { get { return Interlocked.Read(ref bytes); } }

        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        struct WIN32_FIND_DATAW
        {
            public uint dwFileAttributes;
            public uint ftCreationLow, ftCreationHigh, ftAccessLow, ftAccessHigh, ftWriteLow, ftWriteHigh;
            public uint nFileSizeHigh, nFileSizeLow, dwReserved0, dwReserved1;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)] public string cFileName;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 14)] public string cAlternateFileName;
        }

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        static extern IntPtr FindFirstFileExW(string name, int infoLevel, out WIN32_FIND_DATAW data, int searchOp, IntPtr filter, int flags);
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        static extern bool FindNextFileW(IntPtr h, out WIN32_FIND_DATAW data);
        [DllImport("kernel32.dll")]
        static extern bool FindClose(IntPtr h);

        const uint A_DIR = 0x10, A_HIDDEN = 0x2, A_SYSTEM = 0x4, A_REPARSE = 0x400, A_OFFLINE = 0x1000, A_RECALL = 0x00400000, A_RECALL_OPEN = 0x40000;

        public ScanResult Run(string root, CancellationToken ct)
        {
            string rootFull = new DirectoryInfo(root).FullName;
            if (rootFull.Length > 3) rootFull = rootFull.TrimEnd('\\');
            var dirs = new System.Collections.Concurrent.ConcurrentDictionary<string, DirStat>(StringComparer.OrdinalIgnoreCase);
            var work = new System.Collections.Concurrent.ConcurrentStack<string>();
            work.Push(rootFull);
            int pending = 1;
            int nThreads = Math.Max(2, Math.Min(8, Environment.ProcessorCount));
            var perThread = new List<FileEntry>[nThreads];
            Exception fail = null;
            var threads = new Thread[nThreads];
            for (int t = 0; t < nThreads; t++)
            {
                int ti = t;
                perThread[ti] = new List<FileEntry>();
                threads[t] = new Thread(() =>
                {
                    try
                    {
                        var mine = perThread[ti];
                        var spin = new SpinWait();
                        while (true)
                        {
                            if (ct.IsCancellationRequested) return;
                            string dir;
                            if (!work.TryPop(out dir))
                            {
                                if (Volatile.Read(ref pending) == 0) return;
                                spin.SpinOnce();
                                continue;
                            }
                            try { ScanDir(dir, dirs, work, ref pending, mine); }
                            finally { Interlocked.Decrement(ref pending); }
                        }
                    }
                    catch (Exception ex) { fail = ex; }
                });
                threads[t].IsBackground = true;
                threads[t].Start();
            }
            foreach (var th in threads) th.Join();
            ct.ThrowIfCancellationRequested();
            if (fail != null) throw fail;

            var files = new List<FileEntry>(perThread.Sum(l => l.Count));
            foreach (var l in perThread) files.AddRange(l);
            var plain = new Dictionary<string, DirStat>(dirs, StringComparer.OrdinalIgnoreCase);

            // soma o tamanho de cada pasta nas pastas acima dela
            var keys = plain.Keys.ToList();
            keys.Sort((a, b) => b.Length.CompareTo(a.Length));
            foreach (var k in keys)
            {
                if (string.Equals(k, rootFull, StringComparison.OrdinalIgnoreCase)) continue;
                string p = Util.Parent(k);
                DirStat ps;
                if (p != null && plain.TryGetValue(p, out ps))
                {
                    var c = plain[k];
                    ps.Size += c.Size;
                    ps.Files += c.Files;
                }
            }
            var r = new ScanResult();
            r.Files = files; r.Dirs = plain; r.Root = rootFull; r.Errors = errors;
            return r;
        }

        void ScanDir(string dir, System.Collections.Concurrent.ConcurrentDictionary<string, DirStat> dirs,
                     System.Collections.Concurrent.ConcurrentStack<string> work, ref int pending, List<FileEntry> mine)
        {
            Current = dir;
            var st = new DirStat();
            dirs[dir] = st;
            string prefix = dir.EndsWith("\\") ? dir : dir + "\\";
            WIN32_FIND_DATAW fd;
            // \\?\ permite caminhos com mais de 260 caracteres
            IntPtr h = FindFirstFileExW("\\\\?\\" + prefix + "*", 1 /*Basic*/, out fd, 0, IntPtr.Zero, 2 /*LARGE_FETCH*/);
            if (h == new IntPtr(-1)) { Interlocked.Increment(ref errors); return; }
            try
            {
                do
                {
                    string name = fd.cFileName;
                    uint a = fd.dwFileAttributes;
                    if ((a & A_DIR) != 0)
                    {
                        if (name == "." || name == "..") continue;
                        // pula junções antigas do sistema (ex.: "Dados de Aplicativos") para não contar duas vezes
                        if ((a & A_REPARSE) != 0 && (a & (A_HIDDEN | A_SYSTEM)) != 0) continue;
                        Interlocked.Increment(ref pending);
                        work.Push(prefix + name);
                    }
                    else
                    {
                        if ((a & (A_RECALL | A_OFFLINE | A_RECALL_OPEN)) != 0) continue; // só na nuvem (OneDrive): não ocupa disco
                        var e = new FileEntry();
                        e.Path = prefix + name;
                        e.Name = name;
                        e.Size = ((long)fd.nFileSizeHigh << 32) | fd.nFileSizeLow;
                        long ft = ((long)fd.ftWriteHigh << 32) | fd.ftWriteLow;
                        try { e.Modified = DateTime.FromFileTime(ft); } catch { e.Modified = DateTime.MinValue; }
                        e.Cat = Cats.Of(name);
                        mine.Add(e);
                        st.Size += e.Size;
                        st.Files++;
                        Interlocked.Increment(ref fileCount);
                        Interlocked.Add(ref CatSizes[(int)e.Cat], e.Size);
                        Interlocked.Increment(ref CatCounts[(int)e.Cat]);
                        Interlocked.Add(ref bytes, e.Size);
                    }
                } while (FindNextFileW(h, out fd));
            }
            finally { FindClose(h); }
        }
    }

    static class Util
    {
        public static readonly CultureInfo PT = new CultureInfo("pt-BR");

        public static string Fmt(long b)
        {
            string[] u = { "B", "KB", "MB", "GB", "TB" };
            double v = b; int i = 0;
            while (v >= 1024 && i < u.Length - 1) { v /= 1024; i++; }
            if (i == 0) return b.ToString("N0", PT) + " B";
            return v.ToString(v < 10 ? "0.00" : v < 100 ? "0.0" : "0", PT) + " " + u[i];
        }

        public static string N(long n) { return n.ToString("N0", PT); }

        public static string Slash(string p) { return p.EndsWith("\\") ? p : p + "\\"; }
        // versões próprias: as do .NET Framework dão erro com caminhos de mais de 260 caracteres
        public static string Parent(string p)
        {
            if (p == null) return null;
            string t = p.Length > 3 ? p.TrimEnd('\\') : p;
            int i = t.LastIndexOf('\\');
            if (i < 0 || t.Length <= 3) return null;
            return i == 2 && t[1] == ':' ? t.Substring(0, 3) : t.Substring(0, i);
        }

        public static string FileName(string p)
        {
            int i = p.LastIndexOf('\\');
            return i < 0 ? p : p.Substring(i + 1);
        }

        public static string Root(string p)
        {
            if (p != null && p.Length >= 2 && p[1] == ':') return p.Substring(0, 2) + "\\";
            return System.IO.Path.GetPathRoot(p);
        }


        public static bool Under(string path, string folder)
        {
            return path.StartsWith(Slash(folder), StringComparison.OrdinalIgnoreCase);
        }

        public static string Shorten(string s, int max)
        {
            if (s == null) return "";
            if (s.Length <= max) return s;
            return s.Substring(0, 12) + "..." + s.Substring(s.Length - (max - 15));
        }

        [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
        static extern int SHGetKnownFolderPath([MarshalAs(UnmanagedType.LPStruct)] Guid rfid, uint flags, IntPtr token, out string path);

        public static string Downloads()
        {
            try
            {
                string p;
                if (SHGetKnownFolderPath(new Guid("374DE290-123F-4565-9164-39C4925E467B"), 0, IntPtr.Zero, out p) == 0) return p;
            }
            catch { }
            return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Downloads");
        }

        public static void OpenUrl(string target)
        {
            try { Process.Start(target); }
            catch (Exception ex) { MessageBox.Show("Não foi possível abrir:\n" + target + "\n\n" + ex.Message, "Limpa HD", MessageBoxButtons.OK, MessageBoxIcon.Warning); }
        }

        public static void ShowInExplorer(string path)
        {
            try
            {
                if (Directory.Exists(path) && !File.Exists(path)) Process.Start("explorer.exe", "\"" + path + "\"");
                else Process.Start("explorer.exe", "/select,\"" + path + "\"");
            }
            catch { }
        }
    }

    // Proteções para não apagar coisas do sistema
    static class Safety
    {
        static readonly string Win = Environment.GetFolderPath(Environment.SpecialFolder.Windows);
        static readonly string[] Critical = {
            Environment.GetFolderPath(Environment.SpecialFolder.Windows),
            Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles),
            Environment.GetFolderPath(Environment.SpecialFolder.ProgramFilesX86),
            Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData),
            Environment.GetFolderPath(Environment.SpecialFolder.UserProfile),
            Util.Parent(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile)) };
        static readonly string[] Sensitive = {
            Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles),
            Environment.GetFolderPath(Environment.SpecialFolder.ProgramFilesX86),
            Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData),
            Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData),
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData) };
        static readonly HashSet<string> BlockedNames = new HashSet<string>(StringComparer.OrdinalIgnoreCase) {
            "pagefile.sys", "hiberfil.sys", "swapfile.sys", "bootmgr", "BOOTNXT", "DumpStack.log", "DumpStack.log.tmp", "desktop.ini", "ntuser.dat" };

        public static bool IsBlockedFile(string p)
        {
            if (!string.IsNullOrEmpty(Win) && Util.Under(p, Win)) return true;
            if (BlockedNames.Contains(Util.FileName(p))) return true;
            if (p.IndexOf("\\System Volume Information", StringComparison.OrdinalIgnoreCase) >= 0) return true;
            if (p.IndexOf("\\$Recycle.Bin", StringComparison.OrdinalIgnoreCase) >= 0) return true;
            return false;
        }

        public static bool IsBlockedDir(string p)
        {
            if (IsBlockedFile(p)) return true;
            if (Util.Root(p).Equals(Util.Slash(p), StringComparison.OrdinalIgnoreCase)) return true; // raiz do disco
            foreach (var c in Critical)
            {
                if (string.IsNullOrEmpty(c)) continue;
                if (string.Equals(c.TrimEnd('\\'), p.TrimEnd('\\'), StringComparison.OrdinalIgnoreCase)) return true;
                if (Util.Under(c, p)) return true; // a pasta contém uma pasta crítica
            }
            return false;
        }

        public static bool IsSensitive(string p)
        {
            foreach (var s in Sensitive)
                if (!string.IsNullOrEmpty(s) && Util.Under(p, s)) return true;
            return false;
        }
    }

    static class Shell
    {
        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        struct SHFILEOPSTRUCT
        {
            public IntPtr hwnd;
            public uint wFunc;
            [MarshalAs(UnmanagedType.LPWStr)] public string pFrom;
            [MarshalAs(UnmanagedType.LPWStr)] public string pTo;
            public ushort fFlags;
            public bool fAnyOperationsAborted;
            public IntPtr hNameMappings;
            [MarshalAs(UnmanagedType.LPWStr)] public string lpszProgressTitle;
        }

        [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
        static extern int SHFileOperation(ref SHFILEOPSTRUCT op);

        [StructLayout(LayoutKind.Sequential)]
        struct SHQUERYRBINFO { public int cbSize; public long i64Size; public long i64NumItems; }

        [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
        static extern int SHQueryRecycleBin(string root, ref SHQUERYRBINFO info);

        [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
        static extern int SHEmptyRecycleBin(IntPtr hwnd, string root, uint flags);

        const ushort FOF_SILENT = 0x4, FOF_NOCONFIRMATION = 0x10, FOF_ALLOWUNDO = 0x40, FOF_NOERRORUI = 0x400, FOF_WANTNUKEWARNING = 0x4000;

        // Envia para a Lixeira. Se o arquivo for grande demais para a Lixeira, o Windows avisa antes de apagar.
        public static bool Recycle(string path)
        {
            var op = new SHFILEOPSTRUCT();
            op.wFunc = 3; // FO_DELETE
            op.pFrom = path + "\0\0";
            op.fFlags = (ushort)(FOF_ALLOWUNDO | FOF_NOCONFIRMATION | FOF_NOERRORUI | FOF_SILENT | FOF_WANTNUKEWARNING);
            int r = SHFileOperation(ref op);
            return r == 0 && !op.fAnyOperationsAborted && !File.Exists(path) && !Directory.Exists(path);
        }

        public static void QueryRecycleBin(out long size, out long count)
        {
            var info = new SHQUERYRBINFO();
            info.cbSize = Marshal.SizeOf(typeof(SHQUERYRBINFO));
            size = 0; count = 0;
            if (SHQueryRecycleBin(null, ref info) == 0) { size = info.i64Size; count = info.i64NumItems; }
        }

        public static void EmptyRecycleBin()
        {
            SHEmptyRecycleBin(IntPtr.Zero, null, 0x1 | 0x2 | 0x4); // sem confirmação/progresso/som (o programa já confirmou)
        }
    }

    // --------------------------------------------------------- gráfico resumo

    class CategoryChart : Control
    {
        public long[] Sizes = new long[Cats.Count];
        public int[] Counts = new int[Cats.Count];
        public long DiskTotal, DiskFree;
        public string DiskName = "", Caption = "";
        public event Action<int> CategoryClicked;
        readonly List<KeyValuePair<Rectangle, int>> hits = new List<KeyValuePair<Rectangle, int>>();
        int hover = -1;

        public CategoryChart()
        {
            SetStyle(ControlStyles.ResizeRedraw | ControlStyles.AllPaintingInWmPaint | ControlStyles.UserPaint | ControlStyles.OptimizedDoubleBuffer, true);
            BackColor = Color.White;
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            var g = e.Graphics;
            g.SmoothingMode = SmoothingMode.AntiAlias;
            g.TextRenderingHint = System.Drawing.Text.TextRenderingHint.ClearTypeGridFit;
            float s = g.DpiX / 96f;
            int pad = (int)(24 * s);
            int y = (int)(16 * s);
            int w = Width - 2 * pad;
            hits.Clear();
            var dark = Color.FromArgb(36, 41, 47);
            var gray = Color.FromArgb(101, 109, 118);
            using (var fTitle = new Font("Segoe UI Semibold", 12f))
            using (var f = new Font("Segoe UI", 10f))
            using (var fSmall = new Font("Segoe UI", 9f))
            using (var bDark = new SolidBrush(dark))
            using (var bGray = new SolidBrush(gray))
            using (var bTrack = new SolidBrush(Color.FromArgb(234, 238, 242)))
            {
                if (DiskTotal > 0)
                {
                    long used = DiskTotal - DiskFree;
                    g.DrawString("Disco " + DiskName, fTitle, bDark, pad, y);
                    y += (int)(30 * s);
                    var bar = new Rectangle(pad, y, w, (int)(22 * s));
                    FillRound(g, bTrack, bar, (int)(6 * s));
                    double ratio = (double)used / DiskTotal;
                    var col = ratio > 0.9 ? Color.FromArgb(218, 54, 51) : ratio > 0.75 ? Color.FromArgb(219, 143, 0) : Color.FromArgb(31, 111, 235);
                    using (var bu = new SolidBrush(col))
                        FillRound(g, bu, new Rectangle(bar.X, bar.Y, Math.Max((int)(bar.Width * ratio), (int)(12 * s)), bar.Height), (int)(6 * s));
                    y += bar.Height + (int)(6 * s);
                    string t = string.Format("{0} usados de {1}  ·  {2} livres ({3:0}% livre){4}", Util.Fmt(used), Util.Fmt(DiskTotal), Util.Fmt(DiskFree),
                        100.0 * DiskFree / DiskTotal, ratio > 0.9 ? "  —  disco quase cheio!" : "");
                    g.DrawString(t, f, bGray, pad, y);
                    y += (int)(36 * s);
                }

                long total = Sizes.Sum();
                if (total == 0)
                {
                    g.DrawString(string.IsNullOrEmpty(Caption) ? "Escolha um disco ou pasta lá em cima e clique em \"Analisar\"." : Caption, f, bGray, pad, y);
                    return;
                }

                g.DrawString("O que está ocupando espaço", fTitle, bDark, pad, y);
                y += (int)(26 * s);
                g.DrawString(Caption, fSmall, bGray, pad, y);
                y += (int)(28 * s);

                var order = Enumerable.Range(0, Cats.Count).Where(i => Counts[i] > 0).OrderByDescending(i => Sizes[i]).ToList();
                long max = Math.Max(1, Sizes.Max());
                int rowH = (int)(33 * s);
                int labelW = (int)(220 * s);
                int valW = (int)(270 * s);
                foreach (int i in order)
                {
                    var row = new Rectangle(pad - (int)(8 * s), y, w + (int)(16 * s), rowH - (int)(4 * s));
                    if (hover == i)
                        using (var bh = new SolidBrush(Color.FromArgb(243, 246, 250))) FillRound(g, bh, row, (int)(6 * s));
                    int cy = y + (rowH - (int)(4 * s)) / 2;
                    using (var bc = new SolidBrush(Cats.Colors[i]))
                    {
                        g.FillEllipse(bc, pad, cy - (int)(6 * s), (int)(12 * s), (int)(12 * s));
                        g.DrawString(Cats.Names[i], f, bDark, pad + (int)(20 * s), cy - (int)(10 * s));
                        var track = new Rectangle(pad + labelW, cy - (int)(7 * s), Math.Max(10, w - labelW - valW), (int)(14 * s));
                        FillRound(g, bTrack, track, (int)(7 * s));
                        int bw = Math.Max((int)(track.Width * (double)Sizes[i] / max), (int)(6 * s));
                        FillRound(g, bc, new Rectangle(track.X, track.Y, bw, track.Height), (int)(7 * s));
                    }
                    string v = string.Format("{0}  ·  {1} arq.  ·  {2:0.0}%", Util.Fmt(Sizes[i]), Util.N(Counts[i]), 100.0 * Sizes[i] / total);
                    var sz = g.MeasureString(v, f);
                    g.DrawString(v, f, bDark, pad + w - sz.Width, cy - (int)(10 * s));
                    hits.Add(new KeyValuePair<Rectangle, int>(row, i));
                    y += rowH;
                }
                y += (int)(8 * s);
                g.DrawString("Dica: clique em uma categoria para ver e limpar os arquivos dela.", fSmall, bGray, pad, y);
            }
        }

        static void FillRound(Graphics g, Brush b, Rectangle r, int rad)
        {
            if (r.Width <= 0 || r.Height <= 0) return;
            rad = Math.Min(rad, Math.Min(r.Width, r.Height) / 2);
            if (rad <= 0) { g.FillRectangle(b, r); return; }
            using (var p = new GraphicsPath())
            {
                int d = rad * 2;
                p.AddArc(r.X, r.Y, d, d, 180, 90);
                p.AddArc(r.Right - d, r.Y, d, d, 270, 90);
                p.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90);
                p.AddArc(r.X, r.Bottom - d, d, d, 90, 90);
                p.CloseFigure();
                g.FillPath(b, p);
            }
        }

        int HitTest(Point p)
        {
            foreach (var h in hits) if (h.Key.Contains(p)) return h.Value;
            return -1;
        }

        protected override void OnMouseMove(MouseEventArgs e)
        {
            base.OnMouseMove(e);
            int h = HitTest(e.Location);
            Cursor = h >= 0 ? Cursors.Hand : Cursors.Default;
            if (h != hover) { hover = h; Invalidate(); }
        }

        protected override void OnMouseLeave(EventArgs e)
        {
            base.OnMouseLeave(e);
            if (hover != -1) { hover = -1; Invalidate(); }
        }

        protected override void OnMouseClick(MouseEventArgs e)
        {
            base.OnMouseClick(e);
            int h = HitTest(e.Location);
            if (h >= 0 && CategoryClicked != null) CategoryClicked(h);
        }
    }

    class Target
    {
        public string Text, Path;
        public Target(string t, string p) { Text = t; Path = p; }
        public override string ToString() { return Text; }
    }

    class JunkLoc
    {
        public string Name, Path, Desc;
        public bool IsRecycleBin;
        public long Size = -1;
        public long Count;
    }

    // --------------------------------------------------------- janela principal

    class MainForm : Form
    {
        float S = 1f;
        ComboBox cbTarget;
        Button btnPick, btnScan, btnCancel;
        Label lblStatus;
        ProgressBar pb;
        TabControl tabs;
        TabPage tpSum, tpFiles, tpFolders, tpDups, tpJunk;
        CategoryChart chart;
        ComboBox cbCat, cbSize, cbAge;
        TextBox txtSearch;
        Label lblFolderFilter;
        LinkLabel lnkClearFolder;
        ListView lvFiles;
        Label lblFilesInfo;
        ListView lvFolders;
        ComboBox cbDepth;
        Label lblFoldersInfo;
        ComboBox cbDupMin;
        Button btnFindDups;
        ListView lvDups;
        Label lblDupsInfo;
        ListView lvJunk;
        Label lblJunkInfo;
        readonly System.Windows.Forms.Timer progressTimer = new System.Windows.Forms.Timer();
        readonly System.Windows.Forms.Timer searchTimer = new System.Windows.Forms.Timer();

        List<FileEntry> allFiles = new List<FileEntry>();
        Dictionary<string, DirStat> dirs = new Dictionary<string, DirStat>(StringComparer.OrdinalIgnoreCase);
        string scanRoot;
        List<FileEntry> filtered = new List<FileEntry>();
        int sortCol = 1;
        bool sortAsc = false;
        string folderFilter;
        CancellationTokenSource cts;
        Func<string> liveStatus;
        bool busy;
        bool junkLoaded;
        Scanner liveScanner;
        string liveRoot;

        static readonly long[] SizeValues = { 0, 1L << 20, 10L << 20, 100L << 20, 500L << 20, 1L << 30, 5L << 30 };
        static readonly string[] SizeNames = { "Qualquer tamanho", "Maior que 1 MB", "Maior que 10 MB", "Maior que 100 MB", "Maior que 500 MB", "Maior que 1 GB", "Maior que 5 GB" };
        static readonly int[] AgeMonths = { 0, 3, 6, 12, 24, 60 };
        static readonly string[] AgeNames = { "Qualquer data", "Sem mexer há 3 meses", "Sem mexer há 6 meses", "Sem mexer há 1 ano", "Sem mexer há 2 anos", "Sem mexer há 5 anos" };
        static readonly string[] FileColNames = { "Nome", "Tamanho", "Tipo", "Modificado em", "Pasta" };

        public MainForm()
        {
            using (var g = CreateGraphics()) S = g.DpiX / 96f;
            Text = "Limpa HD — análise e limpeza de disco";
            Font = new Font("Segoe UI", 9.75f);
            Size = new Size((int)(1180 * S), (int)(800 * S));
            MinimumSize = new Size((int)(900 * S), (int)(600 * S));
            StartPosition = FormStartPosition.CenterScreen;
            BackColor = Color.White;
            KeyPreview = true;
            Icon = MakeIcon();

            BuildUi();

            progressTimer.Interval = 250;
            progressTimer.Tick += delegate
            {
                if (liveStatus != null) lblStatus.Text = liveStatus();
                var sc = liveScanner;
                if (sc != null)
                {
                    // mostra as categorias se preenchendo enquanto analisa
                    chart.Sizes = (long[])sc.CatSizes.Clone();
                    chart.Counts = (int[])sc.CatCounts.Clone();
                    chart.Caption = string.Format("Analisando {0}...  já encontrei {1} em {2} arquivos (resultado parcial — aguarde terminar)",
                        liveRoot, Util.Fmt(sc.Bytes), Util.N(sc.FileCount));
                    chart.Invalidate();
                }
            };
            progressTimer.Start();
            searchTimer.Interval = 350;
            searchTimer.Tick += delegate { searchTimer.Stop(); ApplyFilter(); };

            cbTarget.SelectedIndexChanged += delegate { if (scanRoot == null) ShowDiskOf(); };
            LoadTargets();

            // Uso: LimpaHD.exe "C:\alguma\pasta" [--aba=N]  -> já começa analisando
            var args = Environment.GetCommandLineArgs().Skip(1).ToList();
            var pathArg = args.FirstOrDefault(a => !a.StartsWith("--"));
            var tabArg = args.FirstOrDefault(a => a.StartsWith("--aba="));
            if (pathArg == null && tabArg == null)
            {
                // sem argumentos: já começa analisando o disco principal
                Shown += delegate
                {
                    var t = cbTarget.SelectedItem as Target;
                    if (t != null) StartScan(t.Path);
                };
            }
            else
                Shown += async delegate
                {
                    if (pathArg != null) { SelectTargetPath(Path.GetFullPath(pathArg)); await StartScanAsync(Path.GetFullPath(pathArg)); }
                    int ti;
                    if (tabArg != null && int.TryParse(tabArg.Substring(6), out ti) && ti >= 0 && ti < tabs.TabCount) { tabs.SelectedIndex = ti; if (tabs.SelectedTab == tpDups) { cbDupMin.SelectedIndex = 0; FindDuplicates(); } }
                };
        }

        void ShowDiskOf()
        {
            var t = cbTarget.SelectedItem as Target;
            if (t != null) ShowDiskOfPath(t.Path);
        }

        void ShowDiskOfPath(string path)
        {
            try
            {
                var d = new DriveInfo(Util.Root(path));
                chart.DiskTotal = d.TotalSize; chart.DiskFree = d.AvailableFreeSpace; chart.DiskName = d.Name.TrimEnd('\\');
            }
            catch { chart.DiskTotal = 0; }
            chart.Invalidate();
        }

        int P(int v) { return (int)(v * S); }

        // ---------------------------------------------------------- montar a tela

        void BuildUi()
        {
            // Cabeçalho
            var header = new Panel { Dock = DockStyle.Top, Height = P(70), BackColor = Color.FromArgb(28, 45, 78) };
            var title = new Label { Text = "Limpa HD", Font = new Font("Segoe UI Semibold", 18f), ForeColor = Color.White, AutoSize = true, Location = new Point(P(16), P(6)) };
            var sub = new Label { Text = "Descubra o que ocupa espaço no seu disco e libere com segurança (tudo vai para a Lixeira).", ForeColor = Color.FromArgb(190, 205, 228), AutoSize = true, Location = new Point(P(19), P(43)) };
            header.Controls.Add(title);
            header.Controls.Add(sub);

            // Barra de ferramentas
            var tool = new FlowLayoutPanel { Dock = DockStyle.Top, AutoSize = true, Padding = new Padding(P(10), P(8), P(10), P(6)), BackColor = Color.FromArgb(246, 248, 250), WrapContents = false };
            tool.Controls.Add(Lbl("Analisar:"));
            cbTarget = new ComboBox { DropDownStyle = ComboBoxStyle.DropDownList, Width = P(430), Margin = new Padding(3, P(4), 3, 3) };
            tool.Controls.Add(cbTarget);
            btnPick = Btn("Escolher pasta...", delegate { PickFolder(); });
            tool.Controls.Add(btnPick);
            btnScan = Btn("▶  Analisar", delegate { var t = cbTarget.SelectedItem as Target; if (t != null) StartScan(t.Path); });
            btnScan.BackColor = Color.FromArgb(31, 136, 61); btnScan.ForeColor = Color.White; btnScan.FlatStyle = FlatStyle.Flat; btnScan.FlatAppearance.BorderSize = 0;
            btnScan.Font = new Font("Segoe UI Semibold", 9.75f);
            tool.Controls.Add(btnScan);
            btnCancel = Btn("Cancelar", delegate { if (cts != null) cts.Cancel(); });
            btnCancel.Enabled = false;
            tool.Controls.Add(btnCancel);

            // Barra de status
            var status = new Panel { Dock = DockStyle.Bottom, Height = P(30), BackColor = Color.FromArgb(246, 248, 250), Padding = new Padding(P(10), P(5), P(10), P(5)) };
            pb = new ProgressBar { Dock = DockStyle.Right, Width = P(180), Style = ProgressBarStyle.Marquee, Visible = false, MarqueeAnimationSpeed = 30 };
            lblStatus = new Label { Dock = DockStyle.Fill, Text = "Pronto. Escolha um disco ou pasta e clique em Analisar.", TextAlign = ContentAlignment.MiddleLeft, AutoEllipsis = false };
            status.Controls.Add(lblStatus);
            status.Controls.Add(pb);

            tabs = new TabControl { Dock = DockStyle.Fill, Padding = new Point(P(14), P(5)) };
            tpSum = new TabPage("  Resumo  ") { BackColor = Color.White };
            tpFiles = new TabPage("  Arquivos (grandes, por tipo, antigos)  ") { BackColor = Color.White };
            tpFolders = new TabPage("  Pastas maiores  ") { BackColor = Color.White };
            tpDups = new TabPage("  Duplicados  ") { BackColor = Color.White };
            tpJunk = new TabPage("  Lixo e temporários  ") { BackColor = Color.White };
            tabs.TabPages.AddRange(new[] { tpSum, tpFiles, tpFolders, tpDups, tpJunk });
            tabs.SelectedIndexChanged += delegate { if (tabs.SelectedTab == tpJunk && !junkLoaded) { junkLoaded = true; RefreshJunk(); } };

            BuildSummary();
            BuildFiles();
            BuildFolders();
            BuildDups();
            BuildJunk();

            Controls.Add(tabs);
            Controls.Add(status);
            Controls.Add(tool);
            Controls.Add(header);
        }

        Label Lbl(string t)
        {
            return new Label { Text = t, AutoSize = true, Margin = new Padding(P(6), P(8), 2, 0) };
        }

        Button Btn(string text, EventHandler h)
        {
            var b = new Button { Text = text, AutoSize = true, AutoSizeMode = AutoSizeMode.GrowAndShrink, Padding = new Padding(P(8), P(2), P(8), P(2)), Margin = new Padding(3), MinimumSize = new Size(0, P(30)), UseVisualStyleBackColor = true };
            b.Click += h;
            return b;
        }

        Button DangerBtn(string text, EventHandler h)
        {
            var b = Btn(text, h);
            b.ForeColor = Color.FromArgb(207, 34, 46);
            b.Font = new Font("Segoe UI Semibold", 9.75f);
            return b;
        }

        FlowLayoutPanel Bar(DockStyle dock)
        {
            return new FlowLayoutPanel { Dock = dock, AutoSize = true, Padding = new Padding(P(6), P(5), P(6), P(5)), WrapContents = true };
        }

        ListView MakeList(bool virt, bool checks)
        {
            var lv = new ListView { Dock = DockStyle.Fill, View = View.Details, FullRowSelect = true, HideSelection = false, VirtualMode = virt, CheckBoxes = checks, BorderStyle = BorderStyle.None };
            typeof(Control).GetProperty("DoubleBuffered", System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.NonPublic).SetValue(lv, true, null);
            return lv;
        }

        void BuildSummary()
        {
            chart = new CategoryChart { Dock = DockStyle.Fill };
            chart.CategoryClicked += delegate (int i) { ShowFiles(i, 0, 0, null); };
            var quick = Bar(DockStyle.Bottom);
            quick.BackColor = Color.FromArgb(246, 248, 250);
            quick.Controls.Add(Lbl("Atalhos:"));
            quick.Controls.Add(Btn("Maiores arquivos", delegate { ShowFiles(-1, 0, 0, null); }));
            quick.Controls.Add(Btn("Arquivos com mais de 1 GB", delegate { ShowFiles(-1, 5, 0, null); }));
            quick.Controls.Add(Btn("Vídeos", delegate { ShowFiles((int)Cat.Videos, 0, 0, null); }));
            quick.Controls.Add(Btn("Instaladores antigos", delegate { ShowFiles((int)Cat.Programas, 0, 2, null); }));
            quick.Controls.Add(Btn("Pastas maiores", delegate { tabs.SelectedTab = tpFolders; }));
            quick.Controls.Add(Btn("Procurar duplicados", delegate { tabs.SelectedTab = tpDups; }));
            quick.Controls.Add(Btn("Limpar temporários", delegate { tabs.SelectedTab = tpJunk; }));
            quick.Controls.Add(Btn("Analisar Downloads", delegate { SelectTargetPath(Util.Downloads()); StartScan(Util.Downloads()); }));
            tpSum.Controls.Add(chart);
            tpSum.Controls.Add(quick);
        }

        void BuildFiles()
        {
            var filters = Bar(DockStyle.Top);
            filters.WrapContents = true;
            cbCat = new ComboBox { DropDownStyle = ComboBoxStyle.DropDownList, Width = P(190), Margin = new Padding(3, P(4), 3, 3) };
            cbCat.Items.Add("Todos os tipos");
            cbCat.Items.AddRange(Cats.Names);
            cbCat.SelectedIndex = 0;
            cbSize = new ComboBox { DropDownStyle = ComboBoxStyle.DropDownList, Width = P(150), Margin = new Padding(3, P(4), 3, 3) };
            cbSize.Items.AddRange(SizeNames);
            cbSize.SelectedIndex = 0;
            cbAge = new ComboBox { DropDownStyle = ComboBoxStyle.DropDownList, Width = P(170), Margin = new Padding(3, P(4), 3, 3) };
            cbAge.Items.AddRange(AgeNames);
            cbAge.SelectedIndex = 0;
            txtSearch = new TextBox { Width = P(170), Margin = new Padding(3, P(5), 3, 3) };
            lblFolderFilter = new Label { AutoSize = true, Margin = new Padding(P(10), P(8), 0, 0), ForeColor = Color.FromArgb(9, 105, 218), Visible = false };
            lnkClearFolder = new LinkLabel { Text = "(ver todas as pastas)", AutoSize = true, Margin = new Padding(2, P(8), 0, 0), Visible = false };
            lnkClearFolder.LinkClicked += delegate { folderFilter = null; ApplyFilter(); };
            filters.Controls.Add(Lbl("Tipo:")); filters.Controls.Add(cbCat);
            filters.Controls.Add(Lbl("Tamanho:")); filters.Controls.Add(cbSize);
            filters.Controls.Add(Lbl("Idade:")); filters.Controls.Add(cbAge);
            filters.Controls.Add(Lbl("Buscar nome:")); filters.Controls.Add(txtSearch);
            filters.Controls.Add(lblFolderFilter); filters.Controls.Add(lnkClearFolder);
            cbCat.SelectedIndexChanged += delegate { ApplyFilter(); };
            cbSize.SelectedIndexChanged += delegate { ApplyFilter(); };
            cbAge.SelectedIndexChanged += delegate { ApplyFilter(); };
            txtSearch.TextChanged += delegate { searchTimer.Stop(); searchTimer.Start(); };

            lvFiles = MakeList(true, false);
            int[] widths = { 300, 95, 150, 115, 420 };
            for (int i = 0; i < FileColNames.Length; i++)
                lvFiles.Columns.Add(FileColNames[i], P(widths[i]), i == 1 ? HorizontalAlignment.Right : HorizontalAlignment.Left);
            lvFiles.RetrieveVirtualItem += LvFiles_Retrieve;
            lvFiles.ColumnClick += delegate (object s, ColumnClickEventArgs e)
            {
                if (sortCol == e.Column) sortAsc = !sortAsc;
                else { sortCol = e.Column; sortAsc = e.Column == 0 || e.Column == 2 || e.Column == 4; }
                ApplyFilter();
            };
            lvFiles.SelectedIndexChanged += delegate { UpdateFilesInfo(); };
            lvFiles.VirtualItemsSelectionRangeChanged += delegate { UpdateFilesInfo(); };
            lvFiles.DoubleClick += delegate { OpenItems(SelFiles().Select(f => f.Path).ToList()); };
            lvFiles.KeyDown += delegate (object s, KeyEventArgs e)
            {
                if (e.KeyCode == Keys.Delete) { RecycleSelectedFiles(); e.Handled = true; }
                else if (e.KeyCode == Keys.Enter) { OpenItems(SelFiles().Select(f => f.Path).ToList()); e.Handled = true; }
                else if (e.Control && e.KeyCode == Keys.A) { SelectAllVirtual(lvFiles); e.Handled = true; }
                else if (e.Control && e.KeyCode == Keys.C) { CopyPaths(SelFiles().Select(f => f.Path)); e.Handled = true; }
            };
            var cm = new ContextMenuStrip();
            cm.Items.Add("Abrir", null, delegate { OpenItems(SelFiles().Select(f => f.Path).ToList()); });
            cm.Items.Add("Mostrar no Explorer", null, delegate { var f = SelFiles().FirstOrDefault(); if (f != null) Util.ShowInExplorer(f.Path); });
            cm.Items.Add("Ver só os arquivos desta pasta", null, delegate { var f = SelFiles().FirstOrDefault(); if (f != null) { folderFilter = f.Folder; ApplyFilter(); } });
            cm.Items.Add(new ToolStripSeparator());
            cm.Items.Add("Mover para...", null, delegate { MoveSelectedFiles(); });
            cm.Items.Add("Enviar para a Lixeira (Del)", null, delegate { RecycleSelectedFiles(); });
            cm.Items.Add(new ToolStripSeparator());
            cm.Items.Add("Copiar caminho (Ctrl+C)", null, delegate { CopyPaths(SelFiles().Select(f => f.Path)); });
            cm.Items.Add("Selecionar tudo (Ctrl+A)", null, delegate { SelectAllVirtual(lvFiles); });
            lvFiles.ContextMenuStrip = cm;

            var actions = Bar(DockStyle.Bottom);
            actions.BackColor = Color.FromArgb(246, 248, 250);
            actions.Controls.Add(Btn("Abrir", delegate { OpenItems(SelFiles().Select(f => f.Path).ToList()); }));
            actions.Controls.Add(Btn("Mostrar no Explorer", delegate { var f = SelFiles().FirstOrDefault(); if (f != null) Util.ShowInExplorer(f.Path); else Hint(); }));
            actions.Controls.Add(Btn("Mover para...", delegate { MoveSelectedFiles(); }));
            actions.Controls.Add(DangerBtn("🗑  Enviar para a Lixeira", delegate { RecycleSelectedFiles(); }));
            actions.Controls.Add(Btn("Copiar caminho", delegate { CopyPaths(SelFiles().Select(f => f.Path)); }));
            actions.Controls.Add(Btn("Selecionar tudo", delegate { SelectAllVirtual(lvFiles); lvFiles.Focus(); }));
            actions.Controls.Add(Btn("Exportar lista (CSV)", delegate { ExportFilesCsv(); }));
            lblFilesInfo = new Label { Dock = DockStyle.Bottom, Height = P(26), TextAlign = ContentAlignment.MiddleLeft, Padding = new Padding(P(8), 0, 0, 0), ForeColor = Color.FromArgb(87, 96, 106) };

            tpFiles.Controls.Add(lvFiles);
            tpFiles.Controls.Add(filters);
            tpFiles.Controls.Add(lblFilesInfo);
            tpFiles.Controls.Add(actions);
        }

        void BuildFolders()
        {
            var top = Bar(DockStyle.Top);
            cbDepth = new ComboBox { DropDownStyle = ComboBoxStyle.DropDownList, Width = P(200), Margin = new Padding(3, P(4), 3, 3) };
            cbDepth.Items.AddRange(new object[] { "Todas as subpastas", "Só o 1º nível", "Até o 2º nível", "Até o 3º nível" });
            cbDepth.SelectedIndex = 0;
            cbDepth.SelectedIndexChanged += delegate { FillFolders(); };
            top.Controls.Add(Lbl("Mostrar:"));
            top.Controls.Add(cbDepth);
            top.Controls.Add(Lbl("As 500 pastas que mais ocupam espaço. Duplo clique abre a pasta."));

            lvFolders = MakeList(false, false);
            lvFolders.Columns.Add("Pasta", P(620));
            lvFolders.Columns.Add("Tamanho", P(100), HorizontalAlignment.Right);
            lvFolders.Columns.Add("Arquivos", P(90), HorizontalAlignment.Right);
            lvFolders.Columns.Add("% da análise", P(100), HorizontalAlignment.Right);
            lvFolders.DoubleClick += delegate { var p = SelFolder(); if (p != null) Util.ShowInExplorer(p); };
            lvFolders.KeyDown += delegate (object s, KeyEventArgs e) { if (e.KeyCode == Keys.Delete) RecycleSelectedFolder(); };

            var actions = Bar(DockStyle.Bottom);
            actions.BackColor = Color.FromArgb(246, 248, 250);
            actions.Controls.Add(Btn("Abrir no Explorer", delegate { var p = SelFolder(); if (p != null) Util.ShowInExplorer(p); else Hint(); }));
            actions.Controls.Add(Btn("Ver arquivos desta pasta", delegate { var p = SelFolder(); if (p != null) ShowFiles(-1, 0, 0, p); else Hint(); }));
            actions.Controls.Add(Btn("Analisar só esta pasta", delegate { var p = SelFolder(); if (p != null) { SelectTargetPath(p); StartScan(p); } else Hint(); }));
            actions.Controls.Add(Btn("Mover para...", delegate { MoveSelectedFolder(); }));
            actions.Controls.Add(DangerBtn("🗑  Enviar pasta para a Lixeira", delegate { RecycleSelectedFolder(); }));
            actions.Controls.Add(Btn("Copiar caminho", delegate { var p = SelFolder(); if (p != null) CopyPaths(new[] { p }); }));
            actions.Controls.Add(Btn("Exportar lista (CSV)", delegate { ExportFoldersCsv(); }));
            lblFoldersInfo = new Label { Dock = DockStyle.Bottom, Height = P(26), TextAlign = ContentAlignment.MiddleLeft, Padding = new Padding(P(8), 0, 0, 0), ForeColor = Color.FromArgb(87, 96, 106) };

            tpFolders.Controls.Add(lvFolders);
            tpFolders.Controls.Add(top);
            tpFolders.Controls.Add(lblFoldersInfo);
            tpFolders.Controls.Add(actions);
        }

        void BuildDups()
        {
            var top = Bar(DockStyle.Top);
            cbDupMin = new ComboBox { DropDownStyle = ComboBoxStyle.DropDownList, Width = P(150), Margin = new Padding(3, P(4), 3, 3) };
            cbDupMin.Items.AddRange(new object[] { "Maiores que 100 KB", "Maiores que 1 MB", "Maiores que 10 MB", "Maiores que 100 MB" });
            cbDupMin.SelectedIndex = 1;
            top.Controls.Add(Lbl("Procurar arquivos repetidos:"));
            top.Controls.Add(cbDupMin);
            btnFindDups = Btn("🔍  Procurar duplicados", delegate { FindDuplicates(); });
            top.Controls.Add(btnFindDups);
            top.Controls.Add(Lbl("Compara o conteúdo real (MD5), não só o nome."));

            lvDups = MakeList(false, true);
            lvDups.Columns.Add("Nome", P(300));
            lvDups.Columns.Add("Tamanho", P(95), HorizontalAlignment.Right);
            lvDups.Columns.Add("Modificado em", P(115));
            lvDups.Columns.Add("Pasta", P(480));
            lvDups.ShowGroups = true;
            lvDups.ItemChecked += delegate { UpdateDupsInfo(); };
            lvDups.DoubleClick += delegate { if (lvDups.SelectedItems.Count > 0) Util.ShowInExplorer(((FileEntry)lvDups.SelectedItems[0].Tag).Path); };

            var actions = Bar(DockStyle.Bottom);
            actions.BackColor = Color.FromArgb(246, 248, 250);
            actions.Controls.Add(Btn("✔  Marcar cópias (manter 1 de cada)", delegate { MarkDupCopies(); }));
            actions.Controls.Add(Btn("Desmarcar tudo", delegate { lvDups.BeginUpdate(); foreach (ListViewItem it in lvDups.Items) it.Checked = false; lvDups.EndUpdate(); }));
            actions.Controls.Add(Btn("Abrir", delegate { OpenItems(lvDups.SelectedItems.Cast<ListViewItem>().Select(i => ((FileEntry)i.Tag).Path).ToList()); }));
            actions.Controls.Add(Btn("Mostrar no Explorer", delegate { if (lvDups.SelectedItems.Count > 0) Util.ShowInExplorer(((FileEntry)lvDups.SelectedItems[0].Tag).Path); else Hint(); }));
            actions.Controls.Add(DangerBtn("🗑  Enviar marcados para a Lixeira", delegate { RecycleCheckedDups(); }));
            lblDupsInfo = new Label { Dock = DockStyle.Bottom, Height = P(26), TextAlign = ContentAlignment.MiddleLeft, Padding = new Padding(P(8), 0, 0, 0), ForeColor = Color.FromArgb(87, 96, 106), Text = "Faça uma análise primeiro e depois clique em \"Procurar duplicados\"." };

            tpDups.Controls.Add(lvDups);
            tpDups.Controls.Add(top);
            tpDups.Controls.Add(lblDupsInfo);
            tpDups.Controls.Add(actions);
        }

        void BuildJunk()
        {
            var top = Bar(DockStyle.Top);
            top.Controls.Add(Lbl("Locais que costumam acumular lixo. Marque o que quer limpar — arquivos em uso são pulados automaticamente."));

            lvJunk = MakeList(false, true);
            lvJunk.Columns.Add("Local", P(280));
            lvJunk.Columns.Add("Tamanho", P(100), HorizontalAlignment.Right);
            lvJunk.Columns.Add("Itens", P(80), HorizontalAlignment.Right);
            lvJunk.Columns.Add("O que é", P(560));
            lvJunk.DoubleClick += delegate { OpenJunkFolder(); };

            var actions = Bar(DockStyle.Bottom);
            actions.BackColor = Color.FromArgb(246, 248, 250);
            actions.Controls.Add(Btn("↻  Recalcular", delegate { RefreshJunk(); }));
            actions.Controls.Add(DangerBtn("🧹  Limpar marcados", delegate { CleanJunk(); }));
            actions.Controls.Add(Btn("Abrir pasta", delegate { OpenJunkFolder(); }));
            actions.Controls.Add(Btn("Limpeza de Disco do Windows", delegate { Util.OpenUrl("cleanmgr.exe"); }));
            actions.Controls.Add(Btn("Armazenamento do Windows", delegate { Util.OpenUrl("ms-settings:storagesense"); }));
            actions.Controls.Add(Btn("Desinstalar programas", delegate { Util.OpenUrl("ms-settings:appsfeatures"); }));
            lblJunkInfo = new Label { Dock = DockStyle.Bottom, Height = P(26), TextAlign = ContentAlignment.MiddleLeft, Padding = new Padding(P(8), 0, 0, 0), ForeColor = Color.FromArgb(87, 96, 106) };

            tpJunk.Controls.Add(lvJunk);
            tpJunk.Controls.Add(top);
            tpJunk.Controls.Add(lblJunkInfo);
            tpJunk.Controls.Add(actions);
        }

        // ------------------------------------------------------------- alvos

        void LoadTargets()
        {
            cbTarget.Items.Clear();
            DriveInfo[] drives;
            try { drives = DriveInfo.GetDrives(); } catch { drives = new DriveInfo[0]; }
            foreach (var d in drives)
            {
                // Um disco travado (pendrive com defeito, unidade desconectada) pode não responder nunca:
                // consulta cada um numa thread separada e ignora o que não responder em 2 segundos.
                Target found = null;
                var drive = d;
                var t = new System.Threading.Thread(() =>
                {
                    try
                    {
                        if (drive.DriveType != DriveType.Fixed && drive.DriveType != DriveType.Removable) return;
                        if (!drive.IsReady) return;
                        string label = string.IsNullOrEmpty(drive.VolumeLabel) ? (drive.DriveType == DriveType.Removable ? "Removível" : "Disco local") : drive.VolumeLabel;
                        found = new Target(string.Format("Disco {0}  ({1})  —  {2} livres de {3}", drive.Name.TrimEnd('\\'), label, Util.Fmt(drive.AvailableFreeSpace), Util.Fmt(drive.TotalSize)), drive.RootDirectory.FullName);
                    }
                    catch { }
                });
                t.IsBackground = true;
                t.Start();
                if (t.Join(2000) && found != null) cbTarget.Items.Add(found);
            }
            string home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
            cbTarget.Items.Add(new Target("Minha pasta de usuário  (" + home + ")", home));
            cbTarget.Items.Add(new Target("Downloads", Util.Downloads()));
            cbTarget.Items.Add(new Target("Documentos", Environment.GetFolderPath(Environment.SpecialFolder.MyDocuments)));
            cbTarget.Items.Add(new Target("Imagens", Environment.GetFolderPath(Environment.SpecialFolder.MyPictures)));
            cbTarget.Items.Add(new Target("Vídeos", Environment.GetFolderPath(Environment.SpecialFolder.MyVideos)));
            cbTarget.Items.Add(new Target("Área de Trabalho", Environment.GetFolderPath(Environment.SpecialFolder.DesktopDirectory)));
            if (cbTarget.Items.Count > 0) cbTarget.SelectedIndex = 0;
        }

        void SelectTargetPath(string path)
        {
            foreach (Target t in cbTarget.Items)
                if (string.Equals(t.Path.TrimEnd('\\'), path.TrimEnd('\\'), StringComparison.OrdinalIgnoreCase)) { cbTarget.SelectedItem = t; return; }
            var nt = new Target("Pasta: " + path, path);
            cbTarget.Items.Add(nt);
            cbTarget.SelectedItem = nt;
        }

        void PickFolder()
        {
            using (var dlg = new FolderBrowserDialog())
            {
                dlg.Description = "Escolha a pasta que você quer analisar";
                dlg.ShowNewFolderButton = false;
                if (dlg.ShowDialog(this) == DialogResult.OK) SelectTargetPath(dlg.SelectedPath);
            }
        }

        // -------------------------------------------------------------- análise

        void SetBusy(bool b)
        {
            busy = b;
            pb.Visible = b;
            btnScan.Enabled = !b;
            btnPick.Enabled = !b;
            cbTarget.Enabled = !b;
            btnCancel.Enabled = b && cts != null;
            tabs.Enabled = !b;
            if (!b) { liveStatus = null; cts = null; }
            Cursor = b ? Cursors.AppStarting : Cursors.Default;
        }

        async void StartScan(string path) { await StartScanAsync(path); }

        async Task StartScanAsync(string path)
        {
            if (busy) return;
            if (!Directory.Exists(path)) { MessageBox.Show(this, "Pasta não encontrada:\n" + path, "Limpa HD", MessageBoxButtons.OK, MessageBoxIcon.Warning); return; }
            var scanner = new Scanner();
            cts = new CancellationTokenSource();
            var token = cts.Token;
            var start = DateTime.Now;
            liveStatus = () => string.Format("Analisando...  {0} arquivos  ·  {1}  ·  {2}", Util.N(scanner.FileCount), Util.Fmt(scanner.Bytes), Util.Shorten(scanner.Current, 90));
            SetBusy(true);
            tabs.SelectedTab = tpSum;
            liveRoot = path;
            liveScanner = scanner;
            ShowDiskOfPath(path);
            ScanResult r = null;
            string end = null;
            try { r = await Task.Run(() => scanner.Run(path, token)); }
            catch (OperationCanceledException) { end = "Análise cancelada. Clique em Analisar para começar de novo."; }
            catch (Exception ex) { end = "Erro na análise: " + ex.Message; }
            liveScanner = null;
            SetBusy(false);
            if (r == null) { lblStatus.Text = end; if (scanRoot == null) chart.Caption = ""; UpdateSummary(); return; }

            allFiles = r.Files;
            dirs = r.Dirs;
            scanRoot = r.Root;
            folderFilter = null;
            lvDups.Items.Clear(); lvDups.Groups.Clear();
            lblDupsInfo.Text = "Clique em \"Procurar duplicados\" para encontrar arquivos repetidos nesta análise.";
            var took = DateTime.Now - start;
            lblStatus.Text = string.Format("Análise de {0} concluída em {1}: {2} arquivos, {3}.{4}", scanRoot,
                took.TotalMinutes >= 1 ? string.Format("{0}min {1}s", (int)took.TotalMinutes, took.Seconds) : string.Format("{0:0.0}s", took.TotalSeconds),
                Util.N(allFiles.Count), Util.Fmt(allFiles.Sum(f => f.Size)),
                r.Errors > 0 ? string.Format("  ({0} pastas sem permissão de acesso foram puladas — normal em pastas do sistema)", Util.N(r.Errors)) : "");
            RefreshAll();
            tabs.SelectedTab = tpSum;
        }

        void RefreshAll()
        {
            UpdateSummary();
            ApplyFilter();
            FillFolders();
        }

        void UpdateSummary()
        {
            var sizes = new long[Cats.Count];
            var counts = new int[Cats.Count];
            foreach (var f in allFiles) { sizes[(int)f.Cat] += f.Size; counts[(int)f.Cat]++; }
            chart.Sizes = sizes;
            chart.Counts = counts;
            if (scanRoot != null)
            {
                chart.Caption = string.Format("Em {0}: {1} em {2} arquivos", scanRoot, Util.Fmt(sizes.Sum()), Util.N(allFiles.Count));
                try
                {
                    var d = new DriveInfo(Util.Root(scanRoot));
                    chart.DiskTotal = d.TotalSize; chart.DiskFree = d.AvailableFreeSpace; chart.DiskName = d.Name.TrimEnd('\\');
                }
                catch { chart.DiskTotal = 0; }
            }
            chart.Invalidate();
        }

        // -------------------------------------------------------- aba arquivos

        void ShowFiles(int cat, int sizeIdx, int ageIdx, string folder)
        {
            if (allFiles.Count == 0 && scanRoot == null) { MessageBox.Show(this, "Faça uma análise primeiro: escolha um disco ou pasta e clique em Analisar.", "Limpa HD"); return; }
            folderFilter = folder;
            txtSearch.Text = "";
            searchTimer.Stop();
            sortCol = 1; sortAsc = false;
            cbCat.SelectedIndex = cat + 1;
            cbSize.SelectedIndex = sizeIdx;
            cbAge.SelectedIndex = ageIdx;
            ApplyFilter();
            tabs.SelectedTab = tpFiles;
            lvFiles.Focus();
        }

        void ApplyFilter()
        {
            int cat = cbCat.SelectedIndex - 1;
            long min = SizeValues[Math.Max(0, cbSize.SelectedIndex)];
            int months = AgeMonths[Math.Max(0, cbAge.SelectedIndex)];
            DateTime before = months > 0 ? DateTime.Now.AddMonths(-months) : DateTime.MaxValue;
            string q = txtSearch.Text.Trim();
            string pre = folderFilter == null ? null : Util.Slash(folderFilter);

            var list = new List<FileEntry>();
            foreach (var f in allFiles)
            {
                if (cat >= 0 && (int)f.Cat != cat) continue;
                if (f.Size < min) continue;
                if (f.Modified > before) continue;
                if (pre != null && !f.Path.StartsWith(pre, StringComparison.OrdinalIgnoreCase)) continue;
                if (q.Length > 0 && f.Name.IndexOf(q, StringComparison.OrdinalIgnoreCase) < 0) continue;
                list.Add(f);
            }
            Comparison<FileEntry> cmp;
            switch (sortCol)
            {
                case 0: cmp = (a, b) => string.Compare(a.Name, b.Name, StringComparison.OrdinalIgnoreCase); break;
                case 2: cmp = (a, b) => ((int)a.Cat).CompareTo((int)b.Cat); break;
                case 3: cmp = (a, b) => a.Modified.CompareTo(b.Modified); break;
                case 4: cmp = (a, b) => string.Compare(a.Path, b.Path, StringComparison.OrdinalIgnoreCase); break;
                default: cmp = (a, b) => a.Size.CompareTo(b.Size); break;
            }
            if (!sortAsc) { var c0 = cmp; cmp = (a, b) => c0(b, a); }
            list.Sort(cmp);

            lvFiles.SelectedIndices.Clear();
            filtered = list;
            lvFiles.VirtualListSize = filtered.Count;
            for (int i = 0; i < lvFiles.Columns.Count; i++)
                lvFiles.Columns[i].Text = FileColNames[i] + (i == sortCol ? (sortAsc ? "  ▲" : "  ▼") : "");
            if (filtered.Count > 0) lvFiles.EnsureVisible(0);
            lvFiles.Invalidate();

            lblFolderFilter.Visible = lnkClearFolder.Visible = folderFilter != null;
            if (folderFilter != null) lblFolderFilter.Text = "Pasta: " + Util.Shorten(folderFilter, 60);
            UpdateFilesInfo();
        }

        void LvFiles_Retrieve(object sender, RetrieveVirtualItemEventArgs e)
        {
            if (e.ItemIndex >= filtered.Count) { e.Item = new ListViewItem(""); for (int i = 0; i < 4; i++) e.Item.SubItems.Add(""); return; }
            var f = filtered[e.ItemIndex];
            var it = new ListViewItem(f.Name);
            it.SubItems.Add(Util.Fmt(f.Size));
            it.SubItems.Add(Cats.Names[(int)f.Cat]);
            it.SubItems.Add(f.Modified.ToString("dd/MM/yyyy"));
            it.SubItems.Add(f.Folder);
            e.Item = it;
        }

        List<FileEntry> SelFiles()
        {
            var r = new List<FileEntry>();
            foreach (int i in lvFiles.SelectedIndices) if (i < filtered.Count) r.Add(filtered[i]);
            return r;
        }

        void UpdateFilesInfo()
        {
            long tot = 0;
            foreach (var f in filtered) tot += f.Size;
            string t = string.Format("{0} arquivos na lista  ·  {1}", Util.N(filtered.Count), Util.Fmt(tot));
            int n = lvFiles.SelectedIndices.Count;
            if (n > 0)
            {
                long st = 0;
                foreach (int i in lvFiles.SelectedIndices) if (i < filtered.Count) st += filtered[i].Size;
                t += string.Format("        Selecionados: {0} ({1})", Util.N(n), Util.Fmt(st));
            }
            t += "        Dica: Ctrl/Shift + clique seleciona vários · Del envia para a Lixeira · clique no título da coluna para ordenar";
            lblFilesInfo.Text = t;
        }

        [StructLayout(LayoutKind.Sequential)]
        struct LVITEM { public uint mask; public int iItem, iSubItem; public uint state, stateMask; public IntPtr pszText; public int cchTextMax, iImage; public IntPtr lParam; public int iIndent, iGroupId; public uint cColumns; public IntPtr puColumns; public IntPtr piColFmt; public int iGroup; }
        [DllImport("user32.dll")]
        static extern IntPtr SendMessage(IntPtr hWnd, int msg, IntPtr wParam, ref LVITEM lParam);

        void SelectAllVirtual(ListView lv)
        {
            var item = new LVITEM { mask = 8, state = 2, stateMask = 2 }; // LVIF_STATE, LVIS_SELECTED
            SendMessage(lv.Handle, 0x1000 + 43, new IntPtr(-1), ref item); // LVM_SETITEMSTATE em todos
            UpdateFilesInfo();
        }

        // -------------------------------------------------------- aba pastas

        void FillFolders()
        {
            lvFolders.BeginUpdate();
            lvFolders.Items.Clear();
            if (scanRoot != null)
            {
                int maxDepth = cbDepth.SelectedIndex; // 0 = todas
                string rootSlash = Util.Slash(scanRoot);
                long total = Math.Max(1, allFiles.Sum(f => f.Size));
                var top = dirs.Where(kv =>
                {
                    if (kv.Value.Size <= 0) return false;
                    if (!kv.Key.StartsWith(rootSlash, StringComparison.OrdinalIgnoreCase) || kv.Key.Length <= rootSlash.Length) return false;
                    if (maxDepth == 0) return true;
                    int depth = kv.Key.Substring(rootSlash.Length).Count(c => c == '\\') + 1;
                    return depth <= maxDepth;
                }).OrderByDescending(kv => kv.Value.Size);
                var shown = new Dictionary<string, long>(StringComparer.OrdinalIgnoreCase);
                int hidden = 0;
                foreach (var kv in top)
                {
                    if (lvFolders.Items.Count >= 500) break;
                    // evita repetir a mesma pasta grande em vários níveis (ex.: Jogo > game > Data > ...):
                    // se a subpasta tem quase todo o tamanho da pasta de cima já listada, não mostra de novo
                    string parent = Util.Parent(kv.Key);
                    long ps;
                    if (parent != null && shown.TryGetValue(parent, out ps) && kv.Value.Size >= ps * 0.9)
                    {
                        shown[kv.Key] = kv.Value.Size; // registra para a regra valer também nos níveis abaixo
                        hidden++;
                        continue;
                    }
                    shown[kv.Key] = kv.Value.Size;
                    var it = new ListViewItem(kv.Key);
                    it.SubItems.Add(Util.Fmt(kv.Value.Size));
                    it.SubItems.Add(Util.N(kv.Value.Files));
                    it.SubItems.Add((100.0 * kv.Value.Size / total).ToString("0.0", Util.PT) + "%");
                    it.Tag = kv.Key;
                    lvFolders.Items.Add(it);
                }
                lblFoldersInfo.Text = string.Format("{0} pastas analisadas em {1}. O tamanho de cada pasta já inclui tudo o que tem dentro dela.{2} Dica: \"Ver arquivos desta pasta\" mostra o que tem dentro.",
                    Util.N(dirs.Count), scanRoot, hidden > 0 ? " Subpastas que repetiam a pasta de cima foram escondidas." : "");
            }
            lvFolders.EndUpdate();
        }

        string SelFolder()
        {
            return lvFolders.SelectedItems.Count > 0 ? (string)lvFolders.SelectedItems[0].Tag : null;
        }

        // ----------------------------------------------------------- ações

        void Hint()
        {
            MessageBox.Show(this, "Selecione um item na lista primeiro.", "Limpa HD", MessageBoxButtons.OK, MessageBoxIcon.Information);
        }

        void OpenItems(List<string> paths)
        {
            if (paths.Count == 0) { Hint(); return; }
            if (paths.Count > 5 && MessageBox.Show(this, "Abrir " + paths.Count + " arquivos de uma vez?", "Limpa HD", MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;
            foreach (var p in paths) Util.OpenUrl(p);
        }

        void CopyPaths(IEnumerable<string> paths)
        {
            var t = string.Join(Environment.NewLine, paths);
            if (t.Length == 0) { Hint(); return; }
            try { Clipboard.SetText(t); lblStatus.Text = "Caminho copiado para a área de transferência."; } catch { }
        }

        Task RunWorker(string msg, Action work)
        {
            var tcs = new TaskCompletionSource<bool>();
            var t = new Thread(() =>
            {
                try { work(); tcs.SetResult(true); }
                catch (Exception ex) { tcs.SetException(ex); }
            });
            t.SetApartmentState(ApartmentState.STA);
            t.IsBackground = true;
            liveStatus = () => msg;
            SetBusy(true);
            t.Start();
            return tcs.Task;
        }

        async Task<List<FileEntry>> RecycleFiles(List<FileEntry> list)
        {
            var done = new List<FileEntry>();
            if (list.Count == 0) { Hint(); return done; }
            var blocked = list.Where(f => Safety.IsBlockedFile(f.Path)).ToList();
            if (blocked.Count > 0)
            {
                MessageBox.Show(this, string.Format("{0} arquivo(s) do sistema foram ignorados por segurança (ex.: {1}).\nO Windows precisa deles para funcionar.", blocked.Count, blocked[0].Name),
                    "Limpa HD", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                list = list.Except(blocked).ToList();
                if (list.Count == 0) return done;
            }
            long total = list.Sum(f => f.Size);
            var sb = new StringBuilder();
            sb.AppendFormat("Enviar {0} arquivo(s) ({1}) para a Lixeira?\n\n", Util.N(list.Count), Util.Fmt(total));
            foreach (var f in list.Take(8)) sb.AppendLine("•  " + f.Name + "  (" + Util.Fmt(f.Size) + ")");
            if (list.Count > 8) sb.AppendLine("•  ... e mais " + Util.N(list.Count - 8));
            sb.AppendLine();
            sb.AppendLine("Você pode restaurar pela Lixeira se mudar de ideia. O espaço só é liberado de verdade quando você esvaziar a Lixeira.");
            if (list.Any(f => Safety.IsSensitive(f.Path)))
                sb.AppendLine("\n⚠ ATENÇÃO: alguns arquivos estão em pastas de programas (Program Files / AppData / ProgramData). Apagá-los pode estragar programas instalados. Para remover programas use \"Desinstalar programas\".");
            if (MessageBox.Show(this, sb.ToString(), "Confirmar — enviar para a Lixeira", MessageBoxButtons.YesNo, MessageBoxIcon.Question, MessageBoxDefaultButton.Button2) != DialogResult.Yes) return done;

            int failed = 0;
            int idx = 0;
            await RunWorker("Enviando para a Lixeira...", () =>
            {
                foreach (var f in list)
                {
                    idx++;
                    var cur = idx;
                    liveStatus = () => string.Format("Enviando para a Lixeira... {0} de {1}", Util.N(cur), Util.N(list.Count));
                    bool ok = false;
                    try { ok = Shell.Recycle(f.Path); } catch { }
                    if (ok) done.Add(f); else failed++;
                }
            }).ContinueWith(t => { }, TaskScheduler.FromCurrentSynchronizationContext());
            SetBusy(false);
            RemoveEntries(done);
            lblStatus.Text = string.Format("{0} arquivo(s) enviados para a Lixeira ({1}).{2}", Util.N(done.Count), Util.Fmt(done.Sum(f => f.Size)),
                failed > 0 ? string.Format(" {0} não puderam ser removidos (em uso ou sem permissão).", failed) : "");
            return done;
        }

        async void RecycleSelectedFiles()
        {
            await RecycleFiles(SelFiles());
        }

        async void RecycleSelectedFolder()
        {
            string p = SelFolder();
            if (p == null) { Hint(); return; }
            if (Safety.IsBlockedDir(p))
            {
                MessageBox.Show(this, "Por segurança, esta pasta não pode ser apagada:\n" + p + "\n\nEla é do sistema ou contém pastas importantes (Windows, Programas, Usuários).", "Limpa HD", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return;
            }
            DirStat st; dirs.TryGetValue(p, out st);
            string msg = string.Format("Enviar a pasta inteira para a Lixeira?\n\n{0}\n{1} em {2} arquivos\n\nVocê pode restaurar pela Lixeira se mudar de ideia.", p,
                st != null ? Util.Fmt(st.Size) : "?", st != null ? Util.N(st.Files) : "?");
            if (Safety.IsSensitive(p)) msg += "\n\n⚠ ATENÇÃO: esta pasta é de programas/configurações. Apagar pode estragar programas instalados. Prefira \"Desinstalar programas\".";
            if (MessageBox.Show(this, msg, "Confirmar — enviar para a Lixeira", MessageBoxButtons.YesNo, MessageBoxIcon.Question, MessageBoxDefaultButton.Button2) != DialogResult.Yes) return;
            bool ok = false;
            await RunWorker("Enviando pasta para a Lixeira...", () => { ok = Shell.Recycle(p); }).ContinueWith(t => { }, TaskScheduler.FromCurrentSynchronizationContext());
            SetBusy(false);
            if (ok || !Directory.Exists(p)) { RemoveDirectory(p); lblStatus.Text = "Pasta enviada para a Lixeira: " + p; }
            else lblStatus.Text = "Não foi possível remover a pasta inteira (algum arquivo em uso ou sem permissão). Analise de novo para ver o que restou.";
        }

        static string UniqueDest(string folder, string name, bool isDir)
        {
            string dest = Path.Combine(folder, name);
            string bn = isDir ? name : Path.GetFileNameWithoutExtension(name), ext = isDir ? "" : Path.GetExtension(name);
            for (int i = 2; File.Exists(dest) || Directory.Exists(dest); i++) dest = Path.Combine(folder, bn + " (" + i + ")" + ext);
            return dest;
        }

        string AskDestFolder(string what)
        {
            using (var dlg = new FolderBrowserDialog())
            {
                dlg.Description = "Para onde mover " + what + "? (ex.: um HD externo)";
                dlg.ShowNewFolderButton = true;
                return dlg.ShowDialog(this) == DialogResult.OK ? dlg.SelectedPath : null;
            }
        }

        async void MoveSelectedFiles()
        {
            var list = SelFiles();
            if (list.Count == 0) { Hint(); return; }
            var blocked = list.Where(f => Safety.IsBlockedFile(f.Path)).ToList();
            list = list.Except(blocked).ToList();
            if (list.Count == 0) { MessageBox.Show(this, "Esses arquivos são do sistema e não podem ser movidos.", "Limpa HD"); return; }
            string dest = AskDestFolder(list.Count + " arquivo(s)");
            if (dest == null) return;
            var done = new List<FileEntry>();
            int failed = 0;
            string lastErr = null;
            await RunWorker("Movendo arquivos...", () =>
            {
                int i = 0;
                foreach (var f in list)
                {
                    i++;
                    var cur = i;
                    liveStatus = () => string.Format("Movendo... {0} de {1}: {2}", cur, list.Count, f.Name);
                    try
                    {
                        Microsoft.VisualBasic.FileIO.FileSystem.MoveFile(f.Path, UniqueDest(dest, f.Name, false));
                        done.Add(f);
                    }
                    catch (Exception ex) { failed++; lastErr = ex.Message; }
                }
            }).ContinueWith(t => { }, TaskScheduler.FromCurrentSynchronizationContext());
            SetBusy(false);
            RemoveEntries(done);
            lblStatus.Text = string.Format("{0} arquivo(s) movidos para {1} ({2}).{3}", done.Count, dest, Util.Fmt(done.Sum(f => f.Size)),
                failed > 0 ? " " + failed + " falharam: " + lastErr : "");
        }

        async void MoveSelectedFolder()
        {
            string p = SelFolder();
            if (p == null) { Hint(); return; }
            if (Safety.IsBlockedDir(p)) { MessageBox.Show(this, "Por segurança, esta pasta não pode ser movida.", "Limpa HD"); return; }
            string dest = AskDestFolder("a pasta \"" + Util.FileName(p) + "\"");
            if (dest == null) return;
            if (Util.Under(dest, p) || string.Equals(dest.TrimEnd('\\'), p.TrimEnd('\\'), StringComparison.OrdinalIgnoreCase))
            { MessageBox.Show(this, "Não dá para mover uma pasta para dentro dela mesma.", "Limpa HD"); return; }
            string err = null;
            string target = UniqueDest(dest, Util.FileName(p), true);
            await RunWorker("Movendo pasta... (pode demorar se for para outro disco)", () =>
            {
                try { Microsoft.VisualBasic.FileIO.FileSystem.MoveDirectory(p, target); }
                catch (Exception ex) { err = ex.Message; }
            }).ContinueWith(t => { }, TaskScheduler.FromCurrentSynchronizationContext());
            SetBusy(false);
            if (err == null) { RemoveDirectory(p); lblStatus.Text = "Pasta movida para " + target; }
            else MessageBox.Show(this, "Erro ao mover a pasta:\n" + err, "Limpa HD", MessageBoxButtons.OK, MessageBoxIcon.Warning);
        }

        void SubtractFromDirs(string dir, long size, int count)
        {
            while (dir != null)
            {
                DirStat st;
                if (!dirs.TryGetValue(dir, out st)) break;
                st.Size -= size; st.Files -= count;
                if (string.Equals(dir, scanRoot, StringComparison.OrdinalIgnoreCase)) break;
                dir = Util.Parent(dir);
            }
        }

        void RemoveEntries(List<FileEntry> removed)
        {
            if (removed.Count == 0) return;
            var set = new HashSet<FileEntry>(removed);
            foreach (var f in set) SubtractFromDirs(f.Folder, f.Size, 1);
            allFiles.RemoveAll(set.Contains);
            RemoveDupItems(set);
            RefreshAll();
        }

        void RemoveDirectory(string p)
        {
            DirStat st;
            if (dirs.TryGetValue(p, out st)) SubtractFromDirs(Util.Parent(p), st.Size, st.Files);
            string pre = Util.Slash(p);
            foreach (var k in dirs.Keys.Where(k => k.StartsWith(pre, StringComparison.OrdinalIgnoreCase) || string.Equals(k, p, StringComparison.OrdinalIgnoreCase)).ToList()) dirs.Remove(k);
            var gone = new HashSet<FileEntry>(allFiles.Where(f => f.Path.StartsWith(pre, StringComparison.OrdinalIgnoreCase)));
            allFiles.RemoveAll(gone.Contains);
            RemoveDupItems(gone);
            if (folderFilter != null && (Util.Under(folderFilter, p) || string.Equals(folderFilter, p, StringComparison.OrdinalIgnoreCase))) folderFilter = null;
            RefreshAll();
        }

        // ---------------------------------------------------------- exportar

        static string Csv(string s) { return "\"" + (s ?? "").Replace("\"", "\"\"") + "\""; }

        string AskCsvPath(string name)
        {
            using (var dlg = new SaveFileDialog { Filter = "Planilha CSV (*.csv)|*.csv", FileName = name + ".csv" })
                return dlg.ShowDialog(this) == DialogResult.OK ? dlg.FileName : null;
        }

        void ExportFilesCsv()
        {
            if (filtered.Count == 0) { Hint(); return; }
            string path = AskCsvPath("arquivos");
            if (path == null) return;
            var sb = new StringBuilder("Nome;Tamanho (bytes);Tamanho;Tipo;Modificado em;Caminho\r\n");
            foreach (var f in filtered)
                sb.Append(Csv(f.Name)).Append(';').Append(f.Size).Append(';').Append(Csv(Util.Fmt(f.Size))).Append(';').Append(Csv(Cats.Names[(int)f.Cat])).Append(';')
                  .Append(f.Modified.ToString("dd/MM/yyyy HH:mm")).Append(';').Append(Csv(f.Path)).Append("\r\n");
            File.WriteAllText(path, sb.ToString(), new UTF8Encoding(true));
            lblStatus.Text = "Lista exportada para " + path + " (abre no Excel).";
        }

        void ExportFoldersCsv()
        {
            if (lvFolders.Items.Count == 0) { Hint(); return; }
            string path = AskCsvPath("pastas");
            if (path == null) return;
            var sb = new StringBuilder("Pasta;Tamanho (bytes);Tamanho;Arquivos\r\n");
            foreach (ListViewItem it in lvFolders.Items)
            {
                var st = dirs[(string)it.Tag];
                sb.Append(Csv((string)it.Tag)).Append(';').Append(st.Size).Append(';').Append(Csv(Util.Fmt(st.Size))).Append(';').Append(st.Files).Append("\r\n");
            }
            File.WriteAllText(path, sb.ToString(), new UTF8Encoding(true));
            lblStatus.Text = "Lista exportada para " + path + " (abre no Excel).";
        }

        // -------------------------------------------------------- duplicados

        static string Hash(string path, long limit, CancellationToken ct, ref long progress)
        {
            try
            {
                using (var md5 = MD5.Create())
                using (var fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete, 1 << 16))
                {
                    var buf = new byte[1 << 20];
                    long read = 0;
                    int n;
                    while (read < limit && (n = fs.Read(buf, 0, (int)Math.Min(buf.Length, limit - read))) > 0)
                    {
                        ct.ThrowIfCancellationRequested();
                        md5.TransformBlock(buf, 0, n, null, 0);
                        read += n;
                        Interlocked.Add(ref progress, n);
                    }
                    md5.TransformFinalBlock(buf, 0, 0);
                    return BitConverter.ToString(md5.Hash);
                }
            }
            catch (OperationCanceledException) { throw; }
            catch { return null; }
        }

        async void FindDuplicates()
        {
            if (busy) return;
            if (allFiles.Count == 0) { MessageBox.Show(this, "Faça uma análise primeiro (botão Analisar lá em cima).", "Limpa HD"); return; }
            long[] mins = { 100L << 10, 1L << 20, 10L << 20, 100L << 20 };
            long min = mins[cbDupMin.SelectedIndex];
            var source = allFiles.Where(f => f.Size >= min && !Safety.IsBlockedFile(f.Path)).ToList();
            cts = new CancellationTokenSource();
            var token = cts.Token;
            long progress = 0;
            long totalToRead = 0;
            string stage = "Agrupando por tamanho...";
            liveStatus = () => string.Format("Procurando duplicados — {0} {1} de {2}", stage, Util.Fmt(Interlocked.Read(ref progress)), Util.Fmt(Interlocked.Read(ref totalToRead)));
            SetBusy(true);
            List<List<FileEntry>> groups = null;
            string err = null;
            try
            {
                groups = await Task.Run(() =>
                {
                    var bySize = source.GroupBy(f => f.Size).Where(g => g.Count() > 1).Select(g => g.ToList()).ToList();
                    // 1) compara o começo de cada arquivo (rápido)
                    stage = "Etapa 1/2: comparando o início dos arquivos...";
                    Interlocked.Exchange(ref totalToRead, bySize.Sum(g => g.Sum(f => Math.Min(f.Size, 65536L))));
                    var cand = new List<List<FileEntry>>();
                    foreach (var g in bySize)
                        foreach (var sub in g.Select(f => new { f, h = Hash(f.Path, 65536, token, ref progress) }).Where(x => x.h != null).GroupBy(x => x.h))
                            if (sub.Count() > 1) cand.Add(sub.Select(x => x.f).ToList());
                    // 2) confirma com o conteúdo inteiro
                    stage = "Etapa 2/2: confirmando o conteúdo completo...";
                    Interlocked.Exchange(ref progress, 0);
                    Interlocked.Exchange(ref totalToRead, cand.Sum(g => g.Sum(f => f.Size)));
                    var result = new List<List<FileEntry>>();
                    foreach (var g in cand)
                        foreach (var sub in g.Select(f => new { f, h = Hash(f.Path, long.MaxValue, token, ref progress) }).Where(x => x.h != null).GroupBy(x => x.h))
                            if (sub.Count() > 1) result.Add(sub.Select(x => x.f).ToList());
                    return result.OrderByDescending(x => x[0].Size * (x.Count - 1)).ToList();
                }, token);
            }
            catch (OperationCanceledException) { err = "Busca de duplicados cancelada."; }
            catch (Exception ex) { err = "Erro: " + ex.Message; }
            SetBusy(false);
            if (groups == null) { lblStatus.Text = err; return; }

            lvDups.BeginUpdate();
            lvDups.Items.Clear();
            lvDups.Groups.Clear();
            int gi = 0;
            foreach (var g in groups.Take(1500))
            {
                gi++;
                var grp = new ListViewGroup(string.Format("Grupo {0}  —  {1} cópias de {2}  ·  dá para liberar {3}", gi, g.Count, Util.Fmt(g[0].Size), Util.Fmt(g[0].Size * (g.Count - 1))));
                lvDups.Groups.Add(grp);
                foreach (var f in g.OrderBy(f => f.Path.Length).ThenBy(f => f.Modified))
                {
                    var it = new ListViewItem(f.Name, grp);
                    it.SubItems.Add(Util.Fmt(f.Size));
                    it.SubItems.Add(f.Modified.ToString("dd/MM/yyyy"));
                    it.SubItems.Add(f.Folder);
                    it.Tag = f;
                    lvDups.Items.Add(it);
                }
            }
            lvDups.EndUpdate();
            lblStatus.Text = groups.Count == 0 ? "Nenhum arquivo duplicado encontrado." :
                string.Format("{0} grupos de arquivos duplicados encontrados{1}.", Util.N(groups.Count), groups.Count > 1500 ? " (mostrando os 1.500 que mais ocupam)" : "");
            UpdateDupsInfo();
        }

        void UpdateDupsInfo()
        {
            if (lvDups.Items.Count == 0) { lblDupsInfo.Text = "Nenhum duplicado na lista."; return; }
            long waste = 0;
            foreach (ListViewGroup g in lvDups.Groups) if (g.Items.Count > 1) waste += ((FileEntry)g.Items[0].Tag).Size * (g.Items.Count - 1);
            long chk = 0; int n = 0;
            foreach (ListViewItem it in lvDups.CheckedItems) { chk += ((FileEntry)it.Tag).Size; n++; }
            lblDupsInfo.Text = string.Format("Espaço desperdiçado com cópias: {0}.   Marcados: {1} ({2}).   \"Marcar cópias\" mantém o arquivo com o caminho mais curto de cada grupo.",
                Util.Fmt(waste), Util.N(n), Util.Fmt(chk));
        }

        void MarkDupCopies()
        {
            lvDups.BeginUpdate();
            foreach (ListViewGroup g in lvDups.Groups)
                for (int i = 0; i < g.Items.Count; i++) g.Items[i].Checked = i > 0; // o 1º (caminho mais curto) fica
            lvDups.EndUpdate();
            UpdateDupsInfo();
        }

        async void RecycleCheckedDups()
        {
            var list = new List<FileEntry>();
            int skippedGroups = 0;
            foreach (ListViewGroup g in lvDups.Groups)
            {
                var items = g.Items.Cast<ListViewItem>().ToList();
                var chk = items.Where(i => i.Checked).ToList();
                if (chk.Count == 0) continue;
                if (chk.Count == items.Count) { skippedGroups++; continue; } // nunca apagar todas as cópias
                list.AddRange(chk.Select(i => (FileEntry)i.Tag));
            }
            if (skippedGroups > 0)
                MessageBox.Show(this, string.Format("Em {0} grupo(s) você marcou TODAS as cópias. Esses grupos foram ignorados para você não perder o arquivo — deixe pelo menos 1 desmarcado.", skippedGroups),
                    "Limpa HD", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            if (list.Count == 0) { if (skippedGroups == 0) MessageBox.Show(this, "Marque as cópias que quer apagar (ou use \"Marcar cópias\").", "Limpa HD"); return; }
            await RecycleFiles(list);
        }

        void RemoveDupItems(HashSet<FileEntry> gone)
        {
            if (lvDups.Items.Count == 0) return;
            lvDups.BeginUpdate();
            foreach (var it in lvDups.Items.Cast<ListViewItem>().Where(i => gone.Contains((FileEntry)i.Tag)).ToList()) lvDups.Items.Remove(it);
            foreach (var g in lvDups.Groups.Cast<ListViewGroup>().Where(g => g.Items.Count < 2).ToList())
            {
                foreach (var it in g.Items.Cast<ListViewItem>().ToList()) lvDups.Items.Remove(it);
                lvDups.Groups.Remove(g);
            }
            lvDups.EndUpdate();
            UpdateDupsInfo();
        }

        // ---------------------------------------------------- lixo/temporários

        List<JunkLoc> JunkLocations()
        {
            string local = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
            string win = Environment.GetFolderPath(Environment.SpecialFolder.Windows);
            string pd = Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData);
            var l = new List<JunkLoc>();
            l.Add(new JunkLoc { Name = "Lixeira", IsRecycleBin = true, Desc = "Arquivos que você já apagou. Só liberam espaço quando a Lixeira é esvaziada." });
            l.Add(new JunkLoc { Name = "Temporários do usuário", Path = Path.GetTempPath().TrimEnd('\\'), Desc = "Sobras de instalações e programas. Seguro limpar." });
            l.Add(new JunkLoc { Name = "Temporários do Windows", Path = Path.Combine(win, "Temp"), Desc = "Sobras do sistema. Pode precisar abrir como administrador para limpar tudo." });
            l.Add(new JunkLoc { Name = "Cache do Google Chrome", Path = Path.Combine(local, @"Google\Chrome\User Data\Default\Cache"), Desc = "Cópias de sites visitados. Feche o Chrome antes. Não apaga senhas nem histórico." });
            l.Add(new JunkLoc { Name = "Cache do Microsoft Edge", Path = Path.Combine(local, @"Microsoft\Edge\User Data\Default\Cache"), Desc = "Cópias de sites visitados. Feche o Edge antes. Não apaga senhas nem histórico." });
            l.Add(new JunkLoc { Name = "Relatórios de erro do Windows", Path = Path.Combine(pd, @"Microsoft\Windows\WER"), Desc = "Relatórios de travamentos antigos. Seguro limpar." });
            l.Add(new JunkLoc { Name = "Relatórios de erro (usuário)", Path = Path.Combine(local, @"Microsoft\Windows\WER"), Desc = "Relatórios de travamentos antigos. Seguro limpar." });
            l.Add(new JunkLoc { Name = "Despejos de travamento", Path = Path.Combine(local, "CrashDumps"), Desc = "Arquivos gerados quando programas travam. Seguro limpar." });
            return l.Where(j => j.IsRecycleBin || Directory.Exists(j.Path)).ToList();
        }

        static void MeasureDir(string path, ref long size, ref long count, CancellationToken ct)
        {
            var stack = new Stack<string>();
            stack.Push(path);
            while (stack.Count > 0)
            {
                ct.ThrowIfCancellationRequested();
                var d = new DirectoryInfo(stack.Pop());
                try
                {
                    foreach (var fsi in d.EnumerateFileSystemInfos())
                    {
                        if ((fsi.Attributes & FileAttributes.Directory) != 0)
                        { if ((fsi.Attributes & FileAttributes.ReparsePoint) == 0) stack.Push(fsi.FullName); }
                        else { size += ((FileInfo)fsi).Length; count++; }
                    }
                }
                catch (OperationCanceledException) { throw; }
                catch { }
            }
        }

        async void RefreshJunk()
        {
            if (busy) return;
            var locs = JunkLocations();
            cts = new CancellationTokenSource();
            var token = cts.Token;
            liveStatus = () => "Calculando o tamanho dos locais de lixo...";
            SetBusy(true);
            try
            {
                await Task.Run(() =>
                {
                    foreach (var j in locs)
                    {
                        long s = 0, c = 0;
                        if (j.IsRecycleBin) Shell.QueryRecycleBin(out s, out c);
                        else MeasureDir(j.Path, ref s, ref c, token);
                        j.Size = s; j.Count = c;
                    }
                }, token);
            }
            catch (OperationCanceledException) { }
            SetBusy(false);
            lvJunk.BeginUpdate();
            lvJunk.Items.Clear();
            long total = 0;
            foreach (var j in locs)
            {
                var it = new ListViewItem(j.Name);
                it.SubItems.Add(j.Size >= 0 ? Util.Fmt(j.Size) : "?");
                it.SubItems.Add(Util.N(j.Count));
                it.SubItems.Add(j.Desc);
                it.Tag = j;
                it.Checked = j.Size > 0;
                if (j.Size > 0) total += j.Size;
                lvJunk.Items.Add(it);
            }
            lvJunk.EndUpdate();
            lblJunkInfo.Text = string.Format("Total que pode ser liberado: {0}. Atenção: aqui a limpeza é definitiva (não vai para a Lixeira) — são só arquivos temporários.", Util.Fmt(total));
            lblStatus.Text = "Locais de lixo calculados.";
        }

        void OpenJunkFolder()
        {
            if (lvJunk.SelectedItems.Count == 0) { Hint(); return; }
            var j = (JunkLoc)lvJunk.SelectedItems[0].Tag;
            if (j.IsRecycleBin) Util.OpenUrl("shell:RecycleBinFolder");
            else Util.ShowInExplorer(j.Path);
        }

        async void CleanJunk()
        {
            var locs = lvJunk.CheckedItems.Cast<ListViewItem>().Select(i => (JunkLoc)i.Tag).ToList();
            if (locs.Count == 0) { MessageBox.Show(this, "Marque pelo menos um local na lista.", "Limpa HD"); return; }
            var sb = new StringBuilder("Limpar definitivamente estes locais?\n\n");
            foreach (var j in locs) sb.AppendLine("•  " + j.Name + "  (" + (j.Size >= 0 ? Util.Fmt(j.Size) : "?") + ")");
            sb.AppendLine("\nEsses arquivos NÃO vão para a Lixeira (são temporários). Arquivos que estiverem em uso serão pulados.");
            if (locs.Any(j => j.Name.Contains("Chrome") || j.Name.Contains("Edge"))) sb.AppendLine("Feche o navegador antes para limpar o cache por completo.");
            if (MessageBox.Show(this, sb.ToString(), "Confirmar limpeza", MessageBoxButtons.YesNo, MessageBoxIcon.Warning, MessageBoxDefaultButton.Button2) != DialogResult.Yes) return;

            long freed = 0; int skipped = 0;
            await RunWorker("Limpando...", () =>
            {
                foreach (var j in locs)
                {
                    var name = j.Name;
                    liveStatus = () => "Limpando: " + name + "...";
                    if (j.IsRecycleBin) { long s, c; Shell.QueryRecycleBin(out s, out c); Shell.EmptyRecycleBin(); long s2, c2; Shell.QueryRecycleBin(out s2, out c2); freed += Math.Max(0, s - s2); continue; }
                    var allDirs = new List<string>();
                    var stack = new Stack<string>();
                    stack.Push(j.Path);
                    while (stack.Count > 0)
                    {
                        var d = stack.Pop();
                        string[] sub;
                        try { sub = Directory.GetDirectories(d); } catch { sub = new string[0]; }
                        foreach (var s in sub)
                        {
                            try { if ((File.GetAttributes(s) & FileAttributes.ReparsePoint) != 0) continue; } catch { continue; }
                            allDirs.Add(s); stack.Push(s);
                        }
                        string[] files;
                        try { files = Directory.GetFiles(d); } catch { files = new string[0]; }
                        foreach (var f in files)
                        {
                            try
                            {
                                long len = new FileInfo(f).Length;
                                File.SetAttributes(f, FileAttributes.Normal);
                                File.Delete(f);
                                freed += len;
                            }
                            catch { skipped++; }
                        }
                    }
                    allDirs.Sort((a, b) => b.Length.CompareTo(a.Length));
                    foreach (var d in allDirs) { try { Directory.Delete(d, false); } catch { } }
                }
            }).ContinueWith(t => { }, TaskScheduler.FromCurrentSynchronizationContext());
            SetBusy(false);
            MessageBox.Show(this, string.Format("Limpeza concluída!\n\nEspaço liberado: {0}{1}", Util.Fmt(freed),
                skipped > 0 ? string.Format("\n{0} arquivo(s) estavam em uso e foram pulados (normal).", Util.N(skipped)) : ""), "Limpa HD", MessageBoxButtons.OK, MessageBoxIcon.Information);
            RefreshJunk();
            LoadTargetsKeepSelection();
        }

        void LoadTargetsKeepSelection()
        {
            var cur = cbTarget.SelectedItem as Target;
            LoadTargets();
            if (cur != null) SelectTargetPath(cur.Path);
        }

        // -------------------------------------------------------------- ícone

        static Icon MakeIcon()
        {
            try
            {
                var bmp = new Bitmap(32, 32);
                using (var g = Graphics.FromImage(bmp))
                {
                    g.SmoothingMode = SmoothingMode.AntiAlias;
                    using (var b = new SolidBrush(Color.FromArgb(28, 45, 78))) g.FillEllipse(b, 1, 1, 30, 30);
                    using (var b = new SolidBrush(Color.FromArgb(46, 160, 67))) g.FillPie(b, 6, 6, 20, 20, -90, 250);
                    using (var b = new SolidBrush(Color.White)) g.FillEllipse(b, 12, 12, 8, 8);
                }
                return Icon.FromHandle(bmp.GetHicon());
            }
            catch { return null; }
        }

        protected override void OnFormClosing(FormClosingEventArgs e)
        {
            if (cts != null) cts.Cancel();
            base.OnFormClosing(e);
        }
    }
}
