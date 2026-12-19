# LeanWin guide

English | [Русский](GUIDE.ru.md) · [README](../README.md)

## The GUI in detail

To start it, double-click `LeanWin.cmd` and confirm the administrator prompt. The GUI files must be in the same folder as the scripts.

The interface is in English, or in Russian on a Russian Windows; the EN/RU switch is at the top right (the GUI reopens). The interface text is in `LeanWinGui.en.psd1` and `LeanWinGui.ru.psd1`.

**How it works.**

1. On start and after every Apply, the GUI runs `LeanWinCheck.ps1 -StateJson` in the background and shows the state of each item.
2. From the ticks and options it builds ordinary script commands. They are shown at the bottom of the window before anything runs.
3. **Apply** and **Preview (DryRun)** write these commands to `C:\ProgramData\LeanWin\runs\run-<time>.ps1` and run that file in a separate PowerShell window. It shows each command and its output, and a summary at the end: steps, errors, warnings.
4. Log: `C:\ProgramData\LeanWin\logs\run-<time>.log`.

The `run-*.ps1` file is exactly what the GUI did; you can open it and run it again by hand.

**A tick is the state you want.**

- A ticked item is set to its target value.
- Unticking an item the script already changed reverts just that item (`-Undo -Only`).
- Unticking an item that was never changed means "leave it alone" (`-Exclude`).
- Removed apps are not brought back by the script: select the row on the **Apps** tab and press **Open selected in Store**.

The row colour shows what Apply will do: yellow means apply, orange means revert. The **Search** box and the **All / Ticked / Unticked** list above each table show only some rows: matches in the name or description, ticked or unticked ones.

**Tabs.**

| Tab | What is there |
| --- | --- |
| Services, Tasks, Policies, Apps | Every item from the scripts' lists: description, "Now", "Target", status. Optional items are marked "opt." and start unticked. On **Apps**, **Show all installed** adds the other installed apps: they are marked "extra", always start unticked and are removed in a separate step with `-Name`; protected ones cannot be ticked. |
| Policies | At the bottom, a collapsed list of Store apps allowed to run in the background. It opens only when `LetAppsRunInBackground` is ticked. Empty by default. |
| Power | All `LeanWin-Power.ps1` settings: Energy Saver, hibernation, EPP, the Turbo choice, the options (lid → hibernate, network in sleep, maximum when plugged in) and a table of current values. |
| Snapshots | Take, compare (two snapshots, or one with the current state), restore (preview only by default), remove. The **Restore point** column shows whether the snapshot's restore point still exists: Windows deletes old ones by itself. |
| Check | The full LeanWinCheck report in a console, optionally with CPU sampling and HTML reports. |

**Snapshot before applying** (on by default) takes a `gui-before-apply` snapshot before any change. Before removing apps the GUI asks for confirmation.

Ticks and options are kept in `C:\ProgramData\LeanWin\gui-settings.json`. After a big Windows update, open the GUI: whatever was reset is yellow, and one Apply puts it back.

## Preparation

- Plug in the charger. If Windows Update is downloading or installing something, wait until it finishes.
- Put all files in one folder, for example `C:\Users\admin\Downloads\LeanWin`: the seven `.ps1` scripts, and for the GUI also `LeanWinGui.ps1`, `LeanWinGui.xaml`, `LeanWinGui.en.psd1`, `LeanWinGui.ru.psd1` and `LeanWin.cmd`.
- Open Windows PowerShell **as administrator** from your own account: some settings go to HKCU, the profile of whoever runs the scripts.

Allow scripts in the current window, unblock the downloaded files and check the syntax:

```
cd C:\Users\admin\Downloads\LeanWin
Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass -Force
Get-ChildItem | Unblock-File   # all files, including .cmd and .xaml

Get-ChildItem *.ps1 | ForEach-Object {
    $err = $null
    [void][System.Management.Automation.Language.Parser]::ParseFile($_.FullName, [ref]$null, [ref]$err)
    '{0,-28} {1}' -f $_.Name, $(if ($err) { $err -join '; ' } else { 'OK' })
}
```

