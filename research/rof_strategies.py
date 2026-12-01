"""
ROF research - candidate strategy signal generators.

Every generator returns a dict of arrays aligned to the M5 base bars. Element i
describes a signal ACTED ON at the open of M5 bar i, computed only from bars that
were complete at that moment (M5 bar i-1 and earlier; HTF bars closed <= t[i]).
"""
import numpy as np
import rof_data as D


#--- The ONLY configuration with research evidence (docs/V3_REPORT.md, stage 6).
#--- The EA refuses any other configuration unless InpAllowUnvalidatedConfig = true.
VALIDATED_V3 = {"tf": "h4", "N": 55, "stop_atr": 2.0, "trail_atr": 3.0, "tpR": 4.0,
                "ema_fast": 50, "ema_slow": 200, "atr_period": 14, "max_incomplete_window": 3,
                "integrity": "gap", "max_gap_min": 30}   # rev3: session/gap-based data rule (EA BarDataProblem)


def v3_validated(F):
    """Signal of the protected, validated V3 configuration."""
    c = VALIDATED_V3
    return refine(strat_donchian(F, N=c["N"], stop_atr=c["stop_atr"], trail_atr=c["trail_atr"], tf=c["tf"],
                                 max_incomplete_window=c["max_incomplete_window"], integrity=c["integrity"]),
                  F, tpR=c["tpR"])


class Frames:
    """Pre-computed timeframes and indicators shared by all strategies."""

    def __init__(self, b5):
        self.b5 = b5
        self.m15 = D.resample(b5, 900)
        self.h1 = D.resample(b5, 3600)
        self.h4 = D.resample(b5, 14400)
        t = b5["t"]
        self.t = t
        # previous completed M5 bar values (shift by one)
        self.c1 = np.concatenate(([np.nan], b5["c"][:-1]))
        self.h2 = np.concatenate(([np.nan, np.nan], b5["h"][:-2]))
        self.l2 = np.concatenate(([np.nan, np.nan], b5["l"][:-2]))
        self.cache = {}

    def A(self, frame, name, fn):
        """aligned HTF series, cached"""
        key = (frame, name)
        if key not in self.cache:
            f = getattr(self, frame)
            self.cache[key] = D.align(self.t, f, fn(f))
        return self.cache[key]

    def idx(self, frame):
        f = getattr(self, frame)
        return D.align(self.t, f, np.arange(len(f["t"]), dtype=float))


def _empty(n):
    return {"dir": np.zeros(n, np.int8), "stop": np.full(n, np.nan), "tpR": np.full(n, np.nan),
            "setup": np.full(n, -1, np.int64), "regime": np.zeros(n, np.int8)}


def regime_label(F):
    """0 unclear, 1 strong bull, -1 strong bear, 2 range, 3 high volatility"""
    e50 = F.A("h4", "ema50", lambda f: D.ema(f["c"], 50))
    e200 = F.A("h4", "ema200", lambda f: D.ema(f["c"], 200))
    adx1 = F.A("h1", "adx14", lambda f: D.adx(f, 14)[0])
    atr1 = F.A("h1", "atr14", lambda f: D.atr(f, 14))
    atr1_slow = F.A("h1", "atr14_ma100", lambda f: np.convolve(np.nan_to_num(D.atr(f, 14)), np.ones(100) / 100, "full")[: len(f["t"])])
    c4 = F.A("h4", "close", lambda f: f["c"])
    reg = np.zeros(len(F.t), np.int8)
    bull = (e50 > e200) & (c4 > e50) & (adx1 >= 20)
    bear = (e50 < e200) & (c4 < e50) & (adx1 >= 20)
    rng = (adx1 < 18)
    reg[bull] = 1
    reg[bear] = -1
    reg[rng & ~bull & ~bear] = 2
    reg[atr1 > 2.0 * atr1_slow] = 3
    return reg


