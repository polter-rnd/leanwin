#Requires -RunAsAdministrator
<#
.SYNOPSIS
    On-battery power settings for Surface Pro 5 (Windows 11) with backup and rollback.

.DESCRIPTION
    Changes only the ON-BATTERY (DC) values of the active power scheme:
      - Processor performance boost mode = Disabled  (no Turbo Boost on battery;
        the CPU stays at or below its 2.5 GHz base clock, plugged-in behaviour is unchanged)
        or, with -KeepTurbo: Turbo stays on and the energy/performance preference (EPP)
        is set to -Epp instead (softer: short bursts still boost, sustained clocks drop sooner)
      - Energy saver turns on automatically at -EnergySaverPercent (default 40 %)
      - PCI Express link state power management = Maximum power savings
      - USB selective suspend = Enabled
      - Wireless adapter power saving = Maximum power saving
      - Intel graphics power plan = Maximum battery life (skipped if the driver does not expose it)
      - Wake timers = Disabled (scheduled tasks cannot wake the tablet from sleep)
      - Hibernate after -HibernateMinutes of sleep (default 60)
      - with -HibernateOnLid: closing the Type Cover hibernates instead of sleeping
      - with -DisconnectedStandby: network is off during sleep (no mail/chat sync while asleep,
        but Wi-Fi stops keeping the chip out of deep sleep)
    Plus one registry value that is not part of the power scheme:
      - Automatic maintenance may not wake the PC (Schedule\Maintenance\WakeUp = 0)

    The hibernate settings are skipped with a warning if hibernation is off or the
    hibernation file is "reduced" (fix with: powercfg /h /type full).

    The original values are saved to %ProgramData%\SurfaceTweaks\power-backup.json
    before each change (the first value seen is kept) and restored with -Undo.

.PARAMETER EnergySaverPercent
    Battery level at which energy saver turns on automatically (default 40).

.PARAMETER HibernateMinutes
    Minutes of sleep on battery before the tablet hibernates (default 60).

.PARAMETER KeepTurbo
    Keep Turbo Boost on battery and set the processor energy performance preference
    (PERFEPP) to -Epp instead. If an earlier run disabled Turbo, its original value is restored.
    Note: the Windows power mode (Best power efficiency) can override EPP; check with
    SurfaceCheck.ps1 and under load in Task Manager.

.PARAMETER Epp
    Energy performance preference on battery with -KeepTurbo: 0 = maximum performance,
    100 = maximum savings (default 75).

.PARAMETER HibernateOnLid
    On battery, closing the Type Cover hibernates the tablet (no drain while closed,
    resume takes about 10-15 s instead of instant).

.PARAMETER DisconnectedStandby
    Also turn networking off during sleep on battery.

.PARAMETER DryRun
    Show what would change without changing anything.

.PARAMETER Undo
    Restore the saved values.

.EXAMPLE
    .\SurfacePro5-Power.ps1 -DryRun
    .\SurfacePro5-Power.ps1
    .\SurfacePro5-Power.ps1 -EnergySaverPercent 30
    .\SurfacePro5-Power.ps1 -HibernateOnLid
    .\SurfacePro5-Power.ps1 -KeepTurbo
    .\SurfacePro5-Power.ps1 -KeepTurbo -Epp 85
    .\SurfacePro5-Power.ps1 -DisconnectedStandby
    .\SurfacePro5-Power.ps1 -Undo
