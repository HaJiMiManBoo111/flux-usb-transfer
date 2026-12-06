# Flux logon watchdog (persistent). Single autostart entry.
# ASCII only, no BOM (PowerShell 5.1 reads BOM-less UTF-8 as ANSI).
# Keeps two things true forever, every 20 s:
#   1) flux.exe is running and TCP 24800 is LISTENing (server core).
#   2) the hdc USB reverse tunnel tcp:24800 exists. It is transient: dropped
#      on device re-enumeration, sleep, or hdc server restart. This was the
#      "cannot connect after reboot" root cause.
# It does NOT poll the device: no periodic aa start, no power-shell wakeup.
# Doing that every cycle popped the device window back up after the user
# minimized it. One exception, once per detected device boot: the carrier
# ability is launched a single time, with its window hidden, so a rebooted
# device reconnects by itself. A named mutex makes duplicate launch harmless.

param([int]$IntervalSec = 20)

$ErrorActionPreference = 'SilentlyContinue'

$created = $false
$mutex = New-Object System.Threading.Mutex($true, 'Global\FluxWatchdog2', [ref]$created)
if (-not $created) { Write-Output 'watchdog already running'; exit 0 }

$Dir     = Join-Path $env:LOCALAPPDATA 'Programs\Flux'
if (-not (Test-Path -LiteralPath (Join-Path $Dir 'flux.exe'))) {
    $Dir = Join-Path (Split-Path -Parent $PSScriptRoot) 'dist'
}
$Exe     = Join-Path $Dir 'flux.exe'
$Hdc     = 'C:\Program Files\Huawei\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe'
if ($env:FLUX_HDC) { $Hdc = $env:FLUX_HDC }
$StateDir = Join-Path (Split-Path -Parent $PSScriptRoot) '_flux_upload'
if (-not (Test-Path -LiteralPath $StateDir)) { New-Item -ItemType Directory -Path $StateDir -Force | Out-Null }
$Log     = Join-Path $StateDir 'flux-watchdog.log'
$Port    = 24800
$Bundle  = 'com.deskflow.ohospoc'
$Ability = 'BackGroundAbility'
$ScreenName = 'HarmonyPC'
$StateFile  = Join-Path $StateDir 'flux-watchdog-device.txt'
$launchPending = $false
$launchDeadline = Get-Date
$launchTries = 0
$lastLaunch = Get-Date '2000-01-01'

function Write-Log([string]$msg) {
    $line = "[{0}] {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $msg
    try { Add-Content -Path $Log -Value $line -Encoding ASCII } catch {}
}

