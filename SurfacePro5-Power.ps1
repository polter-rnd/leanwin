#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Power settings for Surface Pro 5 (Windows 11) with backup and rollback:
    battery savings on battery, optionally maximum performance when plugged in.

.DESCRIPTION
    By default changes only the ON-BATTERY (DC) values of the active power scheme:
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
    With -MaxPerformanceOnAC also the PLUGGED-IN (AC) values:
      - Intel graphics power plan = Maximum performance
      - Processor performance boost mode = Aggressive (Turbo Boost as high as cooling allows)
      Pick "Best performance" as the plugged-in power mode in Settings as well.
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

.PARAMETER MaxPerformanceOnAC
    When plugged in: Intel graphics at maximum performance and aggressive Turbo Boost
    (games, builds). Battery values are not affected.

.PARAMETER HibernateOnLid
    On battery, closing the Type Cover hibernates the tablet (no drain while closed,
    resume takes about 10-15 s instead of instant).

.PARAMETER DisconnectedStandby
    Also turn networking off during sleep on battery.

.PARAMETER DryRun
    Show what would change without changing anything.

.PARAMETER Exclude
    Setting keys to leave alone (wildcards allowed): TurboDC, EppDC, TurboAC, EnergySaver,
    PcieAspm, UsbSuspend, WifiPower, GraphicsDC, GraphicsAC, WakeTimers, HibernateIdle,
    LidHibernate, NetStandby, MaintenanceWake.

.PARAMETER Undo
    Restore the saved values.

.PARAMETER Only
    With -Undo: restore only these setting keys (same names as -Exclude); the rest stay
    in the backup.

.EXAMPLE
    .\SurfacePro5-Power.ps1 -DryRun
    .\SurfacePro5-Power.ps1
    .\SurfacePro5-Power.ps1 -EnergySaverPercent 30
    .\SurfacePro5-Power.ps1 -HibernateOnLid
    .\SurfacePro5-Power.ps1 -KeepTurbo
    .\SurfacePro5-Power.ps1 -KeepTurbo -Epp 85
    .\SurfacePro5-Power.ps1 -DisconnectedStandby
    .\SurfacePro5-Power.ps1 -MaxPerformanceOnAC
    .\SurfacePro5-Power.ps1 -Exclude WifiPower, UsbSuspend
    .\SurfacePro5-Power.ps1 -Undo
    .\SurfacePro5-Power.ps1 -Undo -Only GraphicsAC, TurboAC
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
    [switch]$MaxPerformanceOnAC,
    [string[]]$Exclude,
    [switch]$Undo,
    [string[]]$Only,
    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
$BackupDir  = Join-Path $env:ProgramData 'SurfaceTweaks'
$BackupFile = Join-Path $BackupDir 'power-backup.json'

# Short names for -Exclude / -Only, by "Sub/Setting/Side". SurfaceCheck.ps1 reads this table too.
$PowerKeys = @{
    'SUB_PROCESSOR/PERFBOOSTMODE/DC'   = 'TurboDC'
    'SUB_PROCESSOR/PERFBOOSTMODE/AC'   = 'TurboAC'
    'SUB_PROCESSOR/PERFEPP/DC'         = 'EppDC'
    'SUB_ENERGYSAVER/ESBATTTHRESHOLD/DC' = 'EnergySaver'
    'SUB_PCIEXPRESS/ASPM/DC'           = 'PcieAspm'
    '2a737441-1930-4402-8d77-b2bebba308a3/48e6b7a6-50f5-4782-a5d4-53bb8f07e226/DC' = 'UsbSuspend'
    '19cbb8fa-5279-450e-9fac-8a3d5fedd0c1/12bbebe6-58d6-4636-95bb-3217ef867c1a/DC' = 'WifiPower'
    '44f3beca-a7c0-460e-9df2-bb8b99e0cba6/3619c3f2-afb2-4afc-b0e9-e7fef372de36/DC' = 'GraphicsDC'
    '44f3beca-a7c0-460e-9df2-bb8b99e0cba6/3619c3f2-afb2-4afc-b0e9-e7fef372de36/AC' = 'GraphicsAC'
    'SUB_SLEEP/RTCWAKE/DC'             = 'WakeTimers'
    'SUB_SLEEP/HIBERNATEIDLE/DC'       = 'HibernateIdle'
    'SUB_BUTTONS/LIDACTION/DC'         = 'LidHibernate'
    'fea3413e-7e05-4911-9a71-700331f1c294/f15576e8-98b7-4186-b944-eafa664402d9/DC' = 'NetStandby'
    'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Schedule\Maintenance|WakeUp' = 'MaintenanceWake'
}