#>
[CmdletBinding()]
param(
    [ValidateRange(0, 100)]
    [int]$EnergySaverPercent = 40,
    [ValidateRange(1, 1440)]
    [int]$HibernateMinutes = 60,
    [switch]$KeepTurbo,
    [ValidateRange(0, 100)]
    [int]$Epp = 75,
    [switch]$HibernateOnLid,
    [switch]$DisconnectedStandby,
    [switch]$Undo,
    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
$BackupDir  = Join-Path $env:ProgramData 'SurfaceTweaks'
$BackupFile = Join-Path $BackupDir 'power-backup.json'

$Settings = @(
    [pscustomobject]@{ Sub = 'SUB_PROCESSOR';   Setting = 'PERFBOOSTMODE';   Dc = 0;                   Note = 'Turbo Boost on battery: disabled' }
    [pscustomobject]@{ Sub = 'SUB_ENERGYSAVER'; Setting = 'ESBATTTHRESHOLD'; Dc = $EnergySaverPercent; Note = "Energy saver on automatically at $EnergySaverPercent %" }
    [pscustomobject]@{ Sub = 'SUB_PCIEXPRESS';  Setting = 'ASPM';            Dc = 2;                   Note = 'PCIe link power management: maximum savings' }
    [pscustomobject]@{ Sub = '2a737441-1930-4402-8d77-b2bebba308a3'; Setting = '48e6b7a6-50f5-4782-a5d4-53bb8f07e226'; Dc = 1; Note = 'USB selective suspend: enabled' }
    [pscustomobject]@{ Sub = '19cbb8fa-5279-450e-9fac-8a3d5fedd0c1'; Setting = '12bbebe6-58d6-4636-95bb-3217ef867c1a'; Dc = 3; Note = 'Wireless adapter: maximum power saving' }
    [pscustomobject]@{ Sub = '44f3beca-a7c0-460e-9df2-bb8b99e0cba6'; Setting = '3619c3f2-afb2-4afc-b0e9-e7fef372de36'; Dc = 2; Note = 'Intel graphics: maximum battery life' }
    [pscustomobject]@{ Sub = 'SUB_SLEEP';       Setting = 'RTCWAKE';         Dc = 0;                   Note = 'Wake timers: disabled' }
    [pscustomobject]@{ Sub = 'SUB_SLEEP';       Setting = 'HIBERNATEIDLE';   Dc = $HibernateMinutes * 60; Note = "Hibernate after $HibernateMinutes min of sleep"; NeedsHibernate = $true }
)
if ($KeepTurbo) {
    $Settings = @($Settings | Where-Object { $_.Setting -ne 'PERFBOOSTMODE' })
    $Settings = @([pscustomobject]@{ Sub = 'SUB_PROCESSOR'; Setting = 'PERFEPP'; Dc = $Epp; Note = "Turbo kept, energy performance preference $Epp" }) + $Settings
}
if ($HibernateOnLid) {
    $Settings += [pscustomobject]@{ Sub = 'SUB_BUTTONS'; Setting = 'LIDACTION'; Dc = 2; Note = 'Closing the Type Cover: hibernate'; NeedsHibernate = $true }
}
if ($DisconnectedStandby) {
    $Settings += [pscustomobject]@{ Sub = 'fea3413e-7e05-4911-9a71-700331f1c294'; Setting = 'f15576e8-98b7-4186-b944-eafa664402d9'; Dc = 0; Note = 'Networking in standby: off' }
}

$RegSettings = @(
    [pscustomobject]@{ Path = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Schedule\Maintenance'; Name = 'WakeUp'; Value = 0; Note = 'Automatic maintenance may not wake the PC' }
)

# ---------------------------------------------------------------------------
function Get-ActiveSchemeGuid {
    [regex]::Match((powercfg /getactivescheme | Out-String),
        '[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}').Value
}

# The last two hex values printed by /qh for one setting are the current AC and DC indexes.
# Returns $null if the setting does not exist (never throws).
function Get-DcIndex([string]$Scheme, [string]$Sub, [string]$Setting) {
    $ErrorActionPreference = 'Continue'
    try { $out = & powercfg /qh $Scheme $Sub $Setting 2>$null } catch { return $null }
    if ($LASTEXITCODE -ne 0) { return $null }
    $hex = @($out | Select-String '(0x[0-9a-fA-F]+)\s*$' | ForEach-Object { $_.Matches[0].Groups[1].Value })
    if ($hex.Count -lt 2) { return $null }
    return [Convert]::ToInt32($hex[$hex.Count - 1], 16)
}

function Set-DcIndex([string]$Scheme, [string]$Sub, [string]$Setting, [int]$Value) {
    $out = & powercfg /setdcvalueindex $Scheme $Sub $Setting $Value 2>&1
    if ($LASTEXITCODE -ne 0) { throw "powercfg failed for ${Sub}/${Setting}: $out" }
}

# 'full', 'reduced' or 'off'. HiberFileType: 1 = reduced (fast startup only), 2 = full.
function Get-HibernateState {
    $p = Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Power' -ErrorAction SilentlyContinue
    if (-not $p) { return 'off' }
    $enabled = if ($null -ne $p.HibernateEnabled) { $p.HibernateEnabled } else { $p.HibernateEnabledDefault }
    if ($enabled -ne 1) { return 'off' }
    if ($null -ne $p.HiberFileType -and $p.HiberFileType -ne 2) { return 'reduced' }
    return 'full'
}

function Save-Backup([string]$Scheme, $Values, $Registry) {
    New-Item -ItemType Directory -Path $BackupDir -Force | Out-Null
    [pscustomobject]@{ Scheme = $Scheme; Values = @($Values); Registry = @($Registry) } |
        ConvertTo-Json -Depth 4 | Set-Content -Path $BackupFile -Encoding UTF8
}

# ---------------------------------------------------------------------------
# Undo
# ---------------------------------------------------------------------------
if ($Undo) {
    if (-not (Test-Path $BackupFile)) {
        Write-Warning "No backup found at $BackupFile - nothing to restore."
        return
    }
    $saved = Get-Content $BackupFile -Raw | ConvertFrom-Json
    $scheme = $saved.Scheme
    if (-not (powercfg /list | Select-String $scheme -SimpleMatch)) {
        Write-Warning "Scheme $scheme no longer exists - restoring into the active scheme instead."
        $scheme = Get-ActiveSchemeGuid
    }
    $failed = 0
    foreach ($v in @($saved.Values)) {
        if (-not $v) { continue }
        if ($DryRun) { Write-Host "[DryRun] $($v.Sub)/$($v.Setting) DC -> $($v.OldDc)" -ForegroundColor Yellow; continue }
        try {
            Set-DcIndex $scheme $v.Sub $v.Setting ([int]$v.OldDc)
            Write-Host "Restored $($v.Sub)/$($v.Setting) DC = $($v.OldDc)" -ForegroundColor Green
        } catch { $failed++; Write-Warning $_ }
    }
    foreach ($r in @($saved.Registry)) {
        if (-not $r) { continue }
        if ($DryRun) {
            $what = if ($r.Existed) { "-> $($r.OldValue)" } else { 'remove' }
            Write-Host "[DryRun] $($r.Path)\$($r.Name) $what" -ForegroundColor Yellow; continue
        }
        try {
            if ($r.Existed) {
                New-ItemProperty -Path $r.Path -Name $r.Name -Value ([int]$r.OldValue) -PropertyType DWord -Force | Out-Null
                Write-Host "Restored $($r.Path)\$($r.Name) = $($r.OldValue)" -ForegroundColor Green
            } else {
                Remove-ItemProperty -Path $r.Path -Name $r.Name -ErrorAction Stop
                Write-Host "Removed $($r.Path)\$($r.Name)" -ForegroundColor Green
            }
        } catch { $failed++; Write-Warning "$($r.Path)\$($r.Name): $($_.Exception.Message)" }
    }
    if (-not $DryRun) {
        powercfg /setactive $scheme
        if ($failed) {
            Write-Warning "$failed value(s) were not restored; backup kept at $BackupFile."
        } else {
            Remove-Item $BackupFile -ErrorAction SilentlyContinue
            Write-Host "`nDone." -ForegroundColor Cyan
        }
    }
    return
}

# ---------------------------------------------------------------------------
# Apply
# ---------------------------------------------------------------------------
$scheme = Get-ActiveSchemeGuid
if (-not $scheme) { throw 'Could not read the active power scheme.' }
Write-Host "Active scheme: $scheme" -ForegroundColor Cyan

$hib = Get-HibernateState
if ($hib -ne 'full') {
    Write-Warning "Hibernation is '$hib'. Hibernate settings are skipped. To enable it: powercfg /h /type full"
    $Settings = @($Settings | Where-Object { -not $_.NeedsHibernate })
}

# Keep the ORIGINAL values from the first run.
$backup = [ordered]@{}
$regBackup = [ordered]@{}
if (Test-Path $BackupFile) {
    $saved = Get-Content $BackupFile -Raw | ConvertFrom-Json
    if ($saved.Scheme -ne $scheme) {
        Write-Warning "Backup was made for scheme $($saved.Scheme), active is $scheme. Run -Undo first or switch back."
        return
    }
    foreach ($v in @($saved.Values))   { if ($v) { $backup["$($v.Sub)/$($v.Setting)"] = $v } }
    foreach ($r in @($saved.Registry)) { if ($r) { $regBackup["$($r.Path)|$($r.Name)"] = $r } }
}

# -KeepTurbo after a run that disabled Turbo: put the original boost mode back.
$turboId = 'SUB_PROCESSOR/PERFBOOSTMODE'
if ($KeepTurbo -and $backup.Contains($turboId)) {
    $Settings = @([pscustomobject]@{ Sub = 'SUB_PROCESSOR'; Setting = 'PERFBOOSTMODE'; Dc = [int]$backup[$turboId].OldDc; Note = 'Turbo Boost on battery: original value restored' }) + $Settings
}

$changed = $false
foreach ($s in $Settings) {
    $id = "$($s.Sub)/$($s.Setting)"
    $current = Get-DcIndex $scheme $s.Sub $s.Setting
    if ($null -eq $current) { Write-Warning "$id is not available on this system - skipped."; continue }
    if ($current -eq $s.Dc) { Write-Host "$id DC already $($s.Dc)  ($($s.Note))"; continue }
    if ($DryRun) { Write-Host "[DryRun] $id DC: $current -> $($s.Dc)  ($($s.Note))" -ForegroundColor Yellow; continue }

    if (-not $backup.Contains($id)) {
        $backup[$id] = [pscustomobject]@{ Sub = $s.Sub; Setting = $s.Setting; OldDc = $current }
        Save-Backup $scheme $backup.Values $regBackup.Values
    }
    try {
        Set-DcIndex $scheme $s.Sub $s.Setting $s.Dc
        $changed = $true
        Write-Host "$id DC: $current -> $($s.Dc)  ($($s.Note))" -ForegroundColor Green
    } catch { Write-Warning $_ }
}

foreach ($r in $RegSettings) {
    $id = "$($r.Path)|$($r.Name)"
    $item = Get-ItemProperty -Path $r.Path -Name $r.Name -ErrorAction SilentlyContinue
    $current = if ($item) { $item.($r.Name) } else { $null }
    if ($null -ne $current -and [int]$current -eq $r.Value) { Write-Host "$($r.Name) already $($r.Value)  ($($r.Note))"; continue }
    $shown = if ($null -eq $current) { '(not set)' } else { $current }
    if ($DryRun) { Write-Host "[DryRun] $($r.Path)\$($r.Name): $shown -> $($r.Value)  ($($r.Note))" -ForegroundColor Yellow; continue }

    if (-not $regBackup.Contains($id)) {
        $regBackup[$id] = [pscustomobject]@{ Path = $r.Path; Name = $r.Name; Existed = ($null -ne $current); OldValue = $current }
        Save-Backup $scheme $backup.Values $regBackup.Values
    }
    try {
        if (-not (Test-Path $r.Path)) { New-Item -Path $r.Path -Force | Out-Null }
        New-ItemProperty -Path $r.Path -Name $r.Name -Value $r.Value -PropertyType DWord -Force | Out-Null
        Write-Host "$($r.Name): $shown -> $($r.Value)  ($($r.Note))" -ForegroundColor Green
    } catch { Write-Warning "$($r.Path)\$($r.Name): $($_.Exception.Message)" }
}

if (-not $DryRun -and ($backup.Count -or $regBackup.Count)) {
    if ($changed) { powercfg /setactive $scheme }
    Write-Host "`nBackup: $BackupFile" -ForegroundColor Cyan
    Write-Host 'Roll back with: .\SurfacePro5-Power.ps1 -Undo' -ForegroundColor Cyan
}
