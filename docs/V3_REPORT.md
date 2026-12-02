# ROF Gold Trader V3: audit, research, implementation and validation report

Date: 2026-12-02 · **Revision 3** (corrections after the final technical review; see section R3, which takes precedence over older figures below) · Revision 2: 2026-12-01 · Branch: `develop` · Source: [ROF_Gold_Trader_V3.mq5](../ROF_Gold_Trader_V3.mq5) · Tests: [tests/ROF_V3_Tests.mq5](../tests/ROF_V3_Tests.mq5), [research/tests/](../research/tests)

**Bottom line.** V2.05 has no trading edge: it loses about 0.18R per trade after costs over more than 8,000 simulated trades. V3 replaces its strategy with an H4 trend-breakout system. That system was the most robust of the five families tested, but the evidence for it is **weak** (t ≈ 1.7, chosen after an out-of-sample look). V3 compiles cleanly and runs correctly in MT5. **Recommendation: requires correction before it can be relied on; at most, run it for further demo testing.** See section 10.

The review corrections did not change any hard limit (0.5% risk per trade, 2% daily loss, 3 entries a day, 1.00 lot). They did not redesign the strategy or remove any safety feature.

---

## R4. OneRoyal-Demo verification (2026-12-02)

No EA, strategy, limit or validated constant was changed in this step. All runs used the repository sources (EA and test EAs recompiled: 0 errors, 0 warnings). The account login is redacted from the saved files.

### Broker facts ([probe output](../research/results/oneroyal_probe_2026-12-02/ROF_BrokerProbe_OneRoyal-Demo_XAUUSDs.txt), read-only script [tools/ROF_BrokerProbe.mq5](../tools/ROF_BrokerProbe.mq5))

| Item | OneRoyal-Demo |
|---|---|
| Gold symbol | **XAUUSDs** ("Classic Metals"; no plain XAUUSD; also XAUUSD.24_7s and XAUEURs — use XAUUSDs) |
| Contract | 100 oz, point 0.01, tick value $1, min lot 0.01, step 0.01, stops level 0, market execution |
| Margin | 0.01 lot ≈ $7.20 at $3,600 (account leverage 1:1000) |
| Swap | points mode: long **−66.8**, short **+27.9** = USD per 1.00 lot per night; triple on Wednesday |
| Commission | not exposed to MQL5; the OneRoyal Strategy Tester charged **$0.00** on 56 deals (to confirm on the first closed demo deal; the EA logs `COMMISSION MISMATCH` if it differs) |
| Weekly template | Mon–Thu trade 01:01–23:59, Fri 01:01–23:55, no weekend session |
| Real daily break (M1, 2026-08-21..12-02) | always **23:59 → 01:01** (56 times); weekend Fri 23:55 → Mon 01:01. **No shift across the Oct/Nov 2026 US/EU DST changes**; spring not observed |
| Holidays | early closes at 21:31 on Labor Day (2026-09-07) and Thanksgiving (2026-11-26), one Friday close at 21:46 — not in the template, so rejected fail-safe by the R3.1 rule |
| Spread (ticks, 2026-11-20..12-02) | median 23 points, p99 28, max 49; first 30 min after a reopen: median 26, p99 40, max 49 |

**Consequences:**
- The R3.1 rule reads OneRoyal's own template, so the explained closure is 23:59–01:01 widened by 60 min. Because OneRoyal's break did not move, the DST tolerance is not needed there in autumn. It only widens the residual blind band; it does not let missing in-session data pass. Keep it until a spring DST change has been observed.
- **H1 calibration:** spreads never exceeded 49 points, so `InpReopenSpreadPoints = 80` and `InpMaxSpreadPoints = 80` stay as they are. At normal spreads, the forced daily-limit close is never deferred (confirmed by the scenario below).

### MT5 runs on OneRoyal-Demo XAUUSDs ([results](../research/results/mt5_oneroyal_2026-12-02/))

| Run | Result |
|---|---|
| Unit tests (`ROF_V3_Tests`) | **103 passed, 0 failed**, including the live broker-schedule check |
| Reopen scenario (`ROF_V3_ReopenScenario`) | **7 passed, 0 failed**. Reopen detected at 01:01 after the 62-min break with spread 23 points; the 2.06% loss closed at once (no deferral); the 2.90% loss closed at once by the 2.5% backstop |
| Default H4 backtest, real ticks, 2025-01-02..2026-11-30, $10,000 | **28 trades, +$373.34 (+3.7%)**, 18 wins / 10 losses, PF 2.50, average +0.34R, worst −1.03R, max equity drawdown 1.68%, swap −$56.16, commission $0.00. No loss exceeded the 0.5% budget by more than 5% |

**Reading the backtest honestly:**
- All 28 trades were **buys**, during gold's 2025 rise from about $2,600 to over $4,000. The result says little about falling or sideways markets.
- **356 entry checks were rejected** because 0.01 lot would risk more than 0.5% (about 4 of every 5 entry checks; none of the 37 sell signals could be traded). Another 68 were blocked by the one-position rule and 4 by the Friday cut-off. The minimum lot was never forced.
- It is a single 23-month sample on one broker. It does not establish an edge. MetaQuotes-Demo gave 29 trades and +$501.41 over the same period.
- Five trailing-stop moves were rejected with `10018 market closed` at 00:00 server time (OneRoyal opens at 01:01). The existing stop stayed in place and the move was retried at the next bar. This delays trailing by up to one bar but never loosens protection. It is noted as a possible improvement, not changed.

### Swap research with OneRoyal's rates ([stage 9](../research/results/stage9_oneroyal_swap.txt), [script](../research/run_stage9.py))

Validated H4 configuration, rev3.1 data rule, 2009-06..2025-09, swap long −66.8 / short +27.9:

| Costs | E[R] no swap | E[R] OneRoyal swap | t (with swap) | Break-even long swap |
|---|---|---|---|---|
| Base | +0.120 | **+0.072** | 1.18 | about −$140 |
| Stress | +0.089 | **+0.042** | 0.69 | about −$110 |
| OneRoyal spread (0.28) | +0.124 | **+0.077** | 1.25 | about −$144 |

- OneRoyal's swap removes about 40% of the researched edge. Longs pay about −0.11R per trade in swap, while shorts earn about +0.05R.
- The edge stays positive in every model, but **it is not statistically significant (t 0.7–1.25)**.
- Caveat: a fixed −$66.80 applied to 2009–2016 prices (gold at $1,000–1,800) overstates the early-years cost, because swaps scale roughly with price.

### Status after R4

- **Done:** the OneRoyal session probe, swap rates, spread calibration, and the unit and scenario tests on OneRoyal.
- **Still open before controlled demo trading:** confirm commission on the first closed demo deal; the live restart and news tests (R3 items 3–4); and watching a spring DST change.
- **Unchanged:** the edge is weak, and on $10,000 at 0.5% risk most signals cannot be traded at 0.01 lot.

