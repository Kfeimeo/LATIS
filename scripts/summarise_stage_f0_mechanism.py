import json, glob, collections, statistics, sys
O = sys.argv[1]
out = {}
for name in ('mechanism_dev', 'mechanism_eval'):
    rows = []
    for p in glob.glob(f'{O}/{name}/*-F0_*.json'):
        r = json.load(open(p, encoding='utf-8'))
        c = r.get('construct') if isinstance(r.get('construct'), dict) else {}
        fam = {f['family']: f for f in c.get('families', [])}
        rows.append(dict(family=r['family'], seed=r['seed'], config=r['config'], train=r.get('train_exact'), held=r.get('heldout_prediction_exact'), kind=r.get('program_kind'),
                         match=r.get('f0_matches_expectation'), f0=r.get('f0_status'), executed=c.get('executed'), first=c.get('first_fit_index'), firstfam=c.get('first_fit_family'),
                         prefix=c.get('prefix_rejected'), sel=c.get('selection_evaluations'), dag=(c.get('abstraction_dag') or {}).get('pruned_selections'), seconds=r.get('seconds'),
                         alts=len(c.get('alternatives') or []), obs=c.get('observed_appearance_matches'),
                         prog=(c.get('program') or {}).get('text')))
    by = collections.defaultdict(list)
    for r in rows:
        by[r['config']].append(r)
    summ = {}
    for cfg, rs in sorted(by.items()):
        fits = [r for r in rs if r['f0'] == 'ConstructTrainExact']
        summ[cfg] = dict(n=len(rs), train=sum(bool(r['train']) for r in rs), held=sum(bool(r['held']) for r in rs),
                         matched=sum(1 for r in rs if r['match'] is True), checked=sum(1 for r in rs if r['match'] is not None),
                         first_fit_sum=sum(r['first'] or 0 for r in fits), first_fit_median=statistics.median([r['first'] for r in fits]) if fits else None,
                         prefix_sum=sum(r['prefix'] or 0 for r in rs), sel_sum=sum(r['sel'] or 0 for r in rs), dag_sum=sum(r['dag'] or 0 for r in rs),
                         seconds_sum=round(sum(r['seconds'] or 0 for r in rs), 2), alts_sum=sum(r['alts'] for r in rs))
    # per family table (F0_ConstructOnly) and per family first-fit index per schedule
    fam_rows = collections.defaultdict(dict)
    for r in rs if False else rows:
        fam_rows[(r['family'], r['seed'])][r['config']] = r
    per_family = collections.defaultdict(lambda: collections.defaultdict(list))
    for (f, s), d in fam_rows.items():
        for cfg, r in d.items():
            per_family[f][cfg].append(r)
    fam_table = {}
    for f, d in per_family.items():
        co = d.get('F0_ConstructOnly', [])
        fam_table[f] = dict(f0=collections.Counter(r['f0'] for r in co), held=sum(bool(r['held']) for r in co), train=sum(bool(r['train']) for r in co), matched=sum(bool(r['match']) for r in co),
                            frozen_train=sum(bool(r['train']) for r in d.get('F0_FrozenE51', [])), frozen_held=sum(bool(r['held']) for r in d.get('F0_FrozenE51', [])),
                            integrated_held=sum(bool(r['held']) for r in d.get('F0_Integrated', [])),
                            first={cfg: [r['first'] for r in d.get(cfg, [])] for cfg in ('F0_ConstructOnly', 'F0_IndividualFirst', 'F0_NoGroupPriority', 'F0_NoSetObservation')},
                            program=sorted({r['prog'] for r in co if r['prog']})[:1])
    out[name] = dict(configs=summ, families=fam_table)
json.dump(out, open(f'{O}/mechanism_summary_f0.json', 'w', encoding='utf-8'), indent=1, default=lambda o: dict(o))
for name, d in out.items():
    print('==', name)
    for cfg, s in d['configs'].items():
        print(cfg, s)
    for f, t in sorted(d['families'].items()):
        print(' ', f, dict(t['f0']), 'train', t['train'], 'held', t['held'], 'match', t['matched'], '| frozen train/held', t['frozen_train'], t['frozen_held'], '| integ held', t['integrated_held'], '| first', t['first'])
