import pickle, numpy as np, json, os, re
from PIL import Image
from raster import sample, get_tex, H, W
T = 'GAME_EXPORT/Assets/Texture2D/'
BAKED = pickle.load(open(r'WORKDIR/baked.pkl', 'rb'))
_T = {}
def tex(n):
    if n not in _T: _T[n] = np.asarray(Image.open(T + n + '.png').convert('RGBA')).astype(np.float32) / 255
    return _T[n]
def smooth(e0, e1, x):
    t = np.clip((x - e0) / (e1 - e0 + 1e-9), 0, 1); return t * t * (3 - 2 * t)

def over(canvas, rgb, a):
    # canvas premult-free: rgb canvas + alpha
    a = a[..., None]
    canvas[..., :3] = rgb * a + canvas[..., :3] * (1 - a); canvas[..., 3:4] = a + canvas[..., 3:4] * (1 - a)

class Params:
    bodybr = 1.0
    manebr = 0.0
    def __init__(s, body, mane, legw, tob, roan, app, head, dirts=None, rough=None):
        s.body = np.array(body, np.float32); s.mane = np.array(mane, np.float32); s.legw = legw; s.tob = tob; s.roan = roan; s.app = app; s.head = head; s.dirts = dirts; s.rough = rough

# --- shader functions
WHITE = np.array([250, 234, 226], np.float32) / 255
HOOF_DARK = np.array([72, 69, 67], np.float32) / 255
NOSE = np.array([64, 63, 63], np.float32) / 255
import json as _j
MANEPTS = _j.load(open(os.path.join(os.path.dirname(os.path.abspath(__file__)), 'mane_points.json')))
HOOF_LIGHT = np.array([187, 157, 122], np.float32) / 255
LW = None
def _tex(n):
    return tex(n)
def edge(mask, strength, width=0.02):
    # nothing shows below 1 - strength, then the layer fades in over `width`
    if strength <= 0: return np.zeros_like(mask)
    thr = 1 - strength
    return smooth(thr, thr + width, mask)

def shade_horsepattern(P, u, v, name, hoofk=None):
    n = len(u)
    if hoofk is not None:                                  # hoof sprites: light when that leg has a white
        light = P.legw[hoofk] > 0
        return np.broadcast_to(HOOF_LIGHT if light else HOOF_DARK, (n, 3)).copy()
    if name == 'SpriteMuzzle':
        shade = sample(_tex('sc-horseanim-colorBase'), u, v)[:, :3] / 0.50196
        return np.clip(np.broadcast_to(NOSE, (n, 3)) * shade, 0, 1)
    body = np.broadcast_to(P.body, (n, 3)).copy(); mane = P.mane
    t = (1 - smooth(0.27, 0.395, v)) * (1 - 0.5 * float(smooth(-0.03, 0.12, np.array(P.manebr - P.bodybr))))
    col = body * (1 - t[:, None]) + mane * t[:, None]
    if max(P.roan) > 0:
        rm = sample(_tex('sc-horseanim-roan'), u, v)
        f = smooth(1 - P.roan[1], 1 - P.roan[1] + 0.3, rm[:, 1]) if P.roan[1] > 0 else 0 * v
        f = f * (1 - edge(rm[:, 0], P.roan[0], 0.04))      # fine flecks are holes cut out of the wash
        col = col * (1 - 0.31 * f[:, None]) + WHITE * (0.31 * f[:, None])
    lw = sample(_tex('sc-horseanim-legWhites'), u, v)
    w = np.zeros(n, np.float32)
    if name == 'SpriteFrontLegBehindColor': w = edge(lw[:, 2], P.legw[0])
    elif name == 'SpriteBackLegBehindColor': w = edge(lw[:, 1], P.legw[2])
    elif name == 'SpriteBodyColor': w = np.maximum(edge(lw[:, 2], P.legw[1]), edge(lw[:, 1], P.legw[3]))
    # head markings (guess: channel c with strength c)
    hm = sample(_tex('sc-horseanim-headMarkings'), u, v)
    for c in range(3): w = np.maximum(w, edge(hm[:, c], P.head[c], 0.1))
    if max(P.app) > 0:
        am = sample(_tex('sc-horseanim-appaloosa'), u, v)
        blanket = edge(am[:, 1], P.app[1], 0.07)
        spots = edge(am[:, 0], P.app[0], 0.07)
        dots = edge(am[:, 2], P.app[2], 0.22)
        w = np.maximum(w, np.maximum(blanket, dots) * (1 - spots))
    if name in ('SpriteBodyColor',) and max(P.tob) > 0:
        tb = sample(_tex('sc-horseanim-tobiano_subtractive'), u, v)
        patch = np.zeros(n, np.float32)
        for c in range(3): patch = np.maximum(patch, smooth(P.tob[c], P.tob[c] + 0.01, tb[:, c]))
        w = np.maximum(w, 1 - patch)
    col = col * (1 - w[:, None]) + WHITE * w[:, None]
    shade = sample(_tex('sc-horseanim-colorBase'), u, v)[:, :3] / 0.50196
    return np.clip(col * shade, 0, 1)

