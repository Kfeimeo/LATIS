"""Independent input-only E51 replay, witness reconstruction and prune audit.

Reads ONLY the frozen train_only directory and saved synthetic fixtures.
Legacy programs without a BoundOutputProgram are checked against their saved
execution grids, explicitly distinguished from independent AST execution.
"""
import argparse
import copy
import hashlib
import json
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from verify_stage_e5 import run_bound, run_map, eval_int, eval_colour, objects_of
from verify_stage_e4 import render


def read(p):
    return json.loads(Path(p).read_text(encoding='utf-8-sig'))


def identity(p):
    return json.dumps(p, sort_keys=True, separators=(',', ':'))


def occurrences(sc):
    result = []

    def slot(e, path, colour=False):
        if e['kind'] in ('Hole', 'Offset'):
            result.append((e['hole'], path, e.get('offset', 0), colour))

    def shape(s, path):
        if s['kind'] == 'Rect':
            for k, name in enumerate(('x0', 'y0', 'x1', 'y1')):
                slot(s[name], path + '/rect/' + str(k))
        else:
            names = ('minuend', 'subtrahend') if s['kind'] == 'Difference' else ('left', 'right')
            shape(s['left'], path + '/' + names[0])
            shape(s['right'], path + '/' + names[1])

    slot(sc['width'], 'canvas/width')
    slot(sc['height'], 'canvas/height')
    slot(sc['background'], 'canvas/background', True)
    for i, coll in enumerate(sc['objects']):
        ob = coll['object']
        path = 'object' + str(i)
        shape(ob['shape'], path + '/shape')
        for name in ('x', 'y', 'colour'):
            slot(ob[name], path + '/' + name, name == 'colour')
        if coll['kind'] == 'Repeat':
            for name in ('count', 'dx', 'dy'):
                slot(coll[name], path + '/' + name)
    return result


def frame(e):
    k = e['kind']
    if k == 'Const':
        return 'Literal'
    if k in ('ColourCount', 'ObjectCount', 'Mod2'):
        if k == 'Mod2':
            frame(e['arg'])
        return 'Count'
    if k in ('CanvasW', 'CanvasH'):
        return 'LenX' if k == 'CanvasW' else 'LenY'
    if k in ('Obj', 'Region'):
        return {'X': 'X', 'Right': 'X', 'Y': 'Y', 'Bottom': 'Y', 'Width': 'LenX', 'Height': 'LenY', 'Area': 'Count', 'Objects': 'Count'}[e['attr']]
    if k == 'Add':
        return frame(e['arg'])
    if k == 'Sub':
        a, b = frame(e['left']), frame(e['right'])
        rules = {('X', 'X'): 'LenX', ('Y', 'Y'): 'LenY', ('LenX', 'LenX'): 'LenX', ('LenY', 'LenY'): 'LenY',
                 ('X', 'LenX'): 'X', ('LenX', 'X'): 'X', ('Y', 'LenY'): 'Y', ('LenY', 'Y'): 'Y', ('Count', 'Count'): 'Count'}
        if (a, b) not in rules:
            raise ValueError('illegal arithmetic frame: ' + str((a, b)))
        return rules[a, b]
    raise ValueError('unsupported IntX ' + k)


def expected_frame(path):
    if path == 'canvas/width' or path.endswith(('/dx', '/rect/0', '/rect/2')):
        return 'LenX'
    if path == 'canvas/height' or path.endswith(('/dy', '/rect/1', '/rect/3')):
        return 'LenY'
    if path.endswith('/x'):
        return 'X'
    if path.endswith('/y'):
        return 'Y'
    return 'Count'


def strict_frame(e):
    k = e['kind']
    if k in ('Add', 'Mod2'):
        f = strict_frame(e['arg'])
        return 'Count' if k == 'Mod2' else f
    if k == 'Sub':
        a, b = strict_frame(e['left']), strict_frame(e['right'])
        if (a, b) in (('LenX', 'X'), ('LenY', 'Y')):
            raise ValueError('length minus absolute coordinate has no strict frame')
    return frame(e)


