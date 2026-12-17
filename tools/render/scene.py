"""Parse Town.unity DisplayHorse rig + sprite assets (read-only)."""
import re, json, struct, numpy as np, os
A = r'GAME_EXPORT/Assets/'
GUID = json.load(open(r'WORKDIR/guids.json'))

def load_scene(path=A + 'Scenes/InTown/Town.unity'):
    t = open(path, encoding='utf-8').read()
    docs = re.split(r'\n(?=--- !u!)', t); by = {}
    for d in docs:
        m = re.match(r'--- !u!(\d+) &(\d+)', d)
        if m: by[m.group(2)] = (int(m.group(1)), d)
    return by

def vec(s):
    return [float(x) for x in re.findall(r'[-+]?\d*\.?\d+(?:[eE][-+]?\d+)?', s)]

def quat_mat(q):
    x, y, z, w = q
    return np.array([[1-2*(y*y+z*z), 2*(x*y-z*w), 2*(x*z+y*w)], [2*(x*y+z*w), 1-2*(x*x+z*z), 2*(y*z-x*w)], [2*(x*z-y*w), 2*(y*z+x*w), 1-2*(x*x+y*y)]])

class Node: pass

def build(by, root_tr):
    nodes = {}
    def rec(tr, parent):
        d = by[tr][1]; n = Node(); n.id = tr; n.parent = parent
        go = re.search(r'm_GameObject: \{fileID: (\d+)', d).group(1); n.go = go
        gd = by[go][1]; n.name = re.search(r'm_Name: (.*)', gd).group(1)
        n.active = re.search(r'm_IsActive: (\d)', gd).group(1) == '1'
        p = vec(re.search(r'm_LocalPosition: (.*)', d).group(1)); r = vec(re.search(r'm_LocalRotation: (.*)', d).group(1)); s = vec(re.search(r'm_LocalScale: (.*)', d).group(1))
        L = np.eye(4); L[:3, :3] = quat_mat(r) @ np.diag(s); L[:3, 3] = p
        n.local = L; n.world = (parent.world @ L) if parent else L
        n.comps = [(by[c][0], by[c][1], c) for c in re.findall(r'component: \{fileID: (\d+)\}', gd)]
        n.children = []
        nodes[tr] = n
        if parent: parent.children.append(n)
        for ch in re.findall(r'- \{fileID: (\d+)\}', d.split('m_Children:')[1].split('m_Father')[0]): rec(ch, n)
        return n
    rec(root_tr, None)
    return nodes

def path_of(guid):
    return A + GUID[guid].replace('\\', '/') if guid in GUID else None

def parse_sprite(path):
    t = open(path, encoding='utf-8').read()
    sp = {}
    sp['ppu'] = float(re.search(r'm_PixelsToUnits: (\S+)', t).group(1))
    tex = re.search(r'texture: \{fileID: \d+, guid: (\w+)', t).group(1); sp['tex'] = tex
    sp['rect'] = [float(re.search(r'\n    %s: (\S+)' % k, t.split('m_Rect:')[1]).group(1)) for k in ('x', 'y', 'width', 'height')]
    sp['pivot'] = vec(re.search(r'm_Pivot: (.*)', t).group(1))
    sp['offset'] = vec(re.search(r'm_Offset: (.*)', t).group(1))
    ib = bytes.fromhex(re.search(r'm_IndexBuffer: (\w+)', t).group(1)); sp['idx'] = np.frombuffer(ib, dtype='<u2').astype(int)
    vd = t.split('m_VertexData:')[1]
    vc = int(re.search(r'm_VertexCount: (\d+)', vd).group(1))
    chans = re.findall(r'- stream: (\d+)\n\s+offset: (\d+)\n\s+format: (\d+)\n\s+dimension: (\d+)', vd)
    data = bytes.fromhex(re.search(r'_typelessdata: (\w+)', vd).group(1))
    sp['vc'] = vc; sp['chans'] = [tuple(map(int, c)) for c in chans]; sp['data'] = data
    # bindposes
    bp = re.findall(r'm_Bindpose:\n((?:    - e00.*\n(?:      .*\n)*)+)', t)
    mats = []
    if bp:
        for blk in re.split(r'    - ', bp[0])[1:]:
            vals = dict((k, float(v)) for k, v in re.findall(r'(e\d\d): (\S+)', blk))
            mats.append(np.array([[vals['e%d%d' % (r, c)] for c in range(4)] for r in range(4)]))
    sp['bind'] = mats
    sp['bones'] = re.findall(r'  - name: (\S+)\n    guid', t)
    return sp

def sprite_mesh(sp):
    # streams: compute stride per stream from channel list
    vc = sp['vc']; ch = sp['chans']; data = sp['data']
    fmt_size = {0: 4, 1: 2, 2: 1, 3: 1, 4: 1, 5: 1, 6: 1, 7: 1, 8: 2, 9: 2, 10: 4, 11: 4}
    streams = {}
    for i, (s, off, f, dim) in enumerate(ch):
        if dim: streams.setdefault(s, []).append((off, f, dim))
    strides = {s: max(o + fmt_size[f] * d for o, f, d in v) for s, v in streams.items()}
    base = {}; cur = 0
    for s in sorted(strides): base[s] = cur; cur += (strides[s] * vc + 15) // 16 * 16
    def get(i):
        s, off, f, dim = ch[i]
        if not dim: return None
        out = np.zeros((vc, dim))
        for v in range(vc):
            o = base[s] + v * strides[s] + off
            if f == 0: out[v] = struct.unpack_from('<%df' % dim, data, o)
            elif f == 10: out[v] = struct.unpack_from('<%dI' % dim, data, o)
        return out
    return get(0), get(4), get(12), get(13)
