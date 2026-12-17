"""Build HorsePngPack.hpk (dev tool, needs the AssetRipper export of the user's own game install).

Format (gzip, little endian):
  'HHP1'
  float32[8*3]  tobiano mask at the 8 mane sample points
  for set in (adult, foal):
    int32 item_count
    per item: byte kind, byte param, int32 npix, int32[npix] pixel index (y*800+x), then per-kind channel arrays
       kind 0 line art : r,g,b,a  (premultiplied by nothing; straight bytes)
       kind 1 mane/tail: r,g,b,a  (+ level byte for param 0 = SpriteMane)
       kind 2 pattern  : alpha(1) v(uint16 = v*65535) shade(1, colorBase/128) lw(4) hm(3) tob(3) roan(2) app(3)
                         param 0 FrontLegBehindColor, 1 BackLegBehindColor, 2 BodyColor, 3 other
       kind 3 muzzle   : alpha(1) shade(1)
       kind 4 hoof     : alpha(1)   param = legw index
Arrays are stored one channel at a time (planar) to compress well.
"""
import sys, os, gzip, struct, json, pickle
import numpy as np
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from hrender import tex, sample, BAKED, FOAL, MANEPTS, HOOFMAP

def q(x): return np.clip(np.round(x * 255), 0, 255).astype(np.uint8)

def build_set(baked):
    out = []
    for bi, it in enumerate(baked):
        n = it['name']
        if n.startswith('ItchySpot') or n == 'SpriteHoofDirt': continue
        cv = it['uvmap']; ys, xs = np.nonzero(cv[..., 3] > 0.01)
        if not len(ys): continue
        if not it['tex'].endswith('.png'): continue
        u = cv[ys, xs, 0]; v = cv[ys, xs, 1]
        s = sample(tex(it['tex'][:-4]), u, v)
        a = s[:, 3] * it['color'][3] * cv[ys, xs, 3]
        idx = (ys * 800 + xs).astype(np.int32)
        mat = it['mat'] or ''
        ch = []
        if mat.startswith('HorsePattern'):
            if n == 'SpriteHoof':
                kind, param = 4, HOOFMAP[bi]; ch = [q(a)]
            elif n == 'SpriteMuzzle':
                kind, param = 3, 0
                sh = sample(tex('sc-horseanim-colorBase'), u, v)[:, 0]
                ch = [q(a), q(sh)]
            else:
                kind = 2; param = {'SpriteFrontLegBehindColor': 0, 'SpriteBackLegBehindColor': 1, 'SpriteBodyColor': 2}.get(n, 3)
                lw = sample(tex('sc-horseanim-legWhites'), u, v); hm = sample(tex('sc-horseanim-headMarkings'), u, v)
                tb = sample(tex('sc-horseanim-tobiano_subtractive'), u, v); rm = sample(tex('sc-horseanim-roan'), u, v); am = sample(tex('sc-horseanim-appaloosa'), u, v)
                sh = sample(tex('sc-horseanim-colorBase'), u, v)[:, 0]
                vv = np.clip(np.round(v * 65535), 0, 65535).astype('<u2')
                ch = [q(a), vv.view(np.uint8).reshape(-1, 2)[:, 0], vv.view(np.uint8).reshape(-1, 2)[:, 1], q(sh)] + [q(lw[:, k]) for k in range(4)] + [q(hm[:, k]) for k in range(3)] + [q(tb[:, k]) for k in range(3)] + [q(rm[:, k]) for k in range(2)] + [q(am[:, k]) for k in range(3)]
        elif mat.startswith('Stable'):
            kind = 1; param = 0 if n == 'SpriteMane' else 1
            ch = [q(s[:, 0]), q(s[:, 1]), q(s[:, 2]), q(a)]
            if param == 0:
                lv = np.round(sample(tex('mane_areas'), u, v)[:, 2] / 0.1235).astype(np.int64)
                ch.append(np.clip(lv, 0, 255).astype(np.uint8))
        else:
            kind, param = 0, 0
            col = it['color']
            ch = [q(s[:, 0] * col[0]), q(s[:, 1] * col[1]), q(s[:, 2] * col[2]), q(a)]
        out.append((kind, param, idx, ch, n))
    return out

def write(path):
    blob = bytearray(b'HHP1')
    tb = tex('sc-horseanim-tobiano_subtractive'); pts = []
    for k in range(1, 9):
        pu, pv = MANEPTS[str(k)]
        pts += list(sample(tb, np.array([pu], np.float32), np.array([pv], np.float32))[0, :3])
    blob += struct.pack('<24f', *pts)
    for baked in (BAKED, FOAL):
        items = build_set(baked); blob += struct.pack('<i', len(items))
        for kind, param, idx, ch, n in items:
            blob += struct.pack('<BBi', kind, param, len(idx)); blob += idx.tobytes()
            for c in ch: blob += np.ascontiguousarray(c).tobytes()
            print('%-26s kind %d param %d px %d' % (n, kind, param, len(idx)))
    with gzip.open(path, 'wb', 9) as f: f.write(blob)
    print('wrote', path, os.path.getsize(path) // 1024, 'KB (raw %d KB)' % (len(blob) // 1024))

if __name__ == '__main__':
    dst = sys.argv[1] if len(sys.argv) > 1 else r'PACK_DIR/HorsePngPack.hpk'
    os.makedirs(os.path.dirname(dst), exist_ok=True); write(dst)
