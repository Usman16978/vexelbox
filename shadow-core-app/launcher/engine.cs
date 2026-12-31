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
    public string SourceId, RelPath, Reason;
}

public class VxClip
{
    public int Id;
    public string Day, Kind, RelFile, CustomName, Preview;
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

    public VxWin()
    {
        CreateHandle(new CreateParams());
        // Short stealth hotkey: Ctrl + Alt + S (VK_S = 0x53)
        try { HotkeyOk = RegisterHotKey(this.Handle, HOTKEY_ID, 0x0001 | 0x0002 | 0x4000, 0x53); }
        catch { HotkeyOk = false; }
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

    static string baseDir, dataDir, chunksDir, indexFile, cfgFile, authFile, logFile, openFlagFile, stopFlagFile;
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
    static bool includeFixed = true, ignoreSystem = true;
    static List<string> ignoredDrives = new List<string>();
    static int chunkBytes = 1048576;
    static int portalIdleSeconds = 900;
    static int folderPollMs = 2000;
    public static volatile bool stopRequested = false;
    public static int deviceEvent = 0;
    static string systemRootDrive = "C:\\";
    static Mutex appMutex;
    static VxWin win;
    static System.Windows.Forms.Timer uiTimer;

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
            return Path.GetFullPath(p).TrimEnd('\\');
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
                else if (k.Equals("chunkBytes", StringComparison.OrdinalIgnoreCase)) { int cb; if (int.TryParse(v, out cb) && cb >= 65536) chunkBytes = Math.Min(cb, 8 * 1024 * 1024); }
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
                sb.AppendLine("chunkBytes=" + chunkBytes);
                sb.AppendLine("portalIdleSeconds=" + portalIdleSeconds);
                sb.AppendLine("folderPollMs=" + folderPollMs);
                foreach (string wf in watchedFolders) sb.AppendLine("watchedFolder=" + wf);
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
        try
        {
            string tmp = indexFile + ".tmp";
            StringBuilder sb = new StringBuilder(8192);
            lock (stateLock)
            {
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
                dirty = false;
                lastSaveAt = NowUnix();
                File.WriteAllText(tmp, sb.ToString(), new UTF8Encoding(false));
            }
            try { if (File.Exists(indexFile)) File.Replace(tmp, indexFile, null); else File.Move(tmp, indexFile); }
            catch { try { File.Copy(tmp, indexFile, true); File.Delete(tmp); } catch { } }
        }
        catch (Exception e) { Log("save index: " + e.Message); }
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

    static bool EnqueueTask(string srcId, string rel, string reason)
    {
        string key = srcId + "|" + rel;
        lock (stateLock)
        {
            if (queued.Contains(key)) return false;
            double ra; if (retryAfter.TryGetValue(key, out ra) && NowUnix() < ra) return false;
            queued.Add(key);
            taskQueue.Enqueue(new VxTask { SourceId = srcId, RelPath = rel, Reason = reason });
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
        lock (stateLock)
        {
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

    static void ScanFolder(string folder, string id)
    {
        string root = folder.TrimEnd('\\');
        if (root.Length == 0) root = folder;
        List<VxEntry> scanned = new List<VxEntry>();
        List<string> dirRels = new List<string>();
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
        lock (stateLock)
        {
            VxSource s;
            if (!sources.TryGetValue(id, out s))
            {
                string label = Path.GetFileName(root); if (string.IsNullOrEmpty(label)) label = root;
                s = new VxSource { Id = id, Type = "folder", Label = label, RootPath = root, CreatedAt = NowUnix() };
                sources[id] = s;
            }
            s.Label = Path.GetFileName(root); if (string.IsNullOrEmpty(s.Label)) s.Label = root;
            s.RootPath = root; s.Connected = true; if (s.Status != "watching") s.Status = "watching";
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
                    bool same = old.Mode == "full" && !old.Deleted && old.Size == e.Size && old.MtimeUtcTicks == e.MtimeUtcTicks && old.VersionId > 0;
                    if (same) { if (old.Error != null) { old.Error = null; changed = true; } continue; }
                    bool wasSameMeta = old.Size == e.Size && old.MtimeUtcTicks == e.MtimeUtcTicks && old.Mode == "pending" && !old.Deleted && old.Error == null;
                    if (!wasSameMeta)
                    {
                        old.Size = e.Size; old.MtimeUtcTicks = e.MtimeUtcTicks; old.Classification = e.Classification; old.Deleted = false; old.Error = null; old.Mode = "pending"; old.IsDir = false; old.Name = e.Name;
                        changed = true;
                        if (EnqueueTask(id, e.RelPath, "watchdog")) { /* queued */ }
                    }
                    else if (!old.Deleted)
                    {
                        // pending already: retry if not queued and backoff elapsed
                        EnqueueTask(id, e.RelPath, "watchdog");
                    }
                }
                else
                {
                    s.Entries[e.RelPath] = e;
                    changed = true;
                    EnqueueTask(id, e.RelPath, "watchdog");
                }
            }
            foreach (VxEntry old in s.Entries.Values)
            {
                if (!old.IsDir && !seen.Contains(old.RelPath) && !old.Deleted)
                {
                    old.Deleted = true; changed = true;
                    if (old.VersionId > 0)
                    {
                        AddEvent("deleted", (s.Label ?? s.Id) + ": " + old.RelPath + " (versions kept)");
                    }
                }
            }
            if (changed) { revision++; dirty = true; }
        }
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
            if (s == null || !s.Connected)
            {
                lock (stateLock) { queued.Remove(t.SourceId + "|" + t.RelPath); }
                continue;
            }
            VxEntry e;
            lock (stateLock)
            {
                if (!s.Entries.TryGetValue(t.RelPath, out e) || e.IsDir || e.Deleted) { queued.Remove(t.SourceId + "|" + t.RelPath); continue; }
                inFlightKey = t.SourceId + "|" + t.RelPath;
            }
            return t;
        }
    }

    static void ShadowTaskExecute(VxTask t)
    {
        VxSource s = GetSource(t.SourceId);
        if (s == null) return;
        string key = t.SourceId + "|" + t.RelPath;
        string abs = Path.Combine(s.RootPath, t.RelPath.Replace('/', '\\'));
        int prevVersion = 0;
        lock (stateLock) { VxEntry e; if (s.Entries.TryGetValue(t.RelPath, out e)) prevVersion = e.VersionId; }
        FileStream fs = null;
        try
        {
            FileInfo fi = new FileInfo(abs);
            if (!fi.Exists)
            {
                lock (stateLock)
                {
                    VxEntry e;
                    if (s.Entries.TryGetValue(t.RelPath, out e)) { e.Deleted = true; e.Mode = e.VersionId > 0 ? "full" : "pending"; }
                    revision++; dirty = true;
                }
                return;
            }
            long size = fi.Length, mt = fi.LastWriteTimeUtc.Ticks;
            fs = new FileStream(abs, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete, 65536, FileOptions.SequentialScan);
            byte[] buf = new byte[chunkBytes];
            List<VxChunkRef> manifest = new List<VxChunkRef>();
            long total = 0;
            string fileHash;
            using (SHA256 overall = SHA256.Create())
            {
                while (true)
                {
                    if (stopRequested) throw new OperationCanceledException("stop");
                    if (Interlocked.CompareExchange(ref deviceEvent, 0, 0) != 0) SyncDrives();
                    VxSource cur = GetSource(t.SourceId);
                    if (cur == null || !cur.Connected) throw new OperationCanceledException("source-offline");
                    int read = ReadFull(fs, buf, chunkBytes);
                    if (read <= 0) break;
                    string h = Sha256Hex(buf, 0, read);
                    EnsureChunk(h, buf, read);
                    overall.TransformBlock(buf, 0, read, null, 0);
                    manifest.Add(new VxChunkRef { Hash = h, Length = read });
                    total += read;
                    if (read < chunkBytes) break;
                }
                overall.TransformFinalBlock(new byte[0], 0, 0);
                fileHash = Hex(overall.Hash);
            }
            double now = NowUnix();
            lock (stateLock)
            {
                VxEntry e;
                if (!s.Entries.TryGetValue(t.RelPath, out e)) { e = new VxEntry { RelPath = t.RelPath, Name = t.RelPath.Substring(t.RelPath.LastIndexOf('/') + 1), IsDir = false }; s.Entries[t.RelPath] = e; }
                VxVersion latest = null;
                for (int i = s.Versions.Count - 1; i >= 0; i--) { if (s.Versions[i].RelPath.Equals(t.RelPath, StringComparison.OrdinalIgnoreCase)) { latest = s.Versions[i]; break; } }
                if (latest != null && latest.Hash == fileHash && latest.Size == total)
                {
                    e.Mode = "full"; e.Size = total; e.MtimeUtcTicks = mt; e.VersionId = latest.Id; e.Hash = fileHash; e.Deleted = false; e.Error = null; e.Classification = Classify(e.Name, total);
                }
                else
                {
                    int vid = nextVersionId++;
                    VxVersion v = new VxVersion { Id = vid, SourceId = s.Id, RelPath = t.RelPath, Name = Path.GetFileName(t.RelPath), Size = total, MtimeUtcTicks = mt, CreatedAt = now, Reason = t.Reason, Hash = fileHash, Chunks = manifest };
                    s.Versions.Add(v); versionsById[vid] = v;
                    e.Mode = "full"; e.Size = total; e.MtimeUtcTicks = mt; e.VersionId = vid; e.Hash = fileHash; e.Deleted = false; e.Error = null; e.Classification = Classify(e.Name, total); e.IsDir = false;
                    AddEvent("snapshot", (s.Label ?? s.Id) + ": " + t.RelPath + " (" + total + " bytes)");
                }
                s.LastScanAt = now;
                retryAfter.Remove(key);
                revision++; dirty = true;
            }
        }
        catch (OperationCanceledException)
        {
            lock (stateLock)
            {
                VxEntry e;
                if (s.Entries.TryGetValue(t.RelPath, out e)) { e.Mode = "pending"; }
                revision++; dirty = true;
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
                    e.Mode = e.VersionId > 0 ? "full" : "pending";
                }
                retryAfter[key] = NowUnix() + 25;
                revision++; dirty = true;
                if (!offline)
                {
                    AddEvent("error", t.RelPath + ": " + ex.Message);
                }
            }
        }
        finally
        {
            if (fs != null) { try { fs.Dispose(); } catch { } }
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
                    string want = s.Connected ? "watching" : "offline";
                    if (s.Status != want) { s.Status = want; revision++; dirty = true; }
                }
            }
        }
    }

    // ---------------------------------------------------------------- restore
    static string SafeTarget(string baseDir, string rel)
    {
        string root = Path.GetFullPath(baseDir).TrimEnd('\\');
        string[] parts = rel.Replace('\\', '/').Split(new char[] { '/' }, StringSplitOptions.RemoveEmptyEntries);
        string cur = root;
        foreach (string p in parts)
        {
            if (p == "." || p == ".." || p.IndexOf(':') >= 0 || p.IndexOfAny(Path.GetInvalidFileNameChars()) >= 0) throw new Exception("Unsafe relative path");
            cur = Path.Combine(cur, p);
        }
        string full = Path.GetFullPath(cur);
        if (!full.StartsWith(root + "\\", StringComparison.OrdinalIgnoreCase)) throw new Exception("Path escapes restore directory");
        return full;
    }

    static long RestoreVersionTo(string relPath, int versionId, string targetDir, out long bytes)
    {
        bytes = 0;
        VxVersion v;
        lock (stateLock) { versionsById.TryGetValue(versionId, out v); }
        if (v == null) throw new Exception("Version not found");
        string target = SafeTarget(targetDir, relPath);
        string parent = Path.GetDirectoryName(target);
        if (!string.IsNullOrEmpty(parent)) Directory.CreateDirectory(parent);
        string tmp = target + ".vxtmp";
        using (FileStream fs = new FileStream(tmp, FileMode.Create, FileAccess.Write, FileShare.None))
        {
            foreach (VxChunkRef cr in v.Chunks)
            {
                byte[] data = ReadChunk(cr.Hash);
                fs.Write(data, 0, data.Length);
                bytes += data.Length;
            }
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
            long logical = 0, fullBytes = 0, pendingBytes = 0, fullFiles = 0, pendingFiles = 0, filesTotal = 0, versionsTotal = 0;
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
                long tf = 0, tb = 0, ff = 0, fb = 0, pf = 0, pb = 0;
                foreach (VxEntry e in s.Entries.Values)
                {
                    if (e.IsDir || e.Deleted) continue;
                    tf++; tb += e.Size;
                    if (e.Mode == "full") { ff++; fb += e.Size; }
                    else if (e.Mode == "pending") { pf++; pb += e.Size; }
                }
                per[s.Id] = new long[] { tf, tb, ff, fb, pf, pb };
                filesTotal += tf; logical += tb; fullFiles += ff; fullBytes += fb; pendingFiles += pf; pendingBytes += pb; versionsTotal += s.Versions.Count;
            }
            long vaultBytes = chunkStored + indexBytes;
            long saved = logical > vaultBytes ? logical - vaultBytes : 0;
            double pct = logical > 0 ? Math.Round((double)saved * 1000.0 / (double)logical) / 10.0 : 0;
            sb.Append("{\"stats\":{");
            sb.Append("\"logical_source_bytes\":").Append(logical);
            sb.Append(",\"vault_bytes\":").Append(vaultBytes);
            sb.Append(",\"saved_bytes\":").Append(saved);
            sb.Append(",\"saved_percent\":").Append(Fmt(pct));
            sb.Append(",\"full_files\":").Append(fullFiles).Append(",\"full_bytes\":").Append(fullBytes);
            sb.Append(",\"proxy_files\":0,\"proxy_bytes\":0");
            sb.Append(",\"pending_files\":").Append(pendingFiles).Append(",\"pending_bytes\":").Append(pendingBytes);
            sb.Append(",\"files_total\":").Append(filesTotal);
            sb.Append(",\"unique_chunks\":").Append(chunks.Count);
            sb.Append(",\"chunk_plain_bytes\":").Append(chunkPlain).Append(",\"chunk_stored_bytes\":").Append(chunkStored);
            sb.Append(",\"versions\":").Append(versionsTotal).Append(",\"sources\":").Append(sources.Count);
            sb.Append(",\"revision\":").Append(revision);
            sb.Append(",\"watched_folders\":[");
            for (int i = 0; i < watchedFolders.Count; i++) { if (i > 0) sb.Append(','); sb.Append(JStr(watchedFolders[i])); }
            sb.Append("]}");
            sb.Append(",\"sources\":[");
            for (int i = 0; i < slist.Count; i++)
            {
                VxSource s = slist[i];
                long[] c = per[s.Id];
                if (i > 0) sb.Append(',');
                sb.Append("{\"id\":").Append(JStr(s.Id)).Append(",\"type\":").Append(JStr(s.Type)).Append(",\"label\":").Append(JStr(s.Label ?? s.Id)).Append(",\"root_path\":").Append(JStr(s.RootPath ?? "")).Append(",\"connected\":").Append(s.Connected ? "true" : "false").Append(",\"status\":").Append(JStr(s.Status ?? "")).Append(",\"total_files\":").Append(c[0]).Append(",\"total_bytes\":").Append(c[1]).Append(",\"full_files\":").Append(c[2]).Append(",\"full_bytes\":").Append(c[3]).Append(",\"proxy_files\":0,\"proxy_bytes\":0,\"pending_files\":").Append(c[4]).Append(",\"pending_bytes\":").Append(c[5]).Append(",\"versions\":").Append(s.Versions.Count).Append(",\"last_scan_at\":").Append(Fmt(s.LastScanAt)).Append(",\"scan_seconds\":").Append(Fmt(s.ScanSeconds)).Append(",\"blueprint_ready\":").Append(s.BlueprintReady ? "true" : "false").Append('}');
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

    static string BuildFilesJson(string sourceId)
    {
        lock (stateLock)
        {
            VxSource s;
            if (!sources.TryGetValue(sourceId, out s)) return null;
            Dictionary<string, int> vcount = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
            foreach (VxVersion v in s.Versions) { int c; vcount.TryGetValue(v.RelPath, out c); vcount[v.RelPath] = c + 1; }
            List<VxEntry> list = new List<VxEntry>(s.Entries.Values);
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
        int restored = 0, failed = 0;
        long restoredBytes = 0;
        List<string> errs = new List<string>();
        for (int i = 0; i < rels.Count; i++)
        {
            try { long b; RestoreVersionTo(rels[i], vids[i], targetDir, out b); restored++; restoredBytes += b; }
            catch (Exception ex) { failed++; if (errs.Count < 5) errs.Add(rels[i] + ": " + ex.Message); }
        }
        AddEvent("restore", label + " -> " + Path.GetFullPath(targetDir) + " (" + restored + " files)");
        StringBuilder sb = new StringBuilder();
        sb.Append("{\"ok\":true,\"restored\":").Append(restored).Append(",\"restored_bytes\":").Append(restoredBytes).Append(",\"failed\":").Append(failed).Append(",\"target_dir\":").Append(JStr(Path.GetFullPath(targetDir))).Append(",\"errors\":[");
        for (int i = 0; i < errs.Count; i++) { if (i > 0) sb.Append(','); sb.Append(JStr(errs[i])); }
        sb.Append("]}");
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
                    sb.Append("C\t").Append(c.Id).Append('\t').Append(c.Day).Append('\t').Append(Fmt(c.CreatedAt)).Append('\t').Append(c.Kind).Append('\t').Append(B64E(c.RelFile)).Append('\t').Append(B64E(c.CustomName)).Append('\t').Append(B64E(c.Preview)).Append('\t').Append(c.Size).Append('\t').Append(c.Width).Append('\t').Append(c.Height).Append('\t').Append(0).Append('\n');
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
                if (clips.Count > 5000) clips.RemoveRange(0, clips.Count - 5000);
            }
            SaveClipsNow();
        }
        catch (Exception e) { Log("add clip: " + e.Message); }
    }

    static void AddClipText(string text, string kind)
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
        AddClipRecord(c, data);
    }

    static void AddClipImage(System.Drawing.Image img)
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
        AddClipRecord(c, png);
    }

    static bool CaptureClipboard()
    {
        // Runs on the STA clipboard thread.
        if (System.Windows.Forms.Clipboard.ContainsText())
        {
            string text = System.Windows.Forms.Clipboard.GetText();
            if (!string.IsNullOrEmpty(text)) { AddClipText(text, "text"); return true; }
        }
        if (System.Windows.Forms.Clipboard.ContainsFileDropList())
        {
            System.Collections.Specialized.StringCollection fl = System.Windows.Forms.Clipboard.GetFileDropList();
            if (fl != null && fl.Count > 0)
            {
                StringBuilder sb = new StringBuilder();
                foreach (string f in fl) { if (sb.Length > 0) sb.Append("\r\n"); sb.Append(f); }
                AddClipText(sb.ToString(), "files");
                return true;
            }
        }
        if (System.Windows.Forms.Clipboard.ContainsImage())
        {
            using (System.Drawing.Image img = System.Windows.Forms.Clipboard.GetImage())
            {
                if (img != null) { AddClipImage(img); return true; }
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
            string kf = (kind ?? "").Trim().ToLowerInvariant();
            List<VxClip> items = new List<VxClip>();
            for (int i = clips.Count - 1; i >= 0; i--)
            {
                VxClip c = clips[i];
                if (!string.IsNullOrEmpty(day) && day != "all" && c.Day != day) continue;
                if (kf.Length > 0 && kf != "all" && c.Kind != kf) continue;
                if (ql.Length > 0) { string hay = (ClipDisplayName(c) + " " + (c.Preview ?? "")).ToLowerInvariant(); if (hay.IndexOf(ql) < 0) continue; }
                items.Add(c);
            }
            sb.Append("{\"total\":").Append(clips.Count).Append(",\"shown\":").Append(Math.Min(items.Count, 500)).Append(",\"truncated\":").Append(items.Count > 500 ? "true" : "false").Append(",\"days\":[");
            bool first = true;
            foreach (string d in days) { if (!first) sb.Append(','); first = false; sb.Append("{\"day\":").Append(JStr(d)).Append(",\"count\":").Append(counts[d]).Append('}'); }
            sb.Append("],\"items\":[");
            int max = Math.Min(items.Count, 500);
            for (int i = 0; i < max; i++)
            {
                VxClip c = items[i];
                if (i > 0) sb.Append(',');
                string ext = c.Kind == "image" ? "png" : "txt";
                sb.Append("{\"id\":").Append(c.Id).Append(",\"day\":").Append(JStr(c.Day)).Append(",\"created_at\":").Append(Fmt(c.CreatedAt)).Append(",\"kind\":").Append(JStr(c.Kind)).Append(",\"name\":").Append(JStr(ClipDisplayName(c))).Append(",\"custom_name\":").Append(JStr(c.CustomName ?? "")).Append(",\"auto_name\":").Append(JStr(ClipAutoName(c))).Append(",\"preview\":").Append(JStr(c.Preview ?? "")).Append(",\"size\":").Append(c.Size).Append(",\"width\":").Append(c.Width).Append(",\"height\":").Append(c.Height).Append(",\"ext\":").Append(JStr(ext)).Append('}');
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
            if (vid <= 0 || !versionsById.TryGetValue(vid, out v)) { error = "No stored full-shadow version for this file."; return false; }
            vSize = v.Size; vMtime = v.MtimeUtcTicks;
        }
        bool orig = (!string.IsNullOrEmpty(root) && Directory.Exists(root));
        string baseDir = orig ? root : Path.Combine(RestoreBaseDir(), SafeName(label));
        try
        {
            path = SafeTarget(baseDir, rel);
            RestoreVersionTo(rel, vid, baseDir, out bytes);
        }
        catch (Exception ex) { error = ex.Message; return false; }
        original = orig;
        if (orig)
        {
            lock (stateLock)
            {
                VxSource s; VxEntry e;
                if (sources.TryGetValue(sourceId, out s) && s.Entries.TryGetValue(rel, out e) && e.VersionId == vid)
                {
                    e.Deleted = false; e.Mode = "full"; e.Size = vSize; e.MtimeUtcTicks = vMtime; e.Error = null;
                    revision++; dirty = true;
                }
            }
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
        lock (stateLock)
        {
            VxSource s;
            if (!sources.TryGetValue(sourceId, out s)) return null;
            foreach (VxEntry e in s.Entries.Values) if (!e.IsDir && e.Deleted && e.VersionId > 0) rels.Add(e.RelPath);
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
        sb.Append("{\"ok\":true,\"restored\":").Append(restored).Append(",\"failed\":").Append(failed).Append(",\"restored_bytes\":").Append(totalBytes).Append(",\"fallback\":").Append(fallback).Append(",\"errors\":[");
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
            if (GetEnv("VX_NO_BROWSER") == "1") return;
            try { Process.Start(new ProcessStartInfo("http://127.0.0.1:" + PORT + "/") { UseShellExecute = true }); }
            catch (Exception e) { Log("browser open: " + e.Message); }
        }
        catch (Exception e) { Log("open portal: " + e.Message); }
    }

    static bool EnsurePortalListening()
    {
        lock (portalLock)
        {
            if (portalListener != null) { portalLastActivity = DateTime.UtcNow; return true; }
            try
            {
                TcpListener l = new TcpListener(IPAddress.Loopback, PORT);
                l.Start(32);
                portalListener = l;
                portalLastActivity = DateTime.UtcNow;
                Thread th = new Thread(PortalAcceptLoop);
                th.IsBackground = true; th.Name = "vx-portal"; th.Start();
                AddEvent("portal", "Recovery Portal opened on http://127.0.0.1:" + PORT);
                return true;
            }
            catch (Exception e) { Log("portal bind failed: " + e.Message); portalListener = null; return false; }
        }
    }

    static void StopPortal(string why)
    {
        TcpListener l;
        lock (portalLock) { l = portalListener; portalListener = null; sessions.Clear(); }
        if (l != null)
        {
            try { l.Stop(); } catch { }
            AddEvent("portal", "Recovery Portal closed (" + why + ")");
        }
    }

    static void PortalAcceptLoop()
    {
        while (true)
        {
            TcpListener l;
            lock (portalLock) { l = portalListener; }
            if (l == null) break;
            try
            {
                if (!l.Pending())
                {
                    if ((DateTime.UtcNow - portalLastActivity).TotalSeconds > portalIdleSeconds) { StopPortal("idle"); break; }
                    Thread.Sleep(25); continue;
                }
                TcpClient c = l.AcceptTcpClient();
                portalLastActivity = DateTime.UtcNow;
                try { HandleClient(c); } catch (Exception e) { Log("portal request: " + e.Message); }
                try { c.Close(); } catch { }
            }
            catch (SocketException) { bool same; lock (portalLock) { same = (portalListener == l); } if (!same) break; Thread.Sleep(50); }
            catch (InvalidOperationException) { break; }
            catch (Exception e) { Log("portal loop: " + e.Message); Thread.Sleep(80); }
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
            if ((DateTime.UtcNow - t).TotalHours > 6) { sessions.Remove(tok); return false; }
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
            if (method == "POST" && path == "/api/clips/clear")
            {
                Dictionary<string, string> form = ParseQuery(bodyText);
                string day = Q(form, "day").Trim();
                if (day.Length == 0 || day == "all") { SendJson(ns, 400, "{\"error\":\"Pick a specific day to clear.\"}", null); return; }
                int removed = 0;
                lock (clipLock)
                {
                    for (int i = clips.Count - 1; i >= 0; i--)
                    {
                        if (clips[i].Day == day)
                        {
                            try { string f = ClipFullPath(clips[i]); if (File.Exists(f)) File.Delete(f); } catch { }
                            clips.RemoveAt(i); removed++;
                        }
                    }
                }
                if (removed > 0) { SaveClipsNow(); revision++; }
                SendJson(ns, 200, "{\"ok\":true,\"removed\":" + removed + "}", null);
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
                int rOk = 0, rFail = 0, rFallback = 0; long rBytes = 0;
                List<string> rErrs = new List<string>();
                foreach (string raw in rels)
                {
                    string rel = raw.Trim(); if (rel.Length == 0) continue;
                    string rpath, err; bool orig; long bytes;
                    if (RestoreOneFileCore(sid, rel, out rpath, out orig, out bytes, out err)) { rOk++; rBytes += bytes; if (!orig) rFallback++; }
                    else { rFail++; if (rErrs.Count < 5) rErrs.Add(rel + ": " + err); }
                }
                StringBuilder rj = new StringBuilder();
                rj.Append("{\"ok\":true,\"restored\":").Append(rOk).Append(",\"failed\":").Append(rFail).Append(",\"restored_bytes\":").Append(rBytes).Append(",\"fallback\":").Append(rFallback).Append(",\"errors\":[");
                for (int i = 0; i < rErrs.Count; i++) { if (i > 0) rj.Append(','); rj.Append(JStr(rErrs[i])); }
                rj.Append("]}");
                SendJson(ns, 200, rj.ToString(), null);
                return;
            }
            if (method == "POST" && path == "/api/folders/add")
            {
                Dictionary<string, string> form = ParseQuery(bodyText);
                string full = SafeFullPath(Q(form, "path"));
                if (full == null || !Directory.Exists(full)) { SendJson(ns, 400, "{\"error\":\"Folder does not exist.\"}", null); return; }
                lock (stateLock)
                {
                    if (!watchedFolders.Exists(delegate(string w) { return w.Equals(full, StringComparison.OrdinalIgnoreCase); })) { watchedFolders.Add(full); dirty = true; }
                }
                SaveConfig();
                VxSource fs = EnsureFolderSource(full, true);
                SendJson(ns, 200, "{\"ok\":true,\"id\":" + JStr(fs != null ? fs.Id : "") + ",\"path\":" + JStr(full) + "}", null);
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
                AddEvent("watch-removed", full);
                SendJson(ns, 200, "{\"ok\":true}", null);
                return;
            }
            if (method == "POST" && path == "/api/stop")
            {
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
        dataDir = Path.Combine(baseDir, "launcher");
        chunksDir = Path.Combine(dataDir, "chunks");
        indexFile = Path.Combine(dataDir, "index.txt");
        cfgFile = Path.Combine(dataDir, "config.txt");
        authFile = Path.Combine(dataDir, "auth.txt");
        logFile = Path.Combine(dataDir, "launcher.log");
        openFlagFile = Path.Combine(dataDir, "open.flag");
        stopFlagFile = Path.Combine(dataDir, "stop.flag");
        clipsDir = Path.Combine(dataDir, "clips");
        clipsFile = Path.Combine(dataDir, "clips.txt");
        eventsFile = Path.Combine(dataDir, "events.txt");
        Directory.CreateDirectory(chunksDir);
        Directory.CreateDirectory(clipsDir);
        try
        {
            systemRootDrive = Path.GetPathRoot(Environment.SystemDirectory);
            if (string.IsNullOrEmpty(systemRootDrive)) systemRootDrive = "C:\\";
        }
        catch { systemRootDrive = "C:\\"; }

        bool createdNew;
        appMutex = new Mutex(true, "Local\\VexelShadowCore_Launcher_v1", out createdNew);
        if (!createdNew)
        {
            try { File.WriteAllText(openFlagFile, "open"); } catch { }
            Log("second launch detected -> requested portal open");
            return;
        }

        Log("VexelShadowCore launcher engine starting (data=" + dataDir + ")");
        LoadConfig();
        LoadIndex();
        LoadClips();
        LoadEvents();
        foreach (string wf in new List<string>(watchedFolders))
        {
            if (Directory.Exists(wf)) EnsureFolderSource(wf, false);
        }

        StartUiThread();
        StartClipboardThread();
        Thread.Sleep(250);
        bool hk = false, dev = false;
        try { if (win != null) { hk = win.HotkeyOk; dev = win.DeviceOk; } } catch { }
        if (!hk) AddEvent("hotkey", "Ctrl+Alt+S could not be registered (another app may own it) - run VexelShadow.bat again or open VexelShadowCore from the Start Menu");
        AddEvent("engine", "Launcher engine started silently (hotkey " + (hk ? "ready" : "unavailable") + ", drive events " + (dev ? "ready" : "polling") + ")");
        if (!HasPassword())
        {
            Thread.Sleep(350);
            OpenPortal();
        }

        double nextDrivePoll = 0, nextFolderPoll = 0, nextStatusAt = 0;
        while (!stopRequested)
        {
            try
            {
                double now = NowUnix();
                if (Interlocked.CompareExchange(ref deviceEvent, 0, 0) != 0) { SyncDrives(); nextDrivePoll = now + 2.0; }
                if (now >= nextDrivePoll) { SyncDrives(); nextDrivePoll = now + 2.0; }
                if (now >= nextFolderPoll)
                {
                    PollFolders();
                    nextFolderPoll = now + (folderPollMs / 1000.0);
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
