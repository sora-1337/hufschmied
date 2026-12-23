<#
  Hufschmied  -  a gentle horse workshop for "Horses of Hoofprint Bay"      v0.81
  (English name: "The Farrier")

  Plain Windows PowerShell 5.1 + Windows Forms. Nothing to install, no admin. Talks to the internet only when you click Help > Check for updates.
  Edits the game's exported horse files:  Saves~\Horses\<id>.json  +  <id>.png

  Safety, built in:
    * never touches Games\ (ranch saves) - it only READS them when healing a damaged horse
    * a backup of every file is made before it is changed (Documents\Hufschmied Backups\Edits)
    * a full snapshot of the horse folder is made automatically (Documents\Hufschmied Backups\Snapshots)
    * each save is re-read and checked before it replaces the original
    * refuses to save while the game is running (live folder only)
    * imports from other players are checked: flat <uuid>.json/.png names only, size limits,
      JSON must parse, PNG header must be real. Nothing is ever executed.
  Trait names and descriptions are the game's own texts (see ENUMS.md).
#>
[CmdletBinding()]
param(
    [string]$HorsesPath,
    [switch]$SelfTest,
    [string]$Screenshot,
    [string]$Lang,
    [string]$OpenSave,
    [string]$ShotSave,
    [string]$WriteIcon
)
$ErrorActionPreference = 'Stop'
$script:Inv = [System.Globalization.CultureInfo]::InvariantCulture
$script:AppTitle = 'Hufschmied'
$script:AppVersion = '0.94'
# The updaters of 0.87 - 0.93 look for this exact text (no quotes) to see that an update arrived. Keep it equal to the version above.
# AppVersion = 0.94
$script:AppReleased = '2026-12-23'
$script:AppDir = $PSScriptRoot; if (-not $script:AppDir -and $MyInvocation.MyCommand.Path) { $script:AppDir = Split-Path -Parent $MyInvocation.MyCommand.Path }
$script:LiveDefault = Join-Path ([Environment]::GetFolderPath('UserProfile')) 'AppData\LocalLow\ThogliStudios\Horses of Hoofprint Bay\Saves~\Horses'
$script:BackupRoot = Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'Hufschmied Backups'

# =============================================================== lossless JSON ====
# =============================================================== native helpers (compiled in memory) ====
# The JSON reader/writer and a few window helpers are small C# classes: about 100x faster than the same loops in PowerShell.
# They are compiled in memory at start (no dll is written to disk, so Windows SmartScreen / Smart App Control has no unsigned file to complain about).
$script:NativeCs = @'
using System; using System.Collections; using System.Collections.Specialized; using System.Globalization; using System.Runtime.InteropServices; using System.Text; using System.Windows.Forms;
public class JNum { public string Raw; public JNum(string raw) { Raw = raw; } public override string ToString() { return Raw; } }
public static class HJson {
    sealed class P {
        public string t; public int i, n;
        public P(string text) { t = text; n = text.Length; }
        public void Ws() { while (i < n && char.IsWhiteSpace(t[i])) i++; }
        public object Value() {
            Ws(); if (i >= n) throw new Exception("Unexpected end of JSON");
            char c = t[i];
            if (c == '{') return Obj();
            if (c == '[') return Arr();
            if (c == '"') return Str();
            if (c == 't' && string.CompareOrdinal(t, i, "true", 0, 4) == 0) { i += 4; return true; }
            if (c == 'f' && string.CompareOrdinal(t, i, "false", 0, 5) == 0) { i += 5; return false; }
            if (c == 'n' && string.CompareOrdinal(t, i, "null", 0, 4) == 0) { i += 4; return null; }
            int s = i;
            while (i < n && "-+.eE0123456789".IndexOf(t[i]) >= 0) i++;
            if (i == s) throw new Exception("Unexpected character '" + c + "' at " + s);
            return new JNum(t.Substring(s, i - s));
        }
        string Str() {
            int k = i + 1, start = k; StringBuilder sb = null;
            while (true) {
                if (k >= n) throw new Exception("Unterminated string in JSON");
                char ch = t[k];
                if (ch == '"') break;
                if (ch == '\\') {
                    if (sb == null) sb = new StringBuilder();
                    sb.Append(t, start, k - start); k++;
                    if (k >= n) throw new Exception("Unterminated string in JSON");
                    switch (t[k]) {
                        case '"': sb.Append('"'); break; case '\\': sb.Append('\\'); break; case '/': sb.Append('/'); break;
                        case 'b': sb.Append('\b'); break; case 'f': sb.Append('\f'); break; case 'n': sb.Append('\n'); break;
                        case 'r': sb.Append('\r'); break; case 't': sb.Append('\t'); break;
                        case 'u': sb.Append((char)Convert.ToInt32(t.Substring(k + 1, 4), 16)); k += 4; break;
                        default: throw new Exception("Bad escape in JSON string at " + k);
                    }
                    k++; start = k; continue;
                }
                k++;
            }
            i = k + 1;
            if (sb == null) return t.Substring(start, k - start);
            sb.Append(t, start, k - start); return sb.ToString();
        }
        object Obj() {
            OrderedDictionary d = new OrderedDictionary(StringComparer.OrdinalIgnoreCase);
            i++; Ws(); if (t[i] == '}') { i++; return d; }
            while (true) {
                Ws(); if (t[i] != '"') throw new Exception("Expected property name at " + i);
                string key = Str(); Ws();
                if (t[i] != ':') throw new Exception("Expected ':' at " + i);
                i++; d[key] = Value(); Ws();
                char c = t[i]; i++;
                if (c == ',') continue; if (c == '}') break;
                throw new Exception("Expected ',' or '}' at " + (i - 1));
            }
            return d;
        }
        object Arr() {
            ArrayList l = new ArrayList();
            i++; Ws(); if (t[i] == ']') { i++; return l; }
            while (true) {
                l.Add(Value()); Ws();
                char c = t[i]; i++;
                if (c == ',') continue; if (c == ']') break;
                throw new Exception("Expected ',' or ']' at " + (i - 1));
            }
            return l;
        }
    }
    public static object Parse(string text) {
        P p = new P(text); object v = p.Value(); p.Ws();
        if (p.i != p.n) throw new Exception("Unexpected data after JSON at " + p.i);
        return v;
    }
    static void Esc(StringBuilder sb, string s) {
        sb.Append('"');
        foreach (char ch in s) {
            int c = ch;
            if (c == 34) sb.Append("\\\""); else if (c == 92) sb.Append("\\\\"); else if (c == 8) sb.Append("\\b"); else if (c == 12) sb.Append("\\f");
            else if (c == 10) sb.Append("\\n"); else if (c == 13) sb.Append("\\r"); else if (c == 9) sb.Append("\\t");
            else if (c < 32) sb.Append("\\u").Append(c.ToString("x4")); else sb.Append(ch);
        }
        sb.Append('"');
    }
    static void W(StringBuilder sb, object v, int lvl) {
        if (v == null) { sb.Append("null"); return; }
        if (v is bool) { sb.Append((bool)v ? "true" : "false"); return; }
        JNum jn = v as JNum; if (jn != null) { sb.Append(jn.Raw); return; }
        if (v is int) { sb.Append(((int)v).ToString(CultureInfo.InvariantCulture)); return; }
        if (v is long) { sb.Append(((long)v).ToString(CultureInfo.InvariantCulture)); return; }
        if (v is double) { string d = ((double)v).ToString("R", CultureInfo.InvariantCulture); if (d.IndexOfAny(new char[] { '.', 'e', 'E' }) < 0) d += ".0"; sb.Append(d); return; }
        string str = v as string; if (str != null) { Esc(sb, str); return; }
        IDictionary dict = v as IDictionary;
        if (dict != null) {
            if (dict.Count == 0) { sb.Append("{}"); return; }
            sb.Append("{\n"); int k = 0, cnt = dict.Count;
            foreach (DictionaryEntry de in dict) {
                sb.Append(' ', 4 * (lvl + 1)); Esc(sb, Convert.ToString(de.Key, CultureInfo.InvariantCulture)); sb.Append(": ");
                W(sb, de.Value, lvl + 1); k++; if (k < cnt) sb.Append(','); sb.Append('\n');
            }
            sb.Append(' ', 4 * lvl).Append('}'); return;
        }
        IList list = v as IList;
        if (list != null) {
            if (list.Count == 0) { sb.Append("[]"); return; }
            sb.Append("[\n"); int cnt = list.Count;
            for (int k = 0; k < cnt; k++) { sb.Append(' ', 4 * (lvl + 1)); W(sb, list[k], lvl + 1); if (k < cnt - 1) sb.Append(','); sb.Append('\n'); }
            sb.Append(' ', 4 * lvl).Append(']'); return;
        }
        throw new NotSupportedException("Cannot write type " + v.GetType().Name);
    }
    public static string Write(object root) { StringBuilder sb = new StringBuilder(); W(sb, root, 0); return sb.ToString(); }
}
public static class HPaint {
    [DllImport("user32.dll")] static extern IntPtr SendMessage(IntPtr h, int m, IntPtr w, IntPtr l);
    [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr h, int cmd);
    [DllImport("kernel32.dll")] static extern IntPtr GetConsoleWindow();
    [DllImport("kernel32.dll")] static extern bool FreeConsole();
    [DllImport("kernel32.dll")] static extern uint GetConsoleProcessList(uint[] ids, uint count);
    [DllImport("shell32.dll", CharSet = CharSet.Unicode)] static extern int SetCurrentProcessExplicitAppUserModelID(string id);
    public static void SetAppId(string id) { SetCurrentProcessExplicitAppUserModelID(id); }
    // the app is a window, not a console program: hide a console only we use, and always let go of it so closing a shell window cannot close the app
    public static void DetachConsole() {
        IntPtr w = GetConsoleWindow(); if (w == IntPtr.Zero) return;
        uint n = GetConsoleProcessList(new uint[8], 8);
        if (n <= 1) ShowWindow(w, 0);
        FreeConsole();
    }
    [DllImport("user32.dll", CharSet = CharSet.Unicode, EntryPoint = "SendMessageW")] static extern IntPtr SendMessageS(IntPtr h, int m, IntPtr w, string l);
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowText(IntPtr h, StringBuilder sb, int n);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    public static void Cue(Control c, string text) { if (c.IsHandleCreated) SendMessageS(c.Handle, 0x1501, (IntPtr)1, text); }
    // who has the foreground right now (for the optional focus log)
    public static string Foreground() { IntPtr h = GetForegroundWindow(); if (h == IntPtr.Zero) return "none"; StringBuilder sb = new StringBuilder(200); GetWindowText(h, sb, 200); uint pid; GetWindowThreadProcessId(h, out pid); string n = ""; try { n = System.Diagnostics.Process.GetProcessById((int)pid).ProcessName; } catch {} return n + " | " + sb.ToString(); }
    public static void Suspend(Control c) { if (c.IsHandleCreated) SendMessage(c.Handle, 0x000B, IntPtr.Zero, IntPtr.Zero); }
    public static void Resume(Control c) { if (c.IsHandleCreated) { SendMessage(c.Handle, 0x000B, (IntPtr)1, IntPtr.Zero); c.Invalidate(true); c.Update(); } }
}
// Scrolling the mouse wheel over a drop-down or a number box must scroll the page, never change the value ("ghost scrolling").
public class WheelGuard : IMessageFilter {
    [DllImport("user32.dll")] static extern IntPtr SendMessage(IntPtr h, int m, IntPtr w, IntPtr l);
    public bool PreFilterMessage(ref Message m) {
        if (m.Msg != 0x020A) return false;
        Control c = Control.FromChildHandle(m.HWnd); if (c == null) return false;
        Control t = null; for (Control k = c; k != null && k != k.TopLevelControl; k = k.Parent) { if (k is ComboBox || k is NumericUpDown || (k.GetType().Name == "GaugeSlider" && (Control.ModifierKeys & Keys.Control) == 0)) { t = k; break; } if (k is ScrollableControl && !(k is UpDownBase) && k != c) break; }
        if (t == null) return false;
        ComboBox cb = t as ComboBox; if (cb != null && cb.DroppedDown) return false;
        for (Control p = t.Parent; p != null; p = p.Parent) {
            ScrollableControl sc = p as ScrollableControl;
            if (sc != null && sc.AutoScroll && sc.VerticalScroll.Visible) { SendMessage(sc.Handle, 0x020A, m.WParam, m.LParam); break; }
        }
        return true;
    }
}
'@
function Import-NativeCode([string]$source, [string[]]$refs, [string]$probe = 'HJson') {
    if (-not ($probe -as [type])) { Add-Type -TypeDefinition $source -ReferencedAssemblies $refs }
}
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Import-NativeCode $script:NativeCs @('System.Windows.Forms', 'System.Drawing')
function Skip-JWs { while ($script:ji -lt $script:jn -and [char]::IsWhiteSpace($script:jt[$script:ji])) { $script:ji++ } }
function Read-JString {
    $t = $script:jt; $i = $script:ji + 1; $start = $i; $sb = $null
    while ($true) {
        if ($i -ge $script:jn) { throw 'Unterminated string in JSON' }
        $ch = $t[$i]
        if ($ch -eq '"') { break }
        if ($ch -eq '\') {
            if ($null -eq $sb) { $sb = New-Object System.Text.StringBuilder }
            [void]$sb.Append($t, $start, $i - $start)
            $i++
            switch ($t[$i]) {
                '"' { [void]$sb.Append('"') }
                '\' { [void]$sb.Append('\') }
                '/' { [void]$sb.Append('/') }
                'b' { [void]$sb.Append([char]8) }
                'f' { [void]$sb.Append([char]12) }
                'n' { [void]$sb.Append([char]10) }
                'r' { [void]$sb.Append([char]13) }
                't' { [void]$sb.Append([char]9) }
                'u' { [void]$sb.Append([char][Convert]::ToInt32($t.Substring($i + 1, 4), 16)); $i += 4 }
                default { throw "Bad escape in JSON string at $i" }
            }
            $i++; $start = $i; continue
        }
        $i++
    }
    $script:ji = $i + 1
    if ($null -eq $sb) { return $t.Substring($start, $i - $start) }
    [void]$sb.Append($t, $start, $i - $start)
    return $sb.ToString()
}
function Read-JObject {
    $d = [ordered]@{}
    $script:ji++
    Skip-JWs
    if ($script:jt[$script:ji] -eq '}') { $script:ji++; return $d }
    while ($true) {
        Skip-JWs
        if ($script:jt[$script:ji] -ne '"') { throw "Expected property name at $($script:ji)" }
        $k = Read-JString
        Skip-JWs
        if ($script:jt[$script:ji] -ne ':') { throw "Expected ':' at $($script:ji)" }
        $script:ji++
        $d[$k] = Read-JValue
        Skip-JWs
        $c = $script:jt[$script:ji]; $script:ji++
        if ($c -eq ',') { continue }
        if ($c -eq '}') { break }
        throw "Expected ',' or '}' at $($script:ji - 1)"
    }
    return $d
}
function Read-JArray {
    $l = New-Object System.Collections.ArrayList
    $script:ji++
    Skip-JWs
    if ($script:jt[$script:ji] -eq ']') { $script:ji++; return ,$l }
    while ($true) {
        [void]$l.Add((Read-JValue))
        Skip-JWs
        $c = $script:jt[$script:ji]; $script:ji++
        if ($c -eq ',') { continue }
        if ($c -eq ']') { break }
        throw "Expected ',' or ']' at $($script:ji - 1)"
    }
    return ,$l
}
function Read-JValue {
    Skip-JWs
    if ($script:ji -ge $script:jn) { throw 'Unexpected end of JSON' }
    $c = $script:jt[$script:ji]
    if ($c -eq '{') { return (Read-JObject) }
    if ($c -eq '[') { return ,(Read-JArray) }
    if ($c -eq '"') { return (Read-JString) }
    if ($c -eq 't' -and $script:jt.Substring($script:ji, 4) -eq 'true') { $script:ji += 4; return $true }
    if ($c -eq 'f' -and $script:jt.Substring($script:ji, 5) -eq 'false') { $script:ji += 5; return $false }
    if ($c -eq 'n' -and $script:jt.Substring($script:ji, 4) -eq 'null') { $script:ji += 4; return $null }
    $s = $script:ji
    while ($script:ji -lt $script:jn -and '-+.eE0123456789'.IndexOf($script:jt[$script:ji]) -ge 0) { $script:ji++ }
    if ($script:ji -eq $s) { throw "Unexpected character '$c' at $s" }
    return [JNum]::new($script:jt.Substring($s, $script:ji - $s))
}
function ConvertFrom-JsonLossless([string]$Text) {
    try { $v = [HJson]::Parse($Text); return ,$v } catch {}   # compiled reader; the PowerShell reader below also gives the exact error text for damaged files
    return ConvertFrom-JsonLosslessPs $Text
}
function ConvertFrom-JsonLosslessPs([string]$Text) {
    $script:jt = $Text; $script:ji = 0; $script:jn = $Text.Length
    $v = Read-JValue
    Skip-JWs
    if ($script:ji -ne $script:jn) { throw "Unexpected data after JSON at $($script:ji)" }
    return ,$v
}
function ConvertTo-JString([string]$s) {
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append('"')
    foreach ($ch in $s.ToCharArray()) {
        $n = [int]$ch
        if ($n -eq 34) { [void]$sb.Append('\"') }
        elseif ($n -eq 92) { [void]$sb.Append('\\') }
        elseif ($n -eq 8) { [void]$sb.Append('\b') }
        elseif ($n -eq 12) { [void]$sb.Append('\f') }
        elseif ($n -eq 10) { [void]$sb.Append('\n') }
        elseif ($n -eq 13) { [void]$sb.Append('\r') }
        elseif ($n -eq 9) { [void]$sb.Append('\t') }
        elseif ($n -lt 32) { [void]$sb.Append(('\u{0:x4}' -f $n)) }
        else { [void]$sb.Append($ch) }
    }
    [void]$sb.Append('"')
    return $sb.ToString()
}
function Format-Double([double]$d) {
    $s = $d.ToString('R', $script:Inv)
    if ($s -notmatch '[\.eE]') { $s += '.0' }
    return $s
}
function Write-JValue([System.Text.StringBuilder]$sb, $v, [int]$lvl) {
    if ($null -eq $v) { [void]$sb.Append('null'); return }
    if ($v -is [bool]) { [void]$sb.Append($(if ($v) { 'true' } else { 'false' })); return }
    if ($v -is [JNum]) { [void]$sb.Append($v.Raw); return }
    if ($v -is [int] -or $v -is [long]) { [void]$sb.Append($v.ToString($script:Inv)); return }
    if ($v -is [double]) { [void]$sb.Append((Format-Double $v)); return }
    if ($v -is [string]) { [void]$sb.Append((ConvertTo-JString $v)); return }
    $pad = '    ' * ($lvl + 1); $padEnd = '    ' * $lvl
    if ($v -is [System.Collections.IDictionary]) {
        if ($v.Count -eq 0) { [void]$sb.Append('{}'); return }
        [void]$sb.Append("{`n")
        $i = 0; $n = $v.Count
        foreach ($k in @($v.Keys)) {
            [void]$sb.Append($pad); [void]$sb.Append((ConvertTo-JString ([string]$k))); [void]$sb.Append(': ')
            Write-JValue $sb $v[$k] ($lvl + 1)
            $i++; if ($i -lt $n) { [void]$sb.Append(',') }
            [void]$sb.Append("`n")
        }
        [void]$sb.Append($padEnd); [void]$sb.Append('}'); return
    }
    if ($v -is [System.Collections.IList]) {
        if ($v.Count -eq 0) { [void]$sb.Append('[]'); return }
        [void]$sb.Append("[`n")
        $n = $v.Count
        for ($i = 0; $i -lt $n; $i++) {
            [void]$sb.Append($pad)
            Write-JValue $sb $v[$i] ($lvl + 1)
            if ($i -lt $n - 1) { [void]$sb.Append(',') }
            [void]$sb.Append("`n")
        }
        [void]$sb.Append($padEnd); [void]$sb.Append(']'); return
    }
    throw "Cannot write type $($v.GetType().Name)"
}
function ConvertTo-JsonLosslessPs($root) { $sb = New-Object System.Text.StringBuilder; Write-JValue $sb $root 0; return $sb.ToString() }
function ConvertTo-JsonLossless($root) {
    try { return [HJson]::Write($root) } catch {}
    return ConvertTo-JsonLosslessPs $root
}
function New-JInt([int]$i) { return [JNum]::new($i.ToString($script:Inv)) }
function New-JFloat([double]$d) { return [JNum]::new((Format-Double $d)) }
function ConvertTo-Double($v) { if ($v -is [JNum]) { return [double]::Parse($v.Raw, $script:Inv) } return [double]$v }

# =============================================================== the Dex (names, symbols, colours, texts) ====
# Names/descriptions for personalities, conditions, disciplines, activities are the game's own texts.
$script:Dex = @{ Gender = [ordered]@{}; Status = [ordered]@{}; Personality = [ordered]@{}; Medical = [ordered]@{}; Tack = [ordered]@{}; Discipline = [ordered]@{}; Activity = [ordered]@{} }
function Add-Dex([string]$kind, [int]$v, [string]$name, [int]$sym, [string]$hex, [string]$text) {
    $script:Dex[$kind][[string]$v] = @{ Kind = $kind; Value = $v; Name = $name; Sym = [string][char]$sym; Col = [Drawing.ColorTranslator]::FromHtml('#' + $hex); Text = $text }
}
Add-Type -AssemblyName System.Drawing
# colour families (all soft pastels)
$cPink = 'F9D3E3'; $cPeach = 'FFDDC2'; $cButter = 'FFF0B3'; $cMint = 'CBEFD8'; $cSky = 'CCE6FF'; $cLav = 'DDD3FF'; $cCoral = 'FFC7C0'; $cSand = 'EBDCC8'; $cGrey = 'E3E6EC'

Add-Dex Gender 0 'Mare' 0x2640 $cPink 'A female horse. Mares can be covered by a stallion and carry a foal.'
Add-Dex Gender 1 'Stallion' 0x2642 $cSky 'A male horse. Stallions cover mares at the breeding station and their semen can be sold. They can get injured fighting another stallion over a mare.'
Add-Dex Gender 2 'Gelding' 0x2702 $cSand 'A neutered male (the game has a "geld a stallion" achievement). A gelding is not used for breeding.'

Add-Dex Status -1 'Never owned' 0x25CB $cGrey 'Not yours (a horse for sale in town, or one that was never at your yard).'
Add-Dex Status 0 'At the yard' 0x2302 $cMint 'Lives at your yard right now.'
Add-Dex Status 1 'Boarded (no training)' 0x25A3 $cButter 'A boarder at your stables - part board / full board without training.'
Add-Dex Status 2 'Boarded (with training)' 0x25A4 $cPeach 'A boarder at your stables who is also being trained.'
Add-Dex Status 3 'Sold' 0x0024 $cLav 'Was sold to someone else.'
Add-Dex Status 4 'Exported' 0x279C $cSky 'Exported to the export folder - this is the status of every file you can share with other players.'
Add-Dex Status 5 'Removed (overcrowded)' 0x2298 $cGrey 'Left the stables because there was no room.'
Add-Dex Status 6 'Died (old age)' 0x271D $cLav 'Passed away of old age.'
Add-Dex Status 7 'Died (medical)' 0x271A $cCoral 'Passed away from a medical condition.'
Add-Dex Status 8 'Livery' 0x25A4 $cButter 'A livery (boarding) horse.'

# personalities - game text, verbatim
Add-Dex Personality 0 'Easy Keeper' 0x263A $cMint 'Needs less feed than other horses to keep body condition. If not watched carefully the horse might become overweight and is at a higher risk for laminitis.'
Add-Dex Personality 1 'Hard Keeper' 0x2639 $cPeach 'Needs more feed than other horses to keep body condition. The horse may require additional feed to not get underweight.'
Add-Dex Personality 2 'Snacky' 0x273F $cPeach 'Gains more confidence from snacks.'
Add-Dex Personality 3 'Cuddly' 0x2665 $cPink 'Gains more confidence from scratches on its itchy spot.'
Add-Dex Personality 4 'Neat Freak' 0x2727 $cSky 'Gets less dirty in the paddock or fields.'
Add-Dex Personality 5 'Mud Lover' 0x2248 $cSand 'Gets more dirty in the paddock or fields.'
Add-Dex Personality 6 'Sure Footed' 0x25C6 $cMint 'Less likely to get injured in the fields or when stumbling over jumps.'
Add-Dex Personality 7 'Injury Prone' 0x271A $cCoral 'More prone to injury in the fields or even the paddock and when stumbling over jumps.'
Add-Dex Personality 8 'Good Mom' 0x2740 $cPink 'Gives a foal additional strength, endurance and confidence. Doesn''t have influence on the foal''s potential.'
Add-Dex Personality 9 'Good Inheritance' 0x2B06 $cLav 'If bred, the potential of the foal is slightly increased.'
Add-Dex Personality 10 'Bad Inheritance' 0x2B07 $cGrey 'If bred, the potential of a foal is slightly decreased.'
Add-Dex Personality 11 'Rebellious' 0x26A1 $cCoral 'Even with full confidence, the horse might still speed up or slow down on its own.'
Add-Dex Personality 12 'Energetic' 0x263C $cButter 'Needs more exercise to not get explosive. Would usually rather speed up than slow down and may change gaits even with full confidence.'
Add-Dex Personality 13 'Chill' 0x263E $cSky 'Doesn''t get explosive as easily. Would usually rather slow down than speed up and may change gaits even with full confidence.'

# medical conditions - game text, verbatim (soft colour = how serious)
Add-Dex Medical 0 'Abrasion' 0x271A $cButter 'An abrasion can occur in the fields or if the horse fell during riding. Usually you don''t have to do anything. Only in very rare cases will the abrasion get infected, if it is not treated with an antiseptic.'
Add-Dex Medical 1 'Infected Abrasion' 0x271A $cPeach 'An abrasion that got infected. You can treat it with an antiseptic. In rare cases the horse may develop sepsis if the infected abrasion is not treated.'
Add-Dex Medical 2 'Cut' 0x271A $cButter 'A cut can occur in the fields or if the horse fell during riding. In some cases the cut will get infected, if it is not treated with an antiseptic.'
Add-Dex Medical 3 'Infected Cut' 0x271A $cPeach 'A cut that got infected. You can treat it with an antiseptic. The horse may develop sepsis if the infected cut is not treated.'
Add-Dex Medical 4 'Sepsis' 0x271A $cCoral 'A severe medical condition as a result of an infection. If not treated by a vet the horse might die!'
Add-Dex Medical 5 'Lameness' 0x271A $cPeach 'After multiple falls when riding the horse might get lame. Injury prone horses might get lame in the fields. You can''t ride a lame horse and it should be visited by a vet in order to heal faster.'
Add-Dex Medical 6 'Thirst' 0x271A $cButter 'The horse does not have enough water to drink! It will get dehydrated if it is not watered.'
Add-Dex Medical 7 'Dehydration' 0x271A $cCoral 'The horse is dehydrated and very weak as a result! It will be taken away by animal welfare if it is not watered!'
Add-Dex Medical 8 'Hunger' 0x271A $cButter 'The horse does not have enough to eat! It will get malnourished if it is not fed. For a horse that doesn''t work much, hay or grazing in the fields is usually enough. If a horse works a lot or is a hard keeper, it needs additional grain.'
Add-Dex Medical 9 'Malnourished' 0x271A $cCoral 'The horse is malnourished and very weak as a result! It will be taken away by animal welfare if it is not fed more!'
Add-Dex Medical 10 'Thrush' 0x271A $cPeach 'The horse got thrush in its hooves because it had to stay in a dirty stable! Treat it with H2O2, otherwise the hoof is very susceptible to a hoof abscess.'
Add-Dex Medical 11 'Saddle sores' 0x271A $cPeach 'If you ride your horse without brushing it where the saddle goes, it might develop saddle sores. Treat them with some cream to ease the pain and make them heal faster.'
Add-Dex Medical 12 'Hoof abscess' 0x271A $cCoral 'The horse got a hoof abscess. This can happen because it had untreated thrush or you were riding when it had stones in the hoof (because the hooves were not picked out). Call a vet to relieve the abscess.'
Add-Dex Medical 13 'Exhaustion' 0x271A $cPeach 'The horse is exhausted because you exercised it too much! It won''t be as strong, will have less endurance, and won''t be able to gain strength or endurance while it is exhausted. Give it some rest and only work your horse very carefully for the next couple of days or it might injure its tendons!'
Add-Dex Medical 14 'Tendon injury' 0x271A $cCoral 'You overworked the horse too much! It got a tendon injury. The vet might be able to speed up the healing process, but the horse mostly needs rest.'
Add-Dex Medical 15 'Explosive' 0x26A1 $cPeach 'The horse is full of energy, explosive and dangerous to ride because it didn''t have enough exercise (e.g. training) or time in the fields. The "Lunging free" course is a good one to let the horse blow off some steam (use at least a quarter of its available exercise).'
Add-Dex Medical 16 'Overweight' 0x271A $cButter 'The horse ate too much for how much it is exercising. It will get laminitis if you don''t exercise more or feed less.'
Add-Dex Medical 17 'Laminitis' 0x271A $cCoral 'The horse got laminitis because it was overweight for too long. It will be taken away by animal welfare if it isn''t treated! Call a vet and make sure its feed is limited by leaving it in the stable with a limited amount of hay.'
Add-Dex Medical 18 'Death' 0x271D $cLav 'The horse will get taken away by animal welfare or die. It''s now too late to prevent this.'

$i = 0; foreach ($t in @(@('Bridle', 'The headgear used to guide the horse.'), @('Saddle', 'The saddle.'), @('Saddle pad', 'Goes under the saddle.'), @('Half pad', 'A half pad (extra cushioning under the saddle).'), @('Breast collar', 'A strap across the horse''s chest that keeps the saddle from sliding back.'), @('Front boots', 'Leg protection for the front legs.'), @('Hind boots', 'Leg protection for the hind legs.'), @('Ear bonnet', 'A cover for the ears.'), @('Rug', 'A blanket for the horse.'))) { Add-Dex Tack $i $t[0] 0x25A0 $cGrey $t[1]; $i++ }
Add-Dex Discipline 0 'Training' 0x2605 $cButter 'General training experience (the game names this slot "Training").'
Add-Dex Discipline 1 'Caprilli' 0x265E $cMint 'Experience in the Caprilli discipline.'
Add-Dex Discipline 2 'Showjumping' 0x2658 $cSky 'Experience in Showjumping.'
Add-Dex Discipline 3 'Cross Country' 0x26F0 $cPeach 'Experience in Cross Country.'
$i = 0; foreach ($n in 'Fed', 'Brushed', 'Exercised', 'Competed', 'Covered a mare', 'Semen traded', 'Trained (by staff)', 'Lesson') { Add-Dex Activity $i $n 0x2022 $cGrey "Something that happened to this horse today: $n."; $i++ }

function Get-DexEntry([string]$kind, $value) {
    $k = [string][int](ConvertTo-Double $value)
    if ($script:Dex[$kind].Contains($k)) { return $script:Dex[$kind][$k] }
    return @{ Kind = $kind; Value = [int]$k; Name = "Unknown ($k)"; Sym = '?'; Col = [Drawing.ColorTranslator]::FromHtml('#E3E6EC'); Text = 'This value is not in the game data I could read. Leave it as it is unless you know what it does.' }
}

# =============================================================== model helpers ====
function Get-ByPath($root, $path) {
    $cur = $root
    foreach ($p in $path) {
        if ($null -eq $cur) { return $null }
        if ($cur -is [System.Collections.IDictionary]) { if (-not $cur.Contains($p)) { return $null }; $cur = $cur[$p] }
        elseif ($cur -is [System.Collections.IList]) { if ($p -ge $cur.Count) { return $null }; $cur = $cur[$p] }
        else { return $null }
    }
    return $cur
}
function Get-ParentByPath($root, $path) {
    $cur = $root
    for ($k = 0; $k -lt $path.Count - 1; $k++) { $cur = $cur[$path[$k]] }
    return ,$cur
}
function Test-AllZero([byte[]]$b) { if ($b.Length -eq 0) { return $true }; foreach ($x in $b) { if ($x -ne 0) { return $false } }; return $true }

function ConvertTo-HorseRecord([string]$jsonPath, [string]$text) {
    $root = ConvertFrom-JsonLossless $text
    if ($root -isnot [System.Collections.IDictionary] -or $root['horseData'] -isnot [System.Collections.IDictionary]) { throw 'not a horse file (no horseData)' }
    $png = [IO.Path]::ChangeExtension($jsonPath, '.png')
    return @{ Path = $jsonPath; Png = $(if (Test-Path -LiteralPath $png) { $png } else { $null }); Root = $root; Text = $text; Dirty = $false; LooksSig = (Get-LooksSig $root['horseData']) }
}
function Read-HorseFile([string]$jsonPath) {
    $bytes = [IO.File]::ReadAllBytes($jsonPath)
    if (Test-AllZero $bytes) { throw 'file is empty or filled with zero bytes (damaged)' }
    return ConvertTo-HorseRecord $jsonPath ((New-Object System.Text.UTF8Encoding($false)).GetString($bytes))
}

# =============================================================== backups ====
function Get-EditBackupDir {
    if (-not $script:EditBackupDir) { $script:EditBackupDir = Join-Path $script:BackupRoot ('Edits\' + (Get-Date -Format 'yyyyMMdd-HHmmss')) }
    if (-not (Test-Path -LiteralPath $script:EditBackupDir)) { [void](New-Item -ItemType Directory -Force -Path $script:EditBackupDir) }
    return $script:EditBackupDir
}
function Backup-File([string]$path) {
    if (Test-Path -LiteralPath $path) { Copy-Item -LiteralPath $path -Destination (Join-Path (Get-EditBackupDir) ([IO.Path]::GetFileName($path))) -Force }
}
function Write-FileSafe([string]$path, [byte[]]$bytes) {
    $tmp = $path + '.tmp'
    [IO.File]::WriteAllBytes($tmp, $bytes)
    if (Test-Path -LiteralPath $path) { [IO.File]::Copy($tmp, $path, $true); Remove-Item -LiteralPath $tmp -Force } else { [IO.File]::Move($tmp, $path) }
}
function Save-HorseRecord($rec) {
    $text = ConvertTo-JsonLossless $rec.Root
    [void](ConvertFrom-JsonLossless $text)
    Backup-File $rec.Path
    Write-FileSafe $rec.Path ((New-Object System.Text.UTF8Encoding($false)).GetBytes($text))
    $rec.Text = $text; $rec.Dirty = $false
    try { $r = Update-HorsePngFor $rec $false; if ($r -eq 'nopack') { $script:PngNote = 'The horse picture was not redrawn (picture pack not installed).' } elseif ($r -eq 'made') { $script:PngNote = 'The horse picture was redrawn from the new looks.' } } catch { $script:PngNote = 'The horse picture could not be redrawn: ' + $_.Exception.Message }
}
function New-Snapshot([string]$horsesPath, [string]$reason) {
    Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
    $dir = Join-Path $script:BackupRoot 'Snapshots'; [void](New-Item -ItemType Directory -Force -Path $dir)
    $zipPath = Join-Path $dir ("Horses-{0}{1}.zip" -f (Get-Date -Format 'yyyyMMdd-HHmmss'), $(if ($reason) { '-' + $reason } else { '' }))
    $zip = [IO.Compression.ZipFile]::Open($zipPath, 'Create')
    try {
        foreach ($f in Get-ChildItem -LiteralPath $horsesPath -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -match $script:UuidFile }) { [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, $f.FullName, $f.Name, 'Optimal') }
    } finally { $zip.Dispose() }
    $old = @(Get-ChildItem -LiteralPath $dir -Filter *.zip | Sort-Object LastWriteTime -Descending | Select-Object -Skip 25)
    foreach ($o in $old) { Remove-Item -LiteralPath $o.FullName -Force }
    return $zipPath
}
function Invoke-AutoSnapshot([string]$horsesPath) {
    $dir = Join-Path $script:BackupRoot 'Snapshots'
    $last = if (Test-Path -LiteralPath $dir) { Get-ChildItem -LiteralPath $dir -Filter *.zip | Sort-Object LastWriteTime -Descending | Select-Object -First 1 } else { $null }
    if ($null -eq $last -or ((Get-Date) - $last.LastWriteTime).TotalHours -gt 12) { return (New-Snapshot $horsesPath 'auto') }
    return $null
}
function Get-BackupList {
    $items = @()
    $sd = Join-Path $script:BackupRoot 'Snapshots'
    if (Test-Path -LiteralPath $sd) { foreach ($z in Get-ChildItem -LiteralPath $sd -Filter *.zip | Sort-Object LastWriteTime -Descending) { $items += @{ Kind = 'Snapshot'; Path = $z.FullName; When = $z.LastWriteTime; Info = ('{0:N1} MB, whole horse folder' -f ($z.Length / 1MB)) } } }
    $ed = Join-Path $script:BackupRoot 'Edits'
    if (Test-Path -LiteralPath $ed) { foreach ($d in Get-ChildItem -LiteralPath $ed -Directory | Sort-Object Name -Descending) { $c = (Get-ChildItem -LiteralPath $d.FullName -File).Count; $items += @{ Kind = 'Before edit'; Path = $d.FullName; When = $d.LastWriteTime; Info = "$c file(s) as they were before a save" } } }
    $sv = Join-Path $script:BackupRoot 'Saves'
    if (Test-Path -LiteralPath $sv) {
        foreach ($sl in Get-ChildItem -LiteralPath $sv -Directory) {
            foreach ($d in Get-ChildItem -LiteralPath $sl.FullName -Directory | Sort-Object Name -Descending) {
                $o = Join-Path $d.FullName 'origin.txt'; if (-not (Test-Path -LiteralPath $o)) { continue }
                $items += @{ Kind = 'Save backup'; Path = $d.FullName; When = $d.LastWriteTime; Info = ('ranch save ' + $sl.Name + '\' + [IO.Path]::GetFileName(([IO.File]::ReadAllText($o).Trim())) + ' as it was before a change') }
            }
        }
    }
    return ($items | Sort-Object { $_.When } -Descending)
}
$script:UuidFile = '^[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}\.(json|png)$'
function Restore-Backup($item, [string]$horsesPath) {
    Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
    if ($item.Kind -eq 'Save backup') {
        $origin = [IO.File]::ReadAllText((Join-Path $item.Path 'origin.txt')).Trim(); $dir = Split-Path $origin -Parent
        if (-not (Test-Path -LiteralPath $dir)) { throw "The save folder $dir does not exist any more." }
        if ((Split-Path $origin -Leaf) -notmatch '^save\d*\.json$') { throw 'unexpected backup' }
        [void](Backup-SaveFile $origin)
        $n = 0
        foreach ($f in Get-ChildItem -LiteralPath $item.Path -File | Where-Object { $_.Name -match '^(save\d*\.json|validation\d*\.txt)$' }) { Write-FileSafe (Join-Path $dir $f.Name) ([IO.File]::ReadAllBytes($f.FullName)); $n++ }
        return $n
    }
    [void](New-Snapshot $horsesPath 'before-restore')
    $n = 0
    if ($item.Kind -eq 'Snapshot') {
        $zip = [IO.Compression.ZipFile]::OpenRead($item.Path)
        try {
            foreach ($e in $zip.Entries) {
                if ($e.FullName -notmatch '^(friedhof/)?[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}\.(json|png)$') { continue }
                $dest = Join-Path $horsesPath ($e.FullName -replace '/', '\')
                [void](New-Item -ItemType Directory -Force -Path (Split-Path $dest -Parent))
                $s = $e.Open(); $ms = New-Object IO.MemoryStream
                try { $s.CopyTo($ms) } finally { $s.Dispose() }
                Write-FileSafe $dest $ms.ToArray(); $n++
            }
        } finally { $zip.Dispose() }
    } else {
        foreach ($f in Get-ChildItem -LiteralPath $item.Path -File | Where-Object { $_.Name -match $script:UuidFile }) {
            $dest = Join-Path $horsesPath $f.Name
            
            Write-FileSafe $dest ([IO.File]::ReadAllBytes($f.FullName)); $n++
        }
    }
    return $n
}

function Test-GameRunning { return [bool](Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.ProcessName -like 'Horses of Hoofprint Bay*' -or $_.ProcessName -like 'HorsesOfHoofprintBay*' }) }

# =============================================================== export / import ====
function Export-HorseZip($records, [string]$zipPath) {
    Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
    if (Test-Path -LiteralPath $zipPath) { Remove-Item -LiteralPath $zipPath -Force }
    $zip = [IO.Compression.ZipFile]::Open($zipPath, 'Create')
    try {
        foreach ($r in $records) {
            [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, $r.Path, [IO.Path]::GetFileName($r.Path), 'Optimal')
            $pp = Get-ExportPng $r; if ($pp) { [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, $pp, ([string]$r.Root['horseData']['uuid'] + '.png'), 'Optimal') }
        }
    } finally { $zip.Dispose() }
}
function Export-HorseFolder($records, [string]$dest) {
    [void](New-Item -ItemType Directory -Force -Path $dest)
    foreach ($r in $records) { Copy-Item -LiteralPath $r.Path -Destination $dest -Force; $pp = Get-ExportPng $r; if ($pp) { Copy-Item -LiteralPath $pp -Destination (Join-Path $dest ([string]$r.Root['horseData']['uuid'] + '.png')) -Force } }
}
function Read-ImportSource([string]$source) {
    Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
    $files = @{}; $rejected = New-Object System.Collections.ArrayList
    $MaxJson = 1MB; $MaxPng = 12MB
    if ((Get-Item -LiteralPath $source).PSIsContainer) {
        foreach ($f in Get-ChildItem -LiteralPath $source -File) { if ($f.Name -match $script:UuidFile -and $f.Length -le $MaxPng) { $files[$f.Name] = [IO.File]::ReadAllBytes($f.FullName) } }
    } elseif ($source -like '*.zip') {
        $zip = [IO.Compression.ZipFile]::OpenRead($source)
        try {
            if ($zip.Entries.Count -gt 400) { [void]$rejected.Add("zip has $($zip.Entries.Count) entries - too many"); return @{ Items = @(); Rejected = $rejected } }
            foreach ($e in $zip.Entries) {
                if ($e.FullName.EndsWith('/')) { continue }
                if ($e.FullName -notmatch $script:UuidFile) { [void]$rejected.Add("skipped unexpected entry '$($e.FullName)'"); continue }
                $lim = if ($e.Name -like '*.json') { $MaxJson } else { $MaxPng }
                if ($e.Length -gt $lim) { [void]$rejected.Add("'$($e.Name)' is too large"); continue }
                $s = $e.Open(); $ms = New-Object IO.MemoryStream
                try { $s.CopyTo($ms) } finally { $s.Dispose() }
                $files[$e.Name] = $ms.ToArray()
            }
        } finally { $zip.Dispose() }
    } elseif ($source -like '*.json') {
        $fi = Get-Item -LiteralPath $source
        if ($fi.Name -match $script:UuidFile -and $fi.Length -le $MaxJson) {
            $files[$fi.Name] = [IO.File]::ReadAllBytes($fi.FullName)
            $png = [IO.Path]::ChangeExtension($fi.FullName, '.png')
            if (Test-Path -LiteralPath $png) { $files[[IO.Path]::GetFileName($png)] = [IO.File]::ReadAllBytes($png) }
        } else { [void]$rejected.Add("'$($fi.Name)' is not a horse file name (<uuid>.json)") }
    } else { [void]$rejected.Add('unsupported file type') }
    $items = @()
    foreach ($name in @($files.Keys | Where-Object { $_ -like '*.json' } | Sort-Object)) {
        try {
            $text = (New-Object System.Text.UTF8Encoding($false, $true)).GetString($files[$name])
            $root = ConvertFrom-JsonLossless $text
            $hd = $root['horseData']; $stem = [IO.Path]::GetFileNameWithoutExtension($name)
            if ($root -isnot [System.Collections.IDictionary] -or $hd -isnot [System.Collections.IDictionary]) { throw 'no horseData' }
            if ([string]$hd['uuid'] -ne $stem) { throw 'uuid inside the file does not match the file name' }
            if ($hd['name'] -isnot [string]) { throw 'no horse name' }
            $png = $null; $pn = $stem + '.png'
            if ($files.ContainsKey($pn)) {
                $b = $files[$pn]
                if ($b.Length -gt 8 -and $b[0] -eq 0x89 -and $b[1] -eq 0x50 -and $b[2] -eq 0x4E -and $b[3] -eq 0x47) { $png = $b } else { [void]$rejected.Add("'$pn' is not a real PNG - portrait skipped") }
            }
            $items += @{ Uuid = $stem; Name = $hd['name']; JsonBytes = $files[$name]; PngBytes = $png }
        } catch { [void]$rejected.Add("'$name' rejected: $($_.Exception.Message)") }
    }
    return @{ Items = $items; Rejected = $rejected }
}
function Install-ImportItems($items, [string]$dest, [bool]$overwrite) {
    [void](New-Item -ItemType Directory -Force -Path $dest)
    $w = 0; $sk = 0
    foreach ($it in $items) {
        $jp = Join-Path $dest ($it.Uuid + '.json'); $pp = Join-Path $dest ($it.Uuid + '.png')
        if (Test-Path -LiteralPath $jp) { if (-not $overwrite) { $sk++; continue }; Backup-File $jp; Backup-File $pp }
        Write-FileSafe $jp $it.JsonBytes
        if ($it.PngBytes) { Write-FileSafe $pp $it.PngBytes }
        $w++
    }
    return @{ Written = $w; Skipped = $sk }
}

# =============================================================== heal ====
function Get-CustomPath([string]$key) {
    # folders the user picked in Settings > Folders (never used by the self-test, so it stays predictable)
    if ($script:Headless -or $SelfTest) { return '' }
    $v = [string](Get-Setting $key ''); if ($v -and (Test-Path -LiteralPath $v)) { return $v }; return ''
}
function Get-GamesDir([string]$horsesPath) {
    $cg = Get-CustomPath 'savesPath'; if ($cg) { return $cg }
    $p = $horsesPath.TrimEnd('\')
    for ($k = 0; $k -lt 3; $k++) {
        $c = Join-Path $p 'Games'
        if (Test-Path -LiteralPath $c) { return $c }
        $p = Split-Path $p -Parent; if (-not $p) { break }
    }
    return $null
}
# damaged = json unreadable; orphan = png without json. Returns @( @{ Id; JsonPath; Why } )
function Find-DamagedHorses([string]$horsesPath) {
    $out = @()
    foreach ($dir in @($horsesPath)) {
        if (-not (Test-Path -LiteralPath $dir)) { continue }
        foreach ($f in Get-ChildItem -LiteralPath $dir -Filter *.json -File) {
            if ($f.Name -notmatch $script:UuidFile) { continue }
            try { [void](Read-HorseFile $f.FullName) } catch { $out += @{ Id = [IO.Path]::GetFileNameWithoutExtension($f.Name); JsonPath = $f.FullName; Why = $_.Exception.Message } }
        }
        foreach ($f in Get-ChildItem -LiteralPath $dir -Filter *.png -File) {
            if ($f.Name -notmatch $script:UuidFile) { continue }
            $jp = [IO.Path]::ChangeExtension($f.FullName, '.json')
            if (-not (Test-Path -LiteralPath $jp)) { $out += @{ Id = [IO.Path]::GetFileNameWithoutExtension($f.Name); JsonPath = $jp; Why = 'portrait without a horse file' } }
        }
    }
    return $out
}
function Find-HorseObjectInText([string]$text, [string]$id) {
    $needle = '"uuid": "' + $id + '"'
    $idx = $text.IndexOf($needle, [StringComparison]::Ordinal)
    while ($idx -ge 0) {
        $ls = $text.LastIndexOf("`n", $idx); $indent = $idx - ($ls + 1)
        if ($indent -ge 4 -and $text.Substring($ls + 1, $indent).Trim().Length -eq 0) {
            $pad = ' ' * ($indent - 4)
            $open = $text.LastIndexOf("`n" + $pad + '{', $idx, [StringComparison]::Ordinal)
            $close = $text.IndexOf("`n" + $pad + '}', $idx, [StringComparison]::Ordinal)
            if ($open -ge 0 -and $close -gt $idx) { return $text.Substring($open + 1, $close + 1 + $pad.Length + 1 - ($open + 1)) }
        }
        $idx = $text.IndexOf($needle, $idx + 1, [StringComparison]::Ordinal)
    }
    return $null
}
# Build an export-shaped horse file text from a horse object found in a ranch save; template = a healthy horse (keeps the same keys/order)
function ConvertTo-ExportText([string]$objText, $template) {
    $obj = ConvertFrom-JsonLossless $objText
    if ($obj -isnot [System.Collections.IDictionary] -or $obj['uuid'] -isnot [string] -or $obj['name'] -isnot [string]) { return $null }
    $hd = $obj
    if ($template) {
        $hd = [ordered]@{}
        foreach ($k in $template['horseData'].Keys) { if ($obj.Contains($k)) { $hd[$k] = $obj[$k] } else { $hd[$k] = $template['horseData'][$k] } }
    }
    $root = [ordered]@{ horseData = $hd; offspring = (New-Object System.Collections.ArrayList) }
    return ConvertTo-JsonLossless $root
}
# returns hashtable id -> @{ Text; From }
function Find-HealSources($ids, [string]$horsesPath, $template) {
    $found = @{}
    $remaining = New-Object System.Collections.ArrayList; foreach ($i in $ids) { [void]$remaining.Add($i) }
    # 1) other healthy copies of the same file (Horses, edit backups)
    $cands = @()
    foreach ($dir in @($horsesPath)) { if (Test-Path -LiteralPath $dir) { $cands += Get-ChildItem -LiteralPath $dir -Filter *.json -File } }
    $ed = Join-Path $script:BackupRoot 'Edits'
    if (Test-Path -LiteralPath $ed) { $cands += Get-ChildItem -LiteralPath $ed -Recurse -Filter *.json -File }
    foreach ($f in ($cands | Sort-Object LastWriteTime -Descending)) {
        $id = [IO.Path]::GetFileNameWithoutExtension($f.Name)
        if ($remaining -notcontains $id -or $found.ContainsKey($id)) { continue }
        try { $r = Read-HorseFile $f.FullName; if ([string]$r.Root['horseData']['uuid'] -eq $id) { $found[$id] = @{ Text = $r.Text; From = "copy: $($f.FullName)" }; [void]$remaining.Remove($id) } } catch {}
    }
    # 2) snapshot zips
    $sd = Join-Path $script:BackupRoot 'Snapshots'
    if ($remaining.Count -and (Test-Path -LiteralPath $sd)) {
        Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
        foreach ($z in Get-ChildItem -LiteralPath $sd -Filter *.zip | Sort-Object LastWriteTime -Descending) {
            if (-not $remaining.Count) { break }
            $zip = [IO.Compression.ZipFile]::OpenRead($z.FullName)
            try {
                foreach ($e in $zip.Entries) {
                    $id = [IO.Path]::GetFileNameWithoutExtension($e.Name)
                    if ($e.Name -like '*.json' -and $remaining -contains $id -and $e.Length -lt 1MB) {
                        $s = $e.Open(); $ms = New-Object IO.MemoryStream; try { $s.CopyTo($ms) } finally { $s.Dispose() }
                        $b = $ms.ToArray(); if (Test-AllZero $b) { continue }
                        try { $txt = (New-Object System.Text.UTF8Encoding($false)).GetString($b); $root = ConvertFrom-JsonLossless $txt; if ([string]$root['horseData']['uuid'] -eq $id) { $found[$id] = @{ Text = $txt; From = "snapshot $($z.Name)" }; [void]$remaining.Remove($id) } } catch {}
                    }
                }
            } finally { $zip.Dispose() }
        }
    }
    # 3) the ranch saves (the horse is stored there as long as it was ever in that game)
    $games = Get-GamesDir $horsesPath
    if ($remaining.Count -and $games) {
        $saves = @(Get-ChildItem -LiteralPath $games -Recurse -Filter 'save*.json' -File | Sort-Object LastWriteTime -Descending)
        foreach ($sv in $saves) {
            if (-not $remaining.Count) { break }
            $text = [IO.File]::ReadAllText($sv.FullName)
            if ($text.Contains("`r`n")) { $text = $text.Replace("`r`n", "`n") }
            foreach ($id in @($remaining)) {
                $o = Find-HorseObjectInText $text $id
                if ($o) { $x = $null; try { $x = ConvertTo-ExportText $o $template } catch {}; if ($x) { $found[$id] = @{ Text = $x; From = "ranch save $($sv.Directory.Name)\$($sv.Name)" }; [void]$remaining.Remove($id) } }
            }
        }
    }
    return $found
}
function Invoke-HealCore([string]$horsesPath, $template) {
    $dam = @(Find-DamagedHorses $horsesPath)
    $res = @{ Damaged = $dam.Count; Healed = @(); Failed = @() }
    if ($dam.Count -eq 0) { return $res }
    $src = Find-HealSources @($dam | ForEach-Object { $_.Id }) $horsesPath $template
    foreach ($d in $dam) {
        if ($src.ContainsKey($d.Id)) {
            try {
                $rec = ConvertTo-HorseRecord $d.JsonPath $src[$d.Id].Text     # validates
                Backup-File $d.JsonPath
                Write-FileSafe $d.JsonPath ((New-Object System.Text.UTF8Encoding($false)).GetBytes($src[$d.Id].Text))
                $res.Healed += "$($rec.Root['horseData']['name'])   <- $($src[$d.Id].From)"
            } catch { $res.Failed += "$($d.Id): $($_.Exception.Message)" }
        } else { $res.Failed += "$($d.Id.Substring(0, 8)): $($d.Why); no copy found in backups or ranch saves" }
    }
    return $res
}

# =============================================================== self test ====
function Invoke-SelfTest([string]$folder) {
    function T($ok, $msg) { if ($ok) { Write-Host "  ok   $msg" } else { Write-Host "  FAIL $msg" -ForegroundColor Red; $script:testFail++ } }
    $script:testFail = 0
    Write-Host "SelfTest on $folder"
    $js = Get-ChildItem -LiteralPath $folder -Filter *.json -File
    $same = 0; $bad = @()
    foreach ($f in $js) { try { $r = Read-HorseFile $f.FullName; if ((ConvertTo-JsonLossless $r.Root) -ceq $r.Text) { $same++ } else { $bad += $f.Name } } catch { $bad += ($f.Name + ' (' + $_.Exception.Message + ')') } }
    T ($bad.Count -eq 0) "byte-exact round trip of $same/$($js.Count) horse files $(if ($bad) { '- ' + ($bad -join '; ') })"
    # dex covers every value in the real sample files
    $miss = @()
    foreach ($f in $js) {
        $r = Read-HorseFile $f.FullName; $hd = $r.Root['horseData']
        foreach ($pair in @(@('Gender', $hd['gender']), @('Status', $hd['whereabouts']))) { if (-not $script:Dex[$pair[0]].Contains([string][int](ConvertTo-Double $pair[1]))) { $miss += "$($pair[0])=$($pair[1].Raw)" } }
        foreach ($p in $hd['personalities']) { if (-not $script:Dex.Personality.Contains([string][int](ConvertTo-Double $p['type']))) { $miss += "Personality=$($p['type'].Raw)" } }
        foreach ($m in $hd['medicalConditions']) { if (-not $script:Dex.Medical.Contains([string][int](ConvertTo-Double $m['type']))) { $miss += "Medical=$($m['type'].Raw)" } }
    }
    T ($miss.Count -eq 0) "every gender/status/personality/condition value in the sample files has a trait card $(if ($miss) { '- missing: ' + ($miss -join ',') })"

    $tmp = Join-Path ([IO.Path]::GetTempPath()) ('hufschmied-test-' + [guid]::NewGuid().ToString('N'))
    $tH = Join-Path $tmp 'Saves~\Horses'; [void](New-Item -ItemType Directory -Force -Path $tH)
    $script:BackupRoot = Join-Path $tmp 'Backups'; $script:EditBackupDir = $null
    try {
        Copy-Item (Join-Path $folder '*') $tH -Recurse -Force
        # edit + save
        $src = Get-ChildItem -LiteralPath $tH -Filter *.json -File | Select-Object -First 1
        $rec = Read-HorseFile $src.FullName
        $rec.Root['horseData']['name'] = 'T' + [char]0xE9 + 'st "Quote" \ Name'
        $rec.Root['horseData']['trust'] = New-JInt 77
        $rec.Root['horseData']['bodyHue'] = New-JFloat 0.25
        Save-HorseRecord $rec
        $back = Read-HorseFile $rec.Path
        T ($back.Root['horseData']['name'] -ceq ('T' + [char]0xE9 + 'st "Quote" \ Name') -and $back.Root['horseData']['trust'].Raw -eq '77' -and $back.Root['horseData']['bodyHue'].Raw -eq '0.25') 'edit + save + reload keeps values (unicode, quotes, ints, floats)'
        T ((Get-ChildItem $script:EditBackupDir -File | Measure-Object).Count -ge 1) 'backup copy written before overwrite'
        T (-not (Test-Path ($rec.Path + '.tmp'))) 'no .tmp left behind'
        # export -> import
        $recs = @(Get-ChildItem -LiteralPath $folder -Filter *.json -File | Select-Object -First 3 | ForEach-Object { Read-HorseFile $_.FullName })
        $zip = Join-Path $tmp 'ex.zip'; Export-HorseZip $recs $zip
        $res = Read-ImportSource $zip
        T ($res.Items.Count -eq 3 -and $res.Rejected.Count -eq 0) "zip export -> import candidates ($($res.Items.Count) horses, $($res.Rejected.Count) rejected)"
        $dest = Join-Path $tmp 'dest'; $ins = Install-ImportItems $res.Items $dest $false
        $ins2 = Install-ImportItems $res.Items $dest $false
        T ($ins.Written -eq 3 -and $ins2.Skipped -eq 3) 'install into empty folder, existing horses skipped on second run'
        Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
        $evil = Join-Path $tmp 'evil.zip'; $z = [IO.Compression.ZipFile]::Open($evil, 'Create')
        foreach ($nm in '..\evil.json', 'sub/00000000-0000-0000-0000-000000000000.json', 'run.ps1', 'notes.txt', '00000000-0000-0000-0000-000000000001.json') {
            $e = $z.CreateEntry($nm); $sw = New-Object IO.StreamWriter($e.Open()); $sw.Write('{"horseData":{"uuid":"x","name":"n"}}'); $sw.Dispose()
        }
        $z.Dispose()
        $res2 = Read-ImportSource $evil
        T ($res2.Items.Count -eq 0 -and $res2.Rejected.Count -ge 5) "hostile zip: nothing accepted, $($res2.Rejected.Count) entries rejected"
        # snapshot + restore
        $snap = New-Snapshot $tH 'test'
        $before = (Get-ChildItem -LiteralPath $tH -Recurse -File).Count
        $victim = Get-ChildItem -LiteralPath $tH -Filter *.png -File | Select-Object -First 1; Remove-Item $victim.FullName
        $item = (Get-BackupList | Where-Object { $_.Kind -eq 'Snapshot' -and $_.Path -eq $snap } | Select-Object -First 1)
        $n = Restore-Backup $item $tH
        T ((Test-Path $victim.FullName) -and $n -gt 0) "snapshot restore brought back a deleted portrait ($n files restored)"
        # heal: damage a file, put a ranch save next to it
        $games = Join-Path $tmp 'Saves~\Games\Ranch'; [void](New-Item -ItemType Directory -Force -Path $games)
        $ranch = Join-Path (Split-Path $folder -Parent) 'Games\Ranch\save.json'
        if (Test-Path $ranch) {
            Copy-Item $ranch (Join-Path $games 'save.json')
            $script:BackupRoot = Join-Path $tmp 'NoBackupsHere'          # force the ranch-save path
            $tpl = (Read-HorseFile (Get-ChildItem -LiteralPath $tH -Filter *.json -File | Select-Object -Skip 5 -First 1).FullName).Root
            $healed = 0; $tried = 0
            foreach ($f in (Get-ChildItem -LiteralPath $tH -Filter *.json -File | Select-Object -Skip 6 -First 3)) {
                $orig = Read-HorseFile $f.FullName; $tried++
                [IO.File]::WriteAllBytes($f.FullName, (New-Object byte[] 5000))
                $r = Invoke-HealCore $tH $tpl
                $again = $null; try { $again = Read-HorseFile $f.FullName } catch {}
                if ($again) {
                    $a = $orig.Root['horseData']; $b = $again.Root['horseData']
                    if ($a['name'] -ceq $b['name'] -and $a['uuid'] -ceq $b['uuid'] -and $a['gender'].Raw -eq $b['gender'].Raw -and $a['bodyHue'].Raw -eq $b['bodyHue'].Raw -and (($a.Keys -join ',') -ceq ($b.Keys -join ','))) { $healed++ }
                }
            }
            T ($healed -eq $tried) "heal rebuilt $healed/$tried zero-filled horses from the ranch save (same name/id/gender/colour/keys)"
        } else { Write-Host '  skip heal test (no sample ranch save)' }
        # ---- savestate engine (on a temp copy of a sample ranch save) ----
        $svSrc = Join-Path (Split-Path $folder -Parent) 'Games\Ranch\save.json'
        if (Test-Path $svSrc) {
            $stage = Join-Path $tmp 'svstage\Ranch'; [void](New-Item -ItemType Directory -Force -Path $stage)
            $script:BackupRoot = Join-Path $tmp 'SvBackups'; $script:EditBackupDir = $null
            $p = Join-Path $stage 'save.json'; Copy-Item $svSrc $p
            $m = Open-SaveModel $p
            T ((ConvertTo-JsonLossless $m.Root) -ceq $m.Text) "ranch save round trip is byte-identical ($([int]($m.Text.Length / 1024)) KB)"
            $root = $m.Root
            $base = @(Test-SaveProblems $root)
            T (@($base | Where-Object { $_.Sev -eq 'fix' }).Count -eq 0) "a healthy save has 0 'fix' findings ($(@($base | Where-Object { $_.Sev -ne 'fix' }).Count) normal notes)"
            $all0 = @(Get-SaveHorses $root); $yardN = @($all0 | Where-Object { $_.Sec -eq 'horses' }).Count; $pastN = @($all0 | Where-Object { $_.Sec -eq 'pastHorses' }).Count
            # remove from yard (-> history)
            $h = $all0 | Where-Object { $_.Sec -eq 'horses' -and (@(Get-SaveRefs $root $_ | Where-Object { $_.Kind -eq 'staff' }).Count) } | Select-Object -First 1
            if (-not $h) { $h = $all0 | Where-Object { $_.Sec -eq 'horses' } | Select-Object -First 1 }
            $plan = New-RemovePlan $root $h $false
            foreach ($s in $plan.Steps) { if ($s.Default) { Invoke-ChainStep $root $s } }
            $a1 = @(Get-SaveHorses $root)
            $moved = $a1 | Where-Object { $_.Sec -eq 'pastHorses' -and $_.Id -ceq $h.Id }
            T ((@($a1 | Where-Object { $_.Sec -eq 'horses' }).Count -eq $yardN - 1) -and $moved -and (Get-JIntValue $moved.Obj['whereabouts']) -eq 3 -and (@($a1 | Where-Object { $_.Sec -eq 'pastHorses' }).Count -eq $pastN + 1)) "remove from yard: moved to history as SOLD ($($h.Name)), yard $yardN -> $($yardN - 1)"
            T (@(Get-SaveRefs $root $moved | Where-Object { $_.Kind -eq 'staff' }).Count -eq 0) 'remove from yard: staff care lists cleaned'
            # erase completely, a horse with a parent that lists it
            $e = Get-SaveHorses $root | Where-Object { $_.Sec -eq 'horses' -and (Get-SaveRefs $root $_ | Where-Object { $_.Kind -eq 'parentList' }) } | Select-Object -First 1
            if ($e) {
                $pl = New-RemovePlan $root $e $true
                foreach ($s in $pl.Steps) { if ($s.Default) { Invoke-ChainStep $root $s } }
                $left = @(Get-SaveHorses $root | Where-Object { $_.Id -ceq $e.Id }).Count
                $still = @(Get-SaveHorses $root | Where-Object { Test-ListHas $_.Obj['uuidOffsprings'] $e.Id }).Count
                $semenLeft = @($root['storedSemen'] | Where-Object { [string]$_['stallionUuid'] -ceq $e.Id }).Count
                T ($left -eq 0 -and $still -eq 0 -and $semenLeft -eq 0) "erase: record, parent offspring lists and semen all gone ($($e.Name))"
            } else { Write-Host '  skip erase test (no suitable horse)' }
            # gender change of a stallion that has semen
            $st = Get-SaveHorses $root | Where-Object { $_.Sec -eq 'horses' -and (Get-JIntValue $_.Obj['gender']) -eq 1 -and (Get-SaveRefs $root $_ | Where-Object { $_.Kind -eq 'semen' }) } | Select-Object -First 1
            if ($st) {
                $gp = New-GenderPlan $root $st 2
                foreach ($s in $gp.Steps) { if ($s.Default) { Invoke-ChainStep $root $s } }
                $now = Find-SaveHorse $root $st.Id 'horses'
                T ((Get-JIntValue $now.Obj['gender']) -eq 2 -and @($root['storedSemen'] | Where-Object { [string]$_['stallionUuid'] -ceq $st.Id }).Count -eq 0) "gender change stallion -> gelding drops his semen ($($st.Name))"
            } else { Write-Host '  skip gender test (no stallion with semen at yard)' }
            # parents: swap the father of a horse that has one at the yard
            $c = Get-SaveHorses $root | Where-Object { $_.Sec -eq 'horses' -and [string]$_.Obj['uuidFather'] -and (Get-SaveRefs $root $_ | Where-Object { $_.Kind -eq 'parentList' }) } | Select-Object -First 1
            if ($c) {
                $oldF = [string]$c.Obj['uuidFather']
                $pp = New-ParentsPlan $root $c '' ([string]$c.Obj['uuidMother'])
                foreach ($s in $pp.Steps) { if ($s.Default) { Invoke-ChainStep $root $s } }
                $fatherObj = Get-SaveHorses $root | Where-Object { $_.Id -ceq $oldF } | Select-Object -First 1
                T ([string](Find-SaveHorse $root $c.Id 'horses').Obj['uuidFather'] -eq '' -and ((-not $fatherObj) -or -not (Test-ListHas $fatherObj.Obj['uuidOffsprings'] $c.Id))) "set parents: father cleared and removed from his offspring list ($($c.Name))"
            } else { Write-Host '  skip parents test' }
            # inject damage, heal it
            $y = Get-SaveHorses $root | Where-Object { $_.Sec -eq 'horses' } | Select-Object -First 1
            $dup = $y.Obj; [void]$root['pastHorses'].Add($dup)                      # same id twice
            $y.Obj['whereabouts'] = New-JInt 5; $y.Obj['stableGroup'] = New-JInt 9
            [void]$root['storedSemen'].Add([ordered]@{ stallionUuid = '00000000-0000-0000-0000-00000000dead'; requestCovers = (New-Object System.Collections.ArrayList) })
            $found = @(Test-SaveProblems $root | Where-Object { $_.Sev -eq 'fix' })
            foreach ($fd in $found) { Invoke-SaveFix $root $fd }
            $after = @(Test-SaveProblems $root | Where-Object { $_.Sev -eq 'fix' })
            T ($found.Count -ge 4 -and $after.Count -eq 0) "heal save: injected damage found ($($found.Count) problems) and fixed, re-check clean"
            # write + reload + backup
            $bak = Save-SaveModel $m
            $re = Open-SaveModel $p
            T ($re.Text -ceq $m.Text -and (Test-Path (Join-Path $bak 'origin.txt')) -and (Test-Path (Join-Path $bak 'save.json'))) 'save: written, reloads identical, original + origin.txt in backup'
            T ((Get-ValidationState $p ([IO.File]::ReadAllBytes($p))) -eq 'ok' -and ([IO.File]::ReadAllText((Get-ValidationPath $p)) -cmatch '^[0-9a-f]{64}$')) 'save: validation.txt written (64 lowercase hex chars) and matches the new file'
            # known-good pair taken from a real sample folder: the algorithm must reproduce the game's own checksum
            $pairDir = Join-Path (Split-Path $folder -Parent) 'Games\2'
            if (Test-Path (Join-Path $pairDir 'validation.txt')) {
                $pp = Join-Path $tmp 'pair'; [void](New-Item -ItemType Directory -Force -Path $pp); Copy-Item (Join-Path $pairDir 'save.json') $pp; Copy-Item (Join-Path $pairDir 'validation.txt') $pp
                $pm = Open-SaveModel (Join-Path $pp 'save.json')
                T ($pm.ValidationState -eq 'ok') 'the game''s own validation.txt (real save from the sample folder) is reproduced exactly'
                $fx = @(Test-SaveProblems $pm.Root $pm | Where-Object { $_.Kind -eq 'validation' })
                T ($fx.Count -eq 0) 'matching checksum raises no finding'
                $b = [IO.File]::ReadAllBytes((Join-Path $pp 'save.json')); $b[100] = [byte](($b[100] + 1) % 256); [IO.File]::WriteAllBytes((Join-Path $pp 'save.json'), $b)
                T ((Get-ValidationState (Join-Path $pp 'save.json') $b) -eq 'mismatch') 'a file changed outside the game is reported as mismatch'
            } else { Write-Host '  skip known-pair test (no sample Games\2 pair)' }
            # damaged file -> replacement from sibling
            Copy-Item $p (Join-Path $stage 'save177.json')
            [IO.File]::WriteAllBytes($p, (New-Object byte[] 90000))
            $q = Test-SaveFileQuick $p; $rep = Find-SaveReplacement $p
            T ($q -and $rep -and $rep.N -eq 177) 'damaged save.json (zero-filled) detected, newest valid save177.json offered'
            Restore-SaveFromSibling $p $rep.Path
            T (-not (Test-SaveFileQuick $p)) 'restore from sibling gives a readable save.json again'
            $script:BackupRoot = Join-Path $tmp 'Backups'
        } else { Write-Host '  skip savestate tests (no sample ranch save)' }
        # UI
        $form = New-MainForm
        Import-Folder $tH
        T ($script:Horses.Count -gt 0 -and $script:ListView.Items.Count -gt 0) "UI builds and lists $($script:Horses.Count) horses"
        # age groups, the filter and the sort options of the horse list, and a reload that keeps the picked horse and the filter
        T ((Get-AgeGroupKey 0) -eq 'baby' -and (Get-AgeGroupKey 3) -eq 'baby' -and (Get-AgeGroupKey 4) -eq 'yearling' -and (Get-AgeGroupKey 11) -eq 'yearling' -and (Get-AgeGroupKey 12) -eq 'adult' -and (Get-AgeGroupKey (-1)) -eq 'unborn') 'age groups: 0-3 baby (with mum), 4-11 yearling, 12 and up adult'
        $agn = @(Get-AgeGroupNames)
        T ($null -eq (Test-AgeFilter 'Yard' 5) -and (Test-AgeFilter $agn[0] 3) -and -not (Test-AgeFilter $agn[0] 4) -and (Test-AgeFilter $agn[1] 4) -and (Test-AgeFilter $agn[1] 11) -and -not (Test-AgeFilter $agn[1] 12) -and (Test-AgeFilter $agn[2] 12)) 'age filter: only the three age groups filter by age; status and list names are left alone'
        $ixY = $script:StatusFilter.Items.IndexOf($agn[1]); T ($ixY -gt 0 -and $script:StatusFilter.Items.IndexOf($agn[0]) -gt 0 -and $script:StatusFilter.Items.IndexOf($agn[2]) -gt 0) 'the status filter offers Baby, Yearling and Adult'
        $script:StatusFilter.SelectedIndex = $ixY; Update-List
        $expY = @($script:Horses | Where-Object { $a0 = ConvertTo-Double $_.Root['horseData']['age']; $a0 -ge 4 -and $a0 -lt 12 }).Count
        T ($script:ListView.Items.Count -eq $expY -and @($script:ListView.Items | Where-Object { $a0 = [double]$_.SubItems[2].Text; $a0 -lt 4 -or $a0 -ge 12 }).Count -eq 0) "the Yearling filter lists exactly the horses aged 4-11 ($expY)"
        $script:StatusFilter.SelectedIndex = 0; Update-List
        $okS = $true; foreach ($sm2 in 1..4) {
            $script:SortBox.SelectedIndex = $sm2; Update-List
            $pr = @($script:ListView.Items | ForEach-Object { [pscustomobject]@{ G = [int](ConvertTo-Double $_.Tag.Root['horseData']['gender']); A = [double]$_.SubItems[2].Text; N = $_.Text.ToLower() } })
            $exp = switch ($sm2) { 1 { @($pr | Sort-Object A, N) } 2 { @($pr | Sort-Object @{ Expression = 'A'; Descending = $true }, N) } 3 { @($pr | Sort-Object G, N) } 4 { @($pr | Sort-Object G, A, N) } }
            if (($pr | ForEach-Object { $_.G.ToString() + ':' + $_.A + ':' + $_.N }) -join '|' -ne (($exp | ForEach-Object { $_.G.ToString() + ':' + $_.A + ':' + $_.N }) -join '|')) { $okS = $false }
        }
        $script:SortBox.SelectedIndex = 0; Update-List
        T ($okS) 'sort options: age (both ways) and gender (then name / then age) order the list'
        $mix = @(@(1, 2, 3, 'a'), @(3, 0, 9, 'b'), @(1, 0, 40, 'c'), @(3, 1, 1, 'd'), @(2, 0, -2, 'e') | ForEach-Object { [pscustomobject]@{ Prio = $_[0]; Gen = $_[1]; Age = [double]$_[2]; NameKey = $_[3] } })
        T ((@($mix | Sort-Object -Property @(Get-SvSortProps 4) | ForEach-Object NameKey) -join '') -ceq 'ebcda') 'savestate list: gender, then age sorts hard across all lists'
        T ((@($mix | Sort-Object -Property @(Get-SvSortProps 0) | ForEach-Object NameKey) -join '') -ceq 'acebd') 'savestate list: the other orders stay grouped by list'
        if ($script:ListView.Items.Count -gt 3) {
            $script:StatusFilter.SelectedIndex = $ixY; Update-List
            if ($script:ListView.Items.Count -gt 1) {
                $pick = $script:ListView.Items[$script:ListView.Items.Count - 1]; $pickId = [string]$pick.Tag.Root['horseData']['uuid']; [void]$script:ListView.Handle; $pick.Selected = $true      # (selection is only tracked once the list has a window handle, as in the running app)
                Import-Folder $script:CurPath
                $sel2 = @($script:ListView.SelectedItems)
                T ($sel2.Count -eq 1 -and [string]$sel2[0].Tag.Root['horseData']['uuid'] -ceq $pickId -and [object]::ReferenceEquals($script:Cur, $sel2[0].Tag) -and $script:HeaderName.Text -ceq (Get-HorseName $sel2[0].Tag) -and [string]$script:StatusFilter.SelectedItem -ceq $agn[1]) 'reload keeps the picked horse selected with the editor on it, and keeps the age filter'
            }
            $script:StatusFilter.SelectedIndex = 0; Update-List
        }
        Show-Horse $script:ListView.Items[0].Tag      # (a form that was never shown does not raise list events)
        T ($null -ne $script:Cur -and $script:HeaderName.Text.Length -gt 0 -and $script:ChipFlow.Controls.Count -gt 0) "selecting a horse fills editor and trait chips ($($script:HeaderName.Text), $($script:ChipFlow.Controls.Count) chips)"
        $nameBox = $script:Binds | Where-Object { $_.Tag.Kind -eq 'text' -and $_.Tag.Path[-1] -eq 'name' } | Select-Object -First 1
        $nameBox.Text = 'UI edit'
        T ($script:Cur.Dirty -and $script:Cur.Root['horseData']['name'] -ceq 'UI edit') 'typing in the name box marks the horse changed'
        # diff engine: compare the edited horse with its on-disk text
        $orig = ConvertFrom-JsonLossless ([IO.File]::ReadAllText($script:Cur.Path, (New-Object Text.UTF8Encoding($false))))
        $df = New-Object System.Collections.ArrayList; Compare-JNode $orig $script:Cur.Root '' '' $df
        T ($df.Count -eq 1 -and $df[0].Kind -eq 'mod' -and $df[0].Path -eq 'horseData.name') "diff finds exactly the one renamed field ($($df.Count) change)"
        $df2 = New-Object System.Collections.ArrayList; Compare-JNode $orig $orig '' '' $df2
        T ($df2.Count -eq 0) 'diff of identical data is empty'
        $cp = ConvertFrom-JsonLossless (ConvertTo-JsonLossless $orig); [void]$cp['horseData']['personalities'].Add([ordered]@{ type = (New-JInt 3); discovered = $false; newlyDiscovered = $false })
        $df3 = New-Object System.Collections.ArrayList; Compare-JNode $orig $cp '' '' $df3
        T (@($df3 | Where-Object { $_.Kind -eq 'add' }).Count -ge 1) 'diff reports an added list item'
        # history versions + diff against the on-disk version
        $vs = @(Get-HorseVersions $script:Cur)
        T ($vs.Count -ge 2 -and $vs[0].Kind -eq 'memory' -and $vs[1].Label -like 'On disk*') "history lists the current edit and the file on disk ($($vs.Count) versions)"
        $dr = Read-VersionRoot $vs[1] $script:Cur.Root $false; $dd = New-Object System.Collections.ArrayList; Compare-JNode $script:Cur.Root $dr '' '' $dd
        T ($dd.Count -eq 1 -and $dd[0].Path -eq 'horseData.name') 'revert preview: exactly the renamed field would change'
        $tg = New-Object Windows.Forms.DataGridView; $tg.AllowUserToAddRows = $false; foreach ($cn in 1..3) { [void]$tg.Columns.Add((New-Object Windows.Forms.DataGridViewTextBoxColumn)) }; Show-DiffInto $tg $df3 '' 'L' 'R'
        T ($tg.Rows.Count -eq 2 -and $tg.Rows[1].Cells[1].Value -eq '' -and $tg.Rows[1].Cells[2].Value -ne '') 'side-by-side diff: added item has an empty left and a filled right side'
        if ($ranch) {
            $script:Sv.Model = Open-SaveModel $ranch; $script:Sv.Cur = @(Get-SaveHorses $script:Sv.Model.Root | Where-Object { $_.Sec -eq 'horses' })[0]
            $hid = $script:Sv.Cur.Id; Open-InHorseEditor
            $nb = $script:Binds | Where-Object { $_.Tag.Kind -eq 'text' -and $_.Tag.Path[-1] -eq 'name' } | Select-Object -First 1; $nb.Text = 'Pokedex edit'
            $hh = Find-SaveHorse $script:Sv.Model.Root $hid ''
            T ($script:Mode -eq 'bay' -and [string]$hh.Obj['name'] -ceq 'Pokedex edit' -and $script:Sv.Model.Dirty) 'horse editor opened from the savestate edits the save in memory and marks it unsaved'
            Close-HorseEditorToSave; T ($script:Mode -eq 'save' -and $null -eq $script:SaveRec) 'back to savestate returns to lavender mode'
            # removing a horse from a save keeps/creates its Ferry file and never deletes one
            $script:CurPath = $tH; $kh = @(Get-SaveHorses $script:Sv.Model.Root | Where-Object { $_.Sec -eq 'horses' })[1]; $kf = Join-Path $tH ($kh.Id + '.json')
            if (Test-Path -LiteralPath $kf) { Remove-Item -LiteralPath $kf -Force }
            $kp = New-RemovePlan $script:Sv.Model.Root $kh $false
            T (@($kp.Steps | Where-Object { $_.Kind -eq 'bayKeep' -and $_.Default }).Count -eq 1) 'remove plan offers a ticked "keep a copy in Ferry horses" step'
            foreach ($ks in $kp.Steps) { if ($ks.Default) { Invoke-ChainStep $script:Sv.Model.Root $ks } }
            $kb = ConvertFrom-JsonLossless ([IO.File]::ReadAllText($kf)); T ((Test-Path -LiteralPath $kf) -and [string]$kb['horseData']['uuid'] -ceq $kh.Id -and $kb.Contains('offspring')) 'Ferry file written for the removed horse'
            $kh2 = Find-SaveHorse $script:Sv.Model.Root $kh.Id 'pastHorses'; $sz = (Get-Item -LiteralPath $kf).Length; $kb2 = New-RemovePlan $script:Sv.Model.Root $kh2 $true
            foreach ($ks in $kb2.Steps) { if ($ks.Default) { Invoke-ChainStep $script:Sv.Model.Root $ks } }
            T ((Test-Path -LiteralPath $kf) -and (Get-Item -LiteralPath $kf).Length -eq $sz -and @($kb2.Steps | Where-Object { $_.Kind -eq 'bayKeep' }).Count -eq 0) 'erasing it afterwards leaves the Ferry file untouched'
            $script:CurPath = $null
            # yard and money tab
            $script:Sv.Model = Open-SaveModel $ranch; Update-SvAll; $yui = $script:SvUi
            T ($yui.GridB.Rows.Count -eq 11 -and $yui.GridB.Rows[2].Cells[0].Value -eq 'Stables') 'yard tab lists the 11 buildings by name'
            $lim = @(); foreach ($rw in $yui.GridB.Rows) { $lim += $rw.Cells[1].Items.Count }
            T (($lim -join ',') -eq '4,4,5,4,5,4,3,3,2,1,1') ('building stage dropdowns use the real per-building limits (got ' + ($lim -join ',') + ')')
            $okv = $true; foreach ($rw in $yui.GridB.Rows) { $bt = Get-JIntValue $rw.Tag['type']; if ((Get-JIntValue $rw.Tag['stage']) -ge $script:BuildingStages[$bt].Count) { $okv = $false } }
            T $okv 'the fully upgraded Ranch save stays inside the limits found in the game data'
            $rw3 = $yui.GridB.Rows[2]; $rw3.Cells[1].Value = $rw3.Cells[1].Items[3]; $yui.GridB.EndEdit(); $ev = New-Object Windows.Forms.DataGridViewCellEventArgs(1, 2); $mi = $yui.GridB.GetType().GetMethod('OnCellEndEdit', [Reflection.BindingFlags]'NonPublic,Instance'); [void]$mi.Invoke($yui.GridB, [object[]]@($ev.PSObject.BaseObject))
            T ((Get-JIntValue $rw3.Tag['stage']) -eq 3) 'picking a stage from the dropdown writes the number into the save'
            $shopB = @($yui.YardBinds | Where-Object { $_.Tag.Path[0] -eq 'equipmentStoreTackStage' })[0]
            T ($shopB -is [Windows.Forms.ComboBox] -and $shopB.Items.Count -eq 3 -and $shopB.SelectedIndex -eq (Get-JIntValue $script:Sv.Model.Root['equipmentStoreTackStage'])) 'shop stage is a dropdown with the 3 real stages (0-2) showing the save value'
            $shopB.SelectedIndex = 1; T ((Get-JIntValue $script:Sv.Model.Root['equipmentStoreTackStage']) -eq 1) 'picking a shop stage writes the number into the save'
            $mb = $yui.YardBinds | Where-Object { $_.Tag.Path[0] -eq 'money' } | Select-Object -First 1; $mb.Value = 123456
            T ($script:Sv.Model.Root['money'].Raw -eq '123456' -and $script:Sv.Model.Dirty) 'money box writes the save and marks it unsaved'
            $rb = $yui.YardBinds | Where-Object { $_.Tag.Path[-1] -eq 'moneyGainFactor' } | Select-Object -First 1; $rb.Value = [decimal]1.5
            T ((ConvertTo-Double $script:Sv.Model.Root['saveGameSettings']['moneyGainFactor']) -eq 1.5) 'difficulty factor edited'
            Fill-YardGrids
            T ($yui.GridG.Rows.Count -eq 5 -and $yui.GridG.Rows[0].Cells[3].Value -match '^#[0-9A-F]{6}$') 'stable groups show a hex colour'
            $enumRow = $yui.GridY.Rows | Where-Object { $_.Tag.Enum -eq 'Bool' } | Select-Object -First 1
            T ($null -ne $enumRow -and $enumRow.Cells[1] -is [Windows.Forms.DataGridViewComboBoxCell]) 'yes/no fields in the table are dropdowns'
            Show-SvHorse (@(Get-SaveHorses $script:Sv.Model.Root | Where-Object { $_.Sec -eq 'horses' })[0])
            T (@($yui.GridH.Rows | Where-Object { $_.Tag.Enum }).Count -gt 0) 'horse table uses dropdowns for enum fields'
            # extract + integrate loop
            $script:CurPath = $tH; $script:Sv.Model = Open-SaveModel $ranch; $sr = $script:Sv.Model.Root
            $xh = @(Get-SaveHorses $sr | Where-Object { $_.Sec -eq 'horses' })[2]; $xf = Join-Path $tH ($xh.Id + '.json'); if (Test-Path -LiteralPath $xf) { Remove-Item -LiteralPath $xf -Force }
            $r1 = Export-SaveHorseToBay $sr $xh $false; $r2 = Export-SaveHorseToBay $sr $xh $false; $r3 = Export-SaveHorseToBay $sr $xh $true
            T ($r1 -eq 'written' -and $r2 -eq 'exists' -and $r3 -eq 'written' -and (Test-Path -LiteralPath $xf)) 'extract writes a Ferry file, refuses to overwrite silently, overwrites on request'
            $rp = New-RemovePlan $sr $xh $false; foreach ($s in $rp.Steps) { if ($s.Default) { Invoke-ChainStep $sr $s } }
            T (@(Get-SaveHorses $sr | Where-Object { $_.Id -ceq $xh.Id -and $_.Sec -eq 'pastHorses' }).Count -eq 1 -and @(Get-SaveHorses $sr | Where-Object { $_.Id -ceq $xh.Id -and $_.Sec -eq 'horses' }).Count -eq 0) 'horse removed from the yard is in the history'
            $brec = Read-HorseFile $xf; $ip = New-IntegratePlan $sr $brec
            T (-not $ip.Error -and @($ip.Steps | Where-Object { $_.Kind -eq 'removeRecord' }).Count -eq 1 -and @($ip.Steps | Where-Object { $_.Kind -eq 'addHorse' }).Count -eq 1) 'integrate plan: replaces the history entry and adds the horse'
            foreach ($s in $ip.Steps) { if ($s.Default) { Invoke-ChainStep $sr $s } }
            $back = @(Get-SaveHorses $sr | Where-Object { $_.Id -ceq $xh.Id })
            T ($back.Count -eq 1 -and $back[0].Sec -eq 'horses' -and (Get-JIntValue $back[0].Obj['whereabouts']) -eq 0) 'integrated horse is back in the yard exactly once'
            T (@(Test-SaveProblems $sr $script:Sv.Model | Where-Object { $_.Sev -eq 'fix' -and $_.Title -notlike 'validation.txt*' }).Count -eq 0) 'save has no problems after the remove + integrate loop'
            T ([bool](New-IntegratePlan $sr $brec).Error) 'integrating a horse that is already in the yard is refused'
            $nrec = Read-HorseFile $xf; $nrec.Root['horseData']['uuid'] = '11111111-2222-3333-4444-555555555555'; $np = New-IntegratePlan $sr $nrec
            T (-not $np.Error -and @($np.Steps | Where-Object { $_.Kind -eq 'removeRecord' }).Count -eq 0) 'a horse new to the save just gets added'
            foreach ($s in $np.Steps) { if ($s.Default) { Invoke-ChainStep $sr $s } }
            T (@(Test-SaveProblems $sr $script:Sv.Model | Where-Object { $_.Sev -eq 'fix' -and $_.Title -notlike 'validation.txt*' }).Count -eq 0) 'save still has no problems after adding a new horse'
            # generator
            $gk = New-GeneratedHorse @{ Gender = 1; Age = 60; Potential = 'low' }; $ghd = $gk.Root['horseData']
            T (((@($ghd.Keys) -join ',') -ceq (@($xh.Obj.Keys) -join ',')) -and ((@($gk.Root.Keys) -join ',') -ceq 'horseData,offspring')) 'generator: a new horse has exactly the fields of a real horse, in the same order'
            T ($ghd['uuid'] -match '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$' -and (Get-JIntValue $ghd['gender']) -eq 1 -and (Get-JIntValue $ghd['strengthPotential']) -le 50) 'generator: valid id, requested gender and potential band'
            T ($ghd['hoofDirts'].Count -eq $xh.Obj['hoofDirts'].Count -and $ghd['bodyDirts'].Count -eq $xh.Obj['bodyDirts'].Count -and $ghd['tack'].Count -eq 9 -and $ghd['experiencePerDiscipline'].Count -eq 4 -and $ghd['maneAndTailDirts'].Count -eq $xh.Obj['maneAndTailDirts'].Count) 'generator: the lists have the lengths the game uses'
            $gback = ConvertFrom-JsonLossless (ConvertTo-JsonLossless $gk.Root); T ([string]$gback['horseData']['name'] -ceq [string]$ghd['name'] -and (Get-LookCode $gback['horseData']) -ceq (Get-LookCode $ghd)) 'generator: the horse survives a JSON round trip'
            $gp = New-IntegratePlan $sr $gk
            T (-not $gp.Error) 'generator: the save accepts the new horse'
            foreach ($s in $gp.Steps) { if ($s.Default) { Invoke-ChainStep $sr $s } }
            T (@(Get-SaveHorses $sr | Where-Object { $_.Id -ceq $ghd['uuid'] -and $_.Sec -eq 'horses' }).Count -eq 1 -and @(Test-SaveProblems $sr $script:Sv.Model | Where-Object { $_.Sev -eq 'fix' -and $_.Title -notlike 'validation.txt*' }).Count -eq 0) 'generator: the horse lands in the yard and the save has no problems'
            $gm = New-GeneratedHorse @{ Gender = 0; Age = 5; Name = 'Zeta' }; T ((Get-JIntValue $gm.Root['horseData']['gender']) -eq 0 -and [string]$gm.Root['horseData']['name'] -ceq 'Zeta' -and (Test-HorseFoal $gm.Root['horseData'])) 'generator: name and age options are honoured (age 5 is a foal)'
            # ---- v0.8: names with the game's icon tag, stat presets, blind mode, dirty spots, backdrop, soft preview
            $keepCur = $script:Cur; $keepSpoiler = $script:SpoilerFree
            try {
                $v8 = New-GeneratedHorse @{ Gender = 1; Age = 60; Name = 'Plain' }; $v8hd = $v8.Root['horseData']
                $v8hd['name'] = ' <sprite name=icons-text_livery-schooling> Spartacus'
                T ((Get-HorseName $v8) -ceq 'Spartacus') 'names: the game''s icon tag is not shown in the horse name'
                Show-Horse $v8
                $nb = $script:Binds | Where-Object { $_.Tag -is [hashtable] -and $_.Tag.Path -and $_.Tag.Path.Count -eq 2 -and $_.Tag.Path[1] -eq 'name' } | Select-Object -First 1
                T ($nb.Text -ceq 'Spartacus' -and $script:HeaderName.Text -ceq 'Spartacus') 'names: the editor shows the clean name in the box and the header'
                $nb.Text = 'Spartacus II'
                T ([string]$v8hd['name'] -ceq ' <sprite name=icons-text_livery-schooling> Spartacus II') 'names: editing the name keeps the icon tag in front'
                $script:SpoilerFree = $false
                $script:Blind = @{}; $script:ChkBlind.Checked = $false; $script:ChkTrained.Checked = $false
                $okC = $true; for ($n = 0; $n -lt 25; $n++) { $r = Invoke-StatPreset 0 $false; $sp0 = Get-JIntValue $v8hd['strengthPotential']; $ep0 = Get-JIntValue $v8hd['endurancePotential']; if ($sp0 -lt 25 -or $sp0 -gt 45 -or $ep0 -lt 25 -or $ep0 -gt 45) { $okC = $false } }
                T $okC 'presets: Challenging horses keeps both potentials inside 25-45'
                $rg = $v8hd['strengthPotentialRange']; T ((Get-JIntValue $rg['x']) -le (Get-JIntValue $v8hd['strengthPotential']) -and (Get-JIntValue $rg['y']) -ge (Get-JIntValue $v8hd['strengthPotential']) -and ((Get-JIntValue $rg['y']) - (Get-JIntValue $rg['x'])) -le 6) 'presets: the potential range brackets the potential'
                $okW = $true; for ($n = 0; $n -lt 25; $n++) { [void](Invoke-StatPreset 3 $false); $a = Get-JIntValue $v8hd['strengthPotential']; $b2 = Get-JIntValue $v8hd['endurancePotential']; $hi = [Math]::Max($a, $b2); $lo = [Math]::Min($a, $b2); if ($hi -lt 88 -or $lo -lt 55 -or $lo -gt 80) { $okW = $false } }
                T $okW 'presets: Wonderchild makes one potential 88-100 and the other 55-80'
                [void](Invoke-StatPreset 8 $false)
                T ((Get-JIntValue $v8hd['strengthPotential']) -eq 100 -and (Get-JIntValue $v8hd['endurancePotential']) -eq 100 -and (Get-JIntValue $v8hd['strength']) -eq 100 -and (Get-JIntValue $v8hd['endurance']) -eq 100 -and (Get-JIntValue $v8hd['strengthPotentialRange']['y']) -eq 0) 'presets: Maxxed out sets potentials and current stats to 100'
                $script:Cur.Dirty = $false; [void](Invoke-StatPreset 1 $false); T ($script:Cur.Dirty) 'presets: applying a preset marks the horse changed'
                $rr = Invoke-StatPreset 0 $true; T ($rr -and $rr.Index -ge 0 -and $rr.Index -lt $script:StatPresets.Count) 'presets: Randomize picks one of the presets'
                $uu = [string]$v8hd['uuid']
                $script:ChkBlind.Checked = $true; [void](Invoke-StatPreset 4 $false)
                T ((Test-Hidden $uu 'strpot') -and (Test-Hidden $uu 'endpot') -and (Test-AnyBlind $uu)) 'blind: the new potentials are hidden even with Spoiler free off'
                Set-Revealed $uu 'strpot'; T (-not (Test-Hidden $uu 'strpot') -and (Test-Hidden $uu 'endpot')) 'blind: clicking a ? pill reveals just that stat'
                $script:ChkBlind.Checked = $false; [void](Invoke-StatPreset 4 $false); T (-not (Test-Hidden $uu 'strpot') -and -not (Test-AnyBlind $uu)) 'blind: with Blind off the new stats are shown'
                $script:SpoilerFree = $true; Update-BlindBox; T ($script:ChkBlind.Checked -and -not $script:ChkBlind.Enabled) 'blind: always on (and locked) in Spoiler free mode'
                $script:Revealed = @{}; [void](Invoke-StatPreset 4 $false); T (Test-Hidden $uu 'strpot') 'blind: Spoiler free keeps preset stats hidden'
                $script:SpoilerFree = $false; Update-BlindBox
                # dirty spots
                $v8hd['bodyDirts'][3] = $true; Show-Horse $v8
                $tile3 = $script:DirtTiles | Where-Object { $_.Tag.Key -eq 'bodyDirts' -and $_.Tag.Index -eq 3 } | Select-Object -First 1
                $tile5 = $script:DirtTiles | Where-Object { $_.Tag.Key -eq 'bodyDirts' -and $_.Tag.Index -eq 5 } | Select-Object -First 1
                T ($tile3.Checked -and -not $tile5.Checked -and $script:DirtTiles.Count -eq 83) 'dirty spots: the toggles show the horse''s 83 spots'
                $script:Cur.Dirty = $false; $tile5.Checked = $true; T ($v8hd['bodyDirts'][5] -eq $true -and $script:Cur.Dirty) 'dirty spots: a toggle writes the spot and marks the horse changed'
                Set-DirtGroup 'bodyDirts' $false; T (-not $tile3.Checked -and -not (@($v8hd['bodyDirts']) -contains $true)) 'dirty spots: All clean empties the group'
                # slider names, backdrop, soft preview
                $lw = $script:Binds | Where-Object { $_.Tag -is [hashtable] -and (($_.Tag.Path -join '.') -eq 'horseData.legWhites.x') } | Select-Object -First 1
                T ($lw.AccessibleName -ceq 'Front right leg') 'looks: leg X is named Front right leg'
                T ($script:PicBig -is [SoftPic] -and $script:BackdropSw.Count -eq 4) 'looks: the preview is the soft-fading picture with four backdrop switches'
                Set-LooksBackdrop $script:BackdropSw[3]; T ($script:PicBig.Backdrop.ToArgb() -eq [Drawing.Color]::FromArgb(0, 0, 0).ToArgb() -and $script:BackdropSw[3].Selected -and -not $script:BackdropSw[2].Selected) 'looks: the Pure black switch sets the backdrop'
                Set-LooksBackdrop $script:BackdropSw[2]
                $sl = New-Object GaugeSlider; $sl.Width = 324; $sl.Value = 500
                $sl.Grab(10, $false); $k0 = $sl.Value; $sl.DragTo(11, $false); $k1 = $sl.Value; $sl.DragTo(40, $false); $k2 = $sl.Value
                $sl.Value = 500; $sl.Grab(10, $true); $sl.DragTo(40, $true); $k3 = $sl.Value; $sl.Dispose()
                T ($k0 -eq 500 -and $k1 -eq 500 -and $k2 -eq 600 -and $k3 -eq 520) "looks: clicking a slider does not move it; dragging moves from where it was, Shift is fine ($k0 $k1 $k2 $k3)"
                $script:PicBig.Zoom = 2; $z1 = ($script:PicBig.Zoom -eq 2 -and $script:BtnZoom.Text -like '*200%'); $script:PicBig.PanBy(30, 0); $z2 = ($script:PicBig.PanX -eq 30)
                $script:PicBig.Zoom = 9; $z3 = ($script:PicBig.Zoom -eq 4); $script:PicBig.Zoom = 1; $z4 = ($script:PicBig.PanX -eq 0 -and $script:BtnZoom.Text -like '*100%')
                T ($z1 -and $z2 -and $z3 -and $z4) 'looks: the preview zooms (100 to 400%), can be dragged when zoomed, and the button shows the level'
                $tb0 = New-Object Drawing.Bitmap 10, 8; $sp1 = New-Object SoftPic; $sp1.Image = $tb0; $tb0.Dispose(); T ($sp1.Image.Width -eq 10) 'looks: the preview keeps its own copy of the picture'; $sp1.Dispose()
                T ($script:BtnHeal.Text -like 'Repair kit*') 'the Heal horses button is now the Repair kit'
                $ageB = $script:Binds | Where-Object { $_.Tag -is [hashtable] -and (($_.Tag.Path -join '.') -eq 'horseData.age') } | Select-Object -First 1
                if ($ageB -and $script:Cur -and $script:ChipFlow.Controls.Count) {
                    $chip0 = $script:ChipFlow.Controls[0]; $n0 = $script:ChipFlow.Controls.Count; $oldAge = $ageB.Value; $ageB.Value = [Math]::Min($ageB.Maximum, $oldAge + 1)
                    T ([object]::ReferenceEquals($chip0, $script:ChipFlow.Controls[0]) -and $script:ChipFlow.Controls.Count -eq $n0 -and $script:HeaderSub.Text -eq ('age ' + [double]$ageB.Value)) 'age change updates the header text without rebuilding the trait badges'
                    $ageB.Value = $oldAge
                    $hdA = $script:Cur.Root['horseData']; $keepA = $hdA['age']; $keepD = $script:Cur.Dirty
                    $hdA['age'] = New-JInt -4; Show-Horse $script:Cur
                    $u1 = ($ageB.Value -eq -4 -and $ageB.Maximum -eq -1); $ageB.Value = -1; $u2 = ((ConvertTo-Double $hdA['age']) -eq -1)
                    $hdA['age'] = $keepA; Show-Horse $script:Cur; $u3 = ($ageB.Minimum -eq 0 -and $ageB.Value -eq [decimal](ConvertTo-Double $keepA) -and (ConvertTo-Double $hdA['age']) -eq (ConvertTo-Double $keepA)); $script:Cur.Dirty = $keepD
                    T ($u1 -and $u2 -and $u3) 'unborn foals keep their negative age in the editor and it can be changed (shorter pregnancy); born horses cannot go below 0'
                    $gridA = @{ age = (New-JInt -5) }; $errA = Set-LeafFromText $gridA @('age') '-2'
                    T (-not $errA -and $gridA['age'].Raw -eq '-2') 'savestate table accepts a negative age'
                }
                if ($script:ListView -and $script:Horses.Count) {
                    $sfOld = $script:SpoilerFree; $r0 = $script:Horses[0]; $oldAge = $r0.Root['horseData']['age']; $oldQ = $script:Search.Text; $script:Search.Text = ''
                    try {
                        $r0.Root['horseData']['age'] = New-JFloat -1.0
                        $script:SpoilerFree = $false; Update-List; $nAll = $script:ListView.Items.Count; $lblAll = $script:CountLabel.Text
                        $script:SpoilerFree = $true; Update-List; $nHid = $script:ListView.Items.Count; $lblHid = $script:CountLabel.Text
                    } finally { $r0.Root['horseData']['age'] = $oldAge; $script:SpoilerFree = $sfOld; $script:Search.Text = $oldQ; Update-List }
                    T (($nAll - $nHid) -eq 1 -and $lblAll -match ('of ' + $script:Horses.Count + ' horses') -and $lblHid -match ('of ' + ($script:Horses.Count - 1) + ' horses')) 'spoiler free hides unborn foals (negative age) from the horse list and from its count'
                }
                $pl1 = New-RandomPersonalities (New-Object Random 3); T ($pl1.Count -ge 1 -and $pl1.Count -le 2 -and ($pl1 | ForEach-Object { Get-JIntValue $_['type'] } | Select-Object -Unique).Count -eq $pl1.Count) 'generator: personality reroll gives one or two different personalities'
                $rr = New-Object Random 7; $nsock = 0; $npat = 0; $both = 0; $N = 600; for ($q = 0; $q -lt $N; $q++) { $lv = New-RandomLookValues $rr; $hs = ($lv[4] + $lv[5] + $lv[6] + $lv[7]) -gt 0; $hp = (($lv[11..19] | Measure-Object -Sum).Sum) -gt 0; if ($hs) { $nsock++ }; if ($hp) { $npat++ }; if ($hs -and $hp) { $both++ } }
                T (($nsock / $N) -lt 0.85 -and ($nsock / $N) -gt 0.55) ('generator: socks are common but not nearly universal (' + [int](100 * $nsock / $N) + '%)')
                T (($npat / $N) -gt 0.45 -and ($both / $N) -gt 0.25) ('generator: coat patterns also show up on horses with socks (' + [int](100 * $both / $N) + '% have both)')
                $sp0 = $script:SettingsPath; $tmpSet = Join-Path $tmp 'settings-test.json'; $script:SettingsPath = $tmpSet
                try { Set-Setting 'horsesPath' 'D:\some\horses'; Set-Setting 'savesPath' 'D:\some\games'; Set-Setting 'dark' $true; T ((Get-Setting 'horsesPath' '') -ceq 'D:\some\horses' -and (Get-Setting 'savesPath' '') -ceq 'D:\some\games' -and (Get-Setting 'dark' $false)) 'settings: custom folders are remembered next to the other settings'; T ((Get-CustomPath 'horsesPath') -eq '') 'settings: the self-test never uses a remembered folder' } finally { $script:SettingsPath = $sp0 }
            } finally { $script:SpoilerFree = $keepSpoiler; $script:Blind = @{}; if ($keepCur) { Show-Horse $keepCur } }
            # picture cache for savestate horses: <save id>-<horse id>.png
            $savedCache = $script:PicCacheDir; $script:PicCacheDir = Join-Path $tmp 'piccache'
            $sid = Get-SaveId $sr; T ($sid -match '^[0-9a-f-]{36}$') 'savestate picture cache: a save is identified by its starter horse'
            T ((Split-Path -Leaf (Get-SavePicPath $sid $xh.Id)) -ceq ($sid + '-' + $xh.Id + '.png') -and (Split-Path -Leaf (Get-SavePicPath 'other-save' $xh.Id)) -cne (Split-Path -Leaf (Get-SavePicPath $sid $xh.Id))) 'savestate picture cache: the file is named <save id>-<horse id>, so another save never shares it'
            if (Test-HorsePngAvailable) {
                $cp = Update-SavePic $sr $xh.Obj; $t1 = (Get-Item -LiteralPath $cp).LastWriteTimeUtc
                T ((Split-Path -Leaf $cp) -ceq ($sid + '-' + $xh.Id + '.png') -and (Get-Item -LiteralPath $cp).Length -gt 5000) 'savestate picture cache: the picture is drawn automatically and cached'
                Start-Sleep -Milliseconds 40; [void](Update-SavePic $sr $xh.Obj); T ((Get-Item -LiteralPath $cp).LastWriteTimeUtc -eq $t1) 'savestate picture cache: an unchanged horse is served from the cache'
                $old = $xh.Obj['bodyHue']; $xh.Obj['bodyHue'] = New-JFloat 0.3333; Start-Sleep -Milliseconds 40; [void](Update-SavePic $sr $xh.Obj)
                T ((Get-Item -LiteralPath $cp).LastWriteTimeUtc -gt $t1) 'savestate picture cache: changing the looks refreshes the cached picture'; $xh.Obj['bodyHue'] = $old
                $sr2 = [ordered]@{ starterHorseUuid = '99999999-9999-9999-9999-999999999999' }; $cp2 = Update-SavePic $sr2 $xh.Obj
                T ($cp2 -and $cp2 -cne $cp -and (Test-Path -LiteralPath $cp) -and (Test-Path -LiteralPath $cp2)) 'savestate picture cache: the same horse in another save gets its own picture'
                $sw0 = [Diagnostics.Stopwatch]::StartNew(); $bm = Get-SavePicBitmap $sr $xh.Obj; $sw0.Stop(); T ($bm -and $bm.Width -eq 800) 'savestate picture cache: the cached picture loads as a bitmap'; if ($bm) { $bm.Dispose() }
            }
            $script:PicCacheDir = $savedCache
            $script:CurPath = $null; $script:Sv.Model = $null; $script:Sv.Cur = $null
        }
        # updates: version parsing, newer-than check, and only this project's own release assets are accepted
        $mark = '# AppVersion = ' + $script:AppVersion   # what the updaters of 0.87 - 0.93 search for
        T ([IO.File]::ReadAllText((Join-Path $script:AppDir 'Hufschmied.ps1')).Contains($mark)) 'updates: the marker for older updaters carries the current version'
        T ((ConvertTo-AppVersion 'v0.87') -gt (ConvertTo-AppVersion '0.8') -and (ConvertTo-AppVersion 'v0.10') -gt (ConvertTo-AppVersion '0.9') -and (ConvertTo-AppVersion '1.0') -gt (ConvertTo-AppVersion '0.99') -and (ConvertTo-AppVersion 'release-1.2.3') -eq [version]'1.2.3' -and $null -eq (ConvertTo-AppVersion 'nightly')) 'updates: version numbers compare numerically (0.10 is newer than 0.9)'
        $pre = $script:ProjectUrl + '/releases/download/v9.9/'
        $fake = [pscustomobject]@{ tag_name = 'v9.9'; body = 'notes'; html_url = ($script:ProjectUrl + '/releases/tag/v9.9'); assets = @([pscustomobject]@{ name = 'Hufschmied-Setup.ps1'; browser_download_url = ($pre + 'Hufschmied-Setup.ps1') }, [pscustomobject]@{ name = 'Hufschmied-Setup.ps1.sha256'; browser_download_url = ($pre + 'Hufschmied-Setup.ps1.sha256') }) }
        $ui9 = Get-UpdateInfo $fake; T ($ui9 -and $ui9.Version -gt (ConvertTo-AppVersion $script:AppVersion) -and $ui9.SetupUrl -and $ui9.HashUrl) 'updates: a release with installer + checksum is understood'
        $evil = [pscustomobject]@{ tag_name = 'v9.9'; body = ''; html_url = ''; assets = @([pscustomobject]@{ name = 'Hufschmied-Setup.ps1'; browser_download_url = 'https://evil.example/Hufschmied-Setup.ps1' }, [pscustomobject]@{ name = 'Hufschmied-Setup.ps1.sha256'; browser_download_url = ($pre + 'Hufschmied-Setup.ps1.sha256') }) }
        $ue = Get-UpdateInfo $evil; T ($ue -and -not $ue.SetupUrl) 'updates: an installer hosted anywhere but this project is ignored'
        T ($null -eq (Get-UpdateInfo $null) -and $null -eq (Get-UpdateInfo ([pscustomobject]@{ message = 'Not Found' }))) 'updates: no release / not found is handled'
        $hv = @($script:Menu.Items | ForEach-Object { $_.DropDownItems } | Where-Object { $_.Tag -eq 'version' })
        T ($hv.Count -eq 1 -and -not $hv[0].Enabled -and $hv[0].Text -like ('*' + $script:AppVersion + '*')) 'Help menu shows the version as greyed-out text'
        T (@($script:Menu.Items | ForEach-Object { $_.DropDownItems } | Where-Object { $_.Tag -in 'update', 'discord' }).Count -eq 2) 'Help menu offers Check for updates and the community Discord'
        # modes: two palettes, mode-specific Edit menu
        Set-Mode 'save'
        T ($script:Mode -eq 'save' -and $script:Form.BackColor.ToArgb() -eq $script:Pal.save.Bg.ToArgb()) 'savestate mode switches the window to lavender'
        T (@($script:Menu.Items | ForEach-Object { $_.DropDownItems } | Where-Object { $_.Tag -eq 'sv-remove' }).Count -eq 1) 'savestate Edit menu offers the chain actions'
        Set-Mode 'bay'
        T ($script:Mode -eq 'bay' -and $script:Form.BackColor.ToArgb() -eq $script:Pal.bay.Bg.ToArgb() -and @($script:Menu.Items | ForEach-Object { $_.DropDownItems } | Where-Object { $_.Tag -eq 'cure' }).Count -eq 1) 'bay mode brings back mint and the horse Edit menu'
        # spoiler free (default on): personalities are pills until clicked
        # game palettes (hue = position along a gradient, brightness = blend between the gradient rows)
        $sp = $script:StdPals['std']; $c0 = Get-PalRGB $sp 0 0; $c1 = Get-PalRGB $sp 0 1
        T ($sp.Count -eq 6 -and $script:StdPals['special'].Count -eq 6 -and $script:StdPals['rainbow'].Count -eq 6) 'three game palettes with six gradients each'
        T ([Math]::Abs($c0[0] - 0.2235) -lt 0.001 -and [Math]::Abs($c0[1] - 0.1490) -lt 0.001 -and $c1[0] -gt 0.2 -and ($c0[0] -ne $c1[0] -or $c0[1] -ne $c1[1])) 'palette corners come from the right gradients'
        $mid = Get-PalRGB $sp 0.37 0.62; $fm = Find-PalMatch $sp $mid
        T ($fm.Err -lt 0.01) 'colour matcher finds the same colour again'
        $custom = New-Object System.Collections.ArrayList; foreach ($gg in $sp) { [void]$custom.Add(@{ T = $gg.T; C = @($gg.C | ForEach-Object { , [double[]]@((1 - $_[0]), (1 - $_[1]), (1 - $_[2])) }) }) }
        $inv = Get-PalRGB $custom.ToArray() 0.37 0.62; T ([Math]::Abs(($inv[0] + $mid[0]) - 1) -lt 0.001) 'a different palette gives different colours for the same hue and brightness'
        T ($script:SpoilerFree -eq $true) 'spoiler free is on by default'
        $withPers = $script:Horses | Where-Object { $_.Root['horseData']['personalities'].Count -gt 0 } | Select-Object -First 1
        if ($withPers) {
            Show-Horse $withPers
            $pills = @($script:ChipFlow.Controls | Where-Object { $_.Text -like '*click to display*' })
            T ($pills.Count -eq $withPers.Root['horseData']['personalities'].Count) "personality badges hidden behind $($pills.Count) click-to-display pill(s)"
            T ((Get-TraitString $withPers) -like '*?*') 'list column shows ? instead of personality symbols'
            $u = [string]$withPers.Root['horseData']['uuid']; Set-Revealed $u 'pers0'; Show-Horse $withPers
            $pills2 = @($script:ChipFlow.Controls | Where-Object { $_.Text -like '*click to display*' })
            T ($pills2.Count -eq $pills.Count - 1) 'clicking a pill reveals only that one personality'
            # removing a personality works in the normal editor, also while it is still hidden
            $rc = @{ Root = (ConvertFrom-JsonLossless (ConvertTo-JsonLossless $withPers.Root)); Path = ''; Png = $null; Dirty = $false }; $pl = $rc.Root['horseData']['personalities']
            while ($pl.Count -lt 2) { [void]$pl.Add([ordered]@{ type = (New-JInt 3); discovered = $false; newlyDiscovered = $false }) }
            $revKeep = $script:Revealed; $script:Revealed = @{}; $script:Blind = @{}; Show-Horse $rc; $n0 = $pl.Count
            $rmb = @($script:PersFlow.Controls | ForEach-Object { if ($_ -is [Windows.Forms.FlowLayoutPanel]) { $_.Controls } } | Where-Object { $_ -is [Windows.Forms.Button] -and $_.Text -eq 'Remove' })
            T ($rmb.Count -eq $n0) 'hidden personalities each have a Remove button next to the pill'
            [void]$rmb[0].GetType().GetMethod('OnClick', [Reflection.BindingFlags]'NonPublic,Instance').Invoke($rmb[0], [object[]]@([EventArgs]::Empty))
            T ($rc.Root['horseData']['personalities'].Count -eq $n0 - 1 -and $script:PersFlow.Controls.Count -eq $n0 - 1) 'removing a hidden personality drops exactly one and keeps the others hidden'
            $sfK = $script:SpoilerFree; $script:SpoilerFree = $false; $script:Revealed = @{}; Show-Horse $rc
            $rb2 = @($script:PersFlow.Controls | ForEach-Object { if ($_ -is [Windows.Forms.FlowLayoutPanel]) { $_.Controls | ForEach-Object { if ($_ -is [Windows.Forms.FlowLayoutPanel]) { $_.Controls } } } } | Where-Object { $_ -is [Windows.Forms.Button] -and $_.Text -eq 'Remove' })
            T ($rb2.Count -eq $rc.Root['horseData']['personalities'].Count -and @($rb2 | Where-Object { $_.Parent.Width -gt 0 }).Count -eq $rb2.Count) 'revealed personalities each have a Remove button too'
            $script:SpoilerFree = $sfK
            $script:Revealed = $revKeep; $script:Blind = @{}; Show-Horse $withPers
            $script:SpoilerFree = $false; Show-Horse $withPers
            T (@($script:ChipFlow.Controls | Where-Object { $_.Text -like '*click to display*' }).Count -eq 0) 'switching spoiler free off shows everything'
            $script:SpoilerFree = $true; $script:Revealed = @{}
        }
        # semen menu logic
        $tr = [ordered]@{ storedSemen = (New-Object System.Collections.ArrayList) }
        $th = [ordered]@{ uuid = '11111111-1111-1111-1111-111111111111'; name = 'Test stallion'; gender = (New-JInt 1); freshSemenPerDay = (New-JInt 4); frozenSemenRatio = (New-JFloat 0.5) }
        Set-SemenValues $tr $th 6 0.75 0 0
        T ((Get-JIntValue $th['freshSemenPerDay']) -eq 6 -and [Math]::Abs((ConvertTo-Double $th['frozenSemenRatio']) - 0.75) -lt 1e-9) 'semen: production values are written to the horse'
        T ($tr['storedSemen'].Count -eq 0) 'semen: no store entry is invented when the stock stays at zero'
        Set-SemenValues $tr $th 6 0.75 3 120
        $se = Get-SemenEntry $tr $th['uuid']
        T ($se -and (Get-JIntValue $se['storedFreshSemen']) -eq 3 -and (Get-JIntValue $se['storedFrozenSemen']) -eq 120 -and $se['requestCovers'].Count -eq 0) 'semen: a store entry is created with the game''s field layout'
        Set-SemenValues $tr $th 6 2.5 3 40
        T ($tr['storedSemen'].Count -eq 1 -and (Get-JIntValue $se['storedFrozenSemen']) -eq 40 -and (ConvertTo-Double $th['frozenSemenRatio']) -eq 1.0) 'semen: editing updates the same entry and keeps the ratio within 0..1'
        $back = ConvertFrom-JsonLossless (ConvertTo-JsonLossless $tr); T ((Get-JIntValue $back['storedSemen'][0]['storedFrozenSemen']) -eq 40 -and ($back['storedSemen'][0].Keys -join ',') -eq 'stallionUuid,requestCovers,storedFreshSemen,requestFreshSemen,storedFrozenSemen,requestFrozenSemen') 'semen: the entry survives a JSON round trip with the same key order'
        try {
            $dlg = New-SemenDialog $tr $th
            T ($dlg.Fresh.Value -eq 6 -and $dlg.SFrozen.Value -eq 40 -and $dlg.SFresh.Value -eq 3 -and $dlg.Ratio.Value -eq 1 -and $dlg.Form.AcceptButton.DialogResult -eq 'OK') 'semen dialog is built with the current values and an OK button'
            $dlg.Fresh.Value = 9; $dlg.SFrozen.Value = 55; $rv = Read-SemenDialog $dlg
            T ($rv.Fresh -eq 9 -and $rv.SFrozen -eq 55) 'semen dialog hands edited values back'; $dlg.Form.Dispose()
        } catch { T $false "semen dialog failed: $($_.Exception.Message)" }
        # horse pictures (optional art pack)
        $rec0 = $script:Horses[0]; $hd0 = $rec0.Root['horseData']
        T ((Get-LooksSig $hd0) -match '\|') 'looks signature is built from the colour and pattern values'
        if (Test-HorsePngAvailable) {
            $first = { param($hd, $set) $b = [HorsePng]::Render($set, (Get-HorseRenderParams $hd)); $mx = 800; $cnt = 0; for ($i = 0; $i -lt 480000; $i++) { if ($b[$i * 4 + 3] -gt 128) { $cnt++; $x = $i % 800; if ($x -lt $mx) { $mx = $x } } }; return @($mx, $cnt) }
            $ad = & $first $hd0 0; $fo = & $first $hd0 1
            T ($ad[1] -gt 100000 -and $ad[0] -lt 100) "adult picture is drawn ($($ad[1]) opaque pixels, starts at x=$($ad[0]))"
            T ($fo[1] -gt 60000 -and $fo[1] -lt $ad[1] -and $fo[0] -gt 100) "foal picture is smaller and framed differently (x=$($fo[0]))"
            T ((Test-HorseFoal $hd0) -eq ((ConvertTo-Double $hd0['age']) -le 12)) 'horses of age 12 or younger use the foal picture'
            # coat rules, checked against the game's own pictures
            $base = Get-HorseRenderParams $hd0; for ($k = 6; $k -le 21; $k++) { $base[$k] = 0.0 }
            $coat = { param($set) $q = [double[]]$base.Clone(); foreach ($kv in $set.GetEnumerator()) { $q[$kv.Key] = [double]$kv.Value }; return , [HorsePng]::Render(0, $q) }
            $diff = { param($a, $b) $n = 0; for ($i = 0; $i -lt 1920000; $i += 4) { if ([Math]::Abs($a[$i] - $b[$i]) + [Math]::Abs($a[$i + 1] - $b[$i + 1]) + [Math]::Abs($a[$i + 2] - $b[$i + 2]) -gt 24) { $n++ } }; return $n }
            $plain = & $coat @{}
            T ((& $diff $plain (& $coat @{ 13 = 0.8 })) -eq 0) 'fine flecks alone show nothing: they only cut holes into the wash'
            $wash = & $coat @{ 14 = 0.9 }; $cut = & $coat @{ 13 = 0.8; 14 = 0.9 }
            $holes = & $diff $wash $cut; T ($holes -gt 200 -and $holes -lt (& $diff $plain $wash)) "fine flecks cut holes into the whole-body wash ($holes pixels)"
            T ((& $diff $plain (& $coat @{ 16 = 0.9 })) -eq 0) 'blanket spots alone show nothing'
            $dots = & $diff $plain (& $coat @{ 18 = 0.6 }); $dotsCut = & $diff $plain (& $coat @{ 16 = 0.9; 18 = 0.6 })
            T ($dots -gt 500 -and $dotsCut -lt $dots * 0.6) "blanket spots cut holes into the leopard dots too ($dots -> $dotsCut pixels)"
            $tiny = & $diff $plain (& $coat @{ 17 = 0.005; 18 = 0.005; 19 = 0.005; 20 = 0.005; 21 = 0.005; 14 = 0.005 })
            T ($tiny -lt 20) "tiny pattern values do not paint the coat ($tiny pixels)"
            $oldBody = $hd0['bodyHue']; $hd0['bodyHue'] = New-JFloat 0.5; $rec0.Dirty = $true
            T (Test-PicStale $rec0) 'an edited horse shows a redrawn picture instead of the old file'
            Save-HorseRecord $rec0
            $pb = [IO.File]::ReadAllBytes($rec0.Png); $im = [Drawing.Image]::FromStream((New-Object IO.MemoryStream(, $pb)))
            T ($im.Width -eq 800 -and $im.Height -eq 600) 'saving after a looks change writes a new 800x600 picture next to the horse file'; $im.Dispose()
            $chunks = New-Object System.Collections.ArrayList; $o = 8; while ($o + 8 -le $pb.Length) { $len = ($pb[$o] * 16777216) + ($pb[$o + 1] * 65536) + ($pb[$o + 2] * 256) + $pb[$o + 3]; [void]$chunks.Add([Text.Encoding]::ASCII.GetString($pb, $o + 4, 4)); $o += 12 + $len }
            T (@($chunks | Where-Object { $_ -in 'tEXt', 'iTXt', 'zTXt', 'eXIf' }).Count -eq 0) "generated picture carries no metadata (chunks: $($chunks -join ' '))"
            $sig1 = $rec0.LooksSig; T ((Update-HorsePngFor $rec0 $false) -eq 'same') 'an unchanged horse is not redrawn again'
            $hd0['bodyHue'] = $oldBody; [void](Update-HorsePngFor $rec0 $true)
            $zp = Join-Path $tmp 'gen-test.zip'; $noPng = @{ Path = $rec0.Path; Png = $null; Root = $rec0.Root; Dirty = $false }; Export-HorseZip @($noPng) $zp
            $zz = [IO.Compression.ZipFile]::OpenRead($zp); T (@($zz.Entries | Where-Object { $_.Name -like '*.png' }).Count -eq 1) 'export draws a picture for a horse that has none'; $zz.Dispose()
        } else { Write-Host "  skip horse picture tests: $($script:HpErr)" }
        # looks studio
        Set-Mode 'bay'; $sr0 = $script:Horses[0]; Show-Horse $sr0; $shd = $sr0.Root['horseData']
        T ($script:TbBodyHue.Tag.Label.Text -ceq (ConvertTo-Double $shd['bodyHue']).ToString('0.000000', $script:Inv)) 'studio: the value box shows the horse value'
        $lb = $script:TbBodyHue.Tag.Label; $keepBr = $shd['bodyBrightness']
        $lb.Text = '0.123456789'; Apply-StudioText $lb
        T ([Math]::Abs((ConvertTo-Double $shd['bodyHue']) - 0.123456789) -lt 1e-12 -and $script:TbBodyHue.Value -eq 123 -and $sr0.Dirty) 'studio: a typed value is written to the horse exactly (not rounded to the slider step)'
        $lb.Text = 'abc'; Apply-StudioText $lb; T ([Math]::Abs((ConvertTo-Double $shd['bodyHue']) - 0.123456789) -lt 1e-12 -and $lb.Text -ceq '0.123457') 'studio: text that is not a number is refused and the old value comes back'
        $lb.Text = '1,5'; Apply-StudioText $lb; T ((ConvertTo-Double $shd['bodyHue']) -eq 1.0) 'studio: values are limited to 0..1'
        $lb.Text = '0,25'; Apply-StudioText $lb; T ([Math]::Abs((ConvertTo-Double $shd['bodyHue']) - 0.25) -lt 1e-12) 'studio: a decimal comma works too'
        $script:TbBodyHue.Value = 700; T ([Math]::Abs((ConvertTo-Double $shd['bodyHue']) - 0.7) -lt 1e-12 -and $lb.Text -ceq '0.700000') 'studio: moving the slider still works'
        $code = Get-LookCode $shd; $rv = Read-LookCode $code
        T ($code.StartsWith('HHLOOK1 ') -and $rv.Count -eq 20 -and [Math]::Abs($rv[0] - (ConvertTo-Double $shd['bodyHue'])) -lt 1e-15) 'look code: a horse''s whole appearance is one line of text'
        T ($null -eq (Read-LookCode 'HHLOOK1 1,2,3') -and $null -eq (Read-LookCode 'hello') -and $null -eq (Read-LookCode ('HHLOOK1 ' + ((1..20 | ForEach-Object { '2' }) -join ','))) -and $null -eq (Read-LookCode $null)) 'look code: wrong, short or out-of-range codes are rejected'
        $other = $script:Horses[1]; $before = Get-LookCode $other.Root['horseData']; Set-LookValues $other.Root['horseData'] $rv
        T ((Get-LookCode $other.Root['horseData']) -ceq $code) 'look code: pasting it into another horse copies the look exactly'
        $rl = New-RandomLookValues (New-Object Random 7); T ($rl.Count -eq 20 -and @($rl | Where-Object { $_ -lt 0 -or $_ -gt 1 }).Count -eq 0) 'look code: a random look stays inside 0..1'
        $sw = [Diagnostics.Stopwatch]::StartNew(); for ($i = 0; $i -lt 40; $i++) { $script:TbBodyBr.Value = 100 + $i * 20; [Windows.Forms.Application]::DoEvents() }; $sw.Stop(); $per = [Math]::Round($sw.ElapsedMilliseconds / 40.0, 1)
        Write-Host "  info  dragging a slider: $per ms per step including the live picture"; T ($per -lt 120) "studio: dragging a slider stays responsive ($per ms per step)"
        $shd['bodyBrightness'] = $keepBr
        $form.StartPosition = 'Manual'; $form.Location = New-Object Drawing.Point(-5000, 20); $form.ShowInTaskbar = $false; $form.Show(); [Windows.Forms.Application]::DoEvents(); Show-Horse $sr0
        $script:Tabs.SelectedTab = $script:TabLooks; Update-WideLooks; T ($script:BayStage.ColumnStyles[0].Width -eq 0 -and -not $script:ListPane.Visible) 'studio: the Looks tab gives the preview the whole window'
        $script:Tabs.SelectedIndex = 0; Update-WideLooks; T ($script:BayStage.ColumnStyles[0].Width -eq 430 -and $script:ListPane.Visible) 'studio: other tabs bring the horse list back'
        $form.Dispose()
    } finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
    if ($script:testFail -eq 0) { Write-Host 'ALL TESTS PASSED' -ForegroundColor Green; return 0 } else { Write-Host "$($script:testFail) TEST(S) FAILED" -ForegroundColor Red; return 1 }
}

# =============================================================== UI ====
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
try { Add-Type -Namespace Win32 -Name Dpi -MemberDefinition '[System.Runtime.InteropServices.DllImport("user32.dll")] public static extern bool SetProcessDPIAware();'; [void][Win32.Dpi]::SetProcessDPIAware() } catch {}
[System.Windows.Forms.Application]::EnableVisualStyles()
# ---- a failed click must never kill the app: log it, say so kindly, carry on (nothing is written to your files by this)
$script:CrashLog = Join-Path ([Environment]::GetFolderPath('ApplicationData')) 'Hufschmied\crash.log'
function Write-CrashLog($ex, [string]$where) {
    try {
        [void](New-Item -ItemType Directory -Force -Path (Split-Path $script:CrashLog))
        $txt = "==== $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  v$script:AppVersion  $where`r`n$($ex.GetType().FullName): $($ex.Message)`r`n$($ex.StackTrace)`r`n"
        if ($ex.InnerException) { $txt += "inner: $($ex.InnerException.Message)`r`n$($ex.InnerException.StackTrace)`r`n" }
        if ($Error.Count) { $txt += "last PowerShell error: $($Error[0] | Out-String)`r`n" }
        [IO.File]::AppendAllText($script:CrashLog, $txt + "`r`n")
    } catch {}
}
try {
    [System.Windows.Forms.Application]::SetUnhandledExceptionMode([System.Windows.Forms.UnhandledExceptionMode]::CatchException)
    [System.Windows.Forms.Application]::add_ThreadException({
            param($s, $e)
            Write-CrashLog $e.Exception 'ui'
            if ($script:Headless) { Write-Host ('UNHANDLED: ' + $e.Exception.Message); return }
            [void][Windows.Forms.MessageBox]::Show("Something went wrong, but Hufschmied is still running and your files were not touched by this.`n`n" + $e.Exception.Message + "`n`nDetails were saved to:`n" + $script:CrashLog + "`n`nIf it keeps happening, send me that file.", 'Hufschmied', 'OK', 'Warning')
        })
} catch {}

# ---- theme: every colour literal goes through Get-Col, which maps the light palette to the dark one ----
$script:DarkMap = @{
    'FAF6EF' = '1E2320'; 'FFFFFF' = '2A312E'; '4A4458' = 'E4E8E6'; '8A8498' = '98A39E'; '9ED2BE' = '3C7A66'; '86C2AC' = '4A8E78'; '2F4F43' = 'E8F5EF'
    'F1EADF' = '343C38'; 'E6DDCE' = '414A45'; '5E9C86' = '8ED4BC'; 'DDF1E8' = '2E4A3F'; 'E4F3EB' = '27352F'
    'F4F1FB' = '201E2C'; 'C5BEF3' = '5A51AE'; 'B1A8EA' = '6A5FC2'; '3E3A72' = 'ECE9FB'; '6F66C2' = 'B6AFF6'; 'E9E5FA' = '37335A'; 'E8E3F9' = '2C2944'
    'DAD6F0' = '433C70'; '5A52A8' = 'C7C1FA'; 'FFE3E0' = '4B2C2C'; '9B2C2C' = 'F2A5A5'; 'DDF5E6' = '25402F'; '256B45' = '9FE3BD'; 'F1F1F4' = '2F3238'
    'E3E6EC' = '3A3F47'; 'F3EFE8' = '2E3431'; 'F7F4EE' = '252B28'; 'F5F0E6' = '2F3633'; 'EDE6DA' = '3B4440'; 'ECE8E0' = '3C4541'; 'FFE3DE' = '4C2E2A'; 'FFF0B3' = '4D4727'
}
$script:SettingsPath = Join-Path ([Environment]::GetFolderPath('ApplicationData')) 'Hufschmied\settings.json'
function Get-Setting([string]$name, $default) {
    try { if (Test-Path -LiteralPath $script:SettingsPath) { $j = [IO.File]::ReadAllText($script:SettingsPath) | ConvertFrom-Json; if ($null -ne $j.$name) { return $j.$name } } } catch {}
    return $default
}
function Set-Setting([string]$name, $value) {
    try {
        [void](New-Item -ItemType Directory -Force -Path (Split-Path $script:SettingsPath)); $o = [ordered]@{}
        if (Test-Path -LiteralPath $script:SettingsPath) { $j = [IO.File]::ReadAllText($script:SettingsPath) | ConvertFrom-Json; foreach ($p in $j.PSObject.Properties) { $o[$p.Name] = $p.Value } }
        $o[$name] = $value; [IO.File]::WriteAllText($script:SettingsPath, ($o | ConvertTo-Json), (New-Object Text.UTF8Encoding($false)))
    } catch {}
}
$script:Dark = [bool](Get-Setting 'dark' $true)     # dark is the default
function Get-Col([string]$hex) {
    $h = $hex.ToUpper(); if ($script:Dark -and $script:DarkMap.ContainsKey($h)) { $h = $script:DarkMap[$h] }
    return [Drawing.ColorTranslator]::FromHtml('#' + $h)
}
function Get-DexBack([Drawing.Color]$c) {
    if (-not $script:Dark) { return $c }
    $k = 0.34; $b = $script:Card      # dark mode: a calm, dimmed version of the badge colour instead of a bright pastel patch
    return [Drawing.Color]::FromArgb([int]($c.R * $k + $b.R * (1 - $k)), [int]($c.G * $k + $b.G * (1 - $k)), [int]($c.B * $k + $b.B * (1 - $k)))
}
function Initialize-Palette {
    $script:Bg = Get-Col 'FAF6EF'; $script:Card = Get-Col 'FFFFFF'; $script:Ink = Get-Col '4A4458'; $script:Muted = Get-Col '8A8498'
    $script:Mint = Get-Col '9ED2BE'; $script:MintDk = Get-Col '86C2AC'; $script:MintInk = Get-Col '2F4F43'; $script:Sand = Get-Col 'F1EADF'; $script:SandDk = Get-Col 'E6DDCE'
    $script:ChipInk = [Drawing.ColorTranslator]::FromHtml($(if ($script:Dark) { '#E9EDEB' } else { '#3A3548' }))      # text on the badges: light on dimmed pastel, dark on light pastel
    # two main colours: mint = Ferry horses (exported horse files), lavender = Savestate (ranch save)
    $script:Pal = @{
        bay  = @{ Acc = $script:Mint; Dk = $script:MintDk; Ink = $script:MintInk; Head = (Get-Col '5E9C86'); Tint = (Get-Col 'DDF1E8'); Bg = $script:Bg; Band = (Get-Col 'E4F3EB') }
        save = @{ Acc = (Get-Col 'C5BEF3'); Dk = (Get-Col 'B1A8EA'); Ink = (Get-Col '3E3A72'); Head = (Get-Col '6F66C2'); Tint = (Get-Col 'E9E5FA'); Bg = (Get-Col 'F4F1FB'); Band = (Get-Col 'E8E3F9') }
    }
}
Initialize-Palette
$script:Horses = New-Object System.Collections.ArrayList
$script:Cur = $null; $script:Loading = $false
$script:Binds = New-Object System.Collections.ArrayList
$script:CurPath = $null; $script:IsLive = $false; $script:Sig = ''
$script:Mode = 'bay'
# Spoiler free: things the game makes you discover (personalities, potentials, itchy spot) stay behind "click to display" pills
$script:SpoilerFree = $true
$script:Revealed = @{}
$script:Blind = @{}
function Test-Hidden([string]$uuid, [string]$what) { $k = $uuid + '|' + $what; return (($script:SpoilerFree -or $script:Blind.ContainsKey($k)) -and -not $script:Revealed.ContainsKey($k)) }
function Test-AnyBlind([string]$uuid) { foreach ($k in @($script:Blind.Keys)) { if ($k.StartsWith($uuid + '|') -and -not $script:Revealed.ContainsKey($k)) { return $true } }; return $false }
function Set-Revealed([string]$uuid, [string]$what) { $script:Revealed[$uuid + '|' + $what] = $true }
$script:SpoilerPaths = @('personalities', 'personalitiesTested', 'strengthPotential', 'strengthPotentialRange', 'endurancePotential', 'endurancePotentialRange', 'itchySpot')

function Set-Rounded($c, [int]$r) {
    $w = $c.Width; $h = $c.Height; if ($w -lt 6 -or $h -lt 6) { return }
    $d = [Math]::Min($r * 2, [Math]::Min($w, $h) - 1)
    $gp = New-Object Drawing.Drawing2D.GraphicsPath
    $gp.AddArc(0, 0, $d, $d, 180, 90); $gp.AddArc($w - $d, 0, $d, $d, 270, 90); $gp.AddArc($w - $d, $h - $d, $d, $d, 0, 90); $gp.AddArc(0, $h - $d, $d, $d, 90, 90); $gp.CloseFigure()
    $c.Region = New-Object Drawing.Region($gp)
}
function Get-PalKey { if ($script:Mode -eq 'save' -or $script:SaveRec) { return 'save' }; return 'bay' }
function New-Btn([string]$text, [bool]$primary, [string]$mode = 'bay') {
    $b = New-Object Windows.Forms.Button
    $b.Text = $text; $b.FlatStyle = 'Flat'; $b.AutoSize = $true; $b.Cursor = 'Hand'; $b.FlatAppearance.BorderSize = 0
    $b.Padding = New-Object Windows.Forms.Padding(8, 4, 8, 4); $b.Margin = New-Object Windows.Forms.Padding(0, 0, 8, 0)
    $pal = $script:Pal[$mode]
    if ($primary) { $b.BackColor = $pal.Acc; $b.ForeColor = $pal.Ink; $b.FlatAppearance.MouseOverBackColor = $pal.Dk }
    else { $b.BackColor = $script:Sand; $b.ForeColor = $script:Ink; $b.FlatAppearance.MouseOverBackColor = $script:SandDk }
    $b.Add_SizeChanged({ Set-Rounded $args[0] 12 })
    return $b
}
function New-Chip($d, [bool]$clickable, [string]$hideKey = '', [string]$uuid = '') {
    $l = New-Object Windows.Forms.Label
    $l.Text = ($d.Sym + '  ' + $d.Name); $l.AutoSize = $true; $l.BackColor = (Get-DexBack $d.Col); $l.ForeColor = $script:ChipInk
    $l.Padding = New-Object Windows.Forms.Padding(10, 4, 10, 4); $l.Margin = New-Object Windows.Forms.Padding(0, 0, 8, 8)
    $l.Font = New-Object Drawing.Font('Segoe UI Semibold', 10); $l.Tag = $d
    $l.Add_SizeChanged({ Set-Rounded $args[0] 12 })
    if ($hideKey) {
        # spoiler pill: neutral grey, reveals the real badge on click
        $l.Text = '?  ' + $d.Kind + ' - click to display'; $l.BackColor = Get-Col 'E3E6EC'; $l.ForeColor = $script:Muted
        $l.Tag = @{ HideKey = $hideKey; Uuid = $uuid }; $l.Cursor = 'Hand'
        $l.Add_Click({ $t = $args[0].Tag; Set-Revealed $t.Uuid $t.HideKey; Refresh-Spoilers })
    }
    elseif ($clickable) { $l.Cursor = 'Hand'; $l.Add_Click({ Show-DexCard $args[0].Tag }) }
    return $l
}
function New-SpoilerPill([string]$text) {
    $l = New-Object Windows.Forms.Label; $l.Text = $text; $l.AutoSize = $true; $l.BackColor = Get-Col 'E3E6EC'; $l.ForeColor = $script:Muted; $l.Cursor = 'Hand'
    $l.Padding = New-Object Windows.Forms.Padding(10, 4, 10, 4); $l.Margin = New-Object Windows.Forms.Padding(0, 5, 8, 5); $l.Font = New-Object Drawing.Font('Segoe UI Semibold', 10)
    $l.Add_SizeChanged({ Set-Rounded $args[0] 12 })
    return $l
}
# =============================================================== looks studio (final-fantasy-ish menu look) ====
$script:StudioCs = @'
using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Drawing.Text;
using System.Windows.Forms;

public class GaugeSlider : Control {
    int val; bool drag, moved, fine; int startX, startVal;
    public int Minimum = 0, Maximum = 1000;
    public Color ColA = Color.FromArgb(70, 110, 230), ColB = Color.FromArgb(170, 230, 255);
    public event EventHandler ValueChanged;
    public GaugeSlider() {
        SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.UserPaint | ControlStyles.ResizeRedraw | ControlStyles.Selectable | ControlStyles.SupportsTransparentBackColor, true);
        TabStop = true; Height = 30; Cursor = Cursors.Hand; BackColor = Color.Transparent;
    }
    public int Value {
        get { return val; }
        set { int v = Math.Max(Minimum, Math.Min(Maximum, value)); if (v == val) return; val = v; Invalidate(); if (ValueChanged != null) ValueChanged(this, EventArgs.Empty); }
    }
    RectangleF Trough() { return new RectangleF(12, Height / 2f - 4, Math.Max(10, Width - 24), 8); }
    void SetX(int x) { RectangleF t = Trough(); double f = (x - t.Left) / Math.Max(1.0, (double)t.Width); Value = (int)Math.Round(Minimum + f * (Maximum - Minimum)); }
    // a click only takes hold of the slider (the value does not jump to the mouse); dragging moves it from where it is
    public void Grab(int x, bool slow) { drag = true; moved = false; fine = slow; startX = x; startVal = val; }
    public void DragTo(int x, bool slow) {
        if (!drag) return;
        if (slow != fine) { fine = slow; startX = x; startVal = val; }
        if (!moved && Math.Abs(x - startX) < 3) return;      // a shaky click is not a change
        moved = true;
        double perPx = (Maximum - Minimum) / Math.Max(1.0, (double)Trough().Width); if (slow) perPx *= 0.2;
        Value = startVal + (int)Math.Round((x - startX) * perPx);
    }
    protected override void OnMouseDown(MouseEventArgs e) { base.OnMouseDown(e); if (e.Button == MouseButtons.Left) { Focus(); Capture = true; Grab(e.X, (Control.ModifierKeys & Keys.Shift) != 0); } }
    protected override void OnMouseMove(MouseEventArgs e) { base.OnMouseMove(e); if (drag) DragTo(e.X, (Control.ModifierKeys & Keys.Shift) != 0); }
    protected override void OnMouseDoubleClick(MouseEventArgs e) { base.OnMouseDoubleClick(e); if (e.Button == MouseButtons.Left) { drag = false; SetX(e.X); } }
    protected override void OnMouseUp(MouseEventArgs e) { base.OnMouseUp(e); drag = false; Capture = false; }
    protected override void OnMouseWheel(MouseEventArgs e) { base.OnMouseWheel(e); int step = (Control.ModifierKeys & Keys.Shift) != 0 ? 50 : 5; Value += (e.Delta > 0 ? step : -step); }
    protected override bool IsInputKey(Keys k) { if (k == Keys.Left || k == Keys.Right || k == Keys.Up || k == Keys.Down || k == Keys.Home || k == Keys.End) return true; return base.IsInputKey(k); }
    protected override void OnKeyDown(KeyEventArgs e) {
        base.OnKeyDown(e); int s = e.Shift ? 50 : 1;
        if (e.KeyCode == Keys.Left || e.KeyCode == Keys.Down) Value -= s; else if (e.KeyCode == Keys.Right || e.KeyCode == Keys.Up) Value += s;
        else if (e.KeyCode == Keys.Home) Value = Minimum; else if (e.KeyCode == Keys.End) Value = Maximum;
    }
    protected override void OnGotFocus(EventArgs e) { base.OnGotFocus(e); Invalidate(); }
    protected override void OnLostFocus(EventArgs e) { base.OnLostFocus(e); Invalidate(); }
    static GraphicsPath Round(RectangleF r, float rad) {
        GraphicsPath p = new GraphicsPath(); float d = rad * 2;
        p.AddArc(r.Left, r.Top, d, d, 180, 90); p.AddArc(r.Right - d, r.Top, d, d, 270, 90); p.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90); p.AddArc(r.Left, r.Bottom - d, d, d, 90, 90); p.CloseFigure(); return p;
    }
    protected override void OnPaint(PaintEventArgs e) {
        Graphics g = e.Graphics; g.SmoothingMode = SmoothingMode.AntiAlias;
        RectangleF t = Trough(); float f = (val - Minimum) / (float)Math.Max(1, Maximum - Minimum); float fx = t.Left + t.Width * f;
        using (GraphicsPath p = Round(t, 4)) {
            using (SolidBrush b = new SolidBrush(Color.FromArgb(226, 231, 242))) g.FillPath(b, p);
            if (fx > t.Left + 1) {
                g.SetClip(p); RectangleF fr = new RectangleF(t.Left, t.Top, Math.Max(1f, fx - t.Left), t.Height);
                using (LinearGradientBrush lb = new LinearGradientBrush(new RectangleF(t.Left, t.Top, t.Width, t.Height), ColA, ColB, 0f)) g.FillRectangle(lb, fr);
                g.ResetClip();
            }
        }
        float cy = t.Top + t.Height / 2f; float r = 10f;
        using (SolidBrush sh = new SolidBrush(Color.FromArgb(40, 40, 60, 110))) g.FillEllipse(sh, fx - r, cy - r + 2, 2 * r, 2 * r);
        using (SolidBrush hb = new SolidBrush(Color.White)) g.FillEllipse(hb, fx - r, cy - r, 2 * r, 2 * r);
        using (Pen hpn = new Pen(Focused ? Color.FromArgb(255, 255, 160, 60) : Color.FromArgb(255, 120, 150, 215), Focused ? 3f : 2.4f)) g.DrawEllipse(hpn, fx - r + 1, cy - r + 1, 2 * r - 2, 2 * r - 2);
    }
}

public class FFPanel : Panel {
    public string Title = ""; public int Corner = 16; public bool Deep = false;
    public FFPanel() { SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.UserPaint | ControlStyles.ResizeRedraw | ControlStyles.SupportsTransparentBackColor, true); BackColor = Color.Transparent; }
    static GraphicsPath Round(Rectangle r, int rad) {
        GraphicsPath p = new GraphicsPath(); int d = Math.Max(2, rad * 2);
        p.AddArc(r.Left, r.Top, d, d, 180, 90); p.AddArc(r.Right - d, r.Top, d, d, 270, 90); p.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90); p.AddArc(r.Left, r.Bottom - d, d, d, 90, 90); p.CloseFigure(); return p;
    }
    protected override void OnPaint(PaintEventArgs e) {
        Graphics g = e.Graphics; g.SmoothingMode = SmoothingMode.AntiAlias; g.TextRenderingHint = TextRenderingHint.ClearTypeGridFit;
        if (Deep) {
            using (LinearGradientBrush b = new LinearGradientBrush(new Rectangle(0, 0, Math.Max(2, Width), Math.Max(2, Height)), Color.FromArgb(255, 222, 236, 252), Color.FromArgb(255, 242, 236, 250), 90f)) g.FillRectangle(b, 0, 0, Width, Height);
            return;
        }
        Rectangle r = new Rectangle(2, 1, Width - 5, Height - 6); if (r.Width < 16 || r.Height < 16) return;
        Rectangle sr = new Rectangle(r.X, r.Y + 3, r.Width, r.Height);
        using (GraphicsPath sp = Round(sr, Corner)) using (SolidBrush sb = new SolidBrush(Color.FromArgb(34, 70, 90, 140))) g.FillPath(sb, sp);
        using (GraphicsPath p = Round(r, Corner)) {
            using (SolidBrush b = new SolidBrush(Color.FromArgb(255, 252, 253, 255))) g.FillPath(b, p);
            using (Pen pn = new Pen(Color.FromArgb(255, 214, 223, 240), 1.4f)) g.DrawPath(pn, p);
        }
        if (Title.Length > 0) {
            using (Font f = new Font("Segoe UI Semibold", 11f)) using (SolidBrush tb = new SolidBrush(Color.FromArgb(255, 60, 80, 150))) g.DrawString(Title, f, tb, 18, 12);
        }
    }
}

public class SoftPic : Control {
    Bitmap cur, prev; float t = 1f; Timer tm; int lastSet = -100000;
    public bool Fading { get { return t < 1f; } }
    public Color Backdrop = Color.FromArgb(244, 241, 235); public int Corner = 14;
    float zoom = 1f, panX, panY; bool panning; Point last;
    public event EventHandler ZoomChanged;
    public float PanX { get { return panX; } }
    public float Zoom { get { return zoom; } set { ZoomAbout(value, 0f, 0f); } }
    // keeps the spot under "at" where it is while the magnification changes
    public void ZoomAt(float z, Point at) { ZoomAbout(z, at.X - Width / 2f, at.Y - Height / 2f); }
    void ZoomAbout(float z, float cx, float cy) {
        z = Math.Max(1f, Math.Min(4f, z)); if (z == zoom) return;
        float k = z / zoom;
        panX = (panX - cx) * k + cx; panY = (panY - cy) * k + cy; zoom = z;
        if (zoom <= 1f) { panX = 0; panY = 0; }
        Cursor = zoom > 1f ? Cursors.SizeAll : Cursors.Default; Invalidate(); if (ZoomChanged != null) ZoomChanged(this, EventArgs.Empty);
    }
    public void PanBy(float dx, float dy) { if (zoom > 1f) { panX += dx; panY += dy; Invalidate(); } }
    protected override void OnMouseDown(MouseEventArgs e) { base.OnMouseDown(e); if (e.Button == MouseButtons.Left && zoom > 1f) { panning = true; last = e.Location; Capture = true; } }
    protected override void OnMouseMove(MouseEventArgs e) { base.OnMouseMove(e); if (panning) { PanBy(e.X - last.X, e.Y - last.Y); last = e.Location; } }
    protected override void OnMouseUp(MouseEventArgs e) { base.OnMouseUp(e); panning = false; Capture = false; }
    protected override void OnMouseDoubleClick(MouseEventArgs e) { base.OnMouseDoubleClick(e); if (e.Button == MouseButtons.Left) ZoomAt(zoom > 1f ? 1f : 2.5f, e.Location); }
    public SoftPic() {
        SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.UserPaint | ControlStyles.ResizeRedraw, true);
        tm = new Timer(); tm.Interval = 15;
        tm.Tick += delegate { t += 0.12f; if (t >= 1f) { t = 1f; tm.Stop(); if (prev != null) { prev.Dispose(); prev = null; } } Invalidate(); };
    }
    // the picture is copied, so the caller may dispose its own bitmap. A new picture glides in instead of snapping.
    public Image Image {
        get { return cur; }
        set {
            Bitmap nb = value == null ? null : new Bitmap(value);
            if (prev != null) { prev.Dispose(); prev = null; }
            prev = cur; cur = nb;
            // pictures that follow each other quickly (a slider being dragged) are swapped directly: a fade that keeps
            // restarting flips between soft and sharp scaling and makes the outlines shimmer
            int now = Environment.TickCount; bool quick = unchecked(now - lastSet) < 350; lastSet = now;
            if (quick || prev == null || cur == null) { if (prev != null) { prev.Dispose(); prev = null; } t = 1f; tm.Stop(); }
            else { t = 0.25f; tm.Start(); }
            Invalidate();
        }
    }
    public void SetBackdrop(Color c) { Backdrop = c; Invalidate(); }
    protected override void Dispose(bool d) { if (d) { tm.Stop(); tm.Dispose(); if (prev != null) prev.Dispose(); if (cur != null) cur.Dispose(); } base.Dispose(d); }
    static GraphicsPath Round(Rectangle r, int rad) {
        GraphicsPath p = new GraphicsPath(); int d = Math.Max(2, rad * 2);
        p.AddArc(r.Left, r.Top, d, d, 180, 90); p.AddArc(r.Right - d, r.Top, d, d, 270, 90); p.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90); p.AddArc(r.Left, r.Bottom - d, d, d, 90, 90); p.CloseFigure(); return p;
    }
    void Draw(Graphics g, Bitmap b, Rectangle area, float alpha) {
        if (b == null) return;
        float sc = Math.Min(area.Width / (float)b.Width, area.Height / (float)b.Height) * zoom; int w = (int)(b.Width * sc), h = (int)(b.Height * sc);
        float mx = Math.Max(0f, (w - area.Width) / 2f), my = Math.Max(0f, (h - area.Height) / 2f);      // never drag the picture out of the frame
        panX = Math.Max(-mx, Math.Min(mx, panX)); panY = Math.Max(-my, Math.Min(my, panY));
        Rectangle dst = new Rectangle(area.X + (area.Width - w) / 2 + (int)panX, area.Y + (area.Height - h) / 2 + (int)panY, w, h);
        if (alpha >= 0.999f) { g.DrawImage(b, dst); return; }
        ColorMatrix cm = new ColorMatrix(); cm.Matrix33 = alpha;
        using (ImageAttributes ia = new ImageAttributes()) { ia.SetColorMatrix(cm, ColorMatrixFlag.Default, ColorAdjustType.Bitmap); g.DrawImage(b, dst, 0, 0, b.Width, b.Height, GraphicsUnit.Pixel, ia); }
    }
    protected override void OnPaint(PaintEventArgs e) {
        Graphics g = e.Graphics; g.SmoothingMode = SmoothingMode.AntiAlias;
        Rectangle r = new Rectangle(0, 0, Width - 1, Height - 1); if (r.Width < 8 || r.Height < 8) return;
        using (GraphicsPath p = Round(r, Corner)) {
            using (SolidBrush b = new SolidBrush(Backdrop)) g.FillPath(b, p);
            g.SetClip(p);
            g.InterpolationMode = t < 1f ? InterpolationMode.Bilinear : InterpolationMode.HighQualityBicubic; g.PixelOffsetMode = PixelOffsetMode.HighQuality;
            Rectangle area = new Rectangle(8, 8, Width - 17, Height - 17);
            if (prev != null) Draw(g, prev, area, 1f);
            Draw(g, cur, area, prev != null ? t : 1f);
            g.ResetClip();
            using (Pen pn = new Pen(Color.FromArgb(70, 120, 130, 160), 1.2f)) g.DrawPath(pn, p);
        }
    }
}

public class Swatch : Control {
    public Color Fill = Color.White; public bool Selected = false;
    public Swatch() { SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.UserPaint | ControlStyles.SupportsTransparentBackColor, true); Size = new Size(32, 32); Cursor = Cursors.Hand; BackColor = Color.Transparent; }
    protected override void OnPaint(PaintEventArgs e) {
        Graphics g = e.Graphics; g.SmoothingMode = SmoothingMode.AntiAlias;
        Rectangle r = new Rectangle(5, 5, Width - 11, Height - 11);
        using (SolidBrush b = new SolidBrush(Fill)) g.FillEllipse(b, r);
        using (Pen pn = new Pen(Color.FromArgb(255, 170, 180, 200), 1.4f)) g.DrawEllipse(pn, r);
        if (Selected) using (Pen sel = new Pen(Color.FromArgb(255, 91, 155, 235), 2.6f)) g.DrawEllipse(sel, 1.5f, 1.5f, Width - 4, Height - 4);
    }
}
'@
function Initialize-StudioControls {
    if (-not ('GaugeSlider' -as [type])) { Import-NativeCode $script:StudioCs @('System.Drawing', 'System.Windows.Forms') 'GaugeSlider' }
}
$script:StudioInk = [Drawing.Color]::FromArgb(52, 62, 92)
$script:StudioMuted = [Drawing.Color]::FromArgb(122, 134, 164)
$script:StudioWarn = [Drawing.Color]::FromArgb(176, 98, 24)
$script:StudioField = [Drawing.Color]::FromArgb(238, 242, 250)
function New-StudioButton([string]$text) {
    $b = New-Object Windows.Forms.Button; $b.Text = $text; $b.FlatStyle = 'Flat'; $b.ForeColor = [Drawing.Color]::White; $b.BackColor = Get-Col '5B9BEB'; $b.Cursor = 'Hand'
    $b.FlatAppearance.BorderSize = 0; $b.FlatAppearance.MouseOverBackColor = Get-Col '7DB1F2'; $b.FlatAppearance.MouseDownBackColor = Get-Col '3F82D6'
    $b.AutoSize = $true; $b.Padding = New-Object Windows.Forms.Padding(10, 3, 10, 3); $b.Font = New-Object Drawing.Font('Segoe UI Semibold', 9.5); $b.Margin = New-Object Windows.Forms.Padding(0, 4, 8, 4)
    $b.Add_SizeChanged({ Set-Rounded $args[0] ([int]($args[0].Height / 2)) })
    return $b
}
function New-StudioSubhead($sec, [string]$text) {
    $l = New-Object Windows.Forms.Label; $l.Text = Get-Tr $text; $l.AutoSize = $false; $l.Dock = 'Fill'; $l.TextAlign = 'BottomLeft'; $l.BackColor = [Drawing.Color]::Transparent; $l.ForeColor = $script:StudioMuted
    $l.Font = New-Object Drawing.Font('Segoe UI Semibold', 9); Add-StudioRaw $sec $l 22
}
function New-StudioIcon([string]$kind, $col, $fill) {
    $bmp = New-Object Drawing.Bitmap 27, 20; $g = [Drawing.Graphics]::FromImage($bmp); $g.SmoothingMode = 'AntiAlias'
    $pen = New-Object Drawing.Pen($col, 1.7); $pen.LineJoin = 'Round'; $pen.StartCap = 'Round'; $pen.EndCap = 'Round'; $br = New-Object Drawing.SolidBrush($col); $fb = New-Object Drawing.SolidBrush($fill)
    switch ($kind) {
        'copy' { $g.DrawRectangle($pen, 3, 2, 9, 11); $g.FillRectangle($fb, 7, 6, 10, 12); $g.DrawRectangle($pen, 7, 6, 10, 12) }
        'paste' { $g.DrawRectangle($pen, 3, 4, 14, 14); $g.FillRectangle($br, 7, 2, 6, 4); $g.DrawLine($pen, 6, 9, 14, 9); $g.DrawLine($pen, 6, 12, 14, 12); $g.DrawLine($pen, 6, 15, 11, 15) }
        'dice' { $g.DrawRectangle($pen, 2, 2, 16, 16); foreach ($pt in @(@(5, 5), @(12, 5), @(8.5, 8.5), @(5, 12), @(12, 12))) { $g.FillEllipse($br, [single]$pt[0], [single]$pt[1], 3, 3) } }
        'list' { foreach ($y in 4, 9, 14) { $g.FillEllipse($br, 2, $y, 3, 3); $g.DrawLine($pen, 8, $y + 1.5, 18, $y + 1.5) } }
        'wide' { $g.DrawRectangle($pen, 2, 3, 16, 13); $g.DrawLine($pen, 7, 3, 7, 16) }
        'zoom' { $g.DrawEllipse($pen, 3, 2, 11, 11); $g.DrawLine($pen, 13, 12, 19, 18); $g.DrawLine($pen, 6, 7.5, 11, 7.5); $g.DrawLine($pen, 8.5, 5, 8.5, 10) }
    }
    $pen.Dispose(); $br.Dispose(); $fb.Dispose(); $g.Dispose(); return $bmp
}
function New-StudioIconButton([string]$text, [string]$kind) {
    $b = New-StudioButton $text; $b.Image = New-StudioIcon $kind ([Drawing.Color]::White) (Get-Col '5B9BEB'); $b.ImageAlign = 'MiddleLeft'; $b.TextImageRelation = 'ImageBeforeText'; $b.Padding = New-Object Windows.Forms.Padding(8, 3, 12, 3); return $b
}
function New-StudioLabel([string]$text) {
    $l = New-Object Windows.Forms.Label; $l.Text = $text; $l.AutoSize = $false; $l.Dock = 'Fill'; $l.TextAlign = 'MiddleLeft'; $l.BackColor = [Drawing.Color]::Transparent; $l.ForeColor = $script:StudioInk
    $l.Font = New-Object Drawing.Font('Segoe UI', 9.5); return $l
}
function New-StudioSection([string]$title) {
    $p = New-Object FFPanel; $p.Title = $title; $p.Margin = New-Object Windows.Forms.Padding(0, 0, 0, 12)
    $t = New-Object Windows.Forms.TableLayoutPanel; $t.Dock = 'Fill'; $t.Padding = New-Object Windows.Forms.Padding(16, 42, 16, 12); $t.ColumnCount = 3; $t.BackColor = [Drawing.Color]::Transparent
    [void]$t.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle('Absolute', 138))); [void]$t.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle('Percent', 100))); [void]$t.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle('Absolute', 74)))
    $p.Controls.Add($t); $p.Tag = $t; $p.Height = 56; return $p
}
function Add-StudioRaw($sec, $ctl, [int]$height, [bool]$span = $true) {
    $t = $sec.Tag; $row = $t.RowCount; $t.RowCount = $row + 1; [void]$t.RowStyles.Add((New-Object Windows.Forms.RowStyle('Absolute', $height)))
    $t.Controls.Add($ctl, 0, $row); if ($span) { $t.SetColumnSpan($ctl, 3) }
    $sec.Height += $height
}
function Add-StudioSlider($sec, [string]$label, $path, $colA, $colB) {
    # two lines per slider: name and number, then the slider itself across the whole card (more travel = finer control)
    $t = $sec.Tag; $row = $t.RowCount; $t.RowCount = $row + 2
    foreach ($rh in 22, 28) { [void]$t.RowStyles.Add((New-Object Windows.Forms.RowStyle('Absolute', $rh))) }; $sec.Height += 50
    $lb = New-StudioLabel (Get-Tr $label); $lb.TextAlign = 'BottomLeft'
    $g = New-Object GaugeSlider; $g.Dock = 'Fill'; $g.ColA = $colA; $g.ColB = $colB; $g.Margin = New-Object Windows.Forms.Padding(0, 0, 0, 0); $g.AccessibleName = $label
    $tb = New-Object Windows.Forms.TextBox; $tb.BorderStyle = 'FixedSingle'; $tb.BackColor = $script:StudioField; $tb.ForeColor = $script:StudioInk; $tb.Font = New-Object Drawing.Font('Consolas', 9.5); $tb.Dock = 'Fill'; $tb.Margin = New-Object Windows.Forms.Padding(0, 1, 0, 0); $tb.Text = '0.000000'; $tb.TextAlign = 'Right'
    $g.Tag = @{ Path = $path; Kind = 'float'; Label = $tb }; $tb.Tag = $g
    $g.Add_ValueChanged({ Update-FromControl $args[0] })
    $tb.Add_KeyDown({ if ($args[1].KeyCode -eq 'Enter') { $args[1].SuppressKeyPress = $true; Apply-StudioText $args[0] } elseif ($args[1].KeyCode -eq 'Escape') { $args[1].SuppressKeyPress = $true; Restore-StudioText $args[0] } })
    $tb.Add_Leave({ Apply-StudioText $args[0] })
    [void]$script:Binds.Add($g)
    $t.Controls.Add($lb, 0, $row); $t.SetColumnSpan($lb, 2); $t.Controls.Add($tb, 2, $row); $t.Controls.Add($g, 0, ($row + 1)); $t.SetColumnSpan($g, 3)
    if (-not $script:SliderTip) { $script:SliderTip = New-Object Windows.Forms.ToolTip }
    $script:SliderTip.SetToolTip($g, (Get-Tr 'Drag to adjust (hold Shift for fine steps). Double-click jumps there. Ctrl + mouse wheel nudges.'))
    return $g
}
function Restore-StudioText($tb) { $g = $tb.Tag; if ($null -eq $script:Cur) { return }; $script:Loading = $true; try { Set-ControlFromModel $g } finally { $script:Loading = $false } }
function Apply-StudioText($tb) {
    $g = $tb.Tag; if ($null -eq $script:Cur -or $script:Loading) { return }
    $s = ([string]$tb.Text).Trim().Replace(',', '.'); $d = 0.0
    if (-not [double]::TryParse($s, [Globalization.NumberStyles]::Float, $script:Inv, [ref]$d)) { Restore-StudioText $tb; return }
    Set-FloatExact $g ([Math]::Max(0.0, [Math]::Min(1.0, $d)))
}
function Set-FloatExact($g, [double]$d) {
    # the slider only has 1000 steps; a typed or pasted value is written to the horse exactly
    $cur = ConvertTo-Double (Get-ByPath $script:Cur.Root $g.Tag.Path)
    if ([Math]::Abs($cur - $d) -lt 1e-9) { $g.Tag.Label.Text = $d.ToString('0.000000', $script:Inv); return }
    $script:ExactValue = $d
    try { $target = [int][Math]::Round($d * 1000); if ($g.Value -eq $target) { Update-FromControl $g } else { $g.Value = $target } } finally { $script:ExactValue = $null }
}

# ---- look values / look codes (copy and paste a whole appearance) ----
$script:LookMap = @(@('bodyHue'), @('bodyBrightness'), @('maneHue'), @('maneBrightness'), @('legWhites', 'x'), @('legWhites', 'y'), @('legWhites', 'z'), @('legWhites', 'w'), @('headMarkings', 'x'), @('headMarkings', 'y'), @('headMarkings', 'z'),
    @('tobianoStrengths', 'x'), @('tobianoStrengths', 'y'), @('tobianoStrengths', 'z'), @('roanStrengths', 'x'), @('roanStrengths', 'y'), @('roanStrengths', 'z'), @('appaloosaStrengths', 'x'), @('appaloosaStrengths', 'y'), @('appaloosaStrengths', 'z'))
function Get-LookValues($hd) {
    $o = New-Object 'double[]' $script:LookMap.Count; $i = 0
    foreach ($p in $script:LookMap) { $v = $hd; foreach ($k in $p) { if ($v -is [System.Collections.IDictionary] -and $v.Contains($k)) { $v = $v[$k] } else { $v = $null; break } }; $o[$i] = $(if ($null -ne $v) { ConvertTo-Double $v } else { 0.0 }); $i++ }
    return , $o
}
function Set-LookValues($hd, $vals) {
    $i = 0
    foreach ($p in $script:LookMap) {
        $v = [Math]::Max(0.0, [Math]::Min(1.0, [double]$vals[$i])); $i++
        if ($p.Count -eq 1) { $hd[$p[0]] = New-JFloat $v }
        else { if ($hd[$p[0]] -isnot [System.Collections.IDictionary]) { $hd[$p[0]] = [ordered]@{} }; $hd[$p[0]][$p[1]] = New-JFloat $v }
    }
}
function Get-LookCode($hd) { $vals = Get-LookValues $hd; return 'HHLOOK1 ' + (($vals | ForEach-Object { $_.ToString('R', $script:Inv) }) -join ',') }
function Read-LookCode([string]$text) {
    # returns the 20 numbers of a look code, or $null
    if ($null -eq $text) { return $null }
    $m = [regex]::Match($text.Trim(), '^HHLOOK1\s+(.+)$', 'Singleline'); if (-not $m.Success) { return $null }
    $parts = @($m.Groups[1].Value -split '[,;\s]+' | Where-Object { $_ }); if ($parts.Count -ne $script:LookMap.Count) { return $null }
    $o = New-Object 'double[]' $parts.Count
    for ($i = 0; $i -lt $parts.Count; $i++) { $d = 0.0; if (-not [double]::TryParse($parts[$i], [Globalization.NumberStyles]::Float, $script:Inv, [ref]$d) -or $d -lt 0 -or $d -gt 1) { return $null }; $o[$i] = $d }
    return , $o
}
function New-RandomLookValues($rnd) {
    $v = New-Object 'double[]' 20
    $v[0] = $rnd.NextDouble(); $v[1] = 0.12 + 0.76 * $rnd.NextDouble()
    if ($rnd.NextDouble() -lt 0.55) { $v[2] = $v[0]; $v[3] = $v[1] * (0.15 + 0.5 * $rnd.NextDouble()) } else { $v[2] = $rnd.NextDouble(); $v[3] = 0.1 + 0.8 * $rnd.NextDouble() }
    # socks: first decide HOW MANY legs are white (most horses have none or one or two), then which legs - independent of the coat patterns below
    $rc = $rnd.NextDouble(); $nSock = $(if ($rc -lt 0.30) { 0 } elseif ($rc -lt 0.55) { 1 } elseif ($rc -lt 0.80) { 2 } elseif ($rc -lt 0.88) { 3 } else { 4 })
    foreach ($li in @(4..7 | Sort-Object { $rnd.Next() } | Select-Object -First $nSock)) { $v[$li] = 0.1 + 0.8 * $rnd.NextDouble() }
    for ($i = 8; $i -le 10; $i++) { $v[$i] = $(if ($rnd.NextDouble() -lt 0.65) { 0.0 } else { 0.15 + 0.7 * $rnd.NextDouble() }) }
    foreach ($grp in @(@(11, 0.22), @(14, 0.25), @(17, 0.25))) { if ($rnd.NextDouble() -lt $grp[1]) { for ($i = $grp[0]; $i -lt $grp[0] + 3; $i++) { $v[$i] = $(if ($rnd.NextDouble() -lt 0.1) { 0.0 } else { 0.2 + 0.7 * $rnd.NextDouble() }) } } }
    return , $v
}
function Apply-LookValuesToCurrent($vals) {
    if ($null -eq $script:Cur) { return }
    Set-LookValues $script:Cur.Root['horseData'] $vals
    $script:Loading = $true; try { foreach ($c in $script:Binds) { Set-ControlFromModel $c }; Update-Swatches } finally { $script:Loading = $false }
    Set-Dirty; Request-PicRefresh
}
function Update-WideLooks {
    if (-not $script:BayStage -or -not $script:Tabs) { return }
    $on = [bool]($script:WideLooks -and $script:Mode -eq 'bay' -and $script:Tabs.Visible -and $script:Tabs.SelectedTab -eq $script:TabLooks)
    $sig = [string]$on + '|' + [string]$script:WideLooks + '|' + (Get-Tr 'Wide preview')
    if ($script:WideSig -eq $sig) { return }; $script:WideSig = $sig
    Invoke-NoFlicker { Update-WideLooksCore $on }
}
function Update-WideLooksCore([bool]$on) {
    $script:BayStage.ColumnStyles[0].Width = $(if ($on) { 0 } else { 430 })
    if ($script:ListPane) { $script:ListPane.Visible = -not $on }
    if ($script:HdrPanel) { $script:HdrPanel.Visible = -not $on }
    if ($script:BtnWide) { $script:BtnWide.Text = $(if ($script:WideLooks) { Get-Tr 'Show horse list' } else { Get-Tr 'Wide preview' }) }
}
$script:WideLooks = $true
function Build-LooksTab {
    Initialize-StudioControls
    $tp = New-Object Windows.Forms.TabPage; $tp.Text = 'Looks'; $tp.BackColor = $script:Card; $tp.Padding = New-Object Windows.Forms.Padding(6)
    $root = New-Object FFPanel; $root.Dock = 'Fill'; $root.Deep = $true; $tp.Controls.Add($root)
    $grid = New-Object Windows.Forms.TableLayoutPanel; $grid.Dock = 'Fill'; $grid.ColumnCount = 3; $grid.RowCount = 1; $grid.Padding = New-Object Windows.Forms.Padding(14); $grid.BackColor = [Drawing.Color]::Transparent
    [void]$grid.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle('Absolute', 372))); [void]$grid.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle('Percent', 100))); [void]$grid.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle('Absolute', 372)))
    [void]$grid.RowStyles.Add((New-Object Windows.Forms.RowStyle('Percent', 100))); $root.Controls.Add($grid)
    $grid.Add_SizeChanged({
            $gq = $args[0]; $gw = $gq.ClientSize.Width - $gq.Padding.Horizontal
            $side = [int][Math]::Max(260, [Math]::Min(480, [Math]::Min([Math]::Max(330, $gw * 0.32), ($gw - 320) / 2)))      # the horse in the middle keeps at least ~320 px
            if ($gq.ColumnStyles[0].Width -ne $side) { $gq.ColumnStyles[0].Width = $side; $gq.ColumnStyles[2].Width = $side }
            if ($script:CbPalette) { $script:CbPalette.Width = [Math]::Max(180, [Math]::Min(300, $side - 62)) }
        })
    $mkFlow = {
        $f = New-Object Windows.Forms.FlowLayoutPanel; $f.Dock = 'Fill'; $f.FlowDirection = 'TopDown'; $f.WrapContents = $false; $f.AutoScroll = $true; $f.BackColor = [Drawing.Color]::Transparent; $f.Margin = New-Object Windows.Forms.Padding(0, 0, 0, 0)
        $f.Add_SizeChanged({ $q = $args[0]; foreach ($c in $q.Controls) { $c.Width = [Math]::Max(220, $q.ClientSize.Width - 6) } })
        $f
    }
    $flow = & $mkFlow; $flow.Margin = New-Object Windows.Forms.Padding(0, 0, 12, 0); $grid.Controls.Add($flow, 0, 0)
    $flowR = & $mkFlow; $flowR.Margin = New-Object Windows.Forms.Padding(12, 0, 0, 0); $grid.Controls.Add($flowR, 2, 0)
    $hueA = [Drawing.Color]::FromArgb(255, 150, 150); $hueB = [Drawing.Color]::FromArgb(150, 170, 255)
    $briA = [Drawing.Color]::FromArgb(110, 120, 160); $briB = [Drawing.Color]::FromArgb(190, 205, 245)
    $whA = [Drawing.Color]::FromArgb(150, 175, 235); $whB = [Drawing.Color]::FromArgb(120, 200, 190)

    # --- colours
    $s1 = New-StudioSection (Get-Tr 'Colours')
    $pf = New-Object Windows.Forms.FlowLayoutPanel; $pf.Dock = 'Fill'; $pf.WrapContents = $false; $pf.BackColor = [Drawing.Color]::Transparent
    $cbPal = New-Object Windows.Forms.ComboBox; $cbPal.DropDownStyle = 'DropDownList'; $cbPal.Width = 300; $cbPal.FlatStyle = 'Flat'; $cbPal.Margin = New-Object Windows.Forms.Padding(0, 4, 8, 0); $script:CbPalette = $cbPal
    foreach ($k in $script:PalKeys) { [void]$cbPal.Items.Add((Get-Tr $script:PalNames[$k])) }
    $cbPal.SelectedIndex = 0
    $cbPal.Add_SelectedIndexChanged({ $script:PalMode = $script:PalKeys[$args[0].SelectedIndex]; Update-Swatches; Request-PicRefresh })
    $rbB = New-Object Windows.Forms.RadioButton; $rbB.Text = Get-Tr 'Body'; $rbB.AutoSize = $true; $rbB.Checked = $true; $rbB.ForeColor = $script:StudioInk; $rbB.BackColor = [Drawing.Color]::Transparent; $rbB.Margin = New-Object Windows.Forms.Padding(0, 6, 4, 0)
    $rbM = New-Object Windows.Forms.RadioButton; $rbM.Text = Get-Tr 'Mane'; $rbM.AutoSize = $true; $rbM.ForeColor = $script:StudioInk; $rbM.BackColor = [Drawing.Color]::Transparent; $rbM.Margin = New-Object Windows.Forms.Padding(0, 6, 4, 0)
    $rbB.Add_CheckedChanged({ if ($args[0].Checked) { $script:PalTarget = 'body'; Update-PalPicker } }); $rbM.Add_CheckedChanged({ if ($args[0].Checked) { $script:PalTarget = 'mane'; Update-PalPicker } })
    $btnConv = New-StudioButton (Get-Tr 'Convert...')
    $btnConv.Add_Click({
            $cm = New-Object Windows.Forms.ContextMenuStrip; $curK = (Get-PalSet $script:PalMode).Key
            foreach ($k in 'std', 'custom', 'special', 'rainbow') {
                if ($k -eq $curK) { continue }; if ($k -eq 'custom' -and -not (Get-CustomPalette)) { continue }
                $it = $cm.Items.Add((Get-Tr 'From:') + ' ' + (Get-Tr $script:PalNames[$k])); $it.Tag = $k; $it.Add_Click({ Convert-HorsePalette $args[0].Tag })
            }
            if ($cm.Items.Count -eq 0) { $script:Status.Text = 'There is no other palette to convert from.'; return }
            $cm.Show($args[0], 0, $args[0].Height)
        })
    $pf2 = New-Object Windows.Forms.FlowLayoutPanel; $pf2.Dock = 'Fill'; $pf2.WrapContents = $false; $pf2.BackColor = [Drawing.Color]::Transparent
    $pf.Controls.Add($cbPal); Add-StudioRaw $s1 $pf 32
    $pf2.Controls.AddRange(@($rbB, $rbM, $btnConv)); Add-StudioRaw $s1 $pf2 40
    $pb = New-Object Windows.Forms.PictureBox; $pb.Dock = 'Fill'; $pb.Cursor = 'Cross'; $pb.BorderStyle = 'FixedSingle'; $pb.Margin = New-Object Windows.Forms.Padding(0, 4, 0, 4); $script:PalBox = $pb
    $pb.Add_Paint({
            try {
                $px = $args[0]; $g = $args[1].Graphics; $s = Get-PalSet $script:PalMode; $bmp = Get-PalBitmap $s.Grads
                $g.InterpolationMode = 'HighQualityBilinear'; $g.PixelOffsetMode = 'Half'; $g.DrawImage($bmp, 0, 0, $px.ClientSize.Width, $px.ClientSize.Height)
                if ($null -eq $script:Cur) { return }
                $hd = $script:Cur.Root['horseData']; $g.SmoothingMode = 'AntiAlias'
                foreach ($w in 'mane', 'body') {
                    $x = (ConvertTo-Double $hd[$w + 'Hue']) * ($px.ClientSize.Width - 1); $y = (ConvertTo-Double $hd[$w + 'Brightness']) * ($px.ClientSize.Height - 1); $act = ($w -eq $script:PalTarget)
                    $wp = New-Object Drawing.Pen([Drawing.Color]::White, $(if ($act) { 3.5 } else { 2.5 })); $kp = New-Object Drawing.Pen([Drawing.Color]::Black, 1.2)
                    if ($w -eq 'body') { $g.DrawEllipse($wp, $x - 7, $y - 7, 14, 14); $g.DrawEllipse($kp, $x - 7, $y - 7, 14, 14) } else { $g.DrawRectangle($wp, $x - 6, $y - 6, 12, 12); $g.DrawRectangle($kp, $x - 6, $y - 6, 12, 12) }
                    $wp.Dispose(); $kp.Dispose()
                }
            } catch {}
        })
    $pick = {
        $pbx = $args[0]; $ev = $args[1]; if ($ev.Button -ne 'Left' -or $null -eq $script:Cur) { return }
        $h = [Math]::Max(0.0, [Math]::Min(1.0, $ev.X / [double][Math]::Max(1, $pbx.ClientSize.Width - 1))); $b = [Math]::Max(0.0, [Math]::Min(1.0, $ev.Y / [double][Math]::Max(1, $pbx.ClientSize.Height - 1)))
        Set-PalValues $script:PalTarget $h $b
    }
    $pb.Add_MouseDown($pick); $pb.Add_MouseMove($pick)
    Add-StudioRaw $s1 $pb 80
    $note = New-Object Windows.Forms.Label; $note.AutoSize = $false; $note.Dock = 'Fill'; $note.ForeColor = $script:StudioMuted; $note.BackColor = [Drawing.Color]::Transparent; $note.Font = New-Object Drawing.Font('Segoe UI', 9); $script:PalNote = $note
    Add-StudioRaw $s1 $note 34
    $script:TbBodyHue = Add-StudioSlider $s1 'Body hue' @('horseData', 'bodyHue') $hueA $hueB; $script:TbBodyBr = Add-StudioSlider $s1 'Body brightness' @('horseData', 'bodyBrightness') $briA $briB
    $script:TbManeHue = Add-StudioSlider $s1 'Mane hue' @('horseData', 'maneHue') $hueA $hueB; $script:TbManeBr = Add-StudioSlider $s1 'Mane brightness' @('horseData', 'maneBrightness') $briA $briB
    $flow.Controls.Add($s1)
    # --- legs (left column): x = front right, y = front left, z = back right, w = back left (checked against the game's own leg masks)
    $s2 = New-StudioSection (Get-Tr 'Leg whites')
    foreach ($a in @(@('x', 'Front right leg'), @('y', 'Front left leg'), @('z', 'Back right leg'), @('w', 'Back left leg'))) { [void](Add-StudioSlider $s2 $a[1] @('horseData', 'legWhites', $a[0]) $whA $whB) }
    $flow.Controls.Add($s2)
    # --- face and coat (right column)
    $s3 = New-StudioSection (Get-Tr 'Face markings')
    foreach ($a in @(@('x', 'Star (forehead)'), @('y', 'Stripe (down the face)'), @('z', 'Muzzle (nose)'))) { [void](Add-StudioSlider $s3 $a[1] @('horseData', 'headMarkings', $a[0]) $whA $whB) }
    $flowR.Controls.Add($s3)
    $s4 = New-StudioSection (Get-Tr 'Coat patterns')
    $pc = @{ tobianoStrengths = @([Drawing.Color]::FromArgb(150, 160, 230), [Drawing.Color]::FromArgb(255, 200, 150)); roanStrengths = @([Drawing.Color]::FromArgb(160, 160, 220), [Drawing.Color]::FromArgb(200, 210, 245)); appaloosaStrengths = @([Drawing.Color]::FromArgb(185, 150, 220), [Drawing.Color]::FromArgb(255, 205, 130)) }
    $coat = @(
        @('tobianoStrengths', 'Tobiano - big white patches', @(@('x', 'Neck and shoulder'), @('y', 'Belly and front leg'), @('z', 'Back and hind leg'))),
        @('roanStrengths', 'Roan - white hairs mixed in', @(@('x', 'Fine flecks'), @('y', 'Whole-body wash'))),
        @('appaloosaStrengths', 'Appaloosa - spotted coat', @(@('x', 'Blanket spots'), @('y', 'Blanket'), @('z', 'Leopard dots')))
    )
    foreach ($grp in $coat) { New-StudioSubhead $s4 $grp[1]; foreach ($a in $grp[2]) { [void](Add-StudioSlider $s4 $a[1] @('horseData', $grp[0], $a[0]) $pc[$grp[0]][0] $pc[$grp[0]][1]) } }
    $flowR.Controls.Add($s4)
    $cb = New-Object Windows.Forms.CheckBox; $cb.AutoSize = $true; $cb.Anchor = 'None'; $cb.Margin = New-Object Windows.Forms.Padding(0, 6, 0, 0); $cb.Text = Get-Tr 'Looks like mom (notification)'; $cb.ForeColor = $script:StudioInk; $cb.BackColor = [Drawing.Color]::Transparent; $cb.Font = New-Object Drawing.Font('Segoe UI', 9.5)
    $cb.Tag = @{ Path = @('horseData', 'notifyLooksLikeMom'); Kind = 'bool' }; $cb.Add_CheckedChanged({ Update-FromControl $args[0] }); [void]$script:Binds.Add($cb)

    # --- centre: the horse, then a tool strip that sits outside the preview card
    $ctr = New-Object Windows.Forms.TableLayoutPanel; $ctr.Dock = 'Fill'; $ctr.ColumnCount = 1; $ctr.RowCount = 4; $ctr.BackColor = [Drawing.Color]::Transparent; $ctr.Margin = New-Object Windows.Forms.Padding(0)
    [void]$ctr.RowStyles.Add((New-Object Windows.Forms.RowStyle('Percent', 100))); foreach ($i in 1..3) { [void]$ctr.RowStyles.Add((New-Object Windows.Forms.RowStyle('AutoSize'))) }
    $pv = New-Object FFPanel; $pv.Dock = 'Fill'; $pv.Title = ''; $pv.Margin = New-Object Windows.Forms.Padding(0, 0, 0, 10); $script:PvPanel = $pv
    $pvt = New-Object Windows.Forms.TableLayoutPanel; $pvt.Dock = 'Fill'; $pvt.ColumnCount = 1; $pvt.RowCount = 2; $pvt.Padding = New-Object Windows.Forms.Padding(14, 44, 14, 14); $pvt.BackColor = [Drawing.Color]::Transparent
    [void]$pvt.RowStyles.Add((New-Object Windows.Forms.RowStyle('Percent', 100))); [void]$pvt.RowStyles.Add((New-Object Windows.Forms.RowStyle('AutoSize')))
    $big = New-Object SoftPic; $big.Dock = 'Fill'; $big.Margin = New-Object Windows.Forms.Padding(0); $script:PicBig = $big
    $hint = New-Object Windows.Forms.Label; $hint.AutoSize = $true; $hint.MaximumSize = New-Object Drawing.Size(520, 0); $hint.ForeColor = $script:StudioWarn; $hint.BackColor = [Drawing.Color]::Transparent; $hint.Visible = $false; $hint.Margin = New-Object Windows.Forms.Padding(0, 8, 0, 0)
    $hint.Text = Get-Tr 'Live preview needs the one-time picture setup: Edit > Set up horse pictures (one time)...'; $script:PicHint = $hint
    $pvt.Controls.Add($big, 0, 0); $pvt.Controls.Add($hint, 0, 1); $pv.Controls.Add($pvt); $ctr.Controls.Add($pv, 0, 0)

    # row 1: look tools
    $bCopy = New-StudioIconButton (Get-Tr 'Copy look') 'copy'; $bPaste = New-StudioIconButton (Get-Tr 'Paste look') 'paste'; $bRnd = New-StudioIconButton (Get-Tr 'Random look') 'dice'
    $bCopy.Add_Click({ if ($script:Cur) { try { [Windows.Forms.Clipboard]::SetText((Get-LookCode $script:Cur.Root['horseData'])); $script:Status.Text = Get-Tr 'Look code copied. Paste it into another horse (or send it to a friend).' } catch { $script:Status.Text = 'Could not use the clipboard: ' + $_.Exception.Message } } })
    $bPaste.Add_Click({
            if (-not $script:Cur) { return }
            $txt = ''; try { $txt = [Windows.Forms.Clipboard]::GetText() } catch {}
            $v = Read-LookCode $txt
            if ($null -eq $v) { [void][Windows.Forms.MessageBox]::Show((Get-Tr 'The clipboard does not hold a look code. Use Copy look on a horse first.'), $script:AppTitle, 'OK', 'Information'); return }
            Apply-LookValuesToCurrent $v; $script:Status.Text = Get-Tr 'Look pasted.'
        })
    $bRnd.Add_Click({ if ($script:Cur) { Apply-LookValuesToCurrent (New-RandomLookValues (New-Object Random)); $script:Status.Text = Get-Tr 'A random look was rolled. Roll again, or pick the horse again to discard the change.' } })
    $r1 = New-Object Windows.Forms.FlowLayoutPanel; $r1.AutoSize = $true; $r1.Anchor = 'None'; $r1.WrapContents = $true; $r1.BackColor = [Drawing.Color]::Transparent; $r1.Margin = New-Object Windows.Forms.Padding(0, 0, 0, 4)
    $bZoom = New-StudioIconButton ((Get-Tr 'Zoom') + ' 100%') 'zoom'; $script:BtnZoom = $bZoom
    $bZoom.Add_Click({ $z = $script:PicBig.Zoom; $script:PicBig.Zoom = $(if ($z -lt 1.99) { 2 } elseif ($z -lt 2.99) { 3 } else { 1 }) })
    $script:PicBig.Add_ZoomChanged({ $script:BtnZoom.Text = (Get-Tr 'Zoom') + ' ' + [int]($script:PicBig.Zoom * 100) + '%' })
    (New-Object Windows.Forms.ToolTip).SetToolTip($bZoom, (Get-Tr 'Zoom in on details: drag the picture to move around, double-click it to zoom to a spot.'))
    foreach ($b in @($bCopy, $bPaste, $bRnd, $bZoom)) { $b.Margin = New-Object Windows.Forms.Padding(5, 2, 5, 2) }
    $r1.Controls.AddRange(@($bZoom, $bCopy, $bPaste, $bRnd)); $ctr.Controls.Add($r1, 0, 1)
    $ctr.Add_SizeChanged({ $q = $args[0]; foreach ($c in $q.Controls) { if ($c -is [Windows.Forms.FlowLayoutPanel]) { $c.MaximumSize = New-Object Drawing.Size([Math]::Max(120, $q.ClientSize.Width - 4), 0) } } })

    # row 2: backdrop switch (left) ... horse list toggle (far right, set apart)
    $r2 = New-Object Windows.Forms.TableLayoutPanel; $r2.Dock = 'Fill'; $r2.AutoSize = $true; $r2.ColumnCount = 3; $r2.RowCount = 1; $r2.BackColor = [Drawing.Color]::Transparent; $r2.Margin = New-Object Windows.Forms.Padding(0, 6, 0, 0)
    [void]$r2.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle('AutoSize'))); [void]$r2.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle('Percent', 100))); [void]$r2.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle('AutoSize')))
    $bd = New-Object Windows.Forms.FlowLayoutPanel; $bd.AutoSize = $true; $bd.WrapContents = $false; $bd.BackColor = [Drawing.Color]::Transparent; $bd.Anchor = 'Left'
    $bl = New-Object Windows.Forms.Label; $bl.Text = Get-Tr 'Backdrop'; $bl.AutoSize = $true; $bl.ForeColor = $script:StudioMuted; $bl.BackColor = [Drawing.Color]::Transparent; $bl.Margin = New-Object Windows.Forms.Padding(2, 8, 6, 0)
    $bd.Controls.Add($bl)
    $script:BackdropSw = @(); $tip = New-Object Windows.Forms.ToolTip
    foreach ($d in @(@('Dark grey', 58, 58, 62), @('Pure white', 255, 255, 255), @('Soft white', 244, 241, 235), @('Pure black', 0, 0, 0))) {
        $sw = New-Object Swatch; $sw.Fill = [Drawing.Color]::FromArgb($d[1], $d[2], $d[3]); $sw.Tag = $sw.Fill; $sw.Margin = New-Object Windows.Forms.Padding(0, 0, 0, 0); $tip.SetToolTip($sw, (Get-Tr $d[0]))
        $sw.Add_Click({ Set-LooksBackdrop $args[0] }); $bd.Controls.Add($sw); $script:BackdropSw += $sw
    }
    $script:BackdropSw[2].Selected = $true; $script:PicBig.Backdrop = $script:BackdropSw[2].Fill
    $bWide = New-StudioIconButton (Get-Tr 'Show horse list') 'list'; $script:BtnWide = $bWide; $bWide.Margin = New-Object Windows.Forms.Padding(30, 0, 0, 0); $bWide.Anchor = 'Right'
    $bWide.BackColor = [Drawing.Color]::White; $bWide.ForeColor = Get-Col '3F6FB8'; $bWide.FlatAppearance.BorderSize = 1; $bWide.FlatAppearance.BorderColor = Get-Col '9DB8E8'; $bWide.FlatAppearance.MouseOverBackColor = Get-Col 'E8F0FD'; $bWide.Image = New-StudioIcon 'list' (Get-Col '3F6FB8') ([Drawing.Color]::White)
    $bWide.Add_Click({ $script:WideLooks = -not $script:WideLooks; Update-WideLooks })
    $r2.Controls.Add($bd, 0, 0); $r2.Controls.Add($bWide, 2, 0); $ctr.Controls.Add($r2, 0, 2)
    $ctr.Controls.Add($cb, 0, 3)
    $grid.Controls.Add($ctr, 1, 0)
    $tp.Tag = $null
    return $tp
}
function Set-LooksBackdrop($sel) {
    foreach ($w in $script:BackdropSw) { $w.Selected = [object]::ReferenceEquals($w, $sel); $w.Invalidate() }
    if ($script:PicBig) { $script:PicBig.SetBackdrop($sel.Fill) }
}
function New-Tab([string]$title) {
    $tp = New-Object Windows.Forms.TabPage; $tp.Text = $title; $tp.BackColor = $script:Card; $tp.Padding = New-Object Windows.Forms.Padding(18)
    $tl = New-Object Windows.Forms.TableLayoutPanel; $tl.Dock = 'Fill'; $tl.AutoScroll = $true; $tl.ColumnCount = 3
    [void]$tl.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle('AutoSize'))); [void]$tl.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle('Percent', 100))); [void]$tl.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle('AutoSize')))
    $tp.Controls.Add($tl); $tp.Tag = $tl
    return $tp
}
function Add-Row($tab, [string]$label, $ctl, $extra) {
    $tl = $tab.Tag
    $lb = New-Object Windows.Forms.Label; $lb.Text = $label; $lb.AutoSize = $true; $lb.ForeColor = $script:Muted; $lb.Margin = New-Object Windows.Forms.Padding(0, 9, 16, 5)
    $ctl.Margin = New-Object Windows.Forms.Padding(0, 5, 8, 5)
    $row = $tl.RowCount; $tl.RowCount = $row + 1; [void]$tl.RowStyles.Add((New-Object Windows.Forms.RowStyle('AutoSize')))
    $tl.Controls.Add($lb, 0, $row)
    if ($null -ne $extra) { $tl.Controls.Add($ctl, 1, $row); $extra.Margin = New-Object Windows.Forms.Padding(0, 9, 0, 5); $tl.Controls.Add($extra, 2, $row) }
    else { $tl.Controls.Add($ctl, 1, $row); $tl.SetColumnSpan($ctl, 2) }
}
function Add-Heading($tab, [string]$text) {
    $tl = $tab.Tag
    $lb = New-Object Windows.Forms.Label; $lb.Text = $text; $lb.AutoSize = $true; $lb.Font = New-Object Drawing.Font('Segoe UI Semibold', 11); $lb.ForeColor = Get-Col '5E9C86'; $lb.Margin = New-Object Windows.Forms.Padding(0, 20, 0, 4)
    $row = $tl.RowCount; $tl.RowCount = $row + 1; [void]$tl.RowStyles.Add((New-Object Windows.Forms.RowStyle('AutoSize')))
    $tl.Controls.Add($lb, 0, $row); $tl.SetColumnSpan($lb, 3)
}
function Add-NoteRow($tab, [string]$text) {
    $l = New-Object Windows.Forms.Label; $l.Text = $text; $l.AutoSize = $true; $l.MaximumSize = New-Object Drawing.Size(640, 0); $l.ForeColor = $script:Muted
    Add-Row $tab '' $l $null; return $l
}

# while the editor tabs are being built, layout is paused and resumed once at the end (otherwise every control added re-lays-out the whole card)
$script:BulkSuspended = New-Object System.Collections.ArrayList
function Suspend-Bulk($c) { $c.SuspendLayout(); [void]$script:BulkSuspended.Add($c) }
function Resume-Bulk { for ($i = $script:BulkSuspended.Count - 1; $i -ge 0; $i--) { $script:BulkSuspended[$i].ResumeLayout($false) }; $script:BulkSuspended.Clear() }
function New-CardTab([string]$title) {
    $tp = New-Object Windows.Forms.TabPage; $tp.Text = $title; $tp.BackColor = $script:Card; $tp.Padding = New-Object Windows.Forms.Padding(14, 14, 0, 0)
    $fl = New-Object Windows.Forms.FlowLayoutPanel; $fl.Dock = 'Fill'; $fl.AutoScroll = $true; $fl.WrapContents = $true; $fl.FlowDirection = 'LeftToRight'; $fl.BackColor = [Drawing.Color]::Transparent
    Suspend-Bulk $tp; Suspend-Bulk $fl
    $tp.Controls.Add($fl); $tp.Tag = $fl; return $tp
}
function New-InfoCard($tab, [string]$title, [int]$width = 400) {
    # a rounded card that can be handed to New-IntBind / New-TextBind / Add-Row like a tab: its Tag is the row table
    $card = New-Object Windows.Forms.Panel; $card.AutoSize = $true; $card.AutoSizeMode = 'GrowAndShrink'; $card.BackColor = $script:Sand; $card.Padding = New-Object Windows.Forms.Padding(14, 8, 14, 12); $card.Margin = New-Object Windows.Forms.Padding(0, 0, 16, 16)
    $t = New-Object Windows.Forms.TableLayoutPanel; $t.AutoSize = $true; $t.AutoSizeMode = 'GrowAndShrink'; $t.ColumnCount = 3; $t.BackColor = [Drawing.Color]::Transparent
    $t.MinimumSize = New-Object Drawing.Size(($width - 28), 0); $t.MaximumSize = New-Object Drawing.Size(($width - 28), 0)
    [void]$t.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle('AutoSize'))); [void]$t.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle('Percent', 100))); [void]$t.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle('AutoSize')))
    $l = New-Object Windows.Forms.Label; $l.Text = $title; $l.AutoSize = $true; $l.MaximumSize = New-Object Drawing.Size(($width - 28), 0); $l.Font = New-Object Drawing.Font('Segoe UI Semibold', 11); $l.ForeColor = Get-Col '5E9C86'; $l.BackColor = [Drawing.Color]::Transparent; $l.Margin = New-Object Windows.Forms.Padding(0, 2, 0, 6)
    $t.RowCount = 1; [void]$t.RowStyles.Add((New-Object Windows.Forms.RowStyle('AutoSize'))); $t.Controls.Add($l, 0, 0); $t.SetColumnSpan($l, 3)
    Suspend-Bulk $card; Suspend-Bulk $t
    $card.Controls.Add($t); $card.Tag = $t; $card.Add_SizeChanged({ Set-Rounded $args[0] 14 })
    $tab.Tag.Controls.Add($card); return $card
}
function Set-CardButtonColors($c) {
    if ($c -is [Windows.Forms.Button] -and $c.BackColor.ToArgb() -eq $script:Sand.ToArgb()) { $c.BackColor = $script:SandDk }
    foreach ($ch in $c.Controls) { Set-CardButtonColors $ch }
}
function Add-CardNote($card, [string]$text) {
    $l = New-Object Windows.Forms.Label; $l.Text = $text; $l.AutoSize = $true; $l.MaximumSize = New-Object Drawing.Size(370, 0); $l.ForeColor = $script:Muted; $l.Margin = New-Object Windows.Forms.Padding(0, 4, 0, 2)
    Add-Row $card '' $l $null; return $l
}

# ---- stat presets: potentials for strength and endurance, rolled inside the preset's range (scale 0-100)
$script:StatPresets = @(
    @{ Name = 'Challenging horses'; Mode = 'both'; Lo = 25; Hi = 45 },
    @{ Name = 'Mid range'; Mode = 'both'; Lo = 46; Hi = 65 },
    @{ Name = 'Surprises'; Mode = 'both'; Lo = 25; Hi = 100; Wide = $true },
    @{ Name = 'Wonderchild'; Mode = 'one'; Lo = 88; Hi = 100; Lo2 = 55; Hi2 = 80 },
    @{ Name = 'Natural athlete'; Mode = 'both'; Lo = 70; Hi = 85 },
    @{ Name = 'Regional'; Mode = 'both'; Lo = 80; Hi = 90 },
    @{ Name = 'Global master'; Mode = 'both'; Lo = 90; Hi = 98 },
    @{ Name = 'Halfgod'; Mode = 'both'; Lo = 98; Hi = 100 },
    @{ Name = 'Maxxed out'; Mode = 'fixed'; Lo = 100; Hi = 100 }
)
function Get-PresetText($p) {
    switch ($p.Mode) {
        'one' { return ((Get-Tr 'One potential {0}-{1}, the other {2}-{3} (random which).') -f $p.Lo, $p.Hi, $p.Lo2, $p.Hi2) }
        'fixed' { return ((Get-Tr 'Both potentials exactly {0}, and strength and endurance are set to {0} as well.') -f $p.Lo) }
        default { if ($p.Wide) { return ((Get-Tr 'Each potential anywhere from {0} to {1}, independent of each other.') -f $p.Lo, $p.Hi) } else { return ((Get-Tr 'Each potential {0}-{1}.') -f $p.Lo, $p.Hi) } }
    }
}
function Get-PresetRoll($p, $rnd) {
    switch ($p.Mode) {
        'one' { $hi = $rnd.Next($p.Lo, $p.Hi + 1); $lo = $rnd.Next($p.Lo2, $p.Hi2 + 1); if ($rnd.Next(2) -eq 0) { return @{ S = $hi; E = $lo } } else { return @{ S = $lo; E = $hi } } }
        'fixed' { return @{ S = [int]$p.Lo; E = [int]$p.Lo } }
        default { return @{ S = $rnd.Next($p.Lo, $p.Hi + 1); E = $rnd.Next($p.Lo, $p.Hi + 1) } }
    }
}
function Set-StatPotentials($hd, [int]$sp, [int]$ep, [bool]$exact, [bool]$trained, $rnd) {
    foreach ($w in @(@('strength', $sp), @('endurance', $ep))) {
        $pot = [int]$w[1]; $k = $w[0]
        $hd[$k + 'Potential'] = New-JInt $pot
        if ($exact) { $hd[$k + 'PotentialRange'] = [ordered]@{ x = (New-JInt 0); y = (New-JInt 0) } }
        else { $lo = [Math]::Max(0, $pot - $rnd.Next(0, 7)); $hd[$k + 'PotentialRange'] = [ordered]@{ x = (New-JInt $lo); y = (New-JInt ([Math]::Min(100, $lo + 6))) } }
        if ($exact -or $trained) { $hd[$k] = New-JInt $pot } elseif ((Get-JIntValue $hd[$k]) -gt $pot) { $hd[$k] = New-JInt $pot }
    }
}
function Update-BlindBox {
    if (-not $script:ChkBlind) { return }
    $script:BlindGuard = $true
    try {
        if ($script:SpoilerFree) { $script:ChkBlind.Checked = $true; $script:ChkBlind.Enabled = $false }
        else { $script:ChkBlind.Enabled = $true; $script:ChkBlind.Checked = [bool]$script:BlindPref }
    } finally { $script:BlindGuard = $false }
}
function Invoke-StatPreset([int]$ix, [bool]$randomize) {
    if ($null -eq $script:Cur) { return $null }
    $rnd = New-Object Random
    if ($randomize) { $ix = $rnd.Next(0, $script:StatPresets.Count) }
    if ($ix -lt 0 -or $ix -ge $script:StatPresets.Count) { return $null }
    $p = $script:StatPresets[$ix]; $hd = $script:Cur.Root['horseData']; $uuid = [string]$hd['uuid']
    $blind = [bool]($script:SpoilerFree -or ($script:ChkBlind -and $script:ChkBlind.Checked))
    $roll = Get-PresetRoll $p $rnd
    $exact = ($p.Mode -eq 'fixed'); $trained = [bool]($script:ChkTrained -and $script:ChkTrained.Checked -and -not $blind)
    Set-StatPotentials $hd $roll.S $roll.E $exact $trained $rnd
    foreach ($key in 'strpot', 'endpot') { $k = $uuid + '|' + $key; [void]$script:Revealed.Remove($k); if ($blind -and -not $script:SpoilerFree) { $script:Blind[$k] = $true } elseif (-not $blind) { [void]$script:Blind.Remove($k) } }
    Set-Dirty
    $script:Loading = $true; try { foreach ($c in $script:Binds) { Set-ControlFromModel $c } } finally { $script:Loading = $false }
    if ($script:Tabs.SelectedTab -eq $script:TabRaw) { Update-RawBox }
    $msg = $(if ($blind) { Get-Tr 'New stats applied. The new potentials are hidden - click the ? pills on the Stats tab to look.' } else { ((Get-Tr 'Applied "{0}": strength potential {1}, endurance potential {2}.') -f (Get-Tr $p.Name), $roll.S, $roll.E) })
    if ($script:Status) { $script:Status.Text = $msg }
    return @{ Index = $ix; S = $roll.S; E = $roll.E; Blind = $blind }
}

# ---- dirty spots: one toggle per spot, grouped like the game stores them
$script:DirtTiles = New-Object System.Collections.ArrayList
function Set-DirtTileStyle($t) {
    if ($t.Checked) { $t.BackColor = Get-Col '9C6B3F'; $t.ForeColor = [Drawing.Color]::White } else { $t.BackColor = $script:Card; $t.ForeColor = $script:Ink }
}
function Show-DirtTiles {
    if ($null -eq $script:Cur) { return }
    $hd = $script:Cur.Root['horseData']
    foreach ($t in $script:DirtTiles) {
        $a = $hd[$t.Tag.Key]
        if ($a -is [System.Collections.IList] -and $t.Tag.Index -lt $a.Count) { $t.Enabled = $true; $t.Checked = [bool]$a[$t.Tag.Index] } else { $t.Enabled = $false; $t.Checked = $false }
        Set-DirtTileStyle $t
    }
}
function Set-DirtGroup([string]$key, [bool]$on) {
    if ($null -eq $script:Cur) { return }
    $a = $script:Cur.Root['horseData'][$key]; if ($a -isnot [System.Collections.IList]) { return }
    for ($i = 0; $i -lt $a.Count; $i++) { $a[$i] = $on }
    Set-Dirty; $script:Loading = $true; try { Show-DirtTiles } finally { $script:Loading = $false }
}
function Build-DirtCard($tab) {
    $c = New-InfoCard $tab 'Dirty spots' 700
    foreach ($g in @(@('hoofDirts', 'Hooves', 10), @('bodyDirts', 'Body', 32), @('bodyRoughFurs', 'Rough fur', 32), @('maneAndTailDirts', 'Mane and tail', 9))) {
        $fl = New-Object Windows.Forms.FlowLayoutPanel; $fl.AutoSize = $true; $fl.WrapContents = $true; $fl.MaximumSize = New-Object Drawing.Size(560, 0); $fl.BackColor = [Drawing.Color]::Transparent; Suspend-Bulk $fl
        for ($i = 0; $i -lt $g[2]; $i++) {
            $t = New-Object Windows.Forms.CheckBox; $t.Appearance = 'Button'; $t.FlatStyle = 'Flat'; $t.Size = New-Object Drawing.Size(32, 26); $t.TextAlign = 'MiddleCenter'; $t.Text = [string]($i + 1); $t.Margin = New-Object Windows.Forms.Padding(0, 2, 3, 2); $t.Cursor = 'Hand'
            $t.Font = New-Object Drawing.Font('Segoe UI', 8.5); $t.FlatAppearance.BorderSize = 1; $t.FlatAppearance.BorderColor = Get-Col 'C9C2B4'; $t.FlatAppearance.CheckedBackColor = Get-Col '9C6B3F'
            $t.Tag = @{ Key = $g[0]; Index = $i }
            $t.Add_CheckedChanged({
                    $x = $args[0]; Set-DirtTileStyle $x
                    if ($script:Loading -or $null -eq $script:Cur) { return }
                    $a = $script:Cur.Root['horseData'][$x.Tag.Key]; if ($a -is [System.Collections.IList] -and $x.Tag.Index -lt $a.Count) { $a[$x.Tag.Index] = [bool]$x.Checked; Set-Dirty }
                })
            [void]$script:DirtTiles.Add($t); $fl.Controls.Add($t)
        }
        $bAll = New-Btn 'All dirty' $false; $bAll.Tag = $g[0]; $bAll.Margin = New-Object Windows.Forms.Padding(8, 2, 0, 2); $bAll.Add_Click({ Set-DirtGroup $args[0].Tag $true })
        $bNone = New-Btn 'All clean' $false; $bNone.Tag = $g[0]; $bNone.Margin = New-Object Windows.Forms.Padding(6, 2, 0, 2); $bNone.Add_Click({ Set-DirtGroup $args[0].Tag $false })
        $fl.Controls.AddRange(@($bAll, $bNone))
        Add-Row $c $g[1] $fl $null
    }
    return $c
}

function New-TextBind($tab, [string]$label, $path, [bool]$multi) {
    $c = New-Object Windows.Forms.TextBox; $c.Dock = 'Fill'; $c.BorderStyle = 'FixedSingle'
    if ($multi) { $c.Multiline = $true; $c.Height = 80; $c.ScrollBars = 'Vertical' }
    $c.Tag = @{ Path = $path; Kind = 'text' }
    $c.Add_TextChanged({ Update-FromControl $args[0] })
    [void]$script:Binds.Add($c); Add-Row $tab $label $c $null; return $c
}
function Update-SpoilerView($c) {
    $t = $c.Tag; if (-not $t.Spoiler -or $null -eq $script:Cur) { return }
    $hide = Test-Hidden ([string]$script:Cur.Root['horseData']['uuid']) $t.Spoiler
    $c.Visible = -not $hide; $t.Pill.Visible = $hide
}
function New-IntBind($tab, [string]$label, $path, [int]$min, [int]$max, [string]$spoiler = '') {
    $c = New-Object Windows.Forms.NumericUpDown; $c.Minimum = $min; $c.Maximum = $max; $c.Width = 120
    $c.Tag = @{ Path = $path; Kind = 'int'; Spoiler = $spoiler }
    $c.Add_ValueChanged({ Update-FromControl $args[0] })
    [void]$script:Binds.Add($c)
    if ($spoiler) {
        $hp = New-Object Windows.Forms.FlowLayoutPanel; $hp.AutoSize = $true; $hp.WrapContents = $false
        $pill = New-SpoilerPill '?  click to display'; $pill.Tag = @{ Ctl = $c }
        $pill.Add_Click({ $c2 = $args[0].Tag.Ctl; Set-Revealed ([string]$script:Cur.Root['horseData']['uuid']) $c2.Tag.Spoiler; foreach ($bb in $script:Binds) { if ($bb.Tag -is [hashtable] -and $bb.Tag.Spoiler) { Update-SpoilerView $bb } } })
        $c.Tag.Pill = $pill; $c.Margin = New-Object Windows.Forms.Padding(0, 5, 8, 5); $pill.Visible = $false
        $hp.Controls.AddRange(@($c, $pill)); Add-Row $tab $label $hp $null; return $c
    }
    Add-Row $tab $label $c $null; return $c
}
function New-FloatBind($tab, [string]$label, $path) {
    $c = New-Object Windows.Forms.TrackBar; $c.Minimum = 0; $c.Maximum = 1000; $c.TickStyle = 'None'; $c.Dock = 'Fill'; $c.AutoSize = $false; $c.Height = 28
    $v = New-Object Windows.Forms.Label; $v.Text = '0.000'; $v.AutoSize = $true; $v.ForeColor = $script:Muted; $v.MinimumSize = New-Object Drawing.Size(46, 0)
    $c.Tag = @{ Path = $path; Kind = 'float'; Label = $v }
    $c.Add_ValueChanged({ Update-FromControl $args[0] })
    [void]$script:Binds.Add($c); Add-Row $tab $label $c $v; return $c
}
function New-EnumBind($tab, [string]$label, $path, [string]$kind) {
    $c = New-Object Windows.Forms.ComboBox; $c.DropDownStyle = 'DropDownList'; $c.Width = 260; $c.FlatStyle = 'Flat'
    $vals = New-Object System.Collections.ArrayList
    foreach ($d in $script:Dex[$kind].Values) { [void]$c.Items.Add($d.Sym + '  ' + $d.Name); [void]$vals.Add([int]$d.Value) }
    $dexLbl = New-Object Windows.Forms.Label; $dexLbl.AutoSize = $true; $dexLbl.MaximumSize = New-Object Drawing.Size(640, 0); $dexLbl.ForeColor = $script:Muted
    $c.Tag = @{ Path = $path; Kind = 'enum'; Dex = $kind; Vals = $vals; Base = $vals.Count; DexLabel = $dexLbl }
    $c.Add_SelectedIndexChanged({ Update-FromControl $args[0] })
    [void]$script:Binds.Add($c); Add-Row $tab $label $c $null; Add-Row $tab '' $dexLbl $null; return $c
}
function New-BoolBind($tab, [string]$label, $path) {
    $c = New-Object Windows.Forms.CheckBox; $c.AutoSize = $true; $c.Text = ''
    $c.Tag = @{ Path = $path; Kind = 'bool' }
    $c.Add_CheckedChanged({ Update-FromControl $args[0] })
    [void]$script:Binds.Add($c); Add-Row $tab $label $c $null; return $c
}

function Get-HorseName($rec) { return (Get-CleanName ([string]$rec.Root['horseData']['name'])) }
function Get-TraitString($rec) {
    $hd = $rec.Root['horseData']
    $s = (Get-DexEntry 'Gender' $hd['gender']).Sym
    $uuid = [string]$hd['uuid']; $i = 0; $anyHidden = $false
    foreach ($p in $hd['personalities']) { if (Test-Hidden $uuid "pers$i") { $anyHidden = $true } else { $s += ' ' + (Get-DexEntry 'Personality' $p['type']).Sym }; $i++ }
    if ($anyHidden) { $s += ' ?' }
    if ($hd['medicalConditions'].Count -gt 0) { $s += '  ' + [char]0x271A + $hd['medicalConditions'].Count }
    return $s
}
function Set-Dirty {
    if ($script:Cur) { $script:Cur.Dirty = $true; if ($script:Cur.FromSave -and $script:Sv.Model) { $script:Sv.Model.Dirty = $true } }
    Update-Title
    foreach ($it in $script:ListView.Items) { if ($it.Tag -eq $script:Cur) { $it.Text = (Get-HorseName $script:Cur) + ' *'; $it.SubItems[1].Text = Get-TraitString $script:Cur } }
}
function Update-DexLabel($ctl) {
    $t = $ctl.Tag
    if ($t.Kind -eq 'enum' -and $t.DexLabel -and $ctl.SelectedIndex -ge 0) { $e = Get-DexEntry $t.Dex $t.Vals[$ctl.SelectedIndex]; $t.DexLabel.Text = $e.Text; $t.DexLabel.BackColor = [Drawing.Color]::Transparent }
}
function Update-FromControl($ctl) {
    if ($script:Loading -or $null -eq $script:Cur) { return }
    try {
        $t = $ctl.Tag; $path = $t.Path
        $parent = (Get-ParentByPath $script:Cur.Root $path); $leaf = $path[$path.Count - 1]
        switch ($t.Kind) {
            'text'  { if ($path.Count -eq 2 -and $leaf -eq 'name') { $pre = [regex]::Match([string]$parent[$leaf], '^\s*(?:<[^>]*>\s*)*').Value; $parent[$leaf] = $pre + [string]$ctl.Text } else { $parent[$leaf] = [string]$ctl.Text } }
            'int'   { $parent[$leaf] = New-JInt ([int]$ctl.Value) }
            'float' { $d = $(if ($null -ne $script:ExactValue) { [double]$script:ExactValue } else { $ctl.Value / 1000.0 }); $parent[$leaf] = New-JFloat $d; $t.Label.Text = $d.ToString('0.000000', $script:Inv) }
            'enum'  { if ($ctl.SelectedIndex -ge 0) { $parent[$leaf] = New-JInt ([int]$t.Vals[$ctl.SelectedIndex]); Update-DexLabel $ctl } }
            'bool'  { $parent[$leaf] = [bool]$ctl.Checked }
        }
        Set-Dirty
        if ($leaf -in 'bodyHue', 'bodyBrightness', 'maneHue', 'maneBrightness') { Update-Swatches }
        # only the changed bit of the header: age and name never touch the trait badges, so do not rebuild them on every spin step
        if ($leaf -eq 'age') { $script:HeaderSub.Text = 'age ' + (ConvertTo-Double $parent[$leaf]) }
        elseif ($leaf -eq 'name' -and $path.Count -eq 2) { $script:HeaderName.Text = (Get-CleanName ([string]$parent[$leaf])) }
        elseif ($leaf -in 'name', 'gender', 'whereabouts') { Invoke-NoFlicker { Update-Header } }
        if ($path[0] -eq 'horseData' -and ($leaf -in 'bodyHue', 'bodyBrightness', 'maneHue', 'maneBrightness', 'age' -or $path[1] -in 'legWhites', 'headMarkings', 'tobianoStrengths', 'roanStrengths', 'appaloosaStrengths')) { Request-PicRefresh }
    } catch { $script:Status.Text = 'Could not apply change: ' + $_.Exception.Message }
}
function Set-ControlFromModel($ctl) {
    $t = $ctl.Tag
    $v = Get-ByPath $script:Cur.Root $t.Path
    if ($null -eq $v -and $t.Kind -ne 'text') { $ctl.Enabled = $false; return }
    $ctl.Enabled = $true
    switch ($t.Kind) {
        'text'  { $ctl.Text = $(if ($t.Path.Count -eq 2 -and $t.Path[1] -eq 'name') { Get-CleanName ([string]$v) } else { [string]$v }) }
        'int'   {
            $d = [decimal](ConvertTo-Double $v)
            if ($t.Path[-1] -eq 'age') {
                # a negative age is an unborn foal; it counts up by one each round, so raising it towards -1 shortens the pregnancy.
                # Only unborn foals get the minus range (and stay unborn); born horses keep 0 and up.
                $wl = $script:Loading; $script:Loading = $true
                try { $ctl.Maximum = 9999; $ctl.Minimum = $(if ($d -lt 0) { -999 } else { 0 }); $ctl.Value = [Math]::Max($ctl.Minimum, [Math]::Min($ctl.Maximum, $d)); if ($d -lt 0) { $ctl.Maximum = -1 } } finally { $script:Loading = $wl }
            } else { $ctl.Value = [Math]::Max($ctl.Minimum, [Math]::Min($ctl.Maximum, $d)) }
        }
        'float' { $d = ConvertTo-Double $v; $ctl.Value = [int][Math]::Max(0, [Math]::Min(1000, [Math]::Round($d * 1000))); $t.Label.Text = $d.ToString('0.000000', $script:Inv) }
        'enum'  {
            while ($ctl.Items.Count -gt $t.Base) { $ctl.Items.RemoveAt($ctl.Items.Count - 1); $t.Vals.RemoveAt($t.Vals.Count - 1) }
            $n = [int](ConvertTo-Double $v); $ix = $t.Vals.IndexOf($n)
            if ($ix -lt 0) { [void]$ctl.Items.Add("?  Unknown ($n)"); [void]$t.Vals.Add($n); $ix = $t.Vals.Count - 1 }
            $ctl.SelectedIndex = $ix; Update-DexLabel $ctl
        }
        'bool'  { $ctl.Checked = [bool]$v }
    }
    if ($t.Spoiler) { Update-SpoilerView $ctl }
}

# ---- game colour palettes (from the game's ValueLibrary). Hue = position along a gradient, brightness = blend between the gradient rows.
$script:StdPalText = @'
std=0.0000,0.2235,0.1490,0.1059 0.1500,0.3216,0.1765,0.0863 0.3000,0.3216,0.2196,0.1255 0.4500,0.2392,0.2078,0.1490 0.6000,0.1451,0.1333,0.1098 0.7500,0.1098,0.1098,0.1098 1.0000,0.2235,0.1490,0.1059;0.0000,0.2824,0.1882,0.1255 0.1700,0.4824,0.2431,0.1176 0.3400,0.5098,0.3373,0.1686 0.5100,0.3216,0.2745,0.1961 0.6500,0.2549,0.2196,0.2000 0.7700,0.1804,0.1804,0.1804 1.0000,0.2824,0.1882,0.1255;0.0000,0.4039,0.2627,0.1686 0.1700,0.6863,0.3373,0.1569 0.3400,0.7608,0.5098,0.2627 0.5100,0.4471,0.3765,0.2667 0.6500,0.3686,0.3333,0.3059 0.7700,0.2549,0.2549,0.2549 1.0000,0.4039,0.2627,0.1686;0.0000,0.6471,0.4196,0.2706 0.1700,0.8039,0.4706,0.2824 0.3400,0.8353,0.6588,0.3529 0.5100,0.6353,0.5529,0.4000 0.6500,0.5137,0.4627,0.4392 0.7700,0.3529,0.3529,0.3529 1.0000,0.6471,0.4196,0.2706;0.0000,0.8078,0.6314,0.5176 0.1700,0.9373,0.7451,0.5137 0.3400,1.0000,0.8902,0.6196 0.5100,0.8510,0.7569,0.5686 0.6500,0.6941,0.6471,0.6275 0.7700,0.5765,0.5765,0.5765 1.0000,0.8078,0.6314,0.5176;0.0000,0.9255,0.8588,0.8157 0.1700,0.9725,0.8784,0.7765 0.3400,0.9961,0.9882,0.9176 0.5100,0.9569,0.9255,0.8706 0.6500,0.8431,0.8235,0.8157 0.7700,0.8706,0.8706,0.8706 1.0000,0.9255,0.8588,0.8157
special=0.0000,0.1604,0.1133,0.1039 0.1600,0.1981,0.0194,0.0087 0.3300,0.3491,0.2525,0.0351 0.4500,0.2547,0.1479,0.0184 0.6600,0.1604,0.0373,0.1501 0.8300,0.0570,0.0570,0.0570 1.0000,0.1608,0.1137,0.1020;0.0000,0.2264,0.1546,0.1403 0.1600,0.3113,0.0192,0.0000 0.3300,0.5943,0.4575,0.1495 0.4500,0.4623,0.2770,0.0552 0.6600,0.1792,0.0000,0.1643 0.8300,0.1509,0.1509,0.1509 1.0000,0.2275,0.1529,0.1412;0.0000,0.3294,0.2314,0.2118 0.1600,0.4588,0.0667,0.0431 0.3300,0.9294,0.7412,0.3176 0.4500,0.7294,0.5098,0.2471 0.6600,0.3569,0.0745,0.3333 0.8300,0.2516,0.2516,0.2516 1.0000,0.3294,0.2314,0.2118;0.0000,0.5189,0.3992,0.3753 0.1600,0.6275,0.3137,0.2706 0.3300,0.9647,0.8745,0.4510 0.4500,0.8208,0.6235,0.3768 0.6600,0.3490,0.2510,0.3333 0.8300,0.3082,0.3082,0.3082 1.0000,0.5176,0.4000,0.3765;0.0000,0.6887,0.6165,0.6021 0.1600,0.6314,0.3961,0.3490 0.3300,0.9765,0.9059,0.6039 0.4500,0.9151,0.7661,0.5583 0.6600,0.5333,0.4039,0.4078 0.8300,0.5157,0.5157,0.5157 1.0000,0.6902,0.6157,0.6039;0.0000,0.8302,0.7941,0.7884 0.1600,0.8585,0.6621,0.6209 0.3300,1.0000,0.9690,0.8365 0.4500,0.9151,0.8166,0.6791 0.6600,0.7170,0.5930,0.5967 0.8300,0.7170,0.7170,0.7170 1.0000,0.8314,0.7922,0.7882
rainbow=0.0000,0.1490,0.0298,0.1176 0.1666,0.1490,0.0298,0.0298 0.3333,0.1490,0.1067,0.0149 0.5000,0.0549,0.1490,0.0298 0.6666,0.0298,0.1490,0.1427 0.8333,0.0298,0.0329,0.1490 1.0000,0.1490,0.0298,0.1176;0.0000,0.2980,0.0596,0.2384 0.1666,0.2980,0.0596,0.0596 0.3333,0.2980,0.2098,0.0298 0.5000,0.1098,0.2980,0.0596 0.6666,0.0596,0.2980,0.2855 0.8333,0.0596,0.0627,0.2980 1.0000,0.2980,0.0596,0.2384;0.0000,0.5020,0.1506,0.4114 0.1666,0.5020,0.1506,0.1506 0.3333,0.5020,0.3586,0.0753 0.5000,0.2247,0.5020,0.1506 0.6666,0.1506,0.5020,0.4827 0.8333,0.1506,0.1561,0.5020 1.0000,0.5020,0.1506,0.4114;0.0000,0.7490,0.2996,0.6330 0.1666,0.7490,0.2996,0.2996 0.3333,0.7490,0.5892,0.2622 0.5000,0.3975,0.7490,0.2996 0.6666,0.2996,0.7490,0.7273 0.8333,0.2996,0.3069,0.7490 1.0000,0.7490,0.2996,0.6330;0.0000,0.9000,0.5393,0.8070 0.1666,0.9000,0.5393,0.5393 0.3333,0.9500,0.8244,0.5700 0.5000,0.6174,0.9000,0.5393 0.6666,0.5393,0.9000,0.8777 0.8333,0.5393,0.5839,0.9000 1.0000,0.9000,0.5393,0.8070;0.0039,0.9000,0.7200,0.8541 0.1666,1.0000,0.8000,0.8000 0.3333,1.0000,0.9339,0.8000 0.5000,0.7588,0.9000,0.7200 0.6666,0.7200,0.9000,0.8894 0.8333,0.7200,0.7412,0.9000 1.0000,0.9000,0.7200,0.8541
'@
function ConvertTo-PalGrads([string]$spec) {
    $list = New-Object System.Collections.ArrayList
    foreach ($g in $spec.Split(';')) {
        $keys = @($g.Trim().Split(' ') | Where-Object { $_ })
        $n = $keys.Count; $T = New-Object 'double[]' $n; $C = New-Object 'double[][]' $n
        for ($i = 0; $i -lt $n; $i++) {
            $p = $keys[$i].Split(','); $T[$i] = [double]::Parse($p[0], $script:Inv)
            $C[$i] = [double[]]@([double]::Parse($p[1], $script:Inv), [double]::Parse($p[2], $script:Inv), [double]::Parse($p[3], $script:Inv))
        }
        [void]$list.Add(@{ T = $T; C = $C })
    }
    return , $list.ToArray()
}
$script:StdPals = @{}
foreach ($pl in ($script:StdPalText -split "`r?`n")) { if ($pl -match '^(\w+)=(.+)$') { $script:StdPals[$Matches[1]] = ConvertTo-PalGrads $Matches[2] } }
$script:PalMode = 'auto'; $script:PalTarget = 'body'; $script:CustPalCache = $null; $script:PalBmp = $null; $script:PalBmpFor = $null
function Get-CustomPalette {
    if ($null -eq $script:Sv -or $null -eq $script:Sv.Model) { return $null }
    $root = $script:Sv.Model.Root
    if ($script:CustPalCache -and [object]::ReferenceEquals($script:CustPalCache.Root, $root)) { return $script:CustPalCache.Grads }
    $res = $null
    try {
        $gs = $root['saveGameSettings']['customHorseHuesAndBrighnesses']
        if ($gs -and $gs.Count -ge 1) {
            $list = New-Object System.Collections.ArrayList
            foreach ($g in $gs) {
                $n = [int](ConvertTo-Double $g['m_NumColorKeys']); $T = New-Object 'double[]' $n; $C = New-Object 'double[][]' $n
                for ($i = 0; $i -lt $n; $i++) {
                    $k = $g["key$i"]; $C[$i] = [double[]]@((ConvertTo-Double $k['r']), (ConvertTo-Double $k['g']), (ConvertTo-Double $k['b']))
                    $T[$i] = (ConvertTo-Double $g["ctime$i"]) / 65535.0
                }
                [void]$list.Add(@{ T = $T; C = $C })
            }
            $res = $list.ToArray()
        }
    } catch { $res = $null }
    $script:CustPalCache = @{ Root = $root; Grads = $res }
    return $res
}
function Test-CustomOn {
    if ($null -eq $script:Sv -or $null -eq $script:Sv.Model) { return $false }
    try { return [bool]$script:Sv.Model.Root['saveGameSettings']['useCustomHorseColors'] } catch { return $false }
}
function Get-PalSet([string]$mode) {
    # returns @{ Key; Grads; Note }
    if ($mode -eq 'auto') { $mode = $(if ((Test-CustomOn) -and (Get-CustomPalette)) { 'custom' } else { 'std' }) }
    if ($mode -eq 'custom') {
        $cg = Get-CustomPalette
        if ($cg) { return @{ Key = 'custom'; Grads = $cg; Note = 'Using the custom palette stored in the savestate.' } }
        return @{ Key = 'std'; Grads = $script:StdPals['std']; Note = 'No savestate open, so the standard palette is shown instead of the custom one.' }
    }
    $note = switch ($mode) { 'special' { 'Using the special palette.' } 'rainbow' { 'Using the rainbow palette.' } default { 'Using the standard palette.' } }
    $g = $script:StdPals[$mode]; if (-not $g) { $g = $script:StdPals['std']; $mode = 'std' }
    return @{ Key = $mode; Grads = $g; Note = $note }
}
function Get-GradRGB($g, [double]$pos) {
    $T = $g.T; $C = $g.C; $n = $T.Length
    if ($pos -le $T[0]) { return $C[0] }
    if ($pos -ge $T[$n - 1]) { return $C[$n - 1] }
    $i = 0; while ($i -lt $n - 2 -and $pos -gt $T[$i + 1]) { $i++ }
    $d = $T[$i + 1] - $T[$i]; if ($d -le 0) { return $C[$i] }
    $f = ($pos - $T[$i]) / $d; $a = $C[$i]; $b = $C[$i + 1]
    return [double[]]@(($a[0] + ($b[0] - $a[0]) * $f), ($a[1] + ($b[1] - $a[1]) * $f), ($a[2] + ($b[2] - $a[2]) * $f))
}
function Get-PalRGB($grads, [double]$hue, [double]$bright) {
    $n = $grads.Count; $hue = [Math]::Max(0.0, [Math]::Min(1.0, $hue)); $bright = [Math]::Max(0.0, [Math]::Min(1.0, $bright))
    $x = $bright * ($n - 1); $a = [int][Math]::Floor($x); $b = [Math]::Min($a + 1, $n - 1); $f = $x - $a
    $c1 = Get-GradRGB $grads[$a] $hue
    if ($f -lt 1e-6 -or $a -eq $b) { return $c1 }
    $c2 = Get-GradRGB $grads[$b] $hue
    return [double[]]@(($c1[0] + ($c2[0] - $c1[0]) * $f), ($c1[1] + ($c2[1] - $c1[1]) * $f), ($c1[2] + ($c2[2] - $c1[2]) * $f))
}
function ConvertTo-PalColor([double[]]$rgb) {
    $o = New-Object 'int[]' 3
    for ($k = 0; $k -lt 3; $k++) { $v = $rgb[$k]; if ($v -lt 0) { $v = 0 } elseif ($v -gt 1) { $v = 1 }; $o[$k] = [int][Math]::Round($v * 255) }
    return [Drawing.Color]::FromArgb($o[0], $o[1], $o[2])
}
function Get-PalDrawColor([double]$hue, [double]$bright) { $s = Get-PalSet $script:PalMode; return ConvertTo-PalColor (Get-PalRGB $s.Grads $hue $bright) }
function Get-PalBitmap($grads) {
    if ($script:PalBmp -and [object]::ReferenceEquals($script:PalBmpFor, $grads)) { return $script:PalBmp }
    $w = 200; $h = 100; $n = $grads.Count
    $cols = New-Object 'double[][][]' $n
    for ($g = 0; $g -lt $n; $g++) { $cols[$g] = New-Object 'double[][]' $w; for ($x = 0; $x -lt $w; $x++) { $cols[$g][$x] = Get-GradRGB $grads[$g] ($x / ($w - 1.0)) } }
    $bmp = New-Object Drawing.Bitmap($w, $h, [Drawing.Imaging.PixelFormat]::Format24bppRgb)
    $data = $bmp.LockBits((New-Object Drawing.Rectangle(0, 0, $w, $h)), [Drawing.Imaging.ImageLockMode]::WriteOnly, [Drawing.Imaging.PixelFormat]::Format24bppRgb)
    $stride = $data.Stride; $buf = New-Object byte[] ($stride * $h)
    for ($y = 0; $y -lt $h; $y++) {
        $xx = ($y / ($h - 1.0)) * ($n - 1); $a = [int][Math]::Floor($xx); $b = [Math]::Min($a + 1, $n - 1); $f = $xx - $a
        $ra = $cols[$a]; $rb = $cols[$b]; $o = $y * $stride
        for ($x = 0; $x -lt $w; $x++) {
            $p = $ra[$x]; $q = $rb[$x]
            for ($k = 0; $k -lt 3; $k++) { $v = $p[$k] + ($q[$k] - $p[$k]) * $f; if ($v -lt 0) { $v = 0 } elseif ($v -gt 1) { $v = 1 }; $buf[$o + $x * 3 + (2 - $k)] = [byte][Math]::Round($v * 255) }
        }
    }
    [Runtime.InteropServices.Marshal]::Copy($buf, 0, $data.Scan0, $buf.Length); $bmp.UnlockBits($data)
    if ($script:PalBmp) { $script:PalBmp.Dispose() }
    $script:PalBmp = $bmp; $script:PalBmpFor = $grads
    return $bmp
}
function Find-PalMatch($grads, [double[]]$rgb) {
    $best = 1e9; $bh = 0.0; $bb = 0.0
    for ($yi = 0; $yi -le 24; $yi++) { for ($xi = 0; $xi -le 40; $xi++) {
            $c = Get-PalRGB $grads ($xi / 40.0) ($yi / 24.0); $d = ($c[0] - $rgb[0]) * ($c[0] - $rgb[0]) + ($c[1] - $rgb[1]) * ($c[1] - $rgb[1]) + ($c[2] - $rgb[2]) * ($c[2] - $rgb[2])
            if ($d -lt $best) { $best = $d; $bh = $xi / 40.0; $bb = $yi / 24.0 } } }
    $ch = $bh; $cb = $bb
    for ($dh = -5; $dh -le 5; $dh++) { for ($db = -4; $db -le 4; $db++) {
            $hh = $ch + $dh * 0.005; $bq = $cb + $db * 0.01; if ($hh -lt 0 -or $hh -gt 1 -or $bq -lt 0 -or $bq -gt 1) { continue }
            $c = Get-PalRGB $grads $hh $bq; $d = ($c[0] - $rgb[0]) * ($c[0] - $rgb[0]) + ($c[1] - $rgb[1]) * ($c[1] - $rgb[1]) + ($c[2] - $rgb[2]) * ($c[2] - $rgb[2])
            if ($d -lt $best) { $best = $d; $bh = $hh; $bb = $bq } } }
    return @{ Hue = $bh; Bright = $bb; Err = [Math]::Sqrt($best / 3.0) }
}
function Set-PalValues([string]$which, [double]$h, [double]$b) {
    if ($which -eq 'body') { $th = $script:TbBodyHue; $tb = $script:TbBodyBr } else { $th = $script:TbManeHue; $tb = $script:TbManeBr }
    $th.Value = [int][Math]::Max(0, [Math]::Min(1000, [Math]::Round($h * 1000))); $tb.Value = [int][Math]::Max(0, [Math]::Min(1000, [Math]::Round($b * 1000)))
}
function Convert-HorsePalette([string]$fromKey) {
    if ($null -eq $script:Cur) { return }
    $src = Get-PalSet $fromKey; $dst = Get-PalSet $script:PalMode
    if ([object]::ReferenceEquals($src.Grads, $dst.Grads)) { $script:Status.Text = 'Source and target palette are the same, nothing to convert.'; return }
    $hd = $script:Cur.Root['horseData']; $errs = @()
    foreach ($w in 'body', 'mane') {
        $rgb = Get-PalRGB $src.Grads (ConvertTo-Double $hd[$w + 'Hue']) (ConvertTo-Double $hd[$w + 'Brightness'])
        $m = Find-PalMatch $dst.Grads $rgb; $errs += $m.Err; Set-PalValues $w $m.Hue $m.Bright
    }
    $script:Status.Text = ('Colours converted to the shown palette (closest match, difference body {0:0.0}%, mane {1:0.0}%).' -f ($errs[0] * 100), ($errs[1] * 100))
    Update-PalPicker
}
function Update-PalPicker {
    if ($null -eq $script:PalBox) { return }
    $s = Get-PalSet $script:PalMode
    if ($script:PalNote) { $script:PalNote.Text = (Get-Tr $s.Note) + '  ' + (Get-Tr 'Click or drag in the picture: left to right is the hue, top to bottom is the brightness.') }
    $script:PalBox.Invalidate()
}
$script:PalKeys = @('auto', 'std', 'custom', 'special', 'rainbow')
$script:PalNames = @{ auto = 'Auto (follows the savestate setting)'; std = 'Standard palette'; custom = 'Custom palette (from the savestate)'; special = 'Special palette'; rainbow = 'Rainbow palette' }
function ConvertFrom-Hsv([double]$h, [double]$s, [double]$v) {
    $h = (($h % 1) + 1) % 1 * 6; $i = [int][Math]::Floor($h); $f = $h - $i
    $p = $v * (1 - $s); $q = $v * (1 - $s * $f); $t = $v * (1 - $s * (1 - $f))
    switch ($i % 6) { 0 { $r, $g, $b = $v, $t, $p } 1 { $r, $g, $b = $q, $v, $p } 2 { $r, $g, $b = $p, $v, $t } 3 { $r, $g, $b = $p, $q, $v } 4 { $r, $g, $b = $t, $p, $v } default { $r, $g, $b = $v, $p, $q } }
    return [Drawing.Color]::FromArgb([int]($r * 255), [int]($g * 255), [int]($b * 255))
}
function Update-Swatches {
    if ($null -eq $script:Cur) { return }
    $hd = $script:Cur.Root['horseData']
    try {
        $script:SwBody.BackColor = Get-PalDrawColor (ConvertTo-Double $hd['bodyHue']) (ConvertTo-Double $hd['bodyBrightness'])
        $script:SwMane.BackColor = Get-PalDrawColor (ConvertTo-Double $hd['maneHue']) (ConvertTo-Double $hd['maneBrightness'])
        Update-PalPicker
    } catch {}
}
# =============================================================== horse picture (png) generator ====
# Re-draws the 800x600 horse portrait from the horse data. Needs the optional art pack HorsePngPack.hpk,
# which is built from your own copy of the game (see tools\render\buildpack.py) and is never part of the download.
$script:HpCs = @'
using System;
using System.Drawing;
using System.Drawing.Imaging;
using System.IO;
using System.IO.Compression;
using System.Runtime.InteropServices;
public static class HorsePng {
    class Item { public int Kind, Param, N; public int[] Idx; public byte[][] Ch; }
    static Item[][] Sets; static float[] Pts;
    const int W = 800, H = 600;
    static double Sm(double e0, double e1, double x) { double t = (x - e0) / (e1 - e0 + 1e-9); if (t < 0) t = 0; if (t > 1) t = 1; return t * t * (3 - 2 * t); }
    // measured against the game's own pictures: nothing shows below 1 - value, then each layer fades in over its own width w
    static double Edge(double m, double s, double w) { if (s <= 0) return 0; return Sm(1 - s, 1 - s + w, m); }
    static double Cl(double x) { return x < 0 ? 0 : (x > 1 ? 1 : x); }
    public static string Load(string path) {
        try {
            using (var fs = File.OpenRead(path)) using (var gz = new GZipStream(fs, CompressionMode.Decompress)) using (var br = new BinaryReader(gz)) {
                var magic = new string(br.ReadChars(4)); if (magic != "HHP1") return "not a horse picture pack";
                var pts = new float[24]; for (int i = 0; i < 24; i++) pts[i] = br.ReadSingle();
                var sets = new Item[2][];
                for (int s = 0; s < 2; s++) {
                    int cnt = br.ReadInt32(); if (cnt < 0 || cnt > 64) return "damaged pack";
                    sets[s] = new Item[cnt];
                    for (int k = 0; k < cnt; k++) {
                        var it = new Item(); it.Kind = br.ReadByte(); it.Param = br.ReadByte(); it.N = br.ReadInt32();
                        if (it.N < 0 || it.N > W * H) return "damaged pack";
                        it.Idx = new int[it.N]; var raw = br.ReadBytes(it.N * 4); Buffer.BlockCopy(raw, 0, it.Idx, 0, raw.Length);
                        int nch = it.Kind == 0 ? 4 : it.Kind == 1 ? (it.Param == 0 ? 5 : 4) : it.Kind == 2 ? 19 : it.Kind == 3 ? 2 : 1;
                        it.Ch = new byte[nch][]; for (int c = 0; c < nch; c++) { it.Ch[c] = br.ReadBytes(it.N); if (it.Ch[c].Length != it.N) return "damaged pack"; }
                        sets[s][k] = it;
                    }
                }
                Pts = pts; Sets = sets;
            }
            return null;
        } catch (Exception e) { return e.Message; }
    }
    public static bool Ready { get { return Sets != null; } }
    // p: 0-2 body rgb, 3-5 mane rgb, 6-9 legWhites, 10-12 tobiano, 13-15 roan, 16-18 appaloosa, 19-21 headMarkings, 22 bodyBrightness, 23 maneBrightness
    public static byte[] Render(int set, double[] p) {
        var items = Sets[set];
        var cr = new float[W * H]; var cg = new float[W * H]; var cb = new float[W * H]; var ca = new float[W * H];
        double[] WHITE = { 250 / 255.0, 234 / 255.0, 226 / 255.0 };
        double[] NOSE = { 64 / 255.0, 63 / 255.0, 63 / 255.0 };
        double[] HLIGHT = { 187 / 255.0, 157 / 255.0, 122 / 255.0 }, HDARK = { 72 / 255.0, 69 / 255.0, 67 / 255.0 };
        double tfac = 1 - 0.5 * Sm(-0.03, 0.12, p[23] - p[22]);
        bool anyRoan = p[13] > 0 || p[14] > 0 || p[15] > 0, anyApp = p[16] > 0 || p[17] > 0 || p[18] > 0, anyTob = p[10] > 0 || p[11] > 0 || p[12] > 0;
        bool[] whiteZone = new bool[9];
        if (anyTob) for (int k = 1; k <= 8; k++) { bool patch = false; for (int c = 0; c < 3; c++) if (Pts[(k - 1) * 3 + c] > p[10 + c]) patch = true; whiteZone[k] = !patch; }
        foreach (var it in items) {
            for (int i = 0; i < it.N; i++) {
                double r, g, b, a;
                var ch = it.Ch;
                if (it.Kind == 0) { r = ch[0][i] / 255.0; g = ch[1][i] / 255.0; b = ch[2][i] / 255.0; a = ch[3][i] / 255.0; }
                else if (it.Kind == 1) {
                    double mr = p[3], mg = p[4], mb = p[5];
                    if (it.Param == 0 && anyTob) { int lv = ch[4][i]; if (lv >= 1 && lv <= 8 && whiteZone[lv]) { mr = WHITE[0]; mg = WHITE[1]; mb = WHITE[2]; } }
                    r = Cl(mr * ch[0][i] / 128.0); g = Cl(mg * ch[1][i] / 128.0); b = Cl(mb * ch[2][i] / 128.0); a = ch[3][i] / 255.0;
                }
                else if (it.Kind == 4) { bool lt = p[6 + it.Param] > 0; var c = lt ? HLIGHT : HDARK; r = c[0]; g = c[1]; b = c[2]; a = ch[0][i] / 255.0; }
                else if (it.Kind == 3) { double sh = ch[1][i] / 128.0; r = Cl(NOSE[0] * sh); g = Cl(NOSE[1] * sh); b = Cl(NOSE[2] * sh); a = ch[0][i] / 255.0; }
                else {
                    a = ch[0][i] / 255.0;
                    double v = (ch[1][i] | (ch[2][i] << 8)) / 65535.0;
                    double t = (1 - Sm(0.27, 0.395, v)) * tfac;
                    r = p[0] * (1 - t) + p[3] * t; g = p[1] * (1 - t) + p[4] * t; b = p[2] * (1 - t) + p[5] * t;
                    if (anyRoan) {
                        double f = 0;
                        if (p[14] > 0) f = Math.Max(f, Sm(1 - p[14], 1 - p[14] + 0.3, ch[15][i] / 255.0));
                        f *= 1 - Edge(ch[14][i] / 255.0, p[13], 0.04);   // fine flecks are holes cut out of the wash
                        f *= 0.31; r = r * (1 - f) + WHITE[0] * f; g = g * (1 - f) + WHITE[1] * f; b = b * (1 - f) + WHITE[2] * f;
                    }
                    double w = 0;
                    if (it.Param == 0) w = Edge(ch[6][i] / 255.0, p[6], 0.02);
                    else if (it.Param == 1) w = Edge(ch[5][i] / 255.0, p[8], 0.02);
                    else if (it.Param == 2) w = Math.Max(Edge(ch[6][i] / 255.0, p[7], 0.02), Edge(ch[5][i] / 255.0, p[9], 0.02));
                    for (int c = 0; c < 3; c++) w = Math.Max(w, Edge(ch[8 + c][i] / 255.0, p[19 + c], 0.1));
                    if (anyApp) {
                        double blanket = Edge(ch[17][i] / 255.0, p[17], 0.07), spots = Edge(ch[16][i] / 255.0, p[16], 0.07), dots = Edge(ch[18][i] / 255.0, p[18], 0.22);
                        w = Math.Max(w, Math.Max(blanket, dots) * (1 - spots));   // blanket spots cut holes through blanket and leopard dots
                    }
                    if (it.Param == 2 && anyTob) {
                        double patch = 0; for (int c = 0; c < 3; c++) patch = Math.Max(patch, Sm(p[10 + c], p[10 + c] + 0.01, ch[11 + c][i] / 255.0));
                        w = Math.Max(w, 1 - patch);
                    }
                    r = r * (1 - w) + WHITE[0] * w; g = g * (1 - w) + WHITE[1] * w; b = b * (1 - w) + WHITE[2] * w;
                    double shade = ch[3][i] / 128.0; r = Cl(r * shade); g = Cl(g * shade); b = Cl(b * shade);
                }
                if (a <= 0) continue;
                int px = it.Idx[i]; float ia = 1 - (float)a;
                cr[px] = (float)(r * a) + cr[px] * ia; cg[px] = (float)(g * a) + cg[px] * ia; cb[px] = (float)(b * a) + cb[px] * ia; ca[px] = (float)a + ca[px] * ia;
            }
        }
        var outb = new byte[W * H * 4];
        for (int i = 0; i < W * H; i++) {
            float a = ca[i]; if (a <= 0.002f) continue;
            outb[i * 4 + 0] = (byte)Math.Round(Cl(cb[i] / a) * 255); outb[i * 4 + 1] = (byte)Math.Round(Cl(cg[i] / a) * 255); outb[i * 4 + 2] = (byte)Math.Round(Cl(cr[i] / a) * 255); outb[i * 4 + 3] = (byte)Math.Round(Cl(a) * 255);
        }
        return outb;
    }
    public static Bitmap ToBitmap(byte[] bgra) {
        var bmp = new Bitmap(W, H, PixelFormat.Format32bppArgb);
        var bd = bmp.LockBits(new Rectangle(0, 0, W, H), ImageLockMode.WriteOnly, PixelFormat.Format32bppArgb);
        Marshal.Copy(bgra, 0, bd.Scan0, bgra.Length); bmp.UnlockBits(bd); return bmp;
    }
}
'@
$script:HpState = 'unknown'; $script:HpErr = ''
function Get-HorsePackPath {
    $names = @('HorsePngPack.hpk')
    $dirs = @($script:AppDir, (Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'Hufschmied'), (Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'Hufschmied')) | Where-Object { $_ }
    foreach ($d in $dirs) { foreach ($n in $names) { $p = Join-Path $d $n; if (Test-Path -LiteralPath $p) { return $p } } }
    return $null
}
function Test-HorsePngAvailable {
    if ($script:HpState -eq 'ready') { return $true }
    if ($script:HpState -eq 'missing' -and -not (Get-HorsePackPath)) { return $false }
    $p = Get-HorsePackPath
    if (-not $p) { $script:HpState = 'missing'; $script:HpErr = 'The horse picture pack (HorsePngPack.hpk) was not found next to Hufschmied.'; return $false }
    try {
        if (-not ('HorsePng' -as [type])) { Import-NativeCode $script:HpCs @('System.Drawing') 'HorsePng' }
        $e = [HorsePng]::Load($p)
        if ($e) { $script:HpState = 'missing'; $script:HpErr = "Could not read the horse picture pack: $e"; return $false }
        $script:HpState = 'ready'; return $true
    } catch { $script:HpState = 'missing'; $script:HpErr = 'Horse pictures are not available: ' + $_.Exception.Message; return $false }
}
function Get-LooksSig($hd) {
    $v = New-Object System.Collections.ArrayList
    foreach ($k in 'bodyHue', 'bodyBrightness', 'maneHue', 'maneBrightness') { [void]$v.Add([string]$hd[$k]) }
    foreach ($g in @(@('legWhites', 'x', 'y', 'z', 'w'), @('headMarkings', 'x', 'y', 'z'), @('tobianoStrengths', 'x', 'y', 'z'), @('roanStrengths', 'x', 'y', 'z'), @('appaloosaStrengths', 'x', 'y', 'z'))) {
        $o = $hd[$g[0]]; foreach ($a in $g[1..($g.Count - 1)]) { [void]$v.Add($(if ($o -is [System.Collections.IDictionary]) { [string]$o[$a] } else { '' })) }
    }
    [void]$v.Add([string]$hd['age'] + $(if ((Test-HorseFoal $hd)) { 'F' } else { 'A' }))
    return ($v -join '|')
}
function Test-HorseFoal($hd) { try { return ((ConvertTo-Double $hd['age']) -le 12) } catch { return $false } }
function Get-HorseRenderParams($hd) {
    $s = Get-PalSet $script:PalMode
    $b = Get-PalRGB $s.Grads (ConvertTo-Double $hd['bodyHue']) (ConvertTo-Double $hd['bodyBrightness'])
    $m = Get-PalRGB $s.Grads (ConvertTo-Double $hd['maneHue']) (ConvertTo-Double $hd['maneBrightness'])
    $p = New-Object 'double[]' 24
    for ($i = 0; $i -lt 3; $i++) { $p[$i] = [Math]::Max(0.0, [Math]::Min(1.0, $b[$i])); $p[3 + $i] = [Math]::Max(0.0, [Math]::Min(1.0, $m[$i])) }
    $i = 6
    foreach ($g in @(@('legWhites', 'x', 'y', 'z', 'w'), @('tobianoStrengths', 'x', 'y', 'z'), @('roanStrengths', 'x', 'y', 'z'), @('appaloosaStrengths', 'x', 'y', 'z'), @('headMarkings', 'x', 'y', 'z'))) {
        $o = $hd[$g[0]]
        foreach ($a in $g[1..($g.Count - 1)]) { $p[$i] = $(if ($o -is [System.Collections.IDictionary] -and $o.Contains($a)) { ConvertTo-Double $o[$a] } else { 0.0 }); $i++ }
    }
    $p[22] = ConvertTo-Double $hd['bodyBrightness']; $p[23] = ConvertTo-Double $hd['maneBrightness']
    return $p
}
function New-HorsePngBitmap($hd) {
    if (-not (Test-HorsePngAvailable)) { return $null }
    $p = Get-HorseRenderParams $hd
    $bytes = [HorsePng]::Render($(if (Test-HorseFoal $hd) { 1 } else { 0 }), $p)
    return [HorsePng]::ToBitmap($bytes)
}
function Save-HorsePng($hd, [string]$path) {
    $bmp = New-HorsePngBitmap $hd; if ($null -eq $bmp) { return $false }
    try { $tmp = $path + '.tmp'; $bmp.Save($tmp, [Drawing.Imaging.ImageFormat]::Png); [IO.File]::Copy($tmp, $path, $true); Remove-Item -LiteralPath $tmp -Force } finally { $bmp.Dispose() }
    return $true
}
function Update-HorsePngFor($rec, [bool]$force) {
    # redraws <id>.png next to the horse file when the picture is missing or the looks changed. returns same | none | nopack | made
    $hd = $rec.Root['horseData']; $sig = Get-LooksSig $hd
    if (-not $force -and $rec.Png -and $sig -eq $rec.LooksSig) { return 'same' }
    if (-not $rec.Path) { return 'none' }
    if (-not (Test-HorsePngAvailable)) { return 'nopack' }
    $png = [IO.Path]::ChangeExtension($rec.Path, '.png')
    if (Test-Path -LiteralPath $png) { Backup-File $png }
    [void](Save-HorsePng $hd $png); $rec.Png = $png; $rec.LooksSig = $sig
    try {
        if ($script:ImgList) {
            $th = Get-Thumb $png 52
            if ($th) { $key = [IO.Path]::GetFileNameWithoutExtension($png); $ix = $script:ImgList.Images.IndexOfKey($key); if ($ix -ge 0) { $script:ImgList.Images[$ix] = $th } else { $script:ImgList.Images.Add($key, $th) }; $rec.ThumbKey = $key }
        }
        if ($script:Pic -and [object]::ReferenceEquals($script:Cur, $rec)) { Show-Image $rec }
    } catch {}
    return 'made'
}
function Get-ExportPng($r) {
    # the picture to put into an export: the horse's own png, or one drawn from the horse data when it has none
    if ($r.Png) { return $r.Png }
    if (-not (Test-HorsePngAvailable)) { return $null }
    $hd = $r.Root['horseData']; $id = [string]$hd['uuid']
    if ($id -notmatch '^[0-9a-fA-F-]{36}$') { return $null }
    $dir = Join-Path ([IO.Path]::GetTempPath()) 'Hufschmied-gen'; [void](New-Item -ItemType Directory -Force -Path $dir)
    $p = Join-Path $dir ($id + '.png'); [void](Save-HorsePng $hd $p); return $p
}
# =============================================================== horse generator ====
$script:GenNamesF = @('Willow', 'Juniper', 'Marigold', 'Clover', 'Hazel', 'Saffron', 'Poppy', 'Tilly', 'Odette', 'Maple', 'Ember', 'Briar', 'Nutmeg', 'Pippa', 'Linnea', 'Rosalind', 'Primrose', 'Calla', 'Dahlia', 'Fern', 'Ginger', 'Honey', 'Ivy', 'Jasmine', 'Kestrel', 'Lark', 'Mabel', 'Nettle', 'Olive', 'Pearl', 'Quill', 'Rue', 'Sorrel', 'Thistle', 'Una', 'Violet', 'Wren', 'Yarrow', 'Zinnia', 'Bluebell', 'Cinnamon', 'Daisy', 'Elderberry', 'Freya', 'Goldie', 'Heather')
$script:GenNamesM = @('Barley', 'Cedar', 'Duke', 'Egon', 'Finnick', 'Gustav', 'Hobbes', 'Indigo', 'Jasper', 'Kodiak', 'Lucky', 'Merlin', 'Norbert', 'Oberon', 'Pepper', 'Quincy', 'Rufus', 'Sterling', 'Tobias', 'Ulysses', 'Victor', 'Walnut', 'Xavier', 'Yoshi', 'Zephyr', 'Bramble', 'Chester', 'Dobbin', 'Ezra', 'Fitz', 'Grover', 'Hector', 'Ivo', 'Juno', 'Knox', 'Leopold', 'Moss', 'Nero', 'Otis', 'Pip', 'Rowan', 'Sage', 'Thor', 'Wilbur')
function Get-RandomHorseName($rnd, [int]$gender) {
    $pool = $(if ($gender -eq 0) { $script:GenNamesF } else { $script:GenNamesM })
    return [string]$pool[$rnd.Next(0, $pool.Count)]
}
function New-RandomPersonalities($rnd) {
    $pl = New-Object System.Collections.ArrayList
    foreach ($t in @(0..13 | Sort-Object { $rnd.Next() } | Select-Object -First ($rnd.Next(1, 3)))) { [void]$pl.Add([ordered]@{ type = (New-JInt $t); discovered = $false; newlyDiscovered = $false }) }
    return , $pl
}
function New-GeneratedHorse($opt) {
    # builds a complete horse (the same fields a real horse file has). opt: Gender (-1 random), Age, Name, Potential (random|low|good|high), Rnd, Look
    $rnd = $(if ($opt.Rnd) { $opt.Rnd } else { New-Object Random })
    $ri = { param([int]$a, [int]$b) $rnd.Next($a, $b + 1) }
    $gender = $(if ($null -ne $opt.Gender -and [int]$opt.Gender -ge 0) { [int]$opt.Gender } else { $r = $rnd.NextDouble(); $(if ($r -lt 0.45) { 0 } elseif ($r -lt 0.85) { 1 } else { 2 }) })
    $age = $(if ($null -ne $opt.Age) { [int]$opt.Age } else { 60 })
    $name = $(if ($opt.Name) { [string]$opt.Name } else { Get-RandomHorseName $rnd $gender })
    switch ([string]$opt.Potential) { 'low' { $pot = & $ri 25 50 } 'good' { $pot = & $ri 55 80 } 'high' { $pot = & $ri 80 100 } default { $pot = & $ri 25 100 } }
    $epot = [Math]::Max(10, [Math]::Min(100, $pot + (& $ri -12 12)))
    $look = $(if ($opt.Look) { $opt.Look } else { New-RandomLookValues $rnd })
    $ints = { param($n) $l = New-Object System.Collections.ArrayList; for ($i = 0; $i -lt $n; $i++) { [void]$l.Add($false) }; , $l }
    $hd = [ordered]@{}
    $hd['uuid'] = [Guid]::NewGuid().ToString()
    $hd['stableGroup'] = New-JInt -1
    $hd['gender'] = New-JInt $gender
    $hd['name'] = $name
    $hd['age'] = New-JInt $age
    $hd['addedInRound'] = New-JInt 0
    $hd['removedInRound'] = New-JInt -1
    $hd['whereabouts'] = New-JInt 0
    $hd['uuidFather'] = ''; $hd['uuidMother'] = ''
    $hd['uuidOffsprings'] = New-Object System.Collections.ArrayList
    $hd['freshSemenPerDay'] = New-JInt (& $ri 4 6)
    $hd['frozenSemenRatio'] = New-JFloat ($rnd.NextDouble())
    Set-LookValues $hd $look
    $hd['notifyLooksLikeMom'] = $false
    $hd['itchySpot'] = New-JInt (& $ri 0 6)
    $hd['scritchesAmountToday'] = New-JInt 0
    $hd['treatsAmountToday'] = New-JInt 0
    $hd['personalities'] = New-RandomPersonalities $rnd
    $hd['personalitiesTested'] = $false
    $hd['trust'] = New-JInt (& $ri 15 40)
    $sx = [Math]::Max(0, $pot - (& $ri 0 6)); $hd['strengthPotential'] = New-JInt $pot
    $hd['strengthPotentialRange'] = [ordered]@{ x = (New-JInt $sx); y = (New-JInt ([Math]::Min(100, $sx + 6))) }
    $st = & $ri 10 ([Math]::Max(10, [Math]::Min($pot, 35)))
    $hd['strength'] = New-JInt $st; $hd['strengthLastRound'] = New-JInt $st
    $ex = [Math]::Max(0, $epot - (& $ri 0 6)); $hd['endurancePotential'] = New-JInt $epot
    $hd['endurancePotentialRange'] = [ordered]@{ x = (New-JInt $ex); y = (New-JInt ([Math]::Min(100, $ex + 6))) }
    $en = & $ri 10 ([Math]::Max(10, [Math]::Min($epot, 35)))
    $hd['endurance'] = New-JInt $en; $hd['enduranceLastRound'] = New-JInt $en
    $hd['medicalConditions'] = New-Object System.Collections.ArrayList
    $hd['exercise'] = New-JInt (& $ri 3 20)
    $hd['daysWithoutTraining'] = New-JInt 0
    $hd['hoofDirts'] = & $ints 10; $hd['bodyDirts'] = & $ints 32; $hd['bodyRoughFurs'] = & $ints 32; $hd['maneAndTailDirts'] = & $ints 9
    $hd['bodyCondition'] = New-JInt 0
    $hd['excludeFromStaffCare'] = $false; $hd['excludeFromStaffTraining'] = $false; $hd['excludeFromStaffLessons'] = $false
    $hd['activitiesToday'] = New-Object System.Collections.ArrayList
    $xp = New-Object System.Collections.ArrayList; for ($i = 0; $i -lt 4; $i++) { [void]$xp.Add((New-JInt 0)) }; $hd['experiencePerDiscipline'] = $xp
    $hd['competitionPrizeMoney'] = New-JInt 0
    $hd['resevedUntil'] = New-JInt 0
    $tk = New-Object System.Collections.ArrayList; for ($i = 0; $i -lt 9; $i++) { [void]$tk.Add('') }; $hd['tack'] = $tk
    $hd['notes'] = ''
    $wrap = [ordered]@{ horseData = $hd; offspring = (New-Object System.Collections.ArrayList) }
    return @{ Path = ''; Png = $null; Root = $wrap; Text = ''; Dirty = $false; LooksSig = (Get-LooksSig $hd); Generated = $true }
}
function Update-GenPreview {
    $g = $script:Gen; if (-not $g -or -not $g.Rec) { return }
    $bmp = $null; try { $bmp = New-HorsePngBitmap $g.Rec.Root['horseData'] } catch {}
    $g.Pic.Image = $bmp; if ($bmp) { $bmp.Dispose() }
    $g.Hint.Visible = ($null -eq $bmp)
}
function Sync-GenFromControls {
    $g = $script:Gen; if ($g.Busy -or -not $g.Rec) { return }
    $hd = $g.Rec.Root['horseData']
    $hd['name'] = [string]$g.TxtName.Text
    if ($g.CbGender.SelectedIndex -gt 0) { $hd['gender'] = New-JInt ($g.CbGender.SelectedIndex - 1) }
    $hd['age'] = New-JInt ([int]$g.NumAge.Value)
    $g.Rec.LooksSig = Get-LooksSig $hd
}
function Update-GenPersonalities {
    $g = $script:Gen; if (-not $g -or -not $g.PersFlow -or -not $g.Rec) { return }
    $fl = $g.PersFlow; $fl.SuspendLayout(); $fl.Controls.Clear()
    $h = New-StudioLabel (Get-Tr 'Personalities'); $h.AutoSize = $true; $h.Font = New-Object Drawing.Font('Segoe UI Semibold', 10); $h.Margin = New-Object Windows.Forms.Padding(0, 8, 12, 0); $fl.Controls.Add($h)
    if ($script:SpoilerFree -and -not $g.PersShown) {
        $pill = New-Object Windows.Forms.Label; $pill.AutoSize = $true; $pill.Text = '?  ' + (Get-Tr 'Hidden - click to display'); $pill.BackColor = $script:StudioField; $pill.ForeColor = $script:StudioMuted; $pill.Font = New-Object Drawing.Font('Segoe UI Semibold', 10); $pill.Padding = New-Object Windows.Forms.Padding(12, 5, 12, 5); $pill.Margin = New-Object Windows.Forms.Padding(0, 2, 10, 6); $pill.Cursor = 'Hand'
        $pill.Add_SizeChanged({ Set-Rounded $args[0] 14 }); $pill.Add_Click({ $script:Gen.PersShown = $true; Update-GenPersonalities }); $fl.Controls.Add($pill)
    } else {
        $pi = 0
        foreach ($pp in $g.Rec.Root['horseData']['personalities']) {
            $de = Get-DexEntry 'Personality' $pp['type']; $c = New-Chip $de $false; $c.Font = New-Object Drawing.Font('Segoe UI Semibold', 10.5); $c.Padding = New-Object Windows.Forms.Padding(12, 5, 6, 5); $c.Margin = New-Object Windows.Forms.Padding(0, 2, 0, 6)
            $g.Tip.SetToolTip($c, [string]$de.Text); $fl.Controls.Add($c)
            # a small x right after the badge removes just that personality
            $x = New-Object Windows.Forms.Label; $x.AutoSize = $true; $x.Text = [string][char]0x00D7; $x.Font = New-Object Drawing.Font('Segoe UI Semibold', 11); $x.ForeColor = $script:StudioMuted; $x.BackColor = $script:StudioField; $x.Padding = New-Object Windows.Forms.Padding(2, 4, 8, 4); $x.Margin = New-Object Windows.Forms.Padding(0, 2, 10, 6); $x.Cursor = 'Hand'; $x.Tag = $pi
            $x.Add_SizeChanged({ Set-Rounded $args[0] 14 }); $x.Add_MouseEnter({ $args[0].ForeColor = [Drawing.Color]::IndianRed }); $x.Add_MouseLeave({ $args[0].ForeColor = $script:StudioMuted })
            $x.Add_Click({ $gg = $script:Gen; $gg.Rec.Root['horseData']['personalities'].RemoveAt([int]$args[0].Tag); Update-GenPersonalities })
            $g.Tip.SetToolTip($x, (Get-Tr 'Remove this personality')); $fl.Controls.Add($x); $pi++
        }
    }
    $fl.Controls.Add($g.BtnPers); $fl.ResumeLayout()
}
function Show-GenRec {
    $g = $script:Gen; $hd = $g.Rec.Root['horseData']; $g.Busy = $true
    try {
        $g.TxtName.Text = [string]$hd['name']; $g.NumAge.Value = [Math]::Max(0, [Math]::Min(999, [int](Get-JIntValue $hd['age'])))
        if ($g.CbGender.SelectedIndex -gt 0) { $g.CbGender.SelectedIndex = 1 + (Get-JIntValue $hd['gender']) }
        $g.TxtCode.Text = Get-LookCode $hd
        $g.LblInfo.Text = ((Get-Tr 'Gender') + ': ' + (Get-DexEntry 'Gender' (Get-JIntValue $hd['gender'])).Name + $(if ($script:SpoilerFree) { '   -   ' + (Get-Tr 'Potentials are hidden (Spoiler free).') } else { '   -   ' + (Get-Tr 'Strength potential') + ': ' + (Get-JIntValue $hd['strengthPotential']) + '   -   ' + (Get-Tr 'Endurance potential') + ': ' + (Get-JIntValue $hd['endurancePotential']) }))
    } finally { $g.Busy = $false }
    Update-GenPreview; Update-GenPersonalities
}
function New-GenOptions {
    $g = $script:Gen
    $pots = @('random', 'low', 'good', 'high')
    return @{ Rnd = $g.Rnd; Gender = ($g.CbGender.SelectedIndex - 1); Age = [int]$g.NumAge.Value; Potential = $pots[[Math]::Max(0, $g.CbPot.SelectedIndex)] }
}
function Show-GenDestination($rec) {
    # returns 'ferry', 'save' or $null
    $hd = $rec.Root['horseData']; $name = [string]$hd['name']
    $d = New-Object Windows.Forms.Form; $d.Text = Get-Tr 'Where should the horse go?'; $d.Size = New-Object Drawing.Size(640, 330); $d.StartPosition = 'CenterParent'; $d.BackColor = Get-Col '0B1245'; $d.FormBorderStyle = 'FixedDialog'; $d.MinimizeBox = $false; $d.MaximizeBox = $false; $d.ShowInTaskbar = $false; $d.Font = New-Object Drawing.Font('Segoe UI', 10)
    $p = New-Object FFPanel; $p.Dock = 'Fill'; $p.Deep = $true; $p.Corner = 14; $p.Title = ((Get-Tr '{0} is ready') -f $name); $d.Controls.Add($p)
    $ferryOk = [bool]($script:CurPath -and (Test-Path -LiteralPath $script:CurPath)); $saveOk = [bool]$script:Sv.Model
    $l1 = New-StudioLabel (Get-Tr 'Put the new horse into:'); $l1.Dock = 'None'; $l1.Location = New-Object Drawing.Point(20, 46); $l1.Size = New-Object Drawing.Size(580, 26)
    $bF = New-StudioButton (Get-Tr 'Ferry horses'); $bF.AutoSize = $false; $bF.Size = New-Object Drawing.Size(190, 40); $bF.Location = New-Object Drawing.Point(20, 84); $bF.Enabled = $ferryOk; $bF.DialogResult = 'Yes'
    $tF = New-StudioLabel $(if ($ferryOk) { ((Get-Tr 'Writes a horse file and its picture into {0}. Nothing in any save changes.') -f $script:CurPath) } else { Get-Tr 'No Ferry horses folder is open.' }); $tF.Dock = 'None'; $tF.Location = New-Object Drawing.Point(224, 80); $tF.Size = New-Object Drawing.Size(390, 48); $tF.ForeColor = $script:StudioMuted
    $bS = New-StudioButton (Get-Tr 'Savestate'); $bS.AutoSize = $false; $bS.Size = New-Object Drawing.Size(190, 40); $bS.Location = New-Object Drawing.Point(20, 142); $bS.Enabled = $saveOk; $bS.DialogResult = 'No'
    $tS = New-StudioLabel $(if ($saveOk) { Get-Tr 'Adds the horse to the yard of the save that is open. You see the clean-up steps first and press Save afterwards.' } else { Get-Tr 'No savestate is open. Open one in Savestate mode first.' }); $tS.Dock = 'None'; $tS.Location = New-Object Drawing.Point(224, 138); $tS.Size = New-Object Drawing.Size(390, 48); $tS.ForeColor = $script:StudioMuted
    $bC = New-StudioButton (Get-Tr 'Back to the generator'); $bC.AutoSize = $false; $bC.Size = New-Object Drawing.Size(190, 36); $bC.Location = New-Object Drawing.Point(20, 232); $bC.DialogResult = 'Cancel'
    $p.Controls.AddRange(@($l1, $bF, $tF, $bS, $tS, $bC)); $d.CancelButton = $bC
    $r = $d.ShowDialog($script:Form); $d.Dispose()
    if ($r -eq 'Yes') { return 'ferry' }; if ($r -eq 'No') { return 'save' }; return $null
}
function Add-GeneratedToFerry($rec) {
    $dir = $script:CurPath; if (-not $dir -or -not (Test-Path -LiteralPath $dir)) { throw 'no Ferry horses folder is open' }
    if ($script:IsLive -and (Test-GameRunning)) { throw 'the game is running - close it first' }
    $hd = $rec.Root['horseData']; $id = [string]$hd['uuid']
    $hd['whereabouts'] = New-JInt 4; $hd['removedInRound'] = New-JInt 0
    $file = Join-Path $dir ($id + '.json')
    if (Test-Path -LiteralPath $file) { throw 'a horse file with this id already exists' }
    Write-FileSafe $file ((New-Object System.Text.UTF8Encoding($false)).GetBytes((ConvertTo-JsonLossless $rec.Root)))
    try { if (Test-HorsePngAvailable) { [void](Save-HorsePng $hd (Join-Path $dir ($id + '.png'))) } } catch {}
    return $file
}
function Show-HorseGenerator {
    Initialize-StudioControls
    $g = @{ Rnd = (New-Object Random); Rec = $null; Busy = $false }; $script:Gen = $g
    $d = New-Object Windows.Forms.Form; $d.Text = Get-Tr 'Horse generator'; $d.Size = New-Object Drawing.Size(1040, 700); $d.MinimumSize = New-Object Drawing.Size(900, 600); $d.StartPosition = 'CenterParent'; $d.BackColor = Get-Col '0B1245'; $d.Font = New-Object Drawing.Font('Segoe UI', 10); $d.ShowInTaskbar = $false; $d.Padding = New-Object Windows.Forms.Padding(6)
    $root = New-Object FFPanel; $root.Dock = 'Fill'; $root.Deep = $true; $root.Corner = 14; $d.Controls.Add($root)
    $grid = New-Object Windows.Forms.TableLayoutPanel; $grid.Dock = 'Fill'; $grid.ColumnCount = 2; $grid.RowCount = 2; $grid.Padding = New-Object Windows.Forms.Padding(14); $grid.BackColor = [Drawing.Color]::Transparent
    [void]$grid.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle('Absolute', 360))); [void]$grid.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle('Percent', 100)))
    [void]$grid.RowStyles.Add((New-Object Windows.Forms.RowStyle('Percent', 100))); [void]$grid.RowStyles.Add((New-Object Windows.Forms.RowStyle('Absolute', 52)))
    $root.Controls.Add($grid)
    # options
    $sec = New-StudioSection (Get-Tr 'Make a horse'); $sec.Dock = 'Fill'; $sec.Margin = New-Object Windows.Forms.Padding(0, 0, 10, 0)
    $mkTb = { $t = New-Object Windows.Forms.TextBox; $t.BorderStyle = 'FixedSingle'; $t.BackColor = $script:StudioField; $t.ForeColor = $script:StudioInk; $t.Dock = 'Fill'; $t.Margin = New-Object Windows.Forms.Padding(0, 6, 0, 6); $t }
    $g.TxtName = & $mkTb
    $g.CbGender = New-Object Windows.Forms.ComboBox; $g.CbGender.DropDownStyle = 'DropDownList'; $g.CbGender.FlatStyle = 'Flat'; $g.CbGender.Dock = 'Fill'; $g.CbGender.Margin = New-Object Windows.Forms.Padding(0, 6, 0, 6)
    foreach ($x in @((Get-Tr 'Random'), (Get-Tr 'Mare'), (Get-Tr 'Stallion'), (Get-Tr 'Gelding'))) { [void]$g.CbGender.Items.Add($x) }; $g.CbGender.SelectedIndex = 0
    $g.NumAge = New-Object Windows.Forms.NumericUpDown; $g.NumAge.Minimum = 0; $g.NumAge.Maximum = 999; $g.NumAge.Value = 60; $g.NumAge.Dock = 'Fill'; $g.NumAge.Margin = New-Object Windows.Forms.Padding(0, 6, 0, 6)
    $g.CbPot = New-Object Windows.Forms.ComboBox; $g.CbPot.DropDownStyle = 'DropDownList'; $g.CbPot.FlatStyle = 'Flat'; $g.CbPot.Dock = 'Fill'; $g.CbPot.Margin = New-Object Windows.Forms.Padding(0, 6, 0, 6)
    foreach ($x in @((Get-Tr 'Random'), (Get-Tr 'Modest'), (Get-Tr 'Good'), (Get-Tr 'Excellent'))) { [void]$g.CbPot.Items.Add($x) }; $g.CbPot.SelectedIndex = 0
    $g.TxtCode = & $mkTb; $g.TxtCode.Font = New-Object Drawing.Font('Consolas', 8.5)
    $addRow = { param($label, $ctl, [int]$h) $t = $sec.Tag; $row = $t.RowCount; $t.RowCount = $row + 1; [void]$t.RowStyles.Add((New-Object Windows.Forms.RowStyle('Absolute', $h))); $t.Controls.Add((New-StudioLabel $label), 0, $row); $t.Controls.Add($ctl, 1, $row); $t.SetColumnSpan($ctl, 2) }
    & $addRow (Get-Tr 'Name') $g.TxtName 38; & $addRow (Get-Tr 'Gender') $g.CbGender 38; & $addRow (Get-Tr 'Age') $g.NumAge 38; & $addRow (Get-Tr 'Potential') $g.CbPot 38; & $addRow (Get-Tr 'Look code') $g.TxtCode 38
    $note = New-StudioLabel (Get-Tr 'Age 12 or younger draws a foal. Paste a look code (from Copy look) to give the horse exactly that appearance.'); $note.Dock = 'Fill'; $note.ForeColor = $script:StudioMuted; $note.Font = New-Object Drawing.Font('Segoe UI', 9); $note.TextAlign = 'TopLeft'
    $t = $sec.Tag; $row = $t.RowCount; $t.RowCount = $row + 1; [void]$t.RowStyles.Add((New-Object Windows.Forms.RowStyle('Absolute', 58))); $t.Controls.Add($note, 0, $row); $t.SetColumnSpan($note, 3)
    $bf = New-Object Windows.Forms.FlowLayoutPanel; $bf.Dock = 'Fill'; $bf.BackColor = [Drawing.Color]::Transparent; $bf.WrapContents = $true
    $bAll = New-StudioButton (Get-Tr 'Roll everything'); $bLook = New-StudioButton (Get-Tr 'Roll looks only'); $bName = New-StudioButton (Get-Tr 'New name'); $bCode = New-StudioButton (Get-Tr 'Use look code')
    $bf.Controls.AddRange(@($bAll, $bLook, $bName, $bCode))
    $row = $t.RowCount; $t.RowCount = $row + 1; [void]$t.RowStyles.Add((New-Object Windows.Forms.RowStyle('Absolute', 84))); $t.Controls.Add($bf, 0, $row); $t.SetColumnSpan($bf, 3)
    $grid.Controls.Add($sec, 0, 0)
    # preview
    $pv = New-Object FFPanel; $pv.Dock = 'Fill'; $pv.Corner = 12; $pv.Title = Get-Tr 'Preview'
    $pvt = New-Object Windows.Forms.TableLayoutPanel; $pvt.Dock = 'Fill'; $pvt.ColumnCount = 1; $pvt.RowCount = 3; $pvt.Padding = New-Object Windows.Forms.Padding(16, 40, 16, 10); $pvt.BackColor = [Drawing.Color]::Transparent
    [void]$pvt.RowStyles.Add((New-Object Windows.Forms.RowStyle('Percent', 100))); [void]$pvt.RowStyles.Add((New-Object Windows.Forms.RowStyle('AutoSize'))); [void]$pvt.RowStyles.Add((New-Object Windows.Forms.RowStyle('AutoSize'))); [void]$pvt.RowStyles.Add((New-Object Windows.Forms.RowStyle('AutoSize'))); $pvt.RowCount = 4
    $g.Pic = New-Object SoftPic; $g.Pic.Dock = 'Fill'
    $g.Hint = New-Object Windows.Forms.Label; $g.Hint.AutoSize = $true; $g.Hint.MaximumSize = New-Object Drawing.Size(560, 0); $g.Hint.ForeColor = $script:StudioWarn; $g.Hint.BackColor = [Drawing.Color]::Transparent; $g.Hint.Text = Get-Tr 'No picture preview yet: it needs the one-time picture setup (Edit > Set up horse pictures). The horse itself is made either way.'; $g.Hint.Visible = $false
    $g.LblInfo = New-StudioLabel ''; $g.LblInfo.Dock = 'Fill'; $g.LblInfo.AutoSize = $true; $g.LblInfo.MaximumSize = New-Object Drawing.Size(700, 0); $g.LblInfo.Font = New-Object Drawing.Font('Segoe UI', 9.5)
    $pvt.Controls.Add($g.Pic, 0, 0); $pvt.Controls.Add($g.Hint, 0, 1); $pvt.Controls.Add($g.LblInfo, 0, 2)
    $g.Tip = New-Object Windows.Forms.ToolTip; $g.PersShown = $false
    $g.BtnPers = New-StudioButton (Get-Tr 'Reroll personalities'); $g.BtnPers.Margin = New-Object Windows.Forms.Padding(6, 0, 0, 4)
    $g.PersFlow = New-Object Windows.Forms.FlowLayoutPanel; $g.PersFlow.AutoSize = $true; $g.PersFlow.Dock = 'Fill'; $g.PersFlow.WrapContents = $true; $g.PersFlow.BackColor = [Drawing.Color]::Transparent; $g.PersFlow.Margin = New-Object Windows.Forms.Padding(0, 4, 0, 0)
    $pvt.Controls.Add($g.PersFlow, 0, 3); $pv.Controls.Add($pvt); $grid.Controls.Add($pv, 1, 0)
    # bottom bar
    $bar = New-Object Windows.Forms.FlowLayoutPanel; $bar.Dock = 'Fill'; $bar.FlowDirection = 'RightToLeft'; $bar.BackColor = [Drawing.Color]::Transparent
    $bOk = New-StudioButton (Get-Tr 'Create this horse...'); $bOk.DialogResult = 'OK'; $bCancel = New-StudioButton (Get-Tr 'Cancel'); $bCancel.DialogResult = 'Cancel'
    $bar.Controls.AddRange(@($bOk, $bCancel)); $grid.Controls.Add($bar, 0, 1); $grid.SetColumnSpan($bar, 2); $d.CancelButton = $bCancel
    # wiring
    $roll = { $o = New-GenOptions; $script:Gen.Rec = New-GeneratedHorse $o; Show-GenRec }
    $bAll.Add_Click({ $o = New-GenOptions; $script:Gen.Rec = New-GeneratedHorse $o; $script:Gen.PersShown = $false; Show-GenRec })
    $bLook.Add_Click({ $gg = $script:Gen; Set-LookValues $gg.Rec.Root['horseData'] (New-RandomLookValues $gg.Rnd); $gg.Rec.LooksSig = Get-LooksSig $gg.Rec.Root['horseData']; Show-GenRec })
    $g.BtnPers.Add_Click({ $gg = $script:Gen; $gg.Rec.Root['horseData']['personalities'] = New-RandomPersonalities $gg.Rnd; $gg.PersShown = $false; Update-GenPersonalities })
    $bName.Add_Click({ $gg = $script:Gen; $hd = $gg.Rec.Root['horseData']; $hd['name'] = Get-RandomHorseName $gg.Rnd (Get-JIntValue $hd['gender']); Show-GenRec })
    $bCode.Add_Click({
            $gg = $script:Gen; $v = Read-LookCode ([string]$gg.TxtCode.Text)
            if ($null -eq $v) { [void][Windows.Forms.MessageBox]::Show((Get-Tr 'That is not a valid look code.'), $script:AppTitle, 'OK', 'Information'); return }
            Set-LookValues $gg.Rec.Root['horseData'] $v; $gg.Rec.LooksSig = Get-LooksSig $gg.Rec.Root['horseData']; Show-GenRec
        })
    $g.TxtName.Add_TextChanged({ Sync-GenFromControls })
    $g.CbGender.Add_SelectedIndexChanged({ Sync-GenFromControls; if (-not $script:Gen.Busy) { Show-GenRec } })
    $g.AgeTm = New-Object Windows.Forms.Timer; $g.AgeTm.Interval = 140; $g.AgeTm.Add_Tick({ $script:Gen.AgeTm.Stop(); Update-GenPreview })
    $g.NumAge.Add_ValueChanged({ Sync-GenFromControls; if (-not $script:Gen.Busy) { $script:Gen.AgeTm.Stop(); $script:Gen.AgeTm.Start() } })   # one redraw when the spinner rests, not one per step
    $d.AcceptButton = $null
    $g.Rec = New-GeneratedHorse (New-GenOptions); Show-GenRec
    Finish-Form $d
    $created = $null
    try {
        while ($true) {
            $res = $d.ShowDialog($script:Form); if ($res -ne 'OK') { break }
            Sync-GenFromControls; $rec = $g.Rec
            if (-not ([string]$rec.Root['horseData']['name']).Trim()) { [void][Windows.Forms.MessageBox]::Show((Get-Tr 'Give the horse a name first.'), $script:AppTitle, 'OK', 'Information'); continue }
            $dest = Show-GenDestination $rec; if (-not $dest) { continue }
            $created = @{ Rec = $rec; Dest = $dest }; break
        }
    } finally { $g.AgeTm.Stop(); $g.AgeTm.Dispose(); $d.Dispose() }
    if (-not $created) { return }
    $rec = $created.Rec; $name = [string]$rec.Root['horseData']['name']
    if ($created.Dest -eq 'ferry') {
        try {
            $f = Add-GeneratedToFerry $rec
            if ($script:CurPath) { Import-Folder $script:CurPath }
            $script:Status.Text = ((Get-Tr '{0} was made and put into your Ferry horses ({1}).') -f $name, [IO.Path]::GetFileName($f)); Play-Activity 'import' 'New horse made'
        } catch { [void][Windows.Forms.MessageBox]::Show("Could not put the horse into the Ferry folder: $($_.Exception.Message)", $script:AppTitle, 'OK', 'Error') }
    } else {
        Set-Mode 'save'; Invoke-Integrate $rec
    }
}
function Invoke-SetupPictures {
    $sc = Join-Path $script:AppDir 'Build-HorsePictures.ps1'
    if (-not (Test-Path -LiteralPath $sc)) { [void][Windows.Forms.MessageBox]::Show((Get-Tr 'The setup script Build-HorsePictures.ps1 was not found next to Hufschmied. Install the newest Hufschmied again.'), $script:AppTitle, 'OK', 'Information'); return }
    if (Get-HorsePackPath) { if ([Windows.Forms.MessageBox]::Show((Get-Tr 'A picture pack is already installed. Build it again (for example after a game update)?'), $script:AppTitle, 'YesNo', 'Question') -ne 'Yes') { return } }
    $msg = (Get-Tr 'Horse pictures need a one-time setup on this PC. It downloads AssetRipper (free, about 40 MB), lets it read your own copy of the game into a temporary folder (about 2 GB, removed afterwards) and builds a small picture pack from it. It takes a few minutes and does not change the game. The pack contains parts of the game artwork: keep it to yourself.') + "`n`n" + (Get-Tr 'Start the setup now?')
    if ([Windows.Forms.MessageBox]::Show($msg, $script:AppTitle, 'YesNo', 'Question') -ne 'Yes') { return }
    $psExe = Join-Path $PSHOME 'powershell.exe'; if (-not (Test-Path -LiteralPath $psExe)) { $psExe = 'powershell.exe' }
    $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"' + $sc + '"'), '-Yes', '-Force', '-Pause')
    try { [void](Start-Process -FilePath $psExe -ArgumentList $a); $script:HpState = 'unknown'; $script:Status.Text = (Get-Tr 'The picture setup runs in its own window. When it says Finished, pictures work right away.') }
    catch { [void][Windows.Forms.MessageBox]::Show($_.Exception.Message, $script:AppTitle, 'OK', 'Warning') }
}
function Invoke-RegenPictures {
    $recs = @(Get-SelectedRecords | Where-Object { $_.Path })
    if ($recs.Count -eq 0) { [void][Windows.Forms.MessageBox]::Show((Get-Tr 'Pick one or more Ferry horses in the list first.'), $script:AppTitle); return }
    if (-not (Test-HorsePngAvailable)) { if ([Windows.Forms.MessageBox]::Show((Get-Tr 'The horse picture pack (HorsePngPack.hpk) is not installed, so pictures cannot be redrawn.') + "`n`n" + $script:HpErr + "`n`n" + (Get-Tr 'Set it up now? (one time, a few minutes)'), $script:AppTitle, 'YesNo', 'Information') -eq 'Yes') { Invoke-SetupPictures }; return }
    if ($script:IsLive -and (Test-GameRunning)) { [void][Windows.Forms.MessageBox]::Show('The game is running. Please close Horses of Hoofprint Bay first - otherwise it can overwrite your changes.', $script:AppTitle, 'OK', 'Warning'); return }
    if ([Windows.Forms.MessageBox]::Show(((Get-Tr 'Redraw the picture of {0} horse(s) from their horse data? The old pictures are backed up first.') -f $recs.Count), $script:AppTitle, 'YesNo', 'Question') -ne 'Yes') { return }
    $n = 0; foreach ($r in $recs) { try { if ((Update-HorsePngFor $r $true) -eq 'made') { $n++ } } catch {} }
    $script:Status.Text = ((Get-Tr 'Redrew {0} horse picture(s). Old ones were backed up.') -f $n); Update-List
}
function Show-DexCard($d) {
    if ($null -eq $d) { $script:CardSym.Text = ''; $script:CardTitle.Text = 'Trait cards'; $script:CardText.Text = 'Click a coloured badge above to read what it means.'; $script:DexPanel.BackColor = $script:Sand; foreach ($c in @($script:CardSym, $script:CardTitle, $script:CardText)) { $c.BackColor = $script:Sand; $c.ForeColor = $script:Ink }; return }
    $script:DexPanel.BackColor = (Get-DexBack $d.Col); $script:CardSym.Text = $d.Sym; $script:CardTitle.Text = $d.Name; $script:CardText.Text = $d.Text
    foreach ($c in @($script:CardSym, $script:CardTitle, $script:CardText)) { $c.BackColor = (Get-DexBack $d.Col); $c.ForeColor = $script:ChipInk }
}
function Update-Header {
    $script:ChipFlow.Controls.Clear()
    if ($null -eq $script:Cur) { $script:HeaderName.Text = 'No horse selected'; $script:HeaderSub.Text = ''; Show-DexCard $null; return }
    $hd = $script:Cur.Root['horseData']
    $script:HeaderName.Text = (Get-CleanName ([string]$hd['name']))
    $script:HeaderSub.Text = 'age ' + (ConvertTo-Double $hd['age'])
    $first = $null; $uuid = [string]$hd['uuid']
    $chips = New-Object System.Collections.ArrayList
    [void]$chips.Add(@{ D = (Get-DexEntry 'Gender' $hd['gender']); Hide = '' }); [void]$chips.Add(@{ D = (Get-DexEntry 'Status' $hd['whereabouts']); Hide = '' })
    $i = 0; foreach ($p in $hd['personalities']) { [void]$chips.Add(@{ D = (Get-DexEntry 'Personality' $p['type']); Hide = $(if (Test-Hidden $uuid "pers$i") { "pers$i" } else { '' }) }); $i++ }
    foreach ($m in $hd['medicalConditions']) { [void]$chips.Add(@{ D = (Get-DexEntry 'Medical' $m['type']); Hide = '' }) }
    foreach ($c in $chips) {
        $script:ChipFlow.Controls.Add((New-Chip $c.D $true $c.Hide $uuid))
        if ($null -eq $first -and $c.D.Kind -eq 'Personality' -and -not $c.Hide) { $first = $c.D }
    }
    if ($null -eq $first) { $first = $chips[0].D }
    Show-DexCard $first
}
function Update-Title {
    if ($script:Mode -eq 'save') { Update-SvTitle; return }
    if ($script:Cur -and $script:Cur.FromSave) { $script:Form.Text = $script:AppTitle + '  -  ' + (Get-HorseName $script:Cur) + ' (inside the savestate)' + $(if ($script:Sv.Model.Dirty) { '   (unsaved changes)' } else { '' }); return }
    $dirty = @($script:Horses | Where-Object { $_.Dirty }).Count
    $script:Form.Text = $script:AppTitle + '  -  ' + $script:CurPath + $(if ($dirty) { "     ($dirty unsaved)" } else { '' })
}
function Test-PicStale($rec) {
    if (-not (Test-HorsePngAvailable)) { return $false }
    if (-not $rec.Png) { return $true }
    return [bool]($rec.LooksSig -and ((Get-LooksSig $rec.Root['horseData']) -ne $rec.LooksSig))
}
# ---- savestate horses: pictures are drawn on demand and cached per save and horse: <save id>-<horse id>.png ----
$script:PicCacheDir = ''
function Get-PicCacheDir {
    if (-not $script:PicCacheDir) { $script:PicCacheDir = Join-Path (Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'Hufschmied') 'cache\pics' }
    if (-not (Test-Path -LiteralPath $script:PicCacheDir)) { [void](New-Item -ItemType Directory -Force -Path $script:PicCacheDir) }
    return $script:PicCacheDir
}
function Get-SaveId($root) {
    # a save has no id of its own; the starter horse of the ranch is unique to it and the same in all its numbered files
    $sid = [string]$root['starterHorseUuid']
    if ($sid -match '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$') { return $sid.ToLowerInvariant() }
    return 'nosave'
}
function Get-SavePicPath([string]$saveId, [string]$horseId) { return (Join-Path (Get-PicCacheDir) ($saveId + '-' + $horseId + '.png')) }
function Update-SavePic($root, $hd, [bool]$force = $false) {
    # returns the cached picture of this horse in this save, drawing it first when it is missing or the looks changed. $null without the picture pack
    $id = [string]$hd['uuid']; if ($id -notmatch '^[0-9a-fA-F-]{36}$') { return $null }
    if (-not (Test-HorsePngAvailable)) { return $null }
    $p = Get-SavePicPath (Get-SaveId $root) $id; $sig = Get-LooksSig $hd; $sf = $p + '.sig'
    if (-not $force -and (Test-Path -LiteralPath $p) -and (Test-Path -LiteralPath $sf)) { try { if ([IO.File]::ReadAllText($sf) -ceq $sig) { return $p } } catch {} }
    if (-not (Save-HorsePng $hd $p)) { return $null }
    [IO.File]::WriteAllText($sf, $sig, [Text.Encoding]::ASCII); return $p
}
function Get-SavePicBitmap($root, $hd) {
    $p = Update-SavePic $root $hd; if (-not $p) { return $null }
    try { $b = [IO.File]::ReadAllBytes($p); $ms = New-Object IO.MemoryStream(, $b); $img = [Drawing.Image]::FromStream($ms); $bmp = New-Object Drawing.Bitmap($img); $img.Dispose(); $ms.Dispose(); return $bmp } catch { return $null }
}
function Save-SavePicCheckpoint($rec) {
    # the editor changed this horse's looks: refresh its cached picture
    if ($rec -and $rec.FromSave -and $script:Sv.Model) { try { [void](Update-SavePic $script:Sv.Model.Root $rec.Root['horseData']) } catch {} }
}
function Request-PicRefresh {
    # live while a slider is dragged (about 15 pictures a second), plus one last draw (and the cache checkpoint) when the hand rests
    if (-not $script:Pic) { return }
    if (-not $script:PicWatch) { $script:PicWatch = [Diagnostics.Stopwatch]::StartNew() }
    if (-not $script:PicTimer) {
        $script:PicTimer = New-Object Windows.Forms.Timer; $script:PicTimer.Interval = 90
        $script:PicTimer.Add_Tick({ $script:PicTimer.Stop(); if ($script:Cur) { Show-Image $script:Cur; Save-SavePicCheckpoint $script:Cur }; $script:PicWatch.Restart() })
    }
    $script:PicTimer.Stop()
    if ($script:PicWatch.ElapsedMilliseconds -ge 65) { $script:PicWatch.Restart(); if ($script:Cur) { Show-Image $script:Cur } }
    $script:PicTimer.Start()
}
function Set-PreviewImages($bmp) {
    $old = $script:Pic.Image
    $script:Pic.Image = $bmp; if ($script:PicBig) { $script:PicBig.Image = $bmp }
    if ($old -and -not [object]::ReferenceEquals($old, $bmp)) { $old.Dispose() }
}
function Show-Image($rec) {
    $bmp = $null; $live = $false
    if ($rec -and (Test-PicStale $rec)) { try { $bmp = New-HorsePngBitmap $rec.Root['horseData']; if ($bmp) { $live = $true } } catch {} }
    if (-not $bmp -and $rec -and $rec.Png) { try { $bytes = [IO.File]::ReadAllBytes($rec.Png); $ms = New-Object IO.MemoryStream(, $bytes); $bmp = [Drawing.Image]::FromStream($ms) } catch {} }
    Set-PreviewImages $bmp
    if ($script:PicHint) { $script:PicHint.Visible = [bool]($rec -and -not $live -and -not (Test-HorsePngAvailable)) }
    # redraw the card only when its title changes: repainting it for every new picture made the whole card blink while dragging a slider
    if ($script:PvPanel) { $title = [string]$(if ($rec) { Get-HorseName $rec } else { '' }); if ($script:PvPanel.Title -cne $title) { $script:PvPanel.Title = $title; $script:PvPanel.Invalidate() } }
}
# ---- calm repaints: one atomic redraw instead of a flicker per control (WM_SETREDRAW on the whole form) ----
$script:PaintDepth = 0
function Initialize-HPaint { }   # HPaint is part of the native helpers compiled at start
function Invoke-NoFlicker([scriptblock]$sb) {
    if ($script:Headless -or $env:HUFSCHMIED_NOFLICKER -eq '0' -or -not $script:Form -or -not $script:Form.IsHandleCreated) { & $sb; return }
    Initialize-HPaint; if (-not ('HPaint' -as [type])) { & $sb; return }
    if ($script:PaintDepth -eq 0) { [HPaint]::Suspend($script:Form) }; $script:PaintDepth++
    try { & $sb } finally { $script:PaintDepth--; if ($script:PaintDepth -le 0) { $script:PaintDepth = 0; [HPaint]::Resume($script:Form) } }
}
# containers paint into an off-screen buffer first (no tearing while children resize)
function Enable-DoubleBuffer($ctl) {
    $pi = [Windows.Forms.Control].GetProperty('DoubleBuffered', [Reflection.BindingFlags]'NonPublic,Instance')
    $walk = { param($c) foreach ($k in $c.Controls) { if ($k -is [Windows.Forms.Panel] -or $k -is [Windows.Forms.FlowLayoutPanel] -or $k -is [Windows.Forms.TableLayoutPanel] -or $k -is [Windows.Forms.TabPage] -or $k -is [Windows.Forms.ListView] -or $k -is [Windows.Forms.DataGridView]) { try { $pi.SetValue($k, $true, $null) } catch {} }; if ($k.Controls.Count) { & $walk $k } } }
    & $walk $ctl
}
function Show-Horse($rec) { Invoke-NoFlicker { Show-HorseCore $rec } }
function Show-HorseCore($rec) {
    $script:Loading = $true
    try {
        $script:Cur = $rec
        $script:Tabs.Enabled = $true; $script:Tabs.Visible = ($null -ne $rec)
        Show-Image $rec
        if ($rec) {
            foreach ($c in $script:Binds) { Set-ControlFromModel $c }
            Update-Swatches; Show-ParentNames; Show-PersonalityRows; Show-MedicalList; Show-Activities; Show-DirtTiles; Update-BlindBox
            $script:TxtUuid.Text = [string]$rec.Root['horseData']['uuid']
        }
        Update-Header; Update-RawBox; Update-WideLooks
    } finally { $script:Loading = $false }
}
function Show-ParentNames {
    $hd = $script:Cur.Root['horseData']
    foreach ($p in @(@('uuidFather', $script:TxtFather), @('uuidMother', $script:TxtMother))) {
        $id = [string]$hd[$p[0]]
        $m = $script:Horses | Where-Object { [string]$_.Root['horseData']['uuid'] -eq $id } | Select-Object -First 1
        $p[1].Text = if ($m) { (Get-HorseName $m) + '   (' + $id.Substring(0, 8) + ')' } elseif ($id) { 'not in this folder   (' + $id.Substring(0, [Math]::Min(8, $id.Length)) + ')' } else { '-' }
    }
}
function Show-Activities {
    $a = $script:Cur.Root['horseData']['activitiesToday']
    $script:ActLabel.Text = if ($a.Count -eq 0) { 'nothing yet today' } else { (($a | ForEach-Object { (Get-DexEntry 'Activity' $_).Name }) -join ',  ') }
}
function Remove-PersonalityAt([int]$i) {
    $pl = $script:Cur.Root['horseData']['personalities']; if ($i -lt 0 -or $i -ge $pl.Count) { return }
    $u = [string]$script:Cur.Root['horseData']['uuid']; $wasHid = @(); for ($k = 0; $k -lt $pl.Count; $k++) { $wasHid += [bool](Test-Hidden $u "pers$k") }
    $pl.RemoveAt($i); Set-Dirty
    for ($k = 0; $k -le $wasHid.Count; $k++) { [void]$script:Revealed.Remove($u + '|pers' + $k) }
    # indexes shifted: every remaining personality keeps the hidden / shown state it had
    $n = 0; for ($k = 0; $k -lt $wasHid.Count; $k++) { if ($k -eq $i) { continue }; if (-not $wasHid[$k]) { Set-Revealed $u "pers$n" }; $n++ }
    Refresh-Personalities; Update-Header; Update-List
}
function Show-PersonalityRows {
    $fl = $script:PersFlow; $fl.SuspendLayout(); $fl.Controls.Clear()
    $list = $script:Cur.Root['horseData']['personalities']
    $uuid = [string]$script:Cur.Root['horseData']['uuid']
    for ($i = 0; $i -lt $list.Count; $i++) {
        if (Test-Hidden $uuid "pers$i") {
            $pill = New-SpoilerPill ('?  Personality ' + ($i + 1) + ' - click to display'); $pill.Margin = New-Object Windows.Forms.Padding(0, 4, 0, 10); $pill.Tag = @{ Key = "pers$i"; Uuid = $uuid }
            $pill.Add_Click({ $t = $args[0].Tag; Set-Revealed $t.Uuid $t.Key; Refresh-Spoilers })
            # removing does not need a peek: a small Remove sits next to the hidden pill
            $hrow = New-Object Windows.Forms.FlowLayoutPanel; $hrow.AutoSize = $true; $hrow.WrapContents = $false; $hrow.Margin = New-Object Windows.Forms.Padding(0)
            $hrm = New-Btn 'Remove' $false; $hrm.BackColor = $script:SandDk; $hrm.Tag = @{ Index = $i }; $hrm.Margin = New-Object Windows.Forms.Padding(8, 3, 0, 8); $hrm.Add_Click({ Remove-PersonalityAt ([int]$args[0].Tag.Index) })
            $hrow.Controls.AddRange(@($pill, $hrm)); $fl.Controls.Add($hrow); continue
        }
        $box = New-Object Windows.Forms.FlowLayoutPanel; $box.FlowDirection = 'TopDown'; $box.WrapContents = $false; $box.AutoSize = $true; $box.Margin = New-Object Windows.Forms.Padding(0, 4, 0, 10)
        $row = New-Object Windows.Forms.FlowLayoutPanel; $row.AutoSize = $true; $row.WrapContents = $false
        $cb = New-Object Windows.Forms.ComboBox; $cb.DropDownStyle = 'DropDownList'; $cb.Width = 220; $cb.FlatStyle = 'Flat'
        $vals = New-Object System.Collections.ArrayList
        foreach ($d in $script:Dex.Personality.Values) { [void]$cb.Items.Add($d.Sym + '  ' + $d.Name); [void]$vals.Add([int]$d.Value) }
        $cur = [int](ConvertTo-Double $list[$i]['type']); $ix = $vals.IndexOf($cur)
        if ($ix -lt 0) { [void]$cb.Items.Add("?  Unknown ($cur)"); [void]$vals.Add($cur); $ix = $vals.Count - 1 }
        $cb.SelectedIndex = $ix
        $desc = New-Object Windows.Forms.Label; $desc.AutoSize = $true; $desc.MaximumSize = New-Object Drawing.Size(600, 0); $desc.ForeColor = $script:Muted; $desc.Text = (Get-DexEntry 'Personality' $cur).Text
        $cb.Tag = @{ Index = $i; Vals = $vals; Desc = $desc }
        $cb.Add_SelectedIndexChanged({
                $t = $args[0].Tag; $t.Desc.Text = (Get-DexEntry 'Personality' $t.Vals[$args[0].SelectedIndex]).Text
                if (-not $script:Loading) { $script:Cur.Root['horseData']['personalities'][$t.Index]['type'] = New-JInt ([int]$t.Vals[$args[0].SelectedIndex]); Set-Dirty; Update-Header }
            })
        $ck = New-Object Windows.Forms.CheckBox; $ck.Text = 'discovered'; $ck.AutoSize = $true; $ck.Checked = [bool]$list[$i]['discovered']; $ck.Tag = @{ Index = $i }; $ck.Margin = New-Object Windows.Forms.Padding(14, 4, 14, 0)
        $ck.Add_CheckedChanged({ if (-not $script:Loading) { $script:Cur.Root['horseData']['personalities'][$args[0].Tag.Index]['discovered'] = [bool]$args[0].Checked; Set-Dirty } })
        $rm = New-Btn 'Remove' $false; $rm.BackColor = $script:SandDk; $rm.Tag = @{ Index = $i }
        $rm.Add_Click({ Remove-PersonalityAt ([int]$args[0].Tag.Index) })
        $rm.Margin = New-Object Windows.Forms.Padding(8, 0, 0, 0); $ck.Margin = New-Object Windows.Forms.Padding(2, 0, 0, 0)
        $row.Controls.AddRange(@($cb, $rm)); $box.Controls.AddRange(@($row, $desc, $ck)); $fl.Controls.Add($box)
    }
    Set-InputColors $fl; $fl.ResumeLayout()
}
function Show-MedicalList {
    $lb = $script:MedList; $lb.Items.Clear(); $script:MedDesc.Text = ''
    foreach ($m in $script:Cur.Root['horseData']['medicalConditions']) {
        $d = Get-DexEntry 'Medical' $m['type']
        $tr = if ([bool]$m['treated']) { 'treated' } else { 'NOT treated' }
        [void]$lb.Items.Add($d.Sym + '  ' + $d.Name + '   (age ' + (ConvertTo-Double $m['aquiredAtAge']) + ', ' + $tr + ')')
    }
    if ($lb.Items.Count -eq 0) { [void]$lb.Items.Add('healthy - no conditions') }
}
function Refresh-Spoilers {
    if ($null -eq $script:Cur) { return }
    foreach ($it in $script:ListView.Items) { $it.SubItems[1].Text = Get-TraitString $it.Tag }
    Show-Horse $script:Cur
}
function Refresh-Personalities {
    if ($null -eq $script:Cur) { return }
    $prev = $script:Loading; $script:Loading = $true
    try { Show-PersonalityRows } finally { $script:Loading = $prev }
}
function Update-RawBox {
    if ($script:Tabs.SelectedTab -ne $script:TabRaw -or -not $script:Cur) { return }
    if ($script:SpoilerFree) { $script:RawBox.Text = "Spoiler free is on.`r`n`r`nThe raw file also contains the personalities, potentials and itchy spot.`r`nUntick 'Spoiler free' (top of the window, or View menu) to read it."; return }
    if (Test-AnyBlind ([string]$script:Cur.Root['horseData']['uuid'])) { $script:RawBox.Text = "Blind stats are on for this horse.`r`n`r`nThe raw file would show the new potentials.`r`nClick the ? pills on the Stats tab to look at them first."; return }
    $script:RawBox.Text = (ConvertTo-JsonLossless $script:Cur.Root).Replace("`n", "`r`n")
}
function Get-HorseStatusName($rec) { return (Get-DexEntry 'Status' $rec.Root['horseData']['whereabouts']).Name }

# unborn foals (negative age) are a pregnancy spoiler: hidden from every list while Spoiler free is on
function Test-UnbornHidden($age) { return [bool]($script:SpoilerFree -and (ConvertTo-Double $age) -lt 0) }
# ---- age groups (Baby 0-3 still lives with its mum, Yearling 4-11, Adult 12 and up) and list sorting: shared by the Ferry list and the savestate list
function Get-AgeGroupKey($age) {
    $a = ConvertTo-Double $age
    if ($a -lt 0) { return 'unborn' }; if ($a -lt 4) { return 'baby' }; if ($a -lt 12) { return 'yearling' }; return 'adult'
}
function Get-AgeGroupNames { return @((Get-Tr 'Baby (age 0-3, with mum)'), (Get-Tr 'Yearling (age 4-11)'), (Get-Tr 'Adult (age 12 and up)')) }
function Test-AgeFilter([string]$filter, $age) {
    # $null = this filter entry is not an age group (a status or a list name); otherwise: does this age belong to the chosen group?
    $i = [Array]::IndexOf(@(Get-AgeGroupNames), $filter); if ($i -lt 0) { return $null }
    return ((Get-AgeGroupKey $age) -eq @('baby', 'yearling', 'adult')[$i])
}
function Get-SortModes { return @((Get-Tr 'Sort: name (A-Z)'), (Get-Tr 'Sort: age, youngest first'), (Get-Tr 'Sort: age, oldest first'), (Get-Tr 'Sort: gender, then name'), (Get-Tr 'Sort: gender, then age (all lists mixed)')) }
function Get-SortProps([int]$mode) {
    # property list for Sort-Object over rows that carry NameKey (lower-case name), Age and Gen (0 mare, 1 stallion, 2 gelding)
    switch ($mode) {
        1 { return @('Age', 'NameKey') }
        2 { return @(@{ Expression = 'Age'; Descending = $true }, 'NameKey') }
        3 { return @('Gen', 'NameKey') }
        4 { return @('Gen', 'Age', 'NameKey') }
        default { return @('NameKey') }
    }
}
function Get-SvSortProps([int]$mode) {
    # the savestate list stays grouped by list (yard, history, ...) except for 'gender, then age', which is one hard sort across all of them
    if ($mode -eq 4) { return @(Get-SortProps $mode) }
    return @('Prio') + @(Get-SortProps $mode)
}
$script:FerryIdOf = { param($t) [string]$t.Root['horseData']['uuid'] }
$script:SvIdOf = { param($t) ([string]$t.Sec + '/' + [string]$t.Id) }
function Get-ListAnchor($lv, [scriptblock]$idOf) {
    # remember what the list looks like before it is rebuilt: the horse on top, and where the picked horse sits on screen
    $a = @{ TopId = ''; SelId = ''; Offset = 0 }
    try {
        if (-not $lv.IsHandleCreated -or $lv.Items.Count -eq 0) { return $a }
        $top = $lv.TopItem; if (-not $top) { return $a }
        $a.TopId = [string](& $idOf $top.Tag)
        $sel = $null; foreach ($s in $lv.SelectedItems) { $sel = $s; break }
        if ($sel) {
            $rows = [Math]::Max(1, [int][Math]::Floor($lv.ClientSize.Height / [Math]::Max(1, $top.Bounds.Height))); $off = $sel.Index - $top.Index
            if ($off -ge 0 -and $off -lt $rows) { $a.SelId = [string](& $idOf $sel.Tag); $a.Offset = $off }
        }
    } catch {}
    return $a
}
function Restore-ListAnchor($lv, $a, [scriptblock]$idOf) {
    # after a rebuild: the picked horse goes back to the same spot on screen; failing that, the horse that was on top stays on top
    try {
        if (-not $lv.IsHandleCreated -or $lv.Items.Count -eq 0 -or -not ($a.SelId -or $a.TopId)) { return }
        $topIt = $null; $selIt = $null
        foreach ($it in $lv.Items) {
            $id = [string](& $idOf $it.Tag)
            if (-not $selIt -and $a.SelId -and $id -ceq $a.SelId) { $selIt = $it }
            if (-not $topIt -and $a.TopId -and $id -ceq $a.TopId) { $topIt = $it }
        }
        if ($selIt) { $lv.TopItem = $lv.Items[[Math]::Max(0, $selIt.Index - [int]$a.Offset)] } elseif ($topIt) { $lv.TopItem = $topIt }
    } catch {}
}
function Sync-EditorToSelection {
    # make the editor on the right match what is picked in the Ferry list
    $sel = @($script:ListView.SelectedItems)
    if ($sel.Count -eq 1) { if ($sel[0].Tag -ne $script:Cur) { Show-Horse $sel[0].Tag } }
    elseif ($sel.Count -eq 0) { Show-Horse $null }
    else { $script:Tabs.Enabled = $true; $script:Tabs.Visible = $false; $script:ChipFlow.Controls.Clear(); $script:HeaderName.Text = "$($sel.Count) horses selected"; $script:HeaderSub.Text = 'Use Export to share them, or pick a single horse to edit.' }
}
function New-SearchBox($tb, [string]$hint) {
    # a rounded search field: magnifier, hint text, a clear button, and a coloured outline while it has the keyboard
    $p = New-Object Windows.Forms.Panel; $p.Dock = 'Fill'; $p.Height = 38; $p.Margin = New-Object Windows.Forms.Padding(0, 0, 0, 8); $p.Padding = New-Object Windows.Forms.Padding(38, 9, 34, 5); $p.Cursor = 'IBeam'
    $tb.BorderStyle = 'None'; $tb.Dock = 'Fill'; $tb.Margin = New-Object Windows.Forms.Padding(0); $tb.Font = New-Object Drawing.Font('Segoe UI', 11)
    $x = New-Object Windows.Forms.Label; $x.Text = [string][char]0x00D7; $x.Font = New-Object Drawing.Font('Segoe UI', 13); $x.AutoSize = $false; $x.Size = New-Object Drawing.Size(30, 30); $x.TextAlign = 'MiddleCenter'; $x.Dock = 'Right'; $x.Cursor = 'Hand'; $x.Visible = $false; $x.ForeColor = $script:Muted
    $x.Add_MouseEnter({ $args[0].ForeColor = [Drawing.Color]::IndianRed }); $x.Add_MouseLeave({ $args[0].ForeColor = $script:Muted })
    $p.Controls.Add($tb); $p.Controls.Add($x); $p.Tag = @{ Tb = $tb; Hint = (Get-Tr $hint); Phase = 0.0; Tm = $null }
    # while the field is focused and empty, its outline breathes softly: "I am listening, just type" (stops as soon as there is text)
    $tm = New-Object Windows.Forms.Timer; $tm.Interval = 40; $p.Tag.Tm = $tm; $tm.Tag = $p
    $tm.Add_Tick({ $pn = $args[0].Tag; $pn.Tag.Phase += 0.11; $pn.Invalidate() })
    $sync = { param($t) $pn = $t.Parent; if (-not $pn) { return }; $on = ($t.Focused -and $t.Text.Length -eq 0); $tmr = $pn.Tag.Tm; if ($on -and -not $tmr.Enabled) { $pn.Tag.Phase = 0.0; $tmr.Start() } elseif (-not $on -and $tmr.Enabled) { $tmr.Stop(); $pn.Invalidate() } }
    $p.Tag.Sync = $sync
    $x.Tag = $tb; $x.Add_Click({ $t = $args[0].Tag; $t.Text = ''; $t.Focus() })
    $tb.Add_TextChanged({ & $args[0].Parent.Tag.Sync $args[0]; $pp = $args[0].Parent; if ($pp) { foreach ($k in $pp.Controls) { if ($k -is [Windows.Forms.Label]) { $k.Visible = ($args[0].Text.Length -gt 0) } } } })
    $tb.Add_HandleCreated({ if ('HPaint' -as [type]) { try { [HPaint]::Cue($args[0], $args[0].Parent.Tag.Hint) } catch {} } })
    $tb.Add_GotFocus({ & $args[0].Parent.Tag.Sync $args[0]; $args[0].Parent.Invalidate() }); $tb.Add_LostFocus({ & $args[0].Parent.Tag.Sync $args[0]; $args[0].Parent.Invalidate() })
    $tb.Add_Disposed({ try { $args[0].Parent.Tag.Tm.Dispose() } catch {} })
    $tb.Add_BackColorChanged({ $args[0].Parent.Invalidate() })
    $p.Add_Click({ $args[0].Tag.Tb.Focus() })
    $p.Add_Paint({
            $pn = $args[0]; $g = $args[1].Graphics; $tb = $pn.Tag.Tb; $g.SmoothingMode = 'AntiAlias'
            $pal = if ($script:Mode -eq 'save') { $script:Pal.save } else { $script:Pal.bay }
            $r = New-Object Drawing.Rectangle(1, 1, ($pn.Width - 3), ($pn.Height - 3)); $d = 20
            $gp = New-Object Drawing.Drawing2D.GraphicsPath; $gp.AddArc($r.X, $r.Y, $d, $d, 180, 90); $gp.AddArc(($r.Right - $d), $r.Y, $d, $d, 270, 90); $gp.AddArc(($r.Right - $d), ($r.Bottom - $d), $d, $d, 0, 90); $gp.AddArc($r.X, ($r.Bottom - $d), $d, $d, 90, 90); $gp.CloseFigure()
            $fill = New-Object Drawing.SolidBrush($tb.BackColor); $g.FillPath($fill, $gp)
            $focus = $tb.Focused; $breath = ($focus -and $tb.Text.Length -eq 0 -and $pn.Tag.Tm.Enabled); $a = $(if ($breath) { 0.5 + 0.5 * [Math]::Sin($pn.Tag.Phase) } else { 1.0 })
            if ($breath) { $gl = New-Object Drawing.Pen([Drawing.Color]::FromArgb([int](70 * $a), $pal.Head), 6.0); $g.DrawPath($gl, $gp); $gl.Dispose() }
            $col = $(if ($focus) { [Drawing.Color]::FromArgb([int](120 + 135 * $a), $pal.Head) } else { [Drawing.Color]::FromArgb(110, $script:Muted) }); $pen = New-Object Drawing.Pen($col, $(if ($focus) { 2.0 } else { 1.2 })); $g.DrawPath($pen, $gp)
            $mp = New-Object Drawing.Pen($(if ($focus) { $pal.Head } else { $script:Muted }), 2.0); $mp.StartCap = 'Round'; $mp.EndCap = 'Round'
            $cx = 15; $cy = [int]($pn.Height / 2) - 2; $g.DrawEllipse($mp, $cx, $cy - 6, 11, 11); $g.DrawLine($mp, ($cx + 9), ($cy + 4), ($cx + 15), ($cy + 10))
            $fill.Dispose(); $pen.Dispose(); $mp.Dispose(); $gp.Dispose()
        })
    return $p
}
function Focus-Search {
    $t = $(if ($script:Mode -eq 'save') { $script:SvUi.Search } else { $script:Search }); if ($t) { $t.Focus(); $t.SelectAll() }
}
function Update-List {
    $lv = $script:ListView
    $selIds = @($lv.SelectedItems | ForEach-Object { [string]$_.Tag.Root['horseData']['uuid'] })      # by id: a reload creates new horse objects
    $anchor = Get-ListAnchor $lv $script:FerryIdOf
    $q = $script:Search.Text.Trim().ToLower(); $stat = [string]$script:StatusFilter.SelectedItem
    $mode = $(if ($script:SortBox -and $script:SortBox.SelectedIndex -ge 0) { $script:SortBox.SelectedIndex } else { 0 })
    # rebuilding the list must not blank the editor in between (clearing the list raises a "nothing picked" event, and clicks then land on empty space)
    $wasLoading = $script:Loading; $script:Loading = $true
    try {
        $lv.BeginUpdate(); $lv.Items.Clear()
        if ($script:SaveRec) {
            $sr = $script:SaveRec; $it = New-Object Windows.Forms.ListViewItem(((Get-HorseName $sr) + '  [savestate]'))
            [void]$it.SubItems.Add((Get-TraitString $sr)); [void]$it.SubItems.Add([string](ConvertTo-Double $sr.Root['horseData']['age']))
            $it.Tag = $sr; $it.BackColor = $script:Pal.save.Tint; $it.ForeColor = $script:Pal.save.Ink; [void]$lv.Items.Add($it); $it.Selected = $true
        }
        $rows = @(foreach ($rec in $script:Horses) { $hd = $rec.Root['horseData']; [pscustomobject]@{ Rec = $rec; NameKey = (Get-HorseName $rec).ToLower(); Age = (ConvertTo-Double $hd['age']); Gen = [int](ConvertTo-Double $hd['gender']) } })
        foreach ($row in @($rows | Sort-Object -Property @(Get-SortProps $mode))) {
            $rec = $row.Rec
            if (Test-UnbornHidden $rec.Root['horseData']['age']) { continue }
            $name = Get-HorseName $rec
            if ($q -and $name.ToLower().IndexOf($q) -lt 0) { continue }
            if ($stat -and $stat -ne 'All statuses') {
                $ag = Test-AgeFilter $stat $row.Age
                if ($null -ne $ag) { if (-not $ag) { continue } } elseif ((Get-HorseStatusName $rec) -ne $stat) { continue }
            }
            $it = New-Object Windows.Forms.ListViewItem(($name + $(if ($rec.Dirty) { ' *' } else { '' })))
            [void]$it.SubItems.Add((Get-TraitString $rec))
            [void]$it.SubItems.Add([string]$row.Age)
            $it.Tag = $rec
            if ($rec.ThumbKey) { $it.ImageKey = $rec.ThumbKey }
            [void]$lv.Items.Add($it)
            if (-not $script:SaveRec -and $selIds -contains [string]$rec.Root['horseData']['uuid']) { $it.Selected = $true }
        }
    } finally { $lv.EndUpdate(); $script:Loading = $wasLoading }
    Restore-ListAnchor $lv $anchor $script:FerryIdOf
    $totalShown = @($script:Horses | Where-Object { -not (Test-UnbornHidden $_.Root['horseData']['age']) }).Count   # the total must not give the hidden foals away either
    $script:CountLabel.Text = "$($lv.Items.Count - $(if ($script:SaveRec) { 1 } else { 0 })) of $totalShown horses"
    if ($selIds.Count -and -not $wasLoading) { Sync-EditorToSelection }
}
function Get-Thumb([string]$pngPath, [int]$size) {
    try {
        $bytes = [IO.File]::ReadAllBytes($pngPath); $ms = New-Object IO.MemoryStream(, $bytes); $img = [Drawing.Image]::FromStream($ms)
        $bmp = New-Object Drawing.Bitmap($size, $size); $g = [Drawing.Graphics]::FromImage($bmp)
        $g.InterpolationMode = 'HighQualityBicubic'; $g.SmoothingMode = 'AntiAlias'
        $scale = [Math]::Min($size / $img.Width, $size / $img.Height); $w = [int]($img.Width * $scale); $h = [int]($img.Height * $scale)
        $g.DrawImage($img, [int](($size - $w) / 2), [int](($size - $h) / 2), $w, $h); $g.Dispose(); $img.Dispose(); $ms.Dispose()
        return $bmp
    } catch { return $null }
}
function Get-FolderSignature([string]$path) {
    $parts = @()
    foreach ($d in @($path)) { if (Test-Path -LiteralPath $d) { $parts += (Get-ChildItem -LiteralPath $d -File | Where-Object { $_.Extension -in '.json', '.png' } | Sort-Object Name | ForEach-Object { $_.Name + ':' + $_.Length }) } }
    return ($parts -join '|')
}
function Import-Folder([string]$path) {
    $prevStat = [string]$script:StatusFilter.SelectedItem
    $script:CurPath = $path
    $cp = Get-CustomPath 'horsesPath'
    $script:IsLive = ($path.TrimEnd('\') -ieq $script:LiveDefault.TrimEnd('\')) -or ($cp -and $path.TrimEnd('\') -ieq $cp.TrimEnd('\'))
    $script:Horses.Clear(); $script:ImgList.Images.Clear()
    $errors = @(); $graves = 0
    $dirs = New-Object System.Collections.ArrayList
    [void]$dirs.Add(@($path, $false))
    foreach ($dd in $dirs) {
        if (-not (Test-Path -LiteralPath $dd[0])) { continue }
        foreach ($f in (Get-ChildItem -LiteralPath $dd[0] -Filter *.json -File | Sort-Object Name)) {
            try {
                $rec = Read-HorseFile $f.FullName
                if ($rec.Png) { $th = Get-Thumb $rec.Png 52; if ($th) { $key = [IO.Path]::GetFileNameWithoutExtension($f.Name); $script:ImgList.Images.Add($key, $th); $rec.ThumbKey = $key } }
                [void]$script:Horses.Add($rec)
            } catch { $errors += "$($f.Name): $($_.Exception.Message)" }
        }
    }
    $statuses = @('All statuses') + @(Get-AgeGroupNames) + @($script:Horses | ForEach-Object { Get-HorseStatusName $_ } | Sort-Object -Unique)
    $script:Loading = $true
    $script:StatusFilter.Items.Clear(); foreach ($s in $statuses) { [void]$script:StatusFilter.Items.Add($s) }; $script:StatusFilter.SelectedIndex = [Math]::Max(0, $script:StatusFilter.Items.IndexOf($prevStat))
    $script:Loading = $false
    $dam = @(Find-DamagedHorses $path)
    $script:DamagedCount = $dam.Count
    $script:BtnHeal.Text = if ($dam.Count) { "Repair kit  ($($dam.Count) need help)" } else { 'Repair kit' }
    $msg = "$($script:Horses.Count) horses found in $path"
    if ($dam.Count) { $msg += "     $($dam.Count) damaged file(s) - press Repair kit" }
    $script:Status.Text = $msg
    $script:Sig = Get-FolderSignature $path
    Update-List; if ($script:ListView.SelectedItems.Count -eq 0) { Show-Horse $null }; Update-Title
}
function Save-All {
    $dirty = @($script:Horses | Where-Object { $_.Dirty })
    if ($dirty.Count -eq 0) { $script:Status.Text = 'Nothing to save.'; return $true }
    if ($script:IsLive -and (Test-GameRunning)) { [void][Windows.Forms.MessageBox]::Show('The game is running. Please close Horses of Hoofprint Bay first - otherwise it can overwrite your changes.', $script:AppTitle, 'OK', 'Warning'); return $false }
    try {
        foreach ($r in $dirty) { Save-HorseRecord $r }
        $script:Status.Text = $(if ($dirty.Count -eq 1) { (Get-Tr 'Saved {0}') -f (Get-HorseName $dirty[0]) } else { (Get-Tr 'Saved {0} horses') -f $dirty.Count })
        $script:Sig = Get-FolderSignature $script:CurPath
        Update-List; Update-Title; Play-Activity 'save' 'Saved'; return $true
    } catch { [void][Windows.Forms.MessageBox]::Show("Save failed - the original files were not replaced.`n`n$($_.Exception.Message)", $script:AppTitle, 'OK', 'Error'); return $false }
}
function Get-SelectedRecords { return @($script:ListView.SelectedItems | ForEach-Object { $_.Tag }) }
function Invoke-Export([bool]$asZip) {
    $recs = Get-SelectedRecords
    if ($recs.Count -eq 0) { [void][Windows.Forms.MessageBox]::Show('Pick one or more horses in the list first (Ctrl or Shift + click for several).', $script:AppTitle); return }
    if (@($recs | Where-Object { $_.Dirty }).Count) { if ([Windows.Forms.MessageBox]::Show('Some of these horses have unsaved changes. Save them first so the export contains your edits?', $script:AppTitle, 'YesNo', 'Question') -eq 'Yes') { if (-not (Save-All)) { return } } }
    try {
        if ($asZip) {
            $dlg = New-Object Windows.Forms.SaveFileDialog; $dlg.Filter = 'Horse export (*.zip)|*.zip'; $dlg.FileName = $(if ($recs.Count -eq 1) { ((Get-HorseName $recs[0]) -replace '[\\/:*?"<>|]', '_').Trim() + ' ' + [string]$recs[0].Root['horseData']['uuid'] + '.zip' } else { 'Horses-' + (Get-Date -Format 'yyyyMMdd') + '.zip' })
            if ($dlg.ShowDialog() -ne 'OK') { return }
            Export-HorseZip $recs $dlg.FileName
            $script:Status.Text = "Exported $($recs.Count) horse(s) to $($dlg.FileName) - send that file; the other player opens it with Import."; Play-Activity 'export' 'Packed and ready to send'
        } else {
            $dlg = New-Object Windows.Forms.FolderBrowserDialog; $dlg.Description = 'Copy the selected horses (json + png) into this folder'
            if ($dlg.ShowDialog() -ne 'OK') { return }
            Export-HorseFolder $recs $dlg.SelectedPath
            $script:Status.Text = "Copied $($recs.Count) horse(s) to $($dlg.SelectedPath)"; Play-Activity 'export' 'Copied'
        }
    } catch { [void][Windows.Forms.MessageBox]::Show("Export failed:`n$($_.Exception.Message)", $script:AppTitle, 'OK', 'Error') }
}
function Invoke-QuickShare {
    # Quick share launches Discord, so never fire it from a stray click: the button bar reflows when the editor opens or closes, and the tail of a
    # double-click (or a click just after switching mode / editor) can land on this big button. Ignore it for a moment after any navigation.
    if (-not $script:Headless -and $script:NavStamp -and ([Environment]::TickCount - $script:NavStamp) -lt 900 -and ([Environment]::TickCount - $script:NavStamp) -ge 0) { return }
    $svh = $null
    if ($script:Mode -eq 'save') { $svh = $script:Sv.Cur } elseif ($script:Cur -and $script:Cur.FromSave -and $script:Sv.Model) { $svh = Find-SaveHorse $script:Sv.Model.Root $script:Cur.SaveId '' }
    if ($svh) {
        # a horse that lives in the savestate: share a clean Ferry-format copy (the save itself is not touched)
        $tdir = Join-Path ([IO.Path]::GetTempPath()) 'Hufschmied-share-src'; [void](New-Item -ItemType Directory -Force -Path $tdir)
        $copy = ConvertFrom-JsonLossless (ConvertTo-JsonLossless $svh.Obj); $wrap = [ordered]@{ horseData = $copy; offspring = (New-Object System.Collections.ArrayList) }
        $tp = Join-Path $tdir ($svh.Id + '.json'); [IO.File]::WriteAllBytes($tp, ((New-Object Text.UTF8Encoding($false)).GetBytes((ConvertTo-JsonLossless $wrap))))
        $bp = $(if ($script:CurPath) { Join-Path $script:CurPath ($svh.Id + '.png') } else { '' }); if (-not ($bp -and (Test-Path -LiteralPath $bp))) { $bp = $null }
        $recs = @(@{ Root = $wrap; Path = $tp; Png = $bp; Dirty = $false })
    } else {
        $recs = @(Get-SelectedRecords | Where-Object { $_.Path })
        if ($recs.Count -eq 0) { [void][Windows.Forms.MessageBox]::Show((Get-Tr 'Pick one or more Ferry horses in the list first.'), $script:AppTitle); return }
    }
    if (@($recs | Where-Object { $_.Dirty }).Count) { if ([Windows.Forms.MessageBox]::Show((Get-Tr 'Some of these horses have unsaved changes. Save them first so the export contains your edits?'), $script:AppTitle, 'YesNo', 'Question') -eq 'Yes') { if (-not (Save-All)) { return } } }
    try {
        $dir = Join-Path ([IO.Path]::GetTempPath()) 'Hufschmied-share'
        if (Test-Path -LiteralPath $dir) { Get-ChildItem -LiteralPath $dir -File -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue } else { [void](New-Item -ItemType Directory -Path $dir) }
        $name = $(if ($recs.Count -eq 1) { ((Get-HorseName $recs[0]) -replace '[\\/:*?"<>|]', '_').Trim() + ' ' + [string]$recs[0].Root['horseData']['uuid'] + '.zip' } else { 'Horses-' + (Get-Date -Format 'yyyyMMdd') + '.zip' })
        $zip = Join-Path $dir $name
        Export-HorseZip $recs $zip
        $col = New-Object Collections.Specialized.StringCollection; [void]$col.Add($zip)
        [Windows.Forms.Clipboard]::SetFileDropList($col)
        if (-not $script:Headless) { try { Start-Process 'discord://' -ErrorAction Stop } catch {} }
        $script:Status.Text = Get-Tr 'The zip is on your clipboard. Open a Discord chat and press Ctrl+V, then Enter.'
        Play-Activity 'export' 'Ready - paste into Discord with Ctrl+V'
    } catch { [void][Windows.Forms.MessageBox]::Show("Quick share failed:`n$($_.Exception.Message)", $script:AppTitle, 'OK', 'Error') }
}function Invoke-Import {
    $dlg = New-Object Windows.Forms.OpenFileDialog; $dlg.Filter = 'Horse export (*.zip;*.json)|*.zip;*.json'; $dlg.Title = 'Import horses from another player'
    if ($dlg.ShowDialog() -ne 'OK') { return }
    try {
        $res = Read-ImportSource $dlg.FileName
        if ($res.Items.Count -eq 0) { [void][Windows.Forms.MessageBox]::Show("Nothing importable found.`n`n" + ($res.Rejected -join "`n"), $script:AppTitle, 'OK', 'Warning'); return }
        $existing = @($res.Items | Where-Object { Test-Path -LiteralPath (Join-Path $script:CurPath ($_.Uuid + '.json')) })
        $text = "Import $($res.Items.Count) horse(s) into`n$script:CurPath`n`n" + (($res.Items | Select-Object -First 15 | ForEach-Object { '  ' + $_.Name }) -join "`n")
        if ($res.Items.Count -gt 15) { $text += "`n  ... and $($res.Items.Count - 15) more" }
        if ($res.Rejected.Count) { $text += "`n`nLeft out because they looked unsafe or invalid ($($res.Rejected.Count)):`n  " + (($res.Rejected | Select-Object -First 6) -join "`n  ") }
        $ow = $false
        if ($existing.Count) {
            $text += "`n`n$($existing.Count) of these already exist here.`nYes = replace them (backed up first)    No = keep mine, import only new ones    Cancel = stop"
            $a = [Windows.Forms.MessageBox]::Show($text, $script:AppTitle, 'YesNoCancel', 'Question'); if ($a -eq 'Cancel') { return }; $ow = ($a -eq 'Yes')
        } elseif ([Windows.Forms.MessageBox]::Show($text, $script:AppTitle, 'OKCancel', 'Question') -ne 'OK') { return }
        if ($script:IsLive -and (Test-GameRunning)) { [void][Windows.Forms.MessageBox]::Show('Close the game first, then import.', $script:AppTitle, 'OK', 'Warning'); return }
        [void](New-Snapshot $script:CurPath 'before-import')
        $r = Install-ImportItems $res.Items $script:CurPath $ow
        Import-Folder $script:CurPath
        $script:Status.Text = "Imported $($r.Written) horse(s), skipped $($r.Skipped). A snapshot of the folder was taken first."; Play-Activity 'import' 'Welcome to the stable'
    } catch { [void][Windows.Forms.MessageBox]::Show("Import failed:`n$($_.Exception.Message)", $script:AppTitle, 'OK', 'Error') }
}
function Invoke-Heal {
    $dam = @(Find-DamagedHorses $script:CurPath)
    if ($dam.Count -eq 0) { [void][Windows.Forms.MessageBox]::Show('All horse files in this folder look healthy.', $script:AppTitle); return }
    if (@($script:Horses | Where-Object { $_.Dirty }).Count) { [void][Windows.Forms.MessageBox]::Show('Please save or revert your changes first, then heal.', $script:AppTitle); return }
    $msg = "$($dam.Count) horse file(s) are damaged or missing:`n`n" + (($dam | Select-Object -First 12 | ForEach-Object { '  ' + $_.Id.Substring(0, 8) + '  -  ' + $_.Why }) -join "`n")
    $msg += "`n`nHeal tries, in this order: a healthy copy of the same horse, your own backups, and your ranch saves (read-only - the horse is stored there as well). The damaged file is backed up first. Go ahead?"
    if ([Windows.Forms.MessageBox]::Show($msg, $script:AppTitle, 'OKCancel', 'Question') -ne 'OK') { return }
    if ($script:IsLive -and (Test-GameRunning)) { [void][Windows.Forms.MessageBox]::Show('Close the game first, then heal.', $script:AppTitle, 'OK', 'Warning'); return }
    try {
        $script:Form.Cursor = 'WaitCursor'
        [void](New-Snapshot $script:CurPath 'before-heal')
        $tpl = $null; $t = $script:Horses | Select-Object -First 1; if ($t) { $tpl = $t.Root }
        $r = Invoke-HealCore $script:CurPath $tpl
    } finally { $script:Form.Cursor = 'Default' }
    $out = "Healed $($r.Healed.Count) of $($r.Damaged).`n"
    if ($r.Healed.Count) { $out += "`n" + (($r.Healed | Select-Object -First 15 | ForEach-Object { '  + ' + $_ }) -join "`n") }
    if ($r.Failed.Count) { $out += "`n`nCould not heal:`n" + (($r.Failed | Select-Object -First 10 | ForEach-Object { '  - ' + $_ }) -join "`n") }
    [void][Windows.Forms.MessageBox]::Show($out, $script:AppTitle)
    Import-Folder $script:CurPath
}
function Show-BackupsDialog {
    $dlg = New-Object Windows.Forms.Form; $dlg.Text = 'Backups'; $dlg.Size = New-Object Drawing.Size(760, 520); $dlg.StartPosition = 'CenterParent'; $dlg.BackColor = $script:Bg; $dlg.Font = New-Object Drawing.Font('Segoe UI', 10)
    $lv = New-Object Windows.Forms.ListView; $lv.View = 'Details'; $lv.FullRowSelect = $true; $lv.HideSelection = $false; $lv.Dock = 'Top'; $lv.Height = 380; $lv.MultiSelect = $false
    [void]$lv.Columns.Add('Kind', 110); [void]$lv.Columns.Add('When', 170); [void]$lv.Columns.Add('What', 420)
    $fill = { $lv.Items.Clear(); foreach ($b in Get-BackupList) { $it = New-Object Windows.Forms.ListViewItem($b.Kind); [void]$it.SubItems.Add($b.When.ToString('yyyy-MM-dd HH:mm')); [void]$it.SubItems.Add($b.Info); $it.Tag = $b; [void]$lv.Items.Add($it) } }
    & $fill
    $bar = New-Object Windows.Forms.FlowLayoutPanel; $bar.Dock = 'Fill'; $bar.Padding = New-Object Windows.Forms.Padding(12)
    $bRes = New-Btn 'Restore selected' $true; $bSnap = New-Btn 'Snapshot now' $false; $bOpen = New-Btn 'Open backup folder' $false
    $bRes.Add_Click({
            if ($lv.SelectedItems.Count -ne 1) { return }
            if ($script:IsLive -and (Test-GameRunning)) { [void][Windows.Forms.MessageBox]::Show('Close the game first.', $script:AppTitle); return }
            if ([Windows.Forms.MessageBox]::Show('Restore these files into your horse folder? Your current state is snapshotted first, so this can be undone.', $script:AppTitle, 'OKCancel', 'Question') -ne 'OK') { return }
            $n = Restore-Backup $lv.SelectedItems[0].Tag $script:CurPath
            Import-Folder $script:CurPath; $script:Status.Text = "Restored $n file(s)."; & $fill
        })
    $bSnap.Add_Click({ $p = New-Snapshot $script:CurPath 'manual'; $script:Status.Text = "Snapshot saved: $p"; & $fill })
    $bOpen.Add_Click({ [void](New-Item -ItemType Directory -Force -Path $script:BackupRoot); Start-Process explorer.exe -ArgumentList ('"' + $script:BackupRoot + '"') })
    $bar.Controls.AddRange(@($bRes, $bSnap, $bOpen))
    $dlg.Controls.Add($bar); $dlg.Controls.Add($lv)
    Finish-Form $dlg; [void]$dlg.ShowDialog($script:Form)
}

# =============================================================== savestate: model, chains, heal ====
# A ranch save (Games\<slot>\save*.json) keeps the same horse record in several lists and mentions its id in more places
# (staff, stored semen, competition entries, parents' offspring lists). "Chains" = the clean-up steps that belong together.
$script:SaveSecs = @(
    @{ Key = 'horses'; Label = 'Yard'; Kind = 'plain'; Prio = 0 },
    @{ Key = 'boardedHorses'; Label = 'Boarders'; Kind = 'plain'; Prio = 1 },
    @{ Key = 'liveriesTaken'; Label = 'Livery at yard'; Kind = 'wrap'; Prio = 2 },
    @{ Key = 'foalsAndPregnancies'; Label = 'Foals / pregnancies'; Kind = 'plain'; Prio = 3 },
    @{ Key = 'liveriesAvailable'; Label = 'Livery offers'; Kind = 'wrap'; Prio = 4 },
    @{ Key = 'traderHorses'; Label = 'For sale'; Kind = 'plain'; Prio = 5 },
    @{ Key = 'traderStuds'; Label = 'Studs for hire'; Kind = 'plain'; Prio = 6 },
    @{ Key = 'pastHorses'; Label = 'History'; Kind = 'plain'; Prio = 7 }
)
$script:LockedHorseKeys = @{
    uuid = 'The horse''s identity. Never change it by hand.'
    uuidFather = 'Use the "Set parents..." button - it also fixes the parents'' offspring lists.'
    uuidMother = 'Use the "Set parents..." button - it also fixes the parents'' offspring lists.'
    gender = 'Use the "Change gender..." button - a stallion''s stored semen depends on it.'
    whereabouts = 'Use "Remove from yard..." - it moves the horse between lists, not just the number.'
}
$script:FriendlyKeys = @{
    name = 'Name'; age = 'Age'; stableGroup = 'Stable group (-1 = none, 0-4)'; addedInRound = 'Arrived in round'; removedInRound = 'Left in round (-1 = still here)'
    bodyHue = 'Body colour hue (0 to 1)'; bodyBrightness = 'Body brightness (0 to 1)'; maneHue = 'Mane hue (0 to 1)'; maneBrightness = 'Mane brightness (0 to 1)'
    trust = 'Confidence'; strength = 'Strength'; endurance = 'Endurance'; strengthPotential = 'Strength potential'; endurancePotential = 'Endurance potential'
    exercise = 'Exercise'; bodyCondition = 'Body condition'; daysWithoutTraining = 'Days without training'; competitionPrizeMoney = 'Competition prize money'
    freshSemenPerDay = 'Fresh semen per day'; frozenSemenRatio = 'Frozen semen ratio'; itchySpot = 'Itchy spot (0-6)'; notes = 'Notes'
    money = 'Money'; moneyLastRound = 'Money last round'; prestige = 'Prestige'; round = 'Current round (day)'; yardName = 'Yard name'
}
function Remove-ByRef($list, $obj) { for ($i = $list.Count - 1; $i -ge 0; $i--) { if ([object]::ReferenceEquals($list[$i], $obj)) { $list.RemoveAt($i); return $true } }; return $false }
function Remove-IdFromList($list, [string]$id) { $n = 0; if ($null -eq $list) { return 0 }; for ($i = $list.Count - 1; $i -ge 0; $i--) { if ($list[$i] -is [string] -and $list[$i] -ceq $id) { $list.RemoveAt($i); $n++ } }; return $n }
function Test-ListHas($list, [string]$id) { if ($null -eq $list) { return $false }; foreach ($x in $list) { if ($x -is [string] -and $x -ceq $id) { return $true } }; return $false }
function Get-CleanName([string]$n) { return ([regex]::Replace($n, '<[^>]*>', '')).Trim() }
function Get-JIntValue($v) { return [int](ConvertTo-Double $v) }

# every horse record in the save, wherever it sits
function Get-SaveHorses($root) {
    $out = New-Object System.Collections.ArrayList
    foreach ($s in $script:SaveSecs) {
        $list = $root[$s.Key]; if ($list -isnot [System.Collections.IList]) { continue }
        foreach ($e in $list) {
            $o = if ($s.Kind -eq 'wrap') { $e['horse'] } else { $e }
            if ($o -isnot [System.Collections.IDictionary]) { continue }
            [void]$out.Add(@{ Sec = $s.Key; Label = $s.Label; Prio = $s.Prio; List = $list; Entry = $e; Obj = $o; Id = [string]$o['uuid']; Name = (Get-CleanName ([string]$o['name'])) })
        }
    }
    foreach ($sm in $root['storedSemen']) {
        $rc = $sm['requestCovers']; if ($rc -isnot [System.Collections.IList]) { continue }
        foreach ($e in $rc) { if ($e -is [System.Collections.IDictionary]) { [void]$out.Add(@{ Sec = 'requestCovers'; Label = 'Cover request'; Prio = 9; List = $rc; Entry = $e; Obj = $e; Id = [string]$e['uuid']; Name = (Get-CleanName ([string]$e['name'])) }) } }
    }
    return $out
}
function Find-SaveHorse($root, [string]$id, [string]$sec) {
    foreach ($h in (Get-SaveHorses $root)) { if ($h.Id -ceq $id -and ((-not $sec) -or $h.Sec -eq $sec)) { return $h } }
    return $null
}
function Get-SaveRefs($root, $h) {
    $id = $h.Id; $refs = New-Object System.Collections.ArrayList
    foreach ($st in $root['staff']) { if (Test-ListHas $st['assignedHorses'] $id) { [void]$refs.Add(@{ Kind = 'staff'; Obj = $st; Text = "Staff member '$($st['id'])' has this horse in their care list" }) } }
    foreach ($sm in $root['storedSemen']) { if ([string]$sm['stallionUuid'] -ceq $id) { [void]$refs.Add(@{ Kind = 'semen'; Obj = $sm; Text = 'The semen store holds an entry for this stallion' }) } }
    foreach ($ce in $root['competitionEntries']) { if (Test-ListHas $ce['horseUuids'] $id) { [void]$refs.Add(@{ Kind = 'entry'; Obj = $ce; Text = 'Entered in a competition' }) } }
    if ([string]$root['starterHorseUuid'] -ceq $id) { [void]$refs.Add(@{ Kind = 'starter'; Obj = $null; Text = 'This is registered as your starter horse' }) }
    foreach ($o in (Get-SaveHorses $root)) {
        if ($o.Obj -eq $h.Obj) { continue }
        if ([string]$o.Obj['uuidFather'] -ceq $id -or [string]$o.Obj['uuidMother'] -ceq $id) { [void]$refs.Add(@{ Kind = 'child'; Obj = $o.Obj; Text = "'$($o.Name)' ($($o.Label)) has this horse as a parent" }) }
    }
    foreach ($parId in @([string]$h.Obj['uuidFather'], [string]$h.Obj['uuidMother'])) {
        if (-not $parId) { continue }
        foreach ($p in (Get-SaveHorses $root)) { if ($p.Id -ceq $parId -and (Test-ListHas $p.Obj['uuidOffsprings'] $id)) { [void]$refs.Add(@{ Kind = 'parentList'; Obj = $p.Obj; Text = "Parent '$($p.Name)' lists this horse among their offspring" }); break } }
    }
    return $refs
}

function New-Step([string]$kind, [string]$title, [string]$why, [bool]$default, [hashtable]$extra) {
    $s = @{ Kind = $kind; Title = $title; Why = $why; Default = $default }
    if ($extra) { foreach ($k in $extra.Keys) { $s[$k] = $extra[$k] } }
    return $s
}
function Invoke-ChainStep($root, $st) {
    $id = [string]$st.Id
    switch ($st.Kind) {
        'moveToHistory' {
            $h = Find-SaveHorse $root $id $st.Sec; if (-not $h) { throw 'horse not found' }
            [void](Remove-ByRef $h.List $h.Entry)
            $o = $h.Obj; $o['whereabouts'] = New-JInt $st.Whereabouts; $o['removedInRound'] = $root['round']; $o['stableGroup'] = New-JInt -1
            [void]$root['pastHorses'].Add($o)
        }
        'bayKeep' {
            # keep a Ferry horse file so the horse can be re-imported later; never overwrites, never deletes
            $dir = $script:CurPath; if (-not $dir -or -not (Test-Path -LiteralPath $dir)) { throw 'no Ferry horses folder is open to keep a copy in' }
            $file = Join-Path $dir ($id + '.json'); if (Test-Path -LiteralPath $file) { return }
            $h = Find-SaveHorse $root $id $st.Sec; if (-not $h) { throw 'horse not found' }
            $copy = ConvertFrom-JsonLossless (ConvertTo-JsonLossless $h.Obj)
            $wrap = [ordered]@{ horseData = $copy; offspring = (New-Object System.Collections.ArrayList) }
            Write-FileSafe $file ((New-Object System.Text.UTF8Encoding($false)).GetBytes((ConvertTo-JsonLossless $wrap)))
        }
        'removeRecord' { $h = Find-SaveHorse $root $id $st.Sec; if (-not $h) { throw 'horse not found' }; [void](Remove-ByRef $h.List $h.Entry) }
        'addHorse' { [void]$root['horses'].Add($st.Obj) }
        'staffUnassign' { foreach ($s in $root['staff']) { [void](Remove-IdFromList $s['assignedHorses'] $id) } }
        'semenDrop' { $l = $root['storedSemen']; for ($i = $l.Count - 1; $i -ge 0; $i--) { if ([string]$l[$i]['stallionUuid'] -ceq $id) { $l.RemoveAt($i) } } }
        'entryDrop' { foreach ($ce in $root['competitionEntries']) { [void](Remove-IdFromList $ce['horseUuids'] $id) } }
        'parentListDrop' { foreach ($parId in $st.ParentIds) { foreach ($p in (Get-SaveHorses $root)) { if ($p.Id -ceq $parId) { [void](Remove-IdFromList $p.Obj['uuidOffsprings'] $id) } } } }
        'parentListAdd' { foreach ($parId in $st.ParentIds) { foreach ($p in (Get-SaveHorses $root)) { if ($p.Id -ceq $parId -and -not (Test-ListHas $p.Obj['uuidOffsprings'] $id)) { [void]$p.Obj['uuidOffsprings'].Add($id) } } } }
        'childBlank' { foreach ($o in (Get-SaveHorses $root)) { if ($o.Id -ceq $id) { continue }; foreach ($k in 'uuidFather', 'uuidMother') { if ([string]$o.Obj[$k] -ceq $id) { $o.Obj[$k] = '' } } } }
        'setField' { $h = Find-SaveHorse $root $id $st.Sec; if (-not $h) { throw 'horse not found' }; $h.Obj[$st.Field] = $st.Value }
        default { throw "unknown step $($st.Kind)" }
    }
}
function New-RemovePlan($root, $h, [bool]$erase) {
    $refs = Get-SaveRefs $root $h; $id = $h.Id; $steps = @(); $notes = @()
    $has = { param($k) @($refs | Where-Object { $_.Kind -eq $k }).Count }
    $bayDir = $script:CurPath; $bayHas = ($bayDir -and (Test-Path -LiteralPath (Join-Path $bayDir ($id + '.json'))))
    if ($bayHas) { $notes += 'A Ferry horse file for this horse already exists. It is not touched - removing a horse from a save never deletes Ferry files, so you can import it again later.' }
    elseif ($bayDir -and (Test-Path -LiteralPath $bayDir)) { $steps += New-Step 'bayKeep' 'Keep a copy in your Ferry horses (so it can come back)' 'Writes this horse as a normal Ferry horse file (<id>.json) into the Ferry horses folder, exactly as it is now, before anything changes. It never overwrites an existing file. With it you can edit the horse in Ferry mode and import it into a save again later. Removing a horse from a save never deletes Ferry files.' $true @{ Id = $id; Sec = $h.Sec } }
    if ($erase) { $steps += New-Step 'removeRecord' 'Delete the horse record' "Removes '$($h.Name)' from the $($h.Label) list. Nothing is kept: the horse will not show in your history or family tree any more." $true @{ Id = $id; Sec = $h.Sec } }
    else { $steps += New-Step 'moveToHistory' 'Move the horse to your history as SOLD' 'This is what the game does itself when a horse leaves the yard: the record moves from the yard list to the history list (whereabouts = sold, left in the current round). Family trees, statistics and offspring lists keep working.' $true @{ Id = $id; Sec = $h.Sec; Whereabouts = 3 } }
    if (& $has 'staff') { $steps += New-Step 'staffUnassign' 'Take the horse off the staff care lists' 'Staff keep a list of the horses they look after. The game itself leaves old ids in these lists, so this is optional tidying - but harmless.' $true @{ Id = $id } }
    if (& $has 'entry') { $steps += New-Step 'entryDrop' 'Withdraw the horse from competition entries' 'A competition entry for a horse that is no longer at the yard would be left hanging. This step is recommended.' $true @{ Id = $id } }
    if (& $has 'semen') {
        if ($erase) { $steps += New-Step 'semenDrop' 'Delete the stallion''s stored semen' 'The semen store points at the stallion by id. Once his record is gone that pointer has nothing to point to - in all 87 saves I checked, every semen entry belongs to a horse that still exists somewhere. This step is recommended.' $true @{ Id = $id } }
        else { $steps += New-Step 'semenDrop' 'Also delete the stallion''s stored semen' 'Optional. When you sell a stallion the game keeps his stored semen (it is still sellable), so by default this stays ticked OFF.' $false @{ Id = $id } }
    }
    if ($erase -and (& $has 'parentList')) { $steps += New-Step 'parentListDrop' 'Remove the horse from its parents'' offspring lists' 'Fathers and mothers keep a list of their foals. Without this the parents would still list a foal that no longer exists. (The game tolerates leftovers, so it is tidying.)' $true @{ Id = $id; ParentIds = @([string]$h.Obj['uuidFather'], [string]$h.Obj['uuidMother']) } }
    if ($erase -and (& $has 'child')) { $steps += New-Step 'childBlank' 'Blank the parent field of its children' 'Children store their father/mother by id. Blanking turns those into "unknown parent". The game copes with missing parents (4 fathers and 4 mothers in a real save already point to horses that are gone), so by default this stays OFF and the family memory is kept.' $false @{ Id = $id } }
    if (& $has 'starter') { $notes += 'This horse is your registered starter horse. In a real save the starter is already a history horse, so the game copes with that.' }
    $kids = @(Get-SaveHorses $root | Where-Object { $_.Sec -eq 'foalsAndPregnancies' -and [string]$_.Obj['uuidMother'] -ceq $id })
    if ($kids.Count) { $notes += "$($kids.Count) foal/pregnancy record(s) belong to this mare. They are left alone; delete them separately if you do not want them." }
    if (-not $erase -and $h.Sec -ne 'horses') { $notes += 'Only horses on the Yard list are normally "removed from the yard". For other lists, Erase is the right action.' }
    return @{ Steps = $steps; Notes = $notes }
}
function New-GenderPlan($root, $h, [int]$newGender) {
    $id = $h.Id; $old = Get-JIntValue $h.Obj['gender']; $refs = Get-SaveRefs $root $h; $steps = @(); $notes = @()
    $steps += New-Step 'setField' ('Set gender to ' + (Get-DexEntry 'Gender' $newGender).Name) 'Changes the gender number on the horse record.' $true @{ Id = $id; Sec = $h.Sec; Field = 'gender'; Value = (New-JInt $newGender) }
    if ($old -eq 1 -and $newGender -ne 1 -and @($refs | Where-Object { $_.Kind -eq 'semen' }).Count) { $steps += New-Step 'semenDrop' 'Delete the stored semen of the former stallion' 'Only stallions have semen. A mare or gelding with a semen-store entry makes no sense to the game. Recommended.' $true @{ Id = $id } }
    if ($old -ne 1 -and $newGender -eq 1) { $notes += 'A new stallion starts without stored semen. That is fine - semen is produced from the day on.' }
    $kids = @(Get-SaveHorses $root | Where-Object { [string]$_.Obj['uuidMother'] -ceq $id })
    if ($newGender -ne 0 -and $kids.Count) { $notes += "$($kids.Count) horse(s) have this horse as their MOTHER. After the change they would have a non-mare mother; that is only cosmetic in the family tree but may look odd." }
    $kids = @(Get-SaveHorses $root | Where-Object { [string]$_.Obj['uuidFather'] -ceq $id })
    if ($newGender -eq 0 -and $kids.Count) { $notes += "$($kids.Count) horse(s) have this horse as their FATHER. After the change they would have a mare as father." }
    return @{ Steps = $steps; Notes = $notes }
}
function New-ParentsPlan($root, $h, [string]$newFather, [string]$newMother) {
    $id = $h.Id; $steps = @(); $notes = @()
    $oldF = [string]$h.Obj['uuidFather']; $oldM = [string]$h.Obj['uuidMother']
    if ($newFather -ceq $oldF -and $newMother -ceq $oldM) { return @{ Steps = @(); Notes = @('Nothing to change.') } }
    $steps += New-Step 'setField' 'Set the father field' "Father id becomes '$(if ($newFather) { $newFather.Substring(0, [Math]::Min(8, $newFather.Length)) } else { 'none' })'." $true @{ Id = $id; Sec = $h.Sec; Field = 'uuidFather'; Value = $newFather }
    $steps += New-Step 'setField' 'Set the mother field' "Mother id becomes '$(if ($newMother) { $newMother.Substring(0, [Math]::Min(8, $newMother.Length)) } else { 'none' })'." $true @{ Id = $id; Sec = $h.Sec; Field = 'uuidMother'; Value = $newMother }
    $drop = @(); if ($oldF -and $oldF -cne $newFather) { $drop += $oldF }; if ($oldM -and $oldM -cne $newMother) { $drop += $oldM }
    if ($drop.Count) { $steps += New-Step 'parentListDrop' 'Remove the horse from its OLD parents'' offspring lists' 'Each parent keeps a list of its foals. The old parents must stop listing this horse, or the family tree contradicts itself.' $true @{ Id = $id; ParentIds = $drop } }
    $add = @(); if ($newFather -and $newFather -cne $oldF) { $add += $newFather }; if ($newMother -and $newMother -cne $oldM) { $add += $newMother }
    if ($add.Count) { $steps += New-Step 'parentListAdd' 'Add the horse to its NEW parents'' offspring lists' 'The new parents must list this horse as a foal. (Parents that are not in this save are skipped.)' $true @{ Id = $id; ParentIds = $add } }
    return @{ Steps = $steps; Notes = $notes }
}

# ---- save-level health check (Heal) ----
function Test-SaveProblems($root, $model) {
    $f = New-Object System.Collections.ArrayList
    if ($model -and $model.ValidationState -ne 'ok') { [void]$f.Add(@{ Sev = 'fix'; Kind = 'validation'; Title = $(if ($model.ValidationState -eq 'missing') { 'validation.txt is missing for this save' } else { 'validation.txt does not match this save file' }); Why = 'The game stores a checksum next to every save. It does not match the file as it is now (the file was changed outside the game, or the game stopped in the middle of saving). Fix: write a fresh checksum when you press Save.'; Default = $true; Data = $model }) }
    $all = Get-SaveHorses $root
    $plain = @($all | Where-Object { $_.Sec -ne 'requestCovers' })
    $ids = @{}; foreach ($h in $all) { if ($h.Id) { $ids[$h.Id] = $true } }
    $yard = @{}; foreach ($h in $plain) { if ($h.Sec -in 'horses', 'boardedHorses', 'liveriesTaken') { $yard[$h.Id] = $true } }
    # 1 duplicate ids
    $byId = @{}; foreach ($h in $plain) { if (-not $byId.ContainsKey($h.Id)) { $byId[$h.Id] = New-Object System.Collections.ArrayList }; [void]$byId[$h.Id].Add($h) }
    foreach ($k in $byId.Keys) {
        if ($byId[$k].Count -lt 2 -or -not $k) { continue }
        $sorted = @($byId[$k] | Sort-Object { $_.Prio })
        for ($i = 1; $i -lt $sorted.Count; $i++) { [void]$f.Add(@{ Sev = 'fix'; Kind = 'dupe'; Title = "'$($sorted[$i].Name)' exists twice (also in $($sorted[0].Label))"; Why = "The same horse id appears in '$($sorted[$i].Label)' and '$($sorted[0].Label)'. The game expects one record per id. Fix: remove the copy in '$($sorted[$i].Label)'."; Default = $true; Data = $sorted[$i] }) }
    }
    # 2 semen entries for horses that exist nowhere
    foreach ($sm in $root['storedSemen']) { $u = [string]$sm['stallionUuid']; if (-not $ids.ContainsKey($u)) { [void]$f.Add(@{ Sev = 'fix'; Kind = 'semenOrphan'; Title = "Stored semen of an unknown stallion ($($u.Substring(0, [Math]::Min(8, $u.Length))))"; Why = 'This semen entry points to a stallion that is in no list of the save. In every healthy save I checked, each semen entry belongs to a horse that still exists (even in history). Fix: delete the entry.'; Default = $true; Data = $sm }) } }
    # 3 competition entries for horses not at the yard
    foreach ($ce in $root['competitionEntries']) { foreach ($u in @($ce['horseUuids'])) { if (-not $yard.ContainsKey([string]$u)) { [void]$f.Add(@{ Sev = 'fix'; Kind = 'entryGhost'; Title = "Competition entry for a horse that is not at the yard ($(([string]$u).Substring(0, [Math]::Min(8, ([string]$u).Length))))"; Why = 'Entries should only exist for horses at the yard. Fix: withdraw the entry.'; Default = $true; Data = @{ List = $ce['horseUuids']; Id = [string]$u } }) } } }
    # 4 yard horse integrity
    foreach ($h in ($plain | Where-Object { $_.Sec -eq 'horses' })) {
        $o = $h.Obj
        if ((Get-JIntValue $o['whereabouts']) -ne 0) { [void]$f.Add(@{ Sev = 'fix'; Kind = 'yardWhere'; Title = "'$($h.Name)' is on the yard list but not marked 'At the yard'"; Why = 'Horses on the yard list should have whereabouts = at the yard (0). Fix: set it to 0.'; Default = $true; Data = $o }) }
        $sg = Get-JIntValue $o['stableGroup']; if ($sg -lt -1 -or $sg -gt 4) { [void]$f.Add(@{ Sev = 'fix'; Kind = 'stableRange'; Title = "'$($h.Name)' has stable group $sg (valid: -1 to 4)"; Why = 'The game has 5 stable groups. Fix: set it to -1 (no group).'; Default = $true; Data = $o }) }
    }
    foreach ($h in $plain) {
        $o = $h.Obj
        $real = @($o['uuidOffsprings'] | Where-Object { $_ -is [string] -and $_ -cne 'customer' })
        if ($real.Count -ne @($real | Select-Object -Unique).Count) { [void]$f.Add(@{ Sev = 'fix'; Kind = 'offspringDupes'; Title = "'$($h.Name)' lists the same foal more than once"; Why = 'Fix: keep each foal once (the "customer" placeholders for sold foals are left alone).'; Default = $true; Data = $o }) }
        if ($h.Id -and ([string]$o['uuidFather'] -ceq $h.Id -or [string]$o['uuidMother'] -ceq $h.Id)) { [void]$f.Add(@{ Sev = 'fix'; Kind = 'selfParent'; Title = "'$($h.Name)' is its own parent"; Why = 'Fix: blank the parent field that points at itself.'; Default = $true; Data = $o }) }
        if (-not $h.Id) { [void]$f.Add(@{ Sev = 'info'; Kind = 'noId'; Title = "A horse record without an id ('$($h.Name)') in $($h.Label)"; Why = 'I cannot repair this automatically.'; Default = $false }) }
    }
    # 5 normal-but-optional
    $ghost = 0; foreach ($st in $root['staff']) { foreach ($u in @($st['assignedHorses'])) { if (-not $ids.ContainsKey([string]$u)) { $ghost++ } } }
    if ($ghost) { [void]$f.Add(@{ Sev = 'optional'; Kind = 'staffGhost'; Title = "$ghost staff care entr$(if ($ghost -eq 1) { 'y points' } else { 'ies point' }) to horses that no longer exist"; Why = 'Normal: the game itself leaves these behind (about 30 per save in real saves). Tidying them is harmless but not needed.'; Default = $false; Data = $null }) }
    $sold = 0; foreach ($sm in $root['storedSemen']) { if ($ids.ContainsKey([string]$sm['stallionUuid']) -and -not $yard.ContainsKey([string]$sm['stallionUuid'])) { $sold++ } }
    if ($sold) { [void]$f.Add(@{ Sev = 'info'; Kind = 'semenSold'; Title = "$sold stored semen entr$(if ($sold -eq 1) { 'y belongs' } else { 'ies belong' }) to stallions that left the yard"; Why = 'Normal: sold stallions keep their stored semen.'; Default = $false }) }
    $dang = 0; foreach ($h in $plain) { foreach ($k in 'uuidFather', 'uuidMother') { $u = [string]$h.Obj[$k]; if ($u -and -not $ids.ContainsKey($u)) { $dang++ } } }
    if ($dang) { [void]$f.Add(@{ Sev = 'info'; Kind = 'danglingParents'; Title = "$dang parent link(s) point to horses that are not in this save"; Why = 'Normal: foreign or very old parents. The game copes with it.'; Default = $false }) }
    return $f
}
function Invoke-SaveFix($root, $fd) {
    switch ($fd.Kind) {
        'dupe' { [void](Remove-ByRef $fd.Data.List $fd.Data.Entry) }
        'semenOrphan' { [void](Remove-ByRef $root['storedSemen'] $fd.Data) }
        'entryGhost' { [void](Remove-IdFromList $fd.Data.List $fd.Data.Id) }
        'yardWhere' { $fd.Data['whereabouts'] = New-JInt 0 }
        'stableRange' { $fd.Data['stableGroup'] = New-JInt -1 }
        'offspringDupes' { $l = $fd.Data['uuidOffsprings']; $seen = @{}; for ($i = 0; $i -lt $l.Count; $i++) { $u = $l[$i]; if ($u -is [string] -and $u -cne 'customer') { if ($seen.ContainsKey($u)) { $l.RemoveAt($i); $i-- } else { $seen[$u] = $true } } } }
        'selfParent' { $id = [string]$fd.Data['uuid']; foreach ($k in 'uuidFather', 'uuidMother') { if ([string]$fd.Data[$k] -ceq $id) { $fd.Data[$k] = '' } } }
        'validation' { }   # nothing to change in memory: Save-SaveModel always writes a fresh validation.txt
        'staffGhost' {
            $ids = @{}; foreach ($h in (Get-SaveHorses $root)) { $ids[$h.Id] = $true }
            foreach ($st in $root['staff']) { $l = $st['assignedHorses']; for ($i = $l.Count - 1; $i -ge 0; $i--) { if (-not $ids.ContainsKey([string]$l[$i])) { $l.RemoveAt($i) } } }
        }
        default { throw "no fix for $($fd.Kind)" }
    }
}

# ---- save files: find, check, back up, write ----
function Get-SaveFiles([string]$gamesDir) {
    $out = @()
    if (-not $gamesDir -or -not (Test-Path -LiteralPath $gamesDir)) { return $out }
    foreach ($slot in Get-ChildItem -LiteralPath $gamesDir -Directory) {
        foreach ($f in Get-ChildItem -LiteralPath $slot.FullName -File | Where-Object { $_.Name -match '^save\d*\.json$' }) {
            $n = if ($f.Name -match '^save(\d+)\.json$') { [int]$Matches[1] } else { [int]::MaxValue }
            $out += @{ Slot = $slot.Name; Name = $f.Name; Path = $f.FullName; N = $n; Len = $f.Length; When = $f.LastWriteTime }
        }
    }
    return $out
}
function Get-ValidationPath([string]$savePath) {
    $n = [IO.Path]::GetFileName($savePath); $d = Split-Path $savePath -Parent
    if ($n -match '^save(\d*)\.json$') { return (Join-Path $d ('validation' + $Matches[1] + '.txt')) }
    return $null
}
function Test-SaveFileQuick([string]$path) {
    try {
        $fs = [IO.File]::OpenRead($path)
        try {
            if ($fs.Length -lt 200) { return 'file is too small' }
            $head = New-Object byte[] 4096; $n = $fs.Read($head, 0, 4096)
            if (Test-AllZero ($head[0..($n - 1)])) { return 'file is filled with zero bytes (damaged)' }
            if ($head[0] -ne 0x7B -and -not ($head[0] -eq 0xEF -and $head[3] -eq 0x7B)) { return 'file does not start like a JSON save' }
            $fs.Seek(-([Math]::Min(64, $fs.Length)), 'End') | Out-Null; $tail = New-Object byte[] ([Math]::Min(64, $fs.Length)); [void]$fs.Read($tail, 0, $tail.Length)
            $t = ([Text.Encoding]::ASCII.GetString($tail)).TrimEnd("`r", "`n", ' ', [char]0)
            if (-not $t.EndsWith('}')) { return 'file ends in the middle (truncated)' }
        } finally { $fs.Dispose() }
    } catch { return $_.Exception.Message }
    return $null
}
# validation.txt = lowercase hex of HMAC-SHA256(raw save bytes), key = the game's own constant (found in GameAssembly metadata,
# verified against 79 of 82 real saves). 64 characters, no trailing newline.
function Get-SaveValidation([byte[]]$bytes) {
    $h = New-Object System.Security.Cryptography.HMACSHA256 (, [Text.Encoding]::ASCII.GetBytes('someVeryTastyPepper'))
    try { return (($h.ComputeHash($bytes) | ForEach-Object { $_.ToString('x2') }) -join '') } finally { $h.Dispose() }
}
function Get-ValidationState([string]$savePath, [byte[]]$bytes) {
    $vp = Get-ValidationPath $savePath
    if (-not $vp -or -not (Test-Path -LiteralPath $vp)) { return 'missing' }
    $have = ([IO.File]::ReadAllText($vp)).Trim().ToLower()
    if ($have -ceq (Get-SaveValidation $bytes)) { return 'ok' } else { return 'mismatch' }
}
function Open-SaveModel([string]$path) {
    $why = Test-SaveFileQuick $path; if ($why) { throw $why }
    $bytes = [IO.File]::ReadAllBytes($path)
    $text = (New-Object System.Text.UTF8Encoding($false)).GetString($bytes)
    $root = ConvertFrom-JsonLossless $text
    if ($root -isnot [System.Collections.IDictionary] -or $root['horses'] -isnot [System.Collections.IList]) { throw 'not a ranch save (no horses list)' }
    $vp = Get-ValidationPath $path
    return @{ Path = $path; Root = $root; Text = $text; Dirty = $false; ValidationPath = $vp; HasValidation = [bool]($vp -and (Test-Path -LiteralPath $vp)); ValidationState = (Get-ValidationState $path $bytes) }
}
function Find-SaveReplacement([string]$path) {
    $dir = Split-Path $path -Parent; $cands = @()
    foreach ($f in Get-ChildItem -LiteralPath $dir -File | Where-Object { $_.Name -match '^save(\d+)\.json$' -and $_.FullName -ne $path }) { if (-not (Test-SaveFileQuick $f.FullName)) { $cands += @{ Path = $f.FullName; N = [int]([regex]::Match($f.Name, '\d+').Value); When = $f.LastWriteTime } } }
    foreach ($c in ($cands | Sort-Object { $_.N } -Descending | Select-Object -First 3)) { try { $m = Open-SaveModel $c.Path; return @{ Path = $c.Path; N = $c.N; Round = $m.Root['round'].Raw; When = $c.When } } catch {} }
    return $null
}
function Backup-SaveFile([string]$path) {
    $slot = Split-Path (Split-Path $path -Parent) -Leaf
    $dir = Join-Path $script:BackupRoot ('Saves\' + $slot + '\' + (Get-Date -Format 'yyyyMMdd-HHmmss-fff'))
    [void](New-Item -ItemType Directory -Force -Path $dir)
    if (Test-Path -LiteralPath $path) { Copy-Item -LiteralPath $path -Destination $dir -Force }
    $vp = Get-ValidationPath $path; if ($vp -and (Test-Path -LiteralPath $vp)) { Copy-Item -LiteralPath $vp -Destination $dir -Force }
    [IO.File]::WriteAllText((Join-Path $dir 'origin.txt'), $path, (New-Object System.Text.UTF8Encoding($false)))
    return $dir
}
function Save-SaveModel($m) {
    $text = ConvertTo-JsonLossless $m.Root
    [void](ConvertFrom-JsonLossless $text)
    $bak = Backup-SaveFile $m.Path
    $bytes = (New-Object System.Text.UTF8Encoding($false)).GetBytes($text)
    Write-FileSafe $m.Path $bytes
    $vp = Get-ValidationPath $m.Path
    if ($vp) { Write-FileSafe $vp ([Text.Encoding]::ASCII.GetBytes((Get-SaveValidation $bytes))); $m.HasValidation = $true; $m.ValidationPath = $vp }
    $m.Text = $text; $m.Dirty = $false; $m.ValidationState = 'ok'
    return $bak
}
function Restore-SaveFromSibling([string]$path, [string]$src) {
    [void](Backup-SaveFile $path)
    $bytes = [IO.File]::ReadAllBytes($src)
    Write-FileSafe $path $bytes
    $v2 = Get-ValidationPath $path
    if ($v2) { Write-FileSafe $v2 ([Text.Encoding]::ASCII.GetBytes((Get-SaveValidation $bytes))) }
}
function Test-LiveSavePath([string]$path) {
    $liveSaves = Split-Path $script:LiveDefault -Parent
    return $path.StartsWith($liveSaves, [StringComparison]::OrdinalIgnoreCase)
}

# ---- generic value grid helpers ----
function Get-Leaves($o, [object[]]$path, [hashtable]$skip, $out) {
    if ($o -is [System.Collections.IDictionary]) { foreach ($k in @($o.Keys)) { if ($path.Count -eq 0 -and $skip.ContainsKey($k) -and $skip[$k] -eq 'hide') { continue }; Get-Leaves $o[$k] ($path + $k) $skip $out } }
    elseif ($o -is [System.Collections.IList]) { for ($i = 0; $i -lt $o.Count; $i++) { Get-Leaves $o[$i] ($path + $i) $skip $out } }
    else { [void]$out.Add(@{ Path = $path; Val = $o }) }
}
function Format-LeafKey([object[]]$path) {
    $s = ''; foreach ($p in $path) { if ($p -is [int]) { $s += "[$p]" } else { $s += $(if ($s) { '.' } else { '' }) + $p } }
    return $s
}
function Get-LeafMeaning([object[]]$path, $val) {
    $last = [string]$path[$path.Count - 1]
    if ($path.Count -ge 3 -and $path[0] -eq 'personalities' -and $last -eq 'type') { return (Get-DexEntry 'Personality' $val).Name }
    if ($path.Count -ge 3 -and $path[0] -eq 'medicalConditions' -and $last -eq 'type') { return (Get-DexEntry 'Medical' $val).Name }
    if ($path.Count -eq 2 -and $path[0] -eq 'experiencePerDiscipline') { return (Get-DexEntry 'Discipline' $path[1]).Name }
    if ($path.Count -eq 2 -and $path[0] -eq 'activitiesToday') { return (Get-DexEntry 'Activity' $val).Name }
    if ($path.Count -eq 2 -and $path[0] -eq 'tack') { return (Get-DexEntry 'Tack' $path[1]).Name }
    if ($path.Count -eq 1 -and $path[0] -eq 'gender') { return (Get-DexEntry 'Gender' $val).Name }
    if ($path.Count -eq 1 -and $path[0] -eq 'whereabouts') { return (Get-DexEntry 'Status' $val).Name }
    if ($path.Count -eq 1 -and $script:FriendlyKeys.ContainsKey($last)) { return $script:FriendlyKeys[$last] }
    return ''
}
function Set-LeafFromText($obj, [object[]]$path, [string]$text) {
    $parent = Get-ParentByPath $obj $path; $leaf = $path[$path.Count - 1]; $old = $parent[$leaf]
    if ($old -is [bool]) {
        if ($text -match '^(true|yes|1|on)$') { $parent[$leaf] = $true } elseif ($text -match '^(false|no|0|off)$') { $parent[$leaf] = $false } else { return 'Type true or false.' }
    } elseif ($old -is [JNum]) {
        $isFloat = ($old.Raw -match '[\.eE]')
        $d = 0.0
        if (-not [double]::TryParse($text.Trim(), [Globalization.NumberStyles]::Float, $script:Inv, [ref]$d)) { return 'Type a number (use . for decimals).' }
        if ($isFloat) { $parent[$leaf] = New-JFloat $d }
        else { if ($d -ne [Math]::Floor($d) -or [Math]::Abs($d) -gt 2000000000) { return 'This field needs a whole number.' }; $parent[$leaf] = New-JInt ([int]$d) }
    } elseif ($old -is [string]) { $parent[$leaf] = $text }
    else { return 'This value cannot be edited here.' }
    return $null
}

# =============================================================== history: versions + readable diff ====
# Diff works on the parsed structure, not on raw text: fields are compared by name, list items by uuid/id,
# so a 1 MB save gives a short readable list ("@@ horses > Argo @@  - trust: 40  + trust: 60").
function Format-DiffValue($v) {
    if ($null -eq $v) { return 'null' }
    if ($v -is [bool]) { return $(if ($v) { 'true' } else { 'false' }) }
    if ($v -is [JNum]) { return $v.Raw }
    if ($v -is [string]) { $s = '"' + $v + '"'; if ($s.Length -gt 120) { $s = $s.Substring(0, 117) + '..."' }; return $s }
    $t = [regex]::Replace((ConvertTo-JsonLossless $v), '\s*\n\s*', ' '); if ($t.Length -gt 140) { $t = $t.Substring(0, 137) + '...' }; return $t
}
function Get-NodeKey($e) {
    if ($e -is [System.Collections.IDictionary]) {
        if ($e.Contains('uuid') -and $e['uuid'] -is [string] -and $e['uuid']) { return 'uuid' }
        if ($e.Contains('id') -and $e['id'] -is [string] -and $e['id']) { return 'id' }
    }
    return $null
}
function Get-NodeLabel($e) {
    if ($e -isnot [System.Collections.IDictionary]) { return '' }
    $n = ''
    if ($e.Contains('name') -and $e['name'] -is [string]) { $n = Get-CleanName $e['name'] }
    if (-not $n -and $e.Contains('id') -and $e['id'] -is [string]) { $n = [string]$e['id'] }
    if (-not $n -and $e.Contains('uuid') -and $e['uuid'] -is [string]) { $u = [string]$e['uuid']; $n = $u.Substring(0, [Math]::Min(8, $u.Length)) }
    return $n
}
function Add-Diff($out, [string]$kind, [string]$ctx, [string]$path, $old, $new) {
    if (-not $ctx) { $ctx = '(top level)' }
    [void]$out.Add(@{ Kind = $kind; Ctx = $ctx; Path = $path; Old = $old; New = $new })
}
function Test-ScalarEqual($a, $b) {
    if ($null -eq $a -or $null -eq $b) { return ($null -eq $a -and $null -eq $b) }
    if ($a -is [JNum] -and $b -is [JNum]) { return ($a.Raw -ceq $b.Raw) -or ((ConvertTo-Double $a) -eq (ConvertTo-Double $b)) }
    if ($a -is [string] -and $b -is [string]) { return ($a -ceq $b) }
    if ($a -is [bool] -and $b -is [bool]) { return ($a -eq $b) }
    return $false
}
function Compare-JList($a, $b, [string]$path, [string]$ctx, $out) {
    $key = $null
    if ($a.Count) { $key = Get-NodeKey $a[0] }; if (-not $key -and $b.Count) { $key = Get-NodeKey $b[0] }
    $keyed = [bool]$key; $ma = @{}; $mb = @{}
    if ($keyed) {
        foreach ($e in $a) { if ((Get-NodeKey $e) -ne $key -or $ma.ContainsKey([string]$e[$key])) { $keyed = $false; break }; $ma[[string]$e[$key]] = $e }
        if ($keyed) { foreach ($e in $b) { if ((Get-NodeKey $e) -ne $key -or $mb.ContainsKey([string]$e[$key])) { $keyed = $false; break }; $mb[[string]$e[$key]] = $e } }
    }
    $listCtx = $(if ($ctx) { "$ctx > $path" } else { $path })
    if ($keyed) {
        foreach ($e in $b) {
            $id = [string]$e[$key]; $label = Get-NodeLabel $e
            if ($ma.ContainsKey($id)) { Compare-JNode $ma[$id] $e '' $(if ($ctx) { "$ctx > $label" } else { "$path > $label" }) $out }
            else { Add-Diff $out 'add' ($listCtx + ' (entries)') ('[' + $label + ']') $null $e }
        }
        foreach ($e in $a) { if (-not $mb.ContainsKey([string]$e[$key])) { Add-Diff $out 'del' ($listCtx + ' (entries)') ('[' + (Get-NodeLabel $e) + ']') $e $null } }
        return
    }
    $allStr = $true; foreach ($e in @($a) + @($b)) { if ($e -isnot [string]) { $allStr = $false; break } }
    if ($allStr) {
        $ca = @{}; foreach ($e in $a) { $ca[$e] = 1 + [int]$ca[$e] }; $cb = @{}; foreach ($e in $b) { $cb[$e] = 1 + [int]$cb[$e] }
        foreach ($k in @($ca.Keys) + @($cb.Keys) | Select-Object -Unique) {
            $d = [int]$cb[$k] - [int]$ca[$k]
            if ($d -gt 0) { Add-Diff $out 'add' $ctx ($path + '[]') $null ($(if ($d -gt 1) { "$k  (x$d)" } else { $k })) }
            elseif ($d -lt 0) { Add-Diff $out 'del' $ctx ($path + '[]') ($(if ($d -lt -1) { "$k  (x$(-$d))" } else { $k })) $null }
        }
        return
    }
    $n = [Math]::Max($a.Count, $b.Count)
    for ($i = 0; $i -lt $n; $i++) {
        $p = $path + "[$i]"
        if ($i -ge $a.Count) { Add-Diff $out 'add' $ctx $p $null $b[$i] }
        elseif ($i -ge $b.Count) { Add-Diff $out 'del' $ctx $p $a[$i] $null }
        else { Compare-JNode $a[$i] $b[$i] $p $ctx $out }
    }
}
function Compare-JNode($a, $b, [string]$path, [string]$ctx, $out) {
    $da = $a -is [System.Collections.IDictionary]; $db = $b -is [System.Collections.IDictionary]
    if ($da -and $db) {
        foreach ($k in $b.Keys) {
            $p = $(if ($path) { "$path.$k" } else { [string]$k })
            if ($a.Contains($k)) { Compare-JNode $a[$k] $b[$k] $p $ctx $out } else { Add-Diff $out 'add' $ctx $p $null $b[$k] }
        }
        foreach ($k in $a.Keys) { if (-not $b.Contains($k)) { Add-Diff $out 'del' $ctx $(if ($path) { "$path.$k" } else { [string]$k }) $a[$k] $null } }
        return
    }
    $la = $a -is [System.Collections.IList]; $lb = $b -is [System.Collections.IList]
    if ($la -and $lb) { Compare-JList $a $b $path $ctx $out; return }
    if ($da -or $db -or $la -or $lb) { Add-Diff $out 'mod' $ctx $path $a $b; return }
    if (-not (Test-ScalarEqual $a $b)) { Add-Diff $out 'mod' $ctx $path $a $b }
}
function Get-StampTime([string]$name) { try { return [datetime]::ParseExact($name.Substring(0, 15), 'yyyyMMdd-HHmmss', $null) } catch { return $null } }
function New-Ver([string]$kind, [string]$label, $when, [string]$src, [string]$entry) { return @{ Kind = $kind; Label = $label; When = $when; Src = $src; Entry = $entry; Id = "$kind|$src|$entry" } }
function Get-HorseVersions($rec) {
    $id = [string]$rec.Root['horseData']['uuid']; $v = New-Object System.Collections.ArrayList
    [void]$v.Add((New-Ver 'memory' $(if ($rec.Dirty) { 'Current - with your unsaved edits' } else { 'Current - same as the file on disk' }) (Get-Date) '' ''))
    if ($rec.Dirty) { [void]$v.Add((New-Ver 'file' 'On disk now (last saved)' (Get-Item -LiteralPath $rec.Path).LastWriteTime $rec.Path '')) }
    $ed = Join-Path $script:BackupRoot 'Edits'
    if (Test-Path -LiteralPath $ed) {
        foreach ($d in Get-ChildItem -LiteralPath $ed -Directory | Sort-Object Name -Descending) {
            $f = Join-Path $d.FullName ($id + '.json')
            if (Test-Path -LiteralPath $f) { $t = Get-StampTime $d.Name; if (-not $t) { $t = $d.LastWriteTime }; [void]$v.Add((New-Ver 'file' ('Before a change - ' + $t.ToString('yyyy-MM-dd HH:mm')) $t $f '')) }
        }
    }
    $sd = Join-Path $script:BackupRoot 'Snapshots'
    if (Test-Path -LiteralPath $sd) {
        Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
        foreach ($z in Get-ChildItem -LiteralPath $sd -Filter *.zip | Sort-Object Name -Descending | Select-Object -First 25) {
            try {
                $zip = [IO.Compression.ZipFile]::OpenRead($z.FullName)
                try { foreach ($e in $zip.Entries) { if ($e.FullName -eq ($id + '.json')) { $t = Get-StampTime ($z.Name -replace '^Horses-', ''); if (-not $t) { $t = $z.LastWriteTime }; $why = if ($z.Name -match '-(auto|manual|before-[a-z]+)\.zip$') { $Matches[1] } else { 'snapshot' }; [void]$v.Add((New-Ver 'zip' ("Snapshot ($why) - " + $t.ToString('yyyy-MM-dd HH:mm')) $t $z.FullName $e.FullName)); break } } } finally { $zip.Dispose() }
            } catch {}
        }
    }
    return @($v | Select-Object -First 60)
}
function Get-SaveVersions($m) {
    $v = New-Object System.Collections.ArrayList
    [void]$v.Add((New-Ver 'memory' $(if ($m.Dirty) { 'Current - with your unsaved edits' } else { 'Current - same as the file on disk' }) (Get-Date) '' ''))
    if ($m.Dirty) { [void]$v.Add((New-Ver 'file' 'On disk now (last saved)' (Get-Item -LiteralPath $m.Path).LastWriteTime $m.Path '')) }
    $slot = Split-Path (Split-Path $m.Path -Parent) -Leaf; $leaf = Split-Path $m.Path -Leaf
    $sv = Join-Path $script:BackupRoot ('Saves\' + $slot)
    if (Test-Path -LiteralPath $sv) {
        foreach ($d in Get-ChildItem -LiteralPath $sv -Directory | Sort-Object Name -Descending) {
            $o = Join-Path $d.FullName 'origin.txt'; $f = Join-Path $d.FullName $leaf
            if ((Test-Path -LiteralPath $o) -and (Test-Path -LiteralPath $f) -and ([IO.File]::ReadAllText($o).Trim() -ieq $m.Path)) { $t = Get-StampTime $d.Name; if (-not $t) { $t = $d.LastWriteTime }; [void]$v.Add((New-Ver 'file' ('Before a change - ' + $t.ToString('yyyy-MM-dd HH:mm')) $t $f '')) }
        }
    }
    foreach ($s in (Get-SaveFiles (Split-Path (Split-Path $m.Path -Parent) -Parent) | Where-Object { $_.Slot -eq $slot -and $_.Path -ne $m.Path } | Sort-Object { $_.N } -Descending | Select-Object -First 25)) {
        [void]$v.Add((New-Ver 'file' ('Autosave ' + $s.Name + ' - ' + $s.When.ToString('yyyy-MM-dd HH:mm')) $s.When $s.Path ''))
    }
    return @($v)
}
function Read-VersionRoot($ver, $liveRoot, [bool]$isSave) {
    switch ($ver.Kind) {
        'memory' { return $liveRoot }
        'file' {
            if ($isSave) { $why = Test-SaveFileQuick $ver.Src; if ($why) { throw "$($ver.Label): $why" } }
            $b = [IO.File]::ReadAllBytes($ver.Src); if (Test-AllZero $b) { throw "$($ver.Label): the file is empty or damaged" }
            return (ConvertFrom-JsonLossless ((New-Object System.Text.UTF8Encoding($false)).GetString($b)))
        }
        'zip' {
            Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
            $zip = [IO.Compression.ZipFile]::OpenRead($ver.Src)
            try {
                $e = $zip.GetEntry($ver.Entry); $s = $e.Open(); $ms = New-Object IO.MemoryStream
                try { $s.CopyTo($ms) } finally { $s.Dispose() }
                $b = $ms.ToArray(); if (Test-AllZero $b) { throw "$($ver.Label): the copy is empty or damaged" }
                return (ConvertFrom-JsonLossless ((New-Object System.Text.UTF8Encoding($false)).GetString($b)))
            } finally { $zip.Dispose() }
        }
    }
}
function Show-DiffInto($g, $diffs, [string]$headline, [string]$leftTitle = 'Before', [string]$rightTitle = 'After') {
    $g.SuspendLayout(); $g.Rows.Clear()
    $g.Columns[1].HeaderText = $leftTitle; $g.Columns[2].HeaderText = $rightTitle
    $redBg = Get-Col 'FFE3E0'; $grnBg = Get-Col 'DDF5E6'; $hunkBg = Get-Col 'E8E3F9'; $hunkFg = Get-Col '5A52A8'; $gapBg = Get-Col 'F1F1F4'
    $monoB = New-Object Drawing.Font('Consolas', 9.5, [Drawing.FontStyle]::Bold)
    if ($diffs.Count -eq 0) { $i = $g.Rows.Add($(if ($headline) { $headline } else { 'No differences.' }), '', ''); $g.Rows[$i].DefaultCellStyle.ForeColor = $script:Muted; $g.ResumeLayout(); return }
    $order = New-Object System.Collections.ArrayList; $by = @{}
    foreach ($d in $diffs) { if (-not $by.ContainsKey($d.Ctx)) { $by[$d.Ctx] = New-Object System.Collections.ArrayList; [void]$order.Add($d.Ctx) }; [void]$by[$d.Ctx].Add($d) }
    $cap = 3000
    foreach ($c in $order) {
        if ($g.Rows.Count -gt $cap) { [void]$g.Rows.Add("... more changes not shown (limit $cap rows). Compare with a nearer version to see the rest.", '', ''); break }
        $i = $g.Rows.Add("@@ $c @@", '', ''); $r = $g.Rows[$i]; $r.DefaultCellStyle.BackColor = $hunkBg; $r.DefaultCellStyle.ForeColor = $hunkFg; $r.DefaultCellStyle.Font = $monoB
        foreach ($d in $by[$c]) {
            $l = if ($d.Kind -eq 'add') { '' } else { Format-DiffValue $d.Old }; $rv = if ($d.Kind -eq 'del') { '' } else { Format-DiffValue $d.New }
            $i = $g.Rows.Add([string]$d.Path, $l, $rv); $r = $g.Rows[$i]
            $r.Cells[1].Style.BackColor = $(if ($d.Kind -eq 'add') { $gapBg } else { $redBg }); $r.Cells[2].Style.BackColor = $(if ($d.Kind -eq 'del') { $gapBg } else { $grnBg })
            $r.Cells[1].Style.ForeColor = Get-Col '9B2C2C'; $r.Cells[2].Style.ForeColor = Get-Col '256B45'
        }
    }
    $g.ResumeLayout()
}function Update-HistoryView {
    $h = $script:Hist; $i = $h.Combo.SelectedIndex; if ($i -lt 0) { return }
    $ver = $h.Vers[$i]; $h.Idx = $i
    $h.Older.Enabled = ($i -lt $h.Vers.Count - 1); $h.Newer.Enabled = ($i -gt 0)
    $h.Revert.Enabled = ($i -gt 0)
    $mode = $h.Cmp.SelectedIndex
    try {
        $h.Form.Cursor = 'WaitCursor'; [Windows.Forms.Application]::DoEvents()
        if ($i -eq 0) { Show-DiffInto $h.Grid (New-Object System.Collections.ArrayList) 'This is the current state - flip to an older version to see what would change.'; $h.Sum.Text = 'Current state selected.'; return }
        $sel = $h.Cache[$ver.Id]; if ($null -eq $sel) { $sel = Read-VersionRoot $ver $h.Live $h.IsSave; $h.Cache[$ver.Id] = $sel }
        $diffs = New-Object System.Collections.ArrayList
        if ($mode -eq 0) { Compare-JNode $h.Live $sel '' '' $diffs; $head = ''; $lt = 'Now (current)'; $rt = 'After reverting to: ' + $ver.Label }
        else {
            $newer = $h.Vers[$i - 1]; $nr = $h.Cache[$newer.Id]; if ($null -eq $nr) { $nr = Read-VersionRoot $newer $h.Live $h.IsSave; $h.Cache[$newer.Id] = $nr }
            Compare-JNode $sel $nr '' '' $diffs; $head = ''; $lt = 'Older: ' + $ver.Label; $rt = 'Newer: ' + $newer.Label
        }
        Show-DiffInto $h.Grid $diffs $head $lt $rt
        $m = @($diffs | Where-Object { $_.Kind -eq 'mod' }).Count; $a = @($diffs | Where-Object { $_.Kind -eq 'add' }).Count; $d = @($diffs | Where-Object { $_.Kind -eq 'del' }).Count
        $h.Sum.Text = "$($diffs.Count) change(s):  $m changed,  $a added,  $d removed"
    } catch { $h.Grid.Rows.Clear(); [void]$h.Grid.Rows.Add($_.Exception.Message, '', ''); $h.Sum.Text = 'This version cannot be read.'; $h.Revert.Enabled = $false }
    finally { $h.Form.Cursor = 'Default' }
}
function Show-HistoryDialog {
    $mode = $script:Mode; $isSave = ($mode -eq 'save')
    if ($isSave) {
        $m = $script:Sv.Model; if (-not $m) { [void][Windows.Forms.MessageBox]::Show('Open a save first.', $script:AppTitle); return }
        $subject = [IO.Path]::GetFileName($m.Path) + '  (' + (Split-Path (Split-Path $m.Path -Parent) -Leaf) + ')'; $vers = @(Get-SaveVersions $m); $live = $m.Root
    } else {
        if (-not $script:Cur) { [void][Windows.Forms.MessageBox]::Show('Pick a horse first.', $script:AppTitle); return }
        if ($script:Cur.FromSave) { [void][Windows.Forms.MessageBox]::Show('This horse lives inside the savestate, so its history is the save''s history. Press Back to savestate, then open History there.', $script:AppTitle); return }
        $subject = Get-HorseName $script:Cur; $vers = @(Get-HorseVersions $script:Cur); $live = $script:Cur.Root
    }
    $pal = $script:Pal[$mode]
    $d = New-Object Windows.Forms.Form; $d.Text = 'History and revert - ' + $subject; $d.Size = New-Object Drawing.Size(1120, 780); $d.MinimumSize = New-Object Drawing.Size(900, 600); $d.StartPosition = 'CenterParent'
    $d.BackColor = $pal.Bg; $d.ForeColor = $script:Ink; $d.Font = New-Object Drawing.Font('Segoe UI', 10); $d.ShowInTaskbar = $false; $d.KeyPreview = $true
    $tl = New-Object Windows.Forms.TableLayoutPanel; $tl.Dock = 'Fill'; $tl.ColumnCount = 1; $tl.Padding = New-Object Windows.Forms.Padding(18)
    foreach ($rs in 'AutoSize', 'AutoSize', 'AutoSize', 'Percent', 'AutoSize', 'AutoSize') { if ($rs -eq 'Percent') { [void]$tl.RowStyles.Add((New-Object Windows.Forms.RowStyle('Percent', 100))) } else { [void]$tl.RowStyles.Add((New-Object Windows.Forms.RowStyle($rs))) } }
    $hd = New-Object Windows.Forms.Label; $hd.Text = 'History and revert'; $hd.AutoSize = $true; $hd.Font = New-Object Drawing.Font('Segoe UI Semibold', 16); $hd.ForeColor = $pal.Head
    $sub = New-SvLabel ($subject + '   -   flip through older versions, see exactly what differs, and take one back into the editor.') 1000
    $fl = New-Object Windows.Forms.FlowLayoutPanel; $fl.AutoSize = $true; $fl.Margin = New-Object Windows.Forms.Padding(0, 10, 0, 8)
    $bOld = New-Btn ([string][char]0x25C0 + '  Older') $false; $bNew = New-Btn ('Newer  ' + [string][char]0x25B6) $false
    $combo = New-Object Windows.Forms.ComboBox; $combo.DropDownStyle = 'DropDownList'; $combo.Width = 470; $combo.FlatStyle = 'Flat'; $combo.Margin = New-Object Windows.Forms.Padding(0, 4, 10, 0)
    foreach ($v in $vers) { [void]$combo.Items.Add($v.Label) }
    $lc = New-Object Windows.Forms.Label; $lc.Text = 'Show'; $lc.AutoSize = $true; $lc.Margin = New-Object Windows.Forms.Padding(10, 8, 6, 0)
    $cmp = New-Object Windows.Forms.ComboBox; $cmp.DropDownStyle = 'DropDownList'; $cmp.Width = 300; $cmp.FlatStyle = 'Flat'; $cmp.Margin = New-Object Windows.Forms.Padding(0, 4, 0, 0)
    [void]$cmp.Items.Add('what a revert would change'); [void]$cmp.Items.Add('what changed in that step (vs the next newer)'); $cmp.SelectedIndex = 0
    $fl.Controls.AddRange(@($bOld, $combo, $bNew, $lc, $cmp))
    $rtb = New-Object Windows.Forms.DataGridView; $rtb.Dock = 'Fill'; $rtb.ReadOnly = $true; $rtb.AllowUserToAddRows = $false; $rtb.AllowUserToDeleteRows = $false; $rtb.RowHeadersVisible = $false; $rtb.BorderStyle = 'None'; $rtb.BackgroundColor = $script:Card; $rtb.DefaultCellStyle.BackColor = $script:Card; $rtb.DefaultCellStyle.ForeColor = $script:Ink
    $rtb.EnableHeadersVisualStyles = $false; $rtb.ColumnHeadersDefaultCellStyle.BackColor = $pal.Tint; $rtb.ColumnHeadersDefaultCellStyle.ForeColor = $pal.Ink; $rtb.ColumnHeadersDefaultCellStyle.Font = New-Object Drawing.Font('Segoe UI Semibold', 10); $rtb.ColumnHeadersHeightSizeMode = 'AutoSize'
    $rtb.GridColor = Get-Col 'ECE8E0'; $rtb.CellBorderStyle = 'SingleHorizontal'; $rtb.DefaultCellStyle.Font = New-Object Drawing.Font('Consolas', 9.5); $rtb.DefaultCellStyle.WrapMode = 'True'; $rtb.DefaultCellStyle.SelectionBackColor = Get-Col 'DAD6F0'; $rtb.DefaultCellStyle.SelectionForeColor = $script:Ink
    $rtb.AutoSizeRowsMode = 'AllCells'; $rtb.AutoSizeColumnsMode = 'Fill'; $rtb.SelectionMode = 'FullRowSelect'
    foreach ($cn in @(@('Field', 24), @('Before', 38), @('After', 38))) { $col = New-Object Windows.Forms.DataGridViewTextBoxColumn; $col.HeaderText = $cn[0]; $col.FillWeight = $cn[1]; $col.SortMode = 'NotSortable'; [void]$rtb.Columns.Add($col) }
    $sum = New-SvLabel '' 1000; $sum.ForeColor = $script:Ink; $sum.Margin = New-Object Windows.Forms.Padding(0, 8, 0, 8)
    $bar = New-Object Windows.Forms.FlowLayoutPanel; $bar.AutoSize = $true
    $bRev = New-Btn 'Revert to this version' $true $mode; $bClose = New-Btn 'Close' $false; $bClose.DialogResult = 'Cancel'; $d.CancelButton = $bClose
    $bar.Controls.AddRange(@($bRev, $bClose))
    $tl.Controls.Add($hd, 0, 0); $tl.Controls.Add($sub, 0, 1); $tl.Controls.Add($fl, 0, 2); $tl.Controls.Add($rtb, 0, 3); $tl.Controls.Add($sum, 0, 4); $tl.Controls.Add($bar, 0, 5)
    $d.Controls.Add($tl)
    $script:Hist = @{ Form = $d; Vers = $vers; Live = $live; IsSave = $isSave; Cache = @{}; Combo = $combo; Cmp = $cmp; Grid = $rtb; Sum = $sum; Older = $bOld; Newer = $bNew; Revert = $bRev; Idx = 0 }
    $combo.Add_SelectedIndexChanged({ Update-HistoryView }); $cmp.Add_SelectedIndexChanged({ Update-HistoryView })
    $bOld.Add_Click({ $c = $script:Hist.Combo; if ($c.SelectedIndex -lt $c.Items.Count - 1) { $c.SelectedIndex++ } })
    $bNew.Add_Click({ $c = $script:Hist.Combo; if ($c.SelectedIndex -gt 0) { $c.SelectedIndex-- } })
    $d.Add_KeyDown({ if ($_.KeyCode -eq 'Left' -and $_.Alt) { $script:Hist.Older.PerformClick() } elseif ($_.KeyCode -eq 'Right' -and $_.Alt) { $script:Hist.Newer.PerformClick() } })
    $bRev.Add_Click({
            $h = $script:Hist; $ver = $h.Vers[$h.Combo.SelectedIndex]; if ($h.Combo.SelectedIndex -le 0) { return }
            $what = if ($h.IsSave) { 'the whole save' } else { 'this horse' }
            if ([Windows.Forms.MessageBox]::Show("Put $what back to '$($ver.Label)'?`n`nThis only changes what is open in the editor. Nothing is written to disk until you press Save, and Save backs up the current file first.", $script:AppTitle, 'OKCancel', 'Question') -ne 'OK') { return }
            try {
                $root = $h.Cache[$ver.Id]; if ($null -eq $root) { $root = Read-VersionRoot $ver $h.Live $h.IsSave }
                if (-not $h.IsSave -and [string]$root['horseData']['uuid'] -ne [string]$h.Live['horseData']['uuid']) { throw 'that version belongs to a different horse' }
                $h.Result = $root; $h.Form.DialogResult = 'OK'
            } catch { [void][Windows.Forms.MessageBox]::Show("Cannot revert: $($_.Exception.Message)", $script:AppTitle, 'OK', 'Error') }
        })
    if ($vers.Count -gt 1) { $combo.SelectedIndex = 1 } else { $combo.SelectedIndex = 0; $sum.Text = 'No older versions yet. They appear after your first Save (or from the automatic snapshots).' }
    if ($env:HUFSCHMIED_HISTSHOT) { $d.Add_Shown({ [Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 400; [Windows.Forms.Application]::DoEvents(); $bm = New-Object Drawing.Bitmap($script:Hist.Form.Width, $script:Hist.Form.Height); $script:Hist.Form.DrawToBitmap($bm, (New-Object Drawing.Rectangle(0, 0, $bm.Width, $bm.Height))); $bm.Save($env:HUFSCHMIED_HISTSHOT, [Drawing.Imaging.ImageFormat]::Png); $bm.Dispose(); $script:Hist.Form.Close() }) }
    Finish-Form $d; $res = $d.ShowDialog($(if ($script:Form) { $script:Form } else { $null }))
    $root = $script:Hist.Result; $d.Dispose()
    if ($res -ne 'OK' -or $null -eq $root) { return }
    if ($isSave) { $script:Sv.Model.Root = $root; Set-SvDirty; Update-SvAll; $script:Status.Text = 'Save put back to the chosen version in the editor. Press Save to write it.' }
    else { $script:Cur.Root = $root; Set-Dirty; Show-Horse $script:Cur; Update-List; $script:Status.Text = 'Horse put back to the chosen version in the editor. Press Save to write it.' }
}

# =============================================================== savestate editor window ====
$script:HashWarning = 'Good to know: every save has a checksum file (validation.txt). Hufschmied recalculates it whenever it saves (the method was read out of the game and matches 79 of the 82 saves I checked), so an edited save keeps a matching checksum. It has NOT been tried inside the game yet, so test an edit on a copy of the slot first. Your original is always backed up (Backups), and nothing is written while the game is running.'
function Set-GridStyle($g) {
    $g.BackgroundColor = $script:Card; $g.BorderStyle = 'None'; $g.RowHeadersVisible = $false; $g.AllowUserToAddRows = $false; $g.AllowUserToDeleteRows = $false; $g.AllowUserToResizeRows = $false
    $g.EnableHeadersVisualStyles = $false; $g.ColumnHeadersDefaultCellStyle.BackColor = $script:Sand; $g.ColumnHeadersDefaultCellStyle.ForeColor = $script:Ink
    $g.ColumnHeadersBorderStyle = 'None'; $g.CellBorderStyle = 'SingleHorizontal'; $g.GridColor = Get-Col 'EDE6DA'; $g.DefaultCellStyle.SelectionBackColor = Get-Col 'DDF1E8'; $g.DefaultCellStyle.SelectionForeColor = $script:Ink
    $g.SelectionMode = 'CellSelect'; $g.ColumnHeadersHeightSizeMode = 'AutoSize'; $g.DefaultCellStyle.BackColor = $script:Card; $g.DefaultCellStyle.ForeColor = $script:Ink
    [void]$g.Columns.Add('f', 'Field'); [void]$g.Columns.Add('v', 'Value'); [void]$g.Columns.Add('m', 'Meaning / hint')
    $g.Columns[0].Width = 230; $g.Columns[1].Width = 230; $g.Columns[2].AutoSizeMode = 'Fill'
    $g.Columns[0].ReadOnly = $true; $g.Columns[2].ReadOnly = $true
}
function Format-LeafText($v) { if ($null -eq $v) { return '' }; if ($v -is [bool]) { return $(if ($v) { 'true' } else { 'false' }) }; if ($v -is [JNum]) { return $v.Raw }; return [string]$v }
function Fill-Grid($g, $obj, [hashtable]$skip, [hashtable]$locked, [string]$uuid = '') {
    $g.Rows.Clear(); $g.Tag = @{ Obj = $obj; Skip = $skip; Locked = $locked; Uuid = $uuid }
    $leaves = New-Object System.Collections.ArrayList; Get-Leaves $obj @() $skip $leaves
    $seen = @{}
    foreach ($l in $leaves) {
        $key = Format-LeafKey $l.Path; $top = [string]$l.Path[0]
        $lock = ($l.Path.Count -eq 1 -and $locked.ContainsKey($top))
        $hide = ($uuid -and ($script:SpoilerPaths -contains $top) -and (Test-Hidden $uuid ('g|' + $top)))
        if ($hide) {
            if ($seen.ContainsKey($top)) { continue }; $seen[$top] = $true
            $i = $g.Rows.Add($top, '?  click to display', '')
            $row = $g.Rows[$i]; $row.Tag = @{ Path = $l.Path; Locked = $true; Hidden = $true; Key = ('g|' + $top) }
            $row.Cells[1].ReadOnly = $true; $row.DefaultCellStyle.BackColor = Get-Col 'E3E6EC'; $row.DefaultCellStyle.ForeColor = $script:Muted
            continue
        }
        $meaning = if ($lock) { $locked[$top] } else { Get-LeafMeaning $l.Path $l.Val }
        $i = $g.Rows.Add($key, (Format-LeafText $l.Val), $meaning)
        $row = $g.Rows[$i]; $row.Tag = @{ Path = $l.Path; Locked = $lock }
        $ek = $(if ($lock) { '' } else { Get-LeafEnumKind $l.Path $l.Val })
        if ($ek) {
            $cell = New-Object Windows.Forms.DataGridViewComboBoxCell; $cell.FlatStyle = 'Flat'
            if ($ek -eq 'Bool') { [void]$cell.Items.Add('true'); [void]$cell.Items.Add('false'); $shown = Format-LeafText $l.Val }
            else { foreach ($d in $script:Dex[$ek].Values) { [void]$cell.Items.Add([string]$d.Name) }; $shown = (Get-DexEntry $ek $l.Val).Name; if ($cell.Items -notcontains $shown) { [void]$cell.Items.Add($shown) } }
            $row.Cells[1] = $cell; $cell.Value = $shown; $row.Tag.Enum = $ek
        }
        if ($lock) { $row.Cells[1].ReadOnly = $true; $row.DefaultCellStyle.BackColor = Get-Col 'F5F0E6'; $row.DefaultCellStyle.ForeColor = $script:Muted }
    }
}
$script:Covers = @{}; $script:CoverCol = @{}
function Update-StripCover($tabs, [Drawing.Color]$col) {
    # the empty strip right of the tabs is drawn by the system (light); a themed panel on the form covers it
    try {
        $c = $script:Covers[$tabs]
        if (-not $c) {
            $c = New-Object Windows.Forms.Panel; $script:Form.Controls.Add($c); $script:Covers[$tabs] = $c
            $tabs.Add_VisibleChanged({ $cv = $script:Covers[$args[0]]; if ($cv) { $cv.Visible = $args[0].Visible } })
            $tabs.Add_SizeChanged({ Update-StripCover $args[0] $script:CoverCol[$args[0]] })
        }
        $script:CoverCol[$tabs] = $col
        $lr = $tabs.GetTabRect($tabs.TabCount - 1); $pt = $script:Form.PointToClient($tabs.PointToScreen([Drawing.Point]::Empty))
        $w = $tabs.Width - $lr.Right; if ($w -lt 1) { $c.Visible = $false; return }
        $c.BackColor = $(if ($env:HUFSCHMIED_REDCOVER) { [Drawing.Color]::Red } else { $col }); $c.SetBounds(($pt.X + $lr.Right), $pt.Y, $w, ($lr.Bottom + 1)); $c.Visible = $tabs.Visible; $c.BringToFront()
    } catch {}
}
function Set-PastelTabs($tabs) {
    $tabs.DrawMode = 'OwnerDrawFixed'; $tabs.ItemSize = New-Object Drawing.Size(150, 34); $tabs.SizeMode = 'Fixed'; $tabs.Font = New-Object Drawing.Font('Segoe UI Semibold', 10)
    $tabs.Add_DrawItem({
            $s = $args[0]; $e = $args[1]; $r = $e.Bounds; $sel = ($e.Index -eq $s.SelectedIndex)
            if ($e.Index -eq $s.TabCount - 1) { Update-StripCover $s $script:Pal.save.Bg }
            $br = New-Object Drawing.SolidBrush($script:Pal.save.Bg); $e.Graphics.FillRectangle($br, $r); $br.Dispose()
            $rr = New-Object Drawing.Rectangle(($r.X + 3), ($r.Y + 3), ($r.Width - 6), ($r.Height - 3))
            $br = New-Object Drawing.SolidBrush($(if ($sel) { $script:Pal.save.Acc } else { $script:Sand })); $e.Graphics.FillRectangle($br, $rr); $br.Dispose()
            $fmt = New-Object Drawing.StringFormat; $fmt.Alignment = 'Center'; $fmt.LineAlignment = 'Center'
            $tb = New-Object Drawing.SolidBrush($(if ($sel) { $script:Pal.save.Ink } else { $script:Ink }))
            $e.Graphics.DrawString($s.TabPages[$e.Index].Text, $s.Font, $tb, [Drawing.RectangleF]$rr, $fmt); $tb.Dispose()
        })
}
function New-SvLabel([string]$text, [int]$maxW) {
    $l = New-Object Windows.Forms.Label; $l.Text = $text; $l.AutoSize = $true; $l.MaximumSize = New-Object Drawing.Size($maxW, 0); $l.ForeColor = $script:Muted; return $l
}
function Show-ChainPlan([string]$title, [string]$intro, $plan) {
    $d = New-Object Windows.Forms.Form; $d.Text = $title; $d.Size = New-Object Drawing.Size(780, 640); $d.StartPosition = 'CenterParent'; $d.BackColor = $script:Bg; $d.Font = New-Object Drawing.Font('Segoe UI', 10); $d.ForeColor = $script:Ink; $d.MinimizeBox = $false; $d.ShowInTaskbar = $false
    $tl = New-Object Windows.Forms.TableLayoutPanel; $tl.Dock = 'Fill'; $tl.ColumnCount = 1; $tl.Padding = New-Object Windows.Forms.Padding(18)
    foreach ($rs in 'AutoSize', 'AutoSize', 'AutoSize', 'Percent', 'AutoSize') { if ($rs -eq 'Percent') { [void]$tl.RowStyles.Add((New-Object Windows.Forms.RowStyle('Percent', 100))) } else { [void]$tl.RowStyles.Add((New-Object Windows.Forms.RowStyle($rs))) } }
    $hd = New-Object Windows.Forms.Label; $hd.Text = $title; $hd.AutoSize = $true; $hd.Font = New-Object Drawing.Font('Segoe UI Semibold', 14); $hd.ForeColor = $script:Pal.save.Head
    $in = New-SvLabel $intro 700; $in.Margin = New-Object Windows.Forms.Padding(0, 6, 0, 10)
    $nt = ''; if ($plan.Notes.Count) { $nt = 'Good to know:' + "`r`n" + (($plan.Notes | ForEach-Object { '  - ' + $_ }) -join "`r`n") }
    $nl = New-SvLabel $nt 700; $nl.ForeColor = $script:Ink; $nl.Margin = New-Object Windows.Forms.Padding(0, 0, 0, 10)
    $mid = New-Object Windows.Forms.TableLayoutPanel; $mid.Dock = 'Fill'; $mid.ColumnCount = 1; $mid.RowCount = 2
    [void]$mid.RowStyles.Add((New-Object Windows.Forms.RowStyle('Percent', 50))); [void]$mid.RowStyles.Add((New-Object Windows.Forms.RowStyle('Percent', 50)))
    $clb = New-Object Windows.Forms.CheckedListBox; $clb.Dock = 'Fill'; $clb.CheckOnClick = $true; $clb.BorderStyle = 'None'; $clb.BackColor = $script:Card; $clb.IntegralHeight = $false; $clb.Font = New-Object Drawing.Font('Segoe UI', 10.5)
    foreach ($s in $plan.Steps) { [void]$clb.Items.Add($s.Title, [bool]$s.Default) }
    $why = New-Object Windows.Forms.TextBox; $why.Multiline = $true; $why.ReadOnly = $true; $why.Dock = 'Fill'; $why.BorderStyle = 'None'; $why.BackColor = $script:Sand; $why.Margin = New-Object Windows.Forms.Padding(0, 10, 0, 0); $why.Text = 'Click a step to read why it belongs to this action.'
    $clb.Tag = @{ Why = $why; Steps = $plan.Steps }
    $clb.Add_SelectedIndexChanged({ $i = $args[0].SelectedIndex; if ($i -ge 0) { $args[0].Tag.Why.Text = $args[0].Tag.Steps[$i].Why } })
    $mid.Controls.Add($clb, 0, 0); $mid.Controls.Add($why, 0, 1)
    $bar = New-Object Windows.Forms.FlowLayoutPanel; $bar.AutoSize = $true; $bar.Dock = 'Fill'; $bar.Margin = New-Object Windows.Forms.Padding(0, 12, 0, 0)
    $ok = New-Btn 'Do the ticked steps' $true 'save'; $cn = New-Btn 'Cancel' $false
    $ok.DialogResult = 'OK'; $cn.DialogResult = 'Cancel'; $d.AcceptButton = $ok; $d.CancelButton = $cn
    $bar.Controls.AddRange(@($ok, $cn))
    $tl.Controls.Add($hd, 0, 0); $tl.Controls.Add($in, 0, 1); $tl.Controls.Add($nl, 0, 2); $tl.Controls.Add($mid, 0, 3); $tl.Controls.Add($bar, 0, 4)
    $d.Controls.Add($tl)
    Finish-Form $d; if ($d.ShowDialog($script:SvUi.Form) -ne 'OK') { $d.Dispose(); return $null }
    $chosen = @(); for ($i = 0; $i -lt $plan.Steps.Count; $i++) { if ($clb.GetItemChecked($i)) { $chosen += $plan.Steps[$i] } }
    $d.Dispose(); return , $chosen
}
function Show-PickDialog([string]$title, [string]$prompt, [string[]]$labels, [int]$sel) {
    $d = New-Object Windows.Forms.Form; $d.Text = $title; $d.Size = New-Object Drawing.Size(520, 230); $d.StartPosition = 'CenterParent'; $d.BackColor = $script:Bg; $d.Font = New-Object Drawing.Font('Segoe UI', 10); $d.FormBorderStyle = 'FixedDialog'; $d.MinimizeBox = $false; $d.MaximizeBox = $false; $d.ShowInTaskbar = $false
    $l = New-SvLabel $prompt 460; $l.Location = New-Object Drawing.Point(20, 18)
    $c = New-Object Windows.Forms.ComboBox; $c.DropDownStyle = 'DropDownList'; $c.Width = 460; $c.Location = New-Object Drawing.Point(20, 70); foreach ($x in $labels) { [void]$c.Items.Add($x) }; $c.SelectedIndex = [Math]::Max(0, $sel)
    $ok = New-Btn 'Continue' $true 'save'; $cn = New-Btn 'Cancel' $false; $ok.Location = New-Object Drawing.Point(20, 130); $cn.Location = New-Object Drawing.Point(140, 130); $ok.DialogResult = 'OK'; $cn.DialogResult = 'Cancel'
    $d.AcceptButton = $ok; $d.CancelButton = $cn; $d.Controls.AddRange(@($l, $c, $ok, $cn))
    Finish-Form $d; $r = $d.ShowDialog($script:SvUi.Form); $i = $c.SelectedIndex; $d.Dispose()
    if ($r -ne 'OK') { return -1 }; return $i
}
function Show-ParentsDialog($root, $h) {
    $d = New-Object Windows.Forms.Form; $d.Text = "Parents of $($h.Name)"; $d.Size = New-Object Drawing.Size(560, 320); $d.StartPosition = 'CenterParent'; $d.BackColor = $script:Bg; $d.Font = New-Object Drawing.Font('Segoe UI', 10); $d.FormBorderStyle = 'FixedDialog'; $d.MinimizeBox = $false; $d.MaximizeBox = $false; $d.ShowInTaskbar = $false
    $all = @(Get-SaveHorses $root | Where-Object { $_.Sec -ne 'requestCovers' -and $_.Id -and $_.Id -cne $h.Id -and -not (Test-UnbornHidden $_.Obj['age']) } | Sort-Object { $_.Name })
    $mk = {
        param($gender, $curId, $y)
        $c = New-Object Windows.Forms.ComboBox; $c.DropDownStyle = 'DropDownList'; $c.Width = 480; $c.Location = New-Object Drawing.Point(20, $y)
        $ids = New-Object System.Collections.ArrayList; [void]$c.Items.Add('(none / unknown)'); [void]$ids.Add('')
        foreach ($x in $all) { if ((Get-JIntValue $x.Obj['gender']) -eq $gender -or ($gender -eq 1 -and (Get-JIntValue $x.Obj['gender']) -eq 2)) { [void]$c.Items.Add($x.Name + '   [' + $x.Label + ']   ' + $x.Id.Substring(0, 8)); [void]$ids.Add($x.Id) } }
        if ($curId -and -not $ids.Contains($curId)) { [void]$c.Items.Add('(not in this save)   ' + $curId.Substring(0, [Math]::Min(8, $curId.Length))); [void]$ids.Add($curId) }
        $c.SelectedIndex = [Math]::Max(0, $ids.IndexOf($curId)); $c.Tag = $ids; return $c
    }
    $l1 = New-SvLabel 'Father' 400; $l1.Location = New-Object Drawing.Point(20, 18)
    $cf = & $mk 1 ([string]$h.Obj['uuidFather']) 44
    $l2 = New-SvLabel 'Mother' 400; $l2.Location = New-Object Drawing.Point(20, 90)
    $cm = & $mk 0 ([string]$h.Obj['uuidMother']) 116
    $nt = New-SvLabel 'Only horses that exist in this save can be picked (stallions/geldings for father, mares for mother). The next screen shows the offspring-list clean-up that belongs to this change.' 500; $nt.Location = New-Object Drawing.Point(20, 160)
    $ok = New-Btn 'Continue' $true 'save'; $cn = New-Btn 'Cancel' $false; $ok.Location = New-Object Drawing.Point(20, 235); $cn.Location = New-Object Drawing.Point(140, 235); $ok.DialogResult = 'OK'; $cn.DialogResult = 'Cancel'
    $d.AcceptButton = $ok; $d.CancelButton = $cn; $d.Controls.AddRange(@($l1, $cf, $l2, $cm, $nt, $ok, $cn))
    Finish-Form $d; $r = $d.ShowDialog($script:SvUi.Form)
    $res = $null; if ($r -eq 'OK') { $res = @{ Father = [string]$cf.Tag[$cf.SelectedIndex]; Mother = [string]$cm.Tag[$cm.SelectedIndex] } }
    $d.Dispose(); return $res
}

function Set-SvDirty { $script:Sv.Model.Dirty = $true; Update-SvTitle }
function Update-SvTitle {
    if ($script:Mode -ne 'save') { return }
    $m = $script:Sv.Model
    $script:SvUi.Form.Text = $script:AppTitle + '  -  Savestate' + $(if ($m) { '  -  ' + $m.Path + $(if ($m.Dirty) { '   (unsaved changes)' } else { '' }) } else { '' })
}
function Update-SvInfo {
    $m = $script:Sv.Model; $ui = $script:SvUi
    if (-not $m) { $ui.Info.Text = 'No save open.'; return }
    $r = $m.Root; $all = @(Get-SaveHorses $r)
    $ui.Info.Text = "$($r['yardName'])   -   round $($r['round'].Raw)   -   money $($r['money'].Raw)   -   $(@($all | Where-Object { $_.Sec -eq 'horses' }).Count) horses at the yard, $(@($all | Where-Object { $_.Sec -eq 'pastHorses' }).Count) in history   -   game version $($r['lastSavedWithVersionNumber'])   -   validation.txt: $(if ($m.ValidationState -eq 'ok') { 'matches the file' } elseif ($m.ValidationState -eq 'mismatch') { 'does NOT match (changed outside the game?)' } else { 'not found' })"
}
function Update-SvList {
    $ui = $script:SvUi; $m = $script:Sv.Model; if (-not $m) { return }
    $q = $ui.Search.Text.Trim().ToLower(); $sec = [string]$ui.SecFilter.SelectedItem
    $keep = $script:Sv.Cur
    $mode = $(if ($ui.Sort -and $ui.Sort.SelectedIndex -ge 0) { $ui.Sort.SelectedIndex } else { 0 })
    $anchor = Get-ListAnchor $ui.List $script:SvIdOf
    $rows = @(foreach ($h in (Get-SaveHorses $m.Root)) { [pscustomobject]@{ H = $h; Prio = $h.Prio; NameKey = $h.Name.ToLower(); Age = (ConvertTo-Double $h.Obj['age']); Gen = [int](ConvertTo-Double $h.Obj['gender']) } })
    $sorted = @($rows | Sort-Object -Property @(Get-SvSortProps $mode))
    $ui.List.BeginUpdate(); $ui.List.Items.Clear()
    foreach ($row in $sorted) {
        $h = $row.H
        if (Test-UnbornHidden $h.Obj['age']) { continue }
        if ($q -and $h.Name.ToLower().IndexOf($q) -lt 0) { continue }
        if ($sec -and $sec -ne 'All lists') {
            $ag = Test-AgeFilter $sec $row.Age
            if ($null -ne $ag) { if (-not $ag) { continue } } elseif ($h.Label -ne $sec) { continue }
        }
        $it = New-Object Windows.Forms.ListViewItem($h.Name)
        [void]$it.SubItems.Add($h.Label); [void]$it.SubItems.Add((Get-DexEntry 'Gender' $h.Obj['gender']).Sym); [void]$it.SubItems.Add([string]$row.Age)
        $it.Tag = $h; if ($h.Sec -eq 'pastHorses') { $it.ForeColor = $script:Muted }
        [void]$ui.List.Items.Add($it)
        if ($keep -and $keep.Id -ceq $h.Id -and $keep.Sec -eq $h.Sec) { $it.Selected = $true }
    }
    $ui.List.EndUpdate(); Restore-ListAnchor $ui.List $anchor $script:SvIdOf; $ui.Count.Text = "$($ui.List.Items.Count) shown"
}
function Show-SvHorse($h) { Invoke-NoFlicker { Show-SvHorseCore $h } }
function Show-SvHorseCore($h) {
    $ui = $script:SvUi; $script:Sv.Cur = $h
    $on = ($null -ne $h)
    foreach ($b in $ui.ActBtns) { $b.Enabled = $on }
    if ($ui.Pic -and $ui.Pic.Image) { $o = $ui.Pic.Image; $ui.Pic.Image = $null; $o.Dispose() }
    if (-not $on) { $ui.HName.Text = 'Pick a horse'; $ui.HSub.Text = ''; $ui.Refs.Text = ''; $ui.GridH.Rows.Clear(); return }
    if ($ui.Pic -and $script:Sv.Model) { try { $ui.Pic.Image = Get-SavePicBitmap $script:Sv.Model.Root $h.Obj } catch {} }
    $ui.ActBtns[0].Enabled = ($h.Sec -eq 'horses' -or $h.Sec -eq 'boardedHorses')
    $ui.HName.Text = $h.Name
    $ui.HSub.Text = $h.Label + '    id ' + $h.Id
    $refs = @(Get-SaveRefs $script:Sv.Model.Root $h)
    $ui.Refs.Text = if ($refs.Count) { ($refs | ForEach-Object { '  - ' + $_.Text }) -join "`r`n" } else { '  (nothing else in the save mentions this horse)' }
    Fill-Grid $ui.GridH $h.Obj @{ uuidOffsprings = 'hide' } $script:LockedHorseKeys $h.Id
}
function Update-SvFindings {
    $ui = $script:SvUi; $m = $script:Sv.Model; if (-not $m) { return }
    $script:Sv.Findings = @(Test-SaveProblems $m.Root $m)
    $ui.Finds.BeginUpdate(); $ui.Finds.Items.Clear()
    foreach ($fd in $script:Sv.Findings) {
        $lvl = switch ($fd.Sev) { 'fix' { 'Problem' } 'optional' { 'Optional' } default { 'Note' } }
        $it = New-Object Windows.Forms.ListViewItem($lvl); [void]$it.SubItems.Add($fd.Title); $it.Tag = $fd
        $it.Checked = [bool]$fd.Default
        if ($fd.Sev -eq 'fix') { $it.BackColor = Get-Col 'FFE3DE' } elseif ($fd.Sev -eq 'info') { $it.ForeColor = $script:Muted }
        [void]$ui.Finds.Items.Add($it)
    }
    $ui.Finds.EndUpdate()
    $np = @($script:Sv.Findings | Where-Object { $_.Sev -eq 'fix' }).Count
    $ui.FindHead.Text = if ($np) { "$np problem(s) found. They are ticked - press 'Fix ticked' to repair them (everything is only changed in memory until you Save)." } else { 'No problems found. The notes below are normal things the game does itself.' }
    $ui.FindWhy.Text = ''
    $ui.TabHeal.Text = if ($np) { (Get-Tr 'Check and Repair') + " ($np)" } else { Get-Tr 'Check and Repair' }
}
function Update-SvAll { Invoke-NoFlicker { Update-SvAllCore } }
function Update-SvAllCore {
    $ui = $script:SvUi; $m = $script:Sv.Model
    $script:Sv.Cur = $null; Update-SvTitle; Update-SvInfo
    if (-not $m) { return }
    $top = @{}; foreach ($k in $m.Root.Keys) { $v = $m.Root[$k]; if ($v -is [System.Collections.IList] -or ($v -is [System.Collections.IDictionary] -and $k -notin 'saveGameSettings', 'player')) { $top[$k] = 'hide' } }
    $top['starterHorseUuid'] = 'hide'
    Load-YardTab
    $ui.Search.Text = ''; Update-SvList; Show-SvHorse $null; Update-SvFindings
}
function Open-SaveIntoUi([string]$path) {
    $ui = $script:SvUi
    if ($script:Sv.Model -and $script:Sv.Model.Dirty) { if ([Windows.Forms.MessageBox]::Show('Discard your unsaved changes to the open save?', $script:AppTitle, 'YesNo', 'Question') -ne 'Yes') { return } }
    $m = $null
    try { $ui.Form.Cursor = 'WaitCursor'; [Windows.Forms.Application]::DoEvents(); $m = Open-SaveModel $path }
    catch {
        $err = $_.Exception.Message; $ui.Form.Cursor = 'Default'
        $rep = Find-SaveReplacement $path
        if ($rep) {
            $a = [Windows.Forms.MessageBox]::Show("This save cannot be used: $err.`n`nThe newest healthy autosave in the same slot is $([IO.Path]::GetFileName($rep.Path)) (round $($rep.Round), $($rep.When.ToString('yyyy-MM-dd HH:mm'))).`n`nReplace the damaged file with it? The damaged file is backed up first, and its validation.txt is replaced by the matching one.", $script:AppTitle, 'YesNo', 'Question')
            if ($a -eq 'Yes') {
                if ((Test-LiveSavePath $path) -and (Test-GameRunning)) { [void][Windows.Forms.MessageBox]::Show('Close the game first.', $script:AppTitle); return }
                try { Restore-SaveFromSibling $path $rep.Path; $m = Open-SaveModel $path } catch { [void][Windows.Forms.MessageBox]::Show("Could not restore: $($_.Exception.Message)", $script:AppTitle, 'OK', 'Error'); return }
            } else { return }
        } else { [void][Windows.Forms.MessageBox]::Show("This save cannot be used: $err.`n`nNo healthy autosave was found next to it.", $script:AppTitle, 'OK', 'Warning'); return }
    } finally { $ui.Form.Cursor = 'Default' }
    $script:Sv.Model = $m; Update-SvAll
    $ui.Status.Text = "Opened $path"
    # ready to type: the search field takes the keyboard (only while the list tab is showing)
    if (-not $script:Headless -and $script:Mode -eq 'save' -and $ui.Tabs.SelectedIndex -eq 0) { try { $ui.Search.Focus() } catch {} }
}
function Save-SvModel {
    $m = $script:Sv.Model; $ui = $script:SvUi; if (-not $m) { return $true }
    if (-not $m.Dirty) { $ui.Status.Text = 'Nothing to save.'; return $true }
    if ((Test-LiveSavePath $m.Path) -and (Test-GameRunning)) { [void][Windows.Forms.MessageBox]::Show('The game is running. Close Horses of Hoofprint Bay first - it would overwrite the save again.', $script:AppTitle, 'OK', 'Warning'); return $false }
    try { $ui.Form.Cursor = 'WaitCursor'; $bak = Save-SaveModel $m; $ui.Status.Text = ((Get-Tr 'Saved {0}') -f ((Split-Path (Split-Path $m.Path -Parent) -Leaf) + ' / ' + (Split-Path $m.Path -Leaf))); Update-SvTitle; Play-Activity 'save' 'Saved'; return $true }
    catch { [void][Windows.Forms.MessageBox]::Show("Save failed - the original was not replaced.`n`n$($_.Exception.Message)", $script:AppTitle, 'OK', 'Error'); return $false }
    finally { $ui.Form.Cursor = 'Default' }
}
function Invoke-SvAction([string]$what) {
    $h = $script:Sv.Cur; if (-not $h) { return }; $root = $script:Sv.Model.Root; $ui = $script:SvUi
    $plan = $null; $title = ''; $intro = ''
    $chain = 'A horse is mentioned in several places in the save, so one change needs a small chain of clean-up steps. Untick anything you do not want.'
    switch ($what) {
        'remove' { $plan = New-RemovePlan $root $h $false; $title = "Remove $($h.Name) from the yard"; $intro = $chain }
        'erase' { $plan = New-RemovePlan $root $h $true; $title = "Erase $($h.Name) completely"; $intro = "$chain`r`nErasing is final: the horse disappears from your history and family tree too. Use 'Remove from yard' if you only want it gone from the stables." }
        'gender' {
            $names = @('Mare', 'Stallion', 'Gelding'); $cur = Get-JIntValue $h.Obj['gender']
            $i = Show-PickDialog "Change gender of $($h.Name)" "Pick the new gender (now: $($names[$cur]))." $names $cur; if ($i -lt 0 -or $i -eq $cur) { return }
            $plan = New-GenderPlan $root $h $i; $title = "Change gender to $($names[$i])"; $intro = $chain
        }
        'parents' {
            $p = Show-ParentsDialog $root $h; if (-not $p) { return }
            $plan = New-ParentsPlan $root $h $p.Father $p.Mother; $title = "New parents for $($h.Name)"; $intro = $chain
            if (-not $plan.Steps.Count) { [void][Windows.Forms.MessageBox]::Show('Nothing to change.', $script:AppTitle); return }
        }
    }
    $chosen = Show-ChainPlan $title $intro $plan; if ($null -eq $chosen -or $chosen.Count -eq 0) { return }
    try { foreach ($s in $chosen) { Invoke-ChainStep $root $s } } catch { [void][Windows.Forms.MessageBox]::Show("A step failed: $($_.Exception.Message)`nNothing was saved to disk. Re-open the save to start over.", $script:AppTitle, 'OK', 'Error') }
    Set-SvDirty; Update-SvInfo
    if ($what -in 'remove', 'erase') { $script:Sv.Cur = $null }
    Update-SvList; Update-SvFindings
    if ($what -in 'remove', 'erase') { Show-SvHorse $null } else { $h2 = Find-SaveHorse $root $h.Id ''; Show-SvHorse $h2 }
    $ui.Status.Text = "Done: $title ($($chosen.Count) step(s)). Press Save to write it."
}
function Initialize-SavePanel {
    $ui = @{}; $script:SvUi = $ui; $script:Sv = @{ Model = $null; Cur = $null; WarnShown = $false; Findings = @() }
    $ui.Form = $script:Form; $ui.Status = $script:Status
    $pnl = New-Object Windows.Forms.Panel; $pnl.Dock = 'Fill'; $pnl.BackColor = $script:Pal.save.Bg; $ui.Panel = $pnl
    $root = New-Object Windows.Forms.TableLayoutPanel; $root.Dock = 'Fill'; $root.ColumnCount = 1; $root.RowCount = 4
    foreach ($rs in 'AutoSize', 'AutoSize', 'Percent', 'AutoSize') { if ($rs -eq 'Percent') { [void]$root.RowStyles.Add((New-Object Windows.Forms.RowStyle('Percent', 100))) } else { [void]$root.RowStyles.Add((New-Object Windows.Forms.RowStyle($rs))) } }
    $pnl.Controls.Add($root)
    # top: file picker
    $top = New-Object Windows.Forms.FlowLayoutPanel; $top.AutoSize = $true; $top.Dock = 'Fill'; $top.Padding = New-Object Windows.Forms.Padding(18, 14, 18, 0)
    $lb = New-Object Windows.Forms.Label; $lb.Text = 'Save file'; $lb.AutoSize = $true; $lb.Margin = New-Object Windows.Forms.Padding(0, 8, 10, 0)
    $ui.Combo = New-Object Windows.Forms.ComboBox; $ui.Combo.DropDownStyle = 'DropDownList'; $ui.Combo.Width = 600; $ui.Combo.FlatStyle = 'Flat'; $ui.Combo.Margin = New-Object Windows.Forms.Padding(0, 4, 10, 0)
    $ui.Files = @()
    $bOpen = New-Btn 'Open' $true 'save'; $bBrowse = New-Btn 'Browse...' $false; $ui.BtnBrowse = $bBrowse
    $bOpen.Add_Click({ $i = $script:SvUi.Combo.SelectedIndex; if ($i -ge 0) { Open-SaveIntoUi $script:SvUi.Files[$i].Path } })
    $bBrowse.Add_Click({ $d = New-Object Windows.Forms.OpenFileDialog; $d.Filter = 'Ranch save (save*.json)|save*.json|All json|*.json'; if ($d.ShowDialog() -eq 'OK') { Open-SaveIntoUi $d.FileName } })
    $ui.Info = New-Object Windows.Forms.Label; $ui.Info.AutoSize = $true; $ui.Info.ForeColor = $script:Muted; $ui.Info.Margin = New-Object Windows.Forms.Padding(14, 8, 0, 0); $ui.Info.Text = 'No save open - pick one and press Open.'
    $top.Controls.AddRange(@($lb, $ui.Combo, $bOpen, $bBrowse, $ui.Info)); $root.Controls.Add($top, 0, 0)
    # (the checksum note lives in Help now - no banner on every save)
    # tabs
    $tabs = New-Object Windows.Forms.TabControl; $tabs.Dock = 'Fill'; $tabs.Margin = New-Object Windows.Forms.Padding(18, 6, 18, 0); Set-PastelTabs $tabs; $ui.Tabs = $tabs
    $tHorses = New-Object Windows.Forms.TabPage; $tHorses.Text = 'Horses'; $tHorses.BackColor = $script:Card; $tHorses.Padding = New-Object Windows.Forms.Padding(14)
    $tYard = New-Object Windows.Forms.TabPage; $tYard.Text = 'Yard and money'; $tYard.BackColor = $script:Card; $tYard.Padding = New-Object Windows.Forms.Padding(14)
    $tHeal = New-Object Windows.Forms.TabPage; $tHeal.Text = 'Check and Repair'; $tHeal.BackColor = $script:Card; $tHeal.Padding = New-Object Windows.Forms.Padding(14); $ui.TabHeal = $tHeal
    # --- horses tab
    $hs = New-Object Windows.Forms.TableLayoutPanel; $hs.Dock = 'Fill'; $hs.ColumnCount = 2; $hs.RowCount = 1
    [void]$hs.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle('Absolute', 430))); [void]$hs.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle('Percent', 100)))
    $lf = New-Object Windows.Forms.TableLayoutPanel; $lf.Dock = 'Fill'; $lf.ColumnCount = 1; $lf.RowCount = 5; $lf.Margin = New-Object Windows.Forms.Padding(0, 0, 14, 0)
    foreach ($rs in 'AutoSize', 'AutoSize', 'AutoSize', 'Percent', 'AutoSize') { if ($rs -eq 'Percent') { [void]$lf.RowStyles.Add((New-Object Windows.Forms.RowStyle('Percent', 100))) } else { [void]$lf.RowStyles.Add((New-Object Windows.Forms.RowStyle($rs))) } }
    $ui.Search = New-Object Windows.Forms.TextBox; $ui.Search.Dock = 'Fill'; $ui.Search.BorderStyle = 'FixedSingle'; $ui.Search.Margin = New-Object Windows.Forms.Padding(0, 0, 0, 8)
    $ui.SearchTm = New-Object Windows.Forms.Timer; $ui.SearchTm.Interval = 160; $ui.SearchTm.Add_Tick({ $script:SvUi.SearchTm.Stop(); if ($script:Sv.Model) { Update-SvList } })
    $ui.Search.Add_TextChanged({ $script:SvUi.SearchTm.Stop(); $script:SvUi.SearchTm.Start() })
    $ui.SecFilter = New-Object Windows.Forms.ComboBox; $ui.SecFilter.DropDownStyle = 'DropDownList'; $ui.SecFilter.Dock = 'Fill'; $ui.SecFilter.FlatStyle = 'Flat'; $ui.SecFilter.Margin = New-Object Windows.Forms.Padding(0, 0, 0, 8)
    [void]$ui.SecFilter.Items.Add('All lists'); foreach ($s in $script:SaveSecs) { [void]$ui.SecFilter.Items.Add($s.Label) }; [void]$ui.SecFilter.Items.Add('Cover request'); foreach ($agn in (Get-AgeGroupNames)) { [void]$ui.SecFilter.Items.Add($agn) }; $ui.SecFilter.SelectedIndex = 0
    $ui.SecFilter.Add_SelectedIndexChanged({ if ($script:Sv.Model) { Update-SvList } })
    $ui.Sort = New-Object Windows.Forms.ComboBox; $ui.Sort.DropDownStyle = 'DropDownList'; $ui.Sort.Dock = 'Fill'; $ui.Sort.FlatStyle = 'Flat'; $ui.Sort.Margin = New-Object Windows.Forms.Padding(0, 0, 0, 8)
    foreach ($smx in (Get-SortModes)) { [void]$ui.Sort.Items.Add($smx) }
    $ui.Sort.SelectedIndex = $(if ($script:SortBox -and $script:SortBox.SelectedIndex -ge 0) { $script:SortBox.SelectedIndex } else { 0 })
    $ui.Sort.Add_SelectedIndexChanged({
            $ix = $script:SvUi.Sort.SelectedIndex; if (-not $script:Headless) { Set-Setting 'horseSort' $ix }
            if ($script:SortBox -and $script:SortBox.SelectedIndex -ne $ix) { $script:SortBox.SelectedIndex = $ix }
            if ($script:Sv.Model) { Update-SvList }
        })
    $ui.List = New-Object Windows.Forms.ListView; $ui.List.Dock = 'Fill'; $ui.List.View = 'Details'; $ui.List.FullRowSelect = $true; $ui.List.HideSelection = $false; $ui.List.MultiSelect = $false; $ui.List.BorderStyle = 'None'; $ui.List.BackColor = $script:Card; $ui.List.HeaderStyle = 'None'
    [void]$ui.List.Columns.Add('Name', 190); [void]$ui.List.Columns.Add('List', 130); [void]$ui.List.Columns.Add('', 36); [void]$ui.List.Columns.Add('Age', 50)
    $ui.List.Add_SelectedIndexChanged({ $sel = @($script:SvUi.List.SelectedItems); if ($sel.Count -eq 1) { Show-SvHorse $sel[0].Tag } })
    $ui.List.Add_DoubleClick({ if ($script:Sv.Cur) { Open-InHorseEditor } })
    $ui.Count = New-SvLabel '' 400; $ui.Count.Margin = New-Object Windows.Forms.Padding(0, 8, 0, 0)
    $lf.Controls.Add((New-SearchBox $ui.Search 'Search by name...'), 0, 0); $lf.Controls.Add($ui.SecFilter, 0, 1); $lf.Controls.Add($ui.Sort, 0, 2); $lf.Controls.Add($ui.List, 0, 3); $lf.Controls.Add($ui.Count, 0, 4)
    $rt = New-Object Windows.Forms.TableLayoutPanel; $rt.Dock = 'Fill'; $rt.ColumnCount = 1; $rt.RowCount = 7
    foreach ($rs in 'AutoSize', 'AutoSize', 'AutoSize', 'Absolute', 'AutoSize', 'AutoSize', 'Percent') { if ($rs -eq 'Percent') { [void]$rt.RowStyles.Add((New-Object Windows.Forms.RowStyle('Percent', 100))) } elseif ($rs -eq 'Absolute') { [void]$rt.RowStyles.Add((New-Object Windows.Forms.RowStyle('Absolute', 150))) } else { [void]$rt.RowStyles.Add((New-Object Windows.Forms.RowStyle($rs))) } }
    $ui.HName = New-Object Windows.Forms.Label; $ui.HName.AutoSize = $true; $ui.HName.Font = New-Object Drawing.Font('Segoe UI Semibold', 18); $ui.HName.Text = 'Pick a horse'
    $ui.HSub = New-SvLabel '' 700
    $rl = New-Object Windows.Forms.Label; $rl.Text = 'Where this horse is mentioned in the save'; $rl.AutoSize = $true; $rl.ForeColor = $script:Pal.save.Head; $rl.Margin = New-Object Windows.Forms.Padding(0, 10, 0, 2)
    $ui.Refs = New-Object Windows.Forms.TextBox; $ui.Refs.Multiline = $true; $ui.Refs.ReadOnly = $true; $ui.Refs.Dock = 'Fill'; $ui.Refs.BorderStyle = 'None'; $ui.Refs.BackColor = $script:Sand; $ui.Refs.ScrollBars = 'Vertical'
    $acts = New-Object Windows.Forms.FlowLayoutPanel; $acts.AutoSize = $true; $acts.Dock = 'Fill'; $acts.Margin = New-Object Windows.Forms.Padding(0, 10, 0, 0)
    $bRem = New-Btn 'Remove from yard...' $true 'save'; $bEr = New-Btn 'Erase completely...' $false; $bGe = New-Btn 'Change gender...' $false; $bPa = New-Btn 'Set parents...' $false
    $bRem.Add_Click({ Invoke-SvAction 'remove' }); $bEr.Add_Click({ Invoke-SvAction 'erase' }); $bGe.Add_Click({ Invoke-SvAction 'gender' }); $bPa.Add_Click({ Invoke-SvAction 'parents' })
    $bEd = New-Btn 'Open in horse editor' $true 'save'; $bEd.Add_Click({ Open-InHorseEditor }); $ui.BtnEdit = $bEd
    $bXt = New-Btn 'Extract to Ferry...' $false 'save'; $bXt.Add_Click({ Invoke-Extract }); $bIn = New-Btn 'Integrate a Ferry horse...' $false 'save'; $bIn.Add_Click({ Invoke-Integrate }); $bQs2 = New-Btn 'Quick share (Discord)' $true 'save'; $bQs2.Add_Click({ Invoke-QuickShare })
    $ui.ActBtns = @($bRem, $bEr, $bGe, $bPa, $bEd, $bXt, $bQs2); $acts.Controls.AddRange(@($bEd, $bXt, $bQs2, $bRem, $bEr, $bGe, $bPa, $bIn))
    $hint = New-SvLabel 'These buttons are "chain actions": each one shows every clean-up step that belongs to it, with the reason, and lets you untick steps. Everything below can be edited directly - rows in grey are locked because they need a chain action.' 760; $hint.Margin = New-Object Windows.Forms.Padding(0, 8, 0, 8)
    $ui.GridH = New-Object Windows.Forms.DataGridView; Set-GridStyle $ui.GridH; $ui.GridH.Dock = 'Fill'
    $rt.Controls.Add($ui.HName, 0, 0); $rt.Controls.Add($ui.HSub, 0, 1); $rt.Controls.Add($rl, 0, 2); $rw = New-Object Windows.Forms.TableLayoutPanel; $rw.Dock = 'Fill'; $rw.ColumnCount = 2; $rw.RowCount = 1; $rw.Margin = New-Object Windows.Forms.Padding(0); [void]$rw.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle('Percent', 100))); [void]$rw.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle('Absolute', 214)))
    $ui.Pic = New-Object Windows.Forms.PictureBox; $ui.Pic.Dock = 'Fill'; $ui.Pic.SizeMode = 'Zoom'; $ui.Pic.BackColor = $script:Sand; $ui.Pic.Margin = New-Object Windows.Forms.Padding(8, 4, 0, 4); $ui.Pic.Add_SizeChanged({ Set-Rounded $args[0] 14 })
    $rw.Controls.Add($ui.Refs, 0, 0); $rw.Controls.Add($ui.Pic, 1, 0); $rt.Controls.Add($rw, 0, 3); $rt.Controls.Add($acts, 0, 4); $rt.Controls.Add($hint, 0, 5); $rt.Controls.Add($ui.GridH, 0, 6)
    $hs.Controls.Add($lf, 0, 0); $hs.Controls.Add($rt, 1, 0); $tHorses.Controls.Add($hs)
    # --- yard tab (cards + advanced table)
    Build-YardTab $tYard
    # --- heal tab
    $hl = New-Object Windows.Forms.TableLayoutPanel; $hl.Dock = 'Fill'; $hl.ColumnCount = 1; $hl.RowCount = 4
    foreach ($rs in 'AutoSize', 'Percent', 'AutoSize', 'AutoSize') { if ($rs -eq 'Percent') { [void]$hl.RowStyles.Add((New-Object Windows.Forms.RowStyle('Percent', 100))) } else { [void]$hl.RowStyles.Add((New-Object Windows.Forms.RowStyle($rs))) } }
    $ui.FindHead = New-SvLabel 'Open a save to check it.' 1150; $ui.FindHead.ForeColor = $script:Ink; $ui.FindHead.Margin = New-Object Windows.Forms.Padding(0, 0, 0, 8)
    $ui.Finds = New-Object Windows.Forms.ListView; $ui.Finds.Dock = 'Fill'; $ui.Finds.View = 'Details'; $ui.Finds.FullRowSelect = $true; $ui.Finds.CheckBoxes = $true; $ui.Finds.HideSelection = $false; $ui.Finds.BorderStyle = 'None'; $ui.Finds.BackColor = $script:Card
    [void]$ui.Finds.Columns.Add('Level', 90); [void]$ui.Finds.Columns.Add('Finding', 900)
    $ui.Finds.Add_SelectedIndexChanged({ $s = @($script:SvUi.Finds.SelectedItems); if ($s.Count -eq 1) { $script:SvUi.FindWhy.Text = $s[0].Tag.Why } })
    $ui.FindWhy = New-Object Windows.Forms.TextBox; $ui.FindWhy.Multiline = $true; $ui.FindWhy.ReadOnly = $true; $ui.FindWhy.Height = 70; $ui.FindWhy.Dock = 'Fill'; $ui.FindWhy.BorderStyle = 'None'; $ui.FindWhy.BackColor = $script:Sand; $ui.FindWhy.Margin = New-Object Windows.Forms.Padding(0, 8, 0, 8)
    $hb = New-Object Windows.Forms.FlowLayoutPanel; $hb.AutoSize = $true; $hb.Dock = 'Fill'
    $bScan = New-Btn 'Check again' $false; $bFix = New-Btn 'Fix ticked' $true 'save'; $ui.BtnFix = $bFix; $ui.BtnScan = $bScan
    $bScan.Add_Click({ if ($script:Sv.Model) { Update-SvFindings } })
    $bFix.Add_Click({
            $m = $script:Sv.Model; if (-not $m) { return }
            $sel = @($script:SvUi.Finds.CheckedItems | ForEach-Object { $_.Tag } | Where-Object { $_.Sev -ne 'info' }); if (-not $sel.Count) { return }
            foreach ($fd in $sel) { try { Invoke-SaveFix $m.Root $fd } catch { $script:SvUi.Status.Text = 'A fix failed: ' + $_.Exception.Message } }
            Set-SvDirty; Update-SvInfo; Update-SvList; Update-SvFindings; Show-SvHorse $null
            $script:SvUi.Status.Text = "Applied $($sel.Count) fix(es) in memory. Press Save to write the file."
        })
    $hb.Controls.AddRange(@($bScan, $bFix))
    $hl.Controls.Add($ui.FindHead, 0, 0); $hl.Controls.Add($ui.Finds, 0, 1); $hl.Controls.Add($ui.FindWhy, 0, 2); $hl.Controls.Add($hb, 0, 3); $tHeal.Controls.Add($hl)
    $tabs.TabPages.AddRange(@($tHorses, $tYard, $tHeal)); $root.Controls.Add($tabs, 0, 2)
    # cell edits (both grids)
    foreach ($g in @($ui.GridH, $ui.GridY)) {
        $g.Add_DataError({ $_.ThrowException = $false })
        $g.Add_CurrentCellDirtyStateChanged({ $x = $args[0]; if ($x.IsCurrentCellDirty -and $x.CurrentCell -is [Windows.Forms.DataGridViewComboBoxCell]) { $x.CommitEdit('CurrentCellChange'); $x.EndEdit() } })
        $g.Add_CellEndEdit({
                $g = $args[0]; $e = $args[1]; if ($e.ColumnIndex -ne 1 -or $e.RowIndex -lt 0) { return }
                $row = $g.Rows[$e.RowIndex]; $rt = $row.Tag; if ($null -eq $rt -or $rt.Locked) { return }
                $txt = [string]$row.Cells[1].Value
                if ($rt.Enum -and $rt.Enum -ne 'Bool') { $dx = $script:Dex[$rt.Enum].Values | Where-Object { [string]$_.Name -ceq $txt } | Select-Object -First 1; if (-not $dx) { return }; $txt = [string]$dx.Value }
                $err = Set-LeafFromText $g.Tag.Obj $rt.Path $txt
                $parent = Get-ParentByPath $g.Tag.Obj $rt.Path
                if ($rt.Enum) { $row.Cells[2].Value = Get-LeafMeaning $rt.Path $parent[$rt.Path[$rt.Path.Count - 1]] } else { $row.Cells[1].Value = Format-LeafText $parent[$rt.Path[$rt.Path.Count - 1]] }
                if ($err) { $script:SvUi.Status.Text = $err; return }
                Set-SvDirty; Update-SvInfo
                if ([string]$rt.Path[$rt.Path.Count - 1] -in 'name', 'age') { $c = $script:Sv.Cur; Update-SvList; if ($c) { $script:SvUi.HName.Text = (Get-CleanName ([string]$c.Obj['name'])) } }
            })
    }
    # bottom bar
    $bar = New-Object Windows.Forms.FlowLayoutPanel; $bar.Dock = 'Fill'; $bar.AutoSize = $true; $bar.Padding = New-Object Windows.Forms.Padding(18, 10, 18, 10)
    $bSave = New-Btn 'Save' $true 'save'; $bCopy = New-Btn 'Save a copy...' $false; $bBak = New-Btn 'Backups' $false; $bHist = New-Btn 'History...' $false
    $bSave.Add_Click({ [void](Save-SvModel) })
    $bCopy.Add_Click({
            $m = $script:Sv.Model; if (-not $m) { return }
            $d = New-Object Windows.Forms.SaveFileDialog; $d.FileName = [IO.Path]::GetFileName($m.Path); $d.Filter = 'Ranch save (*.json)|*.json'
            if ($d.ShowDialog() -ne 'OK') { return }
            [IO.File]::WriteAllBytes($d.FileName, (New-Object System.Text.UTF8Encoding($false)).GetBytes((ConvertTo-JsonLossless $m.Root)))
            $script:SvUi.Status.Text = "Copy written to $($d.FileName) (your open save was not changed)."
        })
    $bBak.Add_Click({ Show-BackupsDialog })
    $bHist.Add_Click({ Show-HistoryDialog })
    $bar.Controls.AddRange(@($bSave, $bCopy, $bBak, $bHist)); $root.Controls.Add($bar, 0, 3); $ui.BtnSave = $bSave; $ui.BtnCopy = $bCopy
    # clicking a hidden (spoiler) row reveals it
    $ui.GridH.Add_CellClick({
            $g = $args[0]; $e = $args[1]; if ($e.RowIndex -lt 0) { return }
            $rt = $g.Rows[$e.RowIndex].Tag; if ($rt -and $rt.Hidden) { Set-Revealed $g.Tag.Uuid $rt.Key; Fill-Grid $g $g.Tag.Obj $g.Tag.Skip $g.Tag.Locked $g.Tag.Uuid }
        })
    return $pnl
}
# =============================================================== language ====
# UI texts are looked up by their English wording. Language = Windows regional format (culture), English when there is no translation.
$script:LangArg = $Lang; $script:Lang = 'en'
$script:Tr = @{}
$script:Seen = @{}
$script:TrDeText = @'
(approximate preview) ||| (ungef\u00e4hre Vorschau)
mane ||| M\u00e4hne
body ||| K\u00f6rper
<  Back to savestate ||| <  Zur\u00fcck zum Spielstand
a gentle horse workshop for Horses of Hoofprint Bay ||| eine sanfte Pferdewerkstatt f\u00fcr Horses of Hoofprint Bay
Activities ||| Aktivit\u00e4ten
Add a personality ||| Pers\u00f6nlichkeit hinzuf\u00fcgen
Added in round ||| Hinzugef\u00fcgt in Runde
Age ||| Alter
All other fields (advanced table - dropdowns for yes/no and game lists) ||| Alle \u00fcbrigen Felder (erweiterte Tabelle - Auswahllisten f\u00fcr Ja/Nein und Spiellisten)
Amount ||| Menge
Backups ||| Sicherungen
Backups... ||| Sicherungen...
Ferry horses ||| Ferry-Pferde
Body brightness ||| K\u00f6rper-Helligkeit
Body condition ||| K\u00f6rperkondition
Body hue ||| K\u00f6rper-Farbton
Breast collar ||| Brustgurt
Bridle ||| Zaumzeug
Browse... ||| Durchsuchen...
Building ||| Geb\u00e4ude
Buildings ||| Geb\u00e4ude
Care and Tack ||| Pflege und Ausr\u00fcstung
Change gender... ||| Geschlecht \u00e4ndern...
Check again ||| Erneut pr\u00fcfen
Check and Repair ||| Pr\u00fcfen und Reparieren
Check the save again ||| Spielstand erneut pr\u00fcfen
Choose horses folder... ||| Pferdeordner w\u00e4hlen...
Close ||| Schlie\u00dfen
Clothes shop stage ||| Kleiderladen-Stufe
Coat patterns ||| Fellzeichnungen
Colour (double-click) ||| Farbe (Doppelklick)
Colours ||| Farben
Competition difficulty ||| Turnier-Schwierigkeit
Competition prize money ||| Turnier-Preisgeld
Condition ||| Zustand
Confidence (trust) ||| Vertrauen
Copy to folder ||| In Ordner kopieren
Copy to folder... ||| In Ordner kopieren...
Cure all  (remove every condition) ||| Alle heilen  (jede Erkrankung entfernen)
Cure all conditions ||| Alle Erkrankungen heilen
Dark mode ||| Dunkelmodus
Days to build ||| Tage bis fertig
Days without training ||| Tage ohne Training
Difficulty and rules ||| Schwierigkeit und Regeln
Discard unsaved changes ||| Ungespeicherte \u00c4nderungen verwerfen
Ear bonnet ||| Ohrenhaube
Edit - horse ||| Bearbeiten - Pferd
Edit - savestate ||| Bearbeiten - Spielstand
Endurance ||| Ausdauer
Erase completely... ||| Komplett l\u00f6schen...
Exclude from staff care ||| Von Personal-Pflege ausschlie\u00dfen
Exclude from staff lessons ||| Von Personal-Reitstunden ausschlie\u00dfen
Exclude from staff training ||| Von Personal-Training ausschlie\u00dfen
Exercise ||| Bewegung
Exit ||| Beenden
Experience per discipline ||| Erfahrung pro Disziplin
Export zip ||| Als ZIP exportieren
Export zip... ||| Als ZIP exportieren...
Extract horse to Ferry horses... ||| Pferd zu den Ferry-Pferden extrahieren...
Extract to Ferry... ||| Zu Ferry extrahieren...
Family (read-only) ||| Familie (schreibgesch\u00fctzt)
Father ||| Vater
Feed types are listed by number: the game's feed names are not in the save. ||| Futtersorten sind nummeriert: Die Futternamen des Spiels stehen nicht im Spielstand.
Field ||| Feld
File ||| Datei
Fix ticked ||| Markierte beheben
Fix ticked problems ||| Markierte Probleme beheben
Front boots ||| Vordere Gamaschen
game days played ||| gespielte Spieltage
Gender ||| Geschlecht
Good to know: every save has a checksum file (validation.txt). Hufschmied recalculates it whenever it saves (the method was read out of the game and matches 79 of the 82 saves I checked), so an edited save keeps a matching checksum. It has NOT been tried inside the game yet, so test an edit on a copy of the slot first. Your original is always backed up (Backups), and nothing is written while the game is running. ||| Gut zu wissen: Jeder Spielstand hat eine Pr\u00fcfsummen-Datei (validation.txt). Hufschmied berechnet sie bei jedem Speichern neu (das Verfahren stammt aus dem Spiel und passt bei 79 von 82 gepr\u00fcften Spielst\u00e4nden), ein bearbeiteter Spielstand beh\u00e4lt also eine passende Pr\u00fcfsumme. Im Spiel selbst wurde es noch NICHT ausprobiert - teste eine \u00c4nderung zuerst an einer Kopie des Slots. Das Original wird immer gesichert (Sicherungen), und es wird nichts geschrieben, solange das Spiel l\u00e4uft.
Grooming ||| Fellpflege
Half pad ||| Halbpad
Head markings ||| Kopfabzeichen
Repair kit ||| Reparatur-Set
Front right leg ||| Vorderbein rechts
Front left leg ||| Vorderbein links
Back right leg ||| Hinterbein rechts
Back left leg ||| Hinterbein links
Leg whites ||| Beinabzeichen
Face markings ||| Gesichtsabzeichen
Star (forehead) ||| Stern (Stirn)
Stripe (down the face) ||| Strich (Nasenr\u00fccken)
Muzzle (nose) ||| Maul (Nase)
Tobiano - big white patches ||| Tobiano - gro\u00dfe wei\u00dfe Flecken
Neck and shoulder ||| Hals, Schulter
Belly and front leg ||| Bauch, Vorderbein
Back and hind leg ||| R\u00fccken, Hinterbein
Roan - white hairs mixed in ||| Roan - eingemischte wei\u00dfe Haare
Fine flecks ||| Feine Sprenkel
Whole-body wash ||| Gesamt-Aufhellung
Unused ||| Ungenutzt
Appaloosa - spotted coat ||| Appaloosa - Tupfenfell
Blanket spots ||| Flecken in der Decke
Blanket ||| Decke
Leopard dots ||| Leopardentupfen
Backdrop ||| Hintergrund
Dark grey ||| Dunkelgrau
Pure white ||| Reinwei\u00df
Soft white ||| Sanftes Wei\u00df
Pure black ||| Reinschwarz
Basics ||| Grunddaten
Stat presets ||| Werte-Vorlagen
Preset ||| Vorlage
Apply preset ||| Vorlage anwenden
Randomize ||| Zufall
Blind - hide the new potentials ||| Blind - neue Potenziale verbergen
Also train strength and endurance up to the new potential ||| Kraft und Ausdauer auch bis zum neuen Potenzial trainieren
Challenging horses ||| Schwierige Pferde
Mid range ||| Mittelklasse
Surprises ||| \u00dcberraschungen
Wonderchild ||| Wunderkind
Natural athlete ||| Naturtalent
Regional ||| Regional
Global master ||| Weltmeister
Halfgod ||| Halbgott
Maxxed out ||| Voll ausgereizt
One potential {0}-{1}, the other {2}-{3} (random which). ||| Ein Potenzial {0}-{1}, das andere {2}-{3} (zuf\u00e4llig welches).
Both potentials exactly {0}, and strength and endurance are set to {0} as well. ||| Beide Potenziale genau {0}; Kraft und Ausdauer werden ebenfalls auf {0} gesetzt.
Each potential anywhere from {0} to {1}, independent of each other. ||| Jedes Potenzial irgendwo von {0} bis {1}, unabh\u00e4ngig voneinander.
Each potential {0}-{1}. ||| Jedes Potenzial {0}-{1}.
New stats applied. The new potentials are hidden - click the ? pills on the Stats tab to look. ||| Neue Werte angewendet. Die neuen Potenziale sind verborgen - klicke auf die ?-Felder im Reiter Werte, um sie anzusehen.
Applied "{0}": strength potential {1}, endurance potential {2}. ||| "{0}" angewendet: Kraft-Potenzial {1}, Ausdauer-Potenzial {2}.
Dirty spots ||| Schmutzstellen
Hooves ||| Hufe
Rough fur ||| Struppiges Fell
Mane and tail ||| M\u00e4hne und Schwanz
All dirty ||| Alle schmutzig
All clean ||| Alle sauber
Hidden - click to display ||| Verborgen - zum Anzeigen klicken
Reroll personalities ||| Pers\u00f6nlichkeiten neu w\u00fcrfeln
Remove this personality ||| Diese Pers\u00f6nlichkeit entfernen
Another Hufschmied window is open. Close all other Hufschmied windows first, then update. ||| Ein anderes Hufschmied-Fenster ist offen. Schlie\u00dfe zuerst alle anderen Hufschmied-Fenster, dann aktualisiere.
The update could not be installed, so nothing changed. Close every Hufschmied window and try Help > Check for updates again. ||| Das Update konnte nicht installiert werden, es wurde nichts ver\u00e4ndert. Schlie\u00dfe alle Hufschmied-Fenster und versuche es unter Hilfe > Nach Updates suchen erneut.
Check for updates... ||| Nach Updates suchen...
Horses of Hoofprint Bay Discord (community) ||| Horses of Hoofprint Bay Discord (Community)
released ||| ver\u00f6ffentlicht
Looking for a new version ... ||| Suche nach einer neuen Version ...
Could not check for updates. ||| Die Suche nach Updates hat nicht geklappt.
Could not find a published version right now. You may be offline, or no release has been published yet. ||| Es konnte gerade keine ver\u00f6ffentlichte Version gefunden werden. Vielleicht bist du offline, oder es wurde noch keine Version ver\u00f6ffentlicht.
You have the newest version ||| Du hast die neueste Version
A new version is available: ||| Eine neue Version ist verf\u00fcgbar:
you have ||| du hast
This copy cannot update itself (portable copy, or the release has no checksum). Open the download page? ||| Diese Kopie kann sich nicht selbst aktualisieren (portable Kopie, oder die Version hat keine Pr\u00fcfsumme). Download-Seite \u00f6ffnen?
Save or discard your unsaved horse changes first, then update. ||| Speichere oder verwirf zuerst deine ungespeicherten Pferde\u00e4nderungen, dann aktualisiere.
Save or discard your unsaved savestate changes first, then update. ||| Speichere oder verwirf zuerst deine ungespeicherten Spielstand\u00e4nderungen, dann aktualisiere.
Download, check it, install, and restart Hufschmied now? Your settings, horses and saves are not touched. ||| Herunterladen, pr\u00fcfen, installieren und Hufschmied jetzt neu starten? Deine Einstellungen, Pferde und Spielst\u00e4nde bleiben unber\u00fchrt.
Downloading the update ... ||| Lade das Update herunter ...
The download did not match its checksum, so it was thrown away. ||| Der Download passte nicht zur Pr\u00fcfsumme und wurde verworfen.
The update did not work. ||| Das Update hat nicht geklappt.
The update did not work. Nothing was changed. ||| Das Update hat nicht geklappt. Es wurde nichts ver\u00e4ndert.
Installing the update - Hufschmied restarts in a moment. ||| Update wird installiert - Hufschmied startet gleich neu.
Search horses by name... ||| Pferde nach Namen suchen...
Drag to adjust (hold Shift for fine steps). Double-click jumps there. Ctrl + mouse wheel nudges. ||| Ziehen zum Einstellen (Umschalt = feine Schritte). Doppelklick springt dorthin. Strg + Mausrad schiebt nach.
Zoom in on details: drag the picture to move around, double-click it to zoom to a spot. ||| Details vergr\u00f6\u00dfern: Bild ziehen zum Verschieben, Doppelklick zoomt auf eine Stelle.
Baby (age 0-3, with mum) ||| Baby (Alter 0-3, bei Mama)
Yearling (age 4-11) ||| J\u00e4hrling (Alter 4-11)
Adult (age 12 and up) ||| Erwachsen (Alter ab 12)
Sort: name (A-Z) ||| Sortieren: Name (A-Z)
Sort: age, youngest first ||| Sortieren: Alter, j\u00fcngste zuerst
Sort: age, oldest first ||| Sortieren: Alter, \u00e4lteste zuerst
Sort: gender, then name ||| Sortieren: Geschlecht, dann Name
Sort: gender, then age (all lists mixed) ||| Sortieren: Geschlecht, dann Alter (alle Listen gemischt)
Search by name... ||| Nach Namen suchen...
Potentials are hidden (Spoiler free). ||| Potenziale sind verborgen (Spoilerfrei).
Welcome to Hufschmied ||| Willkommen bei Hufschmied
Welcome guide (modes, folders, pictures)... ||| Willkommensf\u00fchrung (Modi, Ordner, Bilder)...
Project page on GitHub (screenshots, Q&A, how it works) ||| Projektseite auf GitHub (Screenshots, Fragen, Funktionsweise)
Safety and architecture overview (for the careful) ||| Sicherheits- und Architektur\u00fcbersicht (f\u00fcr Vorsichtige)
A gentle workshop for your horses in Horses of Hoofprint Bay. It has two modes, and the colour of the window always tells you which one you are in: ||| Eine sanfte Werkstatt f\u00fcr deine Pferde in Horses of Hoofprint Bay. Es gibt zwei Modi, und die Farbe des Fensters zeigt dir immer, in welchem du bist:
Green = Ferry mode ||| Gr\u00fcn = Ferry-Modus
Purple = Savestate mode ||| Lila = Spielstand-Modus
Works on your Ferry horses: the single horse files in your Horses folder. Edit them, repaint them, share them as a zip, or hand them to a friend. ||| Bearbeitet deine Ferry-Pferde: die einzelnen Pferdedateien in deinem Pferdeordner. \u00c4ndern, umlackieren, als Zip teilen oder an Freunde weitergeben.
Works inside a whole savestate (a ranch save): every horse in the yard, parents, semen, health checks. Switch any time under View, or with Ctrl+1 and Ctrl+2. ||| Arbeitet in einem ganzen Spielstand (Ranch-Save): alle Pferde im Hof, Eltern, Samen, Gesundheitspr\u00fcfungen. Wechsel jederzeit unter Ansicht oder mit Strg+1 und Strg+2.
Hufschmied keeps a backup before it changes any file, and it refuses to save while the game is running. ||| Hufschmied legt vor jeder \u00c4nderung eine Sicherung an und speichert nicht, solange das Spiel l\u00e4uft.
Use it responsibly ||| Nutze es verantwortungsvoll
As this allows you to do nearly anything, use it responsibly. Do not rob yourself of the fun of the game. Most often the challenge is the biggest part of the fun. ||| Da du damit fast alles tun kannst, nutze es verantwortungsvoll. Nimm dir nicht selbst den Spa\u00df am Spiel. Meistens ist die Herausforderung der gr\u00f6\u00dfte Teil des Spa\u00dfes.
Hufschmied is a fan-made tool. It is not made by or connected to the game studio. It never uploads anything: your horses and saves stay on this PC. ||| Hufschmied ist ein Fan-Werkzeug. Es stammt nicht vom Spielestudio und hat keine Verbindung dazu. Es l\u00e4dt nie etwas hoch: Deine Pferde und Spielst\u00e4nde bleiben auf diesem PC.
Your game folders ||| Deine Spielordner
These are the folders Hufschmied found. If they look right, just continue. You can change them any time under Settings > Folders. ||| Das sind die Ordner, die Hufschmied gefunden hat. Wenn sie stimmen, geht es einfach weiter. \u00c4ndern kannst du sie jederzeit unter Einstellungen > Ordner.
Change... ||| \u00c4ndern...
Found - looks good. ||| Gefunden - sieht gut aus.
Not found - please pick it with Change... (or skip and set it up later). ||| Nicht gefunden - bitte mit \u00c4ndern... ausw\u00e4hlen (oder \u00fcberspringen und sp\u00e4ter einstellen).
Horse pictures (one-time setup) ||| Pferdebilder (einmalige Einrichtung)
The game keeps its artwork in packed files, and Hufschmied may not ship that artwork. So the pictures are built on your own PC, once, from your own copy of the game: ||| Das Spiel speichert seine Grafiken in gepackten Dateien, und Hufschmied darf diese Grafiken nicht mitliefern. Deshalb werden die Bilder einmalig auf deinem eigenen PC aus deiner eigenen Spielkopie erstellt:
1. Hufschmied downloads AssetRipper (free, open source) from its official GitHub page, about 40 MB. ||| 1. Hufschmied l\u00e4dt AssetRipper (kostenlos, Open Source) von der offiziellen GitHub-Seite herunter, etwa 40 MB.
2. AssetRipper reads your own game files into a temporary folder (about 2 GB). It is deleted afterwards. ||| 2. AssetRipper liest deine eigenen Spieldateien in einen tempor\u00e4ren Ordner (etwa 2 GB). Er wird danach gel\u00f6scht.
3. Hufschmied builds a small picture pack for your PC only. Nothing is uploaded anywhere, and the pack is never shared. ||| 3. Hufschmied baut ein kleines Bilderpaket nur f\u00fcr deinen PC. Nichts wird hochgeladen, und das Paket wird nie weitergegeben.
Set up the horse pictures when I finish (takes a few minutes, can run in the background) ||| Pferdebilder einrichten, wenn ich fertig bin (dauert ein paar Minuten, l\u00e4uft im Hintergrund)
A picture pack is already installed on this PC. ||| Auf diesem PC ist schon ein Bilderpaket installiert.
You can also do this later: Edit > Set up horse pictures. Without it everything works, only the horse pictures are missing. ||| Das geht auch sp\u00e4ter: Bearbeiten > Pferdebilder einrichten. Ohne l\u00e4uft alles, nur die Pferdebilder fehlen.
Next ||| Weiter
Back ||| Zur\u00fcck
Finish ||| Fertig
Saved {0} ||| Gespeichert: {0}
Saved {0} horses ||| {0} Pferde gespeichert
Settings ||| Einstellungen
Folders (horses and savestates)... ||| Ordner (Pferde und Spielst\u00e4nde)...
Folders ||| Ordner
Horses folder ||| Pferdeordner
Savestates folder ||| Spielstand-Ordner
The Horses folder inside Saves~ (your Ferry horse files). Leave empty to let Hufschmied find it. ||| Der Ordner Horses in Saves~ (deine Ferry-Pferdedateien). Leer lassen, damit Hufschmied ihn selbst findet.
The Games folder that holds your save slots (Ranch, 1, 2 ...). Leave empty to use the Games folder next to the Horses folder. ||| Der Ordner Games mit deinen Spielstand-Pl\u00e4tzen (Ranch, 1, 2 ...). Leer lassen, um den Ordner Games neben dem Pferdeordner zu nutzen.
Found automatically: ||| Automatisch gefunden:
Nothing found automatically. ||| Automatisch nichts gefunden.
Browse... ||| Durchsuchen...
Automatic ||| Automatisch
Save folders ||| Ordner speichern
This folder does not exist: ||| Dieser Ordner existiert nicht:
Switching folders drops your unsaved changes. Continue? ||| Beim Wechseln des Ordners gehen ungespeicherte \u00c4nderungen verloren. Fortfahren?
Folders saved. The new horses folder is used the next time Hufschmied starts. ||| Ordner gespeichert. Der neue Pferdeordner wird beim n\u00e4chsten Start verwendet.
Folders saved. Hufschmied remembers them. ||| Ordner gespeichert. Hufschmied merkt sie sich.
Make spotless ||| Blitzblank putzen
Cleans hooves, body, mane and tail and smooths the fur. ||| Putzt Hufe, K\u00f6rper, M\u00e4hne und Schwanz und gl\u00e4ttet das Fell.
Train to full potential ||| Voll trainieren
Also train up to the new potential ||| Auch bis zum neuen Potenzial trainieren
Repair damaged horse files ||| Besch\u00e4digte Pferdedateien reparieren
Help ||| Hilfe
Hind boots ||| Hintere Gamaschen
History ||| Verlauf
History / Revert... ||| Verlauf / Zur\u00fccksetzen...
History and revert ||| Verlauf und Zur\u00fccksetzen
History and revert... ||| Verlauf und Zur\u00fccksetzen...
History... ||| Verlauf...
Horse ID ||| Pferde-ID
Horses ||| Pferde
How this works ||| So funktioniert's
Import ||| Importieren
Import... ||| Importieren...
Integrate a Ferry horse into the save... ||| Ferry-Pferd in den Spielstand integrieren...
Integrate a Ferry horse... ||| Ferry-Pferd integrieren...
Integrate this horse into the open savestate... ||| Dieses Pferd in den ge\u00f6ffneten Spielstand integrieren...
Itchy spot  (0-6) ||| Kraulstelle  (0-6)
Item ||| Gegenstand
Leg W ||| Bein W
Leg X ||| Bein X
Leg Y ||| Bein Y
Leg Z ||| Bein Z
Leg whites (four legs) ||| Beinabzeichen (vier Beine)
Looks ||| Aussehen
Looks like mom (notification) ||| Sieht aus wie Mama (Benachrichtigung)
Make spotless ||| Blitzblank putzen
Make spotless  (clean hooves, body, mane and tail, smooth fur) ||| Blitzblank putzen  (Hufe, K\u00f6rper, M\u00e4hne und Schweif sauber, Fell glatt)
Mane brightness ||| M\u00e4hnen-Helligkeit
Mane hue ||| M\u00e4hnen-Farbton
Marking X ||| Abzeichen X
Marking Y ||| Abzeichen Y
Marking Z ||| Abzeichen Z
Meaning / hint ||| Bedeutung / Hinweis
Medical conditions ||| Erkrankungen
Money ||| Geld
Money you earn x ||| Einnahmen-Faktor x
Money you pay x ||| Ausgaben-Faktor x
Mother ||| Mutter
Newer  \u25b6 ||| Neuer  \u25b6
\u25c0  Older ||| \u25c0  \u00c4lter
No horse selected ||| Kein Pferd ausgew\u00e4hlt
No save open - pick one and press Open. ||| Kein Spielstand ge\u00f6ffnet - w\u00e4hle einen und dr\u00fccke \u00d6ffnen.
No save open. ||| Kein Spielstand ge\u00f6ffnet.
Notes ||| Notizen
Now (current) ||| Jetzt (aktuell)
Open ||| \u00d6ffnen
Open a save file... ||| Spielstand-Datei \u00f6ffnen...
Open a save to check it. ||| \u00d6ffne einen Spielstand, um ihn zu pr\u00fcfen.
Open in horse editor ||| Im Pferde-Editor \u00f6ffnen
Open in horse editor (Pokedex view) ||| Im Pferde-Editor \u00f6ffnen (Pok\u00e9dex-Ansicht)
Personalities ||| Pers\u00f6nlichkeiten
Pick a horse ||| W\u00e4hle ein Pferd
Potential ||| Potenzial
Potential range, high ||| Potenzialbereich, oben
Potential range, low ||| Potenzialbereich, unten
Prestige penalties x ||| Prestige-Abz\u00fcge x
Prestige rewards x ||| Prestige-Belohnungen x
Quests pay money ||| Quests zahlen Geld
Ranch ||| Hof
Raw file ||| Rohdatei
Ready ||| Bereit
Refresh ||| Aktualisieren
Remove from yard... ||| Aus dem Hof entfernen...
Removed in round ||| Entfernt in Runde
Revert to this version ||| Auf diese Version zur\u00fccksetzen
Rider name ||| Reitername
Round (day) ||| Runde (Tag)
Rug ||| Decke
Saddle ||| Sattel
Saddle pad ||| Satteldecke
Save ||| Speichern
Save a copy... ||| Kopie speichern...
Save file ||| Spielstand-Datei
Savestate ||| Spielstand
Scritches given ||| Streicheleinheiten gegeben
Set parents... ||| Eltern festlegen...
Set strength and endurance to their potential ||| Kraft und Ausdauer auf ihr Potenzial setzen
Share ||| Teilen
Short ||| K\u00fcrzel
Show ||| Zeige
Show horses in Explorer ||| Pferde im Explorer zeigen
Spoiler free ||| Spoilerfrei
Stable group  (-1 = none) ||| Stallgruppe  (-1 = keine)
Stable groups ||| Stallgruppen
Staff ||| Personal
Stage ||| Stufe
not built ||| nicht gebaut
max ||| max
0 - starting stock ||| 0 - Grundsortiment
1 - more items ||| 1 - mehr Artikel
2 - full stock  (max) ||| 2 - volles Sortiment  (max)
only stage ||| einzige Stufe
free ||| kostenlos
coins ||| M\u00fcnzen
done ||| fertig
day ||| Tag
days ||| Tage
beyond the game limit ||| \u00fcber dem Spielmaximum
Pick one of the listed values. ||| W\u00e4hle einen der Werte aus der Liste.
The lists show the real limits from the game: the highest stage each building can reach, and how many days an upgrade can take. Stage 0 is a building that is not built yet. ||| Die Listen zeigen die echten Grenzen des Spiels: die h\u00f6chste Stufe jedes Geb\u00e4udes und wie viele Tage ein Ausbau dauern kann. Stufe 0 ist ein noch nicht gebautes Geb\u00e4ude.
Stats ||| Werte
Strength ||| Kraft
Supplies in the store ||| Vorr\u00e4te im Lager
Tack  (item IDs as the game uses them - leave empty for none) ||| Ausr\u00fcstung  (Gegenstands-IDs wie im Spiel - leer lassen f\u00fcr keine)
Tack shop stage ||| Sattlerei-Stufe
the game's level number (this save: 1) ||| die Stufennummer des Spiels (dieser Spielstand: 1)
The limits on these number boxes are cautious guesses - the game does not publish them. Try big values on a copy first. ||| Die Grenzen dieser Zahlenfelder sind vorsichtige Sch\u00e4tzungen - das Spiel ver\u00f6ffentlicht sie nicht. Probiere gro\u00dfe Werte zuerst an einer Kopie aus.
These buttons are "chain actions": each one shows every clean-up step that belongs to it, with the reason, and lets you untick steps. Everything below can be edited directly - rows in grey are locked because they need a chain action. ||| Diese Schaltfl\u00e4chen sind "Kettenaktionen": Jede zeigt alle dazugeh\u00f6rigen Aufr\u00e4umschritte samt Begr\u00fcndung und l\u00e4sst dich Schritte abw\u00e4hlen. Alles darunter l\u00e4sst sich direkt bearbeiten - graue Zeilen sind gesperrt, weil sie eine Kettenaktion brauchen.
Today ||| Heute
Treats given ||| Leckerlis gegeben
Use custom horse colours ||| Eigene Pferdefarben verwenden
Use custom rider hair colours ||| Eigene Reiter-Haarfarben verwenden
Use custom rider skin colours ||| Eigene Reiter-Hautfarben verwenden
Value ||| Wert
View ||| Ansicht
Where this horse is mentioned in the save ||| Wo dieses Pferd im Spielstand erw\u00e4hnt wird
Yard and money ||| Hof und Geld
Yard name ||| Hofname
Cancel ||| Abbrechen
Continue ||| Weiter
Do the ticked steps ||| Markierte Schritte ausf\u00fchren
Open backup folder ||| Sicherungsordner \u00f6ffnen
Restore selected ||| Ausgew\u00e4hlte wiederherstellen
Snapshot now ||| Jetzt Schnappschuss
Remove ||| Entfernen
discovered ||| entdeckt
Trait cards ||| Eigenschaftskarten
Click a coloured badge above to read what it means. ||| Klicke oben auf ein farbiges Abzeichen, um zu lesen, was es bedeutet.
Click a step to read why it belongs to this action. ||| Klicke auf einen Schritt, um zu lesen, warum er zu dieser Aktion geh\u00f6rt.
Nothing to save. ||| Nichts zu speichern.
Nothing to discard. ||| Nichts zu verwerfen.
Back to the file on disk. ||| Zur\u00fcck zur Datei auf dem Datentr\u00e4ger.
Groomed. Remember to Save. ||| Gepflegt. Nicht vergessen zu speichern.
Type a whole number, 0 or more. ||| Gib eine ganze Zahl ein, 0 oder mehr.
Dark mode on. ||| Dunkelmodus an.
Light mode on. ||| Hellmodus an.
Spoiler free is off: everything is shown. ||| Spoilerfrei ist aus: Alles wird angezeigt.
Spoiler free is on: personalities, potentials and the itchy spot stay hidden until you click them. ||| Spoilerfrei ist an: Pers\u00f6nlichkeiten, Potenziale und die Kraulstelle bleiben verborgen, bis du sie anklickst.
click to display ||| zum Anzeigen klicken
Personality ||| Pers\u00f6nlichkeit
Medical ||| Erkrankung
Current state selected. ||| Aktueller Zustand ausgew\u00e4hlt.
This version cannot be read. ||| Diese Version kann nicht gelesen werden.
Ready. ||| Bereit.
This horse is already inside the savestate. ||| Dieses Pferd ist bereits im Spielstand.
savestate - editing the whole ranch save ||| Spielstand - der ganze Hof-Spielstand wird bearbeitet
bay horses - editing exported horse files ||| Ferry-Pferde - exportierte Pferdedateien werden bearbeitet
Quick share (Discord) ||| Schnell teilen (Discord)
The zip is on your clipboard. Open a Discord chat and press Ctrl+V, then Enter. ||| Die ZIP liegt in der Zwischenablage. \u00d6ffne einen Discord-Chat und dr\u00fccke Strg+V, dann Enter.
Ready - paste into Discord with Ctrl+V ||| Bereit - mit Strg+V in Discord einf\u00fcgen
Pick one or more Ferry horses in the list first. ||| W\u00e4hle zuerst ein oder mehrere Ferry-Pferde in der Liste.
Saved ||| Gespeichert
Packed and ready to send ||| Gepackt und bereit zum Versenden
Copied ||| Kopiert
Welcome to the stable ||| Willkommen im Stall
Extracted to Ferry horses ||| Zu den Ferry-Pferden extrahiert
Integrated into the yard ||| In den Hof integriert
Palette ||| Palette
Auto (follows the savestate setting) ||| Auto (folgt der Spielstand-Einstellung)
Standard palette ||| Standard-Palette
Custom palette (from the savestate) ||| Eigene Palette (aus dem Spielstand)
Special palette ||| Spezial-Palette
Rainbow palette ||| Regenbogen-Palette
Body ||| K\u00f6rper
Mane ||| M\u00e4hne
Convert colours from... ||| Farben umrechnen von...
From: ||| Von:
Using the custom palette stored in the savestate. ||| Es wird die eigene Palette aus dem Spielstand verwendet.
No savestate open, so the standard palette is shown instead of the custom one. ||| Kein Spielstand offen, daher wird die Standard-Palette statt der eigenen gezeigt.
Using the special palette. ||| Es wird die Spezial-Palette verwendet.
Using the rainbow palette. ||| Es wird die Regenbogen-Palette verwendet.
Using the standard palette. ||| Es wird die Standard-Palette verwendet.
Click or drag in the picture: left to right is the hue, top to bottom is the brightness. ||| Klicken oder ziehen: von links nach rechts der Farbton, von oben nach unten die Helligkeit.
Redraw picture from horse data... ||| Bild aus den Pferdedaten neu zeichnen...
Redraw the picture of {0} horse(s) from their horse data? The old pictures are backed up first. ||| Das Bild von {0} Pferd(en) aus den Pferdedaten neu zeichnen? Die alten Bilder werden vorher gesichert.
Redrew {0} horse picture(s). Old ones were backed up. ||| {0} Pferdebild(er) neu gezeichnet. Die alten wurden gesichert.
Set up horse pictures (one time)... ||| Pferdebilder einrichten (einmalig)...
The setup script Build-HorsePictures.ps1 was not found next to Hufschmied. Install the newest Hufschmied again. ||| Das Setup-Skript Build-HorsePictures.ps1 wurde neben Hufschmied nicht gefunden. Installiere die neueste Hufschmied-Version noch einmal.
A picture pack is already installed. Build it again (for example after a game update)? ||| Ein Bilder-Paket ist schon installiert. Neu bauen (zum Beispiel nach einem Spiel-Update)?
Horse pictures need a one-time setup on this PC. It downloads AssetRipper (free, about 40 MB), lets it read your own copy of the game into a temporary folder (about 2 GB, removed afterwards) and builds a small picture pack from it. It takes a few minutes and does not change the game. The pack contains parts of the game artwork: keep it to yourself. ||| Pferdebilder brauchen eine einmalige Einrichtung auf diesem PC. Dabei wird AssetRipper geladen (kostenlos, etwa 40 MB), liest deine eigene Spielkopie in einen tempor\u00e4ren Ordner (etwa 2 GB, wird danach gel\u00f6scht) und baut daraus ein kleines Bilder-Paket. Das dauert ein paar Minuten und ver\u00e4ndert das Spiel nicht. Das Paket enth\u00e4lt Teile der Spielgrafik: behalte es f\u00fcr dich.
Start the setup now? ||| Einrichtung jetzt starten?
The picture setup runs in its own window. When it says Finished, pictures work right away. ||| Die Bilder-Einrichtung l\u00e4uft in einem eigenen Fenster. Wenn dort Finished steht, funktionieren die Bilder sofort.
The horse picture pack (HorsePngPack.hpk) is not installed, so pictures cannot be redrawn. ||| Das Bilder-Paket (HorsePngPack.hpk) ist nicht installiert, daher k\u00f6nnen keine Bilder neu gezeichnet werden.
Set it up now? (one time, a few minutes) ||| Jetzt einrichten? (einmalig, ein paar Minuten)
The horse picture pack (HorsePngPack.hpk) is not installed, so pictures cannot be redrawn. See the Help for how to get it. ||| Das Bilder-Paket (HorsePngPack.hpk) ist nicht installiert, daher k\u00f6nnen keine Bilder neu gezeichnet werden. Siehe Hilfe.
Semen and stock... ||| Samen und Vorrat...
Semen and stock (savestate horse)... ||| Samen und Vorrat (Spielstand-Pferd)...
Semen and stock ||| Samen und Vorrat
How much semen this stallion makes, and how much is in the semen store right now. The game reads these when you load the save. ||| Wie viel Samen dieser Hengst produziert und wie viel gerade im Samenlager ist. Das Spiel liest das beim Laden des Spielstands.
Fresh semen per day ||| Frischsamen pro Tag
How many doses he produces each day. ||| Wie viele Dosen er pro Tag produziert.
Frozen semen ratio (0 to 1) ||| Anteil Gefriersamen (0 bis 1)
Share of his semen that can be frozen and kept. ||| Anteil seines Samens, der eingefroren und aufbewahrt werden kann.
In store: fresh doses ||| Im Lager: Frischsamen-Dosen
Fresh doses waiting in the semen store. ||| Frische Dosen im Samenlager.
In store: frozen doses ||| Im Lager: Gefriersamen-Dosen
Frozen doses waiting in the semen store (what you can sell). ||| Gefrorene Dosen im Samenlager (das kannst du verkaufen).
Apply ||| \u00dcbernehmen
Open a stallion from the savestate in the horse editor first. ||| \u00d6ffne zuerst einen Hengst aus dem Spielstand im Pferde-Editor.
Only stallions have semen. This horse is not a stallion (use Change gender... in Savestate mode if you want to change that). ||| Nur Hengste haben Samen. Dieses Pferd ist kein Hengst (\u00c4ndere das ggf. mit Geschlecht \u00e4ndern... im Spielstand-Modus).
Semen updated for {0}. Press Save (Ctrl+S) to write the save. ||| Samen f\u00fcr {0} ge\u00e4ndert. Mit Speichern (Strg+S) wird der Spielstand geschrieben.
Notifications ||| Benachrichtigungen
Convert... ||| Umrechnen...
Copy look ||| Aussehen kopieren
Paste look ||| Aussehen einf\u00fcgen
Random look ||| Zufalls-Aussehen
Show horse list ||| Pferdeliste zeigen
Wide preview ||| Gro\u00dfe Vorschau
Live preview needs the one-time picture setup: Edit > Set up horse pictures (one time)... ||| Die Live-Vorschau braucht die einmalige Bilder-Einrichtung: Bearbeiten > Pferdebilder einrichten (einmalig)...
Look code copied. Paste it into another horse (or send it to a friend). ||| Aussehens-Code kopiert. F\u00fcge ihn bei einem anderen Pferd ein (oder schick ihn einem Freund).
The clipboard does not hold a look code. Use Copy look on a horse first. ||| In der Zwischenablage ist kein Aussehens-Code. Nutze zuerst "Aussehen kopieren" bei einem Pferd.
Look pasted. ||| Aussehen eingef\u00fcgt.
A random look was rolled. Roll again, or pick the horse again to discard the change. ||| Ein zuf\u00e4lliges Aussehen wurde gew\u00fcrfelt. W\u00fcrfle neu oder w\u00e4hle das Pferd erneut, um die \u00c4nderung zu verwerfen.
New horse (generator)... ||| Neues Pferd (Generator)...
Horse generator ||| Pferde-Generator
Make a horse ||| Pferd erzeugen
Random ||| Zufall
Mare ||| Stute
Stallion ||| Hengst
Gelding ||| Wallach
Modest ||| Bescheiden
Good ||| Gut
Excellent ||| Hervorragend
Look code ||| Aussehens-Code
Age 12 or younger draws a foal. Paste a look code (from Copy look) to give the horse exactly that appearance. ||| Ab Alter 12 oder j\u00fcnger wird ein Fohlen gezeichnet. F\u00fcge einen Aussehens-Code (von "Aussehen kopieren") ein, damit das Pferd genau so aussieht.
Roll everything ||| Alles w\u00fcrfeln
Roll looks only ||| Nur Aussehen w\u00fcrfeln
New name ||| Neuer Name
Use look code ||| Code verwenden
Create this horse... ||| Dieses Pferd erstellen...
That is not a valid look code. ||| Das ist kein g\u00fcltiger Aussehens-Code.
Give the horse a name first. ||| Gib dem Pferd zuerst einen Namen.
No picture preview yet: it needs the one-time picture setup (Edit > Set up horse pictures). The horse itself is made either way. ||| Noch keine Bildvorschau: daf\u00fcr braucht es die einmalige Bilder-Einrichtung (Bearbeiten > Pferdebilder einrichten). Das Pferd wird trotzdem erzeugt.
Strength potential ||| Kraft-Potenzial
Endurance potential ||| Ausdauer-Potenzial
Where should the horse go? ||| Wohin soll das Pferd?
{0} is ready ||| {0} ist fertig
Put the new horse into: ||| Das neue Pferd kommt in:
Writes a horse file and its picture into {0}. Nothing in any save changes. ||| Schreibt eine Pferdedatei und ihr Bild nach {0}. Kein Spielstand wird ge\u00e4ndert.
No Ferry horses folder is open. ||| Es ist kein Ferry-Pferde-Ordner ge\u00f6ffnet.
Adds the horse to the yard of the save that is open. You see the clean-up steps first and press Save afterwards. ||| F\u00fcgt das Pferd dem Hof des ge\u00f6ffneten Spielstands hinzu. Du siehst vorher die Aufr\u00e4um-Schritte und dr\u00fcckst danach Speichern.
No savestate is open. Open one in Savestate mode first. ||| Es ist kein Spielstand ge\u00f6ffnet. \u00d6ffne zuerst einen im Spielstand-Modus.
Back to the generator ||| Zur\u00fcck zum Generator
{0} was made and put into your Ferry horses ({1}). ||| {0} wurde erzeugt und in deine Ferry-Pferde gelegt ({1}).
Preview ||| Vorschau
Open a save in Savestate mode first, then send the horse over. ||| \u00d6ffne zuerst einen Spielstand im Spielstand-Modus und sende dann das Pferd hin\u00fcber.
'@
function Expand-U([string]$s) { return [regex]::Replace($s, '\\u([0-9a-fA-F]{4})', { param($m) [string][char][Convert]::ToInt32($m.Groups[1].Value, 16) }) }
function Initialize-Language {
    $code = $script:LangArg; if (-not $code) { $code = [Globalization.CultureInfo]::CurrentCulture.TwoLetterISOLanguageName }
    $code = $code.ToLower(); $text = $null
    if ($code -eq 'de') { $text = $script:TrDeText }
    if ($text) {
        $script:Lang = $code
        foreach ($line in ($text -split "`n")) { $i = $line.IndexOf(' ||| '); if ($i -gt 0) { $script:Tr[(Expand-U $line.Substring(0, $i)).Trim()] = (Expand-U $line.Substring($i + 5)).Trim() } }
    }
}
function Get-Tr([string]$s) {
    if ($env:HUFSCHMIED_COLLECT -and $s) { $script:Seen[$s] = 1 }
    if ($script:Lang -eq 'en' -or [string]::IsNullOrEmpty($s)) { return $s }
    $r = $script:Tr[$s]; if ($null -ne $r) { return $r }; return $s
}
function Localize-Item($it) {
    if ($it -is [Windows.Forms.ToolStripSeparator]) { return }
    if ($it.Text) { $it.Text = Get-Tr $it.Text }
    if ($it -is [Windows.Forms.ToolStripDropDownItem]) { foreach ($d in $it.DropDownItems) { Localize-Item $d } }
}
function Localize-Controls($c) {
    if ($null -eq $c) { return }
    if ($c -is [Windows.Forms.ToolStrip]) { foreach ($it in $c.Items) { Localize-Item $it }; return }
    if ($c.Text -and -not ($c -is [Windows.Forms.TextBoxBase]) -and -not ($c -is [Windows.Forms.ComboBox]) -and -not ($c -is [Windows.Forms.NumericUpDown])) { $c.Text = Get-Tr $c.Text }
    if ($c -is [Windows.Forms.DataGridView]) { foreach ($col in $c.Columns) { if ($col.HeaderText) { $col.HeaderText = Get-Tr $col.HeaderText } } }
    foreach ($ch in $c.Controls) { Localize-Controls $ch }
}
Initialize-Language
# =============================================================== theme switching ====

$script:DwmOk = $false
try { Add-Type -Namespace Win32 -Name Dwm -MemberDefinition '[System.Runtime.InteropServices.DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(System.IntPtr hwnd, int attr, ref int value, int size);'; $script:DwmOk = $true } catch {}
$script:UxOk = $false
try { Add-Type -Namespace Win32 -Name Ux -MemberDefinition '[System.Runtime.InteropServices.DllImport("uxtheme.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode)] public static extern int SetWindowTheme(System.IntPtr hwnd, string app, string idlist);'; $script:UxOk = $true } catch {}
$script:ThemeHooked = New-Object Collections.Generic.HashSet[object]
function Set-NativeTheme($c) {
    if (-not $script:UxOk) { return }
    # checkbox lists draw their boxes with the visual-style engine; re-theming them makes painting throw, so leave them alone
    if ($c -is [Windows.Forms.CheckedListBox] -or ($c -is [Windows.Forms.ListView] -and $c.CheckBoxes)) { return }
    $apply = { param($ctl) try { if ($ctl.IsHandleCreated) { [void][Win32.Ux]::SetWindowTheme($ctl.Handle, $(if ($script:Dark) { 'DarkMode_Explorer' } else { 'Explorer' }), $null) } } catch {} }
    & $apply $c
    if ($script:ThemeHooked.Add($c)) { $c.Add_HandleCreated({ try { [void][Win32.Ux]::SetWindowTheme($args[0].Handle, $(if ($script:Dark) { 'DarkMode_Explorer' } else { 'Explorer' }), $null) } catch {} }) }
}
function Enable-ThemedList($lv) {
    # owner-drawn rows: selection and text follow the theme (the system draws white rows and black text otherwise)
    $lv.OwnerDraw = $true
    $lv.Add_DrawColumnHeader({
            $e = $args[1]; $br = New-Object Drawing.SolidBrush($script:Sand); $e.Graphics.FillRectangle($br, $e.Bounds); $br.Dispose()
            [Windows.Forms.TextRenderer]::DrawText($e.Graphics, $e.Header.Text, $args[0].Font, $e.Bounds, $script:Ink, ([Windows.Forms.TextFormatFlags]::VerticalCenter -bor [Windows.Forms.TextFormatFlags]::Left -bor [Windows.Forms.TextFormatFlags]::EndEllipsis))
        })
    $lv.Add_DrawItem({ })
    $lv.Add_DrawSubItem({
            $lvw = $args[0]; $e = $args[1]; $it = $e.Item; $pk = $script:Pal[(Get-PalKey)]
            $sel = $it.Selected
            $bg = $(if ($sel) { $pk.Acc } else { $it.BackColor }); $fg = $(if ($sel) { $pk.Ink } else { $it.ForeColor })
            $br = New-Object Drawing.SolidBrush($bg); $e.Graphics.FillRectangle($br, $e.Bounds); $br.Dispose()
            $x = $e.Bounds.X + 4
            if ($e.ColumnIndex -eq 0 -and $lvw.SmallImageList -and $it.ImageKey -and $lvw.SmallImageList.Images.ContainsKey($it.ImageKey)) {
                $img = $lvw.SmallImageList.Images[$it.ImageKey]; $e.Graphics.DrawImage($img, $e.Bounds.X + 2, $e.Bounds.Y + [int](($e.Bounds.Height - $img.Height) / 2), $img.Width, $img.Height); $x = $e.Bounds.X + $lvw.SmallImageList.ImageSize.Width + 8
            } elseif ($e.ColumnIndex -eq 0 -and $lvw.SmallImageList -and $lvw.SmallImageList.ImageSize.Width -gt 0 -and $lvw.SmallImageList.Images.Count -gt 0) { $x = $e.Bounds.X + $lvw.SmallImageList.ImageSize.Width + 8 }
            $r = New-Object Drawing.Rectangle($x, $e.Bounds.Y, [Math]::Max(1, $e.Bounds.Right - $x - 2), $e.Bounds.Height)
            [Windows.Forms.TextRenderer]::DrawText($e.Graphics, $e.SubItem.Text, $it.Font, $r, $fg, ([Windows.Forms.TextFormatFlags]::VerticalCenter -bor [Windows.Forms.TextFormatFlags]::Left -bor [Windows.Forms.TextFormatFlags]::EndEllipsis -bor [Windows.Forms.TextFormatFlags]::NoPrefix))
        })
}
function Set-DarkTitleBar($form) {
    if (-not $script:DwmOk -or -not $form.IsHandleCreated) { return }
    try { $v = [int]$script:Dark; [void][Win32.Dwm]::DwmSetWindowAttribute($form.Handle, 20, [ref]$v, 4); [void][Win32.Dwm]::DwmSetWindowAttribute($form.Handle, 19, [ref]$v, 4) } catch {}
}
function Convert-ThemeColors($c, [hashtable]$map) {
    $k = $c.BackColor.ToArgb(); if ($map.ContainsKey($k)) { $c.BackColor = $map[$k] }
    $k = $c.ForeColor.ToArgb(); if ($map.ContainsKey($k)) { $c.ForeColor = $map[$k] }
    if ($c -is [Windows.Forms.Button]) { $k = $c.FlatAppearance.MouseOverBackColor.ToArgb(); if ($map.ContainsKey($k)) { $c.FlatAppearance.MouseOverBackColor = $map[$k] } }
    if ($c -is [Windows.Forms.DataGridView]) {
        foreach ($st in @($c.DefaultCellStyle, $c.ColumnHeadersDefaultCellStyle)) { foreach ($p in 'BackColor', 'ForeColor', 'SelectionBackColor', 'SelectionForeColor') { $k = $st.$p.ToArgb(); if ($map.ContainsKey($k)) { $st.$p = $map[$k] } } }
        $k = $c.BackgroundColor.ToArgb(); if ($map.ContainsKey($k)) { $c.BackgroundColor = $map[$k] }; $k = $c.GridColor.ToArgb(); if ($map.ContainsKey($k)) { $c.GridColor = $map[$k] }
    }
    foreach ($ch in $c.Controls) { Convert-ThemeColors $ch $map }
}
function Set-InputColors($c) {
    $wasSoft = $script:InSoft; if ($c.GetType().Name -eq 'FFPanel') { $script:InSoft = $true }
    if ($script:InSoft) {
        if ($c -is [Windows.Forms.TextBox] -or $c -is [Windows.Forms.NumericUpDown] -or $c -is [Windows.Forms.ComboBox]) { $c.BackColor = $script:StudioField; $c.ForeColor = $script:StudioInk }
        foreach ($ch in $c.Controls) { Set-InputColors $ch }
        $script:InSoft = $wasSoft; return
    }
    if ($c -is [Windows.Forms.ComboBox] -and $c.DrawMode -eq 'Normal') {
        # WinForms draws drop-down boxes with system colours; paint them ourselves so they follow the theme
        $c.DrawMode = 'OwnerDrawFixed'; $c.ItemHeight = [Math]::Max($c.ItemHeight, 20)
        $c.Add_DrawItem({
                $s = $args[0]; $e = $args[1]; if ($e.Index -lt 0) { $br = New-Object Drawing.SolidBrush($script:Card); $e.Graphics.FillRectangle($br, $e.Bounds); $br.Dispose(); return }
                $hot = (($e.State -band [Windows.Forms.DrawItemState]::Selected) -ne 0) -and (($e.State -band [Windows.Forms.DrawItemState]::ComboBoxEdit) -eq 0)
                $bg = $(if ($hot) { $script:Pal.save.Dk } else { $script:Card }); $fg = $(if ($hot) { $script:Pal.save.Ink } else { $script:Ink })
                $br = New-Object Drawing.SolidBrush($bg); $e.Graphics.FillRectangle($br, $e.Bounds); $br.Dispose()
                $tb = New-Object Drawing.SolidBrush($fg); $e.Graphics.DrawString([string]$s.Items[$e.Index], $e.Font, $tb, [float]($e.Bounds.X + 2), [float]($e.Bounds.Y + 2)); $tb.Dispose()
            })
    }
    if ($c -is [Windows.Forms.TextBox] -or $c -is [Windows.Forms.NumericUpDown] -or $c -is [Windows.Forms.ComboBox] -or $c -is [Windows.Forms.ListBox] -or $c -is [Windows.Forms.RichTextBox] -or $c -is [Windows.Forms.ListView] -or $c -is [Windows.Forms.TreeView]) { $c.BackColor = $script:Card; $c.ForeColor = $script:Ink }
    elseif ($c -isnot [Windows.Forms.DataGridView]) {
        $fc = $c.ForeColor.ToArgb(); if ($fc -eq [Drawing.SystemColors]::ControlText.ToArgb() -or $fc -eq [Drawing.SystemColors]::WindowText.ToArgb() -or $fc -eq [Drawing.Color]::Black.ToArgb()) { $c.ForeColor = $script:Ink }
    }
    if ($c -is [Windows.Forms.ListView] -and -not $c.OwnerDraw -and -not $c.CheckBoxes -and $c.View -eq 'Details') { Enable-ThemedList $c }
    if ($c -is [Windows.Forms.ListView] -or $c -is [Windows.Forms.TreeView] -or $c -is [Windows.Forms.TextBoxBase] -or $c -is [Windows.Forms.ComboBox] -or $c -is [Windows.Forms.ListBox] -or $c -is [Windows.Forms.DataGridView] -or ($c -is [Windows.Forms.ScrollableControl] -and $c.AutoScroll)) { Set-NativeTheme $c }
    if ($c -is [Windows.Forms.ListView]) { foreach ($li in $c.Items) { if ($li.ForeColor.ToArgb() -eq [Drawing.SystemColors]::WindowText.ToArgb() -or $li.ForeColor.ToArgb() -eq [Drawing.Color]::Black.ToArgb()) { $li.ForeColor = $script:Ink } } }
    foreach ($ch in $c.Controls) { Set-InputColors $ch }
}
function Finish-Form($form) {
    try { if (-not $form.Icon -or $form.ShowIcon) { $form.Icon = Get-AppIcon } } catch {}
    $form.BackColor = $(if ($form.BackColor.ToArgb() -eq [Drawing.SystemColors]::Control.ToArgb()) { $script:Bg } else { $form.BackColor }); $form.ForeColor = $script:Ink
    Set-InputColors $form
    if ($form.IsHandleCreated) { Set-DarkTitleBar $form } else { $form.Add_HandleCreated({ Set-DarkTitleBar $args[0] }) }
    Localize-Controls $form
}
function Set-Theme([bool]$dark) {
    if ($dark -eq $script:Dark) { return }
    $map = @{}
    foreach ($k in $script:DarkMap.Keys) { $l = [Drawing.ColorTranslator]::FromHtml('#' + $k); $d = [Drawing.ColorTranslator]::FromHtml('#' + $script:DarkMap[$k]); if ($dark) { $map[$l.ToArgb()] = $d } else { $map[$d.ToArgb()] = $l } }
    $script:Dark = $dark; Initialize-Palette; if (-not $script:Headless) { Set-Setting 'dark' $dark }
    if (-not $script:Form) { return }
    $script:Form.SuspendLayout()
    try {
        Convert-ThemeColors $script:Form $map; Set-InputColors $script:Form
        Set-Mode $script:Mode
        $script:Form.Invalidate($true)
    } finally { $script:Form.ResumeLayout($true) }
    try {
        if ($script:Cur) { Show-Horse $script:Cur; Update-List }
        if ($script:Sv -and $script:Sv.Model) { Update-SvList; Load-YardTab; Update-SvFindings; if ($script:Sv.Cur) { Show-SvHorse $script:Sv.Cur } }
    } catch {}
    Set-DarkTitleBar $script:Form
    $script:Status.Text = $(if ($dark) { 'Dark mode on.' } else { 'Light mode on.' })
}
# =============================================================== little activity animation ====
# A horseshoe trots along a track, then a tick. Purely visual and non-blocking; kind = save | export | import | extract | integrate
$script:NoAnim = ($env:HUFSCHMIED_NOANIM -eq '1'); $script:Act = $null
function Initialize-Activity {
    if ($script:Act) { return }
    $p = New-Object Windows.Forms.Panel; $p.Size = New-Object Drawing.Size(520, 40); $p.Visible = $false
    $l = New-Object Windows.Forms.Label; $l.Dock = 'Fill'; $l.TextAlign = 'MiddleLeft'; $l.Font = New-Object Drawing.Font('Consolas', 11, [Drawing.FontStyle]::Bold); $l.Padding = New-Object Windows.Forms.Padding(14, 0, 8, 0)
    $p.Controls.Add($l); $p.Add_SizeChanged({ Set-Rounded $args[0] 14 })
    $script:Form.Controls.Add($p)
    $tm = New-Object Windows.Forms.Timer; $tm.Interval = 70; $tm.Add_Tick({ Step-Activity })
    $script:Act = @{ Panel = $p; Lbl = $l; Timer = $tm; T = 0; Kind = 'save'; Msg = '' }
    $script:Form.Add_Resize({ if ($script:Act) { Set-ActivityPos } })
}
function Set-ActivityPos {
    $p = $script:Act.Panel; $p.Location = New-Object Drawing.Point(($script:Form.ClientSize.Width - $p.Width - 24), ($script:Form.ClientSize.Height - $p.Height - 40))
}
function Get-ActivityFrame([string]$kind, [int]$t, [string]$msg) {
    $w = 16; $run = 16
    if ($t -ge $run) {
        $mark = [string][char]0x2713
        return ('[' + (' ' * 6) + $mark + ' U ' + (' ' * 6) + ']  ' + $msg)
    }
    switch ($kind) {
        'export' { $pos = $t; $dust = '.' * [Math]::Min($t, 3); $line = (' ' * [Math]::Max(0, $pos - 3)) + $dust.PadLeft(3) + 'U>' }
        'import' { $pos = $w - $t; $dust = '.' * [Math]::Min($t, 3); $line = (' ' * $pos) + '<U' + $dust }
        'save' { $spin = '|/-\'; $line = (' ' * 6) + $spin[$t % 4] + ' U ' + $spin[($t + 2) % 4] }
        default { $pos = [Math]::Abs((($t * 2) % ($w * 2)) - $w); $line = (' ' * $pos) + 'U' }
    }
    if ($line.Length -gt $w + 4) { $line = $line.Substring(0, $w + 4) }
    return ('[' + $line.PadRight($w + 4) + ']  ' + $msg)
}
function Step-Activity {
    $a = $script:Act; if (-not $a) { return }
    $a.T++
    $a.Lbl.Text = Get-ActivityFrame $a.Kind ($a.T) $a.Msg
    if ($a.T -ge 34) { $a.Timer.Stop(); $a.Panel.Visible = $false }
}
function Play-Activity([string]$kind, [string]$msg, [bool]$force = $false) {
    if (($script:NoAnim -or $script:Headless) -and -not $force) { return }
    try {
        Initialize-Activity
        $a = $script:Act; $pk = $script:Pal[(Get-PalKey)]
        $a.Panel.BackColor = $pk.Tint; $a.Lbl.BackColor = $pk.Tint; $a.Lbl.ForeColor = $pk.Ink
        $a.Kind = $kind; $a.Msg = Get-Tr $msg; $a.T = 0; Set-ActivityPos; $a.Lbl.Text = Get-ActivityFrame $kind 0 $a.Msg
        $a.Panel.Visible = $true; $a.Panel.BringToFront(); $a.Timer.Stop(); $a.Timer.Start()
    } catch { if ($script:Headless) { Write-Host ('ACTERR ' + $_.Exception.Message) } }
}
# =============================================================== modes, menus, spoiler toggle ====
function Export-SaveHorseToBay($root, $h, [bool]$overwrite) {
    # writes <id>.json (Ferry horse file) for a horse that lives in the save. returns 'written' or 'exists'. never deletes.
    $dir = $script:CurPath; if (-not $dir -or -not (Test-Path -LiteralPath $dir)) { throw 'no Ferry horses folder is open' }
    if ($script:IsLive -and (Test-GameRunning)) { throw 'the game is running - close it first' }
    $file = Join-Path $dir ($h.Id + '.json')
    $has = Test-Path -LiteralPath $file
    if ($has -and -not $overwrite) { return 'exists' }
    $copy = ConvertFrom-JsonLossless (ConvertTo-JsonLossless $h.Obj)
    $wrap = [ordered]@{ horseData = $copy; offspring = (New-Object System.Collections.ArrayList) }
    if (Test-Path -LiteralPath $file) { Backup-File $file }
    Write-FileSafe $file ((New-Object System.Text.UTF8Encoding($false)).GetBytes((ConvertTo-JsonLossless $wrap)))
    try { $pf = Join-Path $dir ($h.Id + '.png'); if ((-not (Test-Path -LiteralPath $pf)) -or $overwrite) { if (Test-HorsePngAvailable) { if (Test-Path -LiteralPath $pf) { Backup-File $pf }; $cp = Update-SavePic $root $h.Obj; if ($cp) { Copy-Item -LiteralPath $cp -Destination $pf -Force } else { [void](Save-HorsePng $copy $pf) } } } } catch {}
    return 'written'
}
function New-IntegratePlan($root, $bayRec) {
    $hd = $bayRec.Root['horseData']; $id = [string]$hd['uuid']; $name = Get-HorseName $bayRec
    $ex = @(Get-SaveHorses $root | Where-Object { $_.Id -ceq $id })
    $inHist = @($ex | Where-Object { $_.Sec -eq 'pastHorses' })
    $other = @($ex | Where-Object { $_.Sec -ne 'pastHorses' })
    if ($other.Count) { return @{ Error = "$name is already in this save ($($other[0].Label)). Use 'Open in horse editor' to change that horse, or remove it first." } }
    $obj = ConvertFrom-JsonLossless (ConvertTo-JsonLossless $hd)
    $obj['whereabouts'] = New-JInt 0
    if ($obj.Contains('removedInRound')) { $obj['removedInRound'] = New-JInt -1 }
    if ($obj.Contains('stableGroup')) { $sg = Get-JIntValue $obj['stableGroup']; if ($sg -lt -1 -or $sg -gt 4) { $obj['stableGroup'] = New-JInt -1 } }
    if (-not $inHist.Count -and $obj.Contains('addedInRound')) { $obj['addedInRound'] = $root['round'] }
    $steps = @(); $notes = @()
    if ($inHist.Count) { $steps += New-Step 'removeRecord' 'Take the old entry out of your history' "This save already remembers $name in the History list (sold or removed earlier). It is the same horse, so that entry is replaced by the Ferry version instead of keeping two." $true @{ Id = $id; Sec = 'pastHorses' } }
    $steps += New-Step 'addHorse' "Put $name into the yard" "Adds the horse from your Ferry files to the Yard list: whereabouts = at the yard, left-in-round cleared$(if ($inHist.Count) { ', original arrival round kept' } else { ', arrival round = today' })." $true @{ Id = $id; Obj = $obj }
    $pids = @([string]$obj['uuidFather'], [string]$obj['uuidMother'] | Where-Object { $_ })
    $present = @($pids | Where-Object { $p = $_; @(Get-SaveHorses $root | Where-Object { $_.Id -ceq $p }).Count })
    if ($present.Count) { $steps += New-Step 'parentListAdd' 'List the horse among its parents'' foals' 'Fathers and mothers in this save keep a list of their foals. This adds the horse so the family tree is complete again.' $true @{ Id = $id; ParentIds = $present } }
    if ($bayRec.Generated) { $notes += 'This horse was just generated: it exists only inside the save after you press Save.' } else { $notes += 'Horse pictures and the horse file stay in your Ferry folder; nothing there is changed or deleted.' }
    if ((Get-JIntValue $obj['gender']) -eq 1) { $notes += 'A stallion comes back without stored semen (semen is produced from the day on).' }
    return @{ Steps = $steps; Notes = $notes; Obj = $obj }
}
function Invoke-Extract {
    $h = $script:Sv.Cur; if (-not $h) { return }
    try {
        $r = Export-SaveHorseToBay $script:Sv.Model.Root $h $false
        if ($r -eq 'exists') {
            if ([Windows.Forms.MessageBox]::Show("A Ferry file for $($h.Name) already exists.`n`nReplace it with the version from the save? The old file is backed up first.", $script:AppTitle, 'YesNo', 'Question') -ne 'Yes') { return }
            $r = Export-SaveHorseToBay $script:Sv.Model.Root $h $true
        }
        $script:Status.Text = "$($h.Name) was written to your Ferry horses ($($h.Id).json). Switch to Ferry horses and press Refresh to see it. The save itself was not changed."
        if ($script:CurPath) { Import-Folder $script:CurPath }
        Play-Activity 'export' 'Extracted to Ferry horses'
    } catch { [void][Windows.Forms.MessageBox]::Show("Could not extract: $($_.Exception.Message)", $script:AppTitle, 'OK', 'Error') }
}
function Invoke-Integrate($pre = $null) {
    if (-not $script:Sv.Model) { [void][Windows.Forms.MessageBox]::Show('Open a save first (Savestate mode).', $script:AppTitle); return }
    $rec = $pre
    if (-not $rec) {
        $list = @($script:Horses | Sort-Object { (Get-HorseName $_).ToLower() })
        if (-not $list.Count) { [void][Windows.Forms.MessageBox]::Show('There are no Ferry horses loaded. Choose the horses folder first.', $script:AppTitle); return }
        $names = @($list | ForEach-Object { (Get-HorseName $_) + '   (' + ([string]$_.Root['horseData']['uuid']).Substring(0, 8) + ')' })
        $i = Show-PickDialog 'Integrate a Ferry horse' 'Pick the Ferry horse to put into this save. It goes to the yard; a horse that was removed from this save earlier simply comes back from the history.' $names 0; if ($i -lt 0) { return }
        $rec = $list[$i]
    }
    $plan = New-IntegratePlan $script:Sv.Model.Root $rec
    if ($plan.Error) { [void][Windows.Forms.MessageBox]::Show($plan.Error, $script:AppTitle, 'OK', 'Information'); return }
    $chosen = Show-ChainPlan ("Integrate " + (Get-HorseName $rec) + " into the save") 'Putting a horse into a save touches a few places, so it is a small chain. Untick anything you do not want.' $plan
    if ($null -eq $chosen -or $chosen.Count -eq 0) { return }
    $root = $script:Sv.Model.Root
    try { foreach ($s in $chosen) { Invoke-ChainStep $root $s } } catch { [void][Windows.Forms.MessageBox]::Show("A step failed: $($_.Exception.Message)`nNothing was saved to disk. Re-open the save to start over.", $script:AppTitle, 'OK', 'Error') }
    Set-SvDirty; Update-SvInfo; $script:Sv.Cur = $null; Update-SvList; Update-SvFindings
    $h2 = Find-SaveHorse $root ([string]$rec.Root['horseData']['uuid']) 'horses'; if ($h2) { Show-SvHorse $h2 } else { Show-SvHorse $null }
    $script:Status.Text = "$(Get-HorseName $rec) is in the yard now. Press Save to write the save."; Play-Activity 'import' 'Integrated into the yard'
}function Open-InHorseEditor {
    $h = $script:Sv.Cur; if (-not $h) { return }
    $rec = @{ Root = [ordered]@{ horseData = $h.Obj }; Path = ''; Png = $null; Dirty = $false; FromSave = $true; SaveId = $h.Id; Text = '' }
    $script:SaveRec = $rec
    Set-Mode 'bay'
    $script:Loading = $true; try { Update-List } finally { $script:Loading = $false }
    Show-Horse $rec; $script:Tabs.SelectedIndex = 0
    $script:Status.Text = "Editing $(Get-HorseName $rec) from the savestate. Changes go into the open save - press Save (Ctrl+S) to write it, or 'Back to savestate'."
}
function Close-HorseEditorToSave {
    $script:NavStamp = [Environment]::TickCount
    $id = if ($script:SaveRec) { $script:SaveRec.SaveId } else { '' }
    Save-SavePicCheckpoint $script:SaveRec
    $script:SaveRec = $null
    $script:Loading = $true; try { Update-List } finally { $script:Loading = $false }
    Show-Horse $null
    Set-Mode 'save'
    if ($script:Sv.Model) { Update-SvInfo; Update-SvList; Update-SvFindings; if ($id) { $h2 = Find-SaveHorse $script:Sv.Model.Root $id ''; if ($h2) { Show-SvHorse $h2 } } }
}
# =============================================================== semen (savestate stallions) ====
function Get-SemenEntry($root, [string]$id) {
    foreach ($e in $root['storedSemen']) { if ([string]$e['stallionUuid'] -ceq $id) { return $e } }
    return $null
}
function Set-SemenValues($root, $hd, [int]$freshPerDay, [double]$frozenRatio, [int]$storedFresh, [int]$storedFrozen) {
    # production lives on the horse; the amounts in stock live in the save's storedSemen list (one entry per stallion)
    $id = [string]$hd['uuid']
    $hd['freshSemenPerDay'] = New-JInt $freshPerDay
    $hd['frozenSemenRatio'] = New-JFloat ([Math]::Max(0.0, [Math]::Min(1.0, $frozenRatio)))
    $e = Get-SemenEntry $root $id
    if ($e) { $e['storedFreshSemen'] = New-JInt $storedFresh; $e['storedFrozenSemen'] = New-JInt $storedFrozen }
    elseif ($storedFresh -gt 0 -or $storedFrozen -gt 0) {
        if ($null -eq $root['storedSemen']) { $root['storedSemen'] = New-Object System.Collections.ArrayList }
        [void]$root['storedSemen'].Add([ordered]@{ stallionUuid = $id; requestCovers = (New-Object System.Collections.ArrayList); storedFreshSemen = (New-JInt $storedFresh); requestFreshSemen = (New-JInt 0); storedFrozenSemen = (New-JInt $storedFrozen); requestFrozenSemen = (New-JInt 0) })
    }
}
function Get-SemenTarget {
    # the savestate stallion the semen menu works on: the one open in the horse editor, or the one picked in Savestate mode
    if ($script:Mode -eq 'save') { if ($script:Sv.Cur) { return $script:Sv.Cur.Obj } return $null }
    if ($script:Cur -and $script:Cur.FromSave) { return $script:Cur.Root['horseData'] }
    return $null
}
function New-SemenDialog($root, $hd) {
    $e = Get-SemenEntry $root ([string]$hd['uuid'])
    $d = New-Object Windows.Forms.Form; $d.Text = (Get-Tr 'Semen and stock') + ' - ' + [string]$hd['name']; $d.Size = New-Object Drawing.Size(520, 400); $d.StartPosition = 'CenterParent'; $d.BackColor = $script:Bg; $d.Font = New-Object Drawing.Font('Segoe UI', 10); $d.FormBorderStyle = 'FixedDialog'; $d.MinimizeBox = $false; $d.MaximizeBox = $false; $d.ShowInTaskbar = $false
    $intro = New-SvLabel (Get-Tr 'How much semen this stallion makes, and how much is in the semen store right now. The game reads these when you load the save.') 460; $intro.Location = New-Object Drawing.Point(20, 14)
    $mk = {
        param([string]$label, [decimal]$val, [decimal]$min, [decimal]$max, [int]$dec, [decimal]$step, [int]$y, [string]$hint)
        $l = New-SvLabel (Get-Tr $label) 300; $l.Location = New-Object Drawing.Point(20, ($y + 4))
        $n = New-Object Windows.Forms.NumericUpDown; $n.Minimum = $min; $n.Maximum = $max; $n.DecimalPlaces = $dec; $n.Increment = $step; $n.Width = 110; $n.Location = New-Object Drawing.Point(360, $y)
        $n.Value = [Math]::Max($min, [Math]::Min($max, $val))
        $h = New-SvLabel (Get-Tr $hint) 460; $h.ForeColor = $script:Muted; $h.Location = New-Object Drawing.Point(20, ($y + 30))
        return @($l, $n, $h)
    }
    $r1 = & $mk 'Fresh semen per day' ([decimal](Get-JIntValue $hd['freshSemenPerDay'])) 0 99 0 1 80 'How many doses he produces each day.'
    $r2 = & $mk 'Frozen semen ratio (0 to 1)' ([decimal][Math]::Round((ConvertTo-Double $hd['frozenSemenRatio']), 2)) 0 1 2 0.05 140 'Share of his semen that can be frozen and kept.'
    $r3 = & $mk 'In store: fresh doses' $(if ($e) { [decimal](Get-JIntValue $e['storedFreshSemen']) } else { [decimal]0 }) 0 9999 0 1 200 'Fresh doses waiting in the semen store.'
    $r4 = & $mk 'In store: frozen doses' $(if ($e) { [decimal](Get-JIntValue $e['storedFrozenSemen']) } else { [decimal]0 }) 0 9999 0 1 260 'Frozen doses waiting in the semen store (what you can sell).'
    $ok = New-Btn (Get-Tr 'Apply') $true 'save'; $cn = New-Btn (Get-Tr 'Cancel') $false; $ok.Location = New-Object Drawing.Point(20, 320); $cn.Location = New-Object Drawing.Point(140, 320); $ok.DialogResult = 'OK'; $cn.DialogResult = 'Cancel'
    $d.AcceptButton = $ok; $d.CancelButton = $cn
    foreach ($r in @($r1, $r2, $r3, $r4)) { $d.Controls.AddRange($r) }; $d.Controls.AddRange(@($intro, $ok, $cn))
    Finish-Form $d
    return @{ Form = $d; Fresh = $r1[1]; Ratio = $r2[1]; SFresh = $r3[1]; SFrozen = $r4[1] }
}
function Read-SemenDialog($dlg) { return @{ Fresh = [int]$dlg.Fresh.Value; Ratio = [double]$dlg.Ratio.Value; SFresh = [int]$dlg.SFresh.Value; SFrozen = [int]$dlg.SFrozen.Value } }
function Show-SemenDialog($root, $hd) {
    $dlg = New-SemenDialog $root $hd; $res = $dlg.Form.ShowDialog($script:Form)
    $out = $null; if ($res -eq 'OK') { $out = Read-SemenDialog $dlg }
    $dlg.Form.Dispose(); return $out
}
function Invoke-SemenMenu {
    $hd = Get-SemenTarget
    if (-not $script:Sv.Model -or -not $hd) { $script:Status.Text = Get-Tr 'Open a stallion from the savestate in the horse editor first.'; return }
    if ((Get-JIntValue $hd['gender']) -ne 1) { [void][Windows.Forms.MessageBox]::Show((Get-Tr 'Only stallions have semen. This horse is not a stallion (use Change gender... in Savestate mode if you want to change that).'), $script:AppTitle, 'OK', 'Information'); return }
    $v = Show-SemenDialog $script:Sv.Model.Root $hd; if ($null -eq $v) { return }
    Set-SemenValues $script:Sv.Model.Root $hd $v.Fresh $v.Ratio $v.SFresh $v.SFrozen
    if ($script:Mode -eq 'save') { Set-SvDirty; Update-SvInfo; Show-SvHorse $script:Sv.Cur }
    else { $ti = $script:Tabs.SelectedIndex; Set-Dirty; Show-Horse $script:Cur; $script:Tabs.SelectedIndex = $ti }
    $script:Status.Text = ((Get-Tr 'Semen updated for {0}. Press Save (Ctrl+S) to write the save.') -f [string]$hd['name'])
}
# =============================================================== yard and money (savestate) ====
$script:BuildingNames = @('Parking', 'Main house', 'Stables', 'Riding arena', 'Fields', 'Breeding station', 'Yearling paddock', 'Shed', 'Round pen', 'Trails', 'Town')
# Real stage limits, read out of the game's own yard scene (Building.stages of every building; checked against a fully upgraded save).
# per building type: one row per stage = price, upkeep per day, prestige, days to build. The highest stage a save can use = rows - 1.
# (the game's scene has a second "type 7" object, the Indoor Riding Arena, with 2 stages; the Shed - 3 stages - is the one a save's Shed uses)
$script:BuildingStages = @{
    0  = @(@(0, 0, 0, 1), @(200, 5, 2, 1), @(500, 10, 5, 2), @(1500, 20, 15, 3))
    1  = @(@(0, 0, 0, 1), @(2000, 5, 0, 1), @(5000, 50, 20, 2), @(20000, 200, 40, 4))
    2  = @(@(0, 0, 0, 1), @(0, 10, 0, 1), @(2500, 30, 10, 2), @(10000, 80, 20, 3), @(50000, 200, 50, 4))
    3  = @(@(0, 0, 0, 1), @(500, 5, 4, 1), @(5000, 20, 10, 2), @(10000, 100, 30, 3))
    4  = @(@(0, 0, 0, 1), @(200, 5, 4, 2), @(1000, 10, 10, 2), @(5000, 20, 10, 3), @(10000, 50, 15, 3))
    5  = @(@(0, 0, 0, 1), @(1500, 15, 15, 2), @(5000, 40, 20, 3), @(15000, 100, 30, 5))
    6  = @(@(0, 0, 0, 1), @(5000, 20, 5, 2), @(10000, 100, 15, 3))
    7  = @(@(0, 0, 0, 0), @(0, 0, 0, 0), @(0, 0, 0, 0))
    8  = @(@(0, 0, 0, 1), @(2000, 10, 0, 1))
    9  = @(, @(0, 0, 0, 1))
    10 = @(, @(0, 0, 0, 1))
}
function Get-StageLabel([int]$type, [int]$stage) {
    $lab = Get-StageLabelCore $type $stage; $rows = $script:BuildingStages[$type]
    if ($rows -and $rows.Count -gt 1 -and $stage -eq $rows.Count - 1) { $lab += '  (' + (Get-Tr 'max') + ')' }
    return $lab
}
function Get-StageLabelCore([int]$type, [int]$stage) {
    $rows = $script:BuildingStages[$type]
    if (-not $rows) { return [string]$stage }
    if ($stage -ge $rows.Count) { return ([string]$stage + ' - ' + (Get-Tr 'beyond the game limit')) }
    $r = $rows[$stage]
    if ($stage -eq 0 -and $rows.Count -gt 1 -and $type -ne 2) { return ('0 - ' + (Get-Tr 'not built')) }
    if ($rows.Count -eq 1) { return ('0 - ' + (Get-Tr 'only stage')) }
    if ($type -eq 7) { return [string]$stage }
    if ($stage -eq 0) { return ('0 - ' + (Get-Tr 'not built')) }
    return ([string]$stage + ' - ' + $(if ($r[0] -eq 0) { Get-Tr 'free' } else { ('{0:N0} ' -f $r[0]) + (Get-Tr 'coins') }))
}
# the shops' stock stages 0-2 (the highest availableAtStage of any tack or clothes item in the game's data is 2)
$script:ShopStageLabels = @('0 - starting stock', '1 - more items', '2 - full stock  (max)')
function Get-DaysLabel([int]$d) { if ($d -eq 0) { return ('0 - ' + (Get-Tr 'done')) } elseif ($d -eq 1) { return ('1 ' + (Get-Tr 'day')) } else { return ([string]$d + ' ' + (Get-Tr 'days')) } }
function Get-MaxBuildDays([int]$type) { $m = 1; $rows = $script:BuildingStages[$type]; if ($rows) { foreach ($r in $rows) { if ($r[3] -gt $m) { $m = $r[3] } } }; return $m }
function ConvertFrom-GridInt([string]$v) { $m = [regex]::Match($v, '^\s*(\d+)'); if ($m.Success) { return [int]$m.Groups[1].Value } return -1 }
$script:MedicalSupplyNames = @('Antiseptic', 'Saddle-sore cream', 'Hydrogen peroxide (H2O2)')
function Get-LeafEnumKind([object[]]$path, $val) {
    $last = [string]$path[$path.Count - 1]
    if ($val -is [bool]) { return 'Bool' }
    if ($path.Count -ge 3 -and $path[0] -eq 'personalities' -and $last -eq 'type') { return 'Personality' }
    if ($path.Count -ge 3 -and $path[0] -eq 'medicalConditions' -and $last -eq 'type') { return 'Medical' }
    if ($path.Count -eq 2 -and $path[0] -eq 'activitiesToday') { return 'Activity' }
    return ''
}
function New-Card([string]$title) {
    $p = New-Object Windows.Forms.Panel; $p.AutoSize = $true; $p.AutoSizeMode = 'GrowAndShrink'; $p.BackColor = $script:Card; $p.Padding = New-Object Windows.Forms.Padding(16, 10, 16, 14); $p.Margin = New-Object Windows.Forms.Padding(0, 0, 14, 14); $p.Dock = 'Fill'
    $tl = New-Object Windows.Forms.TableLayoutPanel; $tl.AutoSize = $true; $tl.Dock = 'Top'; $tl.ColumnCount = 2
    [void]$tl.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle('AutoSize'))); [void]$tl.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle('Percent', 100)))
    $h = New-Object Windows.Forms.Label; $h.Text = $title; $h.AutoSize = $true; $h.Font = New-Object Drawing.Font('Segoe UI Semibold', 12); $h.ForeColor = $script:Pal.save.Head; $h.Margin = New-Object Windows.Forms.Padding(0, 0, 0, 8)
    $tl.RowCount = 1; [void]$tl.RowStyles.Add((New-Object Windows.Forms.RowStyle('AutoSize'))); $tl.Controls.Add($h, 0, 0); $tl.SetColumnSpan($h, 2)
    $p.Controls.Add($tl); $p.Tag = $tl
    return $p
}
function Add-CardRow($card, [string]$label, $ctl) {
    $tl = $card.Tag; $row = $tl.RowCount; $tl.RowCount = $row + 1; [void]$tl.RowStyles.Add((New-Object Windows.Forms.RowStyle('AutoSize')))
    if ($label) { $lb = New-Object Windows.Forms.Label; $lb.Text = $label; $lb.AutoSize = $true; $lb.ForeColor = $script:Muted; $lb.Margin = New-Object Windows.Forms.Padding(0, 8, 16, 4); $tl.Controls.Add($lb, 0, $row); $tl.Controls.Add($ctl, 1, $row) }
    else { $tl.Controls.Add($ctl, 0, $row); $tl.SetColumnSpan($ctl, 2) }
}
function New-SvBind($card, [string]$label, $path, [string]$kind, $min = 0, $max = 2000000000, [string]$hint = '', $items = $null) {
    switch ($kind) {
        'text' { $c = New-Object Windows.Forms.TextBox; $c.Width = 330; $c.BorderStyle = 'FixedSingle'; $c.Add_TextChanged({ Update-SvFromControl $args[0] }) }
        'multi' { $c = New-Object Windows.Forms.TextBox; $c.Width = 330; $c.Height = 90; $c.Multiline = $true; $c.ScrollBars = 'Vertical'; $c.BorderStyle = 'FixedSingle'; $c.Add_TextChanged({ Update-SvFromControl $args[0] }) }
        'int' { $c = New-Object Windows.Forms.NumericUpDown; $c.Minimum = $min; $c.Maximum = $max; $c.Width = 150; $c.ThousandsSeparator = $true; $c.Add_ValueChanged({ Update-SvFromControl $args[0] }) }
        'dec' { $c = New-Object Windows.Forms.NumericUpDown; $c.Minimum = $min; $c.Maximum = $max; $c.DecimalPlaces = 2; $c.Increment = [decimal]0.1; $c.Width = 110; $c.Add_ValueChanged({ Update-SvFromControl $args[0] }) }
        'bool' { $c = New-Object Windows.Forms.CheckBox; $c.AutoSize = $true; $c.Text = $hint; $c.Add_CheckedChanged({ Update-SvFromControl $args[0] }) }
        'choice' { $c = New-Object Windows.Forms.ComboBox; $c.DropDownStyle = 'DropDownList'; $c.FlatStyle = 'Flat'; $c.Width = 250; foreach ($it in $items) { [void]$c.Items.Add((Get-Tr $it)) }; $c.Add_SelectedIndexChanged({ Update-SvFromControl $args[0] }) }
    }
    $c.Tag = @{ Path = $path; Kind = $kind; Base = $(if ($items) { @($items).Count } else { 0 }) }; $c.Margin = New-Object Windows.Forms.Padding(0, 4, 0, 4)
    [void]$script:SvUi.YardBinds.Add($c)
    if ($kind -eq 'bool') { Add-CardRow $card $label $c } elseif ($hint) {
        $fp = New-Object Windows.Forms.FlowLayoutPanel; $fp.AutoSize = $true; $fp.WrapContents = $false; $hl = New-Object Windows.Forms.Label; $hl.Text = $hint; $hl.AutoSize = $true; $hl.ForeColor = $script:Muted; $hl.Margin = New-Object Windows.Forms.Padding(10, 8, 0, 0)
        $fp.Controls.AddRange(@($c, $hl)); Add-CardRow $card $label $fp
    } else { Add-CardRow $card $label $c }
    return $c
}
function Update-SvFromControl($c) {
    if ($script:SvLoading -or -not $script:Sv.Model) { return }
    $t = $c.Tag; $parent = Get-ParentByPath $script:Sv.Model.Root $t.Path; if ($null -eq $parent) { return }; $leaf = $t.Path[$t.Path.Count - 1]; $old = $parent[$leaf]
    switch ($t.Kind) {
        { $_ -in 'text', 'multi' } { $parent[$leaf] = ([string]$c.Text).Replace("`r`n", "`n") }
        'bool' { $parent[$leaf] = [bool]$c.Checked }
        'int' { if ($old -is [JNum] -and $old.Raw -match '[\.eE]') { $parent[$leaf] = New-JFloat ([double]$c.Value) } else { $parent[$leaf] = New-JInt ([int]$c.Value) } }
        'dec' { $parent[$leaf] = New-JFloat ([double]$c.Value) }
        'choice' { if ($c.SelectedIndex -ge 0) { $parent[$leaf] = New-JInt $c.SelectedIndex } }
    }
    Set-SvDirty; Update-SvInfo
}
function New-MiniGrid([int]$rows) {
    $g = New-Object Windows.Forms.DataGridView; $g.BackgroundColor = $script:Card; $g.BorderStyle = 'None'; $g.RowHeadersVisible = $false; $g.AllowUserToAddRows = $false; $g.AllowUserToDeleteRows = $false; $g.AllowUserToResizeRows = $false; $g.AllowUserToResizeColumns = $false
    $g.EnableHeadersVisualStyles = $false; $g.ColumnHeadersDefaultCellStyle.BackColor = $script:Pal.save.Tint; $g.ColumnHeadersDefaultCellStyle.ForeColor = $script:Ink; $g.ColumnHeadersBorderStyle = 'None'; $g.CellBorderStyle = 'SingleHorizontal'; $g.GridColor = Get-Col 'EDE6DA'
    $g.DefaultCellStyle.SelectionBackColor = $script:Pal.save.Tint; $g.DefaultCellStyle.SelectionForeColor = $script:Ink; $g.RowTemplate.Height = 28; $g.ColumnHeadersHeight = 30; $g.ColumnHeadersHeightSizeMode = 'DisableResizing'
    $g.DefaultCellStyle.BackColor = $script:Card; $g.DefaultCellStyle.ForeColor = $script:Ink; $g.ScrollBars = 'None'; $g.Dock = 'Top'; $g.Height = 30 + 28 * $rows + 2; $g.Width = 470; $g.SelectionMode = 'CellSelect'; $g.EditMode = 'EditOnEnter'
    $g.Add_DataError({ $_.ThrowException = $false })
    $g.Add_CurrentCellDirtyStateChanged({ $x = $args[0]; if ($x.IsCurrentCellDirty -and $x.CurrentCell -is [Windows.Forms.DataGridViewComboBoxCell]) { $x.CommitEdit('CurrentCellChange'); $x.EndEdit() } })
    return $g
}
function Add-MiniCol($g, [string]$title, [int]$w, [bool]$readOnly, $items = $null) {
    if ($items) { $c = New-Object Windows.Forms.DataGridViewComboBoxColumn; foreach ($i in $items) { [void]$c.Items.Add([string]$i) }; $c.FlatStyle = 'Flat' } else { $c = New-Object Windows.Forms.DataGridViewTextBoxColumn }
    $c.HeaderText = $title; $c.Width = $w; $c.ReadOnly = $readOnly; $c.SortMode = 'NotSortable'; [void]$g.Columns.Add($c)
}
function Get-HexColor($o) {
    $r = [int][Math]::Round((ConvertTo-Double $o['r']) * 255); $g = [int][Math]::Round((ConvertTo-Double $o['g']) * 255); $b = [int][Math]::Round((ConvertTo-Double $o['b']) * 255)
    return [Drawing.Color]::FromArgb([Math]::Max(0, [Math]::Min(255, $r)), [Math]::Max(0, [Math]::Min(255, $g)), [Math]::Max(0, [Math]::Min(255, $b)))
}
function Build-YardTab($tYard) {
    $ui = $script:SvUi; $ui.YardBinds = New-Object System.Collections.ArrayList
    $sc = New-Object Windows.Forms.Panel; $sc.Dock = 'Fill'; $sc.AutoScroll = $true; $sc.BackColor = $script:Pal.save.Bg
    $grid = New-Object Windows.Forms.TableLayoutPanel; $grid.AutoSize = $true; $grid.Dock = 'Top'; $grid.ColumnCount = 2; $grid.Padding = New-Object Windows.Forms.Padding(10)
    [void]$grid.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle('Percent', 50))); [void]$grid.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle('Percent', 50)))
    # Ranch card
    $c1 = New-Card 'Ranch'
    [void](New-SvBind $c1 'Yard name' @('yardName') 'text')
    [void](New-SvBind $c1 'Rider name' @('player', 'name') 'text')
    $mon = New-SvBind $c1 'Money' @('money') 'int' 0 2000000000
    $qb = New-Object Windows.Forms.FlowLayoutPanel; $qb.AutoSize = $true; $qb.Margin = New-Object Windows.Forms.Padding(0, 0, 0, 4)
    foreach ($amt in 1000, 10000, 100000) { $b = New-Btn ('+' + $amt.ToString('N0', $script:Inv)) $false 'save'; $b.Tag = $amt; $b.Add_Click({ $m = ($script:SvUi.YardBinds | Where-Object { $_.Tag.Path[0] -eq 'money' } | Select-Object -First 1); if ($m.Enabled) { $m.Value = [Math]::Min($m.Maximum, $m.Value + [int]$args[0].Tag) } }); $qb.Controls.Add($b) }
    Add-CardRow $c1 '' $qb
    [void](New-SvBind $c1 'Prestige' @('prestige') 'int' 0 2000000000)
    [void](New-SvBind $c1 'Round (day)' @('round') 'int' 0 100000 'game days played')
    [void](New-SvBind $c1 'Tack shop stage' @('equipmentStoreTackStage') 'choice' 0 0 '' @($script:ShopStageLabels))
    [void](New-SvBind $c1 'Clothes shop stage' @('equipmentStoreClothesStage') 'choice' 0 0 '' @($script:ShopStageLabels))
    [void](New-SvBind $c1 'Notes' @('notes') 'multi')
    # Rules card
    $c2 = New-Card 'Difficulty and rules'
    [void](New-SvBind $c2 'Money you earn x' @('saveGameSettings', 'moneyGainFactor') 'dec' 0 100)
    [void](New-SvBind $c2 'Money you pay x' @('saveGameSettings', 'moneyCostFactor') 'dec' 0 100)
    [void](New-SvBind $c2 'Prestige rewards x' @('saveGameSettings', 'prestigeRewardFactor') 'dec' 0 100)
    [void](New-SvBind $c2 'Prestige penalties x' @('saveGameSettings', 'prestigePenaltyFactor') 'dec' 0 100)
    [void](New-SvBind $c2 'Competition difficulty' @('saveGameSettings', 'competitionDifficulty') 'int' 0 9 'the game''s level number (this save: 1)')
    [void](New-SvBind $c2 '' @('saveGameSettings', 'receiveQuestMoney') 'bool' 0 0 'Quests pay money')
    [void](New-SvBind $c2 '' @('saveGameSettings', 'useCustomHorseColors') 'bool' 0 0 'Use custom horse colours')
    [void](New-SvBind $c2 '' @('saveGameSettings', 'useCustomRiderSkinColors') 'bool' 0 0 'Use custom rider skin colours')
    [void](New-SvBind $c2 '' @('saveGameSettings', 'useCustomRiderHairColors') 'bool' 0 0 'Use custom rider hair colours')
    # Buildings card
    $c3 = New-Card 'Buildings'
    $ui.GridB = New-MiniGrid 11; Add-MiniCol $ui.GridB 'Building' 150 $true; Add-MiniCol $ui.GridB 'Stage' 210 $false @(0..9); Add-MiniCol $ui.GridB 'Days to build' 110 $false @(0..5)
    Add-CardRow $c3 '' $ui.GridB
    Add-CardRow $c3 '' (New-SvLabel 'The lists show the real limits from the game: the highest stage each building can reach, and how many days an upgrade can take. Stage 0 is a building that is not built yet.' 470)
    # Supplies card
    $c4 = New-Card 'Supplies in the store'
    $ui.GridS = New-MiniGrid 8; Add-MiniCol $ui.GridS 'Item' 250 $true; Add-MiniCol $ui.GridS 'Amount' 190 $false
    Add-CardRow $c4 '' $ui.GridS
    Add-CardRow $c4 '' (New-SvLabel 'Feed types are listed by number: the game''s feed names are not in the save.' 470)
    # Stable groups card
    $c5 = New-Card 'Stable groups'
    $ui.GridG = New-MiniGrid 5; Add-MiniCol $ui.GridG '#' 36 $true; Add-MiniCol $ui.GridG 'Name' 190 $false; Add-MiniCol $ui.GridG 'Short' 90 $false; Add-MiniCol $ui.GridG 'Colour (double-click)' 150 $true
    Add-CardRow $c5 '' $ui.GridG
    $grid.RowCount = 3
    foreach ($i in 0..2) { [void]$grid.RowStyles.Add((New-Object Windows.Forms.RowStyle('AutoSize'))) }
    $grid.Controls.Add($c1, 0, 0); $grid.Controls.Add($c3, 1, 0); $grid.Controls.Add($c2, 0, 1); $grid.Controls.Add($c4, 1, 1); $grid.Controls.Add($c5, 1, 2)
    # advanced table
    $adv = New-Card 'All other fields (advanced table - dropdowns for yes/no and game lists)'
    $ui.GridY = New-Object Windows.Forms.DataGridView; Set-GridStyle $ui.GridY; $ui.GridY.Height = 320; $ui.GridY.Dock = 'Top'
    Add-CardRow $adv '' $ui.GridY
    $grid.Controls.Add($adv, 0, 2)
    $sc.Controls.Add($grid); $tYard.Controls.Add($sc)
    # grid edits
    $ui.GridB.Add_CellEndEdit({
            $g = $args[0]; $e = $args[1]; if ($e.RowIndex -lt 0 -or -not $script:Sv.Model) { return }
            $o = $g.Rows[$e.RowIndex].Tag; $v = [string]$g.Rows[$e.RowIndex].Cells[$e.ColumnIndex].Value; $n = ConvertFrom-GridInt $v
            if ($n -lt 0) { $script:SvUi.Status.Text = 'Pick one of the listed values.'; $g.Rows[$e.RowIndex].Cells[$e.ColumnIndex].Value = $(if ($e.ColumnIndex -eq 1) { [string](Get-JIntValue $o['stage']) } else { [string](Get-JIntValue $o['constructionDaysLeft']) }); return }
            if ($e.ColumnIndex -eq 1) { $o['stage'] = New-JInt $n } elseif ($e.ColumnIndex -eq 2) { $o['constructionDaysLeft'] = New-JInt $n }
            Set-SvDirty
        })
    $ui.GridS.Add_CellEndEdit({
            $g = $args[0]; $e = $args[1]; if ($e.RowIndex -lt 0 -or $e.ColumnIndex -ne 1 -or -not $script:Sv.Model) { return }
            $rt = $g.Rows[$e.RowIndex].Tag; $n = 0
            if (-not [int]::TryParse([string]$g.Rows[$e.RowIndex].Cells[1].Value, [ref]$n) -or $n -lt 0) { $script:SvUi.Status.Text = 'Type a whole number, 0 or more.'; $g.Rows[$e.RowIndex].Cells[1].Value = (Format-LeafText $rt.List[$rt.Index]); return }
            $rt.List[$rt.Index] = New-JInt $n; Set-SvDirty
        })
    $ui.GridG.Add_CellEndEdit({
            $g = $args[0]; $e = $args[1]; if ($e.RowIndex -lt 0 -or -not $script:Sv.Model) { return }
            $i = [int]$g.Rows[$e.RowIndex].Tag; $r = $script:Sv.Model.Root; $v = [string]$g.Rows[$e.RowIndex].Cells[$e.ColumnIndex].Value
            if ($e.ColumnIndex -eq 1) { $r['stableGroupNames'][$i] = $v } elseif ($e.ColumnIndex -eq 2) { $r['stableGroupAbbreviations'][$i] = $v }
            Set-SvDirty
        })
    $ui.GridG.Add_CellDoubleClick({
            $g = $args[0]; $e = $args[1]; if ($e.RowIndex -lt 0 -or $e.ColumnIndex -ne 3 -or -not $script:Sv.Model) { return }
            $i = [int]$g.Rows[$e.RowIndex].Tag; $o = $script:Sv.Model.Root['stableGroupColors'][$i]
            $d = New-Object Windows.Forms.ColorDialog; $d.FullOpen = $true; $d.Color = Get-HexColor $o
            if ($d.ShowDialog() -ne 'OK') { return }
            $o['r'] = New-JFloat ($d.Color.R / 255.0); $o['g'] = New-JFloat ($d.Color.G / 255.0); $o['b'] = New-JFloat ($d.Color.B / 255.0); Set-SvDirty; Fill-YardGrids
        })
}
function Fill-YardGrids {
    $ui = $script:SvUi; $m = $script:Sv.Model; if (-not $m) { return }; $r = $m.Root
    $ui.GridB.Rows.Clear()
    foreach ($o in $r['buildings']) {
        $ty = Get-JIntValue $o['type']; $nm = if ($ty -ge 0 -and $ty -lt $script:BuildingNames.Count) { $script:BuildingNames[$ty] } else { "Building $ty" }
        $stg = Get-JIntValue $o['stage']; $dl = Get-JIntValue $o['constructionDaysLeft']
        $i = $ui.GridB.Rows.Add($nm, '', ''); $ui.GridB.Rows[$i].Tag = $o
        # this building's own list: stages 0..its real maximum (a value already in the save beyond that is kept, and marked)
        $nSt = $(if ($script:BuildingStages[$ty]) { $script:BuildingStages[$ty].Count } else { 10 }); $maxD = Get-MaxBuildDays $ty
        $cell = $ui.GridB.Rows[$i].Cells[1]; $cell.Items.Clear(); for ($k = 0; $k -lt [Math]::Max($nSt, $stg + 1); $k++) { if ($k -lt $nSt -or $k -eq $stg) { [void]$cell.Items.Add((Get-StageLabel $ty $k)) } }; $cell.Value = (Get-StageLabel $ty $stg)
        $dcell = $ui.GridB.Rows[$i].Cells[2]; $dcell.Items.Clear(); for ($k = 0; $k -le [Math]::Max($maxD, $dl); $k++) { if ($k -le $maxD -or $k -eq $dl) { [void]$dcell.Items.Add((Get-DaysLabel $k)) } }; $dcell.Value = (Get-DaysLabel $dl)
    }
    $ui.GridS.Rows.Clear(); $inv = $r['inventory']
    if ($inv) {
        $fs = $inv['feedStorage']; for ($k = 0; $k -lt $fs.Count; $k++) { $i = $ui.GridS.Rows.Add("Feed type $($k + 1)", (Format-LeafText $fs[$k])); $ui.GridS.Rows[$i].Tag = @{ List = $fs; Index = $k } }
        $ms = $inv['medicalSupplyStorage']; for ($k = 0; $k -lt $ms.Count; $k++) { $nm = if ($k -lt $script:MedicalSupplyNames.Count) { $script:MedicalSupplyNames[$k] } else { "Medical supply $($k + 1)" }; $i = $ui.GridS.Rows.Add($nm, (Format-LeafText $ms[$k])); $ui.GridS.Rows[$i].Tag = @{ List = $ms; Index = $k } }
    }
    $ui.GridG.Rows.Clear(); $names = $r['stableGroupNames']; $abbr = $r['stableGroupAbbreviations']; $cols = $r['stableGroupColors']
    for ($k = 0; $k -lt $names.Count; $k++) {
        $i = $ui.GridG.Rows.Add([string]$k, [string]$names[$k], [string]$abbr[$k], ''); $row = $ui.GridG.Rows[$i]; $row.Tag = $k
        if ($k -lt $cols.Count) { $c = Get-HexColor $cols[$k]; $row.Cells[3].Value = ('#{0:X2}{1:X2}{2:X2}' -f $c.R, $c.G, $c.B); $row.Cells[3].Style.BackColor = $c; $lum = 0.3 * $c.R + 0.59 * $c.G + 0.11 * $c.B; $row.Cells[3].Style.ForeColor = $(if ($lum -gt 140) { [Drawing.Color]::Black } else { [Drawing.Color]::White }); $row.Cells[3].Style.SelectionBackColor = $c; $row.Cells[3].Style.SelectionForeColor = $row.Cells[3].Style.ForeColor }
    }
}
function Load-YardTab {
    $ui = $script:SvUi; $m = $script:Sv.Model; if (-not $m) { return }
    $script:SvLoading = $true
    try {
        foreach ($c in $ui.YardBinds) {
            $v = Get-ByPath $m.Root $c.Tag.Path
            if ($null -eq $v) { $c.Enabled = $false; continue }; $c.Enabled = $true
            switch ($c.Tag.Kind) {
                { $_ -in 'text', 'multi' } { $c.Text = ([string]$v).Replace("`r`n", "`n").Replace("`n", "`r`n") }
                'bool' { $c.Checked = [bool]$v }
                'choice' {
                    $n = [int](ConvertTo-Double $v); while ($c.Items.Count -gt $c.Tag.Base) { $c.Items.RemoveAt($c.Items.Count - 1) }
                    if ($n -lt 0 -or $n -ge $c.Tag.Base) { while ($c.Items.Count -lt $n) { [void]$c.Items.Add([string]$c.Items.Count) }; if ($n -ge 0) { [void]$c.Items.Add([string]$n + ' - ' + (Get-Tr 'beyond the game limit')) } }
                    $c.SelectedIndex = [Math]::Min($n, $c.Items.Count - 1)
                }
                default { $d = [decimal](ConvertTo-Double $v); $c.Value = [Math]::Max($c.Minimum, [Math]::Min($c.Maximum, $d)) }
            }
        }
        Fill-YardGrids
    } finally { $script:SvLoading = $false }
    $skip = @{}
    foreach ($k in $m.Root.Keys) { $v = $m.Root[$k]; if ($v -is [System.Collections.IList] -or ($v -is [System.Collections.IDictionary])) { $skip[$k] = 'hide' } }
    foreach ($k in 'starterHorseUuid', 'yardName', 'round', 'money', 'prestige', 'notes', 'equipmentStoreTackStage', 'equipmentStoreClothesStage') { $skip[$k] = 'hide' }
    Fill-Grid $ui.GridY $m.Root $skip @{}
}

function Update-SaveFileList {
    $ui = $script:SvUi; if ($ui.ListedFor -eq $script:CurPath -and $ui.Files.Count) { return }
    $ui.ListedFor = $script:CurPath; $ui.Combo.Items.Clear()
    $games = if ($script:CurPath) { Get-GamesDir $script:CurPath } else { $null }
    $ui.Files = @(Get-SaveFiles $games | Sort-Object @{ e = { $_.Slot } }, @{ e = { $_.N }; Descending = $true })
    foreach ($f in $ui.Files) { [void]$ui.Combo.Items.Add(('{0}  /  {1}     {2:N1} MB     {3}' -f $f.Slot, $f.Name, ($f.Len / 1MB), $f.When.ToString('yyyy-MM-dd HH:mm'))) }
    if ($ui.Combo.Items.Count -gt 0) { $pick = 0; for ($i = 0; $i -lt $ui.Files.Count; $i++) { if ($ui.Files[$i].Name -eq 'save.json') { $pick = $i; break } }; $ui.Combo.SelectedIndex = $pick }
}
function Set-Spoiler([bool]$on) {
    if ($script:SpoilerGuard) { return }
    $script:SpoilerGuard = $true
    try {
        $script:SpoilerFree = $on; if ($on) { $script:Revealed = @{} }
        if ($script:ChkSpoiler) { $script:ChkSpoiler.Checked = $on }
        if ($script:MenuSpoiler) { $script:MenuSpoiler.Checked = $on }
        try { Update-List } catch {}   # hides / shows the unborn foals
        foreach ($it in $script:ListView.Items) { if ($it.Tag) { $it.SubItems[1].Text = Get-TraitString $it.Tag } }
        if ($script:Cur) { Show-Horse $script:Cur; Update-RawBox }
        if ($script:Sv -and $script:Sv.Model) {
            $keep = $script:Sv.Cur; $script:Sv.Cur = $null
            try { Update-SvList } catch {}
            if ($keep) { $h2 = Find-SaveHorse $script:Sv.Model.Root $keep.Id ""; if ($h2) { Show-SvHorse $h2 } else { Show-SvHorse $null } }
        }
        $script:Status.Text = Get-Tr $(if ($on) { 'Spoiler free is on: personalities, potentials and the itchy spot stay hidden until you click them.' } else { 'Spoiler free is off: everything is shown.' })
    } finally { $script:SpoilerGuard = $false }
}
function Add-MenuItem($parent, [string]$text, [string]$action, [string]$keys = '') {
    if ($text -eq '-') { [void]$parent.DropDownItems.Add((New-Object Windows.Forms.ToolStripSeparator)); return $null }
    $mi = New-Object Windows.Forms.ToolStripMenuItem($text); $mi.Tag = $action
    if ($keys) { $mi.ShortcutKeyDisplayString = $keys }
    $mi.Add_Click({ Invoke-MenuAction ([string]$args[0].Tag) })
    [void]$parent.DropDownItems.Add($mi); return $mi
}
$script:ProjectUrl = 'https://github.com/sora-1337/hufschmied'
$script:DiscordUrl = 'https://discord.com/invite/zy8r3jptbs'
# ---- updates: only when the user clicks "Check for updates"; one anonymous request to the project's GitHub release page, nothing else is sent
function ConvertTo-AppVersion([string]$t) { $m = [regex]::Match($t, '(\d+)\.(\d+)(?:\.(\d+))?'); if (-not $m.Success) { return $null }; return [version]($m.Groups[1].Value + '.' + $m.Groups[2].Value + $(if ($m.Groups[3].Success) { '.' + $m.Groups[3].Value } else { '' })) }
function Get-UpdateInfo($rel) {
    # reads a GitHub "latest release" answer; only assets from this project's own releases are accepted
    if (-not $rel -or -not $rel.tag_name) { return $null }
    $ver = ConvertTo-AppVersion ([string]$rel.tag_name); if (-not $ver) { return $null }
    $prefix = $script:ProjectUrl + '/releases/download/'
    $setup = @($rel.assets | Where-Object { $_.name -eq 'Hufschmied-Setup.ps1' -and ([string]$_.browser_download_url).StartsWith($prefix) }) | Select-Object -First 1
    $hash = @($rel.assets | Where-Object { $_.name -eq 'Hufschmied-Setup.ps1.sha256' -and ([string]$_.browser_download_url).StartsWith($prefix) }) | Select-Object -First 1
    return @{ Version = $ver; Tag = [string]$rel.tag_name; Notes = [string]$rel.body; Page = [string]$rel.html_url; SetupUrl = $(if ($setup) { [string]$setup.browser_download_url } else { '' }); HashUrl = $(if ($hash) { [string]$hash.browser_download_url } else { '' }) }
}
function Test-InstalledCopy { return ([string]$script:AppDir).TrimEnd('\') -ieq (Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'Hufschmied\app') }
function Invoke-UpdateCheck {
    $form = $script:Form; $ttl = $script:AppTitle; $cur = ConvertTo-AppVersion $script:AppVersion
    $rel = $null; $err = ''
    try {
        $form.Cursor = 'WaitCursor'; $script:Status.Text = Get-Tr 'Looking for a new version ...'; [Windows.Forms.Application]::DoEvents()
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        $api = $script:ProjectUrl.Replace('https://github.com/', 'https://api.github.com/repos/') + '/releases/latest'
        $rel = Invoke-RestMethod -Uri $api -Headers @{ 'User-Agent' = 'Hufschmied-update-check'; 'Accept' = 'application/vnd.github+json' } -TimeoutSec 12
    } catch { $err = $_.Exception.Message } finally { $form.Cursor = 'Default' }
    $info = Get-UpdateInfo $rel
    if (-not $info) {
        $script:Status.Text = Get-Tr 'Could not check for updates.'
        [void][Windows.Forms.MessageBox]::Show((Get-Tr 'Could not find a published version right now. You may be offline, or no release has been published yet.') + $(if ($err) { "`n`n" + $err } else { '' }), $ttl, 'OK', 'Information'); return
    }
    if ($info.Version -le $cur) { $script:Status.Text = (Get-Tr 'You have the newest version') + ' (' + $script:AppVersion + ').'; [void][Windows.Forms.MessageBox]::Show(((Get-Tr 'You have the newest version') + ' (' + $script:AppVersion + ').'), $ttl, 'OK', 'Information'); return }
    $notes = $info.Notes.Trim(); if ($notes.Length -gt 700) { $notes = $notes.Substring(0, 700) + ' ...' }
    $can = ((Test-InstalledCopy) -and $info.SetupUrl -and $info.HashUrl)
    if (-not $can) {
        $a = [Windows.Forms.MessageBox]::Show(((Get-Tr 'A new version is available:') + ' ' + $info.Tag + "`n`n" + $notes + "`n`n" + (Get-Tr 'This copy cannot update itself (portable copy, or the release has no checksum). Open the download page?')), $ttl, 'YesNo', 'Information')
        if ($a -eq 'Yes' -and $info.Page.StartsWith($script:ProjectUrl)) { try { Start-Process $info.Page } catch {} }; return
    }
    $others = @(); try { $others = @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction Stop | Where-Object { $_.ProcessId -ne $PID -and $_.CommandLine -match 'Hufschmied\.ps1' -and $_.CommandLine -notmatch 'Hufschmied-update' }) } catch {}
    if ($others.Count) { [void][Windows.Forms.MessageBox]::Show((Get-Tr 'Another Hufschmied window is open. Close all other Hufschmied windows first, then update.'), $ttl, 'OK', 'Information'); return }
    if ($script:Horses | Where-Object { $_.Dirty }) { [void][Windows.Forms.MessageBox]::Show((Get-Tr 'Save or discard your unsaved horse changes first, then update.'), $ttl); return }
    if ($script:Sv.Model -and $script:Sv.Model.Dirty) { [void][Windows.Forms.MessageBox]::Show((Get-Tr 'Save or discard your unsaved savestate changes first, then update.'), $ttl); return }
    $a = [Windows.Forms.MessageBox]::Show(((Get-Tr 'A new version is available:') + ' ' + $info.Tag + ' (' + (Get-Tr 'you have') + ' ' + $script:AppVersion + ")`n`n" + $notes + "`n`n" + (Get-Tr 'Download, check it, install, and restart Hufschmied now? Your settings, horses and saves are not touched.')), $ttl, 'YesNo', 'Question')
    if ($a -ne 'Yes') { return }
    try {
        $form.Cursor = 'WaitCursor'; $script:Status.Text = Get-Tr 'Downloading the update ...'; [Windows.Forms.Application]::DoEvents()
        $dir = Join-Path ([IO.Path]::GetTempPath()) ('Hufschmied-update-' + [guid]::NewGuid().ToString('N').Substring(0, 8)); [void](New-Item -ItemType Directory -Path $dir)
        $setup = Join-Path $dir 'Hufschmied-Setup.ps1'; $hf = Join-Path $dir 'Hufschmied-Setup.ps1.sha256'
        Invoke-WebRequest -Uri $info.SetupUrl -OutFile $setup -UseBasicParsing -TimeoutSec 180 -Headers @{ 'User-Agent' = 'Hufschmied-update-check' }
        Invoke-WebRequest -Uri $info.HashUrl -OutFile $hf -UseBasicParsing -TimeoutSec 30 -Headers @{ 'User-Agent' = 'Hufschmied-update-check' }
        $want = ([regex]::Match([IO.File]::ReadAllText($hf), '(?i)\b[0-9a-f]{64}\b')).Value.ToLower(); $got = (Get-FileHash -LiteralPath $setup -Algorithm SHA256).Hash.ToLower()
        if (-not $want -or $want -ne $got) { throw (Get-Tr 'The download did not match its checksum, so it was thrown away.') }
    } catch {
        $form.Cursor = 'Default'; $script:Status.Text = Get-Tr 'The update did not work.'
        [void][Windows.Forms.MessageBox]::Show((Get-Tr 'The update did not work. Nothing was changed.') + "`n`n" + $_.Exception.Message, $ttl, 'OK', 'Warning'); return
    }
    # hand over: a small hidden PowerShell waits for this window to close, runs the checked installer (which restarts the app), then cleans up
    $psExe = Join-Path $PSHOME 'powershell.exe'; $runner = Join-Path $dir 'Hufschmied-update-run.ps1'
    $want = $info.Version.ToString(); $failMsg = (Get-Tr 'The update could not be installed, so nothing changed. Close every Hufschmied window and try Help > Check for updates again.')
    $lines = @(
        'Wait-Process -Id ' + $PID + ' -Timeout 60 -ErrorAction SilentlyContinue',
        "try { & '" + $setup.Replace("'", "''") + "' } catch {}",
        "`$app = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'Hufschmied\app\Hufschmied.ps1'",
        "`$ok = (Test-Path -LiteralPath `$app) -and (Select-String -LiteralPath `$app -SimpleMatch -Pattern ('AppVersion = ''" + $want + "''') -Quiet)",
        "if (-not `$ok) { Add-Type -AssemblyName System.Windows.Forms; [void][Windows.Forms.MessageBox]::Show('" + $failMsg.Replace("'", "''") + "', 'Hufschmied') }",
        'Start-Sleep 2',
        "Remove-Item -LiteralPath '" + $dir.Replace("'", "''") + "' -Recurse -Force -ErrorAction SilentlyContinue"
    )
    [IO.File]::WriteAllText($runner, ($lines -join "`r`n"), (New-Object Text.UTF8Encoding($true)))
    try { [void](Start-Process -FilePath $psExe -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', ('"' + $runner + '"')) -WorkingDirectory ([IO.Path]::GetTempPath()) -WindowStyle Hidden) } catch { $form.Cursor = 'Default'; [void][Windows.Forms.MessageBox]::Show($_.Exception.Message, $ttl); return }
    $script:Status.Text = Get-Tr 'Installing the update - Hufschmied restarts in a moment.'; $script:Form.Close()
}
function Show-WelcomeGuide {
    $first = -not [bool](Get-Setting 'welcomeSeen' $false)
    $d = New-Object Windows.Forms.Form; $d.Text = Get-Tr 'Welcome to Hufschmied'; $d.Size = New-Object Drawing.Size(780, 600); $d.StartPosition = 'CenterScreen'; $d.BackColor = $script:Bg; $d.Font = New-Object Drawing.Font('Segoe UI', 10); $d.FormBorderStyle = 'FixedDialog'; $d.MinimizeBox = $false; $d.MaximizeBox = $false; $d.ShowInTaskbar = $false
    $pages = New-Object Collections.ArrayList
    function New-WPage { $pg = New-Object Windows.Forms.FlowLayoutPanel; $pg.FlowDirection = 'TopDown'; $pg.WrapContents = $false; $pg.Location = New-Object Drawing.Point(0, 0); $pg.Size = New-Object Drawing.Size(764, 470); $pg.Padding = New-Object Windows.Forms.Padding(28, 20, 28, 0); $pg.Visible = $false; $d.Controls.Add($pg); [void]$pages.Add($pg); return $pg }
    function Add-WText($pg, [string]$text, [bool]$head = $false, $color = $null) { $l = New-Object Windows.Forms.Label; $l.AutoSize = $true; $l.MaximumSize = New-Object Drawing.Size(700, 0); $l.Text = Get-Tr $text; $l.ForeColor = $(if ($color) { $color } else { $script:Ink }); $l.Margin = New-Object Windows.Forms.Padding(0, 0, 0, 10); if ($head) { $l.Font = New-Object Drawing.Font('Segoe UI Semibold', 17); $l.Margin = New-Object Windows.Forms.Padding(0, 0, 0, 12) }; $pg.Controls.Add($l); return $l }
    function Add-WCard($pg, [string]$mode, [string]$title, [string]$body) {
        $pal = $script:Pal[$mode]; $c = New-Object Windows.Forms.Panel; $c.Size = New-Object Drawing.Size(706, 104); $c.BackColor = $pal.Tint; $c.Margin = New-Object Windows.Forms.Padding(0, 4, 0, 10)
        $bar = New-Object Windows.Forms.Panel; $bar.Dock = 'Left'; $bar.Width = 14; $bar.BackColor = $pal.Head; $c.Controls.Add($bar)
        $t = New-Object Windows.Forms.Label; $t.Text = Get-Tr $title; $t.Font = New-Object Drawing.Font('Segoe UI Semibold', 12.5); $t.ForeColor = $pal.Ink; $t.AutoSize = $true; $t.Location = New-Object Drawing.Point(30, 10); $c.Controls.Add($t); $t.BringToFront()
        $b = New-Object Windows.Forms.Label; $b.Text = Get-Tr $body; $b.ForeColor = $pal.Ink; $b.AutoSize = $true; $b.MaximumSize = New-Object Drawing.Size(650, 0); $b.Location = New-Object Drawing.Point(30, 40); $c.Controls.Add($b); $b.BringToFront()
        $pg.Controls.Add($c) }
    # 1: modes
    $p1 = New-WPage
    [void](Add-WText $p1 'Welcome to Hufschmied' $true)
    [void](Add-WText $p1 'A gentle workshop for your horses in Horses of Hoofprint Bay. It has two modes, and the colour of the window always tells you which one you are in:')
    Add-WCard $p1 'bay' 'Green = Ferry mode' 'Works on your Ferry horses: the single horse files in your Horses folder. Edit them, repaint them, share them as a zip, or hand them to a friend.'
    Add-WCard $p1 'save' 'Purple = Savestate mode' 'Works inside a whole savestate (a ranch save): every horse in the yard, parents, semen, health checks. Switch any time under View, or with Ctrl+1 and Ctrl+2.'
    [void](Add-WText $p1 'Hufschmied keeps a backup before it changes any file, and it refuses to save while the game is running.' $false $script:Muted)
    # 2: responsibility
    $p2 = New-WPage
    [void](Add-WText $p2 'Use it responsibly' $true)
    $r = Add-WText $p2 'As this allows you to do nearly anything, use it responsibly. Do not rob yourself of the fun of the game. Most often the challenge is the biggest part of the fun.'; $r.Font = New-Object Drawing.Font('Segoe UI', 13)
    [void](Add-WText $p2 'Hufschmied is a fan-made tool. It is not made by or connected to the game studio. It never uploads anything: your horses and saves stay on this PC.' $false $script:Muted)
    # 3: folders
    $p3 = New-WPage
    [void](Add-WText $p3 'Your game folders' $true)
    [void](Add-WText $p3 'These are the folders Hufschmied found. If they look right, just continue. You can change them any time under Settings > Folders.')
    $hpFound = $(if ($script:CurPath) { $script:CurPath } else { Find-HorseFolder }); $hp0 = [string](Get-Setting 'horsesPath' ''); if (-not $hp0) { $hp0 = [string]$hpFound }
    $sg0 = [string](Get-Setting 'savesPath' ''); if (-not $sg0 -and $hp0) { $sg0 = [string](Get-GamesDir $hp0) }
    $boxes = @{}
    foreach ($row in @(@('horsesPath', 'Horses folder', $hp0), @('savesPath', 'Savestates folder', $sg0))) {
        $l = Add-WText $p3 $row[1]; $l.Font = New-Object Drawing.Font('Segoe UI Semibold', 10.5); $l.Margin = New-Object Windows.Forms.Padding(0, 6, 0, 2)
        $fl = New-Object Windows.Forms.FlowLayoutPanel; $fl.AutoSize = $true; $fl.WrapContents = $false; $fl.Margin = New-Object Windows.Forms.Padding(0, 0, 0, 2)
        $tb = New-Object Windows.Forms.TextBox; $tb.Width = 540; $tb.BorderStyle = 'FixedSingle'; $tb.Text = $row[2]; $tb.Margin = New-Object Windows.Forms.Padding(0, 4, 8, 0); $boxes[$row[0]] = $tb
        $bb = New-Btn 'Change...' $false; $bb.Tag = @{ Box = $tb; Title = $row[1] }; $bb.Add_Click({ $x = $args[0].Tag; $fd = New-Object Windows.Forms.FolderBrowserDialog; $fd.Description = Get-Tr $x.Title; if ($x.Box.Text -and (Test-Path -LiteralPath $x.Box.Text)) { $fd.SelectedPath = $x.Box.Text }; if ($fd.ShowDialog() -eq 'OK') { $x.Box.Text = $fd.SelectedPath } })
        $fl.Controls.Add($tb); $fl.Controls.Add($bb); $p3.Controls.Add($fl)
        $ok = $row[2] -and (Test-Path -LiteralPath $row[2]); $st = Add-WText $p3 $(if ($ok) { 'Found - looks good.' } else { 'Not found - please pick it with Change... (or skip and set it up later).' }) $false $(if ($ok) { Get-Col '3E8E5A' } else { $script:StudioWarn })
    }
    # 4: pictures
    $p4 = New-WPage
    [void](Add-WText $p4 'Horse pictures (one-time setup)' $true)
    [void](Add-WText $p4 'The game keeps its artwork in packed files, and Hufschmied may not ship that artwork. So the pictures are built on your own PC, once, from your own copy of the game:')
    foreach ($ln in @('1. Hufschmied downloads AssetRipper (free, open source) from its official GitHub page, about 40 MB.', '2. AssetRipper reads your own game files into a temporary folder (about 2 GB). It is deleted afterwards.', '3. Hufschmied builds a small picture pack for your PC only. Nothing is uploaded anywhere, and the pack is never shared.')) { $x = Add-WText $p4 $ln; $x.Margin = New-Object Windows.Forms.Padding(14, 0, 0, 6) }
    $havePack = [bool](Get-HorsePackPath)
    $cbPic = New-Object Windows.Forms.CheckBox; $cbPic.AutoSize = $true; $cbPic.Text = Get-Tr 'Set up the horse pictures when I finish (takes a few minutes, can run in the background)'; $cbPic.Checked = (-not $havePack); $cbPic.ForeColor = $script:Ink; $cbPic.Margin = New-Object Windows.Forms.Padding(0, 14, 0, 6); $p4.Controls.Add($cbPic)
    [void](Add-WText $p4 $(if ($havePack) { 'A picture pack is already installed on this PC.' } else { 'You can also do this later: Edit > Set up horse pictures. Without it everything works, only the horse pictures are missing.' }) $false $script:Muted)
    $bar = New-Object Windows.Forms.FlowLayoutPanel; $bar.Dock = 'Bottom'; $bar.FlowDirection = 'RightToLeft'; $bar.Height = 60; $bar.Padding = New-Object Windows.Forms.Padding(14, 10, 14, 6)
    $bNext = New-Btn 'Next' $true; $bBack = New-Btn 'Back' $false; $bSkip = New-Btn 'Close' $false; $bar.Controls.AddRange(@($bNext, $bBack, $bSkip)); $d.Controls.Add($bar)
    $dots = New-Object Windows.Forms.Label; $dots.AutoSize = $true; $dots.ForeColor = $script:Muted; $dots.Location = New-Object Drawing.Point(28, 485); $d.Controls.Add($dots)
    $st = @{ I = 0; Done = $false }
    $show = { for ($k = 0; $k -lt $pages.Count; $k++) { $pages[$k].Visible = ($k -eq $st.I) }; $bBack.Enabled = ($st.I -gt 0); $bNext.Text = Get-Tr $(if ($st.I -eq $pages.Count - 1) { 'Finish' } else { 'Next' }); $dots.Text = ((0..($pages.Count - 1) | ForEach-Object { if ($_ -eq $st.I) { [string][char]0x25CF } else { [string][char]0x25CB } }) -join ' ') }
    $bNext.Add_Click({ if ($st.I -lt $pages.Count - 1) { $st.I++; & $show } else { $st.Done = $true; $d.Close() } })
    $bBack.Add_Click({ if ($st.I -gt 0) { $st.I--; & $show } })
    $bSkip.Add_Click({ $d.Close() })
    $d.AcceptButton = $bNext; Finish-Form $d; & $show
    $pick = $env:HUFSCHMIED_WELCOMEPAGE; if ($pick -match '^\d$') { $st.I = [int]$pick; & $show }
    try {
        [void]$d.ShowDialog($script:Form)
        if ($first -or $st.Done) { Set-Setting 'welcomeSeen' $true }
        if (-not $st.Done) { return }
        $hp = $boxes['horsesPath'].Text.Trim(); $sg = $boxes['savesPath'].Text.Trim()
        if ($hp -and (Test-Path -LiteralPath $hp -PathType Container)) { if ($hp -ine [string](Get-Setting 'horsesPath' '') -and $hp -ine [string]$hpFound) { Set-Setting 'horsesPath' $hp } }
        if ($sg -and (Test-Path -LiteralPath $sg -PathType Container)) { if ($sg -ine [string](Get-Setting 'savesPath' '') -and $sg -ine [string](Get-GamesDir $hp0)) { Set-Setting 'savesPath' $sg } }
        if ($script:SvUi) { $script:SvUi.ListedFor = $null }
        $np = $(if ($hp) { $hp } else { $null })
        if ($np -and (Test-Path -LiteralPath $np) -and $script:CurPath -and $np.TrimEnd('\') -ine $script:CurPath.TrimEnd('\')) { Import-Folder $np }
        if ($cbPic.Checked) { Invoke-SetupPictures }
    } finally { $d.Dispose() }
}
function Show-PathsDialog {
    $d = New-Object Windows.Forms.Form; $d.Text = Get-Tr 'Folders'; $d.Size = New-Object Drawing.Size(720, 400); $d.StartPosition = 'CenterParent'; $d.BackColor = $script:Bg; $d.Font = New-Object Drawing.Font('Segoe UI', 10); $d.FormBorderStyle = 'FixedDialog'; $d.MinimizeBox = $false; $d.MaximizeBox = $false; $d.ShowInTaskbar = $false
    $t = New-Object Windows.Forms.TableLayoutPanel; $t.Dock = 'Fill'; $t.Padding = New-Object Windows.Forms.Padding(18, 14, 18, 8); $t.ColumnCount = 3
    [void]$t.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle('Percent', 100))); [void]$t.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle('AutoSize'))); [void]$t.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle('AutoSize')))
    $rows = @(
        @('horsesPath', 'Horses folder', 'The Horses folder inside Saves~ (your Ferry horse files). Leave empty to let Hufschmied find it.', (Find-HorseFolder)),
        @('savesPath', 'Savestates folder', 'The Games folder that holds your save slots (Ranch, 1, 2 ...). Leave empty to use the Games folder next to the Horses folder.', $(if ($script:CurPath) { Get-GamesDir $script:CurPath } else { $null })))
    $boxes = @{}
    foreach ($r in $rows) {
        $l = New-Object Windows.Forms.Label; $l.Text = Get-Tr $r[1]; $l.AutoSize = $true; $l.Font = New-Object Drawing.Font('Segoe UI Semibold', 10.5); $l.Margin = New-Object Windows.Forms.Padding(0, 10, 0, 2)
        $row = $t.RowCount; $t.RowCount = $row + 1; [void]$t.RowStyles.Add((New-Object Windows.Forms.RowStyle('AutoSize'))); $t.Controls.Add($l, 0, $row); $t.SetColumnSpan($l, 3)
        $tb = New-Object Windows.Forms.TextBox; $tb.Dock = 'Fill'; $tb.BorderStyle = 'FixedSingle'; $tb.Text = [string](Get-Setting $r[0] ''); $tb.Margin = New-Object Windows.Forms.Padding(0, 3, 8, 3); $boxes[$r[0]] = $tb
        $bb = New-Btn 'Browse...' $false; $bb.Tag = @{ Box = $tb; Title = $r[1] }; $bb.Add_Click({ $x = $args[0].Tag; $fd = New-Object Windows.Forms.FolderBrowserDialog; $fd.Description = Get-Tr $x.Title; if ($x.Box.Text -and (Test-Path -LiteralPath $x.Box.Text)) { $fd.SelectedPath = $x.Box.Text }; if ($fd.ShowDialog() -eq 'OK') { $x.Box.Text = $fd.SelectedPath } })
        $ba = New-Btn 'Automatic' $false; $ba.Tag = $tb; $ba.Add_Click({ $args[0].Tag.Text = '' })
        $row = $t.RowCount; $t.RowCount = $row + 1; [void]$t.RowStyles.Add((New-Object Windows.Forms.RowStyle('AutoSize'))); $t.Controls.Add($tb, 0, $row); $t.Controls.Add($bb, 1, $row); $t.Controls.Add($ba, 2, $row)
        $n = New-Object Windows.Forms.Label; $n.AutoSize = $true; $n.MaximumSize = New-Object Drawing.Size(640, 0); $n.ForeColor = $script:Muted
        $n.Text = (Get-Tr $r[2]) + $(if ($r[3]) { "`n" + (Get-Tr 'Found automatically:') + ' ' + $r[3] } else { "`n" + (Get-Tr 'Nothing found automatically.') })
        $row = $t.RowCount; $t.RowCount = $row + 1; [void]$t.RowStyles.Add((New-Object Windows.Forms.RowStyle('AutoSize'))); $t.Controls.Add($n, 0, $row); $t.SetColumnSpan($n, 3)
    }
    $bar = New-Object Windows.Forms.FlowLayoutPanel; $bar.Dock = 'Bottom'; $bar.FlowDirection = 'RightToLeft'; $bar.Height = 52; $bar.Padding = New-Object Windows.Forms.Padding(14, 8, 14, 6)
    $bOk = New-Btn 'Save folders' $true; $bOk.DialogResult = 'OK'; $bCancel = New-Btn 'Cancel' $false; $bCancel.DialogResult = 'Cancel'; $bar.Controls.AddRange(@($bOk, $bCancel))
    $d.Controls.Add($t); $d.Controls.Add($bar); $d.AcceptButton = $bOk; $d.CancelButton = $bCancel
    Finish-Form $d
    try {
        while ($true) {
            if ($d.ShowDialog($script:Form) -ne 'OK') { return }
            $bad = @(); foreach ($k in 'horsesPath', 'savesPath') { $v = $boxes[$k].Text.Trim(); if ($v -and -not (Test-Path -LiteralPath $v -PathType Container)) { $bad += $v } }
            if ($bad.Count) { [void][Windows.Forms.MessageBox]::Show(((Get-Tr 'This folder does not exist:') + "`n" + ($bad -join "`n")), $script:AppTitle, 'OK', 'Warning'); continue }
            break
        }
        $hp = $boxes['horsesPath'].Text.Trim(); $sp = $boxes['savesPath'].Text.Trim()
        Set-Setting 'horsesPath' $hp; Set-Setting 'savesPath' $sp
        if ($script:SvUi) { $script:SvUi.ListedFor = $null }
        $target = $(if ($hp) { $hp } else { Find-HorseFolder })
        if ($target -and $script:CurPath -and ($target.TrimEnd('\') -ine $script:CurPath.TrimEnd('\'))) {
            if (@($script:Horses | Where-Object { $_.Dirty }).Count -and [Windows.Forms.MessageBox]::Show((Get-Tr 'Switching folders drops your unsaved changes. Continue?'), $script:AppTitle, 'YesNo', 'Question') -ne 'Yes') { $script:Status.Text = Get-Tr 'Folders saved. The new horses folder is used the next time Hufschmied starts.'; return }
            Import-Folder $target
        }
        if ($script:Mode -eq 'save' -and $script:SvUi) { try { Update-SaveFileList } catch {} }
        $script:Status.Text = Get-Tr 'Folders saved. Hufschmied remembers them.'
    } finally { $d.Dispose() }
}
function Build-Menus {
    $m = $script:Menu; $m.Items.Clear(); $save = ($script:Mode -eq 'save')
    $pal = $script:Pal[(Get-PalKey)]; $m.BackColor = $pal.Band; $m.ForeColor = $pal.Ink
    $mFile = New-Object Windows.Forms.ToolStripMenuItem('File'); $mEdit = New-Object Windows.Forms.ToolStripMenuItem($(if ($save) { 'Edit - savestate' } else { 'Edit - horse' }))
    $mShare = New-Object Windows.Forms.ToolStripMenuItem('Share'); $mHist = New-Object Windows.Forms.ToolStripMenuItem('History'); $mView = New-Object Windows.Forms.ToolStripMenuItem('View'); $mSet = New-Object Windows.Forms.ToolStripMenuItem('Settings'); $mHelp = New-Object Windows.Forms.ToolStripMenuItem('Help')
    $mEdit.Font = New-Object Drawing.Font('Segoe UI Semibold', 10)
    if ($save) {
        [void](Add-MenuItem $mFile 'Save' 'save' 'Ctrl+S'); [void](Add-MenuItem $mFile 'Save a copy...' 'sv-copy'); [void](Add-MenuItem $mFile '-' ''); [void](Add-MenuItem $mFile 'Open a save file...' 'sv-browse'); [void](Add-MenuItem $mFile '-' ''); [void](Add-MenuItem $mFile 'Exit' 'exit')
        [void](Add-MenuItem $mEdit 'New horse (generator)...' 'gen'); [void](Add-MenuItem $mEdit '-' ''); [void](Add-MenuItem $mEdit 'Open in horse editor (Pokedex view)' 'sv-pokedex'); [void](Add-MenuItem $mEdit 'Extract horse to Ferry horses...' 'sv-extract'); [void](Add-MenuItem $mEdit 'Quick share (Discord)' 'quickshare'); [void](Add-MenuItem $mEdit 'Integrate a Ferry horse into the save...' 'sv-integrate'); [void](Add-MenuItem $mEdit '-' '')
        [void](Add-MenuItem $mEdit 'Remove from yard...' 'sv-remove'); [void](Add-MenuItem $mEdit 'Erase completely...' 'sv-erase'); [void](Add-MenuItem $mEdit 'Change gender...' 'sv-gender'); [void](Add-MenuItem $mEdit 'Set parents...' 'sv-parents'); [void](Add-MenuItem $mEdit 'Semen and stock...' 'semen')
        [void](Add-MenuItem $mEdit '-' ''); [void](Add-MenuItem $mEdit 'Check the save again' 'sv-scan'); [void](Add-MenuItem $mEdit 'Fix ticked problems' 'sv-fix')
    } else {
        [void](Add-MenuItem $mFile 'Save' 'save' 'Ctrl+S'); [void](Add-MenuItem $mFile '-' ''); [void](Add-MenuItem $mFile 'Choose horses folder...' 'folder'); [void](Add-MenuItem $mFile 'Show horses in Explorer' 'explorer'); [void](Add-MenuItem $mFile 'Refresh' 'refresh'); [void](Add-MenuItem $mFile '-' ''); [void](Add-MenuItem $mFile 'Exit' 'exit')
        [void](Add-MenuItem $mEdit 'New horse (generator)...' 'gen'); [void](Add-MenuItem $mEdit '-' '')
        [void](Add-MenuItem $mEdit 'Repair damaged horse files' 'heal'); [void](Add-MenuItem $mEdit '-' '')
        [void](Add-MenuItem $mEdit 'Integrate this horse into the open savestate...' 'bay-integrate'); [void](Add-MenuItem $mEdit 'Semen and stock (savestate horse)...' 'semen'); [void](Add-MenuItem $mEdit '-' '')
        [void](Add-MenuItem $mEdit 'Cure all conditions' 'cure'); [void](Add-MenuItem $mEdit 'Make spotless' 'clean'); [void](Add-MenuItem $mEdit 'Train to full potential' 'pot'); [void](Add-MenuItem $mEdit 'Add a personality' 'addp'); [void](Add-MenuItem $mEdit '-' ''); [void](Add-MenuItem $mEdit 'Redraw picture from horse data...' 'regenpic'); [void](Add-MenuItem $mEdit 'Set up horse pictures (one time)...' 'setuppics')
        [void](Add-MenuItem $mShare 'Quick share (Discord)' 'quickshare'); [void](Add-MenuItem $mShare '-' ''); [void](Add-MenuItem $mShare 'Export zip...' 'exzip'); [void](Add-MenuItem $mShare 'Copy to folder...' 'exfolder'); [void](Add-MenuItem $mShare '-' ''); [void](Add-MenuItem $mShare 'Import...' 'import')
    }
    [void](Add-MenuItem $mHist 'History and revert...' 'history' 'Ctrl+H'); [void](Add-MenuItem $mHist 'Discard unsaved changes' 'discard'); [void](Add-MenuItem $mHist '-' ''); [void](Add-MenuItem $mHist 'Backups...' 'backups')
    [void](Add-MenuItem $mView 'Ferry horses' 'mode-bay' 'Ctrl+1'); [void](Add-MenuItem $mView 'Savestate' 'mode-save' 'Ctrl+2'); [void](Add-MenuItem $mView '-' '')
    $sp = Add-MenuItem $mView 'Spoiler free' 'spoiler'; $sp.Checked = $script:SpoilerFree; $script:MenuSpoiler = $sp
    $dk = Add-MenuItem $mView 'Dark mode' 'dark'; $dk.Checked = $script:Dark
    [void](Add-MenuItem $mSet 'Folders (horses and savestates)...' 'paths')
    [void](Add-MenuItem $mHelp 'How this works' 'help'); [void](Add-MenuItem $mHelp 'Welcome guide (modes, folders, pictures)...' 'welcome'); [void](Add-MenuItem $mHelp '-' '')
    [void](Add-MenuItem $mHelp 'Check for updates...' 'update'); [void](Add-MenuItem $mHelp '-' '')
    [void](Add-MenuItem $mHelp 'Project page on GitHub (screenshots, Q&A, how it works)' 'web'); [void](Add-MenuItem $mHelp 'Safety and architecture overview (for the careful)' 'webdocs'); [void](Add-MenuItem $mHelp 'Horses of Hoofprint Bay Discord (community)' 'discord')
    [void](Add-MenuItem $mHelp '-' ''); $vi = Add-MenuItem $mHelp ('Hufschmied ' + $script:AppVersion + '  -  ' + (Get-Tr 'released') + ' ' + $script:AppReleased) 'version'; $vi.Enabled = $false
    foreach ($x in @($mFile, $mEdit)) { [void]$m.Items.Add($x) }
    if (-not $save) { [void]$m.Items.Add($mShare) }
    foreach ($x in @($mHist, $mView, $mSet, $mHelp)) { [void]$m.Items.Add($x) }
    $mEdit.Add_DropDownOpening({ Update-MenuState }); $mFile.Add_DropDownOpening({ Update-MenuState }); $mHist.Add_DropDownOpening({ Update-MenuState })
    foreach ($top in $m.Items) { $top.ForeColor = $pal.Ink; $top.DropDown.BackColor = $script:Card; $top.DropDown.ForeColor = $script:Ink; foreach ($mi in $top.DropDownItems) { $mi.BackColor = $script:Card; $mi.ForeColor = $(if ($mi.Tag -eq 'version') { $script:Muted } else { $script:Ink }) } }
    Localize-Controls $m
}
function Update-MenuState {
    $save = ($script:Mode -eq 'save'); $hasH = if ($save) { [bool]$script:Sv.Cur } else { [bool]$script:Cur }; $hasM = if ($save) { [bool]$script:Sv.Model } else { $true }
    foreach ($top in $script:Menu.Items) {
        foreach ($mi in $top.DropDownItems) {
            if ($mi -isnot [Windows.Forms.ToolStripMenuItem]) { continue }
            switch ([string]$mi.Tag) {
                'sv-remove' { $mi.Enabled = ($hasH -and ($script:Sv.Cur.Sec -in 'horses', 'boardedHorses')) }
                'sv-pokedex' { $mi.Enabled = $hasH } 'quickshare' { $mi.Enabled = ($hasH -or $script:Mode -eq 'bay') } 'sv-extract' { $mi.Enabled = $hasH } 'sv-integrate' { $mi.Enabled = $hasM } 'bay-integrate' { $mi.Enabled = $hasH }
                'semen' { $sh = Get-SemenTarget; $mi.Enabled = [bool]($sh -and (Get-JIntValue $sh['gender']) -eq 1) }
                'sv-erase' { $mi.Enabled = $hasH } 'sv-gender' { $mi.Enabled = $hasH } 'sv-parents' { $mi.Enabled = $hasH }
                'sv-scan' { $mi.Enabled = $hasM } 'sv-fix' { $mi.Enabled = $hasM } 'sv-copy' { $mi.Enabled = $hasM }
                'cure' { $mi.Enabled = $hasH } 'clean' { $mi.Enabled = $hasH } 'pot' { $mi.Enabled = $hasH } 'addp' { $mi.Enabled = $hasH }
                'history' { $mi.Enabled = ($hasM -and ($save -or $hasH)) } 'discard' { $mi.Enabled = ($hasM -and ($save -or $hasH)) }
            }
        }
    }
}
function Invoke-MenuAction([string]$a) {
    $sv = $script:SvUi
    switch ($a) {
        'save' { if ($script:Mode -eq 'save' -or ($script:Cur -and $script:Cur.FromSave)) { [void](Save-SvModel) } else { [void](Save-All) } }
        'exit' { $script:Form.Close() }
        'folder' { $script:BtnFolder.PerformClick() } 'explorer' { $script:BtnExplorer.PerformClick() } 'refresh' { $script:BtnRefresh.PerformClick() }
        'heal' { Invoke-Heal } 'cure' { $script:BtnCure.PerformClick() } 'clean' { $script:BtnClean.PerformClick() } 'pot' { $script:BtnPot.PerformClick() } 'addp' { $script:BtnAddP.PerformClick() }
        'semen' { Invoke-SemenMenu } 'gen' { Show-HorseGenerator } 'setuppics' { Invoke-SetupPictures } 'regenpic' { Invoke-RegenPictures } 'quickshare' { Invoke-QuickShare } 'exzip' { Invoke-Export $true } 'exfolder' { Invoke-Export $false } 'import' { Invoke-Import }
        'sv-copy' { $sv.BtnCopy.PerformClick() } 'sv-scan' { $sv.BtnScan.PerformClick() } 'sv-fix' { $sv.BtnFix.PerformClick() }
        'sv-browse' { $sv.BtnBrowse.PerformClick() }
        'sv-pokedex' { Open-InHorseEditor } 'sv-extract' { Invoke-Extract } 'sv-integrate' { Invoke-Integrate }
        'bay-integrate' {
            if (-not $script:Sv.Model) { $script:Status.Text = 'Open a save in Savestate mode first, then send the horse over.'; return }
            $rec = $script:Cur; if ($rec.FromSave) { $script:Status.Text = 'This horse is already inside the savestate.'; return }
            Set-Mode 'save'; Invoke-Integrate $rec
        }
        'sv-remove' { Invoke-SvAction 'remove' } 'sv-erase' { Invoke-SvAction 'erase' } 'sv-gender' { Invoke-SvAction 'gender' } 'sv-parents' { Invoke-SvAction 'parents' }
        'history' { Show-HistoryDialog }
        'back' { Close-HorseEditorToSave }
        'discard' { Invoke-Discard }
        'backups' { Show-BackupsDialog }
        'mode-bay' { Switch-Mode 'bay' } 'mode-save' { Switch-Mode 'save' }
        'spoiler' { Set-Spoiler (-not $script:SpoilerFree) }
        'dark' { Set-Theme (-not $script:Dark) }
        'paths' { Show-PathsDialog }
        'welcome' { Show-WelcomeGuide }
        'web' { try { Start-Process $script:ProjectUrl } catch {} }
        'update' { Invoke-UpdateCheck }
        'discord' { try { Start-Process $script:DiscordUrl } catch {} }
        'webdocs' { try { Start-Process ($script:ProjectUrl + '/blob/main/docs/SAFETY.md') } catch {} }
        'help' { $script:BtnHelp.PerformClick() }
    }
}
function Invoke-Discard {
    if ($script:Mode -eq 'save') {
        $m = $script:Sv.Model; if (-not $m -or -not $m.Dirty) { $script:Status.Text = 'Nothing to discard.'; return }
        if ([Windows.Forms.MessageBox]::Show('Throw away all unsaved changes to this save and reload it from disk?', $script:AppTitle, 'YesNo', 'Question') -ne 'Yes') { return }
        $m.Dirty = $false; Open-SaveIntoUi $m.Path; $script:Status.Text = 'Back to the file on disk.'
    } else {
        if ($null -eq $script:Cur) { return }
        if ($script:Cur.FromSave) { $script:Status.Text = 'This horse is part of the savestate - use History in Savestate mode to go back.'; return }
        try { $r = Read-HorseFile $script:Cur.Path; $script:Cur.Root = $r.Root; $script:Cur.Text = $r.Text; $script:Cur.Dirty = $false } catch { $script:Status.Text = 'Could not reload: ' + $_.Exception.Message; return }
        Show-Horse $script:Cur; Update-List; Update-Title; $script:Status.Text = 'Back to the file on disk.'
    }
}
function Switch-Mode([string]$mode) {
    if ($script:SaveRec) { Close-HorseEditorToSave; if ($mode -eq 'save') { return } }
    Set-Mode $mode
}
function Set-Mode([string]$mode) {
    $script:NavStamp = [Environment]::TickCount
    Invoke-NoFlicker { Set-ModeCore $mode }
    if (-not $script:Headless -and $env:HUFSCHMIED_NODB -ne '1') { if (-not $script:DbDone) { $script:DbDone = @{} }; if (-not $script:DbDone[$mode]) { $script:DbDone[$mode] = $true; Enable-DoubleBuffer $script:Form } }
}
function Set-ModeCore([string]$mode) {
    $script:Mode = $mode; $pk = Get-PalKey; $pal = $script:Pal[$pk]; $save = ($mode -eq 'save'); $lav = ($pk -eq 'save')
    $script:Form.SuspendLayout()
    $script:Form.BackColor = $pal.Bg
    $script:TitleStrip.BackColor = $pal.Band; $script:TitleLbl.ForeColor = $pal.Head; $script:TitleLbl.BackColor = $pal.Band; $script:SubLbl.BackColor = $pal.Band; $script:ChkSpoiler.BackColor = $pal.Band
    $script:SubLbl.Text = $(if ($save) { Get-Tr 'savestate - editing the whole ranch save' } elseif ($script:SaveRec) { 'horse editor - ' + (Get-HorseName $script:SaveRec) + ', opened from the savestate' } else { Get-Tr 'bay horses - editing exported horse files' })
    $script:BtnBack.Visible = (-not $save -and [bool]$script:SaveRec)
    $script:BayStage.Visible = -not $save; $script:BayBar.Visible = -not $save; $script:SaveStage.Visible = $save
    $script:BtnModeBay.BackColor = $(if ($lav) { $script:Pal.bay.Tint } else { $script:Pal.bay.Acc }); $script:BtnModeBay.ForeColor = $script:Pal.bay.Ink
    $script:BtnModeSave.BackColor = $(if ($lav) { $script:Pal.save.Acc } else { $script:Pal.save.Tint }); $script:BtnModeSave.ForeColor = $script:Pal.save.Ink
    # hover / pressed stay in the mode's own colour family (the generic grey hover turned these into a dark box)
    foreach ($mb in @(@($script:BtnModeBay, 'bay', (-not $lav)), @($script:BtnModeSave, 'save', $lav))) {
        $mp = $script:Pal[$mb[1]]; $fa = $mb[0].FlatAppearance
        $fa.MouseOverBackColor = $(if ($mb[2]) { $mp.Dk } else { $mp.Acc }); $fa.MouseDownBackColor = $mp.Dk
    }
    foreach ($b in @($script:BtnSaveBay, $script:BtnBack, $script:BtnQs)) { if ($b) { $b.BackColor = $pal.Acc; $b.ForeColor = $pal.Ink; $b.FlatAppearance.MouseOverBackColor = $pal.Dk } }
    if ($script:Tabs) { $script:Tabs.Invalidate() }
    $script:Form.ResumeLayout(); $script:Form.PerformLayout()
    if ($script:Tabs) { Update-StripCover $script:Tabs $script:Bg }; if ($script:SvUi -and $script:SvUi.Tabs) { Update-StripCover $script:SvUi.Tabs $script:Pal.save.Bg }
    $mk = $mode + '|' + $script:Dark + '|' + $script:Lang + '|' + $script:SpoilerFree
    # menus only change with mode, theme, language or spoiler state: build each variant once, then just swap it in
    if (-not $script:MenuCache -or $script:MenuCache.Dark -ne $script:Dark -or $script:MenuCache.Lang -ne $script:Lang) { $script:MenuCache = @{ Dark = $script:Dark; Lang = $script:Lang; Sets = @{} } }
    $ent = $script:MenuCache.Sets[$mk]
    if ($ent) { $mm = $script:Menu; $mm.Items.Clear(); $mm.BackColor = $script:Pal[(Get-PalKey)].Band; $mm.Items.AddRange([Windows.Forms.ToolStripItem[]]$ent.Items); $script:MenuSpoiler = $ent.Spoiler }
    else { Build-Menus; $script:MenuCache.Sets[$mk] = @{ Items = @($script:Menu.Items | ForEach-Object { $_ }); Spoiler = $script:MenuSpoiler } }
    if ($save) { Update-SaveFileList; Update-SvTitle } else { Update-Title }
    $script:Form.Invalidate($true)
}

# =============================================================== app icon (drawn in code: a little mint tile with a lucky horseshoe) ====
function New-AppIconBitmap([int]$sz) {
    $bmp = New-Object Drawing.Bitmap $sz, $sz, ([Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [Drawing.Graphics]::FromImage($bmp); $g.SmoothingMode = 'AntiAlias'; $g.PixelOffsetMode = 'HighQuality'
    $u = $sz / 100.0
    # rounded tile with a soft vertical gradient
    $r = 22 * $u; $d = 2 * $r; $x0 = 3 * $u; $x1 = 97 * $u - $d
    $gp = New-Object Drawing.Drawing2D.GraphicsPath
    $gp.AddArc($x0, $x0, $d, $d, 180, 90); $gp.AddArc($x1, $x0, $d, $d, 270, 90); $gp.AddArc($x1, $x1, $d, $d, 0, 90); $gp.AddArc($x0, $x1, $d, $d, 90, 90); $gp.CloseFigure()
    $lb = New-Object Drawing.Drawing2D.LinearGradientBrush((New-Object Drawing.PointF(0, 0)), (New-Object Drawing.PointF(0, [single]$sz)), [Drawing.Color]::FromArgb(255, 140, 214, 186), [Drawing.Color]::FromArgb(255, 78, 156, 134))
    $g.FillPath($lb, $gp); $op = New-Object Drawing.Pen([Drawing.Color]::FromArgb(255, 56, 120, 102), [single][Math]::Max(1, 2.2 * $u)); $g.DrawPath($op, $gp)
    # horseshoe: thick open arc, cream, with a soft shadow underneath
    $rect = New-Object Drawing.RectangleF([single](27 * $u), [single](24 * $u), [single](46 * $u), [single](48 * $u))
    $rs = New-Object Drawing.RectangleF($rect.X, ($rect.Y + 3 * $u), $rect.Width, $rect.Height)
    $sh = New-Object Drawing.Pen([Drawing.Color]::FromArgb(70, 20, 70, 58), [single](13 * $u)); $sh.StartCap = 'Round'; $sh.EndCap = 'Round'; $g.DrawArc($sh, $rs, 305, 290)
    $hp = New-Object Drawing.Pen([Drawing.Color]::FromArgb(255, 255, 246, 226), [single](13 * $u)); $hp.StartCap = 'Round'; $hp.EndCap = 'Round'; $g.DrawArc($hp, $rect, 305, 290)
    # nail holes
    $nb = New-Object Drawing.SolidBrush([Drawing.Color]::FromArgb(255, 104, 176, 154)); $cx = 50 * $u; $cy = 48 * $u
    foreach ($a in 340, 20, 60, 120, 160, 200) { $rad = $a * [Math]::PI / 180; $px = $cx + 23 * $u * [Math]::Cos($rad); $py = $cy + 24 * $u * [Math]::Sin($rad); $g.FillEllipse($nb, [single]($px - 2.1 * $u), [single]($py - 2.1 * $u), [single](4.2 * $u), [single](4.2 * $u)) }
    # a little sparkle
    $sp = New-Object Drawing.Drawing2D.GraphicsPath; $sx = 77 * $u; $sy = 23 * $u; $o = 8 * $u; $i = 2.2 * $u
    $sp.AddPolygon(@((New-Object Drawing.PointF([single]$sx, [single]($sy - $o))), (New-Object Drawing.PointF([single]($sx + $i), [single]($sy - $i))), (New-Object Drawing.PointF([single]($sx + $o), [single]$sy)), (New-Object Drawing.PointF([single]($sx + $i), [single]($sy + $i))), (New-Object Drawing.PointF([single]$sx, [single]($sy + $o))), (New-Object Drawing.PointF([single]($sx - $i), [single]($sy + $i))), (New-Object Drawing.PointF([single]($sx - $o), [single]$sy)), (New-Object Drawing.PointF([single]($sx - $i), [single]($sy - $i)))))
    $g.FillPath([Drawing.Brushes]::White, $sp)
    foreach ($z in $lb, $op, $sh, $hp, $nb, $gp, $sp, $g) { $z.Dispose() }
    return $bmp
}
function Get-AppIcon {
    if (-not $script:AppIcon) { $b = New-AppIconBitmap 48; $script:AppIcon = [Drawing.Icon]::FromHandle($b.GetHicon()) }
    return $script:AppIcon
}
function Write-AppIco([string]$path) {
    # a multi-size .ico (PNG frames) for the shortcuts
    $sizes = 16, 24, 32, 48, 64, 128, 256; $frames = @()
    foreach ($z in $sizes) { $b = New-AppIconBitmap $z; $ms = New-Object IO.MemoryStream; $b.Save($ms, [Drawing.Imaging.ImageFormat]::Png); $frames += , $ms.ToArray(); $b.Dispose() }
    $fs = [IO.File]::Create($path); $bw = New-Object IO.BinaryWriter($fs)
    try {
        $bw.Write([uint16]0); $bw.Write([uint16]1); $bw.Write([uint16]$sizes.Count); $off = 6 + 16 * $sizes.Count
        for ($k = 0; $k -lt $sizes.Count; $k++) { $z = $sizes[$k]; $bw.Write([byte]$(if ($z -ge 256) { 0 } else { $z })); $bw.Write([byte]$(if ($z -ge 256) { 0 } else { $z })); $bw.Write([byte]0); $bw.Write([byte]0); $bw.Write([uint16]1); $bw.Write([uint16]32); $bw.Write([uint32]$frames[$k].Length); $bw.Write([uint32]$off); $off += $frames[$k].Length }
        foreach ($f in $frames) { $bw.Write($f) }
    } finally { $bw.Dispose(); $fs.Dispose() }
}
$script:StartSw = [Diagnostics.Stopwatch]::StartNew()
function Write-StartMark([string]$w) { if ($env:HUFSCHMIED_STARTTIME) { Write-Host ('  mark ' + $w + ' ' + $script:StartSw.ElapsedMilliseconds) } }
function New-MainForm {
    Write-StartMark 'new-mainform enter'
    $script:Binds.Clear()
    $f = New-Object Windows.Forms.Form
    $f.Text = $script:AppTitle; $f.Size = New-Object Drawing.Size(1360, 940); $f.MinimumSize = New-Object Drawing.Size(1100, 760)
    try { $f.Icon = Get-AppIcon } catch {}
    $f.StartPosition = 'CenterScreen'; $f.Font = New-Object Drawing.Font('Segoe UI', 10); $f.BackColor = $script:Bg; $f.ForeColor = $script:Ink
    $f.KeyPreview = $true; $script:Form = $f

    $root = New-Object Windows.Forms.TableLayoutPanel; $root.Dock = 'Fill'; $root.ColumnCount = 1; $root.RowCount = 5
    [void]$root.RowStyles.Add((New-Object Windows.Forms.RowStyle('AutoSize'))); [void]$root.RowStyles.Add((New-Object Windows.Forms.RowStyle('AutoSize'))); [void]$root.RowStyles.Add((New-Object Windows.Forms.RowStyle('Percent', 100)))
    [void]$root.RowStyles.Add((New-Object Windows.Forms.RowStyle('AutoSize'))); [void]$root.RowStyles.Add((New-Object Windows.Forms.RowStyle('Absolute', 28)))
    $f.Controls.Add($root)
    $script:Menu = New-Object Windows.Forms.MenuStrip; $script:Menu.Dock = 'Fill'; $script:Menu.RenderMode = 'System'; $script:Menu.Font = New-Object Drawing.Font('Segoe UI', 10); $root.Controls.Add($script:Menu, 0, 0)

    # title strip
    $title = New-Object Windows.Forms.FlowLayoutPanel; $title.AutoSize = $true; $title.Dock = 'Fill'; $title.Padding = New-Object Windows.Forms.Padding(22, 14, 22, 0)
    $tl = New-Object Windows.Forms.Label; $tl.Text = [string][char]0x222A + '  Hufschmied'; $tl.AutoSize = $true; $tl.Font = New-Object Drawing.Font('Segoe UI Semibold', 18); $tl.ForeColor = Get-Col '5E9C86'
    $ts = New-Object Windows.Forms.Label; $ts.Text = 'a gentle horse workshop for Horses of Hoofprint Bay'; $ts.AutoSize = $true; $ts.ForeColor = $script:Muted; $ts.Margin = New-Object Windows.Forms.Padding(14, 12, 0, 0)
    $title.BackColor = $script:Pal.bay.Band; $tl.BackColor = $script:Pal.bay.Band; $ts.BackColor = $script:Pal.bay.Band
    $script:TitleStrip = $title; $script:TitleLbl = $tl; $script:SubLbl = $ts
    # mode switch: two colours - mint = Ferry horses, lavender = Savestate
    $bmB = New-Btn 'Ferry horses' $false; $bmS = New-Btn 'Savestate' $false
    foreach ($b in @($bmB, $bmS)) { $b.Font = New-Object Drawing.Font('Segoe UI Semibold', 10.5); $b.Margin = New-Object Windows.Forms.Padding(22, 6, 0, 0); $b.Add_SizeChanged({ Set-Rounded $args[0] 14 }) }
    $bmS.Margin = New-Object Windows.Forms.Padding(6, 6, 0, 0)
    $bmB.FlatAppearance.MouseOverBackColor = $script:Pal.bay.Dk; $bmS.FlatAppearance.MouseOverBackColor = $script:Pal.save.Acc
    $bmB.Add_Click({ Switch-Mode 'bay' }); $bmS.Add_Click({ Switch-Mode 'save' })
    $script:BtnModeBay = $bmB; $script:BtnModeSave = $bmS
    $script:ChkSpoiler = New-Object Windows.Forms.CheckBox; $script:ChkSpoiler.Text = 'Spoiler free'; $script:ChkSpoiler.AutoSize = $true; $script:ChkSpoiler.Checked = $true; $script:ChkSpoiler.Margin = New-Object Windows.Forms.Padding(26, 12, 0, 0); $script:ChkSpoiler.BackColor = $script:Pal.bay.Band
    $script:ChkSpoiler.Add_CheckedChanged({ Set-Spoiler ([bool]$args[0].Checked) })
    $title.Controls.AddRange(@($tl, $ts, $bmB, $bmS, $script:ChkSpoiler)); $root.Controls.Add($title, 0, 1)

    $stage = New-Object Windows.Forms.Panel; $stage.Dock = 'Fill'; $root.Controls.Add($stage, 0, 2)
    $main = New-Object Windows.Forms.TableLayoutPanel; $main.Dock = 'Fill'; $main.ColumnCount = 2; $main.RowCount = 1; $main.Padding = New-Object Windows.Forms.Padding(18, 8, 18, 4)
    [void]$main.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle('Absolute', 430))); [void]$main.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle('Percent', 100)))
    $stage.Controls.Add($main); $script:BayStage = $main
    # left
    $left = New-Object Windows.Forms.TableLayoutPanel; $left.Dock = 'Fill'; $left.ColumnCount = 1; $left.RowCount = 5; $left.Margin = New-Object Windows.Forms.Padding(0, 0, 18, 0)
    foreach ($rs in 'AutoSize', 'AutoSize', 'AutoSize', 'Percent', 'AutoSize') { if ($rs -eq 'Percent') { [void]$left.RowStyles.Add((New-Object Windows.Forms.RowStyle('Percent', 100))) } else { [void]$left.RowStyles.Add((New-Object Windows.Forms.RowStyle($rs))) } }
    $script:Search = New-Object Windows.Forms.TextBox; $script:Search.Dock = 'Fill'; $script:Search.BorderStyle = 'FixedSingle'; $script:Search.Margin = New-Object Windows.Forms.Padding(0, 0, 0, 8)
    $script:SearchTm = New-Object Windows.Forms.Timer; $script:SearchTm.Interval = 160; $script:SearchTm.Add_Tick({ $script:SearchTm.Stop(); Update-List })
    $script:Search.Add_TextChanged({ if (-not $script:Loading) { $script:SearchTm.Stop(); $script:SearchTm.Start() } })
    $left.Controls.Add((New-SearchBox $script:Search 'Search horses by name...'), 0, 0)
    $script:StatusFilter = New-Object Windows.Forms.ComboBox; $script:StatusFilter.DropDownStyle = 'DropDownList'; $script:StatusFilter.Dock = 'Fill'; $script:StatusFilter.FlatStyle = 'Flat'; $script:StatusFilter.Margin = New-Object Windows.Forms.Padding(0, 0, 0, 8)
    $script:StatusFilter.Add_SelectedIndexChanged({ if (-not $script:Loading) { Update-List } })
    $left.Controls.Add($script:StatusFilter, 0, 1)
    $script:SortBox = New-Object Windows.Forms.ComboBox; $script:SortBox.DropDownStyle = 'DropDownList'; $script:SortBox.Dock = 'Fill'; $script:SortBox.FlatStyle = 'Flat'; $script:SortBox.Margin = New-Object Windows.Forms.Padding(0, 0, 0, 8)
    foreach ($smx in (Get-SortModes)) { [void]$script:SortBox.Items.Add($smx) }
    $script:SortBox.SelectedIndex = $(if ($script:Headless) { 0 } else { [Math]::Max(0, [Math]::Min($script:SortBox.Items.Count - 1, [int](Get-Setting 'horseSort' 0))) })
    $script:SortBox.Add_SelectedIndexChanged({
            if ($script:Loading) { return }
            $ix = $script:SortBox.SelectedIndex; if (-not $script:Headless) { Set-Setting 'horseSort' $ix }
            if ($script:SvUi -and $script:SvUi.Sort -and $script:SvUi.Sort.SelectedIndex -ne $ix) { $script:SvUi.Sort.SelectedIndex = $ix }
            Update-List
        })
    $left.Controls.Add($script:SortBox, 0, 2)
    $script:ImgList = New-Object Windows.Forms.ImageList; $script:ImgList.ImageSize = New-Object Drawing.Size(52, 52); $script:ImgList.ColorDepth = 'Depth32Bit'
    $lv = New-Object Windows.Forms.ListView; $lv.Dock = 'Fill'; $lv.View = 'Details'; $lv.FullRowSelect = $true; $lv.MultiSelect = $true; $lv.HideSelection = $false
    $lv.BorderStyle = 'None'; $lv.SmallImageList = $script:ImgList; $lv.BackColor = $script:Card; $lv.HeaderStyle = 'None'; $lv.Font = New-Object Drawing.Font('Segoe UI', 10.5)
    [void]$lv.Columns.Add('Name', 170); [void]$lv.Columns.Add('Traits', 150); [void]$lv.Columns.Add('Age', 56)
    $lv.Add_SelectedIndexChanged({
            if ($script:Loading) { return }
            $sel = @($script:ListView.SelectedItems)
            if ($script:SaveRec -and -not ($sel.Count -eq 1 -and $sel[0].Tag -eq $script:SaveRec)) {
                # picking a Ferry horse leaves the savestate horse editor (its edits stay in the open save)
                $script:SaveRec = $null; $script:Loading = $true; try { Update-List } finally { $script:Loading = $false }; Set-Mode 'bay'
            }
            Sync-EditorToSelection
        })
    $script:ListView = $lv; $left.Controls.Add($lv, 0, 3)
    $script:CountLabel = New-Object Windows.Forms.Label; $script:CountLabel.AutoSize = $true; $script:CountLabel.ForeColor = $script:Muted; $script:CountLabel.Margin = New-Object Windows.Forms.Padding(0, 8, 0, 0)
    $left.Controls.Add($script:CountLabel, 0, 4)
    $main.Controls.Add($left, 0, 0); $script:ListPane = $left

    # right
    $right = New-Object Windows.Forms.TableLayoutPanel; $right.Dock = 'Fill'; $right.ColumnCount = 1; $right.RowCount = 2
    [void]$right.RowStyles.Add((New-Object Windows.Forms.RowStyle('AutoSize'))); [void]$right.RowStyles.Add((New-Object Windows.Forms.RowStyle('Percent', 100)))
    $hdr = New-Object Windows.Forms.TableLayoutPanel; $script:HdrPanel = $hdr; $hdr.Dock = 'Fill'; $hdr.AutoSize = $true; $hdr.ColumnCount = 2; $hdr.BackColor = $script:Card; $hdr.Padding = New-Object Windows.Forms.Padding(18)
    [void]$hdr.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle('Absolute', 176))); [void]$hdr.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle('Percent', 100)))
    $script:Pic = New-Object Windows.Forms.PictureBox; $script:Pic.Size = New-Object Drawing.Size(150, 150); $script:Pic.SizeMode = 'Zoom'; $script:Pic.BackColor = Get-Col 'F3EFE8'; $script:Pic.Add_SizeChanged({ Set-Rounded $args[0] 18 })
    $hdr.Controls.Add($script:Pic, 0, 0)
    $hp = New-Object Windows.Forms.TableLayoutPanel; $hp.Dock = 'Fill'; $hp.AutoSize = $true; $hp.ColumnCount = 1; $hp.RowCount = 5
    foreach ($i in 0..4) { [void]$hp.RowStyles.Add((New-Object Windows.Forms.RowStyle('AutoSize'))) }
    $script:HeaderName = New-Object Windows.Forms.Label; $script:HeaderName.AutoSize = $true; $script:HeaderName.Font = New-Object Drawing.Font('Segoe UI Semibold', 20); $script:HeaderName.Text = 'No horse selected'
    $script:HeaderSub = New-Object Windows.Forms.Label; $script:HeaderSub.AutoSize = $true; $script:HeaderSub.ForeColor = $script:Muted; $script:HeaderSub.Margin = New-Object Windows.Forms.Padding(2, 0, 0, 8)
    $script:ChipFlow = New-Object Windows.Forms.FlowLayoutPanel; $script:ChipFlow.AutoSize = $true; $script:ChipFlow.Dock = 'Fill'; $script:ChipFlow.Margin = New-Object Windows.Forms.Padding(0, 4, 0, 4)
    $sw = New-Object Windows.Forms.FlowLayoutPanel; $sw.AutoSize = $true; $sw.Margin = New-Object Windows.Forms.Padding(0, 0, 0, 6)
    $mk = { param($t) $l = New-Object Windows.Forms.Label; $l.Text = $t; $l.AutoSize = $true; $l.ForeColor = $script:Muted; $l.Margin = New-Object Windows.Forms.Padding(0, 6, 6, 0); $l }
    $script:SwBody = New-Object Windows.Forms.Panel; $script:SwBody.Size = New-Object Drawing.Size(34, 24); $script:SwBody.Add_SizeChanged({ Set-Rounded $args[0] 8 })
    $script:SwMane = New-Object Windows.Forms.Panel; $script:SwMane.Size = New-Object Drawing.Size(34, 24); $script:SwMane.Add_SizeChanged({ Set-Rounded $args[0] 8 })
    $sw.Controls.AddRange(@((& $mk 'body'), $script:SwBody, (& $mk '    mane'), $script:SwMane, (& $mk '    (approximate preview)')))
    # dex card
    $script:DexPanel = New-Object Windows.Forms.TableLayoutPanel; $script:DexPanel.Dock = 'Top'; $script:DexPanel.AutoSize = $true; $script:DexPanel.ColumnCount = 2; $script:DexPanel.RowCount = 1; $script:DexPanel.BackColor = $script:Sand; $script:DexPanel.Padding = New-Object Windows.Forms.Padding(14, 10, 14, 12)
    [void]$script:DexPanel.RowStyles.Add((New-Object Windows.Forms.RowStyle('AutoSize')))
    [void]$script:DexPanel.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle('Absolute', 56))); [void]$script:DexPanel.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle('Percent', 100)))
    $script:DexPanel.Add_SizeChanged({ Set-Rounded $args[0] 14 })
    $script:CardSym = New-Object Windows.Forms.Label; $script:CardSym.AutoSize = $false; $script:CardSym.Size = New-Object Drawing.Size(50, 50); $script:CardSym.Font = New-Object Drawing.Font('Segoe UI Symbol', 26); $script:CardSym.TextAlign = 'MiddleCenter'
    $script:CardTitle = New-Object Windows.Forms.Label; $script:CardTitle.AutoSize = $true; $script:CardTitle.Font = New-Object Drawing.Font('Segoe UI Semibold', 12.5)
    $script:CardText = New-Object Windows.Forms.Label; $script:CardText.AutoSize = $true; $script:CardText.MaximumSize = New-Object Drawing.Size(540, 0)
    $dv = New-Object Windows.Forms.FlowLayoutPanel; $dv.FlowDirection = 'TopDown'; $dv.WrapContents = $false; $dv.AutoSize = $true; $dv.BackColor = [Drawing.Color]::Transparent
    $dv.Controls.AddRange(@($script:CardTitle, $script:CardText))
    $script:DexPanel.Controls.Add($script:CardSym, 0, 0); $script:DexPanel.Controls.Add($dv, 1, 0)
    $hp.Controls.Add($script:HeaderName, 0, 0); $hp.Controls.Add($script:HeaderSub, 0, 1); $hp.Controls.Add($script:ChipFlow, 0, 2); $hp.Controls.Add($sw, 0, 3); $hp.Controls.Add($script:DexPanel, 0, 4)
    $hdr.Controls.Add($hp, 1, 0)
    $right.Controls.Add($hdr, 0, 0)

    $tabs = New-Object Windows.Forms.TabControl; $tabs.Dock = 'Fill'; $tabs.Margin = New-Object Windows.Forms.Padding(0, 14, 0, 0); $tabs.DrawMode = 'OwnerDrawFixed'; $tabs.ItemSize = New-Object Drawing.Size(130, 34); $tabs.SizeMode = 'Fixed'; $tabs.Font = New-Object Drawing.Font('Segoe UI Semibold', 10)
    $tabs.Add_DrawItem({
            $s = $args[0]; $e = $args[1]; $r = $e.Bounds; $sel = ($e.Index -eq $s.SelectedIndex)
            $pk = $script:Pal[(Get-PalKey)]
            if ($e.Index -eq $s.TabCount - 1) { Update-StripCover $s $script:Bg }
            $bg = if ($sel) { $pk.Acc } else { $script:Sand }
            $br = New-Object Drawing.SolidBrush($script:Bg); $e.Graphics.FillRectangle($br, $r); $br.Dispose()
            $rr = New-Object Drawing.Rectangle(($r.X + 3), ($r.Y + 3), ($r.Width - 6), ($r.Height - 3))
            $br = New-Object Drawing.SolidBrush($bg); $e.Graphics.FillRectangle($br, $rr); $br.Dispose()
            $fmt = New-Object Drawing.StringFormat; $fmt.Alignment = 'Center'; $fmt.LineAlignment = 'Center'
            $tb = New-Object Drawing.SolidBrush($(if ($sel) { $pk.Ink } else { $script:Ink }))
            $e.Graphics.DrawString($s.TabPages[$e.Index].Text, $s.Font, $tb, [Drawing.RectangleF]$rr, $fmt); $tb.Dispose()
        })
    $script:Tabs = $tabs

    # Info
    Write-StartMark 'before tInfo'
    $tInfo = New-CardTab 'Info'
    $cBasic = New-InfoCard $tInfo 'Basics'
    [void](New-TextBind $cBasic 'Name' @('horseData', 'name') $false)
    [void](New-EnumBind $cBasic 'Gender' @('horseData', 'gender') 'Gender')
    [void](New-IntBind $cBasic 'Age' @('horseData', 'age') 0 9999)
    [void](New-EnumBind $cBasic 'Status' @('horseData', 'whereabouts') 'Status')
    [void](New-IntBind $cBasic 'Stable group  (-1 = none)' @('horseData', 'stableGroup') -1 9)
    [void](New-TextBind $cBasic 'Notes' @('horseData', 'notes') $true)
    $cFam = New-InfoCard $tInfo 'Family (read-only)'
    $script:TxtFather = New-Object Windows.Forms.TextBox; $script:TxtFather.ReadOnly = $true; $script:TxtFather.Dock = 'Fill'; $script:TxtFather.BorderStyle = 'FixedSingle'; Add-Row $cFam 'Father' $script:TxtFather $null
    $script:TxtMother = New-Object Windows.Forms.TextBox; $script:TxtMother.ReadOnly = $true; $script:TxtMother.Dock = 'Fill'; $script:TxtMother.BorderStyle = 'FixedSingle'; Add-Row $cFam 'Mother' $script:TxtMother $null
    $script:TxtUuid = New-Object Windows.Forms.TextBox; $script:TxtUuid.ReadOnly = $true; $script:TxtUuid.Dock = 'Fill'; $script:TxtUuid.BorderStyle = 'FixedSingle'; Add-Row $cFam 'Horse ID' $script:TxtUuid $null
    [void](New-IntBind $cFam 'Added in round' @('horseData', 'addedInRound') 0 99999)
    [void](New-IntBind $cFam 'Removed in round' @('horseData', 'removedInRound') 0 99999)

    # Looks (studio)
    Write-StartMark 'before looks'
    $tLook = Build-LooksTab

    # Stats
    Write-StartMark 'before stats'
    $tStat = New-CardTab 'Stats'
    $cPre = New-InfoCard $tStat 'Stat presets'
    $script:CbPreset = New-Object Windows.Forms.ComboBox; $script:CbPreset.DropDownStyle = 'DropDownList'; $script:CbPreset.FlatStyle = 'Flat'; $script:CbPreset.Dock = 'Fill'
    foreach ($pp in $script:StatPresets) { [void]$script:CbPreset.Items.Add((Get-Tr $pp.Name)) }
    $script:CbPreset.SelectedIndex = 1
    $script:LblPreset = New-Object Windows.Forms.Label; $script:LblPreset.AutoSize = $true; $script:LblPreset.MaximumSize = New-Object Drawing.Size(370, 0); $script:LblPreset.ForeColor = $script:Muted
    $script:CbPreset.Add_SelectedIndexChanged({ $script:LblPreset.Text = Get-PresetText $script:StatPresets[$script:CbPreset.SelectedIndex] })
    $script:LblPreset.Text = Get-PresetText $script:StatPresets[1]
    Add-Row $cPre 'Preset' $script:CbPreset $null; Add-Row $cPre '' $script:LblPreset $null
    $script:ChkBlind = New-Object Windows.Forms.CheckBox; $script:ChkBlind.AutoSize = $true; $script:ChkBlind.Text = 'Blind - hide the new potentials'; $script:BlindPref = $false
    $script:ChkBlind.Add_CheckedChanged({ if (-not $script:BlindGuard -and -not $script:SpoilerFree) { $script:BlindPref = [bool]$args[0].Checked } })
    $script:ChkTrained = New-Object Windows.Forms.CheckBox; $script:ChkTrained.AutoSize = $true; $script:ChkTrained.Text = 'Also train up to the new potential'; $script:ChkTrained.MaximumSize = New-Object Drawing.Size(370, 0)
    Add-Row $cPre '' $script:ChkBlind $null; Add-Row $cPre '' $script:ChkTrained $null
    $pbar = New-Object Windows.Forms.FlowLayoutPanel; $pbar.AutoSize = $true; $pbar.WrapContents = $true; $pbar.BackColor = [Drawing.Color]::Transparent
    $bApply = New-Btn 'Apply preset' $true; $bRand = New-Btn 'Randomize' $false; $script:BtnPot = New-Btn 'Train to full potential' $false
    $bApply.Add_Click({ [void](Invoke-StatPreset $script:CbPreset.SelectedIndex $false) })
    $bRand.Add_Click({ $r = Invoke-StatPreset 0 $true; if ($r -and -not $r.Blind) { $script:CbPreset.SelectedIndex = $r.Index } })
    $script:BtnPot.Add_Click({
            if ($null -eq $script:Cur) { return }
            $hd = $script:Cur.Root['horseData']; $hd['strength'] = $hd['strengthPotential']; $hd['endurance'] = $hd['endurancePotential']; Set-Dirty
            $script:Loading = $true; foreach ($c in $script:Binds) { Set-ControlFromModel $c }; $script:Loading = $false
        })
    $bApply.Margin = New-Object Windows.Forms.Padding(0, 4, 8, 4); $bRand.Margin = New-Object Windows.Forms.Padding(0, 4, 8, 4); $script:BtnPot.Margin = New-Object Windows.Forms.Padding(0, 4, 0, 4)
    $pbar.Controls.AddRange(@($bApply, $bRand)); Add-Row $cPre '' $pbar $null; Add-Row $cPre '' $script:BtnPot $null
    $cStr = New-InfoCard $tStat 'Strength'
    [void](New-IntBind $cStr 'Strength' @('horseData', 'strength') 0 999); [void](New-IntBind $cStr 'Potential' @('horseData', 'strengthPotential') 0 999 'strpot')
    [void](New-IntBind $cStr 'Potential range, low' @('horseData', 'strengthPotentialRange', 'x') 0 999 'strpot'); [void](New-IntBind $cStr 'Potential range, high' @('horseData', 'strengthPotentialRange', 'y') 0 999 'strpot')
    $cEnd = New-InfoCard $tStat 'Endurance'
    [void](New-IntBind $cEnd 'Endurance' @('horseData', 'endurance') 0 999); [void](New-IntBind $cEnd 'Potential' @('horseData', 'endurancePotential') 0 999 'endpot')
    [void](New-IntBind $cEnd 'Potential range, low' @('horseData', 'endurancePotentialRange', 'x') 0 999 'endpot'); [void](New-IntBind $cEnd 'Potential range, high' @('horseData', 'endurancePotentialRange', 'y') 0 999 'endpot')
    $cCond = New-InfoCard $tStat 'Condition'
    [void](New-IntBind $cCond 'Confidence (trust)' @('horseData', 'trust') 0 999); [void](New-IntBind $cCond 'Exercise' @('horseData', 'exercise') 0 999)
    [void](New-IntBind $cCond 'Body condition' @('horseData', 'bodyCondition') -999 999); [void](New-IntBind $cCond 'Days without training' @('horseData', 'daysWithoutTraining') 0 9999)
    [void](New-IntBind $cCond 'Competition prize money' @('horseData', 'competitionPrizeMoney') 0 99999999)
    $cExp = New-InfoCard $tStat 'Experience per discipline'
    foreach ($k in $script:Dex.Discipline.Keys) { $d = $script:Dex.Discipline[$k]; [void](New-IntBind $cExp ($d.Sym + '  ' + $d.Name) @('horseData', 'experiencePerDiscipline', [int]$k) 0 99999) }
    $cToday = New-InfoCard $tStat 'Today'
    [void](New-IntBind $cToday 'Treats given' @('horseData', 'treatsAmountToday') 0 999); [void](New-IntBind $cToday 'Scritches given' @('horseData', 'scritchesAmountToday') 0 999)
    [void](New-IntBind $cToday 'Itchy spot  (0-6)' @('horseData', 'itchySpot') 0 6 'itchy')
    $script:ActLabel = New-Object Windows.Forms.Label; $script:ActLabel.AutoSize = $true; $script:ActLabel.MaximumSize = New-Object Drawing.Size(260, 0); Add-Row $cToday 'Activities' $script:ActLabel $null
    [void](Add-CardNote $cToday 'The limits on these number boxes are cautious guesses - the game does not publish them. Try big values on a copy first.')

    # Care
    Write-StartMark 'before care'
    $tCare = New-CardTab 'Care and Tack'
    $cPers = New-InfoCard $tCare 'Personalities'
    $script:PersFlow = New-Object Windows.Forms.FlowLayoutPanel; $script:PersFlow.FlowDirection = 'TopDown'; $script:PersFlow.WrapContents = $false; $script:PersFlow.AutoSize = $true
    Add-Row $cPers '' $script:PersFlow $null
    $btnAddP = New-Btn 'Add a personality' $false; $script:BtnAddP = $btnAddP
    $btnAddP.Add_Click({
            if ($null -eq $script:Cur) { return }
            [void]$script:Cur.Root['horseData']['personalities'].Add([ordered]@{ type = (New-JInt 0); discovered = $false; newlyDiscovered = $false }); Set-Dirty
            $script:Loading = $true; Show-PersonalityRows; Update-Header; $script:Loading = $false
        })
    Add-Row $cPers '' $btnAddP $null
    $cMed = New-InfoCard $tCare 'Medical conditions'
    $script:MedList = New-Object Windows.Forms.ListBox; $script:MedList.Height = 110; $script:MedList.Dock = 'Fill'; $script:MedList.IntegralHeight = $false; $script:MedList.BorderStyle = 'FixedSingle'
    $script:MedDesc = New-Object Windows.Forms.Label; $script:MedDesc.AutoSize = $true; $script:MedDesc.MaximumSize = New-Object Drawing.Size(370, 0); $script:MedDesc.ForeColor = $script:Muted
    $script:MedList.Add_SelectedIndexChanged({
            $ix = $script:MedList.SelectedIndex; $mc = $script:Cur.Root['horseData']['medicalConditions']
            if ($script:Cur -and $ix -ge 0 -and $ix -lt $mc.Count) { $d = Get-DexEntry 'Medical' $mc[$ix]['type']; $script:MedDesc.Text = $d.Text; Show-DexCard $d } else { $script:MedDesc.Text = '' }
        })
    Add-Row $cMed '' $script:MedList $null; Add-Row $cMed '' $script:MedDesc $null
    $btnMed = New-Btn 'Cure all  (remove every condition)' $false; $script:BtnCure = $btnMed
    $btnMed.Add_Click({ if ($null -eq $script:Cur) { return }; $script:Cur.Root['horseData']['medicalConditions'].Clear(); Set-Dirty; Show-MedicalList; Update-Header })
    Add-Row $cMed '' $btnMed $null
    $cGroom = New-InfoCard $tCare 'Grooming'
    $btnClean = New-Btn 'Make spotless' $false; $script:BtnClean = $btnClean
    $btnClean.Add_Click({
            if ($null -eq $script:Cur) { return }
            $hd = $script:Cur.Root['horseData']
            foreach ($k in 'hoofDirts', 'bodyDirts', 'bodyRoughFurs', 'maneAndTailDirts') { $a = $hd[$k]; for ($i = 0; $i -lt $a.Count; $i++) { $a[$i] = $false } }
            Set-Dirty; $script:Loading = $true; try { Show-DirtTiles } finally { $script:Loading = $false }
            $script:Status.Text = 'Groomed. Remember to Save.'
        })
    Add-Row $cGroom '' $btnClean $null; [void](Add-CardNote $cGroom 'Cleans hooves, body, mane and tail and smooths the fur.')
    [void](Build-DirtCard $tCare)
    $cTack = New-InfoCard $tCare 'Tack  (item IDs as the game uses them - leave empty for none)'
    foreach ($k in $script:Dex.Tack.Keys) { $d = $script:Dex.Tack[$k]; [void](New-TextBind $cTack $d.Name @('horseData', 'tack', [int]$k) $false) }
    $cStaff = New-InfoCard $tCare 'Staff'
    [void](New-BoolBind $cStaff 'Exclude from staff care' @('horseData', 'excludeFromStaffCare')); [void](New-BoolBind $cStaff 'Exclude from staff training' @('horseData', 'excludeFromStaffTraining')); [void](New-BoolBind $cStaff 'Exclude from staff lessons' @('horseData', 'excludeFromStaffLessons'))

    $script:TabRaw = New-Tab 'Raw file'
    $script:RawBox = New-Object Windows.Forms.TextBox; $script:RawBox.Multiline = $true; $script:RawBox.ReadOnly = $true; $script:RawBox.ScrollBars = 'Both'; $script:RawBox.WordWrap = $false; $script:RawBox.BorderStyle = 'None'
    $script:RawBox.Font = New-Object Drawing.Font('Consolas', 10); $script:RawBox.Dock = 'Fill'; $script:RawBox.BackColor = Get-Col 'F7F4EE'
    $script:TabRaw.Controls.Clear(); $script:TabRaw.Controls.Add($script:RawBox)

    foreach ($pg in @($tInfo, $tStat, $tCare)) { Set-CardButtonColors $pg }
    $tabs.TabPages.AddRange(@($tInfo, $tLook, $tStat, $tCare, $script:TabRaw)); $script:TabLooks = $tLook; $tabs.Add_SelectedIndexChanged({ Update-WideLooks })
    $tabs.Add_SelectedIndexChanged({ Update-RawBox })
    $tabs.Enabled = $false
    $right.Controls.Add($tabs, 0, 1)
    $main.Controls.Add($right, 1, 0)

    # buttons
    $bar = New-Object Windows.Forms.FlowLayoutPanel; $bar.Dock = 'Fill'; $bar.AutoSize = $true; $bar.Padding = New-Object Windows.Forms.Padding(18, 10, 18, 12)
    $bSave = New-Btn 'Save' $true; $script:BtnSaveBay = $bSave; $bRev = New-Btn 'History / Revert...' $false
    $script:BtnHeal = New-Btn 'Repair kit' $false
    $bQs = New-Btn 'Quick share (Discord)' $true; $script:BtnQs = $bQs; $bQs.Add_Click({ Invoke-QuickShare }); $bExZ = New-Btn 'Export zip' $false; $bExF = New-Btn 'Copy to folder' $false; $bIm = New-Btn 'Import' $false; $bBk = New-Btn 'Backups' $false
    $bRef = New-Btn 'Refresh' $false; $bFol = New-Btn 'Choose horses folder...' $false; $bOpen = New-Btn 'Show horses in Explorer' $false; $bHelp = New-Btn 'Help' $false; $script:BtnRefresh = $bRef; $script:BtnFolder = $bFol; $script:BtnExplorer = $bOpen; $script:BtnHelp = $bHelp
    $bSave.Add_Click({ Invoke-MenuAction 'save' })
    $bRev.Add_Click({ Show-HistoryDialog })
    $script:BtnHeal.Add_Click({ Invoke-Heal })
    $bExZ.Add_Click({ Invoke-Export $true }); $bExF.Add_Click({ Invoke-Export $false }); $bIm.Add_Click({ Invoke-Import }); $bBk.Add_Click({ Show-BackupsDialog })
    $bRef.Add_Click({ if (@($script:Horses | Where-Object { $_.Dirty }).Count -and [Windows.Forms.MessageBox]::Show('Refreshing drops your unsaved changes. Continue?', $script:AppTitle, 'YesNo', 'Question') -ne 'Yes') { return }; Import-Folder $script:CurPath })
    $bFol.Add_Click({ $d = New-Object Windows.Forms.FolderBrowserDialog; $d.Description = 'Pick the folder with your horse files (the game''s Horses folder)'; if ($d.ShowDialog() -eq 'OK') { Import-Folder $d.SelectedPath; if (-not $script:Headless) { Set-Setting 'horsesPath' $d.SelectedPath } } })
    $bOpen.Add_Click({ Start-Process explorer.exe -ArgumentList ('"' + $script:CurPath + '"') })
    $bHelp.Add_Click({
            [void][Windows.Forms.MessageBox]::Show("Hufschmied $($script:AppVersion)  (released $($script:AppReleased))`n`nEdit: pick a horse, change things, press Save (Ctrl+S).`n`nTrait badges: click a coloured badge to read the game's own description of it.`n`nShare: pick horses (Ctrl or Shift + click), Export zip, send the file. The other player starts Hufschmied, presses Import and picks the zip.`n`nSafe: every file is backed up before it changes, the whole folder is snapshotted automatically (Backups...), and the ranch saves are never written to. Close the game before saving.`n`nRepair kit: rebuilds damaged horse files from other copies, your backups, or your ranch saves.`n`nPictures: with the optional file HorsePngPack.hpk next to the app (or in %LOCALAPPDATA%\Hufschmied), Hufschmied redraws a horse's picture from its data - when the picture is missing, after you change the looks, in exports, and via Edit > Redraw picture. It is a close copy of the game's own picture, not a pixel-exact one.`n`nLooks tab: a big live preview glides to each change while you drag a slider. Every value can be typed or pasted (Enter applies, Esc undoes). Copy look / Paste look move a whole appearance as one line of text, and Random look rolls a new one. The round switches under the horse change the backdrop (dark grey, white, soft white, black).`n`nStats tab: Stat presets set both potentials inside a range (Challenging horses ... Maxxed out), Randomize picks a preset for you, and Blind keeps the new potentials hidden until you click the ? pills (always on in Spoiler free mode). Care tab: Dirty spots lets you set every dirty or rough-fur spot of the horse.`n`nEdit > New horse (generator)... makes a brand new horse (name, gender, age, looks, stats) and asks whether it goes into your Ferry horses or the open savestate.`n`nFirst time: Edit > Set up horse pictures (one time)... builds the small picture pack from your own copy of the game (it downloads AssetRipper once and takes a few minutes).`n`nSavestates: $($script:HashWarning)", $script:AppTitle)
        })

    $script:BtnBack = New-Btn '<  Back to savestate' $true 'save'; $script:BtnBack.Visible = $false; $script:BtnBack.Add_Click({ Close-HorseEditorToSave })
    $bar.Controls.AddRange(@($script:BtnBack, $bSave, $bRev, $script:BtnHeal, $bQs, $bExZ, $bExF, $bIm, $bBk, $bRef, $bFol, $bOpen, $bHelp))
    $root.Controls.Add($bar, 0, 3); $script:BayBar = $bar

    $ss = New-Object Windows.Forms.StatusStrip; $ss.BackColor = $script:Sand; $ss.SizingGrip = $false
    $script:Status = New-Object Windows.Forms.ToolStripStatusLabel; $script:Status.Text = 'Ready'; [void]$ss.Items.Add($script:Status)
    $root.Controls.Add($ss, 0, 4)
    # savestate mode lives in the same window (lavender)
    $sp = Initialize-SavePanel; $sp.Visible = $false; $stage.Controls.Add($sp); $script:SaveStage = $sp
    Build-Menus

    $f.Add_KeyDown({
            if (-not $_.Control) { return }
            switch ($_.KeyCode) {
                'S' { Invoke-MenuAction 'save'; $_.SuppressKeyPress = $true }
                'H' { Invoke-MenuAction 'history'; $_.SuppressKeyPress = $true }
                'D1' { Set-Mode 'bay'; $_.SuppressKeyPress = $true }
                'D2' { Set-Mode 'save'; $_.SuppressKeyPress = $true }
                'F' { Focus-Search; $_.SuppressKeyPress = $true }
            }
        })
    $f.Add_Deactivate({ if ($env:HUFSCHMIED_FOCUSLOG) { try { Add-Content -LiteralPath (Join-Path $env:APPDATA 'Hufschmied\focus.log') -Value ((Get-Date -Format 'HH:mm:ss.fff') + '  lost focus to: ' + [HPaint]::Foreground() + '   (active control: ' + $(if ($script:Form.ActiveControl) { $script:Form.ActiveControl.GetType().Name } else { 'none' }) + ')') } catch {} } })
    $f.Add_FormClosing({
            if (@($script:Horses | Where-Object { $_.Dirty }).Count) {
                $a = [Windows.Forms.MessageBox]::Show('You have unsaved horse changes (Ferry horses). Save them before closing?', $script:AppTitle, 'YesNoCancel', 'Question')
                if ($a -eq 'Cancel') { $_.Cancel = $true } elseif ($a -eq 'Yes') { if (-not (Save-All)) { $_.Cancel = $true } }
            }
            if (-not $_.Cancel -and $script:Sv.Model -and $script:Sv.Model.Dirty) {
                $a = [Windows.Forms.MessageBox]::Show('You have unsaved changes to the savestate. Save them before closing?', $script:AppTitle, 'YesNoCancel', 'Question')
                if ($a -eq 'Cancel') { $_.Cancel = $true } elseif ($a -eq 'Yes') { if (-not (Save-SvModel)) { $_.Cancel = $true } }
            }
        })
    # watch the folder: new horses the game exports show up by themselves
    $script:Timer = New-Object Windows.Forms.Timer; $script:Timer.Interval = 3000
    $script:Timer.Add_Tick({
            if (-not $script:CurPath -or -not (Test-Path -LiteralPath $script:CurPath)) { return }
            try {
                $sig = Get-FolderSignature $script:CurPath
                if ($sig -ne $script:Sig) {
                    if (@($script:Horses | Where-Object { $_.Dirty }).Count) { $script:Status.Text = 'The folder changed outside Hufschmied. Save, then press Refresh.'; $script:Sig = $sig; return }
                    $before = $script:Horses.Count; Import-Folder $script:CurPath
                    $script:Status.Text = "The horse folder changed - reloaded ($before -> $($script:Horses.Count) horses)."
                }
            } catch {}
        })
    $f.Add_Shown({ $script:Timer.Start() })
    Resume-Bulk
    Write-StartMark 'before menus+finish'
    Build-Menus; Finish-Form $f
    return $f
}

# =============================================================== entry ====
function Find-HorseFolder {
    if (Test-Path -LiteralPath $script:LiveDefault) { return $script:LiveDefault }
    $ll = Join-Path ([Environment]::GetFolderPath('UserProfile')) 'AppData\LocalLow'
    if (Test-Path -LiteralPath $ll) {
        $hit = Get-ChildItem -LiteralPath $ll -Directory -ErrorAction SilentlyContinue | ForEach-Object { Get-ChildItem -LiteralPath $_.FullName -Directory -Filter '*Hoofprint*' -ErrorAction SilentlyContinue } | ForEach-Object { Join-Path $_.FullName 'Saves~\Horses' } | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
        if ($hit) { return $hit }
    }
    return $null
}
$script:Headless = ([bool]$SelfTest -or [bool]$ShotSave)
if ($SelfTest) { if (-not $HorsesPath) { $HorsesPath = $script:LiveDefault }; $code = Invoke-SelfTest $HorsesPath; exit $code }
if ($OpenSave -and -not $HorsesPath) { $HorsesPath = Join-Path (Split-Path (Split-Path (Split-Path $OpenSave -Parent) -Parent) -Parent) 'Horses' }   # <Saves~>\Games\<slot>\save.json -> <Saves~>\Horses
try {
    if (-not $HorsesPath) { $cp0 = Get-CustomPath 'horsesPath'; $HorsesPath = $(if ($cp0) { $cp0 } else { Find-HorseFolder }) }
    if ($WriteIcon) { Write-AppIco $WriteIcon; exit 0 }
    if (-not $HorsesPath -or -not (Test-Path -LiteralPath $HorsesPath)) {
        $d = New-Object Windows.Forms.FolderBrowserDialog; $d.Description = 'Hufschmied could not find your horse folder by itself. Pick the "Horses" folder inside Saves~ (usually under AppData\LocalLow\ThogliStudios\Horses of Hoofprint Bay).'
        if ($d.ShowDialog() -ne 'OK') { exit 1 }; $HorsesPath = $d.SelectedPath
    }
    if (-not $script:Headless) { Initialize-HPaint; if ('HPaint' -as [type]) { try { [HPaint]::SetAppId('Hufschmied.HorseWorkshop') } catch {} }; if ('WheelGuard' -as [type]) { try { [Windows.Forms.Application]::AddMessageFilter((New-Object WheelGuard)) } catch {} }; if (-not $Screenshot -and -not $env:HUFSCHMIED_KEEPCONSOLE -and ('HPaint' -as [type])) { try { [HPaint]::DetachConsole() } catch {} } }
    $swS = [Diagnostics.Stopwatch]::StartNew(); $tr = { param($w) if ($env:HUFSCHMIED_STARTTIME) { Write-Host ('start: ' + $w + ' at ' + $swS.ElapsedMilliseconds + ' ms') } }
    $form = New-MainForm; & $tr 'main form built'
    Import-Folder $HorsesPath; & $tr 'folder imported'
    if (-not $Screenshot -and -not $OpenSave) { $form.Add_Shown({ if (-not [bool](Get-Setting 'welcomeSeen' $false)) { Show-WelcomeGuide } }) }
    & $tr 'before snapshot'
    try { $snap = Invoke-AutoSnapshot $HorsesPath; if ($snap) { $script:Status.Text += "     (safety snapshot saved)" } } catch {}
    & $tr 'snapshot done'
    if ($ShotSave) {
        # pictures of both modes: -ShotSave <png prefix> [-OpenSave <save.json>]
        $form.StartPosition = 'Manual'; $form.Location = New-Object Drawing.Point($(if ($env:HUFSCHMIED_SHOTSCREEN) { 0 } else { -5000 }), 20); $form.ShowInTaskbar = $false; $form.Show(); [Windows.Forms.Application]::DoEvents()
        $snap = { param($name) [Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 250; [Windows.Forms.Application]::DoEvents(); $bmp = New-Object Drawing.Bitmap($form.Width, $form.Height); if ($env:HUFSCHMIED_SHOTSCREEN) { $gg = [Drawing.Graphics]::FromImage($bmp); $gg.CopyFromScreen($form.Location, [Drawing.Point]::Empty, $form.Size); $gg.Dispose() } else { $form.DrawToBitmap($bmp, (New-Object Drawing.Rectangle(0, 0, $form.Width, $form.Height))) }; $bmp.Save(($ShotSave + "-$name.png"), [Drawing.Imaging.ImageFormat]::Png); $bmp.Dispose() }
        if ($env:HUFSCHMIED_SHOWCASE) {
            # documentation pictures: -ShotSave <prefix> -OpenSave <save> with HUFSCHMIED_SHOWCASE=1 (developer only; run it on a neutral copy of the sample data)
            Add-Type -Namespace SC -Name W -MemberDefinition '[DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern IntPtr FindWindow(string c, string t); [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r); [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h, int m, IntPtr w, IntPtr l); [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr h, IntPtr dc, int f); [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; }'
            $script:ScFile = ''
            $script:ScTm = New-Object Windows.Forms.Timer; $script:ScTm.Interval = 900
            $script:ScTm.Add_Tick({
                    $script:ScTm.Stop(); $h = [SC.W]::FindWindow('#32770', $script:AppTitle)
                    if ($h -ne [IntPtr]::Zero) { $r = New-Object SC.W+RECT; [void][SC.W]::GetWindowRect($h, [ref]$r); $bm = New-Object Drawing.Bitmap(($r.R - $r.L), ($r.B - $r.T)); $gr = [Drawing.Graphics]::FromImage($bm); $dc = $gr.GetHdc(); [void][SC.W]::PrintWindow($h, $dc, 2); $gr.ReleaseHdc($dc); $gr.Dispose(); $bm.Save($script:ScFile, [Drawing.Imaging.ImageFormat]::Png); $bm.Dispose(); [void][SC.W]::PostMessage($h, 0x10, [IntPtr]::Zero, [IntPtr]::Zero) }
                })
            $pickHorse = { param($name) $script:ListView.SelectedItems.Clear(); foreach ($it in $script:ListView.Items) { if ($it.Text -like ($name + '*')) { $it.Selected = $true; $it.EnsureVisible(); break } } }
            # --- Ferry mode
            & $pickHorse 'Arizona'; & $snap 'ferry-editor-spoilerfree'
            $script:Tabs.SelectedIndex = 1; & $snap 'ferry-looks'
            $script:Tabs.SelectedIndex = 2; & $snap 'ferry-stats'
            $script:Tabs.SelectedIndex = 3; Set-Spoiler $false; & $snap 'ferry-care-personalities'; Set-Spoiler $true; $script:Tabs.SelectedIndex = 0
            $script:ScFile = ($ShotSave + '-repair-kit-dialog.png'); $script:ScTm.Start(); Invoke-Heal
            Set-Theme $false; Set-Spoiler $false; & $pickHorse 'Bella'; $script:Tabs.SelectedIndex = 1; & $snap 'ferry-light-theme'; Set-Spoiler $true; Set-Theme $true; $script:Tabs.SelectedIndex = 0
            Play-Activity 'export' 'Packed and ready to send' $true; 1..9 | ForEach-Object { Step-Activity }; & $snap 'quick-share'
            # --- Savestate mode
            Set-Mode 'save'; Open-SaveIntoUi $OpenSave
            if ($script:Sv.Model) {
                $rt = $script:Sv.Model.Root
                foreach ($it in $script:SvUi.List.Items) { if ($it.Text -like 'Argo*') { $it.Selected = $true; $it.EnsureVisible(); break } }
                $script:SvUi.Tabs.SelectedIndex = 0; & $snap 'savestate-horses'
                $script:SvUi.Tabs.SelectedIndex = 1; & $snap 'savestate-yard-buildings'
                $script:SvUi.Tabs.SelectedIndex = 2; & $snap 'savestate-check-and-repair'
                $script:SvUi.Tabs.SelectedIndex = 0
                $hh = $rt['horses']; $hh[0]['name'] = 'Argo the Great'; $hh[1]['trust'] = New-JInt 77; $rt['money'] = New-JInt ((Get-JIntValue $rt['money']) + 25000); $rt['buildings'][2]['stage'] = New-JInt 2; $rt['buildings'][5]['stage'] = New-JInt 1; $hh[3]['age'] = New-JInt ((Get-JIntValue $hh[3]['age']) + 3)
                $script:Sv.Model.Dirty = $true; $env:HUFSCHMIED_HISTSHOT = ($ShotSave + '-savestate-history-diff.png'); Show-HistoryDialog; Remove-Item Env:\HUFSCHMIED_HISTSHOT; $script:Sv.Model.Dirty = $false
                $script:SvUi.List.Items[0].Selected = $true; foreach ($it in $script:SvUi.List.Items) { if ($it.Text -like 'Argo*') { $it.Selected = $true; break } }
                Open-InHorseEditor; & $snap 'savestate-horse-in-editor'
            }
            $form.Dispose(); exit 0
        }
        if ($env:HUFSCHMIED_FOCUSTEST) {
            $form.Activate(); [Windows.Forms.Application]::DoEvents(); $script:Search.Focus(); [Windows.Forms.Application]::DoEvents()
            foreach ($t in 'a', 'ar', 'arg', 'ar', '') { $script:Search.Text = $t; [Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 150; [Windows.Forms.Application]::DoEvents(); Write-Host ('FOCUS after "' + $t + '": active=' + $(if ($form.ActiveControl) { $form.ActiveControl.GetType().Name } else { 'none' }) + ' searchFocused=' + $script:Search.Focused + ' formActive=' + ([Windows.Forms.Form]::ActiveForm -eq $form) + ' items=' + $script:ListView.Items.Count + ' pulse=' + $script:Search.Parent.Tag.Tm.Enabled) }
            $form.Dispose(); exit 0
        }
        if ($script:ListView.Items.Count -gt 0) { $script:ListView.Items[0].Selected = $true }
        & $snap 'bay-info'
        $script:Tabs.SelectedIndex = 1; & $snap 'bay-looks'; $script:Tabs.SelectedIndex = 0
        $script:Tabs.SelectedIndex = 2; & $snap 'bay-stats'
        $script:Tabs.SelectedIndex = 3; & $snap 'bay-care'
        Set-Spoiler $false; & $snap 'bay-care-revealed'; Set-Spoiler $true
        Set-Mode 'save'
        if ($OpenSave) { Open-SaveIntoUi $OpenSave; if ($script:SvUi.List.Items.Count -gt 0) { $script:SvUi.List.Items[0].Selected = $true } }
        foreach ($i in 0..2) { $script:SvUi.Tabs.SelectedIndex = $i; & $snap "save-$i" }
        if ($OpenSave -and $script:Sv.Model) { $hh = $script:Sv.Model.Root['horses']; if ($hh.Count) { $hh[0]['name'] = 'Shot test'; $hh[1]['trust'] = New-JInt 77; $script:Sv.Model.Dirty = $true }; $env:HUFSCHMIED_HISTSHOT = ($ShotSave + '-history.png'); Show-HistoryDialog; Remove-Item Env:\HUFSCHMIED_HISTSHOT; $script:Sv.Model.Dirty = $false }
        $script:SvUi.Tabs.SelectedIndex = 0; $script:Menu.Items[1].ShowDropDown(); & $snap 'save-menu'; $script:Menu.Items[1].HideDropDown()
        if ($env:HUFSCHMIED_SHOTMENU) { $hm = @($script:Menu.Items | Where-Object { $_.Text -eq $env:HUFSCHMIED_SHOTMENU })[0]; if ($hm) { $hm.ShowDropDown(); & $snap 'menu-shot'; $hm.HideDropDown() } }
        if ($OpenSave -and $script:Sv.Model -and $script:SvUi.List.Items.Count -gt 0) {
            $script:SvUi.List.Items[0].Selected = $true; Open-InHorseEditor; & $snap 'editor-from-save'; $script:Tabs.SelectedIndex = 1; & $snap 'editor-looks'; $script:Tabs.SelectedIndex = 0
            $script:Chk1 = ($script:ListView.SelectedItems.Count -eq 1 -and $script:ListView.SelectedItems[0].Tag -eq $script:SaveRec); Write-Host ('TABSTATE vis=' + $script:Tabs.Visible + ' en=' + $script:Tabs.Enabled + ' selTab=' + $script:Tabs.SelectedIndex + ' pageEnabled=' + $script:Tabs.SelectedTab.Enabled + ' cur=' + [bool]$script:Cur + ' bayStageVis=' + $script:BayStage.Visible); Write-Host ('SHOTCHK listsel=' + $script:Chk1 + ' palkey=' + (Get-PalKey) + ' items=' + $script:ListView.Items.Count + ' pulse=' + $script:Search.Parent.Tag.Tm.Enabled)
            Set-Spoiler $false; Set-Spoiler $true; Close-HorseEditorToSave; Write-Host ('SHOTCHK back mode=' + $script:Mode + ' rec=' + [bool]$script:SaveRec + ' items=' + $script:ListView.Items.Count + ' pulse=' + $script:Search.Parent.Tag.Tm.Enabled)
        }
        Play-Activity 'export' 'Packed and ready to send' $true; 1..9 | ForEach-Object { Step-Activity }; $pn = { param($n) $bm = New-Object Drawing.Bitmap($script:Act.Panel.Width, $script:Act.Panel.Height); $script:Act.Panel.DrawToBitmap($bm, (New-Object Drawing.Rectangle(0, 0, $bm.Width, $bm.Height))); $bm.Save(($ShotSave + '-' + $n + '.png')); $bm.Dispose() }; & $pn 'anim1'; 1..4 | ForEach-Object { Step-Activity }; & $pn 'anim2'; 1..8 | ForEach-Object { Step-Activity }; & $pn 'anim3'; 1..4 | ForEach-Object { Step-Activity }; & $pn 'anim4'; $script:Act.Timer.Stop()
        if ($env:HUFSCHMIED_TESTREMOVE) {
            Set-Mode 'save'; foreach ($it in $script:SvUi.List.Items) { if ($it.Text -eq $env:HUFSCHMIED_TESTREMOVE) { $it.Selected = $true; break } }
            if ($env:HUFSCHMIED_PRE -match 'editor') { Open-InHorseEditor; Close-HorseEditorToSave; Write-Host 'PRE editor ok' }
            if ($env:HUFSCHMIED_PRE -match 'edit') { $g = $null; foreach ($it in $script:SvUi.List.Items) { if ($it.Text -eq 'Grunty') { $it.Selected = $true; $g = $it } }; Open-InHorseEditor; $script:Cur.Root['horseData']['name'] = 'Grunty2'; Set-Dirty; Close-HorseEditorToSave; foreach ($it in $script:SvUi.List.Items) { if ($it.Text -eq 'Mika') { $it.Selected = $true } }; Write-Host ('PRE edit ok dirty=' + $script:Sv.Model.Dirty) }
            if ($env:HUFSCHMIED_PRE -match 'spoiler') { Set-Spoiler $false; Set-Spoiler $true; Set-Spoiler $false; Write-Host 'PRE spoiler ok' }
            if ($env:HUFSCHMIED_PRE -match 'dark') { Set-Theme $false; Set-Theme $true; Write-Host 'PRE theme ok' }
            if ($env:HUFSCHMIED_PRE -match 'tab') { $script:SvUi.Tabs.SelectedIndex = 1; $script:SvUi.Tabs.SelectedIndex = 0; Write-Host 'PRE tabs ok' }
            $tm = New-Object Windows.Forms.Timer; $tm.Interval = 600
            $tm.Add_Tick({ foreach ($fm in @([Windows.Forms.Application]::OpenForms)) { if ($fm -ne $script:Form -and $fm.Visible) { $b = $null; function Find-Clb($p) { foreach ($q in $p.Controls) { if ($q -is [Windows.Forms.CheckedListBox]) { return $q }; $r = Find-Clb $q; if ($r) { return $r } } }; $cl = Find-Clb $fm; if ($cl -and $cl.Items.Count -gt 1) { try { $cl.SelectedIndex = 1; $cl.SetItemChecked(1, $false); Write-Host ('STEP SELECT ok: ' + $cl.Items.Count + ' steps') } catch { Write-Host ('STEP SELECT CRASH ' + $_.Exception.Message) } }; foreach ($c in $fm.Controls) { if ($c -is [Windows.Forms.TableLayoutPanel]) { foreach ($c2 in $c.Controls) { if ($c2 -is [Windows.Forms.FlowLayoutPanel] -or $c2 -is [Windows.Forms.Button]) { foreach ($c3 in @($c2) + @($c2.Controls)) { if ($c3 -is [Windows.Forms.Button] -and $c3.Text -match 'ticked|Weiter|Continue|OK|markierte') { $b = $c3 } } } } } elseif ($c -is [Windows.Forms.Button] -and $c.Text -match 'ticked|Continue|OK') { $b = $c } }; if ($b) { Write-Host ('AUTOCLICK ' + $b.Text); $b.PerformClick() } else { Write-Host ('NOBTN in ' + $fm.Text); $fm.DialogResult = 'OK' } } } })
            $tm.Start()
            try { Invoke-SvAction 'remove'; Write-Host 'REMOVE OK' } catch { Write-Host ('REMOVE CRASH: ' + $_.Exception.Message); Write-Host $_.ScriptStackTrace }
            $tm.Stop()
        }        Set-Mode 'bay'; foreach ($ix in 1..5) { $script:ListView.Items[$ix].Selected = $true }; & $snap 'multisel'
        Set-Mode 'save'; $script:SvUi.List.Items[2].Selected = $true; Invoke-QuickShare; Write-Host ('QSSAVE ' + ([Windows.Forms.Clipboard]::GetFileDropList()[0])); Set-Mode 'bay'; $script:ListView.Items[1].Selected = $true; Invoke-QuickShare; Write-Host ('QSCHK ' + (([Windows.Forms.Clipboard]::GetFileDropList() | ForEach-Object { $_ }) -join ';') + ' exists=' + (Test-Path ([Windows.Forms.Clipboard]::GetFileDropList()[0]))); Set-Mode 'save'
        if ($env:HUFSCHMIED_COLLECT_FILE) { Set-Mode 'bay'; Set-Mode 'save'; [IO.File]::WriteAllLines($env:HUFSCHMIED_COLLECT_FILE, [string[]]($script:Seen.Keys | Sort-Object), (New-Object Text.UTF8Encoding($false))) }
        $form.Dispose(); exit 0
    }
    if ($OpenSave) { $form.Add_Shown({ Set-Mode 'save'; Open-SaveIntoUi $OpenSave }) }
    if ($Screenshot) {
        if ($env:HUFSCHMIED_SHOTSIZE -match '^(\d+)x(\d+)$') { $form.Size = New-Object Drawing.Size([int]$Matches[1], [int]$Matches[2]) }
        $form.StartPosition = 'Manual'; $form.Location = New-Object Drawing.Point(-5000, 20); $form.ShowInTaskbar = $false; $form.Show(); [Windows.Forms.Application]::DoEvents()
        if ($env:HUFSCHMIED_SHOTGEN) {
            $script:ShotTm = New-Object Windows.Forms.Timer; $script:ShotTm.Interval = 1200
            $script:ShotTm.Add_Tick({ $script:ShotTm.Stop(); if ($env:HUFSCHMIED_SHOTREVEAL -and $script:Gen) { $gx = $script:Gen; $gx.PersShown = $true; $n0 = $gx.Rec.Root['horseData']['personalities'].Count; Update-GenPersonalities; if ($env:HUFSCHMIED_SHOTREVEAL -eq 'remove') { $xs = @($gx.PersFlow.Controls | Where-Object { $_.Text -eq [string][char]0x00D7 }); Write-Host ('GENPERS before=' + $n0 + ' xButtons=' + $xs.Count); if ($xs.Count) { [void]$xs[0].GetType().GetMethod('OnClick', [Reflection.BindingFlags]'NonPublic,Instance').Invoke($xs[0], [object[]]@([EventArgs]::Empty)) }; Write-Host ('GENPERS after=' + $gx.Rec.Root['horseData']['personalities'].Count) } }; Write-Host ('forms: ' + (@([Windows.Forms.Application]::OpenForms | ForEach-Object { $_.Text + '/' + $_.Visible }) -join ' | ')); foreach ($fm in @([Windows.Forms.Application]::OpenForms)) { if ($fm -ne $script:Form -and $fm.Visible) { $b = New-Object Drawing.Bitmap($fm.Width, $fm.Height); $fm.DrawToBitmap($b, (New-Object Drawing.Rectangle(0, 0, $fm.Width, $fm.Height))); $b.Save($env:HUFSCHMIED_SHOTGEN, [Drawing.Imaging.ImageFormat]::Png); $b.Dispose(); $fm.DialogResult = 'Cancel'; $fm.Close() } } })
            $script:ShotTm.Start(); try { if ($env:HUFSCHMIED_SHOTWHAT -eq 'paths') { Show-PathsDialog } elseif ($env:HUFSCHMIED_SHOTWHAT -eq 'welcome') { Show-WelcomeGuide } else { Show-HorseGenerator } } catch { Write-Host ('GEN ERROR: ' + $_.Exception.Message + ' @ ' + $_.ScriptStackTrace) }; $form.Dispose(); exit 0
        }
        if ($script:ListView.Items.Count -gt 0) { $script:ListView.Items[0].Selected = $true; [Windows.Forms.Application]::DoEvents() }
        if ($env:HUFSCHMIED_MENUWALK) {
            $ima = (Get-Command Invoke-MenuAction).ScriptBlock.ToString(); $handled = @{}; foreach ($mm in [regex]::Matches($ima, "'([a-z\-]+)'")) { $handled[$mm.Groups[1].Value] = $true }
            $seen = @{}; $issues = New-Object System.Collections.ArrayList
            $scen = @(@('bay, horse selected', 'bay', $true), @('bay, nothing selected', 'bay', $false), @('save, nothing open', 'save', $false), @('save, save open + horse', 'save', $true))
            foreach ($sc in $scen) {
                if ($sc[1] -eq 'bay') { Set-Mode 'bay'; if ($sc[2]) { $script:ListView.Items[0].Selected = $true } else { $script:ListView.SelectedItems.Clear(); Show-Horse $null } }
                else { Set-Mode 'save'; if ($sc[2]) { Open-SaveIntoUi (Join-Path $script:AppDir 'sample\Games\Ranch\save.json'); $script:SvUi.List.Items[0].Selected = $true } else { $script:Sv.Model = $null; $script:Sv.Cur = $null } }
                Update-MenuState; Write-Host ('== ' + $sc[0])
                foreach ($top in $script:Menu.Items) {
                    $prevSep = $true; $items = @($top.DropDownItems); Write-Host ('  [' + $top.Text + '] ' + $items.Count + ' entries')
                    for ($k = 0; $k -lt $items.Count; $k++) {
                        $mi = $items[$k]
                        if ($mi -is [Windows.Forms.ToolStripSeparator]) { if ($prevSep) { [void]$issues.Add($sc[0] + ': ' + $top.Text + ' has a separator at the start or two in a row') }; $prevSep = $true; if ($k -eq $items.Count - 1) { [void]$issues.Add($sc[0] + ': ' + $top.Text + ' ends with a separator') }; continue }
                        $prevSep = $false
                        Write-Host ('     {0,-62} {1,-14} {2,-8} {3}' -f $mi.Text, $mi.Tag, $mi.ShortcutKeyDisplayString, $(if ($mi.Enabled) { '' } else { '(disabled)' }))
                        if (-not $handled[[string]$mi.Tag]) { [void]$issues.Add('NO HANDLER for action ' + $mi.Tag + ' (' + $mi.Text + ')') }
                        $key = $top.Text + '|' + $mi.Text; if (-not $seen.ContainsKey($key)) { $seen[$key] = @{ Text = $mi.Text; Tag = $mi.Tag; En = @() } }; $seen[$key].En += [bool]$mi.Enabled
                    }
                }
            }
            foreach ($k in $seen.Keys) { $e = $seen[$k]; if (-not ($e.En -contains $true)) { [void]$issues.Add('ALWAYS DISABLED: ' + $k + ' (' + $e.Tag + ')') } }
            $dup = $seen.Values | Group-Object { $_.Tag } | Where-Object { $_.Count -gt 1 -and $_.Name -notin 'save','history' }; foreach ($d in $dup) { [void]$issues.Add('same action in several places: ' + $d.Name + ' -> ' + (($d.Group | ForEach-Object { $_.Text }) -join ' / ')) }
            if ($script:Lang -ne 'en') { foreach ($e in $seen.Values) { if (-not $script:Tr.ContainsKey($e.Text)) { [void]$issues.Add('NOT TRANSLATED: ' + $e.Text) } } }
            Write-Host '== ISSUES'; foreach ($i in $issues) { Write-Host ('  ! ' + $i) }; Write-Host ('  total issues: ' + $issues.Count)
            $form.Dispose(); exit 0
        }
        if ($env:HUFSCHMIED_TIMING) {
            $sw = [Diagnostics.Stopwatch]::StartNew(); $script:ListView.Items[1].Selected = $true; [Windows.Forms.Application]::DoEvents(); Write-Host ('select horse ms=' + $sw.ElapsedMilliseconds)
            foreach ($i in 1, 0, 2, 3, 1, 2) { $sw.Restart(); $script:Tabs.SelectedIndex = $i; [Windows.Forms.Application]::DoEvents(); Write-Host ('tab ' + $i + ' ms=' + $sw.ElapsedMilliseconds) }
            $sw.Restart(); Set-Mode 'save'; [Windows.Forms.Application]::DoEvents(); Write-Host ('mode save ms=' + $sw.ElapsedMilliseconds); $sw.Restart(); Set-Mode 'bay'; [Windows.Forms.Application]::DoEvents(); Write-Host ('mode bay ms=' + $sw.ElapsedMilliseconds)
            $sw.Restart(); Set-Mode 'save'; [Windows.Forms.Application]::DoEvents(); Write-Host ('mode save again ms=' + $sw.ElapsedMilliseconds); $sw.Restart(); Set-Mode 'bay'; [Windows.Forms.Application]::DoEvents(); Write-Host ('mode bay again ms=' + $sw.ElapsedMilliseconds)
            foreach ($md in 'bay', 'save') { Set-Mode $md; foreach ($bb in @($script:BtnModeBay, $script:BtnModeSave)) { Write-Host ('  ' + $md + ' mode: ' + $bb.Text + ' back=' + $bb.BackColor.Name + ' hover=' + $bb.FlatAppearance.MouseOverBackColor.Name + ' down=' + $bb.FlatAppearance.MouseDownBackColor.Name) } }; Set-Mode 'bay'
            Write-Host ('menus now: ' + (@($script:Menu.Items | ForEach-Object { $_.Text }) -join ' | ') + ' spoilerItem=' + [bool]$script:MenuSpoiler)
            $sw.Restart(); Set-Mode 'save'; Open-SaveIntoUi (Join-Path $script:AppDir 'sample\Games\Ranch\save.json'); [Windows.Forms.Application]::DoEvents(); Write-Host ('open ranch save in UI ms=' + $sw.ElapsedMilliseconds); $sw.Restart(); Import-Folder $script:CurPath; Write-Host ('reload folder ms=' + $sw.ElapsedMilliseconds); Set-Mode 'bay'
            $sw.Restart(); $script:ListView.Items[2].Selected = $true; [Windows.Forms.Application]::DoEvents(); Write-Host ('select horse2 ms=' + $sw.ElapsedMilliseconds)
            $form.Dispose(); exit 0
        }
        foreach ($i in 0..3) {
            $script:Tabs.SelectedIndex = $i; [Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 250; [Windows.Forms.Application]::DoEvents()
            if ($env:HUFSCHMIED_DUMP) { $tg = $script:Tabs.TabPages[$i].Tag; Write-Host ('tab ' + $i + ' tag=' + $(if ($tg) { $tg.GetType().Name + ' n=' + $tg.Controls.Count + ' size=' + $tg.Size + ' vis=' + $tg.Visible + ' first=' + $(if ($tg.Controls.Count) { [string]$tg.Controls[0].Size + ' ' + $tg.Controls[0].Visible + ' loc=' + $tg.Controls[0].Location } else { '-' }) } else { 'none' })) }
            $bmp = New-Object Drawing.Bitmap($form.Width, $form.Height); $form.DrawToBitmap($bmp, (New-Object Drawing.Rectangle(0, 0, $form.Width, $form.Height)))
            $bmp.Save(($Screenshot -replace '\.png$', "-$i.png"), [Drawing.Imaging.ImageFormat]::Png); $bmp.Dispose()
        }
        $form.Dispose(); exit 0
    }
    if ($script:IsLive -and (Test-GameRunning)) { $script:Status.Text = 'The game is running - look around freely, but close it before saving.' }
    [void][Windows.Forms.Application]::Run($form)
} catch {
    if ($Screenshot) { Write-Host ("ERROR: " + $_.Exception.Message + " @ " + $_.ScriptStackTrace); exit 1 }
    [void][Windows.Forms.MessageBox]::Show("Unexpected error:`n$($_.Exception.Message)`n`n$($_.ScriptStackTrace)", $script:AppTitle, 'OK', 'Error'); exit 1
}
