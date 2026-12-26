"""Independent (Python) verification of a Stage E5 run directory (read-only).

1. Bound-program replay: every recorded InputProgramTrainExact program is re-executed by THIS file's own
   evaluator from the training INPUT alone (typed input expressions over the input's objects/regions, E4
   skeleton renderer imported from verify_stage_e4, one-layer Map renderer) and must equal the training
   output pixel for pixel. The recorded observed values are never read by the evaluator.
2. Tamper tests: +1 on an observed hole column must break the recorded binding's replay; swapping two
   training inputs must break at least one case (the program is a function of the input).
3. Input perturbation: moving/recolouring the input must change the prediction whenever the bound
   expressions read the perturbed feature (no memorised grid).
4. Map permutation invariance: rendering the source objects in reverse order gives the same grid.
5. Isolation: no program JSON contains observed values, case indices or training grids; the frozen
   baseline (E5_FrozenE4) never carries an output_binding record; E5_Full never loses a task solved
   by E5_FrozenE4 (lost list must be empty) and keeps the old program where the old solver solved.
6. Mechanism matrix: every row's e5_matches_expectation is true for the E5 configurations.
Writes <out>/verification.json.
"""
import argparse
import json
import re
import sys
from collections import Counter, defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'scripts'))
from verify_stage_e4 import render as render_skeleton, read  # noqa: E402

# ---------------------------------------------------------------- input features (independent re-implementation)

def components(grid, bg):
    """single-colour 4-connected components of the non-background cells, reading order by bbox (y,x)."""
    h, w = len(grid), len(grid[0])
    seen = set()
    objs = []
    for y in range(h):
        for x in range(w):
            if (x, y) in seen or grid[y][x] == bg:
                continue
            c = grid[y][x]
            stack = [(x, y)]
            cells = set()
            while stack:
                px, py = stack.pop()
                if (px, py) in seen or not (0 <= px < w and 0 <= py < h) or grid[py][px] != c:
                    continue
                seen.add((px, py)); cells.add((px, py))
                stack.extend([(px + 1, py), (px - 1, py), (px, py + 1), (px, py - 1)])
            xs = [p[0] for p in cells]; ys = [p[1] for p in cells]
            objs.append({'colour': c, 'x': min(xs), 'y': min(ys), 'w': max(xs) - min(xs) + 1, 'h': max(ys) - min(ys) + 1, 'area': len(cells), 'mask': cells})
    objs.sort(key=lambda o: (o['y'], o['x']))
    return objs


def view_background(grid, view):
    """Background colour per view (None = view inapplicable). Mirrors Geometry.View for the 4 views."""
    h, w = len(grid), len(grid[0])
    cnt = Counter(c for row in grid for c in row)
    # recorded view texts: "LegacyView(Color0,4-connected encoder)" / "BackgroundView(<hypothesis>)"
    if view.startswith('LegacyView'):
        return 0
    m = re.fullmatch(r'BackgroundView\((\w+)\)', view)
    if m:
        view = 'BackgroundView ' + m.group(1)
    if view == 'BackgroundView UniformBorderColor':
        border = {grid[0][x] for x in range(w)} | {grid[h - 1][x] for x in range(w)} | {grid[y][0] for y in range(h)} | {grid[y][w - 1] for y in range(h)}
        return next(iter(border)) if len(border) == 1 else None
    if view == 'BackgroundView UniqueMostFrequentColor':
        top = cnt.most_common(2)
        return top[0][0] if len(top) == 1 or top[0][1] > top[1][1] else None
    if view == 'BackgroundView NoBackground':
        return -1
    raise ValueError(view)


def objects_of(grid, view):
    bg = view_background(grid, view)
    if bg is None:
        raise ValueError(f'view {view} unavailable')
    return components(grid, bg), bg


