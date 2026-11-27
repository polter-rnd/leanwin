#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Read-only health check for battery life on Surface Pro 5 (Windows 11).

.DESCRIPTION
    Changes nothing. Prints a report and saves it to
    %ProgramData%\SurfaceTweaks\check-<timestamp>.txt:
      - Windows build, Insider or not
      - battery: design vs full-charge capacity, wear, cycle count
      - power mode (overlay) and the on-battery values the SurfacePro5-Power.ps1 tweaks set
      - sleep: available sleep states, hibernation file type, active power requests,
        wake timers, devices allowed to wake the PC
      - hypervisor: Hyper-V / WSL / VM Platform / Sandbox, VBS and memory integrity
      - startup: Run keys (with their enabled/disabled state), startup folders,
        third-party logon/boot tasks, third-party auto-start services
      - firmware and drivers: UEFI version, Surface firmware, Wi-Fi, Bluetooth, Type Cover
      - which SurfaceTweaks scripts were applied (backup files), Windows Update and
        background-app policies
      - tweak state: every service, task, policy, power value and app from the scripts'
        own lists, current value vs target (lists are read from the .ps1 files in the same
        folder, never executed); shows what a Windows update has reset
      - top processes by CPU over -CpuSeconds (screen on, apps closed gives the best picture)

.PARAMETER CpuSeconds
    How long to sample CPU usage per process (default 30, 0 to skip).

.PARAMETER Reports
    Also create battery, sleep study and energy (60 s) HTML reports on the Desktop.

.PARAMETER StateJson
    For the GUI: run only the quick sections (system, battery, power mode, hibernation, background apps, tweak state)
    without console output and write them as JSON to this path.

.EXAMPLE
    .\SurfaceCheck.ps1
    .\SurfaceCheck.ps1 -CpuSeconds 60
    .\SurfaceCheck.ps1 -Reports
    .\SurfaceCheck.ps1 -StateJson C:\ProgramData\SurfaceTweaks\state.json
#>
[CmdletBinding()]
param(
    [ValidateRange(0, 600)]
    [int]$CpuSeconds = 30,
    [switch]$Reports,
    [string]$StateJson
)

$ErrorActionPreference = 'Continue'
$OutDir = Join-Path $env:ProgramData 'SurfaceTweaks'
$Report = New-Object System.Collections.Generic.List[string]
$Quiet  = [bool]$StateJson
$CheckState  = [ordered]@{}   # what -StateJson writes for the GUI

# ---------------------------------------------------------------------------
function Write-Section([string]$Title) {
    if ($Quiet) { return }
    $Report.Add(''); $Report.Add("== $Title ==")
    Write-Host "`n== $Title ==" -ForegroundColor Cyan
}

function Write-Line([string]$Text, [string]$Color = 'Gray') {
    if ($Quiet) { return }
    $Report.Add($Text)
    Write-Host $Text -ForegroundColor $Color
}

function Write-Table($Rows) {
    $rows = @($Rows)
    if (-not $rows.Count) { Write-Line '  (none)'; return }
    $text = $rows | Format-Table -AutoSize | Out-String -Width 220
    foreach ($l in ($text -split "`r?`n")) { if ($l.Trim()) { Write-Line "  $l" } }
}

function Write-Native([string[]]$Lines) {
    foreach ($l in @($Lines)) { if ("$l".Trim()) { Write-Line "  $l" } }
}

function Get-ActiveSchemeGuid {
    [regex]::Match((powercfg /getactivescheme | Out-String),
        '[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}').Value
}

# Current AC and DC index of one setting (last two hex values printed by /qh), or $null.
function Get-AcDc([string]$Scheme, [string]$Sub, [string]$Setting) {
    try { $out = & powercfg /qh $Scheme $Sub $Setting 2>$null } catch { return $null }
    if ($LASTEXITCODE -ne 0) { return $null }
    $hex = @($out | Select-String '(0x[0-9a-fA-F]+)\s*$' | ForEach-Object { $_.Matches[0].Groups[1].Value })
    if ($hex.Count -lt 2) { return $null }
    [pscustomobject]@{
        Ac = [Convert]::ToInt32($hex[$hex.Count - 2], 16)
        Dc = [Convert]::ToInt32($hex[$hex.Count - 1], 16)
    }
}

function Get-HibernateState {
    $p = Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Power' -ErrorAction SilentlyContinue
    if (-not $p) { return 'off' }
    $enabled = if ($null -ne $p.HibernateEnabled) { $p.HibernateEnabled } else { $p.HibernateEnabledDefault }
    if ($enabled -ne 1) { return 'off' }
    if ($null -ne $p.HiberFileType -and $p.HiberFileType -ne 2) { return 'reduced' }
    return 'full'
}

function Read-JsonFile([string]$Name) {
    $p = Join-Path $OutDir $Name
    if (-not (Test-Path $p)) { return $null }
    try { $j = Get-Content $p -Raw | ConvertFrom-Json; return $j } catch { return $null }
}

# ---------------------------------------------------------------------------
# System
# ---------------------------------------------------------------------------
$nt = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
$cs = Get-CimInstance Win32_ComputerSystem
Write-Section 'System'
Write-Line ("  {0} {1}, build {2}.{3}" -f $nt.ProductName, $nt.DisplayVersion, $nt.CurrentBuild, $nt.UBR)
Write-Line ("  {0} {1}, RAM {2} GB" -f $cs.Manufacturer, $cs.Model, [math]::Round($cs.TotalPhysicalMemory / 1GB))
$selfHost = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\WindowsSelfHost\Applicability' -ErrorAction SilentlyContinue
if ($selfHost -and ($selfHost.BranchName -or $selfHost.EnablePreviewBuilds)) {
    Write-Line "  Windows Insider: YES (channel: $($selfHost.BranchName))" 'Yellow'
} else {
    Write-Line '  Windows Insider: no'
}
$CheckState.System = [ordered]@{
    Product = [string]$nt.ProductName; Version = [string]$nt.DisplayVersion; Build = "$($nt.CurrentBuild).$($nt.UBR)"
    Model = "$($cs.Manufacturer) $($cs.Model)"; Insider = [bool]($selfHost -and ($selfHost.BranchName -or $selfHost.EnablePreviewBuilds))
}

