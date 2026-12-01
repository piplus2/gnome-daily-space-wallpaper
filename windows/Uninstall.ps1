# SPDX-License-Identifier: MIT
#Requires -Version 5.1
<#
.SYNOPSIS
    Removes the Daily Space Wallpaper scheduled task and Start menu shortcuts.
    The current wallpaper stays until you change it.

    Run:  powershell -ExecutionPolicy Bypass -File .\Uninstall.ps1 [-RemoveData]
#>
[CmdletBinding()]
param(
    # Also delete the downloaded wallpapers, settings and log.
    [switch]$RemoveData
)

$ErrorActionPreference = 'Stop'

$TaskName = 'Daily Space Wallpaper'
$AppDir = Join-Path $env:LOCALAPPDATA 'DailySpaceWallpaper'
$StartMenuDir = Join-Path ([Environment]::GetFolderPath('Programs')) 'Daily Space Wallpaper'

if (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue) {
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
    Write-Host "Removed scheduled task '$TaskName'"
}
if (Test-Path -LiteralPath $StartMenuDir) {
    Remove-Item -LiteralPath $StartMenuDir -Recurse -Force
    Write-Host 'Removed Start menu shortcuts'
}
if ($RemoveData -and (Test-Path -LiteralPath $AppDir)) {
    Remove-Item -LiteralPath $AppDir -Recurse -Force
    Write-Host "Removed $AppDir"
} elseif (Test-Path -LiteralPath $AppDir) {
    Write-Host "Kept $AppDir (use -RemoveData to delete it)"
}
