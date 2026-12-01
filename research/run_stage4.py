"""Stage 4: OUT-OF-SAMPLE validation of the FROZEN V3 configuration (2018-01 .. 2025-09).
Also: full-grid OOS (parameter sensitivity), walk-forward, per-year/regime/session,
cost stress, Monte Carlo, and the V2.05 baseline on the same OOS period."""
import numpy as np
import rof_data as D, rof_engine as E, rof_strategies as S

T = lambda s: int(np.datetime64(s, "s").astype(np.int64))
OOS_FROM, OOS_TO = T("2018-01-01"), T("2025-10-01")
b5 = D.load_clean("XAU_5m_data.jsonl", 2009)
F = S.Frames(b5)


def v3(N=55, stop=2.0, trail=3.0, tf="h1"):
    return S.refine(S.strat_donchian(F, N=N, stop_atr=stop, trail_atr=trail, tf=tf), F, tpR=4.0)


frozen = v3()
print("=== FROZEN V3 (H1 Donchian-55, H4 EMA50/200, SL 2ATR, trail 3ATR, TP 4R) ===")
tr = E.backtest(b5, frozen, cost=E.BASE_COST, t_from=OOS_FROM, t_to=OOS_TO)
print("OOS base   ", E.fmt(E.stats(tr)))
trs = E.backtest(b5, frozen, cost=E.STRESS_COST, t_from=OOS_FROM, t_to=OOS_TO)
print("OOS stress ", E.fmt(E.stats(trs)))
v2 = S.strat_v2(F)
print("V2.05 OOS base  ", E.fmt(E.stats(E.backtest(b5, v2, cost=E.BASE_COST, t_from=OOS_FROM, t_to=OOS_TO))))

print("\n--- per year (base) ---")
for y, xs in sorted(E.by_year(tr).items()):
    print(y, E.fmt(E.stats(xs)))
names = {0: "unclear", 1: "strong bull", -1: "strong bear", 2: "range/low ADX", 3: "extreme vol"}
print("\n--- by regime at entry (base) ---")
for k, nm in names.items():
    xs = [x for x in tr if x["regime"] == k]
    print(f"{nm:14s}", E.fmt(E.stats(xs)) if xs else "n=0")
print("\n--- by direction ---")
for d in (1, -1):
    print("BUY " if d == 1 else "SELL", E.fmt(E.stats([x for x in tr if x["dir"] == d])))
print("\n--- by server-time session of entry ---")
for nm, lo, hi in (("Asia 02-09", 2, 9), ("London 09-15", 9, 15), ("NY 15-22", 15, 22)):
    print(f"{nm:12s}", E.fmt(E.stats([x for x in tr if lo <= x["hour"] < hi])))
print("\n--- exit reasons ---")
for r in sorted(set(x["reason"] for x in tr)):
    xs = [x["R"] for x in tr if x["reason"] == r]
    print(f"{r:9s} n={len(xs):4d} avgR={np.mean(xs):+.2f}")

print("\n--- Monte Carlo (bootstrap of OOS base R, 0.5% risk) ---")
print({k: round(v, 2) for k, v in E.monte_carlo(tr).items()})

print("\n--- parameter sensitivity: whole grid, OOS base ---")
for tf in ("h1", "h4"):
    for N in (20, 55):
        for stop in (2.0, 3.0):
            for trail in (3.0, 4.0):
                st = E.stats(E.backtest(b5, v3(N, stop, trail, tf), cost=E.BASE_COST, t_from=OOS_FROM, t_to=OOS_TO))
                print(f"{tf} N={N:2d} stop={stop} trail={trail}  {E.fmt(st)}")

print("\n--- walk-forward: 3-year IS window picks best grid cell by IS E[R]; next 1 year traded ---")
cells = [(tf, N, s, t) for tf in ("h1", "h4") for N in (20, 55) for s in (2.0, 3.0) for t in (3.0, 4.0)]
sigs = {c: v3(c[1], c[2], c[3], c[0]) for c in cells}
wf = []
for y in range(2013, 2026):
    is_f, is_t, oo_f, oo_t = T(f"{y-3}-01-01"), T(f"{y}-01-01"), T(f"{y}-01-01"), T(f"{y+1}-01-01")
    best = max(cells, key=lambda c: E.stats(E.backtest(b5, sigs[c], t_from=is_f, t_to=is_t)).get("expR", -9))
    xs = E.backtest(b5, sigs[best], t_from=oo_f, t_to=oo_t)
    wf += xs
    print(y, best, E.fmt(E.stats(xs)))
print("WALK-FORWARD combined", E.fmt(E.stats(wf)))
