"""
ROF research - event-driven backtest engine on M5 bars (BID OHLC).

Conventions (chosen to be conservative and to match the EA's execution):
  * Signals use data up to the CLOSE of bar i-1; entry is at the OPEN of bar i.
  * Buy fills at ask = bid + spread + slippage; sell fills at bid - slippage.
  * Buy exits at bid; sell exits at ask (= bid + spread).
  * SL and TP are checked on bar high/low. If one bar touches both, the SL is
    assumed first (pessimistic). A gap through the SL fills at the bar open.
  * Planned risk per oz = stop distance + commission per oz. Because the SL of a
    buy is a bid level and the entry an ask level, the spread is already inside
    the stop distance (exactly how OrderCalcProfit(entry, sl) sizes it in MT5).
  * R = realised P/L per oz / planned risk per oz.
  * One position at a time, max entries per server day, daily loss stop in R,
    session hours, Friday entry cut-off and forced Friday close.
"""
import numpy as np

DAY = 86400


class Cost:
    def __init__(self, spread_floor=0.30, spread_frac=0.0001, slip=0.05, stop_slip=0.10, comm_oz=0.0):
        self.spread_floor = spread_floor     # USD
        self.spread_frac = spread_frac       # fraction of price
        self.slip = slip                     # USD per market fill
        self.stop_slip = stop_slip           # extra USD on stop exits
        self.comm_oz = comm_oz               # round-turn commission per oz (USD 7/lot = 0.07)

    def spread(self, px):
        return max(self.spread_floor, self.spread_frac * px)

    def label(self):
        return f"spread>=max({self.spread_floor},{self.spread_frac*1e4:.1f}bp) slip={self.slip} stopslip={self.stop_slip} comm/oz={self.comm_oz}"


BASE_COST = Cost()
STRESS_COST = Cost(spread_floor=0.50, spread_frac=0.0002, slip=0.10, stop_slip=0.25, comm_oz=0.07)


class Rules:
    def __init__(self, entry_start=2, entry_end=22, fri_last_entry=19, fri_close_min=21 * 60 + 30,
                 max_per_day=3, daily_R_stop=-4.0, max_hold_bars=0):
        self.entry_start = entry_start
        self.entry_end = entry_end
        self.fri_last_entry = fri_last_entry
        self.fri_close_min = fri_close_min
        self.max_per_day = max_per_day
        self.daily_R_stop = daily_R_stop          # 2% / 0.5% = 4R
        self.max_hold_bars = max_hold_bars        # 0 = none


