"""Stage E51 train-only paired experiment driver (prepare / run / report).

Modes (`run --mode`):
  quick40       the frozen manifests/e4_quick40.json (40 tasks, same hash as E4); default configs
                E51_FrozenE5,E5_OutputFirstOnly,E51_Full (60 s)
  regression26  the 26 tasks solved by E3.1 (E31_Full rows of the frozen run); default configs E51_FrozenE5,E51_Full (300 s)
  mechanism     handled by the solver binary (`binding-mechanism`), see run_stage_e51.ps1 / .sh
  full400       REFUSED unless --full400 is passed explicitly (never the default)
Same protocol as run_stage_e4.py (one frozen solver.exe, train-only task files, one process per (task, config),
in-process timeout + 10 s watchdog, -M2g, eventlog). Runs live under results/stage_e51/<run_id>; the E4/E3.1
directories are read for the regression26 list and the data hash but never written.
"""
import argparse
import csv
import json
import os
import platform
import shutil
import statistics
import subprocess
import sys
import time
import zipfile
from collections import Counter
from concurrent.futures import ThreadPoolExecutor, as_completed
from datetime import datetime, timezone
from pathlib import Path
from types import SimpleNamespace

sys.path.insert(0, str(Path(__file__).resolve().parent))
import arc_train_only as base  # noqa: E402
from run_stage_e31 import progress_line, source_diff_vs_e3, RTS  # noqa: E402
from run_stage_e4 import quick40_ids, regression26_ids, one, e4_fields, phase_ms, read, write, sha, MANIFEST, E31_RUN  # noqa: E402

ROOT = base.ROOT
E4_RUN = ROOT / 'results/stage_e5/e5-20261029-final'
DEFAULT_CONFIGS = {'quick40': ['E51_FrozenE5','E51_Full','E51_NoStructuralPrior'], 'regression26': ['E51_FrozenE5','E51_Full'], 'full400': ['E51_FrozenE5','E51_Full']}
ALL_CONFIGS = ['E51_FrozenE5','E51_StructuralHolesOnly','E51_JointReferentsOnly','E51_IncrementalLiftOnly','E51_MapPruneOnly','E51_Full','E51_NoStructuralPrior','E51_NoMapSafePrune','E51_EagerAntiUnify','E51_LiftWitnessOnly','E51_OutputFirstOnly']
# Audit judgement (docs/audit/LATIS_STAGE_E5_AUDIT.md §6 and the report): is the human-readable oracle program
# expressible in the bounded E5 grammar? Manual column; everything else in the targeted table is measured.
TARGETED = {
    '543a7ed5': 'yes (Map): KeepSource; ShellAround 1 colour 3; FillInterior colour 4 over InputObjects@UniformBorderColor; the audit predicted a shell overlap, refuted by the run (no two shells share a pixel on the training pairs)',
    'bb43febb': 'yes: Map(KeepSource; FillInterior colour 2, InputObjects)',
    'b94a9452': 'partial: skeleton with holes on size/colours; colours of the two input objects must be swapped (colour selectors available)',
    '2dc579da': 'partial: region attributes (UniqueContentWithObjects) + smallest-object colour/position',
    '25d8a9c8': 'no: needs a per-row uniformity predicate (InputFeatureUnavailable)',
    '27a28665': 'no: needs a pattern classifier (InputFeatureUnavailable)',
    'e50d258f': 'no: panel choice needs CountColor/ArgMax (E6)',
}


def guard_out(out):
    out = Path(out).resolve()
    assert out.is_relative_to((ROOT / 'results' / 'stage_e51').resolve()), 'runs live under results/stage_e51/<run_id>'
    return out


