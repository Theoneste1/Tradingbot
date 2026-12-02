"""Stage 8 (rev3): corrected data-integrity rule and swap sensitivity of the VALIDATED H4
configuration. No strategy parameter is changed or optimised here.

Swap rates are SCENARIOS (USD per 1.00 lot per night, negative = cost, Wednesday triple).
OneRoyal's real XAUUSD swap rates were not available; the EA prints them at start-up.
"""
import numpy as np
import rof_data as D, rof_engine as E, rof_strategies as S

T = lambda s: int(np.datetime64(s, "s").astype(np.int64))
A_, B_, C_ = T("2009-06-01"), T("2018-01-01"), T("2025-10-01")
b5 = D.load_clean("XAU_5m_data.jsonl", 2009)
F = S.Frames(b5)
c = S.VALIDATED_V3
h4 = F.h4
print("H4 bars flagged: rev2 count rule incomplete =", int((~h4["complete"]).sum()),
      "| rev3 gap rule unclean =", int((~h4["clean"]).sum()), "of", len(h4["t"]))


def sig(rule):
    return S.refine(S.strat_donchian(F, N=c["N"], stop_atr=c["stop_atr"], trail_atr=c["trail_atr"], tf="h4",
                                     max_incomplete_window=c["max_incomplete_window"], integrity=rule), F, tpR=c["tpR"])


print("\n=== data rule comparison (base costs, no swap, daily-budget gate on) ===")
for rule in ("count", "gap"):
    s = sig(rule)
    for per, f, t in (("full", A_, C_), ("IS  ", A_, B_), ("OOS ", B_, C_)):
        sk = []
        tr = E.backtest(b5, s, t_from=f, t_to=t, skipped=sk)
        print(f"rule={rule:5s} {per} {E.fmt(E.stats(tr))} | skipped daily_budget={sum(1 for x in sk if x['why']=='daily_budget')}")

s = sig("gap")
print("\n=== swap scenarios, validated config, rev3 data rule, 2009-06..2025-09 ===")
print("(long, short) USD/lot/night | base: n, E[R], mean swap R | stress: E[R]")
for sl, ss in ((0, 0), (-25, 5), (-50, 0), (-75, -10), (-100, -20), (-150, -30)):
    tb = E.backtest(b5, s, cost=E.BASE_COST.with_swap(sl, ss), t_from=A_, t_to=C_)
    ts = E.backtest(b5, s, cost=E.STRESS_COST.with_swap(sl, ss), t_from=A_, t_to=C_)
    stb, sts = E.stats(tb), E.stats(ts)
    print(f"({sl:5d},{ss:4d}) | n={stb['n']} E[R]={stb['expR']:+.3f} t={stb['t_stat']:+.2f} swapR={np.mean([x['swap_R'] for x in tb]):+.3f} "
          f"| stress E[R]={sts['expR']:+.3f} t={sts['t_stat']:+.2f}")

# break-even long swap (short swap 0) under base and stress costs
for name, base in (("base", E.BASE_COST), ("stress", E.STRESS_COST)):
    lo, hi = -1000.0, 0.0
    for _ in range(25):
        mid = (lo + hi) / 2
        e = E.stats(E.backtest(b5, s, cost=base.with_swap(mid, 0.0), t_from=A_, t_to=C_))["expR"]
        lo, hi = (mid, hi) if e < 0 else (lo, mid)
    print(f"break-even long swap ({name} costs, short swap 0): about {hi:.0f} USD per lot per night")