function Get-PowerKey([string]$Sub, [string]$Setting, [string]$Side) {
    $k = $PowerKeys["$Sub/$Setting/$Side"]
    if ($k) { return $k }
    return "$Sub/$Setting/$Side"
}

function Test-NameMatch([string]$Name, [string[]]$Patterns) {
    foreach ($p in @($Patterns)) { if ($p -and $Name -like $p) { return $true } }
    return $false
}

# Side: DC = on battery, AC = plugged in.
function New-PowerSetting([string]$Sub, [string]$Setting, [string]$Side, [int]$Value, [string]$Note, [switch]$NeedsHibernate) {
    [pscustomobject]@{ Key = (Get-PowerKey $Sub $Setting $Side); Sub = $Sub; Setting = $Setting; Side = $Side; Value = $Value; Note = $Note; NeedsHibernate = [bool]$NeedsHibernate }
}

$Settings = @(
    New-PowerSetting 'SUB_PROCESSOR'   'PERFBOOSTMODE'   DC 0 'Turbo Boost on battery: disabled'
    New-PowerSetting 'SUB_ENERGYSAVER' 'ESBATTTHRESHOLD' DC $EnergySaverPercent "Energy saver on automatically at $EnergySaverPercent %"
    New-PowerSetting 'SUB_PCIEXPRESS'  'ASPM'            DC 2 'PCIe link power management: maximum savings'
    New-PowerSetting '2a737441-1930-4402-8d77-b2bebba308a3' '48e6b7a6-50f5-4782-a5d4-53bb8f07e226' DC 1 'USB selective suspend: enabled'
    New-PowerSetting '19cbb8fa-5279-450e-9fac-8a3d5fedd0c1' '12bbebe6-58d6-4636-95bb-3217ef867c1a' DC 3 'Wireless adapter: maximum power saving'
    New-PowerSetting '44f3beca-a7c0-460e-9df2-bb8b99e0cba6' '3619c3f2-afb2-4afc-b0e9-e7fef372de36' DC 2 'Intel graphics on battery: maximum battery life'
    New-PowerSetting 'SUB_SLEEP'       'RTCWAKE'         DC 0 'Wake timers on battery: disabled'
    New-PowerSetting 'SUB_SLEEP'       'HIBERNATEIDLE'   DC ($HibernateMinutes * 60) "Hibernate after $HibernateMinutes min of sleep" -NeedsHibernate
)
if ($KeepTurbo) {
    $Settings = @($Settings | Where-Object { -not ($_.Setting -eq 'PERFBOOSTMODE' -and $_.Side -eq 'DC') })
    $Settings = @(New-PowerSetting 'SUB_PROCESSOR' 'PERFEPP' DC $Epp "Turbo kept on battery, energy performance preference $Epp") + $Settings
}
if ($HibernateOnLid) {
    $Settings += New-PowerSetting 'SUB_BUTTONS' 'LIDACTION' DC 2 'Closing the Type Cover on battery: hibernate' -NeedsHibernate
}
if ($DisconnectedStandby) {
    $Settings += New-PowerSetting 'fea3413e-7e05-4911-9a71-700331f1c294' 'f15576e8-98b7-4186-b944-eafa664402d9' DC 0 'Networking in standby on battery: off'
}
if ($MaxPerformanceOnAC) {
    $Settings += New-PowerSetting '44f3beca-a7c0-460e-9df2-bb8b99e0cba6' '3619c3f2-afb2-4afc-b0e9-e7fef372de36' AC 0 'Intel graphics plugged in: maximum performance'
    $Settings += New-PowerSetting 'SUB_PROCESSOR' 'PERFBOOSTMODE' AC 2 'Turbo Boost plugged in: aggressive'
}

