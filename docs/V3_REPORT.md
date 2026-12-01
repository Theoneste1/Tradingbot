# ROF Gold Trader V3: audit, research, implementation and validation report

Date: 2026-12-01 · Branch: `develop` · Source: [ROF_Gold_Trader_V3.mq5](../ROF_Gold_Trader_V3.mq5)

**Bottom line.** V2.05 has no trading edge: it loses about 0.18R per trade after costs over more than 8,000 simulated trades. V3 replaces its strategy with an H4 trend-breakout system. That system was the most robust of the five families tested, but the evidence for it is **weak** (t ≈ 1.7, chosen after an out-of-sample look). V3 compiles cleanly and runs correctly in MT5. **Recommendation: requires correction before it can be relied on; at most, run it for further demo testing.** See section 10.

---

## 1. Audit of the existing implementation

### What exists

| Item | Finding |
|---|---|
| Repository | `main` and `develop` both point at commit `6b4e563`. The only source file is `ROF_Gold_Trader_V2_05.mq5`. |
| V1.01 / V2.01 | **Not present** in the repository. `MQL5/Experts/ROF_Gold_Trader_V1.mq5` in the MT5 data folder is byte-identical to V2.05 apart from line endings, so V2.05 is the only version that could be audited. |
| Compilation | V2.05 compiles in MetaEditor with 0 errors and 0 warnings (verified). |

### Execution and safety framework: good, and kept in V3

V2.05's infrastructure is careful and was carried into V3 largely unchanged:
- every fill and close is verified against the position list;
- partial fills are cancelled, and stale orders cleaned up;
- an emergency close persists across restarts;
- a continuous invariant check ensures every position has an SL and a potential loss within its risk budget;
- risk records live in global variables, with an entry-comment backup;
- the daily equity baseline is reconstructed from history and handles cash flows;
- weekend protection uses the timer and a stale-tick check;
- the account type is checked (netting vs hedging);
- FOK/IOC filling falls back to the other mode;
- position statistics are grouped by position ID.

### Strategy: the main defect

V2.05's strategy (H4/H1 EMA regime → M15 pullback with RSI → M5 breakout, SL 1.5×ATR(M15), TP 2R) was replicated in the research engine.

| Period | Trades | Win % | E[R] after base costs | PF | t-stat |
|---|---|---|---|---|---|
| 2009-06 to 2017 (in-sample) | 4,314 | 28.7% | **−0.187** | 0.75 | −8.8 |
| 2018 to 2025-09 (out-of-sample) | 3,657 | 28.6% | **−0.180** | 0.76 | −8.0 |
| Same signals, zero cost | 4,205 | 34.6% | +0.024 | 1.04 | +1.1 |
| Control: random direction at V2's times | 4,294 | 28.0% | −0.209 | 0.73 | −9.9 |

**Why it fails:**
- Its signal is worth only about +0.02R gross, which is statistically indistinguishable from random entry.
- Spread and slippage cost about 0.2R per trade, because an M15-ATR stop on gold is only a few dollars wide.
- At about 500 trades a year, V2.05 is mainly a cost-paying machine.

Adding more indicators would not fix this: the gross edge is close to zero.

### Testing evidence: previous backtest was invalid

The tester log shows that the run labelled "2024-01-01 to 2026-11-30" actually covered **2026-09-09 to 2026-11-30**, using generated ticks ("no real ticks"). The EMA200(H4) warm-up consumed most of that period, leaving about 25 trades. The OneRoyal tester runs failed with "no history data". **V2 had never been validated.**

### Other V2.05 issues

These were addressed in V3:
- Reporting existed only in the Experts log, and session statistics reset on restart.
- There was no news filter.
- There was no trailing stop or break-even, though this was neutral since neither was shown to help.

---

## 2. Research method

The research code is in [research/](../research), so every figure here can be reproduced.

**Data.** M5 XAUUSD bars, 2009-01 to 2025-09, from the Hugging Face dataset `ZombitX64/xauusd-gold-price-historical-data-2004-2025`.
- It is an MT5 export in broker server time: the daily break is at 00:00, the usual GMT+2/+3 convention.
- It is third-party, of unverified provenance, and has no spread data. 2025 is incomplete.
- Dukascopy tick data was unreachable from this machine.
- **These bars are suitable for comparing ideas, not for estimating OneRoyal-specific results.**

