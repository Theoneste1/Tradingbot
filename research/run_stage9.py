"""Stage 9: the VALIDATED H4 configuration under OneRoyal's REAL XAUUSDs swap rates.

Source: tools/ROF_BrokerProbe.mq5 on OneRoyal-Demo, 2026-12-02
(research/results/oneroyal_probe_2026-12-02): SYMBOL_SWAP_MODE_POINTS long -66.8 / short +27.9,
point 0.01, contract 100, tick value 1 USD -> long -66.80, short +27.90 USD per 1.00 lot per night,
triple swap on Wednesday (engine default triple_dow=2).

No strategy parameter is changed or optimised. Cost models are unchanged; a third model uses the
observed OneRoyal spread (p99 28 points = 0.28 USD) for information only. The swap rate is a
snapshot: brokers change swaps, so the break-even values matter more than the point estimate.
The price data are third-party (not OneRoyal); see docs/V3_REPORT.md.
"""
import numpy as np
import rof_data as D, rof_engine as E, rof_strategies as S

T = lambda s: int(np.datetime64(s, "s").astype(np.int64))
A_, B_, C_ = T("2009-06-01"), T("2018-01-01"), T("2025-10-01")
OR_LONG, OR_SHORT = -66.8, 27.9

b5 = D.load_clean("XAU_5m_data.jsonl", 2009)
F = S.Frames(b5)
c = S.VALIDATED_V3
s = S.refine(S.strat_donchian(F, N=c["N"], stop_atr=c["stop_atr"], trail_atr=c["trail_atr"], tf="h4",
                              max_incomplete_window=c["max_incomplete_window"], integrity="gap"), F, tpR=c["tpR"])

ONEROYAL_SPREAD = E.Cost(spread_floor=0.28, spread_frac=0.0, slip=0.05, stop_slip=0.10, comm_oz=0.0)
models = (("base", E.BASE_COST), ("stress", E.STRESS_COST), ("oneroyal-spread", ONEROYAL_SPREAD))

print("=== validated H4 config, rev3.1 data rule, 2009-06..2025-09 ===")
print("cost model       | swap            | period | stats")
for name, cost in models:
    for sw_name, sl, ss in (("none", 0.0, 0.0), ("OneRoyal", OR_LONG, OR_SHORT)):
        for per, f, t in (("full", A_, C_), ("IS  ", A_, B_), ("OOS ", B_, C_)):
            tr = E.backtest(b5, s, cost=cost.with_swap(sl, ss), t_from=f, t_to=t)
            print(f"{name:16s} | {sw_name:15s} | {per}   | {E.fmt(E.stats(tr))}")

print("\n=== by direction, OneRoyal swap, base costs, full period ===")
tr = E.backtest(b5, s, cost=E.BASE_COST.with_swap(OR_LONG, OR_SHORT), t_from=A_, t_to=C_)
for d, lab in ((1, "long "), (-1, "short")):
    sub = [x for x in tr if x["dir"] == d]
    if sub:
        print(f"{lab} {E.fmt(E.stats(sub))} | mean swap R {np.mean([x['swap_R'] for x in sub]):+.3f}")

print("\n=== headroom: long swap at which E[R] reaches 0 (short swap fixed at OneRoyal +27.9) ===")
for name, cost in models:
    lo, hi = -1000.0, 0.0
    for _ in range(25):
        mid = (lo + hi) / 2
        e = E.stats(E.backtest(b5, s, cost=cost.with_swap(mid, OR_SHORT), t_from=A_, t_to=C_))["expR"]
        lo, hi = (mid, hi) if e < 0 else (lo, mid)
    print(f"{name:16s}: break-even long swap about {hi:.0f} USD/lot/night (OneRoyal now {OR_LONG})")