# ---------------------------------------------------------------------------
# Battery
# ---------------------------------------------------------------------------
Write-Section 'Battery'
$static = @(Get-CimInstance -Namespace root\wmi -ClassName BatteryStaticData -ErrorAction SilentlyContinue)
$full   = @(Get-CimInstance -Namespace root\wmi -ClassName BatteryFullChargedCapacity -ErrorAction SilentlyContinue)
$cycle  = @(Get-CimInstance -Namespace root\wmi -ClassName BatteryCycleCount -ErrorAction SilentlyContinue)
$status = @(Get-CimInstance -Namespace root\wmi -ClassName BatteryStatus -ErrorAction SilentlyContinue)
if ($static.Count -and $full.Count) {
    $design = [double]$static[0].DesignedCapacity
    $fcc    = [double]$full[0].FullChargedCapacity
    $wear   = if ($design) { [math]::Round(100 * $fcc / $design, 1) } else { 0 }
    $color  = if ($wear -lt 70) { 'Yellow' } else { 'Gray' }
    Write-Line ("  Design {0:N1} Wh, full charge {1:N1} Wh -> {2} % of original capacity" -f ($design / 1000), ($fcc / 1000), $wear) $color
    $CheckState.Battery = [ordered]@{ DesignWh = [math]::Round($design / 1000, 1); FullWh = [math]::Round($fcc / 1000, 1); HealthPercent = $wear }
    if ($status.Count) { $CheckState.Battery.OnCharger = [bool]$status[0].PowerOnline; $CheckState.Battery.RemainingWh = [math]::Round($status[0].RemainingCapacity / 1000, 1) }
    if ($cycle.Count -and $cycle[0].CycleCount) { Write-Line "  Cycle count: $($cycle[0].CycleCount)" }
    if ($status.Count) {
        $s = $status[0]
        $src = if ($s.PowerOnline) { 'charger' } else { 'battery' }
        $rate = if ($s.DischargeRate) { ", discharging at {0:N1} W" -f ($s.DischargeRate / 1000) } else { '' }
        Write-Line ("  Now: {0:N1} Wh remaining, on {1}{2}" -f ($s.RemainingCapacity / 1000), $src, $rate)
    }
} else {
    Write-Line '  Battery data not available (root\wmi Battery* classes).' 'Yellow'
}

# ---------------------------------------------------------------------------
# Power settings
# ---------------------------------------------------------------------------
Write-Section 'Power: mode and settings (AC = plugged in, DC = battery; Tweak = DC unless marked)'
$scheme = Get-ActiveSchemeGuid
Write-Line "  Active scheme: $scheme"
$overlays = @{
    '961cc777-2547-4f9d-8174-7d86181b8a7a' = 'Best power efficiency'
    '00000000-0000-0000-0000-000000000000' = 'Balanced'
    'ded574b5-45a0-4f42-8737-46345c09c238' = 'Best performance'
}
$ps = Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Power\User\PowerSchemes' -ErrorAction SilentlyContinue
# -MaxPerformanceOnAC applied = the power backup holds an AC value; then plugged in should be Best performance.
$maxPerfAc = [bool](@((Read-JsonFile 'power-backup.json').Values | Where-Object { $_ -and $_.Side -eq 'AC' }).Count)
foreach ($side in 'Dc', 'Ac') {
    $g = [string]$ps."ActiveOverlay${side}PowerScheme"
    if (-not $g) { $g = '00000000-0000-0000-0000-000000000000' }
    $name = if ($overlays.ContainsKey($g)) { $overlays[$g] } else { $g }
    $label = if ($side -eq 'Dc') { 'on battery' } else { 'plugged in' }
    $want = if ($side -eq 'Dc') { 'Best power efficiency' } elseif ($maxPerfAc) { 'Best performance' } else { $null }
    $color = if ($want -and $name -ne $want) { 'Yellow' } else { 'Gray' }
    $hint = if ($want -and $name -ne $want) { " (want: $want; Settings > System > Power & battery > Power mode)" } else { '' }
    Write-Line "  Power mode ${label}: $name$hint" $color
    if (-not $CheckState.PowerMode) { $CheckState.PowerMode = [ordered]@{} }
    $CheckState.PowerMode[$(if ($side -eq 'Dc') { 'Battery' } else { 'PluggedIn' })] = $name
}

