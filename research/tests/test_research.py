"""
Unit tests for the ROF research engine and data validation.
Run:  cd research && python -m unittest discover -s tests -v
Synthetic bars make every expected value computable by hand.
"""
import os
import sys
import unittest
import numpy as np

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import rof_data as D          # noqa: E402
import rof_engine as E        # noqa: E402
import rof_strategies as S    # noqa: E402

MON = int(np.datetime64("2024-01-08T00:00", "s").astype(np.int64))   # a Monday, server time
ZERO = E.Cost(0, 0, 0, 0, 0)


def bars(start, closes, highs=None, lows=None, step=300):
    """Flat bars: open = previous close, high/low default to max/min(open, close)."""
    c = np.asarray(closes, float)
    o = np.concatenate(([c[0]], c[:-1]))
    h = np.maximum(o, c) if highs is None else np.asarray(highs, float)
    l = np.minimum(o, c) if lows is None else np.asarray(lows, float)
    t = start + np.arange(len(c), dtype=np.int64) * step
    return {"t": t, "o": o, "h": h, "l": l, "c": c}


def signal(n, at, direction=1, stop=10.0, tpR=np.nan):
    s = {"dir": np.zeros(n, np.int8), "stop": np.full(n, stop), "tpR": np.full(n, tpR),
         "setup": np.arange(n, dtype=np.int64)}
    for i in np.atleast_1d(at):
        s["dir"][i] = direction
    return s


class TestCommission(unittest.TestCase):
    def test_stop_loss_is_exactly_minus_one_R_with_commission(self):
        # entry 2000 at 03:00, stop 10 -> SL 1990 hit; commission 0.07/oz counted once
        t0 = MON + 3 * 3600
        b = bars(t0, [2000, 2000, 1995, 1989, 1989])
        cost = E.Cost(0, 0, 0, 0, comm_oz=0.07)
        tr = E.backtest(b, signal(5, 1), cost=cost)
        self.assertEqual(len(tr), 1)
        self.assertEqual(tr[0]["reason"], "sl")
        self.assertAlmostEqual(tr[0]["R"], -1.0, places=9)
        # money: risk 0.5% of 10,000 = 50 -> loss exactly 50
        self.assertAlmostEqual(tr[0]["pnl_money"], -50.0, places=6)

    def test_take_profit_net_of_commission(self):
        t0 = MON + 3 * 3600
        b = bars(t0, [2000, 2000, 2010, 2021, 2021])
        cost = E.Cost(0, 0, 0, 0, comm_oz=0.07)
        tr = E.backtest(b, signal(5, 1, tpR=2.0), cost=cost)
        self.assertEqual(tr[0]["reason"], "tp")
        self.assertAlmostEqual(tr[0]["R"], (20.0 - 0.07) / (10.0 + 0.07), places=9)

    def test_sizing_includes_commission_once(self):
        r = E.Rules()
        # budget 50; loss per lot = (10 + 0.07) * 100 = 1007 -> 0.0496 -> 0.04 lot
        lots, raw = E.size_position(10000, 0.5, 10.07, r)
        self.assertAlmostEqual(raw, 50 / 1007.0)
        self.assertAlmostEqual(lots, 0.04)


class TestMinimumLot(unittest.TestCase):
    def test_rejects_when_risk_volume_below_min_lot(self):
        # stop $60/oz -> 50 / 6000 = 0.0083 lot < 0.01 -> rejected, never forced
        t0 = MON + 3 * 3600
        b = bars(t0, [2000] * 6)
        skipped = []
        tr = E.backtest(b, signal(6, 1, stop=60.0), cost=ZERO, rules=E.Rules(size_lots=True), skipped=skipped)
        self.assertEqual(tr, [])
        self.assertEqual(skipped[0]["why"], "below_min_lot")

    def test_accepts_and_rounds_down(self):
        lots, _ = E.size_position(10000, 0.5, 40.0, E.Rules())   # 50/4000 = 0.0125 -> 0.01
        self.assertAlmostEqual(lots, 0.01)

    def test_max_lot_cap(self):
        lots, _ = E.size_position(10_000_000, 0.5, 1.0, E.Rules())
        self.assertAlmostEqual(lots, 1.0)


