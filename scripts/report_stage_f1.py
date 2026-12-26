"""Recompute Stage F1 coverage, paired metrics, F1-vs-F0 language comparison, search statistics, Shape-algebra
statistics, ablations and mechanism matrices from the immutable per-task / per-instance JSON.

Writes per_task_f1.csv, summary_f1.json and tables_f1.md next to the run; the report quotes those tables.
"""
import argparse
import csv
import json
import statistics
from collections import Counter, defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
F0_RUN = ROOT / 'results/stage_f0/f0-20261030-final3'


def read(p):
    return json.loads(Path(p).read_text(encoding='utf-8-sig'))


def med(xs):
    xs = [x for x in xs if x is not None]
    return round(statistics.median(xs), 2) if xs else None


def rows_of(out):
    rows = []
    for p in sorted(out.glob('tasks_*/*/*/stage-d-*.json')):
        r = read(p)
        phase, tid, cfg = p.parents[2].name, p.parent.parent.name, p.parent.name
        f1 = r.get('f1') if isinstance(r.get('f1'), dict) else {}
        c = r.get('counters') or {}
        sh = f1.get('shape_algebra') or {}
        rej = f1.get('rejections') or {}
        rows.append(dict(
            phase=phase, task_id=tid, config=cfg, status=r['status'], train_exact=bool(r.get('train_exact')), program_kind=r.get('program_kind'),
            wall_seconds=r.get('wall_clock_seconds'), driver_seconds=r.get('driver_seconds'), timed_out=r['status'] == 'timeout',
            rts_cpu_s=(r.get('rts_cpu_ns') or 0) / 1e9 if r.get('rts_cpu_ns') else None, rts_max_live_mib=(r.get('rts_max_live_bytes') or 0) / 2**20 if r.get('rts_max_live_bytes') else None,
            rts_alloc_gb=(r.get('rts_allocated_bytes') or 0) / 1e9 if r.get('rts_allocated_bytes') else None,
            f1_status=f1.get('status'), f1_program=f1.get('program_text'), f1_cost=f1.get('cost_total'), f1_shape_cost=f1.get('cost_shape'),
            f1_checks=f1.get('checks'), f1_verifications=f1.get('verifications'), f1_work=f1.get('work_units'), f1_first_fit_check=f1.get('first_fit_check'),
            f1_first_fit_verifications=f1.get('first_fit_verifications'), f1_first_fit_priority=f1.get('first_fit_priority'), f1_alternatives=len(f1.get('alternatives') or []),
            f1_truncation=','.join(f1.get('truncation_reasons') or []), f1_layers=json.dumps(f1.get('expanded_per_cost_layer') or {}),
            f1_rej_type=sum(int(v) for k, v in rej.items() if k.startswith('type:')), f1_rej_algebra=sum(int(v) for k, v in rej.items() if k.startswith('algebra:') and k != 'algebra:OEMerged'),
            f1_rej_output=sum(int(v) for k, v in rej.items() if k.startswith('output:')), f1_oe_merged=int(rej.get('algebra:OEMerged', 0)), f1_rejections=json.dumps(rej),
            f1_skeletons=f1.get('skeletons'), f1_scopes=f1.get('scopes'), f1_bank_entries=f1.get('bank_entries'), f1_combinations=f1.get('combinations'),
            f1_gated=f1.get('features_gated'), f1_merged_equivalent=f1.get('equivalent_features_merged'),
            shape_masks=sh.get('distinct_masks'), shape_minimal=sh.get('minimal_in_universe'), shape_bounded=sh.get('bounded_best'), shape_above=sh.get('above_budget'), shape_too_large=sh.get('too_large'),
            shape_tied=sh.get('masks_with_tied_minimal_asts'), shape_asts=sh.get('minimal_asts_total'), shape_hist=json.dumps(sh.get('min_leaves_histogram') or {}), shape_roots=json.dumps(sh.get('root_forms') or {}),
            shape_nonmin_requests=sh.get('non_minimal_requests'), shape_nonmin_successes=sh.get('non_minimal_successes'), shape_work=sh.get('work'),
            f1_old_paths_skipped=c.get('f1_old_paths_skipped'), f1_search_ms=((r.get('phase_timings') or {}).get('f1_search') or {}).get('ms'),
            f0_search_ms=((r.get('phase_timings') or {}).get('f0_search') or {}).get('ms'), exit_code=r.get('exit_code')))
    return rows


