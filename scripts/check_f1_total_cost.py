"""Build/run F1 regressions, exhaustive cost oracle, and independent JSON replay.

Usage: python scripts/check_f1_total_cost.py [--ghc ghc] [--out DIR]
Writes a new validation directory; never touches frozen F1 experiments.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess

from verify_stage_f1 import run, leak_free, F1Error

ROOT = Path(__file__).resolve().parents[1]


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument('--ghc', default='ghc')
    ap.add_argument('--out', default='results/f1_total_cost/validation')
    ap.add_argument('--referents', action='store_true', help='also validate relational referents')
    args = ap.parse_args()
    out = (ROOT / args.out).resolve()
    out.mkdir(parents=True, exist_ok=True)
    temp = ROOT / 'build' / 'ghc-temp'
    temp.mkdir(parents=True, exist_ok=True)
    env = dict(os.environ, TEMP=str(temp), TMP=str(temp))
    fixtures = out / 'replay_fixtures.json'
    tests = {}
    suites = [('legacy', 'F1Main.hs', 'f1-totalcost-tests'), ('cost', 'F1CostMain.hs', 'f1-cost-oracle')]
    if args.referents:
        suites.append(('referents', 'F1ReferentMain.hs', 'f1-referent-tests'))
    for name, source, build in suites:
        exe = ROOT / 'build' / (build + ('.exe' if os.name == 'nt' else ''))
        commands = [
            [args.ghc, '-O1', '-isrc', '-itest', '-XGHC2021', '-tmpdir', str(temp),
             '-outputdir', str(ROOT / 'build' / build), 'test/' + source, '-o', str(exe)],
            [str(exe)] + ([str(fixtures)] if name == 'cost' else [str(out / 'referent_replays.json')] if name == 'referents' else [])]
        for index, command in enumerate(commands):
            result = subprocess.run(command, cwd=ROOT, env=env, capture_output=True, text=True,
                                    encoding='utf-8', errors='replace', timeout=300)
            (out / f'{name}-{index}.log').write_text(result.stdout + result.stderr, encoding='utf-8')
            if result.returncode:
                raise RuntimeError(f'{name} failed; see {out / (name + "-" + str(index) + ".log")}')
        tests[name] = sum(line.startswith('PASS ') for line in result.stdout.splitlines())
        print(f'{name}: {tests[name]} PASS', flush=True)
    data = json.loads(fixtures.read_text())
    for item in data['replays']:
        program, grid, expected = item['program'], item['input'], item['expected']
        assert leak_free(json.dumps(program))
        assert run(program, grid) == expected
        assert run(program, grid, reverse=True) == expected
    for result in data['searches']:
        assert result['optimal_in_declared_universe']
        assert result['search_status'] == 'OptimalInDeclaredUniverse'
        assert result['cost_total'] == result['description_cost'] + result['structural_penalty']
        bound = result['frontier_lower_bound']
        assert bound is None or bound > result['cost_total']
        assert not result['truncation_reasons']
    relational_replays = []
    if args.referents:
        relational_replays = json.loads((out / 'referent_replays.json').read_text())
        for item in relational_replays:
            assert leak_free(json.dumps(item['program']))
            assert run(item['program'], item['input']) == item['expected']
            assert run(item['program'], item['input'], reverse=True) == item['expected']
    # Unknown policies must fail closed, not silently use the legacy node rule.
    explicit = data['replays'][-1]
    bad = json.loads(json.dumps(explicit['program']))
    bad['shape']['interpretation_policy'] = 'UnknownPolicy'
    try:
        run(bad, explicit['input'])
    except F1Error:
        pass
    else:
        raise AssertionError('unknown interpretation policy accepted')
    paths = ['src/Synthesis/Collection/Construct/F1Search.hs',
             'src/Synthesis/Collection/Construct/F1Lang.hs', 'test/F1CostMain.hs',
             'scripts/verify_stage_f1.py', 'scripts/check_f1_total_cost.py']
    if args.referents:
        paths.append('test/F1ReferentMain.hs')
    summary = dict(tests=tests, independent_replays=len(data['replays']),
                   permutation_replays=len(data['replays']), certified_oracle_tasks=len(data['searches']),
                   relational_replays=len(relational_replays),
                   source_sha256={p: hashlib.sha256((ROOT / p).read_bytes()).hexdigest() for p in paths})
    (out / 'summary.json').write_text(json.dumps(summary, indent=2) + '\n', encoding='utf-8')
    print(f'Independent replay: {len(data["replays"])} PASS; certificate JSON: {len(data["searches"])} PASS')


if __name__ == '__main__':
    main()
