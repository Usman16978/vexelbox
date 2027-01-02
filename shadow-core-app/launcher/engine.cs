// VexelShadowCore lightweight launcher engine (self-contained, no .exe download).
// Compiled in-memory by Windows PowerShell (Add-Type). Windows 10/11 + .NET Framework 4.x, C# 5 compatible.
// Features: WM_DEVICECHANGE drive arrival, incremental deduplicated ZIP/Deflate chunk shadowing,
// watched-folder snapshots with versions, short stealth hotkey Ctrl+Alt+S, pure-white local Recovery Portal.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.IO.Compression;
using System.Net;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Windows.Forms;

public class VxSource
{
    public string Id, Type, Label, RootPath, Status;
    public bool Connected, BlueprintReady;
    public double CreatedAt, LastScanAt, ScanSeconds;
    public Dictionary<string, VxEntry> Entries = new Dictionary<string, VxEntry>(StringComparer.OrdinalIgnoreCase);
    public List<VxVersion> Versions = new List<VxVersion>();
}

public class VxEntry
{
    public string RelPath, Name, Mode, Classification, Hash, Error;
    public bool IsDir, Deleted;
    public long Size, MtimeUtcTicks;
    public int VersionId;
}

public class VxVersion
{
    public int Id;
    public string SourceId, RelPath, Name, Reason, Hash;
    public long Size, MtimeUtcTicks;
    public double CreatedAt;
    public List<VxChunkRef> Chunks = new List<VxChunkRef>();
}

public struct VxChunkRef
{
    public string Hash;
    public int Length;
}

public class VxChunkInfo
{
    public string Hash, Comp;
    public long Stored, Plain;
}

public class VxEvent
{
    public int Id;
    public double Ts;
    public string Kind, Detail;
}

public class VxTask
{
    public string SourceId, RelPath, Reason, AbsOverride;
    public byte[] PriorBytes;
    public long PriorMtime;
}

public class VxPrior
{
    public byte[] Comp;
    public int RawLen;
    public long Mtime, StoredTicks;
}

public class ScanAction
{
    public string Rel, Abs, Name, Kind;
    public long Size, OldMtime;
}

public class VxClip
{
    public int Id;
    public string Day, Kind, RelFile, CustomName, Preview, SourceApp, Tags;
    public bool Pinned;
    public double CreatedAt;
    public long Size;
    public int Width, Height;
}

public class VxWin : NativeWindow
{
    const int WM_DEVICECHANGE = 0x0219, WM_HOTKEY = 0x0312, HOTKEY_ID = 0x5658;
    const int DBT_DEVICEARRIVAL = 0x8000, DBT_DEVICEREMOVECOMPLETE = 0x8004, DBT_DEVTYP_DEVICEINTERFACE = 5;
    public bool HotkeyOk = false, DeviceOk = false;
    IntPtr notifyHandle = IntPtr.Zero;

    [StructLayout(LayoutKind.Sequential)]
    struct GUID { public uint Data1; public ushort Data2; public ushort Data3; [MarshalAs(UnmanagedType.ByValArray, SizeConst = 8)] public byte[] Data4; }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct DEV_BROADCAST_DEVICEINTERFACE
    {
        public int dbcc_size;
        public int dbcc_devicetype;
        public int dbcc_reserved;
        public GUID dbcc_classguid;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 256)]
        public string dbcc_name;
    }

    [DllImport("user32.dll", SetLastError = true)]
    static extern bool RegisterHotKey(IntPtr hWnd, int id, uint fsModifiers, uint vk);
    [DllImport("user32.dll", SetLastError = true)]
    static extern bool UnregisterHotKey(IntPtr hWnd, int id);
    [DllImport("user32.dll", SetLastError = true)]
    static extern IntPtr RegisterDeviceNotification(IntPtr hRecipient, ref DEV_BROADCAST_DEVICEINTERFACE notificationFilter, uint flags);
    [DllImport("user32.dll", SetLastError = true)]
    static extern bool UnregisterDeviceNotification(IntPtr handle);

    public bool TryRegisterHotkey()
    {
        if (HotkeyOk) return true;
        // Short stealth hotkey: Ctrl + Alt + S (VK_S = 0x53), no auto-repeat
        try { HotkeyOk = RegisterHotKey(this.Handle, HOTKEY_ID, 0x0001 | 0x0002 | 0x4000, 0x53); }
        catch { HotkeyOk = false; }
        return HotkeyOk;
    }

    public VxWin()
    {
        CreateHandle(new CreateParams());
        TryRegisterHotkey();
        try
        {
            byte[] gb = new Guid("{53f5630d-b6bf-11d0-94f2-00a0c91efb8b}").ToByteArray();
            DEV_BROADCAST_DEVICEINTERFACE dbi = new DEV_BROADCAST_DEVICEINTERFACE();
            dbi.dbcc_size = Marshal.SizeOf(typeof(DEV_BROADCAST_DEVICEINTERFACE));
            dbi.dbcc_devicetype = DBT_DEVTYP_DEVICEINTERFACE;
            dbi.dbcc_reserved = 0;
            dbi.dbcc_classguid.Data1 = BitConverter.ToUInt32(gb, 0);
            dbi.dbcc_classguid.Data2 = BitConverter.ToUInt16(gb, 4);
            dbi.dbcc_classguid.Data3 = BitConverter.ToUInt16(gb, 6);
            dbi.dbcc_classguid.Data4 = new byte[8];
            Array.Copy(gb, 8, dbi.dbcc_classguid.Data4, 0, 8);
            dbi.dbcc_name = "";
            notifyHandle = RegisterDeviceNotification(this.Handle, ref dbi, 0);
            DeviceOk = notifyHandle != IntPtr.Zero;
        }
        catch { DeviceOk = false; }
    }

    protected override void WndProc(ref Message m)
    {
        if (m.Msg == WM_HOTKEY && m.WParam.ToInt32() == HOTKEY_ID)
        {
            try { VxLauncher.OnHotkey(); } catch { }
            return;
        }
        if (m.Msg == WM_DEVICECHANGE)
        {
            int wp = m.WParam.ToInt32();
            if (wp == DBT_DEVICEARRIVAL || wp == DBT_DEVICEREMOVECOMPLETE)
                Interlocked.Exchange(ref VxLauncher.deviceEvent, 1);
        }
        base.WndProc(ref m);
    }

    public void DisposeWin()
    {
        try { if (notifyHandle != IntPtr.Zero) UnregisterDeviceNotification(notifyHandle); } catch { }
        notifyHandle = IntPtr.Zero;
        try { UnregisterHotKey(this.Handle, HOTKEY_ID); } catch { }
        try { DestroyHandle(); } catch { }
    }
}

public static class VxLauncher
{
    public const int PORT = 47890;
    public const string VER = "1.0.0";

    static string baseDir, bootDir, dataDir, pointerFile, chunksDir, indexFile, cfgFile, authFile, logFile, openFlagFile, stopFlagFile, stoppedFlagFile;
    static readonly object stateLock = new object();
    static readonly object logLock = new object();
    static readonly object portalLock = new object();
    static Dictionary<string, VxSource> sources = new Dictionary<string, VxSource>(StringComparer.OrdinalIgnoreCase);
    static Dictionary<int, VxVersion> versionsById = new Dictionary<int, VxVersion>();
    static Dictionary<string, VxChunkInfo> chunks = new Dictionary<string, VxChunkInfo>(StringComparer.OrdinalIgnoreCase);
    static List<VxEvent> events = new List<VxEvent>();
    static string eventsFile;
    static int nextEventId = 1;
    static int nextVersionId = 1;
    static long revision = 0;
    static bool dirty = false;
    static double lastSaveAt = 0;
    static Queue<VxTask> taskQueue = new Queue<VxTask>();
    static HashSet<string> queued = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
    static Dictionary<string, double> retryAfter = new Dictionary<string, double>(StringComparer.OrdinalIgnoreCase);
    static string inFlightKey = null;
    static List<string> watchedFolders = new List<string>();
    static readonly Dictionary<string, FileSystemWatcher> folderWatchers = new Dictionary<string, FileSystemWatcher>(StringComparer.OrdinalIgnoreCase);
    static int folderEventPending = 0;
    static long lastFolderEventTicks = 0;
    static readonly Dictionary<string, double> rescueNextTry = new Dictionary<string, double>(StringComparer.OrdinalIgnoreCase);
    static string rescueStageDir = "";
    static bool includeFixed = true, ignoreSystem = true;
    static List<string> ignoredDrives = new List<string>();
    static List<string> removedDriveRoots = new List<string>();
    static int chunkAvg = 65536, chunkMin = 16384, chunkMax = 262144;
    static int retentionDays = 0;
    static int clipRetentionDays = 30;
    static double nextPruneAt = 0;
    static int portalIdleSeconds = 900;
    static int folderPollMs = 2000;
    public static volatile bool stopRequested = false;
    public static int deviceEvent = 0;
    static string systemRootDrive = "C:\\";
    static Mutex appMutex;
    static VxWin win;
    static System.Windows.Forms.Timer uiTimer;
    static int uiThreadAlive = 0;
    static volatile bool portalLoopAlive = false;

    // portal state
    static TcpListener portalListener;
    static DateTime portalLastActivity = DateTime.UtcNow;
    static Dictionary<string, DateTime> sessions = new Dictionary<string, DateTime>(StringComparer.OrdinalIgnoreCase);
    static List<DateTime> failedLogins = new List<DateTime>();

    // clipboard history (day-wise, locally stored)
    static string clipsDir, clipsFile;
    static readonly object clipLock = new object();
    static List<VxClip> clips = new List<VxClip>();
    static int nextClipId = 1;
    static uint lastClipSeq = 0;
    static long suppressClipTicks = 0;

