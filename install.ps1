<#
  Hufschmied installer  -  Windows PowerShell 5.1 or PowerShell 7, no admin rights needed.

  What it does: downloads the latest Hufschmied from this GitHub repo, puts it in
  %LOCALAPPDATA%\Hufschmied\app, and adds a Start Menu entry (and a Desktop shortcut).
  Running it again updates. Your settings and the game's saves/horses are never touched.

  Options (as arguments to the saved file, or as environment variables for the one-liner):
    -Uninstall       / HUFSCHMIED_UNINSTALL=1   remove Hufschmied (settings and game files stay)
    -NoDesktop       / HUFSCHMIED_NODESKTOP=1   no Desktop shortcut
    -NoShortcuts     / HUFSCHMIED_NOSHORTCUTS=1 no shortcuts at all
    -NoLaunch        / HUFSCHMIED_NOLAUNCH=1    do not start it afterwards
    -Ref <branch|tag>/ HUFSCHMIED_REF=...       default: main
    -Repo owner/name / HUFSCHMIED_REPO=...      default: the repo this file lives in
    -Source <folder>                            install from a local folder instead of GitHub (testing)
    -InstallDir <folder>                        default: %LOCALAPPDATA%\Hufschmied
  Private repo: the installer uses a token from $env:GITHUB_TOKEN / $env:GH_TOKEN, or from the
  GitHub CLI (gh auth login) if it is installed. A public repo needs neither.
#>

