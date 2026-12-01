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
    d = {"t": np.array(t, np.int64), "o": np.array(o), "h": np.array(h),
         "l": np.array(l), "c": np.array(c)}
    order = np.argsort(d["t"], kind="stable")
    d = {k: v[order] for k, v in d.items()}
    # drop duplicate timestamps
    keep = np.concatenate(([True], np.diff(d["t"]) > 0))
    d = {k: v[keep] for k, v in d.items()}
    np.savez(cache, **d)
    return d


def resample(b, sec):
    """Aggregate bars to a higher timeframe. Returns bars with open time 't' and close time 'tc'."""
    key = b["t"] // sec * sec
    idx = np.flatnonzero(np.concatenate(([True], np.diff(key) != 0)))
    end = np.append(idx[1:], len(key))
    out = {
        "t": key[idx],
        "o": b["o"][idx],
        "h": np.maximum.reduceat(b["h"], idx),
        "l": np.minimum.reduceat(b["l"], idx),
        "c": b["c"][end - 1],
    }
    out["tc"] = out["t"] + sec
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