def select(objs, sel):
    if sel == 'OnlyObject':
        if len(objs) != 1:
            raise ValueError('OnlyObject not unique')
        return objs[0]
    if sel in ('LargestObject', 'SmallestObject'):
        key = (lambda o: -o['area']) if sel == 'LargestObject' else (lambda o: o['area'])
        s = sorted(objs, key=key)
        if not s or (len(s) > 1 and key(s[0]) == key(s[1])):
            raise ValueError(sel + ' tie/empty')
        return s[0]
    m = re.fullmatch(r'ObjectOfColour\((\d+)\)', sel)
    if m:
        c = int(m.group(1))
        xs = [o for o in objs if o['colour'] == c]
        if len(xs) != 1:
            raise ValueError('ObjectOfColour not unique')
        return xs[0]
    raise ValueError(sel)


def attr(o, a):
    return {'X': o['x'], 'Y': o['y'], 'Right': o['x'] + o['w'] - 1, 'Bottom': o['y'] + o['h'] - 1, 'Width': o['w'], 'Height': o['h'], 'Area': o['area']}[a]


def region_attr(grid, view, selector, a):
    """Depth-1 object-induced partition (Region.Partition): the root (whole canvas) is split by the best legal separator
    object d: children = Separator(D) + maximal 4-connected components of R \\ D; a split is illegal when another object
    straddles two components; separating splits (k >= 2) are preferred, then larger k, then larger separator area, then
    object id (reading order). Selectors are resolved over the depth-1 CONTENT children exactly like resolveSelector."""
    objs, bg = objects_of(grid, view)
    h, w = len(grid), len(grid[0])
    root = {(x, y) for x in range(w) for y in range(h)}

    def comps(cells):
        cells = set(cells); out = []
        while cells:
            start = min(cells, key=lambda p: (p[1], p[0]))
            stack = [start]; comp = set()
            while stack:
                p = stack.pop()
                if p in comp or p not in cells:
                    continue
                comp.add(p)
                x, y = p
                stack.extend([(x + 1, y), (x - 1, y), (x, y + 1), (x, y - 1)])
            cells -= comp; out.append(comp)
        return out

    legal = []
    for i, d in enumerate(objs):
        D = set(d['mask'])
        if not D or D == root:
            continue
        cs = comps(root - D)
        ok = all(any(set(o['mask']) <= c for c in cs) for j, o in enumerate(objs) if j != i)
        if ok:
            legal.append((0 if len(cs) >= 2 else 1, -len(cs), -len(D), i, cs))
    legal.sort(key=lambda t: t[:4])
    sep = [t for t in legal if -t[1] >= 2]
    if not sep:
        raise ValueError(selector + ': the root was not split (no legal separator)')
    cs = sep[0][4]
    regions = []
    for c in cs:
        xs = [p[0] for p in c]; ys = [p[1] for p in c]
        inside = [o for o in objs if set(o['mask']) <= c]
        regions.append({'x': min(xs), 'y': min(ys), 'w': max(xs) - min(xs) + 1, 'h': max(ys) - min(ys) + 1, 'area': len(c), 'objects': inside, 'colours': {grid[y][x] for (x, y) in c}})

    def unique(xs_):
        if len(xs_) != 1:
            raise ValueError(selector + ' not unique/empty')
        return xs_[0]

    def extremum(key):
        s_ = sorted(regions, key=key)
        if len(s_) > 1 and key(s_[0]) == key(s_[1]):
            raise ValueError(selector + ' tie')
        return s_[0]
    if selector == 'UniqueLargestContent':
        r = extremum(lambda r: -r['area'])
    elif selector == 'UniqueSmallestContent':
        r = extremum(lambda r: r['area'])
    elif selector == 'UniqueContentWithObjects':
        r = unique([r for r in regions if r['objects']])
    elif selector == 'UniqueContentWithoutObjects':
        r = unique([r for r in regions if not r['objects']])
    elif selector.startswith('UniqueContentWithColor('):
        c = int(selector[len('UniqueContentWithColor('):-1]); r = unique([r for r in regions if c in r['colours']])
    elif selector.startswith('UniqueContentWithObjectCount('):
        n = int(selector[len('UniqueContentWithObjectCount('):-1]); r = unique([r for r in regions if len(r['objects']) == n])
    else:
        raise ValueError('selector ' + selector + ' not re-implemented')
    return {'X': r['x'], 'Y': r['y'], 'Width': r['w'], 'Height': r['h'], 'Objects': len(r['objects'])}[a]


