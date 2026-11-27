#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Removes preinstalled apps that a Surface Pro 5 used as a tablet does not need (Windows 11).

.DESCRIPTION
    Removes the listed Store apps for all users and deprovisions them, so they do not
    come back for new user accounts or after feature updates.
    Only the apps named in $Core (and $Optional with -IncludeOptional) are touched.
    Everything else stays, including: Microsoft Store, App Installer (winget), Windows Security,
    Surface app (pen settings), Photos, Camera, Calculator, Notepad, Paint, Snipping Tool,
    Sticky Notes, Whiteboard/Journal, Media Player, Sound Recorder, Clock, Quick Assist,
    codecs/extensions and all frameworks.

    There is no automatic undo: removed apps can be reinstalled from Microsoft Store.
    The list of removed packages is written to %ProgramData%\SurfaceTweaks\apps-removed.json,
    and SurfaceSnapshot.ps1 -Mode Restore also lists them.

.PARAMETER IncludeOptional
    Also remove the optional list (read the notes in $Optional first).

.PARAMETER Exclude
    Package names (wildcards allowed) to keep even if they are in the lists,
    e.g. -Exclude Microsoft.BingWeather, 'Microsoft.Xbox*'.

.PARAMETER DryRun
    Show what would be removed without removing anything.

.EXAMPLE
    .\SurfacePro5-Apps.ps1 -DryRun
    .\SurfacePro5-Apps.ps1
    .\SurfacePro5-Apps.ps1 -IncludeOptional -Exclude Microsoft.YourPhone
