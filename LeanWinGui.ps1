#Requires -Version 5.1
<#
.SYNOPSIS
    Graphical front end for the LeanWin scripts (Windows 11).

.DESCRIPTION
    Never changes the system itself. It:
      1. reads the current state with LeanWinCheck.ps1 -StateJson (hidden);
      2. turns ticks and options into command lines for the scripts;
      3. writes them to %ProgramData%\LeanWin\runs\run-<timestamp>.ps1 and runs that file in a
         visible PowerShell window, logged to %ProgramData%\LeanWin\logs\run-<timestamp>.log.
    The run file is exactly what the GUI did and can be re-run by hand.

    A tick means "keep this item tweaked". Unticking an item the script already changed
    reverts just that item (-Undo -Only). Removed apps cannot be reverted by script; the
    Apps tab opens their Store page instead.

    Start with LeanWin.cmd, or:
      powershell -NoProfile -ExecutionPolicy Bypass -STA -File .\LeanWinGui.ps1
    It asks for admin rights itself. Keep it in the same folder as the scripts.
    UI text is in LeanWinGui.en.psd1 and LeanWinGui.ru.psd1 (EN/RU switch at the top right).

    Saved as UTF-8 with BOM: Windows PowerShell 5.1 reads files without BOM as ANSI.
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$Root         = $PSScriptRoot
$DataDir      = Join-Path $env:ProgramData 'LeanWin'
$RunsDir      = Join-Path $DataDir 'runs'
$LogsDir      = Join-Path $DataDir 'logs'
$SettingsFile = Join-Path $DataDir 'gui-settings.json'
$StateFile    = Join-Path $DataDir 'gui-state.json'

$ScriptFiles = [ordered]@{
    Snapshot = 'LeanWinSnapshot.ps1'
    Check    = 'LeanWinCheck.ps1'
    Services = 'LeanWin-Services.ps1'
    Tasks    = 'LeanWin-Tasks.ps1'
    Policies = 'LeanWin-Policies.ps1'
    Power    = 'LeanWin-Power.ps1'
    Apps     = 'LeanWin-Apps.ps1'
}
$ListScripts  = @('Services', 'Tasks', 'Policies', 'Apps')
$BgPolicyKey  = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\AppPrivacy\LetAppsRunInBackground'
$BgAllowKey   = $BgPolicyKey + '_ForceAllowTheseApps'

# Power settings as LeanWin-Power.ps1 knows them (keys = its -Exclude / -Only names; label: PowerRow<Key>).
# Group: core = applied by default (tick = keep), turbo = Turbo mode choice, option = switch.
$PowerDefs = @(
    [pscustomobject]@{ Key = 'EnergySaver';     Group = 'core';   NeedsHibernate = $false }
    [pscustomobject]@{ Key = 'PcieAspm';        Group = 'core';   NeedsHibernate = $false }
    [pscustomobject]@{ Key = 'UsbSuspend';      Group = 'core';   NeedsHibernate = $false }
    [pscustomobject]@{ Key = 'WifiPower';       Group = 'core';   NeedsHibernate = $false }
    [pscustomobject]@{ Key = 'GraphicsDC';      Group = 'core';   NeedsHibernate = $false }
    [pscustomobject]@{ Key = 'WakeTimers';      Group = 'core';   NeedsHibernate = $false }
    [pscustomobject]@{ Key = 'MaintenanceWake'; Group = 'core';   NeedsHibernate = $false }
    [pscustomobject]@{ Key = 'HibernateIdle';   Group = 'core';   NeedsHibernate = $true }
    [pscustomobject]@{ Key = 'TurboDC';         Group = 'turbo';  NeedsHibernate = $false }
    [pscustomobject]@{ Key = 'EppDC';           Group = 'turbo';  NeedsHibernate = $false }
    [pscustomobject]@{ Key = 'LidHibernate';    Group = 'option'; NeedsHibernate = $true }
    [pscustomobject]@{ Key = 'NetStandby';      Group = 'option'; NeedsHibernate = $false }
    [pscustomobject]@{ Key = 'GraphicsAC';      Group = 'option'; NeedsHibernate = $false }
    [pscustomobject]@{ Key = 'TurboAC';         Group = 'option'; NeedsHibernate = $false }
)

# UI text from LeanWinGui.<lang>.psd1; extra arguments fill {0}, {1}, ...
# The table is read as $script:UiText so that a caller's local variable cannot hide it.
function T([string]$Key) { if ($args.Count) { $script:UiText[$Key] -f $args } else { $script:UiText[$Key] } }

# ===========================================================================
# Pure logic: selection -> steps -> runner text. No WPF here.
# ===========================================================================

function Get-PowerTarget([string]$Key, $Opt) {
    switch ($Key) {
        'EnergySaver'     { return [int]$Opt.EnergySaverPercent }
        'PcieAspm'        { return 2 }
        'UsbSuspend'      { return 1 }
        'WifiPower'       { return 3 }
        'GraphicsDC'      { return 2 }
        'WakeTimers'      { return 0 }
        'MaintenanceWake' { return 0 }
        'HibernateIdle'   { return [int]$Opt.HibernateMinutes * 60 }
        'TurboDC'         { return 0 }
        'EppDC'           { return [int]$Opt.Epp }
        'LidHibernate'    { return 2 }
        'NetStandby'      { return 0 }
        'GraphicsAC'      { return 0 }
        'TurboAC'         { return 2 }
    }
    return $null
}

# Keys the Power script should keep in the tweaked state, from the options.
function Get-PowerDesiredKeys($Opt) {
    $keys = New-Object System.Collections.Generic.List[string]
    foreach ($d in $PowerDefs | Where-Object { $_.Group -eq 'core' }) { if ($Opt.Core[$d.Key]) { $keys.Add($d.Key) } }
    if ($Opt.KeepTurbo) { $keys.Add('EppDC') } else { $keys.Add('TurboDC') }
    if ($Opt.HibernateOnLid)      { $keys.Add('LidHibernate') }
    if ($Opt.DisconnectedStandby) { $keys.Add('NetStandby') }
    if ($Opt.MaxPerformanceOnAC)  { $keys.Add('GraphicsAC'); $keys.Add('TurboAC') }
    return ,($keys.ToArray())   # arrays, not List: @($list) is unreliable on some PowerShell builds
}

