# Daily Space Wallpaper for Windows 11

A Windows port of the GNOME extension. Every day it sets a new space image from the
[NASA Image and Video Library](https://images.nasa.gov/) as both your **desktop
wallpaper** and your **lock screen**. It uses the same topics, filters and
screen-size matching as the GNOME version.

It's plain PowerShell: nothing to install, no admin rights, no API key.

## Install

```powershell
git clone https://github.com/piplus2/gnome-daily-space-wallpaper.git
cd gnome-daily-space-wallpaper\windows
powershell -ExecutionPolicy Bypass -File .\Install.ps1
```

The installer:

1. copies `DailySpaceWallpaper.ps1` to `%LOCALAPPDATA%\DailySpaceWallpaper\`;
2. registers a scheduled task, **Daily Space Wallpaper**. It runs at logon and every
   15 minutes, hidden, so it also catches up after sleep or time offline. The
   wallpaper still changes only once per day;
3. adds Start menu shortcuts (the stand-in for the GNOME panel menu):
   **New Space Wallpaper**, **View Wallpaper on NASA Site**, **Open Wallpaper Folder**
   and **Space Wallpaper Settings**;
4. sets the first wallpaper straight away.

Turn off Windows Spotlight and any other wallpaper changer (Settings → Personalization →
Background / Lock screen), otherwise they will overwrite each other.

## Uninstall

```powershell
powershell -ExecutionPolicy Bypass -File .\Uninstall.ps1            # keeps downloaded images
powershell -ExecutionPolicy Bypass -File .\Uninstall.ps1 -RemoveData
```

## Settings

`%LOCALAPPDATA%\DailySpaceWallpaper\config.json` (open it with the **Space Wallpaper
Settings** shortcut):

| Key | Default | Meaning |
| --- | --- | --- |
| `categories` | all four | Any of `deep-space`, `solar-system`, `earth`, `milky-way` |
| `resolution` | `auto` | `auto` (largest monitor, up to 4K), `1080p`, `1440p` or `4k` |
| `keepCount` | `10` | Downloaded wallpapers to keep on disk (1–100) |
| `setDesktop` | `true` | Change the desktop wallpaper |
| `setLockScreen` | `true` | Change the lock screen image |

## Command line

```powershell
$s = "$env:LOCALAPPDATA\DailySpaceWallpaper\DailySpaceWallpaper.ps1"
powershell -ExecutionPolicy Bypass -File $s            # update if not done today
powershell -ExecutionPolicy Bypass -File $s -Force     # new wallpaper now
powershell -ExecutionPolicy Bypass -File $s -Info      # title, credit, NASA page, last error
powershell -ExecutionPolicy Bypass -File $s -OpenPage
powershell -ExecutionPolicy Bypass -File $s -NoApply   # download only, for testing
```

The log is in `%LOCALAPPDATA%\DailySpaceWallpaper\log.txt`.

## How it differs from the GNOME version

| GNOME | Windows |
| --- | --- |
| GSettings `org.gnome.desktop.background`, *Zoom* | `SystemParametersInfo`, *Fill* style |
| — | Lock screen through the WinRT `LockScreen` API |
| GLib timer inside GNOME Shell | Task Scheduler (every 15 min + at logon) |
| Panel menu | Start menu shortcuts and `-Info` |
| libadwaita preferences | `config.json` |
| GdkPixbuf scaling | System.Drawing (high-quality bicubic, JPEG quality 92) |

Notes:

- The script runs under Windows PowerShell 5.1 (`powershell.exe`), because the lock
  screen API is only available there. If you start it from PowerShell 7, it relaunches
  itself under 5.1.
- It sets `JPEGImportQuality` to 100 under `HKCU\Control Panel\Desktop` so Windows
  doesn't recompress the wallpaper at 85% quality.
- Multiple monitors all get the same image.
