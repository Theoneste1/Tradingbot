"""
ROF research - data loading, resampling and indicators.

Data source used for research: Hugging Face dataset
  ZombitX64/xauusd-gold-price-historical-data-2004-2025 (M5 / M1 bars, MT5 export,
  broker server time, BID prices assumed, NO spread column).
This is third-party data of unverified provenance. It is used to compare strategy
ideas, NOT as a substitute for OneRoyal tick data.

All indicators are computed on COMPLETED bars only. A higher-timeframe bar becomes
visible to the strategy at its close time (open time + period), never earlier.
"""
import json
import os
import numpy as np

DATA_DIR = os.environ.get("ROF_DATA_DIR", "")


def _parse_time(s):
    # "2004.06.11 07:15" -> epoch seconds (naive server time treated as UTC)
    y, mo, d = int(s[0:4]), int(s[5:7]), int(s[8:10])
    hh, mm = int(s[11:13]), int(s[14:16])
    return np.datetime64(f"{y:04d}-{mo:02d}-{d:02d}T{hh:02d}:{mm:02d}").astype("datetime64[s]").astype(np.int64)


def load_bars(fname, start_year=2009):
    """Load a jsonl bar file into a dict of numpy arrays. Cached as .npz next to it."""
    path = os.path.join(DATA_DIR, fname)
    cache = path + f".{start_year}.npz"
    if os.path.exists(cache):
        z = np.load(cache)
        return {k: z[k] for k in z.files}
    t, o, h, l, c = [], [], [], [], []
    with open(path, "r", encoding="utf-8") as f:
        for line in f:
            if not line.strip():
                continue
            r = json.loads(line)
            if int(r["Date"][0:4]) < start_year:
                continue
            t.append(_parse_time(r["Date"]))
            o.append(r["Open"]); h.append(r["High"]); l.append(r["Low"]); c.append(r["Close"])
    d = {"t": np.array(t, np.int64), "o": np.array(o, float), "h": np.array(h, float),
         "l": np.array(l, float), "c": np.array(c, float)}
    np.savez(cache, **d)          # raw (unvalidated) cache; validation runs on every load
    return d


