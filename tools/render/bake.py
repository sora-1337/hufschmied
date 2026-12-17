import pickle, numpy as np, json, re
from raster import *
GM = json.load(open(r'WORKDIR/guids.json'))
def matname(g):
    if not g: return None
    full = [k for k in GM if k.startswith(g[:8])]
    return GM[full[0]].split('\\')[-1][:-4] if full else g

def bake(rig='1000', aff=None):
    by = load_scene(); nodes = build(by, '990'); cam = (0, -5.03)
    dh = nodes[rig]
    items = []
    def rec(n):
        if not n.active: return
        ri = renderer_info(n)
        if ri and ri['sprite']: items.append((n, ri))
        for c in n.children: rec(c)
    rec(dh)
    items.sort(key=lambda t: -t[0].world[2, 3])
    cache = {}; out = []
    for n, ri in items:
        sp = cache.setdefault(ri['sprite'], parse_sprite(path_of(ri['sprite'])))
        Wd, uv = mesh_world(n, sp, nodes, by); x, y = project(Wd, cam)
        if aff:
            x = aff[0] * x + aff[2]; y = aff[1] * y + aff[3]
            if n.name == 'SpriteTail': x = 583 + (x - 583) * 0.95; y = 171 + (y - 171) * 0.6
        th, tw = get_tex(sp['tex']).shape[:2]
        tex = np.zeros((th, tw, 4), np.float32)
        tex[..., 0] = (np.arange(tw)[None, :] + 0.5) / tw; tex[..., 1] = 1 - (np.arange(th)[:, None] + 0.5) / th; tex[..., 3] = 1
        cv = np.zeros((H, W, 4), np.float32); raster(cv, x, y, uv, sp['idx'].reshape(-1, 3), tex)
        mat = matname(ri['mat']) ; tname = os.path.basename(path_of(sp['tex']))
        out.append(dict(name=n.name, mat=mat, tex=tname, color=ri['color'], z=float(n.world[2, 3]), uvmap=cv, ppu=sp['ppu']))
        print('%-26s z=%.2f mat=%-22s tex=%s' % (n.name, n.world[2, 3], mat, tname))
    return out
if __name__ == '__main__':
    import sys
    rig = sys.argv[1] if len(sys.argv) > 1 else '1000'; dst = sys.argv[2] if len(sys.argv) > 2 else 'baked.pkl'
    aff = (0.75, 0.9, 94.234, 30.9) if len(sys.argv) > 3 and sys.argv[3] == 'foalaff' else None
    out = bake(rig, aff); pickle.dump(out, open(r'WORKDIR/' + dst, 'wb'))