**Engine ([rof_engine.py](../research/rof_engine.py)).**
- Signals use completed bars only. Entry is at the next M5 open.
- Buys fill at the ask and sells exit at the ask.
- If one bar touches both SL and TP, the SL is assumed to fill first. A price gap through the SL fills at the open.
- The engine enforces one position at a time, 3 entries per day, a 2% daily stop (expressed as −4R), entry hours 02:00–22:00, no entries on Friday after 19:00, and a forced close on Friday at 21:30.
- Engine check: random-direction entries return −0.008R gross (≈ 0, so the engine is unbiased).

**Cost models.**
- *Base:* spread = max($0.30, 1 basis point of price); slippage $0.05 per fill and an extra $0.10 on stop fills; no commission.
- *Stress:* spread = max($0.50, 2 bp); slippage $0.10 per fill and $0.25 on stops; commission $7 per lot round turn.

**Protocol.**
1. In-sample (IS) period: 2009-06 to 2017. Out-of-sample (OOS) period: 2018 to 2025-09.
2. Families and parameter grids were fixed in advance and kept small.
3. A configuration was frozen before any OOS look.
4. Then: OOS test, walk-forward (3-year IS window, 1-year OOS, rolling), parameter sensitivity, cost stress and Monte Carlo (5,000 bootstrap runs).

## 3. Results and strategy selection

### Stage 1: five families, IS only, default parameters

| Family | Trades | E[R] base | E[R] stress |
|---|---|---|---|
| A: V2.05 baseline | 4,314 | −0.187 | −0.414 |
| E: V2 plus H1 ADX ≥ 20 | 2,338 | −0.173 | −0.394 |
| B: H1 Donchian-20, 2 ATR stop, 3 ATR trail | 867 | +0.044 | −0.020 |
| C: Asian-range London breakout, 2R | 1,589 | −0.127 | −0.242 |
| D: M15 Bollinger mean reversion, ADX < 18 | 615 | −0.257 | −0.447 |

Short-horizon ideas lose to costs. Of the five, only trend-following was viable.

### Stage 2: trend-following grid, IS only

The grid covered H1 and H4 timeframes, Donchian length N ∈ {20, 55}, stop ∈ {2, 3}×ATR and trail ∈ {3, 4}×ATR. **All 16 cells were positive at base cost** (+0.005 to +0.113R), so the edge isn't confined to one lucky parameter set.

### Stage 3: component ablation, IS only

| Component | Effect on E[R] | Decision |
|---|---|---|
| H4 EMA50/200 trend filter | +0.104 with, +0.010 without | **Kept** |
| Break-even at 1R or 1.5R | no change | Off by default |
| H1 ADX ≥ 20 or ≥ 25 | made results worse (+0.045 / −0.012) | Dropped |
| Skip extreme volatility | slightly worse | Not used as a filter |
| Fixed 4R TP plus trail | +0.106, about equal | Kept: a server-side TP protects profit if the EA disconnects |

Partial closes were not tested, so they are **not implemented**.

### Stage 4: OOS test of the frozen configuration

The frozen configuration was H1 Donchian-55, H4 EMA filter, 2 ATR stop, 3 ATR trail, 4R TP. **It failed:**

| Test | Trades | E[R] | PF | Note |
|---|---|---|---|---|
| OOS, base costs | 521 | **−0.065** | 0.88 | t = −1.1; Monte Carlo P(loss) = 88% |
| OOS, stress costs | 523 | −0.116 | 0.80 | |
| Walk-forward (pre-specified method) | 559 | **+0.075** | 1.17 | t = 1.38, not significant |

Diagnostics on the OOS period (not clean evidence):
- Shorts lost money in the 2018–2025 gold bull market (−0.20R). They made money in-sample (+0.13R), so this reflects the market regime and is not grounds for going long-only.
- Holding positions over weekends gave no consistent gain.
- H4 variants were far more robust to costs than H1.

### Stage 6: the configuration V3 uses by default

**H4 Donchian-55, H4 EMA50/200 filter, 2 ATR stop, 3 ATR trail, 4R TP.** It was selected after the OOS look, so the OOS figures below are optimistic.

| Metric | Value |
|---|---|
| Period | 2009-06 to 2025-09 |
| Trades | 425 (about 27 a year) |
| Win rate | 43.8% |
| E[R], base costs | **+0.104** |
| E[R], stress costs | +0.080 |
| Profit factor | 1.25 |
| t-stat | **1.72** (p ≈ 0.09) |
| Max drawdown at 0.5% risk | −8.3% (−17.1R) |
| Worst losing streak | 7 |
| E[R] in-sample / out-of-sample | +0.108 / +0.101 |

