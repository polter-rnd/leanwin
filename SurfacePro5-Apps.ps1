#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Removes preinstalled apps that a Surface Pro 5 used as a tablet does not need (Windows 11).

.DESCRIPTION
    Removes the listed Store apps for all users and deprovisions them, so they do not
    come back for new user accounts or after feature updates.
    By default only the apps named in $Core (and $Optional with -IncludeOptional) are touched.
    Any other installed app (Calculator, Notepad, Terminal, Snipping Tool, Photos, Camera, ...)
    can be removed by name with -Name; nothing outside the lists is removed by default.
    Packages matched by $Protected (Store, App Installer, Windows Security, codecs, language
    packs, the Surface app), frameworks and Windows' own system components are never removed,
    not even with -Name. Apps named in $Core or $Optional are never protected.

    There is no automatic undo: removed apps can be reinstalled from Microsoft Store.
    The list of removed packages is written to %ProgramData%\SurfaceTweaks\apps-removed.json,
    and SurfaceSnapshot.ps1 -Mode Restore also lists them.

.PARAMETER IncludeOptional
    Also remove the optional list (read the notes in $Optional first).

.PARAMETER Name
    Remove exactly these packages (package names, wildcards allowed) instead of the lists,
    e.g. -Name Microsoft.WindowsCalculator, Microsoft.ZuneMusic. Protected packages are refused.

.PARAMETER Exclude
    Package names (wildcards allowed) to keep even if they are in the lists,
    e.g. -Exclude Microsoft.BingWeather, 'Microsoft.Xbox*'.

.PARAMETER DryRun
    Show what would be removed without removing anything.

.EXAMPLE
    .\SurfacePro5-Apps.ps1 -DryRun
    .\SurfacePro5-Apps.ps1
    .\SurfacePro5-Apps.ps1 -IncludeOptional -Exclude Microsoft.YourPhone
    .\SurfacePro5-Apps.ps1 -Name Microsoft.WindowsCalculator -DryRun
#>
[CmdletBinding()]
param(
    [switch]$IncludeOptional,
    [string[]]$Name,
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
    'Microsoft.Office.OneNote'            = 'OneNote for Windows 10 (retired; the OneNote desktop app is separate)'
    'Microsoft.Wallet'                    = 'Wallet (legacy)'
    'Microsoft.Messaging'                 = 'Messaging (legacy)'
    'Microsoft.OneConnect'                = 'Paid Wi-Fi & Cellular (legacy)'
    'Microsoft.Print3D'                   = 'Print 3D (legacy)'
    '7EE7776C.LinkedInforWindows'         = 'LinkedIn (preinstalled on some images)'
    'Microsoft.Todos'                     = 'Microsoft To Do (retired 30.06.2027; tasks stay in the cloud)'
    'Microsoft.BingWeather'               = 'Weather app (lock screen and taskbar weather come from Widgets, not from this app)'
    'Clipchamp.Clipchamp'                 = 'Clipchamp video editor (reinstall from Store if you edit video)'
    'Microsoft.MicrosoftSolitaireCollection' = 'Solitaire (shows ads without a subscription)'
}

# ---------------------------------------------------------------------------
# Optional list (-IncludeOptional): each item has a trade-off.
# ---------------------------------------------------------------------------
$Optional = [ordered]@{
    'Microsoft.YourPhone'                 = 'Phone Link (phone notifications/SMS on the PC)'
    'MicrosoftWindows.CrossDevice'        = 'Cross-device experiences (Phone Link, phone as webcam)'
    'Microsoft.OutlookForWindows'         = 'new Outlook (keep if you use it for mail)'
    'Microsoft.GetHelp'                   = 'Get Help (Windows troubleshooters open in this app)'
    'MicrosoftCorporationII.QuickAssist'  = 'Quick Assist (remote help over the internet; keep if someone helps you this way)'
    'Microsoft.MicrosoftStickyNotes'      = 'Sticky Notes (syncs notes with OneNote/Outlook in the background when signed in)'
    'Microsoft.OneDrive.Photos'           = 'OneDrive Photos / new Photos gallery (OneDrive photo sync, face grouping); the Photos viewer stays'
    'MicrosoftWindows.Client.WebExperience' = 'Widgets (Web Experience Pack): stops the widgets board where the Widgets policy cannot be set (UCPD, Windows Home); also removes taskbar and lock screen weather'
}

# ---------------------------------------------------------------------------
# Never removed, not even with -Name (wildcards allowed). Frameworks, packages Windows marks as
# non-removable and system-signed packages are protected as well (see Get-ProtectedReason).
# ---------------------------------------------------------------------------
$Protected = [ordered]@{
    'Microsoft.WindowsStore'              = 'Microsoft Store: needed to reinstall anything removed'
    'Microsoft.StorePurchaseApp'          = 'Store purchase component'
    'Microsoft.DesktopAppInstaller'       = 'App Installer (winget)'
    'Microsoft.Winget.Source*'            = 'winget package source'
    'Microsoft.SecHealthUI'               = 'Windows Security'
    'Microsoft.SurfaceHub'                = 'Surface app: pen settings, firmware and warranty info'
    'Microsoft.LanguageExperiencePack*'   = 'Windows display language'
    '*Extension*'                         = 'codec or file format extension (HEIF, HEVC, VP9, AV1, WebP, RAW, ...)'
    'Microsoft.ApplicationCompatibilityEnhancements' = 'app compatibility component'
    'Microsoft.MicrosoftEdge*'            = 'Edge (remove only with its own installer)'
    'Microsoft.VCLibs*'                   = 'framework'
    'Microsoft.UI.Xaml*'                  = 'framework'
    'Microsoft.NET.*'                     = 'framework'
    'Microsoft.WindowsAppRuntime*'        = 'framework'
    'MicrosoftWindows.*'                  = 'part of Windows'
    'Windows.*'                           = 'part of Windows'
}