def validate_bars(d, bar_sec=300, jump_pct=5.0):
    """Validate and clean a bar set. Returns (clean_bars, report).

    Removed (counted in the report):
      * non-finite or non-positive prices
      * inconsistent OHLC: high < max(open, close), low > min(open, close), high < low
      * timestamps not on the bar grid
      * duplicate timestamps (first kept; conflicting duplicates counted separately)
    Flagged only (bars kept):
      * missing bars inside a trading session (gaps longer than one bar that are not
        the daily 00:00-01:00 server break or the weekend)
      * close-to-close jumps larger than jump_pct (possible bad ticks)
    """
    rep = {"input_bars": int(len(d["t"]))}
    t, o, h, l, c = d["t"], d["o"], d["h"], d["l"], d["c"]

    order = np.argsort(t, kind="stable")
    rep["out_of_order"] = int((np.diff(t) < 0).sum())
    t, o, h, l, c = t[order], o[order], h[order], l[order], c[order]

    px = np.vstack([o, h, l, c])
    bad_px = ~np.all(np.isfinite(px) & (px > 0), axis=0)
    bad_ohlc = (~bad_px) & ((h < np.maximum(o, c)) | (l > np.minimum(o, c)) | (h < l))
    off_grid = (t % bar_sec) != 0
    rep["bad_price"] = int(bad_px.sum())
    rep["bad_ohlc"] = int(bad_ohlc.sum())
    rep["off_grid"] = int(off_grid.sum())
    keep = ~(bad_px | bad_ohlc | off_grid)
    t, o, h, l, c = t[keep], o[keep], h[keep], l[keep], c[keep]

    dup = np.concatenate(([False], np.diff(t) == 0))
    if dup.any():
        prev = np.flatnonzero(dup) - 1
        cur = np.flatnonzero(dup)
        conflict = (o[prev] != o[cur]) | (h[prev] != h[cur]) | (l[prev] != l[cur]) | (c[prev] != c[cur])
        rep["duplicates_conflicting"] = int(conflict.sum())
    else:
        rep["duplicates_conflicting"] = 0
    rep["duplicates"] = int(dup.sum())
    t, o, h, l, c = t[~dup], o[~dup], h[~dup], l[~dup], c[~dup]

    # in-session gaps: next bar is later than one bar, same server day, not across the daily break
    gap = np.diff(t)
    same_day = (t[1:] // 86400) == (t[:-1] // 86400)
    mins_next = (t[1:] % 86400) // 60
    in_session = same_day & (gap > bar_sec) & ~((t[:-1] % 86400) // 3600 == 23) & (mins_next > 60)
    missing = np.where(in_session, gap // bar_sec - 1, 0)
    rep["in_session_gaps"] = int(in_session.sum())
    rep["missing_bars_in_session"] = int(missing.sum())
    if in_session.any():
        k = int(np.argmax(missing))
        rep["largest_gap"] = f"{np.datetime64(int(t[k]), 's')} -> {np.datetime64(int(t[k + 1]), 's')}"

    jumps = np.abs(c[1:] / c[:-1] - 1) * 100 > jump_pct
    rep["price_jumps_flagged"] = int(jumps.sum())
    rep["output_bars"] = int(len(t))
    return {"t": t, "o": o, "h": h, "l": l, "c": c}, rep


def load_clean(fname, start_year=2009, verbose=True):
    """load_bars + validate_bars, printing the data-integrity report."""
    d, rep = validate_bars(load_bars(fname, start_year))
    if verbose:
        print("DATA INTEGRITY:", rep)
    return d


# Broker session template used by the data-integrity rule (server time). Taken from the
# MetaQuotes-Demo XAUUSD weekly schedule (SymbolInfoSessionTrade probe, 2026-12-02):
# Mon-Fri trading 00:00-23:00, no Saturday/Sunday session. The real daily break is
# 00:00-01:00 in most weeks and 23:00-00:00 in US/EU DST-mismatch weeks, so the scheduled
# closure is widened by 60 min on each side (EA: DST_BREAK_TOLERANCE_SEC). Result:
# in-session = Monday..Friday, 01:00-22:00 server time. The template has NO holidays.
SESSION_TRADE = (0, 23 * 3600)        # Mon-Fri trade session, seconds from midnight
DST_TOLERANCE = 3600


def in_session_segments(a, z):
    """Parts of [a, z) that fall in widened-schedule trading time (epoch seconds)."""
    out = []
    lo, hi = SESSION_TRADE[0] + DST_TOLERANCE, SESSION_TRADE[1] - DST_TOLERANCE
    day = a // 86400
    while day * 86400 < z:
        if (day + 3) % 7 <= 4:                                # Monday..Friday
            s = max(a, day * 86400 + lo)
            e = min(z, day * 86400 + hi)
            if e > s:
                out.append((s, e))
        day += 1
    return out


def resample(b, sec, complete_frac=0.8, base_sec=300, max_gap_min=30):
    """Aggregate bars to a higher timeframe.

    Returns open time 't', close time 'tc', OHLC, 'n' (number of base bars) and
    'complete'. A bar is complete when it holds at least complete_frac of the
    MEDIAN base-bar count of bars in the same weekday/time slot (this allows for
    the daily break and the Friday early close, which are normal). Incomplete bars
    are kept for indicators but must not be used as signal bars.
    """
    key = b["t"] // sec * sec
    idx = np.flatnonzero(np.concatenate(([True], np.diff(key) != 0)))
    end = np.append(idx[1:], len(key))
    out = {
        "t": key[idx],
        "o": b["o"][idx],
        "h": np.maximum.reduceat(b["h"], idx),
        "l": np.minimum.reduceat(b["l"], idx),
        "c": b["c"][end - 1],
        "n": (end - idx).astype(np.int64),
    }
    out["tc"] = out["t"] + sec
    # rev3.1 rule (mirrors the EA's BarDataProblem / LongestUnexplainedGapSec): a gap is
    # explained ONLY by the broker's scheduled closure, widened by the 60-min DST tolerance.
    # Crossing midnight explains nothing. In-session gap time totalling >= max_gap_min
    # flags every bar that its in-session part overlaps.
    out["clean"] = np.ones(len(idx), bool)
    bt = b["t"]
    gs = bt[:-1] + base_sec
    ge = bt[1:]
    cand = (ge - gs) >= max_gap_min * 60           # only gaps long enough can qualify
    for a, z in zip(gs[cand], ge[cand]):
        segs = in_session_segments(int(a), int(z))
        if sum(e - s for s, e in segs) < max_gap_min * 60:
            continue
        for s, e in segs:
            k0 = np.searchsorted(out["t"], s // sec * sec)
            k1 = np.searchsorted(out["t"], (e - 1) // sec * sec, side="right")
            out["clean"][k0:k1] = False
    if sec <= base_sec:
        out["complete"] = np.ones(len(idx), bool)
        return out
    slot = (((out["t"] // 86400) + 3) % 7) * 1000 + (out["t"] % 86400) // sec
    med = np.zeros(len(idx))
    for s in np.unique(slot):
        m = slot == s
        med[m] = np.median(out["n"][m])
    out["complete"] = out["n"] >= complete_frac * med
    return out


def ema(x, n):
    a = 2.0 / (n + 1.0)
    out = np.empty_like(x)
    out[0] = x[0]
    for i in range(1, len(x)):
        out[i] = a * x[i] + (1 - a) * out[i - 1]
    out[: min(len(x), n * 3)] = np.nan   # warm-up, same factor as the EA
    return out


def wilder(x, n):
    out = np.full_like(x, np.nan)
    if len(x) <= n:
        return out
    out[n] = np.nanmean(x[1 : n + 1])
    for i in range(n + 1, len(x)):
        out[i] = (out[i - 1] * (n - 1) + x[i]) / n
    return out


def true_range(b):
    pc = np.concatenate(([b["c"][0]], b["c"][:-1]))
    return np.maximum(b["h"], pc) - np.minimum(b["l"], pc)


def atr(b, n=14):
    return wilder(true_range(b), n)


def adx(b, n=14):
    up = np.diff(b["h"], prepend=b["h"][0])
    dn = -np.diff(b["l"], prepend=b["l"][0])
    pdm = np.where((up > dn) & (up > 0), up, 0.0)
    ndm = np.where((dn > up) & (dn > 0), dn, 0.0)
    tr = wilder(true_range(b), n)
    pdi = 100 * wilder(pdm, n) / tr
    ndi = 100 * wilder(ndm, n) / tr
    dx = 100 * np.abs(pdi - ndi) / np.maximum(pdi + ndi, 1e-12)
    a = np.full_like(dx, np.nan)
    v = ~np.isnan(dx)
    if v.sum() > n:
        first = np.flatnonzero(v)[0]
        a[first:] = wilder(dx[first:], n)
    return a, pdi, ndi


def rsi(c, n=14):
    d = np.diff(c, prepend=c[0])
    g = wilder(np.where(d > 0, d, 0.0), n)
    ls = wilder(np.where(d < 0, -d, 0.0), n)
    return 100 - 100 / (1 + g / np.maximum(ls, 1e-12))


def rolling_max(x, n):
    from numpy.lib.stride_tricks import sliding_window_view
    out = np.full_like(x, np.nan)
    out[n - 1 :] = sliding_window_view(x, n).max(axis=1)
    return out


def rolling_min(x, n):
    from numpy.lib.stride_tricks import sliding_window_view
    out = np.full_like(x, np.nan)
    out[n - 1 :] = sliding_window_view(x, n).min(axis=1)
    return out


def align(base_t, htf, arr):
    """Value of a higher-timeframe series as known at base bar OPEN time base_t:
    the last HTF bar whose close time <= base_t."""
    j = np.searchsorted(htf["tc"], base_t, side="right") - 1
    out = np.full(len(base_t), np.nan)
    ok = j >= 0
    out[ok] = arr[j[ok]]
    return out
