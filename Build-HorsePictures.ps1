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
// Builds HorsePngPack.hpk from an AssetRipper export of the user's own game install.
// Pure C#: parses the Town scene rig, skins the sprites, rasterises them and samples the mask textures per pixel.
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Imaging;
using System.Globalization;
using System.IO;
using System.IO.Compression;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;

public static class PackBuilder {
    public static volatile string Status = "";
    public static double Progress = 0;          // 0..1
    const int W = 800, H = 600;
    static readonly CultureInfo Inv = CultureInfo.InvariantCulture;

    // ---------------------------------------------------------------- small math
    static double D(string s) { return double.Parse(s, NumberStyles.Float, Inv); }
    static double[] Vec(string s) {
        var m = Regex.Matches(s, @"[-+]?\d*\.?\d+(?:[eE][-+]?\d+)?"); var r = new double[m.Count];
        for (int i = 0; i < r.Length; i++) r[i] = D(m[i].Value); return r;
    }
    static double[] Id4() { var m = new double[16]; m[0] = m[5] = m[10] = m[15] = 1; return m; }
    static double[] Mul(double[] a, double[] b) {
        var r = new double[16];
        for (int i = 0; i < 4; i++) for (int j = 0; j < 4; j++) { double s = 0; for (int k = 0; k < 4; k++) s += a[i * 4 + k] * b[k * 4 + j]; r[i * 4 + j] = s; }
        return r;
    }
    static double[] Inverse(double[] m) {
        var a = new double[4, 8];
        for (int i = 0; i < 4; i++) { for (int j = 0; j < 4; j++) a[i, j] = m[i * 4 + j]; a[i, 4 + i] = 1; }
        for (int c = 0; c < 4; c++) {
            int p = c; for (int r = c + 1; r < 4; r++) if (Math.Abs(a[r, c]) > Math.Abs(a[p, c])) p = r;
            if (Math.Abs(a[p, c]) < 1e-14) throw new Exception("singular transform");
            if (p != c) for (int j = 0; j < 8; j++) { var t = a[c, j]; a[c, j] = a[p, j]; a[p, j] = t; }
            double d = a[c, c]; for (int j = 0; j < 8; j++) a[c, j] /= d;
            for (int r = 0; r < 4; r++) if (r != c) { double f = a[r, c]; if (f != 0) for (int j = 0; j < 8; j++) a[r, j] -= f * a[c, j]; }
        }
        var o = new double[16]; for (int i = 0; i < 4; i++) for (int j = 0; j < 4; j++) o[i * 4 + j] = a[i, 4 + j]; return o;
    }

