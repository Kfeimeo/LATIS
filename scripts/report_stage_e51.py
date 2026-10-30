"""Recompute E51 coverage, paired metrics and denominators from immutable JSON."""
import argparse
import csv
import hashlib
import json
from collections import Counter
from pathlib import Path


def read(p):
    return json.loads(Path(p).read_text(encoding='utf-8-sig'))


def report(out):
    out = Path(out).resolve()
    code, manifest = read(out / 'code_version.json'), read(out / 'data_manifest.json')
    all_ids = {t['task_id'] for t in manifest['tasks']}
    qids = {t['task_id'] for t in read(out / 'e4_quick40.json')['tasks']}
    assert len(all_ids) == 400 and len(qids) == 40
    assert hashlib.sha256((out / 'solver.exe').read_bytes()).hexdigest() == code['binary_sha256']
    rows, grouped = [], {}
    timer_tags = ('e4_shape_alternatives', 'e4_antiunify', 'e4_render', 'e51_joint_bind', 'e51_map_precheck', 'e51_map_render', 'e5_render')
    for p in sorted(out.glob('tasks_*/*/*/stage-d-*.json')):
        if '.crashed' in p.name:
            continue
        r = read(p)
        phase, tid, cfg = p.parents[2].name, p.parent.parent.name, p.parent.name
        e5 = r.get('output_binding') or {}
        e51 = e5.get('e51') or {}
        mp = e5.get('map') or {}
        prune = mp.get('map_pruning') or {}
        counters = r.get('counters') or {}
        row = dict(phase=phase, task_id=tid, config=cfg, status=r['status'], train_exact=bool(r.get('train_exact')), program_kind=r.get('program_kind'),
                   selected_program=r.get('program'), bound_candidate=(e5.get('program') or {}).get('text'), search_work=r.get('search_work'), first_solution_work=counters.get('first_solution_work'),
                   operator_applications=counters.get('operator_applications'), wall_seconds=r.get('wall_clock_seconds'), driver_seconds=r.get('driver_seconds'),
                   first_train_exact_seconds=r.get('first_train_exact_seconds'), e5_status=e5.get('status'), skeleton_index=e5.get('skeleton_index'), skeletons_tried=e5.get('skeletons_tried'),
                   binding_evaluated=e5.get('evaluations'), binding_generated=e5.get('candidates_generated'), binding_prechecked=e5.get('prechecked_invalid'), binding_truncated=e5.get('budget_truncated'),
                   joint_partials=e5.get('joint_partials_all_skeletons'), joint_programs=e5.get('joint_programs_all_skeletons'),
                   joint_cost=json.dumps(e51.get('selected_cost'), sort_keys=True), compatibility_penalty=e51.get('compatibility_scheduling_penalty'),
                   original_observed_only=sum(x['coupling_class'] == 'ObservedOnly' for x in e51.get('original_hole_provenance', [])),
                   map_candidates=mp.get('candidates'), map_case_renders=mp.get('rendered'), map_first_fit_fixed_index=mp.get('first_fit_index'), map_budget_used=prune.get('execution_budget_used'),
                   map_safe_checked=prune.get('safe_prechecked'), map_safe_rejected=prune.get('safe_rejected'), map_cache_hits=prune.get('cache_hits'), map_truncated=mp.get('budget_truncated'),
                   phase_timings=json.dumps(r.get('phase_timings'), sort_keys=True), exit_code=r.get('exit_code'))
        row['structure_work'] = counters.get('e5_structure_work')
        row['binding_any_branch_truncated'] = bool(e5.get('budget_truncated')) or any(b.get('truncated') for b in e51.get('branch_statuses', []))
        row['selected_skeleton_hole_splits'] = max(0, len((e51.get('selected_skeleton') or {}).get('holes', [])) - len((e51.get('original_skeleton') or {}).get('holes', []))) if e51 else None
        types = {h['hole']: h['type'] for h in e5.get('holes', [])}
        row['retained_referent_asts_selected_skeleton'] = len({(types.get(f['hole']), json.dumps(c['expr_ast'], sort_keys=True)) for f in e51.get('referent_frontier', []) for c in f['candidates']}) if e51 else None
        row['signature_evaluator_calls'] = None  # candidate visits include type rejects; do not invent exact calls
        row['e51_incremental_lift_ms'] = None  # NotImplemented
        row['old_search_ms'] = None  # no independent non-overlapping total timer in the inherited Front
        for tag in timer_tags:
            row[tag + '_ms'] = (r.get('phase_timings') or {}).get(tag, {}).get('ms', 0) if 'phase_timings' in r else None
        for k in ('rts_cpu_ns', 'rts_gc_cpu_ns', 'rts_mutator_cpu_ns', 'rts_allocated_bytes', 'rts_max_live_bytes'):
            row[k] = r.get(k)
        rows.append(row)
        grouped.setdefault(phase, {}).setdefault(cfg, {})[tid] = row
    summary = {'run': out.name, 'binary_sha256': code['binary_sha256'], 'quick40_sha256': code['quick40_sha256'], 'modes': {}, 'not_implemented': code.get('not_implemented', [])}
    numeric = ('wall_seconds', 'driver_seconds', 'rts_cpu_ns', 'rts_gc_cpu_ns', 'rts_mutator_cpu_ns', 'rts_allocated_bytes', 'search_work', 'operator_applications', 'structure_work', 'binding_evaluated', 'binding_generated', 'binding_prechecked', 'joint_partials', 'joint_programs', 'map_candidates', 'map_case_renders', 'map_budget_used', 'map_safe_checked', 'map_safe_rejected', 'map_cache_hits') + tuple(tag + '_ms' for tag in timer_tags)
    for phase, configs in grouped.items():
        expected = all_ids if phase.startswith('tasks_full400') else qids if phase.startswith('tasks_quick40') else set(code['regression26']) if phase.startswith('tasks_regression26') else None
        md = {'denominator': len(expected) if expected is not None else len(set().union(*(set(v) for v in configs.values()))), 'configs': {}}
        base = configs.get('E51_FrozenE5', {})
        for cfg, records in configs.items():
            rs = list(records.values())
            complete = set(records) == expected if expected is not None else True
            cm = {'records': len(rs), 'coverage_complete': complete, 'train_exact_observed': sum(r['train_exact'] for r in rs), 'formal_train_exact': sum(r['train_exact'] for r in rs) if complete else None,
                  'statuses': dict(Counter(r['status'] for r in rs)), 'solved_ids': sorted(t for t, r in records.items() if r['train_exact']),
                  'missing_ids': sorted(expected - records.keys()) if expected is not None else [], 'totals': {k: sum(r.get(k) or 0 for r in rs) for k in numeric},
                  'metric_coverage': {k: sum(r.get(k) is not None for r in rs) for k in numeric}, 'peak_live_bytes': max((r.get('rts_max_live_bytes') or 0 for r in rs), default=0),
                  'timeouts': sorted(t for t, r in records.items() if r['status'] == 'timeout'),
                  'map_truncated': sorted(t for t, r in records.items() if r['map_truncated']), 'binding_truncated': sorted(t for t, r in records.items() if r['binding_truncated'])}
            cm['binding_any_branch_truncated'] = sorted(t for t, r in records.items() if r['binding_any_branch_truncated'])
            cm['timer_scope_note'] = 'Completed timedForce regions only; nested timers overlap and interrupted scopes can be absent. Never sum these to CPU or infer old-search time by subtraction.'
            if base:
                common = sorted(records.keys() & base.keys())
                cm.update(intersection_with_frozen=sorted(t for t in common if records[t]['train_exact'] and base[t]['train_exact']),
                          gained_vs_frozen=sorted(t for t in common if records[t]['train_exact'] and not base[t]['train_exact']),
                          lost_vs_frozen=sorted(t for t in common if base[t]['train_exact'] and not records[t]['train_exact']),
                          changed_programs=sorted(t for t in common if records[t]['selected_program'] != base[t]['selected_program']))
                paired = [t for t in common if records[t]['status'] not in ('timeout', 'runtime_error') and base[t]['status'] not in ('timeout', 'runtime_error')]
                cm['paired_non_timeout'] = {'tasks': len(paired), **{k: {'frozen': sum(base[t].get(k) or 0 for t in paired), 'config': sum(records[t].get(k) or 0 for t in paired)} for k in ('wall_seconds', 'rts_cpu_ns', 'map_case_renders', 'binding_evaluated')}}
            md['configs'][cfg] = cm
        summary['modes'][phase] = md
    summary['Full400_NoStructuralPrior'] = 'not_run' if not any(k.startswith('tasks_full400') and 'E51_NoStructuralPrior' in v['configs'] for k, v in summary['modes'].items()) else 'see full400 mode coverage'
    validation = out / 'validation'
    if (validation / 'e51-mechanisms.json').exists():
        q = read(validation / 'e51-mechanisms.json')
        summary['new_mechanisms'] = {'passed': sum(r['pass'] for r in q['rows']), 'total': len(q['rows'])}
    if (validation / 'e5-under-e51.json').exists():
        q = read(validation / 'e5-under-e51.json')
        summary['e5_mechanisms_under_e51'] = {'passed': sum(r['pass'] for r in q), 'total': len(q), 'heldout_exact': sum(r['heldout_exact'] for r in q)}
    if (out / 'verification_e51.json').exists():
        v = read(out / 'verification_e51.json')
        summary['independent_verification'] = {k: val for k, val in v.items() if k not in ('rows',)}
    (out / 'summary_complete.json').write_text(json.dumps(summary, indent=2), encoding='utf-8')
    if rows:
        with (out / 'per_task_e51.csv').open('w', encoding='utf-8', newline='') as f:
            writer = csv.DictWriter(f, fieldnames=list(rows[0])); writer.writeheader(); writer.writerows(rows)
    lines = ['# E51 measured experiment tables', '', 'All numerators below require complete coverage of the stated denominator. Incomplete phases are labelled pending.', '', '| Phase | Config | Coverage | Train exact | Wall sum (s) | CPU sum (s) | Map case renders |', '|---|---|---:|---:|---:|---:|---:|']
    for phase, md in summary['modes'].items():
        for cfg, cm in md['configs'].items():
            value = str(cm['formal_train_exact']) + '/' + str(md['denominator']) if cm['coverage_complete'] else 'pending'
            totals = cm['totals']
            lines.append(f"| {phase} | {cfg} | {cm['records']}/{md['denominator']} | {value} | {totals['wall_seconds']:.2f} | {totals['rts_cpu_ns']/1e9:.2f} | {totals['map_case_renders']} |")
    (out / 'tables_e51.md').write_text('\n'.join(lines) + '\n', encoding='utf-8')
    print('\n'.join(lines))
    return summary


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', required=True)
    report(parser.parse_args().out)