$RegSettings = @(
    [pscustomobject]@{ Key = 'MaintenanceWake'; Path = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Schedule\Maintenance'; Name = 'WakeUp'; Value = 0; Note = 'Automatic maintenance may not wake the PC' }
)

# ---------------------------------------------------------------------------
function Get-ActiveSchemeGuid {
    [regex]::Match((powercfg /getactivescheme | Out-String),
        '[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}').Value
}

# The last two hex values printed by /qh for one setting are the current AC and DC indexes.
# Returns $null if the setting does not exist (never throws).
function Get-PowerIndex([string]$Scheme, [string]$Sub, [string]$Setting, [string]$Side) {
    $ErrorActionPreference = 'Continue'
    try { $out = & powercfg /qh $Scheme $Sub $Setting 2>$null } catch { return $null }
    if ($LASTEXITCODE -ne 0) { return $null }
    $hex = @($out | Select-String '(0x[0-9a-fA-F]+)\s*$' | ForEach-Object { $_.Matches[0].Groups[1].Value })
    if ($hex.Count -lt 2) { return $null }
    $i = if ($Side -eq 'AC') { $hex.Count - 2 } else { $hex.Count - 1 }
    return [Convert]::ToInt32($hex[$i], 16)
}

function Set-PowerIndex([string]$Scheme, [string]$Sub, [string]$Setting, [string]$Side, [int]$Value) {
    $verb = if ($Side -eq 'AC') { '/setacvalueindex' } else { '/setdcvalueindex' }
    $out = & powercfg $verb $Scheme $Sub $Setting $Value 2>&1
    if ($LASTEXITCODE -ne 0) { throw "powercfg failed for ${Sub}/${Setting} ${Side}: $out" }
}

# Backup id; DC keeps the old "Sub/Setting" form so backups from earlier versions still match.
function Get-SettingId([string]$Sub, [string]$Setting, [string]$Side) {
    if ($Side -eq 'AC') { "$Sub/$Setting/AC" } else { "$Sub/$Setting" }
}

# Entries from earlier versions have only OldDc and no Side/Target.
# Target = the value this script last set (SurfaceCheck.ps1 compares against it).
function ConvertFrom-BackupEntry($v) {
    $side = if ($v.Side) { [string]$v.Side } else { 'DC' }
    $old  = if ($null -ne $v.Old) { $v.Old } else { $v.OldDc }
    $target = if ($null -ne $v.Target) { [int]$v.Target } else { $null }
    [pscustomobject]@{ Key = (Get-PowerKey $v.Sub $v.Setting $side); Sub = $v.Sub; Setting = $v.Setting; Side = $side; Old = [int]$old; Target = $target }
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
    # foreach form: @($emptyGenericList) inside a hashtable literal throws "Argument types do not match".
    [pscustomobject]@{ Scheme = $Scheme; Values = @(foreach ($x in $Values) { $x }); Registry = @(foreach ($x in $Registry) { $x }) } |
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
    $keepValues = New-Object System.Collections.Generic.List[object]   # not selected by -Only, or failed
    $keepRegistry = New-Object System.Collections.Generic.List[object]
    foreach ($raw in @($saved.Values)) {
        if (-not $raw) { continue }
        $v = ConvertFrom-BackupEntry $raw
        if ($Only -and -not (Test-NameMatch $v.Key $Only)) { $keepValues.Add($v); continue }
        if ($DryRun) { Write-Host "[DryRun] $($v.Key) ($($v.Sub)/$($v.Setting) $($v.Side)) -> $($v.Old)" -ForegroundColor Yellow; continue }
        try {
            Set-PowerIndex $scheme $v.Sub $v.Setting $v.Side $v.Old
            Write-Host "Restored $($v.Key) ($($v.Sub)/$($v.Setting) $($v.Side)) = $($v.Old)" -ForegroundColor Green
        } catch { $failed++; $keepValues.Add($v); Write-Warning $_ }
    }
    foreach ($r in @($saved.Registry)) {
        if (-not $r) { continue }
        $rKey = $PowerKeys["$($r.Path)|$($r.Name)"]
        if ($Only -and -not (Test-NameMatch $rKey $Only)) { $keepRegistry.Add($r); continue }
        if ($DryRun) {
            $what = if ($r.Existed) { "-> $($r.OldValue)" } else { 'remove' }
            Write-Host "[DryRun] $rKey ($($r.Path)\$($r.Name)) $what" -ForegroundColor Yellow; continue
        }
        try {
            if ($r.Existed) {
                New-ItemProperty -Path $r.Path -Name $r.Name -Value ([int]$r.OldValue) -PropertyType DWord -Force | Out-Null
                Write-Host "Restored $rKey ($($r.Path)\$($r.Name)) = $($r.OldValue)" -ForegroundColor Green
            } elseif (Get-ItemProperty -Path $r.Path -Name $r.Name -ErrorAction SilentlyContinue) {
                Remove-ItemProperty -Path $r.Path -Name $r.Name -ErrorAction Stop
                Write-Host "Removed $rKey ($($r.Path)\$($r.Name))" -ForegroundColor Green
            }
        } catch { $failed++; $keepRegistry.Add($r); Write-Warning "$($r.Path)\$($r.Name): $($_.Exception.Message)" }
    }
    if (-not $DryRun) {
        # Re-activate only if it is the active scheme: a partial undo must not switch the user's plan.
        if ($scheme -eq (Get-ActiveSchemeGuid)) { powercfg /setactive $scheme }
        if ($keepValues.Count -or $keepRegistry.Count) {
            Save-Backup $scheme $keepValues $keepRegistry
        } else {
            Remove-Item $BackupFile -ErrorAction SilentlyContinue
        }
        if ($failed) { Write-Warning "$failed value(s) were not restored; they stay in $BackupFile." }
        Write-Host "`nDone." -ForegroundColor Cyan
    }
    return
}

# ---------------------------------------------------------------------------
# Apply
# ---------------------------------------------------------------------------
$scheme = Get-ActiveSchemeGuid
if (-not $scheme) { throw 'Could not read the active power scheme.' }
Write-Host "Active scheme: $scheme" -ForegroundColor Cyan

# Keep the ORIGINAL values from the first run.
$backup = [ordered]@{}
$regBackup = [ordered]@{}
if (Test-Path $BackupFile) {
    $saved = Get-Content $BackupFile -Raw | ConvertFrom-Json
    if ($saved.Scheme -ne $scheme) {
        Write-Warning "Backup was made for scheme $($saved.Scheme), active is $scheme. Run -Undo first or switch back."
        return
    }
    foreach ($raw in @($saved.Values)) {
        if (-not $raw) { continue }
        $v = ConvertFrom-BackupEntry $raw
        $backup[(Get-SettingId $v.Sub $v.Setting $v.Side)] = $v
    }
    foreach ($r in @($saved.Registry)) { if ($r) { $regBackup["$($r.Path)|$($r.Name)"] = $r } }
}

# -KeepTurbo after a run that disabled Turbo: put the original boost mode back.
$turboId = 'SUB_PROCESSOR/PERFBOOSTMODE'
if ($KeepTurbo -and $backup.Contains($turboId)) {
    $Settings = @(New-PowerSetting 'SUB_PROCESSOR' 'PERFBOOSTMODE' DC $backup[$turboId].Old 'Turbo Boost on battery: original value restored') + $Settings
}

$hib = Get-HibernateState
if ($hib -ne 'full') {
    Write-Warning "Hibernation is '$hib'. Hibernate settings are skipped. To enable it: powercfg /h /type full"
    $Settings = @($Settings | Where-Object { -not $_.NeedsHibernate })
}

foreach ($s in @($Settings) + @($RegSettings)) {
    if (Test-NameMatch $s.Key $Exclude) { Write-Host "$($s.Key) excluded - kept." -ForegroundColor DarkGray }
}
$Settings    = @($Settings    | Where-Object { -not (Test-NameMatch $_.Key $Exclude) })
$RegSettings = @($RegSettings | Where-Object { -not (Test-NameMatch $_.Key $Exclude) })

$changed = $false
foreach ($s in $Settings) {
    $id = Get-SettingId $s.Sub $s.Setting $s.Side
    $label = "$($s.Key) ($($s.Sub)/$($s.Setting) $($s.Side))"
    $current = Get-PowerIndex $scheme $s.Sub $s.Setting $s.Side
    if ($null -eq $current) { Write-Warning "$label is not available on this system - skipped."; continue }
    if ($current -eq $s.Value) {
        # Keep the recorded target in sync, e.g. after switching between -KeepTurbo and the default.
        if (-not $DryRun -and $backup.Contains($id) -and $backup[$id].Target -ne $s.Value) {
            $backup[$id].Target = $s.Value
            Save-Backup $scheme $backup.Values $regBackup.Values
        }
        Write-Host "$label already $($s.Value)  ($($s.Note))"; continue
    }
    if ($DryRun) { Write-Host "[DryRun] ${label}: $current -> $($s.Value)  ($($s.Note))" -ForegroundColor Yellow; continue }

    if (-not $backup.Contains($id)) {
        $backup[$id] = [pscustomobject]@{ Key = $s.Key; Sub = $s.Sub; Setting = $s.Setting; Side = $s.Side; Old = $current; Target = $null }
    }
    $backup[$id].Target = $s.Value
    Save-Backup $scheme $backup.Values $regBackup.Values
    try {
        Set-PowerIndex $scheme $s.Sub $s.Setting $s.Side $s.Value
        $changed = $true
        Write-Host "${label}: $current -> $($s.Value)  ($($s.Note))" -ForegroundColor Green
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
        $regBackup[$id] = [pscustomobject]@{ Path = $r.Path; Name = $r.Name; Existed = ($null -ne $current); OldValue = $current; Target = $r.Value }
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
