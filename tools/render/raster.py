import numpy as np, re, os
from PIL import Image
from scene import *

W, H = 800, 600
TEXC = {}
def get_tex(guid):
    if guid not in TEXC:
        p = path_of(guid); TEXC[guid] = np.asarray(Image.open(p).convert('RGBA')).astype(np.float32) / 255 if p else None
    return TEXC[guid]

def sample(tex, u, v):
    h, w = tex.shape[:2]
    x = u * w - 0.5; y = (1 - v) * h - 0.5
    x0 = np.floor(x).astype(int); y0 = np.floor(y).astype(int); fx = (x - x0)[:, None]; fy = (y - y0)[:, None]
    def g(xx, yy): return tex[np.clip(yy, 0, h - 1), np.clip(xx, 0, w - 1)]
    return (g(x0, y0) * (1 - fx) * (1 - fy) + g(x0 + 1, y0) * fx * (1 - fy) + g(x0, y0 + 1) * (1 - fx) * fy + g(x0 + 1, y0 + 1) * fx * fy)

def inv(m): return np.linalg.inv(m)

def node_by_name_path(root):
    return {n.id: n for n in walk_nodes(root)}
def walk_nodes(n):
    yield n
    for c in n.children: yield from walk_nodes(c)

def renderer_info(n):
    for cl, d, cid in n.comps:
        if cl == 212:
            sp = re.search(r'm_Sprite: \{fileID: \d+, guid: (\w+)', d)
            mat = re.search(r'm_Materials:\n\s+- \{fileID: (\d+), guid: (\w+)', d)
            return dict(sprite=sp.group(1) if sp else None, mat=(mat.group(2) if mat else None), flipx=re.search(r'm_FlipX: (\d)', d).group(1) == '1', flipy=re.search(r'm_FlipY: (\d)', d).group(1) == '1',
                        color=vec(re.search(r'm_Color: (.*)', d).group(1)), order=int(re.search(r'm_SortingOrder: (-?\d+)', d).group(1)), layer=int(re.search(r'm_SortingLayerID: (-?\d+)', d).group(1)))
    return None

def skin_info(n, by):
    for cl, d, cid in n.comps:
        if cl == 114 and 'm_BoneTransforms' in d:
            bt = re.findall(r'- \{fileID: (\d+)\}', d.split('m_BoneTransforms:')[1].split('m_')[0] if False else d.split('m_BoneTransforms:')[1].split('\n  m_')[0])
            return bt
    return None

def mesh_world(n, sp, nodes, by):
    pos, uv, wts, idx = sprite_mesh(sp)
    P = np.c_[pos[:, :3], np.ones(len(pos))]
    tex = get_tex(sp['tex']); th, tw = tex.shape[:2]; rx, ry, rw, rh = sp['rect']
    tx = rx + sp['pivot'][0] * rw + pos[:, 0] * sp['ppu']; ty = ry + sp['pivot'][1] * rh + pos[:, 1] * sp['ppu']
    uv = np.c_[tx / tw, ty / th]
    bt = skin_info(n, by)
    L2W = n.world
    if bt and wts is not None and len(sp['bind']):
        W2L = inv(L2W)
        M = [W2L @ nodes[b].world @ sp['bind'][i] for i, b in enumerate(bt)]
        out = np.zeros_like(P)
        for v in range(len(P)):
            acc = np.zeros(4)
            for k in range(4):
                w = wts[v, k]
                if w > 0: acc += w * (M[int(idx[v, k])] @ P[v])
            out[v] = acc
        P = out
    Wd = (L2W @ P.T).T
    return Wd[:, :3], uv

def project(Wd, cam):
    s = 300 / 1.6
    x = W / 2 + (Wd[:, 0] - cam[0]) * s; y = H / 2 - (Wd[:, 1] - cam[1]) * s
    return x, y

