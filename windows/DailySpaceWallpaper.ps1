# SPDX-License-Identifier: MIT
#Requires -Version 5.1
<#
.SYNOPSIS
    Sets a new space-themed desktop wallpaper and lock screen image every day,
    picked at random from the NASA Image and Video Library.

.DESCRIPTION
    Windows port of the Daily Space Wallpaper GNOME Shell extension.
    Run without arguments (the scheduled task does this every 15 minutes) and it
    changes the wallpaper at most once per day. Settings live in
    %LOCALAPPDATA%\DailySpaceWallpaper\config.json.

.PARAMETER Force
    Pick a new image now, even if the wallpaper was already changed today.
.PARAMETER NoApply
    Download and prepare an image but don't set it (for testing).
.PARAMETER Info
    Show the current image and the result of the last update.
.PARAMETER OpenPage
    Open the current image's page on the NASA Image Library.
.PARAMETER OpenFolder
    Open the folder holding the downloaded wallpapers.
.PARAMETER Settings
    Open config.json in Notepad.
#>
[CmdletBinding(DefaultParameterSetName = 'Update')]
param(
    [Parameter(ParameterSetName = 'Update')][switch]$Force,
    [Parameter(ParameterSetName = 'Update')][switch]$NoApply,
    [Parameter(ParameterSetName = 'Info')][switch]$Info,
    [Parameter(ParameterSetName = 'OpenPage')][switch]$OpenPage,
    [Parameter(ParameterSetName = 'OpenFolder')][switch]$OpenFolder,
    [Parameter(ParameterSetName = 'Settings')][switch]$Settings
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'   # Invoke-WebRequest is very slow with a progress bar in 5.1

# The lock screen API (WinRT) is only reachable from Windows PowerShell 5.1,
# so if we were started from PowerShell 7, hand over to powershell.exe.
if ($PSVersionTable.PSEdition -eq 'Core') {
    $forward = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $PSCommandPath)
    foreach ($p in $PSBoundParameters.GetEnumerator()) {
        if ($p.Value -is [System.Management.Automation.SwitchParameter] -and $p.Value) { $forward += "-$($p.Key)" }
    }
    & "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" @forward
    exit $LASTEXITCODE
}

