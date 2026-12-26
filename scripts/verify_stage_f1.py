"""Independent Python interpreter for frozen Stage F1 Scene programs and verifier of a run.

It parses the F1 program JSON written to disk (record["f1"]["program"]), extracts objects from the INPUT grid
with its own code (four background views, 4- or 8-connected single-colour components), evaluates predicates,
sets, unique selectors, integers, colours, parts, its OWN minimal-AST induction for node references (the same
declared universe: leaf | cover by maximal rectangles/diagonals | Diff(Rect bbox, complement) | Kronecker Mul |
components, at most 4 leaves, masks <= 300 cells), Union / Diff / Mul over frames, positions and the Paint
semantics, and renders pixel by pixel.  No Haskell grid, witness or observed value is reused; training /
heldout targets are read only by the final comparison (heldout: after the prediction is made).
"""
import argparse
import copy
import json
import sys
from collections import Counter
from functools import lru_cache
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from verify_stage_e5 import view_background  # noqa: E402

FORBIDDEN = ('"target":', '"output":', '"observed":', '"test":', '"case_index":', '"training":', '"heldout":')
MAX_LEAVES, MAX_CELLS = 4, 300


class F1Error(Exception):
    pass


def read(p):
    return json.loads(Path(p).read_text(encoding='utf-8-sig'))


# ---------------------------------------------------------------- views

def components(grid, bg, conn8):
    h, w = len(grid), len(grid[0])
    seen, objs = set(), []
    steps = [(1, 0), (-1, 0), (0, 1), (0, -1)] + ([(1, 1), (1, -1), (-1, 1), (-1, -1)] if conn8 else [])
    for y in range(h):
        for x in range(w):
            if (x, y) in seen or grid[y][x] == bg:
                continue
            c = grid[y][x]
            stack, cells = [(x, y)], set()
            while stack:
                px, py = stack.pop()
                if (px, py) in seen or not (0 <= px < w and 0 <= py < h) or grid[py][px] != c:
                    continue
                seen.add((px, py)); cells.add((px, py))
                stack.extend([(px + dx, py + dy) for dx, dy in steps])
            objs.append(make_obj(c, cells))
    return objs


def make_obj(c, cells):
    xs = [p[0] for p in cells]; ys = [p[1] for p in cells]
    return {'colour': c, 'x0': min(xs), 'y0': min(ys), 'x1': max(xs), 'y1': max(ys), 'area': len(cells), 'cells': frozenset(cells)}


def scene(grid, view, reverse=False):
    vt = view['view']
    bg = view_background(grid, vt)
    if bg is None:
        raise F1Error('ViewError ' + vt)
    objs = components(grid, bg, view['connectivity'] == 'Mono8')
    if reverse:
        objs = objs[::-1]
    return objs, (None if bg == -1 else bg)


# ---------------------------------------------------------------- predicates (F0 + frequency predicates)

def comps4(cells):
    cells, out = set(cells), []
    while cells:
        p = next(iter(cells)); stack, comp = [p], set()
        while stack:
            q = stack.pop()
            if q in comp or q not in cells:
                continue
            comp.add(q); x, y = q
            stack.extend([(x + 1, y), (x - 1, y), (x, y + 1), (x, y - 1)])
        out.append(frozenset(comp)); cells -= comp
    return out


def box_of(o):
    return {(x, y) for x in range(o['x0'], o['x1'] + 1) for y in range(o['y0'], o['y1'] + 1)}


