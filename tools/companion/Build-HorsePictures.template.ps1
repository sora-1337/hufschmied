<#
  Build-HorsePictures  -  one-time setup for the horse pictures in Hufschmied.   (Windows PowerShell 5.1 or 7)

  Hufschmied can redraw the 800x600 horse portrait from the horse data. For that it needs a small "picture pack"
  that is made from YOUR OWN copy of Horses of Hoofprint Bay. The pack cannot be shipped with Hufschmied because
  it is derived from the game's artwork, so this script builds it on your PC:

    1. finds the game in your Steam library
    2. downloads AssetRipper (free, GPL-3.0, https://github.com/AssetRipper/AssetRipper) from its official GitHub page
    3. lets AssetRipper read the game files into a temporary folder (about 2 GB, deleted afterwards)
    4. turns the few art files it needs into  %LOCALAPPDATA%\Hufschmied\HorsePngPack.hpk  (about 2 MB)

  Nothing in your game folder is changed. The pack is for your own use only - please do not share it.

  Options:  -GameDir <folder>   the game folder, if it is not found automatically
            -Out <file>         where to write the pack (default: %LOCALAPPDATA%\Hufschmied\HorsePngPack.hpk)
            -Yes                do not ask for confirmation
            -Force              build again even if a pack already exists
            -KeepWork           keep the temporary export (for debugging)
            -NoAnimation        plain text output
            -Pause              wait for Enter before the window closes (used when started from Hufschmied)
#>
param([string]$GameDir = '', [string]$Out = '', [switch]$Yes, [switch]$Force, [switch]$KeepWork, [switch]$NoAnimation, [switch]$Pause)
$ErrorActionPreference = 'Stop'
try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch {}
$base = if ($env:HUFSCHMIED_HOME) { $env:HUFSCHMIED_HOME } else { Join-Path $env:LOCALAPPDATA 'Hufschmied' }
if (-not $Out) { $Out = Join-Path $base 'HorsePngPack.hpk' }
$interactive = (-not $NoAnimation) -and (-not [Console]::IsOutputRedirected) -and ($Host.Name -eq 'ConsoleHost')

# ---------------------------------------------------------------- the builder (C#)
$script:PackCs = @'
#@PACKBUILDER@#
'@

# ---------------------------------------------------------------- animation
$script:Frames = @(
    @('         //        \\', '          //        \\ '),
    @('         ||        ||', '         ||        ||'),
    @('         \\        //', '         \\          //'),
    @('         ||        \\', '         //        ||')
)
$script:UiTop = -1; $script:UiH = 12; $script:Tick = 0; $script:LastPlain = -10; $script:Pct = 0; $script:Msg = ''
function Show-Ui([double]$pct, [string]$msg) {
    $script:Pct = [Math]::Max(0, [Math]::Min(100, $pct)); $script:Msg = $msg; $script:Tick++
    if (-not $interactive) {
        if ([Math]::Abs($script:Pct - $script:LastPlain) -ge 5 -or $script:Pct -ge 100) { $script:LastPlain = $script:Pct; Write-Host ('  [{0,3:N0}%] {1}' -f $script:Pct, $msg) }
        return
    }
    $w = 52; $f = $script:Frames[[int]($script:Tick / 2) % 4]
    $off = $script:Tick % 6; $ground = ((('_ . ' * 20)).Substring($off, $w))
    $fill = [int][Math]::Round($w * $script:Pct / 100); $bar = ('#' * $fill) + ('-' * ($w - $fill))
    $pad = ' ' * ((($script:Tick) % 3) )
    $lines = @(
        '',
        ($pad + '                      ,/\'),
        ($pad + '        ~~~~~~~~~~~~~/ o \>'),
        ($pad + '   ~~~~~/               __/'),
        ($pad + '       /________________/'),
        ($pad + $f[0]),
        ($pad + $f[1]),
        ('  ' + $ground),
        '',
        ('  [' + $bar + ']  ' + ('{0,3:N0}%' -f $script:Pct)),
        ('  ' + $msg),
        ''
    )
    $width = [Console]::WindowWidth - 1
    try {
        [Console]::SetCursorPosition(0, $script:UiTop)
        foreach ($l in $lines) { $t = $l; if ($t.Length -gt $width) { $t = $t.Substring(0, $width) }; Write-Host ($t.PadRight($width)) }
    } catch {}
}
function Start-Ui {
    if (-not $interactive) { return }
    try { [Console]::CursorVisible = $false } catch {}
    for ($i = 0; $i -lt $script:UiH; $i++) { Write-Host '' }
    $script:UiTop = [Console]::CursorTop - $script:UiH; if ($script:UiTop -lt 0) { $script:UiTop = 0 }
}
function Stop-Ui { if ($interactive) { try { [Console]::CursorVisible = $true; [Console]::SetCursorPosition(0, [Math]::Min([Console]::BufferHeight - 1, $script:UiTop + $script:UiH)) } catch {} } }
function Wait-Close { if ($Pause) { [void](Read-Host '  Press Enter to close this window') } }
function Fail([string]$m) { Stop-Ui; Write-Host ''; Write-Host ('  Could not finish: ' + $m) -ForegroundColor Red; Write-Host '  Nothing in your game folder was changed.' -ForegroundColor DarkGray; Wait-Close; exit 1 }

# ---------------------------------------------------------------- game folder
function Get-SteamLibraries {
    $libs = New-Object System.Collections.ArrayList
    $steam = $null
    foreach ($k in 'HKCU:\Software\Valve\Steam', 'HKLM:\SOFTWARE\WOW6432Node\Valve\Steam', 'HKLM:\SOFTWARE\Valve\Steam') {
        try { $p = Get-ItemProperty -LiteralPath $k -ErrorAction Stop; foreach ($n in 'SteamPath', 'InstallPath') { if ($p.$n -and (Test-Path -LiteralPath $p.$n)) { $steam = ($p.$n -replace '/', '\'); break } } } catch {}
        if ($steam) { break }
    }
    if ($steam) {
        [void]$libs.Add($steam)
        $vdf = Join-Path $steam 'steamapps\libraryfolders.vdf'
        if (Test-Path -LiteralPath $vdf) { foreach ($m in [regex]::Matches([IO.File]::ReadAllText($vdf), '"path"\s+"([^"]+)"')) { [void]$libs.Add(($m.Groups[1].Value -replace '\\\\', '\')) } }
    }
    return @($libs | Select-Object -Unique)
}
function Test-GameDir([string]$d) { return ($d -and (Test-Path -LiteralPath $d -PathType Container) -and (@(Get-ChildItem -LiteralPath $d -Directory -Filter '*_Data' -ErrorAction SilentlyContinue).Count -gt 0)) }
function Find-GameDir {
    foreach ($l in (Get-SteamLibraries)) {
        $c = Join-Path $l 'steamapps\common\HorsesOfHoofprintBay'; if (Test-GameDir $c) { return $c }
        $apps = Join-Path $l 'steamapps'
        foreach ($mf in @(Get-ChildItem -LiteralPath $apps -Filter 'appmanifest_*.acf' -ErrorAction SilentlyContinue)) {
            $t = [IO.File]::ReadAllText($mf.FullName)
            if ($t -match '"name"\s+"[^"]*Hoofprint Bay[^"]*"' -and $t -match '"installdir"\s+"([^"]+)"') { $c = Join-Path (Join-Path $l 'steamapps\common') $Matches[1]; if (Test-GameDir $c) { return $c } }
        }
    }
    return $null
}

# ---------------------------------------------------------------- AssetRipper download
function Get-AssetRipper {
    $tools = Join-Path $base 'tools'; [void](New-Item -ItemType Directory -Force -Path $tools)
    $arch = if ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64') { 'win_arm64' } else { 'win_x64' }
    $existing = @(Get-ChildItem -LiteralPath $tools -Recurse -Filter 'AssetRipper.GUI.Free.exe' -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending)
    if ($existing.Count -gt 0) { return $existing[0].FullName }
    Show-Ui 1 'Asking GitHub for the current AssetRipper release...'
    $rel = Invoke-RestMethod -Uri 'https://api.github.com/repos/AssetRipper/AssetRipper/releases/latest' -Headers @{ 'User-Agent' = 'Hufschmied-picture-setup' } -UseBasicParsing
    $asset = $rel.assets | Where-Object { $_.name -eq ('AssetRipper_' + $arch + '.zip') } | Select-Object -First 1
    if (-not $asset) { Fail ('No Windows build named AssetRipper_' + $arch + '.zip in release ' + $rel.tag_name) }
    $zip = Join-Path $tools ('AssetRipper-' + $rel.tag_name + '-' + $arch + '.zip'); $tmp = $zip + '.part'
    $req = [Net.HttpWebRequest]::Create($asset.browser_download_url); $req.UserAgent = 'Hufschmied-picture-setup'; $resp = $req.GetResponse()
    $total = [double]$resp.ContentLength; $got = 0.0; $buf = New-Object byte[] 262144; $last = [Diagnostics.Stopwatch]::StartNew()
    $in = $resp.GetResponseStream(); $fs = [IO.File]::Create($tmp)
    try {
        while (($n = $in.Read($buf, 0, $buf.Length)) -gt 0) {
            $fs.Write($buf, 0, $n); $got += $n
            if ($last.ElapsedMilliseconds -gt 90) { $last.Restart(); $p = if ($total -gt 0) { $got / $total } else { 0.5 }; Show-Ui (1 + 11 * $p) ('Downloading AssetRipper {0}  ({1:N0} of {2:N0} MB)' -f $rel.tag_name, ($got / 1MB), ($total / 1MB)) }
        }
    } finally { $fs.Dispose(); $in.Dispose(); $resp.Close() }
    if ($asset.digest -and $asset.digest -match '^sha256:(\w+)$') {
        Show-Ui 12 'Checking the download...'
        $sha = [Security.Cryptography.SHA256]::Create(); $hs = [IO.File]::OpenRead($tmp); try { $h = ([BitConverter]::ToString($sha.ComputeHash($hs)) -replace '-', '') } finally { $hs.Dispose(); $sha.Dispose() }
        if ($h -ne $Matches[1].ToUpper()) { Remove-Item -LiteralPath $tmp -Force; Fail 'The downloaded file does not match the checksum GitHub lists for it. Try again later.' }
    }
    Move-Item -LiteralPath $tmp -Destination $zip -Force
    Show-Ui 12 'Unpacking AssetRipper...'
    $dest = Join-Path $tools ('AssetRipper-' + $rel.tag_name); if (Test-Path -LiteralPath $dest) { Remove-Item -LiteralPath $dest -Recurse -Force }
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [IO.Compression.ZipFile]::ExtractToDirectory($zip, $dest)
    Remove-Item -LiteralPath $zip -Force
    $exe = Get-ChildItem -LiteralPath $dest -Recurse -Filter 'AssetRipper.GUI.Free.exe' | Select-Object -First 1
    if (-not $exe) { Fail 'AssetRipper.GUI.Free.exe was not in the download.' }
    return $exe.FullName
}

# ---------------------------------------------------------------- helpers for the log of AssetRipper
function Read-LogTail([string]$path) {
    try {
        $fs = New-Object IO.FileStream($path, 'Open', 'Read', 'ReadWrite'); try {
            $len = [Math]::Min($fs.Length, 24000); [void]$fs.Seek(-$len, 'End'); $b = New-Object byte[] $len; [void]$fs.Read($b, 0, $len)
            return [Text.Encoding]::UTF8.GetString($b)
        } finally { $fs.Dispose() }
    } catch { return '' }
}
function Test-LogFor([string]$path, [string]$text) {
    try {
        $fs = New-Object IO.FileStream($path, 'Open', 'Read', 'ReadWrite'); $sr = New-Object IO.StreamReader($fs)
        try { return $sr.ReadToEnd().Contains($text) } finally { $sr.Dispose() }
    } catch { return $false }
}
function Invoke-Post([string]$url, [hashtable]$body) {
    $req = [Net.HttpWebRequest]::Create($url); $req.Method = 'POST'; $req.AllowAutoRedirect = $false; $req.ContentType = 'application/x-www-form-urlencoded'; $req.Timeout = 180000
    $data = [Text.Encoding]::UTF8.GetBytes((($body.Keys | ForEach-Object { [Uri]::EscapeDataString($_) + '=' + [Uri]::EscapeDataString([string]$body[$_]) }) -join '&'))
    $req.ContentLength = $data.Length; $st = $req.GetRequestStream(); $st.Write($data, 0, $data.Length); $st.Close()
    try { $resp = $req.GetResponse() } catch [Net.WebException] { $resp = $_.Exception.Response; if (-not $resp) { throw } }
    $code = [int]$resp.StatusCode; $resp.Close()
    if ($code -ge 400) { throw ('AssetRipper answered ' + $code + ' to ' + $url) }
}

# ================================================================ main
Write-Host ''
Write-Host '  Hufschmied - horse picture setup' -ForegroundColor Cyan
Write-Host '  ---------------------------------' -ForegroundColor DarkGray
if ((Test-Path -LiteralPath $Out) -and -not $Force) {
    Write-Host ('  A picture pack already exists: ' + $Out) -ForegroundColor Green
    Write-Host '  Nothing to do. (Run again with -Force to build it again, e.g. after a game update.)'; Wait-Close; exit 0
}
if ($GameDir -and -not (Test-GameDir $GameDir)) { Fail ('That does not look like the game folder (no *_Data folder in it): ' + $GameDir) }
if (-not $GameDir) { $GameDir = Find-GameDir }
if (-not $GameDir) {
    Write-Host '  I could not find Horses of Hoofprint Bay in your Steam libraries.' -ForegroundColor Yellow
    if ($interactive) { $GameDir = (Read-Host '  Paste the game folder (the one that contains the "..._Data" folder)').Trim('" ') }
    if (-not (Test-GameDir $GameDir)) { Fail 'No valid game folder. Start again with  -GameDir "<folder>"' }
}
Write-Host ('  Game folder : ' + $GameDir)
Write-Host ('  Pack goes to: ' + $Out)
Write-Host ''
Write-Host '  What happens now:' -ForegroundColor White
Write-Host '   - AssetRipper (free, GPL-3.0, github.com/AssetRipper/AssetRipper) is downloaded once, about 40 MB.'
Write-Host '   - It reads YOUR game files into a temporary folder (about 2 GB, removed at the end). The game folder is not changed.'
Write-Host '   - A small pack (about 2 MB) is made from it. It contains parts of the game artwork: keep it for yourself, do not share it.'
Write-Host '   - It takes a few minutes, once.'
Write-Host ''
if (-not $Yes) { $a = Read-Host '  Continue? [Y/n]'; if ($a -match '^\s*n') { Write-Host '  Cancelled.'; Wait-Close; exit 0 } }

$work = Join-Path $base ('work\' + [Guid]::NewGuid().ToString('N').Substring(0, 8)); $export = Join-Path $work 'export'; $log = Join-Path $work 'ar.log'
[void](New-Item -ItemType Directory -Force -Path $export)
$drive = New-Object IO.DriveInfo((Split-Path -Qualifier $work).TrimEnd(':'))
if ($drive.AvailableFreeSpace -lt 3.5GB) { Remove-Item -LiteralPath $work -Recurse -Force; Fail ('Not enough free space on ' + $drive.Name + ' (about 3.5 GB are needed while building).') }

$proc = $null
Write-Host ''
Start-Ui
try {
    Show-Ui 0 'Starting...'
    $exe = Get-AssetRipper
    # a free local port
    $l = New-Object Net.Sockets.TcpListener([Net.IPAddress]::Loopback, 0); $l.Start(); $port = ([Net.IPEndPoint]$l.LocalEndpoint).Port; $l.Stop()
    Show-Ui 12 'Starting AssetRipper...'
    try { $proc = Start-Process -FilePath $exe -ArgumentList @('--headless', '--port', $port, '--log-path', $log) -PassThru -WindowStyle Hidden }
    catch { Fail ('Windows would not start AssetRipper (' + $_.Exception.Message + '). If an app-control or antivirus policy blocks it, this step cannot run on this PC.') }
    $root = 'http://127.0.0.1:' + $port; $up = $false; $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.Elapsed.TotalSeconds -lt 60) {
        if ($proc.HasExited) { Fail 'AssetRipper closed right after starting.' }
        try { Invoke-WebRequest -Uri ($root + '/') -UseBasicParsing -TimeoutSec 2 | Out-Null; $up = $true; break } catch { Start-Sleep -Milliseconds 200; Show-Ui 12 'Starting AssetRipper...' }
    }
    if (-not $up) { Fail 'AssetRipper did not start answering.' }
    Show-Ui 13 'Reading the game files...'
    Invoke-Post ($root + '/LoadFolder') @{ path = $GameDir }
    $sw.Restart()
    while (-not (Test-LogFor $log 'Finished processing assets')) {
        if ($proc.HasExited) { Fail 'AssetRipper closed while reading the game.' }
        if ($sw.Elapsed.TotalMinutes -gt 20) { Fail 'Reading the game files took too long.' }
        Show-Ui (13 + 12 * (1 - [Math]::Exp(-$sw.Elapsed.TotalSeconds / 40))) 'Reading the game files...'; Start-Sleep -Milliseconds 120
    }
    Show-Ui 25 'Unpacking the game artwork (this is the long part)...'
    Invoke-Post ($root + '/Export/UnityProject') @{ path = $export }
    $sw.Restart(); $done = $false
    while (-not $done) {
        if ($proc.HasExited -and -not (Test-LogFor $log 'Finished post-export')) { Fail 'AssetRipper closed while unpacking.' }
        if ($sw.Elapsed.TotalMinutes -gt 45) { Fail 'Unpacking took too long.' }
        $tail = Read-LogTail $log
        if ($tail.Contains('Finished post-export')) { $done = $true; break }
        $m = [regex]::Matches($tail, 'ExportProgress : \((\d+)/(\d+)\)'); $p = 0
        if ($m.Count -gt 0) { $lm = $m[$m.Count - 1]; $p = [double]$lm.Groups[1].Value / [Math]::Max(1, [double]$lm.Groups[2].Value) }
        Show-Ui (25 + 60 * $p) ('Unpacking the game artwork...  {0:N0}%' -f (100 * $p)); Start-Sleep -Milliseconds 120
    }
    try { if (-not $proc.HasExited) { Stop-Process -Id $proc.Id -Force } } catch {}
    $assets = Join-Path $export 'ExportedProject\Assets'
    if (-not (Test-Path -LiteralPath (Join-Path $assets 'Texture2D'))) { Fail 'The unpacked game has no Texture2D folder (unexpected game version?).' }
    Show-Ui 85 'Drawing the horse parts...'
    Add-Type -TypeDefinition $script:PackCs -ReferencedAssemblies System.Drawing
    [PackBuilder]::StartAsync($assets, $Out)
    while (-not [PackBuilder]::Finished) { Show-Ui (85 + 14 * [PackBuilder]::Progress) ([PackBuilder]::Status); Start-Sleep -Milliseconds 100 }
    if ([PackBuilder]::Result) { Fail ([PackBuilder]::Result) }
    Show-Ui 100 'Done.'
} catch { Fail ($_.Exception.Message + $(if ($env:HUFSCHMIED_DEBUG) { " @ " + $_.InvocationInfo.PositionMessage } else { "" })) } finally {
    try { if ($proc -and -not $proc.HasExited) { Stop-Process -Id $proc.Id -Force } } catch {}
    if (-not $KeepWork) { try { Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction Stop } catch { Write-Host ('  (could not remove the temporary folder ' + $work + ')') -ForegroundColor DarkGray } }
}
Stop-Ui
Write-Host ''
Write-Host ('  Finished. Picture pack: ' + $Out + ('  ({0:N1} MB)' -f ((Get-Item -LiteralPath $Out).Length / 1MB))) -ForegroundColor Green
Write-Host '  Start Hufschmied (or press the redraw command again): horse pictures will now be drawn from the horse data.'
Write-Host ('  AssetRipper stays in ' + (Join-Path $base 'tools') + ' so a later rebuild is quicker; delete that folder if you do not want it.') -ForegroundColor DarkGray
Wait-Close