def raster(canvas, x, y, uv, tris, tex, tint=(1, 1, 1, 1), shader=None):
    for a, b, c in tris:
        xs = x[[a, b, c]]; ys = y[[a, b, c]]
        x0 = max(int(np.floor(xs.min())), 0); x1 = min(int(np.ceil(xs.max())), W - 1); y0 = max(int(np.floor(ys.min())), 0); y1 = min(int(np.ceil(ys.max())), H - 1)
        if x1 < x0 or y1 < y0: continue
        gx, gy = np.meshgrid(np.arange(x0, x1 + 1) + 0.5, np.arange(y0, y1 + 1) + 0.5)
        d = (ys[1] - ys[2]) * (xs[0] - xs[2]) + (xs[2] - xs[1]) * (ys[0] - ys[2])
        if abs(d) < 1e-9: continue
        l0 = ((ys[1] - ys[2]) * (gx - xs[2]) + (xs[2] - xs[1]) * (gy - ys[2])) / d
        l1 = ((ys[2] - ys[0]) * (gx - xs[2]) + (xs[0] - xs[2]) * (gy - ys[2])) / d
        l2 = 1 - l0 - l1
        m = (l0 >= -1e-4) & (l1 >= -1e-4) & (l2 >= -1e-4)
        if not m.any(): continue
        u = (l0 * uv[a, 0] + l1 * uv[b, 0] + l2 * uv[c, 0])[m]; v = (l0 * uv[a, 1] + l1 * uv[b, 1] + l2 * uv[c, 1])[m]
        col = sample(tex, u, v) * np.array(tint, np.float32)
        yy, xx = np.nonzero(m); yy = yy + y0; xx = xx + x0
        al = col[:, 3:4]
        canvas[yy, xx, :3] = col[:, :3] * al + canvas[yy, xx, :3] * (1 - al)
        canvas[yy, xx, 3:4] = al + canvas[yy, xx, 3:4] * (1 - al)

def render(only=None, skip=()):
    by = load_scene(); nodes = build(by, '990'); cam = (0, -5.03)
    root = nodes['990']; dh = [n for n in nodes.values() if n.name == 'DisplayHorse'][0]
    items = []
    def rec(n):
        if not n.active: return
        ri = renderer_info(n)
        if ri and ri['sprite'] and n.name not in skip and (only is None or n.name in only): items.append((n, ri))
        for c in n.children: rec(c)
    rec(dh)
    items.sort(key=lambda t: (-t[0].world[2, 3]))
    canvas = np.zeros((H, W, 4), np.float32)
    cache = {}
    for n, ri in items:
        sp = cache.setdefault(ri['sprite'], parse_sprite(path_of(ri['sprite'])))
        Wd, uv = mesh_world(n, sp, nodes, by)
        x, y = project(Wd, cam)
        tex = get_tex(sp['tex'])
        idx = sp['idx'].reshape(-1, 3)
        raster(canvas, x, y, uv, idx, tex, ri['color'])
    return canvas, items

if __name__ == '__main__':
    c, items = render()
    bg = np.ones((H, W, 3), np.float32) * 0.78
    out = c[..., :3] + bg * (1 - c[..., 3:4])
    Image.fromarray((np.clip(out, 0, 1) * 255).astype(np.uint8)).save(r'WORKDIR/render0.png')
    print(len(items), 'sprites')

def uvmaps(names):
    """returns dict name -> HxWx3 (u,v,cover) for each requested sprite node name (first match order of drawing)"""
    by = load_scene(); nodes = build(by, '990'); cam = (0, -5.03)
    dh = [n for n in nodes.values() if n.name == 'DisplayHorse'][0]
    out = {}
    cache = {}
    for n in walk_nodes(dh):
        if not n.active or n.name not in names: continue
        ri = renderer_info(n)
        if not ri: continue
        sp = cache.setdefault(ri['sprite'], parse_sprite(path_of(ri['sprite'])))
        Wd, uv = mesh_world(n, sp, nodes, by); x, y = project(Wd, cam)
        th, tw = get_tex(sp['tex']).shape[:2]
        tex = np.zeros((th, tw, 4), np.float32)
        tex[..., 0] = (np.arange(tw)[None, :] + 0.5) / tw; tex[..., 1] = 1 - (np.arange(th)[:, None] + 0.5) / th; tex[..., 3] = 1
        cv = np.zeros((H, W, 4), np.float32)
        raster(cv, x, y, uv, sp['idx'].reshape(-1, 3), tex)
        key = n.name; i = 1
        while key in out: i += 1; key = '%s#%d' % (n.name, i)
        out[key] = cv
    return out
