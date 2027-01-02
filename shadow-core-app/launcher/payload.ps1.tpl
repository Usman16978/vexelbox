# VexelShadowCore - 1-Click Launcher engine payload (lightweight, self-contained, no .exe download)
# Windows 10/11 + built-in Windows PowerShell 5.1 (.NET Framework). Nothing is uploaded; the vault stays local.
# Run directly (downloaded as VexelShadow.ps1, saved as .ps1, or pasted into PowerShell):
# writes the local engine files, installs Windows startup + Start Menu shortcuts, then starts the hidden engine.
$ErrorActionPreference = 'Stop'
$VxPayloadVer = '2027-01-01.12'
$VxSrc = @'
{{ENGINE_CS}}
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
