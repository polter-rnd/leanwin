#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Snapshot / compare / restore system settings before and after tweaking (Surface Pro 5, Windows 11).

.DESCRIPTION
    Save     - saves the current state to %ProgramData%\SurfaceTweaks\Snapshots\<timestamp>[-label]:
               power scheme (.pow export + readable AC/DC table), service startup types,
               scheduled task states, installed/provisioned Appx packages, optional features,
               startup items, network adapter advanced settings, and registry keys that
               debloat tools usually touch (.reg exports). Also creates a restore point.
    Compare  - shows what changed between two snapshots (default: oldest snapshot vs now).
    Restore  - rolls back power scheme, service startup types, scheduled task states and
               registry keys to a snapshot. Removed apps and optional features are listed,
               not reinstalled. The current state is saved first, so a restore can be undone.
    List     - lists snapshots: date, label, Windows build, size, whether the restore point
               still exists, plus compare reports.
    Remove   - deletes a snapshot (or all with -All): its folder, its system restore point,
               and the inactive "Restored <snapshot>" power scheme created by Restore.
               -All also deletes compare reports. Asks for confirmation unless -Force.

.PARAMETER Label
    Save: optional label appended to the snapshot folder name (e.g. "before-debloat").

.PARAMETER Snapshot
    Restore / Remove: snapshot folder (full path or just the folder name).

.PARAMETER All
    Remove: delete every snapshot, its restore point and all compare reports.

.PARAMETER Force
    Remove: do not ask for confirmation.

.PARAMETER Before / After
    Compare: snapshot folders. Defaults: Before = oldest snapshot, After = a fresh snapshot of now.

.PARAMETER ExactRegistry
    Restore: for policy/autorun keys, delete the key before importing so values ADDED after
    the snapshot are removed too (and keys created after the snapshot are deleted).
    Without it, .reg files are merged: old values come back, new values stay.

.PARAMETER DryRun
    Restore / Remove: only show what would be changed.

.EXAMPLE
    .\SurfaceSnapshot.ps1 -Label before-tweaks
    .\SurfaceSnapshot.ps1 -Mode Compare
    .\SurfaceSnapshot.ps1 -Mode Compare -Before 20261125-1810-before-tweaks -After 20261126-0900-after-debloat
    .\SurfaceSnapshot.ps1 -Mode Restore
    .\SurfaceSnapshot.ps1 -Mode Restore -Snapshot 20261125-1810-before-tweaks -DryRun
    .\SurfaceSnapshot.ps1 -Mode Restore -Snapshot 20261125-1810-before-tweaks -ExactRegistry
    .\SurfaceSnapshot.ps1 -Mode List
    .\SurfaceSnapshot.ps1 -Mode Remove
    .\SurfaceSnapshot.ps1 -Mode Remove -Snapshot 20261125-1810-before-tweaks -DryRun
    .\SurfaceSnapshot.ps1 -Mode Remove -Snapshot 20261125-1810-before-tweaks
    .\SurfaceSnapshot.ps1 -Mode Remove -All -Force
#>
[CmdletBinding()]
param(
    [ValidateSet('Save', 'List', 'Compare', 'Restore', 'Remove')]
    [string]$Mode = 'Save',
    [string]$Label,
    [string]$Snapshot,
    [string]$Before,
    [string]$After,
    [switch]$ExactRegistry,
    [switch]$All,
    [switch]$Force,
    [switch]$DryRun
)

$ErrorActionPreference = 'Continue'
$Root = Join-Path $env:ProgramData 'SurfaceTweaks\Snapshots'

