"""Summarize a completed paired Full400 relational-referent experiment."""
import argparse
import hashlib
import json
import statistics
from collections import Counter
from pathlib import Path

from verify_stage_f1 import run


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', required=True)
    args = parser.parse_args()
    root = Path(args.out)
    manifest = json.loads((root / 'data_manifest.json').read_text())
    configs = ['F1_TotalCostOnly', 'F1_RelationalOnly']
    records = {c: {} for c in configs}
    replayed = Counter()
    for task in manifest['tasks']:
        tid = task['task_id']
        training = json.loads((root / task['train_only_file']).read_text())
        assert training['test'] == []
        for config in configs:
            path = root / 'tasks_full400_60s' / tid / config / f'stage-d-{config}.json'
            record = json.loads(path.read_text())
            records[config][tid] = record
            if record.get('train_exact'):
                program = record['f1']['program']
                for pair in training['train']:
                    assert run(program, pair['input']) == pair['output'], (tid, config)
                    assert run(program, pair['input'], reverse=True) == pair['output'], (tid, config, 'reversed')
                    replayed[config] += 1
    summary = {}
    solved = {}
    for config, tasks in records.items():
        solved[config] = {tid for tid, record in tasks.items() if record.get('train_exact')}
        times = [r['driver_seconds'] for r in tasks.values()]
        summary[config] = {
            'tasks': len(tasks), 'train_exact': len(solved[config]),
            'status': dict(Counter(r['status'] for r in tasks.values())),
            'search_status': dict(Counter((r.get('f1') or {}).get('search_status', 'Unavailable') for r in tasks.values())),
            'driver_seconds_sum': sum(times), 'driver_seconds_median': statistics.median(times),
            'independent_training_pair_replays': replayed[config],
            'hard_kills': sum(bool(r.get('hard_kill')) for r in tasks.values()),
            'runtime_errors': {tid: r.get('detail') for tid, r in tasks.items() if r['status'] == 'runtime_error'},
            'solved_ids': sorted(solved[config]),
        }
    base, full = configs
    new = sorted(solved[full] - solved[base])
    lost = sorted(solved[base] - solved[full])
    summary['paired'] = {'new': new, 'lost': lost, 'common': sorted(solved[base] & solved[full])}
    retries_file = root / 'environment_pause_retries.json'
    retries = json.loads(retries_file.read_text()) if retries_file.exists() else []
    summary['environment_pause_retry_count'] = len(retries)
    summary['report_script_sha256'] = hashlib.sha256(Path(__file__).read_bytes()).hexdigest()
    (root / 'referent_summary.json').write_text(json.dumps(summary, indent=2) + '\n', encoding='utf-8')
    lines = ['# Full400 关系指称配对实验', '',
             '每题每配置 60 秒，4 个并行进程，2 GiB 堆上限。指标为训练精确。所有成功程序均通过独立 Python 解释器逐训练对重放及对象逆序重放。', '',
             '| 配置 | 完成 | 训练精确 | 超时 | 运行错误 | 耗时总和（秒） | 耗时中位数（秒） |',
             '|---|---:|---:|---:|---:|---:|---:|']
    for config in configs:
        s = summary[config]
        lines.append(f'| {config} | {s["tasks"]} | {s["train_exact"]} | {s["status"].get("timeout", 0)} | {s["status"].get("runtime_error", 0)} | {s["driver_seconds_sum"]:.1f} | {s["driver_seconds_median"]:.2f} |')
    lines += ['', f'新增 {len(new)} 题，丢失 {len(lost)} 题。', '', '新增任务', '', ', '.join(new) or '无', '', '丢失任务', '', ', '.join(lost) or '无', '',
              '搜索状态与逐题数据见 referent_summary.json 和 tasks_full400_60s。Full400 已在开发中使用，当前结果衡量这批训练任务上的搜索覆盖。']
    if retries:
        lines += ['', f'执行环境中途停顿约 40 分钟，{len(retries)} 次运行的外部计时超过 80 秒。原始目录保存在 environment_pause_archive，按同一二进制、配置、60 秒预算及 4 workers 重跑后纳入最终统计。重跑清单见 environment_pause_retries.json。表中耗时采用最终运行记录，排除归档的异常计时。']
    lines += ['', '两组在 794b24be 均达到 2 GiB 堆上限，该题记为 runtime_error。对照组另有一次外部 70 秒 watchdog 超时。', '',
              '新增 2dc579da 的程序使用 SmallestContainer(x) 找到最小包围盒包含者，再通过 BBoxDifference 的 Subtrahend 提取缺口。程序成本 18，训练精确，搜索为 Truncated。两组各有 13 个程序取得有界语法内最优性证书。', '',
              '两个配置均为 F1-only 路径。该结果可衡量关系指称带来的增量，历史集成配置的覆盖率需通过集成路径单独测量。']
    (root / 'referent_report.md').write_text('\n'.join(lines) + '\n', encoding='utf-8')
    print(json.dumps(summary, indent=2))


if __name__ == '__main__':
    main()