def f0_reference():
    """F0 final3 Full400 records: train-exact sets per config (read-only)."""
    p = F0_RUN / 'per_task_f0.csv'
    csv.field_size_limit(10**9)
    sets = defaultdict(set)
    for x in csv.DictReader(open(p, encoding='utf-8')):
        if x['phase'] == 'tasks_full400_60s' and x['train_exact'] == 'True':
            sets[x['config']].add(x['task_id'])
    return sets


def mechanism_summary(mdir):
    if not mdir.exists():
        return None
    per = defaultdict(lambda: Counter())
    fam = defaultdict(lambda: defaultdict(Counter))
    for p in sorted(mdir.glob('*-F1_*.json')):
        r = read(p)
        cfg = r['config']
        k = per[cfg]
        k['instances'] += 1
        if r.get('status') == 'timeout':
            k['timeouts'] += 1
            continue
        k['train_exact'] += r.get('train_exact', False)
        k['heldout_exact'] += r.get('heldout_prediction_exact', False)
        if r.get('matches_expectation') is not None:
            k['expectation_checked'] += 1
            k['expectation_matches'] += r['matches_expectation']
        f = r['family']
        fam[f][cfg]['train'] += r.get('train_exact', False)
        fam[f][cfg]['held'] += r.get('heldout_prediction_exact', False)
        fam[f][cfg]['n'] += 1
        fam[f][cfg]['match'] += bool(r.get('matches_expectation'))
        m = (r.get('f1_metrics') or {})
        k['checks'] += int(m.get('f1_checks', 0)); k['work'] += int(m.get('f1_work', 0))
        k['first_fit_check_sum'] += max(0, int(m.get('f1_first_fit_check', -1)))
        k['merged_equivalent'] += int(m.get('f1_merged_equivalent', 0)); k['gated'] += int(m.get('f1_gated', 0))
        k['nonmin_requests'] += int(m.get('f1_nonmin_requests', 0)); k['nonmin_successes'] += int(m.get('f1_nonmin_successes', 0))
        k['seconds_x100'] += int(100 * float(r.get('seconds', 0)))
    return {'per_config': {c: dict(v) for c, v in per.items()}, 'per_family': {f: {c: dict(v) for c, v in d.items()} for f, d in fam.items()}}


def f0_mechanism_summary(mdir):
    if not mdir.exists():
        return None
    per = defaultdict(Counter)
    for p in sorted(mdir.glob('*-F1_*.json')):
        r = read(p)
        k = per[r['config']]
        k['instances'] += 1
        k['train_exact'] += r.get('train_exact', False)
        k['heldout_exact'] += r.get('heldout_prediction_exact', False)
    return {c: dict(v) for c, v in per.items()}


