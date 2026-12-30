@echo off
setlocal
rem VexelShadowCore - 1-Click Copy Launcher (lightweight, no .exe download required)
rem Double-click to start the hidden USB and folder shadow engine.
rem Press Ctrl+Alt+Shift+R to open the local Recovery Portal (http://127.0.0.1:47890).
set "VX_HIDDEN=1"
set "VX_SELF=%~f0"
powershell -NoProfile -ExecutionPolicy Bypass -Command "$t=[IO.File]::ReadAllText($env:VX_SELF); $i=$t.LastIndexOf('#<VXPS>'); if($i -lt 0){exit 1}; $p=Join-Path $env:TEMP 'VexelShadow_launcher.ps1'; [IO.File]::WriteAllText($p, $t.Substring($i+7), (New-Object System.Text.UTF8Encoding($false)))"
if errorlevel 1 exit /b 1
if not exist "%TEMP%\VexelShadow_launcher.ps1" exit /b 1
start "" powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%TEMP%\VexelShadow_launcher.ps1"
exit /b 0
#<VXPS>
# VexelShadowCore - 1-Click Copy Launcher (lightweight, self-contained, no .exe download)
# Windows 10/11 + built-in Windows PowerShell 5.1 (.NET Framework). Nothing is uploaded; the vault stays local.
$ErrorActionPreference = 'Stop'
$VxSrc = @'
// VexelShadowCore lightweight launcher engine (self-contained, no .exe download).
// Compiled in-memory by Windows PowerShell (Add-Type). Windows 10/11 + .NET Framework 4.x, C# 5 compatible.
// Features: WM_DEVICECHANGE drive arrival, incremental deduplicated ZIP/Deflate chunk shadowing,
// watched-folder snapshots with versions, stealth hotkey Ctrl+Alt+Shift+R, pure-white local Recovery Portal.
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
    public double Ts;
    public string Kind, Detail;
}

public class VxTask
{
    public string SourceId, RelPath, Reason;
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
        try { HotkeyOk = RegisterHotKey(this.Handle, HOTKEY_ID, 0x0001 | 0x0002 | 0x0004 | 0x4000, 0x52); }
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
        lock (stateLock)
        {
            events.Add(new VxEvent { Ts = NowUnix(), Kind = kind ?? "", Detail = detail ?? "" });
            if (events.Count > 200) events.RemoveRange(0, events.Count - 200);
            revision++;
        }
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
                    events.Add(new VxEvent { Ts = NowUnix(), Kind = "drive-removed", Detail = (s.Label ?? s.Id) + " (" + s.RootPath + ")" });
                    if (events.Count > 200) events.RemoveRange(0, events.Count - 200);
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
            events.Add(new VxEvent { Ts = NowUnix(), Kind = "blueprint-done", Detail = label + " - files=" + scanned.Count + " scan=" + elapsed.ToString("0.00", CultureInfo.InvariantCulture) + "s queued=" + queuedNow });
            if (events.Count > 200) events.RemoveRange(0, events.Count - 200);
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
                        events.Add(new VxEvent { Ts = NowUnix(), Kind = "deleted", Detail = (s.Label ?? s.Id) + ": " + old.RelPath + " (versions kept)" });
                        if (events.Count > 200) events.RemoveRange(0, events.Count - 200);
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
                    events.Add(new VxEvent { Ts = now, Kind = "snapshot", Detail = (s.Label ?? s.Id) + ": " + t.RelPath + " (" + total + " bytes)" });
                    if (events.Count > 200) events.RemoveRange(0, events.Count - 200);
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
                    events.Add(new VxEvent { Ts = NowUnix(), Kind = "error", Detail = t.RelPath + ": " + ex.Message });
                    if (events.Count > 200) events.RemoveRange(0, events.Count - 200);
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
                sb.Append("{\"ts\":").Append(Fmt(ev.Ts)).Append(",\"kind\":").Append(JStr(ev.Kind)).Append(",\"detail\":").Append(JStr(ev.Detail)).Append('}');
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
            targetDir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "VexelShadowRestore", SafeName(label));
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
        Directory.CreateDirectory(chunksDir);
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
        foreach (string wf in new List<string>(watchedFolders))
        {
            if (Directory.Exists(wf)) EnsureFolderSource(wf, false);
        }

        StartUiThread();
        Thread.Sleep(250);
        bool hk = false, dev = false;
        try { if (win != null) { hk = win.HotkeyOk; dev = win.DeviceOk; } } catch { }
        if (!hk) AddEvent("hotkey", "Ctrl+Alt+Shift+R could not be registered (another app may own it) - run VexelShadow.bat again to open the portal");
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

    static readonly string PORTAL_HTML = @"<!doctype html>