def hoof_order():
    return [i for i, it in enumerate(BAKED) if it['name'] == 'SpriteHoof']
HOOFMAP = {3: 0, 4: 2, 9: 1, 10: 3}   # baked index -> legw component

FOAL = pickle.load(open(r'WORKDIR/baked_foal.pkl', 'rb'))
HOOFNAME = {'SpriteHoofFrontBehind': 0, 'SpriteHoofBackBehind': 2, 'SpriteHoofFrontInfront': 1, 'SpriteHoofBackInfront': 3}
def render(P, shaders=None, baked=None):
    baked = BAKED if baked is None else baked
    canvas = np.zeros((H, W, 4), np.float32)
    for bi, it in enumerate(baked):
        if it['name'].startswith('ItchySpot'): continue
        cv = it['uvmap']; cov = cv[..., 3] > 0.01
        ys, xs = np.nonzero(cov)
        if not len(ys): continue
        u = cv[ys, xs, 0]; v = cv[ys, xs, 1]
        if it['name'] == 'SpriteHoofDirt' and not getattr(P, 'hoofdirt', False): continue
        tx = tex(it['tex'][:-4]) if it['tex'].endswith('.png') else None
        if tx is None: continue
        s = sample(tx, u, v)
        a = s[:, 3] * it['color'][3]
        if it['mat'] and it['mat'].startswith('HorsePattern'):
            rgb = shade_horsepattern(P, u, v, it['name'], HOOFMAP.get(bi) if it['name'] == 'SpriteHoof' else None)
        elif it['mat'] and it['mat'].startswith('Stable'):
            mc = np.broadcast_to(P.mane, (len(u), 3)).astype(np.float32)
            if it['name'] == 'SpriteMane' and max(P.tob) > 0:
                lv = np.round(sample(_tex('mane_areas'), u, v)[:, 2] / 0.1235).astype(int)
                wl = np.zeros(len(u), np.float32)
                for k, (pu, pv) in MANEPTS.items():
                    tb = sample(_tex('sc-horseanim-tobiano_subtractive'), np.array([pu], np.float32), np.array([pv], np.float32))[0]
                    if not any(tb[c] > P.tob[c] for c in range(3)): wl[lv == int(k)] = 1
                mc = mc * (1 - wl[:, None]) + WHITE * wl[:, None]
            rgb = np.clip(mc * s[:, :3] / 0.50196, 0, 1)
        else:
            rgb = s[:, :3] * np.array(it['color'][:3], np.float32)
        a = a * cv[ys, xs, 3]
        c = canvas[ys, xs]
        c[:, :3] = rgb * a[:, None] + c[:, :3] * (1 - a[:, None]); c[:, 3] = a + c[:, 3] * (1 - a)
        canvas[ys, xs] = c
    return canvas
def save(canvas, path, bg=(200, 200, 200)):
    out = canvas[..., :3] * canvas[..., 3:4] + (np.array(bg) / 255.0) * (1 - canvas[..., 3:4])
    Image.fromarray((np.clip(out, 0, 1) * 255).astype(np.uint8)).save(path)