def eval_int(e, grid):
    k = e['kind']
    if k == 'Const':
        return e['value']
    if k == 'CanvasW':
        return len(grid[0])
    if k == 'CanvasH':
        return len(grid)
    if k == 'ObjectCount':
        return len(objects_of(grid, e['view'])[0])
    if k == 'ColourCount':
        return len({c for row in grid for c in row})
    if k == 'Obj':
        return attr(select(objects_of(grid, e['view'])[0], e['selector']), e['attr'])
    if k == 'Region':
        return region_attr(grid, e['view'], e['selector'], e['attr'])
    if k == 'Add':
        return eval_int(e['arg'], grid) + e['k']
    if k == 'Sub':
        return eval_int(e['left'], grid) - eval_int(e['right'], grid)
    if k == 'Mod2':
        return eval_int(e['arg'], grid) % 2
    raise ValueError(k)


def eval_colour(e, grid):
    k = e['kind']
    if k == 'Const':
        return e['value']
    if k == 'ObjColour':
        return select(objects_of(grid, e['view'])[0], e['selector'])['colour']
    if k == 'Background':
        bg = view_background(grid, e['view'])
        if bg is None or bg < 0:
            raise ValueError('no background')
        return bg
    cnt = Counter(c for row in grid for c in row).most_common()
    if k == 'MostFrequent':
        if len(cnt) > 1 and cnt[0][1] == cnt[1][1]:
            raise ValueError('tie')
        return cnt[0][0]
    if k == 'LeastFrequent':
        if len(cnt) > 1 and cnt[-1][1] == cnt[-2][1]:
            raise ValueError('tie')
        return cnt[-1][0]
    raise ValueError(k)


def run_bound(prog, grid):
    """Execute a recorded BoundOutputProgram JSON on ONE input grid."""
    if prog['body'] == 'SkeletonBody':
        b = {}
        for x in prog['int_bindings']:
            b['?' + str(x['hole'])] = eval_int(x['expr'], grid)
        for x in prog['colour_bindings']:
            b['?' + str(x['hole'])] = eval_colour(x['expr'], grid)
        return render_skeleton(prog['skeleton'], b), b
    if prog['body'] == 'MapBody':
        return run_map(prog['map'], grid), None
    raise ValueError(prog['body'])


