"""Stage 6: candidate H4-55 full report + tradability at 0.5% of $10,000 with 0.01-lot minimum.
NOTE: H4-55 was chosen after the OOS period had been seen; its OOS figures are optimistic."""
import numpy as np
import rof_data as D, rof_engine as E, rof_strategies as S

T = lambda s: int(np.datetime64(s, "s").astype(np.int64))
b5 = D.load_bars("XAU_5m_data.jsonl", 2009)
F = S.Frames(b5)
sig = S.refine(S.strat_donchian(F, N=55, stop_atr=2.0, trail_atr=3.0, tf="h4"), F, tpR=4.0)
tr = E.backtest(b5, sig, t_from=T("2009-06-01"), t_to=T("2025-10-01"))
print("H4-55 2009-06..2025-09 base  ", E.fmt(E.stats(tr)))
print("H4-55 2009-06..2025-09 stress", E.fmt(E.stats(E.backtest(b5, sig, cost=E.STRESS_COST, t_from=T("2009-06-01"), t_to=T("2025-10-01")))))
print("MC:", {k: round(float(v), 2) for k, v in E.monte_carlo(tr).items()})
for y, xs in sorted(E.by_year(tr).items()):
    st = [x["stop"] for x in xs]
    tradable = np.mean([50.0 / (s * 100) >= 0.01 for s in st]) * 100
    print(y, E.fmt(E.stats(xs)), f"| median stop ${np.median(st):.1f}/oz, tradable at $50 risk: {tradable:.0f}%")
names = {0: "unclear", 1: "strong bull", -1: "strong bear", 2: "range/low ADX", 3: "extreme vol"}
for k, nm in names.items():
    xs = [x for x in tr if x["regime"] == k]
    print(f"regime {nm:14s}", E.fmt(E.stats(xs)) if xs else "n=0")
for nm, lo, hi in (("Asia 02-09", 2, 9), ("London 09-15", 9, 15), ("NY 15-22", 15, 22)):
    print(f"session {nm:12s}", E.fmt(E.stats([x for x in tr if lo <= x["hour"] < hi])))
