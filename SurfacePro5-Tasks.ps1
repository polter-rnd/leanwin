#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Disables telemetry/data-collection scheduled tasks on Surface Pro 5 (Windows 11), with rollback.

.DESCRIPTION
    Disables tasks that collect compatibility, CEIP, device census, disk and feedback data,
    the maps/error-reporting/media-sharing/parental-control/Xbox tasks whose features are
    already off, and the Microsoft Store automatic update scan.
    Pen/touch/input, Windows Update, Defender, defrag (SSD TRIM) and licensing tasks are not touched. Tasks that do not exist
    on this build are skipped. Only tasks that were enabled and got disabled by this
    script are recorded in %ProgramData%\SurfaceTweaks\tasks-backup.json, and -Undo
    re-enables exactly those.

    Note: Microsoft Compatibility Appraiser also checks whether the PC can get the next
    Windows version. With it off, a feature-update offer may come later or not at all;
    re-enable it (-Undo) before you want to upgrade.

.PARAMETER DryRun
    Show what would change without changing anything.

.PARAMETER Undo
    Re-enable the tasks this script disabled.

.EXAMPLE
    .\SurfacePro5-Tasks.ps1 -DryRun
    .\SurfacePro5-Tasks.ps1
    .\SurfacePro5-Tasks.ps1 -Undo