# Registry keys commonly changed by Win11Debloat / WinUtil / Sophia and by power tweaks.
$RegKeys = @(
    'HKCU\Software\Policies'
    'HKLM\SOFTWARE\Policies'
    'HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies'
    'HKCU\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager'
    'HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'
    'HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved'
    'HKCU\Software\Microsoft\Windows\CurrentVersion\Start'
    'HKCU\Software\Microsoft\Windows\CurrentVersion\Search'
    'HKCU\Software\Microsoft\Windows\CurrentVersion\SearchSettings'
    'HKCU\Software\Microsoft\Windows\CurrentVersion\Privacy'
    'HKCU\Software\Microsoft\Windows\CurrentVersion\AdvertisingInfo'
    'HKCU\Software\Microsoft\Windows\CurrentVersion\BackgroundAccessApplications'
    'HKCU\Software\Microsoft\Windows\CurrentVersion\UserProfileEngagement'
    'HKCU\Software\Microsoft\Windows\CurrentVersion\GameDVR'
    'HKCU\System\GameConfigStore'
    'HKCU\Software\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore'
    'HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore'
    'HKCU\Software\Microsoft\Windows\CurrentVersion\Run'
    'HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Run'
    'HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\DeliveryOptimization'
    'HKLM\SOFTWARE\Microsoft\WindowsUpdate\UX\Settings'
    'HKCU\Control Panel\Desktop'
    'HKCU\Control Panel\Mouse'
    'HKCU\Control Panel\Accessibility'
    'HKCU\Software\Microsoft\Input\TIPC'
    'HKCU\Software\Microsoft\GameBar'
    'HKLM\SYSTEM\CurrentControlSet\Control\Session Manager\Power'
    'HKLM\SYSTEM\CurrentControlSet\Control\Power'
)

# Only these keys may be deleted and re-imported with -ExactRegistry.
$ExactSafeKeys = @(
    'HKCU\Software\Policies'
    'HKLM\SOFTWARE\Policies'
    'HKCU\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager'
    'HKCU\Software\Microsoft\Windows\CurrentVersion\Run'
    'HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Run'
)

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------
function Get-SafeName([string]$Text) { $Text -replace '[\\/:*?"<>| ]', '_' }

function Test-PerUserService([string]$Name) { $Name -match '_[0-9a-f]{4,8}$' }

function Get-StartMode([string]$Name) {
    $p = Get-ItemProperty -Path "HKLM:\SYSTEM\CurrentControlSet\Services\$Name" -ErrorAction SilentlyContinue
    if (-not $p -or $null -eq $p.Start) { return 'Unknown' }
    switch ([int]$p.Start) {
        2       { if ($p.DelayedAutostart -eq 1) { 'AutomaticDelayed' } else { 'Automatic' } }
        3       { 'Manual' }
        4       { 'Disabled' }
        default { "Raw:$($p.Start)" }
    }
}

function Set-StartMode([string]$Name, [string]$ModeName) {
    $map = @{ Automatic = 'auto'; AutomaticDelayed = 'delayed-auto'; Manual = 'demand'; Disabled = 'disabled' }
    $arg = $map[$ModeName]
    if (-not $arg) { throw "Unknown start mode '$ModeName'" }
    $out = & sc.exe config $Name start= $arg 2>&1
    if ($LASTEXITCODE -ne 0) { throw "sc.exe: $out" }
}

# Task state ('Disabled', 'Ready', ...) or $null if the task does not exist. Uses the Task Scheduler
# COM API: Get-ScheduledTask costs about 1.5 s per call on a Surface Pro 5 (a restore checks hundreds).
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

function Invoke-Step([string]$StepText, [scriptblock]$StepAction) {
    if ($DryRun) { Write-Host "[DryRun] $StepText" -ForegroundColor Yellow; return }
    try {
        & $StepAction
        Write-Host $StepText -ForegroundColor Green
    } catch {
        Write-Warning "$StepText - FAILED: $($_.Exception.Message)"
    }
}

function Get-ActiveSchemeGuid {
    [regex]::Match((powercfg /getactivescheme | Out-String),
        '[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}').Value
}

# Readable "subgroup / setting : AC=.. DC=.." table from powercfg /qh (locale-independent).
function Get-PowerSettingsTable([string]$Guid) {
    $guidRx = '[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}'
    $rows = New-Object System.Collections.Generic.List[string]
    $hex  = New-Object System.Collections.Generic.List[string]
    $sub = ''; $set = ''
    foreach ($line in (@(powercfg /qh $Guid) + '##END##')) {
        $isEnd  = $line -eq '##END##'
        $isGuid = $line -match $guidRx
        $indent = $line.Length - $line.TrimStart().Length
        if ($isEnd -or ($isGuid -and $indent -le 4)) {
            if ($set -and $hex.Count -ge 2) {
                $rows.Add("$sub / $set : AC=$($hex[$hex.Count - 2]) DC=$($hex[$hex.Count - 1])")
            }
            $set = ''; $hex.Clear()
            if ($isGuid -and $indent -le 2) { $sub = $line.Trim() }
            elseif ($isGuid)                { $set = $line.Trim() }
            continue
        }
        if ($set -and $line -match '(0x[0-9a-fA-F]+)\s*$') { $hex.Add($Matches[1]) }
    }
    $rows
}