def prepare(args):
    out = guard_out(args.out)
    if (out / 'data_manifest.json').exists():
        raise RuntimeError('existing immutable batch; use run/report or a new --out')
    ids, manifest40 = quick40_ids()
    # Reuse audited train-only bytes, without deserialising official test fields.
    reference = ROOT / 'results/stage_e5/e5-20261029-final'
    manifest = read(reference / 'data_manifest.json')
    assert manifest['task_count'] == 400 and manifest['parse_ok_count'] == 400
    for task in manifest['tasks']:
        src = reference / task['train_only_file']
        obj = read(src)
        assert obj['test'] == [] and set(obj) == {'train','test'}
        dest = out / task['train_only_file']
        dest.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(src, dest)
        task['e51_train_only_sha256'] = sha(dest)
    manifest['e51_train_only_source'] = str(reference.relative_to(ROOT))
    write(out / 'data_manifest.json', manifest)
    code = {'binary':args.binary, 'git_head':base.git('rev-parse','HEAD').strip(), 'git_status_porcelain':base.git('status','--porcelain'),
            'budgets': {'workers':args.workers, 'search_work_budgets':'unchanged entry defaults; actual Config Show recorded per task'}}
    shutil.copyfile(MANIFEST, out / 'e4_quick40.json')
    shutil.copyfile(args.binary, out / 'solver.exe')
    (out / 'solver.exe').chmod((out / 'solver.exe').stat().st_mode | 0o111)
    previous = {'run': str(E4_RUN.relative_to(ROOT)), 'binary_sha256': read(E4_RUN / 'code_version.json')['binary_sha256']} if (E4_RUN / 'code_version.json').exists() else None
    code.update(run_id=out.name, frozen_binary='solver.exe', binary_sha256=sha(out / 'solver.exe'), all_configs=ALL_CONFIGS, default_configs=DEFAULT_CONFIGS,
                compiler=subprocess.check_output([args.ghc, '--version'], text=True).strip(), os=platform.platform(), python=sys.version, cpu_count=os.cpu_count(),
                feature_stage='Stage E51: structural occurrence splits, bounded joint referents, mandatory Map pixels; E51_FrozenE5 == E5_Full in the SAME binary',
                quick40_sha256=manifest40['task_ids_sha256'], quick40_file='e4_quick40.json', regression26=regression26_ids(), previous_frozen=previous,
                source_diff_vs_e3_snapshot=source_diff_vs_e3(), targeted_tasks=TARGETED)
    code['budgets'].update(rts_max_heap='2g', hard_kill_grace_s=10,
                           e51='Actual BindConfig: 20000 evaluations/hole; frontier 24 intensional ASTs; minimum scan 2048 until 24 fits, at most 20000; beam 32; 6 E4 alternatives plus best, each split and compatibility; Map 3000 complete programs considered including safe rejects, unchanged candidate universe; Add range 3; IncrementalLift and lazy Shape/Map NotImplemented')
    with zipfile.ZipFile(out / 'source_snapshot.zip', 'w', zipfile.ZIP_DEFLATED) as z:
        for folder in ('src', 'app', 'test', 'scripts', 'docs', 'manifests'):
            for path in sorted((ROOT / folder).rglob('*')):
                if path.suffix in ('.hs', '.py', '.ps1', '.sh', '.md', '.js', '.html', '.json') and 'results' not in path.parts:
                    z.write(path, path.relative_to(ROOT))
        z.write(ROOT / 'latis.cabal', 'latis.cabal')
    code['source_archive_sha256'] = sha(out / 'source_snapshot.zip')
    code['manifest_sha256'] = sha(out / 'data_manifest.json')
    code['ranking_weights'] = {'frame_conversions':12,'cross_role_reads':6,'unjustified_coupling':8,'compatibility_scheduling':64,'beam':32,'referent_frontier':24,'minimum_scan':2048,'seeds':[1,2,3]}
    code['not_implemented'] = ['real incremental MinimalLift', 'lazy Shape alternatives', 'lazy Map enumeration', 'general geometric constraint solver', 'independent AST interpreter for all legacy program kinds']
    code['unsupported_config_aliases'] = {'E51_IncrementalLiftOnly':'NotImplemented; exact FrozenE5 alias', 'E51_LiftWitnessOnly':'negative control; E5 eager induction with post-hoc witness', 'E51_EagerAntiUnify':'Full with post-hoc lift logging disabled; not a true incremental comparison'}
    (out / 'git.diff').write_text(base.git('diff'), encoding='utf-8')
    write(out / 'code_version.json', code)
    print('prepared', out, 'quick40', manifest40['task_ids_sha256'][:16])