Monte Carlo (5,000 runs) gives a median max drawdown of −7.7% (worst 5%: −14.0%), a median return of +23% over the full period, and a 4% probability of ending at a loss.

**Expected return is modest: about 27 trades a year × 0.1R × 0.5% ≈ 1.4% a year.**

Breakdowns (full period):
- *By regime:* strong bull +0.196R (218 trades), strong bear +0.033R (146), extreme volatility −0.43R (12).
- *By session:* Asia +0.18R, New York +0.12R, London −0.11R.

Full per-year results are in [results/stage6_output.txt](../research/results/stage6_output.txt).

### Why V3 is expected to beat V2, and how strong that claim is

The evidence for this claim:
- V3 has about 1/18th of V2's trade count, which cuts cost drag sharply.
- Its stops are about 2×ATR(H4), so the spread is around 1–3% of R instead of 10–20%.
- Its signal has positive gross expectancy in both periods, while V2's gross edge is about zero.

The claim is limited:
- The H4 configuration was chosen after an OOS look.
- t = 1.7 is not significant at the 5% level.
- In 2018–2025, most of the profit came from gold's long-side trend.

**This is an improvement in expected value, not a proven edge.**

## 4. Strategy as implemented in V3

| Timeframe | Role |
|---|---|
| H4 | Trend filter: EMA50 > EMA200 for buys, < for sells. Entry: the completed H4 close is beyond the highest high (or lowest low) of the previous 55 completed H4 bars. ATR(14, H4) sets the stop and trail. |
| H1 | Regime label only, for reporting (ADX, ATR vs its 100-bar average). |
| M5 | Execution timing: the entry is a market order within the first 15 minutes of the next H4 bar. Management runs once per completed M5 bar. |

**M15 and M5 entry refinement were rejected.** Testing showed short-horizon logic adds cost faster than it adds edge (stage 1).

**Management:**
- **Initial SL:** 2×ATR(H4).
- **TP:** 4R.
- **Trailing stop:** a chandelier trail at 3×ATR(H4) from the best completed M5 close since entry. It only ever tightens.
- **Restart-safe:** the best close is recomputed from price history, so no state needs saving.
- **If a stop move is rejected:** the error is logged and the move retried on the next bar. The existing stop, which is within budget, stays in place.
- **Break-even:** optional, off by default.

**Market regime labels** (logged with every decision and trade):
- STRONG_BULL: H4 EMAs up, close above the fast EMA, H1 ADX ≥ 20.
- STRONG_BEAR: the mirror image.
- RANGE: H1 ADX < 18.
- HIGH_VOL: H1 ATR more than 2× its 100-bar average.
- UNCLEAR: anything else.

The labels are diagnostic only. They do not gate entries: no regime gate improved IS results, and an untested gate would be uncontrolled adaptation.

**When V3 does not trade:**
- no breakout, or the trend filter disagrees;
- outside the entry window or entry hours, or on Friday after the cut-off;
- the daily loss limit or the 3-entry limit has been hit;
- the spread is above 80 points, or above 20% of the stop distance;
- the risk-based volume is below the broker's minimum lot (**the minimum is never forced**);
- margin is insufficient;
- a news window is active (live only);
- the daily baseline is unreliable, the protection timer is down, an emergency close is pending, or a position or order is already open.

## 5. Important inputs

