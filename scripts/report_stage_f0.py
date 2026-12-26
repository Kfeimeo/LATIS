"""Recompute Stage F0 coverage, paired metrics, mechanism matrices and denominators from the immutable per-task JSON.

Writes per_task_f0.csv, summary_complete.json and tables_f0.md next to the run; the report quotes those tables.
"""
import argparse
import csv
import hashlib
import json
import statistics
from collections import Counter, defaultdict
from pathlib import Path


def read(p):
    return json.loads(Path(p).read_text(encoding='utf-8-sig'))


def median(xs):
    xs = [x for x in xs if x is not None]
    return round(statistics.median(xs), 2) if xs else None


def rows_of(out):
    rows = []
    timer_tags = ('f0_search', 'e51_joint_bind', 'e51_map_precheck', 'e51_map_render', 'e5_render', 'e4_shape_alternatives', 'e4_antiunify')
    for p in sorted(out.glob('tasks_*/*/*/stage-d-*.json')):
        if '.crashed' in p.name:
            continue
        r = read(p)
        phase, tid, cfg = p.parents[2].name, p.parent.parent.name, p.parent.name
        f0 = r.get('construct') if isinstance(r.get('construct'), dict) else {}
        e5 = r.get('output_binding') if isinstance(r.get('output_binding'), dict) else {}
        counters = r.get('counters') or {}
        fam = {x['family']: x for x in (f0.get('families') or [])}
        row = dict(phase=phase, task_id=tid, config=cfg, status=r['status'], train_exact=bool(r.get('train_exact')), program_kind=r.get('program_kind'), program=r.get('program'),
                   search_work=r.get('search_work'), first_solution_work=counters.get('first_solution_work'), operator_applications=counters.get('operator_applications'),
                   wall_seconds=r.get('wall_clock_seconds'), driver_seconds=r.get('driver_seconds'), first_train_exact_seconds=r.get('first_train_exact_seconds'),
                   f0_status=f0.get('status'), f0_reason=(f0.get('reason') or '')[:200], f0_program=(f0.get('program') or {}).get('text'), f0_executed=f0.get('executed'), f0_generated=f0.get('generated'),
                   f0_prefix_rejected=f0.get('prefix_rejected'), f0_renders=f0.get('renders'), f0_selection_evals=f0.get('selection_evaluations'), f0_first_fit_index=f0.get('first_fit_index'),
                   f0_first_fit_family=f0.get('first_fit_family'), f0_truncated=f0.get('budget_truncated'), f0_alternatives=len(f0.get('alternatives') or []),
                   f0_observed_matches=f0.get('observed_appearance_matches'), f0_executable_selectors=f0.get('executable_selectors'),
                   f0_dag_edges=len(((f0.get('abstraction_dag') or {}).get('proven_edges') or [])), f0_dag_pruned=(f0.get('abstraction_dag') or {}).get('pruned_selections'),
                   f0_pack_generated=(fam.get('GroupPreserve+Pack') or {}).get('generated'), f0_pack_evaluated=(fam.get('GroupPreserve+Pack') or {}).get('evaluated'), f0_pack_fits=(fam.get('GroupPreserve+Pack') or {}).get('fits'),
                   f0_place_generated=(fam.get('SelectUnique+Place') or {}).get('generated'), f0_place_evaluated=(fam.get('SelectUnique+Place') or {}).get('evaluated'), f0_place_fits=(fam.get('SelectUnique+Place') or {}).get('fits'),
                   f0_pack_rejections=json.dumps((fam.get('GroupPreserve+Pack') or {}).get('rejections')), f0_place_rejections=json.dumps((fam.get('SelectUnique+Place') or {}).get('rejections')),
                   f0_old_paths_skipped=counters.get('f0_old_paths_skipped'), f0_selected_after_old_failure=counters.get('f0_selected_after_old_failure'), f0_legal_views=len(f0.get('legal_views') or []),
                   e5_status=e5.get('status'), e5_program_kind=e5.get('program_kind'), exit_code=r.get('exit_code'))
        for tag in timer_tags:
            row[tag + '_ms'] = ((r.get('phase_timings') or {}).get(tag) or {}).get('ms', 0) if 'phase_timings' in r else None
        for k in ('rts_cpu_ns', 'rts_gc_cpu_ns', 'rts_mutator_cpu_ns', 'rts_allocated_bytes', 'rts_max_live_bytes'):
            row[k] = r.get(k)
        rows.append(row)
    return rows