# What the Power script has to do: Revert (keys to -Undo -Only), NeedApply, Params, Rows for the grid.
# PowerNow: hashtable key -> current value; AppliedKeys: keys in the power backup.
function Get-PowerDiff($Opt, [hashtable]$PowerNow, [string[]]$AppliedKeys, [bool]$HibernateFull) {
    $desired = Get-PowerDesiredKeys $Opt
    $applied = @($AppliedKeys | Where-Object { $_ })
    $revert  = @($applied | Where-Object { $desired -notcontains $_ })
    $rows = foreach ($d in $PowerDefs) {
        $isDesired = $desired -contains $d.Key
        $target = Get-PowerTarget $d.Key $Opt
        $now = if ($PowerNow.ContainsKey($d.Key)) { $PowerNow[$d.Key] } else { $null }
        $isApplied = $applied -contains $d.Key
        $kind =
            if (-not $isDesired) { if ($isApplied) { 'revert' } else { 'off' } }
            elseif ($d.NeedsHibernate -and -not $HibernateFull) { 'nohib' }
            elseif ($null -eq $now -and $d.Key -ne 'MaintenanceWake') { 'absent' }
            elseif ($null -ne $now -and [int]$now -eq [int]$target) { 'ok' }
            else { 'apply' }
        $text = T (@{ revert = 'ActRevert'; off = 'ActOff'; nohib = 'StNoHib'; absent = 'StAbsent'; ok = 'StOK'; apply = 'ActApply' }[$kind])
        [pscustomobject]@{
            Key = $d.Key; Label = (T "PowerRow$($d.Key)"); Group = $d.Group
            Now = $(if ($null -eq $now) { '' } else { [string]$now })
            Target = $(if ($isDesired) { [string]$target } else { '' })
            ActionKind = $kind; ActionText = $text
        }
    }
    $params = [ordered]@{
        EnergySaverPercent = [int]$Opt.EnergySaverPercent
        HibernateMinutes   = [int]$Opt.HibernateMinutes
    }
    if ($Opt.KeepTurbo)           { $params.KeepTurbo = $true; $params.Epp = [int]$Opt.Epp }
    if ($Opt.HibernateOnLid)      { $params.HibernateOnLid = $true }
    if ($Opt.DisconnectedStandby) { $params.DisconnectedStandby = $true }
    if ($Opt.MaxPerformanceOnAC)  { $params.MaxPerformanceOnAC = $true }
    $excl = @($PowerDefs | Where-Object { $_.Group -eq 'core' -and -not $Opt.Core[$_.Key] } | ForEach-Object Key)
    if ($excl.Count) { $params.Exclude = $excl }
    [pscustomobject]@{
        Revert    = $revert
        NeedApply = [bool](@($rows | Where-Object { $_.ActionKind -eq 'apply' }).Count)
        Params    = $params
        Rows      = @($rows)
    }
}

# Items: objects with Script, Key, Item, Selected, Optional, Applied, Status.
function Get-ListDiff([string]$ScriptName, $Items) {
    $items = @($Items)
    $sel   = @($items | Where-Object { $_.Selected })
    $unsel = @($items | Where-Object { -not $_.Selected })
    $revert = if ($ScriptName -eq 'Apps') { @() } else { @($unsel | Where-Object { $_.Applied } | ForEach-Object Key) }
    [pscustomobject]@{
        Revert          = $revert
        NeedApply       = [bool](@($sel | Where-Object { $_.Status -in 'DIFFERENT', 'present' }).Count)
        Exclude         = @($unsel | ForEach-Object Key)
        OptionalChosen  = @($sel | Where-Object { $_.Optional })
    }
}

function ConvertTo-Pattern([string[]]$Keys) {
    @($Keys | ForEach-Object { [System.Management.Automation.WildcardPattern]::Escape($_) })
}

function New-Step([string]$Title, [string]$Script, $Params) {
    [pscustomobject]@{ Title = $Title; Script = $Script; Params = $Params }
}

# Steps for one "apply" (or preview with -DryRun). Order: snapshot, Services, Tasks, Policies, Power, Apps.
# Items: hashtable script -> items. Power: @{ Opt; Now (hashtable); AppliedKeys; HibernateFull }.
# Bg: @{ Desired = PFNs ticked; Current = PFNs in the policy now; InBackup = bool }.
function ConvertTo-RunPlan([hashtable]$Items, $Power, $Bg, [bool]$DryRun, [bool]$SnapshotBefore) {
    $steps = New-Object System.Collections.Generic.List[object]

    foreach ($name in 'Services', 'Tasks', 'Policies', 'Power', 'Apps') {
        $file = $ScriptFiles[$name]
        $title = T "Tab$name"

        if ($name -eq 'Power') {
            if (-not $Power) { continue }
            $pd = Get-PowerDiff $Power.Opt $Power.Now $Power.AppliedKeys $Power.HibernateFull
            if ($pd.Revert.Count) {
                $steps.Add((New-Step (T 'StepRevert' $title) $file ([ordered]@{ Undo = $true; Only = @(ConvertTo-Pattern $pd.Revert) })))
            }
            if ($pd.NeedApply) { $steps.Add((New-Step (T 'StepApply' $title) $file $pd.Params)) }
            continue
        }

        if (-not $Items.ContainsKey($name)) { continue }
        $listItems = @($Items[$name])
        $extraNames = @()
        if ($name -eq 'Apps') {
            # Apps outside the script's lists: a separate run with -Name (protected ones cannot be ticked).
            $extraNames = @($listItems | Where-Object { $_.Group -eq 'extra' -and $_.Selected -and $_.Status -in 'DIFFERENT', 'present' } | ForEach-Object Key)
            $listItems = @($listItems | Where-Object { $_.Group -notin 'extra', 'protected' })
        }
        $diff = Get-ListDiff $name $listItems
        $revert = @($diff.Revert)
        $needApply = $diff.NeedApply
        $p = [ordered]@{}

        if ($name -eq 'Policies') {
            $optNames = @($diff.OptionalChosen | ForEach-Object Item)   # value names = -OptionalItem names
            if ($optNames.Count) { $p.OptionalItem = $optNames }
            $letApps = @($Items[$name] | Where-Object { $_.Key -eq $BgPolicyKey })
            $letSel = $letApps.Count -and $letApps[0].Selected
            $desired = @($Bg.Desired | Where-Object { $_ } | Sort-Object -Unique)
            $current = @($Bg.Current | Where-Object { $_ } | Sort-Object -Unique)
            if ($letSel) {
                if ($desired.Count) {
                    $p.AllowBackgroundApps = $desired
                    if (($desired -join '|') -ne ($current -join '|')) { $needApply = $true }
                } elseif ($Bg.InBackup) {
                    $revert += $BgAllowKey   # exception list emptied: put the original value back
                }
            } elseif ($Bg.InBackup) {
                $revert += $BgAllowKey
            }
        }
        if ($name -in 'Services', 'Apps' -and $diff.OptionalChosen.Count) { $p.IncludeOptional = $true }
        if ($diff.Exclude.Count) { $p.Exclude = @(ConvertTo-Pattern $diff.Exclude) }

        if ($revert.Count) {
            $steps.Add((New-Step (T 'StepRevert' $title) $file ([ordered]@{ Undo = $true; Only = @(ConvertTo-Pattern ($revert | Sort-Object -Unique)) })))
        }
        if ($needApply) { $steps.Add((New-Step (T 'StepApply' $title) $file $p)) }
        if ($extraNames.Count) {
            $steps.Add((New-Step (T 'StepExtra' $title) $file ([ordered]@{ Name = @(ConvertTo-Pattern $extraNames) })))
        }
    }

    if ($DryRun) { foreach ($s in $steps) { $s.Params.DryRun = $true } }
    if ($SnapshotBefore -and -not $DryRun -and $steps.Count) {
        $steps.Insert(0, (New-Step (T 'ChkSnapshot') $ScriptFiles.Snapshot ([ordered]@{ Label = 'gui-before-apply' })))
    }
    return ,($steps.ToArray())
}