#>
[CmdletBinding()]
param(
    [switch]$Undo,
    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
$BackupDir  = Join-Path $env:ProgramData 'SurfaceTweaks'
$BackupFile = Join-Path $BackupDir 'tasks-backup.json'

$Tasks = @(
    @{ Path = '\Microsoft\Windows\Application Experience\'; Name = 'Microsoft Compatibility Appraiser';     Note = 'compatibility telemetry (CompatTelRunner)' }
    @{ Path = '\Microsoft\Windows\Application Experience\'; Name = 'Microsoft Compatibility Appraiser Exp'; Note = 'compatibility telemetry (newer builds)' }
    @{ Path = '\Microsoft\Windows\Application Experience\'; Name = 'ProgramDataUpdater';                    Note = 'program telemetry' }
    @{ Path = '\Microsoft\Windows\Application Experience\'; Name = 'MareBackup';                            Note = 'backup of appraiser data' }
    @{ Path = '\Microsoft\Windows\Autochk\';                Name = 'Proxy';                                 Note = 'sends autochk data to CEIP' }
    @{ Path = '\Microsoft\Windows\Customer Experience Improvement Program\'; Name = 'Consolidator';        Note = 'CEIP' }
    @{ Path = '\Microsoft\Windows\Customer Experience Improvement Program\'; Name = 'UsbCeip';             Note = 'CEIP USB data' }
    @{ Path = '\Microsoft\Windows\DiskDiagnostic\';         Name = 'Microsoft-Windows-DiskDiagnosticDataCollector'; Note = 'disk diagnostic data upload' }
    @{ Path = '\Microsoft\Windows\Feedback\Siuf\';          Name = 'DmClient';                              Note = 'feedback data' }
    @{ Path = '\Microsoft\Windows\Feedback\Siuf\';          Name = 'DmClientOnScenarioDownload';            Note = 'feedback data' }
    @{ Path = '\Microsoft\Windows\Maps\';                   Name = 'MapsUpdateTask';                        Note = 'offline maps update (MapsBroker already off)' }
    @{ Path = '\Microsoft\Windows\Maps\';                   Name = 'MapsToastTask';                         Note = 'maps notifications' }
    @{ Path = '\Microsoft\Windows\Windows Error Reporting\'; Name = 'QueueReporting';                       Note = 'error report upload (WER off by policy)' }
    @{ Path = '\Microsoft\Windows\Device Information\';   Name = 'Device';                                Note = 'device census telemetry' }
    @{ Path = '\Microsoft\Windows\Device Information\';   Name = 'Device User';                           Note = 'device census telemetry (user)' }
    @{ Path = '\Microsoft\Windows\DiskFootprint\';        Name = 'Diagnostics';                           Note = 'disk footprint telemetry' }
    @{ Path = '\Microsoft\Windows\NetTrace\';             Name = 'GatherNetworkInfo';                     Note = 'network info for CEIP' }
    @{ Path = '\Microsoft\Windows\PI\';                   Name = 'Sqm-Tasks';                             Note = 'SQM telemetry' }
    @{ Path = '\Microsoft\Windows\Power Efficiency Diagnostics\'; Name = 'AnalyzeSystem';                 Note = 'automatic energy analysis (powercfg /energy still works manually)' }
    @{ Path = '\Microsoft\Windows\Maintenance\';          Name = 'WinSAT';                                Note = 'system performance assessment' }
    @{ Path = '\Microsoft\Windows\Windows Media Sharing\'; Name = 'UpdateLibrary';                        Note = 'media sharing library (WMPNetworkSvc off)' }
    @{ Path = '\Microsoft\Windows\RetailDemo\';           Name = 'CleanupOfflineContent';                 Note = 'store demo mode' }
    @{ Path = '\Microsoft\Windows\Shell\';                Name = 'FamilySafetyMonitor';                   Note = 'parental controls (WpcMonSvc off)' }
    @{ Path = '\Microsoft\Windows\Shell\';                Name = 'FamilySafetyRefreshTask';               Note = 'parental controls' }
    @{ Path = '\Microsoft\Windows\PushToInstall\';        Name = 'LoginCheck';                            Note = 'remote app install from the web Store' }
    @{ Path = '\Microsoft\Windows\PushToInstall\';        Name = 'Registration';                          Note = 'remote app install from the web Store' }
    @{ Path = '\Microsoft\Windows\InstallService\';       Name = 'ScanForUpdates';                        Note = 'Store automatic update scan (manual "Get updates" still works)' }
    @{ Path = '\Microsoft\Windows\InstallService\';       Name = 'ScanForUpdatesAsUser';                  Note = 'Store automatic update scan (user)' }
    @{ Path = '\Microsoft\XblGameSave\';                   Name = 'XblGameSaveTask';                       Note = 'Xbox cloud saves' }
    @{ Path = '\Microsoft\Office\';                        Name = 'OfficeTelemetryAgentLogOn2016';         Note = 'Office telemetry (if Office is installed)' }
    @{ Path = '\Microsoft\Office\';                        Name = 'OfficeTelemetryAgentFallBack2016';      Note = 'Office telemetry (if Office is installed)' }
)

# ---------------------------------------------------------------------------
# Undo
# ---------------------------------------------------------------------------
if ($Undo) {
    if (-not (Test-Path $BackupFile)) {
        Write-Warning "No backup found at $BackupFile - nothing to restore."
        return
    }
    $saved = Get-Content $BackupFile -Raw | ConvertFrom-Json   # assign first: PS 5.1 emits JSON arrays as one object
    foreach ($t in $saved) {
        if ($DryRun) { Write-Host "[DryRun] enable $($t.Path)$($t.Name)" -ForegroundColor Yellow; continue }
        try {
            Enable-ScheduledTask -TaskPath $t.Path -TaskName $t.Name -ErrorAction Stop | Out-Null
            Write-Host "Enabled $($t.Path)$($t.Name)" -ForegroundColor Green
        } catch { Write-Warning "$($t.Path)$($t.Name): $($_.Exception.Message)" }
    }
    if (-not $DryRun) {
        Remove-Item $BackupFile -ErrorAction SilentlyContinue
        Write-Host "`nDone." -ForegroundColor Cyan
    }
    return
}

# ---------------------------------------------------------------------------
# Apply
# ---------------------------------------------------------------------------
$backup = [ordered]@{}
if (Test-Path $BackupFile) {
    $saved = Get-Content $BackupFile -Raw | ConvertFrom-Json
    foreach ($t in $saved) { if ($t) { $backup["$($t.Path)$($t.Name)"] = $t } }
}

foreach ($t in $Tasks) {
    $full = "$($t.Path)$($t.Name)"
    $task = Get-ScheduledTask -TaskPath $t.Path -TaskName $t.Name -ErrorAction SilentlyContinue
    if (-not $task)                  { Write-Host "$full not present - skipped." -ForegroundColor DarkGray; continue }
    if ($task.State -eq 'Disabled')  { Write-Host "$full already disabled."; continue }
    if ($DryRun)                     { Write-Host "[DryRun] disable $full  ($($t.Note))" -ForegroundColor Yellow; continue }

    try {
        Disable-ScheduledTask -TaskPath $t.Path -TaskName $t.Name -ErrorAction Stop | Out-Null
        if (-not $backup.Contains($full)) { $backup[$full] = [pscustomobject]@{ Path = $t.Path; Name = $t.Name } }
        Write-Host "Disabled $full  ($($t.Note))" -ForegroundColor Green
    } catch {
        Write-Warning "${full}: $($_.Exception.Message)"
    }
}

if (-not $DryRun -and $backup.Count) {
    New-Item -ItemType Directory -Path $BackupDir -Force | Out-Null
    ConvertTo-Json -InputObject @($backup.Values) | Set-Content -Path $BackupFile -Encoding UTF8
    Write-Host "`nBackup: $BackupFile" -ForegroundColor Cyan
    Write-Host 'Roll back with: .\SurfacePro5-Tasks.ps1 -Undo' -ForegroundColor Cyan
}