def run(args):
    out = guard_out(args.out)
    manifest = read(out / 'data_manifest.json')
    code = read(out / 'code_version.json')
    binary = (out / code['frozen_binary']).resolve()
    assert sha(binary) == code['binary_sha256'], 'frozen binary changed'
    if args.mode == 'full400' and not args.full400:
        raise SystemExit('full400 is a milestone run: pass --full400 explicitly (default scripts never run 400 x configs)')
    if args.mode == 'quick40':
        ids, m40 = quick40_ids()
        assert m40['task_ids_sha256'] == code['quick40_sha256'], 'Quick40 manifest differs from the one frozen with this run'
    elif args.mode == 'regression26':
        ids = code['regression26']
    else:
        ids = [t['task_id'] for t in manifest['tasks']]
    if args.tasks:
        ids = [t for t in ids if t in set(args.tasks.split(','))] if args.mode != 'targeted' else args.tasks.split(',')
    tasks = [t for t in manifest['tasks'] if t['task_id'] in set(ids)]
    assert len(tasks) == len(ids)
    configs = args.configs.split(',') if args.configs else DEFAULT_CONFIGS[args.mode]
    subdir = f'tasks_{args.mode}_{args.timeout_ms // 1000}s'
    for t in tasks:
        path = (out / t['train_only_file']).resolve()
        assert path.is_relative_to(out.resolve()) and read(path)['test'] == []
    meta_path = out / 'run_meta.json'
    meta = read(meta_path) if meta_path.exists() else {'phases': []}
    phase = {'phase': args.mode, 'subdir': subdir, 'configs': configs, 'tasks': len(tasks), 'workers': args.workers, 'cpu_count': os.cpu_count(), 'timeout_ms': args.timeout_ms, 'rts': ' '.join(RTS),
             'started_utc': datetime.now(timezone.utc).isoformat()}
    start = time.monotonic()
    done = skipped = 0
    exact = Counter()
    # Creating a common parent concurrently can race the Windows sandbox ACL
    # propagation. Prepare all directories serially before worker submission.
    for task in tasks:
        for config in configs:
            (out / subdir / task['task_id'] / config).mkdir(parents=True, exist_ok=True)
    with ThreadPoolExecutor(max_workers=args.workers) as pool:
        futures = [pool.submit(one, out, binary, t, c, subdir, args.timeout_ms) for t in tasks for c in configs]
        total = len(futures)
        print(progress_line(0, total, start, f'{len(tasks)} tasks x {len(configs)} configs, {args.workers} workers, {args.timeout_ms // 1000}s'), flush=True)
        for f in as_completed(futures):
            tid, cfg, status, was_skipped = f.result()
            done += 1
            skipped += was_skipped
            if status == 'train_exact':
                exact[cfg] += 1
            if done % 5 == 0 or done == total or (not was_skipped and status in ('train_exact', 'runtime_error', 'timeout')):
                print(progress_line(done, total, start, f'last {tid} {cfg} {status}; train-exact ' + ' '.join(f'{c}={n}' for c, n in sorted(exact.items()))), flush=True)
    phase.update(finished_utc=datetime.now(timezone.utc).isoformat(), wall_clock_seconds=time.monotonic() - start, resumed_skipped=skipped)
    meta['phases'].append(phase)
    write(meta_path, meta)


# ---------------------------------------------------------------- report