function Repair-Autostart {
    # The Startup shortcut is the only boot entry. Something deleted it once
    # (2026-11-30 15:11) and the next reboot came up with no Flux at all.
    # Recreate it when missing; do nothing when it is already there.
    try {
        $startup = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs\Startup'
        if (-not (Test-Path -LiteralPath $startup)) { return }
        $vbs = Join-Path $startup 'FluxAutoStart.vbs'
        if (Test-Path -LiteralPath $vbs) { return }
        $canon = $PSCommandPath
        $lines = @(
            ' Flux logon autostart - supervisor. Keeps the watchdog alive: if the',
            ' PowerShell process exits (crash / hdc hang), it is relaunched after 30 s.',
            'Option Explicit',
            'Dim shell, fso, ps1, cmd',
            'Set shell = CreateObject("WScript.Shell")',
            'Set fso = CreateObject("Scripting.FileSystemObject")',
            ('ps1 = "' + $canon + '"'),
            'If Not fso.FileExists(ps1) Then',
            ('    ps1 = "' + (Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts\flux-watchdog.ps1') + '"'),
            'End If',
            'Do',
            '    If fso.FileExists(ps1) Then',
            '        cmd = "powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File """ & ps1 & """"',
            '        shell.Run cmd, 0, True',
            '    End If',
            '    WScript.Sleep 30000',
            'Loop'
        )
        [System.IO.File]::WriteAllLines($vbs, $lines, (New-Object System.Text.ASCIIEncoding))
        Write-Log 'restored missing Startup\FluxAutoStart.vbs'
    } catch {
        Write-Log ('ERROR restoring autostart: ' + $_.Exception.Message)
    }
}

function Get-Listen {
    # A bound server socket has RemotePort 0. The State enum is unreliable
    # for wildcard listeners on some Windows builds.
    return @(Get-NetTCPConnection -LocalPort $Port -EA 0 |
             Where-Object { $_.RemotePort -eq 0 })
}

function Get-Established {
    return @(Get-NetTCPConnection -LocalPort $Port -EA 0 |
             Where-Object { $_.RemotePort -ne 0 -and $_.State -eq 'Established' })
}

function Get-CoreMode {
    # coreMode 2 = Server (this install). Only a server install is expected to
    # listen on 24800; a client install must never be restarted in a loop.
    $conf = Join-Path $Dir 'settings\Flux.conf'
    if (-not (Test-Path -LiteralPath $conf)) { return 2 }
    $m = Select-String -LiteralPath $conf -Pattern '^coreMode\s*=\s*(\d+)\s*$' -EA 0
    if ($m) { return [int]$m.Matches[0].Groups[1].Value }
    return 2
}

$script:hdcTimeouts = 0

function Invoke-Hdc {
    # hdc.exe has no internal timeout. A wedged hdc server made the whole
    # watchdog block forever on one call (2026-12-06: 24800 tunnel lost and
    # never re-added). Every call now has a hard timeout; two timeouts in a
    # row restart the hdc server so the next cycle can re-add the tunnel.
    param([string[]]$HdcArgs, [int]$TimeoutSec = 20)
    if (-not (Test-Path -LiteralPath $Hdc)) { return '' }
    $quoted = ($HdcArgs | ForEach-Object { if ($_ -match '\s') { '"' + $_ + '"' } else { $_ } }) -join ' '
    try {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $Hdc
        $psi.Arguments = $quoted
        $psi.UseShellExecute = $false
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.CreateNoWindow = $true
        $p = [System.Diagnostics.Process]::Start($psi)
        if (-not $p.WaitForExit($TimeoutSec * 1000)) {
            try { $p.Kill() } catch {}
            $script:hdcTimeouts++
            Write-Log ('hdc timeout (' + $script:hdcTimeouts + '): ' + ($HdcArgs -join ' '))
            if ($script:hdcTimeouts -ge 2) {
                Write-Log 'hdc unresponsive twice, restarting hdc server'
                try { & $Hdc kill 2>&1 | Out-Null } catch {}
                Start-Sleep -Seconds 3
                try { & $Hdc start 2>&1 | Out-Null } catch {}
                $script:hdcTimeouts = 0
            }
            return ''
        }
        $script:hdcTimeouts = 0
        $outText = ''
        try { $outText = $p.StandardOutput.ReadToEnd() + $p.StandardError.ReadToEnd() } catch {}
        return $outText
    } catch { return '' }
}

function Get-UsbTarget {
    if (-not (Test-Path -LiteralPath $Hdc)) { return $null }
    $v = Invoke-Hdc @('list','targets','-v')
    foreach ($line in ($v -split "`r?`n")) {
        if ($line -match '^\s*(\S+)\s+.*USB') { return $Matches[1] }
    }
    $p = Invoke-Hdc @('list','targets')
    foreach ($line in ($p -split "`r?`n")) {
        $s = $line.Trim()
        if ($s -match '^[A-Za-z0-9._:-]+$') { return $s }
    }
    return $null
}

Write-Log '=== Flux watchdog started ==='
$lastRepair = Get-Date '2000-01-01'
$cycle = 0
# Consecutive cycles with flux.exe alive but nothing listening on 24800.
$stuckCycles = 0
$StuckLimit = 3
# A long-running GUI whose core died is rescued after this many cycles (10 min).
$HardStuckLimit = 30
# Rescues are rate limited so a core the user stopped on purpose is not
# restarted in a tight loop, and a client-mode box is never touched at all.
# Two triggers: a GUI that just started and never spawned its core (the reboot
# failure mode), or a GUI stuck without a listener for a long time (core died).
$lastRescue = Get-Date '2000-01-01'

Repair-Autostart

while ($true) {
    try {
    $cycle++
    if (($cycle % 30) -eq 1) { Repair-Autostart }

    # Keep the log bounded.
    try {
        $fi = Get-Item -LiteralPath $Log -EA 0
        if ($fi -and $fi.Length -gt 400000) {
            $keep = @(Get-Content -LiteralPath $Log -Tail 200)
            [System.IO.File]::WriteAllText($Log, ($keep -join "`n") + "`n",
                                           [System.Text.Encoding]::ASCII)
        }
    } catch {}

    # --- 1) PC server ----------------------------------------------------
    $listen = Get-Listen
    $est = Get-Established
    if ((Get-CoreMode) -ne 2) {
        # Client mode: this box is not a server, 24800 is not expected here.
        $stuckCycles = 0
    } elseif ($listen.Count -eq 0 -and $est.Count -eq 0) {
        if (-not (Get-Process -Name 'flux' -EA 0)) {
            if (Test-Path -LiteralPath $Exe) {
                Start-Process -FilePath $Exe -WorkingDirectory $Dir -WindowStyle Minimized
                Write-Log 'started flux.exe (no 24800 listener)'
            } else {
                Write-Log 'ERROR flux.exe missing'
            }
            $stuckCycles = 0
        } else {
            # flux.exe can run for a very long time without spawning its core:
            # gui/startCoreWithGui used to be rewritten with "was the core
            # running last time", so a reboot after a normal quit left it false
            # and open() skipped startCore(). Nothing listened for 56 minutes.
            # The flag is a plain preference now; this is the safety net.
            $stuckCycles++
            Write-Log ('flux.exe running but 24800 not listening yet (stuck ' + $stuckCycles + '/' + $StuckLimit + ')')
            $fluxAgeMin = 99999
            try {
                $fluxProc = Get-Process -Name 'flux' -EA 0 | Select-Object -First 1
                if ($fluxProc) { $fluxAgeMin = ((Get-Date) - $fluxProc.StartTime).TotalMinutes }
            } catch {}
            $freshStart = ($stuckCycles -ge $StuckLimit -and $fluxAgeMin -lt 15)
            $hardStuck = ($stuckCycles -ge $HardStuckLimit)
            if (($freshStart -or $hardStuck) -and ((Get-Date) - $lastRescue).TotalMinutes -ge 30) {
                $lastRescue = Get-Date
                Write-Log 'restarting flux.exe: it is running without a 24800 listener'
                Stop-Process -Name 'flux-core' -Force -EA 0
                Stop-Process -Name 'flux' -Force -EA 0
                Start-Sleep -Seconds 2
                # Restarting the GUI is useless while the preference itself says
                # "do not start the core": open() would skip startCore() again
                # and the fresh GUI would sit there with nothing listening.
                # Rewrite it only here, only in server mode, rate limited below.
                try {
                    $conf = Join-Path $Dir 'settings\Flux.conf'
                    if (Test-Path -LiteralPath $conf) {
                        $txt = [System.IO.File]::ReadAllText($conf)
                        if ($txt -match '(?m)^startCoreWithGui=false\s*$') {
                            $txt = [regex]::Replace($txt, '(?m)^startCoreWithGui=false\s*$',
                                                    'startCoreWithGui=true')
                            [System.IO.File]::WriteAllText($conf, $txt,
                                (New-Object System.Text.UTF8Encoding($false)))
                            Write-Log 'repaired gui/startCoreWithGui to true so the core can start'
                        }
                    }
                } catch {
                    Write-Log ('ERROR repairing startCoreWithGui: ' + $_.Exception.Message)
                }
                if (Test-Path -LiteralPath $Exe) {
                    Start-Process -FilePath $Exe -WorkingDirectory $Dir -WindowStyle Minimized
                    Write-Log 'restarted flux.exe after stuck cycles'
                }
                $stuckCycles = 0
            }
        }
    } else {
        $stuckCycles = 0
    }

    # --- 2) USB reverse tunnel (PC side only) ----------------------------
    # Do NOT touch the device here: no `aa start`, no `power-shell wakeup`.
    # Repeatedly launching the ability / waking the screen used to pop the
    # HarmonyOS window back up every minute after the user minimized it
    # (minimizing drops the client, which looked like "needs a refresh").
    # The device client already runs with autoreconnect=true; once the tunnel
    # is back its own reconnect loop reconnects without any window being shown.
    if (Test-Path -LiteralPath $Hdc) {
        $t = Get-UsbTarget
        if ($t) {
            $rev = Invoke-Hdc @('-t',$t,'fport','ls')
            $hasTunnel = ($rev -match 'tcp:24800')
            if (-not $hasTunnel) {
                $now = Get-Date
                if (($now - $lastRepair).TotalSeconds -ge 45) {
                    Write-Log ('reverse tunnel missing for ' + $t + ', re-adding')
                    Invoke-Hdc @('-t',$t,'rport',"tcp:$Port","tcp:$Port") | Out-Null
                    Write-Log ('re-added reverse tunnel for ' + $t)
                    $lastRepair = $now
                }
            } elseif ($cycle % 15 -eq 0) {
                Write-Log 'healthy: reverse tunnel present (device reconnect is device-side)'
            }
            # --- 3) one-shot carrier launch after a HarmonyOS reboot --------
            # HarmonyOS gives third-party apps no BOOT_COMPLETED receiver, so a
            # rebooted device has nothing running until the user taps the icon.
            # `uptime -s` is readable over hdc and changes exactly once a boot.
            $boot = (Invoke-Hdc @('-t',$t,'shell','uptime -s')).Trim()
            if ($boot -match '^\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}$') {
                $lastBoot = ''
                if (Test-Path -LiteralPath $StateFile) {
                    $lastBoot = ([System.IO.File]::ReadAllText($StateFile)).Trim()
                }
                $bootChanged = $false
                if ($lastBoot -ne '') {
                    try {
                        $now = [datetime]::ParseExact($boot, 'yyyy-MM-dd HH:mm:ss', $null)
                        $was = [datetime]::ParseExact($lastBoot, 'yyyy-MM-dd HH:mm:ss', $null)
                        $bootChanged = ([math]::Abs(($now - $was).TotalSeconds) -gt 120)
                    } catch {
                        $bootChanged = ($boot -ne $lastBoot)
                    }
                }
                if ($bootChanged -or $lastBoot -eq '') {
                    [System.IO.File]::WriteAllText($StateFile, $boot, [System.Text.Encoding]::ASCII)
                    if ($bootChanged) {
                        $launchPending = $true
                        $launchDeadline = (Get-Date).AddMinutes(30)
                        $launchTries = 0
                        Write-Log ('device rebooted (boot time ' + $boot + '), carrier launch pending')
                    } else {
                        Write-Log ('device boot baseline recorded: ' + $boot)
                    }
                }
            }
            if ($launchPending) {
                if ((Get-Established).Count -gt 0) {
                    $launchPending = $false
                    Write-Log 'device client already connected, no launch needed'
                } elseif (((Get-Date) - $lastLaunch).TotalMinutes -lt 10) {
                    # A previous launch is still cooling down: the device may be mid-handshake,
                    # and launching again would only flash another window.
                    $launchPending = $false
                } elseif ((Get-Date) -gt $launchDeadline) {
                    $launchPending = $false
                    Write-Log 'carrier launch window expired'
                } else {
                    $launchTries++
                    $cmd = 'aa start -a ' + $Ability + ' -b ' + $Bundle + ' --ps host 127.0.0.1 --ps port ' + $Port + ' --ps screen ' + $ScreenName + ' --ps autoreconnect true'
                    $out = Invoke-Hdc @('-t',$t,'shell',$cmd)
                    if ($out -match 'start ability successfully') {
                        $launchPending = $false
                        $lastLaunch = Get-Date
                        Write-Log ('launched the carrier after reboot (attempt ' + $launchTries + ', window stays hidden)')
                    } elseif ($out -match '10106102') {
                        Write-Log ('carrier launch waiting for the device to be unlocked (attempt ' + $launchTries + ')')
                    } else {
                        Write-Log ('carrier launch failed: ' + (($out.Trim() -replace '\s+', ' ')))
                    }
                }
            }
        } elseif ($cycle % 15 -eq 0) {
            Write-Log 'no USB hdc target yet'
        }
    } elseif ($cycle % 15 -eq 0) {
        Write-Log 'hdc.exe not found'
    }

    if ($launchPending) { Start-Sleep -Seconds 5 } else { Start-Sleep -Seconds $IntervalSec }
    } catch {
        Write-Log ('cycle error: ' + $_.Exception.Message)
        Start-Sleep -Seconds 15
    }
}
