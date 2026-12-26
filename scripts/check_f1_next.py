#!/usr/bin/env python3
"""Independent replay of the F1 extension semantics (geometry operators, multi-layer scenes).

The Haskell test binary exports replay cases (scene JSON, input grid, its own output or
error); this script runs every case through the independent Python interpreter in
verify_stage_f1.py and compares.  It reads no search state and no reference output other
than the exported Haskell result it is checking against.

  python3 scripts/check_f1_next.py [--out DIR]     build test/F1NextMain.hs, run it, replay
  python3 scripts/check_f1_next.py --cases FILE    replay an existing export only
"""
import argparse
import json
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / 'scripts'))
import verify_stage_f1 as V  # noqa: E402


def replay(cases):
    rows, ok = [], True
    for c in cases:
        try:
            got, err = V.run(c['scene'], c['input']), None
        except V.F1Error as e:
            got, err = None, str(e)
        expected = c['expected']
        if expected is None:
            good = got is None                      # both interpreters must reject
        else:
            good = got == expected
        # layers are unordered and bindings unordered: the reverse extraction order agrees
        if good and expected is not None:
            good = V.run(c['scene'], c['input'], reverse=True) == expected
        ok &= good
        rows.append({'name': c['name'], 'agrees': good, 'haskell_error': c.get('expected_error'), 'python_error': err})
    return ok, rows


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--cases')
    ap.add_argument('--out', default=str(ROOT / 'results' / 'f1-next-check'))
    a = ap.parse_args()
    out = Path(a.out)
    if a.cases:
        cases_path = Path(a.cases)
    else:
        out.mkdir(parents=True, exist_ok=True)
        binary, cases_path = out / 'f1-next-tests', out / 'replay_cases.json'
        subprocess.run(['ghc', '-O1', '-isrc', '-itest', '-XGHC2021', '-w', '-outputdir', str(out / 'obj'), '-o', str(binary), 'test/F1NextMain.hs'],
                       cwd=ROOT, check=True, stdout=subprocess.DEVNULL)
        r = subprocess.run([str(binary), '--export', str(cases_path)], cwd=ROOT, capture_output=True, text=True)
        (out / 'unit_tests.log').write_text(r.stdout + r.stderr)
        print(r.stdout.strip().splitlines()[-1] if r.stdout.strip() else 'no test output')
        if r.returncode != 0:
            print('Haskell unit tests failed; see', out / 'unit_tests.log')
            return 1
    data = json.loads(cases_path.read_text())
    ok, rows = replay(data['cases'])
    for row in rows:
        if not row['agrees']:
            print('DISAGREE', json.dumps(row))
    print(f"replay: {sum(r['agrees'] for r in rows)}/{len(rows)} cases agree ({data['language'].split(':')[0]})")
    if not a.cases:
        (out / 'replay_report.json').write_text(json.dumps({'all_agree': ok, 'cases': rows}, indent=1))
    return 0 if ok else 1


if __name__ == '__main__':
    sys.exit(main())