    // ---------------------------------------------------------------- scene
    class Doc { public int Cls; public string Text; }
    class Node {
        public string Id, Name; public bool Active; public double[] Local, World; public Node Parent;
        public List<Node> Kids = new List<Node>(); public List<KeyValuePair<int, string>> Comps = new List<KeyValuePair<int, string>>();
    }
    static Dictionary<string, Doc> LoadScene(string path) {
        var t = File.ReadAllText(path, Encoding.UTF8).Replace("\r\n", "\n");
        var by = new Dictionary<string, Doc>();
        var parts = Regex.Split(t, @"\n(?=--- !u!)");
        foreach (var d in parts) { var m = Regex.Match(d, @"^--- !u!(\d+) &(\d+)"); if (m.Success) by[m.Groups[2].Value] = new Doc { Cls = int.Parse(m.Groups[1].Value), Text = d }; }
        return by;
    }
    static double[] QuatMat(double x, double y, double z, double w) {
        return new double[] { 1 - 2 * (y * y + z * z), 2 * (x * y - z * w), 2 * (x * z + y * w), 0, 2 * (x * y + z * w), 1 - 2 * (x * x + z * z), 2 * (y * z - x * w), 0, 2 * (x * z - y * w), 2 * (y * z + x * w), 1 - 2 * (x * x + y * y), 0, 0, 0, 0, 1 };
    }
    static Node Build(Dictionary<string, Doc> by, string tr, Node parent, Dictionary<string, Node> nodes) {
        var d = by[tr].Text; var n = new Node(); n.Id = tr; n.Parent = parent;
        var go = Regex.Match(d, @"m_GameObject: \{fileID: (\d+)").Groups[1].Value; var gd = by[go].Text;
        n.Name = Regex.Match(gd, @"m_Name: (.*)").Groups[1].Value.Trim(); n.Active = Regex.Match(gd, @"m_IsActive: (\d)").Groups[1].Value == "1";
        var p = Vec(Regex.Match(d, @"m_LocalPosition: (.*)").Groups[1].Value); var r = Vec(Regex.Match(d, @"m_LocalRotation: (.*)").Groups[1].Value); var s = Vec(Regex.Match(d, @"m_LocalScale: (.*)").Groups[1].Value);
        var R = QuatMat(r[0], r[1], r[2], r[3]); var L = new double[16];
        for (int i = 0; i < 3; i++) { for (int j = 0; j < 3; j++) L[i * 4 + j] = R[i * 4 + j] * s[j]; L[i * 4 + 3] = p[i]; }
        L[15] = 1; n.Local = L; n.World = parent == null ? L : Mul(parent.World, L);
        foreach (Match c in Regex.Matches(gd, @"component: \{fileID: (\d+)\}")) { var cid = c.Groups[1].Value; if (by.ContainsKey(cid)) n.Comps.Add(new KeyValuePair<int, string>(by[cid].Cls, by[cid].Text)); }
        nodes[tr] = n; if (parent != null) parent.Kids.Add(n);
        var ch = d.Split(new[] { "m_Children:" }, 2, StringSplitOptions.None)[1].Split(new[] { "m_Father" }, 2, StringSplitOptions.None)[0];
        foreach (Match c in Regex.Matches(ch, @"- \{fileID: (\d+)\}")) Build(by, c.Groups[1].Value, n, nodes);
        return n;
    }
    static string TransformOf(Dictionary<string, Doc> by, string goId) {
        var gd = by[goId].Text;
        foreach (Match c in Regex.Matches(gd, @"component: \{fileID: (\d+)\}")) if (by.ContainsKey(c.Groups[1].Value) && by[c.Groups[1].Value].Cls == 4) return c.Groups[1].Value;
        return null;
    }

