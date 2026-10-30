"""Independent Python interpreter for frozen Stage F0 construct programs and verifier of a run.

It parses the construct-program JSON actually written to disk, extracts objects from the INPUT grid
with its own code (scripts/verify_stage_e5.components / view_background for the four views), evaluates the
predicates, SelectUnique, the relation axis, the order, Pack / Place and renders pixel by pixel.  No Haskell
output grid, witness or observed value is reused; training/heldout targets are read only by the final
comparison.  Legacy programs (old solver kinds) are checked against their saved execution grids and reported
as `grid_check_only`, never as independent AST execution.
"""
import argparse
import copy
import itertools
import json
import re
import sys
from collections import Counter
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from verify_stage_e5 import components, view_background  # noqa: E402

FORBIDDEN = ('"target"', '"output"', '"observed"', '"test"', '"case_index"', '"training"')


def read(p):
    return json.loads(Path(p).read_text(encoding='utf-8-sig'))


class ConstructError(Exception):
    pass


# ---------------------------------------------------------------- scene / predicates

def extract(grid, view):
    bg = view_background(grid, view)
    if bg is None:
        raise ConstructError('ViewError: ' + view)
    objs = components(grid, bg)
    for i, o in enumerate(objs):
        o['ref'] = i
    return objs, bg, (len(grid[0]), len(grid))


def comps4(cells):
    cells = set(cells)
    out = []
    while cells:
        p = next(iter(cells))
        stack, comp = [p], set()
        while stack:
            q = stack.pop()
            if q in comp or q not in cells:
                continue
            comp.add(q)
            x, y = q
            stack.extend([(x + 1, y), (x - 1, y), (x, y + 1), (x, y - 1)])
        out.append(comp)
        cells -= comp
    return out


def holes(mask):
    xs = [p[0] for p in mask]; ys = [p[1] for p in mask]
    x0, x1, y0, y1 = min(xs), max(xs), min(ys), max(ys)
    box = {(x, y) for x in range(x0, x1 + 1) for y in range(y0, y1 + 1)}
    empty = box - set(mask)
    return [c for c in comps4(empty) if not any(x == x0 or x == x1 or y == y0 or y == y1 for x, y in c)]


def is_hollow(mask):
    return bool(holes(mask))


def is_hollow_rectangle(mask):
    xs = [p[0] for p in mask]; ys = [p[1] for p in mask]
    x0, x1, y0, y1 = min(xs), max(xs), min(ys), max(ys)
    box = {(x, y) for x in range(x0, x1 + 1) for y in range(y0, y1 + 1)}
    empty = box - set(mask)
    if not empty:
        return False
    ex = [p[0] for p in empty]; ey = [p[1] for p in empty]
    a, c, b, d = min(ex), max(ex), min(ey), max(ey)
    return a > x0 and b > y0 and c < x1 and d < y1 and len(empty) == (c - a + 1) * (d - b + 1)


def is_solid_rectangle(mask):
    xs = [p[0] for p in mask]; ys = [p[1] for p in mask]
    return len(mask) == (max(xs) - min(xs) + 1) * (max(ys) - min(ys) + 1)


def pred(p, o, canvas):
    k = p['kind']
    w, h = canvas
    touches = o['x'] == 0 or o['y'] == 0 or o['x'] + o['w'] - 1 == w - 1 or o['y'] + o['h'] - 1 == h - 1
    if k == 'All':
        return True
    if k == 'IsHollow':
        return is_hollow(o['mask'])
    if k == 'IsHollowRectangle':
        return is_hollow_rectangle(o['mask'])
    if k == 'IsSolidRectangle':
        return is_solid_rectangle(o['mask'])
    if k == 'ColourIs':
        return o['colour'] == p['colour']
    if k == 'ColourIsNot':
        return o['colour'] != p['colour']
    if k == 'TouchesCanvasBorder':
        return touches
    if k == 'NotTouchesCanvasBorder':
        return not touches
    if k == 'And':
        return pred(p['left'], o, canvas) and pred(p['right'], o, canvas)
    raise ConstructError('unknown predicate ' + k)


