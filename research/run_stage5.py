"""Stage 5: DIAGNOSTICS after the OOS failure (results here are NOT clean out-of-sample:
the OOS period has already been seen). Purpose: understand WHY, not to pick parameters."""
import numpy as np
import rof_data as D, rof_engine as E, rof_strategies as S

T = lambda s: int(np.datetime64(s, "s").astype(np.int64))
A_, B_, C_ = T("2009-06-01"), T("2018-01-01"), T("2025-10-01")
b5 = D.load_clean("XAU_5m_data.jsonl", 2009)
F = S.Frames(b5)
nofri = E.Rules(fri_close_min=24 * 60 + 1)   # never force-close on Friday (weekend held)

for label, tf, N in (("H1-55", "h1", 55), ("H4-55", "h4", 55), ("H4-20", "h4", 20)):
    sig = S.refine(S.strat_donchian(F, N=N, stop_atr=2.0, trail_atr=3.0, tf=tf), F, tpR=4.0)
    for per, f, t in (("IS ", A_, B_), ("OOS", B_, C_)):
        tr = E.backtest(b5, sig, t_from=f, t_to=t)
        trw = E.backtest(b5, sig, rules=nofri, t_from=f, t_to=t)
        buy = [x for x in tr if x["dir"] == 1]; sell = [x for x in tr if x["dir"] == -1]
        print(f"{label} {per} all E={E.stats(tr)['expR']:+.3f} n={len(tr)} | BUY E={E.stats(buy)['expR']:+.3f} n={len(buy)} | "
              f"SELL E={E.stats(sell)['expR']:+.3f} n={len(sell)} | weekend-held E={E.stats(trw)['expR']:+.3f} "
              f"| stress E={E.stats(E.backtest(b5, sig, cost=E.STRESS_COST, t_from=f, t_to=t))['expR']:+.3f}")
