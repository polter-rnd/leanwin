#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Service tuning for Surface Pro 5 (Windows 11) with backup and rollback.

.DESCRIPTION
    Changes the startup type of services that are not needed on a Surface Pro 5
    used with Type Cover, mouse and pen. Pen, touch, sensors, Bluetooth,
    Windows Hello, camera, Wi-Fi, power, Defender and Windows Update are never touched.
    The original startup types are saved to %ProgramData%\SurfaceTweaks\services-backup.json
    before each change (the first value seen is kept) and can be restored with -Undo.
    No restore point is created here: take one with SurfaceSnapshot.ps1 first.

.PARAMETER DryRun
    Show what would change without changing anything.

.PARAMETER IncludeOptional
    Also apply the optional list (SysMain, print spooler, location).
    Read the comments in $Optional first.

.PARAMETER Undo
    Restore the startup types saved in the backup file.

.EXAMPLE
    .\SurfacePro5-Services.ps1 -DryRun
    .\SurfacePro5-Services.ps1
    .\SurfacePro5-Services.ps1 -IncludeOptional
    .\SurfacePro5-Services.ps1 -Undo
#>
[CmdletBinding()]
param(
    [switch]$Undo,
    [switch]$IncludeOptional,
    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
$BackupDir  = Join-Path $env:ProgramData 'SurfaceTweaks'
$BackupFile = Join-Path $BackupDir 'services-backup.json'

# ---------------------------------------------------------------------------
# Never touched, even if added to the lists below by mistake.
# ---------------------------------------------------------------------------
$Protected = @(
    'TabletInputService',                         # touch keyboard, handwriting, pen input
    'SensorService', 'SensrSvc', 'SensorDataService', # auto-rotation, ambient light sensor
    'bthserv', 'BTAGService', 'BthAvctpSvc',      # Bluetooth (mouse, pen button)
    'DeviceAssociationService',                   # pairing of Bluetooth devices
    'WbioSrvc',                                   # Windows Hello (face camera)
    'FrameServer',                                # camera
    'hidserv',                                    # HID buttons
    'WlanSvc', 'Wcmsvc', 'NlaSvc',                # Wi-Fi and network
    'Power', 'ShellHWDetection',
    'Audiosrv', 'AudioEndpointBuilder',
    'WinDefend', 'mpssvc', 'SecurityHealthService',
    'wuauserv', 'UsoSvc', 'BITS', 'TrustedInstaller',
    'StateRepository', 'TimeBrokerSvc', 'WSearch',
    'DPS', 'WdiServiceHost', 'WdiSystemHost',     # diagnostics + SRUM (battery report / sleep study data)
    'DusmSvc',                                    # data usage (needed for metered connections)
    'DoSvc', 'WpnService', 'InstallService',      # update download, notifications, Store installs
    'DmEnrollmentSvc', 'CDPSvc'
)

# ---------------------------------------------------------------------------
# Core list: safe for this device.
# ---------------------------------------------------------------------------
$Core = [ordered]@{
    'DiagTrack'        = 'Disabled'  # Connected User Experiences and Telemetry
    'dmwappushservice' = 'Disabled'  # WAP push routing (used by telemetry)
    'MapsBroker'       = 'Disabled'  # Downloaded Maps Manager
    'RetailDemo'       = 'Disabled'  # store demo mode
    'Fax'              = 'Disabled'
    'RemoteRegistry'   = 'Disabled'
    'SEMgrSvc'         = 'Disabled'  # Payments and NFC (Surface Pro 5 has no NFC)
    'wisvc'            = 'Disabled'  # Windows Insider service (keep if you are an Insider)
    'WMPNetworkSvc'    = 'Disabled'  # Windows Media Player network sharing
    'WpcMonSvc'        = 'Disabled'  # Parental controls (keep if you use Family Safety)
    'WalletService'    = 'Disabled'  # Wallet (no NFC payments on this device)
    'AJRouter'         = 'Disabled'  # AllJoyn router (IoT, absent on newer builds)
    'WerSvc'           = 'Disabled'  # Windows Error Reporting (also off by policy)
    'InventorySvc'     = 'Disabled'  # Inventory and Compatibility Appraisal (telemetry, newer builds)
    'TrkWks'           = 'Manual'    # Distributed Link Tracking Client
    'PcaSvc'           = 'Manual'    # Program Compatibility Assistant
    # Xbox / gaming
    'XblAuthManager'   = 'Disabled'  # Xbox Live Auth Manager
    'XblGameSave'      = 'Disabled'  # Xbox Live Game Save
    'XboxNetApiSvc'    = 'Disabled'  # Xbox Live Networking
    'XboxGipSvc'       = 'Disabled'  # Xbox Accessory Management (Xbox controllers)
}

# ---------------------------------------------------------------------------
# Optional list (-IncludeOptional): each item has a trade-off.
# ---------------------------------------------------------------------------
$Optional = [ordered]@{
    'SysMain'        = 'Manual'    # prefetch; less background disk/CPU work, apps start slightly slower
    'Spooler'        = 'Manual'    # print spooler; printing will NOT work until started (net start spooler)
    'lfsvc'          = 'Disabled'  # location: breaks auto time zone, weather location, Find My Device
}

# ---------------------------------------------------------------------------
function Get-StartMode([string]$Name) {
    $p = Get-ItemProperty -Path "HKLM:\SYSTEM\CurrentControlSet\Services\$Name" -ErrorAction SilentlyContinue
    if (-not $p -or $null -eq $p.Start) { return $null }
    switch ($p.Start) {
        2       { if ($p.DelayedAutostart -eq 1) { 'AutomaticDelayed' } else { 'Automatic' } }
        3       { 'Manual' }
        4       { 'Disabled' }
        default { "Raw:$($p.Start)" }
    }
}

function Set-StartMode([string]$Name, [string]$Mode) {
    $map = @{ Automatic = 'auto'; AutomaticDelayed = 'delayed-auto'; Manual = 'demand'; Disabled = 'disabled' }
    $arg = $map[$Mode]
    if (-not $arg) { throw "Unknown start mode '$Mode' for $Name" }
    $out = & sc.exe config $Name start= $arg 2>&1
    if ($LASTEXITCODE -ne 0) { throw "sc.exe failed for ${Name}: $out" }
}

function Save-Backup($Backup) {
    New-Item -ItemType Directory -Path $BackupDir -Force | Out-Null
    $list = @($Backup.Keys | ForEach-Object { [pscustomobject]@{ Name = $_; StartMode = $Backup[$_] } })
    ConvertTo-Json -InputObject $list | Set-Content -Path $BackupFile -Encoding UTF8
}

# ---------------------------------------------------------------------------
# Undo
# ---------------------------------------------------------------------------
if ($Undo) {
    if (-not (Test-Path $BackupFile)) {
        Write-Warning "No backup found at $BackupFile - nothing to restore."
        return
    }
    $saved = Get-Content $BackupFile -Raw | ConvertFrom-Json   # assign first: PS 5.1 emits JSON arrays as one object
    $failed = 0
    foreach ($item in $saved) {
        if (-not $item -or $item.StartMode -like 'Raw:*') { continue }
        if ($DryRun) { Write-Host "[DryRun] $($item.Name) -> $($item.StartMode)"; continue }
        try {
            Set-StartMode $item.Name $item.StartMode
            Write-Host "Restored $($item.Name) -> $($item.StartMode)" -ForegroundColor Green
        } catch {
            $failed++
            Write-Warning $_
        }
    }
    if (-not $DryRun) {
        if ($failed) {
            Write-Warning "$failed service(s) were not restored; backup kept at $BackupFile."
        } else {
            Remove-Item $BackupFile -ErrorAction SilentlyContinue
            Write-Host "`nDone. Reboot to apply." -ForegroundColor Cyan
        }
    }
    return
}

# ---------------------------------------------------------------------------
# Apply
# ---------------------------------------------------------------------------
$plan = [ordered]@{}
foreach ($k in $Core.Keys) { $plan[$k] = $Core[$k] }
if ($IncludeOptional) { foreach ($k in $Optional.Keys) { $plan[$k] = $Optional[$k] } }

# Keep the ORIGINAL state from the first run; later runs only add new services.
$backup = [ordered]@{}
if (Test-Path $BackupFile) {
    $saved = Get-Content $BackupFile -Raw | ConvertFrom-Json
    foreach ($item in $saved) { if ($item) { $backup[$item.Name] = $item.StartMode } }
}

foreach ($name in $plan.Keys) {
    $target = $plan[$name]
    if ($Protected -contains $name) { Write-Warning "$name is protected - skipped."; continue }

    $current = Get-StartMode $name
    if (-not $current)        { Write-Host "$name not present - skipped." -ForegroundColor DarkGray; continue }
    if ($current -eq $target) { Write-Host "$name already $target."; continue }
    if ($DryRun)              { Write-Host "[DryRun] ${name}: $current -> $target" -ForegroundColor Yellow; continue }

    if (-not $backup.Contains($name)) { $backup[$name] = $current; Save-Backup $backup }   # save BEFORE changing
    try {
        Set-StartMode $name $target
        if ($target -eq 'Disabled') { Stop-Service -Name $name -Force -ErrorAction SilentlyContinue }
        Write-Host "${name}: $current -> $target" -ForegroundColor Green
    } catch {
        Write-Warning $_
    }
}

if (-not $DryRun -and $backup.Count) {
    Write-Host "`nBackup: $BackupFile" -ForegroundColor Cyan
    Write-Host 'Done. Reboot to apply. Roll back with: .\SurfacePro5-Services.ps1 -Undo' -ForegroundColor Cyan
}