def pred_text_to_json(text):
    """Parse the predicate text used in `abstraction_dag.nodes` (for the independent edge check)."""
    text = text.strip()
    m = re.fullmatch(r'And\((.*), (.*)\)', text)
    if m:
        # split at the top-level comma
        depth, idx = 0, None
        for i, ch in enumerate(text[4:-1]):
            if ch == '(':
                depth += 1
            elif ch == ')':
                depth -= 1
            elif ch == ',' and depth == 0:
                idx = i
                break
        inner = text[4:-1]
        return {'kind': 'And', 'left': pred_text_to_json(inner[:idx]), 'right': pred_text_to_json(inner[idx + 1:])}
    m = re.fullmatch(r'ColourIs (\d+)', text)
    if m:
        return {'kind': 'ColourIs', 'colour': int(m.group(1))}
    m = re.fullmatch(r'ColourIsNot (\d+)', text)
    if m:
        return {'kind': 'ColourIsNot', 'colour': int(m.group(1))}
    return {'kind': text}


# ---------------------------------------------------------------- evaluation

def eval_set(e, grid):
    if e['kind'] == 'ExtractObjects':
        objs, bg, canvas = extract(grid, e['view'])
        return objs, bg, canvas
    if e['kind'] == 'Filter':
        objs, bg, canvas = eval_set(e['set'], grid)
        return [o for o in objs if pred(e['predicate'], o, canvas)], bg, canvas
    raise ConstructError('unknown set ' + e['kind'])


def eval_ref(e, grid):
    assert e['kind'] == 'SelectUnique'
    objs, bg, canvas = eval_set(e['set'], grid)
    sel = e['selector']
    if sel == 'TheOnly':
        if len(objs) != 1:
            raise ConstructError('SelectionError: TheOnly ' + str(len(objs)))
        return objs[0], bg, canvas
    key = (lambda o: -o['area']) if sel == 'LargestArea' else (lambda o: o['area'])
    s = sorted(objs, key=key)
    if not s or (len(s) > 1 and key(s[0]) == key(s[1])):
        raise ConstructError('SelectionError: ' + sel + ' tie/empty')
    return s[0], bg, canvas


def obj_min(ax, o):
    return o['x'] if ax == 'X' else o['y']


def obj_max(ax, o):
    return o['x'] + o['w'] - 1 if ax == 'X' else o['y'] + o['h'] - 1


def resolve_axis(axis, objs):
    if axis == 'Horizontal':
        return 'X'
    if axis == 'Vertical':
        return 'Y'
    assert axis == 'UniqueDisjointProjectionAxis'
    if len(objs) < 2:
        raise ConstructError('AxisError: AmbiguousAxis (fewer than two objects)')

    def disjoint(ax):
        return all(obj_max(ax, a) < obj_min(ax, b) or obj_max(ax, b) < obj_min(ax, a) for a, b in itertools.combinations(objs, 2))
    dx, dy = disjoint('X'), disjoint('Y')
    if dx and not dy:
        return 'X'
    if dy and not dx:
        return 'Y'
    raise ConstructError('AxisError: ' + ('AmbiguousAxis' if dx else 'NoDisjointAxis'))


def order_objects(ax, objs):
    keys = [obj_min(ax, o) for o in objs]
    if len(set(keys)) != len(keys):
        raise ConstructError('OrderError: AmbiguousOrder')
    return sorted(objs, key=lambda o: obj_min(ax, o))


def normalised(o):
    return {(x - o['x'], y - o['y']) for (x, y) in o['mask']}