Every line should end with `OK`.

`Unblock-File` removes the "downloaded from the internet" mark. Without it Smart App Control does not let `LeanWin.cmd` run. If you copy the files again, repeat `Get-ChildItem | Unblock-File`. Do not turn Smart App Control off: it can only be turned back on by reinstalling Windows.

If the `.cmd` is still blocked, start the GUI from this window: `.\LeanWinGui.ps1`.

## Console run order

Each step is two commands: first with `-DryRun` to check the output, then without it. The snapshot comes before any change, and apps are removed last because the script cannot put them back.

1. ### Check and baseline snapshot

   ```
   .\LeanWinCheck.ps1
   .\LeanWinSnapshot.ps1 -Label baseline
   ```

   The LeanWinCheck report is saved to `C:\ProgramData\LeanWin\check-*.txt`, so you have something to compare with later. The snapshot output should contain "restore point created". If it does not, turn on System Protection for drive C: (Control Panel → System → System Protection) and repeat. This is the only restore point: the other scripts do not create any.
2. ### Services

   ```
   .\LeanWin-Services.ps1 -DryRun
   .\LeanWin-Services.ps1
   ```

   If you do not print and do not use automatic time zone, add `-IncludeOptional`. Running it again only handles new services; the original values in the backup are not overwritten.
3. ### Scheduled tasks

   ```
   .\LeanWin-Tasks.ps1 -DryRun
   .\LeanWin-Tasks.ps1
   ```

   "not present – skipped" is normal: some tasks do not exist in 26H2. "Access denied" on a single task is not a problem either; the others are still disabled.
4. ### Policies

   ```
   .\LeanWin-Policies.ps1 -OptionalItem LetAppsRunInBackground -DryRun
   .\LeanWin-Policies.ps1 -OptionalItem LetAppsRunInBackground
   ```

   Without `-OptionalItem`, Store apps keep running in the background. Whether you want it depends on one thing: do you need notifications from Phone Link, WhatsApp, Teams and the like while they are closed.

   If only some apps need the background, list their package family names in `-AllowBackgroundApps` (empty by default):

   ```
   Get-AppxPackage *WhatsApp* | ForEach-Object PackageFamilyName
   .\LeanWin-Policies.ps1 -OptionalItem LetAppsRunInBackground -AllowBackgroundApps 5319275A.WhatsAppDesktop_cv1g1gvanyjgm
   ```

   Running it again with another list replaces the list; the original state stays in the backup.