def pred(p, o, objs, canvas):
    k = p['kind']; w, h = canvas
    touches = o['x0'] == 0 or o['y0'] == 0 or o['x1'] == w - 1 or o['y1'] == h - 1
    if k == 'IsHollow':
        empty = box_of(o) - o['cells']
        return any(not any(x in (o['x0'], o['x1']) or y in (o['y0'], o['y1']) for x, y in c) for c in comps4(empty))
    if k == 'IsHollowRectangle':
        empty = box_of(o) - o['cells']
        if not empty:
            return False
        ex = [p_[0] for p_ in empty]; ey = [p_[1] for p_ in empty]
        a, c, b, d = min(ex), max(ex), min(ey), max(ey)
        return a > o['x0'] and b > o['y0'] and c < o['x1'] and d < o['y1'] and len(empty) == (c - a + 1) * (d - b + 1)
    if k == 'IsSolidRectangle':
        return len(o['cells']) == len(box_of(o))
    if k == 'ColourIs':
        return o['colour'] == p['colour']
    if k == 'ColourIsNot':
        return o['colour'] != p['colour']
    if k == 'TouchesCanvasBorder':
        return touches
    if k == 'NotTouchesCanvasBorder':
        return not touches
    if k == 'And':
        return pred(p['left'], o, objs, canvas) and pred(p['right'], o, objs, canvas)
    if k in ('IsModalColour', 'IsRarestColour'):
        cnt = Counter()
        for q in objs:
            cnt[q['colour']] += q['area']
        ext = max(cnt.values()) if k == 'IsModalColour' else min(cnt.values())
        winners = [c for c, n in cnt.items() if n == ext]
        return len(winners) == 1 and o['colour'] == winners[0]
    if k == 'All':
        return True
    raise F1Error('unknown predicate ' + k)


# ---------------------------------------------------------------- shape induction (own implementation of the universe)

def norm(cells):
    if not cells:
        return frozenset()
    x0 = min(p[0] for p in cells); y0 = min(p[1] for p in cells)
    return frozenset((x - x0, y - y0) for x, y in cells)


def dims(cells):
    if not cells:
        return (0, 0)
    xs = [p[0] for p in cells]; ys = [p[1] for p in cells]
    return (max(xs) - min(xs) + 1, max(ys) - min(ys) + 1)


def max_rects(m):
    w, h = dims(m)
    out = []
    for y0 in range(h):
        cols = set(range(w))
        for y1 in range(y0, h):
            cols = {x for x in cols if (x, y1) in m}
            if not cols:
                break
            xs = sorted(cols); runs, start = [], xs[0]
            for a, b in zip(xs, xs[1:] + [None]):
                if b != a + 1:
                    runs.append((start, a)); start = b
            for x0, x1 in runs:
                up = y0 > 0 and all((x, y0 - 1) in m for x in range(x0, x1 + 1))
                down = y1 < h - 1 and all((x, y1 + 1) in m for x in range(x0, x1 + 1))
                if not up and not down:
                    out.append(frozenset((x, y) for x in range(x0, x1 + 1) for y in range(y0, y1 + 1)))
    return out


def max_diags(m):
    out = []
    for (x, y) in m:
        if (x - 1, y - 1) not in m:
            n = 0
            while (x + n, y + n) in m:
                n += 1
            if n >= 2:
                out.append(frozenset((x + i, y + i) for i in range(n)))
        if (x + 1, y - 1) not in m:
            n = 0
            while (x - n, y + n) in m:
                n += 1
            if n >= 2:
                out.append(frozenset((x - i, y + i) for i in range(n)))
    return out


def is_diag(m):
    w, h = dims(m)
    n = len(m)
    return w == h == n and n >= 2 and (m == frozenset((i, i) for i in range(n)) or m == frozenset((n - 1 - i, i) for i in range(n)))


def factorizations(m):
    w, h = dims(m)
    out = []
    if w * h <= 1:
        return out
    for wb in [d for d in range(1, w + 1) if w % d == 0]:
        for hb in [d for d in range(1, h + 1) if h % d == 0]:
            wa, ha = w // wb, h // hb
            if (wa, ha) == (1, 1) or (wb, hb) == (1, 1):
                continue
            blocks = {}
            for i in range(wa):
                for j in range(ha):
                    blocks[(i, j)] = frozenset((u, v) for u in range(wb) for v in range(hb) if (i * wb + u, j * hb + v) in m)
            ne = [b for b in blocks.values() if b]
            if not ne or any(b != ne[0] for b in ne) or dims(ne[0]) != (wb, hb):
                continue
            out.append((frozenset(ij for ij, b in blocks.items() if b), ne[0]))
    return out


