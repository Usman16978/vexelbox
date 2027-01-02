# VexelShadowCore - 1-Click Launcher engine payload (lightweight, self-contained, no .exe download)
# Windows 10/11 + built-in Windows PowerShell 5.1 (.NET Framework). Nothing is uploaded; the vault stays local.
# Run directly (downloaded as VexelShadow.ps1, saved as .ps1, or pasted into PowerShell):
# writes the local engine files, installs Windows startup + Start Menu shortcuts, then starts the hidden engine.
$ErrorActionPreference = 'Stop'
$VxPayloadVer = '2027-01-01.12'
$VxSrc = @'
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

    static readonly string PORTAL_HTML = @"<!doctype html>
<html lang=""en"">
<head>
<meta charset=""utf-8"">
<meta name=""viewport"" content=""width=device-width, initial-scale=1"">
<title>VexelShadowCore - Recovery Portal</title>
<link rel=""preconnect"" href=""https://fonts.googleapis.com""><link rel=""preconnect"" href=""https://fonts.gstatic.com"" crossorigin>
<link href=""https://fonts.googleapis.com/css2?family=Anton&family=Space+Grotesk:wght@400;500;600;700&display=swap"" rel=""stylesheet"">
<style>
:root{
  --bg:#FFFFFF; --bg2:#F7F7F5; --card:#FFFFFF; --card2:#FAFAF8; --line:#E2E0DA; --line2:rgba(20,20,19,.14);
  --ink:#141413; --ink2:#33312D; --sub:#6B6862; --faint:#9A958B; --soft:#F7F7F5;
  --accent:#E0402A; --accent-dark:#B8301D; --accent-soft:#FDECE8; --accent-line:#F3BFB3;
  --gold:#F0B429; --gold-ink:#7A5600; --gold-soft:#FFF6DC; --gold-line:#F3D992;
  --teal:#1F7A6B; --teal-dark:#155E52; --teal-soft:#E8F5F1; --teal-line:#A9DAD0;
  --red:#C9352A; --red-soft:#FDECE8; --red-line:#F1C1BA;
  --disp:'Anton',Impact,'Arial Narrow Bold',sans-serif;
  --sans:'Space Grotesk','Segoe UI',system-ui,-apple-system,Roboto,Arial,sans-serif;
  --sh-card:0 8px 24px rgba(0,0,0,.05);
  --sh-pop:0 18px 46px rgba(20,20,19,.14);
}
*{box-sizing:border-box}
html,body{margin:0;padding:0}
body{background:#FFFFFF;background-image:radial-gradient(rgba(20,17,16,.055) 1px,transparent 1px),radial-gradient(900px 360px at 10% -8%,rgba(224,64,42,.07),transparent 60%),radial-gradient(800px 340px at 96% -12%,rgba(240,180,41,.09),transparent 55%);background-size:16px 16px,auto,auto;background-attachment:fixed;color:var(--ink);font-family:var(--sans);font-size:14px;line-height:1.45;-webkit-font-smoothing:antialiased;min-height:100vh}
button,input,select{font-family:inherit;font-size:13px}
button{cursor:pointer}
.hidden{display:none!important}
.mono{font-family:ui-monospace,SFMono-Regular,Consolas,monospace}
.ic{width:16px;height:16px;flex:none;display:inline-block;vertical-align:-3px;fill:none;stroke:currentColor;stroke-width:2;stroke-linecap:round;stroke-linejoin:round}
.ic.xs{width:13px;height:13px;vertical-align:-2px}
.ic.lg{width:20px;height:20px;vertical-align:-4px}
.svg-sprite{position:absolute;width:0;height:0;overflow:hidden}

/* ---------- top bar ---------- */
.topbar{display:flex;align-items:center;gap:12px;padding:11px 22px;background:rgba(255,255,255,.93);backdrop-filter:blur(12px);border-bottom:1px solid var(--line);position:sticky;top:0;z-index:30;flex-wrap:wrap}
.logo{width:40px;height:40px;border-radius:11px;background:#FFFFFF;border:1.5px solid var(--line2);box-shadow:0 4px 12px rgba(20,20,19,.08);display:grid;place-items:center;flex:none}
.logo svg{width:26px;height:26px}
.brand b{font-family:var(--disp);font-weight:400;font-size:19px;letter-spacing:.02em;line-height:1.05;display:block}
.brand b em{font-style:normal;color:var(--accent)}
.brand small{display:block;color:var(--sub);font-size:10.5px;margin-top:2px;letter-spacing:.02em}
.viewtabs{display:inline-flex;gap:3px;background:var(--soft);border:1px solid var(--line);border-radius:12px;padding:3px;margin-left:10px}
.viewtabs button{border:0;background:transparent;border-radius:9px;padding:7px 13px;font-size:12px;font-weight:700;color:var(--sub);white-space:nowrap;display:inline-flex;align-items:center;gap:6px;transition:.15s}
.viewtabs button:hover{color:var(--ink)}
.viewtabs button.on{background:var(--ink);color:#fff;box-shadow:0 4px 12px rgba(20,20,19,.22)}
.top-actions{margin-left:auto;display:flex;align-items:center;gap:8px;flex-wrap:wrap}
.page{max-width:1460px;margin:0 auto;padding:20px 22px 48px;animation:fadeUp .3s cubic-bezier(.2,.8,.2,1)}
@keyframes fadeUp{from{opacity:0;transform:translateY(8px)}to{opacity:1;transform:none}}

/* ---------- buttons / inputs ---------- */
.btn{border:1.5px solid var(--line2);background:#FFFFFF;color:var(--ink);border-radius:10px;padding:7px 12px;font-weight:700;font-size:12.5px;transition:.14s;text-decoration:none;display:inline-flex;align-items:center;justify-content:center;gap:6px;white-space:nowrap;box-shadow:0 1px 2px rgba(20,20,19,.05)}
.btn:hover{border-color:var(--ink);transform:translateY(-1px);box-shadow:0 6px 16px rgba(20,20,19,.10)}
.btn:active{transform:none;box-shadow:none}
.btn.primary{background:var(--ink);color:#FFFFFF;border-color:var(--ink)}
.btn.primary:hover{background:#262522}
.btn.accent{background:var(--accent);color:#FFFFFF;border-color:var(--accent);box-shadow:0 6px 16px rgba(224,64,42,.26)}
.btn.accent:hover{background:#CC3823;border-color:#CC3823}
.btn.green{background:var(--teal);color:#FFFFFF;border-color:var(--teal);box-shadow:0 6px 16px rgba(31,122,107,.24)}
.btn.green:hover{background:var(--teal-dark);border-color:var(--teal-dark)}
.btn.danger{background:var(--accent-soft);color:var(--accent-dark);border-color:var(--accent-line);box-shadow:none}
.btn.danger:hover{background:#FBE0DA;border-color:var(--accent)}
.btn.ghost{background:#FFFFFF}
.btn.sm{padding:5px 9px;font-size:12px;border-radius:8px}
.btn.lg{padding:11px 18px;font-size:14px;border-radius:11px}
.btn:disabled{opacity:.45;cursor:not-allowed;transform:none;box-shadow:none}
input[type=text],input[type=password],input[type=search]{border:1.5px solid var(--line);background:#FFFFFF;color:var(--ink);border-radius:10px;padding:9px 12px;outline:none;width:100%;font-family:var(--sans);font-weight:500;transition:.15s}
input::placeholder{color:var(--faint)}
input:focus{border-color:var(--accent);box-shadow:0 0 0 4px rgba(224,64,42,.12)}
.searchbox{position:relative;flex:1;min-width:170px;max-width:320px}
.searchbox .ic{position:absolute;left:11px;top:50%;transform:translateY(-50%);color:var(--faint);pointer-events:none}
.searchbox input{padding-left:34px}
.chk{width:16px;height:16px;accent-color:var(--accent);cursor:pointer;margin:0;flex:none;vertical-align:middle}
label.chklbl{display:inline-flex;align-items:center;gap:6px;font-size:12px;font-weight:700;color:var(--ink2);cursor:pointer;white-space:nowrap}

/* ---------- chips ---------- */
.chip{display:inline-flex;align-items:center;gap:5px;border:1px solid var(--line);background:var(--soft);color:var(--ink2);border-radius:999px;padding:2px 9px;font-size:11px;font-weight:700;white-space:nowrap;line-height:1.4}
.chip .ic{width:12px;height:12px;vertical-align:-2px}
.chip.green{background:var(--teal-soft);border-color:var(--teal-line);color:var(--teal-dark)}
.chip.amber{background:var(--gold-soft);border-color:var(--gold-line);color:var(--gold-ink)}
.chip.blue{background:#F1F1EE;border-color:var(--line);color:var(--ink)}
.chip.violet{background:var(--accent-soft);border-color:var(--accent-line);color:var(--accent-dark)}
.chip.red{background:var(--accent-soft);border-color:var(--accent-line);color:var(--accent-dark)}
.chip.gray{background:var(--soft);border-color:var(--line);color:var(--sub)}
.dot{width:7px;height:7px;border-radius:50%;background:currentColor;display:inline-block;flex:none}
.dot.live{box-shadow:0 0 0 3px rgba(31,122,107,.2)}

/* ---------- shadow view ---------- */
.stats{display:grid;grid-template-columns:repeat(6,minmax(0,1fr));gap:12px;margin-bottom:14px}
.stat{background:var(--card);border:1px solid var(--line);border-radius:16px;padding:13px 14px;min-width:0;display:flex;gap:11px;align-items:flex-start;box-shadow:var(--sh-card);transition:.18s}
.stat:hover{transform:translateY(-2px);box-shadow:0 12px 28px rgba(20,20,19,.09);border-color:rgba(20,20,19,.22)}
.tile{width:38px;height:38px;border-radius:11px;display:grid;place-items:center;flex:none;background:var(--soft);color:var(--ink);border:1px solid var(--line)}
.tile .ic{width:19px;height:19px;vertical-align:0}
.tile.red{background:var(--accent-soft);color:var(--accent);border-color:var(--accent-line)}
.tile.gold{background:var(--gold-soft);color:var(--gold-ink);border-color:var(--gold-line)}
.tile.teal{background:var(--teal-soft);color:var(--teal);border-color:var(--teal-line)}
.tile.paper{background:#F1F1EE;color:var(--ink);border-color:var(--line)}
.tile.sm{width:30px;height:30px;border-radius:9px}
.tile.sm .ic{width:15px;height:15px}
.stat .txt{min-width:0}
.stat .k{font-size:10px;font-weight:700;letter-spacing:.09em;text-transform:uppercase;color:var(--sub)}
.stat .v{font-family:var(--disp);font-weight:400;font-size:21px;letter-spacing:.02em;margin-top:3px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis;line-height:1.1}
.stat .s{font-size:10.5px;color:var(--sub);margin-top:3px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.savedbar{background:linear-gradient(120deg,#FFFFFF 0%,#FFF9E9 55%,#EFF9F6 100%);border:1px solid var(--line);border-radius:16px;padding:12px 15px;margin-bottom:16px;display:flex;align-items:center;gap:13px;flex-wrap:wrap;box-shadow:var(--sh-card)}
.savedbar .big{font-size:15px;font-weight:700;letter-spacing:-.1px}
.savedbar .sub{color:var(--sub);font-size:11.5px;margin-top:2px}
.progress{flex:1;min-width:180px;height:9px;background:#EFEEEA;border-radius:999px;overflow:hidden}
.progress i{display:block;height:100%;background:repeating-linear-gradient(135deg,var(--teal) 0 8px,#2C9482 8px 16px);min-width:4px;border-radius:999px}
.layout{display:grid;grid-template-columns:330px minmax(0,1fr);gap:16px;align-items:start}
.side{display:flex;flex-direction:column;gap:14px;position:sticky;top:80px;max-height:calc(100vh - 98px);overflow:auto;padding:2px 4px 2px 2px}
.panel{background:var(--card);border:1px solid var(--line);border-radius:16px;padding:15px;box-shadow:var(--sh-card)}
.panel h3{margin:0 0 11px;font-size:10.5px;letter-spacing:.12em;text-transform:uppercase;color:var(--sub);display:flex;align-items:center;gap:6px;font-weight:700}
.panel h3 .ic{width:14px;height:14px;color:var(--accent)}
.panel h3 .hbtn{margin-left:auto;border:1px solid var(--line);background:var(--soft);border-radius:999px;padding:2px 8px;font-size:9.5px;font-weight:700;color:var(--ink);letter-spacing:.02em;text-transform:none}
.panel h3 .hbtn:hover{background:var(--ink);color:#fff;border-color:var(--ink)}
.src{display:flex;gap:10px;background:var(--card2);border:1px solid var(--line);border-radius:13px;padding:10px 11px;margin-bottom:8px;cursor:pointer;transition:.15s;align-items:flex-start}
.src:hover{border-color:rgba(20,20,19,.3);background:#FFFFFF;box-shadow:var(--sh-card);transform:translateY(-1px)}
.src.on{border-color:var(--ink);background:#FFFFFF;box-shadow:0 0 0 3px rgba(224,64,42,.12)}
.src .sbody{min-width:0;flex:1}
.src .name{font-weight:700;font-size:13px;display:flex;align-items:center;gap:6px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.src .path{font-size:10.5px;color:var(--sub);word-break:break-all;margin-top:2px}
.src .meta{display:flex;gap:4px;flex-wrap:wrap;margin-top:7px}
.src .meta .chip{font-size:10px;padding:1px 7px}
.src .src-acts{display:flex;gap:5px;flex-wrap:wrap;margin-top:7px}
.src .src-acts .pill-btn{font-size:10px;padding:2px 8px}
.src-head-right{display:flex;align-items:center;gap:8px;flex-wrap:wrap;justify-content:flex-end}
.folder-add{display:flex;gap:6px;margin-bottom:9px}
.folder-add input{padding:7px 10px;font-size:12px}
.folder-item{display:flex;align-items:center;gap:8px;background:var(--card2);border:1px solid var(--line);border-radius:11px;padding:7px 9px;margin-bottom:6px;font-size:11.5px}
.folder-item .ic{color:var(--gold-ink)}
.folder-item span{flex:1;word-break:break-all}
.xbtn{border:1px solid transparent;background:transparent;color:var(--faint);padding:3px;border-radius:7px;display:inline-grid;place-items:center}
.xbtn:hover{border-color:var(--accent-line);background:var(--accent-soft);color:var(--accent-dark)}
.events{font-size:11.5px;color:var(--ink2);max-height:184px;overflow:auto;display:flex;flex-direction:column;gap:1px}
.ev{display:flex;gap:8px;padding:6px 2px;border-bottom:1px dashed var(--line);align-items:flex-start}
.ev:last-child{border-bottom:0}
.ev .dot{margin-top:5px}
.ev b{font-weight:700;font-size:11px;text-transform:capitalize}
.ev small{display:block;color:var(--sub);font-size:10px;margin-top:1px;word-break:break-word}
.engine-panel{display:flex;flex-direction:column;gap:8px}
.engine-row{display:flex;align-items:center;gap:8px;font-size:11.5px;font-weight:600;color:var(--ink2)}
.engine-row .pulse{width:9px;height:9px;border-radius:50%;background:var(--teal);box-shadow:0 0 0 3px rgba(31,122,107,.22);flex:none}
.engine-row .ic{color:var(--sub)}
.engine-actions{display:flex;gap:6px;flex-wrap:wrap}
.main{min-width:0}
.panel-head{display:flex;gap:10px;align-items:center;justify-content:space-between;flex-wrap:wrap;margin-bottom:12px}
.panel-head h2{margin:0;font-family:var(--disp);font-weight:400;font-size:23px;letter-spacing:.02em;display:flex;align-items:center;gap:9px;line-height:1.15}
.panel-head .sub{font-size:11.5px;color:var(--sub);margin-top:3px}
.restore-bar{display:flex;gap:8px;flex-wrap:wrap;align-items:center;background:var(--card2);border:1px solid var(--line);border-radius:13px;padding:9px;margin-bottom:10px}
.restore-bar input{flex:1;min-width:200px}
.toolbar{display:flex;gap:8px;flex-wrap:wrap;align-items:center;margin-bottom:10px}
.tabs{display:flex;gap:3px;background:var(--soft);border:1px solid var(--line);border-radius:11px;padding:3px;flex-wrap:wrap}
.tabs button{border:1.5px solid transparent;background:transparent;border-radius:8px;padding:5px 10px;font-size:12px;font-weight:700;color:var(--sub);white-space:nowrap;display:inline-flex;align-items:center;gap:5px;transition:.14s}
.tabs button:hover{color:var(--ink)}
.tabs button.on{background:var(--ink);color:#fff;border-color:var(--ink);box-shadow:0 3px 8px rgba(20,20,19,.2)}
.tabs button.on[data-mode=""deleted""]{background:var(--accent);border-color:var(--accent);color:#fff}
.bulkbar{display:flex;gap:8px;flex-wrap:wrap;align-items:center;margin-bottom:10px;padding:7px 10px;border:1px dashed var(--line);border-radius:11px;background:var(--card2);min-height:40px}
.bulkbar .sep{flex:1}
.bulkbar .cnt{font-size:11.5px;font-weight:700;color:var(--sub)}
.bulkbar .cnt b{color:var(--accent-dark)}
.tree-wrap{background:#FFFFFF;border:1px solid var(--line);border-radius:14px;overflow:auto;max-height:calc(100vh - 340px);min-height:300px}
table.tree{width:100%;border-collapse:collapse}
table.tree th{position:sticky;top:0;background:var(--soft);border-bottom:1px solid var(--line);text-align:left;font-size:10px;letter-spacing:.09em;text-transform:uppercase;color:var(--sub);padding:9px 10px;z-index:2;font-weight:700;white-space:nowrap}
table.tree td{padding:7px 10px;border-bottom:1px solid #F1F1EE;vertical-align:middle;font-size:12.5px}
table.tree tr:last-child td{border-bottom:0}
table.tree tbody tr:hover td{background:#FAFAF8}
table.tree tr.picked td{background:#FFF7E0}
.chkcell{width:34px;padding-right:0!important}
.name-cell{display:flex;align-items:center;gap:7px;min-width:0}
.name-cell .nm{overflow:hidden;text-overflow:ellipsis;white-space:nowrap;font-weight:600}
.name-cell .pth{font-size:10.5px;color:var(--faint);overflow:hidden;text-overflow:ellipsis;white-space:nowrap;max-width:250px}
.twisty{width:20px;height:20px;border:0;background:transparent;color:var(--ink);padding:0;display:inline-grid;place-items:center;flex:none;border-radius:6px}
.twisty:hover{background:var(--gold-soft)}
.twisty .ic{width:14px;height:14px;vertical-align:0}
.folder-row .nm{font-weight:700}
.ico{width:24px;height:24px;border-radius:7px;display:inline-grid;place-items:center;font-size:8.5px;font-weight:800;background:var(--soft);color:var(--ink2);flex:none;letter-spacing:.02em;border:1px solid var(--line);font-family:ui-monospace,SFMono-Regular,Consolas,monospace}
.ico .ic{width:14px;height:14px;vertical-align:0}
.ico.folder{background:var(--gold-soft);color:#8A5A00;border-color:var(--gold-line)}
.ico.doc{background:var(--teal-soft);color:var(--teal-dark);border-color:var(--teal-line)}
.ico.img{background:var(--accent-soft);color:var(--accent-dark);border-color:var(--accent-line)}
.ico.media{background:var(--gold-soft);color:var(--gold-ink);border-color:var(--gold-line)}
.ico.code{background:#F1F1EE;color:var(--ink);border-color:var(--line)}
.ico.full{background:var(--teal-soft);color:var(--teal-dark);border-color:var(--teal-line)}
.ico.idx{background:#F4F7F6;color:var(--teal-dark);border-color:var(--teal-line)}
.ico.pend{background:var(--gold-soft);color:var(--gold-ink);border-color:var(--gold-line)}
.ico.del{background:var(--accent-soft);color:var(--accent-dark);border-color:var(--accent-line)}
.muted{color:var(--sub)}
.size{white-space:nowrap;font-variant-numeric:tabular-nums;color:var(--ink2);font-weight:600}
.row-actions{display:flex;gap:4px;justify-content:flex-end;flex-wrap:wrap}
.empty{padding:34px 24px;text-align:center;color:var(--sub);font-size:12.5px;display:flex;flex-direction:column;align-items:center;gap:8px;font-weight:500}
.empty .ic{width:30px;height:30px;color:var(--accent);stroke-width:1.8}
.note{font-size:11.5px;color:var(--sub);line-height:1.55}
.pill-btn{border:1px solid var(--line);background:#FFFFFF;border-radius:8px;padding:3px 8px;font-size:11px;font-weight:700;color:var(--ink);text-decoration:none;display:inline-flex;align-items:center;gap:4px;transition:.14s;box-shadow:0 1px 2px rgba(20,20,19,.04)}
.pill-btn:hover{border-color:var(--ink);background:#FFFFFF;transform:translateY(-1px);box-shadow:0 4px 10px rgba(20,20,19,.08)}
.pill-btn .ic{width:12px;height:12px;vertical-align:-2px}
.pill-btn.green{background:var(--teal-soft);border-color:var(--teal-line);color:var(--teal-dark)}
.pill-btn.green:hover{background:var(--teal);color:#fff;border-color:var(--teal)}
.pill-btn.blue{background:#F1F1EE;border-color:var(--line);color:var(--ink)}
.pill-btn.blue:hover{background:var(--ink);color:#fff;border-color:var(--ink)}
.pill-btn.violet{background:var(--accent);border-color:var(--accent);color:#fff}
.pill-btn.red{background:var(--accent-soft);border-color:var(--accent-line);color:var(--accent-dark)}
.pill-btn.red:hover{background:var(--accent);color:#fff;border-color:var(--accent)}

/* ---------- clipboard history view ---------- */
.clips-hero{display:flex;align-items:center;justify-content:space-between;gap:14px;flex-wrap:wrap;background:linear-gradient(115deg,#FFFFFF 0%,#FEF4F1 55%,#FFFBEB 100%);border:1px solid var(--line);border-radius:18px;padding:15px 17px;margin-bottom:16px;box-shadow:var(--sh-card)}
.clips-hero .hh{display:flex;align-items:center;gap:12px;min-width:0}
.clips-hero h2{margin:0;font-family:var(--disp);font-weight:400;font-size:23px;letter-spacing:.02em}
.clips-hero .sub{font-size:11.5px;color:var(--sub);margin-top:3px;max-width:76ch}
.clip-stats{display:flex;gap:7px;flex-wrap:wrap}
.clips-layout{display:grid;grid-template-columns:256px minmax(0,1fr);gap:16px;align-items:start}
.day-btn{display:flex;align-items:center;gap:9px;width:100%;text-align:left;border:1px solid var(--line);background:#FFFFFF;border-radius:11px;padding:8px 10px;margin-bottom:6px;font-size:12.5px;font-weight:700;color:var(--ink);transition:.14s}
.day-btn:hover{border-color:rgba(20,20,19,.35);box-shadow:var(--sh-card);transform:translateY(-1px)}
.day-btn.on{border-color:var(--ink);background:var(--ink);color:#FFFFFF;box-shadow:0 6px 16px rgba(20,20,19,.2)}
.day-btn .dlabel{flex:1;min-width:0;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
.day-btn small{font-weight:700;color:var(--sub);background:var(--soft);border:1px solid var(--line);border-radius:999px;padding:1px 7px;font-size:10.5px}
.day-btn.on small{background:var(--gold);border-color:var(--gold);color:var(--ink)}
.clip-day{display:flex;align-items:center;gap:8px;margin:16px 0 9px;padding-bottom:7px;border-bottom:1px solid var(--line)}
.clip-day:first-child{margin-top:0}
.clip-day b{font-family:var(--disp);font-weight:400;font-size:15px;letter-spacing:.03em;display:inline-flex;align-items:center;gap:6px}
.clip-day b .ic{color:var(--accent)}
.clip-day .muted{font-size:11px}
.clip-card{display:flex;gap:12px;background:#FFFFFF;border:1px solid var(--line);border-radius:14px;padding:12px;margin-bottom:9px;align-items:flex-start;box-shadow:var(--sh-card);transition:.15s;position:relative;overflow:hidden}
.clip-card::before{content:"""";position:absolute;left:0;top:0;bottom:0;width:4px;background:var(--teal)}
.clip-card.k-image::before{background:var(--accent)}
.clip-card.k-files::before{background:var(--gold)}
.clip-card:hover{border-color:rgba(20,20,19,.28);box-shadow:0 12px 26px rgba(20,20,19,.09);transform:translateY(-1px)}
.clip-card.picked{border-color:var(--accent);background:#FFFBF7;box-shadow:0 0 0 3px rgba(224,64,42,.12)}
.clip-check{position:absolute;left:12px;top:12px;z-index:2}
.clip-thumb{width:106px;height:80px;flex:none;border-radius:10px;border:1px solid var(--line);background:linear-gradient(135deg,#FFF9EA,#FDECE8);display:flex;flex-direction:column;align-items:center;justify-content:center;gap:4px;overflow:hidden;font-weight:700;font-size:9.5px;color:var(--ink2);letter-spacing:.08em;text-transform:uppercase;margin-left:18px}
.clip-thumb .ic{width:22px;height:22px;color:var(--accent)}
.clip-card.k-files .clip-thumb .ic{color:var(--gold-ink)}
.clip-thumb.has-img{padding:0;background:#fff}
.clip-thumb img{width:100%;height:100%;object-fit:cover;display:block}
.clip-body{flex:1;min-width:0}
.clip-name{display:flex;align-items:center;gap:6px;flex-wrap:wrap;font-weight:700;font-size:13.5px}
.clip-name .nm-text{overflow:hidden;text-overflow:ellipsis;white-space:nowrap;max-width:100%}
.clip-meta{font-size:11px;color:var(--sub);margin-top:3px;display:flex;align-items:center;gap:5px;flex-wrap:wrap}
.clip-meta .ic{width:12px;height:12px;vertical-align:-2px}
.clip-preview{margin-top:7px;padding:8px 10px;border:1px solid var(--line);border-radius:9px;background:var(--card2);font-size:11px;line-height:1.55;color:var(--ink2);white-space:pre-wrap;word-break:break-word;max-height:84px;overflow:hidden}
.clip-actions{display:flex;gap:5px;flex-wrap:wrap;margin-top:9px}

/* ---------- login ---------- */
.login-wrap{min-height:100vh;display:grid;place-items:center;padding:24px;background:#FFFFFF;background-image:radial-gradient(rgba(20,17,16,.06) 1px,transparent 1px),radial-gradient(760px 420px at 12% 0%,rgba(224,64,42,.10),transparent 60%),radial-gradient(720px 420px at 92% 100%,rgba(240,180,41,.14),transparent 58%);background-size:16px 16px,auto,auto}
.login-card{width:100%;max-width:432px;background:#FFFFFF;border:1.5px solid var(--line);border-radius:24px;padding:30px;box-shadow:var(--sh-pop);animation:fadeUp .32s cubic-bezier(.2,.8,.2,1);position:relative;overflow:hidden}
.login-card::before{content:"""";position:absolute;left:0;right:0;top:0;height:5px;background:linear-gradient(90deg,var(--accent) 0 55%,var(--gold) 55% 80%,var(--teal) 80% 100%)}
.login-card .big-logo{width:56px;height:56px;border-radius:15px;background:#FFFFFF;border:1.5px solid var(--line2);box-shadow:0 10px 24px rgba(20,20,19,.10);display:grid;place-items:center;margin-bottom:16px}
.login-card .big-logo svg{width:34px;height:34px}
.login-card h1{margin:0 0 5px;font-family:var(--disp);font-weight:400;font-size:30px;letter-spacing:.02em;line-height:1.05}
.login-card p{margin:0 0 18px;color:var(--sub);font-size:12.5px;line-height:1.55}
.field{margin-bottom:12px}
.field label{display:block;font-size:10.5px;font-weight:700;color:var(--ink2);margin-bottom:6px;letter-spacing:.08em;text-transform:uppercase}
.field .fwrap{position:relative}
.field .fwrap .ic{position:absolute;left:12px;top:50%;transform:translateY(-50%);color:var(--sub)}
.field .fwrap input{padding-left:36px;padding-top:11px;padding-bottom:11px}
.err{color:var(--accent-dark);font-size:12px;min-height:17px;margin:4px 0 8px;font-weight:700}
.login-note{margin-top:14px;padding:10px 12px;border-radius:11px;background:var(--gold-soft);border:1px solid var(--gold-line);font-size:11px;color:var(--ink2);display:flex;gap:8px;align-items:flex-start;line-height:1.55}
.login-note .ic{color:var(--accent);margin-top:1px}

/* ---------- modal / toast / activity ---------- */
.modal-back{position:fixed;inset:0;background:rgba(20,20,19,.45);backdrop-filter:blur(3px);z-index:60;display:grid;place-items:center;padding:18px}
.modal{width:100%;max-width:700px;max-height:86vh;overflow:auto;background:#FFFFFF;border:1.5px solid var(--line);border-radius:18px;padding:18px 20px;box-shadow:var(--sh-pop);animation:fadeUp .22s ease}
.modal-head{display:flex;align-items:center;justify-content:space-between;gap:10px;margin-bottom:12px}
.modal-head h3{margin:0;font-family:var(--disp);font-weight:400;font-size:21px;letter-spacing:.02em;display:flex;align-items:center;gap:8px}
.modal-bulk{display:flex;gap:8px;flex-wrap:wrap;align-items:center;margin-bottom:10px;padding:8px 10px;border:1px dashed var(--line);border-radius:11px;background:var(--card2)}
.ver-row{display:flex;align-items:center;gap:8px;padding:9px 4px;border-bottom:1px solid var(--line);flex-wrap:wrap;font-size:12.5px;font-weight:500}
.ver-row:last-child{border-bottom:0}
.act-row{display:flex;gap:9px;align-items:flex-start;padding:8px 6px;border-bottom:1px solid var(--line);font-size:12px;cursor:pointer;border-radius:8px}
.act-row:last-child{border-bottom:0}
.act-row:hover{background:var(--card2)}
.act-row.picked{background:#FFF7E0}
.act-row .abody{min-width:0;flex:1}
.act-row b{font-weight:700;font-size:12px;text-transform:capitalize}
.act-row small{display:block;color:var(--sub);font-size:10.5px;margin-top:1px;word-break:break-word}
.act-row time{display:block;color:var(--faint);font-size:10px;margin-top:2px}
#toast{position:fixed;left:50%;bottom:26px;transform:translateX(-50%) translateY(14px);opacity:0;pointer-events:none;background:var(--ink);color:#FFFFFF;border-radius:12px;padding:10px 16px;font-size:12.5px;font-weight:700;box-shadow:var(--sh-pop);z-index:80;transition:.2s;display:flex;align-items:center;gap:8px;max-width:calc(100vw - 32px)}
#toast.show{opacity:1;transform:translateX(-50%) translateY(0)}
#toast.err{background:var(--accent)}
#toast .ic{color:var(--gold)}

/* ---------- settings / presets / diff / clip upgrades ---------- */
.set-block{display:flex;flex-direction:column;gap:4px}
.set-lbl{font-size:10px;font-weight:700;letter-spacing:.08em;text-transform:uppercase;color:var(--sub)}
.set-path{font-size:11px;background:var(--card2);border:1px solid var(--line);border-radius:9px;padding:6px 8px;word-break:break-all;color:var(--ink2)}
.set-sel{border:1.5px solid var(--line);background:#FFFFFF;color:var(--ink);border-radius:10px;padding:8px 10px;outline:none;width:100%;font-family:var(--sans);font-weight:600;font-size:12.5px;cursor:pointer}
.set-sel:focus{border-color:var(--accent);box-shadow:0 0 0 4px rgba(224,64,42,.12)}
.presets{display:block;margin-bottom:10px}
.preset-list{display:flex;flex-direction:column;gap:6px}
.preset-card{border:1px solid var(--line);border-radius:11px;padding:7px 8px;background:var(--card2)}
.preset-card.on{border-color:var(--teal-line);background:var(--teal-soft)}
.preset-card .pt{display:flex;align-items:center;gap:6px;flex-wrap:wrap}
.preset-card .pt b{font-size:11.5px;font-weight:700;color:var(--ink)}
.preset-card .pt .acts{margin-left:auto;display:flex;gap:4px;flex-wrap:wrap}
.preset-card .pbtn{border:1px solid var(--line);background:#FFFFFF;border-radius:7px;padding:2px 7px;font-size:10px;font-weight:700;color:var(--ink);display:inline-flex;align-items:center;gap:3px}
.preset-card .pbtn:hover{border-color:var(--ink)}
.preset-card .pbtn.on{background:var(--teal);border-color:var(--teal);color:#fff}
.preset-card .pbtn.stop{background:var(--accent-soft);border-color:var(--accent-line);color:var(--accent-dark)}
.preset-card .pbtn .ic{width:11px;height:11px;vertical-align:0}
.preset-paths{margin-top:5px;display:flex;flex-direction:column;gap:4px}
.preset-path{display:flex;gap:5px;align-items:flex-start;flex-wrap:wrap;background:#FFFFFF;border:1px solid var(--line);border-radius:8px;padding:4px 6px}
.preset-path .pp{flex:1;min-width:120px;font-size:10px;line-height:1.4;color:var(--ink2);word-break:break-all;font-family:ui-monospace,Consolas,monospace}
.preset-path .pm{font-size:9.5px;font-weight:700;color:var(--sub);white-space:nowrap}
.preset-path .pm.ok{color:var(--teal-dark)}
.preset-path .pm.bad{color:var(--accent-dark)}
.preset-edit{margin-top:5px;display:flex;gap:5px;align-items:center}
.preset-edit input{flex:1;min-width:0;padding:4px 7px;font-size:10.5px}
.preset-edit .pbtn{flex:none}
/* snapshots hub */
.viewtabs .vcount{font-size:9.5px;font-weight:700;background:#FFFFFF;border:1px solid var(--line);border-radius:999px;padding:0 6px;margin-left:1px;color:var(--ink2)}
.viewtabs button.on .vcount{background:rgba(255,255,255,.18);border-color:transparent;color:#fff}
.snaps-hero{display:flex;align-items:center;justify-content:space-between;gap:12px;flex-wrap:wrap;margin-bottom:14px}
.snaps-hero h2{margin:0;font-family:var(--disp);font-weight:400;font-size:23px;letter-spacing:.02em;display:flex;align-items:center;gap:9px}
.snaps-hero .sub{font-size:11.5px;color:var(--sub);margin-top:3px}
.snaps-hero .hstats{display:flex;gap:6px;flex-wrap:wrap}
.snaps-layout{display:grid;grid-template-columns:minmax(290px,390px) minmax(0,1fr);gap:16px;align-items:start}
.snap-tools{display:flex;gap:7px;flex-wrap:wrap;align-items:center;margin-bottom:9px}
.snap-tools .searchbox{flex:1;min-width:140px;max-width:none}
.snap-tools select{border:1.5px solid var(--line);background:#FFFFFF;color:var(--ink);border-radius:10px;padding:7px 9px;font:600 11.5px var(--sans);outline:none;max-width:190px}
.snap-bulk{display:flex;gap:7px;flex-wrap:wrap;align-items:center;margin-bottom:9px;padding:6px 9px;border:1px dashed var(--line);border-radius:10px;background:var(--card2)}
.snap-bulk .cnt{font-size:11px;font-weight:700;color:var(--sub);flex:1;min-width:80px}
.snap-bulk .cnt b{color:var(--accent-dark)}
.snap-list{display:flex;flex-direction:column;gap:7px;max-height:calc(100vh - 330px);overflow:auto;padding-right:2px}
.snap-card{display:flex;gap:9px;align-items:flex-start;background:var(--card2);border:1px solid var(--line);border-radius:12px;padding:9px 10px;cursor:pointer;transition:.14s}
.snap-card:hover{border-color:rgba(20,20,19,.3);background:#FFFFFF;box-shadow:var(--sh-card)}
.snap-card.on{border-color:var(--ink);background:#FFFFFF;box-shadow:0 0 0 3px rgba(224,64,42,.12)}
.snap-card .chk{margin-top:3px;flex:none}
.snap-card .sb{flex:1;min-width:0}
.snap-card .nm{font-weight:700;font-size:12.5px;display:flex;align-items:center;gap:5px;min-width:0}
.snap-card .nm .txt{overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
.snap-card .sub{font-size:10.5px;color:var(--sub);margin-top:2px;display:flex;gap:5px;flex-wrap:wrap;align-items:center}
.snap-card .root{font-size:10px;color:var(--faint);margin-top:2px;word-break:break-all;font-family:ui-monospace,Consolas,monospace}
.snap-card .acts{display:flex;gap:4px;margin-top:6px;flex-wrap:wrap;align-items:center}
.snap-card .meta-chips{display:flex;gap:4px;flex-wrap:wrap;margin-top:5px}
.snap-card .meta-chips .chip{font-size:9.5px;padding:1px 6px}
.snap-pane-head{display:flex;justify-content:space-between;align-items:flex-start;gap:8px;margin-bottom:10px}
.snap-pane-head h3{margin:0;font-size:14px;font-weight:700}
.snap-pane-head .sub{font-size:11px;color:var(--sub);margin-top:3px}
.snap-hist-head{margin-bottom:10px}
.snap-hist-head .nm,.snap-hist-title .nm{display:flex;align-items:center;gap:7px;font-size:14px;font-weight:700;min-width:0}
.snap-hist-head .nm .txt,.snap-hist-title .nm .txt{overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
.snap-hist-head .sub{font-size:10.5px;color:var(--sub);margin-top:4px;word-break:break-all}
.snap-hist-title{margin-top:8px;padding:9px 10px;border:1px solid var(--line);border-radius:12px;background:var(--card2)}
.snap-hist-title .sub{font-size:10.5px;color:var(--sub);margin-top:4px;word-break:break-all}
.snap-hist-title .meta-chips{display:flex;gap:4px;flex-wrap:wrap;margin-top:6px}
.snap-hist-title .meta-chips .chip{font-size:9.5px;padding:1px 6px}
.snap-hist-title .acts{display:flex;gap:5px;flex-wrap:wrap;margin-top:7px}
.snap-src-card .tile.sm{flex:none;margin-top:1px}
.snap-cmp{min-height:340px}
.snap-cmp-head{display:flex;gap:9px;align-items:flex-start;justify-content:space-between;flex-wrap:wrap;margin-bottom:10px}
.snap-cmp-head h3{margin:0;font-size:15px;font-weight:700;display:flex;align-items:center;gap:7px;word-break:break-all}
.snap-cmp-head .sub{font-size:10.5px;color:var(--sub);margin-top:3px;word-break:break-all}
.snap-cmp-actions{display:flex;gap:6px;flex-wrap:wrap;align-items:center;margin-bottom:10px;padding:8px 9px;border:1px solid var(--line);border-radius:11px;background:var(--card2)}
.snap-cmp-actions input{flex:1;min-width:170px;padding:6px 9px;font-size:11.5px}
.snap-meta{display:grid;grid-template-columns:1fr 1fr;gap:10px;margin-bottom:10px}
.snap-meta .m{border:1px solid var(--line);border-radius:11px;padding:8px 10px;background:#FFFFFF;min-width:0}
.snap-meta .m .k{font-size:9.5px;letter-spacing:.09em;text-transform:uppercase;color:var(--sub);font-weight:700}
.snap-meta .m .v{font-size:12.5px;font-weight:700;margin-top:3px;word-break:break-word}
.snap-meta .m .s{font-size:10.5px;color:var(--sub);margin-top:2px;word-break:break-word}
.snap-panes{display:grid;grid-template-columns:1fr 1fr;gap:10px;margin-bottom:10px}
.snap-pane{border:1px solid var(--line);border-radius:12px;background:#FFFFFF;overflow:hidden;min-width:0}
.snap-pane .ph{padding:7px 10px;background:var(--soft);border-bottom:1px solid var(--line);font-size:10px;letter-spacing:.07em;text-transform:uppercase;color:var(--sub);font-weight:700;display:flex;justify-content:space-between;gap:6px;align-items:center}
.snap-pane .pb{padding:10px;min-height:120px;display:flex;align-items:center;justify-content:center;background:var(--card2)}
.snap-pane .pb img{max-width:100%;max-height:340px;border-radius:8px;border:1px solid var(--line);background:#FFFFFF}
.snap-pane .pb .missing{padding:18px 10px;text-align:center;font-size:11.5px;color:var(--sub);font-weight:600}
.snap-pane .pb .filechip{padding:16px 10px;text-align:center;font-size:12px;color:var(--ink2);display:flex;flex-direction:column;align-items:center;gap:7px}
.snap-status{display:inline-flex;align-items:center;gap:5px;border-radius:999px;padding:2px 9px;font-size:10.5px;font-weight:700;border:1px solid var(--line);background:var(--soft);color:var(--ink2);white-space:nowrap}
.snap-status.same{background:var(--teal-soft);border-color:var(--teal-line);color:var(--teal-dark)}
.snap-status.chg{background:var(--gold-soft);border-color:var(--gold-line);color:var(--gold-ink)}
.snap-status.miss{background:var(--accent-soft);border-color:var(--accent-line);color:var(--accent-dark)}
.preset-btn{border:1px solid var(--line);background:#FFFFFF;border-radius:999px;padding:3px 9px;font-size:10.5px;font-weight:700;color:var(--sub);display:inline-flex;align-items:center;gap:4px;transition:.14s}
.preset-btn .ic{width:12px;height:12px;vertical-align:-2px}
.preset-btn:hover{border-color:var(--ink);color:var(--ink)}
.preset-btn.on{background:var(--teal-soft);border-color:var(--teal-line);color:var(--teal-dark)}
.preset-btn.on .ic{color:var(--teal)}
.preset-lbl{width:100%;font-size:10px;font-weight:700;letter-spacing:.08em;text-transform:uppercase;color:var(--sub);margin-bottom:1px}
.restore-drive{border:1.5px solid var(--line);background:#FFFFFF;color:var(--ink);border-radius:10px;padding:9px 10px;font-weight:600;font-size:12.5px;cursor:pointer;max-width:230px;outline:none}
.restore-drive:focus{border-color:var(--accent);box-shadow:0 0 0 4px rgba(224,64,42,.12)}
.login-notice{margin:0 0 12px;padding:9px 11px;border-radius:10px;background:var(--gold-soft);border:1px solid var(--gold-line);font-size:11.5px;font-weight:600;color:var(--ink2);line-height:1.5}
.pill-btn.gold{background:var(--gold-soft);border-color:var(--gold-line);color:var(--gold-ink)}
.pill-btn.gold:hover{background:var(--gold);border-color:var(--gold);color:var(--ink)}
.diff-tools{display:flex;gap:7px;flex-wrap:wrap;align-items:center;margin:6px 0 8px}
.diff-tools select{border:1.5px solid var(--line);background:#FFFFFF;border-radius:9px;padding:5px 8px;font-size:11.5px;font-weight:600;font-family:var(--sans);color:var(--ink);outline:none;max-width:190px}
.diff-summary{font-size:11.5px;font-weight:700;color:var(--sub);margin-bottom:7px;display:flex;gap:8px;flex-wrap:wrap;align-items:center}
.diff-summary .add{color:var(--teal-dark)} .diff-summary .del{color:var(--accent-dark)}
.diff-wrap{border:1px solid var(--line);border-radius:12px;overflow:auto;max-height:44vh;margin-bottom:14px;background:#FFFFFF}
table.diff{width:100%;border-collapse:collapse;table-layout:fixed;font-family:ui-monospace,SFMono-Regular,Consolas,monospace;font-size:11px;line-height:1.5}
table.diff th{position:sticky;top:0;background:var(--soft);border-bottom:1px solid var(--line);text-align:left;padding:6px 8px;font-size:10px;letter-spacing:.06em;text-transform:uppercase;color:var(--sub);font-family:var(--sans);z-index:1}
table.diff td{padding:1px 8px;vertical-align:top;white-space:pre-wrap;word-break:break-word;border-bottom:1px solid #F4F4F1}
table.diff td.ln{width:38px;text-align:right;color:var(--faint);background:var(--card2);user-select:none;padding:1px 6px;border-right:1px solid var(--line)}
table.diff td.add{background:#E8F5F1}
table.diff td.del{background:#FDECE8}
table.diff td.nil{background:#FAFAF8}
table.diff tr.ins td.ln.r{background:#DDF1EB;color:var(--teal-dark)}
table.diff tr.rem td.ln.l{background:#FADFD8;color:var(--accent-dark)}
.clip-card.pinned{border-color:var(--gold-line);box-shadow:0 8px 20px rgba(240,180,41,.14)}
.clip-card.pinned::before{background:var(--gold)}
.clip-tag{display:inline-flex;align-items:center;gap:4px;border-radius:999px;padding:1px 7px;font-size:10px;font-weight:700;border:1px solid var(--line);background:var(--soft);color:var(--ink2);white-space:nowrap}
.clip-tag .ic{width:11px;height:11px;vertical-align:-1px}
.clip-tag.t-link{background:#EAF2FB;border-color:#BFD6EF;color:#1D4E89}
.clip-tag.t-code{background:#F1F1EE;border-color:var(--line2);color:var(--ink)}
.clip-tag.t-otp{background:var(--gold-soft);border-color:var(--gold-line);color:var(--gold-ink)}
.clip-tag.t-Image{background:var(--accent-soft);border-color:var(--accent-line);color:var(--accent-dark)}
.clip-tag.t-File{background:var(--gold-soft);border-color:var(--gold-line);color:var(--gold-ink)}
.clip-app{display:inline-flex;align-items:center;gap:4px;font-weight:700;color:var(--ink2);background:#FFFFFF;border:1px solid var(--line);border-radius:999px;padding:1px 8px;font-size:10.5px}
.clip-app .ic{width:11px;height:11px;vertical-align:-1px}
.clips-layout .searchbox{max-width:360px}

@media(max-width:1120px){.stats{grid-template-columns:repeat(3,minmax(0,1fr))}.layout{grid-template-columns:1fr}.side{position:static;max-height:none;display:grid;grid-template-columns:repeat(3,minmax(0,1fr));align-items:start}.clips-layout{grid-template-columns:1fr}.snaps-layout{grid-template-columns:1fr}.snap-list{max-height:380px}}
@media(max-width:820px){.side{grid-template-columns:1fr}.viewtabs{order:5;margin-left:0;width:100%;justify-content:stretch}.viewtabs button{flex:1;justify-content:center}}
@media(max-width:700px){.snap-panes,.snap-meta{grid-template-columns:1fr}}
@media(max-width:640px){.page{padding:14px 12px 34px}.topbar{padding:10px 14px;gap:9px}.stats{grid-template-columns:repeat(2,minmax(0,1fr))}.stat{padding:11px;gap:9px}.tile{width:32px;height:32px}.stat .v{font-size:18px}.tree-wrap{max-height:none}.hide-sm{display:none}.clip-thumb{width:74px;height:62px}.brand small{display:none}.clips-hero{padding:13px}.login-card{padding:22px}.panel-head h2{font-size:20px}}
</style>
</head>
<body>
<svg class=""svg-sprite"" aria-hidden=""true"" focusable=""false"" xmlns=""http://www.w3.org/2000/svg"">
  <symbol id=""i-shield"" viewBox=""0 0 24 24""><path d=""M12 3l7 3v5c0 4.5-3 8.2-7 10-4-1.8-7-5.5-7-10V6l7-3z""/><path d=""M9 12l2.2 2.2L15 10.5""/></symbol>
  <symbol id=""i-drive"" viewBox=""0 0 24 24""><rect x=""3"" y=""13"" width=""18"" height=""6"" rx=""2""/><path d=""M5.5 13L8 6h8l2.5 7""/><circle cx=""7"" cy=""16"" r="".8""/><path d=""M11 16h6""/></symbol>
  <symbol id=""i-folder"" viewBox=""0 0 24 24""><path d=""M3 7a2 2 0 012-2h4l2 2.5h8a2 2 0 012 2V18a2 2 0 01-2 2H5a2 2 0 01-2-2V7z""/></symbol>
  <symbol id=""i-clipboard"" viewBox=""0 0 24 24""><rect x=""8"" y=""3"" width=""8"" height=""4"" rx=""1.5""/><path d=""M8 5H6a2 2 0 00-2 2v12a2 2 0 002 2h12a2 2 0 002-2V7a2 2 0 00-2-2h-2""/><path d=""M8 12h8M8 16h5""/></symbol>
  <symbol id=""i-text"" viewBox=""0 0 24 24""><path d=""M14 3H7a2 2 0 00-2 2v14a2 2 0 002 2h10a2 2 0 002-2V8l-5-5z""/><path d=""M14 3v5h5M9 13h6M9 17h4""/></symbol>
  <symbol id=""i-image"" viewBox=""0 0 24 24""><rect x=""3"" y=""4"" width=""18"" height=""16"" rx=""2""/><circle cx=""8.5"" cy=""9.5"" r=""1.5""/><path d=""M21 16l-5-5-9 9""/></symbol>
  <symbol id=""i-files"" viewBox=""0 0 24 24""><path d=""M8 7V5a2 2 0 012-2h8a2 2 0 012 2v10a2 2 0 01-2 2h-2""/><rect x=""4"" y=""7"" width=""12"" height=""14"" rx=""2""/></symbol>
  <symbol id=""i-download"" viewBox=""0 0 24 24""><path d=""M12 4v11M7.5 11l4.5 4.5L16.5 11M5 20h14""/></symbol>
  <symbol id=""i-restore"" viewBox=""0 0 24 24""><path d=""M4 12a8 8 0 102.5-5.8""/><path d=""M4 5v4.5h4.5""/></symbol>
  <symbol id=""i-copy"" viewBox=""0 0 24 24""><rect x=""9"" y=""9"" width=""11"" height=""11"" rx=""2""/><path d=""M5 15V6a2 2 0 012-2h9""/></symbol>
  <symbol id=""i-edit"" viewBox=""0 0 24 24""><path d=""M4 20l4.5-1 10-10a2.1 2.1 0 00-3-3l-10 10L4 20z""/><path d=""M13.5 6.5l3 3""/></symbol>
  <symbol id=""i-trash"" viewBox=""0 0 24 24""><path d=""M4 7h16M9 7V5a1 1 0 011-1h4a1 1 0 011 1v2M6.5 7l1 12a2 2 0 002 2h5a2 2 0 002-2l1-12""/><path d=""M10 11v6M14 11v6""/></symbol>
  <symbol id=""i-lock"" viewBox=""0 0 24 24""><rect x=""5"" y=""11"" width=""14"" height=""9"" rx=""2""/><path d=""M8 11V8a4 4 0 018 0v3""/></symbol>
  <symbol id=""i-refresh"" viewBox=""0 0 24 24""><path d=""M20 11a8 8 0 00-14.3-3.7L4 9""/><path d=""M4 4v5h5""/><path d=""M4 13a8 8 0 0014.3 3.7L20 15""/><path d=""M20 20v-5h-5""/></symbol>
  <symbol id=""i-power"" viewBox=""0 0 24 24""><path d=""M12 3v9""/><path d=""M6.3 6.8a8 8 0 1011.4 0""/></symbol>
  <symbol id=""i-search"" viewBox=""0 0 24 24""><circle cx=""11"" cy=""11"" r=""6.5""/><path d=""M20 20l-4.2-4.2""/></symbol>
  <symbol id=""i-calendar"" viewBox=""0 0 24 24""><rect x=""3.5"" y=""5"" width=""17"" height=""15"" rx=""2""/><path d=""M3.5 10h17M8 3v4M16 3v4""/></symbol>
  <symbol id=""i-history"" viewBox=""0 0 24 24""><path d=""M3.5 12a8.5 8.5 0 102.6-6.1L3.5 8.5""/><path d=""M3.5 4v4.5H8""/><path d=""M12 7.5V12l3 2""/></symbol>
  <symbol id=""i-database"" viewBox=""0 0 24 24""><ellipse cx=""12"" cy=""6"" rx=""7.5"" ry=""3""/><path d=""M4.5 6v6c0 1.7 3.4 3 7.5 3s7.5-1.3 7.5-3V6""/><path d=""M4.5 12v6c0 1.7 3.4 3 7.5 3s7.5-1.3 7.5-3v-6""/></symbol>
  <symbol id=""i-savings"" viewBox=""0 0 24 24""><path d=""M4 7l7 6 4-4 5 4""/><path d=""M20 9v4h-4""/><path d=""M4 19h16""/></symbol>
  <symbol id=""i-check"" viewBox=""0 0 24 24""><circle cx=""12"" cy=""12"" r=""8.5""/><path d=""M8.3 12.2l2.5 2.5 4.9-5.2""/></symbol>
  <symbol id=""i-clock"" viewBox=""0 0 24 24""><circle cx=""12"" cy=""12"" r=""8.5""/><path d=""M12 7.5V12l3 2""/></symbol>
  <symbol id=""i-chevron"" viewBox=""0 0 24 24""><path d=""M9 6l6 6-6 6""/></symbol>
  <symbol id=""i-plus"" viewBox=""0 0 24 24""><path d=""M8 5v14M5 12h14""/></symbol>
  <symbol id=""i-x"" viewBox=""0 0 24 24""><path d=""M6 6l12 12M18 6L6 18""/></symbol>
  <symbol id=""i-activity"" viewBox=""0 0 24 24""><path d=""M3 12h4l2.5-6 5 12 2.5-6h4""/></symbol>
  <symbol id=""i-layers"" viewBox=""0 0 24 24""><path d=""M12 3l9 5-9 5-9-5 9-5z""/><path d=""M3 13l9 5 9-5""/></symbol>
  <symbol id=""i-alert"" viewBox=""0 0 24 24""><path d=""M12 4l9 15.5H3L12 4z""/><path d=""M12 10v4.5M12 17.2v.3""/></symbol>
  <symbol id=""i-pin"" viewBox=""0 0 24 24""><path d=""M9 4h6l-1 6 3 3H7l3-3-1-6z""/><path d=""M12 13v7""/></symbol>
  <symbol id=""i-git"" viewBox=""0 0 24 24""><circle cx=""6"" cy=""6"" r=""2""/><circle cx=""6"" cy=""18"" r=""2""/><circle cx=""18"" cy=""10"" r=""2""/><path d=""M6 8v8M8 6h6a4 4 0 014 4v0""/></symbol>
  <symbol id=""i-gear"" viewBox=""0 0 24 24""><circle cx=""12"" cy=""12"" r=""3""/><path d=""M12 3v3M12 18v3M3 12h3M18 12h3M5.6 5.6l2.1 2.1M16.3 16.3l2.1 2.1M18.4 5.6l-2.1 2.1M7.7 16.3l-2.1 2.1""/></symbol>
  <symbol id=""i-window"" viewBox=""0 0 24 24""><rect x=""3"" y=""4"" width=""18"" height=""16"" rx=""2""/><path d=""M3 9h18""/></symbol>
  <symbol id=""i-tag"" viewBox=""0 0 24 24""><path d=""M4 4h7l9 9-7 7-9-9V4z""/><circle cx=""8"" cy=""8"" r=""1.2""/></symbol>
  <symbol id=""i-link"" viewBox=""0 0 24 24""><path d=""M10 14a4 4 0 005.7 0l3-3a4 4 0 00-5.7-5.7l-1.2 1.2""/><path d=""M14 10a4 4 0 00-5.7 0l-3 3a4 4 0 005.7 5.7l1.2-1.2""/></symbol>
  <symbol id=""i-code"" viewBox=""0 0 24 24""><path d=""M8 8l-4 4 4 4M16 8l4 4-4 4M13.5 5l-3 14""/></symbol>
  <symbol id=""i-key"" viewBox=""0 0 24 24""><circle cx=""8"" cy=""15"" r=""4""/><path d=""M11 12l8-8M16 7l3 3M14 9l2 2""/></symbol>
</svg>

<div id=""loginWrap"" class=""login-wrap hidden"">
  <div class=""login-card"">
    <div class=""big-logo""><svg viewBox=""0 0 40 40"" fill=""none"" aria-hidden=""true""><polygon points=""20,4 34,12 27,24 20,16"" fill=""#E0402A""/><polygon points=""20,4 34,12 34,28 20,36 6,28 6,12"" stroke=""#141413"" stroke-width=""2.5"" stroke-linejoin=""miter""/><polyline points=""6,12 20,20 34,12"" stroke=""#141413"" stroke-width=""2.5"" stroke-linejoin=""miter""/><line x1=""20"" y1=""20"" x2=""20"" y2=""36"" stroke=""#141413"" stroke-width=""2.5""/><polyline points=""20,4 20,16 27,24 34,12"" stroke=""#141413"" stroke-width=""2.2"" stroke-linejoin=""miter""/></svg></div>
    <h1 id=""loginTitle"">Recovery Portal</h1>
    <p id=""loginSub"">Enter the Master Password to unlock your local shadow vault.</p>
    <div class=""login-notice hidden"" id=""loginNotice""></div>
    <div class=""field""><label for=""pw1"">Master Password</label><div class=""fwrap""><svg class=""ic""><use href=""#i-lock""></use></svg><input type=""password"" id=""pw1"" autocomplete=""current-password"" placeholder=""Master password""></div></div>
    <div class=""field hidden"" id=""pw2Field""><label for=""pw2"">Confirm Password</label><div class=""fwrap""><svg class=""ic""><use href=""#i-lock""></use></svg><input type=""password"" id=""pw2"" autocomplete=""new-password"" placeholder=""Repeat master password""></div></div>
    <div class=""err"" id=""loginErr""></div>
    <button class=""btn accent lg"" id=""loginBtn"" style=""width:100%""><svg class=""ic""><use href=""#i-shield""></use></svg><span id=""loginBtnText"">Unlock Portal</span></button>
    <div class=""login-note"" id=""loginNote""><svg class=""ic""><use href=""#i-shield""></use></svg><span>VexelShadowCore runs hidden in the background. Press <b>Ctrl + Alt + S</b>, open <b>VexelShadowCore</b> from the Start Menu, or visit <b>vexelshadow://open</b> to bring this portal back anytime.</span></div>
  </div>
</div>

<div id=""app"" class=""hidden"">
  <div class=""topbar"">
    <div class=""logo""><svg viewBox=""0 0 40 40"" fill=""none"" aria-hidden=""true""><polygon points=""20,4 34,12 27,24 20,16"" fill=""#E0402A""/><polygon points=""20,4 34,12 34,28 20,36 6,28 6,12"" stroke=""#141413"" stroke-width=""2.5"" stroke-linejoin=""miter""/><polyline points=""6,12 20,20 34,12"" stroke=""#141413"" stroke-width=""2.5"" stroke-linejoin=""miter""/><line x1=""20"" y1=""20"" x2=""20"" y2=""36"" stroke=""#141413"" stroke-width=""2.5""/><polyline points=""20,4 20,16 27,24 34,12"" stroke=""#141413"" stroke-width=""2.2"" stroke-linejoin=""miter""/></svg></div>
    <div class=""brand""><b>Vexel<em>Shadow</em>Core</b><small>Recovery Portal &middot; local &amp; private &middot; 127.0.0.1</small></div>
    <div class=""viewtabs"" role=""tablist"">
      <button type=""button"" id=""viewShadowBtn"" class=""on""><svg class=""ic xs""><use href=""#i-shield""></use></svg>Shadow Vault</button>
      <button type=""button"" id=""viewSnapsBtn""><svg class=""ic xs""><use href=""#i-history""></use></svg>Snapshots<span class=""vcount hidden"" id=""snapTabCount"">0</span></button>
      <button type=""button"" id=""viewClipsBtn""><svg class=""ic xs""><use href=""#i-clipboard""></use></svg>Clipboard History</button>
    </div>
    <div class=""top-actions"">
      <button class=""btn sm"" id=""refreshBtn"" title=""Refresh""><svg class=""ic xs""><use href=""#i-refresh""></use></svg><span class=""hide-sm"">Refresh</span></button>
      <button class=""btn sm primary"" id=""lockBtn""><svg class=""ic xs""><use href=""#i-lock""></use></svg>Lock Portal</button>
    </div>
  </div>
  <div class=""page"">
    <div id=""shadowView"">
      <div class=""stats"" id=""stats""></div>
      <div class=""savedbar"" id=""savedBar""></div>
      <div class=""layout"">
        <div class=""side"">
          <div class=""panel"">
            <h3><svg class=""ic""><use href=""#i-drive""></use></svg>Shadow Sources</h3>
            <div id=""sources""></div>
          </div>
          <div class=""panel"">
            <h3><svg class=""ic""><use href=""#i-folder""></use></svg>Watched Folders</h3>
            <div class=""presets"" id=""presets""></div>
            <div class=""folder-add"">
              <input type=""text"" id=""folderPath"" placeholder=""Folder name or full path"">
              <button class=""btn sm primary"" id=""addFolderBtn""><svg class=""ic xs""><use href=""#i-plus""></use></svg>Watch</button>
            </div>
            <div id=""folders""></div>
            <div class=""note"" style=""margin-top:5px;font-size:10.5px"" title=""Every subfolder is watched recursively (including OneDrive folders). Untouched files stay Indexed (0 MB) on disk; only queued or failing snapshots show as Pending."">Recursive watch. Untouched files stay <b>Indexed (0 MB)</b>; only queued/failing snapshots show <b>Pending</b>.</div>
          </div>
          <div class=""panel"">
            <h3><svg class=""ic""><use href=""#i-gear""></use></svg>Vault &amp; Retention</h3>
            <div class=""set-block"">
              <label class=""set-lbl"">Vault storage location</label>
              <div class=""set-path mono"" id=""vaultPath"">...</div>
              <div class=""folder-add"" style=""margin:6px 0 2px"">
                <input type=""text"" id=""vaultMovePath"" placeholder=""D:\VexelVault"">
                <button class=""btn sm"" id=""moveVaultBtn"" title=""Move the whole vault to another drive or folder"">Move</button>
              </div>
              <div class=""note"" style=""font-size:10.5px"" title=""Move the vault to any drive or partition (for example D:\VexelVault) to keep C: free. Chunks, index, clips and activity move with it."">Move the whole vault to another drive to keep C: free.</div>
            </div>
            <div class=""set-block"" style=""margin-top:12px"">
              <label class=""set-lbl"" for=""retentionSel"">Auto-prune old USB drive chunks</label>
              <select id=""retentionSel"" class=""set-sel"">
                <option value=""0"">Never - keep everything</option>
                <option value=""7"">After 7 days</option>
                <option value=""30"">After 30 days</option>
              </select>
              <div class=""note"" style=""font-size:10.5px;margin-top:5px"" title=""Only old USB snapshot content is released; the searchable file tree stays forever. Shared chunks are freed only when nothing references them."">Releases old USB snapshot chunks; file tree stays.</div>
              <div><button class=""btn sm"" id=""pruneNowBtn"" style=""margin-top:7px""><svg class=""ic xs""><use href=""#i-refresh""></use></svg>Run cleanup now</button></div>
            </div>
          </div>
          <div class=""panel"">
            <h3><svg class=""ic""><use href=""#i-activity""></use></svg>Recent Activity <button type=""button"" class=""hbtn"" id=""allActivityBtn"">All activity</button></h3>
            <div class=""events"" id=""events""></div>
          </div>
          <div class=""panel engine-panel"">
            <h3><svg class=""ic""><use href=""#i-shield""></use></svg>Background Service</h3>
            <div class=""engine-row""><i class=""pulse""></i>Running hidden &middot; starts with Windows</div>
            <div class=""engine-row""><svg class=""ic xs""><use href=""#i-clock""></use></svg>Hotkey: Ctrl + Alt + S &middot; vexelshadow://open</div>
            <div class=""engine-actions""><button class=""btn sm"" id=""quitEngineBtn""><svg class=""ic xs""><use href=""#i-power""></use></svg>Quit engine</button></div>
            <div class=""note"" style=""font-size:10px"" title=""To stop it later from a terminal run VexelShadow.bat --stop. It returns at next sign-in or when you run VexelShadow.bat again."">Terminal stop: <code>VexelShadow.bat --stop</code></div>
          </div>
        </div>
        <div class=""main"">
          <div class=""panel"" style=""padding:16px 17px 17px"">
            <div class=""panel-head"">
              <div>
                <h2 id=""srcTitle"">Select a shadow source</h2>
                <div class=""sub"" id=""srcSub"">New drives are detected silently and shadowed automatically.</div>
              </div>
              <div class=""src-head-right""><div id=""srcBadges""></div><button type=""button"" class=""btn sm danger"" id=""removeSourceBtn"" style=""display:none"" title=""Remove this source from the vault completely: stops watching it and removes its shadow tree + saved snapshots. Real files on disk are NOT touched.""><svg class=""ic xs""><use href=""#i-trash""></use></svg>Remove source</button></div>
            </div>
            <div class=""restore-bar"">
              <select class=""restore-drive"" id=""restoreDriveSel"" title=""Pick a connected USB / external drive""><option value="""">USB drive: pick one...</option></select>
              <input type=""text"" id=""restoreTarget"" placeholder=""Restore target folder (e.g. E:\VexelRestore)"">
              <button class=""btn green"" id=""restoreBtn"" disabled><svg class=""ic xs""><use href=""#i-download""></use></svg><span id=""restoreBtnText"">Restore to Folder</span></button>
              <button class=""btn danger"" id=""restoreDeletedBtn"" style=""display:none"" title=""Restore every deleted file in this source""><svg class=""ic xs""><use href=""#i-restore""></use></svg>Restore All Deleted</button>
              <button class=""btn danger"" id=""purgeDeletedBtn"" style=""display:none"" title=""Permanently remove every deleted entry from the vault""><svg class=""ic xs""><use href=""#i-trash""></use></svg>Delete All Deleted</button>
            </div>
            <div class=""note"" id=""restoreNote"" style=""margin-bottom:11px"" title=""Indexed (0 MB) = tracked in place on disk (0 MB in vault). Only Pending files are queued or failing snapshots. On overwrite or delete, content is saved from the RAM safety buffer or Recycle Bin; huge never-cached files removed with Shift+Delete (or after Recycle Bin is emptied) cannot be recovered. Restore is SHA-256 verified.""><b>Indexed (0 MB)</b> = tracked in place, 0 MB stored. <b>Pending</b> = queued or retrying. Restore is SHA-256 verified.</div>
            <div class=""toolbar"">
              <div class=""searchbox""><svg class=""ic""><use href=""#i-search""></use></svg><input type=""search"" id=""search"" placeholder=""Search files...""></div>
              <div class=""tabs"" id=""tabs"">
                <button data-mode=""all"" class=""on"">All</button>
                <button data-mode=""full"" id=""tabFull""><svg class=""ic xs""><use href=""#i-shield""></use></svg>Full Shadow</button>
                <button data-mode=""indexed"" id=""tabIndexed""><svg class=""ic xs""><use href=""#i-layers""></use></svg>Indexed (0 MB)</button>
                <button data-mode=""pending"" id=""tabPending""><svg class=""ic xs""><use href=""#i-clock""></use></svg>Pending</button>
                <button data-mode=""deleted"" id=""tabDeleted""><svg class=""ic xs""><use href=""#i-trash""></use></svg>Deleted</button>
              </div>
              <button class=""btn sm"" id=""expandAllBtn"" title=""Expand every subfolder"">Expand all</button>
              <button class=""btn sm"" id=""collapseAllBtn"" title=""Collapse every subfolder"">Collapse all</button>
              <button class=""btn sm"" id=""loadFilesBtn"" title=""Reload tree""><svg class=""ic xs""><use href=""#i-refresh""></use></svg>Reload</button>
            </div>
            <div class=""bulkbar"">
              <label class=""chklbl""><input type=""checkbox"" class=""chk"" id=""fileSelectAll"">Select all shown</label>
              <span class=""cnt"" id=""fileSelCount"">0 selected</span>
              <span class=""sep""></span>
              <button class=""btn sm green"" id=""restoreSelBtn"" disabled><svg class=""ic xs""><use href=""#i-restore""></use></svg>Restore selected</button>
              <button class=""btn sm danger"" id=""purgeSelBtn"" style=""display:none"" disabled><svg class=""ic xs""><use href=""#i-trash""></use></svg>Delete selected</button>
              <button class=""btn sm"" id=""clearFileSelBtn"" disabled>Clear selection</button>
            </div>
            <div class=""tree-wrap"" id=""treeWrap""><div class=""empty""><svg class=""ic""><use href=""#i-shield""></use></svg>Choose a source on the left to inspect its shadow tree.</div></div>
          </div>
        </div>
      </div>
    </div>

    <div id=""snapsView"" class=""hidden"">
      <div class=""snaps-hero"">
        <div>
          <h2><span class=""tile red""><svg class=""ic lg""><use href=""#i-history""></use></svg></span>Snapshots</h2>
          <div class=""sub"">Snapshots are grouped by source first. Pick a source to open its full saved history - old and new versions - then compare old snapshot vs live file, restore or delete.</div>
        </div>
        <div class=""hstats"" id=""snapStats""></div>
      </div>
      <div class=""snaps-layout"">
        <div class=""panel"">
          <div id=""snapSourcesPane"">
            <div class=""snap-pane-head"">
              <div>
                <h3>Snapshot sources</h3>
                <div class=""sub"">Sources that have saved snapshots. Open a source to view and manage all of its history.</div>
              </div>
            </div>
            <div class=""snap-list"" id=""snapSourceList""><div class=""empty""><svg class=""ic""><use href=""#i-history""></use></svg>Loading snapshot sources...</div></div>
          </div>
          <div id=""snapHistoryPane"" class=""hidden"">
            <div class=""snap-hist-head"">
              <button type=""button"" class=""btn sm"" id=""snapBackBtn""><svg class=""ic xs""><use href=""#i-history""></use></svg>All sources</button>
              <div class=""snap-hist-title"" id=""snapHistTitle""></div>
            </div>
            <div class=""snap-tools"">
              <div class=""searchbox""><svg class=""ic""><use href=""#i-search""></use></svg><input type=""search"" id=""snapSearch"" placeholder=""Search this source's history...""></div>
              <select id=""snapKindSel"" title=""Filter history"">
                <option value=""all"">All history</option>
                <option value=""old"">Old versions</option>
                <option value=""latest"">Latest per file</option>
                <option value=""deleted"">Deleted files</option>
              </select>
            </div>
            <div class=""snap-bulk"">
              <label class=""chklbl""><input type=""checkbox"" class=""chk"" id=""snapSelectAll"">Select all shown</label>
              <span class=""cnt"" id=""snapSelCount""><b>0</b> selected</span>
              <button class=""btn sm danger"" id=""snapDeleteSelBtn"" disabled><svg class=""ic xs""><use href=""#i-trash""></use></svg>Delete selected</button>
              <button class=""btn sm"" id=""snapClearSelBtn"" disabled>Clear</button>
            </div>
            <div class=""snap-list"" id=""snapList""><div class=""empty""><svg class=""ic""><use href=""#i-history""></use></svg>Loading snapshots...</div></div>
          </div>
        </div>
        <div class=""panel snap-cmp"" id=""snapCompare""><div class=""empty""><svg class=""ic""><use href=""#i-history""></use></svg>Pick a snapshot from a source's history to compare old snapshot vs live file now.</div></div>
      </div>
    </div>

    <div id=""clipsView"" class=""hidden"">
      <div class=""clips-hero"">
        <div class=""hh"">
          <div class=""tile red""><svg class=""ic lg""><use href=""#i-clipboard""></use></svg></div>
          <div>
            <h2>Clipboard History</h2>
            <div class=""sub"" title=""Everything you copy (text, links, code, OTPs, images, file lists) is saved locally day-wise with its source app and auto-tags. Search by text, app, tag or date (try chrome, otp, link, 2026-12-31). Pin clips so they are never auto-deleted."">Every copied text, link, code, OTP or image is saved locally by day. Search or pin anytime.</div>
          </div>
        </div>
        <div class=""clip-stats"" id=""clipStats""></div>
      </div>
      <div class=""clips-layout"">
        <div class=""panel"">
          <h3><svg class=""ic""><use href=""#i-calendar""></use></svg>Days</h3>
          <div id=""clipDays""></div>
          <button class=""btn sm danger"" id=""clearDayBtn"" style=""display:none;width:100%;margin-top:8px""><svg class=""ic xs""><use href=""#i-trash""></use></svg>Clear selected day</button>
        </div>
        <div class=""panel"" style=""padding:16px 17px 17px"">
          <div class=""toolbar"">
            <div class=""tabs"" id=""clipKinds"">
              <button data-kind=""all"" class=""on"">All</button>
              <button data-kind=""text""><svg class=""ic xs""><use href=""#i-text""></use></svg>Text</button>
              <button data-kind=""link""><svg class=""ic xs""><use href=""#i-link""></use></svg>Link</button>
              <button data-kind=""code""><svg class=""ic xs""><use href=""#i-code""></use></svg>Code</button>
              <button data-kind=""otp""><svg class=""ic xs""><use href=""#i-key""></use></svg>OTP / Number</button>
              <button data-kind=""image""><svg class=""ic xs""><use href=""#i-image""></use></svg>Image</button>
              <button data-kind=""files""><svg class=""ic xs""><use href=""#i-files""></use></svg>File</button>
            </div>
            <div class=""searchbox""><svg class=""ic""><use href=""#i-search""></use></svg><input type=""search"" id=""clipSearch"" placeholder=""Search text, app, tag or date...""></div>
          </div>
          <div class=""bulkbar"">
            <label class=""chklbl""><input type=""checkbox"" class=""chk"" id=""clipSelectAll"">Select all shown</label>
            <span class=""cnt"" id=""clipSelCount"">0 selected</span>
            <span class=""sep""></span>
            <button class=""btn sm green"" id=""clipCopySel"" disabled><svg class=""ic xs""><use href=""#i-copy""></use></svg>Copy selected</button>
            <button class=""btn sm danger"" id=""clipDeleteSel"" disabled><svg class=""ic xs""><use href=""#i-trash""></use></svg>Delete selected</button>
            <button class=""btn sm"" id=""clipClearSel"" disabled>Clear selection</button>
          </div>
          <div id=""clipList""><div class=""empty""><svg class=""ic""><use href=""#i-clipboard""></use></svg>Loading clipboard history...</div></div>
        </div>
      </div>
    </div>
  </div>
</div>

<div id=""modalBack"" class=""modal-back hidden""><div class=""modal"" id=""modal""></div></div>
<div id=""toast"" role=""status"" aria-live=""polite""></div>

<script>
var $=function(id){return document.getElementById(id);};
var state={status:null,overview:null,sourceId:null,source:null,files:[],filter:'all',query:'',collapsed:new Set(),needsSetup:false,revision:-1,modalOpen:false,view:'shadow',selectedFiles:new Set(),visibleFiles:[],stoppedMode:false,presets:[],drives:[]};
var clipState={day:'',kind:'all',q:'',days:[],items:[],total:0,pinned:0,clipRetentionDays:0,truncated:false,selected:new Set()};
var snapState={items:[],sources:[],total:0,totalBytes:0,selected:new Set(),query:'',kind:'all',sourceOpen:'',activeId:0,activeSource:'',activeRel:'',compare:null,restoreDir:'',compareKey:'',restoreSource:''};
function ic(name,cls){return '<svg class=""ic '+(cls||'')+'"" aria-hidden=""true""><use href=""#i-'+name+'""></use></svg>';}
function esc(s){return String(s==null?'':s).replace(/[&<>""']/g,function(c){return {'&':'&amp;','<':'&lt;','>':'&gt;','""':'&quot;',""'"":'&#39;'}[c];});}
function fmtBytes(n){n=Number(n)||0;if(n<1024)return n+' B';var u=['KB','MB','GB','TB'],i=-1;do{n/=1024;i++;}while(n>=1024&&i<u.length-1);return (n>=100?n.toFixed(0):n>=10?n.toFixed(1):n.toFixed(2))+' '+u[i];}
function fmtTime(ts){if(!ts)return '-';var d=new Date(Number(ts)*1000);if(isNaN(d))return '-';return d.toLocaleString();}
function fmtClock(ts){if(!ts)return '';var d=new Date(Number(ts)*1000);if(isNaN(d))return '';return d.toLocaleTimeString([],{hour:'2-digit',minute:'2-digit',second:'2-digit'});}
function extBadge(name){var p=String(name||'').split('.');if(p.length<2)return '*';return p.pop().slice(0,3).toUpperCase();}
function toast(msg,isErr){var t=$('toast');if(!t)return;t.innerHTML=(isErr?ic('alert','xs'):ic('check','xs'))+'<span>'+esc(msg)+'</span>';t.classList.toggle('err',!!isErr);t.classList.add('show');clearTimeout(toast._t);toast._t=setTimeout(function(){t.classList.remove('show');},3200);}
function isGone(e){return !!(e&&(e.message==='locked'||e.message==='engine-down'));}
function api(path,opts){
  return fetch(path,Object.assign({credentials:'same-origin',cache:'no-store'},opts||{})).catch(function(){
    handleEngineDown();
    throw new Error('engine-down');
  }).then(function(r){
    return r.json().catch(function(){return null;}).then(function(data){
      if(r.status===401&&path!=='/api/login'&&path!=='/api/setup'){handleLocked();throw new Error('locked');}
      if(!r.ok){throw new Error((data&&(data.error||data.message))||('HTTP '+r.status));}
      return data;
    });
  });
}
function post(path,fields){var body=Object.keys(fields||{}).map(function(k){return encodeURIComponent(k)+'='+encodeURIComponent(fields[k]);}).join('&');return api(path,{method:'POST',headers:{'Content-Type':'application/x-www-form-urlencoded'},body:body});}
function setNotice(msg){
  var n=$('loginNotice');if(!n)return;
  if(msg){n.textContent=msg;n.classList.remove('hidden');}else{n.textContent='';n.classList.add('hidden');}
}
function showLogin(msg,stopped){
  state.stoppedMode=!!stopped;
  $('app').classList.add('hidden');$('loginWrap').classList.remove('hidden');
  var btn=$('loginBtn'),bt=$('loginBtnText');
  setLoginMode();
  if(stopped){
    $('loginTitle').textContent='Engine stopped';$('loginSub').textContent=msg||'The background shadow engine is not running.';
    $('pw1').parentNode.parentNode.classList.add('hidden');$('pw2Field').classList.add('hidden');btn.classList.add('hidden');$('loginErr').textContent='';setNotice('');
    if(bt)bt.textContent='Unlock Portal';
  }else{
    $('pw1').parentNode.parentNode.classList.remove('hidden');btn.classList.remove('hidden');
    $('loginErr').textContent='';
    setNotice(msg||'');
  }
}
function handleLocked(){
  if(state.stoppedMode)return;
  showLogin('Portal locked - enter your Master Password to continue.');
}
function handleEngineDown(){
  if(state.stoppedMode)return;
  showLogin('The background shadow engine is not reachable. Run VexelShadow.bat (or sign in to Windows) to start it again.', true);
}
function showApp(){state.stoppedMode=false;$('loginWrap').classList.add('hidden');$('app').classList.remove('hidden');setNotice('');}
function setLoginMode(){
  var btnText=$('loginBtnText');
  if(state.stoppedMode)return;
  if(state.needsSetup){
    $('loginTitle').textContent='Create Master Password';$('loginSub').textContent='First run: create the Master Password that unlocks this local Recovery Portal.';
    $('pw2Field').classList.remove('hidden');if(btnText)btnText.textContent='Create Password & Open Vault';$('pw1').autocomplete='new-password';
  }else{
    $('loginTitle').textContent='Recovery Portal';$('loginSub').textContent='Enter the Master Password to unlock your local shadow vault.';
    $('pw2Field').classList.add('hidden');if(btnText)btnText.textContent='Unlock Portal';
  }
}
function init(){
  fetch('/api/status',{cache:'no-store'}).then(function(r){return r.json();}).then(function(st){
    state.status=st;state.needsSetup=!!st.needs_setup;setLoginMode();
    if(st.locked===false){showApp();refreshAll(false);}else{showLogin();}
    setTimeout(function(){try{$('pw1').focus();}catch(e){}},80);
  }).catch(function(){
    state.needsSetup=false;
    showLogin('The background shadow engine is not reachable. Run VexelShadow.bat (or sign in to Windows) to start it again.', true);
  });
}
function pollStatus(){
  if($('loginWrap').classList.contains('hidden'))return;
  fetch('/api/status',{cache:'no-store'}).then(function(r){return r.json();}).then(function(st){
    if(!st)return;
    var wasSetup=state.needsSetup;
    state.status=st;state.needsSetup=!!st.needs_setup;
    if(st.locked===false){showApp();refreshAll(false);return;}
    if(state.stoppedMode){showLogin();return;}
    if(wasSetup!==state.needsSetup)setLoginMode();
  }).catch(function(){
    if(state.stoppedMode)return;
    if(!$('loginWrap').classList.contains('hidden'))handleEngineDown();
  });
}
$('loginBtn').onclick=doLogin;
$('pw2').addEventListener('keydown',function(e){if(e.key==='Enter')doLogin();});
$('pw1').addEventListener('keydown',function(e){if(e.key==='Enter'&&!state.needsSetup)doLogin();});
function doLogin(){
  var pw=$('pw1').value;$('loginErr').textContent='';
  if(!pw){$('loginErr').textContent='Enter a password.';return;}
  $('loginBtn').disabled=true;
  var p;
  if(state.needsSetup){
    var pw2=$('pw2').value;
    if(pw.length<4){$('loginErr').textContent='Use at least 4 characters.';$('loginBtn').disabled=false;return;}
    if(pw!==pw2){$('loginErr').textContent='Passwords do not match.';$('loginBtn').disabled=false;return;}
    p=post('/api/setup',{password:pw});
  }else{p=post('/api/login',{password:pw});}
  p.then(function(){$('pw1').value='';$('pw2').value='';$('loginBtn').disabled=false;showApp();refreshAll(false);}).catch(function(e){$('loginBtn').disabled=false;if(isGone(e))return;$('loginErr').textContent=(e&&e.message)?e.message:'Could not unlock.';});
}
$('lockBtn').onclick=function(){post('/api/logout',{}).catch(function(){}).then(function(){state.selectedFiles.clear();showLogin();try{$('pw1').value='';$('pw2').value='';}catch(e){}});};
$('quitEngineBtn').onclick=function(){
  if(!confirm('Quit the background VexelShadowCore engine?\n\nShadowing, folder watching and clipboard history pause until you run VexelShadow.bat again or sign in to Windows.'))return;
  post('/api/stop',{}).catch(function(){}).then(function(){showLogin('The background shadow engine has stopped. Run VexelShadow.bat (or sign in to Windows) to start it again.', true);});
};

/* ---------- view switch ---------- */
function showView(v){
  state.view=v;
  $('shadowView').classList.toggle('hidden',v!=='shadow');
  $('snapsView').classList.toggle('hidden',v!=='snaps');
  $('clipsView').classList.toggle('hidden',v!=='clips');
  $('viewShadowBtn').classList.toggle('on',v==='shadow');
  $('viewSnapsBtn').classList.toggle('on',v==='snaps');
  $('viewClipsBtn').classList.toggle('on',v==='clips');
  if(v==='clips')loadClips();
  else if(v==='snaps')loadSnapshots(false);
}
$('viewShadowBtn').onclick=function(){showView('shadow');};
$('viewSnapsBtn').onclick=function(){showView('snaps');};
$('viewClipsBtn').onclick=function(){showView('clips');};
$('refreshBtn').onclick=function(){if(state.view==='clips')loadClips();else if(state.view==='snaps')loadSnapshots(false);else refreshAll(false);};

/* ---------- shadow vault ---------- */
function refreshAll(silent){
  return api('/api/overview').then(function(ov){
    var prevRev=state.revision;
    state.overview=ov;
    renderStats(ov.stats);renderSources(ov.sources);renderFolders(ov.watched_folders||[]);renderEvents(ov.events||[]);renderSettings(ov.stats);
    state.revision=ov.stats.revision;
    if(!silent||!state.presets.length)loadPresets();
    if(!silent||!state.drives.length)loadDrives();
    if(!state.sourceId&&ov.sources&&ov.sources.length){selectSource(ov.sources[0].id);return;}
    if(state.sourceId){
      var s=null;for(var i=0;i<(ov.sources||[]).length;i++){if(ov.sources[i].id===state.sourceId){s=ov.sources[i];break;}}
      state.source=s;renderSourceHeader();
      if(prevRev!==state.revision||!silent)loadFiles(true);
    }
  }).catch(function(e){if(!isGone(e)&&!silent)console.warn(e);});
}
function renderStats(st){
  var items=[
    ['Source Data',fmtBytes(st.logical_source_bytes),Number(st.files_total||0).toLocaleString()+' files across '+st.sources+' source(s)','drive','paper'],
    ['Shadow Vault',fmtBytes(st.vault_bytes),st.unique_chunks.toLocaleString()+' unique chunks ('+fmtBytes(st.chunk_avg||65536)+' avg)','database','red'],
    ['Saved',fmtBytes(st.saved_bytes),(st.saved_percent||0)+'% vs source','savings','teal'],
    ['Stored Snapshots',Number(st.full_files||0).toLocaleString(),fmtBytes(st.full_bytes),'shield','teal'],
    ['Lazy Indexed',Number(st.indexed_files||0).toLocaleString(),fmtBytes(st.indexed_bytes)+' - 0 MB stored yet','layers','paper'],
    ['Versions',Number(st.versions||0).toLocaleString(),'snapshots kept','history','paper']
  ];
  $('stats').innerHTML=items.map(function(x){return '<div class=""stat""><div class=""tile '+x[4]+'"">'+ic(x[3])+'</div><div class=""txt""><div class=""k"">'+esc(x[0])+'</div><div class=""v"">'+esc(x[1])+'</div><div class=""s"">'+esc(x[2])+'</div></div></div>';}).join('');
  var tc=$('snapTabCount');if(tc){var vc=Number(st.versions||0);tc.textContent=vc.toLocaleString();tc.classList.toggle('hidden',vc<=0);}
  var total=Number(st.logical_source_bytes)||0,vault=Number(st.vault_bytes)||0,pct=Number(st.saved_percent)||0;
  $('savedBar').innerHTML='<div class=""tile gold"">'+ic('savings')+'</div><div><div class=""big"">'+esc(fmtBytes(total))+' Source &nbsp;&rarr;&nbsp; '+esc(fmtBytes(vault))+' Shadow Vault <span class=""chip teal"" style=""background:var(--teal-soft);border-color:var(--teal-line);color:var(--teal-dark)"">'+pct+'% saved</span></div><div class=""sub"">64 KB dedup chunks &middot; Saved '+esc(fmtBytes((Number(st.dedup_saved_bytes)||0)+(Number(st.compression_saved_bytes)||0)))+' &middot; Dedup '+(st.dedup_percent||0)+'% &middot; Compression '+(st.compression_percent||0)+'%'+(Number(st.pending_files||0)>0?' &middot; '+Number(st.pending_files).toLocaleString()+' pending':'')+'</div></div><div class=""progress"" title=""Vault vs Source""><i style=""width:'+(total>0?Math.max(1,Math.min(100,(vault/Math.max(1,total))*100)):0)+'%""></i></div>';
}
function sourceDistinctLabel(s,list){
  var lbl=String(s.label||s.id||'');
  if(s.type==='drive')return lbl;
  var root=String(s.root_path||'');
  var dup=0;(list||[]).forEach(function(x){if(x.type===s.type&&String(x.label||x.id)===lbl)dup++;});
  var isOne=/\\OneDrive\\/i.test(root);
  if(dup<2)return (isOne&&!/\(OneDrive\)/.test(lbl))?(lbl+' (OneDrive)'):lbl;
  var m=root.match(/^([A-Za-z]:)\\/);var q=isOne?'OneDrive':(m?m[1]:'');
  return q?(lbl+' ('+q+')'):lbl;
}
function sourceStatusChip(s){
  if(s.type==='drive')return s.connected?'<span class=""chip green""><i class=""dot live""></i>Online</span>':'<span class=""chip gray""><i class=""dot""></i>Offline</span>';
  var st=String(s.status||'');
  if(st==='watching')return '<span class=""chip green""><i class=""dot live""></i>Watching</span>';
  if(st==='paused')return '<span class=""chip gray"" title=""Watch stopped by user - saved snapshots are kept""><i class=""dot""></i>Paused</span>';
  return '<span class=""chip gray""><i class=""dot""></i>Offline</span>';
}
function renderSources(list){
  var el=$('sources');
  if(!list||!list.length){el.innerHTML='<div class=""empty"">'+ic('drive')+'No sources yet. Plug in a USB drive or add a watched folder.</div>';return;}
  el.innerHTML='';
  list.forEach(function(s){
    var d=document.createElement('div');d.className='src'+(s.id===state.sourceId?' on':'');
    var isDrive=s.type==='drive';
    var chips='';
    if(isDrive){chips='<span class=""chip green"">'+ic('shield')+'Full '+Number(s.full_files||0).toLocaleString()+'</span>';}
    else{
      if(Number(s.indexed_files||0)>0)chips+='<span class=""chip blue"" title=""Indexed in place on disk - 0 MB stored in the vault"">'+ic('layers')+'Indexed '+Number(s.indexed_files||0).toLocaleString()+' (0 MB)</span>';
      if(Number(s.full_files||0)>0)chips+='<span class=""chip green"" title=""Files with compressed snapshots stored in the vault"">'+ic('shield')+'Snapshots '+Number(s.full_files||0).toLocaleString()+'</span>';
      if(Number(s.indexed_files||0)===0&&Number(s.full_files||0)===0)chips+='<span class=""chip gray"">'+(s.status==='watching'?'Scanning...':'No files')+'</span>';
    }
    d.innerHTML='<div class=""tile sm '+(isDrive?'paper':'gold')+'"">'+ic(isDrive?'drive':'folder')+'</div><div class=""sbody""><div class=""name"" title=""'+esc(s.root_path||'')+'"">'+esc(sourceDistinctLabel(s,list))+'</div><div class=""path"">'+esc(s.root_path||'')+'</div>'+
      '<div class=""meta"">'+chips+
      (Number(s.pending_files||0)>0?'<span class=""chip amber"">'+ic('clock')+'Pending '+Number(s.pending_files||0).toLocaleString()+'</span>':'')+
      '<span class=""chip"">'+esc(fmtBytes(s.total_bytes))+'</span>'+sourceStatusChip(s)+'</div>'+
      '<div class=""src-acts""><button type=""button"" class=""pill-btn red"" data-src-remove=""'+esc(s.id)+'"" title=""Remove this source from the vault: stops watching it and removes its shadow tree + saved snapshots. Real files on disk are NOT touched."">'+ic('trash')+'Remove source</button></div></div>';
    d.onclick=function(){selectSource(s.id);};
    var rb=d.querySelector('[data-src-remove]');
    if(rb)rb.onclick=function(ev){if(ev&&ev.stopPropagation)ev.stopPropagation();removeSource(s.id);};
    el.appendChild(d);
  });
}
function removeSource(sourceId){
  var list=(state.overview&&state.overview.sources)||[],src=null;
  list.forEach(function(x){if(x.id===sourceId)src=x;});
  if(!src)return;
  var nm=sourceDistinctLabel(src,list);
  var isDrive=src.type==='drive';
  var msg='Remove source ""'+nm+'"" from the shadow vault?\n\n'+
    (isDrive?'The drive is no longer auto-shadowed (unplug and reconnect it to shadow it again).':(src.connected?'Its folder is no longer watched.':'Its watch entry is cleared.'))+
    ' Its shadow tree ('+Number(src.total_files||0).toLocaleString()+' file entries) and all saved snapshots of this source are removed, and unused chunks are freed.\n\nYour real files and folders on disk are NOT touched.';
  if(!confirm(msg))return;
  post('/api/sources/remove',{source:sourceId}).then(function(r){
    toast('Source removed - '+Number((r&&r.removed_entries)||0).toLocaleString()+' file entries, '+Number((r&&r.removed_snapshots)||0).toLocaleString()+' snapshot(s)'+((r&&r.freed_chunks)?', '+r.freed_chunks+' chunk(s) freed':''));
    if(state.sourceId===sourceId){
      state.sourceId=null;state.source=null;state.files=[];state.selectedFiles=new Set();renderSourceHeader();
      $('treeWrap').innerHTML='<div class=""empty"">'+ic('shield')+'Choose a source on the left to inspect its shadow tree.</div>';
    }
    if(snapState.sourceOpen===sourceId){
      snapState.sourceOpen='';snapState.activeId=0;snapState.compare=null;snapState.compareKey='';snapState.selected.clear();
      snapState.query='';snapState.kind='all';var sq=$('snapSearch');if(sq)sq.value='';
    }
    state.presets=[];
    refreshAll(false);
    loadSnapshots(true);
  }).catch(function(e){if(!isGone(e))toast('Remove source failed: '+e.message,true);});
}
function renderFolders(list){
  var el=$('folders');
  if(!list||!list.length){el.innerHTML='<div class=""note"">No watched folders yet. Pick a preset above or add a folder.</div>';return;}
  el.innerHTML='';
  list.forEach(function(p){
    var d=document.createElement('div');d.className='folder-item';
    d.innerHTML=ic('folder')+'<span class=""mono"">'+esc(p)+'</span>';
    var b=document.createElement('button');b.className='xbtn';b.title='Stop watching';b.innerHTML=ic('x','xs');
    b.onclick=function(){post('/api/folders/remove',{path:p}).then(function(){toast('Stopped watching folder');refreshAll(true);}).catch(function(e){if(!isGone(e))toast(e.message,true);});};
    d.appendChild(b);el.appendChild(d);
  });
}
function loadPresets(){
  return api('/api/presets').then(function(r){state.presets=(r&&r.presets)||[];renderPresets();}).catch(function(e){});
}
function presetDetails(p){
  if(p.details&&p.details.length)return p.details;
  return (p.paths||[]).map(function(x){return {path:x,exists:true,watching:!!p.watched,top_items:0};});
}
function renderPresets(){
  var el=$('presets');if(!el)return;
  var list=state.presets||[];
  if(!list.length){el.innerHTML='';return;}
  var html='<div class=""preset-lbl"">Presets &middot; exact location</div><div class=""preset-list"">';
  list.forEach(function(p){
    var det=presetDetails(p);
    var anyWatch=det.some(function(d){return d.watching;});
    var pathsHtml='';
    det.forEach(function(d){
      var pm=d.exists?('<span class=""pm ok"">Found &middot; '+Number(d.top_items||0).toLocaleString()+' items</span>'):'<span class=""pm bad"">Not found on this PC</span>';
      pathsHtml+='<div class=""preset-path""><span class=""pp"">'+esc(d.path)+'</span>'+pm+'</div>';
    });
    var firstPath=det.length?det[0].path:'';
    html+='<div class=""preset-card'+(anyWatch?' on':'')+'"" data-preset-card=""'+esc(p.key)+'"">'+
      '<div class=""pt"">'+ic(anyWatch?'check':'folder','xs')+'<b>'+esc(p.label)+'</b>'+
      '<span class=""pm '+(anyWatch?'ok':'')+'"">'+(anyWatch?'Watching':'Off')+'</span>'+
      '<span class=""acts"">'+
        (anyWatch?'<button type=""button"" class=""pbtn stop"" data-preset-act=""off"" data-preset-key=""'+esc(p.key)+'"">'+ic('x','xs')+'Stop</button>':'<button type=""button"" class=""pbtn on"" data-preset-act=""on"" data-preset-key=""'+esc(p.key)+'"">'+ic('plus','xs')+'Watch</button>')+
        '<button type=""button"" class=""pbtn"" data-preset-change=""'+esc(p.key)+'"" title=""Use a different exact folder for this preset"">Change</button>'+
      '</span></div>'+
      '<div class=""preset-paths"">'+pathsHtml+'</div>'+
      '<div class=""preset-edit hidden""><input type=""text"" class=""preset-input"" value=""'+esc(firstPath)+'"" placeholder=""Exact folder path"" aria-label=""Exact folder path for '+esc(p.label)+'""><button type=""button"" class=""pbtn on"" data-preset-set=""'+esc(p.key)+'"">Set &amp; Watch</button></div>'+
    '</div>';
  });
  html+='</div>';
  el.innerHTML=html;
}
$('presets').addEventListener('click',function(e){
  var act=e.target.closest('[data-preset-act]');
  if(act){
    var key=act.getAttribute('data-preset-key'),on=act.getAttribute('data-preset-act')==='on';
    act.disabled=true;
    post('/api/presets/toggle',{key:key,action:on?'on':'off'}).then(function(r){
      var paths=r.paths||[];
      toast((r.watched?'Watching ':'Stopped ')+(paths.length?paths.join(', '):key));loadPresets();refreshAll(true);
    }).catch(function(err){act.disabled=false;if(!isGone(err))toast(err.message,true);});
    return;
  }
  var chg=e.target.closest('[data-preset-change]');
  if(chg){
    var card=chg.closest('[data-preset-card]');if(!card)return;
    var ed=card.querySelector('.preset-edit');if(!ed)return;
    ed.classList.toggle('hidden');
    if(!ed.classList.contains('hidden')){var inp=ed.querySelector('.preset-input');if(inp){inp.focus();inp.select();}}
    return;
  }
  var setb=e.target.closest('[data-preset-set]');
  if(setb){
    var card2=setb.closest('[data-preset-card]');if(!card2)return;
    var inp2=card2.querySelector('.preset-input');var path=(inp2?inp2.value:'').trim();
    if(!path){toast('Enter the exact folder path first.',true);return;}
    setb.disabled=true;
    post('/api/presets/toggle',{key:setb.getAttribute('data-preset-set'),action:'on',path:path}).then(function(r){
      toast('Watching '+(r.paths&&r.paths[0]?r.paths[0]:path));loadPresets();refreshAll(true);
    }).catch(function(err){setb.disabled=false;if(!isGone(err))toast(err.message,true);});
  }
});
function renderSettings(st){
  if(!st)return;
  var vp=$('vaultPath');if(vp)vp.textContent=st.vault_path||'';
  var sel=$('retentionSel');
  if(sel&&document.activeElement!==sel){
    var rd=String(Number(st.retention_days)||0);
    if(!sel.querySelector('option[value=""'+rd+'""]'))rd='0';
    sel.value=rd;
  }
}
function loadDrives(){
  return api('/api/drives').then(function(r){
    state.drives=(r&&r.drives)||[];
    var sel=$('restoreDriveSel');if(!sel)return;
    var cur=sel.value;
    var html='<option value="""">USB drive: pick one...</option>';
    var drives=state.drives.slice().sort(function(a,b){var ar=a.type==='Removable'?0:1,br=b.type==='Removable'?0:1;return ar-br;});
    drives.forEach(function(d){
      var root=d.root||'';
      var target=d.type==='Removable'?(root+'VexelRestore'):(root+'VexelVaultRestore');
      var label=(d.label?d.label+' ':'')+root+' ('+fmtBytes(d.free_bytes)+' free)';
      html+='<option value=""'+esc(target)+'"">'+esc(label)+'</option>';
    });
    sel.innerHTML=html;
    if(cur){for(var i=0;i<sel.options.length;i++){if(sel.options[i].value===cur){sel.selectedIndex=i;break;}}}
  }).catch(function(e){});
}
$('restoreDriveSel').addEventListener('change',function(){
  var v=this.value;if(!v)return;
  $('restoreTarget').value=v;
  this.selectedIndex=0;
  toast('Restore target set to '+v);
});
$('retentionSel').addEventListener('change',function(){
  var v=Number(this.value)||0;
  post('/api/settings',{retention_days:v}).then(function(){
    toast(v===0?'Auto-prune off - drive snapshots are kept forever':'Old USB snapshots auto-prune after '+v+' days - the file tree stays forever');
    refreshAll(true);
  }).catch(function(e){if(!isGone(e))toast(e.message,true);refreshAll(true);});
});
$('pruneNowBtn').onclick=function(){
  var btn=this;btn.disabled=true;
  post('/api/prune',{}).then(function(){toast('Cleanup finished - unreferenced chunks freed');refreshAll(true);}).catch(function(e){if(!isGone(e))toast(e.message,true);}).then(function(){btn.disabled=false;});
};
$('moveVaultBtn').onclick=function(){
  var p=$('vaultMovePath').value.trim();if(!p){toast('Enter a folder path such as D:\\VexelVault',true);return;}
  if(!confirm('Move the entire shadow vault to:\n'+p+'\n\nThe vault (chunks, index, clips, activity) moves there and future snapshots are stored on that drive.'))return;
  var btn=this;btn.disabled=true;var old=btn.innerHTML;btn.innerHTML=ic('refresh','xs')+'Moving...';
  post('/api/settings/move-vault',{path:p}).then(function(r){
    $('vaultMovePath').value='';
    toast('Vault moved to '+(r.vault_path||p)+' ('+Number(r.moved_files||0).toLocaleString()+' files, '+fmtBytes(r.moved_bytes)+')');
    refreshAll(false);
  }).catch(function(e){if(!isGone(e))toast('Could not move vault: '+e.message,true);refreshAll(true);}).then(function(){btn.disabled=false;btn.innerHTML=old;});
};
function evTone(kind){
  if(kind==='deleted'||kind==='error')return 'var(--accent)';
  if(kind==='snapshot')return 'var(--teal)';
  if(kind==='restore')return 'var(--teal)';
  if(kind==='watch-added'||kind==='watch-removed')return 'var(--gold)';
  return 'var(--ink)';
}
function renderEvents(ev){
  var el=$('events');
  if(!ev||!ev.length){el.innerHTML='<div class=""note"">No activity yet.</div>';return;}
  el.innerHTML=ev.slice(0,7).map(function(e){return '<div class=""ev""><i class=""dot"" style=""background:'+evTone(e.kind)+'""></i><div><b>'+esc(e.kind)+'</b> <span class=""muted"">'+esc(fmtTime(e.ts))+'</span><small>'+esc(e.detail)+'</small></div></div>';}).join('');
}
$('allActivityBtn').onclick=openActivity;
function openActivity(){
  api('/api/events').then(function(r){
    var evs=r.events||[];
    window.__activity = evs; window.__actSel = new Set();
    var rows=evs.slice().reverse().map(function(e){
      return '<label class=""act-row"" data-act-id=""'+e.id+'""><input type=""checkbox"" class=""chk"" data-act-chk=""'+e.id+'""><span class=""abody""><b>'+esc(e.kind)+'</b><small>'+esc(e.detail)+'</small><time>'+esc(fmtTime(e.ts))+'</time></span></label>';
    }).join('');
    showModal('All activity','activity',''
      +'<div class=""modal-bulk""><label class=""chklbl""><input type=""checkbox"" class=""chk"" id=""actSelectAll"">Select all</label><span class=""cnt"" id=""actCount"">0 selected</span><span class=""sep"" style=""flex:1""></span><button class=""btn sm danger"" id=""actClearSel"" disabled>'+ic('trash','xs')+'Clear selected</button><button class=""btn sm"" id=""actClearAll"" '+(evs.length?'':'disabled')+'>'+ic('trash','xs')+'Clear all</button></div>'
      +'<div id=""actList"">'+(rows||'<div class=""empty"">'+ic('activity')+'No activity recorded yet.</div>')+'</div>');
    bindActivity();
  }).catch(function(e){if(!isGone(e))toast('Could not load activity: '+e.message,true);});
}
function actUpdate(){
  var sel=window.__actSel||new Set();var cnt=sel.size;
  var el=$('actCount');if(el)el.innerHTML='<b>'+cnt+'</b> selected';
  var cs=$('actClearSel');if(cs)cs.disabled=cnt===0;
  var all=$('actSelectAll');
  if(all){all.checked=cnt>0&&cnt===(window.__activity||[]).length;all.indeterminate=cnt>0&&cnt<(window.__activity||[]).length;}
  document.querySelectorAll('#actList .act-row').forEach(function(r){var id=Number(r.getAttribute('data-act-id'));r.classList.toggle('picked',sel.has(id));var c=r.querySelector('input');if(c)c.checked=sel.has(id);});
}
function bindActivity(){
  var sel=window.__actSel;actUpdate();
  var all=$('actSelectAll');
  if(all)all.onchange=function(){sel.clear();if(all.checked){ (window.__activity||[]).forEach(function(e){sel.add(e.id);}); }actUpdate();};
  var list=$('actList');
  if(list)list.addEventListener('change',function(e){var c=e.target.closest('[data-act-chk]');if(!c)return;var id=Number(c.getAttribute('data-act-chk'));if(c.checked)sel.add(id);else sel.delete(id);actUpdate();});
  var cs=$('actClearSel');
  if(cs)cs.onclick=function(){var ids=Array.from(sel);if(!ids.length)return;if(!confirm('Clear '+ids.length+' selected activity entr'+(ids.length===1?'y':'ies')+'?'))return;post('/api/events/delete',{ids:ids.join(',')}).then(function(r){toast('Cleared '+r.removed+' entr'+(r.removed===1?'y':'ies'));openActivity();refreshAll(true);}).catch(function(e){toast(e.message,true);});};
  var ca=$('actClearAll');
  if(ca)ca.onclick=function(){if(!confirm('Clear the entire activity log?'))return;post('/api/events/delete',{all:'1'}).then(function(r){toast('Activity log cleared');openActivity();refreshAll(true);}).catch(function(e){toast(e.message,true);});};
}
function selectSource(id){
  state.sourceId=id;state.collapsed=new Set();state.query='';$('search').value='';state.selectedFiles=new Set();
  var list=(state.overview&&state.overview.sources)||[],s=null;
  for(var i=0;i<list.length;i++){if(list[i].id===id){s=list[i];break;}}
  state.source=s||null;renderSources(list);renderSourceHeader();
  var safe=String((s&&s.label)||'shadow').replace(/[^A-Za-z0-9._-]+/g,'_');
  $('restoreTarget').value='C:\\VexelShadowRestore\\'+safe;
  loadFiles(false);
}
function renderSourceHeader(){
  var s=state.source;
  $('restoreBtn').disabled=!s;
  var rmb=$('removeSourceBtn');if(rmb)rmb.style.display=s?'':'none';
  if(!s){$('srcTitle').textContent='Select a shadow source';$('srcSub').textContent='';$('srcBadges').innerHTML='';$('restoreBtnText').textContent='Restore to Folder';return;}
  var isDrive=s.type==='drive';
  $('srcTitle').innerHTML='<span class=""tile sm '+(isDrive?'paper':'gold')+'"">'+ic(isDrive?'drive':'folder')+'</span>'+esc(s.label||s.id);
  $('srcSub').textContent=(s.root_path||'')+' - '+Number(s.total_files||0).toLocaleString()+' files'+(isDrive?'':' (incl. subfolders)')+' - '+fmtBytes(s.total_bytes)+(s.scan_seconds?' - scanned in '+Number(s.scan_seconds).toFixed(2)+'s':'');
  var badges='';
  if(isDrive){badges+='<span class=""chip green"">'+ic('shield')+'Full '+Number(s.full_files||0).toLocaleString()+'</span> ';}
  else{
    if(Number(s.indexed_files||0)>0)badges+='<span class=""chip blue"" title=""Tracked in place on disk - uses 0 MB in the vault until changed or deleted"">'+ic('layers')+'Indexed (0 MB) '+Number(s.indexed_files||0).toLocaleString()+'</span> ';
    if(Number(s.full_files||0)>0)badges+='<span class=""chip green"">'+ic('shield')+'Snapshots '+Number(s.full_files||0).toLocaleString()+'</span> ';
  }
  if(Number(s.pending_files||0)>0)badges+='<span class=""chip amber"" title=""Files currently queued for snapshot or retrying after an error"">'+ic('clock')+'Pending '+Number(s.pending_files||0).toLocaleString()+'</span> ';
  badges+='<span class=""chip '+(s.connected?'green':'gray')+'""><i class=""dot""></i>'+esc(s.status||'')+'</span>';
  $('srcBadges').innerHTML=badges;
  $('restoreBtnText').textContent=isDrive?'Restore Drive to USB / Folder':'Restore Snapshotted Files';
  $('restoreTarget').placeholder=isDrive?'Restore to folder or USB (e.g. E:\\VexelRestore)':'Restore target folder (e.g. C:\\VexelShadowRestore)';
}
function loadFiles(quiet){
  if(!state.sourceId)return Promise.resolve();
  if(!quiet)$('treeWrap').innerHTML='<div class=""empty"">'+ic('refresh')+'Loading shadow tree...</div>';
  return api('/api/files?source='+encodeURIComponent(state.sourceId)).then(function(data){
    state.files=data.items||[];
    var alive={};state.files.forEach(function(f){alive[f.rel_path]=true;});
    Array.from(state.selectedFiles).forEach(function(r){if(!alive[r])state.selectedFiles.delete(r);});
    renderTree();
  }).catch(function(e){if(!isGone(e))$('treeWrap').innerHTML='<div class=""empty"">'+ic('alert')+'Could not load files: '+esc(e.message)+'</div>';});
}
function matchesFilter(it){
  var f=state.filter;
  if(f==='full')return !it.is_dir&&it.mode==='full'&&!it.deleted;
  if(f==='indexed')return !it.is_dir&&it.mode==='indexed'&&!it.deleted;
  if(f==='pending')return !it.is_dir&&!it.deleted&&it.mode==='pending';
  if(f==='deleted')return !it.is_dir&&it.deleted===true;
  return true;
}
function buildTree(items){
  var root={name:'',path:'',children:new Map(),item:null,isDir:true};
  items.forEach(function(it){
    var parts=String(it.rel_path||'').split('/').filter(Boolean),node=root,acc='';
    for(var i=0;i<parts.length;i++){
      var p=parts[i];acc=acc?acc+'/'+p:p;
      var ch=node.children.get(p),last=i===parts.length-1;
      if(!ch){ch={name:p,path:acc,children:new Map(),item:last?it:null,isDir:last?!!it.is_dir:true};node.children.set(p,ch);}
      else if(last&&it.is_dir){ch.isDir=true;ch.item=it;}
      node=ch;
    }
  });
  function sortRec(n){
    n.children=new Map(Array.from(n.children.entries()).sort(function(a,b){var A=a[1],B=b[1];if(A.isDir!==B.isDir)return A.isDir?-1:1;return a[0].localeCompare(b[0],undefined,{numeric:true,sensitivity:'base'});}));
    n.children.forEach(sortRec);
  }
  sortRec(root);return root;
}
function fileKindClass(name){
  var m=String(name||'').toLowerCase().match(/\.([a-z0-9]+)$/);var e=m?m[1]:'';
  if(['jpg','jpeg','png','gif','bmp','webp','tif','tiff','svg','heic'].indexOf(e)>=0)return 'img';
  if(['mp4','mkv','mov','avi','wmv','webm','mp3','wav','flac','iso','img','vhd','vhdx'].indexOf(e)>=0)return 'media';
  if(['py','js','ts','tsx','jsx','html','css','json','cs','java','c','cpp','h','go','rs','rb','php','sh','bat','ps1','sql','xml','yml','yaml'].indexOf(e)>=0)return 'code';
  if(['pdf','doc','docx','xls','xlsx','ppt','pptx','txt','md','csv','rtf','odt'].indexOf(e)>=0)return 'doc';
  return '';
}
function fileRowHtml(it,depth,trailing,flat){
  var isDir=!!it.is_dir,isDel=!isDir&&it.deleted===true;
  var picked=!isDir&&state.selectedFiles.has(it.rel_path);
  var kc=isDir?'folder':(isDel?'del':(it.mode==='pending'?'pend':(fileKindClass(it.name)||(it.mode==='full'?'full':'idx'))));
  var ico=isDir?ic('folder'):esc(extBadge(it.name));
  var badge='';
  if(isDir){
    var dc=(state.dirCounts&&typeof state.dirCounts[it.rel_path]==='number')?state.dirCounts[it.rel_path]:0;
    badge='<span class=""chip gray"" title=""Live files inside this folder and all its subfolders"">'+ic('folder')+dc.toLocaleString()+' file'+(dc===1?'':'s')+'</span>';
  }else if(isDel){
    badge='<span class=""chip red"" title=""Deleted from disk - stored content is ready to restore or download""><i class=""dot""></i>Deleted</span>';
  }else if(it.mode==='full'){
    badge='<span class=""chip green"">'+ic('shield')+'Full Shadow</span>';
  }else if(it.mode==='indexed'){
    badge='<span class=""chip blue"" title=""Tracked in place on disk - uses 0 MB in the vault. Content is captured on overwrite/delete from the RAM safety buffer or Recycle Bin."">'+ic('layers')+'Indexed (0 MB)</span>';
  }else{
    badge='<span class=""chip amber"" title=""'+esc(it.error?('Retrying: '+it.error):'Queued for snapshot')+'""><i class=""dot""></i>Pending</span>';
  }
  var chk=isDir?'<span style=""display:inline-block;width:16px""></span>':'<input type=""checkbox"" class=""chk"" data-file-chk=""1"" data-rel=""'+esc(it.rel_path)+'""'+(picked?' checked':'')+' aria-label=""Select file"">';
  var actions='';
  if(!isDir){
    if(isDel){
      actions+='<button class=""pill-btn green"" data-restore=""1"" data-source=""'+esc(state.sourceId)+'"" data-rel=""'+esc(it.rel_path)+'"">'+ic('restore')+'Restore</button>';
      actions+='<a class=""pill-btn"" href=""/api/download?version='+it.version_id+'"" title=""Download the stored deleted file"">'+ic('download')+'Download</a>';
      if(Number(it.versions_count||0)>=1)actions+='<button class=""pill-btn blue"" data-versions=""1"" data-source=""'+esc(state.sourceId)+'"" data-rel=""'+esc(it.rel_path)+'"">'+ic('history')+'v'+Number(it.versions_count||0)+'</button>';
      actions+='<button class=""pill-btn red"" data-purge=""1"" data-source=""'+esc(state.sourceId)+'"" data-rel=""'+esc(it.rel_path)+'"" title=""Permanently delete this entry from the vault (cannot be undone)"">'+ic('trash')+'Delete forever</button>';
    }else{
      if(it.version_id>0)actions+='<a class=""pill-btn green"" href=""/api/download?version='+it.version_id+'"" title=""Download stored snapshot"">'+ic('download')+'Download</a>';
      if(Number(it.versions_count||0)>=2)actions+='<button class=""pill-btn blue"" data-diff=""1"" data-source=""'+esc(state.sourceId)+'"" data-rel=""'+esc(it.rel_path)+'"" title=""Side-by-side diff of the stored versions"">'+ic('git')+'Diff</button>';
      if(Number(it.versions_count||0)>1||(Number(it.versions_count||0)>=1&&it.mode!=='full'))actions+='<button class=""pill-btn"" data-versions=""1"" data-source=""'+esc(state.sourceId)+'"" data-rel=""'+esc(it.rel_path)+'"">'+ic('history')+'v'+Number(it.versions_count||0)+'</button>';
    }
  }
  var pathBit=(flat&&!isDir&&it.rel_path&&it.rel_path!==it.name)?'<span class=""pth mono"" title=""'+esc(it.rel_path)+'"">'+esc(it.rel_path)+'</span>':'';
  return '<td class=""chkcell"">'+chk+'</td><td><div class=""name-cell"" style=""padding-left:'+(depth*16)+'px"">'+trailing+'<span class=""ico '+kc+'"">'+ico+'</span><span class=""nm"" title=""'+esc(it.rel_path)+'"">'+esc(it.name)+'</span>'+pathBit+'</div></td>'+
    '<td class=""size"">'+(isDir?'':esc(fmtBytes(it.size)))+'</td><td class=""muted hide-sm"">'+(isDir?'':esc(fmtTime(it.mtime)))+'</td><td>'+badge+'</td><td><div class=""row-actions"">'+actions+'</div></td>';
}
function updateFileBulk(){
  var vis=state.visibleFiles||[];var n=0;vis.forEach(function(r){if(state.selectedFiles.has(r))n++;});
  var cnt=state.selectedFiles.size;
  $('fileSelCount').innerHTML='<b>'+cnt+'</b> selected';
  $('restoreSelBtn').disabled=cnt===0;
  $('restoreSelBtn').innerHTML=ic('restore','xs')+'Restore selected'+(cnt>0?' ('+cnt+')':'');
  var purge=$('purgeSelBtn');
  if(purge){purge.style.display=state.filter==='deleted'?'':'none';purge.disabled=cnt===0;purge.innerHTML=ic('trash','xs')+'Delete selected'+(cnt>0?' ('+cnt+')':'');}
  $('clearFileSelBtn').disabled=cnt===0;
  var all=$('fileSelectAll');
  all.checked=vis.length>0&&n===vis.length;
  all.indeterminate=n>0&&n<vis.length;
  all.disabled=vis.length===0;
}
function allFolderPaths(){
  var s={};
  (state.files||[]).forEach(function(it){
    var parts=String(it.rel_path||'').split('/').filter(Boolean),acc='';
    var n=it.is_dir?parts.length:parts.length-1;
    for(var i=0;i<n;i++){acc=acc?acc+'/'+parts[i]:parts[i];s[acc]=true;}
  });
  return Object.keys(s);
}
function renderTree(){
  var wrap=$('treeWrap'),items=state.files||[];
  var q=state.query.trim().toLowerCase(),f=state.filter;
  var delCount=0,fullCount=0,idxCount=0,pendCount=0;
  var dirCounts={};
  items.forEach(function(it){
    if(it.is_dir){
      if(!it.deleted){
        var parts=String(it.rel_path||'').split('/').filter(Boolean);
        // folder self entry does not add to file count
      }
      return;
    }
    if(it.deleted){delCount++;return;}
    if(it.mode==='full')fullCount++;else if(it.mode==='indexed')idxCount++;else if(it.mode==='pending')pendCount++;
    var p=String(it.rel_path||'').split('/'),acc='';
    for(var i=0;i<p.length-1;i++){acc=acc?acc+'/'+p[i]:p[i];dirCounts[acc]=(dirCounts[acc]||0)+1;}
  });
  state.dirCounts=dirCounts;
  $('tabFull').innerHTML=ic('shield','xs')+'Full Shadow'+(fullCount>0?' ('+fullCount.toLocaleString()+')':'');
  $('tabIndexed').innerHTML=ic('layers','xs')+'Indexed (0 MB)'+(idxCount>0?' ('+idxCount.toLocaleString()+')':'');
  $('tabPending').innerHTML=ic('clock','xs')+'Pending'+(pendCount>0?' ('+pendCount.toLocaleString()+')':'');
  $('tabDeleted').innerHTML=ic('trash','xs')+'Deleted'+(delCount>0?' ('+delCount+')':'');
  $('restoreBtn').style.display=(f==='deleted')?'none':'';
  $('restoreDeletedBtn').style.display=(f==='deleted')?'':'none';
  $('restoreDeletedBtn').disabled=(delCount===0);
  $('restoreDeletedBtn').title=delCount+' deleted file'+(delCount===1?'':'s')+' ready to restore from stored vault content';
  $('purgeDeletedBtn').style.display=(f==='deleted')?'':'none';
  $('purgeDeletedBtn').disabled=(delCount===0);
  $('expandAllBtn').style.display=(f==='all'&&!q)?'':'none';
  $('collapseAllBtn').style.display=(f==='all'&&!q)?'':'none';
  var head='<table class=""tree""><thead><tr><th class=""chkcell""></th><th>Name / Shadow Tree</th><th style=""width:88px"">Size</th><th class=""hide-sm"" style=""width:150px"">Modified</th><th style=""width:175px"">Shadow Status</th><th style=""width:310px""></th></tr></thead><tbody>';
  var rowsHtml='';state.visibleFiles=[];
  if(f!=='all'||q){
    var list=items.filter(function(it){return !it.is_dir&&matchesFilter(it)&&(!q||String(it.rel_path||'').toLowerCase().indexOf(q)>=0);});
    if(!list.length){
      var emptyMsg='No files match the current filter.';
      if(!q&&f==='deleted')emptyMsg='No deleted files in this source.';
      else if(!q&&f==='pending')emptyMsg='Nothing is pending. Indexed (0 MB) files are tracked in place on disk and are not pending.';
      else if(!q&&f==='indexed')emptyMsg='No 0 MB-indexed files (all live files have stored snapshots).';
      else if(!q&&f==='full')emptyMsg='No files have stored full snapshots yet. Watched-folder files start as Indexed (0 MB) until changed or snapshotted manually.';
      wrap.innerHTML='<div class=""empty"">'+ic(f==='deleted'?'trash':'search')+esc(emptyMsg)+'</div>';updateFileBulk();return;
    }
    var banner='';
    var shown=list.slice(0,800);
    state.visibleFiles=shown.map(function(x){return x.rel_path;});
    rowsHtml=shown.map(function(it){var picked=state.selectedFiles.has(it.rel_path);return '<tr'+(picked?' class=""picked""':'')+'>'+fileRowHtml(it,0,'',true)+'</tr>';}).join('');
    if(list.length>800)rowsHtml+='<tr><td colspan=""6"" class=""note"" style=""text-align:center;padding:10px"">Showing first 800 of '+list.length.toLocaleString()+' matches - use search to narrow down.</td></tr>';
    wrap.innerHTML=banner+head+rowsHtml+'</tbody></table>';updateFileBulk();return;
  }
  var treeItems=items.filter(function(it){return it.is_dir||it.deleted!==true;});
  if(!treeItems.length){wrap.innerHTML='<div class=""empty"">'+ic('folder')+'This source has no entries yet.</div>';updateFileBulk();return;}
  var root=buildTree(treeItems),rows=[],truncated=false;
  function walk(node,depth){
    if(truncated)return;
    node.children.forEach(function(ch){
      if(truncated)return;
      if(rows.length>=6000){truncated=true;return;}
      if(ch.isDir){
        var it=ch.item||{name:ch.name,rel_path:ch.path,is_dir:true,mode:'dir'};
        var exp=!state.collapsed.has(ch.path);
        var twist='<button class=""twisty"" data-path=""'+esc(ch.path)+'"" title=""'+(exp?'Collapse folder':'Expand folder')+'"" style=""transform:rotate('+(exp?90:0)+'deg)"">'+ic('chevron')+'</button>';
        rows.push('<tr class=""folder-row"" data-folder=""'+esc(ch.path)+'"">'+fileRowHtml(it,depth,twist,false)+'</tr>');
        if(exp)walk(ch,depth+1);
      }else if(ch.item){
        state.visibleFiles.push(ch.item.rel_path);
        var picked=state.selectedFiles.has(ch.item.rel_path);
        rows.push('<tr'+(picked?' class=""picked""':'')+'>'+fileRowHtml(ch.item,depth,'<span style=""width:20px;display:inline-block""></span>',false)+'</tr>');
      }
    });
  }
  walk(root,0);
  if(truncated)rows.push('<tr><td colspan=""6"" class=""note"" style=""text-align:center;padding:10px"">Large tree: showing the first 6,000 rows. Use search to find deeper items, or collapse folders.</td></tr>');
  wrap.innerHTML=head+rows.join('')+'</tbody></table>';
  updateFileBulk();
}
$('expandAllBtn').onclick=function(){state.collapsed=new Set();renderTree();};
$('collapseAllBtn').onclick=function(){state.collapsed=new Set(allFolderPaths());renderTree();};
$('treeWrap').addEventListener('click',function(e){
  var pg=e.target.closest('[data-purge]');
  if(pg){purgeFiles([pg.getAttribute('data-rel')]);return;}
  var rs=e.target.closest('[data-restore]');
  if(rs){restoreFile(rs.getAttribute('data-source'),rs.getAttribute('data-rel'));return;}
  var df=e.target.closest('[data-diff]');
  if(df){openVersions(df.getAttribute('data-source'),df.getAttribute('data-rel'),true);return;}
  var vb=e.target.closest('[data-versions]');
  if(vb){openVersions(vb.getAttribute('data-source'),vb.getAttribute('data-rel'));return;}
  var tw=e.target.closest('.twisty');
  if(tw){var p=tw.getAttribute('data-path');if(state.collapsed.has(p))state.collapsed.delete(p);else state.collapsed.add(p);renderTree();return;}
  var fr=e.target.closest('tr.folder-row');
  if(fr&&!e.target.closest('input')&&!e.target.closest('a')){var fp=fr.getAttribute('data-folder');if(state.collapsed.has(fp))state.collapsed.delete(fp);else state.collapsed.add(fp);renderTree();return;}
  var row=e.target.closest('tr');
  var chk=e.target.closest('input[data-file-chk]');
  if(chk){var rel=chk.getAttribute('data-rel');if(chk.checked)state.selectedFiles.add(rel);else state.selectedFiles.delete(rel);if(row)row.classList.toggle('picked',chk.checked);updateFileBulk();return;}
});
$('fileSelectAll').addEventListener('change',function(){
  var vis=state.visibleFiles||[];var all=this.checked;
  vis.forEach(function(r){if(all)state.selectedFiles.add(r);else state.selectedFiles.delete(r);});
  renderTree();
});
$('clearFileSelBtn').onclick=function(){state.selectedFiles.clear();renderTree();};
$('restoreSelBtn').onclick=function(){
  if(!state.sourceId||!state.selectedFiles.size)return;
  var rels=Array.from(state.selectedFiles);
  var btn=$('restoreSelBtn');btn.disabled=true;var old=btn.innerHTML;btn.innerHTML=ic('refresh','xs')+'Restoring...';
  post('/api/restore-many',{source:state.sourceId,rels:rels.join('\n')}).then(function(r){
    var msg='Restored '+r.restored+' of '+rels.length+' selected file(s) ('+fmtBytes(r.restored_bytes)+')';
    if(r.fallback)msg+=' - '+r.fallback+' went to the restore folder (original root offline)';
    if(r.failed)msg+=' - '+r.failed+' failed';
    $('restoreNote').textContent=msg;toast('Restored '+r.restored+' selected file(s)');
    state.selectedFiles.clear();
    refreshAll(true);
  }).catch(function(e){toast('Restore selected failed: '+e.message,true);}).then(function(){btn.innerHTML=old;updateFileBulk();});
};
function purgeFiles(rels){
  if(!state.sourceId||!rels||!rels.length)return;
  if(!confirm('Permanently delete '+rels.length+' deleted file'+(rels.length===1?'':'s')+' from the vault?\n\nStored versions and chunks unique to '+(rels.length===1?'it':'them')+' are freed. This cannot be undone.'))return;
  post('/api/purge',{source:state.sourceId,rels:rels.join('\n')}).then(function(r){
    var msg='Permanently removed '+r.removed_entries+' entr'+(r.removed_entries===1?'y':'ies')+' ('+r.removed_versions+' version(s), '+r.freed_chunks+' chunk(s) freed)';
    $('restoreNote').textContent=msg;toast(msg);
    rels.forEach(function(x){state.selectedFiles.delete(x);});
    refreshAll(true);
  }).catch(function(e){if(!isGone(e))toast('Delete failed: '+e.message,true);});
}
$('purgeSelBtn').onclick=function(){
  if(!state.sourceId||!state.selectedFiles.size)return;
  purgeFiles(Array.from(state.selectedFiles));
};
$('purgeDeletedBtn').onclick=function(){
  if(!state.sourceId)return;
  var delCount=(state.files||[]).filter(function(it){return !it.is_dir&&it.deleted===true;}).length;
  if(!delCount)return;
  if(!confirm('Permanently delete all '+delCount+' deleted file'+(delCount===1?'':'s')+' in this source from the vault?\n\nStored versions and chunks unique to them are freed. Live files are not touched. This cannot be undone.'))return;
  post('/api/purge',{source:state.sourceId,all:'1'}).then(function(r){
    var msg='Permanently removed '+r.removed_entries+' deleted entr'+(r.removed_entries===1?'y':'ies')+' ('+r.removed_versions+' version(s), '+r.freed_chunks+' chunk(s) freed)';
    $('restoreNote').textContent=msg;toast(msg);state.selectedFiles.clear();refreshAll(true);
  }).catch(function(e){if(!isGone(e))toast('Delete failed: '+e.message,true);});
};
function restoreFile(source,rel){
  post('/api/restore-file',{source:source,rel:rel}).then(function(r){
    $('restoreNote').textContent='Restored '+rel+' -> '+r.path+(r.original?' (original location)':' (restore folder - original root is offline)');
    toast('Restored '+rel);
    refreshAll(true);
  }).catch(function(e){$('restoreNote').textContent='Restore failed: '+e.message;toast('Restore failed: '+e.message,true);});
}
$('restoreDeletedBtn').onclick=function(){
  if(!state.sourceId)return;
  var n=(state.files||[]).filter(function(it){return !it.is_dir&&it.deleted===true;}).length;
  if(!confirm('Restore all '+n+' deleted file'+(n===1?'':'s')+' in this source to their original paths?'))return;
  post('/api/restore-deleted',{source:state.sourceId}).then(function(r){
    var msg='Restored '+r.restored+' deleted file(s) ('+fmtBytes(r.restored_bytes)+')';
    if(r.fallback)msg+=' - '+r.fallback+' went to the restore folder (original root offline)';
    if(r.failed)msg+=' - '+r.failed+' failed';
    $('restoreNote').textContent=msg;toast('Restored '+r.restored+' deleted file(s)');
    refreshAll(true);
  }).catch(function(e){$('restoreNote').textContent='Restore deleted failed: '+e.message;toast(e.message,true);});
};
$('tabs').addEventListener('click',function(e){
  var b=e.target.closest('button[data-mode]');if(!b)return;
  state.filter=b.getAttribute('data-mode');
  state.selectedFiles.clear();
  Array.prototype.forEach.call($('tabs').children,function(x){x.classList.toggle('on',x===b);});
  renderTree();
});
var searchTimer=0;
$('search').addEventListener('input',function(){clearTimeout(searchTimer);searchTimer=setTimeout(function(){state.query=$('search').value;renderTree();},160);});
$('loadFilesBtn').onclick=function(){loadFiles(false);refreshAll(true);};
$('removeSourceBtn').onclick=function(){if(state.sourceId)removeSource(state.sourceId);};
$('restoreBtn').onclick=function(){
  if(!state.sourceId)return;
  var target=$('restoreTarget').value.trim();if(!target){toast('Enter a restore target folder.',true);return;}
  var btn=$('restoreBtn');btn.disabled=true;var old=btn.innerHTML;btn.innerHTML=ic('refresh','xs')+'Restoring...';
  post('/api/restore',{source:state.sourceId,target_dir:target}).then(function(r){
    var msg='Restored '+r.restored+' files ('+fmtBytes(r.restored_bytes)+') to '+r.target_dir+' - '+Number(r.verified||0)+' verified with SHA-256';
    if(r.verify_failed)msg+=' - '+r.verify_failed+' checksum mismatch';
    if(r.failed)msg+=' - '+r.failed+' failed';
    $('restoreNote').textContent=msg;toast('Restored '+r.restored+' files - '+Number(r.verified||0)+' SHA-256 verified');
  }).catch(function(e){if(isGone(e))return;$('restoreNote').textContent='Restore failed: '+e.message;toast('Restore failed: '+e.message,true);}).then(function(){btn.disabled=false;btn.innerHTML=old;refreshAll(true);});
};
$('addFolderBtn').onclick=function(){
  var p=$('folderPath').value.trim();if(!p)return;
  post('/api/folders/add',{path:p}).then(function(r){$('folderPath').value='';toast('Watching '+(r.path||'folder')+' and all subfolders recursively (0 MB lazy)');refreshAll(true);}).catch(function(e){$('restoreNote').textContent='Could not watch folder: '+e.message;toast(e.message,true);});
};
function closeModal(){$('modalBack').classList.add('hidden');$('modal').innerHTML='';state.modalOpen=false;window.__activity=null;window.__actSel=null;window.__diffCtx=null;}
$('modalBack').addEventListener('click',function(e){if(e.target===$('modalBack'))closeModal();});
function showModal(title,iconName,html){$('modal').innerHTML='<div class=""modal-head""><h3>'+ic(iconName||'history')+esc(title)+'</h3><button class=""btn sm"" onclick=""closeModal()"">'+ic('x','xs')+'Close</button></div>'+html;$('modalBack').classList.remove('hidden');state.modalOpen=true;}
function openVersions(source,rel,autoDiff){
  api('/api/versions?source='+encodeURIComponent(source)+'&rel='+encodeURIComponent(rel)).then(function(r){
    var vs=r.versions||[];
    var opts=vs.map(function(v){return '<option value=""'+v.id+'"">v'+v.version_no+' - '+esc(fmtTime(v.created_at))+' - '+esc(fmtBytes(v.size))+'</option>';}).join('');
    var rows=vs.slice().reverse().map(function(v){
      var isLatest=vs.length>0&&v.id===vs[vs.length-1].id;
      return '<div class=""ver-row""><span class=""chip '+(isLatest?'green':'gray')+'"">'+ic(isLatest?'shield':'history')+(isLatest?'Current':'Prior')+'</span><b>v'+esc(v.version_no)+'</b><span class=""muted"">'+esc(fmtTime(v.created_at))+'</span><span>'+esc(fmtBytes(v.size))+'</span><span class=""muted"">'+esc(v.reason||'')+'</span><span style=""margin-left:auto;display:flex;gap:5px;flex-wrap:wrap""><button type=""button"" class=""pill-btn blue"" data-live-cmp=""'+v.id+'"" title=""Compare this old snapshot side by side with the live file on disk now"">'+ic('git')+'Old vs Live</button><a class=""pill-btn green"" href=""/api/download?version='+v.id+'"">'+ic('download')+'Download</a></span></div>';
    }).join('');
    var diffBlock='';
    if(vs.length>=2){
      window.__diffCtx={source:source,rel:rel,defA:vs[vs.length-2].id,defB:vs[vs.length-1].id};
      diffBlock='<div class=""diff-tools""><span class=""set-lbl"" style=""margin-right:2px"">Side-by-side diff</span><select id=""diffA"" title=""Prior version"">'+opts+'</select><span class=""muted"" style=""font-weight:700"">vs</span><select id=""diffB"" title=""Newer version"">'+opts+'</select><button class=""btn sm primary"" id=""diffGo"">'+ic('git','xs')+'Compare</button></div><div id=""diffOut""></div>';
    }else{
      window.__diffCtx=null;
      diffBlock='<div class=""note"" style=""margin-bottom:12px;padding:9px 11px;border:1px dashed var(--line);border-radius:11px;background:var(--card2)"">Only one stored version so far. Overwrite or save this file again and the prior version is kept here - then a side-by-side line diff appears automatically.</div>';
    }
    showModal('Version history & diff','history','<div class=""note"" style=""margin-bottom:8px"">'+esc(r.rel_path||'')+' - '+vs.length+' stored version(s)</div>'+diffBlock+'<div class=""set-lbl"" style=""margin:12px 0 4px"">Stored versions</div>'+(rows||'<div class=""empty"">No versions.</div>'));
    $('modal').querySelectorAll('[data-live-cmp]').forEach(function(btn){btn.onclick=function(){window.openSnapCompare(source,rel,Number(btn.getAttribute('data-live-cmp')));};});
    if(window.__diffCtx){
      $('diffA').value=String(window.__diffCtx.defA);$('diffB').value=String(window.__diffCtx.defB);
      $('diffGo').onclick=function(){runDiff(source,rel,Number($('diffA').value),Number($('diffB').value));};
      runDiff(source,rel,window.__diffCtx.defA,window.__diffCtx.defB);
    }
  }).catch(function(e){if(!isGone(e))showModal('Version history & diff','history','<div class=""err"">'+esc(e.message)+'</div>');});
}
function runDiff(source,rel,a,b){
  var out=$('diffOut');if(!out)return;
  out.innerHTML='<div class=""note"">Computing side-by-side diff...</div>';
  api('/api/diff?source='+encodeURIComponent(source)+'&rel='+encodeURIComponent(rel)+'&a='+a+'&b='+b).then(function(d){
    var o=$('diffOut');if(!o)return;
    if(d.error){o.innerHTML='<div class=""note"">'+esc(d.error)+'</div>';return;}
    if(d.a&&$('diffA'))$('diffA').value=String(d.a.id);
    if(d.b&&$('diffB'))$('diffB').value=String(d.b.id);
    var summary='<div class=""diff-summary""><span>v'+esc(d.a.id)+' ('+esc(fmtTime(d.a.created_at))+') &rarr; v'+esc(d.b.id)+' ('+esc(fmtTime(d.b.created_at))+')</span><span class=""add"">+'+Number(d.added||0)+' added</span><span class=""del"">-'+Number(d.removed||0)+' removed</span><span>'+Number(d.unchanged||0)+' unchanged</span></div>';
    if(d.binary){o.innerHTML=summary+'<div class=""note"">Binary file - line diff is not available. Use Download on each version to compare.</div>';return;}
    if(d.too_large){o.innerHTML=summary+'<div class=""note"">'+esc(d.note||'File too large for line diff.')+' Use Download on each version to compare.</div>';return;}
    var lines=d.lines||[];
    var rows=lines.map(function(l){
      if(l.t==='=')return '<tr><td class=""ln l"">'+l.ln+'</td><td>'+esc(l.lt)+'</td><td class=""ln r"">'+l.rn+'</td><td>'+esc(l.rt)+'</td></tr>';
      if(l.t==='-')return '<tr class=""rem""><td class=""ln l"">'+l.ln+'</td><td class=""del"">'+esc(l.lt)+'</td><td class=""ln r""></td><td class=""nil""></td></tr>';
      return '<tr class=""ins""><td class=""ln l""></td><td class=""nil""></td><td class=""ln r"">'+l.rn+'</td><td class=""add"">'+esc(l.rt)+'</td></tr>';
    }).join('');
    o.innerHTML=summary+'<div class=""diff-wrap""><table class=""diff""><thead><tr><th style=""width:38px""></th><th>Prior v'+esc(d.a.id)+'</th><th style=""width:38px""></th><th>Newer v'+esc(d.b.id)+'</th></tr></thead><tbody>'+rows+'</tbody></table></div>';
  }).catch(function(e){if(isGone(e))return;var o=$('diffOut');if(o)o.innerHTML='<div class=""note"">Could not compute diff: '+esc(e.message)+'</div>';});
}
window.closeModal=closeModal;

/* ---------- snapshots hub ---------- */
function snapStatus(it){
  if(it.live_same)return {cls:'same',label:'Same as live'};
  if(it.live_exists&&it.live_offline)return {cls:'chg',label:'Live offline'};
  if(it.live_exists&&it.changed)return {cls:'chg',label:'Live changed'};
  if(!it.live_exists)return {cls:'miss',label:it.entry_deleted?'Deleted from disk':'Not on disk'};
  return {cls:'',label:'Snapshot'};
}
function snapSourceName(it){
  if(!it)return '';
  var lbl=String(it.source_label||it.source||'');
  if(it.source_type==='folder'&&/\\OneDrive\\/i.test(String(it.root_path||'')))lbl+=' (OneDrive)';
  return lbl;
}
function snapSourcesList(){
  if(snapState.sources&&snapState.sources.length)return snapState.sources;
  var seen={},order=[];
  (snapState.items||[]).forEach(function(it){
    if(!seen[it.source]){
      seen[it.source]={source:it.source,source_type:it.source_type,source_label:it.source_label,source_status:it.source_status,root_path:it.root_path,watched:it.watched,snapshot_count:0,file_count:0,total_bytes:0,latest_at:0,latest_id:0};
      order.push(seen[it.source]);
    }
    var s=seen[it.source];s.snapshot_count++;s.total_bytes+=Number(it.size)||0;
    if(Number(it.created_at)>Number(s.latest_at||0)){s.latest_at=Number(it.created_at);s.latest_id=it.id;}
  });
  return order;
}
function snapSourceCardName(src,list){
  var lbl=snapSourceName(src);
  var dup=0;(list||[]).forEach(function(x){if(snapSourceName(x)===lbl)dup++;});
  if(dup>1){var m=String(src&&src.root_path||'').match(/^([A-Za-z]:)\\/);if(m)lbl+=' - '+m[1]+'\\';}
  return lbl;
}
function snapSourceStatusChip(src){
  if(!src)return '';
  if(src.source_type==='drive')return src.watched?'<span class=""chip green""><i class=""dot live""></i>Online</span>':'<span class=""chip gray""><i class=""dot""></i>Offline</span>';
  if(src.source_status==='watching'&&src.watched!==false)return '<span class=""chip green"" title=""Source is being watched now""><i class=""dot live""></i>Watching</span>';
  if(src.source_status==='paused')return '<span class=""chip gray"" title=""Watch stopped by user - saved snapshots are kept""><i class=""dot""></i>Paused</span>';
  return '<span class=""chip gray"" title=""Source watch is stopped - saved snapshots are kept""><i class=""dot""></i>Stopped</span>';
}
function currentSnapSource(){
  if(!snapState.sourceOpen)return null;
  var list=snapSourcesList();
  for(var i=0;i<list.length;i++)if(list[i].source===snapState.sourceOpen)return list[i];
  return null;
}
function renderSnapStats(){
  var st=$('snapStats');if(!st)return;
  var srcs=snapSourcesList();
  st.innerHTML='<span class=""chip"">'+ic('folder')+Number(srcs.length).toLocaleString()+' source'+(srcs.length===1?'':'s')+'</span><span class=""chip violet"">'+ic('history')+Number(snapState.total||0).toLocaleString()+' saved</span><span class=""chip"">'+ic('database')+esc(fmtBytes(snapState.totalBytes))+'</span>';
}
function loadSnapshots(quiet){
  if(!quiet){
    var l=snapState.sourceOpen?$('snapList'):$('snapSourceList');
    if(l)l.innerHTML='<div class=""empty"">'+ic('refresh')+'Loading snapshots...</div>';
  }
  return api('/api/snapshots').then(function(d){
    snapState.items=(d&&d.snapshots)||[];
    snapState.sources=(d&&d.sources)||[];
    snapState.total=Number(d&&d.total)||snapState.items.length;snapState.totalBytes=Number(d&&d.total_bytes)||0;
    var alive={};(snapState.items||[]).forEach(function(it){alive[it.id]=true;});
    Array.from(snapState.selected).forEach(function(id){if(!alive[id])snapState.selected.delete(id);});
    if(snapState.sourceOpen){
      var still=false,all=snapSourcesList();
      for(var i=0;i<all.length;i++)if(all[i].source===snapState.sourceOpen)still=true;
      if(!still){snapState.sourceOpen='';snapState.query='';snapState.kind='all';snapState.selected.clear();var q0=$('snapSearch');if(q0)q0.value='';}
    }
    if(snapState.activeId&&!alive[snapState.activeId]){snapState.activeId=0;snapState.compare=null;snapState.compareKey='';}
    var tc=$('snapTabCount');if(tc){tc.textContent=Number(snapState.total||0).toLocaleString();tc.classList.toggle('hidden',snapState.total<=0);}
    renderSnapStats();renderSnapSourceList();
    if(snapState.sourceOpen){renderSnapHistoryHead();renderSnapList();}
    if(snapState.activeId)loadSnapCompare(snapState.activeSource,snapState.activeRel,snapState.activeId,true);
    else renderSnapCompare();
  }).catch(function(e){if(!isGone(e)&&!quiet){var l2=snapState.sourceOpen?$('snapList'):$('snapSourceList');if(l2)l2.innerHTML='<div class=""empty"">'+ic('alert')+'Could not load snapshots: '+esc(e.message)+'</div>';}});
}
function renderSnapSourceList(){
  var el=$('snapSourceList');if(!el)return;
  var sp=$('snapSourcesPane'),hp=$('snapHistoryPane');
  if(sp)sp.classList.toggle('hidden',!!snapState.sourceOpen);
  if(hp)hp.classList.toggle('hidden',!snapState.sourceOpen);
  if(snapState.sourceOpen)return;
  var list=snapSourcesList();
  if(!list.length){
    el.innerHTML='<div class=""empty"">'+ic('history')+'No snapshot sources yet. Once a watched file is overwritten or deleted, its source appears here with all of its saved history.</div>';
    return;
  }
  var html='';
  list.forEach(function(s){
    var n=Number(s.snapshot_count||0),fc=Number(s.file_count||0);
    html+='<div class=""snap-card snap-src-card"" data-snap-source-open=""'+esc(s.source)+'"">'+
      '<div class=""tile sm '+(s.source_type==='drive'?'paper':'gold')+'"">'+ic(s.source_type==='drive'?'drive':'folder')+'</div>'+
      '<div class=""sb"">'+
        '<div class=""nm""><span class=""txt"" title=""'+esc(s.root_path||'')+'"">'+esc(snapSourceCardName(s,list))+'</span></div>'+
        '<div class=""root"" title=""'+esc(s.root_path||'')+'"">'+esc(s.root_path||s.source_label||'')+'</div>'+
        '<div class=""sub""><span>'+n.toLocaleString()+' saved snapshot'+(n===1?'':'s')+'</span><span>&middot;</span><span>'+fc.toLocaleString()+' file'+(fc===1?'':'s')+'</span><span>&middot;</span><span>'+esc(fmtBytes(s.total_bytes))+'</span></div>'+
        '<div class=""meta-chips"">'+snapSourceStatusChip(s)+'<span class=""chip gray"" title=""Newest saved snapshot of this source"">Latest '+esc(fmtTime(s.latest_at))+'</span></div>'+
        '<div class=""acts"">'+
          '<button type=""button"" class=""pill-btn blue"" data-snap-source-open=""'+esc(s.source)+'"">'+ic('history')+'Open history</button>'+
          '<button type=""button"" class=""pill-btn red"" data-snap-source-del=""'+esc(s.source)+'"" title=""Delete every saved snapshot of this source (live files are not touched)"">'+ic('trash')+'Delete all history</button>'+
          '<button type=""button"" class=""pill-btn"" data-snap-source-remove=""'+esc(s.source)+'"" title=""Remove this source from the vault completely: stops watching it and removes its shadow tree + saved snapshots. Real files on disk are NOT touched."">'+ic('x')+'Remove source</button>'+
        '</div>'+
      '</div>'+
    '</div>';
  });
  el.innerHTML=html;
}
function renderSnapHistoryHead(){
  var el=$('snapHistTitle');if(!el)return;
  var src=currentSnapSource();if(!src){el.innerHTML='';return;}
  var list=snapSourcesList(),n=Number(src.snapshot_count||0),fc=Number(src.file_count||0);
  el.innerHTML='<div class=""nm""><span class=""tile sm '+(src.source_type==='drive'?'paper':'gold')+'"">'+ic(src.source_type==='drive'?'drive':'folder')+'</span><span class=""txt"" title=""'+esc(src.root_path||'')+'"">'+esc(snapSourceCardName(src,list))+'</span></div>'+
    '<div class=""sub"">'+esc(src.root_path||'')+' &middot; '+fc.toLocaleString()+' file'+(fc===1?'':'s')+' with saved history</div>'+
    '<div class=""meta-chips"">'+snapSourceStatusChip(src)+'<span class=""chip"">'+ic('history')+n.toLocaleString()+' saved</span><span class=""chip"">'+ic('database')+esc(fmtBytes(src.total_bytes))+'</span></div>'+
    '<div class=""acts""><button type=""button"" class=""pill-btn red"" data-snap-source-del=""'+esc(src.source)+'"" title=""Delete every saved snapshot of this source (live files are not touched)"">'+ic('trash')+'Delete all history ('+n.toLocaleString()+')</button>'+
    '<button type=""button"" class=""pill-btn"" data-snap-source-remove=""'+esc(src.source)+'"" title=""Remove this source from the vault completely: stops watching it and removes its shadow tree + saved snapshots. Real files on disk are NOT touched."">'+ic('x')+'Remove source</button></div>';
}
function openSnapSource(source){
  snapState.sourceOpen=String(source||'');snapState.selected.clear();snapState.query='';snapState.kind='all';
  var q=$('snapSearch');if(q)q.value='';var k=$('snapKindSel');if(k)k.value='all';
  if(snapState.activeId&&snapState.activeSource!==snapState.sourceOpen){snapState.activeId=0;snapState.compare=null;snapState.compareKey='';}
  renderSnapSourceList();renderSnapHistoryHead();renderSnapList();renderSnapCompare();
}
function closeSnapSource(){
  snapState.sourceOpen='';snapState.selected.clear();snapState.query='';snapState.kind='all';
  snapState.activeId=0;snapState.compare=null;snapState.compareKey='';
  var q=$('snapSearch');if(q)q.value='';var k=$('snapKindSel');if(k)k.value='all';
  renderSnapSourceList();renderSnapStats();renderSnapCompare();
}
function snapFiltered(){
  var q=(snapState.query||'').toLowerCase(),src=snapState.sourceOpen||'',kind=snapState.kind||'all';
  return (snapState.items||[]).filter(function(it){
    if(src&&it.source!==src)return false;
    if(kind==='old'&&it.is_latest)return false;
    if(kind==='latest'&&!it.is_latest)return false;
    if(kind==='deleted'&&!it.entry_deleted)return false;
    if(!q)return true;
    return (String(it.name||'')+' '+String(it.rel_path||'')+' '+String(it.reason||'')+' '+String(it.created_at||'')).toLowerCase().indexOf(q)>=0;
  });
}
function updateSnapBulk(){
  var items=snapFiltered();var n=0;items.forEach(function(it){if(snapState.selected.has(it.id))n++;});
  var cnt=snapState.selected.size;
  var c=$('snapSelCount');if(c)c.innerHTML='<b>'+cnt+'</b> selected';
  var db=$('snapDeleteSelBtn');if(db)db.disabled=cnt===0;
  var cb=$('snapClearSelBtn');if(cb)cb.disabled=cnt===0;
  var all=$('snapSelectAll');if(all){all.checked=items.length>0&&n===items.length;all.indeterminate=n>0&&n<items.length;all.disabled=items.length===0;}
}
function renderSnapList(){
  var el=$('snapList');if(!el)return;
  if(!snapState.sourceOpen)return;
  var srcAll=(snapState.items||[]).filter(function(it){return it.source===snapState.sourceOpen;});
  if(!srcAll.length){
    el.innerHTML='<div class=""empty"">'+ic('history')+'This source has no saved snapshots right now.</div>';
    updateSnapBulk();return;
  }
  var items=snapFiltered();
  if(!items.length){
    el.innerHTML='<div class=""empty"">'+ic('search')+'No snapshots in this source match this filter.</div>';
    updateSnapBulk();return;
  }
  var html='';
  items.forEach(function(it){
    var st=snapStatus(it),picked=snapState.selected.has(it.id),on=it.id===snapState.activeId;
    var kc=fileKindClass(it.name)||'doc';
    var vno=Number(it.version_no||1),vc=Number(it.versions_count||1);
    html+='<div class=""snap-card'+(on?' on':'')+'"" data-snap-id=""'+it.id+'"" data-snap-source=""'+esc(it.source)+'"" data-snap-rel=""'+esc(it.rel_path)+'"">'+
      '<input type=""checkbox"" class=""chk"" data-snap-chk=""1"" data-id=""'+it.id+'""'+(picked?' checked':'')+' aria-label=""Select snapshot"">'+
      '<div class=""sb"">'+
        '<div class=""nm""><span class=""ico '+kc+'"">'+esc(extBadge(it.name))+'</span><span class=""txt"" title=""'+esc(it.rel_path)+'"">'+esc(it.name)+'</span></div>'+
        '<div class=""root"" title=""'+esc(it.rel_path)+'"">'+esc(it.rel_path)+'</div>'+
        '<div class=""sub""><span>'+esc(fmtTime(it.created_at))+'</span><span>&middot;</span><span>'+esc(fmtBytes(it.size))+'</span><span>&middot;</span><span>v'+vno+' of '+vc+'</span></div>'+
        '<div class=""meta-chips"">'+(it.is_latest?'<span class=""chip green"" title=""Newest saved snapshot of this file"">'+ic('shield')+'Latest</span>':'<span class=""chip gray"" title=""Older saved version of this file"">'+ic('history')+'Old version</span>')+'<span class=""snap-status '+st.cls+'"">'+esc(st.label)+'</span></div>'+
        '<div class=""acts"">'+
          '<button type=""button"" class=""pill-btn blue"" data-snap-id=""'+it.id+'"" title=""Compare this old snapshot side by side with the live file on disk now"">'+ic('git')+'Old vs Live</button>'+
          '<button type=""button"" class=""pill-btn red"" data-snap-del=""'+it.id+'"" title=""Delete this saved snapshot (live file is not touched)"">'+ic('trash')+'Delete</button>'+
          '<a class=""pill-btn"" href=""/api/download?version='+it.id+'"" title=""Download this snapshot"">'+ic('download')+'Download</a>'+
        '</div>'+
      '</div>'+
    '</div>';
  });
  el.innerHTML=html;
  updateSnapBulk();
}
function renderSnapCompare(){
  var el=$('snapCompare');if(!el)return;
  var c=snapState.compare;
  if(!c||!snapState.activeId){
    el.innerHTML='<div class=""empty"">'+ic('history')+'Select a snapshot to compare old snapshot vs live file now.</div>';return;
  }
  if(c.error){el.innerHTML='<div class=""empty"">'+ic('alert')+esc(c.error)+'</div>';return;}
  var a=c.a||{},b=c.b||{},vno=Number(a.version_no||1),vcount=Number(a.versions_count||1);
  var banner;
  if(c.same)banner='<span class=""snap-status same"">'+ic('check','xs')+'Same as live</span>';
  else if(b.status==='offline')banner='<span class=""snap-status chg"">'+ic('clock','xs')+'Live offline placeholder</span>';
  else if(!b.exists)banner='<span class=""snap-status miss"">'+ic('alert','xs')+'Live file not on disk now</span>';
  else banner='<span class=""snap-status chg"">'+ic('git','xs')+'Changed since snapshot</span>';
  var kc=fileKindClass(c.name)||'doc';
  var src=encodeURIComponent(c.source||''),rel=encodeURIComponent(c.rel_path||'');
  var liveUrl='/api/snapshots/live?source='+src+'&rel='+rel;
  var snapRaw='/api/snapshots/raw?version='+a.id+'&inline=1';
  var cmpKey=String(c.source)+'|'+String(c.rel_path)+'|'+String(a.id);
  if(snapState.compareKey!==cmpKey){
    snapState.compareKey=cmpKey;
    if(!snapState.restoreDir||snapState.restoreSource!==c.source){
      snapState.restoreSource=c.source;
      var safe=String(c.source_label||'snapshot').replace(/[^A-Za-z0-9._-]+/g,'_');
      snapState.restoreDir='C:\\VexelShadowRestore\\'+safe;
    }
  }
  var liveSub=b.exists?('modified '+fmtTime(b.mtime)):(b.status==='offline'?'OneDrive offline placeholder - not downloaded':'deleted or moved');
  var html='<div class=""snap-cmp-head""><div><h3><span class=""ico '+kc+'"">'+esc(extBadge(c.name))+'</span>'+esc(c.name)+'</h3>'+
    '<div class=""sub"">'+esc(c.rel_path)+' &middot; '+esc(c.root_path)+' ('+esc(snapSourceName(c))+')</div></div><div>'+banner+'</div></div>'+
    '<div class=""snap-cmp-actions"">'+
      '<input type=""text"" id=""snapRestoreDir"" value=""'+esc(snapState.restoreDir)+'"" placeholder=""Restore old snapshot to folder"" title=""Old snapshot is extracted to this folder. Your live file is never overwritten automatically."">'+
      '<button type=""button"" class=""btn sm green"" id=""snapRestoreBtn"">'+ic('restore','xs')+'Restore snapshot</button>'+
      '<a class=""pill-btn green"" href=""/api/download?version='+a.id+'"">'+ic('download')+'Download snapshot</a>'+
      '<button type=""button"" class=""pill-btn red"" id=""snapCmpDelBtn"">'+ic('trash')+'Delete snapshot</button>'+
    '</div>'+
    '<div class=""snap-meta"">'+
      '<div class=""m""><div class=""k"">Old snapshot &middot; v'+vno+' of '+vcount+'</div><div class=""v"">'+esc(fmtBytes(a.size))+'</div><div class=""s"">saved '+esc(fmtTime(a.created_at))+(a.reason?' &middot; '+esc(a.reason):'')+'</div></div>'+
      '<div class=""m""><div class=""k"">Live file now</div><div class=""v"">'+(b.exists?esc(fmtBytes(b.size)):'Not on disk')+'</div><div class=""s"">'+esc(liveSub)+'</div></div>'+
    '</div>';
  var leftPane,rightPane;
  if(c.binary||c.too_large){
    if(c.is_image){
      leftPane='<img src=""'+snapRaw+'"" alt=""Old snapshot preview"">';
      if(b.exists&&b.status==='ok')rightPane='<img src=""'+liveUrl+'&inline=1&v='+Date.now()+'"" alt=""Live file preview"">';
      else rightPane='<div class=""missing"">'+(b.status==='offline'?'OneDrive offline placeholder - not downloaded.':'Live file is not on disk now.')+'</div>';
    }else{
      leftPane='<div class=""filechip""><b>'+esc(fmtBytes(a.size))+'</b><span class=""muted"">'+(c.binary?'Binary file':'Too large for text preview')+'</span></div>';
      rightPane=b.exists?('<div class=""filechip""><b>'+esc(fmtBytes(b.size))+'</b><span class=""muted"">'+(b.status==='offline'?'OneDrive offline placeholder':'Live copy on disk')+'</span>'+(b.status==='ok'?'<a class=""pill-btn"" href=""'+liveUrl+'"">'+ic('download')+'Download live copy</a>':'')+'</div>'):'<div class=""missing"">'+(b.status==='offline'?'OneDrive offline placeholder - not downloaded.':'Live file is not on disk now.')+'</div>';
    }
    html+='<div class=""snap-panes"">'+
      '<div class=""snap-pane""><div class=""ph""><span>Old snapshot v'+vno+'</span><span>'+esc(fmtBytes(a.size))+'</span></div><div class=""pb"">'+leftPane+'</div></div>'+
      '<div class=""snap-pane""><div class=""ph""><span>Live file now</span><span>'+(b.exists?esc(fmtBytes(b.size)):'missing')+'</span></div><div class=""pb"">'+rightPane+'</div></div>'+
    '</div>';
    if(c.too_large&&!c.binary)html+='<div class=""note"" style=""margin-bottom:10px"">'+esc(c.note||'File too large for line diff.')+'</div>';
  }else{
    var lines=c.lines||[];
    if(!lines.length){
      html+='<div class=""note"" style=""margin-bottom:10px"">'+(!b.exists?'The old snapshot is empty and the live file is not on disk now.':'Both the snapshot and the live file are empty.')+'</div>';
    }else{
      html+='<div class=""diff-summary""><span>Old snapshot v'+vno+' &rarr; Live file now</span><span class=""add"">+'+Number(c.added||0)+' added</span><span class=""del"">-'+Number(c.removed||0)+' removed</span><span>'+Number(c.unchanged||0)+' unchanged</span></div>';
      var rows=lines.map(function(l){
        if(l.t==='=')return '<tr><td class=""ln l"">'+l.ln+'</td><td>'+esc(l.lt)+'</td><td class=""ln r"">'+l.rn+'</td><td>'+esc(l.rt)+'</td></tr>';
        if(l.t==='-')return '<tr class=""rem""><td class=""ln l"">'+l.ln+'</td><td class=""del"">'+esc(l.lt)+'</td><td class=""ln r""></td><td class=""nil""></td></tr>';
        return '<tr class=""ins""><td class=""ln l""></td><td class=""nil""></td><td class=""ln r"">'+l.rn+'</td><td class=""add"">'+esc(l.rt)+'</td></tr>';
      }).join('');
      html+='<div class=""diff-wrap""><table class=""diff""><thead><tr><th style=""width:38px""></th><th>Old snapshot v'+vno+'</th><th style=""width:38px""></th><th>Live file now</th></tr></thead><tbody>'+rows+'</tbody></table></div>';
    }
  }
  el.innerHTML=html;
}
function loadSnapCompare(source,rel,id,quiet){
  var el=$('snapCompare');
  if(!quiet&&el)el.innerHTML='<div class=""empty"">'+ic('refresh')+'Comparing old snapshot vs live file...</div>';
  return api('/api/snapshots/compare?source='+encodeURIComponent(source)+'&rel='+encodeURIComponent(rel)+'&version='+encodeURIComponent(id)).then(function(d){
    if(snapState.activeId!==Number(id))return;
    snapState.compare=d;renderSnapCompare();
  }).catch(function(e){
    if(isGone(e))return;
    if(snapState.activeId===Number(id)){snapState.compare={error:e.message};renderSnapCompare();}
  });
}
function openSnap(id){
  var it=null;for(var i=0;i<snapState.items.length;i++){if(snapState.items[i].id===Number(id)){it=snapState.items[i];break;}}
  if(!it)return;
  snapState.activeId=it.id;snapState.activeSource=it.source;snapState.activeRel=it.rel_path;
  renderSnapList();loadSnapCompare(it.source,it.rel_path,it.id,false);
}
window.openSnapCompare=function(source,rel,vid){
  closeModal();
  snapState.sourceOpen=String(source||'');snapState.selected.clear();snapState.query='';snapState.kind='all';
  var q=$('snapSearch');if(q)q.value='';var k=$('snapKindSel');if(k)k.value='all';
  snapState.activeId=Number(vid);snapState.activeSource=source;snapState.activeRel=rel;snapState.compare=null;snapState.compareKey='';
  showView('snaps');
};
function doDeleteSnapshots(ids,cb){
  ids=(ids||[]).map(Number).filter(function(x){return x>0;});
  if(!ids.length)return;
  return post('/api/snapshots/delete',{ids:ids.join(',')}).then(function(r){
    ids.forEach(function(id){snapState.selected.delete(id);});
    if(ids.indexOf(snapState.activeId)>=0){snapState.activeId=0;snapState.compare=null;snapState.compareKey='';}
    toast('Deleted '+((r&&r.removed)||0)+' snapshot(s)'+((r&&r.freed_chunks)?' - '+r.freed_chunks+' chunk(s) freed':''));
    loadSnapshots(true);refreshAll(true);
    if(cb)cb(r);
  }).catch(function(e){if(!isGone(e))toast('Delete failed: '+e.message,true);});
}
window.deleteSnapshots=function(ids,cb){
  ids=(ids||[]).map(Number).filter(function(x){return x>0;});
  if(!ids.length)return;
  var msg=ids.length===1?'Delete this saved snapshot permanently?\n\nIts content and chunks used only by it are removed. Your live file on disk is NOT touched.':('Delete '+ids.length+' saved snapshots permanently?\n\nTheir content and chunks used only by them are removed. Live files on disk are NOT touched.');
  if(!confirm(msg))return;
  doDeleteSnapshots(ids,cb);
};
function deleteSnapSourceHistory(source){
  var ids=[];(snapState.items||[]).forEach(function(it){if(it.source===source)ids.push(it.id);});
  if(!ids.length){toast('No saved snapshots for this source');return;}
  var list=snapSourcesList(),src=null;list.forEach(function(s){if(s.source===source)src=s;});
  var nm=src?snapSourceCardName(src,list):source;
  if(!confirm('Delete ALL saved history for ""'+nm+'""?\n\n'+ids.length+' snapshot(s) will be permanently removed from the vault. Live files on disk and the watched folder are NOT touched.'))return;
  doDeleteSnapshots(ids);
}
function restoreSnapshot(){
  var id=snapState.activeId;if(!id)return;
  var inp=$('snapRestoreDir'),target=(inp?inp.value:snapState.restoreDir||'').trim();
  if(!target){toast('Enter a restore folder first.',true);return;}
  var btn=$('snapRestoreBtn');if(btn)btn.disabled=true;
  post('/api/snapshots/restore',{version:id,target_dir:target}).then(function(r){
    toast('Snapshot restored to '+(r.path||target)+(r.verified?' - SHA-256 verified':''));
    if(btn)btn.disabled=false;
  }).catch(function(e){if(btn)btn.disabled=false;if(!isGone(e))toast('Restore failed: '+e.message,true);});
}
$('snapSearch').addEventListener('input',function(){clearTimeout(window.__snapSearchT);window.__snapSearchT=setTimeout(function(){snapState.query=$('snapSearch').value;renderSnapList();},160);});
$('snapKindSel').addEventListener('change',function(){snapState.kind=$('snapKindSel').value||'all';renderSnapList();});
$('snapBackBtn').onclick=function(){closeSnapSource();};
$('snapSourceList').addEventListener('click',function(e){
  var rmv=e.target.closest('[data-snap-source-remove]');
  if(rmv){e.stopPropagation();removeSource(rmv.getAttribute('data-snap-source-remove'));return;}
  var del=e.target.closest('[data-snap-source-del]');
  if(del){e.stopPropagation();deleteSnapSourceHistory(del.getAttribute('data-snap-source-del'));return;}
  var op=e.target.closest('[data-snap-source-open]');if(!op)return;
  openSnapSource(op.getAttribute('data-snap-source-open'));
});
$('snapHistoryPane').addEventListener('click',function(e){
  var rmv=e.target.closest('[data-snap-source-remove]');
  if(rmv){removeSource(rmv.getAttribute('data-snap-source-remove'));return;}
  var del=e.target.closest('[data-snap-source-del]');
  if(del){deleteSnapSourceHistory(del.getAttribute('data-snap-source-del'));return;}
});
$('snapSelectAll').addEventListener('change',function(){
  var all=this.checked,items=snapFiltered();
  items.forEach(function(it){if(all)snapState.selected.add(it.id);else snapState.selected.delete(it.id);});
  renderSnapList();
});
$('snapClearSelBtn').onclick=function(){snapState.selected.clear();renderSnapList();};
$('snapDeleteSelBtn').onclick=function(){deleteSnapshots(Array.from(snapState.selected));};
$('snapList').addEventListener('click',function(e){
  var del=e.target.closest('[data-snap-del]');
  if(del){e.stopPropagation();deleteSnapshots([Number(del.getAttribute('data-snap-del'))]);return;}
  if(e.target.closest('a')||e.target.closest('input'))return;
  var card=e.target.closest('[data-snap-id]');if(!card)return;
  openSnap(Number(card.getAttribute('data-snap-id')));
});
$('snapList').addEventListener('change',function(e){
  var c=e.target.closest('[data-snap-chk]');if(!c)return;
  var id=Number(c.getAttribute('data-id'));
  if(c.checked)snapState.selected.add(id);else snapState.selected.delete(id);
  updateSnapBulk();
});
$('snapCompare').addEventListener('input',function(e){
  if(e.target&&e.target.id==='snapRestoreDir')snapState.restoreDir=e.target.value;
});
$('snapCompare').addEventListener('click',function(e){
  if(e.target.closest('#snapRestoreBtn')){restoreSnapshot();return;}
  if(e.target.closest('#snapCmpDelBtn')){if(snapState.activeId)deleteSnapshots([snapState.activeId]);return;}
});

/* ---------- clipboard history ---------- */
function dayLabel(day){
  var d=new Date();var pad=function(n){return (n<10?'0':'')+n;};
  var today=d.getFullYear()+'-'+pad(d.getMonth()+1)+'-'+pad(d.getDate());
  d.setDate(d.getDate()-1);var yest=d.getFullYear()+'-'+pad(d.getMonth()+1)+'-'+pad(d.getDate());
  if(day===today)return 'Today - '+day;
  if(day===yest)return 'Yesterday - '+day;
  return day;
}
function loadClips(){
  var qs='?day='+encodeURIComponent(clipState.day||'')+'&kind='+encodeURIComponent(clipState.kind||'all')+'&q='+encodeURIComponent(clipState.q||'');
  return api('/api/clips'+qs).then(function(d){
    clipState.total=d.total||0;clipState.items=d.items||[];clipState.days=d.days||[];clipState.truncated=!!d.truncated;clipState.pinned=d.pinned||0;clipState.clipRetentionDays=d.clip_retention_days||0;
    var shown={};(clipState.items||[]).forEach(function(c){shown[c.id]=true;});
    Array.from(clipState.selected).forEach(function(id){if(!shown[id])clipState.selected.delete(id);});
    renderClipDays();renderClips();
  }).catch(function(e){if(!isGone(e)&&!clipState.items.length)$('clipList').innerHTML='<div class=""empty"">'+ic('alert')+'Could not load clipboard history: '+esc(e.message)+'</div>';});
}
function updateClipBulk(){
  var items=clipState.items||[];var n=0;items.forEach(function(c){if(clipState.selected.has(c.id))n++;});
  var cnt=clipState.selected.size;
  $('clipSelCount').innerHTML='<b>'+cnt+'</b> selected';
  $('clipCopySel').disabled=cnt===0;$('clipDeleteSel').disabled=cnt===0;$('clipClearSel').disabled=cnt===0;
  var all=$('clipSelectAll');all.checked=items.length>0&&n===items.length;all.indeterminate=n>0&&n<items.length;all.disabled=items.length===0;
}
function renderClipDays(){
  var el=$('clipDays');
  var html='<button type=""button"" class=""day-btn'+(clipState.day===''?' on':'')+'"" data-day=""""><svg class=""ic xs""><use href=""#i-layers""></use></svg><span class=""dlabel"">All days</span><small>'+Number(clipState.total||0).toLocaleString()+'</small></button>';
  (clipState.days||[]).forEach(function(d){
    html+='<button type=""button"" class=""day-btn'+(clipState.day===d.day?' on':'')+'"" data-day=""'+esc(d.day)+'"">'+ic('calendar','xs')+'<span class=""dlabel"">'+esc(dayLabel(d.day))+'</span><small>'+Number(d.count||0).toLocaleString()+'</small></button>';
  });
  el.innerHTML=html;
  $('clearDayBtn').style.display=clipState.day?'':'none';
}
function clipKindLabel(k){return k==='image'?'Image':(k==='files'?'File list':'Text');}
function clipTagClass(t){var l=String(t).toLowerCase();if(l.indexOf('link')>=0)return 't-link';if(l.indexOf('code')>=0)return 't-code';if(l.indexOf('otp')>=0)return 't-otp';if(l==='image')return 't-Image';if(l==='file')return 't-File';return '';}
function clipTagIcon(t){var l=String(t).toLowerCase();if(l.indexOf('link')>=0)return 'link';if(l.indexOf('code')>=0)return 'code';if(l.indexOf('otp')>=0)return 'key';if(l==='image')return 'image';if(l==='file')return 'files';return 'tag';}
function renderClips(){
  var items=clipState.items||[];
  $('clipStats').innerHTML='<span class=""chip violet"">'+ic('clipboard')+Number(clipState.total||0).toLocaleString()+' items saved</span><span class=""chip amber"">'+ic('pin')+Number(clipState.pinned||0).toLocaleString()+' pinned</span><span class=""chip"">'+ic('calendar')+Number((clipState.days||[]).length).toLocaleString()+' day(s)</span><span class=""chip"">'+ic('clock')+(Number(clipState.clipRetentionDays||0)>0?('Auto-delete after '+clipState.clipRetentionDays+' days - pinned kept'):'Auto-delete off - pinned kept')+'</span>';
  var el=$('clipList');
  if(!items.length){
    el.innerHTML='<div class=""empty"">'+ic('clipboard')+'No clipboard items'+(clipState.day||clipState.kind!=='all'||clipState.q?' match this filter':' yet')+'. Copy some text or an image in Windows and it will appear here automatically.</div>';
    updateClipBulk();
    return;
  }
  var html='',lastDay=null;
  items.forEach(function(c){
    if(c.day!==lastDay){
      if(lastDay!==null)html+='</div>';
      var cnt=0;items.forEach(function(x){if(x.day===c.day)cnt++;});
      html+='<div class=""clip-day""><b>'+ic('calendar')+esc(dayLabel(c.day))+'</b><span class=""muted"">'+cnt+' item'+(cnt===1?'':'s')+'</span></div><div class=""clip-group"">';
      lastDay=c.day;
    }
    var selected=clipState.selected.has(c.id);
    var thumb;
    if(c.kind==='image')thumb='<img src=""/api/clips/download?id='+c.id+'&inline=1"" alt=""Clipboard image"">';
    else if(c.kind==='files')thumb=ic('files')+'File list';
    else thumb=ic('text')+'Text';
    var thumbCls='clip-thumb'+(c.kind==='image'?' has-img':'');
    var preview=c.kind==='image'?'':'<div class=""clip-preview mono"">'+esc(String(c.preview||'').slice(0,260))+(String(c.preview||'').length>260?'...':'')+'</div>';
    var meta=ic('clock')+' '+esc(fmtClock(c.created_at))+' &nbsp;&middot;&nbsp; '+esc(clipKindLabel(c.kind))+' &nbsp;&middot;&nbsp; '+esc(fmtBytes(c.size))+(c.kind==='image'&&c.width?(' &nbsp;&middot;&nbsp; '+c.width+'x'+c.height):'');
    var custom=c.custom_name?('<span class=""chip violet"">'+ic('edit')+'custom name</span>'):'';
    var appHtml=c.source_app?'<span class=""clip-app"" title=""Source app"">'+ic('window','xs')+esc(c.source_app)+'</span>':'';
    var tags=String(c.tags||'').split(',').map(function(x){return x.trim();}).filter(Boolean);
    var tagHtml=tags.map(function(tg){return '<span class=""clip-tag '+clipTagClass(tg)+'"">'+ic(clipTagIcon(tg),'xs')+esc(tg)+'</span>';}).join('');
    var pinnedHtml=c.pinned?('<span class=""chip amber"" title=""Pinned clips never auto-delete"">'+ic('pin')+'Pinned - never auto-deletes</span>'):'';
    var pinBtn='<button class=""pill-btn '+(c.pinned?'gold':'')+'"" data-clip=""pin"" data-id=""'+c.id+'"" data-pinned=""'+(c.pinned?'1':'0')+'"" title=""'+(c.pinned?'Unpin this clip':'Pin - pinned clips are never auto-deleted')+'"">'+ic('pin')+(c.pinned?'Pinned':'Pin')+'</button>';
    html+='<div class=""clip-card k-'+esc(c.kind)+(selected?' picked':'')+(c.pinned?' pinned':'')+'"" data-clip-card=""'+c.id+'"">'+
      '<input type=""checkbox"" class=""chk clip-check"" data-clip-chk=""1"" data-id=""'+c.id+'""'+(selected?' checked':'')+' aria-label=""Select clipboard item"">'+
      '<div class=""'+thumbCls+'"">'+thumb+'</div>'+
      '<div class=""clip-body"">'+
        '<div class=""clip-name""><span class=""nm-text"" title=""'+esc(c.name)+'"">'+esc(c.name)+'</span>'+custom+pinnedHtml+'</div>'+
        '<div class=""clip-meta"">'+meta+'</div>'+
        ((appHtml||tagHtml)?'<div class=""clip-meta"" style=""margin-top:4px"">'+appHtml+tagHtml+'</div>':'')+
        preview+
        '<div class=""clip-actions"">'+
          (c.kind!=='files'?'<button class=""pill-btn green"" data-clip=""copy"" data-id=""'+c.id+'"">'+ic('copy')+'Copy</button>':'')+
          pinBtn+
          '<button class=""pill-btn blue"" data-clip=""rename"" data-id=""'+c.id+'"" data-name=""'+esc(c.custom_name||'')+'"" data-auto=""'+esc(c.auto_name||'')+'"">'+ic('edit')+'Rename</button>'+
          '<a class=""pill-btn"" href=""/api/clips/download?id='+c.id+'"">'+ic('download')+'Download</a>'+
          '<button class=""pill-btn red"" data-clip=""delete"" data-id=""'+c.id+'"">'+ic('trash')+'Delete</button>'+
        '</div>'+
      '</div>'+
    '</div>';
  });
  if(lastDay!==null)html+='</div>';
  if(clipState.truncated)html+='<div class=""empty"">Showing the newest 500 items - pick a day or search to narrow down.</div>';
  el.innerHTML=html;
  updateClipBulk();
}
$('clipSelectAll').addEventListener('change',function(){
  var all=this.checked;(clipState.items||[]).forEach(function(c){if(all)clipState.selected.add(c.id);else clipState.selected.delete(c.id);});
  renderClips();
});
$('clipClearSel').onclick=function(){clipState.selected.clear();renderClips();};
$('clipCopySel').onclick=function(){
  var ids=Array.from(clipState.selected);if(!ids.length)return;
  post('/api/clips/copy',{ids:ids.join(',')}).then(function(r){
    var msg='Copied '+(r.images===1&&!r.texts?'1 image':(r.texts+' text item(s)'+(r.images?(' ('+r.images+' image(s) skipped)'):'')))+' to the Windows clipboard';
    toast(msg);
  }).catch(function(e){toast(e.message,true);});
};
$('clipDeleteSel').onclick=function(){
  var ids=Array.from(clipState.selected);if(!ids.length)return;
  if(!confirm('Delete '+ids.length+' selected clipboard item'+(ids.length===1?'':'s')+' permanently?'))return;
  post('/api/clips/delete',{ids:ids.join(',')}).then(function(r){toast('Deleted '+r.removed+' clipboard item(s)');clipState.selected.clear();loadClips();}).catch(function(e){toast(e.message,true);});
};
$('clipDays').addEventListener('click',function(e){
  var b=e.target.closest('[data-day]');if(!b)return;
  clipState.day=b.getAttribute('data-day')||'';clipState.selected.clear();
  loadClips();
});
$('clearDayBtn').onclick=function(){
  if(!clipState.day)return;
  if(!confirm('Delete all unpinned clipboard items from '+clipState.day+'?\n\nPinned clips are kept. This cannot be undone.'))return;
  post('/api/clips/clear',{day:clipState.day}).then(function(r){clipState.day='';clipState.selected.clear();var t='Cleared '+((r&&r.removed)||0)+' item(s)';if(r&&r.kept_pinned)t+=' - '+r.kept_pinned+' pinned kept';toast(t);loadClips();}).catch(function(e){if(!isGone(e))toast('Could not clear day: '+e.message,true);});
};
$('clipKinds').addEventListener('click',function(e){
  var b=e.target.closest('button[data-kind]');if(!b)return;
  clipState.kind=b.getAttribute('data-kind');
  Array.prototype.forEach.call($('clipKinds').children,function(x){x.classList.toggle('on',x===b);});
  loadClips();
});
var clipSearchTimer=0;
$('clipSearch').addEventListener('input',function(){clearTimeout(clipSearchTimer);clipSearchTimer=setTimeout(function(){clipState.q=$('clipSearch').value;loadClips();},180);});
$('clipList').addEventListener('change',function(e){
  var c=e.target.closest('[data-clip-chk]');if(!c)return;
  var id=Number(c.getAttribute('data-id'));
  if(c.checked)clipState.selected.add(id);else clipState.selected.delete(id);
  var card=c.closest('.clip-card');if(card)card.classList.toggle('picked',c.checked);
  updateClipBulk();
});
$('clipList').addEventListener('click',function(e){
  var b=e.target.closest('[data-clip]');if(!b)return;
  var act=b.getAttribute('data-clip'),id=Number(b.getAttribute('data-id'));
  if(act==='copy'){
    var orig=b.innerHTML;b.innerHTML=ic('copy')+'Copying...';
    post('/api/clips/copy',{id:id}).then(function(){b.innerHTML=ic('check')+'Copied';toast('Copied back to the Windows clipboard');setTimeout(function(){b.innerHTML=orig;},1800);}).catch(function(err){b.innerHTML=ic('alert')+'Failed';toast('Copy failed: '+err.message,true);setTimeout(function(){b.innerHTML=orig;},1800);});
  }else if(act==='pin'){
    var nowPinned=b.getAttribute('data-pinned')!=='1';
    post('/api/clips/pin',{id:id,pinned:nowPinned?'1':'0'}).then(function(){toast(nowPinned?'Pinned - this clip will never auto-delete':'Unpinned');loadClips();}).catch(function(err){if(!isGone(err))toast('Pin failed: '+err.message,true);});
  }else if(act==='rename'){
    var cur=b.getAttribute('data-name')||'';
    var suggestion=cur||b.getAttribute('data-auto')||'';
    var nv=window.prompt('Custom name for this clipboard item (leave empty to reset the automatic name):',suggestion);
    if(nv===null)return;
    if(nv===suggestion&&!cur)return;
    post('/api/clips/rename',{id:id,name:nv}).then(function(r){toast('Renamed to ""'+r.name+'""');loadClips();}).catch(function(err){toast('Rename failed: '+err.message,true);});
  }else if(act==='delete'){
    if(!confirm('Delete this clipboard item permanently?'))return;
    post('/api/clips/delete',{id:id}).then(function(){clipState.selected.delete(id);toast('Clipboard item deleted');loadClips();}).catch(function(err){toast('Delete failed: '+err.message,true);});
  }
});

setInterval(function(){
  if(document.hidden||$('app').classList.contains('hidden')||state.modalOpen)return;
  if(state.view==='shadow')refreshAll(true);
  else if(state.view==='snaps'){if(document.activeElement!==$('snapSearch'))loadSnapshots(true);}
  else if(document.activeElement!==$('clipSearch'))loadClips();
},3000);
setInterval(function(){
  if(document.hidden)return;
  if(!$('loginWrap').classList.contains('hidden'))pollStatus();
},3000);
init();
</script>
</body>
</html>
";
}

'@

$VxBase = if ($env:VEXELSHADOW_DATA) { $env:VEXELSHADOW_DATA } else { Join-Path $env:LOCALAPPDATA 'VexelShadowCore' }
$VxDir = Join-Path $VxBase 'launcher'
try { [void][IO.Directory]::CreateDirectory($VxDir) } catch { }
function Write-VxLog([string]$m) { try { [IO.File]::AppendAllText((Join-Path $VxDir 'launcher.log'), ('[' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '] ' + $m + [Environment]::NewLine)) } catch { } }

try {
    try { [IO.File]::WriteAllText((Join-Path $VxDir 'ps1.version'), ($VxPayloadVer + [Environment]::NewLine), [Text.Encoding]::ASCII) } catch { }
    $vxUtf8 = New-Object System.Text.UTF8Encoding($false)
    $vxCs = Join-Path $VxDir 'engine.cs'
    $vxBoot = Join-Path $VxDir 'engine.ps1'
    $vxOpen = Join-Path $VxDir 'open.ps1'
    [IO.File]::WriteAllText($vxCs, $VxSrc, $vxUtf8)
    $vxQ = $vxCs.Replace("'", "''")
    $vxLogQ = (Join-Path $VxDir 'launcher.log').Replace("'", "''")
    $vxBootCode = "try { Add-Type -AssemblyName System.Windows.Forms -ErrorAction SilentlyContinue; Add-Type -TypeDefinition ([IO.File]::ReadAllText('$vxQ')) -Language CSharp -ReferencedAssemblies @('System.dll','System.Core.dll','System.Windows.Forms.dll','System.Drawing.dll'); [VxLauncher]::Run() } catch { [IO.File]::AppendAllText('$vxLogQ', ('[' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '] engine start failed: ' + `$_.Exception.ToString() + [Environment]::NewLine)) }"
    [IO.File]::WriteAllText($vxBoot, $vxBootCode, $vxUtf8)

    # Quick-open helper: asks the running engine to open the Recovery Portal, or starts the engine if it is not running.
    $vxOpenCode = @'
$vxDir = $PSScriptRoot
if (-not $vxDir) { $vxDir = Split-Path -Parent $MyInvocation.MyCommand.Path }
$flag = Join-Path $vxDir 'open.flag'
try { [IO.File]::WriteAllText($flag, 'open') } catch { }
Start-Sleep -Milliseconds 1300
if (Test-Path $flag) {
    try {
        try {
            $vxStopped = Join-Path $vxDir 'stopped.flag'
            if (Test-Path -LiteralPath $vxStopped) { Remove-Item -LiteralPath $vxStopped -Force -ErrorAction SilentlyContinue }
            $vxLaunch = Join-Path $vxDir 'watchdog.ps1'
            if (-not (Test-Path -LiteralPath $vxLaunch)) { $vxLaunch = Join-Path $vxDir 'engine.ps1' }
            $vxPsi = New-Object System.Diagnostics.ProcessStartInfo
            $vxPsi.FileName = 'powershell.exe'
            $vxPsi.Arguments = '-NoProfile -ExecutionPolicy Bypass -STA -File "' + $vxLaunch + '"'
            $vxPsi.UseShellExecute = $false
            $vxPsi.CreateNoWindow = $true
            $vxPsi.WindowStyle = [System.Diagnostics.ProcessWindowStyle]::Hidden
            [void]$vxPsi.EnvironmentVariables.Remove('VX_NO_BROWSER')
            [void][System.Diagnostics.Process]::Start($vxPsi)
        } catch { }
    } catch { }
}
'@
    [IO.File]::WriteAllText($vxOpen, $vxOpenCode, $vxUtf8)

    # Watchdog supervisor: single instance; keeps the hidden engine running until the user explicitly quits
    # (portal Quit / VexelShadow.bat --stop). It clears a stale "user quit" marker on launch, and exits by itself
    # when stopped.flag exists, so a normal restart of Windows starts everything fresh automatically.
    $vxWatch = Join-Path $VxDir 'watchdog.ps1'
    $vxWatchCode = @'
$ErrorActionPreference = 'SilentlyContinue'
$vxDir = $PSScriptRoot
if (-not $vxDir) { $vxDir = Split-Path -Parent $MyInvocation.MyCommand.Path }
$vxLog = Join-Path $vxDir 'launcher.log'
function Write-VxWLog([string]$m) { try { [IO.File]::AppendAllText($vxLog, ('[' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '] ' + $m + [Environment]::NewLine)) } catch { } }
$vxMutex = New-Object System.Threading.Mutex($false, 'Local\VexelShadowCore_Watchdog_v1')
$vxOwned = $false
try { $vxOwned = $vxMutex.WaitOne(3000) } catch [System.Threading.AbandonedMutexException] { $vxOwned = $true } catch { $vxOwned = $true }
if (-not $vxOwned) { try { $vxMutex.Dispose() } catch { }; exit 0 }
$vxStopped = Join-Path $vxDir 'stopped.flag'
try { if (Test-Path -LiteralPath $vxStopped) { Remove-Item -LiteralPath $vxStopped -Force -ErrorAction SilentlyContinue } } catch { }
$vxBoot = Join-Path $vxDir 'engine.ps1'
$vxPs = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
if (-not (Test-Path -LiteralPath $vxPs)) { $vxPs = 'powershell.exe' }
try {
    while ($true) {
        if (Test-Path -LiteralPath $vxStopped) { break }
        $vxStart = Get-Date
        try {
            $vxPsi = New-Object System.Diagnostics.ProcessStartInfo
            $vxPsi.FileName = $vxPs
            $vxPsi.Arguments = '-NoProfile -ExecutionPolicy Bypass -STA -File "' + $vxBoot + '"'
            $vxPsi.UseShellExecute = $false
            $vxPsi.CreateNoWindow = $true
            $vxPsi.WindowStyle = [System.Diagnostics.ProcessWindowStyle]::Hidden
            $vxPsi.WorkingDirectory = $vxDir
            [void]$vxPsi.EnvironmentVariables.Remove('VX_NO_BROWSER')
            $vxProc = [System.Diagnostics.Process]::Start($vxPsi)
            if ($vxProc) { $vxProc.WaitForExit() }
        } catch { }
        if (Test-Path -LiteralPath $vxStopped) { break }
        $vxSecs = [int]((Get-Date) - $vxStart).TotalSeconds
        Write-VxWLog ('watchdog: engine process exited unexpectedly after ' + $vxSecs + 's - restarting')
        Start-Sleep -Seconds 2
    }
    Write-VxWLog 'watchdog: user stop requested - watchdog exiting'
} finally {
    try { $vxMutex.ReleaseMutex() } catch { }
    try { $vxMutex.Dispose() } catch { }
}
'@
    [IO.File]::WriteAllText($vxWatch, $vxWatchCode, $vxUtf8)

    $vxPs = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    if (-not (Test-Path $vxPs)) { $vxPs = 'powershell.exe' }

    # Permanent install for the current Windows user: start with Windows + Start Menu quick-open shortcut.
    # (VX_NO_SHORTCUTS=1 skips this; VX_SHORTCUT_DIR redirects both folders - used by the test suite.)
    if ($env:VX_NO_SHORTCUTS -ne '1') {
        try {
            $vxStartupDir = if ($env:VX_SHORTCUT_DIR) { $env:VX_SHORTCUT_DIR } else { [Environment]::GetFolderPath('Startup') }
            $vxProgramsDir = if ($env:VX_SHORTCUT_DIR) { Join-Path $env:VX_SHORTCUT_DIR 'Programs' } else { [Environment]::GetFolderPath('Programs') }
            $vxShell = New-Object -ComObject WScript.Shell
            if ($vxStartupDir) {
                [void][IO.Directory]::CreateDirectory($vxStartupDir)
                $sc1 = $vxShell.CreateShortcut((Join-Path $vxStartupDir 'VexelShadowCore.lnk'))
                $sc1.TargetPath = $vxPs
                $sc1.Arguments = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $vxWatch + '"'
                $sc1.WorkingDirectory = $VxDir
                $sc1.WindowStyle = 7
                $sc1.Description = 'VexelShadowCore watchdog + shadow engine (starts with Windows and keeps running)'
                $sc1.Save()
            }
            if ($vxProgramsDir) {
                [void][IO.Directory]::CreateDirectory($vxProgramsDir)
                $sc2 = $vxShell.CreateShortcut((Join-Path $vxProgramsDir 'VexelShadowCore.lnk'))
                $sc2.TargetPath = $vxPs
                $sc2.Arguments = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $vxOpen + '"'
                $sc2.WorkingDirectory = $VxDir
                $sc2.WindowStyle = 7
                $sc2.Description = 'Open the VexelShadowCore Recovery Portal (http://127.0.0.1:47890)'
                $sc2.Save()
            }
        } catch { Write-VxLog ('shortcut install: ' + $_.Exception.Message) }
    }

    # Second auto-start path for this Windows user: HKCU Run entry -> watchdog (HKCU only, no admin; tests use VX_RUN_KEY).
    if (-not ($env:VX_SHORTCUT_DIR -and -not $env:VX_RUN_KEY) -and $env:VX_NO_SHORTCUTS -ne '1') {
        try {
            $vxRunKey = if ($env:VX_RUN_KEY) { $env:VX_RUN_KEY } else { 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' }
            if (-not (Test-Path $vxRunKey)) { [void](New-Item -Path $vxRunKey -Force) }
            $vxRunVal = '"' + $vxPs + '" -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $vxWatch + '"'
            Set-ItemProperty -Path $vxRunKey -Name 'VexelShadowCore' -Value $vxRunVal
        } catch { Write-VxLog ('startup registry: ' + $_.Exception.Message) }
    }

    # Register the vexelshadow:// portal opener for this Windows user (HKCU only, no admin; tests use VX_REG_BASE).
    if (-not ($env:VX_SHORTCUT_DIR -and -not $env:VX_REG_BASE)) {
        try {
            $vxRegBase = if ($env:VX_REG_BASE) { $env:VX_REG_BASE } else { 'HKCU:\Software\Classes' }
            $vxKey = $vxRegBase + '\vexelshadow'
            [void](New-Item -Path $vxKey -Force)
            Set-ItemProperty -Path $vxKey -Name '(default)' -Value 'URL:VexelShadowCore Portal'
            [void](New-ItemProperty -Path $vxKey -Name 'URL Protocol' -Value '' -PropertyType String -Force)
            [void](New-Item -Path ($vxKey + '\shell\open\command') -Force)
            $vxCmd = '"' + $vxPs + '" -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $vxOpen + '" "%1"'
            Set-ItemProperty -Path ($vxKey + '\shell\open\command') -Name '(default)' -Value $vxCmd
        } catch { Write-VxLog ('protocol register: ' + $_.Exception.Message) }
    }

    # If an OLDER engine/watchdog instance from a previous install is still running, ask it to exit gracefully
    # (stopped.flag + stop.flag), wait a bounded time for the processes to actually exit, force-kill leftovers,
    # then clear every stop marker so this user-triggered launch always starts fresh and clean.
    $vxStop = Join-Path $VxDir 'stop.flag'
    $vxStoppedFlag = Join-Path $VxDir 'stopped.flag'
    try {
        $vxBootNorm = $vxBoot.ToLowerInvariant()
        $vxWatchNorm = $vxWatch.ToLowerInvariant()
        $vxOld = @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue | Where-Object {
            $_.ProcessId -ne $PID -and $_.CommandLine -and -not $_.CommandLine.Contains('Get-CimInstance') -and (
                $_.CommandLine.ToLowerInvariant().Contains($vxBootNorm) -or $_.CommandLine.ToLowerInvariant().Contains($vxWatchNorm)
            )
        })
        if ($vxOld.Count -gt 0) {
            [IO.File]::WriteAllText($vxStoppedFlag, 'stop')
            [IO.File]::WriteAllText($vxStop, 'stop')
            $vxWaited = 0
            while ($vxWaited -lt 10000) {
                $vxAlive = @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue | Where-Object {
                    $_.ProcessId -ne $PID -and $_.CommandLine -and -not $_.CommandLine.Contains('Get-CimInstance') -and (
                        $_.CommandLine.ToLowerInvariant().Contains($vxBootNorm) -or $_.CommandLine.ToLowerInvariant().Contains($vxWatchNorm)
                    )
                })
                if ($vxAlive.Count -eq 0) { break }
                Start-Sleep -Milliseconds 200
                $vxWaited += 200
            }
            $vxLeft = @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue | Where-Object {
                $_.ProcessId -ne $PID -and $_.CommandLine -and -not $_.CommandLine.Contains('Get-CimInstance') -and (
                    $_.CommandLine.ToLowerInvariant().Contains($vxBootNorm) -or $_.CommandLine.ToLowerInvariant().Contains($vxWatchNorm)
                )
            })
            foreach ($vxP in $vxLeft) { try { Stop-Process -Id $vxP.ProcessId -Force -ErrorAction SilentlyContinue } catch { } }
            if ($vxLeft.Count -gt 0) { Start-Sleep -Milliseconds 400 }
        }
    } catch { }
    foreach ($vxF in @($vxStop, $vxStoppedFlag, (Join-Path $VxDir 'open.flag'))) {
        try { if (Test-Path -LiteralPath $vxF) { Remove-Item -LiteralPath $vxF -Force -ErrorAction SilentlyContinue } } catch { }
    }

    # Always open the portal after a user-triggered launch (the Startup shortcut runs watchdog.ps1 directly, without this flag).
    try { [IO.File]::WriteAllText((Join-Path $VxDir 'open.flag'), 'open') } catch { }
    try {
        $vxPsi2 = New-Object System.Diagnostics.ProcessStartInfo
        $vxPsi2.FileName = $vxPs
        $vxPsi2.Arguments = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $vxWatch + '"'
        $vxPsi2.UseShellExecute = $false
        $vxPsi2.CreateNoWindow = $true
        $vxPsi2.WindowStyle = [System.Diagnostics.ProcessWindowStyle]::Hidden
        [void]$vxPsi2.EnvironmentVariables.Remove('VX_NO_BROWSER')
        [void][System.Diagnostics.Process]::Start($vxPsi2)
    } catch { }
} catch {
    Write-Host ('VexelShadow launcher could not start: ' + $_.Exception.Message)
    exit 1
}