def structural_key(sc, path):
    """Recompute restricted Square/Shell proofs; never trust the Haskell label."""
    if path in ('canvas/width', 'canvas/height') and sc['width'] == sc['height']:
        return 'canvas/SquareWitness'
    if '/shape/' not in path:
        return path
    role = path.split('/')[0]
    sh = sc['objects'][int(role.removeprefix('object'))]['object']['shape']

    def square(s):
        if s['kind'] == 'Rect':
            return s['x0'] == s['y0'] and s['x1'] == s['y1']
        return s['kind'] == 'Difference' and square(s['left']) and square(s['right'])

    def shift(e, delta):
        if e['kind'] == 'Lit':
            return {'kind': 'Lit', 'value': e['value'] + delta}
        d = e.get('offset', 0) + delta
        return {'kind': 'Offset', 'hole': e['hole'], 'offset': d} if d else {'kind': 'Hole', 'hole': e['hole']}

    def shell(s):
        if s['kind'] != 'Difference' or s['left']['kind'] != 'Rect' or s['right']['kind'] != 'Rect':
            return False
        a, b = s['left'], s['right']
        k = b['x0'].get('value', 0)
        return (a['x0'] == a['y0'] == {'kind': 'Lit', 'value': 0} and k >= 1 and
                b['x0'] == b['y0'] == {'kind': 'Lit', 'value': k} and
                b['x1'] == shift(a['x1'], -k) and b['y1'] == shift(a['y1'], -k))

    if square(sh):
        return role + '/shape/SquareWitness'
    if shell(sh):
        sort = 'ObjectLocalBoundX' if path.endswith(('/rect/0', '/rect/2')) else 'ObjectLocalBoundY'
        return role + '/shape/ShellOffsetWitness/' + sort
    return path


def validate_program(prog, strict=False, holes=None):
    forbidden = {'observed', 'observed_values', 'case_index', 'caseIndex', 'target', 'target_grid', 'training', 'output_grid'}

    def isolated(obj):
        if isinstance(obj, dict):
            if forbidden.intersection(obj):
                raise ValueError('oracle field in executable program')
            for val in obj.values():
                isolated(val)
        elif isinstance(obj, list):
            for val in obj:
                isolated(val)

    isolated(prog)
    allowed = {'program', 'version', 'body', 'skeleton', 'int_bindings', 'colour_bindings', 'skeleton_id', 'provenance', 'text', 'inputs_only', 'note', 'map'}
    if set(prog) - allowed:
        raise ValueError('unknown field in executable program: ' + str(sorted(set(prog) - allowed)))

    def schema(obj, fields):
        if set(obj) - set(fields):
            raise ValueError('unknown AST field: ' + str(sorted(set(obj) - set(fields))))

    def input_expr(e, colour=False):
        table = ({'Const': ('value',), 'ObjColour': ('view', 'selector'), 'Background': ('view',), 'MostFrequent': (), 'LeastFrequent': ()} if colour else
                 {'Const': ('value',), 'CanvasW': (), 'CanvasH': (), 'ObjectCount': ('view',), 'ColourCount': (), 'Obj': ('view', 'selector', 'attr'),
                  'Region': ('view', 'selector', 'attr'), 'Add': ('arg', 'k'), 'Sub': ('left', 'right'), 'Mod2': ('arg',)})
        if e['kind'] not in table:
            raise ValueError('unknown executable InputExpr constructor')
        schema(e, ('kind',) + table[e['kind']])
        if e['kind'] in ('Add', 'Mod2'):
            input_expr(e['arg'])
        if e['kind'] == 'Sub':
            input_expr(e['left']); input_expr(e['right'])

    def scalar(e):
        fields = {'Lit': ('value',), 'Hole': ('hole',), 'Offset': ('hole', 'offset'), 'None': ()}
        if e['kind'] not in fields:
            raise ValueError('unknown output scalar constructor')
        schema(e, ('kind',) + fields[e['kind']])

    def shape(s):
        if s['kind'] == 'Rect':
            schema(s, ('kind', 'x0', 'y0', 'x1', 'y1'))
            for name in ('x0', 'y0', 'x1', 'y1'):
                scalar(s[name])
        elif s['kind'] in ('DisjointUnion', 'Difference'):
            schema(s, ('kind', 'left', 'right')); shape(s['left']); shape(s['right'])
        else:
            raise ValueError('unknown Shape constructor')

    if prog.get('inputs_only') is not True:
        raise ValueError('input-only contract absent')
    if prog['body'] == 'MapBody':
        schema(prog['map'], ('program', 'version', 'source', 'source_view', 'components', 'canvas', 'background', 'cost', 'text'))
        return
    if prog['body'] != 'SkeletonBody':
        raise ValueError('unknown executable body')
    ints = {b['hole']: b['expr'] for b in prog['int_bindings']}
    cols = {b['hole']: b['expr'] for b in prog['colour_bindings']}
    if ints.keys() & cols.keys():
        raise ValueError('integer/colour scope conflict')
    for b in prog['int_bindings'] + prog['colour_bindings']:
        schema(b, ('hole', 'expr', 'text', 'cost'))
    for e in ints.values():
        input_expr(e)
        frame(e)
    for e in cols.values():
        input_expr(e, True)
    sc = prog['skeleton']
    schema(sc, ('kind', 'width', 'height', 'background', 'objects', 'text', 'template_version'))
    scalar(sc['width']); scalar(sc['height']); scalar(sc['background'])
    for coll in sc['objects']:
        schema(coll, ('kind', 'object') + (('count', 'dx', 'dy', 'placement') if coll['kind'] == 'Repeat' else ()))
        if coll['kind'] not in ('Single', 'Repeat'):
            raise ValueError('unknown Collection constructor')
        if coll['kind'] == 'Repeat':
            for name in ('count', 'dx', 'dy'):
                scalar(coll[name])
        ob = coll['object']
        schema(ob, ('kind', 'shape', 'colour', 'x', 'y', 'text'))
        shape(ob['shape']); scalar(ob['colour']); scalar(ob['x']); scalar(ob['y'])
    uses = occurrences(prog['skeleton'])
    for h, path, _, colour in uses:
        if h not in (cols if colour else ints):
            raise ValueError('unbound or ill-sorted hole ' + str((h, path)))
    if strict:
        # Check creation/root frame; cross-axis Square offsets use the same root
        # and are independently checked in the occurrence/split witness below.
        for h in holes or []:
            if h['type'] != 'HInt':
                continue
            e = ints[h['hole']]
            actual, expected = strict_frame(e), expected_frame(h['role'])
            assert h['role'] in [p for hh, p, _, _ in uses if hh == h['hole']], 'root role path absent from AST'
            assert h.get('frame', 'F' + expected) == 'F' + expected, 'declared Frame mismatch'
            if not (actual == expected or actual == 'Literal' or actual == 'Count' and expected in ('Count', 'LenX', 'LenY')):
                raise ValueError('illegal root frame: ' + str((h['hole'], h['role'], actual, expected)))