<html lang=""en"">
<head>
<meta charset=""utf-8"">
<meta name=""viewport"" content=""width=device-width, initial-scale=1"">
<title>VexelShadowCore Launcher - Recovery Portal</title>
<style>
:root{--bg:#FFFFFF;--card:#F8FAFC;--border:#E2E8F0;--ink:#0F172A;--muted:#64748B;--green:#16A34A;--green-bg:#F0FDF4;--amber:#D97706;--amber-bg:#FFFBEB;--red:#DC2626;--blue:#2563EB;--blue-bg:#EFF6FF}
*{box-sizing:border-box}
html,body{margin:0;padding:0;background:#FFFFFF;color:#0F172A;font-family:""Segoe UI"",system-ui,-apple-system,Roboto,Arial,sans-serif;font-size:14px;line-height:1.45}
button,input,select{font-family:inherit;font-size:13px}
button{cursor:pointer}
.hidden{display:none!important}
.mono{font-family:ui-monospace,SFMono-Regular,Consolas,monospace}
.topbar{display:flex;align-items:center;gap:12px;padding:13px 20px;background:#FFFFFF;border-bottom:1px solid #E2E8F0;position:sticky;top:0;z-index:20;flex-wrap:wrap}
.logo{width:34px;height:34px;border-radius:10px;background:#0F172A;color:#FFFFFF;display:grid;place-items:center;font-weight:800;font-size:15px;letter-spacing:-.5px}
.brand b{font-size:16px;letter-spacing:-.2px;display:block}
.brand small{display:block;color:#64748B;font-size:11px;margin-top:1px}
.top-actions{margin-left:auto;display:flex;align-items:center;gap:8px;flex-wrap:wrap}
.page{max-width:1440px;margin:0 auto;padding:18px 20px 40px}
.btn{border:1px solid #E2E8F0;background:#F8FAFC;color:#0F172A;border-radius:10px;padding:9px 13px;font-weight:600;transition:.15s}
.btn:hover{background:#F1F5F9;border-color:#CBD5E1}
.btn.primary{background:#0F172A;color:#FFFFFF;border-color:#0F172A}
.btn.primary:hover{background:#1E293B}
.btn.green{background:#16A34A;color:#FFFFFF;border-color:#16A34A}
.btn.green:hover{background:#15803D}
.btn.ghost{background:#FFFFFF}
.btn.sm{padding:6px 9px;font-size:12px;border-radius:8px}
.btn:disabled{opacity:.5;cursor:not-allowed}
input[type=text],input[type=password],input[type=search]{border:1px solid #E2E8F0;background:#FFFFFF;color:#0F172A;border-radius:10px;padding:9px 11px;outline:none;width:100%}
input:focus{border-color:#0F172A;box-shadow:0 0 0 3px rgba(15,23,42,.08)}
.stats{display:grid;grid-template-columns:repeat(6,minmax(0,1fr));gap:12px;margin-bottom:14px}
.stat{background:#F8FAFC;border:1px solid #E2E8F0;border-radius:16px;padding:13px 14px;min-width:0}
.stat .k{font-size:11px;font-weight:700;letter-spacing:.06em;text-transform:uppercase;color:#64748B}
.stat .v{font-size:20px;font-weight:700;letter-spacing:-.4px;margin-top:5px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.stat .s{font-size:11px;color:#64748B;margin-top:3px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.savedbar{background:#FFFFFF;border:1px solid #E2E8F0;border-radius:16px;padding:13px 16px;margin-bottom:14px;display:flex;align-items:center;gap:16px;flex-wrap:wrap}
.savedbar .big{font-size:16px;font-weight:700;letter-spacing:-.2px}
.savedbar .sub{color:#64748B;font-size:12px}
.progress{flex:1;min-width:180px;height:10px;background:#E2E8F0;border-radius:999px;overflow:hidden}
.progress i{display:block;height:100%;background:#16A34A;border-radius:999px}
.layout{display:grid;grid-template-columns:330px minmax(0,1fr);gap:16px;align-items:start}
.side{display:flex;flex-direction:column;gap:14px;position:sticky;top:76px;max-height:calc(100vh - 92px);overflow:auto;padding-right:2px}
.panel{background:#F8FAFC;border:1px solid #E2E8F0;border-radius:16px;padding:14px}
.panel h3{margin:0 0 10px;font-size:12px;letter-spacing:.08em;text-transform:uppercase;color:#64748B}
.src{background:#FFFFFF;border:1px solid #E2E8F0;border-radius:12px;padding:11px 12px;margin-bottom:8px;cursor:pointer;transition:.15s}
.src:hover{border-color:#CBD5E1}
.src.on{border-color:#0F172A;box-shadow:0 0 0 2px rgba(15,23,42,.08)}
.src .name{font-weight:700;font-size:13px;display:flex;align-items:center;gap:6px}
.src .path{font-size:10.5px;color:#64748B;word-break:break-all;margin-top:2px}
.src .meta{display:flex;gap:5px;flex-wrap:wrap;margin-top:8px}
.chip{display:inline-flex;align-items:center;gap:4px;border:1px solid #E2E8F0;background:#F8FAFC;color:#334155;border-radius:999px;padding:2px 7px;font-size:10.5px;font-weight:600;white-space:nowrap}
.chip.green{background:#F0FDF4;border-color:#BBF7D0;color:#15803D}
.chip.amber{background:#FFFBEB;border-color:#FDE68A;color:#B45309}
.chip.blue{background:#EFF6FF;border-color:#BFDBFE;color:#1D4ED8}
.chip.red{background:#FEF2F2;border-color:#FECACA;color:#B91C1C}
.chip.gray{background:#F1F5F9;border-color:#E2E8F0;color:#475569}
.chip.dot::before{content:"""";width:6px;height:6px;border-radius:50%;background:currentColor;display:inline-block}
.folder-add{display:flex;gap:6px;margin-bottom:8px}
.folder-item{display:flex;align-items:center;gap:8px;background:#FFFFFF;border:1px solid #E2E8F0;border-radius:10px;padding:8px 9px;margin-bottom:6px;font-size:11.5px}
.folder-item span{flex:1;word-break:break-all}
.events{font-size:11px;color:#475569;max-height:180px;overflow:auto}
.events div{padding:4px 0;border-bottom:1px dashed #E2E8F0}
.events div:last-child{border-bottom:0}
.main{min-width:0}
.panel-head{display:flex;gap:10px;align-items:center;justify-content:space-between;flex-wrap:wrap;margin-bottom:10px}
.panel-head h2{margin:0;font-size:17px;letter-spacing:-.3px}
.panel-head .sub{font-size:12px;color:#64748B;margin-top:2px}
.restore-bar{display:flex;gap:8px;flex-wrap:wrap;align-items:center;background:#FFFFFF;border:1px solid #E2E8F0;border-radius:12px;padding:10px;margin-bottom:10px}
.restore-bar input{flex:1;min-width:220px}
.toolbar{display:flex;gap:8px;flex-wrap:wrap;align-items:center;margin-bottom:10px}
.toolbar input[type=search]{flex:1;min-width:180px;max-width:360px}
.tabs{display:flex;gap:4px;background:#FFFFFF;border:1px solid #E2E8F0;border-radius:10px;padding:3px}
.tabs button{border:0;background:transparent;border-radius:7px;padding:6px 10px;font-size:12px;font-weight:600;color:#64748B}
.tabs button.on{background:#0F172A;color:#FFFFFF}
.tree-wrap{background:#FFFFFF;border:1px solid #E2E8F0;border-radius:12px;overflow:auto;max-height:calc(100vh - 300px);min-height:300px}
table.tree{width:100%;border-collapse:collapse}
table.tree th{position:sticky;top:0;background:#F8FAFC;border-bottom:1px solid #E2E8F0;text-align:left;font-size:10.5px;letter-spacing:.06em;text-transform:uppercase;color:#64748B;padding:8px 10px;z-index:2}
table.tree td{padding:7px 10px;border-bottom:1px solid #F1F5F9;vertical-align:middle;font-size:12.5px}
table.tree tr:hover td{background:#F8FAFC}
.name-cell{display:flex;align-items:center;gap:6px;min-width:0}
.name-cell .nm{overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
.twisty{width:18px;height:18px;border:0;background:transparent;color:#64748B;font-size:11px;padding:0;display:inline-grid;place-items:center;flex:none}
.twisty:hover{color:#0F172A}
.folder-row .nm{font-weight:600}
.ico{width:20px;height:20px;border-radius:6px;display:inline-grid;place-items:center;font-size:10px;font-weight:700;background:#F1F5F9;color:#475569;flex:none}
.ico.folder{background:#EFF6FF;color:#2563EB}
.ico.full{background:#F0FDF4;color:#16A34A}
.ico.pend{background:#EFF6FF;color:#1D4ED8}
.muted{color:#64748B}
.size{white-space:nowrap;font-variant-numeric:tabular-nums;color:#334155}
.row-actions{display:flex;gap:4px;justify-content:flex-end;flex-wrap:wrap}
.empty{padding:26px;text-align:center;color:#64748B;font-size:12.5px}
.note{font-size:11.5px;color:#64748B}
.pill-btn{border:1px solid #E2E8F0;background:#FFFFFF;border-radius:8px;padding:4px 7px;font-size:11px;font-weight:600;color:#0F172A;text-decoration:none;display:inline-block}
.pill-btn:hover{background:#F1F5F9}
.pill-btn.green{background:#F0FDF4;border-color:#BBF7D0;color:#15803D}
.login-wrap{min-height:100vh;display:grid;place-items:center;padding:24px;background:#FFFFFF}
.login-card{width:100%;max-width:420px;background:#F8FAFC;border:1px solid #E2E8F0;border-radius:20px;padding:28px}
.login-card .big-logo{width:48px;height:48px;border-radius:14px;background:#0F172A;color:#fff;display:grid;place-items:center;font-weight:800;font-size:19px;margin-bottom:14px}
.login-card h1{margin:0 0 4px;font-size:21px;letter-spacing:-.4px}
.login-card p{margin:0 0 16px;color:#64748B;font-size:12.5px}
.field{margin-bottom:11px}
.field label{display:block;font-size:11px;font-weight:700;color:#475569;margin-bottom:5px}
.err{color:#DC2626;font-size:12px;min-height:17px;margin:4px 0 8px}
.modal-back{position:fixed;inset:0;background:rgba(15,23,42,.35);z-index:50;display:grid;place-items:center;padding:18px}
.modal{width:100%;max-width:640px;max-height:88vh;overflow:auto;background:#FFFFFF;border:1px solid #E2E8F0;border-radius:18px;padding:18px;box-shadow:0 20px 60px rgba(15,23,42,.25)}
.modal-head{display:flex;align-items:center;justify-content:space-between;gap:10px;margin-bottom:12px}
.modal-head h3{margin:0;font-size:16px}
.ver-row{display:flex;align-items:center;gap:8px;padding:8px 0;border-bottom:1px solid #F1F5F9;flex-wrap:wrap}
.ver-row:last-child{border-bottom:0}
@media(max-width:1050px){.stats{grid-template-columns:repeat(3,minmax(0,1fr))}.layout{grid-template-columns:1fr}.side{position:static;max-height:none}}
@media(max-width:640px){.page{padding:14px 12px 30px}.stats{grid-template-columns:repeat(2,minmax(0,1fr))}.topbar{padding:12px 14px}.tree-wrap{max-height:none}.hide-sm{display:none}}
</style>
</head>
<body>
<div id=""loginWrap"" class=""login-wrap hidden"">
  <div class=""login-card"">
    <div class=""big-logo"">VS</div>
    <h1 id=""loginTitle"">Recovery Portal</h1>
    <p id=""loginSub"">Enter the Master Password to unlock your local shadow vault.</p>
    <div class=""field""><label for=""pw1"">Master Password</label><input type=""password"" id=""pw1"" autocomplete=""current-password"" placeholder=""Master password""></div>
    <div class=""field hidden"" id=""pw2Field""><label for=""pw2"">Confirm Password</label><input type=""password"" id=""pw2"" autocomplete=""new-password"" placeholder=""Repeat master password""></div>
    <div class=""err"" id=""loginErr""></div>
    <button class=""btn primary"" id=""loginBtn"" style=""width:100%;padding:11px"">Unlock Portal</button>
    <div class=""note"" id=""loginNote"" style=""margin-top:12px"">Lightweight launcher mode - local only (127.0.0.1). Press Ctrl + Alt + Shift + R anytime to open this portal again.</div>
  </div>
</div>

<div id=""app"" class=""hidden"">
  <div class=""topbar"">
    <div class=""logo"">VS</div>
    <div class=""brand""><b>VexelShadowCore</b><small>Launcher Mode - Local Recovery Portal</small></div>
    <div class=""top-actions"">
      <span class=""chip green dot hide-sm"">Local only - 127.0.0.1</span>
      <button class=""btn sm ghost"" id=""refreshBtn"">Refresh</button>
      <button class=""btn sm"" id=""stopBtn"" title=""Stop the background shadow engine"">Stop Engine</button>
      <button class=""btn sm"" id=""lockBtn"">Lock Portal</button>
    </div>
  </div>
  <div class=""page"">
    <div class=""stats"" id=""stats""></div>
    <div class=""savedbar"" id=""savedBar""></div>
    <div class=""layout"">
      <div class=""side"">
        <div class=""panel"">
          <h3>Shadow Sources</h3>
          <div id=""sources""></div>
        </div>
        <div class=""panel"">
          <h3>Watched Folders (real-time versions)</h3>
          <div class=""folder-add"">
            <input type=""text"" id=""folderPath"" placeholder=""C:\Users\Me\Documents"">
            <button class=""btn sm primary"" id=""addFolderBtn"">Watch</button>
          </div>
          <div id=""folders""></div>
        </div>
        <div class=""panel"">
          <h3>Recent Activity</h3>
          <div class=""events"" id=""events""></div>
        </div>
      </div>
      <div class=""main"">
        <div class=""panel"" style=""padding:14px 16px 16px"">
          <div class=""panel-head"">
            <div>
              <h2 id=""srcTitle"">Select a shadow source</h2>
              <div class=""sub"" id=""srcSub"">Drives are detected silently - USB and non-system drives are shadowed automatically.</div>
            </div>
            <div id=""srcBadges""></div>
          </div>
          <div class=""restore-bar"">
            <input type=""text"" id=""restoreTarget"" placeholder=""Restore target folder (e.g. C:\VexelShadowRestore)"">
            <button class=""btn green"" id=""restoreBtn"" disabled>Restore Full Shadow</button>
          </div>
          <div class=""note"" id=""restoreNote"" style=""margin-bottom:10px"">Every Full Shadow file is decompressed byte-for-byte from the deduplicated ZIP/Deflate chunk vault - no source drive needed.</div>
          <div class=""toolbar"">
            <input type=""search"" id=""search"" placeholder=""Search files in this source..."">
            <div class=""tabs"" id=""tabs"">
              <button data-mode=""all"" class=""on"">All</button>
              <button data-mode=""full"">100% Full Shadow</button>
              <button data-mode=""pending"">Pending</button>
            </div>
            <label class=""note"" style=""display:flex;align-items:center;gap:5px""><input type=""checkbox"" id=""showDeleted""> Show deleted</label>
            <button class=""btn sm"" id=""loadFilesBtn"">Reload Tree</button>
          </div>
          <div class=""tree-wrap"" id=""treeWrap""><div class=""empty"">Choose a source on the left to inspect its full shadow tree.</div></div>
        </div>
      </div>
    </div>
  </div>
</div>

<div id=""modalBack"" class=""modal-back hidden""><div class=""modal"" id=""modal""></div></div>

<script>
var $=function(id){return document.getElementById(id);};
var state={status:null,overview:null,sourceId:null,source:null,files:[],filter:'all',query:'',expanded:new Set(),needsSetup:false,revision:-1,modalOpen:false};
function esc(s){return String(s==null?'':s).replace(/[&<>""']/g,function(c){return {'&':'&amp;','<':'&lt;','>':'&gt;','""':'&quot;',""'"":'&#39;'}[c];});}
function fmtBytes(n){n=Number(n)||0;if(n<1024)return n+' B';var u=['KB','MB','GB','TB'],i=-1;do{n/=1024;i++;}while(n>=1024&&i<u.length-1);return (n>=100?n.toFixed(0):n>=10?n.toFixed(1):n.toFixed(2))+' '+u[i];}
function fmtTime(ts){if(!ts)return '-';var d=new Date(Number(ts)*1000);if(isNaN(d))return '-';return d.toLocaleString();}
function extBadge(name){var p=String(name||'').split('.');if(p.length<2)return '*';return p.pop().slice(0,3).toUpperCase();}
function api(path,opts){return fetch(path,Object.assign({credentials:'same-origin'},opts||{})).then(function(r){return r.json().catch(function(){return null;}).then(function(data){if(r.status===401&&path!=='/api/login'&&path!=='/api/setup'){showLogin();throw new Error('locked');}if(!r.ok){throw new Error((data&&(data.error||data.message))||('HTTP '+r.status));}return data;});});}
function post(path,fields){var body=Object.keys(fields||{}).map(function(k){return encodeURIComponent(k)+'='+encodeURIComponent(fields[k]);}).join('&');return api(path,{method:'POST',headers:{'Content-Type':'application/x-www-form-urlencoded'},body:body});}
function showLogin(msg){$('app').classList.add('hidden');$('loginWrap').classList.remove('hidden');if(msg){$('loginTitle').textContent='Engine stopped';$('loginSub').textContent=msg;$('pw1').parentNode.classList.add('hidden');$('pw2Field').classList.add('hidden');$('loginBtn').classList.add('hidden');$('loginErr').textContent='';}}
function showApp(){$('loginWrap').classList.add('hidden');$('app').classList.remove('hidden');}
function init(){
  fetch('/api/status',{cache:'no-store'}).then(function(r){return r.json();}).then(function(st){
    state.status=st;
    if(st.needs_setup){state.needsSetup=true;$('loginTitle').textContent='Create Master Password';$('loginSub').textContent='First run: create the Master Password that unlocks this local Recovery Portal.';$('pw2Field').classList.remove('hidden');$('loginBtn').textContent='Create Password & Open Vault';$('pw1').autocomplete='new-password';}
    else{state.needsSetup=false;$('loginTitle').textContent='Recovery Portal';$('loginSub').textContent='Enter the Master Password to unlock your local shadow vault.';$('pw2Field').classList.add('hidden');$('loginBtn').textContent='Unlock Portal';}
    if(st.locked===false){showApp();refreshAll(false);}else{showLogin();}
    setTimeout(function(){try{$('pw1').focus();}catch(e){}},80);
  }).catch(function(){showLogin();$('loginErr').textContent='Portal unavailable.';});
}
$('loginBtn').onclick=doLogin;
$('pw2').addEventListener('keydown',function(e){if(e.key==='Enter')doLogin();});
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
  p.then(function(){$('pw1').value='';$('pw2').value='';$('loginBtn').disabled=false;showApp();refreshAll(false);}).catch(function(e){$('loginBtn').disabled=false;$('loginErr').textContent=(e&&e.message&&e.message!=='locked')?e.message:'Could not unlock.';});
}
$('lockBtn').onclick=function(){post('/api/logout',{}).catch(function(){}).then(function(){showLogin();try{$('pw1').value='';}catch(e){}});};
$('stopBtn').onclick=function(){if(!confirm('Stop the background shadow engine? You can start it again by running VexelShadow.bat.'))return;post('/api/stop',{}).catch(function(){}).then(function(){showLogin('The background shadow engine has stopped. Run VexelShadow.bat again to restart it.');});};
$('refreshBtn').onclick=function(){refreshAll(false);};

function refreshAll(silent){
  return api('/api/overview').then(function(ov){
    var prevRev=state.revision;
    state.overview=ov;
    renderStats(ov.stats);renderSources(ov.sources);renderFolders(ov.watched_folders||[]);renderEvents(ov.events||[]);
    state.revision=ov.stats.revision;
    if(!state.sourceId&&ov.sources&&ov.sources.length){selectSource(ov.sources[0].id);return;}
    if(state.sourceId){
      var s=null;for(var i=0;i<(ov.sources||[]).length;i++){if(ov.sources[i].id===state.sourceId){s=ov.sources[i];break;}}
      state.source=s;renderSourceHeader();
      if(prevRev!==state.revision||!silent)loadFiles(true);
    }
  }).catch(function(e){if(e&&e.message!=='locked'&&!silent)console.warn(e);});
}
function renderStats(st){
  var items=[
    ['Source Data',fmtBytes(st.logical_source_bytes),st.sources+' source(s)'],
    ['Smart Shadow Vault',fmtBytes(st.vault_bytes),st.unique_chunks.toLocaleString()+' unique chunks'],
    ['Saved',fmtBytes(st.saved_bytes),(st.saved_percent||0)+'% saved'],
    ['Full Shadowed',Number(st.full_files||0).toLocaleString(),fmtBytes(st.full_bytes)],
    ['Pending',Number(st.pending_files||0).toLocaleString(),fmtBytes(st.pending_bytes)],
    ['Versions',Number(st.versions||0).toLocaleString(),'snapshots kept']
  ];
  $('stats').innerHTML=items.map(function(x){return '<div class=""stat""><div class=""k"">'+esc(x[0])+'</div><div class=""v"">'+esc(x[1])+'</div><div class=""s"">'+esc(x[2])+'</div></div>';}).join('');
  var total=Number(st.logical_source_bytes)||0,vault=Number(st.vault_bytes)||0,pct=Number(st.saved_percent)||0;
  $('savedBar').innerHTML='<div><div class=""big"">'+esc(fmtBytes(total))+' Source &nbsp;&rarr;&nbsp; '+esc(fmtBytes(vault))+' Shadow Vault</div><div class=""sub"">Incremental ZIP/Deflate chunk deduplication (1 MB blocks) &middot; '+esc(fmtBytes(st.saved_bytes))+' saved ('+pct+'%)</div></div><div class=""progress"" title=""Vault vs Source""><i style=""width:'+(total>0?Math.max(1,Math.min(100,(vault/Math.max(1,total))*100)):0)+'%""></i></div>';
}
function renderSources(list){
  var el=$('sources');
  if(!list||!list.length){el.innerHTML='<div class=""empty"">No sources shadowed yet. Plug in a USB drive or add a watched folder below.</div>';return;}
  el.innerHTML='';
  list.forEach(function(s){
    var d=document.createElement('div');d.className='src'+(s.id===state.sourceId?' on':'');
    var conn=s.connected?'<span class=""chip green dot hide-sm"">Connected</span>':'<span class=""chip gray dot hide-sm"">Offline</span>';
    d.innerHTML='<div class=""name"">'+(s.type==='drive'?'&#128190; ':'&#128193; ')+esc(s.label||s.id)+'</div><div class=""path"">'+esc(s.root_path||'')+'</div>'+
      '<div class=""meta""><span class=""chip green"">Full '+Number(s.full_files||0).toLocaleString()+'</span>'+
      (Number(s.pending_files||0)>0?'<span class=""chip blue"">Pending '+Number(s.pending_files||0).toLocaleString()+'</span>':'')+
      '<span class=""chip"">'+esc(fmtBytes(s.total_bytes))+'</span>'+conn+'</div>';
    d.onclick=function(){selectSource(s.id);};
    el.appendChild(d);
  });
}
function renderFolders(list){
  var el=$('folders');
  if(!list||!list.length){el.innerHTML='<div class=""note"">No watched folders yet. Add a folder path (e.g. C:\\Users\\You\\Documents) - every create or edit is snapshotted as a new recoverable version.</div>';return;}
  el.innerHTML='';
  list.forEach(function(p){
    var d=document.createElement('div');d.className='folder-item';
    d.innerHTML='<span class=""mono"">'+esc(p)+'</span>';
    var b=document.createElement('button');b.className='pill-btn';b.textContent='Remove';
    b.onclick=function(){post('/api/folders/remove',{path:p}).then(function(){refreshAll(true);}).catch(function(e){});};
    d.appendChild(b);el.appendChild(d);
  });
}
function renderEvents(ev){
  var el=$('events');
  if(!ev||!ev.length){el.innerHTML='<div class=""note"">No activity yet.</div>';return;}
  el.innerHTML=ev.slice(0,40).map(function(e){return '<div><b>'+esc(e.kind)+'</b> <span class=""muted"">'+esc(fmtTime(e.ts))+'</span><br>'+esc(e.detail)+'</div>';}).join('');
}
function selectSource(id){
  state.sourceId=id;state.expanded=new Set();state.query='';$('search').value='';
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
  if(!s){$('srcTitle').textContent='Select a shadow source';$('srcSub').textContent='';$('srcBadges').innerHTML='';return;}
  $('srcTitle').textContent=s.label||s.id;
  $('srcSub').textContent=(s.root_path||'')+' - '+Number(s.total_files||0).toLocaleString()+' files - '+fmtBytes(s.total_bytes)+(s.scan_seconds?' - scanned in '+Number(s.scan_seconds).toFixed(2)+'s':'');
  $('srcBadges').innerHTML='<span class=""chip green"">Full '+Number(s.full_files||0).toLocaleString()+'</span> <span class=""chip blue"">Pending '+Number(s.pending_files||0).toLocaleString()+'</span> <span class=""chip '+(s.connected?'green':'gray')+'"">'+esc(s.status||'')+'</span>';
}
function loadFiles(quiet){
  if(!state.sourceId)return Promise.resolve();
  if(!quiet)$('treeWrap').innerHTML='<div class=""empty"">Loading shadow tree...</div>';
  return api('/api/files?source='+encodeURIComponent(state.sourceId)).then(function(data){
    var showDel=$('showDeleted').checked;
    state.files=(data.items||[]).filter(function(it){return showDel||!it.deleted;});
    renderTree();
  }).catch(function(e){if(e&&e.message!=='locked')$('treeWrap').innerHTML='<div class=""empty"">Could not load files: '+esc(e.message)+'</div>';});
}
function matchesQuery(it){
  var q=state.query.trim().toLowerCase();if(q&&String(it.rel_path||'').toLowerCase().indexOf(q)<0)return false;
  var f=state.filter;
  if(f==='full')return !it.is_dir&&it.mode==='full'&&!it.deleted;
  if(f==='pending')return !it.is_dir&&!it.deleted&&it.mode!=='full';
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
function fileRowHtml(it,depth,trailing){
  var isDir=!!it.is_dir;
  var cls=isDir?'folder':(it.deleted?'':(it.mode==='full'?'full':'pend'));
  var ico=isDir?'\uD83D\uDCC1':extBadge(it.name);
  var badge='';
  if(!isDir){
    if(it.deleted)badge='<span class=""chip red dot"">Deleted</span>';
    else if(it.mode==='full')badge='<span class=""chip green dot"">100% Full Shadow</span>';
    else badge='<span class=""chip blue dot"" title=""'+esc(it.error||'queued for shadowing')+'"">Pending</span>';
  }
  var actions='';
  if(!isDir){
    if(it.mode==='full'&&it.version_id>0)actions+='<a class=""pill-btn green"" href=""/api/download?version='+it.version_id+'"">Download</a>';
    if(Number(it.versions_count||0)>1||(Number(it.versions_count||0)>=1&&it.mode!=='full'))actions+='<button class=""pill-btn"" onclick=""openVersions(this)"" data-source=""'+esc(state.sourceId)+'"" data-rel=""'+esc(it.rel_path)+'"">v'+Number(it.versions_count||0)+'</button>';
  }
  return '<td><div class=""name-cell"" style=""padding-left:'+(depth*16)+'px"">'+trailing+'<span class=""ico '+cls+'"">'+esc(ico)+'</span><span class=""nm"" title=""'+esc(it.rel_path)+'"">'+esc(it.name)+'</span>'+(it.deleted&&!isDir?' <span class=""chip red"">Deleted</span>':'')+'</div></td>'+
    '<td class=""size"">'+(isDir?'':esc(fmtBytes(it.size)))+'</td><td class=""muted hide-sm"">'+(isDir?'':esc(fmtTime(it.mtime)))+'</td><td>'+badge+'</td><td><div class=""row-actions"">'+actions+'</div></td>';
}
function renderTree(){
  var wrap=$('treeWrap'),items=state.files||[];
  var searching=!!(state.query.trim())||state.filter!=='all';
  var head='<table class=""tree""><thead><tr><th>Name / Full Shadow Tree</th><th style=""width:92px"">Size</th><th class=""hide-sm"" style=""width:150px"">Modified</th><th style=""width:160px"">Shadow Status</th><th style=""width:170px""></th></tr></thead><tbody>';
  if(searching){
    var list=items.filter(function(it){return !it.is_dir&&matchesQuery(it);});
    if(!list.length){wrap.innerHTML='<div class=""empty"">No files match the current filter.</div>';return;}
    var shown=list.slice(0,800);
    wrap.innerHTML=head+shown.map(function(it){return '<tr>'+fileRowHtml(it,0,'')+'</tr>';}).join('')+'</tbody></table>';
    return;
  }
  if(!items.length){wrap.innerHTML='<div class=""empty"">This source has no entries yet.</div>';return;}
  var root=buildTree(items),rows=[];
  function walk(node,depth){
    node.children.forEach(function(ch){
      if(ch.isDir){
        var it=ch.item||{name:ch.name,rel_path:ch.path,is_dir:true,mode:'dir'};
        var exp=state.expanded.has(ch.path);
        var twist='<button class=""twisty"" data-path=""'+esc(ch.path)+'"">'+(exp?'&#9662;':'&#9656;')+'</button>';
        rows.push('<tr class=""folder-row"" data-folder=""'+esc(ch.path)+'"">'+fileRowHtml(it,depth,twist)+'</tr>');
        if(exp)walk(ch,depth+1);
      }else if(ch.item){
        rows.push('<tr>'+fileRowHtml(ch.item,depth,'<span style=""width:18px;display:inline-block""></span>')+'</tr>');
      }
    });
  }
  walk(root,0);
  wrap.innerHTML=head+rows.join('')+'</tbody></table>';
  wrap.querySelectorAll('.twisty').forEach(function(b){b.onclick=function(e){e.stopPropagation();var p=b.getAttribute('data-path');if(state.expanded.has(p))state.expanded.delete(p);else state.expanded.add(p);renderTree();};});
}
$('tabs').addEventListener('click',function(e){
  var b=e.target.closest('button[data-mode]');if(!b)return;
  state.filter=b.getAttribute('data-mode');
  Array.prototype.forEach.call($('tabs').children,function(x){x.classList.toggle('on',x===b);});
  renderTree();
});
var searchTimer=0;
$('search').addEventListener('input',function(){clearTimeout(searchTimer);searchTimer=setTimeout(function(){state.query=$('search').value;renderTree();},160);});
$('showDeleted').addEventListener('change',function(){loadFiles(false);});
$('loadFilesBtn').onclick=function(){loadFiles(false);refreshAll(true);};
$('restoreBtn').onclick=function(){
  if(!state.sourceId)return;
  var target=$('restoreTarget').value.trim();if(!target){alert('Enter a restore target folder.');return;}
  var btn=$('restoreBtn');btn.disabled=true;btn.textContent='Restoring...';
  post('/api/restore',{source:state.sourceId,target_dir:target}).then(function(r){
    var msg='Restored '+r.restored+' full-shadow files ('+fmtBytes(r.restored_bytes)+') to '+r.target_dir;
    if(r.failed)msg+=' - '+r.failed+' failed';
    $('restoreNote').textContent=msg;
  }).catch(function(e){$('restoreNote').textContent='Restore failed: '+e.message;}).then(function(){btn.disabled=false;btn.textContent='Restore Full Shadow';refreshAll(true);});
};
$('addFolderBtn').onclick=function(){
  var p=$('folderPath').value.trim();if(!p)return;
  post('/api/folders/add',{path:p}).then(function(){$('folderPath').value='';refreshAll(true);}).catch(function(e){$('restoreNote').textContent='Could not watch folder: '+e.message;});
};
function closeModal(){$('modalBack').classList.add('hidden');$('modal').innerHTML='';state.modalOpen=false;}
$('modalBack').addEventListener('click',function(e){if(e.target===$('modalBack'))closeModal();});
function showModal(html){$('modal').innerHTML='<div class=""modal-head""><h3>Version history</h3><button class=""btn sm"" onclick=""closeModal()"">Close</button></div>'+html;$('modalBack').classList.remove('hidden');state.modalOpen=true;}
function openVersions(btn){
  var source=btn.getAttribute('data-source'),rel=btn.getAttribute('data-rel');
  api('/api/versions?source='+encodeURIComponent(source)+'&rel='+encodeURIComponent(rel)).then(function(r){
    var rows=(r.versions||[]).map(function(v){
      return '<div class=""ver-row""><span class=""chip green"">100% Full Shadow</span><b>v'+esc(v.version_no)+'</b><span class=""muted"">'+esc(fmtTime(v.created_at))+'</span><span>'+esc(fmtBytes(v.size))+'</span><span class=""muted"">'+esc(v.reason||'')+'</span><span style=""margin-left:auto""><a class=""pill-btn green"" href=""/api/download?version='+v.id+'"">Download</a></span></div>';
    }).join('');
    showModal('<div class=""note"" style=""margin-bottom:8px"">'+esc(r.rel_path||'')+' - '+(r.versions||[]).length+' version(s)</div>'+(rows||'<div class=""empty"">No versions.</div>'));
  }).catch(function(e){showModal('<div class=""err"">'+esc(e.message)+'</div>');});
}
window.openVersions=openVersions;window.closeModal=closeModal;
setInterval(function(){if(!state.modalOpen&&!document.hidden&&!$('app').classList.contains('hidden'))refreshAll(true);},2500);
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

if ($env:VX_HIDDEN -eq '1') {
    # Hidden engine process (started by VexelShadow.bat): compile + run in-process.
    try {
        Add-Type -AssemblyName System.Windows.Forms -ErrorAction SilentlyContinue
        Add-Type -TypeDefinition $VxSrc -Language CSharp -ReferencedAssemblies @('System.dll','System.Core.dll','System.Windows.Forms.dll','System.Drawing.dll')
        [VxLauncher]::Run()
    } catch {
        Write-VxLog ('engine start failed: ' + $_.Exception.ToString())
    }
    exit 0
}

# Launched from PowerShell / saved as .ps1: detach the engine as a hidden background process.
try {
    $vxCs = Join-Path $VxDir 'engine.cs'
    $vxBoot = Join-Path $VxDir 'engine.ps1'
    $vxUtf8 = New-Object System.Text.UTF8Encoding($false)
    [IO.File]::WriteAllText($vxCs, $VxSrc, $vxUtf8)
    $vxQ = $vxCs.Replace("'", "''")
    $vxLogQ = (Join-Path $VxDir 'launcher.log').Replace("'", "''")
    $vxBootCode = "try { Add-Type -AssemblyName System.Windows.Forms -ErrorAction SilentlyContinue; Add-Type -TypeDefinition ([IO.File]::ReadAllText('$vxQ')) -Language CSharp -ReferencedAssemblies @('System.dll','System.Core.dll','System.Windows.Forms.dll','System.Drawing.dll'); [VxLauncher]::Run() } catch { [IO.File]::AppendAllText('$vxLogQ', ('[' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '] engine start failed: ' + `$_.Exception.ToString() + [Environment]::NewLine)) }"
    [IO.File]::WriteAllText($vxBoot, $vxBootCode, $vxUtf8)
    Start-Process -FilePath 'powershell.exe' -WindowStyle Hidden -ArgumentList @('-NoProfile','-ExecutionPolicy','Bypass','-STA','-File', ('"' + $vxBoot + '"')) | Out-Null
} catch {
    Write-Host ('VexelShadow launcher could not start: ' + $_.Exception.Message)
    exit 1
}