$checks = @(
    @{ N = 'Turbo Boost (0 = off)';            Sub = 'SUB_PROCESSOR';   Set = 'PERFBOOSTMODE';   Want = 'DC 0 (on with -KeepTurbo); AC 2 with -MaxPerformanceOnAC' }
    @{ N = 'EPP (0 perf .. 100 saving)';       Sub = 'SUB_PROCESSOR';   Set = 'PERFEPP';         Want = 'DC 75 with -KeepTurbo' }
    @{ N = 'Energy saver threshold %';         Sub = 'SUB_ENERGYSAVER'; Set = 'ESBATTTHRESHOLD'; Want = 40 }
    @{ N = 'PCIe ASPM (2 = max savings)';      Sub = 'SUB_PCIEXPRESS';  Set = 'ASPM';            Want = 2 }
    @{ N = 'USB selective suspend (1 = on)';   Sub = '2a737441-1930-4402-8d77-b2bebba308a3'; Set = '48e6b7a6-50f5-4782-a5d4-53bb8f07e226'; Want = 1 }
    @{ N = 'Wi-Fi power saving (3 = max)';     Sub = '19cbb8fa-5279-450e-9fac-8a3d5fedd0c1'; Set = '12bbebe6-58d6-4636-95bb-3217ef867c1a'; Want = 3 }
    @{ N = 'Intel graphics (2 = max battery)'; Sub = '44f3beca-a7c0-460e-9df2-bb8b99e0cba6'; Set = '3619c3f2-afb2-4afc-b0e9-e7fef372de36'; Want = 'DC 2; AC 0 with -MaxPerformanceOnAC' }
    @{ N = 'Wake timers (0 = off)';            Sub = 'SUB_SLEEP';       Set = 'RTCWAKE';         Want = 0 }
    @{ N = 'Hibernate after, s';               Sub = 'SUB_SLEEP';       Set = 'HIBERNATEIDLE';   Want = 3600 }
    @{ N = 'Sleep after, s';                   Sub = 'SUB_SLEEP';       Set = 'STANDBYIDLE';     Want = $null }
    @{ N = 'Screen off after, s';              Sub = 'SUB_VIDEO';       Set = 'VIDEOIDLE';       Want = $null }
    @{ N = 'Lid/Type Cover (1 sleep, 2 hib.)'; Sub = 'SUB_BUTTONS';     Set = 'LIDACTION';       Want = $null }
    @{ N = 'Network in standby (0 = off)';     Sub = 'fea3413e-7e05-4911-9a71-700331f1c294'; Set = 'f15576e8-98b7-4186-b944-eafa664402d9'; Want = $null }
)
$rows = foreach ($c in $checks) {
    $v = Get-AcDc $scheme $c.Sub $c.Set
    [pscustomobject]@{
        Setting  = $c.N
        AC       = if ($v) { $v.Ac } else { 'n/a' }
        DC       = if ($v) { $v.Dc } else { 'n/a' }
        Tweak    = if ($null -ne $c.Want) { $c.Want } else { '' }
    }
}
Write-Table $rows
$mw = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Schedule\Maintenance' -ErrorAction SilentlyContinue
$wake = if ($mw -and $null -ne $mw.WakeUp) { $mw.WakeUp } else { '(not set = may wake)' }
Write-Line "  Automatic maintenance WakeUp: $wake"

$hib = Get-HibernateState
$CheckState.Hibernate = $hib