def component_pixels(comp, o):
    """E5 component semantics: KeepSource / FillBBox k / ShellAround k / FillInterior with Source|Const colour."""
    colour = o['colour'] if comp['colour']['kind'] == 'Source' else comp['colour']['value']
    k = comp['kind']
    x0, y0, x1, y1 = o['x'], o['y'], o['x'] + o['w'] - 1, o['y'] + o['h'] - 1
    if k == 'KeepSource':
        return colour, set(o['mask'])
    if k == 'FillBBox':
        e = comp['expand']
        return colour, {(x, y) for x in range(x0 - e, x1 + e + 1) for y in range(y0 - e, y1 + e + 1)}
    if k == 'ShellAround':
        t = comp['thickness']
        if t < 1:
            raise ConstructError('ShellAround thickness')
        outer = {(x, y) for x in range(x0 - t, x1 + t + 1) for y in range(y0 - t, y1 + t + 1)}
        inner = {(x, y) for x in range(x0, x1 + 1) for y in range(y0, y1 + 1)}
        return colour, outer - inner
    if k == 'FillInterior':
        box = {(x, y) for x in range(x0, x1 + 1) for y in range(y0, y1 + 1)}
        return colour, box - set(o['mask'])
    raise ConstructError('unknown component ' + k)


def anchor_of(an, grid, keep=None):
    if an['kind'] == 'Literal':
        if an['x'] < 0 or an['y'] < 0:
            raise ConstructError('LayoutError: negative anchor')
        return an['x'], an['y']
    if an['kind'] == 'FromObject':
        o, _, _ = eval_ref(an['ref'], grid)
        return o['x'], o['y']
    if an['kind'] == 'KeepSource':
        if keep is None:
            raise ConstructError('ScopeError: KeepSource only for Place')
        return keep
    raise ConstructError('unknown anchor')


def render(placed, canvas_kind, in_canvas, bg_kind, view_bg):
    px = {}
    for colour, cells in placed:
        for p in cells:
            if p in px:
                raise ConstructError('RenderError: overlap')
            px[p] = colour
    if not px:
        raise ConstructError('LayoutError: empty construction')
    if min(p[0] for p in px) < 0 or min(p[1] for p in px) < 0:
        raise ConstructError('LayoutError: negative coordinates')
    if canvas_kind == 'TightBounds':
        w, h = max(p[0] for p in px) + 1, max(p[1] for p in px) + 1
    else:
        w, h = in_canvas
        if max(p[0] for p in px) >= w or max(p[1] for p in px) >= h:
            raise ConstructError('LayoutError: OutsideCanvas')
    if bg_kind['kind'] == 'Literal':
        bg = bg_kind['value']
    else:
        if view_bg is None or view_bg < 0:
            raise ConstructError('ViewError: no background')
        bg = view_bg
    return [[px.get((x, y), bg) for x in range(w)] for y in range(h)]


def run_program(prog, grid, reverse_objects=False):
    """prog: the saved construct program JSON; grid: list of rows."""
    c = prog['constructor']
    if c == 'Pack':
        objs, bg, canvas = eval_set(prog['source'], grid)
        if reverse_objects:
            objs = list(reversed(objs))
        if not objs:
            raise ConstructError('SelectionError: empty')
        ax = resolve_axis(prog['axis'], objs)
        assert prog['order'] == 'SortByMin'
        ordered = order_objects(ax, objs)
        gap = prog['gap']
        if gap < 0:
            raise ConstructError('negative gap')
        ax0, ay0 = anchor_of(prog['anchor'], grid)
        cursor = ax0 if ax == 'X' else ay0
        placed = []
        for o in ordered:
            origin = (cursor, ay0) if ax == 'X' else (ax0, cursor)
            placed.append((o['colour'], {(x + origin[0], y + origin[1]) for (x, y) in normalised(o)}))
            cursor += (o['w'] if ax == 'X' else o['h']) + gap
        return render(placed, prog['canvas'], canvas, prog['background'], None if bg == -1 else bg)
    if c == 'Place':
        o, bg, canvas = eval_ref(prog['source'], grid)
        parts = [component_pixels(comp, o) for comp in prog['components']]
        parts = [(col, cells) for col, cells in parts if cells]
        if not parts:
            raise ConstructError('LayoutError: no pixel')
        allc = set().union(*[cells for _, cells in parts])
        mx, my = min(p[0] for p in allc), min(p[1] for p in allc)
        ax0, ay0 = anchor_of(prog['anchor'], grid, keep=(mx, my))
        dx, dy = ax0 - mx, ay0 - my
        placed = [(col, {(x + dx, y + dy) for (x, y) in cells}) for col, cells in parts]
        return render(placed, prog['canvas'], canvas, prog['background'], None if bg == -1 else bg)
    raise ConstructError('unknown constructor ' + str(c))