    [DllImport("user32.dll")]
    static extern uint GetClipboardSequenceNumber();
    [DllImport("user32.dll")]
    static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")]
    static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);

    static string ForegroundAppName()
    {
        try
        {
            IntPtr h = GetForegroundWindow();
            if (h == IntPtr.Zero) return "";
            uint pid;
            GetWindowThreadProcessId(h, out pid);
            if (pid == 0) return "";
            string name = "";
            using (Process pr = Process.GetProcessById((int)pid)) { name = pr.ProcessName ?? ""; }
            string l = name.ToLowerInvariant();
            if (l == "chrome") return "Chrome";
            if (l == "msedge") return "Edge";
            if (l == "firefox") return "Firefox";
            if (l == "brave") return "Brave";
            if (l == "opera" || l == "opera_gx") return "Opera";
            if (l == "code") return "VS Code";
            if (l == "explorer") return "Explorer";
            if (l == "notepad") return "Notepad";
            if (l == "winword") return "Word";
            if (l == "excel") return "Excel";
            if (l == "powerpnt") return "PowerPoint";
            if (l == "outlook") return "Outlook";
            if (l == "powershell" || l == "pwsh" || l == "windowsterminal" || l == "cmd" || l == "conhost") return "Terminal";
            if (l == "snippingtool" || l == "screenclippinghost") return "Snipping Tool";
            if (l == "discord") return "Discord";
            if (l == "slack") return "Slack";
            if (l == "whatsapp") return "WhatsApp";
            if (l == "telegram") return "Telegram";
            if (l == "acrord32") return "Acrobat";
            if (l == "notion") return "Notion";
            if (l == "obsidian") return "Obsidian";
            if (name.Length == 0) return "";
            return char.ToUpperInvariant(name[0]) + name.Substring(1);
        }
        catch { return ""; }
    }

    static string AutoTagClip(string kind, string text, string app)
    {
        List<string> tags = new List<string>();
        if (kind == "image") tags.Add("Image");
        else if (kind == "files") tags.Add("File");
        else
        {
            string trimmed = (text ?? "").Trim();
            string firstLine = trimmed;
            int nl = firstLine.IndexOfAny(new char[] { '\r', '\n' });
            if (nl >= 0) firstLine = firstLine.Substring(0, nl).Trim();
            bool link = Regex.IsMatch(firstLine, @"^(https?://|www\.)\S+$", RegexOptions.IgnoreCase) && !Regex.IsMatch(trimmed, @"\s");
            if (link) tags.Add("Link");
            bool number = Regex.IsMatch(trimmed, @"^[0-9][0-9 \-]{3,19}$") && Regex.Matches(trimmed, "[0-9]").Count >= 4;
            string low = trimmed.ToLowerInvariant();
            if (!number && trimmed.Length < 160 && Regex.IsMatch(low, @"\b(otp|one[- ]time|verification code|passcode|security code)\b") && Regex.IsMatch(trimmed, "[0-9]{4,}")) number = true;
            if (number && trimmed.Length <= 24) tags.Add("OTP / Number");
            string codeProbe = text ?? "";
            if (!link && codeProbe.Length > 0 && codeProbe.Length <= 300000)
            {
                bool code = false;
                string[] signals = new string[] { "function ", "def ", "class ", "const ", "let ", "var ", "=>", "();", "{\n", "</", "SELECT ", "INSERT INTO ", "import ", "#include", "public static", "console.log", "return ", "std::", "package ", "#!/", "\"<html", "\"<div" };
                for (int i = 0; i < signals.Length; i++) { if (codeProbe.IndexOf(signals[i], StringComparison.Ordinal) >= 0) { code = true; break; } }
                if (!code && ((trimmed.StartsWith("{") && trimmed.EndsWith("}")) || (trimmed.StartsWith("[") && trimmed.EndsWith("]")) || trimmed.StartsWith("$ ") || trimmed.StartsWith("> ")))
                {
                    if (trimmed.IndexOf(':') >= 0 || trimmed.IndexOf('{') >= 0 || trimmed.StartsWith("$ ") || trimmed.StartsWith("> ")) code = true;
                }
                if (!code && Regex.IsMatch(trimmed, @"^[A-Za-z_$][\w$]*(\.[A-Za-z_$][\w$]*)*\s*=\s*[^=]", RegexOptions.Multiline)) code = true;
                if (code) tags.Add("Code");
            }
        }
        return string.Join(", ", tags.ToArray());
    }

    static bool ClipHasTag(VxClip c, string tag)
    {
        if (string.IsNullOrEmpty(tag)) return false;
        string tags = c.Tags ?? "";
        if (tags.Length == 0) return false;
        foreach (string part in tags.Split(','))
        {
            if (part.Trim().Equals(tag, StringComparison.OrdinalIgnoreCase)) return true;
        }
        return false;
    }

    static readonly HashSet<string> DriveSkipDirs = new HashSet<string>(StringComparer.OrdinalIgnoreCase) {
        "System Volume Information", "$RECYCLE.BIN", "found.000", "$WinREAgent", "Config.Msi", "Recovery", "MSOCache"
    };
    static readonly HashSet<string> HighExt = new HashSet<string>(StringComparer.OrdinalIgnoreCase) {
        "pdf","doc","docx","xls","xlsx","xlsm","ppt","pptx","txt","rtf","odt","ods","odp","md","csv","tsv","json","xml","yaml","yml","ini","cfg","conf","log",
        "py","js","mjs","ts","tsx","jsx","html","htm","css","java","c","h","cpp","cc","hpp","cs","go","rs","rb","php","sh","bat","cmd","ps1","sql","db","sqlite","sqlite3","accdb","mdb","eml","msg","epub","tex","vue","svelte","kt","swift","dart","lua","pl","r","ipynb",
        "jpg","jpeg","png","gif","bmp","webp","tif","tiff","heic","heif","svg","psd","ai","raw","cr2","nef","arw","dng","zip","rar","7z","tar","gz","bz2","xz"
    };

    // ---------------------------------------------------------------- basics
    static string GetEnv(string n) { try { return Environment.GetEnvironmentVariable(n) ?? ""; } catch { return ""; } }

    public static void Log(string msg)
    {
        try
        {
            lock (logLock)
            {
                if (logFile == null) return;
                try { FileInfo fi = new FileInfo(logFile); if (fi.Exists && fi.Length > 1500000) File.WriteAllText(logFile, ""); } catch { }
                File.AppendAllText(logFile, "[" + DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss") + "] " + msg + "\r\n", new UTF8Encoding(false));
            }
        }
        catch { }
    }

    static double NowUnix() { return (DateTime.UtcNow - new DateTime(1970, 1, 1, 0, 0, 0, DateTimeKind.Utc)).TotalSeconds; }
    static string Fmt(double d) { return d.ToString("0.######", CultureInfo.InvariantCulture); }
    static string B64E(string s) { return Convert.ToBase64String(Encoding.UTF8.GetBytes(s ?? "")); }
    static string B64D(string s) { try { return Encoding.UTF8.GetString(Convert.FromBase64String(s ?? "")); } catch { return ""; } }
    static string Hex(byte[] b) { StringBuilder sb = new StringBuilder(b.Length * 2); for (int i = 0; i < b.Length; i++) sb.Append(b[i].ToString("x2")); return sb.ToString(); }

    static void AddEvent(string kind, string detail)
    {
        try
        {
            lock (stateLock)
            {
                VxEvent ev = new VxEvent();
                ev.Id = nextEventId++;
                ev.Ts = NowUnix();
                ev.Kind = kind ?? "";
                ev.Detail = detail ?? "";
                events.Add(ev);
                if (events.Count > 500) events.RemoveRange(0, events.Count - 500);
                revision++;
                try { if (eventsFile != null) File.AppendAllText(eventsFile, ev.Id + "\t" + Fmt(ev.Ts) + "\t" + ev.Kind + "\t" + B64E(ev.Detail) + "\n", new UTF8Encoding(false)); } catch { }
            }
        }
        catch { }
    }

    static void LoadEvents()
    {
        try
        {
            if (eventsFile == null || !File.Exists(eventsFile)) return;
            string[] lines = File.ReadAllLines(eventsFile, Encoding.UTF8);
            lock (stateLock)
            {
                events.Clear();
                for (int i = 0; i < lines.Length; i++)
                {
                    string[] p = lines[i].Split('\t');
                    if (p.Length < 4) continue;
                    try
                    {
                        VxEvent ev = new VxEvent();
                        ev.Id = int.Parse(p[0], CultureInfo.InvariantCulture);
                        ev.Ts = ParseD(p[1]); ev.Kind = p[2]; ev.Detail = B64D(p[3]);
                        events.Add(ev);
                        if (ev.Id >= nextEventId) nextEventId = ev.Id + 1;
                    }
                    catch { }
                }
                if (events.Count > 500) events.RemoveRange(0, events.Count - 500);
            }
        }
        catch (Exception e) { Log("load events: " + e.Message); }
    }

    static void SaveEventsNow()
    {
        try
        {
            StringBuilder sb = new StringBuilder();
            lock (stateLock)
            {
                foreach (VxEvent ev in events) sb.Append(ev.Id).Append('\t').Append(Fmt(ev.Ts)).Append('\t').Append(ev.Kind).Append('\t').Append(B64E(ev.Detail)).Append('\n');
            }
            if (eventsFile != null) File.WriteAllText(eventsFile, sb.ToString(), new UTF8Encoding(false));
        }
        catch (Exception e) { Log("save events: " + e.Message); }
    }

    static int DeleteEvents(List<int> ids, bool clearAll)
    {
        int removed = 0;
        lock (stateLock)
        {
            if (clearAll) { removed = events.Count; events.Clear(); }
            else
            {
                for (int i = events.Count - 1; i >= 0; i--) { if (ids.Contains(events[i].Id)) { events.RemoveAt(i); removed++; } }
            }
            if (removed > 0) revision++;
        }
        if (removed > 0) SaveEventsNow();
        return removed;
    }

    static VxSource GetSource(string id)
    {
        lock (stateLock) { VxSource s; sources.TryGetValue(id, out s); return s; }
    }

    static string SafeFullPath(string p)
    {
        try
        {
            if (string.IsNullOrEmpty(p)) return null;
            p = p.Trim().Trim('"');
            if (p.Length == 0) return null;
            p = Environment.ExpandEnvironmentVariables(p);
            string full = Path.GetFullPath(p);
            string r = Path.GetPathRoot(full);
            if (string.IsNullOrEmpty(r) || !full.Equals(r, StringComparison.OrdinalIgnoreCase)) full = full.TrimEnd('\\');
            return full;
        }
        catch { return null; }
    }

    static string SafeName(string s)
    {
        if (string.IsNullOrEmpty(s)) return "Shadow";
        StringBuilder sb = new StringBuilder();
        foreach (char ch in s) { if (char.IsLetterOrDigit(ch) || ch == '.' || ch == '_' || ch == '-') sb.Append(ch); else sb.Append('_'); }
        string r = sb.ToString().Trim('_');
        return r.Length > 40 ? r.Substring(0, 40) : (r.Length == 0 ? "Shadow" : r);
    }

    static string RestoreBaseDir()
    {
        string e = GetEnv("VX_RESTORE_DIR");
        if (!string.IsNullOrEmpty(e)) return e;
        return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "VexelShadowRestore");
    }

    static string Classify(string name, long size)
    {
        string ext = "";
        int dot = name.LastIndexOf('.');
        if (dot >= 0 && dot < name.Length - 1) ext = name.Substring(dot + 1).ToLowerInvariant();
        if (HighExt.Contains(ext)) return "high_value";
        if (ext == "mp4" || ext == "mkv" || ext == "mov" || ext == "avi" || ext == "wmv" || ext == "flv" || ext == "webm" || ext == "m4v" || ext == "mpg" || ext == "mpeg" || ext == "iso" || ext == "img" || ext == "vhd" || ext == "vhdx" || ext == "vmdk" || ext == "wim" || ext == "esd" || ext == "dmg") return "media";
        if (size >= 100L * 1024 * 1024) return "large";
        return "other";
    }

    static int Prio(string cls)
    {
        if (cls == "high_value") return 0;
        if (cls == "other") return 1;
        if (cls == "large") return 2;
        return 3;
    }

    static void RefreshChunkBounds()
    {
        if (chunkAvg < 4096) chunkAvg = 65536;
        chunkMin = Math.Max(2048, chunkAvg / 4);
        chunkMax = Math.Max(chunkMin * 2, chunkAvg * 4);
    }

    // ---------------------------------------------------------------- config
    static void LoadConfig()
    {
        if (!File.Exists(cfgFile)) { SaveConfig(); return; }
        try
        {
            foreach (string raw in File.ReadAllLines(cfgFile, Encoding.UTF8))
            {
                string line = raw.Trim();
                if (line.Length == 0 || line.StartsWith("#")) continue;
                int eq = line.IndexOf('=');
                if (eq < 0) continue;
                string k = line.Substring(0, eq).Trim(), v = line.Substring(eq + 1).Trim();
                if (k.Equals("includeFixedDrives", StringComparison.OrdinalIgnoreCase)) includeFixed = !(v == "0" || v.Equals("false", StringComparison.OrdinalIgnoreCase));
                else if (k.Equals("ignoreSystemDrive", StringComparison.OrdinalIgnoreCase)) ignoreSystem = !(v == "0" || v.Equals("false", StringComparison.OrdinalIgnoreCase));
                else if (k.Equals("ignoredDrives", StringComparison.OrdinalIgnoreCase))
                {
                    ignoredDrives.Clear();
                    foreach (string d in v.Split(','))
                    {
                        string x = d.Trim().ToUpperInvariant();
                        if (x.Length == 1) x += ":";
                        if (x.Length >= 2) ignoredDrives.Add(x.Substring(0, 2));
                    }
                }
                else if (k.Equals("removedDrive", StringComparison.OrdinalIgnoreCase))
                {
                    string r = (v ?? "").Trim().Replace('/', '\\').ToUpperInvariant();
                    if (r.Length == 1) r += ":\\";
                    else if (r.Length == 2 && r[1] == ':') r += "\\";
                    if (r.Length >= 3 && r[2] != '\\') r = r.Substring(0, 2) + "\\";
                    if (r.Length >= 3 && !removedDriveRoots.Contains(r)) removedDriveRoots.Add(r);
                }
                else if (k.Equals("chunkAvg", StringComparison.OrdinalIgnoreCase)) { int cb; if (int.TryParse(v, out cb) && cb >= 4096) chunkAvg = Math.Max(4096, Math.Min(cb, 1048576)); }
                else if (k.Equals("retentionDays", StringComparison.OrdinalIgnoreCase)) { int rd; if (int.TryParse(v, out rd) && rd >= 0) retentionDays = Math.Min(rd, 3650); }
                else if (k.Equals("clipRetentionDays", StringComparison.OrdinalIgnoreCase)) { int cd; if (int.TryParse(v, out cd) && cd >= 0) clipRetentionDays = Math.Min(cd, 3650); }
                else if (k.Equals("portalIdleSeconds", StringComparison.OrdinalIgnoreCase)) { int ps; if (int.TryParse(v, out ps) && ps > 0) portalIdleSeconds = ps; }
                else if (k.Equals("folderPollMs", StringComparison.OrdinalIgnoreCase)) { int fp; if (int.TryParse(v, out fp) && fp >= 500) folderPollMs = fp; }
                else if (k.Equals("watchedFolder", StringComparison.OrdinalIgnoreCase))
                {
                    string full = SafeFullPath(v);
                    if (full != null && !watchedFolders.Exists(delegate(string w) { return w.Equals(full, StringComparison.OrdinalIgnoreCase); })) watchedFolders.Add(full);
                }
            }
        }
        catch (Exception e) { Log("config load: " + e.Message); }
    }

    static void SaveConfig()
    {
        try
        {
            StringBuilder sb = new StringBuilder();
            lock (stateLock)
            {
                sb.AppendLine("# VexelShadowCore lightweight launcher config");
                sb.AppendLine("includeFixedDrives=" + (includeFixed ? "true" : "false"));
                sb.AppendLine("ignoreSystemDrive=" + (ignoreSystem ? "true" : "false"));
                sb.AppendLine("ignoredDrives=" + string.Join(",", ignoredDrives.ToArray()));
                sb.AppendLine("chunkAvg=" + chunkAvg);
                sb.AppendLine("retentionDays=" + retentionDays);
                sb.AppendLine("clipRetentionDays=" + clipRetentionDays);
                sb.AppendLine("portalIdleSeconds=" + portalIdleSeconds);
                sb.AppendLine("folderPollMs=" + folderPollMs);
                foreach (string wf in watchedFolders) sb.AppendLine("watchedFolder=" + wf);
                foreach (string rd in removedDriveRoots) sb.AppendLine("removedDrive=" + rd);
            }
            File.WriteAllText(cfgFile, sb.ToString(), new UTF8Encoding(false));
        }
        catch (Exception e) { Log("save config: " + e.Message); }
    }

    // ---------------------------------------------------------------- auth
    const int PBKDF2_ITER = 120000;
    static bool HasPassword() { try { return File.Exists(authFile) && new FileInfo(authFile).Length > 10; } catch { return false; } }

    static void SetPassword(string pw)
    {
        byte[] salt = new byte[16];
        using (RNGCryptoServiceProvider rng = new RNGCryptoServiceProvider()) rng.GetBytes(salt);
        byte[] hash;
        using (Rfc2898DeriveBytes k = new Rfc2898DeriveBytes(pw, salt, PBKDF2_ITER)) hash = k.GetBytes(32);
        File.WriteAllText(authFile, "v1\r\niter=" + PBKDF2_ITER + "\r\nsalt=" + Convert.ToBase64String(salt) + "\r\nhash=" + Convert.ToBase64String(hash), Encoding.ASCII);
    }

    static bool VerifyPassword(string pw)
    {
        try
        {
            if (!File.Exists(authFile)) return false;
            int iter = PBKDF2_ITER; string saltB = null, hashB = null;
            foreach (string line in File.ReadAllLines(authFile))
            {
                int eq = line.IndexOf('=');
                if (eq < 0) continue;
                string k = line.Substring(0, eq).Trim(), v = line.Substring(eq + 1).Trim();
                if (k == "iter") int.TryParse(v, out iter);
                else if (k == "salt") saltB = v;
                else if (k == "hash") hashB = v;
            }
            if (saltB == null || hashB == null || iter < 1000) return false;
            byte[] salt = Convert.FromBase64String(saltB), expect = Convert.FromBase64String(hashB);
            byte[] got;
            using (Rfc2898DeriveBytes k = new Rfc2898DeriveBytes(pw ?? "", salt, iter)) got = k.GetBytes(expect.Length);
            if (got.Length != expect.Length) return false;
            int diff = 0;
            for (int i = 0; i < expect.Length; i++) diff |= expect[i] ^ got[i];
            return diff == 0;
        }
        catch { return false; }
    }

    // ---------------------------------------------------------------- index persistence
    static void MarkDirty() { dirty = true; }

    static void SaveIndexNow()
    {
        string tmp = indexFile + ".tmp." + Process.GetCurrentProcess().Id.ToString() + "." + DateTime.UtcNow.Ticks.ToString();
        try
        {
            StringBuilder sb = new StringBuilder(8192);
            long revAtBuild;
            lock (stateLock)
            {
                revAtBuild = revision;
                sb.Append("VXSIDX1\n");
                sb.Append("NEXTVER\t").Append(nextVersionId).Append('\n');
                foreach (VxSource s in sources.Values)
                {
                    sb.Append("S\t").Append(B64E(s.Id)).Append('\t').Append(s.Type).Append('\t').Append(B64E(s.Label)).Append('\t').Append(B64E(s.RootPath)).Append('\t').Append(s.Status ?? "").Append('\t').Append(s.Connected ? "1" : "0").Append('\t').Append(s.BlueprintReady ? "1" : "0").Append('\t').Append(Fmt(s.CreatedAt)).Append('\t').Append(Fmt(s.LastScanAt)).Append('\t').Append(Fmt(s.ScanSeconds)).Append('\n');
                    foreach (VxEntry en in s.Entries.Values)
                    {
                        sb.Append("F\t").Append(B64E(s.Id)).Append('\t').Append(B64E(en.RelPath)).Append('\t').Append(en.IsDir ? "1" : "0").Append('\t').Append(en.Size).Append('\t').Append(en.MtimeUtcTicks).Append('\t').Append(en.Mode ?? "pending").Append('\t').Append(en.Deleted ? "1" : "0").Append('\t').Append(en.Classification ?? "").Append('\t').Append(en.Hash ?? "").Append('\t').Append(en.VersionId).Append('\t').Append(B64E(en.Error)).Append('\t').Append(B64E(en.Name)).Append('\n');
                    }
                    foreach (VxVersion v in s.Versions)
                    {
                        sb.Append("V\t").Append(B64E(s.Id)).Append('\t').Append(v.Id).Append('\t').Append(B64E(v.RelPath)).Append('\t').Append(B64E(v.Name)).Append('\t').Append(v.Size).Append('\t').Append(v.MtimeUtcTicks).Append('\t').Append(Fmt(v.CreatedAt)).Append('\t').Append(B64E(v.Reason)).Append('\t').Append(v.Hash ?? "").Append('\t');
                        for (int i = 0; i < v.Chunks.Count; i++) { if (i > 0) sb.Append(','); sb.Append(v.Chunks[i].Hash).Append(':').Append(v.Chunks[i].Length); }
                        sb.Append('\n');
                    }
                }
                foreach (VxChunkInfo c in chunks.Values) sb.Append("C\t").Append(c.Hash).Append('\t').Append(c.Stored).Append('\t').Append(c.Plain).Append('\t').Append(c.Comp).Append('\n');
            }
            File.WriteAllText(tmp, sb.ToString(), new UTF8Encoding(false));
            bool placed = false;
            for (int attempt = 0; attempt < 6 && !placed; attempt++)
            {
                try
                {
                    if (File.Exists(indexFile)) File.Replace(tmp, indexFile, null); else File.Move(tmp, indexFile);
                    placed = true;
                }
                catch
                {
                    try
                    {
                        if (File.Exists(indexFile)) File.Copy(tmp, indexFile, true); else File.Move(tmp, indexFile);
                        placed = true;
                    }
                    catch { Thread.Sleep(60); }
                }
            }
            if (!placed) throw new IOException("index file is busy");
            lock (stateLock)
            {
                if (revision == revAtBuild) dirty = false;
                lastSaveAt = NowUnix();
            }
            try { if (File.Exists(tmp)) File.Delete(tmp); } catch { }
        }
        catch (Exception e)
        {
            try { if (File.Exists(tmp)) File.Delete(tmp); } catch { }
            try { lastSaveAt = NowUnix(); } catch { }
            Log("save index: " + e.Message);
        }
    }

    static double ParseD(string s)
    {
        double d; double.TryParse(s, NumberStyles.Float, CultureInfo.InvariantCulture, out d); return d;
    }

    static void LoadIndex()
    {
        if (!File.Exists(indexFile)) return;
        try
        {
            string[] lines = File.ReadAllLines(indexFile, Encoding.UTF8);
            if (lines.Length == 0 || lines[0].Trim() != "VXSIDX1") { Log("index: unknown header, starting fresh"); return; }
            for (int li = 1; li < lines.Length; li++)
            {
                string line = lines[li];
                if (line.Length == 0) continue;
                string[] p = line.Split('\t');
                try
                {
                    if (p[0] == "NEXTVER") nextVersionId = int.Parse(p[1], CultureInfo.InvariantCulture);
                    else if (p[0] == "S" && p.Length >= 11)
                    {
                        VxSource s = new VxSource();
                        s.Id = B64D(p[1]); s.Type = p[2]; s.Label = B64D(p[3]); s.RootPath = B64D(p[4]); s.Status = p[5];
                        s.Connected = p[6] == "1"; s.BlueprintReady = p[7] == "1";
                        s.CreatedAt = ParseD(p[8]); s.LastScanAt = ParseD(p[9]); s.ScanSeconds = ParseD(p[10]);
                        sources[s.Id] = s;
                    }
                    else if (p[0] == "F" && p.Length >= 13)
                    {
                        VxSource s; if (!sources.TryGetValue(B64D(p[1]), out s)) continue;
                        VxEntry e = new VxEntry();
                        e.RelPath = B64D(p[2]); e.IsDir = p[3] == "1"; e.Size = long.Parse(p[4], CultureInfo.InvariantCulture); e.MtimeUtcTicks = long.Parse(p[5], CultureInfo.InvariantCulture);
                        e.Mode = p[6]; e.Deleted = p[7] == "1"; e.Classification = p[8]; e.Hash = p[9]; e.VersionId = int.Parse(p[10], CultureInfo.InvariantCulture); e.Error = B64D(p[11]); e.Name = B64D(p[12]);
                        if (e.Name.Length == 0) e.Name = e.RelPath.Substring(e.RelPath.LastIndexOf('/') + 1);
                        s.Entries[e.RelPath] = e;
                    }
                    else if (p[0] == "V" && p.Length >= 11)
                    {
                        VxSource s; if (!sources.TryGetValue(B64D(p[1]), out s)) continue;
                        VxVersion v = new VxVersion();
                        v.Id = int.Parse(p[2], CultureInfo.InvariantCulture); v.SourceId = s.Id; v.RelPath = B64D(p[3]); v.Name = B64D(p[4]);
                        v.Size = long.Parse(p[5], CultureInfo.InvariantCulture); v.MtimeUtcTicks = long.Parse(p[6], CultureInfo.InvariantCulture); v.CreatedAt = ParseD(p[7]); v.Reason = B64D(p[8]); v.Hash = p[9];
                        string man = p[10];
                        if (man.Length > 0)
                        {
                            foreach (string item in man.Split(','))
                            {
                                int c = item.LastIndexOf(':');
                                if (c <= 0) continue;
                                VxChunkRef cr = new VxChunkRef();
                                cr.Hash = item.Substring(0, c);
                                cr.Length = int.Parse(item.Substring(c + 1), CultureInfo.InvariantCulture);
                                v.Chunks.Add(cr);
                            }
                        }
                        s.Versions.Add(v); versionsById[v.Id] = v;
                    }
                    else if (p[0] == "C" && p.Length >= 5)
                    {
                        VxChunkInfo c = new VxChunkInfo();
                        c.Hash = p[1]; c.Stored = long.Parse(p[2], CultureInfo.InvariantCulture); c.Plain = long.Parse(p[3], CultureInfo.InvariantCulture); c.Comp = p[4];
                        chunks[c.Hash] = c;
                    }
                }
                catch (Exception ex) { Log("index line " + li + ": " + ex.Message); }
            }
        }
        catch (Exception e) { Log("load index: " + e.Message); }
    }

    // ---------------------------------------------------------------- compression + chunks
    static string ChunkPath(string hash) { return Path.Combine(chunksDir, hash.Substring(0, 2), hash + ".chk"); }

    static byte[] DeflateBytes(byte[] data, int offset, int count)
    {
        using (MemoryStream ms = new MemoryStream())
        {
            using (DeflateStream ds = new DeflateStream(ms, CompressionLevel.Optimal, true)) ds.Write(data, offset, count);
            return ms.ToArray();
        }
    }

    static byte[] InflateBytes(byte[] comp)
    {
        using (MemoryStream src = new MemoryStream(comp))
        using (DeflateStream ds = new DeflateStream(src, CompressionMode.Decompress))
        using (MemoryStream outp = new MemoryStream())
        {
            byte[] buf = new byte[65536];
            int n;
            while ((n = ds.Read(buf, 0, buf.Length)) > 0) outp.Write(buf, 0, n);
            return outp.ToArray();
        }
    }

    static string Sha256Hex(byte[] data, int offset, int count)
    {
        using (SHA256 sha = SHA256.Create()) return Hex(sha.ComputeHash(data, offset, count));
    }

    static void EnsureChunk(string hash, byte[] data, int length)
    {
        string path = ChunkPath(hash);
        lock (stateLock) { if (chunks.ContainsKey(hash) && File.Exists(path)) return; }
        byte[] comp = DeflateBytes(data, 0, length);
        string dir = Path.GetDirectoryName(path);
        Directory.CreateDirectory(dir);
        string tmp = path + ".tmp." + Process.GetCurrentProcess().Id.ToString();
        File.WriteAllBytes(tmp, comp);
        lock (stateLock)
        {
            if (!chunks.ContainsKey(hash))
            {
                chunks[hash] = new VxChunkInfo { Hash = hash, Stored = comp.Length, Plain = length, Comp = "deflate" };
                revision++; dirty = true;
            }
        }
        try { if (File.Exists(path)) File.Delete(tmp); else File.Move(tmp, path); }
        catch { try { File.Delete(tmp); } catch { } }
    }

    static byte[] ReadChunk(string hash)
    {
        return InflateBytes(File.ReadAllBytes(ChunkPath(hash)));
    }

    // ---------------------------------------------------------------- drive detection + scanning
    static List<string> CandidateDriveRoots()
    {
        List<string> list = new List<string>();
        DriveInfo[] all;
        try { all = DriveInfo.GetDrives(); } catch { return list; }
        string sysLetter = (systemRootDrive != null && systemRootDrive.Length >= 2) ? systemRootDrive.Substring(0, 2) : "C:";
        foreach (DriveInfo d in all)
        {
            try
            {
                if (!d.IsReady) continue;
                string root = d.Name.ToUpperInvariant();
                if (root.Length < 2) continue;
                string letter = root.Substring(0, 2);
                DriveType dt = d.DriveType;
                if (dt == DriveType.Removable) { }
                else if (dt == DriveType.Fixed && includeFixed) { }
                else continue;
                if (ignoreSystem && letter.Equals(sysLetter, StringComparison.OrdinalIgnoreCase)) continue;
                if (ignoredDrives.Contains(letter)) continue;
                list.Add(root);
            }
            catch { }
        }
        return list;
    }

    static string RelOf(string root, string full)
    {
        string r = root.TrimEnd('\\') + "\\";
        string f = Path.GetFullPath(full);
        if (f.StartsWith(r, StringComparison.OrdinalIgnoreCase)) f = f.Substring(r.Length);
        return f.Replace('\\', '/');
    }

    static bool EnqueueTask(string srcId, string rel, string reason, string absOverride = null, byte[] priorBytes = null, long priorMtime = 0)
    {
        string key = srcId + "|" + rel;
        lock (stateLock)
        {
            if (queued.Contains(key)) return false;
            double ra; if (retryAfter.TryGetValue(key, out ra) && NowUnix() < ra) return false;
            queued.Add(key);
            taskQueue.Enqueue(new VxTask { SourceId = srcId, RelPath = rel, Reason = reason, AbsOverride = absOverride, PriorBytes = priorBytes, PriorMtime = priorMtime });
            return true;
        }
    }

    static bool HasQueuedFor(string srcId)
    {
        string prefix = srcId + "|";
        lock (stateLock)
        {
            if (inFlightKey != null && inFlightKey.StartsWith(prefix, StringComparison.OrdinalIgnoreCase)) return true;
            foreach (string k in queued) if (k.StartsWith(prefix, StringComparison.OrdinalIgnoreCase)) return true;
        }
        return false;
    }

    static void SyncDrives()
    {
        List<string> roots = CandidateDriveRoots();
        bool cfgChanged = false;
        lock (stateLock)
        {
            // A dismissed drive is re-armed once it has been unplugged, so plugging it back in shadows it again.
            for (int i = removedDriveRoots.Count - 1; i >= 0; i--)
            {
                string rr = removedDriveRoots[i];
                if (!roots.Exists(delegate(string r) { return r.Equals(rr, StringComparison.OrdinalIgnoreCase); })) { removedDriveRoots.RemoveAt(i); cfgChanged = true; }
            }
            roots.RemoveAll(delegate(string r) { return removedDriveRoots.Exists(delegate(string x) { return x.Equals(r, StringComparison.OrdinalIgnoreCase); }); });
            foreach (VxSource s in sources.Values)
            {
                if (s.Type != "drive" || !s.Connected) continue;
                bool present = roots.Exists(delegate(string r) { return r.Equals(s.RootPath, StringComparison.OrdinalIgnoreCase); });
                if (!present)
                {
                    s.Connected = false; s.Status = "offline"; revision++; dirty = true;
                    AddEvent("drive-removed", (s.Label ?? s.Id) + " (" + s.RootPath + ")");
                }
            }
        }
        if (cfgChanged) SaveConfig();
        foreach (string root in roots)
        {
            VxSource existing = null;
            lock (stateLock)
            {
                foreach (VxSource x in sources.Values) if (x.Type == "drive" && x.RootPath != null && x.RootPath.Equals(root, StringComparison.OrdinalIgnoreCase)) { existing = x; break; }
            }
            if (existing != null && existing.Connected) continue;
            ScanDrive(root);
        }
    }

    static void ScanDrive(string root)
    {
        double t0 = NowUnix();
        string id = "drv:" + root.Substring(0, 2);
        string label = null;
        try
        {
            DriveInfo di = new DriveInfo(root);
            if (!di.IsReady) return;
            string vol = "";
            try { vol = di.VolumeLabel; } catch { }
            label = string.IsNullOrEmpty(vol) ? ("Drive " + root) : (vol + " (" + root + ")");
        }
        catch { return; }

        List<VxEntry> scanned = new List<VxEntry>();
        List<string> dirRels = new List<string>();
        try
        {
            Stack<string> stack = new Stack<string>();
            stack.Push(root);
            while (stack.Count > 0)
            {
                if (stopRequested) return;
                string dir = stack.Pop();
                string[] subDirs, files;
                try { subDirs = Directory.GetDirectories(dir); } catch { subDirs = new string[0]; }
                try { files = Directory.GetFiles(dir); } catch { files = new string[0]; }
                foreach (string sd in subDirs)
                {
                    string nm = Path.GetFileName(sd);
                    if (DriveSkipDirs.Contains(nm)) continue;
                    try { FileAttributes at = File.GetAttributes(sd); if ((at & FileAttributes.ReparsePoint) != 0) continue; } catch { continue; }
                    dirRels.Add(RelOf(root, sd)); stack.Push(sd);
                }
                foreach (string f in files)
                {
                    try
                    {
                        FileInfo fi = new FileInfo(f);
                        if (!fi.Exists) continue;
                        long sz = fi.Length, mt = fi.LastWriteTimeUtc.Ticks;
                        string rel = RelOf(root, f);
                        string nm = rel.Substring(rel.LastIndexOf('/') + 1);
                        scanned.Add(new VxEntry { RelPath = rel, Name = nm, IsDir = false, Size = sz, MtimeUtcTicks = mt, Classification = Classify(nm, sz), Mode = "pending" });
                    }
                    catch { }
                }
            }
        }
        catch (Exception ex) { Log("scan drive " + root + ": " + ex.Message); }
        double elapsed = NowUnix() - t0;

        StringBuilder ev = new StringBuilder();
        lock (stateLock)
        {
            if (removedDriveRoots.Exists(delegate(string x) { return x.Equals(root, StringComparison.OrdinalIgnoreCase); })) return;
            VxSource s;
            if (!sources.TryGetValue(id, out s))
            {
                s = new VxSource { Id = id, Type = "drive", CreatedAt = NowUnix(), RootPath = root };
                sources[id] = s;
            }
            s.Label = label; s.RootPath = root; s.Connected = true; s.LastScanAt = NowUnix(); s.ScanSeconds = elapsed; s.BlueprintReady = true;
            HashSet<string> seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            foreach (string dr in dirRels)
            {
                seen.Add(dr);
                VxEntry e;
                if (!s.Entries.TryGetValue(dr, out e)) { e = new VxEntry { RelPath = dr, Name = dr.Substring(dr.LastIndexOf('/') + 1), IsDir = true, Mode = "dir" }; s.Entries[dr] = e; }
                e.IsDir = true; e.Deleted = false;
            }
            foreach (VxEntry e in scanned)
            {
                seen.Add(e.RelPath);
                VxEntry old;
                if (s.Entries.TryGetValue(e.RelPath, out old))
                {
                    if (old.Mode == "full" && !old.Deleted && old.Size == e.Size && old.MtimeUtcTicks == e.MtimeUtcTicks && old.VersionId > 0) { old.Error = null; continue; }
                    old.Size = e.Size; old.MtimeUtcTicks = e.MtimeUtcTicks; old.Classification = e.Classification; old.Deleted = false; old.Error = null; old.Mode = "pending"; old.IsDir = false; old.Name = e.Name;
                }
                else s.Entries[e.RelPath] = e;
            }
            foreach (VxEntry old in s.Entries.Values)
            {
                if (!old.IsDir && !seen.Contains(old.RelPath) && !old.Deleted) { old.Deleted = true; }
            }
            int queuedNow = 0;
            List<VxEntry> pend = new List<VxEntry>();
            foreach (VxEntry e in s.Entries.Values) if (!e.IsDir && !e.Deleted && e.Mode == "pending") pend.Add(e);
            pend.Sort(delegate(VxEntry a, VxEntry b)
            {
                int pa = Prio(a.Classification), pb = Prio(b.Classification);
                if (pa != pb) return pa - pb;
                return string.Compare(a.RelPath, b.RelPath, StringComparison.OrdinalIgnoreCase);
            });
            foreach (VxEntry e in pend) { if (EnqueueTask(id, e.RelPath, "drive-scan")) queuedNow++; }
            s.Status = (pend.Count > 0 || HasQueuedFor(id)) ? "shadowing" : "complete";
            revision++; dirty = true;
            AddEvent("blueprint-done", label + " - files=" + scanned.Count + " scan=" + elapsed.ToString("0.00", CultureInfo.InvariantCulture) + "s queued=" + queuedNow);
        }
    }

    // ---------------------------------------------------------------- watched folders
    static string FolderSourceId(string full)
    {
        string norm = Path.GetFullPath(full).TrimEnd('\\', '/').ToLowerInvariant();
        using (SHA1 sha = SHA1.Create())
        {
            byte[] h = sha.ComputeHash(Encoding.UTF8.GetBytes(norm));
            StringBuilder sb = new StringBuilder();
            for (int i = 0; i < 6; i++) sb.Append(h[i].ToString("x2"));
            return "fold:" + sb.ToString();
        }
    }

    static VxSource EnsureFolderSource(string path, bool announce)
    {
        string full = SafeFullPath(path);
        if (full == null) return null;
        string id = FolderSourceId(full);
        string label = Path.GetFileName(full);
        if (string.IsNullOrEmpty(label)) label = full;
        lock (stateLock)
        {
            VxSource s;
            if (!sources.TryGetValue(id, out s)) { s = new VxSource { Id = id, Type = "folder", CreatedAt = NowUnix() }; sources[id] = s; }
            s.Type = "folder"; s.Label = label; s.RootPath = full;
            bool exists = Directory.Exists(full);
            s.Connected = exists; s.Status = exists ? "watching" : "offline";
            revision++; dirty = true;
        }
        if (announce) AddEvent("watch-added", full);
        return GetSource(id);
    }

    static void PollFolders()
    {
        SyncFolderWatchers();
        List<string> folders;
        lock (stateLock) { folders = new List<string>(watchedFolders); }
        foreach (string path in folders)
        {
            if (stopRequested) return;
            try
            {
                string id = FolderSourceId(path);
                VxSource s = GetSource(id);
                if (!Directory.Exists(path))
                {
                    if (s != null && s.Connected)
                    {
                        lock (stateLock) { s.Connected = false; s.Status = "offline"; revision++; dirty = true; }
                        AddEvent("watch-offline", path);
                    }
                    continue;
                }
                bool wasOffline = (s != null && !s.Connected);
                ScanFolder(path, id);
                if (wasOffline) AddEvent("watch-online", path);
            }
            catch (Exception ex) { Log("poll folder " + path + ": " + ex.Message); }
        }
    }

    // ---------------------------------------------------------------- pre-overwrite / pre-delete safety buffer
    // RAM ONLY (Deflate-compressed in memory, ZERO disk writes and 0 MB in the vault). Untouched files remain lazy-indexed
    // on disk until overwritten or deleted; small/medium documents, photos and office files up to the size caps below are
    // also kept compressed in RAM so even a Shift+Delete can be restored, and the Recycle Bin is used as a second fallback.
    static readonly object priorLock = new object();
    static readonly Dictionary<string, VxPrior> priorCache = new Dictionary<string, VxPrior>(StringComparer.OrdinalIgnoreCase);
    static long priorCacheBytes = 0;
    const long priorCacheBudget = 256L * 1024 * 1024;
    const long priorCacheMaxText = 32L * 1024 * 1024;
    const long priorCacheMaxOther = 32L * 1024 * 1024;
    static readonly HashSet<string> TextExts = new HashSet<string>(StringComparer.OrdinalIgnoreCase) {
        "txt","md","markdown","json","xml","yml","yaml","ini","cfg","conf","csv","tsv",
        "js","mjs","cjs","ts","tsx","jsx","html","htm","css","scss","less","py","cs","java","c","h","cpp","hpp","cc","ino",
        "go","rs","rb","php","sh","bat","cmd","ps1","sql","vue","svelte","kt","swift","dart","lua","pl","r","tex","toml","env","properties","gradle","csproj","sln"
    };

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern IntPtr CreateFile(string lpFileName, uint dwDesiredAccess, uint dwShareMode, IntPtr lpSecurityAttributes, uint dwCreationDisposition, uint dwFlagsAndAttributes, IntPtr hTemplateFile);
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool DeviceIoControl(IntPtr hDevice, uint dwIoControlCode, IntPtr lpInBuffer, uint nInBufferSize, byte[] lpOutBuffer, uint nOutBufferSize, out uint lpBytesReturned, IntPtr lpOverlapped);
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool CloseHandle(IntPtr hObject);

    // Returns the reparse tag (e.g. 0xA0000003 junction, 0xA000000C symlink, 0x9000xxxx OneDrive cloud) or 0xFFFFFFFF if unknown.
    static uint GetReparseTag(string path)
    {
        IntPtr h = IntPtr.Zero;
        try
        {
            h = CreateFile(path, 0, 7, IntPtr.Zero, 3, 0x02200000, IntPtr.Zero);
            if (h == new IntPtr(-1) || h == IntPtr.Zero) return 0xFFFFFFFF;
            byte[] buf = new byte[16384];
            uint ret;
            if (!DeviceIoControl(h, 0x900A8, IntPtr.Zero, 0, buf, (uint)buf.Length, out ret, IntPtr.Zero)) return 0xFFFFFFFF;
            return BitConverter.ToUInt32(buf, 0);
        }
        catch { return 0xFFFFFFFF; }
        finally { if (h != IntPtr.Zero && h != new IntPtr(-1)) { try { CloseHandle(h); } catch { } } }
    }

    static bool IsCloudOrNormalDir(string sd)
    {
        string nm = Path.GetFileName(sd.TrimEnd('\\'));
        if (nm.Equals(".849C9593-D756-4E56-8D6E-42412F2A707B", StringComparison.OrdinalIgnoreCase)) return false;
        FileAttributes at;
        try { at = File.GetAttributes(sd); } catch { return false; }
        if ((at & FileAttributes.ReparsePoint) == 0) return true;
        uint tag = GetReparseTag(sd);
        // Only mount-point junctions and symbolic links redirect outside/loop the tree; cloud folders (0x9000xxxx) are real folders.
        if (tag == 0xA0000003 || tag == 0xA000000C) return false;
        return true;
    }

    static bool IsEngineTempPath(string fullPath)
    {
        if (string.IsNullOrEmpty(fullPath)) return false;
        try
        {
            if (fullPath.EndsWith(".vxtmp", StringComparison.OrdinalIgnoreCase)) return true;
            if (!string.IsNullOrEmpty(dataDir) && fullPath.StartsWith(dataDir.TrimEnd('\\') + "\\", StringComparison.OrdinalIgnoreCase)) return true;
            if (!string.IsNullOrEmpty(bootDir) && fullPath.StartsWith(bootDir.TrimEnd('\\') + "\\", StringComparison.OrdinalIgnoreCase)) return true;
        }
        catch { }
        return false;
    }

    static void NoteFolderFsEvent(string fullPath)
    {
        if (IsEngineTempPath(fullPath)) return;
        Interlocked.Exchange(ref lastFolderEventTicks, DateTime.UtcNow.Ticks);
        Interlocked.Exchange(ref folderEventPending, 1);
    }

    static void SyncFolderWatchers()
    {
        lock (stateLock)
        {
            List<string> want = new List<string>();
            foreach (string w in watchedFolders) { if (Directory.Exists(w) && !want.Contains(w)) want.Add(w); }
            List<string> stale = new List<string>();
            foreach (string k in folderWatchers.Keys) { if (!want.Exists(delegate(string x) { return x.Equals(k, StringComparison.OrdinalIgnoreCase); })) stale.Add(k); }
            foreach (string k in stale)
            {
                try { folderWatchers[k].EnableRaisingEvents = false; folderWatchers[k].Dispose(); } catch { }
                folderWatchers.Remove(k);
            }
            foreach (string w in want)
            {
                if (folderWatchers.ContainsKey(w)) continue;
                try
                {
                    FileSystemWatcher fsw = new FileSystemWatcher(w);
                    fsw.IncludeSubdirectories = true;
                    fsw.NotifyFilter = NotifyFilters.FileName | NotifyFilters.DirectoryName | NotifyFilters.LastWrite | NotifyFilters.Size;
                    try { fsw.InternalBufferSize = 65536; } catch { }
                    fsw.Created += delegate(object s, FileSystemEventArgs e) { NoteFolderFsEvent(e.FullPath); };
                    fsw.Changed += delegate(object s, FileSystemEventArgs e) { NoteFolderFsEvent(e.FullPath); };
                    fsw.Deleted += delegate(object s, FileSystemEventArgs e) { NoteFolderFsEvent(e.FullPath); };
                    fsw.Renamed += delegate(object s, RenamedEventArgs e) { NoteFolderFsEvent(e.FullPath); NoteFolderFsEvent(e.OldFullPath); };
                    fsw.Error += delegate(object s, ErrorEventArgs e) { Interlocked.Exchange(ref folderEventPending, 1); };
                    fsw.EnableRaisingEvents = true;
                    folderWatchers[w] = fsw;
                }
                catch (Exception ex) { Log("folder watcher " + w + ": " + ex.Message); }
            }
        }
    }

    static void DisposeFolderWatchers()
    {
        lock (stateLock)
        {
            foreach (FileSystemWatcher fsw in folderWatchers.Values)
            {
                try { fsw.EnableRaisingEvents = false; fsw.Dispose(); } catch { }
            }
            folderWatchers.Clear();
        }
    }

    static string FolderAbs(string root, string rel)
    {
        string r = root.TrimEnd('\\');
        if (r.Length == 2 && r.EndsWith(":")) r = r + "\\";
        return Path.Combine(r, rel.Replace('/', '\\'));
    }

    static bool IsTextLikeName(string name)
    {
        if (string.IsNullOrEmpty(name)) return false;
        int dot = name.LastIndexOf('.');
        if (dot < 0) return false;
        return TextExts.Contains(name.Substring(dot + 1));
    }

    static long PriorMaxFor(string name) { return IsTextLikeName(name) ? priorCacheMaxText : priorCacheMaxOther; }

    static string PriorKey(string sourceId, string rel) { return sourceId + "|" + rel; }

    static VxPrior ReadPriorItem(string abs, string name, long size, long mtime)
    {
        try
        {
            if (size < 0) return null;
            long cap = PriorMaxFor(name);
            if (size > cap) return null;
            // Never trigger OneDrive hydration of cloud-only placeholder files just to fill the RAM safety buffer.
            try
            {
                FileAttributes fa = File.GetAttributes(abs);
                if ((fa & FileAttributes.Offline) != 0 || ((int)fa & 0x00400000) != 0 || ((int)fa & 0x00040000) != 0) return null;
            }
            catch { }
            byte[] raw;
            using (FileStream fs = new FileStream(abs, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
            using (MemoryStream ms = new MemoryStream(size > 0 ? (int)Math.Min(size, cap) : 0))
            {
                byte[] buf = new byte[65536];
                long got = 0;
                int n;
                while ((n = fs.Read(buf, 0, buf.Length)) > 0)
                {
                    got += n;
                    if (got > cap) return null;
                    ms.Write(buf, 0, n);
                }
                raw = ms.ToArray();
            }
            byte[] comp = DeflateBytes(raw, 0, raw.Length);
            return new VxPrior { Comp = comp, RawLen = raw.Length, Mtime = mtime, StoredTicks = DateTime.UtcNow.Ticks };
        }
        catch { return null; }
    }

    static void StorePriorItem(string sourceId, string rel, VxPrior item)
    {
        if (item == null || item.Comp == null) return;
        lock (priorLock)
        {
            string k = PriorKey(sourceId, rel);
            VxPrior old;
            if (priorCache.TryGetValue(k, out old)) { priorCache.Remove(k); priorCacheBytes -= old.Comp.Length; }
            int guard = 0;
            while (priorCache.Count > 0 && priorCacheBytes + item.Comp.Length > priorCacheBudget && guard++ < 100000)
            {
                string oldestK = null; long oldestT = long.MaxValue;
                foreach (KeyValuePair<string, VxPrior> kv in priorCache) { if (kv.Value.StoredTicks < oldestT) { oldestT = kv.Value.StoredTicks; oldestK = kv.Key; } }
                if (oldestK == null) break;
                VxPrior rm = priorCache[oldestK];
                priorCache.Remove(oldestK); priorCacheBytes -= rm.Comp.Length;
            }
            if (priorCacheBytes + item.Comp.Length > priorCacheBudget) return;
            priorCache[k] = item; priorCacheBytes += item.Comp.Length;
        }
    }

    static byte[] TakePrior(string sourceId, string rel)
    {
        VxPrior it = null;
        lock (priorLock)
        {
            string k = PriorKey(sourceId, rel);
            if (priorCache.TryGetValue(k, out it)) { priorCache.Remove(k); priorCacheBytes -= it.Comp.Length; }
        }
        if (it == null) return null;
        try { byte[] raw = InflateBytes(it.Comp); return raw.Length == it.RawLen ? raw : null; } catch { return null; }
    }

    static byte[] PeekPrior(string sourceId, string rel)
    {
        VxPrior it;
        lock (priorLock) { if (!priorCache.TryGetValue(PriorKey(sourceId, rel), out it)) return null; }
        try { byte[] raw = InflateBytes(it.Comp); return raw.Length == it.RawLen ? raw : null; } catch { return null; }
    }

    static void EnsurePriorCached(string sourceId, string rel, string abs, string name, long size, long mtime)
    {
        lock (priorLock) { VxPrior ex; if (priorCache.TryGetValue(PriorKey(sourceId, rel), out ex) && ex.Mtime == mtime && (long)ex.RawLen == size) return; }
        VxPrior it = ReadPriorItem(abs, name, size, mtime);
        if (it != null) StorePriorItem(sourceId, rel, it);
    }

    static void RememberPriorFromDisk(VxSource s, string rel, string abs, long size)
    {
        try
        {
            string name = rel.Substring(rel.LastIndexOf('/') + 1);
            long mt = 0; try { mt = new FileInfo(abs).LastWriteTimeUtc.Ticks; } catch { }
            EnsurePriorCached(s.Id, rel, abs, name, size, mt);
        }
        catch { }
    }

    // Copy a Recycle Bin $R file into our private staging folder BEFORE queueing, so emptying the Recycle Bin
    // or sync cleanup before the snapshot worker runs can never lose the content. Deleted after snapshot.
    static string StageRecycleContent(string rPath, long expectedSize)
    {
        string dst = null;
        try
        {
            if (string.IsNullOrEmpty(rescueStageDir)) return null;
            Directory.CreateDirectory(rescueStageDir);
            dst = Path.Combine(rescueStageDir, Guid.NewGuid().ToString("N") + ".dat");
            long total = 0;
            using (FileStream src = new FileStream(rPath, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
            using (FileStream outp = new FileStream(dst, FileMode.CreateNew, FileAccess.Write, FileShare.None, 1 << 16))
            {
                byte[] buf = new byte[1 << 16];
                int n;
                while ((n = src.Read(buf, 0, buf.Length)) > 0) { outp.Write(buf, 0, n); total += n; }
            }
            if (expectedSize >= 0 && total != expectedSize) { try { File.Delete(dst); } catch { } return null; }
            return dst;
        }
        catch { if (dst != null) { try { if (File.Exists(dst)) File.Delete(dst); } catch { } } return null; }
    }

    static void CleanupStagedTaskFile(VxTask t)
    {
        try
        {
            if (t != null && t.AbsOverride != null && !string.IsNullOrEmpty(rescueStageDir) && t.AbsOverride.StartsWith(rescueStageDir + "\\", StringComparison.OrdinalIgnoreCase))
                if (File.Exists(t.AbsOverride)) File.Delete(t.AbsOverride);
        }
        catch { }
    }

    static void TryMarkRescueQueued(string id, string rel)
    {
        lock (stateLock)
        {
            VxSource cur; VxEntry e;
            if (sources.TryGetValue(id, out cur) && cur.Entries.TryGetValue(rel, out e) && e.Deleted && e.VersionId == 0) { e.Mode = "indexed"; e.Error = null; revision++; dirty = true; }
        }
    }

    // Attempt RAM safety buffer (when it matches last known mtime), then Recycle Bin ($I v2/v1 + staged copy). Outside stateLock.
    static void RescueDeletedEntry(string id, string root, string label, string rel, long oldMtime, bool isNewDelete, Dictionary<string, string> recycleMap)
    {
        string key = id + "|" + rel;
        try
        {
            lock (stateLock)
            {
                VxSource cur; VxEntry chk;
                if (!sources.TryGetValue(id, out cur) || !cur.Entries.TryGetValue(rel, out chk) || !chk.Deleted || chk.VersionId > 0 || chk.IsDir) return;
            }
            VxPrior priorMeta = null;
            lock (priorLock) { priorCache.TryGetValue(PriorKey(id, rel), out priorMeta); }
            bool priorMatchesMtime = (priorMeta != null && (oldMtime <= 0 || priorMeta.Mtime == oldMtime));
            if (priorMatchesMtime)
            {
                byte[] pb = TakePrior(id, rel);
                if (pb != null && EnqueueTask(id, rel, "memory-rescue", "@memory", pb, oldMtime))
                {
                    TryMarkRescueQueued(id, rel);
                    AddEvent("rescue", label + ": queued recovery from RAM safety buffer for " + rel);
                    lock (stateLock) { rescueNextTry.Remove(key); }
                    return;
                }
            }
            string fullAbs = Path.Combine(root, rel.Replace('/', '\\'));
            if (recycleMap == null) recycleMap = RecycleContentMap();
            string rp = FindRecycleContent(fullAbs, recycleMap);
            if (rp != null)
            {
                long expSz = -1; try { expSz = new FileInfo(rp).Length; } catch { }
                string staged = StageRecycleContent(rp, expSz);
                if (staged != null)
                {
                    if (EnqueueTask(id, rel, "recycle-rescue", staged, null, oldMtime))
                    {
                        TryMarkRescueQueued(id, rel);
                        AddEvent("rescue", label + ": queued Recycle Bin recovery for " + rel);
                        lock (stateLock) { rescueNextTry.Remove(key); }
                        return;
                    }
                    try { if (File.Exists(staged)) File.Delete(staged); } catch { }
                }
            }
            // Fallback to RAM prior even if mtime differed slightly (better than nothing if not in Recycle Bin)
            if (!priorMatchesMtime)
            {
                byte[] pb2 = TakePrior(id, rel);
                if (pb2 != null && EnqueueTask(id, rel, "memory-rescue", "@memory", pb2, oldMtime))
                {
                    TryMarkRescueQueued(id, rel);
                    AddEvent("rescue", label + ": queued recovery from RAM safety buffer for " + rel);
                    lock (stateLock) { rescueNextTry.Remove(key); }
                    return;
                }
            }
            lock (stateLock)
            {
                VxSource cur; VxEntry e;
                if (sources.TryGetValue(id, out cur) && cur.Entries.TryGetValue(rel, out e) && e.Deleted && e.VersionId == 0)
                {
                    e.Mode = "indexed";
                    e.Error = "0 MB lazy index: this file was never snapshotted and its content was not found in the Recycle Bin or RAM safety buffer (for example Shift+Delete of a very large file, or Recycle Bin already emptied).";
                    revision++; dirty = true;
                }
            }
            lock (stateLock) { rescueNextTry[key] = NowUnix() + 20.0; }
            if (isNewDelete) AddEvent("deleted", label + ": " + rel + " (content not captured - not in Recycle Bin)");
        }
        catch (Exception ex) { Log("rescue " + rel + ": " + ex.Message); }
    }

    static void ScanFolder(string folder, string id)
    {
        double t0 = NowUnix();
        string root = SafeFullPath(folder);
        if (root == null) return;
        string rootNorm = root.TrimEnd('\\');
        if (rootNorm.Length == 0) rootNorm = root;
        List<VxEntry> scanned = new List<VxEntry>();
        List<string> dirRels = new List<string>();
        Stack<KeyValuePair<string, int>> stack = new Stack<KeyValuePair<string, int>>();
        HashSet<string> visited = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        stack.Push(new KeyValuePair<string, int>(root, 0));
        while (stack.Count > 0)
        {
            if (stopRequested) return;
            KeyValuePair<string, int> cur = stack.Pop();
            string dir = cur.Key; int depth = cur.Value;
            string dirKey = dir.TrimEnd('\\');
            if (dirKey.Length == 0) dirKey = dir;
            if (!visited.Add(dirKey)) continue;
            string[] subDirs, files;
            try { subDirs = Directory.GetDirectories(dir); } catch { subDirs = new string[0]; }
            try { files = Directory.GetFiles(dir); } catch { files = new string[0]; }
            foreach (string sd in subDirs)
            {
                if (IsEngineTempPath(sd)) continue;
                if (!IsCloudOrNormalDir(sd)) continue;
                string sdFull = SafeFullPath(sd);
                if (sdFull == null) continue;
                string r = RelOf(root, sdFull);
                dirRels.Add(r);
                if (depth < 40) stack.Push(new KeyValuePair<string, int>(sdFull, depth + 1));
            }
            foreach (string f in files)
            {
                try
                {
                    if (IsEngineTempPath(f)) continue;
                    string fn = Path.GetFileName(f);
                    FileInfo fi = new FileInfo(f);
                    if (!fi.Exists) continue;
                    string rel = RelOf(root, f);
                    string nm = rel.Substring(rel.LastIndexOf('/') + 1);
                    scanned.Add(new VxEntry { RelPath = rel, Name = nm, IsDir = false, Size = fi.Length, MtimeUtcTicks = fi.LastWriteTimeUtc.Ticks, Classification = Classify(nm, fi.Length), Mode = "indexed" });
                }
                catch { }
            }
        }
        List<ScanAction> cacheList = new List<ScanAction>();
        List<ScanAction> changeList = new List<ScanAction>();
        List<ScanAction> newDelList = new List<ScanAction>();
        List<ScanAction> retryDelList = new List<ScanAction>();
        string srcLabel = root;
        double nowU = NowUnix();
        lock (stateLock)
        {
            // Drop the scan if this folder was unwatched while the scan was running (prevents stale status/files).
            if (!watchedFolders.Exists(delegate(string w) { return w.TrimEnd('\\').Equals(rootNorm, StringComparison.OrdinalIgnoreCase); })) return;
            VxSource s;
            if (!sources.TryGetValue(id, out s))
            {
                string label = Path.GetFileName(rootNorm); if (string.IsNullOrEmpty(label)) label = root;
                s = new VxSource { Id = id, Type = "folder", Label = label, RootPath = root, CreatedAt = nowU };
                sources[id] = s;
            }
            s.Label = Path.GetFileName(rootNorm); if (string.IsNullOrEmpty(s.Label)) s.Label = root;
            srcLabel = s.Label ?? s.Id;
            s.RootPath = root; s.Connected = true; if (s.Status != "watching") s.Status = "watching";
            s.LastScanAt = nowU; s.ScanSeconds = Math.Max(0, nowU - t0);
            bool changed = false;
            HashSet<string> seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            foreach (string dr in dirRels)
            {
                seen.Add(dr);
                VxEntry e;
                if (!s.Entries.TryGetValue(dr, out e)) { e = new VxEntry { RelPath = dr, Name = dr.Substring(dr.LastIndexOf('/') + 1), IsDir = true, Mode = "dir" }; s.Entries[dr] = e; changed = true; }
                if (e.Deleted) { e.Deleted = false; changed = true; }
                e.IsDir = true;
            }
            foreach (VxEntry e in scanned)
            {
                seen.Add(e.RelPath);
                VxEntry old;
                if (s.Entries.TryGetValue(e.RelPath, out old))
                {
                    // unchanged stored version
                    if (old.Mode == "full" && !old.Deleted && old.Size == e.Size && old.MtimeUtcTicks == e.MtimeUtcTicks && old.VersionId > 0)
                    {
                        if (old.Error != null) { old.Error = null; changed = true; }
                        cacheList.Add(new ScanAction { Rel = e.RelPath, Abs = FolderAbs(root, e.RelPath), Name = e.Name, Size = e.Size, OldMtime = e.MtimeUtcTicks, Kind = "cache" });
                        continue;
                    }
                    // unchanged lazy (index-only) file: zero-copy on disk, RAM safety buffer refreshed outside lock
                    if (old.Mode == "indexed" && !old.Deleted && old.Size == e.Size && old.MtimeUtcTicks == e.MtimeUtcTicks)
                    {
                        if (old.Error != null) { old.Error = null; changed = true; }
                        cacheList.Add(new ScanAction { Rel = e.RelPath, Abs = FolderAbs(root, e.RelPath), Name = e.Name, Size = e.Size, OldMtime = e.MtimeUtcTicks, Kind = "cache" });
                        continue;
                    }
                    // already queued or backing off with same metadata: retry only once backoff has elapsed, keep Error visible
                    if (old.Mode == "pending" && !old.Deleted && old.Size == e.Size && old.MtimeUtcTicks == e.MtimeUtcTicks)
                    {
                        double ra = 0; retryAfter.TryGetValue(id + "|" + e.RelPath, out ra);
                        if (nowU >= ra) EnqueueTask(id, e.RelPath, "watchdog");
                        continue;
                    }
                    // content changed (or file re-appeared): copy-on-write snapshot now; prior content from RAM buffer becomes "before" version
                    long priorMtime = old.MtimeUtcTicks;
                    old.Size = e.Size; old.MtimeUtcTicks = e.MtimeUtcTicks; old.Classification = e.Classification; old.Deleted = false; old.Error = null; old.Mode = "pending"; old.IsDir = false; old.Name = e.Name;
                    changed = true;
                    changeList.Add(new ScanAction { Rel = e.RelPath, Abs = FolderAbs(root, e.RelPath), Name = e.Name, Size = e.Size, OldMtime = priorMtime, Kind = "change" });
                }
                else
                {
                    // NEW file in a watched folder: lazy index only on disk (0 MB chunks) - RAM safety buffer filled below
                    s.Entries[e.RelPath] = e;
                    changed = true;
                    cacheList.Add(new ScanAction { Rel = e.RelPath, Abs = FolderAbs(root, e.RelPath), Name = e.Name, Size = e.Size, OldMtime = e.MtimeUtcTicks, Kind = "cache" });
                }
            }
            foreach (VxEntry old in s.Entries.Values)
            {
                if (old.IsDir) continue;
                string key = id + "|" + old.RelPath;
                if (!seen.Contains(old.RelPath) && !old.Deleted)
                {
                    old.Deleted = true; changed = true;
                    if (old.VersionId > 0)
                    {
                        AddEvent("deleted", srcLabel + ": " + old.RelPath + " (versions kept)");
                        rescueNextTry.Remove(key);
                    }
                    else
                    {
                        newDelList.Add(new ScanAction { Rel = old.RelPath, Abs = Path.Combine(root, old.RelPath.Replace('/', '\\')), Name = old.Name, OldMtime = old.MtimeUtcTicks, Kind = "delete" });
                        rescueNextTry[key] = nowU + 20.0;
                    }
                }
                else if (old.Deleted && old.VersionId == 0 && !seen.Contains(old.RelPath))
                {
                    // Keep retrying Recycle Bin rescue periodically (covers files deleted before an engine update/restart whose $R is still present).
                    double due;
                    if ((!rescueNextTry.TryGetValue(key, out due) || nowU >= due) && !queued.Contains(key))
                    {
                        rescueNextTry[key] = nowU + 20.0;
                        retryDelList.Add(new ScanAction { Rel = old.RelPath, Abs = Path.Combine(root, old.RelPath.Replace('/', '\\')), Name = old.Name, OldMtime = old.MtimeUtcTicks, Kind = "retry" });
                    }
                }
            }
            if (changed) { revision++; dirty = true; }
        }
        // Disk reads / RAM decompression / Recycle Bin staging happen OUTSIDE stateLock so the portal stays responsive.
        cacheList.Sort(delegate(ScanAction a, ScanAction b) { return a.Size.CompareTo(b.Size); });
        int maxCache = Math.Min(cacheList.Count, 4000);
        for (int i = 0; i < maxCache; i++)
        {
            if (stopRequested) break;
            ScanAction c = cacheList[i];
            EnsurePriorCached(id, c.Rel, c.Abs, c.Name, c.Size, c.OldMtime);
        }
        foreach (ScanAction ch in changeList)
        {
            if (stopRequested) break;
            byte[] priorBytes = PeekPrior(id, ch.Rel);
            EnqueueTask(id, ch.Rel, "watchdog", null, priorBytes, ch.OldMtime);
            EnsurePriorCached(id, ch.Rel, ch.Abs, ch.Name, ch.Size, ch.OldMtime);
        }
        Dictionary<string, string> recycleMap = null;
        if (newDelList.Count > 0 || retryDelList.Count > 0) recycleMap = RecycleContentMap();
        foreach (ScanAction d in newDelList) RescueDeletedEntry(id, root, srcLabel, d.Rel, d.OldMtime, true, recycleMap);
        foreach (ScanAction d in retryDelList) RescueDeletedEntry(id, root, srcLabel, d.Rel, d.OldMtime, false, recycleMap);
    }

    // ---------------------------------------------------------------- task execution
    static int ReadFull(Stream fs, byte[] buf, int count)
    {
        int total = 0;
        while (total < count)
        {
            int n = fs.Read(buf, total, count - total);
            if (n <= 0) break;
            total += n;
        }
        return total;
    }

    static VxTask DequeueNext()
    {
        while (true)
        {
            VxTask t;
            lock (stateLock)
            {
                if (taskQueue.Count == 0) return null;
                t = taskQueue.Dequeue();
            }
            VxSource s = GetSource(t.SourceId);
            if (s == null || (!s.Connected && string.IsNullOrEmpty(t.AbsOverride)))
            {
                lock (stateLock) { queued.Remove(t.SourceId + "|" + t.RelPath); }
                continue;
            }
            VxEntry e;
            lock (stateLock)
            {
                if (!s.Entries.TryGetValue(t.RelPath, out e) || e.IsDir) { queued.Remove(t.SourceId + "|" + t.RelPath); continue; }
                if (e.Deleted && string.IsNullOrEmpty(t.AbsOverride)) { queued.Remove(t.SourceId + "|" + t.RelPath); continue; }
                inFlightKey = t.SourceId + "|" + t.RelPath;
            }
            return t;
        }
    }

    // ---------------------------------------------------------------- content-defined chunking (Gear, ~64 KB average)
    static readonly ulong[] CdcGear = BuildGearTable();

    static ulong[] BuildGearTable()
    {
        ulong[] g = new ulong[256];
        unchecked
        {
            ulong x = 0x9E3779B97F4A7C15UL;
            for (int i = 0; i < 256; i++)
            {
                x += 0x9E3779B97F4A7C15UL;
                ulong z = x;
                z = (z ^ (z >> 30)) * 0xBF58476D1CE4E5B9UL;
                z = (z ^ (z >> 27)) * 0x94D049BB133111EBUL;
                g[i] = z ^ (z >> 31);
            }
        }
        return g;
    }

    // Parse a Windows Recycle Bin $I metadata file. Returns original full path (or null if invalid).
    // v1 layout: version(4)=1, origSize int64(8), deleted FILETIME(8 at 16), path UTF-16 fixed 520 bytes(at 24).
    // v2 layout (Win10/11): version(4)=2, origSize int64(8), deleted FILETIME(8 at 16), charCount uint32(at 24), path UTF-16(at 28).
    internal static string ParseRecycleInfo(byte[] data, int read, out long origSize, out DateTime deletedUtc)
    {
        origSize = -1; deletedUtc = DateTime.MinValue;
        if (data == null || read < 24) return null;
        int ver = BitConverter.ToInt32(data, 0);
        origSize = BitConverter.ToInt64(data, 8);
        try { deletedUtc = DateTime.FromFileTimeUtc(BitConverter.ToInt64(data, 16)); } catch { deletedUtc = DateTime.MinValue; }
        string orig = null;
        if (ver >= 2)
        {
            if (read < 28) return null;
            int cnt = BitConverter.ToInt32(data, 24);
            if (cnt <= 0 || cnt > 32768) return null;
            int availChars = (read - 28) / 2;
            int useChars = Math.Min(cnt, availChars);
            if (useChars <= 0) return null;
            orig = Encoding.Unicode.GetString(data, 28, useChars * 2).TrimEnd('\0');
        }
        else
        {
            int len = Math.Min(read - 24, 520);
            if (len < 4 || (len % 2) != 0) return null;
            orig = Encoding.Unicode.GetString(data, 24, len).TrimEnd('\0');
        }
        return string.IsNullOrEmpty(orig) ? null : orig;
    }

    // Scan the Windows Recycle Bin ($I metadata + matching $R content, ALL ages - no 24h cutoff) on every fixed drive and
    // map the original full path -> best $R content path. Built once per scan and reused for all deletions in that scan.
    static Dictionary<string, string> RecycleContentMap()
    {
        Dictionary<string, string> map = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        Dictionary<string, DateTime> bestAt = new Dictionary<string, DateTime>(StringComparer.OrdinalIgnoreCase);
        try
        {
            List<string> roots = new List<string>();
            try
            {
                foreach (DriveInfo d in DriveInfo.GetDrives())
                {
                    try
                    {
                        if (!d.IsReady) continue;
                        if (d.DriveType != DriveType.Fixed) continue;
                        roots.Add(d.RootDirectory.FullName);
                    }
                    catch { }
                }
            }
            catch { }
            foreach (string root in roots)
            {
                string rb = Path.Combine(root, "$Recycle.Bin");
                string[] sidDirs;
                try { if (!Directory.Exists(rb)) continue; sidDirs = Directory.GetDirectories(rb); } catch { continue; }
                foreach (string sidDir in sidDirs)
                {
                    string[] infos;
                    try { infos = Directory.GetFiles(sidDir, "$I*"); } catch { continue; }
                    foreach (string info in infos)
                    {
                        try
                        {
                            FileInfo fi = new FileInfo(info);
                            long flen = fi.Length;
                            if (flen < 28 || flen > 1048576) continue;
                            byte[] data = new byte[(int)flen];
                            int read = 0;
                            using (FileStream fs = new FileStream(info, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
                            {
                                int n;
                                while (read < data.Length && (n = fs.Read(data, read, data.Length - read)) > 0) read += n;
                            }
                            long origSize; DateTime delTime;
                            string orig = ParseRecycleInfo(data, read, out origSize, out delTime);
                            if (orig == null) continue;
                            string normOrig;
                            try { normOrig = Path.GetFullPath(orig); } catch { normOrig = orig; }
                            int star = info.LastIndexOf("$I", StringComparison.Ordinal);
                            if (star < 0) continue;
                            string content = Path.Combine(sidDir, "$R" + info.Substring(star + 2));
                            FileInfo cfi = new FileInfo(content);
                            if (!cfi.Exists) continue;
                            if (origSize >= 0 && cfi.Length != origSize) continue;
                            DateTime dt = delTime != DateTime.MinValue ? delTime : fi.LastWriteTimeUtc;
                            DateTime prev;
                            if (bestAt.TryGetValue(normOrig, out prev) && prev >= dt) continue;
                            bestAt[normOrig] = dt;
                            map[normOrig] = content;
                        }
                        catch { }
                    }
                }
            }
        }
        catch { }
        return map;
    }

    static string FindRecycleContent(string originalAbsPath, Dictionary<string, string> map)
    {
        try
        {
            string pathFull = Path.GetFullPath(originalAbsPath);
            if (map == null) map = RecycleContentMap();
            string hit;
            if (map.TryGetValue(pathFull, out hit) && File.Exists(hit)) return hit;
            return null;
        }
        catch { return null; }
    }

    static string SnapshotStream(VxSource s, string relPath, Stream input, long mtTicks, string reason, out long total)
    {
        RefreshChunkBounds();
        int avgC = chunkAvg, minC = chunkMin, maxC = chunkMax;
        int bits = 0; while ((1L << bits) < (long)avgC && bits < 30) bits++;
        ulong mask = (ulong)((1UL << bits) - 1UL);
        byte[] rbuf = new byte[1 << 18];
        int rpos = 0, rlen = 0;
        byte[] cbuf = new byte[maxC];
        int clen = 0; ulong hroll = 0;
        List<VxChunkRef> manifest = new List<VxChunkRef>();
        total = 0;
        string fileHash;
        using (SHA256 overall = SHA256.Create())
        {
            while (true)
            {
                if (rpos >= rlen)
                {
                    if (stopRequested) throw new OperationCanceledException("stop");
                    if (Interlocked.CompareExchange(ref deviceEvent, 0, 0) != 0) SyncDrives();
                    VxSource cur = GetSource(s.Id);
                    bool memoryRescue = (reason == "memory-rescue" || reason == "recycle-rescue");
                    if (cur == null || (!cur.Connected && !memoryRescue)) throw new OperationCanceledException("source-offline");
                    rlen = input.Read(rbuf, 0, rbuf.Length);
                    rpos = 0;
                    if (rlen <= 0) break;
                }
                byte b = rbuf[rpos++];
                cbuf[clen++] = b;
                unchecked { hroll = (hroll << 1) + CdcGear[b]; }
                if (clen >= minC && ((hroll & mask) == 0 || clen >= maxC))
                {
                    string ch = Sha256Hex(cbuf, 0, clen);
                    EnsureChunk(ch, cbuf, clen);
                    overall.TransformBlock(cbuf, 0, clen, null, 0);
                    manifest.Add(new VxChunkRef { Hash = ch, Length = clen });
                    total += clen;
                    clen = 0; hroll = 0;
                }
            }
            if (clen > 0)
            {
                string ch = Sha256Hex(cbuf, 0, clen);
                EnsureChunk(ch, cbuf, clen);
                overall.TransformBlock(cbuf, 0, clen, null, 0);
                manifest.Add(new VxChunkRef { Hash = ch, Length = clen });
                total += clen;
            }
            overall.TransformFinalBlock(new byte[0], 0, 0);
            fileHash = Hex(overall.Hash);
        }
        double now = NowUnix();
        string name = relPath.Substring(relPath.LastIndexOf('/') + 1);
        bool rescue = (reason == "recycle-rescue" || reason == "memory-rescue");
        lock (stateLock)
        {
            VxSource current;
            if (!sources.TryGetValue(s.Id, out current) || !object.ReferenceEquals(current, s))
            {
                // Source was removed while this snapshot was streaming: drop it and free any newly written chunks.
                DeleteUnreferencedChunksLocked();
                revision++; dirty = true;
                throw new OperationCanceledException("source-removed");
            }
            VxEntry e;
            if (!s.Entries.TryGetValue(relPath, out e)) { e = new VxEntry { RelPath = relPath, Name = name, IsDir = false }; s.Entries[relPath] = e; }
            VxVersion latest = null;
            for (int i = s.Versions.Count - 1; i >= 0; i--) { if (s.Versions[i].RelPath.Equals(relPath, StringComparison.OrdinalIgnoreCase)) { latest = s.Versions[i]; break; } }
            if (latest != null && latest.Hash == fileHash && latest.Size == total)
            {
                e.VersionId = latest.Id; e.Hash = fileHash; e.Size = total;
                if (!rescue)
                {
                    e.Mode = "full"; e.MtimeUtcTicks = mtTicks; e.Deleted = false; e.Error = null; e.Classification = Classify(name, total); e.IsDir = false;
                }
            }
            else
            {
                int vid = nextVersionId++;
                VxVersion v = new VxVersion { Id = vid, SourceId = s.Id, RelPath = relPath, Name = name, Size = total, MtimeUtcTicks = mtTicks, CreatedAt = now, Reason = reason, Hash = fileHash, Chunks = manifest };
                s.Versions.Add(v); versionsById[vid] = v;
                e.VersionId = vid; e.Hash = fileHash; e.Size = total;
                if (!rescue)
                {
                    e.Mode = "full"; e.MtimeUtcTicks = mtTicks; e.Deleted = false; e.Error = null; e.Classification = Classify(name, total); e.IsDir = false;
                }
                string suffix = reason == "recycle-rescue" ? ", recovered from Recycle Bin" : (reason == "memory-rescue" ? ", recovered from pre-overwrite buffer" : (reason == "pre-overwrite" ? ", pre-overwrite version" : ""));
                AddEvent(rescue ? "rescue" : "snapshot", (s.Label ?? s.Id) + ": " + relPath + " (" + total + " bytes" + suffix + ")");
            }
            s.LastScanAt = now;
            revision++; dirty = true;
        }
        return fileHash;
    }

    static void ShadowTaskExecute(VxTask t)
    {
        VxSource s = GetSource(t.SourceId);
        if (s == null) { CleanupStagedTaskFile(t); return; }
        string key = t.SourceId + "|" + t.RelPath;
        string reason = string.IsNullOrEmpty(t.Reason) ? "watchdog" : t.Reason;
        bool memoryRescue = (t.AbsOverride == "@memory");
        bool rescue = (reason == "recycle-rescue" || reason == "memory-rescue");
        string abs = memoryRescue ? "" : (string.IsNullOrEmpty(t.AbsOverride) ? Path.Combine(s.RootPath, t.RelPath.Replace('/', '\\')) : t.AbsOverride);
        FileStream fs = null;
        try
        {
            if (memoryRescue)
            {
                if (t.PriorBytes == null)
                {
                    lock (stateLock)
                    {
                        VxEntry e0;
                        if (s.Entries.TryGetValue(t.RelPath, out e0) && e0.VersionId == 0) { e0.Mode = "indexed"; e0.Error = null; }
                        queued.Remove(key); if (inFlightKey == key) inFlightKey = null;
                        revision++; dirty = true;
                    }
                    return;
                }
                long mt0 = t.PriorMtime;
                long tot0;
                using (MemoryStream ms = new MemoryStream(t.PriorBytes, false))
                    SnapshotStream(s, t.RelPath, ms, mt0, "memory-rescue", out tot0);
                lock (stateLock)
                {
                    VxEntry e1;
                    if (s.Entries.TryGetValue(t.RelPath, out e1))
                    {
                        e1.Deleted = true; e1.Mode = "full"; e1.Error = null;
                        if (e1.MtimeUtcTicks == 0) e1.MtimeUtcTicks = mt0;
                        e1.Size = tot0;
                    }
                    retryAfter.Remove(key); revision++; dirty = true;
                }
                return;
            }
            FileInfo fi = new FileInfo(abs);
            if (!fi.Exists)
            {
                lock (stateLock)
                {
                    VxEntry e;
                    if (s.Entries.TryGetValue(t.RelPath, out e)) { e.Deleted = true; e.Mode = e.VersionId > 0 ? "full" : "indexed"; e.Error = null; }
                    retryAfter.Remove(key); revision++; dirty = true;
                }
                return;
            }
            long size = fi.Length, mt = fi.LastWriteTimeUtc.Ticks;
            if (!rescue && t.PriorBytes != null)
            {
                bool same = false;
                try
                {
                    if (size == t.PriorBytes.Length)
                    {
                        byte[] cur = new byte[t.PriorBytes.Length];
                        using (FileStream chk = new FileStream(abs, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
                        {
                            int got = 0;
                            while (got < cur.Length) { int n = chk.Read(cur, got, cur.Length - got); if (n <= 0) break; got += n; }
                            same = (got == cur.Length && Sha256Hex(cur, 0, cur.Length) == Sha256Hex(t.PriorBytes, 0, t.PriorBytes.Length));
                        }
                    }
                }
                catch { same = false; }
                if (same)
                {
                    lock (stateLock)
                    {
                        VxEntry e2;
                        if (s.Entries.TryGetValue(t.RelPath, out e2)) { e2.Mode = (e2.VersionId > 0 ? "full" : "indexed"); e2.MtimeUtcTicks = mt; e2.Error = null; }
                        retryAfter.Remove(key); revision++; dirty = true;
                    }
                    return;
                }
                long ptot;
                using (MemoryStream pms = new MemoryStream(t.PriorBytes, false))
                    SnapshotStream(s, t.RelPath, pms, t.PriorMtime > 0 ? t.PriorMtime : mt, "pre-overwrite", out ptot);
            }
            fs = new FileStream(abs, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete, 1 << 16, FileOptions.SequentialScan);
            long total;
            long snapMt = (rescue && t.PriorMtime > 0) ? t.PriorMtime : mt;
            SnapshotStream(s, t.RelPath, fs, snapMt, reason, out total);
            lock (stateLock)
            {
                VxEntry e;
                if (s.Entries.TryGetValue(t.RelPath, out e))
                {
                    e.Deleted = rescue;
                    e.Mode = "full";
                    e.Error = null;
                    e.Size = total;
                    if (!rescue) e.MtimeUtcTicks = mt;
                    e.Classification = Classify(e.Name, e.Size);
                }
                retryAfter.Remove(key);
                revision++; dirty = true;
            }
            if (!rescue) RememberPriorFromDisk(s, t.RelPath, abs, size);
        }
        catch (OperationCanceledException)
        {
            lock (stateLock)
            {
                VxSource current;
                bool stillThere = sources.TryGetValue(t.SourceId, out current) && object.ReferenceEquals(current, s);
                if (stillThere)
                {
                    VxEntry e;
                    if (s.Entries.TryGetValue(t.RelPath, out e)) { e.Mode = (e.Deleted && e.VersionId == 0) ? "indexed" : "pending"; }
                    revision++; dirty = true;
                }
                // Free chunks written by a cancelled/aborted stream that were never committed to a version.
                DeleteUnreferencedChunksLocked();
            }
        }
        catch (Exception ex)
        {
            bool offline = !s.Connected;
            lock (stateLock)
            {
                VxEntry e;
                if (s.Entries.TryGetValue(t.RelPath, out e))
                {
                    e.Error = ex.Message;
                    e.Mode = (e.Deleted && e.VersionId == 0) ? "indexed" : "pending";
                    if (e.Mode == "indexed") e.Error = null;
                }
                retryAfter[key] = NowUnix() + 25;
                if (rescue) rescueNextTry[key] = NowUnix() + 20.0;
                revision++; dirty = true;
                if (!offline) AddEvent("error", t.RelPath + ": " + ex.Message);
            }
        }
        finally
        {
            if (fs != null) { try { fs.Dispose(); } catch { } }
            CleanupStagedTaskFile(t);
            lock (stateLock) { queued.Remove(key); if (inFlightKey == key) inFlightKey = null; }
        }
    }

    static void RefreshStatuses()
    {
        lock (stateLock)
        {
            foreach (VxSource s in sources.Values)
            {
                if (s.Type == "drive")
                {
                    if (!s.Connected) { if (s.Status != "offline") { s.Status = "offline"; revision++; dirty = true; } continue; }
                    bool pend = false;
                    foreach (VxEntry e in s.Entries.Values) { if (!e.IsDir && !e.Deleted && e.Mode == "pending") { pend = true; break; } }
                    string want = (pend || HasQueuedFor(s.Id)) ? "shadowing" : "complete";
                    if (s.Status != want) { s.Status = want; revision++; dirty = true; }
                }
                else if (s.Type == "folder")
                {
                    string want = s.Connected ? "watching" : (s.Status == "paused" ? "paused" : "offline");
                    if (s.Status != want) { s.Status = want; revision++; dirty = true; }
                }
            }
        }
    }

    // ---------------------------------------------------------------- restore
    static string SafeTarget(string baseDir, string rel)
    {
        string root = Path.GetFullPath(baseDir);
        if (!root.EndsWith("\\")) root += "\\";
        string[] parts = rel.Replace('\\', '/').Split(new char[] { '/' }, StringSplitOptions.RemoveEmptyEntries);
        string cur = root;
        foreach (string p in parts)
        {
            if (p == "." || p == ".." || p.IndexOf(':') >= 0 || p.IndexOfAny(Path.GetInvalidFileNameChars()) >= 0) throw new Exception("Unsafe relative path");
            cur = Path.Combine(cur, p);
        }
        string full = Path.GetFullPath(cur);
        if (!full.StartsWith(root, StringComparison.OrdinalIgnoreCase)) throw new Exception("Path escapes restore directory");
        return full;
    }

    static long RestoreVersionTo(string relPath, int versionId, string targetDir, out long bytes, out bool verified)
    {
        bytes = 0; verified = false;
        VxVersion v;
        lock (stateLock) { versionsById.TryGetValue(versionId, out v); }
        if (v == null) throw new Exception("Version not found");
        string target = SafeTarget(targetDir, relPath);
        string parent = Path.GetDirectoryName(target);
        if (!string.IsNullOrEmpty(parent)) Directory.CreateDirectory(parent);
        string tmp = target + ".vxtmp";
        using (SHA256 sha = SHA256.Create())
        {
            using (FileStream fs = new FileStream(tmp, FileMode.Create, FileAccess.Write, FileShare.None, 1 << 16))
            {
                foreach (VxChunkRef cr in v.Chunks)
                {
                    byte[] data = ReadChunk(cr.Hash);
                    fs.Write(data, 0, data.Length);
                    sha.TransformBlock(data, 0, data.Length, null, 0);
                    bytes += data.Length;
                }
            }
            sha.TransformFinalBlock(new byte[0], 0, 0);
            verified = (Hex(sha.Hash) == (v.Hash ?? ""));
        }
        if (File.Exists(target)) File.Delete(target);
        File.Move(tmp, target);
        try { File.SetLastWriteTimeUtc(target, new DateTime(v.MtimeUtcTicks, DateTimeKind.Utc)); } catch { }
        return bytes;
    }

    // ---------------------------------------------------------------- JSON builders
    static string JStr(string s)
    {
        if (s == null) return "\"\"";
        StringBuilder sb = new StringBuilder(s.Length + 8);
        sb.Append('"');
        foreach (char ch in s)
        {
            switch (ch)
            {
                case '"': sb.Append("\\\""); break;
                case '\\': sb.Append("\\\\"); break;
                case '\n': sb.Append("\\n"); break;
                case '\r': sb.Append("\\r"); break;
                case '\t': sb.Append("\\t"); break;
                default:
                    if (ch < 32) sb.Append("\\u").Append(((int)ch).ToString("x4")); else sb.Append(ch);
                    break;
            }
        }
        sb.Append('"');
        return sb.ToString();
    }

    static string BuildOverviewJson()
    {
        StringBuilder sb = new StringBuilder(8192);
        lock (stateLock)
        {
            long logical = 0, fullBytes = 0, pendingBytes = 0, indexedBytes = 0, fullFiles = 0, pendingFiles = 0, indexedFiles = 0, filesTotal = 0, versionsTotal = 0;
            long chunkPlain = 0, chunkStored = 0;
            foreach (VxChunkInfo c in chunks.Values) { chunkPlain += c.Plain; chunkStored += c.Stored; }
            long indexBytes = 0;
            try { if (File.Exists(indexFile)) indexBytes = new FileInfo(indexFile).Length; } catch { }
            List<VxSource> slist = new List<VxSource>(sources.Values);
            slist.Sort(delegate(VxSource a, VxSource b)
            {
                int c = string.Compare(a.Type, b.Type, StringComparison.Ordinal);
                if (c != 0) return c;
                return string.Compare(a.Label ?? a.Id, b.Label ?? b.Id, StringComparison.OrdinalIgnoreCase);
            });
            Dictionary<string, long[]> per = new Dictionary<string, long[]>();
            foreach (VxSource s in slist)
            {
                long tf = 0, tb = 0, ff = 0, fb = 0, pf = 0, pb = 0, xf = 0, xb = 0;
                foreach (VxEntry e in s.Entries.Values)
                {
                    if (e.IsDir || e.Deleted) continue;
                    tf++; tb += e.Size;
                    if (e.Mode == "full") { ff++; fb += e.Size; }
                    else if (e.Mode == "pending") { pf++; pb += e.Size; }
                    else { xf++; xb += e.Size; }
                }
                per[s.Id] = new long[] { tf, tb, ff, fb, pf, pb, xf, xb };
                filesTotal += tf; logical += tb; fullFiles += ff; fullBytes += fb; pendingFiles += pf; pendingBytes += pb; indexedFiles += xf; indexedBytes += xb; versionsTotal += s.Versions.Count;
            }
            long vaultBytes = chunkStored + indexBytes;
            long saved = logical > vaultBytes ? logical - vaultBytes : 0;
            double pct = logical > 0 ? Math.Round((double)saved * 1000.0 / (double)logical) / 10.0 : 0;
            long dedupSaved = logical > chunkPlain ? logical - chunkPlain : 0;
            long compressSaved = chunkPlain > chunkStored ? chunkPlain - chunkStored : 0;
            double dedupPct = logical > 0 ? Math.Round((double)dedupSaved * 1000.0 / (double)logical) / 10.0 : 0;
            double compPct = chunkPlain > 0 ? Math.Round((double)compressSaved * 1000.0 / (double)chunkPlain) / 10.0 : 0;
            sb.Append("{\"stats\":{");
            sb.Append("\"logical_source_bytes\":").Append(logical);
            sb.Append(",\"vault_bytes\":").Append(vaultBytes);
            sb.Append(",\"saved_bytes\":").Append(saved);
            sb.Append(",\"saved_percent\":").Append(Fmt(pct));
            sb.Append(",\"dedup_saved_bytes\":").Append(dedupSaved).Append(",\"dedup_percent\":").Append(Fmt(dedupPct));
            sb.Append(",\"compression_saved_bytes\":").Append(compressSaved).Append(",\"compression_percent\":").Append(Fmt(compPct));
            sb.Append(",\"full_files\":").Append(fullFiles).Append(",\"full_bytes\":").Append(fullBytes);
            sb.Append(",\"indexed_files\":").Append(indexedFiles).Append(",\"indexed_bytes\":").Append(indexedBytes);
            sb.Append(",\"proxy_files\":0,\"proxy_bytes\":0");
            sb.Append(",\"pending_files\":").Append(pendingFiles).Append(",\"pending_bytes\":").Append(pendingBytes);
            sb.Append(",\"files_total\":").Append(filesTotal);
            sb.Append(",\"unique_chunks\":").Append(chunks.Count);
            sb.Append(",\"chunk_plain_bytes\":").Append(chunkPlain).Append(",\"chunk_stored_bytes\":").Append(chunkStored);
            sb.Append(",\"chunk_avg\":").Append(chunkAvg);
            sb.Append(",\"versions\":").Append(versionsTotal).Append(",\"sources\":").Append(sources.Count);
            sb.Append(",\"revision\":").Append(revision);
            sb.Append(",\"vault_path\":").Append(JStr(dataDir ?? ""));
            sb.Append(",\"retention_days\":").Append(retentionDays).Append(",\"clip_retention_days\":").Append(clipRetentionDays);
            sb.Append(",\"watched_folders\":[");
            for (int i = 0; i < watchedFolders.Count; i++) { if (i > 0) sb.Append(','); sb.Append(JStr(watchedFolders[i])); }
            sb.Append("]}");
            sb.Append(",\"sources\":[");
            for (int i = 0; i < slist.Count; i++)
            {
                VxSource s = slist[i];
                long[] c = per[s.Id];
                if (i > 0) sb.Append(',');
                sb.Append("{\"id\":").Append(JStr(s.Id)).Append(",\"type\":").Append(JStr(s.Type)).Append(",\"label\":").Append(JStr(s.Label ?? s.Id)).Append(",\"root_path\":").Append(JStr(s.RootPath ?? "")).Append(",\"connected\":").Append(s.Connected ? "true" : "false").Append(",\"status\":").Append(JStr(s.Status ?? "")).Append(",\"total_files\":").Append(c[0]).Append(",\"total_bytes\":").Append(c[1]).Append(",\"full_files\":").Append(c[2]).Append(",\"full_bytes\":").Append(c[3]).Append(",\"proxy_files\":0,\"proxy_bytes\":0,\"pending_files\":").Append(c[4]).Append(",\"pending_bytes\":").Append(c[5]).Append(",\"indexed_files\":").Append(c[6]).Append(",\"indexed_bytes\":").Append(c[7]).Append(",\"versions\":").Append(s.Versions.Count).Append(",\"last_scan_at\":").Append(Fmt(s.LastScanAt)).Append(",\"scan_seconds\":").Append(Fmt(s.ScanSeconds)).Append(",\"blueprint_ready\":").Append(s.BlueprintReady ? "true" : "false").Append('}');
            }
            sb.Append("],\"watched_folders\":[");
            for (int i = 0; i < watchedFolders.Count; i++) { if (i > 0) sb.Append(','); sb.Append(JStr(watchedFolders[i])); }
            sb.Append("],\"events\":[");
            int start = Math.Max(0, events.Count - 40);
            bool firstEv = true;
            for (int i = events.Count - 1; i >= start; i--)
            {
                VxEvent ev = events[i];
                if (!firstEv) sb.Append(',');
                firstEv = false;
                sb.Append("{\"id\":").Append(ev.Id).Append(",\"ts\":").Append(Fmt(ev.Ts)).Append(",\"kind\":").Append(JStr(ev.Kind)).Append(",\"detail\":").Append(JStr(ev.Detail)).Append('}');
            }
            sb.Append("],\"version\":\"" + VER + "\",\"engine\":\"launcher\"}");
        }
        return sb.ToString();
    }

    // A deleted entry is listed (and restorable/downloadable) ONLY when its stored snapshot content is really in the vault.
    // Deleted entries without stored content stay hidden in the index (and keep retrying Recycle Bin / RAM rescue in the background).
    static bool IsRecoverableDeletedLocked(VxEntry e)
    {
        if (e == null || !e.Deleted || e.IsDir) return false;
        VxVersion v;
        if (e.VersionId <= 0 || !versionsById.TryGetValue(e.VersionId, out v)) return false;
        foreach (VxChunkRef cr in v.Chunks) if (!chunks.ContainsKey(cr.Hash)) return false;
        return true;
    }

    static string BuildFilesJson(string sourceId)
    {
        lock (stateLock)
        {
            VxSource s;
            if (!sources.TryGetValue(sourceId, out s)) return null;
            Dictionary<string, int> vcount = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
            foreach (VxVersion v in s.Versions) { int c; vcount.TryGetValue(v.RelPath, out c); vcount[v.RelPath] = c + 1; }
            List<VxEntry> list = new List<VxEntry>();
            foreach (VxEntry en in s.Entries.Values)
            {
                if (en.Deleted && !IsRecoverableDeletedLocked(en)) continue;
                list.Add(en);
            }
            list.Sort(delegate(VxEntry a, VxEntry b) { return string.Compare(a.RelPath, b.RelPath, StringComparison.OrdinalIgnoreCase); });
            StringBuilder sb = new StringBuilder(16384);
            sb.Append("{\"source_id\":").Append(JStr(s.Id)).Append(",\"items\":[");
            int max = Math.Min(list.Count, 100000);
            DateTime epoch = new DateTime(1970, 1, 1, 0, 0, 0, DateTimeKind.Utc);
            for (int i = 0; i < max; i++)
            {
                VxEntry e = list[i];
                int vc; vcount.TryGetValue(e.RelPath, out vc);
                if (i > 0) sb.Append(',');
                double mtimeSec = 0;
                try { mtimeSec = new DateTime(e.MtimeUtcTicks, DateTimeKind.Utc).Subtract(epoch).TotalSeconds; } catch { }
                sb.Append("{\"rel_path\":").Append(JStr(e.RelPath)).Append(",\"name\":").Append(JStr(e.Name)).Append(",\"is_dir\":").Append(e.IsDir ? "true" : "false").Append(",\"size\":").Append(e.Size).Append(",\"mtime\":").Append(Fmt(mtimeSec)).Append(",\"mode\":").Append(JStr(e.Mode ?? "pending")).Append(",\"deleted\":").Append(e.Deleted ? "true" : "false").Append(",\"version_id\":").Append(e.VersionId).Append(",\"versions_count\":").Append(vc).Append(",\"classification\":").Append(JStr(e.Classification ?? "")).Append(",\"error\":").Append(JStr(e.Error ?? "")).Append('}');
            }
            sb.Append("],\"truncated\":").Append(list.Count > max ? "true" : "false").Append('}');
            return sb.ToString();
        }
    }

    static string BuildVersionsJson(string sourceId, string rel)
    {
        lock (stateLock)
        {
            VxSource s;
            if (!sources.TryGetValue(sourceId, out s)) return null;
            List<VxVersion> vs = new List<VxVersion>();
            foreach (VxVersion v in s.Versions) if (v.RelPath.Equals(rel, StringComparison.OrdinalIgnoreCase)) vs.Add(v);
            StringBuilder sb = new StringBuilder(1024);
            sb.Append("{\"rel_path\":").Append(JStr(rel)).Append(",\"versions\":[");
            bool first = true;
            for (int i = vs.Count - 1; i >= 0; i--)
            {
                VxVersion v = vs[i];
                if (!first) sb.Append(',');
                first = false;
                sb.Append("{\"id\":").Append(v.Id).Append(",\"version_no\":").Append(i + 1).Append(",\"created_at\":").Append(Fmt(v.CreatedAt)).Append(",\"size\":").Append(v.Size).Append(",\"reason\":").Append(JStr(v.Reason ?? "")).Append(",\"mode\":\"full\"}");
            }
            sb.Append("]}");
            return sb.ToString();
        }
    }

    // ---------------------------------------------------------------- snapshots hub (all saved versions, old vs live)
    static byte[] ReadVersionBytes(VxVersion v)
    {
        try
        {
            using (MemoryStream ms = new MemoryStream())
            {
                foreach (VxChunkRef cr in v.Chunks)
                {
                    byte[] d = ReadChunk(cr.Hash);
                    ms.Write(d, 0, d.Length);
                }
                return ms.ToArray();
            }
        }
        catch { return null; }
    }

    static string SourceAbsPath(VxSource s, string rel)
    {
        try
        {
            if (s == null) return null;
            string root = s.RootPath ?? "";
            if (s.Type == "drive") root = root.TrimEnd('\\') + "\\";
            return FolderAbs(root, rel);
        }
        catch { return null; }
    }

    static double TicksToUnix(long ticks)
    {
        try { return new DateTime(ticks, DateTimeKind.Utc).Subtract(new DateTime(1970, 1, 1, 0, 0, 0, DateTimeKind.Utc)).TotalSeconds; }
        catch { return 0; }
    }

    static bool LooksBinaryBytes(byte[] b)
    {
        if (b == null) return false;
        int check = Math.Min(b.Length, 4000);
        for (int i = 0; i < check; i++) if (b[i] == 0) return true;
        return false;
    }

    static bool IsImageName(string name)
    {
        if (string.IsNullOrEmpty(name)) return false;
        string e = Path.GetExtension(name).ToLowerInvariant();
        return e == ".png" || e == ".jpg" || e == ".jpeg" || e == ".gif" || e == ".bmp" || e == ".webp" || e == ".ico";
    }

    static string ImageContentType(string name)
    {
        string e = Path.GetExtension(name ?? "").ToLowerInvariant();
        if (e == ".png") return "image/png";
        if (e == ".jpg" || e == ".jpeg") return "image/jpeg";
        if (e == ".gif") return "image/gif";
        if (e == ".bmp") return "image/bmp";
        if (e == ".webp") return "image/webp";
        if (e == ".ico") return "image/x-icon";
        return "application/octet-stream";
    }

    static string SafeHeaderFileName(string name)
    {
        StringBuilder fn = new StringBuilder();
        foreach (char ch in (name ?? "shadow-file")) { if (ch > 32 && ch < 127 && ch != '"' && ch != '\\' && ch != '/' && ch != '%') fn.Append(ch); else fn.Append('_'); }
        if (fn.Length == 0) fn.Append("shadow-file");
        return fn.ToString();
    }

    // Never triggers OneDrive/cloud hydration: offline placeholders are reported, not downloaded.
    static void StatLiveFile(string abs, out bool exists, out bool offline, out long size, out long mtimeTicks)
    {
        exists = false; offline = false; size = 0; mtimeTicks = 0;
        try
        {
            if (string.IsNullOrEmpty(abs) || !File.Exists(abs)) return;
            FileInfo fi = new FileInfo(abs);
            size = fi.Length; mtimeTicks = fi.LastWriteTimeUtc.Ticks;
            FileAttributes fa = fi.Attributes;
            offline = ((fa & FileAttributes.Offline) != 0 || ((int)fa & 0x00400000) != 0 || ((int)fa & 0x00040000) != 0);
            exists = true;
        }
        catch { exists = false; }
    }

    // Reads live bytes only when the file is local (not a cloud placeholder). status: ok / missing / offline / too_large / error
    static byte[] ReadLiveFileSafe(string abs, long maxBytes, out string status, out long fullSize, out long mtimeTicks)
    {
        status = "missing"; fullSize = 0; mtimeTicks = 0;
        try
        {
            if (string.IsNullOrEmpty(abs) || !File.Exists(abs)) return null;
            FileInfo fi = new FileInfo(abs);
            fullSize = fi.Length; mtimeTicks = fi.LastWriteTimeUtc.Ticks;
            FileAttributes fa = fi.Attributes;
            if ((fa & FileAttributes.Offline) != 0 || ((int)fa & 0x00400000) != 0 || ((int)fa & 0x00040000) != 0) { status = "offline"; return null; }
            if (maxBytes > 0 && fullSize > maxBytes) { status = "too_large"; return null; }
            using (FileStream fs = new FileStream(abs, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
            using (MemoryStream ms = new MemoryStream(fullSize > 0 && fullSize < 64 * 1024 * 1024 ? (int)fullSize : 0))
            {
                byte[] buf = new byte[65536];
                long total = 0;
                int n;
                while ((n = fs.Read(buf, 0, buf.Length)) > 0)
                {
                    total += n;
                    if (maxBytes > 0 && total > maxBytes) { status = "too_large"; return null; }
                    ms.Write(buf, 0, n);
                }
                fullSize = total;
                status = "ok";
                return ms.ToArray();
            }
        }
        catch { status = "error"; return null; }
    }

    static string SnapshotSourceRowsJson()
    {
        List<VxSource> list = new List<VxSource>();
        foreach (VxSource s in sources.Values) if (s.Versions != null && s.Versions.Count > 0) list.Add(s);
        list.Sort(delegate(VxSource a, VxSource b)
        {
            double la = 0, lb = 0;
            foreach (VxVersion v in a.Versions) if (v.CreatedAt > la) la = v.CreatedAt;
            foreach (VxVersion v in b.Versions) if (v.CreatedAt > lb) lb = v.CreatedAt;
            int c = lb.CompareTo(la); if (c != 0) return c;
            return string.Compare(a.Id ?? "", b.Id ?? "", StringComparison.Ordinal);
        });
        StringBuilder sb = new StringBuilder(4096);
        sb.Append('[');
        bool first = true;
        foreach (VxSource s in list)
        {
            long bytes = 0; double latest = 0; int latestId = 0;
            HashSet<string> files = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            foreach (VxVersion v in s.Versions)
            {
                bytes += v.Size;
                if (v.RelPath != null) files.Add(v.RelPath);
                if (v.CreatedAt > latest || (v.CreatedAt == latest && v.Id > latestId)) { latest = v.CreatedAt; latestId = v.Id; }
            }
            bool watched = s.Type == "drive" ? s.Connected : watchedFolders.Exists(delegate(string w) { return w.Equals(s.RootPath ?? "", StringComparison.OrdinalIgnoreCase); });
            if (!first) sb.Append(',');
            first = false;
            sb.Append("{\"source\":").Append(JStr(s.Id))
              .Append(",\"source_type\":").Append(JStr(s.Type))
              .Append(",\"source_label\":").Append(JStr(s.Label ?? s.Id))
              .Append(",\"source_status\":").Append(JStr(s.Status ?? ""))
              .Append(",\"root_path\":").Append(JStr(s.RootPath ?? ""))
              .Append(",\"watched\":").Append(watched ? "true" : "false")
              .Append(",\"snapshot_count\":").Append(s.Versions.Count)
              .Append(",\"file_count\":").Append(files.Count)
              .Append(",\"total_bytes\":").Append(bytes)
              .Append(",\"latest_at\":").Append(Fmt(latest))
              .Append(",\"latest_id\":").Append(latestId)
              .Append('}');
        }
        sb.Append(']');
        return sb.ToString();
    }

    static string BuildSnapshotSourcesJson()
    {
        lock (stateLock)
        {
            int total = 0; long totalBytes = 0;
            foreach (VxSource s in sources.Values) { if (s.Versions == null) continue; total += s.Versions.Count; foreach (VxVersion v in s.Versions) totalBytes += v.Size; }
            return "{\"sources\":" + SnapshotSourceRowsJson() + ",\"total\":" + total + ",\"total_bytes\":" + totalBytes + "}";
        }
    }

    static string BuildSnapshotsJson()
    {
        lock (stateLock)
        {
            List<VxVersion> all = new List<VxVersion>();
            Dictionary<int, VxSource> owner = new Dictionary<int, VxSource>();
            Dictionary<string, List<VxVersion>> bySrcRel = new Dictionary<string, List<VxVersion>>(StringComparer.OrdinalIgnoreCase);
            foreach (VxSource s in sources.Values)
            {
                foreach (VxVersion v in s.Versions)
                {
                    all.Add(v); owner[v.Id] = s;
                    string k = s.Id + "|" + v.RelPath.ToLowerInvariant();
                    List<VxVersion> l; if (!bySrcRel.TryGetValue(k, out l)) { l = new List<VxVersion>(); bySrcRel[k] = l; }
                    l.Add(v);
                }
            }
            foreach (List<VxVersion> l in bySrcRel.Values) l.Sort(delegate(VxVersion a, VxVersion b) { return a.Id.CompareTo(b.Id); });
            all.Sort(delegate(VxVersion a, VxVersion b) { int c = b.CreatedAt.CompareTo(a.CreatedAt); if (c != 0) return c; return b.Id.CompareTo(a.Id); });
            StringBuilder sb = new StringBuilder(16384);
            sb.Append("{\"snapshots\":[");
            bool first = true;
            long totalBytes = 0;
            foreach (VxVersion v in all)
            {
                VxSource s = owner[v.Id];
                VxEntry e = null;
                s.Entries.TryGetValue(v.RelPath, out e);
                List<VxVersion> sibs; bySrcRel.TryGetValue(s.Id + "|" + v.RelPath.ToLowerInvariant(), out sibs);
                int vno = 1, vcount = 1;
                if (sibs != null) { vcount = sibs.Count; for (int i = 0; i < sibs.Count; i++) if (sibs[i].Id == v.Id) { vno = i + 1; break; } }
                bool watched = s.Type == "drive" ? s.Connected : watchedFolders.Exists(delegate(string w) { return w.Equals(s.RootPath ?? "", StringComparison.OrdinalIgnoreCase); });
                string abs = SourceAbsPath(s, v.RelPath);
                bool lex, loff; long lsize, lmtime;
                StatLiveFile(abs, out lex, out loff, out lsize, out lmtime);
                bool entryDeleted = e != null && e.Deleted;
                int entryVid = e != null ? e.VersionId : 0;
                string entryMode = e != null ? (e.Mode ?? "") : "";
                bool same = lex && !loff && lsize == v.Size && lmtime == v.MtimeUtcTicks && entryVid == v.Id && !entryDeleted;
                bool changed = lex && !loff && !same;
                if (!first) sb.Append(',');
                first = false;
                totalBytes += v.Size;
                sb.Append("{\"id\":").Append(v.Id)
                  .Append(",\"source\":").Append(JStr(s.Id))
                  .Append(",\"source_type\":").Append(JStr(s.Type))
                  .Append(",\"source_label\":").Append(JStr(s.Label ?? s.Id))
                  .Append(",\"source_status\":").Append(JStr(s.Status ?? ""))
                  .Append(",\"root_path\":").Append(JStr(s.RootPath ?? ""))
                  .Append(",\"watched\":").Append(watched ? "true" : "false")
                  .Append(",\"rel_path\":").Append(JStr(v.RelPath))
                  .Append(",\"name\":").Append(JStr(v.Name ?? ""))
                  .Append(",\"size\":").Append(v.Size)
                  .Append(",\"created_at\":").Append(Fmt(v.CreatedAt))
                  .Append(",\"reason\":").Append(JStr(v.Reason ?? ""))
                  .Append(",\"version_no\":").Append(vno)
                  .Append(",\"versions_count\":").Append(vcount)
                  .Append(",\"entry_deleted\":").Append(entryDeleted ? "true" : "false")
                  .Append(",\"entry_version_id\":").Append(entryVid)
                  .Append(",\"entry_mode\":").Append(JStr(entryMode))
                  .Append(",\"live_exists\":").Append(lex ? "true" : "false")
                  .Append(",\"live_offline\":").Append(loff ? "true" : "false")
                  .Append(",\"live_size\":").Append(lsize)
                  .Append(",\"live_mtime\":").Append(Fmt(TicksToUnix(lmtime)))
                  .Append(",\"live_same\":").Append(same ? "true" : "false")
                  .Append(",\"changed\":").Append(changed ? "true" : "false")
                  .Append(",\"is_latest\":").Append(entryVid == v.Id ? "true" : "false")
                  .Append('}');
            }
            sb.Append("],\"sources\":").Append(SnapshotSourceRowsJson()).Append(",\"total\":").Append(all.Count).Append(",\"total_bytes\":").Append(totalBytes).Append('}');
            return sb.ToString();
        }
    }

    static string BuildSnapshotCompareJson(string sourceId, string rel, int versionId)
    {
        VxVersion v = null; VxSource s = null;
        bool watched = false;
        lock (stateLock)
        {
            if (versionId > 0)
            {
                versionsById.TryGetValue(versionId, out v);
                if (v != null)
                {
                    if (!string.IsNullOrEmpty(sourceId) && !v.SourceId.Equals(sourceId, StringComparison.OrdinalIgnoreCase)) v = null;
                    else if (!string.IsNullOrEmpty(rel) && !v.RelPath.Equals(rel, StringComparison.OrdinalIgnoreCase)) v = null;
                    if (v != null) { sourceId = v.SourceId; rel = v.RelPath; sources.TryGetValue(sourceId, out s); }
                }
            }
            else if (!string.IsNullOrEmpty(sourceId) && !string.IsNullOrEmpty(rel))
            {
                sources.TryGetValue(sourceId, out s);
                if (s != null)
                {
                    VxVersion newest = null;
                    foreach (VxVersion xv in s.Versions) if (xv.RelPath.Equals(rel, StringComparison.OrdinalIgnoreCase) && (newest == null || xv.Id > newest.Id)) newest = xv;
                    v = newest;
                }
            }
            if (v != null && s == null) sources.TryGetValue(v.SourceId, out s);
            if (s != null)
            {
                string root = s.RootPath ?? "";
                watched = s.Type == "drive" ? s.Connected : watchedFolders.Exists(delegate(string w) { return w.Equals(root, StringComparison.OrdinalIgnoreCase); });
            }
        }
        if (s == null) return null;
        if (v == null) return "{\"error\":\"Snapshot not found.\"}";
        VxEntry entry = null;
        List<VxVersion> allvs = new List<VxVersion>();
        lock (stateLock)
        {
            s.Entries.TryGetValue(v.RelPath, out entry);
            foreach (VxVersion xv in s.Versions) if (xv.RelPath.Equals(v.RelPath, StringComparison.OrdinalIgnoreCase)) allvs.Add(xv);
        }
        allvs.Sort(delegate(VxVersion a1, VxVersion b1) { return a1.Id.CompareTo(b1.Id); });
        int vno = 1, vcount = allvs.Count;
        for (int i = 0; i < allvs.Count; i++) if (allvs[i].Id == v.Id) { vno = i + 1; break; }
        string abs = SourceAbsPath(s, v.RelPath);
        bool lex, loff; long lsize, lmtime;
        StatLiveFile(abs, out lex, out loff, out lsize, out lmtime);
        bool entryDeleted = entry != null && entry.Deleted;
        int entryVid = entry != null ? entry.VersionId : 0;
        string lstatus = lex ? (loff ? "offline" : "ok") : "missing";
        bool same = lex && !loff && lsize == v.Size && lmtime == v.MtimeUtcTicks && entryVid == v.Id && !entryDeleted;
        bool isImg = IsImageName(v.Name);
        StringBuilder sb = new StringBuilder(32768);
        sb.Append("{\"source\":").Append(JStr(s.Id))
          .Append(",\"source_label\":").Append(JStr(s.Label ?? s.Id))
          .Append(",\"source_type\":").Append(JStr(s.Type))
          .Append(",\"root_path\":").Append(JStr(s.RootPath ?? ""))
          .Append(",\"source_status\":").Append(JStr(s.Status ?? ""))
          .Append(",\"watched\":").Append(watched ? "true" : "false")
          .Append(",\"rel_path\":").Append(JStr(v.RelPath))
          .Append(",\"name\":").Append(JStr(v.Name ?? ""))
          .Append(",\"live_path\":").Append(JStr(abs ?? ""))
          .Append(",\"live_status\":").Append(JStr(lstatus))
          .Append(",\"entry_deleted\":").Append(entryDeleted ? "true" : "false")
          .Append(",\"entry_version_id\":").Append(entryVid)
          .Append(",\"a\":{\"id\":").Append(v.Id).Append(",\"version_no\":").Append(vno).Append(",\"versions_count\":").Append(vcount)
          .Append(",\"size\":").Append(v.Size).Append(",\"created_at\":").Append(Fmt(v.CreatedAt)).Append(",\"reason\":").Append(JStr(v.Reason ?? ""))
          .Append(",\"hash\":").Append(JStr(v.Hash ?? "")).Append(",\"mtime\":").Append(Fmt(TicksToUnix(v.MtimeUtcTicks))).Append(",\"is_snapshot\":true}")
          .Append(",\"b\":{\"id\":0,\"exists\":").Append(lex ? "true" : "false").Append(",\"offline\":").Append(loff ? "true" : "false")
          .Append(",\"status\":").Append(JStr(lstatus)).Append(",\"size\":").Append(lsize).Append(",\"mtime\":").Append(Fmt(TicksToUnix(lmtime))).Append(",\"is_snapshot\":false}");
        sb.Append(",\"versions\":[");
        for (int i = 0; i < allvs.Count; i++)
        {
            if (i > 0) sb.Append(',');
            sb.Append("{\"id\":").Append(allvs[i].Id).Append(",\"version_no\":").Append(i + 1).Append(",\"created_at\":").Append(Fmt(allvs[i].CreatedAt)).Append(",\"size\":").Append(allvs[i].Size).Append(",\"reason\":").Append(JStr(allvs[i].Reason ?? "")).Append(",\"is_current\":").Append(allvs[i].Id == v.Id ? "true" : "false").Append('}');
        }
        sb.Append("]");
        sb.Append(",\"same\":").Append(same ? "true" : "false").Append(",\"is_image\":").Append(isImg ? "true" : "false");
        long maxCmp = 3L * 1024 * 1024;
        if (v.Size > maxCmp || lsize > maxCmp)
        {
            sb.Append(",\"binary\":false,\"too_large\":true,\"lines\":[],\"added\":0,\"removed\":0,\"unchanged\":0,\"note\":\"File too large for line diff (limit 3 MB).\"}");
            return sb.ToString();
        }
        byte[] ab = ReadVersionBytes(v);
        if (ab == null) { sb.Append(",\"binary\":false,\"too_large\":true,\"lines\":[],\"added\":0,\"removed\":0,\"unchanged\":0,\"note\":\"Could not read snapshot content.\"}"); return sb.ToString(); }
        byte[] bb = null;
        if (lstatus == "ok")
        {
            string st2; long fs2, mt2;
            bb = ReadLiveFileSafe(abs, maxCmp, out st2, out fs2, out mt2);
            if (bb == null) { if (st2 == "offline") lstatus = "offline"; else if (st2 == "too_large") lstatus = "too_large"; }
        }
        if (LooksBinaryBytes(ab) || LooksBinaryBytes(bb))
        {
            sb.Append(",\"binary\":true,\"too_large\":false,\"lines\":[],\"added\":0,\"removed\":0,\"unchanged\":0}");
            return sb.ToString();
        }
        string ta = Encoding.UTF8.GetString(ab);
        string tb = bb != null ? Encoding.UTF8.GetString(bb) : null;
        List<string> la = SplitLines(ta);
        if (tb == null)
        {
            if (la.Count > 1200) { sb.Append(",\"binary\":false,\"too_large\":true,\"lines\":[],\"added\":0,\"removed\":0,\"unchanged\":0,\"note\":\"Too many lines for side-by-side diff (limit 1200 lines).\"}"); return sb.ToString(); }
            sb.Append(",\"binary\":false,\"too_large\":false,\"lines\":[");
            for (int i = 0; i < la.Count; i++) { if (i > 0) sb.Append(','); sb.Append("{\"t\":\"-\",\"ln\":").Append(i + 1).Append(",\"rn\":0,\"lt\":").Append(JStr(la[i])).Append(",\"rt\":\"\"}"); }
            sb.Append("],\"added\":0,\"removed\":").Append(la.Count).Append(",\"unchanged\":0}");
            return sb.ToString();
        }
        List<string> lb = SplitLines(tb);
        if (la.Count > 1200 || lb.Count > 1200) { sb.Append(",\"binary\":false,\"too_large\":true,\"lines\":[],\"added\":0,\"removed\":0,\"unchanged\":0,\"note\":\"Too many lines for side-by-side diff (limit 1200 lines).\"}"); return sb.ToString(); }
        int n = la.Count, m = lb.Count;
        int[,] dp = new int[n + 1, m + 1];
        for (int i = n - 1; i >= 0; i--)
            for (int j = m - 1; j >= 0; j--)
                dp[i, j] = (la[i] == lb[j]) ? dp[i + 1, j + 1] + 1 : Math.Max(dp[i + 1, j], dp[i, j + 1]);
        int added = 0, removed = 0, sameLines = 0, x = 0, y = 0;
        sb.Append(",\"binary\":false,\"too_large\":false,\"lines\":[");
        bool firstLine = true;
        while (x < n || y < m)
        {
            if (!firstLine) sb.Append(',');
            firstLine = false;
            if (x < n && y < m && la[x] == lb[y])
            {
                sb.Append("{\"t\":\"=\",\"ln\":").Append(x + 1).Append(",\"rn\":").Append(y + 1).Append(",\"lt\":").Append(JStr(la[x])).Append(",\"rt\":").Append(JStr(lb[y])).Append('}');
                x++; y++; sameLines++;
            }
            else if (x < n && (y >= m || dp[x + 1, y] >= dp[x, y + 1]))
            {
                sb.Append("{\"t\":\"-\",\"ln\":").Append(x + 1).Append(",\"rn\":0,\"lt\":").Append(JStr(la[x])).Append(",\"rt\":\"\"}");
                x++; removed++;
            }
            else
            {
                sb.Append("{\"t\":\"+\",\"ln\":0,\"rn\":").Append(y + 1).Append(",\"lt\":\"\",\"rt\":").Append(JStr(lb[y])).Append('}');
                y++; added++;
            }
        }
        sb.Append("],\"added\":").Append(added).Append(",\"removed\":").Append(removed).Append(",\"unchanged\":").Append(sameLines).Append('}');
        return sb.ToString();
    }

    static string DeleteSnapshotVersionsJson(string idsCsv)
    {
        List<int> ids = ParseIds(idsCsv, "");
        if (ids.Count == 0) return "{\"error\":\"No snapshot selected.\"}";
        int removed = 0, freed = 0;
        lock (stateLock)
        {
            HashSet<string> affected = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            foreach (int id in ids)
            {
                VxVersion v;
                if (!versionsById.TryGetValue(id, out v)) continue;
                VxSource s;
                if (sources.TryGetValue(v.SourceId, out s))
                {
                    for (int i = s.Versions.Count - 1; i >= 0; i--) if (s.Versions[i].Id == id) s.Versions.RemoveAt(i);
                    affected.Add(v.SourceId + "|" + v.RelPath);
                }
                versionsById.Remove(id);
                removed++;
            }
            foreach (string key in affected)
            {
                int cut = key.IndexOf('|');
                if (cut <= 0) continue;
                string sid = key.Substring(0, cut), rel = key.Substring(cut + 1);
                VxSource s; VxEntry e;
                if (!sources.TryGetValue(sid, out s) || !s.Entries.TryGetValue(rel, out e) || e.IsDir) continue;
                VxVersion newest = null;
                foreach (VxVersion x in s.Versions) if (x.RelPath.Equals(rel, StringComparison.OrdinalIgnoreCase) && (newest == null || x.Id > newest.Id)) newest = x;
                if (newest != null)
                {
                    e.VersionId = newest.Id; e.Hash = newest.Hash ?? "";
                    if (!e.Deleted) e.Mode = "full";
                }
                else
                {
                    e.VersionId = 0; e.Hash = "";
                    e.Mode = "indexed";
                }
            }
            int before = chunks.Count;
            DeleteUnreferencedChunksLocked();
            freed = before - chunks.Count;
            if (removed > 0) { revision++; dirty = true; }
        }
        if (removed == 0) return "{\"error\":\"Snapshot not found.\"}";
        SaveIndexNow();
        AddEvent("snapshot-delete", "Deleted " + removed + " saved snapshot(s) (" + freed + " unreferenced chunk(s) freed)");
        return "{\"ok\":true,\"removed\":" + removed + ",\"freed_chunks\":" + freed + "}";
    }

    // Removes a source from the vault completely (shadow tree + saved snapshots + watch entry).
    // Real files and folders on disk are NEVER touched.
    static string RemoveSourceJson(string sourceId)
    {
        sourceId = (sourceId ?? "").Trim();
        if (sourceId.Length == 0) return "{\"error\":\"Source id required.\"}";
        int removedEntries = 0, removedSnaps = 0, freed = 0;
        string label = "";
        bool stoppedWatch = false, dismissedDrive = false, cfgChanged = false;
        lock (stateLock)
        {
            VxSource s;
            if (!sources.TryGetValue(sourceId, out s)) return "{\"error\":\"Source not found.\"}";
            label = s.Label ?? s.Id;
            if (s.Type == "folder")
            {
                string root = (s.RootPath ?? "").TrimEnd('\\');
                int cut = watchedFolders.RemoveAll(delegate(string w) { return (w ?? "").TrimEnd('\\').Equals(root, StringComparison.OrdinalIgnoreCase); });
                stoppedWatch = cut > 0 || s.Connected;
                cfgChanged = cut > 0;
            }
            else if (s.Type == "drive")
            {
                string root = (s.RootPath ?? "").Trim().ToUpperInvariant();
                if (root.Length == 2 && root[1] == ':') root += "\\";
                if (root.Length >= 2 && !removedDriveRoots.Exists(delegate(string x) { return x.Equals(root, StringComparison.OrdinalIgnoreCase); }))
                {
                    removedDriveRoots.Add(root); cfgChanged = true;
                }
                dismissedDrive = cfgChanged;
            }
            removedEntries = s.Entries.Count;
            removedSnaps = s.Versions.Count;
            foreach (VxVersion v in s.Versions) versionsById.Remove(v.Id);
            sources.Remove(sourceId);
            string prefix = sourceId + "|";
            List<string> stale = new List<string>();
            foreach (string k in queued) if (k.StartsWith(prefix, StringComparison.OrdinalIgnoreCase)) stale.Add(k);
            foreach (string k in stale) queued.Remove(k);
            stale.Clear();
            foreach (string k in retryAfter.Keys) if (k.StartsWith(prefix, StringComparison.OrdinalIgnoreCase)) stale.Add(k);
            foreach (string k in stale) retryAfter.Remove(k);
            stale.Clear();
            foreach (string k in rescueNextTry.Keys) if (k.StartsWith(prefix, StringComparison.OrdinalIgnoreCase)) stale.Add(k);
            foreach (string k in stale) rescueNextTry.Remove(k);
            int before = chunks.Count;
            DeleteUnreferencedChunksLocked();
            freed = before - chunks.Count;
            revision++; dirty = true;
        }
        if (cfgChanged) SaveConfig();
        if (stoppedWatch) SyncFolderWatchers();
        SaveIndexNow();
        AddEvent("source-remove", label + ": removed source from vault (" + removedEntries + " file entries, " + removedSnaps + " saved snapshot(s), " + freed + " chunk(s) freed)");
        return "{\"ok\":true,\"source\":" + JStr(sourceId) + ",\"removed_entries\":" + removedEntries + ",\"removed_snapshots\":" + removedSnaps + ",\"freed_chunks\":" + freed + ",\"stopped_watch\":" + (stoppedWatch ? "true" : "false") + ",\"dismissed_drive\":" + (dismissedDrive ? "true" : "false") + "}";
    }

    static string RestoreSnapshotVersionJson(int versionId, string targetDir)
    {
        VxVersion v;
        lock (stateLock) { versionsById.TryGetValue(versionId, out v); }
        if (v == null) return "{\"error\":\"Snapshot not found.\"}";
        string dir = SafeFullPath(targetDir);
        if (string.IsNullOrEmpty(dir)) return "{\"error\":\"Enter a restore target folder.\"}";
        try
        {
            Directory.CreateDirectory(dir);
            string full = SafeTarget(dir, v.RelPath);
            long bytes = 0; bool verified = false;
            RestoreVersionTo(v.RelPath, versionId, dir, out bytes, out verified);
            AddEvent("restore", "snapshot v" + versionId + " restored: " + v.RelPath + " -> " + full);
            return "{\"ok\":true,\"path\":" + JStr(full) + ",\"bytes\":" + bytes + ",\"verified\":" + (verified ? "true" : "false") + "}";
        }
        catch (Exception ex) { return "{\"error\":" + JStr(ex.Message) + "}"; }
    }

    static void StreamSnapshotRaw(NetworkStream ns, int versionId, bool inline)
    {
        VxVersion v;
        lock (stateLock) { versionsById.TryGetValue(versionId, out v); }
        if (v == null) { SendJson(ns, 404, "{\"error\":\"Version not found\"}", null); return; }
        if (v.Size > 64L * 1024 * 1024) { SendJson(ns, 400, "{\"error\":\"Too large for inline preview\"}", null); return; }
        byte[] data = ReadVersionBytes(v);
        if (data == null) { SendJson(ns, 404, "{\"error\":\"Snapshot content missing\"}", null); return; }
        bool img = inline && IsImageName(v.Name);
        string ctype = img ? ImageContentType(v.Name) : "application/octet-stream";
        List<string> hdrs = new List<string>();
        hdrs.Add("Content-Disposition: " + (img ? "inline" : "attachment") + "; filename=\"" + SafeHeaderFileName(v.Name) + "\"");
        if (img) hdrs.Add("Content-Security-Policy: default-src 'none'");
        WriteResponse(ns, 200, ctype, data, hdrs);
    }

    static void StreamLiveFile(NetworkStream ns, string sourceId, string rel, bool inline)
    {
        VxSource s;
        lock (stateLock) { sources.TryGetValue(sourceId ?? "", out s); }
        if (s == null) { SendJson(ns, 404, "{\"error\":\"Source not found\"}", null); return; }
        if (string.IsNullOrEmpty(rel)) { SendJson(ns, 400, "{\"error\":\"Missing file path\"}", null); return; }
        string abs = SourceAbsPath(s, rel);
        bool exists, offline; long size, mt;
        StatLiveFile(abs, out exists, out offline, out size, out mt);
        if (!exists) { SendJson(ns, 404, "{\"error\":\"File is not on disk now\"}", null); return; }
        if (offline) { SendJson(ns, 404, "{\"error\":\"OneDrive offline placeholder - not downloaded.\"}", null); return; }
        if (size > 64L * 1024 * 1024) { SendJson(ns, 400, "{\"error\":\"Too large for inline preview\"}", null); return; }
        string st; long fs2, mt2;
        byte[] data = ReadLiveFileSafe(abs, 64L * 1024 * 1024, out st, out fs2, out mt2);
        if (data == null) { SendJson(ns, 404, "{\"error\":\"Could not read live file\"}", null); return; }
        bool img = inline && IsImageName(rel);
        string ctype = img ? ImageContentType(rel) : "application/octet-stream";
        List<string> hdrs = new List<string>();
        hdrs.Add("Content-Disposition: " + (img ? "inline" : "attachment") + "; filename=\"" + SafeHeaderFileName(Path.GetFileName(rel)) + "\"");
        if (img) hdrs.Add("Content-Security-Policy: default-src 'none'");
        WriteResponse(ns, 200, ctype, data, hdrs);
    }

    static string RunRestore(string sourceId, string targetDir)
    {
        List<string> rels = new List<string>();
        List<int> vids = new List<int>();
        string label = sourceId;
        lock (stateLock)
        {
            VxSource s;
            if (!sources.TryGetValue(sourceId, out s)) return null;
            label = s.Label ?? s.Id;
            foreach (VxEntry e in s.Entries.Values)
            {
                if (e.IsDir || e.Deleted) continue;
                if (e.VersionId > 0 && e.Mode == "full") { rels.Add(e.RelPath); vids.Add(e.VersionId); }
            }
        }
        if (string.IsNullOrEmpty(targetDir))
            targetDir = Path.Combine(RestoreBaseDir(), SafeName(label));
        Directory.CreateDirectory(targetDir);
        int restored = 0, failed = 0, verified = 0, verifyFailed = 0;
        long restoredBytes = 0;
        List<string> errs = new List<string>();
        for (int i = 0; i < rels.Count; i++)
        {
            try
            {
                long b; bool ver;
                RestoreVersionTo(rels[i], vids[i], targetDir, out b, out ver);
                restored++; restoredBytes += b;
                if (ver) verified++; else { verifyFailed++; if (errs.Count < 5) errs.Add(rels[i] + ": SHA-256 checksum mismatch"); }
            }
            catch (Exception ex) { failed++; if (errs.Count < 5) errs.Add(rels[i] + ": " + ex.Message); }
        }
        AddEvent("restore", label + " -> " + Path.GetFullPath(targetDir) + " (" + restored + " files, " + verified + " verified)");
        StringBuilder sb = new StringBuilder();
        sb.Append("{\"ok\":true,\"restored\":").Append(restored).Append(",\"restored_bytes\":").Append(restoredBytes).Append(",\"failed\":").Append(failed).Append(",\"verified\":").Append(verified).Append(",\"verify_failed\":").Append(verifyFailed).Append(",\"target_dir\":").Append(JStr(Path.GetFullPath(targetDir))).Append(",\"errors\":[");
        for (int i = 0; i < errs.Count; i++) { if (i > 0) sb.Append(','); sb.Append(JStr(errs[i])); }
        sb.Append("]}");
        return sb.ToString();
    }

    // ---------------------------------------------------------------- vault location, retention, presets, purge, snapshot, diff
    static readonly object vaultMoveLock = new object();
    static readonly HashSet<string> ControlFiles = new HashSet<string>(StringComparer.OrdinalIgnoreCase) {
        "engine.cs", "engine.ps1", "open.ps1", "VexelShadow.ps1", "VexelShadow.ps1.new", "launcher.log", "open.flag", "stop.flag", "vault_location.txt", "ps1.version"
    };

    static void RebindDataPaths(string newDataDir)
    {
        dataDir = newDataDir;
        chunksDir = Path.Combine(dataDir, "chunks");
        indexFile = Path.Combine(dataDir, "index.txt");
        cfgFile = Path.Combine(dataDir, "config.txt");
        authFile = Path.Combine(dataDir, "auth.txt");
        clipsDir = Path.Combine(dataDir, "clips");
        clipsFile = Path.Combine(dataDir, "clips.txt");
        eventsFile = Path.Combine(dataDir, "events.txt");
        try { Directory.CreateDirectory(chunksDir); } catch { }
        try { Directory.CreateDirectory(clipsDir); } catch { }
    }

    static string MoveVault(string targetPath, out int movedFiles, out long movedBytes, out string error)
    {
        movedFiles = 0; movedBytes = 0; error = null;
        string target = SafeFullPath(targetPath);
        if (string.IsNullOrEmpty(target)) { error = "Enter a valid folder path (e.g. D:\\VexelVault)."; return null; }
        lock (vaultMoveLock)
        {
            string curFull = Path.GetFullPath(dataDir).TrimEnd('\\');
            string tgtFull = Path.GetFullPath(target).TrimEnd('\\');
            string bootFull = Path.GetFullPath(bootDir).TrimEnd('\\');
            if (string.Equals(tgtFull, curFull, StringComparison.OrdinalIgnoreCase)) { error = "The vault is already stored there."; return null; }
            if ((tgtFull + "\\").StartsWith(curFull + "\\", StringComparison.OrdinalIgnoreCase)) { error = "Choose a folder outside the current vault folder."; return null; }
            if ((curFull + "\\").StartsWith(tgtFull + "\\", StringComparison.OrdinalIgnoreCase)) { error = "The new vault folder cannot contain the current vault folder."; return null; }
            if (!Directory.Exists(Path.GetPathRoot(tgtFull))) { error = "That drive is not available."; return null; }
            try
            {
                SaveIndexNow(); SaveClipsNow(); SaveEventsNow();
                lock (stateLock) { SaveConfig(); }
                Directory.CreateDirectory(Path.Combine(tgtFull, "chunks"));
                Directory.CreateDirectory(Path.Combine(tgtFull, "clips"));
                foreach (string srcFile in Directory.GetFiles(curFull, "*", SearchOption.AllDirectories))
                {
                    string rel = srcFile.Substring(curFull.Length).TrimStart('\\');
                    string top = rel.Split('\\')[0];
                    if (ControlFiles.Contains(top)) continue;
                    string dst = Path.Combine(tgtFull, rel);
                    string dp = Path.GetDirectoryName(dst);
                    if (!string.IsNullOrEmpty(dp)) Directory.CreateDirectory(dp);
                    File.Copy(srcFile, dst, true);
                    movedFiles++; movedBytes += new FileInfo(dst).Length;
                }
                if (File.Exists(indexFile) && !File.Exists(Path.Combine(tgtFull, "index.txt"))) { error = "Copy verification failed - vault not moved."; return null; }
                // write pointer in the bootstrap dir and switch runtime paths to the new vault
                Directory.CreateDirectory(bootDir);
                File.WriteAllText(pointerFile, tgtFull, new UTF8Encoding(false));
                RebindDataPaths(tgtFull);
                dirty = false;
                SaveConfig(); SaveIndexNow(); SaveClipsNow(); SaveEventsNow();
                // remove the old data copies (keep control files & pointer in the bootstrap dir)
                try
                {
                    foreach (string f in Directory.GetFiles(curFull, "*", SearchOption.AllDirectories))
                    {
                        string rel = f.Substring(curFull.Length).TrimStart('\\');
                        string top = rel.Split('\\')[0];
                        if (ControlFiles.Contains(top)) continue;
                        try { File.Delete(f); } catch { }
                    }
                    for (int pass = 0; pass < 6; pass++)
                    {
                        foreach (string d in Directory.GetDirectories(curFull, "*", SearchOption.AllDirectories))
                        {
                            try { if (Directory.GetFiles(d).Length == 0 && Directory.GetDirectories(d).Length == 0) Directory.Delete(d); } catch { }
                        }
                    }
                }
                catch { }
                AddEvent("vault", "Vault moved to " + tgtFull + " (" + movedFiles + " files, " + movedBytes + " bytes)");
                return tgtFull;
            }
            catch (Exception ex) { error = "Could not move vault: " + ex.Message; return null; }
        }
    }

    static void DeleteUnreferencedChunksLocked()
    {
        HashSet<string> referenced = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (VxSource s in sources.Values) foreach (VxVersion v in s.Versions) foreach (VxChunkRef cr in v.Chunks) referenced.Add(cr.Hash);
        List<string> dead = new List<string>();
        foreach (string h in chunks.Keys) if (!referenced.Contains(h)) dead.Add(h);
        foreach (string h in dead)
        {
            chunks.Remove(h);
            try { string fp = ChunkPath(h); if (File.Exists(fp)) File.Delete(fp); } catch { }
        }
    }

    static void RunPrune(bool manual)
    {
        int prunedVersions = 0, prunedEntries = 0, prunedClips = 0, deadChunks = 0;
        double now = NowUnix();
        lock (stateLock)
        {
            if (retentionDays > 0)
            {
                double cutoff = now - retentionDays * 86400.0;
                foreach (VxSource s in sources.Values)
                {
                    if (s.Type != "drive") continue;
                    bool any = false;
                    for (int i = s.Versions.Count - 1; i >= 0; i--)
                    {
                        if (s.Versions[i].CreatedAt < cutoff) { versionsById.Remove(s.Versions[i].Id); s.Versions.RemoveAt(i); prunedVersions++; any = true; }
                    }
                    if (any)
                    {
                        foreach (VxEntry e in s.Entries.Values)
                        {
                            if (e.IsDir) continue;
                            if (e.VersionId > 0 && !versionsById.ContainsKey(e.VersionId)) { e.VersionId = 0; e.Hash = ""; if (e.Mode == "full") e.Mode = "indexed"; prunedEntries++; }
                        }
                    }
                }
            }
            int before = chunks.Count;
            DeleteUnreferencedChunksLocked();
            deadChunks = before - chunks.Count;
            if (prunedVersions > 0 || deadChunks > 0) { revision++; dirty = true; }
        }
        if (clipRetentionDays > 0)
        {
            double cutoff = now - clipRetentionDays * 86400.0;
            lock (clipLock)
            {
                for (int i = clips.Count - 1; i >= 0; i--)
                {
                    VxClip c = clips[i];
                    if (c.Pinned || c.CreatedAt >= cutoff) continue;
                    try { string fp = ClipFullPath(c); if (File.Exists(fp)) File.Delete(fp); } catch { }
                    clips.RemoveAt(i); prunedClips++;
                }
            }
            if (prunedClips > 0) { SaveClipsNow(); revision++; }
        }
        if (prunedVersions > 0 || prunedEntries > 0 || prunedClips > 0 || deadChunks > 0)
        {
            AddEvent("prune", "Pruned " + prunedVersions + " old drive version(s), " + prunedEntries + " drive file(s) kept as lazy index, " + deadChunks + " unreferenced chunk(s) freed, " + prunedClips + " unpinned clip(s) removed");
            SaveIndexNow();
        }
    }

    static string BuildSettingsJson()
    {
        StringBuilder sb = new StringBuilder();
        sb.Append("{\"vault_path\":").Append(JStr(dataDir ?? "")).Append(",\"boot_dir\":").Append(JStr(bootDir ?? "")).Append(",\"default_vault_path\":").Append(JStr(bootDir ?? ""));
        sb.Append(",\"retention_days\":").Append(retentionDays).Append(",\"clip_retention_days\":").Append(clipRetentionDays);
        sb.Append(",\"chunk_avg\":").Append(chunkAvg).Append(",\"watched_folders\":[");
        lock (stateLock)
        {
            for (int i = 0; i < watchedFolders.Count; i++) { if (i > 0) sb.Append(','); sb.Append(JStr(watchedFolders[i])); }
        }
        sb.Append("]}");
        return sb.ToString();
    }

    static string BuildDrivesJson()
    {
        StringBuilder sb = new StringBuilder();
        sb.Append("{\"drives\":[");
        bool first = true;
        try
        {
            foreach (DriveInfo d in DriveInfo.GetDrives())
            {
                try
                {
                    if (!d.IsReady) continue;
                    if (d.DriveType != DriveType.Fixed && d.DriveType != DriveType.Removable) continue;
                    string label = "";
                    try { label = d.VolumeLabel ?? ""; } catch { }
                    long free = 0, total = 0;
                    try { free = d.AvailableFreeSpace; total = d.TotalSize; } catch { }
                    if (!first) sb.Append(',');
                    first = false;
                    sb.Append("{\"root\":").Append(JStr(d.Name)).Append(",\"label\":").Append(JStr(label)).Append(",\"type\":").Append(JStr(d.DriveType.ToString())).Append(",\"free_bytes\":").Append(free).Append(",\"total_bytes\":").Append(total).Append('}');
                }
                catch { }
            }
        }
        catch { }
        sb.Append("]}");
        return sb.ToString();
    }

    static string ReadUserShellFolder(string valueName)
    {
        try
        {
            using (Microsoft.Win32.RegistryKey k = Microsoft.Win32.Registry.CurrentUser.OpenSubKey("Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\User Shell Folders", false))
            {
                if (k == null) return "";
                object v = k.GetValue(valueName);
                return v == null ? "" : Environment.ExpandEnvironmentVariables(v.ToString());
            }
        }
        catch { return ""; }
    }

    static void AddFirstExisting(List<string> outList, string candidate)
    {
        if (string.IsNullOrEmpty(candidate)) return;
        string full = SafeFullPath(candidate);
        if (full != null && Directory.Exists(full) && !outList.Exists(delegate(string x) { return x.Equals(full, StringComparison.OrdinalIgnoreCase); })) outList.Add(full);
    }

    static bool IsPathUnder(string child, string parent)
    {
        if (string.IsNullOrEmpty(child) || string.IsNullOrEmpty(parent)) return false;
        string p = parent.TrimEnd('\\') + "\\";
        return child.StartsWith(p, StringComparison.OrdinalIgnoreCase);
    }

    static int CountTopItems(string folder)
    {
        try { if (!Directory.Exists(folder)) return 0; return Directory.GetFileSystemEntries(folder).Length; }
        catch { return 0; }
    }

    // Resolves real Windows known folders (including OneDrive redirection). Test overrides VX_PRESET_* take precedence.
    static List<string> PresetPaths(string key)
    {
        List<string> outList = new List<string>();
        if (key != "downloads" && key != "documents" && key != "desktop" && key != "office" && key != "temp") return outList;
        string overrideProfile = GetEnv("VX_PRESET_ROOT");
        string profile = overrideProfile;
        if (string.IsNullOrEmpty(profile)) profile = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        string appdata = GetEnv("VX_PRESET_APPDATA");
        if (string.IsNullOrEmpty(appdata)) appdata = Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData);
        string local = GetEnv("VX_PRESET_LOCALAPPDATA");
        if (string.IsNullOrEmpty(local)) local = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);

        if (key == "office")
        {
            if (!string.IsNullOrEmpty(appdata)) { AddFirstExisting(outList, Path.Combine(appdata, "Microsoft", "Word")); AddFirstExisting(outList, Path.Combine(appdata, "Microsoft", "Excel")); AddFirstExisting(outList, Path.Combine(appdata, "Microsoft", "PowerPoint")); }
            if (!string.IsNullOrEmpty(local)) AddFirstExisting(outList, Path.Combine(local, "Microsoft", "Office", "UnsavedFiles"));
            return outList;
        }
        if (key == "temp")
        {
            AddFirstExisting(outList, Path.Combine(local, "Temp"));
            return outList;
        }
        if (!string.IsNullOrEmpty(overrideProfile))
        {
            string leaf = key == "downloads" ? "Downloads" : key == "desktop" ? "Desktop" : "Documents";
            AddFirstExisting(outList, Path.Combine(overrideProfile, leaf));
            return outList;
        }

        string oneDrive = GetEnv("OneDrive");
        if (string.IsNullOrEmpty(oneDrive)) oneDrive = GetEnv("OneDriveConsumer");
        if (key == "downloads")
        {
            AddFirstExisting(outList, ReadUserShellFolder("{374DE290-123F-4565-9164-39C4925E467B}"));
            AddFirstExisting(outList, Path.Combine(profile, "Downloads"));
        }
        else if (key == "desktop")
        {
            AddFirstExisting(outList, Environment.GetFolderPath(Environment.SpecialFolder.DesktopDirectory));
            AddFirstExisting(outList, ReadUserShellFolder("Desktop"));
            if (!string.IsNullOrEmpty(oneDrive)) AddFirstExisting(outList, Path.Combine(oneDrive, "Desktop"));
            AddFirstExisting(outList, Path.Combine(profile, "Desktop"));
        }
        else if (key == "documents")
        {
            // Some PCs redirect Documents inside Desktop (for example OneDrive\Desktop\Documents).
            // Prefer the real top-level Documents folder outside Desktop when one exists.
            List<string> cand = new List<string>();
            AddFirstExisting(cand, ReadUserShellFolder("Personal"));
            if (!string.IsNullOrEmpty(oneDrive)) AddFirstExisting(cand, Path.Combine(oneDrive, "Documents"));
            List<string> desktopRoots = new List<string>();
            AddFirstExisting(desktopRoots, Environment.GetFolderPath(Environment.SpecialFolder.DesktopDirectory));
            AddFirstExisting(desktopRoots, ReadUserShellFolder("Desktop"));
            if (!string.IsNullOrEmpty(oneDrive)) AddFirstExisting(desktopRoots, Path.Combine(oneDrive, "Desktop"));
            AddFirstExisting(desktopRoots, Path.Combine(profile, "Desktop"));
            // If Desktop lives inside a synced root (OneDrive\Desktop), its sibling Documents is the real one.
            foreach (string d in desktopRoots)
            {
                try
                {
                    string parent = Path.GetDirectoryName(d.TrimEnd('\\'));
                    if (!string.IsNullOrEmpty(parent)) AddFirstExisting(cand, Path.Combine(parent, "Documents"));
                }
                catch { }
            }
            AddFirstExisting(cand, Path.Combine(profile, "Documents"));
            AddFirstExisting(cand, Environment.GetFolderPath(Environment.SpecialFolder.MyDocuments));
            List<string> outside = new List<string>();
            foreach (string c in cand)
            {
                bool nested = false;
                foreach (string d in desktopRoots) { if (IsPathUnder(c, d)) { nested = true; break; } }
                if (!nested) outside.Add(c);
            }
            if (outside.Count > 0) outList.Add(outside[0]);
            else if (cand.Count > 0) outList.Add(cand[0]);
            return outList;
        }
        // Known folders return their single real target (office/temp return their multiple app folders).
        if (outList.Count > 1 && (key == "downloads" || key == "desktop" || key == "documents")) return new List<string> { outList[0] };
        return outList;
    }

    // Accepts a full path OR a bare known-folder name such as "Documents", "Downloads", "Desktop".
    static string ResolveFolderInput(string raw)
    {
        if (string.IsNullOrEmpty(raw)) return null;
        string t = Environment.ExpandEnvironmentVariables(raw.Trim().Trim('"'));
        if (t.Length == 0) return null;
        if (!t.Contains("\\") && !t.Contains("/") && !t.Contains(":"))
        {
            string k = t.ToLowerInvariant();
            if (k == "documents" || k == "my documents") k = "documents";
            else if (k == "downloads" || k == "desktop") { }
            else k = null;
            if (k != null)
            {
                List<string> ps = PresetPaths(k);
                if (ps.Count > 0) return SafeFullPath(ps[0]);
            }
        }
        return SafeFullPath(t);
    }

    static string BuildPresetsJson()
    {
        string[] keys = new string[] { "downloads", "documents", "desktop", "office", "temp" };
        StringBuilder sb = new StringBuilder();
        sb.Append("{\"presets\":[");
        bool first = true;
        foreach (string key in keys)
        {
            List<string> paths = PresetPaths(key);
            if (paths.Count == 0) continue;
            bool watched = true;
            lock (stateLock)
            {
                foreach (string pp in paths) { if (!watchedFolders.Exists(delegate(string w) { return w.Equals(pp, StringComparison.OrdinalIgnoreCase); })) { watched = false; break; } }
            }
            if (!first) sb.Append(',');
            first = false;
            string label = key == "downloads" ? "Downloads" : key == "documents" ? "Documents" : key == "desktop" ? "Desktop" : key == "office" ? "Office Autosave" : "App Temp";
            sb.Append("{\"key\":").Append(JStr(key)).Append(",\"label\":").Append(JStr(label)).Append(",\"watched\":").Append(watched ? "true" : "false").Append(",\"paths\":[");
            for (int i = 0; i < paths.Count; i++) { if (i > 0) sb.Append(','); sb.Append(JStr(paths[i])); }
            sb.Append("],\"details\":[");
            for (int i = 0; i < paths.Count; i++)
            {
                if (i > 0) sb.Append(',');
                string pp = paths[i];
                bool exists = false, pw = false;
                try { exists = Directory.Exists(pp); } catch { }
                int topItems = exists ? CountTopItems(pp) : 0;
                lock (stateLock) { pw = watchedFolders.Exists(delegate(string w) { return w.Equals(pp, StringComparison.OrdinalIgnoreCase); }); }
                sb.Append("{\"path\":").Append(JStr(pp)).Append(",\"exists\":").Append(exists ? "true" : "false").Append(",\"watching\":").Append(pw ? "true" : "false").Append(",\"top_items\":").Append(topItems).Append('}');
            }
            sb.Append("]}");
        }
        sb.Append("]}");
        return sb.ToString();
    }

    static string SnapshotFilesJson(string sourceId, string rels)
    {
        int queuedNow = 0, skipped = 0;
        string[] list = (rels ?? "").Split(new string[] { "\n" }, StringSplitOptions.RemoveEmptyEntries);
        lock (stateLock)
        {
            VxSource s;
            if (!sources.TryGetValue(sourceId, out s)) return null;
            foreach (string raw in list)
            {
                string rel = raw.Trim(); if (rel.Length == 0) continue;
                VxEntry e;
                if (!s.Entries.TryGetValue(rel, out e) || e.IsDir || e.Deleted) { skipped++; continue; }
                e.Mode = "pending"; e.Deleted = false; e.Error = null;
                if (EnqueueTask(sourceId, rel, "manual-snapshot")) queuedNow++; else skipped++;
            }
            revision++; dirty = true;
        }
        if (queuedNow > 0) AddEvent("snapshot", "Manual snapshot queued for " + queuedNow + " file(s)");
        return "{\"ok\":true,\"queued\":" + queuedNow + ",\"skipped\":" + skipped + "}";
    }

    static string PurgeEntriesJson(string sourceId, string rels, bool allDeleted)
    {
        List<string> keys = new List<string>();
        int removedEntries = 0, removedVersions = 0, freed = 0;
        string label = "";
        lock (stateLock)
        {
            VxSource s;
            if (!sources.TryGetValue(sourceId, out s)) return null;
            label = s.Label ?? s.Id;
            if (allDeleted)
            {
                foreach (VxEntry e in s.Entries.Values) if (!e.IsDir && e.Deleted) keys.Add(e.RelPath);
            }
            else
            {
                foreach (string raw in (rels ?? "").Split(new string[] { "\n" }, StringSplitOptions.RemoveEmptyEntries))
                {
                    string rel = raw.Trim();
                    if (rel.Length > 0 && !keys.Contains(rel)) keys.Add(rel);
                }
            }
            foreach (string rel in keys)
            {
                VxEntry e;
                if (!s.Entries.TryGetValue(rel, out e) || e.IsDir) continue;
                // Only deleted entries can be purged from the vault; live files stay protected.
                if (!allDeleted && !e.Deleted) continue;
                s.Entries.Remove(rel); removedEntries++;
                for (int i = s.Versions.Count - 1; i >= 0; i--)
                {
                    if (s.Versions[i].RelPath.Equals(rel, StringComparison.OrdinalIgnoreCase)) { versionsById.Remove(s.Versions[i].Id); s.Versions.RemoveAt(i); removedVersions++; }
                }
            }
            int before = chunks.Count;
            DeleteUnreferencedChunksLocked();
            freed = before - chunks.Count;
            if (removedEntries > 0 || removedVersions > 0) { revision++; dirty = true; }
        }
        if (removedEntries > 0)
        {
            AddEvent("purge", label + ": permanently deleted " + removedEntries + " vault entr" + (removedEntries == 1 ? "y" : "ies") + " (" + removedVersions + " version(s), " + freed + " chunk(s) freed)");
            SaveIndexNow();
        }
        return "{\"ok\":true,\"removed_entries\":" + removedEntries + ",\"removed_versions\":" + removedVersions + ",\"freed_chunks\":" + freed + "}";
    }

    static List<string> SplitLines(string text)
    {
        List<string> lines = new List<string>();
        if (text == null) return lines;
        text = text.Replace("\r\n", "\n").Replace('\r', '\n');
        if (text.Length == 0) return lines;
        string[] parts = text.Split('\n');
        int count = parts.Length;
        if (count > 0 && parts[count - 1].Length == 0) count--;
        for (int i = 0; i < count; i++) lines.Add(parts[i]);
        return lines;
    }

    static string ReadVersionText(VxVersion v)
    {
        try
        {
            StringBuilder sb = new StringBuilder();
            foreach (VxChunkRef cr in v.Chunks)
            {
                byte[] d = ReadChunk(cr.Hash);
                sb.Append(Encoding.UTF8.GetString(d));
                if (sb.Length > 3200000) return null;
            }
            return sb.ToString();
        }
        catch { return null; }
    }

    static bool LooksBinary(string s)
    {
        int check = Math.Min(s.Length, 4000);
        for (int i = 0; i < check; i++) { if (s[i] == '\0') return true; }
        return false;
    }

    static string BuildDiffJson(string sourceId, string rel, int aId, int bId)
    {
        VxSource s;
        lock (stateLock) { if (!sources.TryGetValue(sourceId, out s)) return null; }
        List<VxVersion> vs = new List<VxVersion>();
        lock (stateLock) { foreach (VxVersion v in s.Versions) if (v.RelPath.Equals(rel, StringComparison.OrdinalIgnoreCase)) vs.Add(v); }
        if (vs.Count == 0) return "{\"error\":\"No stored versions for this file yet.\"}";
        if (aId <= 0) aId = vs[vs.Count >= 2 ? vs.Count - 2 : vs.Count - 1].Id;
        if (bId <= 0) bId = vs[vs.Count - 1].Id;
        VxVersion va = null, vb = null;
        foreach (VxVersion v in vs) { if (v.Id == aId) va = v; if (v.Id == bId) vb = v; }
        if (va == null || vb == null) return "{\"error\":\"Version not found.\"}";
        StringBuilder sb = new StringBuilder(32768);
        sb.Append("{\"source\":").Append(JStr(sourceId)).Append(",\"rel_path\":").Append(JStr(rel));
        sb.Append(",\"a\":{\"id\":").Append(va.Id).Append(",\"size\":").Append(va.Size).Append(",\"created_at\":").Append(Fmt(va.CreatedAt)).Append("}");
        sb.Append(",\"b\":{\"id\":").Append(vb.Id).Append(",\"size\":").Append(vb.Size).Append(",\"created_at\":").Append(Fmt(vb.CreatedAt)).Append("}");
        sb.Append(",\"versions\":[");
        for (int i = 0; i < vs.Count; i++)
        {
            if (i > 0) sb.Append(',');
            sb.Append("{\"id\":").Append(vs[i].Id).Append(",\"version_no\":").Append(i + 1).Append(",\"created_at\":").Append(Fmt(vs[i].CreatedAt)).Append(",\"size\":").Append(vs[i].Size).Append(",\"reason\":").Append(JStr(vs[i].Reason ?? "")).Append("}");
        }
        sb.Append("]");
        if (va.Size > 3 * 1024 * 1024 || vb.Size > 3 * 1024 * 1024)
        {
            sb.Append(",\"binary\":false,\"too_large\":true,\"lines\":[],\"added\":0,\"removed\":0,\"unchanged\":0,\"note\":\"File too large for line diff (limit 3 MB).\"}");
            return sb.ToString();
        }
        string ta = ReadVersionText(va), tb = ReadVersionText(vb);
        if (ta == null || tb == null) { sb.Append(",\"binary\":false,\"too_large\":true,\"lines\":[],\"added\":0,\"removed\":0,\"unchanged\":0,\"note\":\"Could not read version content.\"}"); return sb.ToString(); }
        if (LooksBinary(ta) || LooksBinary(tb))
        {
            sb.Append(",\"binary\":true,\"lines\":[],\"added\":0,\"removed\":0,\"unchanged\":0}");
            return sb.ToString();
        }
        List<string> la = SplitLines(ta), lb = SplitLines(tb);
        if (la.Count > 1200 || lb.Count > 1200)
        {
            sb.Append(",\"binary\":false,\"too_large\":true,\"lines\":[],\"added\":0,\"removed\":0,\"unchanged\":0,\"note\":\"Too many lines for side-by-side diff (limit 1200 lines).\"}");
            return sb.ToString();
        }
        int n = la.Count, m = lb.Count;
        int[,] dp = new int[n + 1, m + 1];
        for (int i = n - 1; i >= 0; i--)
            for (int j = m - 1; j >= 0; j--)
                dp[i, j] = (la[i] == lb[j]) ? dp[i + 1, j + 1] + 1 : Math.Max(dp[i + 1, j], dp[i, j + 1]);
        int added = 0, removed = 0, same = 0, x = 0, y = 0;
        sb.Append(",\"binary\":false,\"too_large\":false,\"lines\":[");
        bool first = true;
        while (x < n || y < m)
        {
            if (!first) sb.Append(',');
            first = false;
            if (x < n && y < m && la[x] == lb[y])
            {
                sb.Append("{\"t\":\"=\",\"ln\":").Append(x + 1).Append(",\"rn\":").Append(y + 1).Append(",\"lt\":").Append(JStr(la[x])).Append(",\"rt\":").Append(JStr(lb[y])).Append('}');
                x++; y++; same++;
            }
            else if (x < n && (y >= m || dp[x + 1, y] >= dp[x, y + 1]))
            {
                sb.Append("{\"t\":\"-\",\"ln\":").Append(x + 1).Append(",\"rn\":0,\"lt\":").Append(JStr(la[x])).Append(",\"rt\":\"\"}");
                x++; removed++;
            }
            else
            {
                sb.Append("{\"t\":\"+\",\"ln\":0,\"rn\":").Append(y + 1).Append(",\"lt\":\"\",\"rt\":").Append(JStr(lb[y])).Append('}');
                y++; added++;
            }
        }
        sb.Append("],\"added\":").Append(added).Append(",\"removed\":").Append(removed).Append(",\"unchanged\":").Append(same).Append('}');
        return sb.ToString();
    }

    // ---------------------------------------------------------------- clipboard history (day-wise)
    static void LoadClips()
    {
        if (!File.Exists(clipsFile)) return;
        try
        {
            string[] lines = File.ReadAllLines(clipsFile, Encoding.UTF8);
            if (lines.Length == 0 || lines[0].Trim() != "VXCLIPS1") return;
            lock (clipLock)
            {
                clips.Clear();
                for (int li = 1; li < lines.Length; li++)
                {
                    string line = lines[li];
                    if (line.Length == 0) continue;
                    string[] p = line.Split('\t');
                    try
                    {
                        if (p[0] == "NEXT") nextClipId = int.Parse(p[1], CultureInfo.InvariantCulture);
                        else if (p[0] == "C" && p.Length >= 12)
                        {
                            VxClip c = new VxClip();
                            c.Id = int.Parse(p[1], CultureInfo.InvariantCulture);
                            c.Day = p[2]; c.CreatedAt = ParseD(p[3]); c.Kind = p[4]; c.RelFile = B64D(p[5]); c.CustomName = B64D(p[6]); c.Preview = B64D(p[7]);
                            c.Size = long.Parse(p[8], CultureInfo.InvariantCulture); c.Width = int.Parse(p[9], CultureInfo.InvariantCulture); c.Height = int.Parse(p[10], CultureInfo.InvariantCulture);
                            if (p.Length >= 14)
                            {
                                c.SourceApp = B64D(p[11]); c.Tags = B64D(p[12]); c.Pinned = (p[13] == "1");
                            }
                            if (string.IsNullOrEmpty(c.Tags)) c.Tags = AutoTagClip(c.Kind, c.Preview, c.SourceApp);
                            clips.Add(c);
                            if (c.Id >= nextClipId) nextClipId = c.Id + 1;
                        }
                    }
                    catch (Exception ex) { Log("clips line " + li + ": " + ex.Message); }
                }
            }
        }
        catch (Exception e) { Log("load clips: " + e.Message); }
    }

    static void SaveClipsNow()
    {
        try
        {
            string tmp = clipsFile + ".tmp";
            StringBuilder sb = new StringBuilder(4096);
            lock (clipLock)
            {
                sb.Append("VXCLIPS1\n");
                sb.Append("NEXT\t").Append(nextClipId).Append('\n');
                foreach (VxClip c in clips)
                {
                    sb.Append("C\t").Append(c.Id).Append('\t').Append(c.Day).Append('\t').Append(Fmt(c.CreatedAt)).Append('\t').Append(c.Kind).Append('\t').Append(B64E(c.RelFile)).Append('\t').Append(B64E(c.CustomName)).Append('\t').Append(B64E(c.Preview)).Append('\t').Append(c.Size).Append('\t').Append(c.Width).Append('\t').Append(c.Height).Append('\t').Append(B64E(c.SourceApp ?? "")).Append('\t').Append(B64E(c.Tags ?? "")).Append('\t').Append(c.Pinned ? "1" : "0").Append('\n');
                }
            }
            File.WriteAllText(tmp, sb.ToString(), new UTF8Encoding(false));
            try { if (File.Exists(clipsFile)) File.Replace(tmp, clipsFile, null); else File.Move(tmp, clipsFile); }
            catch { try { File.Copy(tmp, clipsFile, true); File.Delete(tmp); } catch { } }
        }
        catch (Exception e) { Log("save clips: " + e.Message); }
    }

    static string ClipAutoName(VxClip c)
    {
        string t = "";
        try { t = new DateTime(1970, 1, 1, 0, 0, 0, DateTimeKind.Utc).AddSeconds(c.CreatedAt).ToLocalTime().ToString("HH:mm:ss"); } catch { }
        if (c.Kind == "text")
        {
            string s = (c.Preview ?? "").Replace("\r", " ").Replace("\n", " ").Trim();
            while (s.IndexOf("  ") >= 0) s = s.Replace("  ", " ");
            if (s.Length > 42) s = s.Substring(0, 42).Trim() + "...";
            return "Text " + t + (s.Length > 0 ? " - " + s : "");
        }
        if (c.Kind == "image") return "Image " + c.Width + "x" + c.Height + " - " + t;
        if (c.Kind == "files")
        {
            int n = 0;
            foreach (string ln in (c.Preview ?? "").Split('\n')) if (ln.Trim().Length > 0) n++;
            return "Files (" + n + ") - " + t;
        }
        return "Clip " + t;
    }

    static string ClipDisplayName(VxClip c)
    {
        if (!string.IsNullOrEmpty(c.CustomName)) return c.CustomName;
        return ClipAutoName(c);
    }

    static string ClipFullPath(VxClip c) { return Path.Combine(clipsDir, (c.RelFile ?? "").Replace('/', '\\')); }

    static void AddClipRecord(VxClip c, byte[] content)
    {
        try
        {
            string full = ClipFullPath(c);
            Directory.CreateDirectory(Path.GetDirectoryName(full));
            File.WriteAllBytes(full, content);
            lock (clipLock)
            {
                clips.Add(c);
                if (c.Id >= nextClipId) nextClipId = c.Id + 1;
                // hard cap is only a safety net; pinned clips are never auto-removed
                int excess = clips.Count - 5000;
                for (int i = 0; i < clips.Count && excess > 0; )
                {
                    if (clips[i].Pinned) { i++; continue; }
                    try { string old = ClipFullPath(clips[i]); if (File.Exists(old)) File.Delete(old); } catch { }
                    clips.RemoveAt(i); excess--;
                }
            }
            SaveClipsNow();
        }
        catch (Exception e) { Log("add clip: " + e.Message); }
    }

    static void AddClipText(string text, string kind, string sourceApp)
    {
        if (text == null) return;
        if (text.Length > 400000) text = text.Substring(0, 400000);
        if (text.Trim().Length == 0) return;
        byte[] data = Encoding.UTF8.GetBytes(text);
        string preview = text.Length > 500 ? text.Substring(0, 500) : text;
        DateTime now = DateTime.Now;
        string day = now.ToString("yyyy-MM-dd");
        int id;
        lock (clipLock)
        {
            if (clips.Count > 0)
            {
                VxClip last = clips[clips.Count - 1];
                if (last.Kind == kind && last.Size == data.Length && last.Preview == preview) return;
            }
            id = nextClipId;
        }
        VxClip c = new VxClip();
        c.Id = id; c.Day = day; c.CreatedAt = NowUnix(); c.Kind = kind; c.Preview = preview; c.Size = data.Length;
        c.RelFile = day + "/" + id.ToString("D4") + "_" + kind + ".txt";
        c.CustomName = "";
        c.SourceApp = sourceApp ?? "";
        c.Tags = AutoTagClip(kind, text, c.SourceApp);
        AddClipRecord(c, data);
    }

    static void AddClipImage(System.Drawing.Image img, string sourceApp)
    {
        if (img == null || img.Width <= 0 || img.Height <= 0) return;
        byte[] png;
        using (MemoryStream ms = new MemoryStream()) { img.Save(ms, System.Drawing.Imaging.ImageFormat.Png); png = ms.ToArray(); }
        if (png.Length > 20 * 1024 * 1024) return;
        int w = img.Width, h = img.Height;
        string day = DateTime.Now.ToString("yyyy-MM-dd");
        int id;
        lock (clipLock) { id = nextClipId; }
        VxClip c = new VxClip();
        c.Id = id; c.Day = day; c.CreatedAt = NowUnix(); c.Kind = "image"; c.Preview = ""; c.Size = png.Length; c.Width = w; c.Height = h;
        c.RelFile = day + "/" + id.ToString("D4") + "_image.png";
        c.CustomName = "";
        c.SourceApp = sourceApp ?? "";
        c.Tags = AutoTagClip("image", "", c.SourceApp);
        AddClipRecord(c, png);
    }

    static bool CaptureClipboard()
    {
        // Runs on the STA clipboard thread. The foreground app at capture time is recorded as the source app.
        string app = ForegroundAppName();
        if (System.Windows.Forms.Clipboard.ContainsText())
        {
            string text = System.Windows.Forms.Clipboard.GetText();
            if (!string.IsNullOrEmpty(text)) { AddClipText(text, "text", app); return true; }
        }
        if (System.Windows.Forms.Clipboard.ContainsFileDropList())
        {
            System.Collections.Specialized.StringCollection fl = System.Windows.Forms.Clipboard.GetFileDropList();
            if (fl != null && fl.Count > 0)
            {
                StringBuilder sb = new StringBuilder();
                foreach (string f in fl) { if (sb.Length > 0) sb.Append("\r\n"); sb.Append(f); }
                AddClipText(sb.ToString(), "files", app);
                return true;
            }
        }
        if (System.Windows.Forms.Clipboard.ContainsImage())
        {
            using (System.Drawing.Image img = System.Windows.Forms.Clipboard.GetImage())
            {
                if (img != null) { AddClipImage(img, app); return true; }
            }
        }
        return true;
    }

    static void StartClipboardThread()
    {
        Thread t = new Thread(delegate()
        {
            try
            {
                try { lastClipSeq = GetClipboardSequenceNumber(); } catch { lastClipSeq = 0; }
                while (!stopRequested)
                {
                    try
                    {
                        uint seq = GetClipboardSequenceNumber();
                        if (seq != 0 && seq != lastClipSeq)
                        {
                            if (DateTime.UtcNow.Ticks < Interlocked.Read(ref suppressClipTicks))
                            {
                                lastClipSeq = seq;
                            }
                            else
                            {
                                int tries = 0;
                                bool done = false;
                                while (tries < 4 && !stopRequested)
                                {
                                    try { CaptureClipboard(); done = true; break; }
                                    catch { tries++; Thread.Sleep(140); }
                                }
                                lastClipSeq = seq;
                                if (done) revision++;
                            }
                        }
                    }
                    catch { }
                    Thread.Sleep(400);
                }
            }
            catch (Exception ex) { Log("clipboard thread: " + ex.Message); }
        });
        t.IsBackground = true;
        t.SetApartmentState(ApartmentState.STA);
        t.Name = "vx-clip";
        t.Start();
    }

    static bool SetClipboardFromItem(int id)
    {
        VxClip c = null;
        lock (clipLock) { foreach (VxClip x in clips) if (x.Id == id) { c = x; break; } }
        if (c == null) return false;
        string full = ClipFullPath(c);
        if (!File.Exists(full)) return false;
        bool ok = false;
        // Suppress capture BEFORE touching the clipboard so the poller can never re-capture our own copy-back.
        Interlocked.Exchange(ref suppressClipTicks, DateTime.UtcNow.AddSeconds(4).Ticks);
        Thread t = new Thread(delegate()
        {
            try
            {
                if (c.Kind == "image")
                {
                    using (System.Drawing.Image img = System.Drawing.Image.FromFile(full))
                    {
                        System.Windows.Forms.Clipboard.SetImage(img);
                    }
                }
                else
                {
                    System.Windows.Forms.Clipboard.SetText(File.ReadAllText(full, Encoding.UTF8));
                }
                ok = true;
            }
            catch (Exception ex) { Log("clipboard copy: " + ex.Message); }
            finally
            {
                Interlocked.Exchange(ref suppressClipTicks, DateTime.UtcNow.AddSeconds(2.5).Ticks);
                try { lastClipSeq = GetClipboardSequenceNumber(); } catch { }
            }
        });
        t.SetApartmentState(ApartmentState.STA);
        t.IsBackground = true;
        t.Start();
        t.Join(4000);
        return ok;
    }

    static bool SetClipboardText(string text)
    {
        bool ok = false;
        Interlocked.Exchange(ref suppressClipTicks, DateTime.UtcNow.AddSeconds(4).Ticks);
        Thread t = new Thread(delegate()
        {
            try { System.Windows.Forms.Clipboard.SetText(text); ok = true; }
            catch (Exception ex) { Log("clipboard copy text: " + ex.Message); }
            finally
            {
                Interlocked.Exchange(ref suppressClipTicks, DateTime.UtcNow.AddSeconds(2.5).Ticks);
                try { lastClipSeq = GetClipboardSequenceNumber(); } catch { }
            }
        });
        t.SetApartmentState(ApartmentState.STA);
        t.IsBackground = true;
        t.Start();
        t.Join(4000);
        return ok;
    }

    static bool CopyClipsToClipboard(List<int> ids, out int texts, out int images, out string error)
    {
        texts = 0; images = 0; error = null;
        List<VxClip> sel = new List<VxClip>();
        lock (clipLock) { foreach (int id in ids) { foreach (VxClip c in clips) if (c.Id == id) { sel.Add(c); break; } } }
        if (sel.Count == 0) { error = "No clipboard items selected."; return false; }
        if (sel.Count == 1 && sel[0].Kind == "image")
        {
            if (!SetClipboardFromItem(sel[0].Id)) { error = "Could not copy this image back to the Windows clipboard."; return false; }
            images = 1;
            return true;
        }
        StringBuilder sb = new StringBuilder();
        foreach (VxClip c in sel)
        {
            if (c.Kind == "image") { images++; continue; }
            string full = ClipFullPath(c);
            if (!File.Exists(full)) continue;
            string tx = File.ReadAllText(full, Encoding.UTF8);
            if (sb.Length > 0) sb.Append("\r\n\r\n");
            sb.Append(tx);
            texts++;
        }
        if (sb.Length == 0) { error = "Only images were selected - select one image at a time to copy it back."; return false; }
        if (!SetClipboardText(sb.ToString())) { error = "Could not write to the Windows clipboard."; return false; }
        return true;
    }

    static string BuildEventsJson()
    {
        StringBuilder sb = new StringBuilder(8192);
        lock (stateLock)
        {
            sb.Append("{\"events\":[");
            for (int i = 0; i < events.Count; i++)
            {
                if (i > 0) sb.Append(',');
                VxEvent ev = events[i];
                sb.Append("{\"id\":").Append(ev.Id).Append(",\"ts\":").Append(Fmt(ev.Ts)).Append(",\"kind\":").Append(JStr(ev.Kind)).Append(",\"detail\":").Append(JStr(ev.Detail)).Append('}');
            }
            sb.Append("]}");
        }
        return sb.ToString();
    }

    static string BuildClipsJson(string day, string kind, string q)
    {
        StringBuilder sb = new StringBuilder(16384);
        lock (clipLock)
        {
            Dictionary<string, int> counts = new Dictionary<string, int>();
            foreach (VxClip c in clips) { int n; counts.TryGetValue(c.Day, out n); counts[c.Day] = n + 1; }
            List<string> days = new List<string>(counts.Keys);
            days.Sort(delegate(string a, string b) { return string.Compare(b, a, StringComparison.Ordinal); });
            string ql = (q ?? "").Trim().ToLowerInvariant();
            string[] terms = ql.Length == 0 ? new string[0] : ql.Split(new char[] { ' ' }, StringSplitOptions.RemoveEmptyEntries);
            string kf = (kind ?? "").Trim().ToLowerInvariant();
            List<VxClip> items = new List<VxClip>();
            for (int i = clips.Count - 1; i >= 0; i--)
            {
                VxClip c = clips[i];
                if (!string.IsNullOrEmpty(day) && day != "all" && c.Day != day) continue;
                if (kf.Length > 0 && kf != "all")
                {
                    bool match = c.Kind == kf;
                    if (!match)
                    {
                        string tagsLow = (c.Tags ?? "").ToLowerInvariant();
                        string[] parts = tagsLow.Split(new char[] { ',' });
                        foreach (string part in parts) { if (part.Trim() == kf || part.Trim().Replace(" / ", "/").StartsWith(kf)) { match = true; break; } }
                    }
                    if (!match) continue;
                }
                if (terms.Length > 0)
                {
                    string dayLabel = c.Day ?? "";
                    try { dayLabel = new DateTime(1970, 1, 1, 0, 0, 0, DateTimeKind.Utc).AddSeconds(c.CreatedAt).ToLocalTime().ToString("yyyy-MM-dd HH:mm"); } catch { }
                    string hay = (ClipDisplayName(c) + " " + (c.Preview ?? "") + " " + (c.SourceApp ?? "") + " " + (c.Tags ?? "") + " " + (c.Kind ?? "") + " " + dayLabel).ToLowerInvariant();
                    bool all = true;
                    foreach (string term in terms) { if (hay.IndexOf(term, StringComparison.Ordinal) < 0) { all = false; break; } }
                    if (!all) continue;
                }
                items.Add(c);
            }
            int pinnedCount = 0;
            foreach (VxClip c in clips) if (c.Pinned) pinnedCount++;
            sb.Append("{\"total\":").Append(clips.Count).Append(",\"pinned\":").Append(pinnedCount).Append(",\"shown\":").Append(Math.Min(items.Count, 500)).Append(",\"truncated\":").Append(items.Count > 500 ? "true" : "false").Append(",\"clip_retention_days\":").Append(clipRetentionDays).Append(",\"days\":[");
            bool first = true;
            foreach (string d in days) { if (!first) sb.Append(','); first = false; sb.Append("{\"day\":").Append(JStr(d)).Append(",\"count\":").Append(counts[d]).Append('}'); }
            sb.Append("],\"items\":[");
            int max = Math.Min(items.Count, 500);
            for (int i = 0; i < max; i++)
            {
                VxClip c = items[i];
                if (i > 0) sb.Append(',');
                string ext = c.Kind == "image" ? "png" : "txt";
                string tags = c.Tags ?? "";
                if (tags.Length == 0) tags = AutoTagClip(c.Kind, c.Preview, c.SourceApp);
                sb.Append("{\"id\":").Append(c.Id).Append(",\"day\":").Append(JStr(c.Day)).Append(",\"created_at\":").Append(Fmt(c.CreatedAt)).Append(",\"kind\":").Append(JStr(c.Kind)).Append(",\"name\":").Append(JStr(ClipDisplayName(c))).Append(",\"custom_name\":").Append(JStr(c.CustomName ?? "")).Append(",\"auto_name\":").Append(JStr(ClipAutoName(c))).Append(",\"preview\":").Append(JStr(c.Preview ?? "")).Append(",\"size\":").Append(c.Size).Append(",\"width\":").Append(c.Width).Append(",\"height\":").Append(c.Height).Append(",\"ext\":").Append(JStr(ext)).Append(",\"source_app\":").Append(JStr(c.SourceApp ?? "")).Append(",\"tags\":").Append(JStr(tags)).Append(",\"pinned\":").Append(c.Pinned ? "true" : "false").Append('}');
            }
            sb.Append("]}");
        }
        return sb.ToString();
    }

    // ---------------------------------------------------------------- deleted-file restore (separate Deleted filter)
    static bool RestoreOneFileCore(string sourceId, string rel, out string path, out bool original, out long bytes, out string error)
    {
        path = ""; original = false; bytes = 0; error = null;
        string label = null, root = null;
        int vid = 0; bool wasDeleted = false; long vSize = 0, vMtime = 0;
        lock (stateLock)
        {
            VxSource s;
            if (!sources.TryGetValue(sourceId, out s)) { error = "Source not found."; return false; }
            label = s.Label ?? s.Id; root = s.RootPath ?? "";
            VxEntry e;
            if (!s.Entries.TryGetValue(rel, out e)) { error = "File not found in this source."; return false; }
            if (e.IsDir) { error = "Not a file."; return false; }
            vid = e.VersionId; wasDeleted = e.Deleted;
            VxVersion v;
            if (vid <= 0 || !versionsById.TryGetValue(vid, out v)) { error = "No stored content yet: this file is a 0 MB lazy index and its content was not captured before deletion (not in Recycle Bin or RAM buffer)."; return false; }
            vSize = v.Size; vMtime = v.MtimeUtcTicks;
        }
        bool orig = (!string.IsNullOrEmpty(root) && Directory.Exists(root));
        string baseDir = orig ? root : Path.Combine(RestoreBaseDir(), SafeName(label));
        try
        {
            path = SafeTarget(baseDir, rel);
            bool vok;
            RestoreVersionTo(rel, vid, baseDir, out bytes, out vok);
        }
        catch (Exception ex) { error = ex.Message; return false; }
        original = orig;
        if (orig)
        {
            VxSource restoredSrc = null;
            lock (stateLock)
            {
                VxSource s; VxEntry e;
                if (sources.TryGetValue(sourceId, out s) && s.Entries.TryGetValue(rel, out e) && e.VersionId == vid)
                {
                    e.Deleted = false; e.Mode = "full"; e.Size = vSize; e.MtimeUtcTicks = vMtime; e.Error = null;
                    restoredSrc = s;
                    revision++; dirty = true;
                }
            }
            if (restoredSrc != null) RememberPriorFromDisk(restoredSrc, rel, path, vSize);
        }
        AddEvent("restore", (wasDeleted ? "deleted file restored: " : "file restored: ") + rel + " -> " + path);
        return true;
    }

    static string RestoreSingleFileJson(string sourceId, string rel)
    {
        string path, error; bool original; long bytes;
        bool ok = RestoreOneFileCore(sourceId, rel, out path, out original, out bytes, out error);
        if (!ok)
        {
            bool noSource = (error == "Source not found.");
            if (noSource) return null;
            return "{\"error\":" + JStr(error) + "}";
        }
        return "{\"ok\":true,\"path\":" + JStr(path) + ",\"bytes\":" + bytes + ",\"original\":" + (original ? "true" : "false") + "}";
    }

    static string RestoreDeletedAllJson(string sourceId)
    {
        List<string> rels = new List<string>();
        int skipped = 0;
        lock (stateLock)
        {
            VxSource s;
            if (!sources.TryGetValue(sourceId, out s)) return null;
            foreach (VxEntry e in s.Entries.Values)
            {
                if (!IsRecoverableDeletedLocked(e)) continue;
                rels.Add(e.RelPath);
            }
        }
        int restored = 0, failed = 0, fallback = 0;
        long totalBytes = 0;
        List<string> errs = new List<string>();
        foreach (string rel in rels)
        {
            string path, error; bool original; long bytes;
            if (RestoreOneFileCore(sourceId, rel, out path, out original, out bytes, out error)) { restored++; totalBytes += bytes; if (!original) fallback++; }
            else { failed++; if (errs.Count < 5) errs.Add(rel + ": " + error); }
        }
        StringBuilder sb = new StringBuilder();
        sb.Append("{\"ok\":true,\"restored\":").Append(restored).Append(",\"failed\":").Append(failed).Append(",\"skipped\":").Append(skipped).Append(",\"restored_bytes\":").Append(totalBytes).Append(",\"fallback\":").Append(fallback).Append(",\"errors\":[");
        for (int i = 0; i < errs.Count; i++) { if (i > 0) sb.Append(','); sb.Append(JStr(errs[i])); }
        sb.Append("]}");
        return sb.ToString();
    }

    static void StreamClip(NetworkStream ns, int id, bool inline)
    {
        VxClip c = null;
        lock (clipLock) { foreach (VxClip x in clips) if (x.Id == id) { c = x; break; } }
        if (c == null) { SendJson(ns, 404, "{\"error\":\"Clipboard item not found\"}", null); return; }
        string full = ClipFullPath(c);
        if (!File.Exists(full)) { SendJson(ns, 404, "{\"error\":\"Clipboard file missing\"}", null); return; }
        byte[] data = File.ReadAllBytes(full);
        bool img = (c.Kind == "image");
        string ctype = img ? "image/png" : "text/plain; charset=utf-8";
        StringBuilder fn = new StringBuilder();
        string baseName = ClipDisplayName(c) ?? "clip";
        for (int i = 0; i < baseName.Length && fn.Length < 80; i++)
        {
            char ch = baseName[i];
            if (ch > 32 && ch < 127 && ch != '"' && ch != '\\' && ch != '/' && ch != '%' && ch != ':' && ch != '*' && ch != '?' && ch != '<' && ch != '>' && ch != '|') fn.Append(ch);
            else fn.Append('_');
        }
        if (fn.Length == 0) fn.Append("clip");
        string fname = fn.ToString() + (img ? ".png" : ".txt");
        StringBuilder sb = new StringBuilder();
        sb.Append("HTTP/1.1 200 OK\r\nContent-Type: ").Append(ctype).Append("\r\nContent-Length: ").Append(data.Length).Append("\r\nContent-Disposition: ").Append(inline ? "inline" : "attachment").Append("; filename=\"").Append(fname).Append("\"\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nConnection: close\r\n\r\n");
        byte[] head = Encoding.ASCII.GetBytes(sb.ToString());
        ns.Write(head, 0, head.Length);
        ns.Write(data, 0, data.Length);
        ns.Flush();
    }

    // ---------------------------------------------------------------- portal lifecycle
    public static void OnHotkey()
    {
        try { OpenPortal(); } catch (Exception e) { Log("hotkey open: " + e.Message); }
    }

    static void OpenPortal()
    {
        try
        {
            EnsurePortalListening();
            if (GetEnv("VX_TEST_MODE") == "1") return;
            try { Process.Start(new ProcessStartInfo("http://127.0.0.1:" + PORT + "/") { UseShellExecute = true }); }
            catch (Exception e) { Log("browser open: " + e.Message); }
        }
        catch (Exception e) { Log("open portal: " + e.Message); }
    }

    static bool EnsurePortalListening()
    {
        lock (portalLock)
        {
            if (portalListener != null)
            {
                if (portalLoopAlive) { portalLastActivity = DateTime.UtcNow; return true; }
                try { portalListener.Stop(); } catch { }
                portalListener = null;
                portalLoopAlive = false;
            }
            TcpListener l = null;
            for (int attempt = 0; attempt < 2 && l == null; attempt++)
            {
                try
                {
                    TcpListener cand = new TcpListener(IPAddress.Loopback, PORT);
                    if (attempt > 0) cand.Server.SetSocketOption(SocketOptionLevel.Socket, SocketOptionName.ReuseAddress, true);
                    cand.Start(64);
                    l = cand;
                }
                catch (Exception e) { if (attempt > 0) Log("portal bind failed: " + e.Message); }
            }
            if (l == null) { portalListener = null; portalLoopAlive = false; return false; }
            portalListener = l;
            portalLoopAlive = true;
            portalLastActivity = DateTime.UtcNow;
            Thread th = new Thread(PortalAcceptLoop);
            th.IsBackground = true; th.Name = "vx-portal"; th.Start(l);
            AddEvent("portal", "Recovery Portal opened on http://127.0.0.1:" + PORT);
            return true;
        }
    }

    static void StopPortal(string why)
    {
        TcpListener l;
        lock (portalLock) { l = portalListener; portalListener = null; portalLoopAlive = false; sessions.Clear(); }
        if (l != null)
        {
            try { l.Stop(); } catch { }
            AddEvent("portal", "Recovery Portal closed (" + why + ")");
        }
    }

    static void PortalAcceptLoop(object state)
    {
        TcpListener mine = state as TcpListener;
        if (mine == null) return;
        try
        {
            while (mine != null)
            {
                TcpListener l;
                lock (portalLock) { l = portalListener; }
                if (l == null || !object.ReferenceEquals(l, mine)) break;
                try
                {
                    if (!l.Pending()) { Thread.Sleep(20); continue; }
                    TcpClient c = l.AcceptTcpClient();
                    portalLastActivity = DateTime.UtcNow;
                    // Each request runs on its own thread so a slow restore/download can never stall the accept loop.
                    Thread worker = new Thread(delegate()
                    {
                        try { HandleClient(c); } catch (Exception e) { Log("portal request: " + e.Message); }
                        finally { try { c.Close(); } catch { } }
                    });
                    worker.IsBackground = true; worker.Name = "vx-http"; worker.Start();
                }
                catch (SocketException) { bool same; lock (portalLock) { same = object.ReferenceEquals(portalListener, mine); } if (!same) break; Thread.Sleep(50); }
                catch (InvalidOperationException) { break; }
                catch (Exception e) { Log("portal loop: " + e.Message); Thread.Sleep(80); }
            }
        }
        finally
        {
            lock (portalLock) { if (object.ReferenceEquals(portalListener, mine)) portalLoopAlive = false; }
        }
    }

    // ---------------------------------------------------------------- portal HTTP
    static void SendJson(NetworkStream ns, int code, string json, List<string> extra)
    {
        WriteResponse(ns, code, "application/json; charset=utf-8", Encoding.UTF8.GetBytes(json), extra);
    }

    static void WriteResponse(NetworkStream ns, int code, string ctype, byte[] body, List<string> extra)
    {
        string reason = "OK";
        if (code == 204) reason = "No Content";
        else if (code == 400) reason = "Bad Request";
        else if (code == 401) reason = "Unauthorized";
        else if (code == 404) reason = "Not Found";
        else if (code == 409) reason = "Conflict";
        else if (code == 429) reason = "Too Many Requests";
        else if (code == 500) reason = "Internal Server Error";
        StringBuilder sb = new StringBuilder();
        sb.Append("HTTP/1.1 ").Append(code).Append(' ').Append(reason).Append("\r\n");
        sb.Append("Content-Type: ").Append(ctype ?? "application/octet-stream").Append("\r\n");
        sb.Append("Content-Length: ").Append(body.Length).Append("\r\n");
        sb.Append("Cache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\n");
        if (extra != null) foreach (string h in extra) sb.Append(h).Append("\r\n");
        sb.Append("\r\n");
        byte[] head = Encoding.ASCII.GetBytes(sb.ToString());
        ns.Write(head, 0, head.Length);
        if (body.Length > 0) ns.Write(body, 0, body.Length);
        ns.Flush();
    }

    static int IndexOfBytes(byte[] buf, int len, string pattern)
    {
        byte[] pat = Encoding.ASCII.GetBytes(pattern);
        int limit = len - pat.Length;
        for (int i = 0; i <= limit; i++)
        {
            bool ok = true;
            for (int j = 0; j < pat.Length; j++) if (buf[i + j] != pat[j]) { ok = false; break; }
            if (ok) return i;
        }
        return -1;
    }

    static string UrlDecode(string s)
    {
        try { return Uri.UnescapeDataString((s ?? "").Replace("+", " ")); } catch { return s ?? ""; }
    }

    static Dictionary<string, string> ParseQuery(string q)
    {
        Dictionary<string, string> d = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        if (string.IsNullOrEmpty(q)) return d;
        foreach (string part in q.Split('&'))
        {
            if (part.Length == 0) continue;
            int eq = part.IndexOf('=');
            if (eq < 0) d[UrlDecode(part)] = "";
            else d[UrlDecode(part.Substring(0, eq))] = UrlDecode(part.Substring(eq + 1));
        }
        return d;
    }

    static string Q(Dictionary<string, string> d, string k)
    {
        string v; if (d != null && d.TryGetValue(k, out v)) return v ?? "";
        return "";
    }

    static List<int> ParseIds(string csv, string single)
    {
        List<int> ids = new List<int>();
        if (!string.IsNullOrEmpty(csv))
        {
            foreach (string part in csv.Split(','))
            {
                int v; if (int.TryParse(part.Trim(), out v) && v > 0 && !ids.Contains(v)) ids.Add(v);
            }
        }
        int one;
        if (ids.Count == 0 && int.TryParse((single ?? "").Trim(), out one) && one > 0) ids.Add(one);
        return ids;
    }

    static string CookieToken(Dictionary<string, string> headers)
    {
        string cookie;
        if (!headers.TryGetValue("Cookie", out cookie) || cookie == null) return null;
        foreach (string part in cookie.Split(';'))
        {
            string p = part.Trim();
            int eq = p.IndexOf('=');
            if (eq <= 0) continue;
            if (p.Substring(0, eq).Trim() == "vxs_session") return p.Substring(eq + 1).Trim();
        }
        return null;
    }

    static string CreateSession()
    {
        byte[] b = new byte[24];
        using (RNGCryptoServiceProvider rng = new RNGCryptoServiceProvider()) rng.GetBytes(b);
        string tok = Convert.ToBase64String(b).Replace("+", "-").Replace("/", "_").TrimEnd('=');
        lock (portalLock) { sessions[tok] = DateTime.UtcNow; }
        return tok;
    }

    static bool CheckSession(string tok)
    {
        if (string.IsNullOrEmpty(tok)) return false;
        lock (portalLock)
        {
            DateTime t;
            if (!sessions.TryGetValue(tok, out t)) return false;
            if ((DateTime.UtcNow - t).TotalDays > 7) { sessions.Remove(tok); return false; }
            sessions[tok] = DateTime.UtcNow;
            return true;
        }
    }

    static void DropSession(string tok)
    {
        if (string.IsNullOrEmpty(tok)) return;
        lock (portalLock) { sessions.Remove(tok); }
    }

    static void StreamDownload(NetworkStream ns, int versionId)
    {
        VxVersion v;
        lock (stateLock) { versionsById.TryGetValue(versionId, out v); }
        if (v == null) { SendJson(ns, 404, "{\"error\":\"Version not found\"}", null); return; }
        StringBuilder fn = new StringBuilder();
        foreach (char ch in (v.Name ?? "shadow-file")) { if (ch > 32 && ch < 127 && ch != '"' && ch != '\\' && ch != '/' && ch != '%') fn.Append(ch); else fn.Append('_'); }
        StringBuilder sb = new StringBuilder();
        sb.Append("HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nContent-Length: ").Append(v.Size).Append("\r\nContent-Disposition: attachment; filename=\"").Append(fn.ToString()).Append("\"\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nConnection: close\r\n\r\n");
        byte[] head = Encoding.ASCII.GetBytes(sb.ToString());
        ns.Write(head, 0, head.Length);
        foreach (VxChunkRef cr in v.Chunks)
        {
            byte[] data = ReadChunk(cr.Hash);
            ns.Write(data, 0, data.Length);
        }
        ns.Flush();
    }

    static void HandleClient(TcpClient c)
    {
        c.ReceiveTimeout = 8000;
        c.SendTimeout = 60000;
        using (NetworkStream ns = c.GetStream())
        {
            ns.ReadTimeout = 8000;
            ns.WriteTimeout = 60000;
            byte[] headerBuf = new byte[65536];
            int hlen = 0, headerEnd = -1;
            while (hlen < headerBuf.Length)
            {
                int n = ns.Read(headerBuf, hlen, headerBuf.Length - hlen);
                if (n <= 0) return;
                hlen += n;
                headerEnd = IndexOfBytes(headerBuf, hlen, "\r\n\r\n");
                if (headerEnd >= 0) break;
            }
            if (headerEnd < 0) { SendJson(ns, 400, "{\"error\":\"Bad request\"}", null); return; }
            string head = Encoding.ASCII.GetString(headerBuf, 0, headerEnd);
            string[] lines = head.Split(new string[] { "\r\n" }, StringSplitOptions.None);
            if (lines.Length == 0) return;
            string[] rl = lines[0].Split(' ');
            if (rl.Length < 2) { SendJson(ns, 400, "{\"error\":\"Bad request\"}", null); return; }
            string method = rl[0].ToUpperInvariant();
            string target = rl[1];
            Dictionary<string, string> headers = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            for (int i = 1; i < lines.Length; i++)
            {
                int idx = lines[i].IndexOf(':');
                if (idx > 0) headers[lines[i].Substring(0, idx).Trim()] = lines[i].Substring(idx + 1).Trim();
            }
            int contentLength = 0;
            string cl;
            if (headers.TryGetValue("Content-Length", out cl)) int.TryParse(cl, out contentLength);
            if (contentLength < 0 || contentLength > 262144) { SendJson(ns, 400, "{\"error\":\"Request too large\"}", null); return; }
            byte[] body = new byte[contentLength];
            int have = Math.Min(hlen - (headerEnd + 4), contentLength);
            if (have > 0) Buffer.BlockCopy(headerBuf, headerEnd + 4, body, 0, have);
            while (have < contentLength)
            {
                int n = ns.Read(body, have, contentLength - have);
                if (n <= 0) break;
                have += n;
            }
            string bodyText = Encoding.UTF8.GetString(body, 0, have);
            string path = target, query = "";
            int qi = target.IndexOf('?');
            if (qi >= 0) { query = target.Substring(qi + 1); path = target.Substring(0, qi); }
            path = UrlDecode(path);
            if (path.Length > 1 && path.EndsWith("/")) path = path.TrimEnd('/');
            Dictionary<string, string> q = ParseQuery(query);
            string token = CookieToken(headers);
            bool authed = CheckSession(token);

            if (method == "GET" && path == "/")
            {
                WriteResponse(ns, 200, "text/html; charset=utf-8", Encoding.UTF8.GetBytes(PORTAL_HTML), null);
                return;
            }
            if (path == "/favicon.ico") { WriteResponse(ns, 204, "image/x-icon", new byte[0], null); return; }
            if (method == "GET" && path == "/api/status")
            {
                SendJson(ns, 200, "{\"name\":\"VexelShadowCore Launcher\",\"mode\":\"launcher\",\"version\":\"" + VER + "\",\"locked\":" + (authed ? "false" : "true") + ",\"needs_setup\":" + (HasPassword() ? "false" : "true") + ",\"host\":\"127.0.0.1\",\"port\":" + PORT + "}", null);
                return;
            }
            if (method == "POST" && path == "/api/setup")
            {
                if (HasPassword()) { SendJson(ns, 400, "{\"error\":\"Master Password is already configured.\"}", null); return; }
                Dictionary<string, string> form = ParseQuery(bodyText);
                string pw = Q(form, "password");
                if (pw.Length < 4) { SendJson(ns, 400, "{\"error\":\"Master Password must be at least 4 characters.\"}", null); return; }
                try { SetPassword(pw); }
                catch (Exception ex) { SendJson(ns, 500, "{\"error\":" + JStr("Could not save password: " + ex.Message) + "}", null); return; }
                string tok = CreateSession();
                List<string> hdrs = new List<string>();
                hdrs.Add("Set-Cookie: vxs_session=" + tok + "; HttpOnly; SameSite=Strict; Path=/");
                AddEvent("password", "Master Password created from 127.0.0.1");
                SendJson(ns, 200, "{\"ok\":true}", hdrs);
                return;
            }
            if (method == "POST" && path == "/api/login")
            {
                int recent;
                lock (portalLock)
                {
                    DateTime cut = DateTime.UtcNow.AddSeconds(-60);
                    int w = 0;
                    for (int i = 0; i < failedLogins.Count; i++) if (failedLogins[i] >= cut) failedLogins[w++] = failedLogins[i];
                    failedLogins.RemoveRange(w, failedLogins.Count - w);
                    recent = failedLogins.Count;
                }
                if (recent >= 10) { SendJson(ns, 429, "{\"error\":\"Too many attempts. Wait a minute and try again.\"}", null); return; }
                Dictionary<string, string> form = ParseQuery(bodyText);
                string pw = Q(form, "password");
                if (!VerifyPassword(pw))
                {
                    lock (portalLock) { failedLogins.Add(DateTime.UtcNow); }
                    SendJson(ns, 401, "{\"error\":\"Wrong Master Password.\"}", null);
                    return;
                }
                string tok = CreateSession();
                List<string> hdrs = new List<string>();
                hdrs.Add("Set-Cookie: vxs_session=" + tok + "; HttpOnly; SameSite=Strict; Path=/");
                SendJson(ns, 200, "{\"ok\":true}", hdrs);
                return;
            }
            if (method == "POST" && path == "/api/logout")
            {
                DropSession(token);
                List<string> hdrs = new List<string>();
                hdrs.Add("Set-Cookie: vxs_session=; HttpOnly; SameSite=Strict; Path=/; Max-Age=0");
                SendJson(ns, 200, "{\"ok\":true}", hdrs);
                return;
            }
            if (!path.StartsWith("/api/")) { SendJson(ns, 404, "{\"error\":\"Not found\"}", null); return; }
            if (!authed) { SendJson(ns, 401, "{\"error\":\"Locked - unlock with the Master Password.\"}", null); return; }

            if (method == "GET" && path == "/api/overview") { SendJson(ns, 200, BuildOverviewJson(), null); return; }
            if (method == "GET" && path == "/api/files")
            {
                string sid = Q(q, "source");
                string json = BuildFilesJson(sid);
                if (json == null) { SendJson(ns, 404, "{\"error\":\"Source not found\"}", null); return; }
                SendJson(ns, 200, json, null);
                return;
            }
            if (method == "GET" && path == "/api/versions")
            {
                string sid = Q(q, "source"), rel = Q(q, "rel");
                string json = BuildVersionsJson(sid, rel);
                if (json == null) { SendJson(ns, 404, "{\"error\":\"Source not found\"}", null); return; }
                SendJson(ns, 200, json, null);
                return;
            }
            if (method == "GET" && path == "/api/download")
            {
                int vid;
                if (!int.TryParse(Q(q, "version"), out vid)) { SendJson(ns, 400, "{\"error\":\"Bad version id\"}", null); return; }
                StreamDownload(ns, vid);
                return;
            }
            if (method == "GET" && path == "/api/snapshots")
            {
                SendJson(ns, 200, BuildSnapshotsJson(), null);
                return;
            }
            if (method == "GET" && path == "/api/snapshot-sources")
            {
                SendJson(ns, 200, BuildSnapshotSourcesJson(), null);
                return;
            }
            if (method == "GET" && path == "/api/snapshots/compare")
            {
                int svid = 0; int.TryParse(Q(q, "version"), out svid);
                string json = BuildSnapshotCompareJson(Q(q, "source"), Q(q, "rel"), svid);
                if (json == null) { SendJson(ns, 404, "{\"error\":\"Source not found\"}", null); return; }
                if (json.StartsWith("{\"error\"")) SendJson(ns, 400, json, null); else SendJson(ns, 200, json, null);
                return;
            }
            if (method == "GET" && path == "/api/snapshots/raw")
            {
                int svid = 0;
                if (!int.TryParse(Q(q, "version"), out svid)) { SendJson(ns, 400, "{\"error\":\"Bad version id\"}", null); return; }
                StreamSnapshotRaw(ns, svid, Q(q, "inline") == "1");
                return;
            }
            if (method == "GET" && path == "/api/snapshots/live")
            {
                StreamLiveFile(ns, Q(q, "source"), Q(q, "rel"), Q(q, "inline") == "1");
                return;
            }
            if (method == "POST" && path == "/api/snapshots/delete")
            {
                Dictionary<string, string> form = ParseQuery(bodyText);
                string json = DeleteSnapshotVersionsJson(Q(form, "ids"));
                if (json.StartsWith("{\"error\"")) SendJson(ns, 400, json, null); else SendJson(ns, 200, json, null);
                return;
            }
            if (method == "POST" && path == "/api/snapshots/restore")
            {
                Dictionary<string, string> form = ParseQuery(bodyText);
                int svid = 0; int.TryParse(Q(form, "version"), out svid);
                string json = RestoreSnapshotVersionJson(svid, Q(form, "target_dir"));
                if (json.StartsWith("{\"error\"")) SendJson(ns, 400, json, null); else SendJson(ns, 200, json, null);
                return;
            }
            if (method == "POST" && path == "/api/restore")
            {
                Dictionary<string, string> form = ParseQuery(bodyText);
                string sid = Q(form, "source"), targetDir = Q(form, "target_dir").Trim();
                string json = RunRestore(sid, targetDir);
                if (json == null) { SendJson(ns, 404, "{\"error\":\"Source not found.\"}", null); return; }
                SendJson(ns, 200, json, null);
                return;
            }
            if (method == "POST" && path == "/api/restore-file")
            {
                Dictionary<string, string> form = ParseQuery(bodyText);
                string sid = Q(form, "source"), rel = Q(form, "rel");
                string json = RestoreSingleFileJson(sid, rel);
                if (json == null) { SendJson(ns, 404, "{\"error\":\"Source not found.\"}", null); return; }
                if (json.StartsWith("{\"ok\":true")) SendJson(ns, 200, json, null); else SendJson(ns, 400, json, null);
                return;
            }
            if (method == "POST" && path == "/api/restore-deleted")
            {
                Dictionary<string, string> form = ParseQuery(bodyText);
                string json = RestoreDeletedAllJson(Q(form, "source"));
                if (json == null) { SendJson(ns, 404, "{\"error\":\"Source not found.\"}", null); return; }
                SendJson(ns, 200, json, null);
                return;
            }
            if (method == "GET" && path == "/api/settings") { SendJson(ns, 200, BuildSettingsJson(), null); return; }
            if (method == "POST" && path == "/api/settings")
            {
                Dictionary<string, string> form = ParseQuery(bodyText);
                bool changedCfg = false;
                int rd, cd;
                if (int.TryParse(Q(form, "retention_days"), out rd) && rd >= 0) { retentionDays = Math.Min(rd, 3650); changedCfg = true; }
                if (int.TryParse(Q(form, "clip_retention_days"), out cd) && cd >= 0) { clipRetentionDays = Math.Min(cd, 3650); changedCfg = true; }
                if (changedCfg)
                {
                    lock (stateLock) { SaveConfig(); }
                    nextPruneAt = 0;
                    AddEvent("settings", "Retention updated - drive content: " + (retentionDays > 0 ? retentionDays + " days" : "never") + ", clipboard: " + (clipRetentionDays > 0 ? clipRetentionDays + " days" : "never"));
                }
                SendJson(ns, 200, BuildSettingsJson(), null);
                return;
            }
            if (method == "POST" && path == "/api/settings/move-vault")
            {
                Dictionary<string, string> form = ParseQuery(bodyText);
                int mf; long mb; string err;
                string moved = MoveVault(Q(form, "path"), out mf, out mb, out err);
                if (moved == null) { SendJson(ns, 400, "{\"error\":" + JStr(err ?? "Move failed.") + "}", null); return; }
                SendJson(ns, 200, "{\"ok\":true,\"vault_path\":" + JStr(moved) + ",\"moved_files\":" + mf + ",\"moved_bytes\":" + mb + "}", null);
                return;
            }
            if (method == "POST" && path == "/api/prune") { RunPrune(true); SaveIndexNow(); SendJson(ns, 200, "{\"ok\":true}", null); return; }
            if (method == "GET" && path == "/api/drives") { SendJson(ns, 200, BuildDrivesJson(), null); return; }
            if (method == "GET" && path == "/api/presets") { SendJson(ns, 200, BuildPresetsJson(), null); return; }
            if (method == "POST" && path == "/api/presets/toggle")
            {
                Dictionary<string, string> form = ParseQuery(bodyText);
                string key = Q(form, "key");
                string action = Q(form, "action").Trim().ToLowerInvariant();
                string customPath = Q(form, "path").Trim();
                if (action != "" && action != "on" && action != "off" && action != "toggle") { SendJson(ns, 400, "{\"error\":\"Unknown preset action.\"}", null); return; }
                List<string> paths;
                if (customPath.Length > 0)
                {
                    string resolved = ResolveFolderInput(customPath);
                    if (resolved == null || !Directory.Exists(resolved)) { SendJson(ns, 400, "{\"error\":\"Folder does not exist.\"}", null); return; }
                    paths = new List<string> { resolved };
                }
                else
                {
                    paths = PresetPaths(key);
                    if (paths.Count == 0) { SendJson(ns, 400, "{\"error\":\"That preset folder was not found on this PC.\"}", null); return; }
                }
                bool allWatchedList = true;
                lock (stateLock) { foreach (string pp in paths) { if (!watchedFolders.Exists(delegate(string w) { return w.Equals(pp, StringComparison.OrdinalIgnoreCase); })) { allWatchedList = false; break; } } }
                bool makeOn = action == "on" ? true : (action == "off" ? false : !allWatchedList);
                bool anyChanged = false;
                if (!makeOn)
                {
                    foreach (string pp in paths)
                    {
                        bool was = false;
                        lock (stateLock)
                        {
                            was = watchedFolders.Exists(delegate(string w) { return w.Equals(pp, StringComparison.OrdinalIgnoreCase); });
                            watchedFolders.RemoveAll(delegate(string w) { return w.Equals(pp, StringComparison.OrdinalIgnoreCase); });
                            VxSource fs; if (sources.TryGetValue(FolderSourceId(pp), out fs)) { fs.Connected = false; fs.Status = "paused"; }
                            if (was) { revision++; dirty = true; anyChanged = true; }
                        }
                        if (was) AddEvent("watch-removed", pp);
                    }
                    if (anyChanged) { SaveConfig(); SyncFolderWatchers(); }
                }
                else
                {
                    foreach (string pp in paths)
                    {
                        bool added = false;
                        lock (stateLock)
                        {
                            if (!watchedFolders.Exists(delegate(string w) { return w.Equals(pp, StringComparison.OrdinalIgnoreCase); })) { watchedFolders.Add(pp); dirty = true; anyChanged = true; added = true; }
                        }
                        EnsureFolderSource(pp, added);
                    }
                    if (anyChanged) { SaveConfig(); SyncFolderWatchers(); }
                }
                StringBuilder pb = new StringBuilder();
                for (int i = 0; i < paths.Count; i++) { if (i > 0) pb.Append(','); pb.Append(JStr(paths[i])); }
                SendJson(ns, 200, "{\"ok\":true,\"watched\":" + (makeOn ? "true" : "false") + ",\"paths\":[" + pb.ToString() + "]}", null);
                return;
            }
            if (method == "POST" && path == "/api/snapshot")
            {
                Dictionary<string, string> form = ParseQuery(bodyText);
                string json = SnapshotFilesJson(Q(form, "source"), Q(form, "rels"));
                if (json == null) { SendJson(ns, 404, "{\"error\":\"Source not found.\"}", null); return; }
                SendJson(ns, 200, json, null);
                return;
            }
            if (method == "POST" && path == "/api/purge")
            {
                Dictionary<string, string> form = ParseQuery(bodyText);
                bool all = Q(form, "all") == "1";
                string json = PurgeEntriesJson(Q(form, "source"), Q(form, "rels"), all);
                if (json == null) { SendJson(ns, 404, "{\"error\":\"Source not found.\"}", null); return; }
                SendJson(ns, 200, json, null);
                return;
            }
            if (method == "GET" && path == "/api/diff")
            {
                int da = 0, db = 0;
                int.TryParse(Q(q, "a"), out da); int.TryParse(Q(q, "b"), out db);
                string json = BuildDiffJson(Q(q, "source"), Q(q, "rel"), da, db);
                if (json == null) { SendJson(ns, 404, "{\"error\":\"Source not found.\"}", null); return; }
                if (json.StartsWith("{\"error\"")) SendJson(ns, 400, json, null); else SendJson(ns, 200, json, null);
                return;
            }
            if (method == "GET" && path == "/api/events")
            {
                SendJson(ns, 200, BuildEventsJson(), null);
                return;
            }
            // ---- clipboard history (day-wise) ----
            if (method == "GET" && path == "/api/clips")
            {
                SendJson(ns, 200, BuildClipsJson(Q(q, "day"), Q(q, "kind"), Q(q, "q")), null);
                return;
            }
            if (method == "GET" && path == "/api/clips/download")
            {
                int cid;
                if (!int.TryParse(Q(q, "id"), out cid)) { SendJson(ns, 400, "{\"error\":\"Bad clip id\"}", null); return; }
                StreamClip(ns, cid, Q(q, "inline") == "1");
                return;
            }
            if (method == "POST" && path == "/api/clips/rename")
            {
                Dictionary<string, string> form = ParseQuery(bodyText);
                int cid;
                if (!int.TryParse(Q(form, "id"), out cid)) { SendJson(ns, 400, "{\"error\":\"Bad clip id\"}", null); return; }
                string newName = (Q(form, "name") ?? "").Trim();
                if (newName.Length > 120) newName = newName.Substring(0, 120);
                string resultName = null;
                lock (clipLock) { foreach (VxClip clp in clips) if (clp.Id == cid) { clp.CustomName = newName; resultName = ClipDisplayName(clp); break; } }
                if (resultName == null) { SendJson(ns, 404, "{\"error\":\"Clipboard item not found\"}", null); return; }
                SaveClipsNow();
                revision++;
                SendJson(ns, 200, "{\"ok\":true,\"name\":" + JStr(resultName) + "}", null);
                return;
            }
            if (method == "POST" && path == "/api/clips/delete")
            {
                Dictionary<string, string> form = ParseQuery(bodyText);
                List<int> ids = ParseIds(Q(form, "ids"), Q(form, "id"));
                if (ids.Count == 0) { SendJson(ns, 400, "{\"error\":\"Bad clip id\"}", null); return; }
                int removed = 0;
                lock (clipLock)
                {
                    for (int k = 0; k < ids.Count; k++)
                    {
                        for (int i = 0; i < clips.Count; i++)
                        {
                            if (clips[i].Id == ids[k])
                            {
                                try { string fp = ClipFullPath(clips[i]); if (File.Exists(fp)) File.Delete(fp); } catch { }
                                clips.RemoveAt(i); removed++; break;
                            }
                        }
                    }
                }
                if (removed == 0) { SendJson(ns, 404, "{\"error\":\"Clipboard item not found\"}", null); return; }
                SaveClipsNow();
                revision++;
                SendJson(ns, 200, "{\"ok\":true,\"removed\":" + removed + "}", null);
                return;
            }
            if (method == "POST" && path == "/api/clips/pin")
            {
                Dictionary<string, string> form = ParseQuery(bodyText);
                List<int> ids = ParseIds(Q(form, "ids"), Q(form, "id"));
                if (ids.Count == 0) { SendJson(ns, 400, "{\"error\":\"Bad clip id\"}", null); return; }
                string pf = Q(form, "pinned").Trim().ToLowerInvariant();
                int want = pf == "1" || pf == "true" ? 1 : (pf == "0" || pf == "false" ? 0 : -1);
                int changed = 0, pinnedNow = 0;
                lock (clipLock)
                {
                    foreach (int pinId in ids)
                    {
                        foreach (VxClip pinItem in clips)
                        {
                            if (pinItem.Id != pinId) continue;
                            bool pinTarget = want < 0 ? !pinItem.Pinned : (want == 1);
                            if (pinItem.Pinned != pinTarget) { pinItem.Pinned = pinTarget; changed++; }
                            if (pinItem.Pinned) pinnedNow++;
                            break;
                        }
                    }
                }
                if (changed > 0) { SaveClipsNow(); revision++; }
                SendJson(ns, 200, "{\"ok\":true,\"changed\":" + changed + ",\"pinned\":" + pinnedNow + "}", null);
                return;
            }
            if (method == "POST" && path == "/api/clips/clear")
            {
                Dictionary<string, string> form = ParseQuery(bodyText);
                string day = Q(form, "day").Trim();
                if (day.Length == 0 || day == "all") { SendJson(ns, 400, "{\"error\":\"Pick a specific day to clear.\"}", null); return; }
                int removed = 0, keptPinned = 0;
                lock (clipLock)
                {
                    for (int i = clips.Count - 1; i >= 0; i--)
                    {
                        if (clips[i].Day != day) continue;
                        if (clips[i].Pinned) { keptPinned++; continue; }
                        try { string f = ClipFullPath(clips[i]); if (File.Exists(f)) File.Delete(f); } catch { }
                        clips.RemoveAt(i); removed++;
                    }
                }
                if (removed > 0) { SaveClipsNow(); revision++; }
                SendJson(ns, 200, "{\"ok\":true,\"removed\":" + removed + ",\"kept_pinned\":" + keptPinned + "}", null);
                return;
            }
            if (method == "POST" && path == "/api/clips/copy")
            {
                Dictionary<string, string> form = ParseQuery(bodyText);
                List<int> ids = ParseIds(Q(form, "ids"), Q(form, "id"));
                if (ids.Count == 0) { SendJson(ns, 400, "{\"error\":\"No clipboard items selected.\"}", null); return; }
                int texts, images; string err;
                if (!CopyClipsToClipboard(ids, out texts, out images, out err)) { SendJson(ns, 400, "{\"error\":" + JStr(err ?? "Copy failed.") + "}", null); return; }
                SendJson(ns, 200, "{\"ok\":true,\"texts\":" + texts + ",\"images\":" + images + "}", null);
                return;
            }
            if (method == "POST" && path == "/api/events/delete")
            {
                Dictionary<string, string> form = ParseQuery(bodyText);
                bool all = Q(form, "all") == "1";
                int removed = DeleteEvents(ParseIds(Q(form, "ids"), ""), all);
                SendJson(ns, 200, "{\"ok\":true,\"removed\":" + removed + "}", null);
                return;
            }
            if (method == "POST" && path == "/api/restore-many")
            {
                Dictionary<string, string> form = ParseQuery(bodyText);
                string sid = Q(form, "source");
                string[] rels = Q(form, "rels").Split(new string[] { "\n" }, StringSplitOptions.RemoveEmptyEntries);
                VxSource chk; lock (stateLock) { sources.TryGetValue(sid, out chk); }
                if (chk == null) { SendJson(ns, 404, "{\"error\":\"Source not found.\"}", null); return; }
                int rOk = 0, rFail = 0, rFallback = 0, rSkip = 0; long rBytes = 0;
                List<string> rErrs = new List<string>();
                foreach (string raw in rels)
                {
                    string rel = raw.Trim(); if (rel.Length == 0) continue;
                    bool hasVer = false;
                    lock (stateLock)
                    {
                        VxEntry ce;
                        if (chk.Entries.TryGetValue(rel, out ce) && !ce.IsDir)
                        {
                            if (ce.Deleted) hasVer = IsRecoverableDeletedLocked(ce);
                            else { VxVersion cv; hasVer = ce.VersionId > 0 && versionsById.TryGetValue(ce.VersionId, out cv); }
                        }
                    }
                    if (!hasVer) { rSkip++; continue; }
                    string rpath, err; bool orig; long bytes;
                    if (RestoreOneFileCore(sid, rel, out rpath, out orig, out bytes, out err)) { rOk++; rBytes += bytes; if (!orig) rFallback++; }
                    else { rFail++; if (rErrs.Count < 5) rErrs.Add(rel + ": " + err); }
                }
                StringBuilder rj = new StringBuilder();
                rj.Append("{\"ok\":true,\"restored\":").Append(rOk).Append(",\"failed\":").Append(rFail).Append(",\"skipped\":").Append(rSkip).Append(",\"restored_bytes\":").Append(rBytes).Append(",\"fallback\":").Append(rFallback).Append(",\"errors\":[");
                for (int i = 0; i < rErrs.Count; i++) { if (i > 0) rj.Append(','); rj.Append(JStr(rErrs[i])); }
                rj.Append("]}");
                SendJson(ns, 200, rj.ToString(), null);
                return;
            }
            if (method == "POST" && path == "/api/folders/add")
            {
                Dictionary<string, string> form = ParseQuery(bodyText);
                string full = ResolveFolderInput(Q(form, "path"));
                if (full == null || !Directory.Exists(full)) { SendJson(ns, 400, "{\"error\":\"Folder does not exist.\"}", null); return; }
                lock (stateLock)
                {
                    if (!watchedFolders.Exists(delegate(string w) { return w.Equals(full, StringComparison.OrdinalIgnoreCase); })) { watchedFolders.Add(full); dirty = true; }
                }
                SaveConfig();
                SyncFolderWatchers();
                VxSource fs = EnsureFolderSource(full, true);
                SendJson(ns, 200, "{\"ok\":true,\"id\":" + JStr(fs != null ? fs.Id : "") + ",\"path\":" + JStr(full) + "}", null);
                return;
            }
            if (method == "POST" && path == "/api/sources/remove")
            {
                Dictionary<string, string> form = ParseQuery(bodyText);
                string sid = Q(form, "source"); if (sid.Length == 0) sid = Q(form, "id");
                string json = RemoveSourceJson(sid);
                if (json.StartsWith("{\"error\"")) SendJson(ns, 400, json, null); else SendJson(ns, 200, json, null);
                return;
            }
            if (method == "POST" && path == "/api/folders/remove")
            {
                Dictionary<string, string> form = ParseQuery(bodyText);
                string full = SafeFullPath(Q(form, "path"));
                if (full == null) { SendJson(ns, 400, "{\"error\":\"Missing path.\"}", null); return; }
                lock (stateLock)
                {
                    watchedFolders.RemoveAll(delegate(string w) { return w.Equals(full, StringComparison.OrdinalIgnoreCase); });
                    VxSource s; if (sources.TryGetValue(FolderSourceId(full), out s)) { s.Connected = false; s.Status = "paused"; }
                    revision++; dirty = true;
                }
                SaveConfig();
                SyncFolderWatchers();
                AddEvent("watch-removed", full);
                SendJson(ns, 200, "{\"ok\":true}", null);
                return;
            }
            if (method == "POST" && path == "/api/stop")
            {
                try { File.WriteAllText(stoppedFlagFile, "stop"); } catch { }
                SendJson(ns, 200, "{\"ok\":true}", null);
                AddEvent("engine", "Stop requested from Recovery Portal");
                stopRequested = true;
                Thread.Sleep(120);
                return;
            }
            SendJson(ns, 404, "{\"error\":\"Not found\"}", null);
        }
    }

    // ---------------------------------------------------------------- UI thread / hotkey / flags
    static void UiTick()
    {
        try
        {
            if (File.Exists(openFlagFile))
            {
                try { File.Delete(openFlagFile); } catch { }
                OpenPortal();
            }
            if (File.Exists(stopFlagFile))
            {
                try { File.Delete(stopFlagFile); } catch { }
                stopRequested = true;
            }
        }
        catch (Exception e) { Log("ui tick: " + e.Message); }
    }

    static void StartUiThread()
    {
        if (Interlocked.CompareExchange(ref uiThreadAlive, 1, 0) != 0) return;
        Thread t = new Thread(delegate()
        {
            try
            {
                win = new VxWin();
                uiTimer = new System.Windows.Forms.Timer();
                uiTimer.Interval = 350;
                uiTimer.Tick += delegate(object s, EventArgs e) { UiTick(); };
                uiTimer.Start();
                Application.Run();
            }
            catch (Exception ex) { Log("ui thread: " + ex.Message); }
            finally
            {
                try { if (uiTimer != null) { uiTimer.Stop(); uiTimer.Dispose(); uiTimer = null; } } catch { }
                try { if (win != null) { win.DisposeWin(); win = null; } } catch { }
                Interlocked.Exchange(ref uiThreadAlive, 0);
            }
        });
        t.IsBackground = true;
        t.SetApartmentState(ApartmentState.STA);
        t.Name = "vx-ui";
        t.Start();
    }

    // ---------------------------------------------------------------- main entry
    public static void Run()
    {
        baseDir = GetEnv("VEXELSHADOW_DATA");
        if (string.IsNullOrEmpty(baseDir)) baseDir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "VexelShadowCore");
        bootDir = Path.Combine(baseDir, "launcher");
        pointerFile = Path.Combine(bootDir, "vault_location.txt");
        dataDir = bootDir;
        try
        {
            if (File.Exists(pointerFile))
            {
                string custom = File.ReadAllText(pointerFile).Trim();
                if (custom.Length > 3 && custom.IndexOfAny(Path.GetInvalidPathChars()) < 0) dataDir = Path.GetFullPath(custom);
            }
        }
        catch { dataDir = bootDir; }
        try { Directory.CreateDirectory(bootDir); } catch { }
        try { Directory.CreateDirectory(dataDir); } catch { dataDir = bootDir; }
        RefreshChunkBounds();
        chunksDir = Path.Combine(dataDir, "chunks");
        indexFile = Path.Combine(dataDir, "index.txt");
        cfgFile = Path.Combine(dataDir, "config.txt");
        authFile = Path.Combine(dataDir, "auth.txt");
        logFile = Path.Combine(bootDir, "launcher.log");
        openFlagFile = Path.Combine(bootDir, "open.flag");
        stopFlagFile = Path.Combine(bootDir, "stop.flag");
        stoppedFlagFile = Path.Combine(bootDir, "stopped.flag");
        try
        {
            AppDomain.CurrentDomain.UnhandledException += delegate(object s, UnhandledExceptionEventArgs ue)
            {
                try { Log("unhandled exception: " + (ue.ExceptionObject != null ? ue.ExceptionObject.ToString() : "unknown")); } catch { }
            };
        }
        catch { }
        clipsDir = Path.Combine(dataDir, "clips");
        clipsFile = Path.Combine(dataDir, "clips.txt");
        eventsFile = Path.Combine(dataDir, "events.txt");
        Directory.CreateDirectory(chunksDir);
        Directory.CreateDirectory(clipsDir);
        rescueStageDir = Path.Combine(bootDir, "rescue");
        try
        {
            Directory.CreateDirectory(rescueStageDir);
            foreach (string oldStage in Directory.GetFiles(rescueStageDir, "*.dat")) { try { File.Delete(oldStage); } catch { } }
        }
        catch { }
        try
        {
            systemRootDrive = Path.GetPathRoot(Environment.SystemDirectory);
            if (string.IsNullOrEmpty(systemRootDrive)) systemRootDrive = "C:\\";
        }
        catch { systemRootDrive = "C:\\"; }

        // Wait up to 15 s for an older engine that is still finishing its shutdown to release the mutex.
        appMutex = new Mutex(false, "Local\\VexelShadowCore_Launcher_v1");
        bool mutexOwned = false;
        try { mutexOwned = appMutex.WaitOne(TimeSpan.FromSeconds(15)); }
        catch (AbandonedMutexException) { mutexOwned = true; }
        if (!mutexOwned)
        {
            try { File.WriteAllText(openFlagFile, "open"); } catch { }
            Log("engine already running -> requested portal open");
            return;
        }

        // A fresh engine start is always a user/startup launch: clear any stale "user quit" marker so the watchdog keeps it alive.
        try { if (File.Exists(stoppedFlagFile)) File.Delete(stoppedFlagFile); } catch { }
        Log("VexelShadowCore launcher engine starting (data=" + dataDir + ")");
        LoadConfig();
        LoadIndex();
        LoadClips();
        LoadEvents();
        foreach (string wf in new List<string>(watchedFolders))
        {
            if (Directory.Exists(wf)) EnsureFolderSource(wf, false);
        }
        SyncFolderWatchers();

        StartUiThread();
        StartClipboardThread();
        for (int wi = 0; wi < 20 && win == null; wi++) Thread.Sleep(100);
        bool hk = false, dev = false;
        try { if (win != null) { hk = win.HotkeyOk; dev = win.DeviceOk; } } catch { }
        if (!hk) AddEvent("hotkey", "Ctrl+Alt+S could not be registered (another app may own it) - run VexelShadow.bat again or open VexelShadowCore from the Start Menu");
        AddEvent("engine", "Launcher engine started silently (hotkey " + (hk ? "ready" : "unavailable") + ", drive events " + (dev ? "ready" : "polling") + ")");
        // Portal listener stays up while the engine runs (127.0.0.1 only, Master Password protected): the page never
        // goes dead after an idle period and reloads always work. The browser tab itself opens only on launch/hotkey.
        EnsurePortalListening();
        if (!HasPassword())
        {
            Thread.Sleep(350);
            OpenPortal();
        }
        nextPruneAt = 0;
        try { PollFolders(); } catch (Exception pex) { Log("startup poll: " + pex.Message); }

        double nextDrivePoll = 0, nextFolderPoll = NowUnix() + (folderPollMs / 1000.0), nextStatusAt = 0, folderEventDue = 0;
        double nextUiCheck = 0, nextHotkeyCheck = 0, nextPortalCheck = 0;
        while (!stopRequested)
        {
            try
            {
                double now = NowUnix();
                // Self-healing health checks: UI thread / hotkey, portal listener and stop marker never stay dead silently.
                if (now >= nextUiCheck)
                {
                    nextUiCheck = now + 1.0;
                    if (Interlocked.CompareExchange(ref uiThreadAlive, 0, 0) == 0)
                    {
                        Log("ui thread not running -> restarting");
                        StartUiThread();
                    }
                    try
                    {
                        if (win != null && !win.HotkeyOk && now >= nextHotkeyCheck)
                        {
                            nextHotkeyCheck = now + 5.0;
                            if (win.TryRegisterHotkey()) { Log("hotkey re-registered"); AddEvent("hotkey", "Ctrl+Alt+S registered"); }
                        }
                    }
                    catch { }
                    if (File.Exists(openFlagFile) && Interlocked.CompareExchange(ref uiThreadAlive, 0, 0) == 0)
                    {
                        try { File.Delete(openFlagFile); } catch { }
                        OpenPortal();
                    }
                    if (File.Exists(stopFlagFile))
                    {
                        try { File.Delete(stopFlagFile); } catch { }
                        stopRequested = true;
                        break;
                    }
                    if (!portalLoopAlive && now >= nextPortalCheck)
                    {
                        nextPortalCheck = now + 2.0;
                        if (EnsurePortalListening()) Log("portal listener re-bound on port " + PORT);
                    }
                }
                if (Interlocked.CompareExchange(ref deviceEvent, 0, 0) != 0) { SyncDrives(); nextDrivePoll = now + 2.0; }
                if (now >= nextDrivePoll) { SyncDrives(); nextDrivePoll = now + 2.0; }
                if (Interlocked.CompareExchange(ref folderEventPending, 0, 1) == 1) folderEventDue = now + 0.3;
                if (folderEventDue > 0 && now >= folderEventDue)
                {
                    folderEventDue = 0;
                    PollFolders();
                    nextFolderPoll = NowUnix() + (folderPollMs / 1000.0);
                }
                else if (now >= nextFolderPoll)
                {
                    PollFolders();
                    nextFolderPoll = NowUnix() + (folderPollMs / 1000.0);
                }
                if (now >= nextPruneAt)
                {
                    nextPruneAt = now + 21600.0;
                    try { RunPrune(false); } catch (Exception pex) { Log("prune: " + pex.Message); }
                }
                VxTask t = DequeueNext();
                if (t != null) { ShadowTaskExecute(t); continue; }
                if (now >= nextStatusAt) { RefreshStatuses(); nextStatusAt = now + 1.0; }
                if (dirty && now - lastSaveAt >= 1.5) SaveIndexNow();
                Thread.Sleep(50);
            }
            catch (Exception ex) { Log("engine loop: " + ex); Thread.Sleep(250); }
        }

        Log("engine stopping");
        // Explicit user/system stop: write the marker the watchdog checks, so it exits instead of restarting the engine.
        try { File.WriteAllText(stoppedFlagFile, "stop"); } catch { }
        DisposeFolderWatchers();
        StopPortal("shutdown");
        SaveIndexNow();
        try { if (uiTimer != null) uiTimer.Stop(); } catch { }
        try { if (win != null) win.DisposeWin(); } catch { }
        try { Application.ExitThread(); } catch { }
        try { if (appMutex != null) appMutex.ReleaseMutex(); } catch { }
        Log("engine stopped");
    }

    static readonly string PORTAL_HTML = @"__PORTAL_HTML__";
}