def mechanism_summary(mdir):
    if not mdir.exists():
        return None
    per_cfg = defaultdict(lambda: {'instances': 0, 'train_exact': 0, 'heldout_exact': 0, 'expectation_checked': 0, 'expectation_matches': 0, 'timeouts': 0, 'rows': []})
    for p in sorted(mdir.glob('*-F0_*.json')):
        r = read(p)
        cfg = r.get('config')
        s = per_cfg[cfg]
        s['instances'] += 1
        if r.get('status') == 'timeout':
            s['timeouts'] += 1
            continue
        s['train_exact'] += bool(r.get('train_exact'))
        s['heldout_exact'] += bool(r.get('heldout_prediction_exact'))
        if r.get('f0_matches_expectation') is not None:
            s['expectation_checked'] += 1
            s['expectation_matches'] += bool(r.get('f0_matches_expectation'))
        f0 = r.get('construct') if isinstance(r.get('construct'), dict) else {}
        s['rows'].append({'family': r['family'], 'seed': r['seed'], 'f0_status': r.get('f0_status'), 'program_kind': r.get('program_kind'), 'train_exact': r.get('train_exact'), 'heldout_exact': r.get('heldout_prediction_exact'),
                          'expected': r.get('expected'), 'extra_holds': r.get('f0_extra_holds'), 'matches': r.get('f0_matches_expectation'), 'executed': f0.get('executed'), 'first_fit_index': f0.get('first_fit_index'),
                          'first_fit_family': f0.get('first_fit_family'), 'program': (f0.get('program') or {}).get('text'), 'seconds': r.get('seconds')})
    return dict(per_cfg)