5. ### Power on battery

   ```
   .\LeanWin-Power.ps1 -DryRun
   .\LeanWin-Power.ps1
   ```

   If the script warns that hibernation is off or "reduced", turn it on (`powercfg /h /type full`) and run it again, otherwise hibernation after 60 minutes will not work. "not available - skipped" for Intel graphics means the driver does not offer this setting: that is fine.

   Leave the network in sleep alone for now. Add it if the airplane-mode test ([Checking the result](#checking-the-result)) shows that Wi-Fi is the cause:

   ```
   .\LeanWin-Power.ps1 -DisconnectedStandby
   ```

   If the device often sits closed for a long time and sleep still drains the battery, make closing the lid hibernate (on battery only; resume takes 10–15 seconds instead of instantly):

   ```
   .\LeanWin-Power.ps1 -HibernateOnLid
   ```

   If it is too slow on battery without Turbo (starting programs, heavy web pages), there is a softer option: Turbo stays, but the CPU raises the clock later and drops it sooner. Less saving, but short bursts run at full speed:

   ```
   .\LeanWin-Power.ps1 -KeepTurbo            # EPP 75
   .\LeanWin-Power.ps1 -KeepTurbo -Epp 85    # more saving; 0 = fastest, 100 = most saving
   ```

   If Turbo was already turned off by an earlier run, `-KeepTurbo` puts back the original value from the backup. To turn Turbo off again, run the script without `-KeepTurbo`. The "Best power efficiency" power mode can override EPP: under load, Task Manager should show the clock going above base, but not staying there.

   Without switches the plugged-in values do not change. If you want the maximum when plugged in (games, building code):

   ```
   .\LeanWin-Power.ps1 -MaxPerformanceOnAC
   ```

   Plugged in: Intel graphics "Maximum Performance", Turbo "Aggressive". Battery values do not change. Choose the plugged-in power mode by hand ([Manual settings](#manual-settings)): a script cannot set it reliably, and it matters most.

   Switches can be combined; running it again only adds the new values.
6. ### Apps

   ```
   .\LeanWin-Apps.ps1 -DryRun
   .\LeanWin-Apps.ps1
   ```

   Read the `-DryRun` list carefully. Exclude what you need, for example `-Exclude Microsoft.BingWeather, MSTeams`. The optional list is removed only with `-IncludeOptional`.

   The script does not touch other apps (Calculator, Notepad, Terminal, Snipping Tool and so on) by itself. You can remove them by package name instead of the lists:

   ```
   .\LeanWin-Apps.ps1 -Name Microsoft.WindowsCalculator, Microsoft.ZuneMusic -DryRun
   ```

   `-Name` does not remove protected packages (`$Protected` in the script, frameworks, system components).

   Removing Widgets (`MicrosoftWindows.Client.WebExperience`, optional) replaces the Widgets policy where it cannot be set: UCPD blocks writing it from PowerShell, and Windows Home has no gpedit. The weather on the taskbar and the lock screen goes with the widgets.
7. ### Restart and compare

   ```
   Restart-Computer
   # after the restart, again in PowerShell as administrator:
   .\LeanWinSnapshot.ps1 -Mode List
   .\LeanWinSnapshot.ps1 -Mode Compare -Before <baseline snapshot name>
   .\LeanWinSnapshot.ps1 -Label after-tweaks
   .\LeanWinCheck.ps1
   ```

   Compare compares the baseline snapshot with the current state and saves the full list of changes to `compare-*.txt` in the snapshots folder. Give `-Before` explicitly: without it the oldest snapshot is used, and it may be older than the baseline.

### What each script does

| File | What it does | Undo |
| --- | --- | --- |
| `LeanWinCheck.ps1` | Read-only. Report: power mode and battery values, what blocks sleep, hypervisor and VBS, startup programs and third-party services, firmware and driver versions, which scripts are applied, top CPU processes. The "Tweak state" section checks every item from the scripts' lists (services, tasks, policies, power, apps) against the current state and shows what was reset. The scripts must be in the same folder. `-Reports` adds HTML reports on the desktop: battery (capacity and wear), sleep study and energy. | Not needed |
| `LeanWinSnapshot.ps1` | A snapshot of the state: power scheme, services, tasks, apps, optional features, startup, network, registry keys, plus a restore point. Modes Save, List, Compare, Restore, Remove. | It is the undo tool |
| `LeanWin-Services.ps1` | Disables telemetry, maps, parental controls, Insider, error reporting and Xbox services. With `-IncludeOptional` also: SysMain and the print spooler set to manual, location and Wallet/NFC payments off (do not use it if you pay by NFC tap from this device). | `-Undo` |
| `LeanWin-Tasks.ps1` | Disables 31 scheduled tasks: Appraiser, CEIP, device census, Feedback, Maps, error reports, Store auto-scan, Xbox saves, Office telemetry. | `-Undo` |
| `LeanWin-Policies.ps1` | About 120 policies and user settings: telemetry, Widgets, Copilot and Recall, cloud AI in Paint and Notepad, search without the cloud and Bing, pen data, Defender without sample uploads, Game DVR, Delivery Optimization, Store, the indexer, tips and ads, Edge (Copilot/AI, telemetry, promotions, background, efficiency mode). Optional items (`-OptionalItem`, or all with `-IncludeOptional`) are in [Optional policies](#optional-policies). | `-Undo` |
| `LeanWin-Power.ps1` | Battery values only: no Turbo Boost, Energy Saver from 40 %, ASPM, USB selective suspend, Wi-Fi power saving, Intel graphics "Maximum Battery Life", no wake timers and no waking for maintenance, hibernation after 60 minutes of sleep. `-KeepTurbo`: Turbo stays and EPP 75 is set instead (change it with `-Epp`). `-HibernateOnLid`: closing the lid hibernates at once. `-DisconnectedStandby`: no network in sleep. `-MaxPerformanceOnAC`: plugged in, Intel graphics at maximum and aggressive Turbo. | `-Undo` |
| `LeanWin-Apps.ps1` | Removes for all users and from the image: Xbox and Game Bar, Gaming Services, Copilot, Cortana, News, Weather, Bing Search, Tips, Feedback Hub, To Do, Teams personal, Mail/Calendar, Maps, Family, Clipchamp, Solitaire, LinkedIn and old apps (OneNote for Windows 10, Wallet, Paint 3D and so on). `-IncludeOptional` adds Phone Link, new Outlook, Get Help, Quick Assist, Sticky Notes, OneDrive Photos and Widgets. `-Name` removes any other installed app by name. Protected ones (Store, App Installer, Windows Security, codecs, language packs, the Surface app, frameworks and Windows components) are never removed. | Reinstall from Store |

### Item names for -Exclude and -Only

Single items can be skipped or undone:

- **`-Exclude`** (Services, Tasks, Policies, Power, Apps) skips items when applying. Wildcards are allowed.
- **`-Undo -Only`** (Services, Tasks, Policies, Power) undoes only the named items. The rest stay in the backup.

Item names:

| Script | Item name | Example |
| --- | --- | --- |
| Services | service name | `-Undo -Only XboxGipSvc` |
| Tasks | task path and name | `-Exclude '*Appraiser*'` |
| Policies | `path\value name` | `-Exclude '*\Edge\NetworkPredictionOptions'` |
| Power | setting key | `-Undo -Only GraphicsAC, TurboAC` |

Power keys: `TurboDC`, `EppDC`, `TurboAC`, `EnergySaver`, `PcieAspm`, `UsbSuspend`, `WifiPower`, `GraphicsDC`, `GraphicsAC`, `WakeTimers`, `HibernateIdle`, `LidHibernate`, `NetStandby`, `MaintenanceWake`.

## Optional policies

Turned on one by one with `-OptionalItem <name>` (in the GUI: the "opt." ticks on the **Policies** tab), undone with `-Undo -Only`.

**Background Store apps** (`LetAppsRunInBackground`): see step 4 of the [console run order](#console-run-order).

**OneDrive** without sync (`-OptionalItem DisableFileSyncNGSC`). OneDrive stops syncing files and disappears from the left pane of File Explorer; `%UserProfile%\OneDrive` stays as an ordinary folder. OneDrive itself is not removed (it is not a Store app); to remove it: `winget uninstall Microsoft.OneDrive`. If you use OneDrive, first, in its settings:

- "Sync and back up" → "Advanced settings" → "Download all files": on-demand files will not open without sync;
- "Manage back up" → turn off all folders: otherwise Desktop and Documents keep pointing into the OneDrive folder.

**Location** by policy (`-OptionalItem DisableLocation`) is turned off for Windows and all apps, stronger than the optional `lfsvc` service in `LeanWin-Services.ps1`. Automatic time zone, "Find my device" and location in apps stop working. Sensors (screen rotation, auto brightness) are not affected.

**"Recommended" in Start** (`-OptionalItem HideRecommendedSection`) hides the whole section, recent files included. Ads and tips in it are already off in the main list.

**Online speech recognition** (`-OptionalItem HasAccepted`) stops sending dictation audio to Microsoft. It does not affect the battery (audio is sent only while dictating), but voice typing with Win+H stops working. Voice access and live captions work locally and are not affected.

**OneDrive folder backup** (`-OptionalItem KFMBlockOptIn`): OneDrive stops offering to "back up important folders" (Desktop, Documents, Pictures), and it cannot be turned on. A backup already turned on keeps working.

**Edge sign-in** (`-OptionalItem BrowserSignin`): you cannot sign in to Edge, so there are no prompts to sign in and turn on sync. Passwords, favorites and history stay on this device only. A signed-in profile may be signed out: first make sure you do not need sync.

**Windows Update** "notify before download" (`-OptionalItem AUOptions`, `AUOptions=2`). Updates are found, but downloaded only when you press "Download and install": check them every 1–2 weeks on the charger ([Maintenance](#maintenance)).

If `AUOptions=2` was set by hand before the scripts, the GUI shows it ticked and "in place", but the script did not change it and cannot undo it: unticking changes nothing. To let the script manage it, delete the value once and apply again:

```
Remove-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU' -Name AUOptions
.\LeanWin-Policies.ps1 -OptionalItem AUOptions
```

**Memory integrity** (`-OptionalItem Enabled`): the same as Windows Security → Device security → Core isolation → "Memory integrity": off. Makes the system faster, most of all on older CPUs, but weakens kernel protection against malicious drivers. Windows Security shows a warning. Takes effect after a restart; does not work if memory integrity was turned on with a UEFI lock.

**Defender scans** (`-OptionalItem LowCpuPriority`): scheduled scans run at low priority and get in the way less. Real-time protection does not change. Defender itself is not turned off: Windows 11 blocks that, and without a replacement the device would be left without antivirus.

**Visual effects** (`-OptionalItem EnableTransparency, TaskbarAnimations, MinAnimate`): no transparency, no taskbar animations and no minimize/maximize animations. Small saving, but the interface feels more responsive. The animations change after signing out.

## Manual settings

A script cannot set these reliably. Each takes less than a minute.

### Power and display

- Settings → System → Power & battery → Power mode: on battery "Best power efficiency", or "Recommended" if there is no such mode (for example on Surface); plugged in "Balanced" or "Best performance" (for games and builds).
- Settings → System → Display → Brightness: "Change brightness based on content" → "On battery only".
- Keyboard backlight: turn it off when you do not need it.

### Network and updates

- Network → Wi-Fi → your network → "Metered connection": on, for every network you use on battery.
- Windows Update → Advanced options → "Download updates over metered connections": off.
- Router: turn on WMM and WMM Power Save (U-APSD).

### Background and startup

- Task Manager → Startup apps: disable everything you do not need right after sign-in.
- If `LetAppsRunInBackground` is not applied: Apps → the app → Advanced options → Background app permissions → "Never", for each one you do not need.
- Store → profile → Settings → App updates: pause for 5 weeks (a backup to the policy).

### Widgets (through gpedit)

The `AllowNewsAndInterests` policy (turns Widgets off) cannot be written from PowerShell, not even by an administrator: the UCPD driver (User Choice Protection Driver) blocks it, so `LeanWin-Policies.ps1` prints a warning for it. UCPD does not stop the Group Policy editor:

- `gpedit.msc` → Computer Configuration → Administrative Templates → Windows Components → Widgets → "Allow widgets": **Disabled**. Then `gpupdate /force`.

After that the GUI and LeanWinCheck show the item "in place". To undo, set it back to "Not configured" in gpedit.

### Look and search

- Personalization → Lock screen: "Picture" instead of Spotlight, lock screen status: "None".
- Personalization → Background: not "Windows spotlight".
- Privacy & security → Searching Windows → Find my files: "Classic".
- Edge → Extensions: remove the ones you do not need.

## Sleep and screen

After all the scripts, the biggest drains are the screen, sleep without deep idle (HW DRIPS) and background desktop programs. A script cannot fix these, but each item below gives more than any disabled service.

### Screen

- Brightness on battery no higher than 40–50 %: the backlight usually uses the most.
- With Intel graphics: Intel Graphics Command Center → System → Power → "Display Power Savings": on. If the app is not installed, get it from the Store.
- Settings → System → Display → HDR → "Video playback": "Optimize for battery life". If that item is not there: Apps → Video playback → "Optimize for battery life".
- A dark theme does not save battery on LCD (it does on OLED).

### Sleep

- **Firmware and drivers.** Windows Update → Advanced options → Optional updates: install the manufacturer's firmware and drivers. On Surface, the driver pack (MSI) for your model from the Microsoft site is more reliable. LeanWinCheck shows the firmware and Wi-Fi driver versions.
- **Bluetooth**: turn it off when you do not need the pen button or a mouse. Drawing with the pen works without Bluetooth.
- **Hibernation instead of sleep.** If sleep cannot be fixed, `-HibernateOnLid` removes the drain while closed completely.
- **What not to do.** Do not turn on S3 (`PlatformAoAcOverride` and similar tweaks): most Modern Standby devices do not have it in the firmware, and the device may stop waking up or stop sleeping at all.

## What to expect

### What changes in daily use

| Where | What you will notice |  |
| --- | --- | --- |
| CPU on battery | No higher than base clock. Heavy tasks (builds, video export) are slower; on the charger everything is as before. With `-KeepTurbo` the clock rises for short bursts, with less saving. | trade-off |
| Energy Saver | Turns on by itself at 40 %: dimmer screen, less background work. | expected |
| Edge | "Your browser is managed by your organization"; no sidebar, Copilot, MSN feed or picture of the day; tabs sleep after 5 minutes; a closed Edge does not stay in memory. Cold start is a bit slower, and pages without preloading open a bit slower. | expected |
| Windows Update (with `-OptionalItem AUOptions`) | Does not download by itself: updates it finds wait for "Download and install". | your responsibility |
| Microsoft Store | Does not update apps by itself. By hand: Library → "Get updates". | your responsibility |
| Games | No Xbox, Game Bar (Win+G), game recording or Xbox controllers. Store and Game Pass games and Minecraft with Xbox sign-in will not work. | not reversible without reinstalling |
| Store apps | With `LetAppsRunInBackground`: no notifications while the app is closed. | trade-off |
| Search | Local results only, no Bing, cloud or "highlights". On battery the index is not updated; new files are found after charging. | expected |
| Start, Settings, lock screen | No tips, recommendations, ads or silent installs of promoted apps. | expected |
| Sleep on battery | Scheduled tasks and maintenance no longer wake the device. Updates and maintenance run on the charger or while you work. | expected |
| With `-HibernateOnLid` | Close the lid and the device hibernates: it opens in 10–15 seconds, at the sign-in screen. | trade-off |
| Upgrade to the next Windows version | Without Appraiser the 27H2 offer may come later. Before upgrading, run `.\LeanWin-Tasks.ps1 -Undo`. | remember |

### What it will not do

Policies and services do not fix the main drain in sleep. HW DRIPS = 0 % in the sleep study means the CPU never sleeps deeply and sleep drains noticeably more than normal; hibernation after an hour limits the loss. That is solved separately, with the test in [Checking the result](#checking-the-result). Settings do not replace a worn battery; its capacity is in the battery report.

## Checking the result

### Right after the restart

```
# With AUOptions: Windows Update waits for you (expected 2)
(New-Object -ComObject Microsoft.Update.AutoUpdate).Settings.NotificationLevel

# Turbo off on battery (expected DC = 0x00000000)
powercfg /qh SCHEME_CURRENT SUB_PROCESSOR PERFBOOSTMODE | Select-Object -Last 3

# Intel graphics on battery: Maximum Battery Life (expected DC = 0x00000002)
powercfg /qh SCHEME_CURRENT 44f3beca-a7c0-460e-9df2-bb8b99e0cba6 3619c3f2-afb2-4afc-b0e9-e7fef372de36 | Select-Object -Last 3

# with -MaxPerformanceOnAC, in the same command the second-to-last line (AC) = 0x00000000

# Wake timers off on battery (expected DC = 0x00000000)
powercfg /qh SCHEME_CURRENT SUB_SLEEP RTCWAKE | Select-Object -Last 3
```

`.\LeanWinCheck.ps1` shows the current power values and the power mode, and its "Tweak state" section shows what was reset. The scripts do not change the power mode itself.

- In Edge, open `edge://policy`: the policies should have status OK. "Ignored" for Copilot policies on work profiles is normal.
- On battery, put some load on the CPU and watch Task Manager → Performance: the speed should not go much above base (with `-KeepTurbo` it does in bursts, that is normal). If it does without `-KeepTurbo`, check the power mode on battery.
- Check the pen, touch, screen rotation, Windows Hello, a Bluetooth mouse and the camera.

### After 15 minutes idle

Close Edge and other programs, leave the screen on and measure CPU use per process over 60 seconds:

```
$n = [Environment]::ProcessorCount; $acc = @{}; $k = 30
1..$k | ForEach-Object {
    Get-CimInstance Win32_PerfFormattedData_PerfProc_Process |
        Where-Object { $_.Name -notin '_Total','Idle' } |
        ForEach-Object { $acc["$($_.Name) [$($_.IDProcess)]"] += $_.PercentProcessorTime }
    Start-Sleep 2
}
$acc.GetEnumerator() |
    ForEach-Object { [pscustomobject]@{ Process = $_.Key; AvgCPU = [math]::Round($_.Value / $k / $n, 2) } } |
    Sort-Object AvgCPU -Descending | Select-Object -First 15

powercfg /energy /duration 300 /output "$env:USERPROFILE\Desktop\energy.html"
```

Goal: average use in the energy report below 2–3 %, and no process constantly above 1 %. WmiPrvSE at the top is caused by the measurement itself; ignore it.

### Sleep test: what blocks HW DRIPS

1. Turn on airplane mode and close the lid for about 40 minutes.
2. Run `powercfg /sleepstudy /output "$env:USERPROFILE\Desktop\sleep.html"`.
3. If HW DRIPS in the last session is above 0 %, Wi-Fi or Bluetooth is the cause: apply `.\LeanWin-Power.ps1 -DisconnectedStandby`.
4. If HW DRIPS is still 0 %, repeat the test with USB devices unplugged.
5. If that does not help either, open that session in `sleep.html`, the "Top Offenders" block: it shows what keeps the device awake. `powercfg /requests` (also in LeanWinCheck) shows what blocks sleep right now.

### After 2–3 days of normal use

```
powercfg /batteryreport /output "$env:USERPROFILE\Desktop\battery.html"
powercfg /sleepstudy   /output "$env:USERPROFILE\Desktop\sleep.html"
Get-WinEvent -LogName 'Microsoft-Windows-WindowsUpdateClient/Operational' -MaxEvents 30 |
    Where-Object Id -in 26, 41, 19 | Format-Table TimeCreated, Id, Message -Wrap
```

With AUOptions, the Windows Update log should have no "downloaded" (Id 41) at times when you did not press anything. In the battery report, compare the drain with the screen on before and after, and the estimated battery life.

## Undo

Undo in reverse order: what you applied last, undo first. Each `-Undo` puts back only what that script changed.

| What to put back | Command |
| --- | --- |
| Power | `.\LeanWin-Power.ps1 -Undo` |
| Policies and settings | `.\LeanWin-Policies.ps1 -Undo` |
| Scheduled tasks | `.\LeanWin-Tasks.ps1 -Undo` |
| Services | `.\LeanWin-Services.ps1 -Undo` |
| Apps | Microsoft Store, search by name. The list of removed apps: `C:\ProgramData\LeanWin\apps-removed.json` |
| Everything at once, back to the baseline snapshot | `.\LeanWinSnapshot.ps1 -Mode Restore -Snapshot <name> -DryRun`, then without `-DryRun` |
| If Windows does not start | Recovery environment → System Restore → the "LeanWin …-baseline" restore point |

`.\LeanWinSnapshot.ps1 -Mode List` shows the snapshot names. Restore first saves the current state to a `pre-restore-*` snapshot, so the restore itself can be undone. `-Mode Remove -Snapshot <name>` removes a snapshot you no longer need, together with its restore point.

## Maintenance

### Every 1–2 weeks, on the charger

- With AUOptions: Windows Update → "Check for updates" → "Download and install" → restart.
- Store → Library → "Get updates".
- Extend the Store update pause if it has run out.

### Before a big Windows update

- `.\LeanWin-Tasks.ps1 -Undo`, so that Appraiser checks compatibility.
- A new snapshot: `.\LeanWinSnapshot.ps1 -Label before-upgrade`.
- After the update, run `.\LeanWinCheck.ps1 -CpuSeconds 0` and look at the "Tweak state" section: `DIFFERENT` rows are what was reset. Run the matching script again (the original values in the backups are kept).

## Do you need Win11Debloat?

No. The scripts already do everything Win11Debloat, WinUtil or O&O ShutUp10++ offer for battery and privacy: telemetry, Copilot and Recall, cloud AI in Paint and Notepad, Bing in search, tips and ads, Widgets, Edge, Xbox, app removal. Of Win11Debloat's privacy items, two are missing here: Store suggestions in search (it blocks access to the Store database with an ACL deny, which is too crude) and turning off Copilot+ PC features such as Click to Do (they exist only on devices with an NPU). The rest of such tools is about looks: the classic context menu, taskbar buttons, File Explorer views. That does nothing for the battery.

Why running one on top is a problem:

- Their changes are not in the `-Undo` backups, and shared settings go back to the wrong value on undo.
- Some of their tweaks are harmful specifically for laptops and tablets.

If you still want the looks:

1. `.\LeanWinSnapshot.ps1 -Label before-debloat`
2. Win11Debloat in Custom mode, ticking only interface items. Its GUI ticks the items our scripts already applied. **Do not untick them**: unticking an applied item means "revert", and it puts values back past our backups.
3. Never apply:
   - "Disable Modern Standby Networking" (on by default): the policy turns off the network in sleep, also on the charger, and overrides `LeanWin-Power.ps1`;
   - the default app removal: its list includes Journal (pen notes), Clock, Sound Recorder, Sticky Notes and Quick Assist;
   - turning off Modern Standby (S3, `PlatformAoAcOverride`);
   - removing Edge or WebView2;
   - bulk service tweaks (WinUtil "Advanced");
   - turning off sensor, Bluetooth and pen input services;
   - turning off Windows Update and Defender.
4. `.\LeanWinSnapshot.ps1 -Mode Compare -Before <before-debloat snapshot name>`: what exactly changed.

## What is not touched

These components are needed by a laptop, a tablet or for security; the scripts leave them alone:

| Component | Why it stays |
| --- | --- |
| Pen and touch input, sensors, HID | Pen, handwriting, touch keyboard, screen rotation, auto brightness, buttons |
| Bluetooth and device pairing | Mouse, pen button |
| Windows Hello, camera | Face sign-in, cameras |
| Wi-Fi, network, data usage | Connectivity, metered connections |
| Windows Update, Delivery Optimization (HTTP only), WaaSMedic | Security updates, firmware and drivers |
| Defender (except file sample uploads), firewall, SmartScreen, phishing protection in Edge | Protection. Defender's cloud check stays, but whole files are not sent to Microsoft (`SubmitSamplesConsent=2`) |
| Windows search | Finding files (on battery from the existing index only) |
| Diagnostic Policy Service (DPS) and SRUM | Without them the battery report and sleep study show no data |
| Surface app (if present), Store, App Installer (winget), Photos, Camera, Snipping Tool, Whiteboard/Journal, Paint, Notepad | Pen settings, installing programs, everyday tools |
| Disk optimization, licensing and input tasks | TRIM for SSD, activation, handwriting recognition |
