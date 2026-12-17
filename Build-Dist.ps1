# Builds dist\ : a self-contained Hufschmied-Setup.ps1 (app embedded) and a ready-to-copy zip.
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
$dist = Join-Path $root 'dist'; if (Test-Path -LiteralPath $dist) { Remove-Item -LiteralPath $dist -Recurse -Force }; [void](New-Item -ItemType Directory -Path $dist)
$ver = ([regex]::Match([IO.File]::ReadAllText((Join-Path $root 'Hufschmied.ps1')), "AppVersion = '([^']+)'")).Groups[1].Value
# payload = the app files, zipped, base64
$stage = Join-Path $dist '_stage'; [void](New-Item -ItemType Directory -Path $stage)
foreach ($f in 'Hufschmied.ps1', 'Build-HorsePictures.ps1', 'ENUMS.md', 'Start-Hufschmied.bat', 'LICENSE', 'NOTICE.md') { Copy-Item -LiteralPath (Join-Path $root $f) -Destination $stage }
Add-Type -AssemblyName System.IO.Compression.FileSystem
$pz = Join-Path $dist '_payload.zip'; [IO.Compression.ZipFile]::CreateFromDirectory($stage, $pz, 'Optimal', $false)
$b64 = [Convert]::ToBase64String([IO.File]::ReadAllBytes($pz))
$block = @"
`$PayloadB64 = '$b64'
if (-not `$hArgs.Source -and -not `$env:HUFSCHMIED_REPO) {
    `$script:PayloadDir = Join-Path ([IO.Path]::GetTempPath()) ('hufschmied-payload-' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
    [void](New-Item -ItemType Directory -Path `$script:PayloadDir); `$pzip = Join-Path `$script:PayloadDir 'p.zip'
    [IO.File]::WriteAllBytes(`$pzip, [Convert]::FromBase64String(`$PayloadB64)); Expand-Archive -LiteralPath `$pzip -DestinationPath (Join-Path `$script:PayloadDir 'src') -Force
    `$hArgs.Source = Join-Path `$script:PayloadDir 'src'
}
"@
# (the entry code that parses arguments runs first, so move the payload block after it)
$inst = [IO.File]::ReadAllText((Join-Path $root 'install.ps1'))
$inst = $inst.Replace("#PAYLOAD#`r`n", '').Replace("#PAYLOAD#`n", '')
$inst = $inst.Replace('Install-Hufschmied @hArgs', ($block + "`r`nInstall-Hufschmied @hArgs"))
$setup = Join-Path $dist 'Hufschmied-Setup.ps1'; [IO.File]::WriteAllText($setup, $inst, (New-Object Text.UTF8Encoding($false)))
Set-Content -LiteralPath (Join-Path $dist 'Install-Hufschmied.bat') -Encoding ASCII -Value @(
    '@echo off', 'rem Double-click to install Hufschmied (no admin rights needed).',
    'powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0Hufschmied-Setup.ps1" %*', 'if errorlevel 1 pause')
$rel = ([regex]::Match([IO.File]::ReadAllText((Join-Path $root 'Hufschmied.ps1')), "AppReleased = '([^']+)'")).Groups[1].Value
Set-Content -LiteralPath (Join-Path $dist 'READ-ME-FIRST.txt') -Encoding ASCII -Value @(
    "Hufschmied $ver (released $rel) - horse workshop for Horses of Hoofprint Bay", '',
    '1. Extract this whole zip somewhere (Desktop is fine).',
    '2. Double-click  Install-Hufschmied.bat',
    '   It installs for your Windows account only (no admin needed), adds a Start Menu entry and a Desktop shortcut, and starts the app.',
    '3. To update: extract the newer zip and double-click the .bat again.',
    '4. To remove: open PowerShell in this folder and run:  .\Hufschmied-Setup.ps1 -Uninstall',
    '   (your settings and the game files are never touched).', '',
    'If Windows says the file is blocked: right-click the zip -> Properties -> Unblock, then extract again.')
$zip = Join-Path $dist "Hufschmied-$ver.zip"
$zs = Join-Path $dist '_zip'; [void](New-Item -ItemType Directory -Path $zs)
foreach ($f in 'Hufschmied-Setup.ps1', 'Install-Hufschmied.bat', 'READ-ME-FIRST.txt') { Copy-Item -LiteralPath (Join-Path $dist $f) -Destination $zs }
foreach ($f in 'LICENSE', 'NOTICE.md') { Copy-Item -LiteralPath (Join-Path $root $f) -Destination $zs }
[IO.Compression.ZipFile]::CreateFromDirectory($zs, $zip, 'Optimal', $false)
Remove-Item -LiteralPath $stage, $zs, $pz -Recurse -Force
# checksum next to the installer: the in-app updater downloads both and refuses an installer that does not match
$h = (Get-FileHash -LiteralPath $setup -Algorithm SHA256).Hash.ToLower(); [IO.File]::WriteAllText((Join-Path $dist 'Hufschmied-Setup.ps1.sha256'), ($h + '  Hufschmied-Setup.ps1' + "`n"), (New-Object Text.UTF8Encoding($false)))
Get-ChildItem -LiteralPath $dist | ForEach-Object { '{0,-28} {1,8:N0} KB' -f $_.Name, ($_.Length / 1KB) }
