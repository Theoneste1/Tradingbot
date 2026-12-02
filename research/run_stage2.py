"""Stage 2 (IN-SAMPLE 2009-2017 only): engine control + trend-following grid.
Gross (zero-cost) results are shown to separate signal edge from cost drag."""
import sys
import numpy as np
import rof_data as D, rof_engine as E, rof_strategies as S

T = lambda s: int(np.datetime64(s, "s").astype(np.int64))
IS_FROM, IS_TO = T("2009-06-01"), T("2018-01-01")
ZERO = E.Cost(0, 0, 0, 0, 0)

b5 = D.load_clean("XAU_5m_data.jsonl", 2009)
F = S.Frames(b5)

# --- engine control: V2 signal times with RANDOM direction. Expect E[R] ~ -cost, ~0 gross.
sig = S.strat_v2(F)
rng = np.random.default_rng(1)
ctrl = dict(sig); ctrl["dir"] = np.where(sig["dir"] != 0, rng.choice([-1, 1], len(sig["dir"])), 0).astype(np.int8)
for cn, c in (("gross", ZERO), ("base", E.BASE_COST)):
    print(f"{'CONTROL random dir @ V2 times':48s} {cn:6s} {E.fmt(E.stats(E.backtest(b5, ctrl, cost=c, t_from=IS_FROM, t_to=IS_TO)))}")
print(f"{'A V2.05 baseline':48s} gross  {E.fmt(E.stats(E.backtest(b5, sig, cost=ZERO, t_from=IS_FROM, t_to=IS_TO)))}")
sys.stdout.flush()

grid = []
for tf in ("h1", "h4"):
    for N in (20, 55):
        for stop in (2.0, 3.0):
            for trail in (3.0, 4.0):
                grid.append((tf, N, stop, trail))
for tf, N, stop, trail in grid:
    sig = S.strat_donchian(F, N=N, stop_atr=stop, trail_atr=trail, tf=tf)
    res = {}
    for cn, c in (("gross", ZERO), ("base", E.BASE_COST), ("stress", E.STRESS_COST)):
        res[cn] = E.stats(E.backtest(b5, sig, cost=c, t_from=IS_FROM, t_to=IS_TO))
    print(f"DON {tf} N={N:2d} stop={stop}ATR trail={trail}ATR  gross E={res['gross'].get('expR',0):+.3f} | base {E.fmt(res['base'])} | stress E={res['stress'].get('expR',0):+.3f}")
    sys.stdout.flush()
