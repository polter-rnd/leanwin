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
      - top processes by CPU over -CpuSeconds (screen on, apps closed gives the best picture)

.PARAMETER CpuSeconds
    How long to sample CPU usage per process (default 30, 0 to skip).

.PARAMETER Reports
    Also create battery, sleep study and energy (60 s) HTML reports on the Desktop.

.EXAMPLE
    .\SurfaceCheck.ps1
    .\SurfaceCheck.ps1 -CpuSeconds 60
    .\SurfaceCheck.ps1 -Reports
#>
[CmdletBinding()]
param(
    [ValidateRange(0, 600)]
    [int]$CpuSeconds = 30,
    [switch]$Reports
)

$ErrorActionPreference = 'Continue'
$OutDir = Join-Path $env:ProgramData 'SurfaceTweaks'
$Report = New-Object System.Collections.Generic.List[string]

# ---------------------------------------------------------------------------
function Write-Section([string]$Title) {
    $Report.Add(''); $Report.Add("== $Title ==")
    Write-Host "`n== $Title ==" -ForegroundColor Cyan
}

function Write-Line([string]$Text, [string]$Color = 'Gray') {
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
foreach ($side in 'Dc', 'Ac') {
    $g = [string]$ps."ActiveOverlay${side}PowerScheme"
    if (-not $g) { $g = '00000000-0000-0000-0000-000000000000' }
    $name = if ($overlays.ContainsKey($g)) { $overlays[$g] } else { $g }
    $label = if ($side -eq 'Dc') { 'on battery' } else { 'plugged in' }
    $color = if ($side -eq 'Dc' -and $name -ne 'Best power efficiency') { 'Yellow' } else { 'Gray' }
    Write-Line "  Power mode ${label}: $name" $color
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

# ---------------------------------------------------------------------------
# Sleep
# ---------------------------------------------------------------------------
Write-Section 'Sleep'
$hib = Get-HibernateState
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
if ($ap -and $ap.LetAppsRunInBackground_ForceAllowTheseApps) {
    Write-Line "  Background allowed for: $(@($ap.LetAppsRunInBackground_ForceAllowTheseApps) -join ', ')"
}

# ---------------------------------------------------------------------------
# CPU
# ---------------------------------------------------------------------------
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