def check_split(e51, train):
    original, selected = e51.get('original_skeleton'), e51.get('selected_skeleton')
    if not original or not selected:
        return 0
    assert len(original['bindings']) == len(selected['bindings']) == len(train), 'incomplete coupling witness support'
    olduses = {p: (h, d) for h, p, d, _ in occurrences(original['skeleton'])}
    newuses = {p: (h, d) for h, p, d, _ in occurrences(selected['skeleton'])}
    count = 0
    for oldb, newb, pair in zip(original['bindings'], selected['bindings'], train):
        ob, nb = oldb['values'], newb['values']
        for path, (h, d) in newuses.items():
            oh, od = olduses[path]
            assert nb['?' + str(h)] + d == ob['?' + str(oh)] + od, ('split/root rebase', path)
            count += 1
        assert render(original['skeleton'], ob) == pair['output']
        assert render(selected['skeleton'], nb) == pair['output']
    # Recompute the broad frame conflict instead of trusting an asserted bool.
    for item in e51.get('original_hole_provenance', []):
        assert item['observed_values_by_training_case'] == [b['values']['?' + str(item['hole'])] for b in original['bindings']]
        paths = [p for h, p, _, _ in occurrences(original['skeleton']) if h == item['hole']]
        sorts = {expected_frame(p) for p in paths}
        if ('Y' in sorts and 'LenY' in sorts) or ('X' in sorts and 'LenX' in sorts):
            assert item['coupling_class'] == 'ObservedOnly'
        for occ in item['occurrences']:
            assert structural_key(original['skeleton'], occ['role_path']) == occ['structural_role_id'], ('coupling proof', occ['role_path'])
    for item in e51.get('hole_provenance', []):
        assert item['observed_values_by_training_case'] == [b['values']['?' + str(item['hole'])] for b in selected['bindings']]
        keys = {structural_key(selected['skeleton'], occ['role_path']) for occ in item['occurrences']}
        assert (len(keys) <= 1) == (item['coupling_class'] == 'StructuralGroundedInRestrictedInterpretation')
        for occ in item['occurrences']:
            assert structural_key(selected['skeleton'], occ['role_path']) == occ['structural_role_id']
    return count


