"""Stage F0 train-only paired experiment driver (prepare / run / report).

Modes (`run --mode`):
  quick40       the frozen manifests/e4_quick40.json (40 tasks); default configs
                F0_FrozenE51,F0_ConstructOnly,F0_Integrated (60 s)
  regression26  the 26 tasks solved by E3.1; default configs F0_FrozenE51,F0_Integrated (300 s)
  mechanism     handled by the solver binary (`construct-mechanism`), see run_stage_f0.ps1 / .sh
  full400       REFUSED unless --full400 is passed explicitly (never the default); formal configs
                F0_FrozenE51,F0_Integrated (mandatory), F0_ConstructOnly, F0_NoGroupPriority
Same protocol as run_stage_e51.py (one frozen solver.exe, train-only task files, one process per (task, config),
in-process timeout + 10 s watchdog, -M2g -T -l-au, eventlog). Runs live under results/stage_f0/<run_id>; the E5.1
directory is read for the train-only bytes and the data hash but never written.
"""
import argparse
import json
import os
import platform
import shutil
import subprocess
import sys
import time
import zipfile
from collections import Counter
from concurrent.futures import ThreadPoolExecutor, as_completed
from datetime import datetime, timezone
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import arc_train_only as base  # noqa: E402
from run_stage_e31 import progress_line, RTS  # noqa: E402
from run_stage_e4 import quick40_ids, regression26_ids, one, read, write, sha, MANIFEST  # noqa: E402

ROOT = base.ROOT
E51_RUN = ROOT / 'results/stage_e51/e51-20261030-final2'
DEFAULT_CONFIGS = {'quick40': ['F0_FrozenE51', 'F0_ConstructOnly', 'F0_Integrated'], 'regression26': ['F0_FrozenE51', 'F0_Integrated'], 'full400': ['F0_FrozenE51', 'F0_Integrated']}
ALL_CONFIGS = ['F0_FrozenE51', 'F0_ConstructOnly', 'F0_Integrated', 'F0_NoGroupPriority', 'F0_IndividualFirst', 'F0_NoRelationAxis', 'F0_NoSetObservation', 'F0_NoSemanticDAG', 'F0_IntegratedNoGroupPriority']


def guard_out(out):
    out = Path(out).resolve()
    assert out.is_relative_to((ROOT / 'results' / 'stage_f0').resolve()), 'runs live under results/stage_f0/<run_id>'
    return out


