"""
ROF research - event-driven backtest engine on M5 bars (BID OHLC).

Execution conventions (conservative, matching the EA):
  * Signals use data up to the CLOSE of bar i-1; entry is at the OPEN of bar i.
  * Buy fills at ask = bid + spread + slippage; sell fills at bid - slippage.
  * Buy exits at bid; sell exits at ask (= bid + spread).
  * SL / TP / daily-limit levels are checked on bar high/low. If one bar touches
    several levels, the adverse one is assumed first. A gap through a stop-type
    level fills at the bar open.
  * Planned risk per oz = stop distance + commission per oz (commission counted
    ONCE, exactly as the EA adds InpCommissionRoundTurnPerLot to the
    OrderCalcProfit loss, which excludes commission).
  * R = realised P/L per oz (after commission) / planned risk per oz.

Daily protection (V3 correction 1 - mirrors the EA's CheckDailyLossProtection):
  * Account equity is tracked in MONEY. Each trade risks risk_pct of equity at entry
    (or, with min-lot sizing on, the money risk of the rounded lot size).
  * Day baseline = equity INCLUDING the open position's floating P/L, marked at the
    open of the first bar of the server day (EA: equity at the first tick of the day).
  * The daily loss = baseline - current equity INCLUDING floating P/L. It is checked
    against each bar's worst price. When it reaches daily_limit_pct of the baseline,
    the open position is closed at that equity level (or at the bar open on a gap)
    and new entries are blocked until the next server day (EA: latched limit +
    InpCloseOnDailyLimit = true).

Remaining differences to MT5 (see docs/V3_REPORT.md):
  * bar-level (M5 OHLC) checks instead of tick-level; spread is modelled, not recorded;
  * deposits/withdrawals, swap, margin, partial fills and requotes are not simulated;
  * the EA's entry window is up to 15 min; the engine enters on the first M5 bar only.
"""
import numpy as np

DAY = 86400


class Cost:
    def __init__(self, spread_floor=0.30, spread_frac=0.0001, slip=0.05, stop_slip=0.10, comm_oz=0.0,
                 swap_long=0.0, swap_short=0.0, triple_dow=2, contract=100.0):
        self.spread_floor = spread_floor     # USD
        self.spread_frac = spread_frac       # fraction of price
        self.slip = slip                     # USD per market fill
        self.stop_slip = stop_slip           # extra USD on stop-type exits
        self.comm_oz = comm_oz               # ROUND-TURN commission per oz (USD 7 per 1.00 lot of 100 oz = 0.07)
        # rev3 swap: USD per 1.00 lot per night (negative = cost), charged at each server-midnight
        # rollover while open; the rollover AFTER weekday triple_dow (0=Mon .. 2=Wed) counts 3 nights.
        self.swap_long = swap_long
        self.swap_short = swap_short
        self.triple_dow = triple_dow
        self.contract = contract

    def spread(self, px):
        return max(self.spread_floor, self.spread_frac * px)

    def label(self):
        return (f"spread>=max({self.spread_floor},{self.spread_frac*1e4:.1f}bp) slip={self.slip} stopslip={self.stop_slip} "
                f"comm/oz={self.comm_oz} swap/lot/night L={self.swap_long} S={self.swap_short}")

    def with_swap(self, swap_long, swap_short):
        c = Cost(self.spread_floor, self.spread_frac, self.slip, self.stop_slip, self.comm_oz,
                 swap_long, swap_short, self.triple_dow, self.contract)
        return c


BASE_COST = Cost()
STRESS_COST = Cost(spread_floor=0.50, spread_frac=0.0002, slip=0.10, stop_slip=0.25, comm_oz=0.07)


class Rules:
    def __init__(self, entry_start=2, entry_end=22, fri_last_entry=19, fri_close_min=21 * 60 + 30,
                 max_per_day=3, daily_limit_pct=2.0, risk_pct=0.5, max_hold_bars=0,
                 initial_equity=10000.0, size_lots=False, contract=100.0,
                 min_lot=0.01, lot_step=0.01, max_lot=1.0):
        self.entry_start = entry_start
        self.entry_end = entry_end
        self.fri_last_entry = fri_last_entry
        self.fri_close_min = fri_close_min
        self.max_per_day = max_per_day
        self.daily_limit_pct = daily_limit_pct    # EA hard cap 2.0
        self.risk_pct = risk_pct                  # EA hard cap 0.5
        self.max_hold_bars = max_hold_bars        # 0 = none
        self.initial_equity = initial_equity
        self.size_lots = size_lots                # True: round to lot step, reject below min lot (EA behaviour)
        self.contract = contract
        self.min_lot = min_lot
        self.lot_step = lot_step
        self.max_lot = max_lot                    # EA hard cap 1.0