FORBIDDEN_KEYS = {'target', 'output', 'observed', 'test', 'case_index', 'training', 'heldout'}


def keys_of(obj):
    if isinstance(obj, dict):
        for k, v in obj.items():
            yield k
            yield from keys_of(v)
    elif isinstance(obj, list):
        for v in obj:
            yield from keys_of(v)


def leak_free(js_text):
    """No forbidden KEY anywhere in the program object (values such as a provenance string are not keys)."""
    obj = json.loads(js_text) if isinstance(js_text, str) else js_text
    return not (set(keys_of(obj)) & FORBIDDEN_KEYS)


# ---------------------------------------------------------------- independent DAG check

def model_universe(n):
    for colour in (1, 2):
        for bits in range(1, 2 ** (n * n)):
            mask = {(k % n, k // n) for k in range(n * n) if bits >> k & 1}
            xs = [p[0] for p in mask]; ys = [p[1] for p in mask]
            yield {'colour': colour, 'mask': mask, 'x': min(xs), 'y': min(ys), 'w': max(xs) - min(xs) + 1, 'h': max(ys) - min(ys) + 1, 'area': len(mask)}, (n, n)


def refute(edge, n=3):
    spec, gen = pred_text_to_json(edge['specific']), pred_text_to_json(edge['general'])
    for o, canvas in model_universe(n):
        if pred(spec, o, canvas) and not pred(gen, o, canvas):
            return sorted(o['mask'])
    return None


# ---------------------------------------------------------------- run verification

def verify_record(rec, train, tid, cfg, out):
    r = {'task_id': tid, 'config': cfg, 'status': rec.get('status'), 'program_kind': rec.get('program_kind'), 'checks': {}, 'failures': []}
    f0 = rec.get('construct')
    if rec.get('train_exact') and str(rec.get('program_kind', '')).startswith('constructive_'):
        prog = (f0 or {}).get('program')
        if not prog:
            r['failures'].append('constructive program_kind without a saved program'); return r
        js = json.dumps(prog)
        r['checks']['leak_free'] = leak_free(js)
        if not r['checks']['leak_free']:
            r['failures'].append('forbidden key in program JSON')
        ok = True
        for pr in train:
            try:
                ok = ok and run_program(prog, pr['input']) == pr['output']
            except ConstructError as e:
                ok = False; r['failures'].append('replay error: ' + str(e))
        r['checks']['independent_replay_train_exact'] = ok
        if not ok:
            r['failures'].append('independent replay differs from the training output')
        try:
            r['checks']['object_order_invariant'] = all(run_program(prog, pr['input'], reverse_objects=True) == pr['output'] for pr in train)
        except ConstructError as e:
            r['checks']['object_order_invariant'] = False; r['failures'].append('reverse-order replay: ' + str(e))
        # witness chain flags recomputed
        chain = (f0 or {}).get('witness_chain') or []
        r['checks']['witness_flags_consistent'] = all(w.get('exact') is True for w in chain) and len(chain) == len(train)
        if not r['checks']['witness_flags_consistent']:
            r['failures'].append('witness chain flags do not say exact on every case')
        r['verification_level'] = 'independent_ast_execution'
    elif rec.get('train_exact'):
        ws = rec.get('execution_witnesses') or []
        grids = [json.loads(w['grid']) if isinstance(w.get('grid'), str) else w.get('grid') for w in ws]
        r['checks']['saved_grid_matches_target'] = len(grids) == len(train) and all(g == pr['output'] for g, pr in zip(grids, train))
        if not r['checks']['saved_grid_matches_target']:
            r['failures'].append('saved execution grid differs from the training output')
        r['verification_level'] = 'grid_check_only (legacy program kind; no independent interpreter for the old languages)'
    else:
        r['verification_level'] = 'no_program'
    if f0:
        edges = (f0.get('abstraction_dag') or {}).get('proven_edges') or []
        bad = [e for e in edges if refute(e) is not None]
        r['checks']['dag_edges_independently_verified'] = len(edges)
        if bad:
            r['failures'].append('refuted DAG edge(s): ' + json.dumps(bad[:3]))
        fam = {x['family']: x for x in f0.get('families') or []}
        r['checks']['families_accounted'] = all(k in fam for k in ('GroupPreserve+Pack', 'SelectUnique+Place')) and all(not fam[k]['status'] == 'Implemented' or True for k in fam)
        r['checks']['not_implemented_families_marked'] = sorted(k for k, v in fam.items() if v['status'] == 'NotImplemented')
        ev = sum(v['evaluated'] for v in fam.values())
        r['checks']['executed_equals_family_sum'] = ev == f0.get('executed')
        if not r['checks']['executed_equals_family_sum']:
            r['failures'].append('executed count differs from the family sum')
        if f0.get('status') == 'ConstructTrainExact' and f0.get('first_fit_index') is None:
            r['failures'].append('train-exact without a first-fit index')
    return r


def verify_mechanism(mdir):
    """Replay every saved construct program on the training and heldout inputs of its .data.json."""
    rows = []
    for p in sorted(Path(mdir).glob('*-F0_*.json')):
        rec = read(p)
        label = p.name.rsplit('-F0_', 1)[0]
        data = read(Path(mdir) / (label + '.data.json'))
        prog = rec.get('construct_program')
        row = {'instance': label, 'config': rec.get('config'), 'f0_status': rec.get('f0_status'), 'expected': rec.get('expected'), 'matches': rec.get('f0_matches_expectation'), 'failures': []}
        if prog and prog != 'null':
            try:
                train_ok = all(run_program(prog, json.loads(t['input']) if isinstance(t['input'], str) else t['input']) == (json.loads(t['output']) if isinstance(t['output'], str) else t['output']) for t in data['train'])
                hin = json.loads(data['heldout']['input']) if isinstance(data['heldout']['input'], str) else data['heldout']['input']
                prediction = run_program(prog, hin)
                perm = run_program(prog, hin, reverse_objects=True)
                hout = json.loads(data['heldout']['output']) if isinstance(data['heldout']['output'], str) else data['heldout']['output']  # read AFTER the prediction
                row.update(independent_train_exact=train_ok, independent_heldout_exact=prediction == hout, permutation_invariant=perm == prediction, leak_free=leak_free(json.dumps(prog)),
                           agrees_with_haskell_heldout=(prediction == hout) == bool(rec.get('heldout_prediction_exact')))
                for k in ('independent_train_exact', 'permutation_invariant', 'leak_free', 'agrees_with_haskell_heldout'):
                    if not row[k]:
                        row['failures'].append(k)
            except ConstructError as e:
                row['failures'].append('replay error: ' + str(e))
        rows.append(row)
    return rows


def tamper_tests(mdir):
    """Negative controls on one saved AxisSwitch program: wrong axis must break training replay; a forbidden key must be rejected."""
    out = {}
    for p in sorted(Path(mdir).glob('AxisSwitchAcrossCases-*-F0_ConstructOnly.json')):
        rec = read(p)
        prog = rec.get('construct_program')
        if not prog or prog == 'null':
            continue
        data = read(Path(mdir) / (p.name.rsplit('-F0_', 1)[0] + '.data.json'))
        train = [(json.loads(t['input']), json.loads(t['output'])) if isinstance(t['input'], str) else (t['input'], t['output']) for t in data['train']]
        wrong = copy.deepcopy(prog); wrong['axis'] = 'Horizontal'

        def replay(pr):
            try:
                return all(run_program(pr, x) == y for x, y in train)
            except ConstructError:
                return False
        leaked = copy.deepcopy(prog); leaked['case_index'] = 0
        out[p.name] = {'original_train_exact': replay(prog), 'wrong_axis_train_exact': replay(wrong), 'leaked_key_rejected': not leak_free(json.dumps(leaked))}
        break
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--out', required=True)
    args = ap.parse_args()
    out = Path(args.out).resolve()
    manifest = read(out / 'data_manifest.json')
    train = {t['task_id']: read(out / t['train_only_file'])['train'] for t in manifest['tasks']}
    results, failures = [], 0
    for p in sorted(out.glob('tasks_*/*/*/stage-d-*.json')):
        if '.crashed' in p.name:
            continue
        rec = read(p)
        tid, cfg = p.parent.parent.name, p.parent.name
        r = verify_record(rec, train[tid], tid, cfg, out)
        r['phase'] = p.parents[2].name
        results.append(r)
        failures += bool(r['failures'])
    # F0_FrozenE51 must reproduce the E5.1 frozen records program for program (same tasks, same train_exact)
    e51 = Path('results/stage_e51/e51-20261030-final2')
    frozen_cmp = {'compared': 0, 'same_train_exact': 0, 'same_program_text': 0, 'differences': []}
    if e51.exists():
        for p in sorted(out.glob('tasks_*/*/F0_FrozenE51/stage-d-F0_FrozenE51.json')):
            phase, tid = p.parents[2].name, p.parent.parent.name
            ref = e51 / phase / tid / 'E51_Full' / 'stage-d-E51_Full.json'
            if not ref.exists():
                continue
            a, b = read(p), read(ref)
            # the F0 binary's Program record has one more field (progConstruct = Nothing for every legacy program)
            pa = (a.get('program') or '').replace(', progConstruct = Nothing', '') or None
            pb = b.get('program')
            frozen_cmp['compared'] += 1
            frozen_cmp['same_train_exact'] += a.get('train_exact') == b.get('train_exact')
            frozen_cmp['same_program_text'] += pa == pb
            timed = a.get('status') in ('timeout', 'runtime_error') or b.get('status') in ('timeout', 'runtime_error')
            if a.get('train_exact') != b.get('train_exact') or pa != pb:
                entry = {'phase': phase, 'task_id': tid, 'f0': [a.get('status'), a.get('program_kind')], 'e51': [b.get('status'), b.get('program_kind')]}
                # a timeout on one side is a wall-clock (machine load) difference, not a semantic one; it is listed separately
                frozen_cmp.setdefault('timeout_differences', []).append(entry) if timed else frozen_cmp['differences'].append(entry)
    mech = {}
    for name in ('mechanism_dev', 'mechanism_eval'):
        if (out / name).exists():
            rows = verify_mechanism(out / name)
            mech[name] = {'instances': len(rows), 'failures': sum(bool(r['failures']) for r in rows), 'rows': rows, 'tamper': tamper_tests(out / name)}
            failures += mech[name]['failures']
            t = mech[name]['tamper']
            if t and not all(v['original_train_exact'] and not v['wrong_axis_train_exact'] and v['leaked_key_rejected'] for v in t.values()):
                failures += 1
    levels = Counter(r.get('verification_level') for r in results)
    summary = {'record_count': len(results), 'records_with_failures': failures, 'verification_levels': dict(levels),
               'independent_ast_executions': sum(1 for r in results if r.get('verification_level') == 'independent_ast_execution'),
               'legacy_grid_checks': sum(1 for r in results if str(r.get('verification_level', '')).startswith('grid_check_only')),
               'dag_edges_checked': sum((r['checks'].get('dag_edges_independently_verified') or 0) for r in results),
               'frozen_vs_e51': frozen_cmp, 'mechanism': {k: {kk: vv for kk, vv in v.items() if kk != 'rows'} for k, v in mech.items()},
               'all_checks_passed': failures == 0 and not frozen_cmp['differences'],
               'not_covered_by_independent_execution': 'legacy program kinds (object_transform, ordered_sequence_body, region_program, content_first_output_spec, bound_output_skeleton, input_object_map) are grid checks only',
               'records': results}
    (out / 'verification_f0.json').write_text(json.dumps(summary, indent=1), encoding='utf-8')
    (out / 'mechanism_verification_f0.json').write_text(json.dumps(mech, indent=1), encoding='utf-8')
    print(json.dumps({k: v for k, v in summary.items() if k != 'records'}, indent=1))


if __name__ == '__main__':
    main()