| Input | Default | Meaning |
|---|---|---|
| InpMagicNumber | 30122026 | Differs from V2's, so V3 never touches V2, manual or other-EA positions. |
| InpRiskPercent | 0.50 | Planned loss at the SL as % of equity. Hard-capped at 0.50. |
| InpDailyLossLimitPct | 2.00 | Daily loss limit vs day-start equity, including floating P/L and excluding cash flows. Hard cap 2.00. |
| InpCloseOnDailyLimit | true | Closes V3's own positions when the limit is breached. |
| InpMaxTradesPerDay | 3 | Hard cap 3. |
| InpMaxLotLimit | 1.00 | Hard cap 1.00. |
| InpCommissionRoundTurnPerLot | 0.0 | **Set this to your OneRoyal account's commission** (open + close, per 1.00 lot). |
| InpPositionScope | any position on the symbol | The one-position rule. It is raised automatically on netting accounts. |
| InpMaxSpreadPoints / InpMaxSpreadStopPct | 80 / 20% | Spread guards. |
| InpDeviationPoints | 30 | Maximum slippage per request. |
| InpEntryStartHour / InpEntryEndHour | 2 / 22 | Entry hours, in broker server time. |
| Friday inputs | last entry 19:00, close 21:30 | Combined with the broker's Friday session end and a stale-tick close. |
| InpSignalTF | H4 | Signal timeframe. **H1 is the variant that failed OOS.** |
| InpFastEMA / InpSlowEMA | 50 / 200 | Trend filter. |
| InpDonchianBars | 55 | Breakout channel length. |
| InpStopATRMultiplier / InpRewardRisk / InpTrailATRMultiplier | 2.0 / 4.0 / 3.0 | Stop, TP and trail settings. |
| InpUseBreakEven / InpBreakEvenR | false / 1.0 | Break-even, which showed no benefit in testing. |
| InpEntryWindowMin | 15 | Minutes after the H4 close during which entry is allowed. |
| InpUseNewsFilter, InpNewsCurrencies, before/after minutes | true, USD, 30/30 | News filter using the MT5 economic calendar (high-importance events only). |
| InpBlockIfCalendarDown | false | If true, no entries are made while the calendar can't be read. |
| InpWriteReports | true | Writes CSV reports. |
| InpStatsFromDate | 1970 | Start date for the statistics. |

## 6. Reporting and audit

Reports are written to the terminal's `Common\Files\ROF_V3\<login>_<symbol>_<magic>\` folder. Strategy Tester runs use a `TESTER_` prefix.

| File | Content | How it is built |
|---|---|---|
| trades.csv | One row per **complete position**: times, holding minutes, volume, average entry and exit, initial SL/TP, planned risk, budget, profit, commission, swap, fee, net, R, exit reason, regime, session, deal counts | Regenerated from deal history after every close, at day change and on exit |
| summary_daily / weekly / monthly.csv | Trades, wins, losses, win %, gross profit and loss, net, PF, average R, largest loss | Regenerated |
| diagnostics.csv | Win rate, PF, net, average win and loss, expectancy, average R, longest winning and losing streaks, largest loss, max closed-trade drawdown (money and %), trades per week, results by regime, session, direction and exit reason, risk exceptions, rejection counts | Regenerated |
| decisions.csv | Every signal, entry, rejection and failed entry, with the reason, regime, session, equity and spread | Append-only journal |
| daily_equity.csv | Baseline, cash flow, end equity, daily P/L, min/max equity seen, intraday drawdown, whether the limit was hit, baseline method | Append-only |

**Risk exceptions.** Losses beyond 105% of the planned loss or of the 0.5% budget (from gaps or slippage) are counted in diagnostics.csv and flagged in the log.

**Limitations.**
- decisions.csv and daily_equity.csv only cover periods when the EA was running.
- Intraday min/max equity is only observed on ticks and timer events.
- Max drawdown in diagnostics.csv is based on closed trades; the MT5 report gives equity drawdown.
- In the tester, market orders have no requested price, so slippage is left blank rather than shown as 0.

## 7. Compilation

V3 was compiled with the MetaEditor command line on this machine, with **0 errors and 0 warnings** (MetaEditor build installed in `C:\Program Files\MetaTrader 5`).

```
MetaEditor64.exe /compile:"<path>\ROF_Gold_Trader_V3.mq5" /log:"<path>\compile.log"
```

Or in MetaEditor: open the file, then Compile (F7). The file depends only on `<Trade/Trade.mqh>`.

## 8. MT5 test configuration and results

Settings:
- Strategy Tester: XAUUSD, M5 chart. Any chart timeframe works, since the EA uses H4, H1 and M5 internally.
- Model: every tick based on real ticks.
- Deposit $10,000 USD, leverage 1:500.
- **Set `InpSignalTF` explicitly.** MT5 reuses the previous run's values for inputs a config file omits; this happened once during testing and is why the H1 run below exists.

All runs below used the **MetaQuotes-Demo server**, since the terminal's saved account is MetaQuotes-Demo. **No OneRoyal backtest was possible**: in the earlier runs, the OneRoyal server returned "no history data".