$script:LnkCs = @'
using System; using System.Runtime.InteropServices;
public static class HufLnk {
    [StructLayout(LayoutKind.Sequential, Pack = 4)] struct PROPERTYKEY { public Guid fmtid; public uint pid; }
    [StructLayout(LayoutKind.Explicit, Size = 24)] struct PROPVARIANT { [FieldOffset(0)] public ushort vt; [FieldOffset(8)] public IntPtr p; }
    [ComImport, Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IPropertyStore { void GetCount(out uint c); void GetAt(uint i, out PROPERTYKEY k); void GetValue(ref PROPERTYKEY k, out PROPVARIANT v); void SetValue(ref PROPERTYKEY k, ref PROPVARIANT v); void Commit(); }
    [ComImport, Guid("0000010b-0000-0000-C000-000000000046"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IPersistFile { void GetClassID(out Guid g); [PreserveSig] int IsDirty(); void Load([MarshalAs(UnmanagedType.LPWStr)] string f, uint mode); void Save([MarshalAs(UnmanagedType.LPWStr)] string f, bool remember); void SaveCompleted([MarshalAs(UnmanagedType.LPWStr)] string f); void GetCurFile([MarshalAs(UnmanagedType.LPWStr)] out string f); }
    [ComImport, Guid("00021401-0000-0000-C000-000000000046")] class ShellLink { }
    static PROPERTYKEY Key() { PROPERTYKEY k; k.fmtid = new Guid("9F4C2855-9F79-4B39-A8D0-E1D42DE1D5F3"); k.pid = 5; return k; }
    public static string GetAppId(string lnk) {
        object o = new ShellLink(); ((IPersistFile)o).Load(lnk, 0);
        PROPERTYKEY k = Key(); PROPVARIANT v; ((IPropertyStore)o).GetValue(ref k, out v);
        return (v.vt == 31 && v.p != IntPtr.Zero) ? Marshal.PtrToStringUni(v.p) : "";
    }
    public static void SetAppId(string lnk, string id) {
        object o = new ShellLink(); ((IPersistFile)o).Load(lnk, 2);
        PROPERTYKEY k = Key(); PROPVARIANT v = new PROPVARIANT(); v.vt = 31; v.p = Marshal.StringToCoTaskMemUni(id);
        ((IPropertyStore)o).SetValue(ref k, ref v); ((IPropertyStore)o).Commit(); ((IPersistFile)o).Save(lnk, true);
    }
}
'@

function Install-Hufschmied {
    param(
        [string]$Repo = 'sora-1337/hufschmied',
        [string]$Ref = 'main',
        [string]$Source = '',
        [string]$InstallDir = (Join-Path $env:LOCALAPPDATA 'Hufschmied'),
        [switch]$Uninstall, [switch]$NoDesktop, [switch]$NoShortcuts, [switch]$NoLaunch
    )
    $ErrorActionPreference = 'Stop'
    function Say([string]$m, [string]$c = 'Gray') { Write-Host ('  ' + $m) -ForegroundColor $c }
    function Get-Shortcuts {
        $list = @((Join-Path ([Environment]::GetFolderPath('Programs')) 'Hufschmied.lnk'))
        $list += (Join-Path ([Environment]::GetFolderPath('DesktopDirectory')) 'Hufschmied.lnk')
        return $list
    }
    Write-Host ''
    Write-Host '  Hufschmied - a gentle horse workshop for Horses of Hoofprint Bay' -ForegroundColor Cyan

    if ($env:OS -ne 'Windows_NT') { throw 'Hufschmied is a Windows program.' }
    $app = Join-Path $InstallDir 'app'

    if ($Uninstall) {
        foreach ($s in Get-Shortcuts) { if (Test-Path -LiteralPath $s) { Remove-Item -LiteralPath $s -Force; Say "removed $s" } }
        if (Test-Path -LiteralPath $InstallDir) { Remove-Item -LiteralPath $InstallDir -Recurse -Force; Say "removed $InstallDir" }
        Say 'Uninstalled. Your settings (%APPDATA%\Hufschmied) and the game files were left alone.' 'Green'
        return
    }

    $work = Join-Path ([IO.Path]::GetTempPath()) ('hufschmied-install-' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
    [void](New-Item -ItemType Directory -Path $work)
    try {
        $new = Join-Path $work 'new'; $version = 'local'
        if ($Source) {
            if (-not (Test-Path -LiteralPath (Join-Path $Source 'Hufschmied.ps1'))) { throw "No Hufschmied.ps1 in $Source" }
            Say "Installing from $Source"
            [void](New-Item -ItemType Directory -Path $new); Copy-Item -Path (Join-Path $Source '*') -Destination $new -Recurse -Force -Exclude '.git', '.gitignore'
        } else {
            try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch {}
            $tok = $env:GITHUB_TOKEN; if (-not $tok) { $tok = $env:GH_TOKEN }
            $hdr = @{ 'User-Agent' = 'hufschmied-installer'; 'Accept' = 'application/vnd.github+json' }
            if (-not $tok -and (Get-Command gh -ErrorAction SilentlyContinue)) { try { $tok = (& gh auth token 2>$null | Select-Object -First 1) } catch {} }
            if ($tok) { $hdr['Authorization'] = "Bearer $tok" }
            $zip = Join-Path $work 'src.zip'; $url = "https://api.github.com/repos/$Repo/zipball/$Ref"
            Say "Downloading $Repo ($Ref) ..."
            try { Invoke-WebRequest -Uri $url -Headers $hdr -OutFile $zip -UseBasicParsing }
            catch {
                $code = 0; try { $code = [int]$_.Exception.Response.StatusCode } catch {}
                if (($code -in 401, 403, 404) -and -not $tok) { throw "Could not download $Repo (HTTP $code). If the repo is private: install the GitHub CLI and run 'gh auth login', or set `$env:GITHUB_TOKEN to a read-only token, then run this again." }
                throw "Download failed: $($_.Exception.Message)"
            }
            $x = Join-Path $work 'x'; Expand-Archive -LiteralPath $zip -DestinationPath $x -Force
            $top = @(Get-ChildItem -LiteralPath $x -Directory)[0]; if (-not $top) { throw 'The download was empty.' }
            Move-Item -LiteralPath $top.FullName -Destination $new
            if ($top.Name -match '-([0-9a-f]{7,40})$') { $version = $Matches[1].Substring(0, 7) } else { $version = $Ref }
        }
        # documentation pictures are for the web page only; keep them out of the installed app
        Remove-Item -LiteralPath (Join-Path $new 'docs\screenshots') -Recurse -Force -ErrorAction SilentlyContinue
        $main = Join-Path $new 'Hufschmied.ps1'
        if (-not (Test-Path -LiteralPath $main)) { throw 'Hufschmied.ps1 is missing in the download.' }
        $perr = $null; $ptok = $null; [void][Management.Automation.Language.Parser]::ParseFile($main, [ref]$ptok, [ref]$perr)
        if ($perr -and $perr.Count) { throw "Hufschmied.ps1 does not parse ($($perr[0].Message)). Nothing was changed." }
        $ver = ([regex]::Match([IO.File]::ReadAllText($main), "AppVersion = '([^']+)'")).Groups[1].Value
        Get-ChildItem -LiteralPath $new -Recurse -File | Unblock-File -ErrorAction SilentlyContinue
        Set-Content -LiteralPath (Join-Path $new 'version.txt') -Value ("$ver ($version) installed " + (Get-Date -Format 'yyyy-MM-dd HH:mm')) -Encoding ASCII

        # Windows will not rename a folder a process is sitting in. The in-app updater (and anyone who runs this from the app
        # folder) starts inside it, so step out first.
        if (([Environment]::CurrentDirectory + '\').StartsWith($InstallDir.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase)) { [Environment]::CurrentDirectory = [IO.Path]::GetTempPath() }
        if (($PWD.ProviderPath + '\').StartsWith($InstallDir.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase)) { Set-Location -LiteralPath ([IO.Path]::GetTempPath()) }
        $had = Test-Path -LiteralPath $app
        if ($had) { $old = ''; try { $old = (Get-Content -LiteralPath (Join-Path $app 'version.txt') -ErrorAction Stop | Select-Object -First 1) } catch {}; Say "Updating (was: $old)" }
        [void](New-Item -ItemType Directory -Force -Path $InstallDir)
        $bak = $app + '.old'; if (Test-Path -LiteralPath $bak) { Remove-Item -LiteralPath $bak -Recurse -Force }
        if ($had) { Move-Item -LiteralPath $app -Destination $bak }
        try { Move-Item -LiteralPath $new -Destination $app } catch { if ($had -and (Test-Path -LiteralPath $bak)) { Move-Item -LiteralPath $bak -Destination $app }; throw }
        if (Test-Path -LiteralPath $bak) { Remove-Item -LiteralPath $bak -Recurse -Force -ErrorAction SilentlyContinue }
        Say "Installed Hufschmied $ver to $app" 'Green'

        $ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        $args2 = "-NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File `"$(Join-Path $app 'Hufschmied.ps1')`""
        $ico = Join-Path $app 'Hufschmied.ico'
        try { & $ps -NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File (Join-Path $app 'Hufschmied.ps1') -WriteIcon $ico } catch {}
        if (-not $NoShortcuts) {
            try {
                $sh = New-Object -ComObject WScript.Shell
                $targets = @((Join-Path ([Environment]::GetFolderPath('Programs')) 'Hufschmied.lnk')); if (-not $NoDesktop) { $targets += (Join-Path ([Environment]::GetFolderPath('DesktopDirectory')) 'Hufschmied.lnk') }
                $iconLoc = $(if (Test-Path -LiteralPath $ico) { $ico } else { (Join-Path $env:SystemRoot 'System32\imageres.dll') + ',187' })
                $appId = 'Hufschmied.HorseWorkshop'   # one fixed Windows app identity: taskbar, Start and Search all see the same app (and its icon), not "PowerShell"
                $haveId = $false; try { Add-Type -TypeDefinition $script:LnkCs -ErrorAction Stop; $haveId = $true } catch {}
                foreach ($lnk in $targets) {
                    $same = $false
                    if (Test-Path -LiteralPath $lnk) { try { $o = $sh.CreateShortcut($lnk); $same = ($o.TargetPath -ieq $ps -and $o.Arguments -ceq $args2 -and ($o.IconLocation -replace ',\d+$', '') -ieq ($iconLoc -replace ',\d+$', '')) } catch {} }
                    if (-not $same) {   # an unchanged shortcut is left alone, so Windows does not treat every reinstall as a brand-new app
                        $s = $sh.CreateShortcut($lnk); $s.TargetPath = $ps; $s.Arguments = $args2; $s.WorkingDirectory = $app; $s.Description = 'Hufschmied - horse workshop'
                        $s.IconLocation = $iconLoc; $s.Save()
                    }
                    if ($haveId) { try { if ([HufLnk]::GetAppId($lnk) -cne $appId) { [HufLnk]::SetAppId($lnk, $appId) } } catch {} }
                    Say "shortcut: $lnk$(if ($same) { ' (unchanged)' })"
                }
                try { Add-Type -Namespace HufSh -Name N -MemberDefinition '[System.Runtime.InteropServices.DllImport("shell32.dll")] public static extern void SHChangeNotify(int e, uint f, System.IntPtr a, System.IntPtr b);'; [HufSh.N]::SHChangeNotify(0x08000000, 0, [IntPtr]::Zero, [IntPtr]::Zero) } catch {}   # refresh icons
            } catch { Say "Could not create shortcuts ($($_.Exception.Message)). Start it with Start-Hufschmied.bat in $app" 'Yellow' }
        }
        Say 'Update later: run the same install line again.   Remove: see the README (-Uninstall).'
        if (-not $NoLaunch) { Say 'Starting Hufschmied ...'; Start-Process -FilePath $ps -ArgumentList $args2 -WorkingDirectory $app -WindowStyle Hidden }
    } finally { Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue }
}

#PAYLOAD#
# ---- entry: arguments (saved file) or environment variables (one-liner)
$hArgs = @{}
$a = @($args); for ($i = 0; $i -lt $a.Count; $i++) {
    switch -regex ([string]$a[$i]) {
        '^-Uninstall$' { $hArgs.Uninstall = $true } '^-NoDesktop$' { $hArgs.NoDesktop = $true } '^-NoShortcuts$' { $hArgs.NoShortcuts = $true } '^-NoLaunch$' { $hArgs.NoLaunch = $true }
        '^-Ref$' { $i++; $hArgs.Ref = [string]$a[$i] } '^-Repo$' { $i++; $hArgs.Repo = [string]$a[$i] } '^-Source$' { $i++; $hArgs.Source = [string]$a[$i] } '^-InstallDir$' { $i++; $hArgs.InstallDir = [string]$a[$i] }
    }
}
if ($env:HUFSCHMIED_UNINSTALL -eq '1') { $hArgs.Uninstall = $true }; if ($env:HUFSCHMIED_NODESKTOP -eq '1') { $hArgs.NoDesktop = $true }
if ($env:HUFSCHMIED_NOSHORTCUTS -eq '1') { $hArgs.NoShortcuts = $true }; if ($env:HUFSCHMIED_NOLAUNCH -eq '1') { $hArgs.NoLaunch = $true }
if ($env:HUFSCHMIED_REF -and -not $hArgs.Ref) { $hArgs.Ref = $env:HUFSCHMIED_REF }; if ($env:HUFSCHMIED_REPO -and -not $hArgs.Repo) { $hArgs.Repo = $env:HUFSCHMIED_REPO }
Install-Hufschmied @hArgs
if ($script:PayloadDir) { Remove-Item -LiteralPath $script:PayloadDir -Recurse -Force -ErrorAction SilentlyContinue }
