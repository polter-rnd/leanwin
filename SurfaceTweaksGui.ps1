#Requires -Version 5.1
<#
.SYNOPSIS
    Graphical front end for the SurfaceTweaks scripts (Surface Pro 5, Windows 11).

.DESCRIPTION
    The GUI never changes the system itself. It:
      1. reads the current state with SurfaceCheck.ps1 -StateJson (hidden process);
      2. turns the ticks and options into ordinary command lines of the existing scripts;
      3. writes them to %ProgramData%\SurfaceTweaks\runs\run-<timestamp>.ps1 and runs that file
         in a visible PowerShell window, logged to %ProgramData%\SurfaceTweaks\logs\run-<timestamp>.log.
    The run file can be opened and re-run by hand; it is exactly what the GUI did.

    A tick means "this item should be in the tweaked state". Unticking an item the script has
    already changed reverts just that item (-Undo -Only). Removed apps cannot be reverted by
    script; the Apps tab opens their Store page instead.

    Start it with SurfaceTweaks.cmd (double-click), or:
      powershell -NoProfile -ExecutionPolicy Bypass -STA -File .\SurfaceTweaksGui.ps1
    It asks for administrator rights itself. Keep it in the same folder as the scripts.

    Saved in UTF-8 with BOM: Windows PowerShell 5.1 reads files without BOM as ANSI.
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$Root         = $PSScriptRoot
$DataDir      = Join-Path $env:ProgramData 'SurfaceTweaks'
$RunsDir      = Join-Path $DataDir 'runs'
$LogsDir      = Join-Path $DataDir 'logs'
$SettingsFile = Join-Path $DataDir 'gui-settings.json'
$StateFile    = Join-Path $DataDir 'gui-state.json'

$ScriptFiles = [ordered]@{
    Snapshot = 'SurfaceSnapshot.ps1'
    Check    = 'SurfaceCheck.ps1'
    Services = 'SurfacePro5-Services.ps1'
    Tasks    = 'SurfacePro5-Tasks.ps1'
    Policies = 'SurfacePro5-Policies.ps1'
    Power    = 'SurfacePro5-Power.ps1'
    Apps     = 'SurfacePro5-Apps.ps1'
}
$ListScripts  = @('Services', 'Tasks', 'Policies', 'Apps')
$ScriptTitles = @{ Services = 'Службы'; Tasks = 'Задачи'; Policies = 'Политики'; Power = 'Питание'; Apps = 'Приложения' }
$BgPolicyKey  = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\AppPrivacy\LetAppsRunInBackground'
$BgAllowKey   = $BgPolicyKey + '_ForceAllowTheseApps'

# Power settings as SurfacePro5-Power.ps1 knows them (keys = its -Exclude / -Only names).
# Group: core = applied by default (tick = keep), turbo = Turbo mode choice, option = switch.
$PowerDefs = @(
    [pscustomobject]@{ Key = 'EnergySaver';     Group = 'core';   NeedsHibernate = $false; Label = 'Energy Saver включается автоматически (%)' }
    [pscustomobject]@{ Key = 'PcieAspm';        Group = 'core';   NeedsHibernate = $false; Label = 'PCI Express: максимальная экономия' }
    [pscustomobject]@{ Key = 'UsbSuspend';      Group = 'core';   NeedsHibernate = $false; Label = 'USB: выборочная приостановка' }
    [pscustomobject]@{ Key = 'WifiPower';       Group = 'core';   NeedsHibernate = $false; Label = 'Wi-Fi: максимальная экономия' }
    [pscustomobject]@{ Key = 'GraphicsDC';      Group = 'core';   NeedsHibernate = $false; Label = 'Графика Intel на батарее: Maximum Battery Life' }
    [pscustomobject]@{ Key = 'WakeTimers';      Group = 'core';   NeedsHibernate = $false; Label = 'Таймеры пробуждения на батарее: выкл.' }
    [pscustomobject]@{ Key = 'MaintenanceWake'; Group = 'core';   NeedsHibernate = $false; Label = 'Обслуживание не будит ПК' }
    [pscustomobject]@{ Key = 'HibernateIdle';   Group = 'core';   NeedsHibernate = $true;  Label = 'Гибернация после сна на батарее (с)' }
    [pscustomobject]@{ Key = 'TurboDC';         Group = 'turbo';  NeedsHibernate = $false; Label = 'Turbo на батарее: выключен' }
    [pscustomobject]@{ Key = 'EppDC';           Group = 'turbo';  NeedsHibernate = $false; Label = 'Turbo на батарее оставлен, EPP' }
    [pscustomobject]@{ Key = 'LidHibernate';    Group = 'option'; NeedsHibernate = $true;  Label = 'Закрытие Type Cover на батарее: гибернация' }
    [pscustomobject]@{ Key = 'NetStandby';      Group = 'option'; NeedsHibernate = $false; Label = 'Сеть во сне на батарее: выкл.' }
    [pscustomobject]@{ Key = 'GraphicsAC';      Group = 'option'; NeedsHibernate = $false; Label = 'Графика Intel от сети: Maximum Performance' }
    [pscustomobject]@{ Key = 'TurboAC';         Group = 'option'; NeedsHibernate = $false; Label = 'Turbo от сети: Aggressive' }
)