def e5_fields(rec):
    e5 = rec.get('output_binding')
    keys = ('e5_status', 'e5_reason', 'e5_program', 'e5_program_kind', 'e5_skeleton_status', 'e5_skeleton_binding_status', 'e5_holes', 'e5_holes_bound', 'e5_bindings', 'e5_evaluations', 'e5_prechecked', 'e5_candidates',
            'e5_skeletons_tried', 'e5_skeleton_index', 'e5_map_status', 'e5_map_candidates', 'e5_map_rendered', 'e5_map_failures', 'e5_map_source_available', 'e5_lift_events', 'e5_budget_truncated', 'e5_conflicts', 'e5_prediction_ready', 'e5_first_fit_index')
    if not isinstance(e5, dict):
        return {k: None for k in keys}
    holes = e5.get('holes') or []
    mp = e5.get('map') or {}
    prog = e5.get('program') or {}
    first = None
    counters = rec.get('counters') or {}
    if counters.get('e5_first_fit_candidate_index') is not None:
        first = int(counters['e5_first_fit_candidate_index'])
    return {'e5_status': e5.get('status'), 'e5_reason': (e5.get('reason') or '')[:300], 'e5_program': prog.get('text'), 'e5_program_kind': e5.get('program_kind'), 'e5_skeleton_status': e5.get('skeleton_status'),
            'e5_skeleton_binding_status': e5.get('skeleton_binding_status'), 'e5_holes': len(holes), 'e5_holes_bound': sum(1 for h in holes if h.get('status') == 'bound'),
            'e5_bindings': json.dumps({f"?{h['hole']}": h.get('binding') for h in holes}), 'e5_evaluations': e5.get('evaluations'), 'e5_prechecked': e5.get('prechecked_invalid'), 'e5_candidates': e5.get('candidates_generated'),
            'e5_skeletons_tried': e5.get('skeletons_tried'), 'e5_skeleton_index': e5.get('skeleton_index'), 'e5_map_status': mp.get('status'), 'e5_map_candidates': mp.get('candidates'), 'e5_map_rendered': mp.get('rendered'),
            'e5_map_failures': json.dumps(mp.get('failures')) if mp else None, 'e5_map_source_available': mp.get('source_available'), 'e5_lift_events': len(e5.get('minimal_lift') or []),
            'e5_budget_truncated': e5.get('budget_truncated') or bool(mp.get('budget_truncated')), 'e5_conflicts': len(e5.get('conflicts') or []), 'e5_prediction_ready': e5.get('prediction_ready'), 'e5_first_fit_index': first}


def targeted_row(row):
    """The targeted-task table of the report: measured columns from one record."""
    sk = row['e5_skeleton_status']
    status = row['e5_status']
    exists = sk in ('StructureVerifiedAllOutputs', 'StructureVerifiedSubset')
    cov = f"{row['e5_holes_bound']}/{row['e5_holes']}" if row['e5_holes'] is not None else None
    enumerable = bool(exists) or bool(row['e5_map_candidates'])
    reached = row['e5_status'] == 'InputProgramTrainExact'
    failure = None if reached else (row['e5_skeleton_binding_status'] if row['e5_map_status'] in (None, 'MapSourceUnavailable') else f"{row['e5_skeleton_binding_status']} then map {row['e5_map_status']}")
    return {'task_id': row['task_id'], 'config': row['config'], 'OutputSkeletonExists': exists, 'E4Status': sk, 'BindingGoalCount': row['e5_holes'], 'InputFeatureCoverage': cov,
            'MapSourceAvailable': row['e5_map_source_available'], 'OracleProgramExecutable': TARGETED.get(row['task_id'], 'not audited'), 'Enumerable': enumerable, 'Reached': reached,
            'TrainExact': row['train_exact'], 'ProgramKind': row['e5_program_kind'], 'BudgetCut': row['e5_budget_truncated'], 'FailureStage': failure, 'status': status, 'wall_seconds': row['wall_seconds']}