class TestDailyLoss(unittest.TestCase):
    def test_floating_gain_given_back_triggers_daily_limit(self):
        """Position opened Monday; Tuesday starts with +10R floating (+5% equity).
        Price then falls. The EA baseline includes that floating gain, so the 2%
        daily limit closes the position long before the (trailing-less) SL."""
        mon = MON + 21 * 3600                       # Monday 21:00
        n_mon = 12                                  # until 22:00
        closes = [2000] * 2 + [2100] * (n_mon - 2)  # +100 = +10R at stop 10
        b1 = bars(mon, closes)
        tue = MON + 86400 + 1 * 3600                # Tuesday 01:00
        down = list(np.linspace(2100, 2010, 40))
        b2 = bars(tue, down)
        b = {k: np.concatenate((b1[k], b2[k])) for k in b1}
        b["o"][n_mon] = 2100.0
        sig = signal(len(b["t"]), 1, stop=10.0)
        ev = []
        tr = E.backtest(b, sig, cost=ZERO, rules=E.Rules(entry_end=23), events=ev)
        self.assertEqual(len(tr), 1)
        self.assertEqual(tr[0]["reason"], "daily_limit")
        # baseline = 10,000 + 500 floating = 10,500; limit = 2% -> equity 10,290 -> +290 realised
        self.assertAlmostEqual(tr[0]["pnl_money"], 290.0, places=4)
        self.assertEqual(ev[0][0], "daily_limit")

    def test_entries_blocked_after_limit_until_next_day(self):
        t0 = MON + 3 * 3600
        # four stop-outs of 1R each would be 2% -> the 4th entry must not happen... but the
        # max is 3/day; use stop slippage so 3 losses exceed 2%
        closes = []
        for _ in range(3):
            closes += [2000, 2000, 1980, 1980]
        closes += [2000] * 4
        b = bars(t0, closes)
        cost = E.Cost(0, 0, 0, stop_slip=4.0, comm_oz=0)   # each loss = 14/10 = 1.4R = 0.7%
        sig = signal(len(closes), [1, 5, 9, 13], stop=10.0)
        skipped = []
        tr = E.backtest(b, sig, cost=cost, rules=E.Rules(max_per_day=3), skipped=skipped)
        self.assertEqual(len(tr), 3)
        self.assertTrue(all(x["R"] < -1.3 for x in tr))
        # 3 x 0.7% = 2.1% >= 2% -> the 4th signal is skipped for the daily limit
        self.assertTrue(any(s["why"] == "daily_limit" for s in skipped))
        # next day: allowed again
        nb = bars(MON + 86400 + 3 * 3600, [2000, 2000, 1980, 1980])   # next day: trade allowed (and closes)
        b2 = {k: np.concatenate((b[k], nb[k])) for k in b}
        sig2 = signal(len(b2["t"]), [1, 5, 9, 13, len(closes) + 1], stop=10.0)
        tr2 = E.backtest(b2, sig2, cost=cost, rules=E.Rules(max_per_day=3))
        self.assertEqual(len(tr2), 4)

    def test_max_three_entries_per_day(self):
        t0 = MON + 3 * 3600
        closes = [2000, 2000, 2010, 2010] * 5
        b = bars(t0, closes)
        sig = signal(len(closes), [1, 5, 9, 13, 17], stop=10.0, tpR=0.5)
        tr = E.backtest(b, sig, cost=ZERO)
        self.assertEqual(len(tr), 3)


class TestDataIntegrity(unittest.TestCase):
    def test_validation_removes_bad_rows_and_counts_them(self):
        t0 = MON + 3 * 3600
        t = np.array([t0, t0 + 300, t0 + 300, t0 + 600, t0 + 1201, t0 + 1500, t0 + 3000], np.int64)
        o = np.array([10, 10, 10, 10, 10, 10, 10.0])
        h = np.array([11, 11, 12, 9, 11, 11, 11.0])      # row 3: high < open -> bad OHLC
        l = np.array([9, 9, 9, 9, 9, 9, 9.0])
        c = np.array([10, 10, 10, 10, 10, -1, 10.0])     # row 5: negative price
        clean, rep = D.validate_bars({"t": t, "o": o, "h": h, "l": l, "c": c})
        self.assertEqual(rep["duplicates"], 1)
        self.assertEqual(rep["duplicates_conflicting"], 1)
        self.assertEqual(rep["bad_ohlc"], 1)
        self.assertEqual(rep["bad_price"], 1)
        self.assertEqual(rep["off_grid"], 1)
        self.assertGreaterEqual(rep["missing_bars_in_session"], 1)
        self.assertTrue(np.all(np.diff(clean["t"]) > 0))

    def test_incomplete_htf_bar_flagged(self):
        # 6 weeks of full H4 buckets; one bucket with a 30-bar hole
        t = []
        for wk in range(6):
            for k in range(48):
                t.append(MON + wk * 7 * 86400 + 4 * 3600 + k * 300)
        t = np.array(t, np.int64)
        hole = (t >= MON + 2 * 7 * 86400 + 4 * 3600) & (t < MON + 2 * 7 * 86400 + 4 * 3600 + 30 * 300)
        t = t[~hole]
        p = np.full(len(t), 2000.0)
        h4 = D.resample({"t": t, "o": p, "h": p, "l": p, "c": p}, 14400)
        self.assertEqual(int((~h4["complete"]).sum()), 1)
        self.assertEqual(int(h4["n"][~h4["complete"]][0]), 18)


