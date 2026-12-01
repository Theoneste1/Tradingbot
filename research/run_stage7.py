"""Stage 7: data-integrity impact. Incomplete H4 bars per year and the effect of the
window-completeness tolerance. POLICY (fixed before results): signal bar complete AND
at most 3 incomplete bars in the 55-bar channel window. Other rows are shown only for
transparency and must not be used to pick the policy."""
import numpy as np
import rof_data as D, rof_engine as E, rof_strategies as S

T = lambda s: int(np.datetime64(s, "s").astype(np.int64))
b5 = D.load_clean("XAU_5m_data.jsonl", 2009)
F = S.Frames(b5)
h4 = F.h4
y = h4["t"].astype("datetime64[s]").astype("datetime64[Y]").astype(int) + 1970
print("Incomplete H4 bars per year:", {int(k): int((~h4["complete"][y == k]).sum()) for k in np.unique(y)})
c = S.VALIDATED_V3
for label, k in (("POLICY  <=3 incomplete in window", 3), ("strict  0 incomplete", 0), ("loose   signal bar only", 55)):
    sg = S.refine(S.strat_donchian(F, N=c["N"], stop_atr=c["stop_atr"], trail_atr=c["trail_atr"], tf="h4",
                                   max_incomplete_window=k), F, tpR=c["tpR"])
    print(label, E.fmt(E.stats(E.backtest(b5, sg, t_from=T("2009-06-01"), t_to=T("2025-10-01")))))