def min_cover(m, bound, diag):
    pieces = max_rects(m) + (max_diags(m) if diag else [])
    best = []

    def dfs(unc, chosen, d):
        if not unc:
            best.append(frozenset(chosen)); return
        if d == 0:
            return
        p = min(unc)
        for i, pc in enumerate(pieces):
            if p in pc and i not in chosen:
                dfs(unc - pc, chosen | {i}, d - 1)
    for d in range(2, bound + 1):
        dfs(set(m), frozenset(), d)
        if best:
            return d, [[pieces[i] for i in c] for c in set(best)]
    return None, []


@lru_cache(maxsize=None)
def cost(m, diag, mul, k=MAX_LEAVES):
    """minimum leaves of the normalised mask m if it is <= k (the leaf bound is passed down, as in the
    Haskell branch and bound; complement chains terminate because every Diff spends one leaf), else None"""
    if k < 1:
        return None
    w, h = dims(m)
    if len(m) == w * h:
        return 1
    if diag and is_diag(m):
        return 1
    if k < 2:
        return None
    cands = []
    comp = frozenset((x, y) for x in range(w) for y in range(h)) - m
    if comp:
        c = cost(norm(comp), diag, mul, k - 1)
        if c is not None:
            cands.append(1 + c)
    if mul:
        for a, b in factorizations(m):
            ca = cost(a, diag, mul, k - 1)
            if ca is not None:
                cb = cost(b, diag, mul, k - ca)
                if cb is not None:
                    cands.append(ca + cb)
    cs = comps4(m)
    if 2 <= len(cs) <= k:
        sub = [cost(norm(c), diag, mul, k - len(cs) + 1) for c in cs]
        if all(x is not None for x in sub) and sum(sub) <= k:
            cands.append(sum(sub))
    bound = min([k] + cands)
    cov, _ = min_cover(m, bound, diag)
    if cov is not None:
        cands.append(cov)
    cands = [c for c in cands if c <= k]
    return min(cands) if cands else None


def node_value(kind, obj_cells, diag, mul, on_demand, policy=None):
    m = norm(obj_cells); w, h = dims(m)
    if policy is not None:
        if policy == 'BBoxDifference':
            if kind not in ('Subtrahend', 'Minuend'):
                raise F1Error('InterpretationNodeMismatch')
            box = frozenset((x, y) for x in range(w) for y in range(h))
            comp = box - m
            if not comp or cost(norm(comp), diag, mul, MAX_LEAVES) is None:
                raise F1Error('InterpretationAboveBudget')
            return w, h, comp if kind == 'Subtrahend' else box
        if policy not in ('SmallestLeftFactor', 'LargestLeftFactor'):
            raise F1Error('UnknownInterpretationPolicy')
        if kind not in ('LeftFactor', 'RightFactor') or not mul:
            raise F1Error('InterpretationNodeMismatch')
        fs = sorted(factorizations(m), key=lambda ab: (dims(ab[0])[0] * dims(ab[0])[1], *dims(ab[0])))
        if not fs:
            raise F1Error('NoMulInterpretation')
        a, b = fs[0 if policy == 'SmallestLeftFactor' else -1]
        if cost(a, diag, mul) is None or cost(b, diag, mul) is None:
            raise F1Error('InterpretationAboveBudget')
        part = a if kind == 'LeftFactor' else b
        return dims(part) + (part,)
    if len(m) > MAX_CELLS:
        raise F1Error('node: TooLarge')
    c = cost(m, diag, mul)
    box = frozenset((x, y) for x in range(w) for y in range(h))
    comp = box - m
    vals = set()
    if c is not None:
        if kind in ('Subtrahend', 'Minuend') and comp:
            cc = cost(norm(comp), diag, mul, MAX_LEAVES - 1)
            if cc is not None and 1 + cc == c:
                vals.add((w, h, comp if kind == 'Subtrahend' else box))
        if kind in ('LeftFactor', 'RightFactor') and mul:
            for a, b in factorizations(m):
                ca = cost(a, diag, mul, MAX_LEAVES - 1)
                cb = cost(b, diag, mul, MAX_LEAVES - ca) if ca is not None else None
                if ca is not None and cb is not None and ca + cb == c:
                    f = a if kind == 'LeftFactor' else b
                    vals.add(dims(f) + (f,))
        if kind == 'UnionOverlap' and c == 2:
            _, covers = min_cover(m, 2, diag)
            for cov in covers:
                if len(cov) == 2:
                    inter = cov[0] & cov[1]
                    if inter:
                        vals.add((w, h, inter))
    if len(vals) == 1:
        return next(iter(vals))
    if len(vals) > 1:
        raise F1Error('node: AmbiguousNode')
    if not on_demand:
        raise F1Error('node: NodeUnavailable')
    if kind in ('Subtrahend', 'Minuend'):
        if not comp or cost(norm(comp), diag, mul, MAX_LEAVES) is None:
            raise F1Error('node: no Diff interpretation')
        return (w, h, comp if kind == 'Subtrahend' else box)
    if kind in ('LeftFactor', 'RightFactor'):
        fs = factorizations(m) if mul else []
        if len(fs) != 1:
            raise F1Error('node: no unique factorisation')
        a, b = fs[0]
        if cost(a, diag, mul) is None or cost(b, diag, mul) is None:
            raise F1Error('node: factor above budget')
        f = a if kind == 'LeftFactor' else b
        return dims(f) + (f,)
    raise F1Error('node: no interpretation')