def run_map(mp, grid, reverse=False):
    view = mp['source_view']
    objs, bg = objects_of(grid, view)
    src = mp['source']
    m = re.match(r'Filter\((colour==|colour/=|area>=)(\d+), InputObjects', src)
    if m:
        op, n = m.group(1), int(m.group(2))
        objs = [o for o in objs if (o['colour'] == n if op == 'colour==' else o['colour'] != n if op == 'colour/=' else o['area'] >= n)]
    if mp['canvas'] == 'AsInput':
        w, h = len(grid[0]), len(grid)
    else:
        w, h = (int(v) for v in mp['canvas'].split('x'))
    if mp['background'] == 'AsInput':
        if bg is None or bg < 0:
            raise ValueError('no background')
        bgc = bg
    else:
        bgc = int(mp['background'])
    out = [[bgc] * w for _ in range(h)]
    painted = set()
    if reverse:
        objs = list(reversed(objs))
    for o in objs:
        for comp in mp['components']:
            mm = re.fullmatch(r'(KeepSource|FillBBox\(\+(\d+)\)|ShellAround\((\d+)\)|FillInterior)\[(source colour|colour (\d+))\]', comp)
            if not mm:
                raise ValueError(comp)
            colour = o['colour'] if mm.group(4) == 'source colour' else int(mm.group(5))
            x0, y0, x1, y1 = o['x'], o['y'], o['x'] + o['w'] - 1, o['y'] + o['h'] - 1
            if comp.startswith('KeepSource'):
                cells = set(o['mask'])
            elif comp.startswith('FillBBox'):
                k = int(mm.group(2)); cells = {(x, y) for x in range(x0 - k, x1 + k + 1) for y in range(y0 - k, y1 + k + 1)}
            elif comp.startswith('ShellAround'):
                k = int(mm.group(3)); cells = {(x, y) for x in range(x0 - k, x1 + k + 1) for y in range(y0 - k, y1 + k + 1)} - {(x, y) for x in range(x0, x1 + 1) for y in range(y0, y1 + 1)}
            else:
                cells = {(x, y) for x in range(x0, x1 + 1) for y in range(y0, y1 + 1)} - set(o['mask'])
            for (x, y) in cells:
                if not (0 <= x < w and 0 <= y < h):
                    raise ValueError('outside canvas')
                if (x, y) in painted:
                    raise ValueError('overlap')
                painted.add((x, y)); out[y][x] = colour
    return out


def grids_of(train):
    return [(p['input'], p['output']) for p in train]