def _dow(t):
    return ((t // DAY) + 3) % 7   # 0=Mon .. 4=Fri, 5=Sat, 6=Sun


def size_position(equity, risk_pct, risk_per_oz, rules):
    """EA CalculateVolume: budget / loss per lot (commission included once),
    rounded DOWN to the step, capped at max lot; None if below the minimum lot."""
    budget = equity * risk_pct / 100.0
    loss_per_lot = risk_per_oz * rules.contract
    raw = budget / loss_per_lot
    lots = np.floor(min(raw, rules.max_lot) / rules.lot_step + 1e-9) * rules.lot_step
    lots = round(lots, 8)
    if lots < rules.min_lot - 1e-12:
        return None, raw
    return lots, raw


def backtest(b, sig, cost=BASE_COST, rules=None, t_from=None, t_to=None, skipped=None, events=None):
    """
    b   : M5 bars dict (t, o, h, l, c)
    sig : dict of arrays aligned to b (signal ACTED ON at the open of bar i):
          dir (+1/-1/0), stop (USD distance), tpR (nan = no TP),
          optional: trail (USD trailing distance known at bar open), beR, setup, regime, maxhold
    skipped : optional list; receives signals rejected for min lot / daily limit
    events  : optional list; receives ("daily_limit", time) events
    returns list of trade dicts
    """
    rules = rules or Rules()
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
    mins = (t % DAY) // 60
    dow = _dow(t)
    lim = rules.daily_limit_pct / 100.0

    trades = []
    used_setups = set()
    busy_until = -1
    equity = rules.initial_equity
    st = {"day": -1, "base": equity, "count": 0, "hit": False}

    def new_day(dk, floating):
        st["day"], st["base"], st["count"], st["hit"] = dk, equity + floating, 0, False

    for i in cand:
        if i <= busy_until or i + 1 >= n:
            continue
        dk = t[i] // DAY
        if dk != st["day"]:
            new_day(dk, 0.0)
        hr = mins[i] // 60
        if hr < rules.entry_start or hr >= rules.entry_end or dow[i] >= 5:
            continue
        if dow[i] == 4 and hr >= rules.fri_last_entry:
            continue
        if t[i] - t[i - 1] != 300:          # no entry straight after a session break
            continue
        if setup is not None and setup[i] in used_setups:
            continue
        # same order as the EA's EntryGuards: daily loss limit, then daily entry count
        if st["hit"] or equity <= st["base"] * (1 - lim):
            if skipped is not None:
                skipped.append({"i": int(i), "t": int(t[i]), "why": "daily_limit"})
            continue
        if st["count"] >= rules.max_per_day:
            continue
        # rev3 (L12, mirrors EA): the remaining daily budget must cover the trade's planned risk
        if (equity - st["base"] * (1 - lim)) < equity * rules.risk_pct / 100.0 - 1e-9:
            if skipped is not None:
                skipped.append({"i": int(i), "t": int(t[i]), "why": "daily_budget"})
            continue
        dr = int(d_[i])
        stop = float(sig["stop"][i])
        if not np.isfinite(stop) or stop <= 0:
            continue
        risk = stop + cost.comm_oz                  # planned loss per oz (commission once)
        if rules.size_lots:
            lots, raw = size_position(equity, rules.risk_pct, risk, rules)
            if lots is None:
                if skipped is not None:
                    skipped.append({"i": int(i), "t": int(t[i]), "why": "below_min_lot", "raw_lots": raw})
                if setup is not None:
                    used_setups.add(setup[i])
                continue
            oz = lots * rules.contract
        else:
            lots = None
            oz = equity * rules.risk_pct / 100.0 / risk
        risk_money = oz * risk

        sp = cost.spread(o[i])
        entry = o[i] + sp + cost.slip if dr == 1 else o[i] - cost.slip
        sl = entry - stop if dr == 1 else entry + stop
        tpR = sig["tpR"][i]
        tp = (entry + stop * tpR if dr == 1 else entry - stop * tpR) if np.isfinite(tpR) else np.nan
        be_done = False
        be_level = beR[i] if beR is not None else np.nan
        maxhold = int(sig["maxhold"][i]) if "maxhold" in sig else rules.max_hold_bars
        best = entry
        st["count"] += 1
        if setup is not None:
            used_setups.add(setup[i])

        swap_oz = [0.0]            # accrued swap per oz (negative = cost)
        swap_rate = (cost.swap_long if dr == 1 else cost.swap_short) / cost.contract

        def money(px):             # floating P/L (after commission and accrued swap) at exit price px
            p = (px - entry) if dr == 1 else (entry - px)
            return (p - cost.comm_oz + swap_oz[0]) * oz

        exit_px, reason, j = None, None, i
        for j in range(i, n):
            spj = cost.spread(o[j])
            if j > i and t[j] // DAY != t[j - 1] // DAY and swap_rate != 0.0:
                for dd in range(int(t[j - 1] // DAY), int(t[j] // DAY)):
                    wd = (dd + 3) % 7                      # weekday of the day being rolled over
                    if wd <= 4:                            # Mon..Fri rollovers only (Wed = triple covers the weekend)
                        swap_oz[0] += swap_rate * (3 if wd == cost.triple_dow else 1)
            if t[j] // DAY != st["day"]:
                mark = o[j] if dr == 1 else o[j] + spj
                new_day(t[j] // DAY, money(mark))
            # Friday forced close / weekend
            if j > i and ((dow[j] == 4 and mins[j] >= rules.fri_close_min) or (dow[j] != dow[j - 1] and dow[j - 1] == 4)):
                exit_px = (o[j] - cost.slip) if dr == 1 else (o[j] + spj + cost.slip)
                reason = "friday"
                break
            if maxhold and j - i >= maxhold:
                exit_px = (o[j] - cost.slip) if dr == 1 else (o[j] + spj + cost.slip)
                reason = "time"
                break
            # daily-limit price: equity + money(Lp) == base * (1 - lim)
            pnl_lim = (st["base"] * (1 - lim) - equity) / oz + cost.comm_oz
            Lp = entry + pnl_lim if dr == 1 else entry - pnl_lim
            if dr == 1:
                bo, bh, bl = o[j], h[j], l[j]
                if j > i and bo <= max(sl, Lp):
                    exit_px = bo - cost.stop_slip
                    reason = "sl_gap" if sl >= Lp else "daily_limit"
                    break
                if bl <= max(sl, Lp):
                    if sl >= Lp:
                        exit_px, reason = sl - cost.stop_slip, ("sl" if not be_done else "be/trail")
                    else:
                        exit_px, reason = Lp - cost.stop_slip, "daily_limit"
                    break
                if np.isfinite(tp) and bh >= tp:
                    exit_px, reason = tp, "tp"
                    break
            else:
                bo, bh, bl = o[j] + spj, h[j] + spj, l[j] + spj
                if j > i and bo >= min(sl, Lp):
                    exit_px = bo + cost.stop_slip
                    reason = "sl_gap" if sl <= Lp else "daily_limit"
                    break
                if bh >= min(sl, Lp):
                    if sl <= Lp:
                        exit_px, reason = sl + cost.stop_slip, ("sl" if not be_done else "be/trail")
                    else:
                        exit_px, reason = Lp + cost.stop_slip, "daily_limit"
                    break
                if np.isfinite(tp) and bl <= tp:
                    exit_px, reason = tp, "tp"
                    break
            # end-of-bar management (completed bar j; applies from bar j+1)
            cj = c[j] if dr == 1 else c[j] + spj
            best = max(best, cj) if dr == 1 else min(best, cj)
            if np.isfinite(be_level) and not be_done:
                if (dr == 1 and cj - entry >= be_level * stop) or (dr == -1 and entry - cj >= be_level * stop):
                    newsl = entry + 0.1 * stop if dr == 1 else entry - 0.1 * stop
                    if (dr == 1 and newsl > sl) or (dr == -1 and newsl < sl):
                        sl = newsl
                    be_done = True
            if trail is not None and j + 1 < n and np.isfinite(trail[j + 1]):
                ns = best - trail[j + 1] if dr == 1 else best + trail[j + 1]
                if (dr == 1 and ns > sl) or (dr == -1 and ns < sl):
                    sl = ns
                    be_done = True
        if exit_px is None:
            break
        pnl_money = money(exit_px)
        equity += pnl_money
        R = pnl_money / risk_money
        if reason == "daily_limit" or equity <= st["base"] * (1 - lim) + 1e-9:
            if not st["hit"] and events is not None:
                events.append(("daily_limit", int(t[j])))
            st["hit"] = True
        trades.append({"i": int(i), "t_in": int(t[i]), "t_out": int(t[j]), "dir": dr, "R": R,
                       "swap_R": swap_oz[0] / risk,
                       "stop": stop, "entry": entry, "exit": exit_px, "reason": reason,
                       "lots": lots, "pnl_money": pnl_money, "equity": equity,
                       "regime": int(regime[i]) if regime is not None else 0,
                       "hour": int(mins[i] // 60), "bars": int(j - i)})
        busy_until = j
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