def report(out):
    out = Path(out)
    rows = rows_of(out)
    if rows:
        with open(out / 'per_task_f1.csv', 'w', newline='', encoding='utf-8') as fh:
            w = csv.DictWriter(fh, fieldnames=list(rows[0].keys()))
            w.writeheader(); w.writerows(rows)
    by = defaultdict(dict)
    for r in rows:
        by[(r['phase'], r['config'])][r['task_id']] = r
    summary = {'phases': {}}
    f0sets = f0_reference()
    tables = ['# Stage F1 tables (recomputed by scripts/report_stage_f1.py)\n']
    for phase in sorted({r['phase'] for r in rows}):
        cfgs = sorted({c for (p, c) in by if p == phase})
        tables.append(f'\n## {phase}\n\n| config | coverage | train exact | timeouts | F1 program solves | F1 TrainExact / NoFit / Truncated | wall sum s | CPU sum s | median F1 ms | max live MiB |\n|---|---:|---:|---:|---:|---|---:|---:|---:|---:|')
        ph = {}
        for cfg in cfgs:
            d = by[(phase, cfg)]
            st = Counter(r['f1_status'] for r in d.values() if r['f1_status'])
            ex = sorted(t for t, r in d.items() if r['train_exact'])
            row = dict(coverage=len(d), train_exact=len(ex), train_exact_ids=ex, timeouts=sum(r['timed_out'] for r in d.values()),
                       f1_solves=sorted(t for t, r in d.items() if r['program_kind'] == 'constructive_f1_scene' and r['train_exact']),
                       f1_status=dict(st), wall=round(sum(r['wall_seconds'] or 0 for r in d.values()), 1), cpu=round(sum(r['rts_cpu_s'] or 0 for r in d.values()), 1),
                       median_f1_ms=med([r['f1_search_ms'] for r in d.values() if r['f1_search_ms'] is not None]),
                       max_live=round(max([r['rts_max_live_mib'] or 0 for r in d.values()] or [0]), 1))
            ph[cfg] = row
            tables.append(f"| {cfg} | {row['coverage']} | **{row['train_exact']}** | {row['timeouts']} | {len(row['f1_solves'])} | {st.get('F1TrainExact', 0)} / {st.get('NoFitInBoundedGrammar', 0)} / {st.get('BudgetTruncated', 0)} | {row['wall']} | {row['cpu']} | {row['median_f1_ms']} | {row['max_live']} |")
        # paired comparisons
        base = set(ph.get('F1_Base', {}).get('train_exact_ids', []))
        comps = {}
        for cfg in cfgs:
            s = set(ph[cfg]['train_exact_ids'])
            comps[cfg] = {'added_vs_F1_Base': sorted(s - base), 'lost_vs_F1_Base': sorted(base - s)}
        if 'full400' in phase:
            f0int, f0only = f0sets.get('F0_Integrated', set()), f0sets.get('F0_ConstructOnly', set())
            for cfg in cfgs:
                s = set(ph[cfg]['train_exact_ids'])
                comps[cfg].update(added_vs_F0_Integrated_record=sorted(s - f0int), lost_vs_F0_Integrated_record=sorted(f0int - s))
            for cfg in ('F1_FullOnly', 'F1_ConstructOnly'):
                if cfg in ph:
                    s = set(ph[cfg]['train_exact_ids'])
                    comps[cfg].update(language_vs_F0_ConstructOnly={'new': sorted(s - f0only), 'overlap': sorted(s & f0only), 'lost': sorted(f0only - s)})
            # paired cost on tasks where neither config timed out
            pair = {}
            if 'F1_Base' in ph:
                for cfg in cfgs:
                    common = [t for t in by[(phase, cfg)] if t in by[(phase, 'F1_Base')] and not by[(phase, cfg)][t]['timed_out'] and not by[(phase, 'F1_Base')][t]['timed_out']]
                    pair[cfg] = {'tasks': len(common), 'wall': round(sum(by[(phase, cfg)][t]['wall_seconds'] or 0 for t in common), 1), 'base_wall': round(sum(by[(phase, 'F1_Base')][t]['wall_seconds'] or 0 for t in common), 1),
                                 'cpu': round(sum(by[(phase, cfg)][t]['rts_cpu_s'] or 0 for t in common), 1), 'base_cpu': round(sum(by[(phase, 'F1_Base')][t]['rts_cpu_s'] or 0 for t in common), 1)}
            summary.setdefault('paired_cost', {})[phase] = pair
        summary['phases'][phase] = {'configs': ph, 'comparisons': comps}
        tables.append('\n| config | added vs F1_Base | lost vs F1_Base |\n|---|---|---|')
        for cfg in cfgs:
            tables.append(f"| {cfg} | {' '.join(comps[cfg]['added_vs_F1_Base']) or '-'} | {' '.join(comps[cfg]['lost_vs_F1_Base']) or '-'} |")
        # search statistics per F1 config
        tables.append('\n| config | F1 attempted | checks sum | verifications sum | work sum (M) | rejections type / algebra / output | OE merged | gated | merged equiv. | first-fit cost median | first-fit checks median |\n|---|---:|---:|---:|---:|---|---:|---:|---:|---:|---:|')
        for cfg in cfgs:
            d = [r for r in by[(phase, cfg)].values() if r['f1_status'] in ('F1TrainExact', 'NoFitInBoundedGrammar', 'BudgetTruncated')]
            if not d:
                continue
            ff = [r for r in d if r['f1_status'] == 'F1TrainExact']
            tables.append(f"| {cfg} | {len(d)} | {sum(int(r['f1_checks'] or 0) for r in d)} | {sum(int(r['f1_verifications'] or 0) for r in d)} | {round(sum(int(r['f1_work'] or 0) for r in d) / 1e6, 1)} | "
                          f"{sum(r['f1_rej_type'] for r in d)} / {sum(r['f1_rej_algebra'] for r in d)} / {sum(r['f1_rej_output'] for r in d)} | {sum(r['f1_oe_merged'] for r in d)} | {sum(int(r['f1_gated'] or 0) for r in d)} | {sum(int(r['f1_merged_equivalent'] or 0) for r in d)} | "
                          f"{med([float(r['f1_cost']) for r in ff if r['f1_cost'] is not None])} | {med([float(r['f1_first_fit_check']) for r in ff if r['f1_first_fit_check'] is not None])} |")
            layers = Counter()
            for r in d:
                for k, v in json.loads(r['f1_layers']).items():
                    layers[int(k)] += int(v)
            trunc = Counter(x for r in d for x in (r['f1_truncation'] or '').split(',') if x)
            summary['phases'][phase]['configs'][cfg].update(expanded_per_cost_layer=dict(sorted(layers.items())), truncation_reasons=dict(trunc),
                                                            rejection_kinds=dict(sum((Counter({k: int(v) for k, v in json.loads(r['f1_rejections']).items()}) for r in d), Counter())))
        # Shape algebra (sidecar / search)
        for cfg in cfgs:
            d = [r for r in by[(phase, cfg)].values() if r['shape_masks'] is not None and r['f1_status'] is not None]
            if d:
                hist = Counter(); roots = Counter()
                for r in d:
                    for k, v in json.loads(r['shape_hist']).items():
                        hist[k] += int(v)
                    for k, v in json.loads(r['shape_roots']).items():
                        roots[k] += int(v)
                summary['phases'][phase]['configs'][cfg]['shape'] = {
                    'tasks': len(d), 'distinct_masks': sum(int(r['shape_masks'] or 0) for r in d), 'minimal_in_universe': sum(int(r['shape_minimal'] or 0) for r in d),
                    'bounded_best': sum(int(r['shape_bounded'] or 0) for r in d), 'above_budget': sum(int(r['shape_above'] or 0) for r in d), 'too_large': sum(int(r['shape_too_large'] or 0) for r in d),
                    'masks_with_ties': sum(int(r['shape_tied'] or 0) for r in d), 'minimal_asts': sum(int(r['shape_asts'] or 0) for r in d), 'min_leaves_histogram': dict(hist), 'root_forms': dict(roots),
                    'non_minimal_requests': sum(int(r['shape_nonmin_requests'] or 0) for r in d), 'non_minimal_successes': sum(int(r['shape_nonmin_successes'] or 0) for r in d)}
    # mechanisms
    for name in ('mechanism_dev', 'mechanism_eval'):
        summary[name] = mechanism_summary(out / name)
    for name in ('f0mechanism_dev', 'f0mechanism_eval'):
        summary[name] = f0_mechanism_summary(out / name)
    for name in ('mechanism_dev', 'mechanism_eval'):
        ms = summary.get(name)
        if not ms:
            continue
        tables.append(f'\n## {name}\n\n| config | instances | train exact | heldout exact | expectations met | timeouts | checks | work (M) | first-fit check sum | merged equiv. | non-min requests / successes |\n|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|')
        for cfg, k in sorted(ms['per_config'].items()):
            exp = f"{k.get('expectation_matches', 0)}/{k.get('expectation_checked', 0)}" if k.get('expectation_checked') else 'report only'
            tables.append(f"| {cfg} | {k.get('instances', 0)} | {k.get('train_exact', 0)} | {k.get('heldout_exact', 0)} | {exp} | {k.get('timeouts', 0)} | {k.get('checks', 0)} | {round(k.get('work', 0) / 1e6, 2)} | {k.get('first_fit_check_sum', 0)} | {k.get('merged_equivalent', 0)} | {k.get('nonmin_requests', 0)} / {k.get('nonmin_successes', 0)} |")
        cols = ['F1_FullOnly', 'F1_ConstructOnly', 'F1_FullOnly_NoMul', 'F1_FullOnly_NoMono8', 'F1_FullOnly_NoRefinement', 'F1_Base']
        tables.append('\n| family | ' + ' | '.join(cols) + ' |\n|---|' + '---|' * len(cols))
        for f, d in sorted(ms['per_family'].items()):
            tables.append(f'| {f} | ' + ' | '.join(f"{d.get(c, {}).get('train', 0)}/{d.get(c, {}).get('held', 0)}/{d.get(c, {}).get('n', 0)}" for c in cols) + ' |')
        tables.append('\n(cells: train exact / heldout exact / instances)')
    for name in ('f0mechanism_dev', 'f0mechanism_eval'):
        if summary.get(name):
            tables.append(f'\n## {name} (frozen F0 mechanism set under F1 configs)\n\n| config | instances | train exact | heldout exact |\n|---|---:|---:|---:|')
            for cfg, k in sorted(summary[name].items()):
                tables.append(f"| {cfg} | {k.get('instances', 0)} | {k.get('train_exact', 0)} | {k.get('heldout_exact', 0)} |")
    (out / 'summary_f1.json').write_text(json.dumps(summary, indent=1), encoding='utf-8')
    (out / 'tables_f1.md').write_text('\n'.join(tables) + '\n', encoding='utf-8')
    print('\n'.join(tables[:60]))


if __name__ == '__main__':
    ap = argparse.ArgumentParser()
    ap.add_argument('out')
    report(ap.parse_args().out)