def report(out):
    out = Path(out).resolve()
    code, manifest = read(out / 'code_version.json'), read(out / 'data_manifest.json')
    all_ids = {t['task_id'] for t in manifest['tasks']}
    qids = {t['task_id'] for t in read(out / 'e4_quick40.json')['tasks']}
    assert len(all_ids) == 400 and len(qids) == 40
    assert hashlib.sha256((out / 'solver.exe').read_bytes()).hexdigest() == code['binary_sha256']
    rows = rows_of(out)
    if rows:
        with (out / 'per_task_f0.csv').open('w', newline='', encoding='utf-8') as f:
            w = csv.DictWriter(f, fieldnames=list(rows[0]))
            w.writeheader(); w.writerows(rows)
    grouped = defaultdict(lambda: defaultdict(dict))
    for r in rows:
        grouped[r['phase']][r['config']][r['task_id']] = r
    expected_n = {'full400': 400, 'quick40': 40, 'regression26': len(code['regression26'])}
    summary = {'run': out.name, 'binary_sha256': code['binary_sha256'], 'quick40_sha256': code['quick40_sha256'], 'git_head': code.get('git_head'), 'modes': {}, 'full400': 'not_run',
               'previous_frozen': code.get('previous_frozen'), 'not_implemented': code.get('not_implemented'), 'integrated_policy': code.get('integrated_policy')}
    numeric = ('wall_seconds', 'rts_cpu_ns', 'rts_gc_cpu_ns', 'rts_mutator_cpu_ns', 'rts_allocated_bytes', 'search_work', 'operator_applications', 'f0_executed', 'f0_generated', 'f0_prefix_rejected', 'f0_renders', 'f0_selection_evals',
               'f0_pack_evaluated', 'f0_place_evaluated', 'f0_dag_pruned', 'f0_search_ms', 'e51_joint_bind_ms', 'e51_map_render_ms', 'e5_render_ms', 'e4_shape_alternatives_ms')
    for phase, configs in grouped.items():
        mode = phase.split('_')[1]
        n_expected = expected_n.get(mode)
        base = configs.get('F0_FrozenE51', {})
        md = {'expected_tasks': n_expected, 'configs': {}}
        for cfg, recs in configs.items():
            rs = list(recs.values())
            complete = n_expected is not None and len(rs) == n_expected
            exact = sorted(t for t, r in recs.items() if r['train_exact'])
            base_exact = sorted(t for t, r in base.items() if r['train_exact'])
            common = [t for t in recs if t in base and recs[t]['status'] not in ('timeout', 'runtime_error') and base[t]['status'] not in ('timeout', 'runtime_error')]
            c = {'records': len(rs), 'complete': complete, 'coverage': f"{len(rs)}/{n_expected}" if n_expected else str(len(rs)), 'train_exact': len(exact),
                 'train_exact_fraction': f"{len(exact)}/{n_expected}" if complete else (f"{len(exact)}/{len(rs)} (incomplete: not a /{n_expected} claim)" if n_expected else f"{len(exact)}/{len(rs)} (targeted subset)"),
                 'statuses': dict(Counter(r['status'] for r in rs)), 'program_kinds': dict(Counter(r['program_kind'] for r in rs if r['train_exact'])),
                 'timeouts': sorted(t for t, r in recs.items() if r['status'] in ('timeout', 'runtime_error')),
                 'f0_statuses': dict(Counter(r['f0_status'] for r in rs)), 'f0_train_exact_tasks': sorted(t for t, r in recs.items() if r['f0_status'] == 'ConstructTrainExact'),
                 'f0_first_fit_families': dict(Counter(r['f0_first_fit_family'] for r in rs if r['f0_first_fit_family'])), 'f0_first_fit_index_median': median([r['f0_first_fit_index'] for r in rs if r['f0_status'] == 'ConstructTrainExact']),
                 'f0_budget_truncated_tasks': sorted(t for t, r in recs.items() if r['f0_truncated']), 'f0_old_paths_skipped': sum(1 for r in rs if r['f0_old_paths_skipped']),
                 'f0_selected_after_old_failure': sum(1 for r in rs if r['f0_selected_after_old_failure']),
                 'peak_live_bytes': max((r['rts_max_live_bytes'] or 0) for r in rs) if rs else None,
                 'wall_sum': round(sum((r['wall_seconds'] or 0) for r in rs), 2), 'wall_median': median([r['wall_seconds'] for r in rs])}
            if cfg != 'F0_FrozenE51' and base:
                c['gained_vs_FrozenE51'] = sorted(set(exact) - set(base_exact))
                c['lost_vs_FrozenE51'] = sorted(set(base_exact) - set(exact))
                c['intersection_with_FrozenE51'] = len(set(exact) & set(base_exact))
                c['changed_programs_among_common_exact'] = sorted(t for t in set(exact) & set(base_exact) if recs[t]['program'] != base[t]['program'])
                c['paired_non_timeout'] = {'common': len(common)}
                for k in numeric:
                    a = sum((base[t][k] or 0) for t in common); b = sum((recs[t][k] or 0) for t in common)
                    c['paired_non_timeout'][k] = {'FrozenE51': a, cfg: b, 'ratio': round(b / a, 4) if a else None}
            nt = [r for r in rs if r['status'] not in ('timeout', 'runtime_error')]
            c['non_timeout_sums'] = {k: sum((r[k] or 0) for r in nt) for k in numeric}
            c['non_timeout_records'] = len(nt)
            md['configs'][cfg] = c
        summary['modes'][phase] = md
        if mode == 'full400':
            summary['full400'] = phase
    # formal Full400 claim only when both mandatory configurations have 400 records
    f400 = summary['modes'].get(summary['full400'], {}).get('configs', {}) if summary['full400'] != 'not_run' else {}
    summary['full400_mandatory_complete'] = all(f400.get(c, {}).get('complete') for c in ('F0_FrozenE51', 'F0_Integrated'))
    summary['full400_configs_not_run'] = [c for c in ('F0_ConstructOnly', 'F0_NoGroupPriority') if not f400.get(c, {}).get('complete')]
    summary['mechanism'] = {name: mechanism_summary(out / name) for name in ('mechanism_dev', 'mechanism_eval')}
    ver = out / 'verification_f0.json'
    if ver.exists():
        v = read(ver)
        summary['verification'] = {k: v[k] for k in v if k != 'records'}
    (out / 'summary_complete.json').write_text(json.dumps(summary, indent=1), encoding='utf-8')
    (out / 'tables_f0.md').write_text(tables(summary), encoding='utf-8')
    print(json.dumps({ph: {c: {k: v[k] for k in ('coverage', 'train_exact', 'program_kinds', 'gained_vs_FrozenE51', 'lost_vs_FrozenE51', 'timeouts') if k in v} for c, v in md['configs'].items()} for ph, md in summary['modes'].items()}, indent=1))