# Slow sections (sleep diagnostics, hypervisor, startup, drivers) are skipped for -StateJson.
if (-not $StateJson) {
# ---------------------------------------------------------------------------
# Sleep
# ---------------------------------------------------------------------------
Write-Section 'Sleep'
Write-Line "  Hibernation: $hib" $(if ($hib -ne 'full') { 'Yellow' } else { 'Gray' })
Write-Line '  -- powercfg /a'
Write-Native (powercfg /a)
Write-Line '  -- powercfg /requests (anything listed here keeps the PC or display awake)'
Write-Native (powercfg /requests)
Write-Line '  -- powercfg /waketimers'
Write-Native (powercfg /waketimers)
Write-Line '  -- devices allowed to wake the PC'
Write-Native (powercfg /devicequery wake_armed)

# ---------------------------------------------------------------------------
# Hypervisor and VBS
# ---------------------------------------------------------------------------
Write-Section 'Hypervisor and virtualization-based security'
$featNames = 'Microsoft-Hyper-V-All', 'Microsoft-Hyper-V', 'VirtualMachinePlatform', 'HypervisorPlatform',
             'Microsoft-Windows-Subsystem-Linux', 'Containers-DisposableClientVM', 'Containers'
$feats = @(Get-WindowsOptionalFeature -Online -ErrorAction SilentlyContinue |
    Where-Object { $featNames -contains $_.FeatureName -and "$($_.State)" -eq 'Enabled' })
if ($feats.Count) {
    foreach ($f in $feats) { Write-Line "  Enabled: $($f.FeatureName)" 'Yellow' }
    Write-Line '  If you do not use them: Disable-WindowsOptionalFeature -Online -FeatureName <name> (the hypervisor then stops running).'
} else {
    Write-Line '  Hyper-V / WSL / VM Platform / Sandbox: not enabled'
}
$bcd = (bcdedit /enum '{current}' 2>$null | Select-String 'hypervisorlaunchtype') -replace '\s+', ' '
Write-Line "  bcdedit: $(if ($bcd) { $bcd.Trim() } else { 'hypervisorlaunchtype not set' })"
$dg = Get-CimInstance -Namespace root\Microsoft\Windows\DeviceGuard -ClassName Win32_DeviceGuard -ErrorAction SilentlyContinue
if ($dg) {
    $vbs = switch ([int]$dg.VirtualizationBasedSecurityStatus) { 0 { 'off' } 1 { 'enabled, not running' } 2 { 'running' } default { "$_" } }
    $svc = @($dg.SecurityServicesRunning)
    $hvci = if ($svc -contains 2) { 'running' } else { 'off' }
    Write-Line "  VBS: $vbs; memory integrity (HVCI): $hvci"
    Write-Line '  (VBS/HVCI cost a little performance and battery; turning them off weakens protection - not recommended.)'
}

# ---------------------------------------------------------------------------
# Startup
# ---------------------------------------------------------------------------
Write-Section 'Startup'
function Get-ApprovedState([string]$ApprovedKey, [string]$Name) {
    $v = (Get-ItemProperty -Path $ApprovedKey -Name $Name -ErrorAction SilentlyContinue).$Name
    if ($v -is [byte[]] -and $v.Length) { if ($v[0] % 2) { return 'disabled' } }
    return 'enabled'
}
$runKeys = @(
    @{ Label = 'HKCU Run';   Key = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run';             Approved = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run' }
    @{ Label = 'HKLM Run';   Key = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run';             Approved = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run' }
    @{ Label = 'HKLM Run32'; Key = 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Run'; Approved = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run32' }
)
$startRows = foreach ($rk in $runKeys) {
    $item = Get-ItemProperty -Path $rk.Key -ErrorAction SilentlyContinue
    if (-not $item) { continue }
    foreach ($prop in $item.PSObject.Properties) {
        if ($prop.Name -like 'PS*') { continue }
        [pscustomobject]@{
            Where   = $rk.Label
            Name    = $prop.Name
            State   = Get-ApprovedState $rk.Approved $prop.Name
            Command = ([string]$prop.Value).Substring(0, [math]::Min(90, ([string]$prop.Value).Length))
        }
    }
}
$folders = @(
    @{ Dir = [Environment]::GetFolderPath('Startup');       Approved = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\StartupFolder' }
    @{ Dir = [Environment]::GetFolderPath('CommonStartup'); Approved = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\StartupFolder' }
)
$startRows = @($startRows) + @(foreach ($f in $folders) {
    Get-ChildItem -Path $f.Dir -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne 'desktop.ini' } | ForEach-Object {
        [pscustomobject]@{ Where = 'Startup folder'; Name = $_.Name; State = Get-ApprovedState $f.Approved $_.Name; Command = $_.FullName }
    }
})
Write-Table $startRows

Write-Line '  -- third-party scheduled tasks that run at logon or boot'
$taskRows = Get-ScheduledTask -ErrorAction SilentlyContinue |
    Where-Object { $_.TaskPath -notlike '\Microsoft\*' -and $_.State -ne 'Disabled' -and
        @($_.Triggers | Where-Object { $_.CimClass.CimClassName -in 'MSFT_TaskLogonTrigger', 'MSFT_TaskBootTrigger' }).Count } |
    ForEach-Object { [pscustomobject]@{ Task = "$($_.TaskPath)$($_.TaskName)"; State = "$($_.State)" } }
Write-Table $taskRows

Write-Line '  -- third-party services that start automatically'
$svcRows = Get-CimInstance Win32_Service -ErrorAction SilentlyContinue |
    Where-Object { $_.StartMode -eq 'Auto' -and $_.PathName -and $_.PathName -notmatch '\\Windows\\(System32|SysWOW64|servicing)\\' -and
                   $_.PathName -notmatch '\\Windows Defender\\|\\Microsoft\\Windows Defender' } |
    Sort-Object Name |
    ForEach-Object { [pscustomobject]@{ Service = $_.Name; State = $_.State; Display = $_.DisplayName } }
Write-Table $svcRows

# ---------------------------------------------------------------------------
# Firmware and drivers
# ---------------------------------------------------------------------------
Write-Section 'Firmware and drivers'
$bios = Get-CimInstance Win32_BIOS -ErrorAction SilentlyContinue
if ($bios) { Write-Line ("  UEFI: {0}, {1:yyyy-MM-dd}" -f $bios.SMBIOSBIOSVersion, $bios.ReleaseDate) }
$drvRows = Get-CimInstance Win32_PnPSignedDriver -ErrorAction SilentlyContinue |
    Where-Object { $_.DeviceName -and ($_.DeviceClass -eq 'FIRMWARE' -or
        $_.DeviceName -match 'Marvell|AVASTAR|Wireless|Wi-?Fi|Bluetooth|Type Cover|Surface Pen|Intel\(R\) (HD|UHD|Iris)|Management Engine') } |
    Sort-Object DeviceClass, DeviceName -Unique |
    ForEach-Object {
        $date = if ($_.DriverDate) { ([datetime]$_.DriverDate).ToString('yyyy-MM-dd') } else { '' }
        [pscustomobject]@{ Class = $_.DeviceClass; Device = $_.DeviceName; Version = $_.DriverVersion; Date = $date }
    }
Write-Table $drvRows
Write-Line '  Newest Surface Pro 5 firmware/drivers: Windows Update (optional updates) or the Surface Pro (5th Gen) driver pack MSI.'
}   # end of slow sections

# ---------------------------------------------------------------------------
# SurfaceTweaks state and related policies
# ---------------------------------------------------------------------------
Write-Section 'SurfaceTweaks state'
foreach ($f in 'services-backup.json', 'tasks-backup.json', 'policies-backup.json', 'power-backup.json', 'apps-removed.json') {
    $p = Join-Path $OutDir $f
    $state = if (Test-Path $p) { 'present (applied, can be undone)' } else { '-' }
    if ($f -eq 'apps-removed.json' -and (Test-Path $p)) { $state = 'present (apps were removed)' }
    Write-Line ("  {0,-22} {1}" -f $f, $state)
}
$snapDir = Join-Path $OutDir 'Snapshots'
$snaps = @(Get-ChildItem $snapDir -Directory -ErrorAction SilentlyContinue)
Write-Line "  Snapshots: $($snaps.Count)  ($snapDir)"
$au = Get-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU' -ErrorAction SilentlyContinue
Write-Line "  Windows Update AUOptions policy: $(if ($au -and $null -ne $au.AUOptions) { $au.AUOptions } else { '(not set)' })"
$ap = Get-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\AppPrivacy' -ErrorAction SilentlyContinue
Write-Line "  LetAppsRunInBackground policy: $(if ($ap -and $null -ne $ap.LetAppsRunInBackground) { $ap.LetAppsRunInBackground } else { '(not set)' })"
$CheckState.BackgroundApps = [ordered]@{
    Policy = $(if ($ap) { $ap.LetAppsRunInBackground } else { $null })
    Allowed = @(if ($ap -and $ap.LetAppsRunInBackground_ForceAllowTheseApps) { $ap.LetAppsRunInBackground_ForceAllowTheseApps })
    # Was the exception list written by SurfacePro5-Policies.ps1 (so it can be undone)?
    InBackup = [bool](@((Read-JsonFile 'policies-backup.json').Entries) | Where-Object { $_ -and $_.Name -eq 'LetAppsRunInBackground_ForceAllowTheseApps' })
}
if ($ap -and $ap.LetAppsRunInBackground_ForceAllowTheseApps) {
    Write-Line "  Background allowed for: $(@($ap.LetAppsRunInBackground_ForceAllowTheseApps) -join ', ')"
}

# ---------------------------------------------------------------------------
# Tweak state: every item from the scripts' own lists, current value vs target.
# The lists are read from the .ps1 files next to this one (parsed, never executed).
# ---------------------------------------------------------------------------
function Get-ScriptAst([string]$Name) {
    $path = Join-Path $PSScriptRoot $Name
    if (-not (Test-Path $path)) { return $null }
    $tokens = $null; $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$tokens, [ref]$errors)
    if ($errors) { return $null }
    return [pscustomobject]@{ Ast = $ast; Tokens = $tokens }
}

