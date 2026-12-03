# Register the Flux watchdog for the current user.
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File scripts\install-autostart.ps1
#   powershell ... -File scripts\install-autostart.ps1 -FluxDir "D:\Apps\Flux" -Remove
#
# Creates a logon entry (Startup\FluxAutoStart.vbs) and a HKCU Run fallback
# (FluxWatchdog). Both point at scripts\flux-watchdog.ps1 inside the Flux
# directory, so keep that folder where it is after installing.

param(
    [string]$FluxDir = (Join-Path $env:LOCALAPPDATA 'Programs\Flux'),
    [switch]$Remove
)

$ErrorActionPreference = 'Stop'
$startup = [Environment]::GetFolderPath('Startup')
$vbs = Join-Path $startup 'FluxAutoStart.vbs'
$runKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
$quote = [char]34

if ($Remove) {
    if (Test-Path -LiteralPath $vbs) { Remove-Item -LiteralPath $vbs -Force }
    Remove-ItemProperty -Path $runKey -Name 'FluxWatchdog' -ErrorAction SilentlyContinue
    Write-Host 'autostart removed'
    exit 0
}

$wd = Join-Path $FluxDir 'scripts\flux-watchdog.ps1'
if (-not (Test-Path -LiteralPath $wd)) {
    throw "watchdog script not found: $wd (install Flux first, or pass -FluxDir)"
}

# Startup entry: a .vbs launcher keeps the console window invisible.
$cmd = 'cmd = "powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File ' + $quote + $quote + $wd + $quote + $quote + '"'
$lines = @(
    'Set shell = CreateObject("WScript.Shell")',
    $cmd,
    'shell.Run cmd, 0, False'
)
[System.IO.File]::WriteAllLines($vbs, $lines, [System.Text.Encoding]::ASCII)

# HKCU Run fallback: survives a Startup folder that some tidy-up tool empties.
$runValue = 'powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File ' + $quote + $wd + $quote
if (-not (Test-Path -LiteralPath $runKey)) { New-Item -Path $runKey -Force | Out-Null }
Set-ItemProperty -Path $runKey -Name 'FluxWatchdog' -Value $runValue

Write-Host ('watchdog  = ' + $wd)
Write-Host ('startup   = ' + $vbs)
Write-Host ('run key   = FluxWatchdog')
Write-Host 'autostart installed (log off / on, or start the vbs now)'