    // ---------------------------------------------------------------- sprites
    class Sprite { public double Ppu; public string Tex; public double[] Rect, Pivot; public int[] Idx; public int Vc; public int[][] Chans; public byte[] Data; public List<double[]> Bind = new List<double[]>(); }
    static Sprite ParseSprite(string path) {
        var t = File.ReadAllText(path, Encoding.UTF8).Replace("\r\n", "\n"); var sp = new Sprite();
        sp.Ppu = D(Regex.Match(t, @"m_PixelsToUnits: (\S+)").Groups[1].Value);
        sp.Tex = Regex.Match(t, @"texture: \{fileID: \d+, guid: (\w+)").Groups[1].Value;
        var rs = t.Split(new[] { "m_Rect:" }, 2, StringSplitOptions.None)[1]; sp.Rect = new double[4]; var keys = new[] { "x", "y", "width", "height" };
        for (int i = 0; i < 4; i++) sp.Rect[i] = D(Regex.Match(rs, @"\n    " + keys[i] + @": (\S+)").Groups[1].Value);
        sp.Pivot = Vec(Regex.Match(t, @"m_Pivot: (.*)").Groups[1].Value);
        var ib = Hex(Regex.Match(t, @"m_IndexBuffer: (\w+)").Groups[1].Value); sp.Idx = new int[ib.Length / 2]; for (int i = 0; i < sp.Idx.Length; i++) sp.Idx[i] = ib[i * 2] | (ib[i * 2 + 1] << 8);
        var vd = t.Split(new[] { "m_VertexData:" }, 2, StringSplitOptions.None)[1];
        sp.Vc = int.Parse(Regex.Match(vd, @"m_VertexCount: (\d+)").Groups[1].Value);
        var cl = new List<int[]>();
        foreach (Match m in Regex.Matches(vd, @"- stream: (\d+)\n\s+offset: (\d+)\n\s+format: (\d+)\n\s+dimension: (\d+)")) cl.Add(new[] { int.Parse(m.Groups[1].Value), int.Parse(m.Groups[2].Value), int.Parse(m.Groups[3].Value), int.Parse(m.Groups[4].Value) });
        sp.Chans = cl.ToArray(); sp.Data = Hex(Regex.Match(vd, @"_typelessdata: (\w+)").Groups[1].Value);
        var bi = t.IndexOf("m_Bindpose:\n", StringComparison.Ordinal);
        if (bi >= 0) {
            var seg = t.Substring(bi + 12); var lines = seg.Split('\n'); var sb = new StringBuilder();
            foreach (var ln in lines) { if (ln.StartsWith("    - e00") || ln.StartsWith("      ")) sb.AppendLine(ln); else break; }
            var ms = Regex.Matches(sb.ToString(), @"e(\d)(\d): (\S+)"); int cnt = ms.Count / 16;
            for (int k = 0; k < cnt; k++) { var mm = new double[16]; for (int q = 0; q < 16; q++) { var m = ms[k * 16 + q]; mm[int.Parse(m.Groups[1].Value) * 4 + int.Parse(m.Groups[2].Value)] = D(m.Groups[3].Value); } sp.Bind.Add(mm); }
        }
        return sp;
    }
    static byte[] Hex(string s) { var b = new byte[s.Length / 2]; for (int i = 0; i < b.Length; i++) b[i] = Convert.ToByte(s.Substring(i * 2, 2), 16); return b; }
    static int FmtSize(int f) { switch (f) { case 0: return 4; case 1: return 2; case 8: case 9: return 2; case 10: case 11: return 4; default: return 1; } }
    static double[,] Channel(Sprite sp, int i) {
        if (i >= sp.Chans.Length || sp.Chans[i][3] == 0) return null;
        var streams = new SortedDictionary<int, List<int[]>>();
        foreach (var c in sp.Chans) if (c[3] != 0) { if (!streams.ContainsKey(c[0])) streams[c[0]] = new List<int[]>(); streams[c[0]].Add(c); }
        var strides = new Dictionary<int, int>(); var bases = new Dictionary<int, int>(); int cur = 0;
        foreach (var kv in streams) { int st = 0; foreach (var c in kv.Value) st = Math.Max(st, c[1] + FmtSize(c[2]) * c[3]); strides[kv.Key] = st; }
        foreach (var kv in streams) { bases[kv.Key] = cur; cur += (strides[kv.Key] * sp.Vc + 15) / 16 * 16; }
        var ch = sp.Chans[i]; var o = new double[sp.Vc, ch[3]];
        for (int v = 0; v < sp.Vc; v++) for (int k = 0; k < ch[3]; k++) {
            int off = bases[ch[0]] + v * strides[ch[0]] + ch[1] + k * 4;
            if (ch[2] == 0) o[v, k] = BitConverter.ToSingle(sp.Data, off); else if (ch[2] == 10) o[v, k] = BitConverter.ToUInt32(sp.Data, off);
        }
        return o;
    }