# ===========================================================================
# Pure logic: selection -> steps -> runner text. No WPF here (unit-testable).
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

# Windows power mode (overlay) is not set by the scripts, only checked: on battery Best power efficiency,
# plugged in Best performance when MaxPerformanceOnAC is on. Returns a warning or ''.
function Get-PowerModeHint($PowerMode, [bool]$MaxPerformanceOnAC) {
    if (-not $PowerMode) { return '' }
    $msgs = @()
    if ($PowerMode.Battery -and $PowerMode.Battery -ne 'Best power efficiency') {
        $msgs += "на батарее сейчас «$($PowerMode.Battery)», нужно «Best power efficiency»"
    }
    if ($MaxPerformanceOnAC -and $PowerMode.PluggedIn -and $PowerMode.PluggedIn -ne 'Best performance') {
        $msgs += "от сети сейчас «$($PowerMode.PluggedIn)», нужно «Best performance»"
    }
    if (-not $msgs.Count) { return '' }
    return 'Режим питания Windows: ' + ($msgs -join '; ') + '. Скрипт его не меняет: Параметры → Система → Питание и батарея → Режим питания.'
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
        $text = switch ($kind) {
            'revert' { 'будет откатано' }
            'off'    { 'не трогаем' }
            'nohib'  { 'пропуск: гибернация не full' }
            'absent' { 'нет в системе' }
            'ok'     { 'на месте' }
            'apply'  { 'будет применено' }
        }
        [pscustomobject]@{
            Key = $d.Key; Label = $d.Label; Group = $d.Group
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
    $dry = { param($p) if ($DryRun) { $p.DryRun = $true }; $p }

    foreach ($name in 'Services', 'Tasks', 'Policies', 'Power', 'Apps') {
        $file = $ScriptFiles[$name]
        $title = $ScriptTitles[$name]

        if ($name -eq 'Power') {
            if (-not $Power) { continue }
            $pd = Get-PowerDiff $Power.Opt $Power.Now $Power.AppliedKeys $Power.HibernateFull
            if ($pd.Revert.Count) {
                $steps.Add((New-Step "${title}: откат" $file (& $dry ([ordered]@{ Undo = $true; Only = @(ConvertTo-Pattern $pd.Revert) }))))
            }
            if ($pd.NeedApply) {
                $p = [ordered]@{}; foreach ($k in $pd.Params.Keys) { $p[$k] = $pd.Params[$k] }
                $steps.Add((New-Step "${title}: применение" $file (& $dry $p)))
            }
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
            $steps.Add((New-Step "${title}: откат" $file (& $dry ([ordered]@{ Undo = $true; Only = @(ConvertTo-Pattern ($revert | Sort-Object -Unique)) }))))
        }
        if ($needApply) { $steps.Add((New-Step "${title}: применение" $file (& $dry $p))) }
        if ($extraNames.Count) {
            $steps.Add((New-Step "${title}: прочие установленные" $file (& $dry ([ordered]@{ Name = @(ConvertTo-Pattern $extraNames) }))))
        }
    }

    if ($SnapshotBefore -and -not $DryRun -and $steps.Count) {
        $steps.Insert(0, (New-Step 'Снимок перед применением' $ScriptFiles.Snapshot ([ordered]@{ Label = 'gui-before-apply' })))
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
    $q = { param($s) "'" + ([string]$s -replace "'", "''") + "'" }
    $sb = New-Object System.Text.StringBuilder
    $add = { param($line) [void]$sb.AppendLine($line) }
    & $add "# Generated by SurfaceTweaksGui on $((Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))."
    & $add '# This is exactly what the GUI runs. Re-run by hand from an administrator PowerShell:'
    & $add '#   powershell -NoProfile -ExecutionPolicy Bypass -File <this file>'
    & $add '$ErrorActionPreference = ''Continue'''
    & $add ('$Root = ' + (& $q $ScriptRoot))
    & $add ('$Log  = ' + (& $q $LogFile))
    & $add ('try { $Host.UI.RawUI.WindowTitle = ' + (& $q "SurfaceTweaks: $Title") + ' } catch { }')
    & $add 'Start-Transcript -Path $Log -Append | Out-Null'
    & $add '$failed = 0; $done = 0   # $warnings is created by -WarningVariable'
    & $add ''
    $i = 0
    foreach ($s in $Steps) {
        $i++
        $cmd = Format-StepCommand $s
        & $add "# --- Step ${i}: $($s.Title)"
        & $add ('Write-Host ""; Write-Host ' + (& $q "=== [$i/$(@($Steps).Count)] $($s.Title)") + ' -ForegroundColor Cyan')
        & $add ('Write-Host ' + (& $q "PS> $cmd") + ' -ForegroundColor DarkCyan')
        & $add "try { $cmd -WarningVariable +warnings; `$done++ }"
        & $add 'catch { $failed++; Write-Host "FAILED: $($_.Exception.Message)" -ForegroundColor Red }'
        & $add ''
    }
    & $add 'Write-Host ""'
    & $add '$warnCount = if ($warnings) { $warnings.Count } else { 0 }'
    & $add 'Write-Host ("=== Done: {0} step(s) OK, {1} failed, {2} warning(s)." -f $done, $failed, $warnCount) -ForegroundColor $(if ($failed) { ''Red'' } elseif ($warnCount) { ''Yellow'' } else { ''Green'' })'
    & $add 'Write-Host "Log: $Log"'
    & $add 'Stop-Transcript | Out-Null'
    & $add 'Read-Host "Press Enter to close this window" | Out-Null'
    & $add 'exit $(if ($failed) { 1 } elseif ($warnCount) { 2 } else { 0 })'
    return $sb.ToString()
}

# Default tick for an item: saved choice, else applied -> ticked, optional -> unticked, core -> ticked.
function Get-InitialSelected($Row, [hashtable]$Saved) {
    # Apps outside the lists start unticked every time (removed by -Name earlier: ticked).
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
if ($env:SURFACETWEAKS_GUI_NOUI) { return }   # unit tests load only the logic above

# --- administrator + STA -----------------------------------------------------
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)
$isSta = [Threading.Thread]::CurrentThread.ApartmentState -eq 'STA'
if (-not $isAdmin -or -not $isSta) {
    $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-WindowStyle', 'Hidden', '-File', "`"$PSCommandPath`"")
    if ($isAdmin) { Start-Process powershell.exe -ArgumentList $argList }
    else { Start-Process powershell.exe -ArgumentList $argList -Verb RunAs }
    return
}

$missing = @($ScriptFiles.Values | Where-Object { -not (Test-Path (Join-Path $Root $_)) })
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
if ($missing.Count) {
    [System.Windows.MessageBox]::Show("Рядом с SurfaceTweaksGui.ps1 не найдены:`n$($missing -join "`n")`n`nПоложите все скрипты в одну папку.", 'SurfaceTweaks', 'OK', 'Error') | Out-Null
    return
}
foreach ($d in $DataDir, $RunsDir, $LogsDir) { New-Item -ItemType Directory -Path $d -Force | Out-Null }

# HKCU tweaks go to the profile of the account the GUI runs as; warn if that is not the logged-on user.
$sessionUser = (Get-CimInstance Win32_ComputerSystem -ErrorAction SilentlyContinue).UserName
$runAsUser = [Security.Principal.WindowsIdentity]::GetCurrent().Name
$UserWarning = if ($sessionUser -and $sessionUser -ne $runAsUser) {
    " · ВНИМАНИЕ: GUI запущен от $runAsUser, а вошёл $sessionUser — настройки HKCU попадут в профиль $runAsUser"
} else { '' }

# --- view-model classes --------------------------------------------------------
if (-not ('SurfaceTweaks.TweakItem' -as [type])) {
    Add-Type -Language CSharp -TypeDefinition @'
using System.ComponentModel;
namespace SurfaceTweaks {
    public class TweakItem : INotifyPropertyChanged {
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
                if (Group == "extra") return "доп.";
                if (Group == "protected") return "";
                return Optional ? "опц." : "";
            }
        }
        public string StatusText {
            get {
                switch (Status) {
                    case "OK": return Script == "Apps" ? "удалено" : "на месте";
                    case "DIFFERENT": return Script == "Apps" ? "вернулось" : "отличается";
                    case "absent": return "нет в системе";
                    case "present": return "установлено";
                    case "skipped": return "пропуск (Insider)";
                    case "notarget": return "нет цели";
                    case "protected": return "защищено";
                    default: return Status;
                }
            }
        }
        public string ActionKind {
            get {
                if (Selected) {
                    if (Status == "DIFFERENT" || Status == "present") return "apply";
                    return Status == "OK" ? "ok" : "none";
                }
                if (Applied) return Script == "Apps" ? "store" : "revert";
                return "none";
            }
        }
        public string ActionText {
            get {
                switch (ActionKind) {
                    case "apply": return Script == "Apps" ? "будет удалено" : "будет применено";
                    case "revert": return "будет откатано";
                    case "store": return "вернуть через Store";
                    case "ok": return "";
                    default: return Selected ? "" : "не трогаем";
                }
            }
        }
    }
    public class BgApp : INotifyPropertyChanged {
        public event PropertyChangedEventHandler PropertyChanged;
        public string Label { get; set; }
        public string Pfn { get; set; }
        bool selected;
        public bool Selected {
            get { return selected; }
            set { if (selected != value) { selected = value; PropertyChangedEventHandler h = PropertyChanged; if (h != null) h(this, new PropertyChangedEventArgs("Selected")); } }
        }
    }
}
'@
}

# --- window ----------------------------------------------------------------------
$xamlPath = Join-Path $Root 'SurfaceTweaksGui.xaml'
$xamlText = [System.IO.File]::ReadAllText($xamlPath, [System.Text.Encoding]::UTF8)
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
$script:PowerOpt   = $null
$script:BgDesired  = $null      # PFNs ticked for background exceptions; $null = not chosen yet
$script:InvalidInputs = @()     # power fields with invalid numbers
$script:Proc       = $null
$script:ProcKind   = $null      # 'state' or 'run'
$script:LastLog    = $null
$script:Loading    = $false     # suppress preview updates while filling controls
$script:AppItems   = New-Object System.Collections.Generic.List[object]   # all Apps rows; the grid shows a part
$GroupOrder        = [System.Collections.Generic.List[string]]@('', 'core', 'optional', 'extra', 'protected')

# Apps grid: the script's lists always; other installed apps only with "show all". Apps removed
# earlier with -Name stay visible, so they can be found for reinstalling from Store.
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

function Read-GuiSettings {
    if (-not (Test-Path $SettingsFile)) { return $null }
    try { return (Get-Content $SettingsFile -Raw | ConvertFrom-Json) } catch { return $null }
}

function Save-GuiSettings {
    if (-not $script:State) { return }   # controls are not filled yet: saving now would store empty ticks
    try {
        $opt = Get-PowerOptionsFromUi
        [pscustomobject]@{
            Selected       = [pscustomobject]$script:Selection
            Power          = $opt
            BackgroundApps = @($script:BgDesired)
            SnapshotBefore = [bool]$ui.ChkSnapshot.IsChecked
            CheckCpu       = $ui.CheckCpu.Text
        } | ConvertTo-Json -Depth 5 | Set-Content -Path $SettingsFile -Encoding UTF8
    } catch { }
}

$saved = Read-GuiSettings
if ($saved) {
    if ($saved.Selected) { foreach ($p in $saved.Selected.PSObject.Properties) { $script:Selection[$p.Name] = [bool]$p.Value } }
    if ($null -ne $saved.BackgroundApps) { $script:BgDesired = @($saved.BackgroundApps) }   # an empty list is a choice too
    if ($null -ne $saved.SnapshotBefore) { $ui.ChkSnapshot.IsChecked = [bool]$saved.SnapshotBefore }
    if ($saved.CheckCpu) { $ui.CheckCpu.Text = [string]$saved.CheckCpu }
}

function Set-Status([string]$Text) { $ui.TxtStatus.Text = $Text }

function Set-Busy([bool]$Busy) {
    foreach ($n in 'BtnApply', 'BtnPreview', 'BtnRefresh', 'BtnSnapSave', 'BtnSnapCompare', 'BtnSnapRestore',
                   'BtnSnapRemove', 'BtnCheckRun') { $ui[$n].IsEnabled = -not $Busy }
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
        HibernateMinutes    = Get-IntBox $ui.PwHibernateValue 1 1440 60 'гибернация, мин'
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
    Set-Status ('Исправьте значения на вкладке «Питание»: ' + ($script:InvalidInputs -join ', '))
    return $false
}

function Update-Summaries {
    foreach ($s in $ListScripts) {
        $items = @($Collections[$s])
        $relevant = @($items | Where-Object { $_.Selected -and $_.Status -in 'OK', 'DIFFERENT', 'present' })
        $ok = @($relevant | Where-Object { $_.Status -eq 'OK' }).Count
        $apply = @($items | Where-Object { $_.ActionKind -eq 'apply' }).Count
        $revert = @($items | Where-Object { $_.ActionKind -eq 'revert' }).Count
        $text = "$ok из $($relevant.Count) отмеченных на месте"
        if ($apply)  { $text += " · будет применено: $apply" }
        if ($revert) { $text += " · будет откатано: $revert" }
        if ($s -eq 'Apps') { $store = @($items | Where-Object { $_.ActionKind -eq 'store' }).Count; if ($store) { $text += " · снято у удалённых (только через Store): $store" } }
        $ui["Sum$s"].Text = $text
    }
}

function Update-Preview {
    if ($script:Loading -or -not $script:State) { return }
    Update-Summaries
    $ctx = Get-PowerContext
    $modeHint = Get-PowerModeHint $script:State.PowerMode ([bool]$ctx.Opt.MaxPerformanceOnAC)
    $ui.PwModeHint.Text = $modeHint
    $ui.PwModeHint.Visibility = $(if ($modeHint) { 'Visible' } else { 'Collapsed' })
    $pd = Get-PowerDiff $ctx.Opt $ctx.Now $ctx.AppliedKeys $ctx.HibernateFull
    $ui.GridPower.ItemsSource = $pd.Rows
    $plan = Get-CurrentPlan $false
    $work = @($plan | Where-Object { $_.Script -ne $ScriptFiles.Snapshot })
    if ($work.Count) {
        $ui.TxtPlanSummary.Text = "Будет выполнено шагов: $($work.Count)"
        $ui.TxtCommands.Text = (@($plan | ForEach-Object { "# $($_.Title)`r`n" + (Format-StepCommand $_) }) -join "`r`n")
    } else {
        $ui.TxtPlanSummary.Text = 'Всё отмеченное уже на месте — применять нечего.'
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
    if (-not (Test-Path $StateFile)) { Set-Status 'Не удалось прочитать состояние (SurfaceCheck не создал файл).'; return }
    $st = Get-Content $StateFile -Raw | ConvertFrom-Json
    if ($script:State) { $script:PowerOpt = Get-PowerOptionsFromUi }   # keep what the user set before this refresh
    $script:State = $st
    $script:Loading = $true
    try {
        foreach ($s in $ListScripts) {
            $Collections[$s].Clear()
            $rows = @(@($st.Tweaks) | Where-Object { $_ -and $_.Script -eq $s })
            if ($s -eq 'Apps') { $script:AppItems.Clear() }
            foreach ($r in ($rows | Sort-Object @{ e = { [bool]$_.Optional } }, @{ e = { $GroupOrder.IndexOf([string]$_.Group) } }, Item)) {
                $it = New-Object SurfaceTweaks.TweakItem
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
        # Power options: saved ones win; otherwise derived from what the backup shows.
        $powerRows = @(@($st.Tweaks) | Where-Object { $_ -and $_.Script -eq 'Power' })
        if (-not $script:PowerOpt) {
            $script:PowerOpt = Get-InitialPowerOptions $(if ($saved) { $saved.Power } else { $null }) @($powerRows | ForEach-Object Key) $powerRows
        }
    } finally { $script:Loading = $false }
    Set-PowerOptionsToUi $script:PowerOpt
    if ($null -eq $script:BgDesired) { $script:BgDesired = @($st.BackgroundApps.Allowed | Where-Object { $_ }) }

    if ($st.Hibernate -ne 'full') {
        $ui.PwHibernateHint.Text = "Гибернация: $($st.Hibernate). Настройки гибернации будут пропущены. Включить: powercfg /h /type full (в PowerShell от администратора)."
        $ui.PwHibernateHint.Visibility = 'Visible'
    } else { $ui.PwHibernateHint.Visibility = 'Collapsed' }

    $sys = $st.System
    $ui.TxtSystem.Text = "$($sys.Product) $($sys.Version), сборка $($sys.Build) · $($sys.Model)" + $(if ($sys.Insider) { ' · Insider' } else { '' })
    $b = $st.Battery
    $bt = if ($b) { "Батарея: $($b.HealthPercent) % исходной ёмкости ($($b.FullWh) из $($b.DesignWh) Вт·ч)" } else { 'Батарея: нет данных' }
    if ($st.PowerMode) { $bt += " · режим питания: на батарее «$($st.PowerMode.Battery)», от сети «$($st.PowerMode.PluggedIn)»" }
    $ui.TxtBattery.Text = $bt
    $ui.TxtUpdated.Text = "Состояние обновлено: $((Get-Date).ToString('HH:mm:ss'))$UserWarning"
    Import-Snapshots
    Update-Preview
}

function Import-Snapshots {
    $dir = Join-Path $DataDir 'Snapshots'
    $rows = foreach ($d in @(Get-ChildItem $dir -Directory -ErrorAction SilentlyContinue | Where-Object { Test-Path (Join-Path $_.FullName 'services.csv') })) {
        $info = $null
        try { $info = Get-Content (Join-Path $d.FullName 'info.json') -Raw | ConvertFrom-Json } catch { }
        # Date from info.json; folder creation time if it is missing or unreadable.
        $when = $d.CreationTime
        if ($info -and $info.Date) { try { $when = [datetime]$info.Date } catch { } }
        [pscustomobject]@{
            Name  = $d.Name
            When  = $when
            Date  = $when.ToString('yyyy-MM-dd HH:mm')
            Label = $(if ($info) { [string]$info.Label } else { '' })
            Build = $(if ($info) { [string]$info.Build } else { '' })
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
    Set-Status 'Читаю текущее состояние (SurfaceCheck)...'
}

# -ChangesState: the run changes tweaks, so the state is re-read afterwards. Previews, checks and
# snapshot operations only refresh the snapshot list.
function Start-Runner($Steps, [string]$Title, [switch]$ChangesState) {
    if ($script:Proc -and -not $script:Proc.HasExited) { Set-Status 'Дождитесь окончания текущего запуска.'; return }
    $steps = @($Steps)
    if (-not $steps.Count) { Set-Status 'Нечего выполнять.'; return }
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
    Set-Status "Выполняется в отдельном окне: $Title. Команды: $runner"
}

# --- timer: watches the running process ----------------------------------------------
$Timer = New-Object System.Windows.Threading.DispatcherTimer
$Timer.Interval = [TimeSpan]::FromMilliseconds(700)
$Timer.Add_Tick({
    if (-not $script:Proc -or -not $script:Proc.HasExited) { return }
    $kind = $script:ProcKind
    $code = $script:Proc.ExitCode
    $script:Proc = $null; $script:ProcKind = $null
    Set-Busy $false
    if ($kind -eq 'state') {
        try { Import-State; Set-Status 'Готово. Отметьте нужное и нажмите «Предпросмотр» или «Применить».' }
        catch { Set-Status "Ошибка чтения состояния: $($_.Exception.Message)" }
    } else {
        $res = switch ($code) { 0 { 'без ошибок' } 2 { 'с предупреждениями — подробности в окне и в логе' } default { "с ошибками (код $code)" } }
        Set-Status "Запуск завершён $res. Лог: $script:LastLog"
        if ($kind -eq 'run') { Start-StateRefresh } else { Import-Snapshots }
    }
})
$Timer.Start()

# --- events ------------------------------------------------------------------------------
$ui.BtnRefresh.Add_Click({ Start-StateRefresh })
$ui.BtnDataFolder.Add_Click({ Start-Process explorer.exe $DataDir })
$ui.BtnLastLog.Add_Click({
    $last = if ($script:LastLog -and (Test-Path $script:LastLog)) { $script:LastLog } else {
        Get-ChildItem $LogsDir -Filter 'run-*.log' -ErrorAction SilentlyContinue | Sort-Object Name | Select-Object -Last 1 -ExpandProperty FullName }
    if ($last) { Start-Process notepad.exe "`"$last`"" } else { Set-Status 'Логов пока нет.' }
})

foreach ($s in $ListScripts) {
    $name = $s
    $ui["BtnAll$s"].Add_Click({ foreach ($it in $Collections[$name]) { $it.Selected = -not $it.Optional -and $it.Status -ne 'skipped' } }.GetNewClosure())
    $ui["BtnNone$s"].Add_Click({ foreach ($it in $Collections[$name]) { $it.Selected = $false } }.GetNewClosure())
}

foreach ($n in @($PowerBoxes.Values) + @('PwTurboOff', 'PwTurboKeep', 'PwLidHibernate', 'PwNetStandby', 'PwMaxPerfAC')) {
    $ui[$n].Add_Checked({ Update-Preview })
    $ui[$n].Add_Unchecked({ Update-Preview })
}
foreach ($n in 'PwEnergySaverValue', 'PwHibernateValue', 'PwEppValue') { $ui[$n].Add_TextChanged({ Update-Preview }) }
$ui.ChkSnapshot.Add_Checked({ Update-Preview })
$ui.ChkSnapshot.Add_Unchecked({ Update-Preview })

function Add-BgApp([string]$Label, [string]$Pfn, [bool]$Selected) {
    $a = New-Object SurfaceTweaks.BgApp
    $a.Label = $Label; $a.Pfn = $Pfn; $a.Selected = $Selected
    $a.add_PropertyChanged({ $script:BgDesired = @($BgApps | Where-Object { $_.Selected } | ForEach-Object Pfn); Update-Preview })
    $BgApps.Add($a)
}

$ui.BtnLoadBgApps.Add_Click({
    $BgApps.Clear()
    $pkgs = @(Get-AppxPackage -ErrorAction SilentlyContinue |
        Where-Object { -not $_.IsFramework -and -not $_.IsResourcePackage -and "$($_.SignatureKind)" -eq 'Store' } |
        Sort-Object Name -Unique)
    $known = @($script:BgDesired)
    foreach ($p in $pkgs) { Add-BgApp "$($p.Name)   ($($p.PackageFamilyName))" $p.PackageFamilyName ($known -contains $p.PackageFamilyName) }
    # Exceptions that are no longer installed stay in the list, so they can be unticked.
    foreach ($pfn in $known | Where-Object { $pkgs.PackageFamilyName -notcontains $_ }) { Add-BgApp "$pfn   (не установлено)" $pfn $true }
    Set-Status "Store-приложений: $($pkgs.Count). Отметьте те, которым нужен фон."
})

$ui.ChkAllApps.Add_Checked({ Update-AppsVisibility; Update-Preview })
$ui.ChkAllApps.Add_Unchecked({ Update-AppsVisibility; Update-Preview })

$ui.BtnStoreApp.Add_Click({
    $it = $ui.GridApps.SelectedItem
    if (-not $it) { Set-Status 'Выберите строку приложения.'; return }
    $uri = if ($it.PackageFamilyName) { "ms-windows-store://pdp/?PFN=$($it.PackageFamilyName)" } else { "ms-windows-store://search/?query=$([uri]::EscapeDataString($it.Item))" }
    Start-Process $uri
})

$ui.BtnPreview.Add_Click({
    if (-not (Test-PowerInputs)) { return }
    $plan = Get-CurrentPlan $true
    if (-not @($plan).Count) { Set-Status 'Применять нечего: всё отмеченное уже на месте.'; return }
    Start-Runner $plan 'предпросмотр (DryRun)'
})

$ui.BtnApply.Add_Click({
    if (-not (Test-PowerInputs)) { return }
    $plan = Get-CurrentPlan $false
    if (-not @($plan | Where-Object { $_.Script -ne $ScriptFiles.Snapshot }).Count) { Set-Status 'Применять нечего: всё отмеченное уже на месте.'; return }
    if (@($plan | Where-Object { $_.Script -eq $ScriptFiles.Apps }).Count) {
        $names = @($Collections.Apps | Where-Object { $_.ActionKind -eq 'apply' } | ForEach-Object Item)
        $r = [System.Windows.MessageBox]::Show("Будут удалены приложения (скриптом не откатывается):`n`n$($names -join "`n")`n`nПродолжить?", 'SurfaceTweaks', 'YesNo', 'Warning')
        if ($r -ne 'Yes') { return }
    }
    Start-Runner $plan 'применение' -ChangesState
})

function Get-SelectedSnapshots { @($ui.GridSnapshots.SelectedItems | ForEach-Object Name) }

$ui.BtnSnapReload.Add_Click({ Import-Snapshots })
$ui.BtnSnapSave.Add_Click({
    $p = [ordered]@{}; if ($ui.SnapLabel.Text.Trim()) { $p.Label = $ui.SnapLabel.Text.Trim() }
    Start-Runner @(New-Step 'Снимок' $ScriptFiles.Snapshot $p) 'снимок'
})
$ui.BtnSnapCompare.Add_Click({
    $sel = Get-SelectedSnapshots
    if ($sel.Count -lt 1 -or $sel.Count -gt 2) { Set-Status 'Выберите один снимок (сравнение с текущим состоянием) или два.'; return }
    $sorted = @($sel | Sort-Object)
    $p = [ordered]@{ Mode = 'Compare'; Before = $sorted[0] }
    if ($sorted.Count -eq 2) { $p.After = $sorted[1] }
    Start-Runner @(New-Step 'Сравнение снимков' $ScriptFiles.Snapshot $p) 'сравнение снимков'
})
$ui.BtnSnapRestore.Add_Click({
    $sel = Get-SelectedSnapshots
    if ($sel.Count -ne 1) { Set-Status 'Для восстановления выберите ровно один снимок.'; return }
    $p = [ordered]@{ Mode = 'Restore'; Snapshot = $sel[0] }
    if ($ui.SnapExact.IsChecked) { $p.ExactRegistry = $true }
    if ($ui.SnapDryRun.IsChecked) { $p.DryRun = $true }
    else {
        $r = [System.Windows.MessageBox]::Show("Восстановить состояние из снимка $($sel[0])?`nТекущее состояние сначала сохранится в снимок pre-restore-*.", 'SurfaceTweaks', 'YesNo', 'Question')
        if ($r -ne 'Yes') { return }
    }
    Start-Runner @(New-Step 'Восстановление из снимка' $ScriptFiles.Snapshot $p) 'восстановление снимка' -ChangesState:(-not $p.Contains('DryRun'))
})
$ui.BtnSnapRemove.Add_Click({
    $sel = Get-SelectedSnapshots
    if (-not $sel.Count) { Set-Status 'Выберите снимки для удаления.'; return }
    $r = [System.Windows.MessageBox]::Show("Удалить снимки вместе с их точками восстановления?`n`n$($sel -join "`n")", 'SurfaceTweaks', 'YesNo', 'Warning')
    if ($r -ne 'Yes') { return }
    $steps = @($sel | ForEach-Object { New-Step "Удаление снимка $_" $ScriptFiles.Snapshot ([ordered]@{ Mode = 'Remove'; Snapshot = $_; Force = $true }) })
    Start-Runner $steps 'удаление снимков'
})

$ui.BtnCheckRun.Add_Click({
    $p = [ordered]@{ CpuSeconds = (Get-IntBox $ui.CheckCpu 0 600 30) }
    if ($ui.CheckReports.IsChecked) { $p.Reports = $true }
    Start-Runner @(New-Step 'Проверка SurfaceCheck' $ScriptFiles.Check $p) 'проверка'
})

$Win.Add_ContentRendered({ Start-StateRefresh })
$Win.Add_Closing({ Save-GuiSettings; $Timer.Stop() })
[void]$Win.ShowDialog()