def tables(s):
    lines = ['<!-- generated by scripts/report_stage_f0.py; do not edit by hand -->', '']
    lines.append('| Phase | Config | Coverage | Train exact | Timeouts | F0 train-exact | Old paths skipped | Wall sum (s) | CPU sum (s) | F0 executed sum | F0 search ms sum |')
    lines.append('|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|')
    for ph, md in s['modes'].items():
        for cfg, c in md['configs'].items():
            nt = c['non_timeout_sums']
            lines.append(f"| {ph} | {cfg} | {c['coverage']} | {c['train_exact_fraction']} | {len(c['timeouts'])} | {len(c['f0_train_exact_tasks'])} | {c['f0_old_paths_skipped']} | {c['wall_sum']} | {round(nt['rts_cpu_ns'] / 1e9, 2)} | {nt['f0_executed']} | {round(nt['f0_search_ms'], 1)} |")
    lines.append('')
    lines.append('| Phase | Config | Gained vs FrozenE51 | Lost vs FrozenE51 | Intersection | Changed programs (common exact) | Paired wall ratio | Paired CPU ratio | Paired common |')
    lines.append('|---|---|---|---|---:|---|---:|---:|---:|')
    for ph, md in s['modes'].items():
        for cfg, c in md['configs'].items():
            if 'gained_vs_FrozenE51' in c:
                pn = c['paired_non_timeout']
                lines.append(f"| {ph} | {cfg} | {', '.join(c['gained_vs_FrozenE51']) or '—'} | {', '.join(c['lost_vs_FrozenE51']) or '—'} | {c['intersection_with_FrozenE51']} | {', '.join(c['changed_programs_among_common_exact']) or '—'} | {pn['wall_seconds']['ratio']} | {pn['rts_cpu_ns']['ratio']} | {pn['common']} |")
    lines.append('')
    lines.append('| Phase | Config | F0 statuses | First-fit families | First-fit index median | Budget truncated | Pack executed sum | Place executed sum | Prefix rejected sum | Selection evals sum | DAG pruned sum |')
    lines.append('|---|---|---|---|---:|---:|---:|---:|---:|---:|---:|')
    for ph, md in s['modes'].items():
        for cfg, c in md['configs'].items():
            nt = c['non_timeout_sums']
            lines.append(f"| {ph} | {cfg} | {json.dumps(c['f0_statuses'])} | {json.dumps(c['f0_first_fit_families'])} | {c['f0_first_fit_index_median']} | {len(c['f0_budget_truncated_tasks'])} | {nt['f0_pack_evaluated']} | {nt['f0_place_evaluated']} | {nt['f0_prefix_rejected']} | {nt['f0_selection_evals']} | {nt['f0_dag_pruned']} |")
    lines.append('')
    for name, m in (s.get('mechanism') or {}).items():
        if not m:
            continue
        lines.append(f'### {name}')
        lines.append('')
        lines.append('| Config | Instances | Train exact | Heldout exact | Expectation matches | Timeouts |')
        lines.append('|---|---:|---:|---:|---:|---:|')
        for cfg, c in m.items():
            em = f"{c['expectation_matches']}/{c['expectation_checked']}" if c['expectation_checked'] else 'n/a (old solver or integrated: reported only)'
            lines.append(f"| {cfg} | {c['instances']} | {c['train_exact']} | {c['heldout_exact']} | {em} | {c['timeouts']} |")
        lines.append('')
        construct_only = m.get('F0_ConstructOnly')
        if construct_only:
            lines.append('| Family | Seed | F0 status | Kind | Heldout exact | Extra holds | Matches | Executed | First fit (family) | Program |')
            lines.append('|---|---:|---|---|---|---|---|---:|---|---|')
            for r in construct_only['rows']:
                lines.append(f"| {r['family']} | {r['seed']} | {r['f0_status']} | {r['program_kind']} | {r['heldout_exact']} | {r['extra_holds']} | {r['matches']} | {r['executed']} | {r['first_fit_index']} ({r['first_fit_family']}) | {(r['program'] or '—')[:110]} |")
            lines.append('')
    return '\n'.join(lines) + '\n'


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--out', required=True)
    args = ap.parse_args()
    report(args.out)


if __name__ == '__main__':
    main()