function Get-ConstValue($Node) {
    if ($Node -is [System.Management.Automation.Language.PipelineAst]) { $Node = $Node.GetPureExpression() }
    if ($Node -is [System.Management.Automation.Language.CommandExpressionAst]) { $Node = $Node.Expression }
    if (-not $Node) { throw 'not a constant' }
    return $Node.SafeGetValue()
}

# Ordered entries of a constant hashtable literal: Key, Value, Comment (end-of-line comment).
function ConvertFrom-HashtableAst($Ht, $Tokens) {
    $list = New-Object System.Collections.Generic.List[object]
    foreach ($kv in $Ht.KeyValuePairs) {
        try { $k = [string](Get-ConstValue $kv.Item1); $v = Get-ConstValue $kv.Item2 } catch { continue }
        $line = $kv.Item1.Extent.StartLineNumber
        $c = @($Tokens | Where-Object { $_.Kind -eq 'Comment' -and $_.Extent.StartLineNumber -eq $line } | Select-Object -First 1)
        $comment = if ($c.Count) { $c[0].Text.TrimStart('#').Trim() } else { '' }
        $list.Add([pscustomobject]@{ Key = $k; Value = $v; Comment = $comment })
    }
    return ,$list
}

# Right-hand side of the top-level assignment "$Var = ...".
function Get-AssignedValueAst($Ast, [string]$Var) {
    $a = $Ast.Find({ param($n)
        $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and
        $n.Left.Extent.Text -eq ('$' + $Var) }, $false)
    if ($a) { return $a.Right }
    return $null
}

function Get-ScriptHashtable($Parsed, [string]$Var) {
    $rhs = Get-AssignedValueAst $Parsed.Ast $Var
    if (-not $rhs) { return ,(New-Object System.Collections.Generic.List[object]) }
    $ht = $rhs.Find({ param($n) $n -is [System.Management.Automation.Language.HashtableAst] }, $true)
    if ($ht) { return ,(ConvertFrom-HashtableAst $ht $Parsed.Tokens) }
    return ,(New-Object System.Collections.Generic.List[object])
}