# ---------------------------------------------------------------- A: V2.05 baseline
def strat_v2(F, stop_mult=1.5, tpR=2.0, tol=0.25, rsi_buy=52, rsi_sell=48, adx_min=None):
    n = len(F.t)
    s = _empty(n)
    h4c = F.A("h4", "close", lambda f: f["c"])
    h4e50 = F.A("h4", "ema50", lambda f: D.ema(f["c"], 50))
    h4e200 = F.A("h4", "ema200", lambda f: D.ema(f["c"], 200))
    h4e50p = F.A("h4", "ema50_lag3", lambda f: np.concatenate(([np.nan] * 3, D.ema(f["c"], 50)[:-3])))
    h1e50 = F.A("h1", "ema50", lambda f: D.ema(f["c"], 50))
    h1e200 = F.A("h1", "ema200", lambda f: D.ema(f["c"], 200))
    m = F.m15
    mo = F.A("m15", "o", lambda f: f["o"]); mc = F.A("m15", "c", lambda f: f["c"])
    mh = F.A("m15", "h", lambda f: f["h"]); ml = F.A("m15", "l", lambda f: f["l"])
    me = F.A("m15", "ema20", lambda f: D.ema(f["c"], 20))
    mr = F.A("m15", "rsi14", lambda f: D.rsi(f["c"], 14))
    ma = F.A("m15", "atr14", lambda f: D.atr(f, 14))
    midx = F.idx("m15")

    bull = (h4c > h4e200) & (h4e50 > h4e50p) & (h1e50 > h1e200)
    bear = (h4c < h4e200) & (h4e50 < h4e50p) & (h1e50 < h1e200)
    if adx_min is not None:
        adx1, pdi, ndi = (F.A("h1", "adx14", lambda f: D.adx(f, 14)[0]),
                          F.A("h1", "pdi14", lambda f: D.adx(f, 14)[1]),
                          F.A("h1", "ndi14", lambda f: D.adx(f, 14)[2]))
        bull &= (adx1 >= adx_min) & (pdi > ndi)
        bear &= (adx1 >= adx_min) & (ndi > pdi)
    buy = bull & (mc > mo) & (mc > me) & (ml <= me + ma * tol) & (mr >= rsi_buy) & (F.c1 > F.h2)
    sell = bear & (mc < mo) & (mc < me) & (mh >= me - ma * tol) & (mr <= rsi_sell) & (F.c1 < F.l2)
    s["dir"][buy] = 1
    s["dir"][sell] = -1
    s["stop"] = ma * stop_mult
    s["tpR"][:] = tpR
    s["setup"] = np.nan_to_num(midx, nan=-1).astype(np.int64)
    s["regime"] = regime_label(F)
    return s


# ---------------------------------------------------------------- B: H1 Donchian breakout
def strat_donchian(F, N=20, stop_atr=2.0, trail_atr=3.0, tpR=np.nan, adx_min=None, tf="h1", trend_filter=True,
                   max_incomplete_window=3, integrity="gap"):
    n = len(F.t)
    s = _empty(n)
    hc = F.A(tf, "close", lambda f: f["c"])
    hh = F.A(tf, f"hh{N}", lambda f: np.concatenate(([np.nan], D.rolling_max(f["h"], N)[:-1])))
    ll = F.A(tf, f"ll{N}", lambda f: np.concatenate(([np.nan], D.rolling_min(f["l"], N)[:-1])))
    a1 = F.A(tf, "atr14", lambda f: D.atr(f, 14))
    if trend_filter:
        e50 = F.A("h4", "ema50", lambda f: D.ema(f["c"], 50))
        e200 = F.A("h4", "ema200", lambda f: D.ema(f["c"], 200))
    else:
        e50 = np.ones(n); e200 = np.zeros(n)
    hidx = F.idx(tf)
    # only on the first M5 bar after the signal-bar close (fresh breakout)
    fresh = np.concatenate(([False], np.diff(np.nan_to_num(hidx, nan=-1)) != 0))
    # data integrity: the signal bar AND every bar of the channel window must be complete
    flag = "clean" if integrity == "gap" else "complete"      # rev3 "gap" rule; rev2 "count" rule kept for comparison
    ok_sig = F.A(tf, flag, lambda f: f[flag].astype(float)) == 1.0
    # tolerance for legitimate short sessions (holidays): at most max_incomplete_window
    # incomplete bars among the N channel bars (policy fixed BEFORE looking at results)
    from numpy.lib.stride_tricks import sliding_window_view
    def _inc(f):
        x = (~f[flag]).astype(float)
        out = np.full(len(x), np.nan)
        out[N:] = sliding_window_view(x, N).sum(axis=1)[:-1]
        return out
    ok_win = F.A(tf, f"win_{flag}{N}", _inc) <= max_incomplete_window
    fresh = fresh & ok_sig & ok_win
    up = fresh & (hc > hh) & (e50 > e200)
    dn = fresh & (hc < ll) & ((e50 < e200) if trend_filter else True)
    if adx_min is not None:
        adx1 = F.A(tf, "adx14", lambda f: D.adx(f, 14)[0])
        up &= adx1 >= adx_min
        dn &= adx1 >= adx_min
    s["dir"][up] = 1
    s["dir"][dn] = -1
    s["stop"] = a1 * stop_atr
    s["tpR"][:] = tpR
    s["trail"] = a1 * trail_atr if trail_atr else None
    if s["trail"] is None:
        del s["trail"]
    s["setup"] = np.nan_to_num(hidx, nan=-1).astype(np.int64)
    s["regime"] = regime_label(F)
    return s


def refine(sig, F, beR=None, skip_highvol=False, adx_min=None, tpR=None):
    """Optional V3 refinements applied on top of a Donchian signal."""
    s = dict(sig)
    s["dir"] = sig["dir"].copy()
    if beR is not None:
        s["beR"] = np.full(len(F.t), beR)
    if skip_highvol:
        s["dir"][sig["regime"] == 3] = 0
    if adx_min is not None:
        a = F.A("h1", "adx14", lambda f: D.adx(f, 14)[0])
        s["dir"][~(a >= adx_min)] = 0
    if tpR is not None:
        s["tpR"] = np.full(len(F.t), tpR)
    return s