function Format-PsLiteral($Value) {
    if ($Value -is [int] -or $Value -is [long]) { return [string]$Value }
    return "'" + ([string]$Value -replace "'", "''") + "'"
}

# "-Name value" text for one parameter set (switches as -Name, arrays as 'a', 'b').
function Format-PsParams($Params) {
    $parts = foreach ($k in $Params.Keys) {
        $v = $Params[$k]
        if ($v -is [bool]) { if ($v) { "-$k" } }
        elseif ($v -is [array]) { "-$k " + (@($v | ForEach-Object { Format-PsLiteral $_ }) -join ', ') }
        else { "-$k " + (Format-PsLiteral $v) }
    }
    return (@($parts) -join ' ')
}

function Format-StepCommand($Step) {
    $cmd = "& (Join-Path `$Root '$($Step.Script)')"
    $paramText = Format-PsParams $Step.Params
    if ($paramText) { $cmd += " $paramText" }
    return $cmd
}

function ConvertTo-RunnerScript($Steps, [string]$Title, [string]$LogFile, [string]$ScriptRoot) {
    $lines = @(
        "# Generated by LeanWinGui on $((Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))."
        '# Exactly what the GUI runs. To re-run by hand, from an admin PowerShell:'
        '#   powershell -NoProfile -ExecutionPolicy Bypass -File <this file>'
        '$ErrorActionPreference = ''Continue'''
        '$Root = ' + (Format-PsLiteral $ScriptRoot)
        '$Log  = ' + (Format-PsLiteral $LogFile)
        'try { $Host.UI.RawUI.WindowTitle = ' + (Format-PsLiteral "LeanWin: $Title") + ' } catch { }'
        'Start-Transcript -Path $Log -Append | Out-Null'
        '$failed = 0; $done = 0   # $warnings is created by -WarningVariable'
        ''
    )
    $i = 0
    foreach ($s in $Steps) {
        $i++
        $cmd = Format-StepCommand $s
        $lines += @(
            "# --- Step ${i}: $($s.Title)"
            'Write-Host ""; Write-Host ' + (Format-PsLiteral "=== [$i/$(@($Steps).Count)] $($s.Title)") + ' -ForegroundColor Cyan'
            'Write-Host ' + (Format-PsLiteral "PS> $cmd") + ' -ForegroundColor DarkCyan'
            "try { $cmd -WarningVariable +warnings; `$done++ }"
            'catch { $failed++; Write-Host "FAILED: $($_.Exception.Message)" -ForegroundColor Red }'
            ''
        )
    }
    $lines += @(
        'Write-Host ""'
        '$warnCount = if ($warnings) { $warnings.Count } else { 0 }'
        'Write-Host ("=== Done: {0} step(s) OK, {1} failed, {2} warning(s)." -f $done, $failed, $warnCount) -ForegroundColor $(if ($failed) { ''Red'' } elseif ($warnCount) { ''Yellow'' } else { ''Green'' })'
        'Write-Host "Log: $Log"'
        'Stop-Transcript | Out-Null'
        'Read-Host "Press Enter to close this window" | Out-Null'
        'exit $(if ($failed) { 1 } elseif ($warnCount) { 2 } else { 0 })'
    )
    return ($lines -join "`r`n") + "`r`n"
}

# Default tick: saved choice, else applied -> ticked, optional -> unticked, core -> ticked.
function Get-InitialSelected($Row, [hashtable]$Saved) {
    # Apps outside the lists: unticked, unless removed earlier with -Name.
    if ($Row.Group -in 'extra', 'protected') { return [bool]$Row.Applied }
    $id = "$($Row.Script)|$($Row.Key)"
    if ($Saved.ContainsKey($id)) { return [bool]$Saved[$id] }
    if ($Row.Applied) { return $true }
    if ($Row.Optional) { return $Row.Status -eq 'OK' }   # already in place (e.g. set by hand): show it ticked
    if ($Row.Status -eq 'skipped') { return $false }
    return $true
}

# Power options when nothing is saved yet: defaults, adjusted to what the backup says was applied.
function Get-InitialPowerOptions($Saved, [string[]]$AppliedKeys, $PowerRows) {
    $opt = [ordered]@{
        EnergySaverPercent = 40; HibernateMinutes = 60; Epp = 75
        KeepTurbo = $false; HibernateOnLid = $false; DisconnectedStandby = $false; MaxPerformanceOnAC = $false
        Core = @{}
    }
    foreach ($d in $PowerDefs | Where-Object { $_.Group -eq 'core' }) { $opt.Core[$d.Key] = $true }
    $applied = @($AppliedKeys)
    if ($applied -contains 'EppDC')        { $opt.KeepTurbo = $true }
    if ($applied -contains 'LidHibernate') { $opt.HibernateOnLid = $true }
    if ($applied -contains 'NetStandby')   { $opt.DisconnectedStandby = $true }
    if ($applied -contains 'GraphicsAC' -or $applied -contains 'TurboAC') { $opt.MaxPerformanceOnAC = $true }
    foreach ($r in @($PowerRows)) {
        if (-not $r.Expected) { continue }
        switch ($r.Key) {
            'EnergySaver'   { $opt.EnergySaverPercent = [int]$r.Expected }
            'HibernateIdle' { $opt.HibernateMinutes = [math]::Max(1, [int]([int]$r.Expected / 60)) }
            'EppDC'         { $opt.Epp = [int]$r.Expected }
        }
    }
    if ($Saved) {
        foreach ($n in 'EnergySaverPercent', 'HibernateMinutes', 'Epp') { if ($null -ne $Saved.$n) { $opt[$n] = [int]$Saved.$n } }
        foreach ($n in 'KeepTurbo', 'HibernateOnLid', 'DisconnectedStandby', 'MaxPerformanceOnAC') { if ($null -ne $Saved.$n) { $opt[$n] = [bool]$Saved.$n } }
        if ($Saved.Core) { foreach ($p in $Saved.Core.PSObject.Properties) { $opt.Core[$p.Name] = [bool]$p.Value } }
    }
    return [pscustomobject]$opt
}

