# SPDX-License-Identifier: MIT
#Requires -Version 5.1
<#
.SYNOPSIS
    Installs Daily Space Wallpaper for the current user (no admin rights needed).

.DESCRIPTION
    Copies the script to %LOCALAPPDATA%\DailySpaceWallpaper, registers a
    scheduled task that checks every 15 minutes and at logon whether a new
    day has started, adds Start menu shortcuts, and sets the first wallpaper.

    Run:  powershell -ExecutionPolicy Bypass -File .\Install.ps1
#>
[CmdletBinding()]
param(
    # Register the task and shortcuts but don't change the wallpaper now.
    [switch]$NoRun
)

$ErrorActionPreference = 'Stop'

$TaskName = 'Daily Space Wallpaper'
$AppDir = Join-Path $env:LOCALAPPDATA 'DailySpaceWallpaper'
$Script = Join-Path $AppDir 'DailySpaceWallpaper.ps1'
$StartMenuDir = Join-Path ([Environment]::GetFolderPath('Programs')) 'Daily Space Wallpaper'
$PowerShell = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
$Conhost = "$env:SystemRoot\System32\conhost.exe"

New-Item -ItemType Directory -Force -Path $AppDir | Out-Null
Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'DailySpaceWallpaper.ps1') -Destination $Script -Force
Unblock-File -LiteralPath $Script -ErrorAction SilentlyContinue
Write-Host "Installed script to $Script"

# `conhost --headless` runs PowerShell without flashing a console window.
function Get-Arguments([string]$Switch) {
    "--headless `"$PowerShell`" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$Script`" $Switch".Trim()
}

# --- Scheduled task --------------------------------------------------------

$action = New-ScheduledTaskAction -Execute $Conhost -Argument (Get-Arguments '')
# Every 15 minutes (catches up after sleep or being offline); the script
# itself only changes the wallpaper once per day.
$repeat = New-ScheduledTaskTrigger -Once -At (Get-Date).Date -RepetitionInterval (New-TimeSpan -Minutes 15)
$logon = New-ScheduledTaskTrigger -AtLogOn -User "$env:USERDOMAIN\$env:USERNAME"
$logon.Delay = 'PT30S'
$settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
    -ExecutionTimeLimit (New-TimeSpan -Minutes 30) -MultipleInstances IgnoreNew
# Must run in the user's interactive session to be able to change the desktop.
$principal = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -LogonType Interactive -RunLevel Limited
$description = 'Sets a new space wallpaper and lock screen image from the NASA Image Library every day.'

try {
    Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $repeat, $logon -Settings $settings `
        -Principal $principal -Description $description -Force | Out-Null
} catch {
    # Some systems only let administrators create logon triggers; the
    # 15-minute trigger alone is enough.
    Write-Warning "Could not add a logon trigger ($($_.Exception.Message)); using the 15-minute trigger only."
    Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $repeat -Settings $settings `
        -Principal $principal -Description $description -Force | Out-Null
}
Write-Host "Registered scheduled task '$TaskName'"

# --- Start menu shortcuts (stand-ins for the GNOME panel menu) --------------

New-Item -ItemType Directory -Force -Path $StartMenuDir | Out-Null
$shell = New-Object -ComObject WScript.Shell
$shortcuts = @(
    @{ Name = 'New Space Wallpaper';        Switch = '-Force';      Icon = 'imageres.dll,-5346' }
    @{ Name = 'View Wallpaper on NASA Site'; Switch = '-OpenPage';   Icon = 'imageres.dll,-1024' }
    @{ Name = 'Open Wallpaper Folder';      Switch = '-OpenFolder'; Icon = 'imageres.dll,-108' }
    @{ Name = 'Space Wallpaper Settings';   Switch = '-Settings';   Icon = 'imageres.dll,-114' }
)
foreach ($s in $shortcuts) {
    $lnk = $shell.CreateShortcut((Join-Path $StartMenuDir "$($s.Name).lnk"))
    $lnk.TargetPath = $Conhost
    $lnk.Arguments = Get-Arguments $s.Switch
    $lnk.WorkingDirectory = $AppDir
    $lnk.IconLocation = "$env:SystemRoot\System32\$($s.Icon)"
    $lnk.Save()
}
Write-Host "Added Start menu shortcuts in $StartMenuDir"

# --- First wallpaper --------------------------------------------------------

if (-not $NoRun) {
    Write-Host 'Fetching the first wallpaper...'
    & $PowerShell -NoProfile -ExecutionPolicy Bypass -File $Script -Force
    & $PowerShell -NoProfile -ExecutionPolicy Bypass -File $Script -Info
}

Write-Host ''
Write-Host 'Done. If you use Windows Spotlight or another wallpaper changer, turn it off,'
Write-Host 'otherwise the two will overwrite each other.'