# ---------------------------------------------------------------- interpreter

class Env:
    def __init__(self, grid, reverse=False):
        self.grid, self.reverse, self.cache = grid, reverse, {}
        self.canvas = (len(grid[0]), len(grid))

    def scene(self, view):
        key = (view['view'], view['connectivity'])
        if key not in self.cache:
            try:
                self.cache[key] = scene(self.grid, view, self.reverse)
            except F1Error as e:
                self.cache[key] = e
        r = self.cache[key]
        if isinstance(r, F1Error):
            raise r
        return r


def ev_set(env, s):
    if s['kind'] == 'Objects':
        objs, _ = env.scene(s['view'])
        return s['view'], objs, objs
    view, objs_all, objs = ev_set(env, s['set'])
    return view, objs_all, [o for o in objs if pred(s['predicate'], o, objs_all, env.canvas)]


def ev_obj(env, b, o):
    if o['kind'] == 'Related':
        view, anchor = ev_obj(env, b, o['anchor'])
        objects, _ = env.scene(view)
        role = o['role']
        def overlap(a, z, c, d):
            return max(a, c) <= min(z, d)
        def matches(q):
            if q['cells'] == anchor['cells']:
                return False
            same = q['colour'] == anchor['colour']
            vertical = overlap(q['y0'], q['y1'], anchor['y0'], anchor['y1'])
            horizontal = overlap(q['x0'], q['x1'], anchor['x0'], anchor['x1'])
            if role == 'RightMate': return same and q['x0'] > anchor['x1'] and vertical
            if role == 'LeftMate': return same and q['x1'] < anchor['x0'] and vertical
            if role == 'AboveMate': return same and q['y1'] < anchor['y0'] and horizontal
            if role == 'BelowMate': return same and q['y0'] > anchor['y1'] and horizontal
            if role == 'SmallestContainer':
                return (q['x0'] <= anchor['x0'] and q['y0'] <= anchor['y0'] and
                        q['x1'] >= anchor['x1'] and q['y1'] >= anchor['y1'] and
                        tuple(q[k] for k in ('x0','y0','x1','y1')) != tuple(anchor[k] for k in ('x0','y0','x1','y1')))
            raise F1Error('Unknown relation role')
        candidates = [q for q in objects if matches(q)]
        if role == 'SmallestContainer' and candidates:
            area = lambda q: (q['x1']-q['x0']+1)*(q['y1']-q['y0']+1)
            minimum = min(map(area, candidates))
            candidates = [q for q in candidates if area(q) == minimum]
        if len(candidates) != 1:
            raise F1Error('Related cardinality')
        return view, candidates[0]
    if o['kind'] == 'Var':
        if b is None:
            raise F1Error('ScopeError')
        return b
    view, _, objs = ev_set(env, o['set'])
    sel = o['selector']
    if sel == 'TheOnly':
        if len(objs) != 1:
            raise F1Error('SelectionError TheOnly')
        return view, objs[0]
    key = (lambda q: -q['area']) if sel == 'LargestArea' else (lambda q: q['area'])
    if not objs:
        raise F1Error('SelectionError empty')
    ss = sorted(objs, key=key)
    if len(ss) > 1 and key(ss[0]) == key(ss[1]):
        raise F1Error('SelectionError tie')
    return view, ss[0]