# ===========================================================================
# Everything below needs Windows and WPF.
# ===========================================================================
# --- administrator + STA -----------------------------------------------------
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)
$isSta = [Threading.Thread]::CurrentThread.ApartmentState -eq 'STA'
$argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-WindowStyle', 'Hidden', '-File', "`"$PSCommandPath`"")
if (-not $isAdmin -or -not $isSta) {
    if ($isAdmin) { Start-Process powershell.exe -ArgumentList $argList }
    else { Start-Process powershell.exe -ArgumentList $argList -Verb RunAs }
    return
}

$missing = @(@($ScriptFiles.Values) + 'LeanWinGui.xaml', 'LeanWinGui.en.psd1', 'LeanWinGui.ru.psd1' | Where-Object { -not (Test-Path (Join-Path $Root $_)) })
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
if ($missing.Count) {
    [System.Windows.MessageBox]::Show("Not found next to LeanWinGui.ps1:`n$($missing -join "`n")`n`nPut all the scripts in one folder.", 'LeanWin', 'OK', 'Error') | Out-Null
    return
}

# Language: the saved choice, else Russian on a Russian Windows, else English.
$saved = $null
if (Test-Path $SettingsFile) { try { $saved = Get-Content $SettingsFile -Raw | ConvertFrom-Json } catch { } }
$script:Language = if ($saved.Language -in 'en', 'ru') { $saved.Language } elseif ((Get-UICulture).TwoLetterISOLanguageName -eq 'ru') { 'ru' } else { 'en' }
$script:UiText = Import-PowerShellDataFile (Join-Path $Root "LeanWinGui.$script:Language.psd1")
foreach ($d in $DataDir, $RunsDir, $LogsDir) { New-Item -ItemType Directory -Path $d -Force | Out-Null }

# HKCU tweaks go to the GUI account's profile; warn if it is not the logged-on user.
$sessionUser = (Get-CimInstance Win32_ComputerSystem -ErrorAction SilentlyContinue).UserName
$runAsUser = [Security.Principal.WindowsIdentity]::GetCurrent().Name
$UserWarning = if ($sessionUser -and $sessionUser -ne $runAsUser) {
    T 'HdrUserWarning' $runAsUser $sessionUser
} else { '' }

# --- view-model classes --------------------------------------------------------
if (-not ('LeanWin.TweakItem' -as [type])) {
    Add-Type -Language CSharp -TypeDefinition @'
using System.ComponentModel;
namespace LeanWin {
    public class TweakItem : INotifyPropertyChanged {
        public static System.Collections.Hashtable Text;   // UI strings, set from LeanWinGui.ps1
        static string T(string key) { return (string)Text[key]; }
        public event PropertyChangedEventHandler PropertyChanged;
        void Raise(string name) { PropertyChangedEventHandler h = PropertyChanged; if (h != null) h(this, new PropertyChangedEventArgs(name)); }
        public string Script { get; set; }
        public string Key { get; set; }
        public string Item { get; set; }
        public string Note { get; set; }
        public bool Optional { get; set; }
        public bool Applied { get; set; }
        public string Now { get; set; }
        public string Expected { get; set; }
        public string Status { get; set; }
        public string PackageFamilyName { get; set; }
        public string Group { get; set; }
        public bool CanSelect { get { return Status != "protected"; } }
        bool selected;
        public bool Selected {
            get { return selected; }
            set { if (selected != value) { selected = value; Raise("Selected"); Raise("ActionKind"); Raise("ActionText"); } }
        }
        public string OptionalText {
            get {
                if (Group == "extra") return T("OptExtra");
                if (Group == "protected") return "";
                return Optional ? T("OptOptional") : "";
            }
        }
        public string StatusText {
            get {
                switch (Status) {
                    case "OK": return T(Script == "Apps" ? "StRemoved" : "StOK");
                    case "DIFFERENT": return T(Script == "Apps" ? "StBack" : "StDifferent");
                    case "absent": return T("StAbsent");
                    case "present": return T("StPresent");
                    case "skipped": return T("StSkipped");
                    case "protected": return T("StProtected");
                    default: return Status;
                }
            }
        }
        public string ActionKind {
            get {
                if (Selected) {
                    if (Status == "DIFFERENT" || Status == "present") return "apply";
                    return "none";
                }
                if (Applied) return Script == "Apps" ? "store" : "revert";
                return "none";
            }
        }
        public string ActionText {
            get {
                switch (ActionKind) {
                    case "apply": return T(Script == "Apps" ? "ActRemove" : "ActApply");
                    case "revert": return T("ActRevert");
                    case "store": return T("ActStore");
                    default: return Selected ? "" : T("ActOff");
                }
            }
        }
    }
}
'@
}
[LeanWin.TweakItem]::Text = $script:UiText

# --- window ----------------------------------------------------------------------
# {T:Key} in the XAML is replaced with the text before parsing.
$xamlPath = Join-Path $Root 'LeanWinGui.xaml'
$xamlText = [System.IO.File]::ReadAllText($xamlPath, [System.Text.Encoding]::UTF8)
$xamlText = [regex]::Replace($xamlText, '\{T:(\w+)\}', { param($m) [Security.SecurityElement]::Escape($script:UiText[$m.Groups[1].Value]) })
$Win = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader ([xml]$xamlText)))
$ui = @{}
foreach ($m in [regex]::Matches($xamlText, 'x:Name="([^"]+)"')) { $ui[$m.Groups[1].Value] = $Win.FindName($m.Groups[1].Value) }

$Collections = @{}
foreach ($s in $ListScripts) {
    $Collections[$s] = New-Object 'System.Collections.ObjectModel.ObservableCollection[object]'
    $ui["Grid$s"].ItemsSource = $Collections[$s]
}
$BgApps = New-Object 'System.Collections.ObjectModel.ObservableCollection[object]'
$ui.ListBgApps.ItemsSource = $BgApps

# --- session state ------------------------------------------------------------------
$script:State      = $null      # parsed gui-state.json
$script:Selection  = @{}        # "Script|Key" -> bool
$script:BgDesired  = $null      # PFNs ticked for background exceptions; $null = not chosen yet
$script:InvalidInputs = @()     # power fields with invalid numbers
$script:Proc       = $null
$script:ProcKind   = $null      # 'state' or 'run'
$script:LastLog    = $null
$script:Loading    = $false     # suppress preview updates while filling controls
$script:AppItems   = New-Object System.Collections.Generic.List[object]   # all Apps rows; the grid shows a part
$GroupOrder        = [System.Collections.Generic.List[string]]@('', 'core', 'optional', 'extra', 'protected')

# Apps grid: script lists always; other apps only with "show all". Apps removed earlier
# with -Name stay visible so they can be reinstalled from Store.
function Update-AppsVisibility {
    $all = [bool]$ui.ChkAllApps.IsChecked
    $was = $script:Loading; $script:Loading = $true
    try {
        $Collections.Apps.Clear()
        foreach ($it in $script:AppItems) {
            $other = $it.Group -in 'extra', 'protected'
            if (-not $other -or $all -or $it.Applied) { $Collections.Apps.Add($it) }
            elseif ($it.Selected) { $it.Selected = $false }   # hidden rows are never removed
        }
    } finally { $script:Loading = $was }
}

function Save-GuiSettings {
    try {
        # Before the state is loaded the controls are empty: keep the saved values, only the language changes.
        $o = if ($script:State) {
            [pscustomobject]@{
                Selected       = [pscustomobject]$script:Selection
                Power          = Get-PowerOptionsFromUi
                BackgroundApps = @($script:BgDesired)
                SnapshotBefore = [bool]$ui.ChkSnapshot.IsChecked
                CheckCpu       = $ui.CheckCpu.Text
            }
        } elseif ($saved) { $saved } else { [pscustomobject]@{} }
        $o | Add-Member -Force -NotePropertyName Language -NotePropertyValue $script:Language
        $o | ConvertTo-Json -Depth 5 | Set-Content -Path $SettingsFile -Encoding UTF8
    } catch { }
}

if ($saved) {
    if ($saved.Selected) { foreach ($p in $saved.Selected.PSObject.Properties) { $script:Selection[$p.Name] = [bool]$p.Value } }
    if ($null -ne $saved.BackgroundApps) { $script:BgDesired = @($saved.BackgroundApps) }   # an empty list is a choice too
    if ($null -ne $saved.SnapshotBefore) { $ui.ChkSnapshot.IsChecked = [bool]$saved.SnapshotBefore }
    if ($saved.CheckCpu) { $ui.CheckCpu.Text = [string]$saved.CheckCpu }
}

function Set-Status([string]$Text) { $ui.TxtStatus.Text = $Text }

function Set-Busy([bool]$Busy) {
    foreach ($n in 'BtnApply', 'BtnPreview', 'BtnRefresh', 'BtnSnapSave', 'BtnSnapCompare', 'BtnSnapRestore',
                   'BtnSnapRemove', 'BtnCheckRun', 'CmbLang') { $ui[$n].IsEnabled = -not $Busy }
}

function Get-IntBox($Box, [int]$Min, [int]$Max, [int]$Default, [string]$Name) {
    $v = 0
    if ([int]::TryParse($Box.Text, [ref]$v) -and $v -ge $Min -and $v -le $Max) { $Box.ClearValue([System.Windows.Controls.Control]::BorderBrushProperty); return $v }
    $Box.BorderBrush = [System.Windows.Media.Brushes]::OrangeRed
    if ($Name) { $script:InvalidInputs += "$Name ($Min-$Max)" }
    return $Default
}

$PowerBoxes = [ordered]@{
    EnergySaver = 'PwEnergySaver'; PcieAspm = 'PwPcieAspm'; UsbSuspend = 'PwUsbSuspend'; WifiPower = 'PwWifiPower'
    GraphicsDC = 'PwGraphicsDC'; WakeTimers = 'PwWakeTimers'; MaintenanceWake = 'PwMaintenanceWake'; HibernateIdle = 'PwHibernateIdle'
}

function Get-PowerOptionsFromUi {
    $script:InvalidInputs = @()
    $core = @{}
    foreach ($k in $PowerBoxes.Keys) { $core[$k] = [bool]$ui[$PowerBoxes[$k]].IsChecked }
    [pscustomobject]@{
        EnergySaverPercent  = Get-IntBox $ui.PwEnergySaverValue 0 100 40 'Energy Saver %'
        HibernateMinutes    = Get-IntBox $ui.PwHibernateValue 1 1440 60 (T 'InputHibernate')
        Epp                 = Get-IntBox $ui.PwEppValue 0 100 75 'EPP'
        KeepTurbo           = [bool]$ui.PwTurboKeep.IsChecked
        HibernateOnLid      = [bool]$ui.PwLidHibernate.IsChecked
        DisconnectedStandby = [bool]$ui.PwNetStandby.IsChecked
        MaxPerformanceOnAC  = [bool]$ui.PwMaxPerfAC.IsChecked
        Core                = $core
    }
}

function Set-PowerOptionsToUi($Opt) {
    $script:Loading = $true
    try {
        foreach ($k in $PowerBoxes.Keys) { $ui[$PowerBoxes[$k]].IsChecked = [bool]$Opt.Core[$k] }
        $ui.PwEnergySaverValue.Text = [string]$Opt.EnergySaverPercent
        $ui.PwHibernateValue.Text   = [string]$Opt.HibernateMinutes
        $ui.PwEppValue.Text         = [string]$Opt.Epp
        $ui.PwTurboKeep.IsChecked   = [bool]$Opt.KeepTurbo
        $ui.PwTurboOff.IsChecked    = -not [bool]$Opt.KeepTurbo
        $ui.PwLidHibernate.IsChecked = [bool]$Opt.HibernateOnLid
        $ui.PwNetStandby.IsChecked  = [bool]$Opt.DisconnectedStandby
        $ui.PwMaxPerfAC.IsChecked   = [bool]$Opt.MaxPerformanceOnAC
    } finally { $script:Loading = $false }
}

function Get-PowerContext {
    if (-not $script:State) { return $null }
    $now = @{}
    foreach ($p in @($script:State.PowerNow)) { if ($p) { $now[[string]$p.Key] = $p.Value } }
    $appliedKeys = @(@($script:State.Tweaks) | Where-Object { $_ -and $_.Script -eq 'Power' } | ForEach-Object { [string]$_.Key })
    @{ Opt = (Get-PowerOptionsFromUi); Now = $now; AppliedKeys = $appliedKeys; HibernateFull = ($script:State.Hibernate -eq 'full') }
}

function Get-BgContext {
    $cur = @()
    $inBackup = $false
    if ($script:State -and $script:State.BackgroundApps) {
        $cur = @($script:State.BackgroundApps.Allowed | Where-Object { $_ })
        $inBackup = [bool]$script:State.BackgroundApps.InBackup
    }
    @{ Desired = @($script:BgDesired); Current = $cur; InBackup = $inBackup }
}

function Get-CurrentPlan([bool]$DryRun) {
    if (-not $script:State) { return ,@() }
    $items = @{}
    foreach ($s in $ListScripts) { $items[$s] = @($Collections[$s]) }
    $plan = ConvertTo-RunPlan $items (Get-PowerContext) (Get-BgContext) $DryRun ([bool]$ui.ChkSnapshot.IsChecked)
    return ,$plan
}

# Preview/Apply refuse to run while a power field holds an invalid number.
function Test-PowerInputs {
    $null = Get-PowerOptionsFromUi
    if (-not $script:InvalidInputs.Count) { return $true }
    Set-Status (T 'StatusFixPower' ($script:InvalidInputs -join ', '))
    return $false
}

function Update-Summaries {
    foreach ($s in $ListScripts) {
        $items = @($Collections[$s])
        $relevant = @($items | Where-Object { $_.Selected -and $_.Status -in 'OK', 'DIFFERENT', 'present' })
        $ok = @($relevant | Where-Object { $_.Status -eq 'OK' }).Count
        $apply = @($items | Where-Object { $_.ActionKind -eq 'apply' }).Count
        $revert = @($items | Where-Object { $_.ActionKind -eq 'revert' }).Count
        $text = T 'SumPlaced' $ok $relevant.Count
        if ($apply)  { $text += T 'SumApply' $apply }
        if ($revert) { $text += T 'SumRevert' $revert }
        if ($s -eq 'Apps') { $store = @($items | Where-Object { $_.ActionKind -eq 'store' }).Count; if ($store) { $text += T 'SumStore' $store } }
        $ui["Sum$s"].Text = $text
    }
}

function Update-Preview {
    if ($script:Loading -or -not $script:State) { return }
    $ui.TxtPlanSummary.ClearValue([System.Windows.Controls.TextBlock]::ForegroundProperty)
    Update-Summaries
    $ui.BgPanel.IsEnabled = @($Collections.Policies | Where-Object { $_.Key -eq $BgPolicyKey -and $_.Selected }).Count -gt 0
    if (-not $ui.BgPanel.IsEnabled) { $ui.BgPanel.IsExpanded = $false }
    $ctx = Get-PowerContext
    $pd = Get-PowerDiff $ctx.Opt $ctx.Now $ctx.AppliedKeys $ctx.HibernateFull
    $ui.GridPower.ItemsSource = $pd.Rows
    $plan = Get-CurrentPlan $false
    $work = @($plan | Where-Object { $_.Script -ne $ScriptFiles.Snapshot })
    if ($work.Count) {
        $ui.TxtPlanSummary.Text = T 'PlanSteps' $work.Count
        $ui.TxtCommands.Text = (@($plan | ForEach-Object { "# $($_.Title)`r`n" + (Format-StepCommand $_) }) -join "`r`n")
    } else {
        $ui.TxtPlanSummary.Text = T 'PlanNothing'
        $ui.TxtCommands.Text = ''
    }
}

function Add-ItemHandler($Item) {
    $Item.add_PropertyChanged({
        param($sender, $e)
        if ($e.PropertyName -ne 'Selected') { return }
        if ($sender.Group -notin 'extra', 'protected') { $script:Selection["$($sender.Script)|$($sender.Key)"] = [bool]$sender.Selected }
        Update-Preview
    })
}

function Import-State {
    if (-not (Test-Path $StateFile)) { throw (T 'StatusNoState') }
    $st = Get-Content $StateFile -Raw | ConvertFrom-Json
    $first = -not $script:State   # later refreshes keep the power options the user set
    $script:State = $st
    $script:Loading = $true
    try {
        foreach ($s in $ListScripts) {
            $Collections[$s].Clear()
            $rows = @(@($st.Tweaks) | Where-Object { $_ -and $_.Script -eq $s })
            if ($s -eq 'Apps') { $script:AppItems.Clear() }
            foreach ($r in ($rows | Sort-Object @{ e = { [bool]$_.Optional } }, @{ e = { $GroupOrder.IndexOf([string]$_.Group) } }, Item)) {
                $it = New-Object LeanWin.TweakItem
                $it.Script = $s; $it.Key = $r.Key; $it.Item = $r.Item; $it.Note = $r.Note
                $it.Optional = [bool]$r.Optional; $it.Applied = [bool]$r.Applied
                $it.Now = [string]$r.Now; $it.Expected = [string]$r.Expected; $it.Status = [string]$r.Status
                $it.PackageFamilyName = [string]$r.PackageFamilyName
                $it.Group = [string]$r.Group
                $it.Selected = Get-InitialSelected $r $script:Selection
                Add-ItemHandler $it
                if ($s -eq 'Apps') { $script:AppItems.Add($it) } else { $Collections[$s].Add($it) }
            }
        }
        Update-AppsVisibility
    } finally { $script:Loading = $false }
    if ($first) {
        # Power options: saved ones win; otherwise derived from what the backup shows.
        $powerRows = @(@($st.Tweaks) | Where-Object { $_ -and $_.Script -eq 'Power' })
        Set-PowerOptionsToUi (Get-InitialPowerOptions $(if ($saved) { $saved.Power } else { $null }) @($powerRows | ForEach-Object Key) $powerRows)
    }
    if ($null -eq $script:BgDesired) { $script:BgDesired = @($st.BackgroundApps.Allowed | Where-Object { $_ }) }

    if ($st.Hibernate -ne 'full') {
        $ui.PwHibernateHint.Text = T 'HibHint' $st.Hibernate
        $ui.PwHibernateHint.Visibility = 'Visible'
    } else { $ui.PwHibernateHint.Visibility = 'Collapsed' }

    $sys = $st.System
    $ui.TxtSystem.Text = (T 'HdrSystem' $sys.Product $sys.Version $sys.Build $sys.Model) + $(if ($sys.Insider) { ' · Insider' } else { '' })
    $ui.TxtPowerMode.Text = if ($st.PowerMode) { T 'HdrPowerMode' $st.PowerMode.Battery $st.PowerMode.PluggedIn } else { '' }
    $ui.TxtUpdated.Text = (T 'HdrUpdated' (Get-Date).ToString('HH:mm:ss')) + $UserWarning
    Import-Snapshots
    Update-Preview
}

function Import-Snapshots {
    $dir = Join-Path $DataDir 'Snapshots'
    $points = @(Get-ComputerRestorePoint -ErrorAction SilentlyContinue | ForEach-Object Description)
    $rows = foreach ($d in @(Get-ChildItem $dir -Directory -ErrorAction SilentlyContinue | Where-Object { Test-Path (Join-Path $_.FullName 'services.csv') })) {
        $info = $null
        try { $info = Get-Content (Join-Path $d.FullName 'info.json') -Raw | ConvertFrom-Json } catch { }
        # Date from info.json, else folder creation time.
        $when = $d.CreationTime
        if ($info -and $info.Date) { try { $when = [datetime]$info.Date } catch { } }
        [pscustomobject]@{
            Name  = $d.Name
            When  = $when
            Date  = $when.ToString('yyyy-MM-dd HH:mm')
            Label = $(if ($info) { [string]$info.Label } else { '' })
            Build = $(if ($info) { [string]$info.Build } else { '' })
            RestorePoint = $(if ($points -contains "LeanWin $($d.Name)") { T 'RpYes' } else { '—' })
        }
    }
    $ui.GridSnapshots.ItemsSource = @($rows | Sort-Object When -Descending)   # newest first
}

function Start-StateRefresh {
    if ($script:Proc -and -not $script:Proc.HasExited) { return }
    Remove-Item $StateFile -ErrorAction SilentlyContinue
    $check = Join-Path $Root $ScriptFiles.Check
    $script:Proc = Start-Process powershell.exe -WindowStyle Hidden -PassThru -ArgumentList @(
        '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$check`"", '-StateJson', "`"$StateFile`"")
    $null = $script:Proc.Handle   # keeps ExitCode readable after exit
    $script:ProcKind = 'state'
    Set-Busy $true
    Set-Status (T 'StatusReading')
}

# -ChangesState: the run changes tweaks, so state is re-read after it. Otherwise only the
# snapshot list is refreshed.
function Start-Runner($Steps, [string]$Title, [switch]$ChangesState) {
    if ($script:Proc -and -not $script:Proc.HasExited) { Set-Status (T 'StatusWait'); return }
    $steps = @($Steps)
    if (-not $steps.Count) { Set-Status (T 'StatusNothingToRun'); return }
    $ts = Get-Date -Format 'yyyyMMdd-HHmmss'
    $runner = Join-Path $RunsDir "run-$ts.ps1"
    $log = Join-Path $LogsDir "run-$ts.log"
    $text = ConvertTo-RunnerScript $steps $Title $log $Root
    [System.IO.File]::WriteAllText($runner, $text, (New-Object System.Text.UTF8Encoding $true))
    $script:Proc = Start-Process powershell.exe -PassThru -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$runner`"")
    $null = $script:Proc.Handle
    $script:ProcKind = if ($ChangesState) { 'run' } else { 'readonly' }
    $script:LastLog = $log
    Save-GuiSettings
    Set-Busy $true
    Set-Status (T 'StatusRunning' $Title $runner)
}

