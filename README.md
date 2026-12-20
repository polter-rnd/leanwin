# LeanWin

English | [Русский](README.ru.md)

LeanWin debloats and tunes Windows 11 using only built-in Windows settings. You get less telemetry and fewer ads, fewer background processes, a more responsive system and longer battery life. Every change is backed up first and can be undone, one item at a time or all at once.

Use the GUI, or run the same PowerShell scripts from a console.

## Screenshots

| | | |
| :---: | :---: | :---: |
| <a href="screenshots/services.png"><img src="screenshots/services.png" alt="Services"></a><br><b>Services</b> | <a href="screenshots/tasks.png"><img src="screenshots/tasks.png" alt="Scheduled tasks"></a><br><b>Scheduled tasks</b> | <a href="screenshots/policies.png"><img src="screenshots/policies.png" alt="Policies"></a><br><b>Policies</b> |
| <a href="screenshots/power.png"><img src="screenshots/power.png" alt="Power (battery)"></a><br><b>Power (battery)</b> | <a href="screenshots/apps.png"><img src="screenshots/apps.png" alt="Apps"></a><br><b>Apps</b> | <a href="screenshots/snapshots.png"><img src="screenshots/snapshots.png" alt="Snapshots"></a><br><b>Snapshots</b> |

## What it does

- **Debloat.** Removes preinstalled apps you rarely need (Xbox, Copilot, News, Weather, Clipchamp, Solitaire and others). Turns off services and scheduled tasks for telemetry, Xbox, maps, error reports and the like.
- **Privacy.** Turns off telemetry, Copilot and Recall, cloud AI in Paint and Notepad, Bing in Windows search, ads and suggestions in Start, Settings and the lock screen, Edge telemetry and promotions.
- **Less background work.** Limits Store apps in the background (optional), indexing on battery, Store auto-updates, Delivery Optimization peering and wake-ups for maintenance. Optional: visual effects, memory integrity.
- **Battery.** Power settings on battery: Turbo Boost, PCI Express and USB power saving, Wi-Fi power saving, Intel graphics, wake timers, hibernation after an hour of sleep, Energy Saver.

## Why it is safe

- **Standard Windows mechanisms only:** service startup types, scheduled tasks, standard policy and registry values, `powercfg`, and app removal through Windows itself. No patched system files, no third-party drivers or services. Defender, Windows Update and SmartScreen stay on.
- **Backup before every change.** The original value is saved before each change, so `-Undo` works even after an interrupted run, and you can undo a single item.
- **Snapshots.** A snapshot saves services, tasks, apps, the power scheme and the registry keys LeanWin touches, and creates a Windows restore point. Restore it, or compare two snapshots to see what changed.
- **Nothing hidden.** Preview (DryRun) shows every change first. The GUI shows the exact commands it runs and saves them with a log.
- **Keeps what a laptop or tablet needs:** pen, touch, sensors and screen rotation, Bluetooth, Windows Hello, camera, Wi-Fi.
- **Easy to re-apply after Windows updates.** If a big update resets some settings, the GUI shows them in yellow and one Apply puts them back.

Removed apps are the one thing the scripts cannot bring back: reinstall them from Microsoft Store.

## Quick start

You need Windows 11 with the built-in Windows PowerShell 5.1 and an administrator account. LeanWin was tested on a Surface Pro 5 with Windows 11 26H2 and works on any Windows 11 PC; the power settings matter mostly on battery devices.

1. Download the repository (**Code → Download ZIP**) and extract it into one folder.
2. In that folder, open PowerShell and unblock the files, otherwise Smart App Control blocks them:
   ```
   Get-ChildItem | Unblock-File
   ```
3. Double-click `LeanWin.cmd` and confirm the administrator prompt.
4. Go through the tabs. A tick means "keep this tweaked". Optional items (marked "opt.") start unticked.
5. Press **Preview (DryRun)** to see what would change, then **Apply**. A snapshot with a restore point is taken first.
6. Restart Windows.