# Task state ('Disabled', 'Ready', ...) or $null if the task does not exist. Uses the Task Scheduler
# COM API: Get-ScheduledTask costs about 1.5 s per call on a Surface Pro 5 (31 tasks = 45+ s).
$script:TaskService = $null
try { $script:TaskService = New-Object -ComObject Schedule.Service; $script:TaskService.Connect() } catch { $script:TaskService = $null }
function Get-TaskState([string]$Path, [string]$Name) {
    if ($script:TaskService) {
        try {
            $folderPath = $Path.TrimEnd('\'); if (-not $folderPath) { $folderPath = '\' }
            switch ($script:TaskService.GetFolder($folderPath).GetTask($Name).State) {
                1 { return 'Disabled' } 2 { return 'Queued' } 3 { return 'Ready' } 4 { return 'Running' } default { return 'Unknown' }
            }
        } catch {
            # 0x80070002 / 0x80070003: task or folder not found. Anything else (e.g. access denied): ask the cmdlet.
            if ($_.Exception.HResult -in -2147024894, -2147024893) { return $null }
        }
    }
    $task = Get-ScheduledTask -TaskPath $Path -TaskName $Name -ErrorAction SilentlyContinue
    if ($task) { return "$($task.State)" }
    return $null
}

function Get-ServiceStartMode([string]$Name) {
    $p = Get-ItemProperty -Path "HKLM:\SYSTEM\CurrentControlSet\Services\$Name" -ErrorAction SilentlyContinue
    if (-not $p -or $null -eq $p.Start) { return $null }
    switch ([int]$p.Start) {
        2       { if ($p.DelayedAutostart -eq 1) { 'AutomaticDelayed' } else { 'Automatic' } }
        3       { 'Manual' }
        4       { 'Disabled' }
        default { "Raw:$($p.Start)" }
    }
}

function Format-StateValue($v) { if ($null -eq $v) { '(not set)' } else { @($v) -join ';' } }

function New-TweakRow([string]$Script, [string]$Key, [string]$Item, [string]$Note, [bool]$Optional, [bool]$Applied, $Now, $Expected, [string]$Status) {
    [pscustomobject]@{
        Script = $Script; Key = $Key; Item = $Item; Note = $Note; Optional = $Optional; Applied = $Applied
        Now = $(if ($null -eq $Now) { '' } else { [string]$Now }); Expected = [string]$Expected; Status = $Status
    }
}

# Status: OK (on target), DIFFERENT (off target), absent (not on this system), present (app still
# installed, never removed by the script), skipped (not applicable), notarget (old backup, no target),
# protected (app the Apps script never removes).
# Applied = the item is in that script's backup (or removal log), i.e. the script changed it.
function Get-TweakState {
    $rows = New-Object System.Collections.Generic.List[object]
    $applied = [ordered]@{}

    # --- Services ---
    $svc = Get-ScriptAst 'SurfacePro5-Services.ps1'
    $bk = Read-JsonFile 'services-backup.json'
    $applied.Services = $null -ne $bk
    $inBackup = @(@($bk) | Where-Object { $_ } | ForEach-Object { $_.Name })
    if ($svc) {
        foreach ($set in @(@{ Var = 'Core'; Opt = $false }, @{ Var = 'Optional'; Opt = $true })) {
            foreach ($e in (Get-ScriptHashtable $svc $set.Var)) {
                $now = Get-ServiceStartMode $e.Key
                $status = if (-not $now) { 'absent' } elseif ($now -eq $e.Value) { 'OK' } else { 'DIFFERENT' }
                $rows.Add((New-TweakRow 'Services' $e.Key $e.Key $e.Comment $set.Opt ($inBackup -contains $e.Key) $now $e.Value $status))
            }
        }
    }

    # --- Scheduled tasks ---
    $tsk = Get-ScriptAst 'SurfacePro5-Tasks.ps1'
    $bk = Read-JsonFile 'tasks-backup.json'
    $applied.Tasks = $null -ne $bk
    $inBackup = @(@($bk) | Where-Object { $_ } | ForEach-Object { "$($_.Path)$($_.Name)" })
    if ($tsk) {
        $rhs = Get-AssignedValueAst $tsk.Ast 'Tasks'
        $hts = if ($rhs) { @($rhs.FindAll({ param($n) $n -is [System.Management.Automation.Language.HashtableAst] }, $true)) } else { @() }
        foreach ($ht in $hts) {
            $t = @{}; foreach ($e in (ConvertFrom-HashtableAst $ht $tsk.Tokens)) { $t[$e.Key] = $e.Value }
            $key = "$($t.Path)$($t.Name)"
            $now = Get-TaskState $t.Path $t.Name
            $status = if (-not $now) { 'absent' } elseif ($now -eq 'Disabled') { 'OK' } else { 'DIFFERENT' }
            $rows.Add((New-TweakRow 'Tasks' $key $key $t.Note $false ($inBackup -contains $key) $now 'Disabled' $status))
        }
    }

    # --- Policies ---
    $pol = Get-ScriptAst 'SurfacePro5-Policies.ps1'
    $bk = Read-JsonFile 'policies-backup.json'
    $applied.Policies = $null -ne $bk
    $inBackup = @(@($bk.Entries) | Where-Object { $_ } | ForEach-Object { "$($_.Path)\$($_.Name)" })
    $isInsider = [bool]($selfHost -and ($selfHost.BranchName -or $selfHost.EnablePreviewBuilds))
    if ($pol) {
        $calls = $pol.Ast.FindAll({ param($n)
            $n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -eq 'New-Policy' }, $true)
        foreach ($c in $calls) {
            $el = $c.CommandElements
            if ($el.Count -lt 4) { continue }
            # Calls with computed values (the background-app exception list) are not constants: skipped here.
            try { $path = [string](Get-ConstValue $el[1]); $name = [string](Get-ConstValue $el[2]); $value = Get-ConstValue $el[3] } catch { continue }
            $note = ''; if ($el.Count -ge 5) { try { $note = [string](Get-ConstValue $el[4]) } catch { } }
            $p = $c.Parent
            while ($p -and -not ($p -is [System.Management.Automation.Language.AssignmentStatementAst])) { $p = $p.Parent }
            $optional = -not ($p -and $p.Left.Extent.Text -eq '$Core')
            $key = "$path\$name"
            $item = Get-ItemProperty -Path $path -Name $name -ErrorAction SilentlyContinue
            $now = if ($item) { Format-StateValue $item.$name } else { '(not set)' }
            $exp = Format-StateValue $value
            $status = if ($name -eq 'AllowTelemetry' -and $isInsider) { 'skipped' } elseif ($now -eq $exp) { 'OK' } else { 'DIFFERENT' }
            $rows.Add((New-TweakRow 'Policies' $key $name $note $optional ($inBackup -contains $key) $now $exp $status))
        }
    }

    # --- Power (what the script set, from its backup) ---
    $pow = Get-ScriptAst 'SurfacePro5-Power.ps1'
    $powerKeys = @{}
    if ($pow) { foreach ($e in (Get-ScriptHashtable $pow 'PowerKeys')) { $powerKeys[$e.Key] = [string]$e.Value } }
    $bk = Read-JsonFile 'power-backup.json'
    $applied.Power = $null -ne $bk
    if ($bk) {
        foreach ($v in @($bk.Values)) {
            if (-not $v) { continue }
            $side = if ($v.Side) { [string]$v.Side } else { 'DC' }
            $key = $powerKeys["$($v.Sub)/$($v.Setting)/$side"]; if (-not $key) { $key = "$($v.Sub)/$($v.Setting)/$side" }
            $cur = Get-AcDc $scheme $v.Sub $v.Setting
            $now = if ($cur) { if ($side -eq 'AC') { $cur.Ac } else { $cur.Dc } } else { $null }
            $status = if ($null -eq $v.Target) { 'notarget' } elseif ($null -eq $now) { 'absent' } elseif ([int]$now -eq [int]$v.Target) { 'OK' } else { 'DIFFERENT' }
            $rows.Add((New-TweakRow 'Power' $key "$($v.Sub)/$($v.Setting) $side" '' $false $true $now $v.Target $status))
        }
        foreach ($r in @($bk.Registry)) {
            if (-not $r) { continue }
            $key = $powerKeys["$($r.Path)|$($r.Name)"]; if (-not $key) { $key = "$($r.Path)\$($r.Name)" }
            $item = Get-ItemProperty -Path $r.Path -Name $r.Name -ErrorAction SilentlyContinue
            $now = if ($item) { $item.($r.Name) } else { $null }
            $status = if ($null -eq $r.Target) { 'notarget' } elseif ($null -ne $now -and [int]$now -eq [int]$r.Target) { 'OK' } else { 'DIFFERENT' }
            $rows.Add((New-TweakRow 'Power' $key "$($r.Path)\$($r.Name)" '' $false $true $now $r.Target $status))
        }
    }

    # --- Apps ---
    $app = Get-ScriptAst 'SurfacePro5-Apps.ps1'
    $log = Read-JsonFile 'apps-removed.json'
    $applied.Apps = $null -ne $log
    $removed = @{}; foreach ($l in @($log)) { if ($l) { $removed[[string]$l.Name] = $l } }
    if ($app) {
        # Installed = installed for at least one user. A package left "Staged" after removal (installed for
        # nobody, cleaned up by Windows later) does not count.
        $installed = @{}; $pkgByName = @{}
        foreach ($p in @(Get-AppxPackage -AllUsers -ErrorAction SilentlyContinue)) {
            $users = @($p.PackageUserInformation)
            if (-not $users.Count -or @($users | Where-Object { "$($_.InstallState)" -eq 'Installed' }).Count) {
                $installed[$p.Name] = $p.PackageFamilyName
                if (-not $pkgByName.ContainsKey($p.Name)) { $pkgByName[$p.Name] = $p }
            }
        }
        $provNames = @(Get-AppxProvisionedPackage -Online -ErrorAction SilentlyContinue | ForEach-Object DisplayName)
        $listed = @{}
        # Group: core / optional (the script's lists), extra (any other installed or -Name-removed app),
        # protected (never removed, same rules as Get-ProtectedReason in the Apps script).
        $addApp = {
            param([string]$Name, [string]$Note, [string]$Group)
            $inst = $installed.ContainsKey($Name); $prov = $provNames -contains $Name
            $now = if ($inst -and $prov) { 'installed + provisioned' } elseif ($inst) { 'installed' } elseif ($prov) { 'provisioned' } else { 'removed' }
            $wasRemoved = $removed.ContainsKey($Name)
            $status = if ($Group -eq 'protected') { 'protected' } elseif ($now -eq 'removed') { 'OK' } elseif ($wasRemoved) { 'DIFFERENT' } else { 'present' }
            $row = New-TweakRow 'Apps' $Name $Name $Note ($Group -ne 'core') $wasRemoved $now 'removed' $status
            $pfn = if ($inst) { $installed[$Name] } elseif ($wasRemoved) { $removed[$Name].PackageFamilyName } else { $null }
            $row | Add-Member -NotePropertyName PackageFamilyName -NotePropertyValue $pfn
            $row | Add-Member -NotePropertyName Group -NotePropertyValue $Group
            $rows.Add($row)
            $listed[$Name] = $true
        }
        foreach ($set in @(@{ Var = 'Core'; Group = 'core' }, @{ Var = 'Optional'; Group = 'optional' })) {
            foreach ($e in (Get-ScriptHashtable $app $set.Var)) { & $addApp $e.Key ([string]$e.Value) $set.Group }
        }
        $protect = @(Get-ScriptHashtable $app 'Protected')
        $labels = @{}; foreach ($e in (Get-ScriptHashtable $app 'Labels')) { $labels[$e.Key] = [string]$e.Value }
        $others = @(@($pkgByName.Keys) + @($removed.Keys) | Where-Object { -not $listed.ContainsKey($_) } | Sort-Object -Unique)
        foreach ($n in $others) {
            $p = $pkgByName[$n]
            if ($p -and ($p.IsFramework -or $p.IsResourcePackage)) { continue }   # not apps: hidden
            $why = $null
            foreach ($e in $protect) { if ($n -like $e.Key) { $why = [string]$e.Value; break } }
            if (-not $why -and $p) {
                if ($p.NonRemovable) { $why = 'Windows marks it as non-removable' }
                elseif ("$($p.SignatureKind)" -eq 'System') { $why = 'part of Windows' }
            }
            $note = if ($why) { $why } elseif ($labels.ContainsKey($n)) { $labels[$n] } elseif ($removed.ContainsKey($n)) { [string]$removed[$n].Note } else { '' }
            & $addApp $n $note $(if ($why) { 'protected' } else { 'extra' })
        }
    }

    # Current value of every power setting the Power script knows (for the GUI power tab).
    $powerNow = foreach ($k in $powerKeys.Keys) {
        $name = $powerKeys[$k]
        if ($k -like '*|*') {
            $path, $vn = $k -split '\|', 2
            $item = Get-ItemProperty -Path $path -Name $vn -ErrorAction SilentlyContinue
            [pscustomobject]@{ Key = $name; Value = $(if ($item) { $item.$vn } else { $null }) }
        } else {
            $sub, $set, $side = $k -split '/'
            $cur = Get-AcDc $scheme $sub $set
            [pscustomobject]@{ Key = $name; Value = $(if ($cur) { if ($side -eq 'AC') { $cur.Ac } else { $cur.Dc } } else { $null }) }
        }
    }

    [pscustomobject]@{ Rows = $rows; Applied = $applied; PowerNow = @($powerNow) }
}

# Prints one summary line plus the items that are off target.
function Write-TweakResult([string]$Title, $Rows) {
    $rows = @($Rows)
    $ok    = @($rows | Where-Object { $_.Status -eq 'OK' }).Count
    $bad   = @($rows | Where-Object { $_.Status -eq 'DIFFERENT' })
    $other = @($rows | Where-Object { $_.Status -notin 'OK', 'DIFFERENT', 'present' })
    $color = if ($bad.Count) { 'Yellow' } else { 'Green' }
    $extra = if ($other.Count) { ", $($other.Count) not checked (absent/skipped)" } else { '' }
    Write-Line ("  {0}: {1} of {2} on target{3}" -f $Title, $ok, ($ok + $bad.Count), $extra) $color
    foreach ($r in $bad) { Write-Line ("      DIFFERENT  {0}: now {1}, expected {2}" -f $r.Key, $r.Now, $r.Expected) 'Yellow' }
}

$tweak = Get-TweakState
$CheckState.Tweaks   = @(foreach ($x in $tweak.Rows) { $x })   # foreach form: @($genericList) can throw "Argument types do not match"
$CheckState.PowerNow = $tweak.PowerNow

Write-Section 'Tweak state (current value vs what the scripts set)'
foreach ($script in 'Services', 'Tasks', 'Policies', 'Power', 'Apps') {
    if (-not (Test-Path (Join-Path $PSScriptRoot "SurfacePro5-$script.ps1"))) { Write-Line "  ${script}: SurfacePro5-$script.ps1 not found next to this script" 'Yellow'; continue }
    if (-not $tweak.Applied[$script]) { Write-Line "  ${script}: not applied (no backup file)"; continue }
    # Optional items count only if the script actually applied them.
    $mine = @($tweak.Rows | Where-Object { $_.Script -eq $script -and (-not $_.Optional -or $_.Applied) })
    $pb = if ($script -eq 'Power') { Read-JsonFile 'power-backup.json' } else { $null }
    if ($pb -and $pb.Scheme -and $pb.Scheme -ne $scheme) {
        Write-Line "  Power: backup is for scheme $($pb.Scheme), but $scheme is active - values below are for the active one" 'Yellow'
    }
    if ($script -eq 'Power' -and @($mine | Where-Object { $_.Status -eq 'notarget' }).Count) {
        Write-Line '  Power: backup is from an older version without targets - run SurfacePro5-Power.ps1 once more.' 'Yellow'
    }
    Write-TweakResult $script $mine
    if ($script -eq 'Apps') {
        $kept = @($mine | Where-Object { $_.Status -eq 'present' } | ForEach-Object Key)
        if ($kept.Count) { Write-Line "      kept (never removed, e.g. -Exclude): $($kept -join ', ')" }
    }
}
Write-Line '  (HKCU values are checked for the account running this script.)'
Write-Line '  DIFFERENT after a Windows update: run that script again (the original values in the backups stay).'

# ---------------------------------------------------------------------------
# CPU
# ---------------------------------------------------------------------------
if ($StateJson) {
    New-Item -ItemType Directory -Path (Split-Path $StateJson -Parent) -Force -ErrorAction SilentlyContinue | Out-Null
    $CheckState | ConvertTo-Json -Depth 6 | Set-Content -Path $StateJson -Encoding UTF8
    return
}

if ($CpuSeconds -gt 0) {
    Write-Section "Top processes by CPU over $CpuSeconds s (% of all cores)"
    Write-Host '  sampling...' -ForegroundColor DarkGray
    $n = [Environment]::ProcessorCount; $acc = @{}; $k = [math]::Max(1, [int]($CpuSeconds / 2))
    for ($i = 0; $i -lt $k; $i++) {
        Get-CimInstance Win32_PerfFormattedData_PerfProc_Process -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -notin '_Total', 'Idle' } |
            ForEach-Object { $acc["$($_.Name) [$($_.IDProcess)]"] += $_.PercentProcessorTime }
        Start-Sleep -Seconds 2
    }
    $cpuRows = $acc.GetEnumerator() |
        ForEach-Object { [pscustomobject]@{ Process = $_.Key; AvgCPU = [math]::Round($_.Value / $k / $n, 2) } } |
        Sort-Object AvgCPU -Descending | Select-Object -First 15
    Write-Table $cpuRows
    Write-Line '  WmiPrvSE near the top is caused by this measurement itself.'
}

# ---------------------------------------------------------------------------
# Optional HTML reports
# ---------------------------------------------------------------------------
if ($Reports) {
    Write-Section 'HTML reports'
    $desk = [Environment]::GetFolderPath('Desktop')
    powercfg /batteryreport /output "$desk\battery.html" | Out-Null
    Write-Line "  $desk\battery.html"
    powercfg /sleepstudy /output "$desk\sleep.html" | Out-Null
    Write-Line "  $desk\sleep.html"
    Write-Host '  energy trace, 60 s - leave the tablet idle...' -ForegroundColor DarkGray
    powercfg /energy /duration 60 /output "$desk\energy.html" | Out-Null
    Write-Line "  $desk\energy.html"
}

# ---------------------------------------------------------------------------
New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
$file = Join-Path $OutDir ('check-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.txt')
$Report | Set-Content -Path $file -Encoding UTF8
Write-Host "`nReport saved: $file" -ForegroundColor Cyan
