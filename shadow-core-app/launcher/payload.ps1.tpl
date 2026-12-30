# VexelShadowCore - 1-Click Copy Launcher (lightweight, self-contained, no .exe download)
# Windows 10/11 + built-in Windows PowerShell 5.1 (.NET Framework). Nothing is uploaded; the vault stays local.
$ErrorActionPreference = 'Stop'
$VxSrc = @'
{{ENGINE_CS}}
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