def report(args):
    out = guard_out(args.out)
    manifest = read(out / 'data_manifest.json')
    code = read(out / 'code_version.json')
    train = {t['task_id']: read(out / t['train_only_file'])['train'] for t in manifest['tasks']}
    m40 = read(out / 'e4_quick40.json')
    stratum = {x['task_id']: x['stratum'] for x in m40['tasks']}
    rows = []
    subdirs = sorted(p.name for p in out.glob('tasks_*') if p.is_dir())
    for sd in subdirs:
        for p in (out / sd).glob('*/*/stage-d-*.json'):
            if '.crashed' in p.name:
                continue
            r = read(p)
            tid, cfg = p.parent.parent.name, p.parent.name
            ws = r.get('execution_witnesses') or []
            grids = [json.loads(w['grid']) if isinstance(w.get('grid'), str) else w.get('grid') for w in ws]
            pixel_ok = (len(grids) == len(train[tid]) and all(g == pr['output'] for g, pr in zip(grids, train[tid]))) if r.get('train_exact') else None
            row = {'subdir': sd, 'mode': sd.split('_')[1], 'timeout_s': sd.rsplit('_', 1)[1], 'task_id': tid, 'config': cfg, 'stratum': stratum.get(tid), 'status': r['status'], 'train_exact': r.get('train_exact'),
                   'program_kind': r.get('program_kind'), 'program_text': r.get('program'), 'search_work': r.get('search_work'), 'wall_seconds': r.get('wall_clock_seconds'), 'rts_max_live_bytes': r.get('rts_max_live_bytes'),
                   'pixel_replay_exact': pixel_ok, 'e5_render_ms': phase_ms(r, 'e5_render'), 'e4_shape_alternatives_ms': phase_ms(r, 'e4_shape_alternatives'), 'detail': (r.get('detail') or '')[:200]}
            row.update(e4_fields(r))
            row.update(e5_fields(r))
            rows.append(row)
    rows.sort(key=lambda x: (x['subdir'], x['task_id'], x['config']))
    with (out / 'per_task.csv').open('w', newline='', encoding='utf-8') as f:
        w = csv.DictWriter(f, fieldnames=list(rows[0]))
        w.writeheader(); w.writerows(rows)
    metrics = {'run': code['run_id'], 'binary_sha256': code['binary_sha256'], 'quick40_sha256': code['quick40_sha256'], 'modes': {}, 'full400': 'not_run', 'targeted': [],
               'historical_baseline_note': 'E5 historical Quick40 was 11/40, not 29/400. Full400 measured only when every config has all 400 records; summary_complete.json enforces denominators.'}
    for sd in subdirs:
        sub = [r for r in rows if r['subdir'] == sd]
        cfgs = sorted({r['config'] for r in sub})
        by = {(r['task_id'], r['config']): r for r in sub}
        tasks = sorted({r['task_id'] for r in sub})
        off = {t: by.get((t, 'E51_FrozenE5')) for t in tasks}
        md = {'tasks': len(tasks), 'configs': cfgs, 'coverage': f'{len(tasks)}/{len(tasks)}', 'per_config': {}}
        for cfg in cfgs:
            rs = [by[(t, cfg)] for t in tasks if (t, cfg) in by]
            same_prog = sum(1 for r in rs if off.get(r['task_id']) and off[r['task_id']]['program_text'] == r['program_text'] and off[r['task_id']]['train_exact'] == r['train_exact'])
            lost = sorted(r['task_id'] for r in rs if off.get(r['task_id']) and off[r['task_id']]['train_exact'] and not r['train_exact'])
            gained = sorted(r['task_id'] for r in rs if off.get(r['task_id']) and not off[r['task_id']]['train_exact'] and r['train_exact'])
            md['per_config'][cfg] = {
                'records': len(rs), 'train_exact': sum(1 for r in rs if r['train_exact']), 'statuses': dict(Counter(r['status'] for r in rs)), 'program_kinds': dict(Counter(r['program_kind'] for r in rs if r['train_exact'])),
                'same_program_and_exactness_as_E51_FrozenE5': same_prog if cfg != 'E51_FrozenE5' else None, 'lost_vs_FrozenE4': lost if cfg != 'E51_FrozenE5' else None, 'gained_vs_FrozenE4': gained if cfg != 'E51_FrozenE5' else None,
                'pixel_replay_exact': sum(1 for r in rs if r['pixel_replay_exact']),
                'e5_statuses': dict(Counter(r['e5_status'] for r in rs)), 'e5_skeleton_binding_statuses': dict(Counter(r['e5_skeleton_binding_status'] for r in rs)), 'e5_map_statuses': dict(Counter(r['e5_map_status'] for r in rs)),
                'e5_status_by_stratum': {s: dict(Counter(r['e5_status'] for r in rs if r['stratum'] == s)) for s in sorted({r['stratum'] for r in rs if r['stratum']})},
                'e5_train_exact_tasks': sorted(r['task_id'] for r in rs if r['e5_status'] == 'InputProgramTrainExact'),
                'e5_prediction_ready_true': sum(1 for r in rs if r['e5_prediction_ready'] is True),
                'e5_holes_total': sum(r['e5_holes'] or 0 for r in rs), 'e5_holes_bound': sum(r['e5_holes_bound'] or 0 for r in rs),
                'e5_evaluations_sum': sum(r['e5_evaluations'] or 0 for r in rs), 'e5_prechecked_sum': sum(r['e5_prechecked'] or 0 for r in rs), 'e5_candidates_sum': sum(r['e5_candidates'] or 0 for r in rs),
                'e5_map_candidates_sum': sum(r['e5_map_candidates'] or 0 for r in rs), 'e5_map_rendered_sum': sum(r['e5_map_rendered'] or 0 for r in rs),
                'e5_budget_truncated_tasks': sorted(r['task_id'] for r in rs if r['e5_budget_truncated']), 'e5_lift_events_sum': sum(r['e5_lift_events'] or 0 for r in rs),
                'e4_statuses': dict(Counter(r['e4_status'] for r in rs)),
                'wall_seconds_sum': round(sum(r['wall_seconds'] or 0 for r in rs), 1), 'wall_seconds_median': round(statistics.median([r['wall_seconds'] or 0 for r in rs]), 2) if rs else None,
                'e5_render_ms_sum': round(sum(r['e5_render_ms'] or 0 for r in rs), 1), 'e4_shape_alternatives_ms_sum': round(sum(r['e4_shape_alternatives_ms'] or 0 for r in rs), 1),
                'peak_live_bytes': max((r['rts_max_live_bytes'] or 0) for r in rs) if rs else None}
            if 'E51_FrozenE5' in cfgs and cfg != 'E51_FrozenE5':
                common = [t for t in tasks if (t, cfg) in by and off.get(t) and by[(t, cfg)]['status'] not in ('timeout', 'runtime_error') and off[t]['status'] not in ('timeout', 'runtime_error')]
                a = sum(off[t]['wall_seconds'] or 0 for t in common); b = sum(by[(t, cfg)]['wall_seconds'] or 0 for t in common)
                md['per_config'][cfg]['paired_wall_vs_E51_FrozenE5'] = {'common': len(common), 'off': round(a, 1), 'config': round(b, 1), 'ratio': (b / a) if a else None}
        metrics['modes'][sd] = md
        if sd.startswith('tasks_full400'):
            metrics['full400'] = sd
        for r in sub:
            if r['config'] in ('E5_OutputFirstOnly', 'E51_Full') and (r['task_id'] in TARGETED or r['e4_status'] in ('StructureVerifiedAllOutputs', 'StructureVerifiedSubset')):
                metrics['targeted'].append(dict(subdir=sd, **targeted_row(r)))
    write(out / 'metrics.json', metrics)
    with (out / 'targeted_tasks.csv').open('w', newline='', encoding='utf-8') as f:
        if metrics['targeted']:
            w = csv.DictWriter(f, fieldnames=list(metrics['targeted'][0]))
            w.writeheader(); w.writerows(metrics['targeted'])
    print(json.dumps({sd: {c: {k: v[k] for k in ('records', 'train_exact', 'program_kinds', 'same_program_and_exactness_as_E51_FrozenE5', 'lost_vs_FrozenE4', 'gained_vs_FrozenE4', 'e5_statuses')} for c, v in md['per_config'].items()} for sd, md in metrics['modes'].items()}, indent=1))


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument('command', choices=['prepare', 'run', 'report'])
    p.add_argument('--out', required=True)
    p.add_argument('--binary', default=str(ROOT / ('build/latis-stage-e51.exe' if os.name == 'nt' else 'build/latis-stage-e51')))
    p.add_argument('--ghc', default=os.environ.get('LATIS_GHC', 'E:/ghcup/ghc/9.10.3/bin/ghc.exe' if os.name == 'nt' else 'ghc'))
    p.add_argument('--workers', type=int, default=4)
    p.add_argument('--mode', choices=['quick40', 'regression26', 'full400', 'targeted'], default='quick40')
    p.add_argument('--configs', default='')
    p.add_argument('--tasks', default='', help='comma-separated task ids (filters quick40/regression26; defines the set for --mode targeted)')
    p.add_argument('--timeout-ms', type=int, default=60000)
    p.add_argument('--full400', action='store_true', help='explicit milestone switch; without it mode full400 is refused')
    args = p.parse_args()
    if args.command == 'report':
        from report_stage_e51 import report as report_e51
        report_e51(args.out)
    else:
        {'prepare': prepare, 'run': run}[args.command](args)


if __name__ == '__main__':
    main()