---

## R3.1 Final correctness check: midnight gaps and holidays (2026-12-02)

### Concern 1: midnight-gap handling. **Confirmed defect, fixed.**

**The defect.** Revision 3's `LongestUnexplainedGapSec()` contained:

```
if(DayStartOf(times[i - 1]) != DayStartOf(times[i]))
   continue;   // bars on different server days: market closure
```

This classified **every** gap whose neighbouring bars lie on different server days as a closure, without consulting the schedule. Example: the feed stops at 21:00 and resumes at 02:00. That gap contains about 2 hours of trading time, but it crossed midnight, so it was ignored. The Python engine had the same rule.

**Broker schedule evidence.** [tools/ROF_SessionProbe.mq5](../tools/ROF_SessionProbe.mq5), run in the MetaQuotes-Demo Strategy Tester ([output](../research/results/mt5_rev31_2026-12-02/session_probe/probe_output_MetaQuotes-Demo.txt)):
- The weekly template from `SymbolInfoSessionTrade()` is **Mon–Fri trade 00:00–23:00, no Sunday session, Saturday 00:00–00:00 (zero length)**.
- The real M1 data shows the daily break at **00:00–01:00** in normal weeks (2025-03-04/05, 2025-04-02/03) and at **23:00–00:00** in the US/EU DST-mismatch week (2025-03-11/12).
- So the weekly template is fixed in server time and matches the real break **only in the DST-mismatch weeks**. A strict template check would flag the normal daily break as missing data for most of the year.

**Fix:**
- The midnight shortcut is removed.
- A gap is explained only by the broker's **scheduled** closure, widened by exactly the observed one-hour DST shift (`DST_BREAK_TOLERANCE_SEC = 3600`) and merged (`WidenAndMerge()`).
- The **in-session** part of each gap is measured (`UncoveredSec()`). If it totals 30 minutes or more, every bar it overlaps is flagged.
- If the broker publishes no schedule, the bar is rejected.
- **Research uses the same rule:** `rof_data.in_session_segments()` applies the probed template, so in-session = Mon–Fri 01:00–22:00 server time.

**Tests:** both implementations pass:
- a genuine in-session gap crossing midnight (21:00 → 02:00), flagged in both the bar before and the bar after midnight;
- the legitimate daily break and the DST-shifted break, both accepted;
- weekend, holiday and thin-market cases.

| | Result |
|---|---|
| MQL5 tests | **103 passed, 0 failed** |
| Python tests | **28 passed** |
| MetaEditor (EA and test EA) | 0 errors, 0 warnings |

**Residual (documented, not fixable without date-specific data):** a genuine gap lying entirely inside the ±60-minute band around the scheduled break (in practice 22:00–01:00 server time) can't be told apart from a DST-shifted break, so it is not detected. A test documents this behaviour.