# --- timer: polls the running process ------------------------------------------------
$Timer = New-Object System.Windows.Threading.DispatcherTimer
$Timer.Interval = [TimeSpan]::FromMilliseconds(700)
$Timer.Add_Tick({
    if (-not $script:Proc -or -not $script:Proc.HasExited) { return }
    $kind = $script:ProcKind
    $code = $script:Proc.ExitCode
    $script:Proc = $null; $script:ProcKind = $null
    Set-Busy $false
    if ($kind -eq 'state') {
        try { Import-State; Set-Status (T 'StatusReady') }
        catch {
            # Short note next to Apply, where it is seen, details in the status line.
            # With no state, Preview and Apply have nothing to run.
            $script:State = $null
            Set-Status (T 'StatusStateError' $_.Exception.Message)
            $ui.TxtPlanSummary.Text = T 'PlanStateError'
            $ui.TxtPlanSummary.Foreground = [System.Windows.Media.Brushes]::OrangeRed
            $ui.TxtCommands.Text = ''
        }
    } else {
        $res = switch ($code) { 0 { T 'ResOk' } 2 { T 'ResWarn' } default { T 'ResError' $code } }
        Set-Status (T 'StatusFinished' $res $script:LastLog)
        if ($kind -eq 'run') { Start-StateRefresh } else { Import-Snapshots }
    }
})
$Timer.Start()