| Run | Data coverage | Trades | Net | PF | Avg R | Max DD | Notes |
|---|---|---|---|---|---|---|---|
| **V3 default (H4)** | 2025-01-02 to 2026-11-30, **79% real ticks** | 29 | **+$501 (+5.0%)** | 3.40 | +0.44 | 0.85% (closed trades) | All longs. **No trades after 2025-12-26: 90 signals were rejected because the risk volume was below 0.01 lot.** No loss exceeded plan. |
| V3 with H1 signal | same | 167 | +$1,556 (+15.6%) | 1.46 | +0.25 | 4.45% | The configuration that **failed** the 2018–2025 OOS test (−0.065R). 2025–26 was a strong trending regime for gold. 5 losses exceeded plan by >5% (gaps). |
| Smoke test (H1) | 2026-09-01 to 11-30, real ticks | 19 | +$397 | 1.98 | +0.59 | 2.0% | Runtime check only. |

Reports, CSVs and the MT5 HTML report are in [research/results/](../research/results).

**These samples are far too small to judge profitability.** The research protocol needs several hundred trades; at about 27 trades a year, the H4 configuration needs about 10 years to produce that many.

## 9. Known limitations and unresolved issues

1. **Weak evidence.** E[R] is about +0.10R with t ≈ 1.7, the configuration was chosen after an OOS look, and the research data is third-party and has no spread column. A positive backtest here does not demonstrate profitability.
2. **Tradability on $10,000 at 0.5% risk.** With gold near $4,000, H4 stops are often wider than $50/oz, so even 0.01 lot would exceed the risk budget. V3 then correctly refuses to trade: 90 of the 2026 signals were rejected. On this account V3 will trade rarely until volatility falls or equity rises. Options are a decision for you; see the recommendation.
3. **No OneRoyal backtest.** The OneRoyal tester had no history. OneRoyal's real spreads, commission, swaps and stops/freeze levels must be confirmed on the demo account. V3 reads all symbol properties at runtime and prints them at start-up.
4. **News filter.** It works only in a live terminal, using the MT5 economic calendar. **Backtests contain no news filter.** If the calendar is unavailable live, V3 logs "NEWS FILTER NOT FUNCTIONING" and, by default, keeps trading.
5. **Swap** is not included in planned risk. It is reported per trade (positions are held for up to a week).
6. **Gaps and slippage.** The 0.5% is planned risk at the stop price. Gaps can exceed it; the H1 run had 5 such cases. They are reported as risk exceptions.
7. **Daily baseline.** It is reloaded from terminal global variables, which are flushed on every change but can be lost if the terminal crashes before a flush. Without saved state it is reconstructed from deal history plus M1 prices at midnight; if that is incomplete, entries are blocked (fail-closed). Global variables are deleted by the terminal after 4 weeks without access.
8. **Restart during a trading day.** This was code-reviewed and inherited from V2.05, but **not exercised in a live restart test**. It should be tested on the demo account: restart with a position open, and restart after the daily limit has been hit.
9. **Entry timing.** The research entered at the first M5 bar after the H4 close. The EA allows a 15-minute window, so a spread rejection can be retried. This is a small, documented difference.
10. **Not done in this work:** a OneRoyal forward test, a live restart test, a Monte Carlo test on MT5 trade lists, and a check of the entry rule's stability over different week-start conventions.

## 10. Recommendation

**Requires correction before it can be relied on. Suitable only for further demo testing as a research instrument.**

- V2.05 should **not** be used: its edge is negative after costs (strong evidence, more than 8,000 simulated trades).
- V3's engineering is in good shape. It compiles with no errors or warnings, runs cleanly in MT5, its risk sizing was verified in tester trades (realised loss at the stop ≈ −1.00R), its reports are history-based, and it never forces the minimum lot.
- The strategy's edge is unproven, and at the default settings V3 will trade very rarely on a $10k account at current gold volatility.

**Decisions needed from you:**
1. **The tradability limit.**
   - (a) Accept infrequent trading, which is the most capital-preserving option.
   - (b) Run the demo at a higher equity level.
   - (c) Test smaller stop multipliers in research *before* any change. Untested changes are not recommended.
2. **The OneRoyal commission value**, for `InpCommissionRoundTurnPerLot`.
3. **Whether to push `develop` to GitHub.** Nothing has been pushed or merged.

Suggested demo procedure:
1. Attach V3 to XAUUSD on the OneRoyal demo account and confirm the start-up line, which shows filling modes, stops level and tick value.
2. Check the reports folder daily.
3. Run the restart tests in item 8 of section 9.
4. Compare realised spreads and slippage with the research cost model.
5. Don't draw conclusions about profitability until at least 100 completed trades.