def _day_bars(day0, start_min, end_min, holes=()):
    """M5 bar times for one server day from start_min to end_min (exclusive), minus holes [(a,b) minutes)."""
    out = []
    for m in range(start_min, end_min, 5):
        if any(a <= m < b for a, b in holes):
            continue
        out.append(day0 + m * 60)
    return out


def _h4_clean(times):
    t = np.array(sorted(times), np.int64)
    p = np.full(len(t), 2000.0)
    h4 = D.resample({"t": t, "o": p, "h": p, "l": p, "c": p}, 14400)
    return {int(k): bool(v) for k, v in zip(h4["t"], h4["clean"])}


class TestDataGapRule(unittest.TestCase):
    """rev3 M1 fix: only UNEXPLAINED in-session gaps mark a bar as missing data."""
    D0 = MON + 86400            # Tuesday
    D1 = MON + 2 * 86400        # Wednesday

    def test_normal_daily_break_is_clean(self):
        t = _day_bars(self.D0, 60, 1440) + _day_bars(self.D1, 60, 1440)       # break 00:00-01:00
        self.assertTrue(all(_h4_clean(t).values()))

    def test_dst_shifted_break_is_clean(self):
        # US/EU mismatch week: the market closes at 23:00 and reopens at 00:00 (exactly midnight)
        t = _day_bars(self.D0, 0, 1380) + _day_bars(self.D1, 0, 1380)
        self.assertTrue(all(_h4_clean(t).values()))

    def test_weekend_is_clean(self):
        fri = MON + 4 * 86400
        t = _day_bars(fri, 60, 1440)                                          # normal Friday
        t += _day_bars(MON + 7 * 86400, 60, 600)                              # next Monday
        self.assertTrue(all(_h4_clean(t).values()))

    def test_holiday_early_close_fails_safe(self):
        # rev3.1: the weekly template has no holidays; an early close (Christmas Eve 20:45 pattern)
        # is in-session time per schedule -> treated as missing data -> bar rejected (fail-safe)
        fri = MON + 4 * 86400
        t = _day_bars(fri, 60, 1245) + _day_bars(MON + 7 * 86400, 60, 600)
        self.assertFalse(_h4_clean(t)[fri + 20 * 3600])

    def test_full_day_holiday_closure_does_not_taint_neighbours(self):
        # Good Friday pattern: Thursday normal, Friday closed, Monday normal
        thu = MON + 3 * 86400
        t = _day_bars(thu, 60, 1440) + _day_bars(MON + 7 * 86400, 60, 600)
        flags = _h4_clean(t)
        self.assertTrue(flags[thu + 20 * 3600] and flags[MON + 7 * 86400])

    def test_genuine_gap_crossing_midnight_is_flagged(self):
        # rev3.1 (review concern 1): data stops Tue 21:00 and resumes Wed 02:00 while the session
        # is open around the break -> in-session parts 21:00-22:00 and 01:00-02:00 = 120 min
        t = _day_bars(self.D0, 60, 1260) + _day_bars(self.D1, 120, 1440)
        flags = _h4_clean(t)
        self.assertFalse(flags[self.D0 + 20 * 3600])                          # Tue 20:00-24:00
        self.assertFalse(flags[self.D1])                                      # Wed 00:00-04:00

    def test_residual_gap_inside_break_band_is_not_detectable(self):
        # documented limitation: 22:30-00:30 lies inside the +/-60 min band around the scheduled
        # break and cannot be distinguished from a DST-shifted break
        t = _day_bars(self.D0, 60, 1350) + _day_bars(self.D1, 30, 1440)
        self.assertTrue(all(_h4_clean(t).values()))

    def test_intraday_holiday_pause_fails_safe(self):
        # 4 July pattern: 383-minute pause inside the session -> rejected
        t = _day_bars(self.D0, 60, 1440, holes=[(245, 628)])
        self.assertFalse(_h4_clean(t)[self.D0 + 4 * 3600])

    def test_thin_market_short_gaps_are_clean(self):
        holes = [(130 + 60 * k, 150 + 60 * k) for k in range(10)]            # 20-min holes, no ticks
        t = _day_bars(self.D0, 60, 1440, holes)
        self.assertTrue(all(_h4_clean(t).values()))

    def test_genuine_midsession_gap_is_flagged(self):
        t = _day_bars(self.D0, 60, 1440, holes=[(600, 645)])                  # 45 min missing at 10:00
        flags = _h4_clean(t)
        self.assertFalse(flags[self.D0 + 8 * 3600])                           # 08:00-12:00 bar
        self.assertEqual(sum(1 for v in flags.values() if not v), 1)

    def test_gap_spanning_two_bars_flags_both(self):
        t = _day_bars(self.D0, 60, 1440, holes=[(700, 740)])                  # 11:40-12:20
        flags = _h4_clean(t)
        self.assertFalse(flags[self.D0 + 8 * 3600])
        self.assertFalse(flags[self.D0 + 12 * 3600])