# --- events ------------------------------------------------------------------------------
$ui.BtnRefresh.Add_Click({ Start-StateRefresh })
$ui.BtnDataFolder.Add_Click({ Start-Process explorer.exe $DataDir })
$ui.CmbLang.SelectedIndex = [int]($script:Language -eq 'ru')
$ui.CmbLang.Add_SelectionChanged({
    # Reopen the GUI in the chosen language; closing saves ticks and the language first.
    $script:Language = @('en', 'ru')[$ui.CmbLang.SelectedIndex]
    $Win.Close()
    Start-Process powershell.exe -ArgumentList $argList
})
$ui.BtnLastLog.Add_Click({
    $last = if ($script:LastLog -and (Test-Path $script:LastLog)) { $script:LastLog } else {
        Get-ChildItem $LogsDir -Filter 'run-*.log' -ErrorAction SilentlyContinue | Sort-Object Name | Select-Object -Last 1 -ExpandProperty FullName }
    if ($last) { Start-Process notepad.exe "`"$last`"" } else { Set-Status (T 'StatusNoLogs') }
})

# Rows ticked or unticked after choosing a filter stay until the filter changes again.
function Set-GridFilter([string]$Name) {
    $mode = $ui["Filter$Name"].SelectedIndex
    $text = $ui["Find$Name"].Text.Trim()
    $view = [System.Windows.Data.CollectionViewSource]::GetDefaultView($Collections[$Name])
    $view.Filter = if ($mode -or $text) {
        [Predicate[object]]{ param($i)
            ($mode -ne 1 -or $i.Selected) -and ($mode -ne 2 -or -not $i.Selected) -and
            (-not $text -or "$($i.Item) $($i.Note)".IndexOf($text, [StringComparison]::OrdinalIgnoreCase) -ge 0)
        }.GetNewClosure()
    } else { $null }
}

# One preview update for the whole list instead of one per row.
function Set-ListSelection([string]$Name, [bool]$Core) {
    $script:Loading = $true
    try { foreach ($it in $Collections[$Name]) { $it.Selected = $Core -and -not $it.Optional -and $it.Status -ne 'skipped' } }
    finally { $script:Loading = $false }
    Update-Preview
    Set-GridFilter $Name
}
foreach ($s in $ListScripts) {
    $ui["BtnAll$s"].Add_Click({ Set-ListSelection ($this.Name -replace '^BtnAll') $true })
    $ui["BtnNone$s"].Add_Click({ Set-ListSelection ($this.Name -replace '^BtnNone') $false })
    $ui["Filter$s"].Add_SelectionChanged({ Set-GridFilter ($this.Name -replace '^Filter') })
    $ui["Find$s"].Add_TextChanged({ Set-GridFilter ($this.Name -replace '^Find') })
}

foreach ($n in @($PowerBoxes.Values) + @('PwTurboOff', 'PwTurboKeep', 'PwLidHibernate', 'PwNetStandby', 'PwMaxPerfAC')) {
    $ui[$n].Add_Checked({ Update-Preview })
    $ui[$n].Add_Unchecked({ Update-Preview })
}
foreach ($n in 'PwEnergySaverValue', 'PwHibernateValue', 'PwEppValue') { $ui[$n].Add_TextChanged({ Update-Preview }) }
$ui.ChkSnapshot.Add_Checked({ Update-Preview })
$ui.ChkSnapshot.Add_Unchecked({ Update-Preview })

# Item = shown text, Key = package family name.
function Add-BgApp([string]$Label, [string]$Pfn, [bool]$Selected) {
    $a = New-Object LeanWin.TweakItem
    $a.Item = $Label; $a.Key = $Pfn; $a.Selected = $Selected
    $a.add_PropertyChanged({
        param($sender, $e)
        if ($e.PropertyName -ne 'Selected') { return }
        $script:BgDesired = @($BgApps | Where-Object { $_.Selected } | ForEach-Object Key); Update-Preview
    })
    $BgApps.Add($a)
}

$ui.BgPanel.Add_Expanded({
    $BgApps.Clear()
    $pkgs = @(Get-AppxPackage -ErrorAction SilentlyContinue |
        Where-Object { -not $_.IsFramework -and -not $_.IsResourcePackage -and "$($_.SignatureKind)" -eq 'Store' } |
        Sort-Object Name -Unique)
    $known = @($script:BgDesired)
    foreach ($p in $pkgs) { Add-BgApp "$($p.Name)   ($($p.PackageFamilyName))" $p.PackageFamilyName ($known -contains $p.PackageFamilyName) }
    # Exceptions that are no longer installed stay in the list, so they can be unticked.
    foreach ($pfn in $known | Where-Object { $pkgs.PackageFamilyName -notcontains $_ }) { Add-BgApp (T 'BgNotInstalled' $pfn) $pfn $true }
    Set-Status (T 'StatusBgApps' $pkgs.Count)
})

$ui.ChkAllApps.Add_Checked({ Update-AppsVisibility; Update-Preview })
$ui.ChkAllApps.Add_Unchecked({ Update-AppsVisibility; Update-Preview })

$ui.BtnStoreApp.Add_Click({
    $it = $ui.GridApps.SelectedItem
    if (-not $it) { Set-Status (T 'StatusSelectApp'); return }
    $uri = if ($it.PackageFamilyName) { "ms-windows-store://pdp/?PFN=$($it.PackageFamilyName)" } else { "ms-windows-store://search/?query=$([uri]::EscapeDataString($it.Item))" }
    Start-Process $uri
})

$ui.BtnPreview.Add_Click({
    if (-not (Test-PowerInputs)) { return }
    $plan = Get-CurrentPlan $true
    if (-not @($plan).Count) { Set-Status (T 'StatusNothingToApply'); return }
    Start-Runner $plan (T 'RunPreview')
})

$ui.BtnApply.Add_Click({
    if (-not (Test-PowerInputs)) { return }
    $plan = Get-CurrentPlan $false
    if (-not @($plan | Where-Object { $_.Script -ne $ScriptFiles.Snapshot }).Count) { Set-Status (T 'StatusNothingToApply'); return }
    if (@($plan | Where-Object { $_.Script -eq $ScriptFiles.Apps }).Count) {
        $names = @($Collections.Apps | Where-Object { $_.ActionKind -eq 'apply' } | ForEach-Object Item)
        $r = [System.Windows.MessageBox]::Show((T 'MsgRemoveApps' ($names -join "`n")), 'LeanWin', 'YesNo', 'Warning')
        if ($r -ne 'Yes') { return }
    }
    Start-Runner $plan (T 'RunApply') -ChangesState
})