def mandatory_counterexample(mp, pairs):
    """Independent mandatory-cell check, before canvas background is filled."""
    for case, pair in enumerate(pairs):
        objs, _ = objects_of(pair['input'], mp['source_view'])
        filt = re.match(r'Filter\((colour==|colour/=|area>=)(\d+), InputObjects', mp['source'])
        if filt:
            op, n = filt.group(1), int(filt.group(2))
            objs = [o for o in objs if (o['colour'] == n if op == 'colour==' else o['colour'] != n if op == 'colour/=' else o['area'] >= n)]
        target = pair['output']
        w, h = len(target[0]), len(target)
        seen = set()
        for i, o in enumerate(objs):
            for comp in mp['components']:
                col = o['colour'] if '[source colour]' in comp else int(re.search(r'\[colour (\d+)\]', comp).group(1))
                x0, y0, x1, y1 = o['x'], o['y'], o['x'] + o['w'] - 1, o['y'] + o['h'] - 1
                bbox = {(x, y) for x in range(x0, x1 + 1) for y in range(y0, y1 + 1)}
                if comp.startswith('KeepSource'):
                    cells = o['mask']
                elif comp.startswith('FillInterior'):
                    cells = bbox - o['mask']
                else:
                    k = int(re.search(r'\((?:\+)?(\d+)\)', comp).group(1))
                    cells = {(x, y) for x in range(x0 - k, x1 + k + 1) for y in range(y0 - k, y1 + k + 1)}
                    if comp.startswith('ShellAround'):
                        cells -= bbox
                for x, y in sorted(cells):
                    why = ('InvalidOutOfCanvas' if not (0 <= x < w and 0 <= y < h) else
                           'GuaranteedOverlap' if (x, y) in seen else
                           'GuaranteedColourMismatch' if target[y][x] != col else None)
                    if why:
                        return {'necessary_condition': why, 'case': case, 'pixel': [x, y], 'object': i, 'component': comp, 'emitted': col,
                                'expected': target[y][x] if 0 <= x < w and 0 <= y < h else None}
                seen.update(cells)
    return None


def negative_controls():
    sc = {'kind': 'Canvas', 'width': {'kind': 'Lit', 'value': 5}, 'height': {'kind': 'Lit', 'value': 5}, 'background': {'kind': 'Lit', 'value': 0},
          'objects': [{'kind': 'Single', 'object': {'kind': 'Place', 'shape': {'kind': 'Rect', 'x0': {'kind': 'Lit', 'value': 0}, 'y0': {'kind': 'Lit', 'value': 0}, 'x1': {'kind': 'Hole', 'hole': 0}, 'y1': {'kind': 'Lit', 'value': 0}}, 'x': {'kind': 'Lit', 'value': 1}, 'y': {'kind': 'Lit', 'value': 1}, 'colour': {'kind': 'Lit', 'value': 2}}}]}
    prog = {'body': 'SkeletonBody', 'inputs_only': True, 'skeleton': sc, 'int_bindings': [{'hole': 0, 'expr': {'kind': 'Obj', 'view': 'LegacyView(Color0,4-connected encoder)', 'selector': 'OnlyObject', 'attr': 'Y'}}], 'colour_bindings': []}
    bad = [prog, dict(prog, case_index=0), dict(prog, target_grid=[[1]]), dict(prog, observed_values=[2]), dict(prog, observed_values_by_training_case=[2]), dict(prog, hidden_output_bytes='x')]
    rejected = 0
    for p in bad:
        try:
            validate_program(p, True, [{'hole': 0, 'role': 'object0/shape/rect/2', 'type': 'HInt'}])
        except (ValueError, AssertionError):
            rejected += 1
    assert rejected == len(bad)
    return rejected


