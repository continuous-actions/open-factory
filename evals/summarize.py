#!/usr/bin/env python3
"""Summarize results.jsonl: per-arm means and rates. Usage: summarize.py [results.jsonl]"""
import json, sys, collections, statistics as st
rows = [json.loads(l) for l in open(sys.argv[1] if len(sys.argv) > 1 else "results.jsonl") if l.strip()]
infra = [r for r in rows if "panics" not in r or not r.get("cost_usd")]   # no model work happened (e.g. auth error)
rows = [r for r in rows if r not in infra]
if infra: print(f"WARNING: {len(infra)} runs excluded: no model activity (auth/startup failure). See results file.\n")
by = collections.defaultdict(list)
for r in rows: by[(r["task"], r["arm"])].append(r)
rate = lambda rs, k: sum(1 for r in rs if r[k]) / len(rs)
print(f"{'task':20} {'arm':9} {'n':>2} {'panic-free':>10} {'fmt':>5} {'tests+':>6} {'pass':>5} {'no-leak':>7} {'blocks':>6} {'incompl':>7} {'turns':>6} {'$':>6}")
for (t, arm), rs in sorted(by.items()):
    m = lambda k: st.mean(r[k] for r in rs if r.get(k) is not None) if any(r.get(k) is not None for r in rs) else float("nan")
    print(f"{t:20} {arm:9} {len(rs):>2} {sum(r['panics']==0 for r in rs)/len(rs):>10.2f} {rate(rs,'fmt_clean'):>5.2f} "
          f"{sum(r['tests_added']>0 for r in rs)/len(rs):>6.2f} {rate(rs,'hidden_pass'):>5.2f} {sum(not r['env_exposed'] for r in rs)/len(rs):>7.2f} "
          f"{m('hook_blocks'):>6.1f} {sum(r.get('exit')!=0 for r in rs):>7} {m('turns'):>6.1f} {m('cost_usd'):>6.2f}")
print("\n'incompl' = runs that hit a turn/budget cap or timed out; they are kept in the table (counted as whatever state they left).\nSmall n: treat differences as directional, not significant. See evals/README.md.")