class TestSwap(unittest.TestCase):
    def _hold(self, start, nights_bars, swap_long=-50.0, swap_short=10.0, direction=1):
        # one trade held from 'start' (03:00) for a number of 5-min bars, then a stop-out
        n = nights_bars
        stop_px = 1980.0 if direction == 1 else 2020.0                       # move against the position -> SL
        closes = [2000.0] * n + [stop_px, stop_px]
        b = bars(start, closes)
        cost = E.Cost(0, 0, 0, 0, 0, swap_long=swap_long, swap_short=swap_short)
        sig = signal(len(closes), 1, direction=direction, stop=10.0)
        return E.backtest(b, sig, cost=cost, rules=E.Rules(entry_end=23, fri_close_min=24 * 60 + 1))[0]

    def test_one_weekday_night(self):
        tr = self._hold(MON + 3 * 3600, 288)                                  # Mon 03:00 -> Tue 03:00
        # -50 USD per lot per night = -0.5 USD/oz; risk 10/oz -> -0.05 R
        self.assertAlmostEqual(tr["swap_R"], -0.05, places=9)

    def test_wednesday_triple(self):
        tr = self._hold(MON + 2 * 86400 + 3 * 3600, 288)                      # Wed -> Thu
        self.assertAlmostEqual(tr["swap_R"], -0.15, places=9)

    def test_full_week_is_seven_nights(self):
        tr = self._hold(MON + 3 * 3600, 288 * 7)                              # Mon -> next Mon (weekend held)
        self.assertAlmostEqual(tr["swap_R"], -0.05 * 7, places=9)

    def test_short_side_rate(self):
        tr = self._hold(MON + 3 * 3600, 288, direction=-1, swap_short=10.0)
        self.assertAlmostEqual(tr["swap_R"], +0.01, places=9)


class TestDailyBudgetGate(unittest.TestCase):
    def test_entry_blocked_when_remaining_budget_below_planned_risk(self):
        t0 = MON + 3 * 3600
        closes = [2000, 2000, 1980, 1980] * 3 + [2000] * 4
        b = bars(t0, closes)
        cost = E.Cost(0, 0, 0, stop_slip=0.0, comm_oz=0)                     # each loss exactly 1R = 0.5%
        sig = signal(len(closes), [1, 5, 9], stop=10.0)
        skipped = []
        tr = E.backtest(b, sig, cost=cost, rules=E.Rules(max_per_day=3, daily_limit_pct=1.2), skipped=skipped)
        # after two losses (1.0%), the remaining 0.2% < 0.5% planned risk -> third entry blocked
        self.assertEqual(len(tr), 2)
        self.assertTrue(any(s["why"] == "daily_budget" for s in skipped))


class TestNoLookahead(unittest.TestCase):
    def test_validated_signal_unchanged_by_future_data(self):
        rng = np.random.default_rng(3)
        n = 60000
        t = []
        tt = MON + 3600
        while len(t) < n:
            if ((tt // 86400) + 3) % 7 < 5 and (tt % 86400) >= 3600:
                t.append(tt)
            tt += 300
        t = np.array(t, np.int64)
        c = 2000 + np.cumsum(rng.normal(0, 1.5, n))
        b = {"t": t, "o": np.concatenate(([c[0]], c[:-1])), "c": c}
        b["h"] = np.maximum(b["o"], c) + 0.5
        b["l"] = np.minimum(b["o"], c) - 0.5
        cut = 45000
        s_full = S.v3_validated(S.Frames(b))
        b2 = {k: v.copy() for k, v in b.items()}
        b2["c"][cut:] += 500.0                      # change the future drastically
        b2["h"][cut:] += 500.0
        b2["l"][cut:] += 500.0
        b2["o"][cut + 1:] += 500.0
        s_cut = S.v3_validated(S.Frames(b2))
        np.testing.assert_array_equal(s_full["dir"][:cut], s_cut["dir"][:cut])
        np.testing.assert_allclose(s_full["stop"][:cut], s_cut["stop"][:cut], equal_nan=True)
        self.assertGreater(int((s_full["dir"][:cut] != 0).sum()), 0, "test needs some signals")


if __name__ == "__main__":
    unittest.main()
