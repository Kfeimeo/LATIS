import json, glob, collections, sys, statistics
O = sys.argv[1]
res = {}
for cfg in ('F0_ConstructOnly', 'F0_NoGroupPriority', 'F0_Integrated'):
    rows = []
    for p in glob.glob(f'{O}/tasks_full400_60s/*/{cfg}/stage-d-{cfg}.json'):
        r = json.load(open(p, encoding='utf-8'))
        c = r.get('construct') if isinstance(r.get('construct'), dict) else None
        rows.append((p.split('\\')[-3] if '\\' in p else p.split('/')[-3], r, c))
    st = collections.Counter(); cut = collections.Counter(); rej = collections.Counter(); exec_fail = collections.Counter()
    obs_tasks = obs_solved = sel_tasks = 0; ms = []; first = {}; executed = {}; cpu = 0; noview = 0
    for tid, r, c in rows:
        if c is None:
            st['not_run(timeout)'] += 1; continue
        st[c['status']] += 1
        fam = {f['family']: f for f in c['families']}
        if c['status'] == 'BudgetTruncated':
            for f in ('GroupPreserve+Pack', 'SelectUnique+Place'):
                if fam[f]['budget_truncated']:
                    cut[f + (' (program budget)' if c['executed'] >= c['config']['program_budget'] and fam[f]['evaluated'] > 0 else ' (prefix budget)')] += 1
        for f in fam.values():
            for k, n in f['rejections'].items():
                (exec_fail if k in ('Mismatch', 'LayoutError', 'RenderError', 'SelectionError', 'AxisError', 'OrderError', 'ViewError', 'ScopeError') and f['evaluated'] else rej)[k] += n
        if c['observed_appearance_matches'] > 0:
            obs_tasks += 1; obs_solved += c['status'] == 'ConstructTrainExact'
        if c['executable_selectors'] > 0:
            sel_tasks += 1
        if not c['legal_views']:
            noview += 1
        ms.append(((r.get('phase_timings') or {}).get('f0_search') or {}).get('ms', 0))
        if c['status'] == 'ConstructTrainExact':
            first[tid] = (c['first_fit_index'], c['first_fit_family'], c['executed'], c['prefix_rejected'], len(c['alternatives']), c['program']['text'])
    res[cfg] = dict(statuses=dict(st), cut_by=dict(cut), prefix_rejection_kinds=dict(rej.most_common(12)), executed_failure_kinds=dict(exec_fail.most_common(8)),
                    tasks_with_observed_match=obs_tasks, of_which_train_exact=obs_solved, tasks_with_executable_selector=sel_tasks, no_legal_view=noview,
                    f0_search_ms_sum=round(sum(ms)), f0_search_ms_median=round(statistics.median(ms), 1) if ms else None, f0_search_ms_max=round(max(ms)) if ms else None, solved=first)
json.dump(res, open(f'{O}/full400_construct_taxonomy.json', 'w', encoding='utf-8'), indent=1)
for cfg, d in res.items():
    print('==', cfg)
    for k, v in d.items():
        if k != 'solved':
            print(' ', k, v)
    for t, v in sorted(d['solved'].items()):
        print('   solved', t, v)
