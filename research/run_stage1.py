"""Stage 1: every candidate family at default parameters, IN-SAMPLE (2009-2017) only."""
import sys, time
import numpy as np
import rof_data as D, rof_engine as E, rof_strategies as S

T = lambda s: int(np.datetime64(s, "s").astype(np.int64))
IS_FROM, IS_TO = T("2009-06-01"), T("2018-01-01")

b5 = D.load_clean("XAU_5m_data.jsonl", 2009)
F = S.Frames(b5)
cands = {
    "A  V2.05 baseline (1.5ATR, 2R)": lambda: S.strat_v2(F),
    "E  V2 + H1 ADX>=20 filter": lambda: S.strat_v2(F, adx_min=20),
    "B  H1 Donchian20, 2ATR stop, 3ATR trail": lambda: S.strat_donchian(F),
    "B' H1 Donchian20, 2ATR stop, TP 2R": lambda: S.strat_donchian(F, trail_atr=None, tpR=2.0),
    "C  Asian range 01-10 -> breakout to 17h, 2R": lambda: S.strat_range_break(F),
    "D  M15 BB mean reversion, ADX<18": lambda: S.strat_meanrev(F),
}
for name, fn in cands.items():
    t0 = time.time()
    sig = fn()
    for cname, cost in (("base", E.BASE_COST), ("stress", E.STRESS_COST)):
        tr = E.backtest(b5, sig, cost=cost, t_from=IS_FROM, t_to=IS_TO)
        print(f"{name:45s} {cname:6s} {E.fmt(E.stats(tr))}")
    sys.stdout.flush()
