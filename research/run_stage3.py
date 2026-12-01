"""Stage 3 (IN-SAMPLE only): does each optional component improve the pre-selected core?
Core: H1 Donchian-55, H4 EMA50/200 filter, 2 ATR(H1) stop, 3 ATR chandelier trail."""
import numpy as np
import rof_data as D, rof_engine as E, rof_strategies as S

T = lambda s: int(np.datetime64(s, "s").astype(np.int64))
IS_FROM, IS_TO = T("2009-06-01"), T("2018-01-01")
b5 = D.load_clean("XAU_5m_data.jsonl", 2009)
F = S.Frames(b5)
core = S.strat_donchian(F, N=55, stop_atr=2.0, trail_atr=3.0, tf="h1")
variants = {
    "core": core,
    "core, no H4 trend filter": S.strat_donchian(F, N=55, stop_atr=2.0, trail_atr=3.0, tf="h1", trend_filter=False),
    "+ break-even at 1R": S.refine(core, F, beR=1.0),
    "+ break-even at 1.5R": S.refine(core, F, beR=1.5),
    "+ skip extreme volatility (ATR>2x avg)": S.refine(core, F, skip_highvol=True),
    "+ H1 ADX >= 20": S.refine(core, F, adx_min=20),
    "+ H1 ADX >= 25": S.refine(core, F, adx_min=25),
    "+ fixed TP 4R (trail kept)": S.refine(core, F, tpR=4.0),
}
for name, sig in variants.items():
    b = E.stats(E.backtest(b5, sig, cost=E.BASE_COST, t_from=IS_FROM, t_to=IS_TO))
    s = E.stats(E.backtest(b5, sig, cost=E.STRESS_COST, t_from=IS_FROM, t_to=IS_TO))
    print(f"{name:42s} base {E.fmt(b)} | stress E={s.get('expR',0):+.3f}")