**Impact:**
- **MT5, default H4, 2025-01 to 2026-11 (A3.1):** identical to rev3: 29 trades, +$501.41 (matching MT5's report), the same 2 rejections. The old shortcut never hid a gap in this data.
- **Research (stage 8):** 471 flagged H4 bars instead of 294, giving 408 trades at +0.120R (t = 1.92). This was a correctness change, not a performance change; see the caveats in R3, Priority 3.

### Concern 2: what `SymbolInfoSessionTrade()` can establish about holidays. **Limitation, handled fail-safe.**

**What it can do:**
- Its signature takes an `ENUM_DAY_OF_WEEK`, not a date: `SymbolInfoSessionTrade(symbol, day_of_week, session_index, from, to)`. It returns the **recurring weekly** schedule only.
- It **cannot** establish date-specific holiday closures, early closes or late openings.

**Verified with the probe** against real M1 data:

| Date | Weekly template says | Real data |
|---|---|---|
| Good Friday 2025-04-18 | Open | Closed Thu 23:59 → Mon 01:00 |
| Christmas Eve 2025-12-24 | Open until 23:00 | Early close at 20:45; a 59-minute pause at 01:06 |
| New Year's Day 2026 | Open | Closed |
| 4 July 2025 | Open | A 383-minute pause, 04:05–10:28 |

**Fail-safe behaviour under rev3.1:**
- Holiday time the template calls "trading" is treated as missing data. A signal bar containing a holiday early close or intraday pause is **rejected**.
- A **full-day** closure produces no bars that day, and does not affect the neighbouring days' bars (tested).
- Nothing incomplete is accepted because of a holiday.
- **Cost:** a few legitimate holiday-session signals are lost; signals are rejected, never wrongly accepted.

**Related limitation that remains** (section 9): the weekend protection also uses the weekly template, so it can't anticipate holiday Friday closures. Holding a position into an unexpected holiday closure is still possible. The data-integrity rule can't prevent this; it only affects entries.

**OneRoyal:** the probe must be run on the OneRoyal terminal to read *their* template and check that their daily break also moves by exactly one hour. If it doesn't, `DST_BREAK_TOLERANCE_SEC` must be reviewed. This is a blocker before demo trading (see the R3 blockers).

---

## R3. Revision 3: corrections after the final technical review (2026-12-02)

**Baseline preserved.** Revision 2 is kept as git tag `v3-rev2` (commit 5225633) and as [versions/ROF_Gold_Trader_V3_rev2.mq5](../versions/ROF_Gold_Trader_V3_rev2.mq5).

**Not changed:**
- the hard limits: 0.5% risk per trade, 2% daily loss, 3 entries a day, 1.00 lot;
- the validated H4 strategy constants, and their input defaults (checked with `git diff v3-rev2`);
- no strategy parameter was optimised.

**Evidence:** everything below was verified with MetaEditor, the MT5 Strategy Tester and Python `unittest`. The files are in [research/results/mt5_rev3_2026-12-02/](../research/results/mt5_rev3_2026-12-02) and [stage8](../research/results/stage8_rev3_data_rule_and_swap.txt).

**Data source:** all MT5 runs used **MetaQuotes-Demo** data. They prove the code behaves correctly, **not** that it is compatible with OneRoyal.

### Priority 1: H2, unreliable daily baseline (fixed)

**Baseline states.** The day baseline is now one of four kinds:

| Method | Meaning | Status |
|---|---|---|
| 0 | Live capture at the first tick of the day | Reliable |
| 1 | Reconstructed from history, complete | Reliable |
| 2 | Reconstructed from history, incomplete | Unreliable |
| 3 | Current-equity fallback (e.g. account funded today) | Unreliable |

**Behaviour:**
- **While the baseline is unreliable:** the daily limit is **neither latched nor enforced by closing positions** (`DL_SUSPENDED`, logged every 5 minutes). New entries stay blocked (`REJ_BASELINE`), and open positions keep their stop loss.
- **When a reliable baseline arrives:** the daily loss is recalculated, logged, and `CheckDailyLossProtection()` runs immediately, so a genuine breach is latched and enforced at once.
- **After a restart:** a latch saved with an unreliable baseline is **discarded** and re-evaluated, while a latch saved with a reliable baseline is **restored**.
- **Cash flows:**
  - captured baselines (methods 0 and 3) count only deals *after* the capture time;
  - baselines reconstructed to midnight (methods 1 and 2) count deals *from* midnight;
  - this fixes reviewer item L4, a deposit stamped exactly at midnight.

**Tests:** 13 MQL5 checks, all passing. They cover:
- account funded today → method 3, unreliable, no double-counted deposit;
- entries blocked with `REJ_BASELINE`;
- a 4.8% loss against an overstated unreliable baseline does **not** latch;
- no retry before 60 s, and a reliable baseline after the retry (~60 s);
- the recalculated loss is below the limit, so no latch;
- a genuine 2.9% loss against a reliable baseline latches at once;
- a restart *before* recovery discards the unreliable latch, and a restart *after* recovery restores the genuine one.

**Not testable in the tester:** truly missing or delayed M1 history after a terminal start. That is emulated here with an overstated baseline, and must be checked on the OneRoyal demo.

### Priority 2: H1, abnormal spread at the daily reopen (fixed, needs calibration)

**What the EA does:**
- Actual equity is always used; nothing is normalised.
- The **latch is never delayed.** Only the *forced close* may be deferred, and only if **all** of these hold:
  - the spread is above `InpReopenSpreadPoints`;
  - it is within `InpReopenWindowMin` of a detected market reopen (the first tick after at least 15 minutes without ticks);
  - `InpMaxCloseDelaySec` is greater than 0;
  - the loss is below `InpBackstopLossPct`.
- It **closes immediately** when:
  - the spread returns to the threshold or below;
  - the maximum delay is reached;
  - the loss reaches the backstop;
  - or the abnormal spread occurs outside the reopen window.
- The deferral start time is persisted, so a restart cannot reset the delay. It is cleared at the next server day.
- **Hard bounds:** the delay is at most 900 s, and the backstop must be above the daily limit and at most 3%. Entries remain blocked throughout: the latch, the spread cap and the entry hours all apply.
- **Logging:** the trigger loss and spread, each 30-second progress step, the deferral duration and the final close reason all go to the log and to `decisions.csv` (event `DAILY_LIMIT`).

**Evidence on real MetaQuotes-Demo reopen ticks** ([reopen_scenario_H1](../research/results/mt5_rev3_2026-12-02/reopen_scenario_H1/result.txt), 7 of 7 checks pass). The scenario test opens a real EA position and emulates the loss level; everything else is the shipped code.

| Date | Spread at trigger | Loss | What happened |
|---|---|---|---|
| 2026-11-10 01:00:13 | 5,461 points | 2.06% | Latched at once, close deferred; spread back to 46 points after **34 s**, closed at **1.57%** loss. The rev2 code would have closed at 2.06%, so the deferral avoided **0.49% of equity** in spread cost. Entries stayed blocked. |
| 2026-11-11 01:00:10 | 1,661 points | 2.90% | Above the 2.5% backstop: **closed in the same second, no deferral.** |

- **Reopen spreads observed** in the 2026-09 to 11 runs: **173 to 14,891 points at 01:00 server time.**
- **Max-delay path:** never reached on real data, because spreads normalised quickly. It is covered by the unit tests only.

**The default values are provisional and must not be read as safe:**

| Input | Default |
|---|---|
| `InpReopenSpreadPoints` | 80 |
| `InpReopenWindowMin` | 30 |
| `InpMaxCloseDelaySec` | 300 |
| `InpBackstopLossPct` | 2.5 |

**Calibrating on OneRoyal:**
1. Record the XAUUSD spread every few seconds from 00:55 to 01:15 server time, and at mid-session, for at least two weeks.
2. Set `InpReopenSpreadPoints` just above the mid-session spread at the 99th percentile, so that only genuine reopen spikes count as abnormal.
3. Set `InpMaxCloseDelaySec` to about the 95th-percentile time it takes the reopen spread to fall back below that threshold, never more than 900.
4. Keep `InpBackstopLossPct` close to 2%. The difference is the most extra daily loss you accept while waiting for the spread to normalise.
5. Set `InpMaxCloseDelaySec = 0` to restore the strict rev2 behaviour: close at once whatever the spread.

**Not fixable here:** the broker's own server-side stop loss can still be hit by a reopen spread spike. One H1 test position (#18) was stopped at 01:00:00 with 62 points of slippage. This is a known limitation.

### Priority 3: M1, DST mismatch and false incomplete-bar rejections (fixed)

**Root cause.** The rev2 rule compared an H4 bar's M5 bar count with an 8-week median. In the US/EU daylight-saving mismatch weeks the broker's daily break moves by an hour, and in thin markets MT5 creates no bar for a minute without ticks.

**Rule as of revision 3.1** (`BarDataProblem()` and `LongestUnexplainedGapSec()` in the EA, `resample(...)["clean"]` in research):
- A gap in the 1-minute history is **explained** (a market closure) only for the time covered by the broker's **scheduled** non-session intervals (`SymbolInfoSessionTrade`, weekly template), widened by **60 minutes on each side** for the DST shift of the daily break. **Crossing midnight explains nothing** (revision 3 treated every midnight-crossing gap as a closure; see R3.1).
- If the **in-session** part of a gap totals **at least 30 minutes**, it is missing data, and every bar that this in-session part overlaps is flagged. The 30-minute threshold was fixed from the data's gap distribution, not from trading results: since 2018 the research data has only about 20 within-day gaps of 20 minutes or more.
- The weekly template has no date-specific holidays. Holiday early closes and intraday holiday pauses are therefore treated as missing data, and the signal is **rejected (fail-safe)**. If the broker publishes no schedule at all, the bar is rejected.
- The H4 bar's **OHLC must equal the aggregate of its M1 bars**, which detects partly synchronised or corrupted history.
- Invalid OHLC is **never** accepted, and missing M1 history means rejection.
- The signal bar must be clean; at most 3 channel bars may have gaps; corrupted channel bars are never tolerated.

**A defect caught during this work, before release:** the first version classified a gap that *starts* exactly at 00:00 as within one day. That would have flagged the normal daily break as missing data. It is fixed in both the EA and research, with a regression test.

**Tests (revision 3.1):**
- **11 Python tests:**
  - legitimate daily break;
  - DST-shifted break;
  - weekend;
  - **genuine in-session gap crossing midnight**;
  - holiday early close rejected (fail-safe);
  - full-day holiday closure that doesn't affect neighbouring bars;
  - intraday holiday pause rejected;
  - thin-market 20-minute holes accepted;
  - a genuine 45-minute gap;
  - a gap spanning two bars;
  - the documented residual (a gap inside the break band).
- **17 MQL5 checks:** the same cases, plus the widen/merge helper, the live broker schedule being available in the tester, and corrupted OHLC.

**MT5 run A3** (default H4, 2025-01-02 to 2026-11-30, 79% real ticks; rerun with revision 3.1 as **A3.1** with identical results: 29 trades, +$501.41, the same 2 rejections):
- **2** data-integrity rejections, down from 26 in rev2, with **0** in DST-mismatch windows.
- The two left are a 33-minute gap on 2025-09-22 and a 59-minute gap on 2025-12-24 (a holiday session). They may be genuine feed gaps or holiday pauses; both were rejected, the conservative choice.

**Research rerun:** [stage8 rev3.1](../research/results/stage8_rev31_schedule_gap_rule_and_swap.txt); superseded: [stage8 rev3](../research/results/stage8_rev3_data_rule_and_swap.txt).

| Rule | H4 bars flagged | Trades | E[R] | t | In-sample / out-of-sample E[R] |
|---|---|---|---|---|---|
| rev2 count rule | 875 | 362 | +0.116 | 1.73 | +0.130 / +0.103 |
| rev3 midnight-shortcut rule (superseded) | 294 | 417 | +0.099 | 1.62 | +0.097 / +0.101 |
| **rev3.1 schedule rule (validated)** | **471** | **408** | **+0.120** | **1.92** | **+0.117 / +0.123** |

Each rule change was made for correctness, not performance. The rev3.1 figures are **not** an improvement in the edge to rely on:
- t = 1.92 is still not significant at 5%;
- research applies the MetaQuotes-Demo schedule to a third-party dataset whose broker is unknown;
- the in-sample/out-of-sample split has been seen many times by now.

### Priority 4: swap in research (implemented; profitability depends on OneRoyal's rates)

**Engine:** `Cost(swap_long, swap_short, triple_dow)` charges swap at each Monday–Friday server-midnight rollover, with Wednesday triple, so a full week is 7 nights. Swap is included in floating equity, and therefore in the daily-limit check. 4 Python tests cover it.

**Scenarios** (validated configuration, **rev3.1** data rule, 2009-06 to 2025-09; USD per 1.00 lot per night, negative = cost):

| Long, short swap | E[R] base | t | Mean swap per trade | E[R] stress |
|---|---|---|---|---|
| 0, 0 | +0.120 | 1.92 | 0 | +0.089 |
| −25, +5 | +0.098 | 1.59 | −0.021R | +0.068 |
| −50, 0 | +0.070 | 1.15 | −0.049R | +0.040 |
| −75, −10 | +0.039 | 0.64 | −0.081R | +0.009 |
| −100, −20 | +0.007 | 0.12 | −0.112R | −0.022 |
| −150, −30 | −0.049 | −0.83 | −0.169R | −0.078 |

**Break-even long swap:** about **−121** USD per lot per night with base costs, and **−91** with stress costs. Under the rev3 rule these were −101 and −76.

**Conclusion:**
- **The edge stays positive only if OneRoyal's long gold swap is milder than about −$90 to −$120 per lot per night, and it is never statistically significant.** Swap of −$50 already removes about 40% of it.
- In the MetaQuotes-Demo MT5 run, swap averaged −$10.97 over 29 trades (about −0.01R per trade).
- **OneRoyal's rates are unknown.** The EA now prints `SYMBOL_SWAP_LONG/SHORT`, the swap mode and the triple-swap day at start-up; read them on the demo before drawing any conclusion.
- *Simplification:* a constant USD swap is used over 2009–2025, although real swaps vary with interest rates and the gold price.

The EA's planned risk still excludes swap. Adding accrued swap to the stop check would change exits, i.e. the strategy, without research support. Swap is reported per trade and counted in daily equity.

### Priority 5: other reliability fixes

| Item | Change | Verified by |
|---|---|---|
| M4: close detection | A position is closed when the deal history shows all volume out; it no longer depends on the terminal's position list at `DEAL_ADD`. Risk-record clean-up runs hourly, not once per session. | Run A3: 29 positions and +$501.41 in `trades.csv`, exactly matching MT5's report |
| L1: lost risk record | The estimated budget uses the **balance at entry**, not current equity (which already includes the position's floating loss). | Code review |
| L2: stop after slippage | The readjusted SL is rounded toward entry, never looser than planned. | Code review |
| L5: clocks | History queries use `max(TimeCurrent, TimeTradeServer)`. | MQL5 check |
| L8: breakeven trades | Counted as neither win nor loss; `breakeven_trades` added to diagnostics. | Code review |
| L9: drawdown % | Includes deposits and withdrawals. | Code review |
| L10: comment length | Compact `ROF3 B B50.00 E49.80 G1` form, with a whole-currency fallback when over 31 characters. | 3 MQL5 checks |
| L11: test isolation | Test builds use their own `ROFTEST.` global-variable namespace and refuse to start outside the Strategy Tester. | MQL5 check |
| L12: daily budget | **New, stricter entry gate:** an entry is refused when daily loss + 0.5% planned risk would exceed the 2% limit. It is mirrored in research and never triggered historically. | Python test |
| Reports | No `daily_equity.csv` rows for weekend days without P/L. | Run A3: 0 weekend rows (was 199) |
| Start-up log | Prints the H1 settings and the broker's swap specification. | Run log |
| M3: holiday Fridays | **Not changed.** The weekly session schedule does not include holidays. | Remains a limitation |

### Rev3 test results (actual tool output)

| Test | Result |
|---|---|
| MetaEditor: `ROF_Gold_Trader_V3.mq5`, `tests/ROF_V3_Tests.mq5`, `tests/ROF_V3_ReopenScenario.mq5` | 0 errors, 0 warnings each (confirmed in metaeditor.log) |
| MQL5 unit and regression tests (Strategy Tester) | 95 passed in rev3; **103 passed, 0 failed in rev3.1** |
| H1 reopen scenario on real ticks | **7 passed, 0 failed** |
| Python research tests | 23 in rev3; **28 passed in rev3.1** |
| A3: default H4 backtest; trades.csv vs MT5 report | 29 trades, +$501.41 in both |
| B3: news filter on in the tester | 0 trades; 57 entries rejected "news calendar not verified" |

**The rev3 runs used MetaQuotes-Demo data, not OneRoyal.** An attempt to force the daily limit through normal trading (C3) did not trigger under the new L12 gate; the H1 path was therefore tested with the scenario harness instead.

### Tests that require a real OneRoyal demo terminal

These can't be completed in the Strategy Tester:
1. **Broker specification:** the start-up line (filling modes, stops and freeze levels, tick value, contract size, base currency, **swap long/short**, commission).
2. **Spread calibration:** two weeks of spread records around 01:00 and at mid-session, to set the H1 inputs.
3. **Live news calendar:** `NEWS FILTER VERIFIED` at start-up, then `NOT VERIFIED - BLOCKED` after a disconnect.
4. **Real restarts:** with a position open; after the daily limit is hit; during a close deferral; with missing history right after a terminal start (H2 for real).
5. **Execution events:** partial fills, requotes, broker rejections, and `COMMISSION MISMATCH`.
6. **Holiday Fridays:** behaviour around a holiday Friday and the Christmas or New Year sessions.

### Remaining blockers before demo trading

- **H1, H2 and M1 are corrected, and their regression tests pass.**
- **Before *controlled demo trading*:**
  - ~~calibrate the H1 inputs on OneRoyal~~ — done in R4 (spreads max 49 points; inputs kept);
  - ~~run the session probe on OneRoyal~~ — done in R4 (break 23:59–01:01, no autumn DST shift);
  - ~~read OneRoyal's swap rates and rerun the swap research~~ — done in R4 (−66.8 / +27.9; edge E[R] +0.072, not significant);
  - **pass the live restart and news tests** (items 3–4) with no trading, or with minimum size.
- **Not blockers for demo trading, but unresolved:** the edge is weak (t ≈ 1.6); there are few trades on $10k at 0.5% risk; holiday Fridays are not handled; and broker-side reopen stop-outs remain possible.

---

## 0. Review corrections (revision 2)

Every item below was verified with real tools: the MetaEditor compiler, the MT5 Strategy Tester and Python `unittest`. Evidence files are in [research/results/mt5_review_corrections_2026-12-01/](../research/results/mt5_review_corrections_2026-12-01).

### 1. Daily risk simulation

**Before:** the Python engine stopped trading for the day only on *realised* losses of 4R or more. The EA measures equity *including floating P/L* against a day-start baseline that also includes floating P/L.

**Change:** [rof_engine.py](../research/rof_engine.py) now tracks account equity in money.
- The day baseline is equity plus the open position's floating P/L, marked at the first bar of the server day.
- The floating loss is checked against each bar's worst price.
- When the loss reaches 2% of the baseline, the engine closes the position at that equity level (or at the bar open if price gapped through it) and blocks entries until the next server day. This matches the EA's latched limit with `InpCloseOnDailyLimit` set to true.
- The order of entry checks now matches the EA's `EntryGuards`: daily loss first, then the 3-entry count. A unit test caught that the two had been in the opposite order.

**Result:** on the validated H4 configuration, the 2% limit triggered **0 times** in 2009–2025. With one position risking 0.5%, a 2% daily loss needs a large gap or a large floating gain given back. The expectancy conclusions are unchanged.

**Remaining differences between the engine and MT5:**
- The engine checks prices once per M5 bar; MT5 checks every tick.
- The engine models spread; MT5 uses recorded spread.
- The engine does not simulate deposits, withdrawals, swap, margin, partial fills or requotes.
- The engine enters on the first M5 bar after the signal; the EA allows a 15-minute window.
- The engine measures bar completeness against the median for the same slot over the whole dataset; the EA uses the previous 8 weeks.

### 2. Tested timeframe

**Change:** H4 is the default and the protected configuration. The validated settings are defined as constants in the EA (`VAL_*`) and in research (`VALIDATED_V3` with `v3_validated()`):

| Setting | Validated value |
|---|---|
| Signal timeframe | H4 |
| Trend filter | EMA 50/200 |
| Donchian channel | 55 bars |
| ATR period | 14 |
| Stop | 2 × ATR |
| Take profit | 4R |
| Trailing stop | 3 × ATR |
| Break-even | off |
| Incomplete bars tolerated in the channel window | 3 |

**Protection:**
- **Any other setting makes `OnInit` fail** with `INIT_PARAMETERS_INCORRECT`, unless `InpAllowUnvalidatedConfig` is set to true.
- When it is true, the EA prints an UNVALIDATED warning, and `diagnostics.csv` records `strategy_configuration,UNVALIDATED: <differences>`. Integration run C shows this working.
- A unit test confirms that the EA's input defaults equal the validated configuration.

**Evidence required before the timeframe (or any validated parameter) changes:**
1. A pre-registered hypothesis and parameter grid, written down *before* any results are seen.
2. An in-sample test plus an untouched out-of-sample test, using the research engine on validated data.
3. At least 300 out-of-sample trades, with positive expectancy under the **stress** cost model and t ≥ 2.
4. A walk-forward test in which the new setting is chosen by the procedure itself, not picked by hand.
5. An MT5 Strategy Tester run on real ticks.
6. A forward demo test of at least 100 trades.

Until all six exist, the setting may only run with `InpAllowUnvalidatedConfig` set to true and must not be described as validated. The H1 variant already **failed** step 2 (−0.065R out-of-sample).

### 3. Commission

- **Configurable, no invented value:** `InpCommissionRoundTurnPerLot` stays configurable and defaults to 0.
- **Counted once:** commission is added in a single function, `PlannedLossOf()`. Position sizing goes through `RiskVolumeOf()`, which divides the budget by (price loss per lot + commission per lot). Both functions are unit-tested.
- **Zero warning:** if the value is 0, the EA prints a warning at start-up.
- **Mismatch check:** after every closed position, the EA compares the commission the broker *actually charged* (from deal history) with the input. If they differ by more than about 10%, it logs a `COMMISSION MISMATCH` warning. The EA never changes the input itself.
- **Reported:** `diagnostics.csv` shows both the input value and the observed value. Broker fees (`DEAL_FEE`) are reported separately.

**How to enter OneRoyal's commission:**
1. Find the commission in the OneRoyal account specification or the MT5 contract specification, or open one 0.01-lot trade on the demo and read the commission column in the History tab.
2. If the commission is shown **per side**, multiply it by 2.
3. If it applies to a 0.01-lot trade, divide by 0.01. The result is the round-turn commission per 1.00 lot.
4. Enter it as a positive number in the account currency. Example: $3.50 per side per lot → 7.00.
5. After the first closed trade, check the log for `COMMISSION MISMATCH`, and check `commission_observed_round_turn_per_lot` in `diagnostics.csv`.

### 4. News protection

**Changes:**
- **Default is now conservative:** `InpBlockIfCalendarDown` is now **true** by default.
- **What counts as verified:** the calendar is verified only if all of these hold:
  - the calendar read succeeds for every listed currency;
  - every currency has at least one event of any importance in the past 7 days, so an empty or unsynchronised calendar isn't taken to mean "no news";
  - the last successful refresh is no older than 30 minutes.
- **When not verified:** new entries are blocked. The rejection is recorded with its own reason, `news calendar not verified`, separate from `high-impact news window`.
- **Status reporting:** the start-up log and `diagnostics.csv` report the status as one of:
  - `verified`;
  - `NOT VERIFIED (...) - entries blocked`;
  - `NOT VERIFIED (...) - entries allowed WITHOUT protection` (only if the user disables blocking);
  - `DISABLED by input - NO news protection`.

  The EA never reports the filter as working without verified data.
- **Strategy Tester:** the tester has no calendar, so with default inputs **every entry is blocked** (integration run B: 0 trades, 45 rejections). Backtests must set `InpUseNewsFilter` to false, and their reports then say "NO news protection".

### 5. Historical data integrity

**Research ([rof_data.py](../research/rof_data.py)):**
- `validate_bars()` removes rows with non-positive or non-finite prices, inconsistent OHLC, timestamps off the 5-minute grid, and duplicates. Each removal is counted, and conflicting duplicates are counted separately.
- It flags in-session gaps and price jumps larger than 5%.
- **Result on the research data:** 0 bad prices, 0 bad OHLC rows, 0 off-grid timestamps, 0 duplicates. It found **1,095 in-session gaps, totalling 9,139 missing M5 bars** (largest: 2025-07-03 03:00 to 12:10) and flagged 2 price jumps.

**Resampled bars:**
- Every resampled bar now carries its M5 count `n` and a `complete` flag. A bar is complete if it has at least 80% of the median M5 count for the same weekday and time slot, which allows for the daily break and the Friday early close.
- About 17–28 H4 bars a year are incomplete from 2013 onward, and more in 2009–2012 (up to 254).
- **Signal rule** (fixed before results were seen): the signal bar must be complete, and at most 3 of the 55 channel bars may be incomplete, to allow for holiday sessions.
- For transparency, the other possible rules are shown in [stage7](../research/results/stage7_data_integrity.txt): requiring zero incomplete bars gives 242 trades and +0.101R; requiring only the signal bar to be complete gives 425 trades and +0.103R.

**EA:** `SignalDataIntegrity()` rejects a would-be signal if:
- any bar in the signal or channel window has invalid OHLC;
- the signal bar has fewer than 80% of the usual M5 count for its slot (median of the previous 8 weeks), or that count can't be determined because M5 history is too short (fail-closed);
- more than 3 channel bars are incomplete.

These rejections appear in `decisions.csv` and `diagnostics.csv` as `data integrity`. Run A rejected 26 signals this way.

**Known false positive (revision 2; superseded: fixed in R3 and corrected again in R3.1):** in the weeks when US and EU daylight-saving changes don't line up, the broker's daily break moves by an hour. A legitimate H4 bar can then have 36 M5 bars instead of 48, and gets rejected. This only removes trades; it never adds risk. It is documented as unresolved.

**Data source and limitations:** see section 2. The data is third-party M5 bars of unverified origin, with no spread column and an incomplete 2025.

### 6. Gold price validation

- **Configurable range:** the fixed $500–$20,000 range is now set by the inputs `InpMinGoldPrice` and `InpMaxGoldPrice`, with the same defaults. Init requires 0 < min < max.
- **Why a range is needed:** it catches symbols that pass the name check but aren't spot gold in USD per troy ounce, such as gold quoted per gram (about $128 at current prices) or a mis-scaled contract. A price outside the range stops the EA, logs `SYMBOL CHECK FAILED`, and removes the EA from the chart. It is never silent.
- **Base currency:** the symbol's base currency must be XAU (or USD or empty, which some servers use for gold CFDs). Anything else is rejected at init.
- **Override warning:** using `InpExtraAllowedSymbol` logs an explicit WARNING, and the symbol must still pass the currency, calculation-mode, base-currency and price checks.
- **Start-up log:** prints the range, base and profit currencies, and the contract size.

### 7. Reports and tests

- **Reports:** all existing CSV reports are preserved. `diagnostics.csv` gains the news status, the configuration status, and the input and observed commission.
- **Python tests** ([research/tests/test_research.py](../research/tests/test_research.py)): **12 tests, all passing.** They cover:
  - commission counted once (SL = −1.000R exactly; TP net of commission; sizing);
  - the minimum-lot rejection, rounding down and the 1.00-lot cap;
  - the daily limit with a floating gain given back (exact close at +$290 on a $10,500 baseline);
  - entries blocked after the limit until the next day;
  - the 3-entry maximum;
  - the data validator and the incomplete-H4 flag;
  - **no look-ahead**: changing future prices does not change any earlier signal.
- **MQL5 tests** ([tests/ROF_V3_Tests.mq5](../tests/ROF_V3_Tests.mq5)): **58 checks, 58 passed** in the MT5 Strategy Tester. The test EA includes the real `ROF_Gold_Trader_V3.mq5`; its event handlers are excluded with `ROF_TEST_BUILD`, so the tested code is the shipped code. Coverage:

| Area | What is checked |
|---|---|
| Commission once | `PlannedLossOf`, `RiskVolumeOf`, and live `CalculateVolume` on XAUUSD |
| Insufficient minimum lot | A $60 stop on 0.5% of $10k is rejected; "minimum lot is NOT forced" is verified |
| Daily loss | Including deposits and withdrawals, a floating-gain baseline, and the hard-limit constants |
| Restarts | Daily baseline and latched limit reloaded the same day and not on another day; risk record persisted; stale emergency state cleared |
| Partial fills | Planned-loss scaling to the filled volume; comment parsing |
| News-data failure | Decision rules, and the EA's own `NewsBlocks()` blocking in the tester |
| Validation | Gold price, OHLC, bar completeness, protected configuration |

- **Integration runs in MT5:** A (default H4), B (news filter with no calendar) and C (daily limit forced to 0.3%), listed in section 8.

### Defect found and fixed during these corrections

This was inherited from V2.05 and caught by integration run C.

- **Symptom:** when the day-start baseline could not be reconstructed (for example, an account funded on the same day, as in every tester start), the fallback "current equity" baseline kept a midnight timestamp. The day's deposit was then counted again as a cash flow, giving `loss=50.00%` and a spurious daily-limit latch on the first day. This failed safe (it blocked trading) but was wrong.
- **Fix:**
  - The fallback baseline is now stamped with the current time.
  - Cash flows are counted strictly after a *captured* baseline, and at or after a baseline *reconstructed* to midnight.
- **Verified:** the `loss=50.00%` line no longer appears in any run, and entries stay fail-closed with the message "reconstruction gave a non-positive value (e.g. account funded today)".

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

Revision 2 figures, from the corrected engine (floating-equity daily limit) on validated data with the bar-completeness rule. The revision 1 figures are shown for comparison.

| Metric | Revision 2 | Revision 1 |
|---|---|---|
| Period | 2009-06 to 2025-09 | same |
| Trades | **362** (about 23 a year) | 425 |
| Win rate | 43.6% | 43.8% |
| E[R], base costs | **+0.116** | +0.104 |
| E[R], stress costs | +0.086 | +0.080 |
| Profit factor | 1.27 | 1.25 |
| t-stat | **1.73** (p ≈ 0.08) | 1.72 |
| Max drawdown at 0.5% risk | −10.4% (−21.8R) | −8.3% |
| Worst losing streak | 6 | 7 |
| Daily-limit (2%) events | 0 | not modelled |
| With $10k lot sizing (0.01 minimum) | 360 trades, +0.117R; 5 rejected below the minimum lot | not modelled |

Monte Carlo (5,000 runs) gives a median max drawdown of −7.3% (worst 5%: −13.1%), a median return of +22% over the full period, and a **5.1%** probability of ending at a loss.

**Expected return is modest: about 23 trades a year × 0.12R × 0.5% ≈ 1.3% a year.**

Breakdowns (revision 2):
- *By regime:* strong bull +0.192R (184 trades), strong bear +0.079R (130), extreme volatility −0.25R (8).
- *By session:* Asia +0.23R, New York +0.12R, London −0.12R.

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
- a news window is active, or news protection is enabled but the calendar can't be verified (always the case in the Strategy Tester);
- the signal bar is incomplete or has invalid OHLC, more than 3 channel bars are incomplete, or bar completeness can't be verified;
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
| InpCommissionRoundTurnPerLot | 0.0 | **Set this to your OneRoyal account's commission** (open + close, per 1.00 lot). See section 0, item 3. The EA warns at start-up if it is 0, and after each trade if the broker charged something different. |
| InpPositionScope | any position on the symbol | The one-position rule. It is raised automatically on netting accounts. |
| InpMaxSpreadPoints / InpMaxSpreadStopPct | 80 / 20% | Spread guards. |
| InpDeviationPoints | 30 | Maximum slippage per request. |
| InpEntryStartHour / InpEntryEndHour | 2 / 22 | Entry hours, in broker server time. |
| Friday inputs | last entry 19:00, close 21:30 | Combined with the broker's Friday session end and a stale-tick close. |
| InpAllowUnvalidatedConfig | false | If false, the EA refuses to start with any strategy setting that differs from the validated configuration. If true, it runs but every report is labelled UNVALIDATED. |
| InpSignalTF | H4 | Signal timeframe. **H1 is the variant that failed OOS**, and it needs InpAllowUnvalidatedConfig. |
| InpMaxIncompleteWindowBars | 3 | Incomplete bars tolerated in the 55-bar channel. The signal bar itself must always be complete. Part of the validated configuration. |
| InpMinGoldPrice / InpMaxGoldPrice | 500 / 20000 | Plausible gold price in USD per ounce. Outside this range the EA refuses to run. |
| InpFastEMA / InpSlowEMA | 50 / 200 | Trend filter. |
| InpDonchianBars | 55 | Breakout channel length. |
| InpStopATRMultiplier / InpRewardRisk / InpTrailATRMultiplier | 2.0 / 4.0 / 3.0 | Stop, TP and trail settings. |
| InpUseBreakEven / InpBreakEvenR | false / 1.0 | Break-even, which showed no benefit in testing. |
| InpEntryWindowMin | 15 | Minutes after the H4 close during which entry is allowed. |
| InpUseNewsFilter, InpNewsCurrencies, before/after minutes | true, USD, 30/30 | News filter using the MT5 economic calendar (high-importance events only). |
| InpBlockIfCalendarDown | **true** | No entries while the calendar can't be verified, including in the Strategy Tester. Backtests must set InpUseNewsFilter to false and are then reported as having NO news protection. |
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

## 7. Compiling and testing

**Verified on this machine (revision 2, 2026-12-01)**, using the MetaEditor in `C:\Program Files\MetaTrader 5`:

| File | Result |
|---|---|
| `ROF_Gold_Trader_V3.mq5` | 0 errors, 0 warnings |
| `tests\ROF_V3_Tests.mq5` | 0 errors, 0 warnings |
| MQL5 tests in the Strategy Tester | 58 passed, 0 failed |
| Python tests | 12 passed |

### A. Install

1. In MT5, choose File → Open Data Folder, then go to `MQL5\Experts\`.
2. Create the folders `ROF` and `ROF\tests`.
3. Copy `ROF_Gold_Trader_V3.mq5` into `MQL5\Experts\ROF\`.
4. Copy `tests\ROF_V3_Tests.mq5` into `MQL5\Experts\ROF\tests\`. The test file includes `../ROF_Gold_Trader_V3.mq5`, so keep this folder layout.

### B. Compile

- **In MetaEditor:** open each file and press F7. The Errors tab should show `0 errors, 0 warnings` for both.
- **From the command line:**

  ```
  "C:\Program Files\MetaTrader 5\MetaEditor64.exe" /compile:"<DataFolder>\MQL5\Experts\ROF\ROF_Gold_Trader_V3.mq5" /log:"<DataFolder>\MQL5\Experts\ROF\compile.log"
  ```

  The program's exit code is not a reliable success signal. Check `compile.log`, or `<DataFolder>\logs\metaeditor.log`, and confirm that the `.ex5` timestamp changed. During this work, compiling straight after a tester run silently did nothing.

### C. Unit tests (Strategy Tester)

1. Set Expert to `ROF\tests\ROF_V3_Tests`, symbol XAUUSD, any timeframe.
2. Use a short date range (e.g. 2 days), the 1-minute OHLC model, and a $10,000 deposit.
3. Start the test. In the Journal tab, expect: `ROF V3 TESTS: 95 passed, 0 failed`. Any failure is printed as `TEST FAILED: <name>`. (95 checks since revision 3).
4. **H1 reopen scenario (revision 3):** run Expert `ROF\tests\ROF_V3_ReopenScenario` on XAUUSD with real ticks, 2026.11.09 to 2026.11.12, $10,000 deposit; the config is in `research/results/mt5_rev3_2026-12-02/reopen_scenario_H1/tester_config.ini`. Expect `ROF V3 REOPEN SCENARIO: 7 passed, 0 failed`. The dates need tick history that contains those reopens, so use another real reopen date if your server lacks it.
5. Both test EAs refuse to start outside the Strategy Tester and use their own `ROFTEST.` global variables, so they cannot touch live EA state.

### D. Backtest of the validated configuration

1. Set Expert to `ROF\ROF_Gold_Trader_V3`, symbol XAUUSD, M5 chart.
2. Choose "every tick based on real ticks", a $10,000 USD deposit and 1:500 leverage.
3. In the Inputs tab, click **Reset to defaults**, then set **`InpUseNewsFilter = false`**. The tester has no economic calendar; with the default `true`, every entry is blocked.
4. Confirm the Journal shows `Strategy configuration: VALIDATED` and `News protection: DISABLED by input - NO news protection`.
5. Reports go to `<Terminal>\Common\Files\ROF_V3\TESTER_<login>_<symbol>_<magic>\`. Delete that folder before each run, or the append-only journals will mix runs together.
6. **MT5 reuses the previous run's values for any input you don't set.** Always reset to defaults first. The exact configs used here are in `research/results/mt5_review_corrections_2026-12-01/*/tester_config.ini`.

### E. Python research tests

```
cd research
python -m unittest discover -s tests -v                          (23 tests since revision 3)
set ROF_DATA_DIR=<folder with XAU_5m_data.jsonl>
python run_stage6.py / run_stage7.py / run_stage8.py           (validated configuration / data integrity / rev3 rule + swap scenarios)
```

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

**Revision 2 runs** (final code, inputs set explicitly; configs in [mt5_review_corrections_2026-12-01](../research/results/mt5_review_corrections_2026-12-01)):

| Run | Purpose | Result |
|---|---|---|
| A: validated H4, news filter off, 2025-01-02 to 2026-11-30, 79% real ticks | Backtest of the validated configuration | 26 trades, **+$465.79 (+4.7%)**, PF 3.36, average +0.455R, max closed-trade drawdown 0.85%, 0 risk exceptions. 26 signals rejected for data integrity; 82 below the minimum lot (none after 2025-12-26). |
| B: validated H4, **default news filter on**, 2025-01 to 2025-06 | News-data failure | **0 trades.** All 45 entry attempts rejected with "news calendar not verified". Reported as NOT VERIFIED; never claimed as working. |
| C: H1 (unvalidated, opted in), daily limit **0.3%**, 2026-09 to 11 | Forcing the daily limit in MT5 | 13 limit hits. Positions closed by the EA at −0.30% of equity (closes confirmed by the server); 9 later entries rejected that day. Reports labelled UNVALIDATED. The daily limit is only lowered here for the test; the default remains 2%. |

The difference between A and the revision 1 H4 run (29 trades, +$501) comes from the new data-integrity rule. Of the 26 signals it suppressed, many fall in the weeks when the US and EU daylight-saving changes don't line up (see section 9).

Reports, CSVs and the MT5 HTML reports are in [research/results/](../research/results).

**These samples are far too small to judge profitability.** The research protocol needs several hundred trades; at about 27 trades a year, the H4 configuration needs about 10 years to produce that many.

## 9. Known limitations and unresolved issues

1. **Weak evidence.** E[R] is about +0.10R with t ≈ 1.7, the configuration was chosen after an OOS look, and the research data is third-party and has no spread column. A positive backtest here does not demonstrate profitability.
2. **Tradability on $10,000 at 0.5% risk.** With gold near $4,000, H4 stops are often wider than $50/oz, so even 0.01 lot would exceed the risk budget. V3 then correctly refuses to trade: in revision 2 run A, 82 entry attempts were rejected below the minimum lot, and there were no trades after 2025-12-26. On this account V3 will trade rarely until volatility falls or equity rises. Options are a decision for you; see the recommendation.
3. **No OneRoyal backtest.** The OneRoyal tester had no history. OneRoyal's real spreads, commission, swaps and stops/freeze levels must be confirmed on the demo account. V3 reads all symbol properties at runtime and prints them at start-up.
4. **News filter.** It works only in a live terminal, using the MT5 economic calendar. **Backtests contain no news filter.** If the calendar can't be verified live, entries are blocked by default (revision 2). The filter has **not yet been observed working on a live OneRoyal terminal**. Also untested live: whether OneRoyal's terminal synchronises the calendar, and whether the event times line up with OneRoyal server time.
5. **Swap** is not included in planned risk. It is reported per trade (positions are held for up to a week).
6. **Gaps and slippage.** The 0.5% is planned risk at the stop price. Gaps can exceed it; the H1 run had 5 such cases. They are reported as risk exceptions.
7. **Daily baseline.** The double-counted-deposit defect is fixed (section 0). The baseline is reloaded from terminal global variables, which are flushed on every change but can be lost if the terminal crashes before a flush. Without saved state it is reconstructed from deal history plus M1 prices at midnight; if that is incomplete, entries are blocked (fail-closed). Global variables are deleted by the terminal after 4 weeks without access.
8. **Restart during a trading day.** The persistence functions are unit-tested in the tester (baseline, latched limit, risk record, emergency state). A **real terminal restart** with an open position, or after the limit has been hit, has **not been exercised**. It must be tested manually on the demo account.
9. **Entry timing.** The research entered at the first M5 bar after the H4 close. The EA allows a 15-minute window, so a spread rejection can be retried. This is a small, documented difference.
10. **Partial fills** never happen in the Strategy Tester. Partial-fill handling is verified only at the level of its functions (planned-loss scaling, cancelling the unfilled remainder in code review). Real partial fills have not been observed.
11. **Data-integrity limits** (updated for R3.1).
   - The rev2 DST false positives are **fixed** (R3: 26 → 2 rejections).
   - The midnight-gap defect is **fixed** (R3.1).
   - **Remaining:**
     - holiday early closes and intraday holiday pauses are rejected fail-safe, because the weekly session template has no holidays;
     - a genuine gap lying entirely within ±60 minutes of the scheduled daily break can't be detected;
     - the 60-minute DST tolerance was verified on MetaQuotes-Demo only and must be confirmed on OneRoyal with `tools/ROF_SessionProbe.mq5`.
12. **Engine and MT5 differences.** The engine checks once per M5 bar where MT5 checks every tick, models spread rather than recording it, and does not simulate deposits, swap, margin, requotes or partial fills. It enters on the first M5 bar (the EA has a 15-minute window), and judges bar completeness against a whole-dataset median (the EA uses the last 8 weeks).
13. **Test coverage.** The tests confirm the behaviour of specific functions and three scenarios. They are not a proof that the EA is correct in every broker situation.
14. **Not done:** a OneRoyal forward test, a live restart test, a live news-filter test, observing a real partial fill, and a Monte Carlo test on MT5 trade lists.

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
3. **Whether to merge PR #1** after review. `develop` is pushed; nothing is merged, and `main` is untouched.

Suggested demo procedure:
1. Attach V3 to XAUUSD on the OneRoyal demo account and confirm the start-up line, which shows filling modes, stops level and tick value.
2. Check the reports folder daily.
3. Run the restart tests in item 8 of section 9.
4. Compare realised spreads and slippage with the research cost model.
5. Don't draw conclusions about profitability until at least 100 completed trades.