#>
[CmdletBinding()]
param(
    [switch]$IncludeOptional,
    [string[]]$Exclude,
    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
$LogDir  = Join-Path $env:ProgramData 'SurfaceTweaks'
$LogFile = Join-Path $LogDir 'apps-removed.json'

# ---------------------------------------------------------------------------
# Core list
# ---------------------------------------------------------------------------
$Core = [ordered]@{
    # Xbox / gaming
    'Microsoft.GamingApp'                 = 'Xbox app'
    'Microsoft.XboxApp'                   = 'Xbox Console Companion (legacy)'
    'Microsoft.XboxGamingOverlay'         = 'Xbox Game Bar (Win+G)'
    'Microsoft.XboxGameOverlay'           = 'Xbox Game Bar plugin (legacy)'
    'Microsoft.XboxSpeechToTextOverlay'   = 'Xbox speech-to-text overlay'
    'Microsoft.Xbox.TCUI'                 = 'Xbox UI components'
    'Microsoft.XboxIdentityProvider'      = 'Xbox sign-in for games (Store games/Minecraft need it)'
    'Microsoft.GamingServices'            = 'Gaming Services (runs background services when installed)'
    'Microsoft.Edge.GameAssist'           = 'Edge Game Assist'

    # Copilot / promos / feeds
    'Microsoft.Copilot'                   = 'Copilot app'
    'Microsoft.549981C3F5F10'             = 'Cortana (legacy)'
    'Microsoft.BingNews'                  = 'News'
    'Microsoft.BingSearch'                = 'Bing Search app'
    'Microsoft.MicrosoftOfficeHub'        = 'Microsoft 365 (Office hub / M365 Copilot) launcher'
    'Microsoft.Getstarted'                = 'Tips'
    'Microsoft.WindowsFeedbackHub'        = 'Feedback Hub'
    'Microsoft.PowerAutomateDesktop'      = 'Power Automate'
    'MicrosoftCorporationII.MicrosoftFamily' = 'Family Safety'
    'Microsoft.WindowsMaps'               = 'Maps (map service already off)'
    'Microsoft.People'                    = 'People (legacy)'
    'microsoft.windowscommunicationsapps' = 'Mail and Calendar (retired, replaced by new Outlook)'
    'Microsoft.SkypeApp'                  = 'Skype (retired)'
    'MicrosoftTeams'                      = 'Teams personal (legacy)'
    'MSTeams'                             = 'Teams personal / free (work Teams is reinstalled by your org if needed)'
    'Microsoft.ZuneVideo'                 = 'Movies & TV'
    'Microsoft.Windows.DevHome'           = 'Dev Home (retired)'
    'Microsoft.Microsoft3DViewer'         = '3D Viewer (legacy)'
    'Microsoft.MixedReality.Portal'       = 'Mixed Reality Portal (legacy)'
    'Microsoft.MSPaint'                   = 'Paint 3D (legacy; the normal Paint is kept)'
}

# ---------------------------------------------------------------------------
# Optional list (-IncludeOptional): each item has a trade-off.
# ---------------------------------------------------------------------------
$Optional = [ordered]@{
    'Microsoft.BingWeather'               = 'Weather (also feeds weather on the lock screen)'
    'Microsoft.YourPhone'                 = 'Phone Link (phone notifications/SMS on the PC)'
    'MicrosoftWindows.CrossDevice'        = 'Cross-device experiences (Phone Link, phone as webcam)'
    'Microsoft.OutlookForWindows'         = 'new Outlook (keep if you use it for mail)'
    'Microsoft.Todos'                     = 'Microsoft To Do'
    'Microsoft.GetHelp'                   = 'Get Help (Windows troubleshooters open in this app)'
    'Clipchamp.Clipchamp'                 = 'Clipchamp video editor (no background activity, only takes space)'
    'Microsoft.MicrosoftSolitaireCollection' = 'Solitaire (no background activity, only takes space)'
}

# ---------------------------------------------------------------------------
$plan = [ordered]@{}
foreach ($k in $Core.Keys) { $plan[$k] = $Core[$k] }
if ($IncludeOptional) { foreach ($k in $Optional.Keys) { $plan[$k] = $Optional[$k] } }

Write-Host 'Reading installed and provisioned packages...' -ForegroundColor Cyan
$installed   = @(Get-AppxPackage -AllUsers -ErrorAction SilentlyContinue)
$provisioned = @(Get-AppxProvisionedPackage -Online -ErrorAction SilentlyContinue)

$removed = New-Object System.Collections.Generic.List[object]

foreach ($name in $plan.Keys) {
    $note = $plan[$name]
    if ($Exclude | Where-Object { $name -like $_ }) { Write-Host "$name excluded - kept." -ForegroundColor DarkGray; continue }

    $pkgs = @($installed   | Where-Object { $_.Name -eq $name })
    $prov = @($provisioned | Where-Object { $_.DisplayName -eq $name })
    if (-not $pkgs.Count -and -not $prov.Count) { Write-Host "$name not present - skipped." -ForegroundColor DarkGray; continue }

    if ($DryRun) {
        Write-Host ("[DryRun] remove {0}  ({1})  installed: {2}, provisioned: {3}" -f $name, $note, $pkgs.Count, $prov.Count) -ForegroundColor Yellow
        continue
    }

    $ok = $true
    foreach ($p in $pkgs) {
        try {
            Remove-AppxPackage -Package $p.PackageFullName -AllUsers -ErrorAction Stop
        } catch {
            $ok = $false
            Write-Warning "${name}: $($_.Exception.Message)"
        }
    }
    foreach ($pp in $prov) {
        try {
            Remove-AppxProvisionedPackage -Online -PackageName $pp.PackageName -AllUsers -ErrorAction Stop | Out-Null
        } catch {
            # On newer builds Remove-AppxPackage -AllUsers already deprovisions the package, and this
            # call then fails with "path not found". Only a package that is really still there is an error.
            $still = Get-AppxProvisionedPackage -Online -ErrorAction SilentlyContinue | Where-Object { $_.PackageName -eq $pp.PackageName }
            if ($still) {
                $ok = $false
                Write-Warning "${name} (provisioned): $($_.Exception.Message)"
            }
        }
    }
    if ($ok) { Write-Host "Removed $name  ($note)" -ForegroundColor Green }
    # PackageFamilyName lets the GUI open the app's Store page for reinstalling.
    $pfn = @($pkgs | ForEach-Object PackageFamilyName | Select-Object -First 1)
    $removed.Add([pscustomobject]@{ Name = $name; PackageFamilyName = $(if ($pfn.Count) { $pfn[0] } else { $null }); Note = $note; Date = (Get-Date).ToString('s'); Complete = $ok })
}

if (-not $DryRun -and $removed.Count) {
    New-Item -ItemType Directory -Path $LogDir -Force | Out-Null
    $all = New-Object System.Collections.Generic.List[object]
    if (Test-Path $LogFile) {
        $old = Get-Content $LogFile -Raw | ConvertFrom-Json   # assign first: PS 5.1 emits JSON arrays as one object
        foreach ($o in $old) { if ($o) { $all.Add($o) } }
    }
    foreach ($r in $removed) { $all.Add($r) }
    ConvertTo-Json -InputObject $all.ToArray() | Set-Content -Path $LogFile -Encoding UTF8
    Write-Host "`nLog: $LogFile" -ForegroundColor Cyan
    Write-Host 'Reinstall any of them from Microsoft Store if needed. Reboot recommended.' -ForegroundColor Cyan
}