    // ---------------------------------------------------------------- textures
    class Tex { public int W, H; public byte[] Bgra; }
    static Dictionary<string, Tex> TexCache = new Dictionary<string, Tex>();
    static string AssetsDir;
    static Tex LoadTex(string file, bool keep) {
        Tex t; if (TexCache.TryGetValue(file, out t)) return t;
        var p = Path.Combine(AssetsDir, "Texture2D", file); if (!File.Exists(p)) throw new Exception("texture missing in the export: " + file);
        using (var bmp = new Bitmap(p)) {
            t = new Tex { W = bmp.Width, H = bmp.Height, Bgra = new byte[bmp.Width * bmp.Height * 4] };
            var bd = bmp.LockBits(new Rectangle(0, 0, t.W, t.H), ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
            Marshal.Copy(bd.Scan0, t.Bgra, 0, t.Bgra.Length); bmp.UnlockBits(bd);
        }
        if (keep) TexCache[file] = t; return t;
    }
    // bilinear, clamped, v up - matches the Python prototype; returns RGBA 0..1
    static void Sample(Tex t, double u, double v, double[] o) {
        double x = u * t.W - 0.5, y = (1 - v) * t.H - 0.5; int x0 = (int)Math.Floor(x), y0 = (int)Math.Floor(y); double fx = x - x0, fy = y - y0;
        int xa = Math.Max(0, Math.Min(t.W - 1, x0)), xb = Math.Max(0, Math.Min(t.W - 1, x0 + 1)), ya = Math.Max(0, Math.Min(t.H - 1, y0)), yb = Math.Max(0, Math.Min(t.H - 1, y0 + 1));
        int p00 = (ya * t.W + xa) * 4, p10 = (ya * t.W + xb) * 4, p01 = (yb * t.W + xa) * 4, p11 = (yb * t.W + xb) * 4; var b = t.Bgra;
        double w00 = (1 - fx) * (1 - fy), w10 = fx * (1 - fy), w01 = (1 - fx) * fy, w11 = fx * fy;
        o[0] = (b[p00 + 2] * w00 + b[p10 + 2] * w10 + b[p01 + 2] * w01 + b[p11 + 2] * w11) / 255.0;
        o[1] = (b[p00 + 1] * w00 + b[p10 + 1] * w10 + b[p01 + 1] * w01 + b[p11 + 1] * w11) / 255.0;
        o[2] = (b[p00 + 0] * w00 + b[p10 + 0] * w10 + b[p01 + 0] * w01 + b[p11 + 0] * w11) / 255.0;
        o[3] = (b[p00 + 3] * w00 + b[p10 + 3] * w10 + b[p01 + 3] * w01 + b[p11 + 3] * w11) / 255.0;
    }
    static byte Q(double x) { double r = Math.Round(x * 255); return (byte)(r < 0 ? 0 : (r > 255 ? 255 : r)); }

    // ---------------------------------------------------------------- guid -> file map
    static Dictionary<string, string> Guids = new Dictionary<string, string>();
    static void MapGuids(string dir, string pattern) {
        if (!Directory.Exists(dir)) return;
        foreach (var f in Directory.EnumerateFiles(dir, pattern, SearchOption.AllDirectories)) {
            string meta = f + ".meta"; if (!File.Exists(meta)) continue;
            foreach (var ln in File.ReadLines(meta)) { if (ln.StartsWith("guid: ")) { Guids[ln.Substring(6).Trim()] = f; break; } }
        }
    }

    // ---------------------------------------------------------------- one drawn sprite
    class Item { public string Name, Mat, TexFile; public double[] Color; public double Z; public double[] U, V; public int[] Idx; public int N; public bool Hoof; public int HoofLeg; }
    static string Between(string s, string a) { return s; }

    static List<Item> BakeSet(Dictionary<string, Doc> by, Node rig, double camX, double camY, double scale, double[] aff, Dictionary<string, Sprite> sprites, Dictionary<string, Node> nodes) {
        var list = new List<KeyValuePair<Node, string[]>>(); // node, [spriteGuid, matGuid, color]
        Action<Node> rec = null;
        rec = n => {
            if (!n.Active) return;
            foreach (var c in n.Comps) if (c.Key == 212) {
                    var sg = Regex.Match(c.Value, @"m_Sprite: \{fileID: \d+, guid: (\w+)"); var mg = Regex.Match(c.Value, @"m_Materials:\n\s+- \{fileID: (\d+), guid: (\w+)");
                    if (sg.Success) list.Add(new KeyValuePair<Node, string[]>(n, new[] { sg.Groups[1].Value, mg.Success ? mg.Groups[2].Value : "", Regex.Match(c.Value, @"m_Color: (.*)").Groups[1].Value }));
                    break;
                }
            foreach (var k in n.Kids) rec(k);
        };
        rec(rig);
        var order = new List<int>(); for (int i = 0; i < list.Count; i++) order.Add(i);
        order.Sort((a, b) => { int c = -list[a].Key.World[11].CompareTo(list[b].Key.World[11]); return c != 0 ? c : a.CompareTo(b); });   // far to near, stable
        var items = new List<Item>(); int done = 0;
        foreach (var oi in order) {
            var n = list[oi].Key; var info = list[oi].Value; Sprite sp;
            string spPath; if (!Guids.TryGetValue(info[0], out spPath)) continue;
            if (!sprites.TryGetValue(info[0], out sp)) { sp = ParseSprite(spPath); sprites[info[0]] = sp; }
            string texPath; if (!Guids.TryGetValue(sp.Tex, out texPath)) continue;
            var tex = Path.GetFileName(texPath); if (!tex.EndsWith(".png")) continue;
            // texture size from the PNG header (no need to decode the whole image)
            int tw, th; using (var fs = File.OpenRead(texPath)) { var hd = new byte[24]; fs.Read(hd, 0, 24); tw = (hd[16] << 24) | (hd[17] << 16) | (hd[18] << 8) | hd[19]; th = (hd[20] << 24) | (hd[21] << 16) | (hd[22] << 8) | hd[23]; }
            // vertices
            var pos = Channel(sp, 0); var wts = Channel(sp, 12); var bidx = Channel(sp, 13); int vc = sp.Vc;
            var wx = new double[vc]; var wy = new double[vc]; var uu = new double[vc]; var vv = new double[vc];
            string[] bt = null;
            foreach (var c in n.Comps) if (c.Key == 114 && c.Value.Contains("m_BoneTransforms")) {
                    var seg = c.Value.Split(new[] { "m_BoneTransforms:" }, 2, StringSplitOptions.None)[1].Split(new[] { "\n  m_" }, 2, StringSplitOptions.None)[0];
                    var l = new List<string>(); foreach (Match m in Regex.Matches(seg, @"- \{fileID: (\d+)\}")) l.Add(m.Groups[1].Value); bt = l.ToArray(); break;
                }
            double[][] M = null; double[] L2W = n.World;
            if (bt != null && wts != null && sp.Bind.Count > 0) {
                var W2L = Inverse(L2W); M = new double[bt.Length][];
                for (int i = 0; i < bt.Length; i++) M[i] = Mul(Mul(W2L, nodes[bt[i]].World), sp.Bind[i]);
            }
            for (int v = 0; v < vc; v++) {
                double px = pos[v, 0], py = pos[v, 1], pz = pos[v, 2];
                double tx = sp.Rect[0] + sp.Pivot[0] * sp.Rect[2] + px * sp.Ppu, ty = sp.Rect[1] + sp.Pivot[1] * sp.Rect[3] + py * sp.Ppu; uu[v] = tx / tw; vv[v] = ty / th;
                double[] P = { px, py, pz, 1 };
                if (M != null) {
                    var acc = new double[4];
                    for (int k = 0; k < 4; k++) { double w = wts[v, k]; if (w > 0) { var m = M[(int)bidx[v, k]]; for (int r = 0; r < 4; r++) acc[r] += w * (m[r * 4] * P[0] + m[r * 4 + 1] * P[1] + m[r * 4 + 2] * P[2] + m[r * 4 + 3] * P[3]); } }
                    P = acc;
                }
                double X = L2W[0] * P[0] + L2W[1] * P[1] + L2W[2] * P[2] + L2W[3] * P[3], Y = L2W[4] * P[0] + L2W[5] * P[1] + L2W[6] * P[2] + L2W[7] * P[3];
                double sx = W / 2.0 + (X - camX) * scale, sy = H / 2.0 - (Y - camY) * scale;
                if (aff != null) { sx = aff[0] * sx + aff[2]; sy = aff[1] * sy + aff[3]; if (n.Name == "SpriteTail") { sx = 583 + (sx - 583) * 0.95; sy = 171 + (sy - 171) * 0.6; } }
                wx[v] = sx; wy[v] = sy;
            }
            // rasterise: u,v per pixel, last triangle wins (alpha 1)
            var cu = new float[W * H]; var cv = new float[W * H]; var cov = new bool[W * H];
            double umin = 0.5 / tw, umax = 1 - 0.5 / tw, vmin = 0.5 / th, vmax = 1 - 0.5 / th;
            for (int t = 0; t + 2 < sp.Idx.Length; t += 3) {
                int a = sp.Idx[t], b = sp.Idx[t + 1], c = sp.Idx[t + 2];
                double x0 = Math.Min(wx[a], Math.Min(wx[b], wx[c])), x1 = Math.Max(wx[a], Math.Max(wx[b], wx[c])), y0 = Math.Min(wy[a], Math.Min(wy[b], wy[c])), y1 = Math.Max(wy[a], Math.Max(wy[b], wy[c]));
                int ix0 = Math.Max((int)Math.Floor(x0), 0), ix1 = Math.Min((int)Math.Ceiling(x1), W - 1), iy0 = Math.Max((int)Math.Floor(y0), 0), iy1 = Math.Min((int)Math.Ceiling(y1), H - 1);
                if (ix1 < ix0 || iy1 < iy0) continue;
                double d = (wy[b] - wy[c]) * (wx[a] - wx[c]) + (wx[c] - wx[b]) * (wy[a] - wy[c]); if (Math.Abs(d) < 1e-9) continue;
                for (int y = iy0; y <= iy1; y++) for (int x = ix0; x <= ix1; x++) {
                        double gx = x + 0.5, gy = y + 0.5;
                        double l0 = ((wy[b] - wy[c]) * (gx - wx[c]) + (wx[c] - wx[b]) * (gy - wy[c])) / d, l1 = ((wy[c] - wy[a]) * (gx - wx[c]) + (wx[a] - wx[c]) * (gy - wy[c])) / d, l2 = 1 - l0 - l1;
                        if (l0 < -1e-4 || l1 < -1e-4 || l2 < -1e-4) continue;
                        double u = l0 * uu[a] + l1 * uu[b] + l2 * uu[c], v = l0 * vv[a] + l1 * vv[b] + l2 * vv[c];
                        u = Math.Max(umin, Math.Min(umax, u)); v = Math.Max(vmin, Math.Min(vmax, v));
                        int px = y * W + x; cu[px] = (float)u; cv[px] = (float)v; cov[px] = true;
                    }
            }
            var it = new Item(); it.Name = n.Name; it.TexFile = tex; it.Z = n.World[11]; var col = Vec(info[2]); it.Color = col;
            string mp; it.Mat = (info[1] != "" && Guids.TryGetValue(info[1], out mp)) ? Path.GetFileNameWithoutExtension(mp) : null;
            int cnt = 0; for (int i = 0; i < W * H; i++) if (cov[i]) cnt++;
            it.N = cnt; it.Idx = new int[cnt]; it.U = new double[cnt]; it.V = new double[cnt]; int q = 0;
            for (int i = 0; i < W * H; i++) if (cov[i]) { it.Idx[q] = i; it.U[q] = cu[i]; it.V[q] = cv[i]; q++; }
            if (cnt > 0) items.Add(it);
            done++;
        }
        // the four SpriteHoof items: draw order is behind pair (front, back) then in-front pair (front, back); front legs are the left ones
        var hoofs = items.FindAll(i => i.Name == "SpriteHoof");
        if (hoofs.Count == 4) {
            int[] leg = new int[4];
            Func<Item, double> mx = h => { double s = 0; foreach (var p in h.Idx) s += p % W; return s / h.N; };
            for (int pair = 0; pair < 2; pair++) { var a = hoofs[pair * 2]; var b = hoofs[pair * 2 + 1]; bool aFront = mx(a) < mx(b); var front = aFront ? a : b; var back = aFront ? b : a; front.Hoof = true; back.Hoof = true; front.HoofLeg = pair == 0 ? 0 : 1; back.HoofLeg = pair == 0 ? 2 : 3; }
        } else if (hoofs.Count > 0) throw new Exception("unexpected number of hoof sprites: " + hoofs.Count);
        return items;
    }

    // ---------------------------------------------------------------- pack writing
    static readonly double[][] ManePts = {
        new[] { 0.6146496534347534, 0.6214239001274109 }, new[] { 0.6580043435096741, 0.6324450373649597 }, new[] { 0.6807100176811218, 0.6516780257225037 }, new[] { 0.701778769493103, 0.6925173997879028 },
        new[] { 0.7185739874839783, 0.6892516613006592 }, new[] { 0.7297711968421936, 0.6591055989265442 }, new[] { 0.7565551996231079, 0.6870456337928772 }, new[] { 0.7801381349563599, 0.6934885382652283 } };

    static void WriteSet(BinaryWriter bw, List<Item> items) {
        var list = new List<Item>(); foreach (var it in items) if (it.Name != "SpriteHoofDirt" && !it.Name.StartsWith("ItchySpot")) list.Add(it);
        bw.Write(list.Count);
        var cb = LoadTex("sc-horseanim-colorBase.png", true); var lw = LoadTex("sc-horseanim-legWhites.png", true); var hm = LoadTex("sc-horseanim-headMarkings.png", true);
        var tb = LoadTex("sc-horseanim-tobiano_subtractive.png", true); var rm = LoadTex("sc-horseanim-roan.png", true); var am = LoadTex("sc-horseanim-appaloosa.png", true); var ma = LoadTex("mane_areas.png", true);
        var s = new double[4];
        foreach (var it in list) {
            Status = "Packing " + it.Name; var own = LoadTex(it.TexFile, it.TexFile.StartsWith("sc-horseanim") || it.TexFile == "mane_areas.png");
            int n = it.N; var a = new byte[n]; var chs = new List<byte[]>();
            var alpha = new double[n];
            for (int i = 0; i < n; i++) { Sample(own, it.U[i], it.V[i], s); alpha[i] = s[3] * it.Color[3]; }
            string mat = it.Mat ?? ""; int kind, param = 0;
            if (mat.StartsWith("HorsePattern")) {
                if (it.Name == "SpriteHoof") { kind = 4; param = it.HoofLeg; chs.Add(new byte[n]); for (int i = 0; i < n; i++) chs[0][i] = Q(alpha[i]); }
                else if (it.Name == "SpriteMuzzle") {
                    kind = 3; chs.Add(new byte[n]); chs.Add(new byte[n]);
                    for (int i = 0; i < n; i++) { chs[0][i] = Q(alpha[i]); Sample(cb, it.U[i], it.V[i], s); chs[1][i] = Q(s[0]); }
                } else {
                    kind = 2; param = it.Name == "SpriteFrontLegBehindColor" ? 0 : it.Name == "SpriteBackLegBehindColor" ? 1 : it.Name == "SpriteBodyColor" ? 2 : 3;
                    for (int c = 0; c < 19; c++) chs.Add(new byte[n]);
                    for (int i = 0; i < n; i++) {
                        double u = it.U[i], v = it.V[i];
                        chs[0][i] = Q(alpha[i]); ushort vq = (ushort)Math.Max(0, Math.Min(65535, Math.Round(v * 65535))); chs[1][i] = (byte)(vq & 255); chs[2][i] = (byte)(vq >> 8);
                        Sample(cb, u, v, s); chs[3][i] = Q(s[0]);
                        Sample(lw, u, v, s); for (int k = 0; k < 4; k++) chs[4 + k][i] = Q(s[k]);
                        Sample(hm, u, v, s); for (int k = 0; k < 3; k++) chs[8 + k][i] = Q(s[k]);
                        Sample(tb, u, v, s); for (int k = 0; k < 3; k++) chs[11 + k][i] = Q(s[k]);
                        Sample(rm, u, v, s); for (int k = 0; k < 2; k++) chs[14 + k][i] = Q(s[k]);
                        Sample(am, u, v, s); for (int k = 0; k < 3; k++) chs[16 + k][i] = Q(s[k]);
                    }
                }
            } else if (mat.StartsWith("Stable")) {
                kind = 1; param = it.Name == "SpriteMane" ? 0 : 1;
                for (int c = 0; c < (param == 0 ? 5 : 4); c++) chs.Add(new byte[n]);
                for (int i = 0; i < n; i++) {
                    Sample(own, it.U[i], it.V[i], s); chs[0][i] = Q(s[0]); chs[1][i] = Q(s[1]); chs[2][i] = Q(s[2]); chs[3][i] = Q(alpha[i]);
                    if (param == 0) { Sample(ma, it.U[i], it.V[i], s); double lv = Math.Round(s[2] / 0.1235); chs[4][i] = (byte)Math.Max(0, Math.Min(255, lv)); }
                }
            } else {
                kind = 0; for (int c = 0; c < 4; c++) chs.Add(new byte[n]);
                for (int i = 0; i < n; i++) { Sample(own, it.U[i], it.V[i], s); chs[0][i] = Q(s[0] * it.Color[0]); chs[1][i] = Q(s[1] * it.Color[1]); chs[2][i] = Q(s[2] * it.Color[2]); chs[3][i] = Q(alpha[i]); }
            }
            bw.Write((byte)kind); bw.Write((byte)param); bw.Write(n);
            var raw = new byte[n * 4]; Buffer.BlockCopy(it.Idx, 0, raw, 0, raw.Length); bw.Write(raw);
            foreach (var c in chs) bw.Write(c);
            Progress += 0.4 / 2 / Math.Max(1, list.Count);
        }
    }

    // ---------------------------------------------------------------- entry
    public static volatile bool Finished; public static volatile string Result;
    public static void StartAsync(string assetsDir, string outPath) {
        Finished = false; Result = null;
        var t = new System.Threading.Thread(() => { Result = Build(assetsDir, outPath); Finished = true; }); t.IsBackground = true; t.Start();
    }
    public static string Build(string assetsDir, string outPath) {
        try {
            AssetsDir = assetsDir; TexCache.Clear(); Guids.Clear(); Progress = 0; Status = "Reading the export";
            MapGuids(Path.Combine(assetsDir, "Sprite"), "*.asset"); MapGuids(Path.Combine(assetsDir, "Material"), "*.mat"); MapGuids(Path.Combine(assetsDir, "Texture2D"), "*.png");
            Progress = 0.08; Status = "Reading the town scene";
            var scenes = Directory.GetFiles(Path.Combine(assetsDir, "Scenes"), "Town.unity", SearchOption.AllDirectories); if (scenes.Length == 0) return "Town.unity was not found in the export";
            var by = LoadScene(scenes[0]);
            string camGo = null; foreach (var kv in by) if (kv.Value.Cls == 1 && Regex.IsMatch(kv.Value.Text, @"m_Name: SnapshotCamera\s*\n")) { camGo = kv.Key; break; }
            if (camGo == null) return "The snapshot camera was not found in the town scene (the game may have changed)";
            var nodes = new Dictionary<string, Node>(); var root = Build(by, TransformOf(by, camGo), null, nodes);
            double ortho = 1.6; foreach (var c in root.Comps) if (c.Key == 20) { var m = Regex.Match(c.Value, @"orthographic size: (\S+)"); if (m.Success) ortho = D(m.Groups[1].Value); }
            double scale = (H / 2.0) / ortho; double camX = root.World[3], camY = root.World[7];
            Node rig = null; foreach (var k in root.Kids) if (k.Name == "DisplayHorse") { rig = k; break; }
            if (rig == null) return "The horse display rig was not found in the town scene (the game may have changed)";
            Progress = 0.12; Status = "Skinning the horse";
            var sprites = new Dictionary<string, Sprite>();
            var adult = BakeSet(by, rig, camX, camY, scale, null, sprites, nodes); Progress = 0.2;
            // foals are the adult rig scaled (0.75, 0.9) about the rig's own root position
            double rx = W / 2.0 + (rig.World[3] - camX) * scale, ry = H / 2.0 - (rig.World[7] - camY) * scale;
            var aff = new[] { 0.75, 0.9, (1 - 0.75) * rx, (1 - 0.9) * ry };
            Status = "Skinning the foal"; var foal = BakeSet(by, rig, camX, camY, scale, aff, sprites, nodes); Progress = 0.28;
            var tmp = outPath + ".tmp"; Directory.CreateDirectory(Path.GetDirectoryName(Path.GetFullPath(outPath)));
            using (var fs = File.Create(tmp)) using (var gz = new GZipStream(fs, CompressionLevel.Optimal)) using (var bw = new BinaryWriter(gz)) {
                bw.Write(Encoding.ASCII.GetBytes("HHP1"));
                var tbx = LoadTex("sc-horseanim-tobiano_subtractive.png", true); var s = new double[4];
                foreach (var p in ManePts) { Sample(tbx, p[0], p[1], s); bw.Write((float)s[0]); bw.Write((float)s[1]); bw.Write((float)s[2]); }
                WriteSet(bw, adult); WriteSet(bw, foal);
            }
            File.Copy(tmp, outPath, true); File.Delete(tmp); TexCache.Clear(); Progress = 1; Status = "Done";
            return null;
        } catch (Exception e) { return e.GetType().Name + ": " + e.Message + " @ " + (e.StackTrace ?? "").Split('\n')[0].Trim(); }
    }
}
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