def ev_int(env, b, i):
    k = i['kind']
    if k == 'Lit':
        return i['value']
    if k == 'Count':
        return len(ev_set(env, i['set'])[2])
    if k == 'NumColours':
        return len({o['colour'] for o in ev_set(env, i['set'])[2]})
    if k == 'Neg':
        return -ev_int(env, b, i['value'])
    _, o = ev_obj(env, b, i['object'])
    return o['x1'] - o['x0'] + 1 if k == 'Width' else o['y1'] - o['y0'] + 1


def ev_col(env, b, c):
    if c['kind'] == 'Lit':
        return c['value']
    if c['kind'] == 'ColourOf':
        return ev_obj(env, b, c['object'])[1]['colour']
    _, bg = env.scene(c['view'])
    if bg is None:
        raise F1Error('ViewBg undefined')
    return bg


def part_rect(grid, axis, n, i):
    h, w = len(grid), len(grid[0])
    ln = w if axis == 'X' else h

    def place(s, p):
        return (s, 0, p, h) if axis == 'X' else (0, s, w, p)
    if ln % n == 0:
        return place(i * (ln // n), ln // n)
    if (ln - (n - 1)) % n == 0 and ln > n - 1:
        p = (ln - (n - 1)) // n
        for k in range(1, n):
            s = k * (p + 1) - 1
            line = [grid[y][s] for y in range(h)] if axis == 'X' else [grid[s][x] for x in range(w)]
            if len(set(line)) != 1:
                raise F1Error('Part separator not uniform')
        return place(i * (p + 1), p)
    raise F1Error('Part not divisible')


# The eight symmetries of the square acting on a cell of a w x h frame (independent of the
# Haskell table; a quarter turn or a transposition yields an h x w frame).
D4_POINT = {
    'FlipX': lambda w, h, x, y: (w - 1 - x, y),
    'FlipY': lambda w, h, x, y: (x, h - 1 - y),
    'Rot180': lambda w, h, x, y: (w - 1 - x, h - 1 - y),
    'Transpose': lambda w, h, x, y: (y, x),
    'Rot90': lambda w, h, x, y: (h - 1 - y, x),
    'Rot270': lambda w, h, x, y: (y, w - 1 - x),
    'AntiTranspose': lambda w, h, x, y: (h - 1 - y, w - 1 - x),
}
D4_SWAPS = {'Transpose', 'Rot90', 'Rot270', 'AntiTranspose'}


def ev_shape(env, b, s):
    op = s['op']; cw, ch = env.canvas
    if op == 'ObjMask':
        _, o = ev_obj(env, b, s['object'])
        return (o['x1'] - o['x0'] + 1, o['y1'] - o['y0'] + 1, frozenset((x - o['x0'], y - o['y0']) for x, y in o['cells']))
    if op == 'InCanvas':
        return (cw, ch, ev_obj(env, b, s['object'])[1]['cells'])
    if op == 'SetMask':
        return (cw, ch, frozenset().union(*[o['cells'] for o in ev_set(env, s['set'])[2]]))
    if op == 'PartMask':
        objs = ev_set(env, s['set'])[2]
        px, py, pw, ph = part_rect(env.grid, s['axis'], s['parts'], s['index'])
        cells = frozenset((x - px, y - py) for o in objs for x, y in o['cells'] if px <= x < px + pw and py <= y < py + ph)
        return (pw, ph, cells)
    if op == 'Node':
        view, o = ev_obj(env, b, s['object'])
        return node_value(s['node'], o['cells'], view['connectivity'] == 'Mono8', s['mul_forms'], s['on_demand'], s.get('interpretation_policy'))
    if op == 'Rect':
        a, c = ev_int(env, b, s['w']), ev_int(env, b, s['h'])
        if not (1 <= a <= 30 and 1 <= c <= 30):
            raise F1Error('Rect size')
        return (a, c, frozenset((x, y) for x in range(a) for y in range(c)))
    if op == 'Diag':
        n = ev_int(env, b, s['n'])
        if not 2 <= n <= 30:
            raise F1Error('Diag size')
        return (n, n, frozenset((i, i) if s['dir'] == 'DownRight' else (n - 1 - i, i) for i in range(n)))
    if op == 'FrameOf':
        w, h, _ = ev_shape(env, b, s['shape'])
        return (w, h, frozenset((x, y) for x in range(w) for y in range(h)))
    if op in ('RowBand', 'ColBand'):
        _, o = ev_obj(env, b, s['object'])
        if op == 'RowBand':
            return (cw, ch, frozenset((x, y) for x in range(cw) for y in range(o['y0'], o['y1'] + 1)))
        return (cw, ch, frozenset((x, y) for x in range(o['x0'], o['x1'] + 1) for y in range(ch)))
    if op == 'Transform':
        w, h, cells = ev_shape(env, b, s['shape'])
        point = D4_POINT.get(s['element'])
        if point is None:
            raise F1Error('unknown D4 element ' + str(s['element']))
        swaps = s['element'] in D4_SWAPS
        return ((h, w) if swaps else (w, h)) + (frozenset(point(w, h, x, y) for x, y in cells),)
    if op == 'Translate':
        w, h, cells = ev_shape(env, b, s['shape'])
        dx, dy = ev_int(env, b, s['dx']), ev_int(env, b, s['dy'])
        moved = frozenset((x + dx, y + dy) for x, y in cells)
        if any(not (0 <= x < w and 0 <= y < h) for x, y in moved):
            raise F1Error('TranslateOutsideFrame')
        return (w, h, moved)
    l, r = ev_shape(env, b, s['left']), ev_shape(env, b, s['right'])
    if op in ('Union', 'Diff', 'Intersect'):
        if l[:2] != r[:2]:
            raise F1Error('FrameMismatch')
        return (l[0], l[1], l[2] | r[2] if op == 'Union' else l[2] - r[2] if op == 'Diff' else l[2] & r[2])
    if op == 'Concat':
        if s['axis'] == 'X':
            if l[1] != r[1]:
                raise F1Error('FrameMismatch')
            if l[0] + r[0] > 30:
                raise F1Error('Concat frame')
            return (l[0] + r[0], l[1], l[2] | frozenset((x + l[0], y) for x, y in r[2]))
        if l[0] != r[0]:
            raise F1Error('FrameMismatch')
        if l[1] + r[1] > 30:
            raise F1Error('Concat frame')
        return (l[0], l[1] + r[1], l[2] | frozenset((x, y + l[1]) for x, y in r[2]))
    if op == 'Mul':
        if l[0] * r[0] > 30 or l[1] * r[1] > 30:
            raise F1Error('Mul frame')
        return (l[0] * r[0], l[1] * r[1], frozenset((i * r[0] + u, j * r[1] + v) for i, j in l[2] for u, v in r[2]))
    raise F1Error('unknown shape op ' + op)


def ev_coord(env, b, axis, ext, c):
    k = c['kind']
    if k == 'Origin':
        return 0
    _, o = ev_obj(env, b, c['object'])
    lo, hi = (o['x0'], o['x1']) if axis == 0 else (o['y0'], o['y1'])
    if k == 'Keep':
        return lo
    if k == 'MaxPt':
        return hi
    if k == 'After':
        return hi + 1
    if k == 'Before':
        return lo - ext
    if k == 'Centre':
        e = hi - lo + 1
        if e % 2 == 0:
            raise F1Error('Centre even')
        return lo + (e - 1) // 2
    raise F1Error('unknown coord ' + k)


def run(prog, grid, reverse=False):
    # A one-layer program carries scope / shape / colour / position itself; a multi-layer scene
    # carries them per layer.  Layers are unordered: every binding of every layer paints on the
    # same canvas and two paints of one cell with different colours are an error.
    env = Env(grid, reverse)
    paints = []
    for layer in (prog['layers'] if 'layers' in prog else [prog]):
        sc = layer['scope']
        if sc['kind'] == 'Once':
            binds = [None]
        elif sc['kind'] == 'With':
            binds = [ev_obj(env, None, sc['object'])]
        else:
            view, _, objs = ev_set(env, sc['set'])
            if not objs:
                raise F1Error('MapEach empty')
            binds = [(view, o) for o in objs]
        for b in binds:
            w, h, cells = ev_shape(env, b, layer['shape'])
            col = ev_col(env, b, layer['colour'])
            x = ev_coord(env, b, 0, w, layer['position'][0])
            y = ev_coord(env, b, 1, h, layer['position'][1])
            paints.append(((w, h), col, (x, y), frozenset((a + x, d + y) for a, d in cells)))
    if prog['canvas'] == 'AsInput':
        cw, ch = env.canvas
    else:
        frames = {p[0] for p in paints}
        if len(frames) != 1 or any(p[2] != (0, 0) for p in paints):
            raise F1Error('LayerFrame')
        cw, ch = frames.pop()
    if not (1 <= cw <= 30 and 1 <= ch <= 30):
        raise F1Error('canvas size')
    painted = {}
    for _, col, _, cells in paints:
        for p in cells:
            if painted.get(p, col) != col:
                raise F1Error('conflict')
            painted[p] = col
    if any(not (0 <= x < cw and 0 <= y < ch) for x, y in painted):
        raise F1Error('OutsideCanvas')
    base = prog['base']
    if base['kind'] == 'KeepInput':
        if (cw, ch) != env.canvas:
            raise F1Error('KeepInput canvas')
        out = [row[:] for row in grid]
    else:
        bgc = ev_col(env, None, base['colour'])
        out = [[bgc] * cw for _ in range(ch)]
    for (x, y), col in painted.items():
        out[y][x] = col
    return out


# ---------------------------------------------------------------- verification

def leak_free(text):
    return not any(k in text for k in FORBIDDEN)


def check_program(prog, train, heldout=None):
    res = {'train_exact': True, 'permutation_invariant': True, 'leak_free': leak_free(json.dumps(prog))}
    for x, y in train:
        try:
            got = run(prog, x)
            res['train_exact'] &= got == y
            res['permutation_invariant'] &= run(prog, x, reverse=True) == got
        except F1Error as e:
            res['train_exact'] = False
            res['error'] = str(e)
    if heldout is not None:
        try:
            pred_ = run(prog, heldout[0])          # predict from the heldout INPUT
            res['heldout_exact'] = pred_ == heldout[1]  # read the target only now
        except F1Error as e:
            res['heldout_exact'] = False
            res['heldout_error'] = str(e)
    return res


def verify_run(run_dir):
    run_dir = Path(run_dir)
    manifest = read(run_dir / 'data_manifest.json')
    train_of = {t['task_id']: [(p['input'], p['output']) for p in read(run_dir / t['train_only_file'])['train']] for t in manifest['tasks']}
    out = {'records': 0, 'f1_programs': 0, 'failures': [], 'checked': []}
    for rec_path in sorted(run_dir.glob('tasks_*/*/*/stage-d-*.json')):
        rec = read(rec_path)
        out['records'] += 1
        tid = rec_path.parent.parent.name
        cfg = rec_path.parent.name
        f1 = rec.get('f1')
        if rec.get('program_kind') in ('constructive_f1_scene', 'constructive_f1_layers'):
            # a multi-layer scene is exported under "scene" (the one-layer "program" is null then)
            hyp = (f1 or {}).get('program') or (f1 or {}).get('scene')
            if not hyp:
                out['failures'].append({'task': tid, 'config': cfg, 'why': 'F1 program kind without an F1 program'}); continue
            out['f1_programs'] += 1
            r = check_program(hyp, train_of[tid])
            r.update(task=tid, config=cfg, haskell_train_exact=rec.get('train_exact'))
            ok = r['train_exact'] and r['permutation_invariant'] and r['leak_free'] and r['haskell_train_exact'] is True
            out['checked'].append(r)
            if not ok:
                out['failures'].append({'task': tid, 'config': cfg, 'why': 'independent replay disagrees', 'detail': r})
    out['all_checks_passed'] = not out['failures']
    return out


def verify_mechanism(mdir):
    mdir = Path(mdir)
    out = {'records': 0, 'f1_programs': 0, 'agree': 0, 'failures': []}
    for p in sorted(mdir.glob('*-F1_*.json')):
        rec = read(p)
        if rec.get('status') == 'timeout' or not rec.get('f1') or not rec['f1'].get('program'):
            continue
        out['records'] += 1
        if rec.get('program_kind') != 'constructive_f1_scene':
            continue
        label = p.name.split('-F1_')[0]
        data = read(mdir / (label + '.data.json'))
        train = [(t['input'], t['output']) for t in data['train']]
        held = (data['heldout']['input'], data['heldout']['output'])
        out['f1_programs'] += 1
        r = check_program(rec['f1']['program'], train, held)
        same = r['train_exact'] and r['permutation_invariant'] and r['leak_free'] and r.get('heldout_exact') == rec.get('heldout_prediction_exact')
        if same:
            out['agree'] += 1
        else:
            out['failures'].append({'file': p.name, 'detail': r, 'haskell_heldout': rec.get('heldout_prediction_exact')})
    out['all_checks_passed'] = not out['failures']
    return out


def tamper_tests(mdir):
    """an altered program must fail training; an injected case index must be detected as a leak"""
    mdir = Path(mdir)
    for p in sorted(mdir.glob('*-F1_FullOnly.json')):
        rec = read(p)
        if rec.get('program_kind') != 'constructive_f1_scene':
            continue
        label = p.name.split('-F1_')[0]
        data = read(mdir / (label + '.data.json'))
        train = [(t['input'], t['output']) for t in data['train']]
        prog = rec['f1']['program']
        bad = copy.deepcopy(prog)
        bad['colour'] = {'kind': 'Lit', 'value': 9 if prog['colour'] != {'kind': 'Lit', 'value': 9} else 8}
        leaky = copy.deepcopy(prog)
        leaky['case_index'] = 0
        altered_fails = not check_program(bad, train)['train_exact']
        return {'instance': label, 'altered_colour_fails_training': altered_fails, 'injected_case_index_detected': not leak_free(json.dumps(leaky))}
    return {'instance': None}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--run', help='results/stage_f1/<run_id>')
    ap.add_argument('--mechanism', action='append', default=[], help='mechanism result directory (repeatable)')
    ap.add_argument('--out', required=True)
    a = ap.parse_args()
    report = {}
    if a.run:
        report['run'] = verify_run(a.run)
    for m in a.mechanism:
        report['mechanism:' + m] = verify_mechanism(m)
        report['tamper:' + m] = tamper_tests(m)
    report['all_checks_passed'] = all(v.get('all_checks_passed', True) for k, v in report.items() if isinstance(v, dict) and not k.startswith('tamper'))
    report['tamper_ok'] = all(v.get('instance') is None or (v['altered_colour_fails_training'] and v['injected_case_index_detected']) for k, v in report.items() if k.startswith('tamper'))
    Path(a.out).write_text(json.dumps(report, indent=1), encoding='utf-8')
    print(json.dumps({k: ({kk: vv for kk, vv in v.items() if kk not in ('checked', 'failures')} if isinstance(v, dict) else v) for k, v in report.items()}, indent=1))


if __name__ == '__main__':
    main()