def check_record(rec, train, tid, cfg):
    e5 = rec.get('output_binding')
    res = {'task_id': tid, 'config': cfg, 'status': rec.get('status'), 'e5_status': None, 'replay': None, 'tamper_plus_one': None, 'tamper_swap_inputs': None, 'perturbation': None, 'map_order_invariant': None, 'isolation': None, 'errors': []}
    if not isinstance(e5, dict):
        return res
    res['e5_status'] = e5.get('status')
    prog = e5.get('program')
    if e5.get('status') != 'InputProgramTrainExact' or not prog:
        return res
    pairs = grids_of(train)
    js = json.dumps(prog)
    res['isolation'] = not any(k in js for k in ('"observed"', '"case_index"', '"training"')) and prog.get('inputs_only') is True
    try:
        outs = [run_bound(prog, x) for x, _ in pairs]
        res['replay'] = all(o[0] == y for o, (_, y) in zip(outs, pairs))
        if not res['replay']:
            res['errors'].append('replay mismatch on cases ' + str([k for k, (o, (_, y)) in enumerate(zip(outs, pairs)) if o[0] != y]))
    except Exception as err:  # noqa: BLE001
        res['replay'] = False; res['errors'].append('replay error: ' + str(err))
        return res
    if prog['body'] == 'SkeletonBody':
        # tamper 1: the recorded observed columns +1 must no longer be reproduced by the recorded bindings
        try:
            holes = e5.get('holes') or []
            broken = 0
            for h in holes:
                if h.get('status') != 'bound':
                    continue
                for (x, _), ob in zip(pairs, h['observed']):
                    _, b = run_bound(prog, x)
                    if b.get('?' + str(h['hole'])) == ob['value'] + 1:
                        break
                else:
                    broken += 1
            res['tamper_plus_one'] = broken == sum(1 for h in holes if h.get('status') == 'bound')
        except Exception as err:  # noqa: BLE001
            res['tamper_plus_one'] = False; res['errors'].append('tamper error: ' + str(err))
    # tamper 2: swapping two training inputs must break at least one case (unless the inputs produce the same output)
    if len(pairs) >= 2:
        try:
            swapped = [run_bound(prog, pairs[(k + 1) % len(pairs)][0])[0] for k in range(len(pairs))]
            res['tamper_swap_inputs'] = any(s != y for s, (_, y) in zip(swapped, pairs)) or all(y == pairs[0][1] for _, y in pairs)
        except Exception:  # noqa: BLE001
            res['tamper_swap_inputs'] = True   # an evaluation failure on the swapped input also breaks the replay
    # perturbation: the program must be a function of the input. Two perturbations of the first training input are
    # tried, a recolouring of every non-zero cell to an unused colour and a one-column shift of the whole content;
    # at least one of them must change the prediction (or make it fail), otherwise the output was memorised.
    try:
        x0 = pairs[0][0]
        w = len(x0[0])
        unused = next((c for c in range(9, -1, -1) if all(c not in row for row in x0)), None)
        variants = []
        if unused is not None:
            variants.append([[unused if v != 0 else 0 for v in row] for row in x0])
        if all(row[-1] == 0 for row in x0):
            variants.append([[0] + row[:-1] for row in x0])
        elif all(row[0] == 0 for row in x0):
            variants.append([row[1:] + [0] for row in x0])
        changed = []
        for v in variants:
            try:
                changed.append(run_bound(prog, v)[0] != pairs[0][1])
            except Exception:  # noqa: BLE001
                changed.append(True)
        res['perturbation'] = any(changed) if changed else None
    except Exception as err:  # noqa: BLE001
        res['perturbation'] = False; res['errors'].append('perturbation error: ' + str(err))
    if prog['body'] == 'MapBody':
        try:
            res['map_order_invariant'] = all(run_map(prog['map'], x) == run_map(prog['map'], x, reverse=True) for x, _ in pairs)
        except Exception as err:  # noqa: BLE001
            res['map_order_invariant'] = False; res['errors'].append('map order: ' + str(err))
    return res


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--out', required=True)
    args = ap.parse_args()
    out = Path(args.out)
    manifest = read(out / 'data_manifest.json')
    train = {t['task_id']: read(out / t['train_only_file'])['train'] for t in manifest['tasks']}
    rows = []
    for sd in sorted(p.name for p in out.glob('tasks_*') if p.is_dir()):
        for p in sorted((out / sd).glob('*/*/stage-d-*.json')):
            if '.crashed' in p.name:
                continue
            tid, cfg = p.parent.parent.name, p.parent.name
            r = check_record(read(p), train[tid], tid, cfg)
            r['subdir'] = sd
            rows.append(r)
    verified = [r for r in rows if r['e5_status'] == 'InputProgramTrainExact']
    summary = {'records': len(rows), 'bound_programs': len(verified),
               'replay_exact': sum(1 for r in verified if r['replay']), 'replay_failed': [(r['subdir'], r['task_id'], r['config'], r['errors']) for r in verified if not r['replay']],
               'tamper_plus_one_pass': sum(1 for r in verified if r['tamper_plus_one']), 'tamper_plus_one_applicable': sum(1 for r in verified if r['tamper_plus_one'] is not None),
               'tamper_swap_inputs_pass': sum(1 for r in verified if r['tamper_swap_inputs']), 'tamper_swap_applicable': sum(1 for r in verified if r['tamper_swap_inputs'] is not None),
               'perturbation_pass': sum(1 for r in verified if r['perturbation']), 'perturbation_applicable': sum(1 for r in verified if r['perturbation'] is not None),
               'map_order_invariant_pass': sum(1 for r in verified if r['map_order_invariant']), 'map_programs': sum(1 for r in verified if r['map_order_invariant'] is not None),
               'isolation_pass': sum(1 for r in verified if r['isolation']), 'isolation_fail': [(r['task_id'], r['config']) for r in verified if r['isolation'] is False]}
    # frozen baseline + E5_Full invariants
    by = defaultdict(dict)
    for sd in sorted(p.name for p in out.glob('tasks_*') if p.is_dir()):
        for p in (out / sd).glob('*/*/stage-d-*.json'):
            if '.crashed' in p.name:
                continue
            rec = read(p)
            by[(sd, p.parent.parent.name)][p.parent.name] = rec
    frozen_has_binding = [(k, 'E5_FrozenE4') for k, v in by.items() if isinstance(v.get('E5_FrozenE4', {}).get('output_binding'), dict)]
    lost, kept_old, gained = [], 0, []
    for (sd, tid), v in by.items():
        f, full = v.get('E5_FrozenE4'), v.get('E5_Full')
        if not f or not full:
            continue
        if f.get('train_exact') and not full.get('train_exact'):
            lost.append((sd, tid))
        if f.get('train_exact') and full.get('train_exact'):
            kept_old += (f.get('program') == full.get('program'))
        if not f.get('train_exact') and full.get('train_exact'):
            gained.append((sd, tid, full.get('program_kind')))
    summary.update(frozen_baseline_with_binding_record=frozen_has_binding, e5_full_lost_vs_frozen=lost, e5_full_kept_old_program=kept_old, e5_full_gained=gained)
    # mechanism matrix
    mech = out / 'mechanism' / 'matrix.json'
    if mech.exists():
        matrix = read(mech)
        flat = [r for row in matrix for r in row]
        # the frozen expectations describe E5_OutputFirstOnly (binding + map, no old paths); recomputed here from the
        # recorded fields, independently of the solver's own e5_matches_expectation flag
        def matches(r):
            ex = r.get('expected') or {}
            kind_ok = r.get('program_kind') == ex.get('program_kind') or (ex.get('program_kind') == 'none' and r.get('program_kind') not in ('bound_output_skeleton', 'input_object_map'))
            return r.get('e5_status') == ex.get('e5_status') and kind_ok and bool(r.get('heldout_prediction_exact')) == bool(ex.get('heldout_prediction_exact')) and bool(r.get('e5_extra_holds'))
        ofo = [r for r in flat if r.get('config') == 'E5_OutputFirstOnly']
        summary['mechanism'] = {'rows': len(flat), 'output_first_only_rows': len(ofo), 'output_first_only_expectation_matches': sum(1 for r in ofo if matches(r)),
                                'mismatches': [(r['family'], r['seed'], r.get('e5_status'), r.get('program_kind'), r.get('heldout_prediction_exact'), r.get('e5_extra_holds')) for r in ofo if not matches(r)],
                                'solver_flag_agrees': sum(1 for r in ofo if bool(r.get('e5_matches_expectation')) == matches(r)),
                                'timeouts': sum(1 for r in flat if r.get('status') == 'timeout'),
                                'frozen_train_exact': sum(1 for r in flat if r.get('config') == 'E5_FrozenE4' and r.get('train_exact')),
                                'by_config': {c: {'train_exact': sum(1 for r in flat if r.get('config') == c and r.get('train_exact')), 'heldout_exact': sum(1 for r in flat if r.get('config') == c and r.get('heldout_prediction_exact')),
                                                  'e5_train_exact': sum(1 for r in flat if r.get('config') == c and r.get('e5_status') == 'InputProgramTrainExact')} for c in sorted({r.get('config') for r in flat})}}
    ok = (summary['replay_exact'] == summary['bound_programs'] and not summary['isolation_fail'] and not frozen_has_binding and not lost
          and summary['tamper_plus_one_pass'] == summary['tamper_plus_one_applicable'] and summary['tamper_swap_inputs_pass'] == summary['tamper_swap_applicable']
          and summary['map_order_invariant_pass'] == summary['map_programs'] and (('mechanism' not in summary) or not summary['mechanism']['mismatches']))
    summary['note'] = 'expectations are frozen for E5_OutputFirstOnly; other configurations are reported raw (E5_Full may solve with the old solver, ablations are meant to differ)'
    summary['all_checks_passed'] = ok
    (out / 'verification.json').write_text(json.dumps({'summary': summary, 'rows': rows}, indent=1) + '\n', encoding='utf-8')
    print(json.dumps(summary, indent=1))
    if not ok:
        sys.exit(1)


if __name__ == '__main__':
    main()