# Flattens a .reg export into "KEY :: value-line" strings for diffing.
function Read-RegFile([string]$File) {
    if (-not (Test-Path $File)) { return }
    $key = ''; $buf = ''
    foreach ($line in Get-Content -Path $File) {
        if ($buf) { $line = $buf + $line.Trim(); $buf = '' }
        if ($line.EndsWith('\')) { $buf = $line.TrimEnd('\'); continue }
        if ($line -match '^\[(.+)\]$') { $key = $Matches[1]; "$key :: (key)"; continue }
        if ($line -and $line -notlike 'Windows Registry Editor*') { "$key :: $line" }
    }
}

function Compare-Lines($A, $B) {
    $setA = New-Object 'System.Collections.Generic.HashSet[string]'
    $setB = New-Object 'System.Collections.Generic.HashSet[string]'
    foreach ($x in @($A)) { if ($null -ne $x) { [void]$setA.Add([string]$x) } }
    foreach ($x in @($B)) { if ($null -ne $x) { [void]$setB.Add([string]$x) } }
    foreach ($x in $setA) { if (-not $setB.Contains($x)) { "  - $x" } }
    foreach ($x in $setB) { if (-not $setA.Contains($x)) { "  + $x" } }
}

function Compare-Keyed([string]$A, [string]$B, [string]$File, [scriptblock]$KeyOf, [scriptblock]$ValueOf) {
    $ha = @{}; $hb = @{}
    if (Test-Path "$A\$File") { foreach ($r in Import-Csv "$A\$File") { $ha[[string](& $KeyOf $r)] = [string](& $ValueOf $r) } }
    if (Test-Path "$B\$File") { foreach ($r in Import-Csv "$B\$File") { $hb[[string](& $KeyOf $r)] = [string](& $ValueOf $r) } }
    foreach ($k in (@($ha.Keys) + @($hb.Keys) | Sort-Object -Unique)) {
        $va = if ($ha.ContainsKey($k)) { $ha[$k] } else { '(absent)' }
        $vb = if ($hb.ContainsKey($k)) { $hb[$k] } else { '(absent)' }
        if ($va -ne $vb) { '  {0}: {1} -> {2}' -f $k, $va, $vb }
    }
}

function Add-Section($Report, [string]$Title, $Lines) {
    $Report.Add("== $Title ==")
    $l = @($Lines | Where-Object { $_ })
    if ($l.Count) { foreach ($x in $l) { $Report.Add($x) } } else { $Report.Add('  (no changes)') }
    $Report.Add('')
}

function Resolve-SnapshotPath([string]$Path) {
    if (-not $Path) { return $null }
    if ([System.IO.Path]::IsPathRooted($Path)) { return $Path }
    Join-Path $Root $Path
}

# ---------------------------------------------------------------------------
# Save
# ---------------------------------------------------------------------------
function Save-Snapshot([string]$Name, [bool]$RestorePoint = $true) {
    $dir = Join-Path $Root $Name
    $regDir = Join-Path $dir 'registry'
    New-Item -ItemType Directory -Path $regDir -Force | Out-Null
    Write-Host "Saving snapshot: $dir" -ForegroundColor Cyan

    if ($RestorePoint) {
        # Windows allows one restore point per 24 h by default; lift that limit for this call only.
        $srKey = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\SystemRestore'
        $oldFreq = (Get-ItemProperty -Path $srKey -Name SystemRestorePointCreationFrequency -ErrorAction SilentlyContinue).SystemRestorePointCreationFrequency
        try {
            Set-ItemProperty -Path $srKey -Name SystemRestorePointCreationFrequency -Value 0 -Type DWord -ErrorAction Stop
            Checkpoint-Computer -Description "SurfaceSnapshot $Name" -RestorePointType MODIFY_SETTINGS -ErrorAction Stop
            Write-Host '  restore point created' -ForegroundColor Green
        } catch {
            Write-Warning "  restore point not created (is System Restore on for C:?): $($_.Exception.Message)"
        } finally {
            if ($null -eq $oldFreq) { Remove-ItemProperty -Path $srKey -Name SystemRestorePointCreationFrequency -ErrorAction SilentlyContinue }
            else { Set-ItemProperty -Path $srKey -Name SystemRestorePointCreationFrequency -Value $oldFreq -Type DWord -ErrorAction SilentlyContinue }
        }
    }

    $nt = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
    [pscustomobject]@{
        Computer = $env:COMPUTERNAME
        Date     = (Get-Date).ToString('s')
        Build    = "$($nt.CurrentBuild).$($nt.UBR)"
        Label    = $Label
    } | ConvertTo-Json | Set-Content -Path "$dir\info.json" -Encoding UTF8

    # Power
    $guid = Get-ActiveSchemeGuid
    Set-Content -Path "$dir\power-active-guid.txt" -Value $guid -Encoding UTF8
    powercfg /export "$dir\power-scheme.pow" $guid | Out-Null
    powercfg /qh $guid | Set-Content -Path "$dir\power-settings-raw.txt" -Encoding UTF8
    Get-PowerSettingsTable $guid | Set-Content -Path "$dir\power-settings-table.txt" -Encoding UTF8
    powercfg /a | Set-Content -Path "$dir\power-sleepstates.txt" -Encoding UTF8
    powercfg /devicequery wake_armed | Set-Content -Path "$dir\power-wake-armed.txt" -Encoding UTF8
    Write-Host '  power scheme' -ForegroundColor Gray

    # Services
    Get-Service -ErrorAction SilentlyContinue |
        Where-Object { -not (Test-PerUserService $_.Name) } |
        ForEach-Object {
            [pscustomobject]@{
                Name = $_.Name; DisplayName = $_.DisplayName
                StartMode = (Get-StartMode $_.Name); Status = "$($_.Status)"
            }
        } | Sort-Object Name | Export-Csv -Path "$dir\services.csv" -NoTypeInformation -Encoding UTF8
    Write-Host '  services' -ForegroundColor Gray

    # Scheduled tasks
    Get-ScheduledTask -ErrorAction SilentlyContinue |
        Select-Object TaskPath, TaskName, @{ n = 'Enabled'; e = { $_.State -ne 'Disabled' } } |
        Sort-Object TaskPath, TaskName |
        Export-Csv -Path "$dir\tasks.csv" -NoTypeInformation -Encoding UTF8
    Write-Host '  scheduled tasks' -ForegroundColor Gray

    # Apps
    Get-AppxPackage -AllUsers -ErrorAction SilentlyContinue |
        Select-Object Name, PackageFamilyName, Version | Sort-Object Name -Unique |
        Export-Csv -Path "$dir\appx-installed.csv" -NoTypeInformation -Encoding UTF8
    Get-AppxProvisionedPackage -Online -ErrorAction SilentlyContinue |
        Select-Object DisplayName, PackageName, Version | Sort-Object DisplayName |
        Export-Csv -Path "$dir\appx-provisioned.csv" -NoTypeInformation -Encoding UTF8
    Write-Host '  apps' -ForegroundColor Gray

    # Optional features, startup items, network adapters
    Get-WindowsOptionalFeature -Online -ErrorAction SilentlyContinue |
        Select-Object FeatureName, @{ n = 'State'; e = { "$($_.State)" } } | Sort-Object FeatureName |
        Export-Csv -Path "$dir\features.csv" -NoTypeInformation -Encoding UTF8
    Get-CimInstance Win32_StartupCommand -ErrorAction SilentlyContinue |
        Select-Object Name, Command, Location, User | Sort-Object Location, Name |
        Export-Csv -Path "$dir\startup.csv" -NoTypeInformation -Encoding UTF8
    Get-NetAdapterAdvancedProperty -ErrorAction SilentlyContinue |
        Select-Object @{ n = 'Adapter'; e = { $_.Name } }, DisplayName, DisplayValue, RegistryKeyword,
                      @{ n = 'RegistryValue'; e = { $_.RegistryValue -join ',' } } |
        Export-Csv -Path "$dir\netadapter-advanced.csv" -NoTypeInformation -Encoding UTF8
    Write-Host '  features, startup, network adapters' -ForegroundColor Gray

    # Registry
    $keyRows = foreach ($k in $RegKeys) {
        $file = Join-Path $regDir ((Get-SafeName $k) + '.reg')
        $null = & reg.exe export $k $file /y 2>&1
        [pscustomobject]@{ Key = $k; Existed = ($LASTEXITCODE -eq 0); File = (Split-Path $file -Leaf) }
    }
    $keyRows | Export-Csv -Path "$dir\registry-keys.csv" -NoTypeInformation -Encoding UTF8
    Write-Host '  registry' -ForegroundColor Gray

    return $dir
}

# ---------------------------------------------------------------------------
# Compare
# ---------------------------------------------------------------------------
function Compare-Snapshots([string]$A, [string]$B) {
    $report = New-Object System.Collections.Generic.List[string]
    $report.Add("Before: $A")
    $report.Add("After:  $B")
    $report.Add('Legend: "-" only before, "+" only after, "x: old -> new" changed')
    $report.Add('')

    Add-Section $report 'Power: active scheme' (Compare-Lines (Get-Content "$A\power-active-guid.txt" -ErrorAction SilentlyContinue) (Get-Content "$B\power-active-guid.txt" -ErrorAction SilentlyContinue))
    Add-Section $report 'Power: settings (AC/DC)' (Compare-Lines (Get-Content "$A\power-settings-table.txt" -ErrorAction SilentlyContinue) (Get-Content "$B\power-settings-table.txt" -ErrorAction SilentlyContinue))
    Add-Section $report 'Power: sleep states' (Compare-Lines (Get-Content "$A\power-sleepstates.txt" -ErrorAction SilentlyContinue) (Get-Content "$B\power-sleepstates.txt" -ErrorAction SilentlyContinue))
    Add-Section $report 'Services (startup type)' (Compare-Keyed $A $B 'services.csv' { param($r) $r.Name } { param($r) $r.StartMode })
    Add-Section $report 'Scheduled tasks (enabled)' (Compare-Keyed $A $B 'tasks.csv' { param($r) $r.TaskPath + $r.TaskName } { param($r) $r.Enabled })
    Add-Section $report 'Installed apps' (Compare-Lines (Import-Csv "$A\appx-installed.csv" | ForEach-Object Name) (Import-Csv "$B\appx-installed.csv" | ForEach-Object Name))
    Add-Section $report 'Provisioned apps (for new users)' (Compare-Lines (Import-Csv "$A\appx-provisioned.csv" | ForEach-Object DisplayName) (Import-Csv "$B\appx-provisioned.csv" | ForEach-Object DisplayName))
    Add-Section $report 'Optional features' (Compare-Keyed $A $B 'features.csv' { param($r) $r.FeatureName } { param($r) $r.State })
    Add-Section $report 'Startup items' (Compare-Lines (Import-Csv "$A\startup.csv" | ForEach-Object { "$($_.Location) | $($_.Name) | $($_.Command)" }) (Import-Csv "$B\startup.csv" | ForEach-Object { "$($_.Location) | $($_.Name) | $($_.Command)" }))
    Add-Section $report 'Network adapter settings' (Compare-Keyed $A $B 'netadapter-advanced.csv' { param($r) "$($r.Adapter) | $($r.DisplayName)" } { param($r) $r.DisplayValue })

    $files = @(Get-ChildItem "$A\registry\*.reg" -ErrorAction SilentlyContinue) +
             @(Get-ChildItem "$B\registry\*.reg" -ErrorAction SilentlyContinue) |
             ForEach-Object Name | Sort-Object -Unique
    $regLines = foreach ($f in $files) { Compare-Lines (Read-RegFile "$A\registry\$f") (Read-RegFile "$B\registry\$f") }
    Add-Section $report 'Registry' $regLines

    $out = Join-Path $Root ('compare-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.txt')
    $report | Set-Content -Path $out -Encoding UTF8
    $report
    Write-Host "Report saved: $out" -ForegroundColor Cyan
}

# ---------------------------------------------------------------------------
# Restore
# ---------------------------------------------------------------------------
function Restore-Snapshot([string]$Dir) {
    if (-not (Test-Path "$Dir\services.csv")) { throw "Not a snapshot folder: $Dir" }

    if (-not $DryRun) {
        $pre = Save-Snapshot ('pre-restore-' + (Get-Date -Format 'yyyyMMdd-HHmmss')) $false
        Write-Host "Current state saved to $pre (restore from it to undo this restore)." -ForegroundColor Cyan
    }

    # Power scheme: imported as a new scheme and activated
    $pow = "$Dir\power-scheme.pow"
    if (Test-Path $pow) {
        $newGuid = [guid]::NewGuid().Guid
        $schemeName = 'Restored ' + (Split-Path $Dir -Leaf)
        Invoke-Step "Power scheme '$schemeName' imported and activated" {
            powercfg /import $pow $newGuid | Out-Null
            if ($LASTEXITCODE -ne 0) { throw 'powercfg /import failed' }
            powercfg /changename $newGuid $schemeName | Out-Null
            powercfg /setactive $newGuid
        }
    }

    # Services
    foreach ($row in Import-Csv "$Dir\services.csv") {
        if ($row.StartMode -notin 'Automatic', 'AutomaticDelayed', 'Manual', 'Disabled') { continue }
        $cur = Get-StartMode $row.Name
        if ($cur -eq 'Unknown' -or $cur -eq $row.StartMode) { continue }
        $svcName = $row.Name; $svcTarget = $row.StartMode
        Invoke-Step "Service ${svcName}: $cur -> $svcTarget" { Set-StartMode $svcName $svcTarget }
    }

    # Scheduled tasks
    foreach ($row in Import-Csv "$Dir\tasks.csv") {
        $state = Get-TaskState $row.TaskPath $row.TaskName
        if (-not $state) { continue }
        $wasEnabled = $row.Enabled -eq 'True'
        $isEnabled = $state -ne 'Disabled'
        if ($wasEnabled -eq $isEnabled) { continue }
        $tp = $row.TaskPath; $tn = $row.TaskName
        if ($wasEnabled) {
            Invoke-Step "Task enabled: $tp$tn" { Enable-ScheduledTask -TaskPath $tp -TaskName $tn -ErrorAction Stop | Out-Null }
        } else {
            Invoke-Step "Task disabled: $tp$tn" { Disable-ScheduledTask -TaskPath $tp -TaskName $tn -ErrorAction Stop | Out-Null }
        }
    }

    # Registry
    foreach ($row in Import-Csv "$Dir\registry-keys.csv") {
        $regKey = $row.Key
        $regFile = Join-Path "$Dir\registry" $row.File
        $exact = $ExactRegistry -and ($ExactSafeKeys -contains $regKey)
        if ($row.Existed -eq 'True') {
            if ($exact) {
                Invoke-Step "Registry (exact): $regKey" {
                    & reg.exe delete $regKey /f 2>&1 | Out-Null
                    & reg.exe import $regFile 2>&1 | Out-Null
                    if ($LASTEXITCODE -ne 0) { throw 'reg import failed' }
                }
            } else {
                Invoke-Step "Registry (merge): $regKey" {
                    & reg.exe import $regFile 2>&1 | Out-Null
                    if ($LASTEXITCODE -ne 0) { throw 'reg import failed' }
                }
            }
        } else {
            $psPath = 'Registry::' + ($regKey -replace '^HKCU', 'HKEY_CURRENT_USER' -replace '^HKLM', 'HKEY_LOCAL_MACHINE')
            if (Test-Path $psPath) {
                if ($exact) {
                    Invoke-Step "Registry: deleted key created after snapshot: $regKey" { & reg.exe delete $regKey /f 2>&1 | Out-Null }
                } else {
                    Write-Warning "Key $regKey did not exist in the snapshot but exists now. Use -ExactRegistry to remove it."
                }
            }
        }
    }

    # Apps and features: report only
    $wasApps = @(Import-Csv "$Dir\appx-installed.csv" | ForEach-Object Name)
    $nowApps = @(Get-AppxPackage -AllUsers -ErrorAction SilentlyContinue | ForEach-Object Name)
    $missing = @($wasApps | Where-Object { $nowApps -notcontains $_ } | Sort-Object -Unique)
    if ($missing.Count) {
        Write-Host "`nApps removed since the snapshot (reinstall from Microsoft Store / winget if needed):" -ForegroundColor Yellow
        $missing | ForEach-Object { "  $_" }
    }

    $featDiff = @(Compare-Keyed $Dir (Save-FeatureTemp) 'features.csv' { param($r) $r.FeatureName } { param($r) $r.State })
    if ($featDiff.Count) {
        Write-Host "`nOptional features changed since the snapshot (snapshot -> now), fix with Enable/Disable-WindowsOptionalFeature:" -ForegroundColor Yellow
        $featDiff
    }

    Write-Host "`nDone. Reboot to apply everything." -ForegroundColor Cyan
}

function Save-FeatureTemp {
    $tmp = Join-Path $env:TEMP ('surface-feat-' + [guid]::NewGuid().Guid)
    New-Item -ItemType Directory -Path $tmp -Force | Out-Null
    Get-WindowsOptionalFeature -Online -ErrorAction SilentlyContinue |
        Select-Object FeatureName, @{ n = 'State'; e = { "$($_.State)" } } |
        Export-Csv -Path "$tmp\features.csv" -NoTypeInformation -Encoding UTF8
    return $tmp
}

# ---------------------------------------------------------------------------
# Remove
# ---------------------------------------------------------------------------
function Remove-RestorePointByDescription([string]$Description) {
    $points = @(Get-ComputerRestorePoint -ErrorAction SilentlyContinue |
        Where-Object { $_.Description -eq $Description })
    if (-not $points.Count) {
        Write-Host "  no restore point '$Description' (never created or already removed)" -ForegroundColor Gray
        return
    }
    if (-not ('SurfaceTweaks.SrClient' -as [type])) {
        Add-Type -Namespace SurfaceTweaks -Name SrClient -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("srclient.dll")]
public static extern int SRRemoveRestorePoint(int index);
'@
    }
    foreach ($p in $points) {
        $seq = [int]$p.SequenceNumber
        Invoke-Step "  restore point #${seq} '$Description' deleted" {
            $rc = [SurfaceTweaks.SrClient]::SRRemoveRestorePoint($seq)
            if ($rc -ne 0) { throw "SRRemoveRestorePoint returned $rc" }
        }
    }
}

function Remove-RestoredPowerScheme([string]$SnapshotName) {
    $schemeName = "Restored $SnapshotName"
    $active = Get-ActiveSchemeGuid
    foreach ($line in @(powercfg /list)) {
        $m = [regex]::Match($line, '([0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12})\s+\((.+)\)')
        if (-not $m.Success -or $m.Groups[3].Value -ne $schemeName) { continue }
        $g = $m.Groups[1].Value
        if ($g -eq $active) {
            Write-Warning "  power scheme '$schemeName' is active - not deleted (switch to another scheme first)"
            continue
        }
        Invoke-Step "  power scheme '$schemeName' deleted" {
            powercfg /delete $g | Out-Null
            if ($LASTEXITCODE -ne 0) { throw 'powercfg /delete failed' }
        }
    }
}

function Remove-Snapshot([string]$Dir) {
    if (-not (Test-Path "$Dir\services.csv")) { Write-Warning "Not a snapshot folder: $Dir"; return }
    $name = Split-Path $Dir -Leaf
    Write-Host "Removing snapshot: $name" -ForegroundColor Cyan
    Remove-RestorePointByDescription "SurfaceSnapshot $name"
    Remove-RestoredPowerScheme $name
    Invoke-Step "  folder $Dir deleted" { Remove-Item -LiteralPath $Dir -Recurse -Force -ErrorAction Stop }
}

function Show-Snapshots {
    $dirs = @(Get-ChildItem $Root -Directory -ErrorAction SilentlyContinue |
        Where-Object { Test-Path "$($_.FullName)\services.csv" } | Sort-Object Name)
    if (-not $dirs.Count) { Write-Host "No snapshots in $Root" -ForegroundColor Yellow; return }
    $rpDescs = @(Get-ComputerRestorePoint -ErrorAction SilentlyContinue | ForEach-Object Description)
    $dirs | ForEach-Object {
        $info = $null
        try { $info = Get-Content "$($_.FullName)\info.json" -Raw | ConvertFrom-Json } catch { }
        $sizeKb = [math]::Round(((Get-ChildItem $_.FullName -Recurse -File | Measure-Object Length -Sum).Sum) / 1KB)
        $kind = if ($_.Name -like 'pre-restore-*') { 'auto (before restore)' }
                elseif ($_.Name -like 'now-*') { 'auto (compare)' }
                else { 'manual' }
        [pscustomobject]@{
            Name         = $_.Name
            Date         = if ($info) { $info.Date } else { '' }
            Label        = if ($info) { $info.Label } else { '' }
            Build        = if ($info) { $info.Build } else { '' }
            Type         = $kind
            RestorePoint = if ($rpDescs -contains "SurfaceSnapshot $($_.Name)") { 'yes' } else { '-' }
            SizeKB       = $sizeKb
        }
    } | Format-Table -AutoSize | Out-String -Width 200 | Write-Host

    $reports = @(Get-ChildItem $Root -Filter 'compare-*.txt' -File -ErrorAction SilentlyContinue | Sort-Object Name)
    if ($reports.Count) {
        Write-Host 'Compare reports:' -ForegroundColor Cyan
        $reports | ForEach-Object { "  $($_.Name)" }
    }
    Write-Host "Folder: $Root" -ForegroundColor Gray
}

function Confirm-Removal([string[]]$Names) {
    if ($Force -or $DryRun) { return $true }
    Write-Host 'Will be deleted (folder + restore point + restored power scheme):' -ForegroundColor Yellow
    $Names | ForEach-Object { "  $_" }
    (Read-Host 'Type YES to continue') -ceq 'YES'
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------
New-Item -ItemType Directory -Path $Root -Force | Out-Null

switch ($Mode) {
    'Save' {
        $name = Get-Date -Format 'yyyyMMdd-HHmmss'
        if ($Label) { $name += '-' + (Get-SafeName $Label) }
        $d = Save-Snapshot $name
        Write-Host "Done: $d" -ForegroundColor Cyan
    }
    'Compare' {
        $Before = Resolve-SnapshotPath $Before
        $After = Resolve-SnapshotPath $After
        if (-not $Before) {
            $Before = Get-ChildItem $Root -Directory |
                Where-Object { $_.Name -notlike 'pre-restore-*' -and $_.Name -notlike 'now-*' } |
                Sort-Object Name | Select-Object -First 1 -ExpandProperty FullName
        }
        if (-not $Before) { throw 'No snapshots found. Run with -Mode Save first.' }
        if (-not $After) { $After = Save-Snapshot ('now-' + (Get-Date -Format 'yyyyMMdd-HHmmss')) $false }
        Compare-Snapshots $Before $After
    }
    'Restore' {
        if (-not $Snapshot) {
            Show-Snapshots
            Write-Host 'Run again with -Snapshot <name>.'
            return
        }
        Restore-Snapshot (Resolve-SnapshotPath $Snapshot)
    }
    'List' {
        Show-Snapshots
    }
    'Remove' {
        if ($All) {
            $dirs = @(Get-ChildItem $Root -Directory | Where-Object { Test-Path "$($_.FullName)\services.csv" } | Sort-Object Name)
            if (-not $dirs.Count) { Write-Host 'No snapshots to remove.'; return }
            if (-not (Confirm-Removal ($dirs | ForEach-Object Name))) { Write-Host 'Cancelled.'; return }
            foreach ($d in $dirs) { Remove-Snapshot $d.FullName }
            foreach ($r in @(Get-ChildItem $Root -Filter 'compare-*.txt' -File -ErrorAction SilentlyContinue)) {
                $rp = $r.FullName
                Invoke-Step "  report $($r.Name) deleted" { Remove-Item -LiteralPath $rp -Force -ErrorAction Stop }
            }
        } elseif ($Snapshot) {
            $dir = Resolve-SnapshotPath $Snapshot
            if (-not (Test-Path $dir)) { throw "Snapshot not found: $dir" }
            if (-not (Confirm-Removal @(Split-Path $dir -Leaf))) { Write-Host 'Cancelled.'; return }
            Remove-Snapshot $dir
        } else {
            Show-Snapshots
            Write-Host 'Run again with -Snapshot <name> or -All.'
        }
    }
}