function Get-SelectedSnapshots { @($ui.GridSnapshots.SelectedItems | ForEach-Object Name) }

$ui.BtnSnapSave.Add_Click({
    $p = [ordered]@{}; if ($ui.SnapLabel.Text.Trim()) { $p.Label = $ui.SnapLabel.Text.Trim() }
    Start-Runner @(New-Step (T 'RunSnapshot') $ScriptFiles.Snapshot $p) (T 'RunSnapshot')
})
$ui.BtnSnapCompare.Add_Click({
    $sel = Get-SelectedSnapshots
    if ($sel.Count -lt 1 -or $sel.Count -gt 2) { Set-Status (T 'StatusSelectCompare'); return }
    $sorted = @($sel | Sort-Object)
    $p = [ordered]@{ Mode = 'Compare'; Before = $sorted[0] }
    if ($sorted.Count -eq 2) { $p.After = $sorted[1] }
    Start-Runner @(New-Step (T 'RunCompare') $ScriptFiles.Snapshot $p) (T 'RunCompare')
})
$ui.BtnSnapRestore.Add_Click({
    $sel = Get-SelectedSnapshots
    if ($sel.Count -ne 1) { Set-Status (T 'StatusSelectRestore'); return }
    $p = [ordered]@{ Mode = 'Restore'; Snapshot = $sel[0] }
    if ($ui.SnapDryRun.IsChecked) { $p.DryRun = $true }
    else {
        $r = [System.Windows.MessageBox]::Show((T 'MsgRestore' $sel[0]), 'LeanWin', 'YesNo', 'Question')
        if ($r -ne 'Yes') { return }
    }
    Start-Runner @(New-Step (T 'RunRestore') $ScriptFiles.Snapshot $p) (T 'RunRestore') -ChangesState:(-not $p.Contains('DryRun'))
})
$ui.BtnSnapRemove.Add_Click({
    $sel = Get-SelectedSnapshots
    if (-not $sel.Count) { Set-Status (T 'StatusSelectRemove'); return }
    $r = [System.Windows.MessageBox]::Show((T 'MsgRemoveSnapshots' ($sel -join "`n")), 'LeanWin', 'YesNo', 'Warning')
    if ($r -ne 'Yes') { return }
    $steps = @($sel | ForEach-Object { New-Step (T 'StepRemove' $_) $ScriptFiles.Snapshot ([ordered]@{ Mode = 'Remove'; Snapshot = $_; Force = $true }) })
    Start-Runner $steps (T 'RunRemove')
})

$ui.BtnCheckRun.Add_Click({
    $p = [ordered]@{ CpuSeconds = (Get-IntBox $ui.CheckCpu 0 600 30) }
    if ($ui.CheckReports.IsChecked) { $p.Reports = $true }
    Start-Runner @(New-Step (T 'RunCheck') $ScriptFiles.Check $p) (T 'RunCheck')
})

$Win.Add_ContentRendered({ Start-StateRefresh })
$Win.Add_Closing({ Save-GuiSettings; $Timer.Stop() })
[void]$Win.ShowDialog()