def verify(out):
    out = Path(out).resolve()
    manifest = read(out / 'data_manifest.json')
    code = read(out / 'code_version.json')
    assert hashlib.sha256((out / 'solver.exe').read_bytes()).hexdigest() == code['binary_sha256']
    data = {}
    for t in manifest['tasks']:
        p = out / t['train_only_file']
        q = read(p)
        assert q['test'] == [] and set(q) == {'train', 'test'}
        assert hashlib.sha256(p.read_bytes()).hexdigest() == t['e51_train_only_sha256']
        data[t['task_id']] = q['train']
    results, failures = [], []
    for p in sorted(out.glob('tasks_*/*/*/stage-d-*.json')):
        if '.crashed' in p.name:
            continue
        tid, cfg = p.parent.parent.name, p.parent.name
        rec = read(p)
        row = {'task_id': tid, 'config': cfg, 'phase': p.parents[2].name, 'bound_replay_cases': 0, 'alternative_programs_replayed': 0, 'referent_signatures_replayed': 0, 'incomplete_diagnostic_assignments': 0, 'legacy_witness_cases': 0, 'split_occurrence_checks': 0, 'prune_checks': 0}
        try:
            train = data[tid]
            e5 = rec.get('output_binding') or {}
            prog = e5.get('program')
            e51 = e5.get('e51') or {}
            if prog and e5.get('status') == 'InputProgramTrainExact':
                validate_program(prog, e51.get('structural_holes', False), e5.get('holes'))
                executions = [run_bound(prog, pair['input']) for pair in train]
                before = [x[0] for x in executions]
                for i, (grid, pair) in enumerate(zip(before, train)):
                    assert grid == pair['output'], ('independent bound replay', i)
                row['bound_replay_cases'] = len(train)
                if prog['body'] == 'SkeletonBody':
                    for h in e5.get('holes', []):
                        assert len(h['observed']) == len(train)
                        assert [b['?' + str(h['hole'])] for _, b in executions] == [v['value'] for v in h['observed']], ('hole fitting target', h['hole'])
                # Mutating observations changes witness fitting, NEVER execution.
                tampered = copy.deepcopy(e5)
                for h in tampered.get('holes', []):
                    for v in h.get('observed', []):
                        v['value'] += 1
                assert [run_bound(tampered['program'], pair['input'])[0] for pair in train] == before
            if e51:
                row['split_occurrence_checks'] = check_split(e51, train)
                hole_info = {h['hole']: h for h in e5.get('holes', [])}
                for frontier in e51.get('referent_frontier', []):
                    info = hole_info[frontier['hole']]
                    for candidate in frontier['candidates']:
                        evaluate = eval_int if info['type'] == 'HInt' else eval_colour
                        values = [evaluate(candidate['expr_ast'], pair['input']) for pair in train]
                        assert values == frontier['train_signature'], ('referent signature', frontier['hole'], candidate['expr_ast'])
                        row['referent_signatures_replayed'] += 1
                for alternative in e51.get('feasible_alternatives', []):
                    program = alternative['program']
                    validate_program(program, e51.get('structural_holes', False), e5.get('holes'))
                    assert all(run_bound(program, pair['input'])[0] == pair['output'] for pair in train), 'saved feasible alternative does not fit'
                    row['alternative_programs_replayed'] += 1
                first = e51.get('first_fit_program')
                if first and first['body'] == 'SkeletonBody':
                    uses = occurrences(first['skeleton'])
                    ih = {x['hole'] for x in first['int_bindings']}
                    ch = {x['hole'] for x in first['colour_bindings']}
                    complete = all(h in (ch if colour else ih) for h, _, _, colour in uses)
                    if complete:
                        # Legacy field name: this is the first joint assignment,
                        # and may be a rejected candidate. Replay its actual outcome.
                        validate_program(first, e51.get('structural_holes', False), e5.get('holes'))
                        outcomes = []
                        for pair in train:
                            try:
                                outcomes.append(run_bound(first, pair['input'])[0] == pair['output'])
                            except ValueError:
                                outcomes.append(False)
                        if e5.get('status') == 'InputProgramTrainExact':
                            assert all(outcomes), 'first complete fitting assignment mismatch'
                        row['alternative_programs_replayed'] += 1
                    else:
                        row['incomplete_diagnostic_assignments'] += 1
            mp = e5.get('map') or {}
            accounting = mp.get('map_pruning') or {}
            if accounting:
                n, used = accounting['complete_candidate_universe'], accounting['execution_budget_used']
                assert 0 <= used <= n and accounting['remaining'] == n - used
                assert accounting['safe_rejected'] <= accounting['safe_prechecked'] <= used
                assert used == sum((mp.get('failures') or {}).values()) + int(mp.get('program') is not None) + len(mp.get('alternatives') or [])
            for witness in accounting.get('witnesses', []):
                counterexample = mandatory_counterexample(witness['program'], train)
                assert counterexample is not None, 'no independent necessary-condition counterexample'
                assert counterexample['necessary_condition'] in witness['necessary_condition'], ('wrong prune reason', counterexample)
                invalid = False
                for pair in train:
                    try:
                        invalid |= run_map(witness['program'], pair['input']) != pair['output']
                    except ValueError:
                        invalid = True
                assert invalid, 'unsafe mandatory-pixel rejection'
                row['prune_checks'] += 1
            if rec.get('train_exact'):
                ws = rec.get('execution_witnesses') or []
                grids = [json.loads(w['grid']) if isinstance(w.get('grid'), str) else w.get('grid') for w in ws]
                assert len(grids) == len(train) and all(g == pair['output'] for g, pair in zip(grids, train)), 'final execution-grid mismatch'
                if rec.get('program_kind') not in ('bound_output_skeleton', 'input_object_map'):
                    row['legacy_witness_cases'] = len(train)
        except Exception as ex:
            fail = dict(row, error=str(ex), record=str(p), replay=f'python -I scripts/verify_stage_e51.py --out "{out}" --task {tid}')
            failures.append(fail)
        results.append(row)
    universes = []
    for p in (out / 'validation').glob('map-universe-*.json'):
        q = read(p)
        accepted, rejected = set(), {identity(x) for x in q['new_rejected']}
        legacy = {identity(x) for x in q['legacy_pass']}
        for mp in q['programs']:
            key = identity(mp)
            try:
                ok = run_map(mp, q['input']) == q['output']
            except ValueError:
                ok = False
            if ok:
                accepted.add(key)
            assert not (ok and key in rejected), 'unsafe new pruning in complete small universe'
        for legacy_on in (False, True):
            for new_on in (False, True):
                subset = {key for key in accepted if (not legacy_on or key in legacy) and (not new_on or key not in rejected)}
                assert subset == accepted, ('differential AST-set mismatch', str(p), legacy_on, new_on)
        assert accepted == {identity(x) for x in q['accepted_on']} == {identity(x) for x in q['accepted_off']}
        universes.append({'file': p.name, 'universe': len(q['programs']), 'accepted_ast_count': len(accepted), 'new_rejected': len(rejected), 'four_way_ast_equality': True})
    heldout = []
    for p in (out / 'validation').glob('referent-freeze-*.json'):
        q = read(p)
        h = read(p.with_name(p.name.replace('freeze', 'heldout')))
        predictions = []
        for program in q['programs']:
            try:
                predictions.append(run_bound(program, h['input'])[0] == h['output'])
            except ValueError:
                predictions.append(False)
        assert predictions == [h['prior_correct'], h['no_prior_correct']]
        heldout.append({'seed': q['seed'], 'prior_correct': predictions[0], 'no_prior_correct': predictions[1]})
    old_heldout = []
    old_matrix = out / 'validation/e5-under-e51.json'
    if old_matrix.exists():
        reference = Path(__file__).resolve().parents[1] / 'results/stage_e5/e5-20261029-final/mechanism'
        for row in read(old_matrix):
            fixture = read(reference / f"{row['family']}-{row['seed']}.data.json")
            program = row['binding'].get('program')
            try:
                prediction = run_bound(program, fixture['heldout']['input'])[0] if program else None
                exact = prediction == fixture['heldout']['output']
            except ValueError:
                exact = False
            assert exact == row['heldout_exact'], ('old mechanism independent heldout', row['family'], row['seed'])
            old_heldout.append({'family': row['family'], 'seed': row['seed'], 'heldout_exact': exact})
    summary = {'passed': not failures, 'records': len(results), 'failures': failures, 'rows': results, 'map_small_universes': universes, 'independent_referent_heldout': heldout, 'independent_e5_heldout': old_heldout,
               'malicious_programs_rejected': negative_controls(), 'legacy_program_limit': 'execution grids checked; full independent AST interpreter for legacy programs not implemented',
               'incremental_lift_witness': 'not_run: real incremental lift NotImplemented; old lift logs are not independent minimality evidence'}
    (out / 'verification_e51.json').write_text(json.dumps(summary, indent=2), encoding='utf-8')
    print(json.dumps({k: v for k, v in summary.items() if k not in ('rows',)}, indent=2))
    return not failures


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', required=True)
    parser.add_argument('--task', help='diagnostic label; current verifier rechecks the full run for consistency')
    args = parser.parse_args()
    sys.exit(0 if verify(args.out) else 1)