def _dow(t):
    return ((t // DAY) + 3) % 7   # 0=Mon .. 4=Fri, 5=Sat, 6=Sun


def backtest(b, sig, cost=BASE_COST, rules=Rules(), t_from=None, t_to=None):
    """
    b   : M5 bars dict (t, o, h, l, c)
    sig : dict of arrays aligned to b (signal is ACTED ON at the open of bar i):
          dir  (+1/-1/0), stop (USD distance), tpR (nan = no TP),
          optional: trail (USD trailing distance known at bar open, nan = none),
                    beR (move SL to entry+costs after +beR, nan = none),
                    setup (int id; the same id is traded at most once),
                    regime (int label), maxhold (bars)
    returns list of trade dicts
    """
    t, o, h, l, c = b["t"], b["o"], b["h"], b["l"], b["c"]
    n = len(t)
    d_ = sig["dir"]
    cand = np.flatnonzero(d_ != 0)
    if t_from is not None:
        cand = cand[t[cand] >= t_from]
    if t_to is not None:
        cand = cand[t[cand] < t_to]
    trail = sig.get("trail")
    beR = sig.get("beR")
    setup = sig.get("setup")
    regime = sig.get("regime")
    trades = []
    busy_until = -1
    day_key, day_count, day_R = -1, 0, 0.0
    used_setups = set()
    mins = (t % DAY) // 60
    dow = _dow(t)

    for i in cand:
        if i <= busy_until or i + 1 >= n:
            continue
        dk = t[i] // DAY
        if dk != day_key:
            day_key, day_count, day_R = dk, 0, 0.0
        hr = mins[i] // 60
        if hr < rules.entry_start or hr >= rules.entry_end:
            continue
        if dow[i] >= 5:
            continue
        if dow[i] == 4 and hr >= rules.fri_last_entry:
            continue
        if day_count >= rules.max_per_day or day_R <= rules.daily_R_stop:
            continue
        # gap check: bar i must directly follow bar i-1 (no session break)
        if t[i] - t[i - 1] != 300:
            continue
        if setup is not None:
            if setup[i] in used_setups:
                continue
        dr = int(d_[i])
        stop = float(sig["stop"][i])
        if not np.isfinite(stop) or stop <= 0:
            continue
        sp = cost.spread(o[i])
        entry = o[i] + sp + cost.slip if dr == 1 else o[i] - cost.slip
        sl = entry - stop if dr == 1 else entry + stop
        tpR = sig["tpR"][i]
        tp = (entry + stop * tpR if dr == 1 else entry - stop * tpR) if np.isfinite(tpR) else np.nan
        risk = stop + cost.comm_oz
        be_done = False
        be_level = beR[i] if beR is not None else np.nan
        maxhold = int(sig["maxhold"][i]) if "maxhold" in sig else rules.max_hold_bars
        best = entry
        exit_px, reason, j = None, None, i
        for j in range(i, n):
            if j > i:
                # session gap / weekend: if bars are not contiguous we are holding through a break
                pass
            spj = cost.spread(o[j])
            # Friday forced close at the open of the first bar at/after close time
            if dow[j] == 4 and mins[j] >= rules.fri_close_min or (j > i and dow[j] != dow[j - 1] and dow[j - 1] == 4):
                if j > i:
                    exit_px = o[j] if dr == 1 else o[j] + spj
                    exit_px += -cost.slip if dr == 1 else cost.slip
                    reason = "friday"
                    break
            if maxhold and j - i >= maxhold:
                exit_px = (o[j] - cost.slip) if dr == 1 else (o[j] + spj + cost.slip)
                reason = "time"
                break
            if dr == 1:
                bo, bh, bl = o[j], h[j], l[j]
                if j > i and bo <= sl:
                    exit_px, reason = bo - cost.stop_slip, "sl_gap"; break
                if bl <= sl:
                    exit_px, reason = sl - cost.stop_slip, "sl" if not be_done else "be/trail"; break
                if np.isfinite(tp) and bh >= tp:
                    exit_px, reason = tp, "tp"; break
            else:
                bo, bh, bl = o[j] + spj, h[j] + spj, l[j] + spj
                if j > i and bo >= sl:
                    exit_px, reason = bo + cost.stop_slip, "sl_gap"; break
                if bh >= sl:
                    exit_px, reason = sl + cost.stop_slip, "sl" if not be_done else "be/trail"; break
                if np.isfinite(tp) and bl <= tp:
                    exit_px, reason = tp, "tp"; break
            # end-of-bar management (uses the completed bar j; applies from bar j+1)
            cj = c[j] if dr == 1 else c[j] + spj
            if dr == 1:
                best = max(best, cj)
            else:
                best = min(best, cj)
            if np.isfinite(be_level) and not be_done:
                if (dr == 1 and cj - entry >= be_level * stop) or (dr == -1 and entry - cj >= be_level * stop):
                    newsl = entry + (0.1 * stop) if dr == 1 else entry - (0.1 * stop)
                    if (dr == 1 and newsl > sl) or (dr == -1 and newsl < sl):
                        sl = newsl
                    be_done = True
            if trail is not None and j + 1 < n and np.isfinite(trail[j + 1]):
                if dr == 1:
                    ns = best - trail[j + 1]
                    if ns > sl:
                        sl = ns; be_done = True
                else:
                    ns = best + trail[j + 1]
                    if ns < sl:
                        sl = ns; be_done = True
        if exit_px is None:
            break
        pnl = (exit_px - entry) if dr == 1 else (entry - exit_px)
        pnl -= cost.comm_oz
        R = pnl / risk
        trades.append({"i": int(i), "t_in": int(t[i]), "t_out": int(t[j]), "dir": dr, "R": R,
                       "stop": stop, "entry": entry, "exit": exit_px, "reason": reason,
                       "regime": int(regime[i]) if regime is not None else 0,
                       "hour": int(hr), "bars": int(j - i)})
        busy_until = j
        day_count += 1
        day_R += R
        if setup is not None:
            used_setups.add(setup[i])
    return trades


# ---------------------------------------------------------------- statistics
def stats(trades, risk_pct=0.5):
    if not trades:
        return {"n": 0}
    R = np.array([x["R"] for x in trades])
    eq = np.cumprod(1 + R * risk_pct / 100.0)
    peak = np.maximum.accumulate(np.concatenate(([1.0], eq)))[1:]
    dd = (eq / peak - 1).min() * 100
    cumR = np.cumsum(R)
    ddR = (cumR - np.maximum.accumulate(np.maximum(cumR, 0))).min()
    wins, losses = R[R > 0], R[R <= 0]
    streak = mx = 0
    for r in R:
        streak = streak + 1 if r <= 0 else 0
        mx = max(mx, streak)
    years = (trades[-1]["t_out"] - trades[0]["t_in"]) / (365.25 * DAY)
    return {"n": len(R), "win%": 100 * len(wins) / len(R), "expR": R.mean(),
            "PF": wins.sum() / max(-losses.sum(), 1e-9), "sumR": R.sum(),
            "maxDD%": dd, "maxDD_R": ddR, "maxLossStreak": mx,
            "ret%": (eq[-1] - 1) * 100, "tr/yr": len(R) / max(years, 1e-9),
            "worstR": R.min(), "t_stat": R.mean() / (R.std(ddof=1) / np.sqrt(len(R))) if len(R) > 2 else np.nan}


def fmt(s):
    if s.get("n", 0) == 0:
        return "n=0"
    return (f"n={s['n']:4d} win={s['win%']:5.1f}% E[R]={s['expR']:+.3f} PF={s['PF']:.2f} "
            f"sumR={s['sumR']:+7.1f} DD={s['maxDD%']:6.1f}% ({s['maxDD_R']:+.1f}R) "
            f"streak={s['maxLossStreak']:2d} t={s['t_stat']:+.2f} tr/yr={s['tr/yr']:.0f}")


def by_year(trades):
    out = {}
    for x in trades:
        y = int(np.datetime64(x["t_in"], "s").astype("datetime64[Y]").astype(int) + 1970)
        out.setdefault(y, []).append(x)
    return out


def monte_carlo(trades, n_sims=5000, risk_pct=0.5, seed=7):
    """Bootstrap the R sequence: distribution of max drawdown and final return."""
    R = np.array([x["R"] for x in trades])
    rng = np.random.default_rng(seed)
    dds, rets = [], []
    for _ in range(n_sims):
        s = rng.choice(R, size=len(R), replace=True)
        eq = np.cumprod(1 + s * risk_pct / 100)
        peak = np.maximum.accumulate(np.concatenate(([1.0], eq)))[1:]
        dds.append((eq / peak - 1).min() * 100)
        rets.append((eq[-1] - 1) * 100)
    dds, rets = np.array(dds), np.array(rets)
    return {"dd_median": np.median(dds), "dd_p5": np.percentile(dds, 5),
            "ret_p5": np.percentile(rets, 5), "ret_median": np.median(rets),
            "p_loss": (rets < 0).mean() * 100}