[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

# ---------------------------------------------------------------------------
# Constants (same values as the GNOME extension)
# ---------------------------------------------------------------------------

$DataDir      = Join-Path $env:LOCALAPPDATA 'DailySpaceWallpaper'
$WallpaperDir = Join-Path $DataDir 'wallpapers'
$ConfigPath   = Join-Path $DataDir 'config.json'
$StatePath    = Join-Path $DataDir 'state.json'
$LogPath      = Join-Path $DataDir 'log.txt'
$PartFile     = Join-Path $WallpaperDir '.download.part'

$UserAgent = 'daily-space-wallpaper-windows'
$SearchUrl = 'https://images-api.nasa.gov/search'
$DetailsUrl = 'https://images.nasa.gov/details/'
$PageSize = 100
$MaxPage = 100              # the API returns at most 10,000 results per query
$Attempts = 6               # random (query, page) pairs to try before settling
$MinWidth = 1920
$MinHeight = 1080
$MinAspect = 1.3
$MaxAspect = 2.5
$MaxDownloadBytes = 80 * 1000 * 1000
$JpegQuality = 92
$RecentIdsToRemember = 200
$MaxTarget = @{ Width = 3840; Height = 2160 }
$ResolutionPresets = @{
    '1080p' = @{ Width = 1920; Height = 1080 }
    '1440p' = @{ Width = 2560; Height = 1440 }
    '4k'    = @{ Width = 3840; Height = 2160 }
}

$DefaultConfig = [ordered]@{
    categories    = @('deep-space', 'solar-system', 'earth', 'milky-way')
    resolution    = 'auto'      # auto | 1080p | 1440p | 4k
    keepCount     = 10
    setDesktop    = $true
    setLockScreen = $true
}

# Search results are noisy, so a result is only kept if it was published by
# one of the category's NASA centres and its title or keywords match.
$Categories = @(
    @{
        Id = 'deep-space'; Title = 'Deep space'
        Centers = @('JPL', 'GSFC', 'MSFC', 'ARC')
        Match = 'nebula|galax|cluster|supernova|star[- ]forming|stellar|stars\b|cosmic|universe'
        Queries = @('nebula', 'galaxy', 'star cluster', 'supernova remnant', 'star-forming region',
                    'Hubble image', 'Webb image', 'Spitzer infrared image')
    },
    @{
        Id = 'solar-system'; Title = 'Solar System'
        Centers = @('JPL', 'GSFC', 'ARC')
        Match = 'jupiter|jovian|saturn|mars|martian|pluto|moon|lunar|planet|crater|europa|titan|enceladus|\bio\b|rings?\b'
        Queries = @('Jupiter Juno', 'Saturn Cassini', 'Mars landscape', 'Pluto', 'Moon surface')
    },
    @{
        Id = 'earth'; Title = 'Earth from orbit'
        Centers = @('JSC', 'GSFC')
        Match = 'earth|aurora|airglow|city lights|horizon|limb|orbit|space station|\biss\d|expedition'
        Queries = @('aurora', 'earth observation ISS', 'night lights earth', 'sunrise orbit')
    },
    @{
        Id = 'milky-way'; Title = 'Milky Way'
        Centers = @('JPL', 'GSFC', 'JSC', 'MSFC', 'ARC')
        Match = 'milky way|galactic|star ?field|stars\b'
        Queries = @('milky way', 'starfield')
    }
)

# Titles, keywords or descriptions mentioning these are usually diagrams,
# comparisons or photos of people and hardware rather than scenery.
$Blocklist = '\b(' + (@(
    'diagram', 'chart', 'graph', 'plot', 'maps?', 'mapping', 'infographic',
    'labeled', 'annotated', 'comparison', 'versus', 'side-by-side', 'views',
    'wavelengths?', 'spectr\w*', 'data', 'simulation', 'animation', 'model',
    'logo', 'poster', 'warhol', 'briefing', 'conference', 'ceremony',
    'employee', 'event', 'prelaunch', 'launch', 'rollout', 'technicians?',
    'engineers?', 'clean ?room', 'instrument', 'hardware', 'test(ing)?',
    'team', 'meeting', 'award', 'interior', 'cupola', 'spacesuit',
    'spacewalk', 'training', 'portrait', 'selfie', 'camera', 'lens',
    'installed', 'assembly', 'antenna', 'arrives', 'insignia', 'emblem', 'patch',
    'calendar', 'anniversary', 'module', 'experiment', 'astronauts?'
) -join '|') + ')\b'

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

function Write-Log([string]$Message) {
    $line = '{0:yyyy-MM-dd HH:mm:ss}  {1}' -f (Get-Date), $Message
    Write-Verbose $line
    try {
        Add-Content -LiteralPath $LogPath -Value $line -Encoding UTF8
        $lines = @(Get-Content -LiteralPath $LogPath -Encoding UTF8)
        if ($lines.Count -gt 1000) { Set-Content -LiteralPath $LogPath -Value $lines[-500..-1] -Encoding UTF8 }
    } catch { }
}

function Get-Today { (Get-Date).ToString('yyyy-MM-dd') }

function Get-Config {
    $config = [ordered]@{}
    foreach ($k in $DefaultConfig.Keys) { $config[$k] = $DefaultConfig[$k] }
    if (Test-Path -LiteralPath $ConfigPath) {
        $saved = Get-Content -LiteralPath $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($p in $saved.PSObject.Properties) {
            if ($config.Contains($p.Name)) { $config[$p.Name] = $p.Value }
        }
    } else {
        $config | ConvertTo-Json | Set-Content -LiteralPath $ConfigPath -Encoding UTF8
    }
    $config.categories = @($config.categories)
    $config.keepCount = [math]::Max(1, [math]::Min(100, [int]$config.keepCount))
    return $config
}

function Get-State {
    $state = @{ lastUpdate = ''; currentImage = $null; recentIds = @(); lastError = $null }
    if (Test-Path -LiteralPath $StatePath) {
        $saved = Get-Content -LiteralPath $StatePath -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($p in $saved.PSObject.Properties) { $state[$p.Name] = $p.Value }
    }
    $state.recentIds = @($state.recentIds | Where-Object { $_ })
    return $state
}

function Save-State($State) {
    $State | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $StatePath -Encoding UTF8
}

function Get-RandomItem($Array) { $Array[(Get-Random -Minimum 0 -Maximum $Array.Count)] }

function Get-PageCount([int]$TotalHits) {
    [int][math]::Max(1, [math]::Min([double]$MaxPage, [math]::Ceiling($TotalHits / $PageSize)))
}

Add-Type -Namespace DailySpaceWallpaper -Name Native -MemberDefinition @'
[DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
public static extern bool SystemParametersInfoW(int uiAction, int uiParam, string pvParam, int fWinIni);
[DllImport("user32.dll")]
public static extern bool SetProcessDpiAwarenessContext(System.IntPtr value);
[DllImport("user32.dll")]
public static extern bool SetProcessDPIAware();
'@

# ---------------------------------------------------------------------------
# Screen size
# ---------------------------------------------------------------------------

function Get-TargetSize($Config) {
    if ($ResolutionPresets.ContainsKey([string]$Config.resolution)) { return $ResolutionPresets[[string]$Config.resolution] }

    # Without DPI awareness Windows reports scaled (logical) sizes.
    try {
        if (-not [DailySpaceWallpaper.Native]::SetProcessDpiAwarenessContext([IntPtr](-4))) {   # per-monitor v2
            [void][DailySpaceWallpaper.Native]::SetProcessDPIAware()
        }
    } catch { }
    Add-Type -AssemblyName System.Windows.Forms

    $width = 0; $height = 0
    foreach ($screen in [System.Windows.Forms.Screen]::AllScreens) {
        $b = $screen.Bounds
        $width = [math]::Max($width, [math]::Max($b.Width, $b.Height))
        $height = [math]::Max($height, [math]::Min($b.Width, $b.Height))
    }
    if ($width -eq 0) { return $ResolutionPresets['1080p'] }
    return @{ Width = [math]::Min($width, $MaxTarget.Width); Height = [math]::Min($height, $MaxTarget.Height) }
}

# ---------------------------------------------------------------------------
# NASA search
# ---------------------------------------------------------------------------

$TotalHits = @{}

function Invoke-NasaSearch([string]$Query, [int]$Page) {
    $uri = '{0}?q={1}&media_type=image&page_size={2}&page={3}' -f $SearchUrl, [uri]::EscapeDataString($Query), $PageSize, $Page
    $response = Invoke-RestMethod -Uri $uri -UserAgent $UserAgent -TimeoutSec 60
    $collection = $response.collection
    $hits = 0
    if ($collection.metadata -and $collection.metadata.total_hits) { $hits = [int]$collection.metadata.total_hits }
    $script:TotalHits[$Query] = $hits
    return $collection
}

# Turns one search result into a wallpaper candidate, or $null if unsuitable.
function ConvertTo-Candidate($Item, $Category) {
    $data = @($Item.data)[0]
    $original = @($Item.links) | Where-Object { $_ -and $_.rel -eq 'canonical' } | Select-Object -First 1
    if (-not $data -or -not $original -or -not $original.width -or -not $original.height) { return $null }

    $width = [int]$original.width
    $height = [int]$original.height
    $aspect = $width / $height
    $size = 0
    if ($original.size) { $size = [long]$original.size }
    if ($width -lt $MinWidth -or $height -lt $MinHeight -or
        $aspect -lt $MinAspect -or $aspect -gt $MaxAspect -or
        $size -gt $MaxDownloadBytes -or [string]$original.href -notmatch '\.(jpe?g|png)$') { return $null }

    if ($Category.Centers -notcontains $data.center) { return $null }

    $titleAndKeywords = (@($data.title) + @($data.keywords) | Where-Object { $_ }) -join ' '
    $description = [string]$data.description
    if ($description.Length -gt 250) { $description = $description.Substring(0, 250) }
    if ($titleAndKeywords -notmatch $Category.Match -or "$titleAndKeywords $description" -match $Blocklist) { return $null }

    $credit = $data.secondary_creator
    if (-not $credit) { $credit = $data.photographer }
    if (-not $credit) { $credit = "NASA $($data.center)" }
    $date = ''
    if ($data.date_created) { $date = ([string]$data.date_created).Substring(0, [math]::Min(10, ([string]$data.date_created).Length)) }
    $title = $data.title
    if (-not $title) { $title = $data.nasa_id }

    return [pscustomobject]@{
        id      = [string]$data.nasa_id
        title   = [string]$title
        credit  = [string]$credit
        date    = $date
        url     = [string]$original.href
        pageUrl = $DetailsUrl + [uri]::EscapeDataString($data.nasa_id)
        width   = $width
        height  = $height
    }
}

# Searches a random page of a random query and returns the usable candidates.
function Get-RandomCandidates($Searches) {
    $search = Get-RandomItem $Searches
    $query = $search.Query
    if ($TotalHits.ContainsKey($query)) {
        $collection = Invoke-NasaSearch $query (Get-Random -Minimum 1 -Maximum ((Get-PageCount $TotalHits[$query]) + 1))
    } else {
        # First time we see this query: page 1 tells us how many pages exist.
        $collection = Invoke-NasaSearch $query 1
        $page = Get-Random -Minimum 1 -Maximum ((Get-PageCount $TotalHits[$query]) + 1)
        if ($page -ne 1) { $collection = Invoke-NasaSearch $query $page }
    }
    foreach ($item in @($collection.items)) {
        $candidate = ConvertTo-Candidate $item $search.Category
        if ($candidate) { $candidate }
    }
}

# Picks a random image at least as large as $Target. If none is found after a
# few searches, returns the largest suitable image seen.
function Select-Image($Searches, $Target, $ExcludeIds) {
    if (@($Searches).Count -eq 0) { throw 'No image categories are enabled in config.json' }

    $largest = $null
    for ($attempt = 0; $attempt -lt $Attempts; $attempt++) {
        $candidates = @(Get-RandomCandidates $Searches | Where-Object { $ExcludeIds -notcontains $_.id })
        $fullSize = @($candidates | Where-Object { $_.width -ge $Target.Width -and $_.height -ge $Target.Height })
        if ($fullSize.Count -gt 0) { return Get-RandomItem $fullSize }
        foreach ($c in $candidates) {
            if (-not $largest -or $c.width * $c.height -gt $largest.width * $largest.height) { $largest = $c }
        }
    }
    if ($largest) { return $largest }
    throw 'No suitable image found, will try again later'
}

# ---------------------------------------------------------------------------
# Download, scale, prune
# ---------------------------------------------------------------------------

function Get-SafeFileName([string]$Id) { $Id -replace '[^A-Za-z0-9._-]', '_' }

# Rotates the bitmap according to its EXIF orientation tag. Returns $true if it changed.
function Set-ExifOrientation([System.Drawing.Image]$Image) {
    if ($Image.PropertyIdList -notcontains 0x0112) { return $false }
    $flip = switch ([int]$Image.GetPropertyItem(0x0112).Value[0]) {
        2 { 'RotateNoneFlipX' } 3 { 'Rotate180FlipNone' } 4 { 'Rotate180FlipX' }
        5 { 'Rotate90FlipX' }   6 { 'Rotate90FlipNone' }  7 { 'Rotate270FlipX' }
        8 { 'Rotate270FlipNone' } default { $null }
    }
    if (-not $flip) { return $false }
    $Image.RotateFlip([System.Drawing.RotateFlipType]$flip)
    return $true
}

# Downloads $Image into the wallpaper folder. If it is larger than needed to
# cover a $Target-sized screen, it is scaled down and saved as JPEG.
function Save-Wallpaper($Image, $Target) {
    Invoke-WebRequest -Uri $Image.url -OutFile $PartFile -UserAgent $UserAgent -TimeoutSec 300 -UseBasicParsing
    try {
        return Resize-Wallpaper $Image $Target
    } finally {
        Remove-Item -LiteralPath $PartFile -Force -ErrorAction SilentlyContinue
    }
}

function Resize-Wallpaper($Image, $Target) {
    Add-Type -AssemblyName System.Drawing
    $baseName = Get-SafeFileName $Image.id

    $stream = [System.IO.File]::OpenRead($PartFile)
    try {
        try { $bitmap = [System.Drawing.Image]::FromStream($stream) }
        catch { throw 'The downloaded file is not an image' }
        try {
            $isJpeg = $bitmap.RawFormat.Guid -eq [System.Drawing.Imaging.ImageFormat]::Jpeg.Guid
            $isPng = $bitmap.RawFormat.Guid -eq [System.Drawing.Imaging.ImageFormat]::Png.Guid
            $rotated = Set-ExifOrientation $bitmap
            # Smallest scale at which the image still covers the whole screen.
            $scale = [math]::Max($Target.Width / $bitmap.Width, $Target.Height / $bitmap.Height)

            if ($scale -ge 1 -and -not $rotated -and ($isJpeg -or $isPng)) {
                $ext = if ($isJpeg) { 'jpg' } else { 'png' }
                $dest = Join-Path $WallpaperDir "$baseName.$ext"
                $keepOriginal = $true
            } else {
                $scale = [math]::Min([double]1, $scale)   # [double]: with an int literal, PowerShell picks Min(int, int)
                $newWidth = [math]::Max(1, [int][math]::Ceiling($bitmap.Width * $scale))
                $newHeight = [math]::Max(1, [int][math]::Ceiling($bitmap.Height * $scale))
                $dest = Join-Path $WallpaperDir "$baseName.jpg"
                $keepOriginal = $false

                $resized = New-Object System.Drawing.Bitmap $newWidth, $newHeight
                try {
                    $g = [System.Drawing.Graphics]::FromImage($resized)
                    try {
                        $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
                        $g.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
                        $g.CompositingQuality = [System.Drawing.Drawing2D.CompositingQuality]::HighQuality
                        $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::HighQuality
                        # Avoids a faint light border from sampling outside the image.
                        $attrs = New-Object System.Drawing.Imaging.ImageAttributes
                        $attrs.SetWrapMode([System.Drawing.Drawing2D.WrapMode]::TileFlipXY)
                        $g.DrawImage($bitmap, (New-Object System.Drawing.Rectangle 0, 0, $newWidth, $newHeight),
                            0, 0, $bitmap.Width, $bitmap.Height, [System.Drawing.GraphicsUnit]::Pixel, $attrs)
                        $attrs.Dispose()
                    } finally { $g.Dispose() }

                    $codec = [System.Drawing.Imaging.ImageCodecInfo]::GetImageEncoders() |
                        Where-Object { $_.FormatID -eq [System.Drawing.Imaging.ImageFormat]::Jpeg.Guid }
                    $params = New-Object System.Drawing.Imaging.EncoderParameters 1
                    $params.Param[0] = New-Object System.Drawing.Imaging.EncoderParameter ([System.Drawing.Imaging.Encoder]::Quality), ([long]$JpegQuality)
                    $resized.Save($dest, $codec, $params)
                } finally { $resized.Dispose() }
            }
        } finally { $bitmap.Dispose() }
    } finally { $stream.Dispose() }

    if ($keepOriginal) { Move-Item -LiteralPath $PartFile -Destination $dest -Force }
    # Refresh the timestamp so pruning sees this as the newest file.
    (Get-Item -LiteralPath $dest).LastWriteTime = Get-Date
    return $dest
}

# Deletes all but the $Keep newest wallpapers. The current one is never deleted.
function Remove-OldWallpapers([int]$Keep, [string]$Current) {
    Get-ChildItem -LiteralPath $WallpaperDir -File |
        Where-Object { $_.Name -match '\.(jpg|png)$' } |
        Sort-Object LastWriteTime -Descending |
        Select-Object -Skip $Keep |
        Where-Object { $_.FullName -ne $Current } |
        Remove-Item -Force -ErrorAction SilentlyContinue
}

# ---------------------------------------------------------------------------
# Applying
# ---------------------------------------------------------------------------

function Set-DesktopWallpaper([string]$Path) {
    $key = 'HKCU:\Control Panel\Desktop'
    Set-ItemProperty -Path $key -Name WallpaperStyle -Value '10'   # Fill (the "Zoom" option on GNOME)
    Set-ItemProperty -Path $key -Name TileWallpaper -Value '0'
    # Windows recompresses JPEG wallpapers at 85% quality by default.
    Set-ItemProperty -Path $key -Name JPEGImportQuality -Value 100 -Type DWord

    $SPI_SETDESKWALLPAPER = 0x0014
    $SPIF_UPDATEINIFILE_SENDCHANGE = 0x01 -bor 0x02
    if (-not [DailySpaceWallpaper.Native]::SystemParametersInfoW($SPI_SETDESKWALLPAPER, 0, $Path, $SPIF_UPDATEINIFILE_SENDCHANGE)) {
        throw "Could not set the desktop wallpaper (Win32 error $([Runtime.InteropServices.Marshal]::GetLastWin32Error()))"
    }
}

function Wait-WinRT($Operation, [Type]$ResultType) {
    $asTask = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
        $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and
        $_.GetParameters()[0].ParameterType.Name -eq $(if ($ResultType) { 'IAsyncOperation`1' } else { 'IAsyncAction' })
    } | Select-Object -First 1
    if ($ResultType) { $asTask = $asTask.MakeGenericMethod($ResultType) }
    $task = $asTask.Invoke($null, @($Operation))
    [void]$task.Wait(60000)
    if ($task.IsFaulted) { throw $task.Exception.InnerException }
    if ($ResultType) { return $task.Result }
}

function Set-LockScreenImage([string]$Path) {
    Add-Type -AssemblyName System.Runtime.WindowsRuntime
    [void][Windows.Storage.StorageFile, Windows.Storage, ContentType = WindowsRuntime]
    [void][Windows.System.UserProfile.LockScreen, Windows.System.UserProfile, ContentType = WindowsRuntime]
    $file = Wait-WinRT ([Windows.Storage.StorageFile]::GetFileFromPathAsync($Path)) ([Windows.Storage.StorageFile])
    # Windows keeps its own copy, so the file can be pruned later.
    Wait-WinRT ([Windows.System.UserProfile.LockScreen]::SetImageFileAsync($file)) $null
}

# ---------------------------------------------------------------------------
# Commands
# ---------------------------------------------------------------------------

function Update-Wallpaper([switch]$Force, [switch]$NoApply) {
    $config = Get-Config
    $state = Get-State
    if (-not $Force -and $state.lastUpdate -eq (Get-Today)) { return }

    try {
        $target = Get-TargetSize $config
        $enabled = @($config.categories)
        $searches = @(foreach ($c in $Categories) {
            if ($enabled -contains $c.Id) { foreach ($q in $c.Queries) { @{ Query = $q; Category = $c } } }
        })
        Write-Log "Looking for an image of at least $($target.Width)x$($target.Height)"
        $image = Select-Image $searches $target $state.recentIds
        Write-Log "Picked $($image.id) ($($image.width)x$($image.height)): $($image.title)"
        $file = Save-Wallpaper $image $target

        if ($NoApply) {
            Write-Log "Saved $file (not applied)"
            Write-Output $file
            return
        }

        $warnings = @()
        if ($config.setDesktop) { Set-DesktopWallpaper $file }
        if ($config.setLockScreen) {
            try { Set-LockScreenImage $file }
            catch { $warnings += "Lock screen: $($_.Exception.Message)"; Write-Log "Lock screen update failed: $($_.Exception.Message)" }
        }

        $image | Add-Member -NotePropertyName file -NotePropertyValue $file
        $state.currentImage = $image
        $state.recentIds = @(@($image.id) + $state.recentIds | Select-Object -First $RecentIdsToRemember)
        $state.lastUpdate = Get-Today
        $state.lastError = if ($warnings) { $warnings -join '; ' } else { $null }
        Save-State $state
        Write-Log "Wallpaper set to $file"

        Remove-OldWallpapers $config.keepCount $file
    } catch {
        $state.lastError = $_.Exception.Message
        Save-State $state
        Write-Log "Wallpaper update failed: $($_.Exception.Message)"
        throw
    }
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------

New-Item -ItemType Directory -Force -Path $WallpaperDir | Out-Null

switch ($PSCmdlet.ParameterSetName) {
    'Info' {
        $state = Get-State
        $img = $state.currentImage
        if ($img) {
            "Title:       $($img.title)"
            "Credit:      $($img.credit)$(if ($img.date) { ", $($img.date)" })"
            "NASA page:   $($img.pageUrl)"
            "File:        $($img.file)"
        } else { 'No wallpaper yet' }
        "Last update: $($state.lastUpdate)"
        if ($state.lastError) { "Last error:  $($state.lastError)" }
    }
    'OpenPage' {
        $img = (Get-State).currentImage
        if ($img -and $img.pageUrl) { Start-Process $img.pageUrl } else { Write-Warning 'No wallpaper yet' }
    }
    'OpenFolder' { Start-Process explorer.exe -ArgumentList "`"$WallpaperDir`"" }
    'Settings' {
        [void](Get-Config)   # writes the defaults if config.json doesn't exist yet
        Start-Process notepad.exe -ArgumentList "`"$ConfigPath`""
    }
    'Update' {
        # Don't run twice at once (scheduled task + manual "New Wallpaper").
        $mutex = New-Object System.Threading.Mutex($false, 'Local\DailySpaceWallpaper')
        $owned = $false
        try {
            try { $owned = $mutex.WaitOne(0) } catch [System.Threading.AbandonedMutexException] { $owned = $true }
            if (-not $owned) { Write-Log 'Another update is already running'; return }
            Update-Wallpaper -Force:$Force -NoApply:$NoApply
        } catch {
            Write-Error $_.Exception.Message -ErrorAction Continue
            exit 1
        } finally {
            if ($owned) { $mutex.ReleaseMutex() }
            $mutex.Dispose()
        }
    }
}