def prepare(args):
    out = guard_out(args.out)
    if (out / 'data_manifest.json').exists():
        raise RuntimeError('existing immutable batch; use run/report or a new --out')
    ids, manifest40 = quick40_ids()
    # Reuse the audited E5.1 train-only bytes (test=[]), without deserialising official test fields.
    manifest = read(E51_RUN / 'data_manifest.json')
    assert manifest['task_count'] == 400 and manifest['parse_ok_count'] == 400
    for task in manifest['tasks']:
        src = E51_RUN / task['train_only_file']
        obj = read(src)
        assert obj['test'] == [] and set(obj) == {'train', 'test'}
        dest = out / task['train_only_file']
        dest.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(src, dest)
        assert sha(dest) == task['train_only_sha256'], task['task_id']
        task['f0_train_only_sha256'] = sha(dest)
    manifest['f0_train_only_source'] = str(E51_RUN.relative_to(ROOT))
    write(out / 'data_manifest.json', manifest)
    code = {'binary': args.binary, 'git_head': base.git('rev-parse', 'HEAD').strip(), 'git_status_porcelain': base.git('status', '--porcelain'),
            'budgets': {'workers': args.workers, 'search_work_budgets': 'unchanged entry defaults; actual Config Show recorded per task'}}
    shutil.copyfile(MANIFEST, out / 'e4_quick40.json')
    shutil.copyfile(args.binary, out / 'solver.exe')
    (out / 'solver.exe').chmod((out / 'solver.exe').stat().st_mode | 0o111)
    previous = {'run': str(E51_RUN.relative_to(ROOT)), 'binary_sha256': read(E51_RUN / 'code_version.json')['binary_sha256'], 'full400_train_exact': '41/400 for E51_FrozenE5 and E51_Full'}
    code.update(run_id=out.name, frozen_binary='solver.exe', binary_sha256=sha(out / 'solver.exe'), all_configs=ALL_CONFIGS, default_configs=DEFAULT_CONFIGS,
                compiler=subprocess.check_output([args.ghc, '--version'], text=True).strip(), os=platform.platform(), python=sys.version, cpu_count=os.cpu_count(),
                feature_stage='Stage F0: constructive Scene -> Scene search (GroupPreserve+Pack, SelectUnique+Place) before the unchanged E51_Full paths; F0_FrozenE51 == E51_Full in the SAME binary',
                quick40_sha256=manifest40['task_ids_sha256'], quick40_file='e4_quick40.json', regression26=regression26_ids(), previous_frozen=previous)
    code['budgets'].update(rts_max_heap='2g', hard_kill_grace_s=10,
                           f0='ConstructConfig: program budget 2000 executed complete programs per task (each up to n training renders); gaps 0..3; 24 conjunctions; 3 alternatives; priority slice 75 percent; schedule GroupFirst (NoGroupPriority = FairInterleave); the E5.1 budgets are unchanged and start after the construct search')
    code['integrated_policy'] = 'F0_Integrated: the construct search runs first; a train-exact construction is selected and the E5/old paths are NOT entered for that task (f0_old_paths_skipped=1); otherwise the unchanged E51_Full paths run within the same 60 s task limit. When the old paths also fail the construct program is never consulted again (it had already failed).'
    code['not_implemented'] = ['MapEach+Construct constructor (E5 Map is the old-engine comparison only)', 'GroupPreserve+Transform', 'Compose/MultiSource', 'semantic order between complete programs (Unknown)', 'non-AlignMin alignment, negative gaps', 'latent output decomposition explanations', 'real incremental MinimalLift (E5.1 legacy)']
    with zipfile.ZipFile(out / 'source_snapshot.zip', 'w', zipfile.ZIP_DEFLATED) as z:
        for folder in ('src', 'app', 'test', 'scripts', 'docs', 'manifests'):
            for path in sorted((ROOT / folder).rglob('*')):
                if path.suffix in ('.hs', '.py', '.ps1', '.sh', '.md', '.js', '.html', '.json') and 'results' not in path.parts:
                    z.write(path, path.relative_to(ROOT))
        z.write(ROOT / 'latis.cabal', 'latis.cabal')
    code['source_archive_sha256'] = sha(out / 'source_snapshot.zip')
    code['manifest_sha256'] = sha(out / 'data_manifest.json')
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


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument('command', choices=['prepare', 'run', 'report'])
    p.add_argument('--out', required=True)
    p.add_argument('--binary', default=str(ROOT / ('build/latis-stage-f0.exe' if os.name == 'nt' else 'build/latis-stage-f0')))
    p.add_argument('--ghc', default=os.environ.get('LATIS_GHC', 'E:/ghcup/ghc/9.10.3/bin/ghc.exe' if os.name == 'nt' else 'ghc'))
    p.add_argument('--workers', type=int, default=4)
    p.add_argument('--mode', choices=['quick40', 'regression26', 'full400', 'targeted'], default='quick40')
    p.add_argument('--configs', default='')
    p.add_argument('--tasks', default='', help='comma-separated task ids (filters quick40/regression26; defines the set for --mode targeted)')
    p.add_argument('--timeout-ms', type=int, default=60000)
    p.add_argument('--full400', action='store_true', help='explicit milestone switch; without it mode full400 is refused')
    args = p.parse_args()
    if args.command == 'report':
        from report_stage_f0 import report as report_f0
        report_f0(args.out)
    else:
        {'prepare': prepare, 'run': run}[args.command](args)


if __name__ == '__main__':
    main()