# ---------------------------------------------------------------- C: Asian range -> London breakout
def strat_range_break(F, r_start=1, r_end=10, t_end=17, tpR=2.0, min_w_atr=0.5, max_w_atr=3.0):
    """Range = server hours [r_start, r_end). Breakout on an M5 close beyond it,
    between r_end and t_end. Stop at the range midpoint. One trade per day."""
    b = F.b5
    n = len(F.t)
    s = _empty(n)
    t = F.t
    day = t // 86400
    hr = (t % 86400) // 3600
    a1 = F.A("h1", "atr14", lambda f: D.atr(f, 14))
    # build daily range from bars in [r_start, r_end)
    inr = (hr >= r_start) & (hr < r_end)
    rh = np.full(n, np.nan); rl = np.full(n, np.nan)
    ud, first = np.unique(day, return_index=True)
    bounds = np.append(first, n)
    for k in range(len(ud)):
        a, z = bounds[k], bounds[k + 1]
        m = inr[a:z]
        if m.sum() < (r_end - r_start) * 10:   # need most of the range bars
            continue
        hi = b["h"][a:z][m].max(); lo = b["l"][a:z][m].min()
        win = (hr[a:z] >= r_end) & (hr[a:z] < t_end)
        rh[a:z][win] = hi; rl[a:z][win] = lo
    w = rh - rl
    mid = (rh + rl) / 2
    ok = (w >= min_w_atr * a1) & (w <= max_w_atr * a1)
    up = ok & (F.c1 > rh)
    dn = ok & (F.c1 < rl)
    s["dir"][up] = 1
    s["dir"][dn] = -1
    # stop = distance from expected entry (~ last close) to midpoint, at least 0.5 ATR
    s["stop"] = np.maximum(np.abs(F.c1 - mid), 0.5 * a1)
    s["tpR"][:] = tpR
    s["setup"] = day.astype(np.int64)
    s["regime"] = regime_label(F)
    return s


# ---------------------------------------------------------------- D: range mean reversion
def strat_meanrev(F, bb_n=20, bb_k=2.0, adx_max=18, stop_atr=1.0, min_tpR=1.0):
    n = len(F.t)
    s = _empty(n)
    def bb(f, which):
        c = f["c"]
        from numpy.lib.stride_tricks import sliding_window_view
        m = np.full(len(c), np.nan); sd = np.full(len(c), np.nan)
        w = sliding_window_view(c, bb_n)
        m[bb_n - 1:] = w.mean(1); sd[bb_n - 1:] = w.std(1)
        return {"m": m, "u": m + bb_k * sd, "l": m - bb_k * sd}[which]
    mc = F.A("m15", "c", lambda f: f["c"])
    mcp = F.A("m15", "c_lag1", lambda f: np.concatenate(([np.nan], f["c"][:-1])))
    mid = F.A("m15", "bbm", lambda f: bb(f, "m"))
    up = F.A("m15", "bbu", lambda f: bb(f, "u")); upp = F.A("m15", "bbu_lag1", lambda f: np.concatenate(([np.nan], bb(f, "u")[:-1])))
    lo = F.A("m15", "bbl", lambda f: bb(f, "l")); lop = F.A("m15", "bbl_lag1", lambda f: np.concatenate(([np.nan], bb(f, "l")[:-1])))
    mlo = F.A("m15", "l", lambda f: f["l"]); mhi = F.A("m15", "h", lambda f: f["h"])
    ma = F.A("m15", "atr14", lambda f: D.atr(f, 14))
    adx1 = F.A("h1", "adx14", lambda f: D.adx(f, 14)[0])
    adx4 = F.A("h4", "adx14", lambda f: D.adx(f, 14)[0])
    midx = F.idx("m15")
    fresh = np.concatenate(([False], np.diff(np.nan_to_num(midx, nan=-1)) != 0))
    quiet = (adx1 < adx_max) & (adx4 < 25)
    buy = fresh & quiet & (mcp < lop) & (mc > lo)
    sell = fresh & quiet & (mcp > upp) & (mc < up)
    stop_b = (F.c1 - mlo) + stop_atr * ma
    stop_s = (mhi - F.c1) + stop_atr * ma
    stop = np.where(buy, stop_b, stop_s)
    tp = np.abs(mid - F.c1) / stop
    good = tp >= min_tpR
    s["dir"][buy & good] = 1
    s["dir"][sell & good] = -1
    s["stop"] = stop
    s["tpR"] = tp
    s["setup"] = np.nan_to_num(midx, nan=-1).astype(np.int64)
    s["regime"] = regime_label(F)
    return s