To undo something, untick it and press Apply, or restore a snapshot on the **Snapshots** tab. The language (EN/RU) is switched at the top right.

## What changes

| Script | What it does | Undo |
| --- | --- | --- |
| `LeanWin-Services.ps1` | Disables telemetry, maps, parental controls, Insider, error reporting and Xbox services. Optional: SysMain, print spooler, location, Wallet/NFC payments. | `-Undo` |
| `LeanWin-Tasks.ps1` | Disables 31 scheduled tasks: compatibility appraiser, CEIP, device census, Feedback, Maps, error reports, Xbox saves, Office telemetry. | `-Undo` |
| `LeanWin-Policies.ps1` | About 120 policies and user settings: privacy, Copilot and Recall, search, ads and tips, Edge, Store, indexing, Game DVR. 13 optional items, such as background Store apps, Windows Update download prompts and OneDrive sync. | `-Undo` |
| `LeanWin-Power.ps1` | Battery settings (see above). Switches: keep Turbo with an EPP value, hibernate when the lid closes, no network in sleep, maximum performance when plugged in. | `-Undo` |
| `LeanWin-Apps.ps1` | Removes the apps listed in the script for all users and from the image; more with `-IncludeOptional`, any other one by name. Store, App Installer, Windows Security, codecs and system components are never removed. | Reinstall from Store |
| `LeanWinSnapshot.ps1` | Saves, lists, compares, restores and removes snapshots. | It is the undo |
| `LeanWinCheck.ps1` | Read-only report: power, what blocks sleep, hypervisor and VBS, startup programs, drivers, which tweaks are in place, top CPU processes. | Not needed |

The GUI (`LeanWin.cmd`, `LeanWinGui.ps1`, `LeanWinGui.xaml` and the two `LeanWinGui.*.psd1` text files) changes nothing by itself: it builds the script commands and runs them in a visible PowerShell window.

## What stays untouched

Pen and touch input, sensors, Bluetooth, Windows Hello and the camera, Wi-Fi, Windows Update, Defender (only sample uploads are turned off), the firewall and SmartScreen, Windows search, the diagnostic services behind battery and sleep reports, and everyday apps such as Store, Photos, Camera, Snipping Tool, Paint and Notepad. The full list is in the [guide](docs/GUIDE.md#what-is-not-touched).

## Command line

Each script runs on its own from an administrator PowerShell in the LeanWin folder. The five tweak scripts (Services, Tasks, Policies, Power, Apps) accept:

- `-DryRun`: show what would change, change nothing;
- `-Undo`: put back what the script changed (all except Apps);
- `-Exclude <names>`: skip items (wildcards allowed);
- `-Undo -Only <names>`: undo only these items (all except Apps).

A minimal run, each step first with `-DryRun`:

```
Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass -Force
.\LeanWinSnapshot.ps1 -Label baseline
.\LeanWin-Services.ps1
.\LeanWin-Tasks.ps1
.\LeanWin-Policies.ps1
.\LeanWin-Power.ps1
.\LeanWin-Apps.ps1
Restart-Computer
```

Apps go last because they are the only thing `-Undo` cannot bring back. All switches and options are in the [guide](docs/GUIDE.md#console-run-order).

## Documentation

The [guide](docs/GUIDE.md) covers the rest:

- [The GUI in detail](docs/GUIDE.md#the-gui-in-detail)
- [Preparation](docs/GUIDE.md#preparation) and the [console run order](docs/GUIDE.md#console-run-order)
- [Optional policies](docs/GUIDE.md#optional-policies)
- [Manual settings](docs/GUIDE.md#manual-settings) and [sleep and screen](docs/GUIDE.md#sleep-and-screen)
- [What to expect](docs/GUIDE.md#what-to-expect) and [checking the result](docs/GUIDE.md#checking-the-result)
- [Undo](docs/GUIDE.md#undo) and [maintenance](docs/GUIDE.md#maintenance)
- [Do you need Win11Debloat?](docs/GUIDE.md#do-you-need-win11debloat)

## License

[MIT](LICENSE)