# Readable names for preinstalled apps outside the lists (only shown in the GUI and in -Name output).
$Labels = [ordered]@{
    'Microsoft.WindowsCalculator'         = 'Calculator'
    'Microsoft.WindowsNotepad'            = 'Notepad'
    'Microsoft.WindowsTerminal'           = 'Terminal (Win+X falls back to the old console)'
    'Microsoft.ScreenSketch'              = 'Snipping Tool (Win+Shift+S stops working)'
    'Microsoft.ZuneMusic'                 = 'Media Player'
    'Microsoft.WindowsCamera'             = 'Camera'
    'Microsoft.Windows.Photos'            = 'Photos (default image viewer)'
    'Microsoft.Paint'                     = 'Paint'
    'Microsoft.WindowsAlarms'             = 'Clock (alarms, timers, focus sessions)'
    'Microsoft.WindowsSoundRecorder'      = 'Sound Recorder'
    'Microsoft.MicrosoftJournal'          = 'Journal (pen notes)'
    'Microsoft.Whiteboard'                = 'Whiteboard (pen)'
    'Microsoft.OneDriveSync'              = 'OneDrive sync component'
    'Microsoft.WidgetsPlatformRuntime'    = 'Widgets platform runtime'
    'Microsoft.StartExperiencesApp'       = 'Start menu experiences (Phone Link pane)'
    'AppUp.IntelGraphicsExperience'       = 'Intel Graphics Command Center'
}

# Reason a package must not be removed, or $null. $Pkg is an Appx package object or $null
# (provisioned only). The lists win: anything in $Core or $Optional may be removed.
function Get-ProtectedReason([string]$PackageName, $Pkg) {
    if ($Core.Contains($PackageName) -or $Optional.Contains($PackageName)) { return $null }
    foreach ($k in $Protected.Keys) { if ($PackageName -like $k) { return $Protected[$k] } }
    if ($Pkg) {
        if ($Pkg.IsFramework)              { return 'framework' }
        if ($Pkg.IsResourcePackage)        { return 'resource package' }
        if ($Pkg.NonRemovable)             { return 'Windows marks it as non-removable' }
        if ("$($Pkg.SignatureKind)" -eq 'System') { return 'part of Windows' }
    }
    return $null
}

# ---------------------------------------------------------------------------
Write-Host 'Reading installed and provisioned packages...' -ForegroundColor Cyan
$installed   = @(Get-AppxPackage -AllUsers -ErrorAction SilentlyContinue)
$provisioned = @(Get-AppxProvisionedPackage -Online -ErrorAction SilentlyContinue)

$plan = [ordered]@{}
if ($Name) {
    # -Name: exactly these packages, matched against what is installed or provisioned.
    $known = @(@($installed | ForEach-Object Name) + @($provisioned | ForEach-Object DisplayName) | Sort-Object -Unique)
    foreach ($n in $Name) {
        $hits = @($known | Where-Object { $_ -like $n })
        if (-not $hits.Count) { Write-Host "$n not present - skipped." -ForegroundColor DarkGray; continue }
        foreach ($h in $hits) {
            $why = Get-ProtectedReason $h ($installed | Where-Object { $_.Name -eq $h } | Select-Object -First 1)
            if ($why) { Write-Warning "$h is protected ($why) - not removed."; continue }
            $plan[$h] = if ($Core.Contains($h)) { $Core[$h] } elseif ($Optional.Contains($h)) { $Optional[$h] } elseif ($Labels.Contains($h)) { $Labels[$h] } else { '' }
        }
    }
} else {
    foreach ($k in $Core.Keys) { $plan[$k] = $Core[$k] }
    if ($IncludeOptional) { foreach ($k in $Optional.Keys) { $plan[$k] = $Optional[$k] } }
}

$removed = New-Object System.Collections.Generic.List[object]

foreach ($pkgName in $plan.Keys) {
    $note = $plan[$pkgName]
    if ($Exclude | Where-Object { $pkgName -like $_ }) { Write-Host "$pkgName excluded - kept." -ForegroundColor DarkGray; continue }

    $pkgs = @($installed   | Where-Object { $_.Name -eq $pkgName })
    $prov = @($provisioned | Where-Object { $_.DisplayName -eq $pkgName })
    if (-not $pkgs.Count -and -not $prov.Count) { Write-Host "$pkgName not present - skipped." -ForegroundColor DarkGray; continue }

    if ($DryRun) {
        Write-Host ("[DryRun] remove {0}  ({1})  installed: {2}, provisioned: {3}" -f $pkgName, $note, $pkgs.Count, $prov.Count) -ForegroundColor Yellow
        continue
    }

    $ok = $true
    foreach ($p in $pkgs) {
        try {
            Remove-AppxPackage -Package $p.PackageFullName -AllUsers -ErrorAction Stop
        } catch {
            $ok = $false
            Write-Warning "${pkgName}: $($_.Exception.Message)"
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
                Write-Warning "${pkgName} (provisioned): $($_.Exception.Message)"
            }
        }
    }
    if ($ok) { Write-Host "Removed $pkgName  ($note)" -ForegroundColor Green }
    # PackageFamilyName lets the GUI open the app's Store page for reinstalling.
    $pfn = @($pkgs | ForEach-Object PackageFamilyName | Select-Object -First 1)
    $removed.Add([pscustomobject]@{ Name = $pkgName; PackageFamilyName = $(if ($pfn.Count) { $pfn[0] } else { $null }); Note = $note; Date = (Get-Date).ToString('s'); Complete = $ok })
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
