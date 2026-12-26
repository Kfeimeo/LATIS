"""Render the Stage E5 report tables and a JSON digest from one run directory (read-only)."""
import argparse
import csv
import json
import sys
from collections import Counter, defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
ABBREV = {'InputProgramTrainExact': 'TrainExact', 'InputFeatureUnavailable': 'FeatUnavail', 'BindingConflict': 'Conflict', 'OutputStructureUnavailable': 'NoSkeleton', 'BudgetTruncated': 'Budget', 'RenderInvalid': 'RenderInvalid', 'RenderedNoFit': 'NoFit', 'UnboundHole': 'Unbound', None: 'Off', 'None': 'Off'}
KIND = {'bound_output_skeleton': 'S', 'input_object_map': 'M', 'none': '-', 'region_program': 'R', 'content_first': 'C', 'legacy': 'L', None: '-'}


def read(p):
    return json.loads(Path(p).read_text(encoding='utf-8'))


def main():
    try:
        sys.stdout.reconfigure(encoding='utf-8')
    except Exception:  # noqa: BLE001
        pass
    p = argparse.ArgumentParser()
    p.add_argument('--out', required=True)
    a = p.parse_args()
    out = Path(a.out)
    digest = {}
    mech = out / 'mechanism' / 'matrix.json'
    if mech.exists():
        m = read(mech)
        configs, cells, detail = [], defaultdict(dict), defaultdict(list)
        for row in m:
            for r in row:
                if r['config'] not in configs:
                    configs.append(r['config'])
                cells[r['family']].setdefault(r['config'], []).append(r)
                detail[r['family']].append({k: r.get(k) for k in ('seed', 'config', 'status', 'train_exact', 'program_kind', 'heldout_prediction_exact', 'e5_status', 'e5_reason', 'e4_status', 'e5_extra_holds', 'e5_matches_expectation', 'seconds', 'expected')})
        digest['mechanism'] = detail
        print('## 机制矩阵（E5 状态 / 程序种类 S=骨架绑定 M=Map R=Region C=Content-first L=旧 / heldout 预测 ✓✗；3 seeds；期望在第 2 列）\n')
        print('| 家族 | 期望（状态 / 种类 / heldout） | ' + ' | '.join(configs) + ' |'); print('|---|---|' + '---|' * len(configs))
        for fam, by in cells.items():
            ex = next(iter(by.values()))[0].get('expected') or {}
            def cell(rs):
                return '/'.join((ABBREV.get(x.get('e5_status'), str(x.get('e5_status'))) if x.get('status') != 'timeout' else 'TIMEOUT') + KIND.get(x.get('program_kind'), '?') + ('✓' if x.get('heldout_prediction_exact') else '✗') for x in rs)
            print(f"| {fam} | {ABBREV.get(ex.get('e5_status'), ex.get('e5_status'))} / {KIND.get(ex.get('program_kind'), '?')} / {'✓' if ex.get('heldout_prediction_exact') else '✗'} | " + ' | '.join(cell(by.get(c, [])) for c in configs) + ' |')
        ofo = [r for row in m for r in row if r.get('config') == 'E5_OutputFirstOnly']
        def matches(r):
            ex = r.get('expected') or {}
            kind_ok = r.get('program_kind') == ex.get('program_kind') or (ex.get('program_kind') == 'none' and r.get('program_kind') not in ('bound_output_skeleton', 'input_object_map'))
            return r.get('e5_status') == ex.get('e5_status') and kind_ok and bool(r.get('heldout_prediction_exact')) == bool(ex.get('heldout_prediction_exact')) and bool(r.get('e5_extra_holds'))
        print(f"\n期望匹配（E5_OutputFirstOnly，含家族附加谓词）：{sum(1 for r in ofo if matches(r))}/{len(ofo)} 行；" + '；'.join(f"{c}: heldout exact {sum(1 for row in m for r in row if r['config'] == c and r.get('heldout_prediction_exact'))}/{sum(1 for row in m for r in row if r['config'] == c)}, train_exact {sum(1 for row in m for r in row if r['config'] == c and r.get('train_exact'))}" for c in configs))
        mism = [(r['family'], r['seed'], r.get('e5_status'), r.get('program_kind'), r.get('heldout_prediction_exact')) for r in ofo if not matches(r)]
        if mism:
            print('\n不匹配行：', mism)
    if (out / 'metrics.json').exists():
        met = read(out / 'metrics.json')
        digest['metrics'] = met
        for sd, md in met['modes'].items():
            print(f"\n## {sd}（{md['coverage']} 题，覆盖按 /{md['tasks']} 报告）\n")
            print('| 配置 | 记录 | train-exact | 程序种类 | 与 FrozenE4 同程序/同 exactness | 失去 | 新增 | 逐格重放 | E5 状态分布 | holes 绑定/总 | 绑定评估 / 预检跳过 / 候选 | Map 候选 / 渲染 | 预算截断题 | 配对墙钟 frozen/cfg | 峰值 live |')
            print('|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|')
            for cfg, x in md['per_config'].items():
                pw = x.get('paired_wall_vs_E5_FrozenE4') or {}
                print(f"| {cfg} | {x['records']} | {x['train_exact']} | {json.dumps(x['program_kinds'])} | {x['same_program_and_exactness_as_E5_FrozenE4']} | {x['lost_vs_FrozenE4']} | {x['gained_vs_FrozenE4']} | {x['pixel_replay_exact']} | {json.dumps(x['e5_statuses'])} | {x['e5_holes_bound']}/{x['e5_holes_total']} | {x['e5_evaluations_sum']} / {x['e5_prechecked_sum']} / {x['e5_candidates_sum']} | {x['e5_map_candidates_sum']} / {x['e5_map_rendered_sum']} | {len(x['e5_budget_truncated_tasks'])} | {pw.get('off', '—')} / {pw.get('config', '—')} | {x['peak_live_bytes']} |")
            for cfg, x in md['per_config'].items():
                if x['e5_status_by_stratum']:
                    print(f"\n{cfg} 按 Quick40 分层：")
                    for s, c in x['e5_status_by_stratum'].items():
                        print(f'- {s}: {json.dumps(c)}')
                    print(f"- E5 train-exact 任务: {x['e5_train_exact_tasks']}")
                    print(f"- 骨架绑定状态: {json.dumps(x['e5_skeleton_binding_statuses'])}；Map 状态: {json.dumps(x['e5_map_statuses'])}")
        print('\nfull400:', met['full400'], '|', met['historical_baseline_note'])
        if met.get('targeted'):
            print('\n## 定向任务表（E5_OutputFirstOnly / E5_Full）\n')
            cols = ['task_id', 'config', 'OutputSkeletonExists', 'E4Status', 'BindingGoalCount', 'InputFeatureCoverage', 'MapSourceAvailable', 'OracleProgramExecutable', 'Enumerable', 'Reached', 'TrainExact', 'ProgramKind', 'BudgetCut', 'FailureStage']
            print('| ' + ' | '.join(cols) + ' |'); print('|' + '---|' * len(cols))
            for r in sorted(met['targeted'], key=lambda r: (r['subdir'], r['task_id'], r['config'])):
                print('| ' + ' | '.join(str(r.get(c))[:90] for c in cols) + ' |')
    if (out / 'verification.json').exists():
        v = read(out / 'verification.json')
        digest['verification'] = v['summary']
        print('\n## 独立核验\n```')
        print(json.dumps(v['summary'], ensure_ascii=False, default=str)[:3000])
        print('```')
    if (out / 'per_task.csv').exists():
        csv.field_size_limit(10 ** 9)
        rows = list(csv.DictReader(open(out / 'per_task.csv', encoding='utf-8')))
        exact = [r for r in rows if r['e5_status'] == 'InputProgramTrainExact' and r['config'] in ('E5_OutputFirstOnly', 'E5_Full')]
        print('\n## E5 train-exact 程序（绑定文本）\n')
        print('| 任务 | mode | 配置 | 种类 | 绑定 / 程序 |'); print('|---|---|---|---|---|')
        seen = set()
        for r in exact:
            key = (r['task_id'], r['mode'])
            if key in seen:
                continue
            seen.add(key)
            print(f"| {r['task_id']} | {r['mode']} | {r['config']} | {r['e5_program_kind']} | {(r['e5_program'] or '')[:220].replace('|', '\\|')} |")
        digest['exact'] = [{k: r[k] for k in ('subdir', 'task_id', 'config', 'e5_program_kind', 'e5_program', 'e5_bindings')} for r in exact]
    (out / 'report_digest.json').write_text(json.dumps(digest, ensure_ascii=False, indent=1, default=str) + '\n', encoding='utf-8')


if __name__ == '__main__':
    main()
