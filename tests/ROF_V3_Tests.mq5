//+------------------------------------------------------------------+
//|                                              ROF_V3_Tests.mq5    |
//| Unit / integration tests for ROF_Gold_Trader_V3.mq5.             |
//| The EA source itself is included (its event handlers are         |
//| excluded by ROF_TEST_BUILD), so the code under test is exactly    |
//| the shipped code.                                                |
//|                                                                  |
//| Run: Strategy Tester, Expert = ROF\tests\ROF_V3_Tests, symbol     |
//| XAUUSD (any gold symbol), any short period, deposit 10000 USD.   |
//| Result line in the journal:  "ROF V3 TESTS: <n> passed, <m> failed"|
//+------------------------------------------------------------------+
#define ROF_TEST_BUILD
#include "../ROF_Gold_Trader_V3.mq5"

int g_pass = 0, g_fail = 0;

void Check(const bool cond, const string name)
  {
   if(cond) g_pass++;
   else { g_fail++; Print("TEST FAILED: ", name); }
  }

bool Near(const double a, const double b, const double eps = 1e-6) { return MathAbs(a - b) <= eps; }

//--- 1. Commission is counted exactly once
void TestCommission()
  {
   Check(Near(PlannedLossOf(-1000.0, 7.0, 0.10), 1000.70), "planned loss = price loss + commission x volume (once)");
   Check(Near(PlannedLossOf(1000.0, 0.0, 0.10), 1000.0), "planned loss without commission");
   double raw;
   double v = RiskVolumeOf(50.0, -1000.0, 7.0, 0.01, 0.01, 1.0, raw);
   Check(Near(raw, 50.0 / 1007.0), "raw volume uses loss per lot + commission per lot once");
   Check(Near(v, 0.04), "volume rounded down with commission (0.0496 -> 0.04)");
   v = RiskVolumeOf(50.0, -1000.0, 0.0, 0.01, 0.01, 1.0, raw);
   Check(Near(v, 0.05), "volume without commission (0.05)");
   //--- planned loss of the chosen volume never exceeds the budget
   Check(PlannedLossOf(-1000.0 * 0.04, 7.0, 0.04) <= 50.0 + 1e-9, "planned loss of sized volume within budget");
  }

//--- 2. Insufficient minimum lot: rejected, never forced
void TestMinimumLot()
  {
   double raw;
   double v = RiskVolumeOf(50.0, -6000.0, 0.0, 0.01, 0.01, 1.0, raw);   // $60/oz stop on 100 oz
   Check(v == 0.0, "volume below minimum lot is rejected (0)");
   Check(raw > 0.0 && raw < 0.01, "raw risk volume reported (0.0083)");
   v = RiskVolumeOf(1e9, -100.0, 0.0, 0.01, 0.01, 1.0, raw);
   Check(Near(v, 1.0), "volume capped at 1.00 lot");
   //--- EA function on the live tester symbol
   double cash, expected;
   string why;
   double point = SymbolInfoDouble(_Symbol, SYMBOL_POINT);
   MqlTick tk;
   if(SymbolInfoTick(_Symbol, tk) && tk.ask > 0.0)
     {
      double vol = CalculateVolume(ORDER_TYPE_BUY, tk.ask, tk.ask - 60.0, cash, expected, why);
      double lossLot = 0.0;
      bool   calcOk  = OrderCalcProfit(ORDER_TYPE_BUY, _Symbol, 1.0, tk.ask, tk.ask - 60.0, lossLot);
      Check(calcOk, "OrderCalcProfit available for the test symbol");
      if(calcOk && MathAbs(lossLot) * SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN) > cash)
         Check(vol == 0.0 && StringFind(why, "NOT forced") >= 0, "CalculateVolume rejects a $60 stop at 0.5% of 10k (min lot not forced)");
      vol = CalculateVolume(ORDER_TYPE_BUY, tk.ask, tk.ask - 10.0, cash, expected, why);
      Check(vol > 0.0 && expected <= cash + 0.01, "CalculateVolume: $10 stop accepted, planned loss within budget");
      Check(vol <= HARD_MAX_LOTS && vol <= InpMaxLotLimit, "CalculateVolume respects the 1.00 lot cap");
     }
   else
      Check(false, "no tick available for symbol-based sizing test");
  }

//--- 3. Daily loss calculation (equity incl. floating vs baseline, cash flows excluded)
void TestDailyLoss()
  {
   Check(Near(DailyLossPctOf(10000.0, 0.0, 9800.0), 2.0), "2% loss vs baseline");
   Check(Near(DailyLossPctOf(10000.0, 1000.0, 10780.0), 2.0), "deposit is not counted as profit");
   Check(Near(DailyLossPctOf(10000.0, -1000.0, 8820.0), 2.0), "withdrawal is not counted as loss");
   Check(DailyLossPctOf(10500.0, 0.0, 10290.0) >= 2.0 - 1e-9, "baseline with floating gain: giving back 2% hits the limit");
   Check(DailyLossPctOf(0.0, 0.0, 100.0) == 0.0, "invalid baseline returns 0 (entries are blocked separately)");
   Check(InpDailyLossLimitPct <= HARD_MAX_DAILY_LOSS_PCT && InpRiskPercent <= HARD_MAX_RISK_PCT &&
         InpMaxTradesPerDay <= HARD_MAX_TRADES_PER_DAY && InpMaxLotLimit <= HARD_MAX_LOTS, "hard limits unchanged");
   Check(HARD_MAX_RISK_PCT == 0.50 && HARD_MAX_DAILY_LOSS_PCT == 2.00 && HARD_MAX_TRADES_PER_DAY == 3 && HARD_MAX_LOTS == 1.00,
         "hard limit constants are 0.5% / 2% / 3 / 1.00");
  }

//--- 4. Restart persistence (terminal global variables; emulated in the tester)
void TestRestart()
  {
   datetime day = D'2025.03.03 00:00';
   g_dayStart = day; g_baseEquity = 10500.0; g_baseTime = day + 60; g_dailyLimitHit = true; g_baseMethod = 1;
   SaveDailyState();
   g_baseEquity = 0.0; g_baseTime = 0; g_dailyLimitHit = false; g_baseMethod = 0;     // "restart"
   Check(LoadDailyState(day), "daily state reloads on the same server day");
   Check(Near(g_baseEquity, 10500.0) && g_baseTime == day + 60 && g_baseMethod == 1, "baseline, time and method restored");
   Check(g_dailyLimitHit, "latched daily limit survives a restart");
   Check(!LoadDailyState(day + 86400), "saved state of another day is NOT reused");

   SaveRiskRecord(424242, 50.0, 48.5, 12.3, false);
   double b, e, d; string src;
   Check(GetRiskRecord(424242, b, e, d, src) && Near(b, 50.0) && Near(e, 48.5) && Near(d, 12.3), "risk record survives a restart");
   DeleteRiskRecord(424242);
   Check(!GlobalVariableCheck(GVRiskName(424242, "B")), "risk record deleted");

   SetEmergency(777777, "test");
   g_emergencyPosId = 0;                                   // "restart"
   RestoreEmergencyState();                                // position 777777 does not exist -> cleared
   Check(g_emergencyPosId == 0 && !GlobalVariableCheck(GVName("EMERG")), "stale emergency record cleared after restart");
  }

//--- 5. Partial fills and recorded risk
void TestPartialFill()
  {
   Check(Near(ScaleForFill(48.0, 0.03, 0.05), 28.8), "planned loss scaled to the filled volume");
   Check(Near(ScaleForFill(48.0, 0.05, 0.05), 48.0), "full fill unchanged");
   Check(Near(ScaleForFill(48.0, 0.0, 0.05), 48.0), "unknown fill left unchanged");
   double b, e;
   Check(ParseRiskComment("ROF3 BUY B50.00 E48.00 G1", b, e) && Near(b, 50.0) && Near(e, 48.0), "risk comment parsed");
   Check(ParseRegimeComment("ROF3 BUY B50.00 E48.00 G1") == RG_STRONG_BULL, "regime parsed from comment");
   Check(!ParseRiskComment("ROF2 BUY B50.00 E48.00", b, e), "comments of other versions are not parsed as V3");
  }

//--- 6. News-data failure
void TestNews()
  {
   Check(NewsDecisionOf(true, false, false, true)  == NEWS_BLOCK_NODATA, "calendar unverified + blocking -> BLOCK");
   Check(NewsDecisionOf(true, false, false, false) == NEWS_ALLOW_NODATA, "calendar unverified, blocking off -> allowed WITHOUT protection");
   Check(NewsDecisionOf(true, true, true, true)    == NEWS_BLOCK_EVENT,  "event window -> BLOCK");
   Check(NewsDecisionOf(true, true, false, true)   == NEWS_ALLOW,        "verified, no event -> allow");
   Check(NewsDecisionOf(false, false, false, true) == NEWS_ALLOW,        "filter disabled -> allow");
   Check(InpBlockIfCalendarDown, "default: block when the calendar cannot be verified");
   //--- integration: the tester has no calendar, so the EA's own NewsBlocks must block (defaults)
   string detail = "";
   bool blocked = NewsBlocks(detail);
   if(InpUseNewsFilter && InpBlockIfCalendarDown)
      Check(blocked && StringFind(detail, "NOT VERIFIED") >= 0, "NewsBlocks blocks in the tester (calendar unavailable)");
   Check(StringFind(NewsStatusText(), "verified (MT5") < 0 || !MQLInfoInteger(MQL_TESTER), "status never claims a working filter in the tester");
  }

//--- 7. Gold validation, OHLC validation, bar completeness, protected configuration
void TestValidation()
  {
   Check(PlausibleGoldPrice(4000.0, 500.0, 20000.0), "gold price accepted");
   Check(!PlausibleGoldPrice(128.0, 500.0, 20000.0), "gold per gram rejected");
   Check(!PlausibleGoldPrice(30.0, 500.0, 20000.0), "silver-like price rejected");
   Check(!PlausibleGoldPrice(0.0, 500.0, 20000.0), "zero price rejected");
   Check(ValidOHLC(10, 11, 9, 10.5), "valid OHLC");
   Check(!ValidOHLC(10, 9.5, 9, 10.5), "high below close rejected");
   Check(!ValidOHLC(10, 11, 10.2, 10.5), "low above open rejected");
   Check(!ValidOHLC(10, 11, -1, 10.5), "negative price rejected");
   Check(BarCompleteOf(48, 48.0) && BarCompleteOf(39, 48.0), "complete bar (>= 80% of usual)");
   Check(!BarCompleteOf(36, 48.0), "incomplete bar (75% of usual)");
   Check(!BarCompleteOf(48, 0.0), "unverifiable bar treated as incomplete");
   double v[] = {48, 36, 48, 47, 48};
   Check(Near(MedianOf(v), 48.0), "median");
   string diff;
   Check(IsValidatedConfig(PERIOD_H4, 50, 200, 55, 14, 2.0, 4.0, 3.0, false, 3, 30, diff), "researched H4 configuration is validated");
   Check(!IsValidatedConfig(PERIOD_H1, 50, 200, 55, 14, 2.0, 4.0, 3.0, false, 3, 30, diff) && StringFind(diff, "PERIOD_H1") >= 0,
         "H1 is NOT validated");
   Check(!IsValidatedConfig(PERIOD_H4, 50, 200, 55, 14, 1.5, 4.0, 3.0, false, 3, 30, diff), "changed stop is NOT validated");
   Check(!IsValidatedConfig(PERIOD_H4, 50, 200, 55, 14, 2.0, 4.0, 3.0, true, 3, 30, diff), "break-even ON is NOT validated");
   Check(IsValidatedConfig(InpSignalTF, InpFastEMA, InpSlowEMA, InpDonchianBars, InpATRPeriod, InpStopATRMultiplier,
                           InpRewardRisk, InpTrailATRMultiplier, InpUseBreakEven, InpMaxIncompleteWindowBars, InpMaxDataGapMin, diff),
         "EA input DEFAULTS equal the validated configuration");
  }


//--- 8. H2: unreliable daily baseline (rev3)
void ResetDayState()
  {
   GlobalVariablesDeleteAll("ROFTEST.");
   g_dayStart = 0; g_baseEquity = 0.0; g_baseTime = 0; g_baseMethod = 0; g_dailyLimitHit = false;
   g_cashflow = 0.0; g_deferStart = 0; g_baseNote = ""; g_lastBaselineRetry = 0;
  }

void TestUnreliableBaseline()
  {
   //--- pure decision
   Check(DailyLimitActionOf(false, false, 4.0, 2.0) == DL_SUSPENDED, "H2: unreliable baseline + loss above limit -> SUSPENDED (no latch)");
   Check(DailyLimitActionOf(true,  false, 4.0, 2.0) == DL_LATCH,     "H2: reliable baseline + loss above limit -> LATCH");
   Check(DailyLimitActionOf(true,  false, 1.0, 2.0) == DL_OK,        "H2: reliable baseline + loss below limit -> OK");
   Check(DailyLimitActionOf(false, true,  0.0, 2.0) == DL_LATCHED,   "H2: an existing latch is never released intraday");

   datetime now   = NowServer();
   double   eq    = AccountInfoDouble(ACCOUNT_EQUITY);
   datetime today = DayStartOf(now);

   //--- funded today: reconstruction is non-positive -> current-equity fallback (method 3), no double-counted deposit
   ResetDayState();
   RefreshDailyState(true, now);
   Check(g_baseMethod == 3 && !BaselineReliable(), "H2: account funded today -> current-equity fallback, marked UNRELIABLE");
   Check(MathAbs(DailyLossPct()) < 0.01, "H2: same-second deposit is not double-counted (daily loss ~0%)");
   string det;
   bool timerWas = g_timerOk;
   g_timerOk = true;                                   // reach the baseline guard (no timer in the test build)
   int rej = EntryGuards(1.0, today, det);
   g_timerOk = timerWas;
   Check(rej == REJ_BASELINE, "H2: entries blocked while the baseline is unreliable (REJ_BASELINE)");

   //--- overstated unreliable baseline (missing / delayed price data): must NOT latch
   g_baseEquity = eq * 1.05; g_baseMethod = 2; g_baseTime = today + 3600 * 23; g_cashflow = 0.0;
   CheckDailyLossProtection();
   Check(!g_dailyLimitHit, "H2: 4.8% loss vs an UNRELIABLE (overstated) baseline does not latch");

   //--- retry throttle (~60 s) then recovery to a reliable baseline
   g_dayStart = today + 86400;                 // a day with no deals: reconstruction completes = balance
   g_baseMethod = 2; g_baseEquity = eq * 1.05;
   g_lastBaselineRetry = now;
   RetryBaselineIfNeeded(now + 30);
   Check(g_baseMethod == 2, "H2: no reconstruction retry before 60 s");
   RetryBaselineIfNeeded(now + BASELINE_RETRY_SECONDS + 1);
   Check(g_baseMethod == 1 && BaselineReliable(), "H2: reliable baseline after the retry (~60 s)");
   Check(!g_dailyLimitHit && DailyLossPct() < InpDailyLossLimitPct, "H2: recalculated loss vs reliable baseline is below the limit -> no latch");

   //--- genuine breach on a reliable baseline is enforced immediately
   g_baseEquity = eq * 1.03; g_baseMethod = 1; g_baseTime = NowServer() + 86400 * 5; g_cashflow = 0.0;
   CheckDailyLossProtection();
   Check(g_dailyLimitHit, "H2: genuine 2.9% loss vs a RELIABLE baseline latches at once");

   //--- restart BEFORE recovery: a latch saved with an unreliable baseline is discarded on reload
   ResetDayState();
   g_dayStart = today; g_baseEquity = eq * 1.05; g_baseTime = today; g_baseMethod = 2; g_dailyLimitHit = true;
   SaveDailyState();
   g_dayStart = 0; g_baseEquity = 0; g_dailyLimitHit = false; g_baseMethod = 0;
   RefreshDailyState(true, now);
   Check(!g_dailyLimitHit && !BaselineReliable(), "H2: restart before recovery -> unreliable latch discarded, still unreliable (entries blocked)");

   //--- restart AFTER recovery: a latch saved with a reliable baseline survives
   ResetDayState();
   g_dayStart = today; g_baseEquity = eq * 1.03; g_baseTime = today; g_baseMethod = 1; g_dailyLimitHit = true;
   SaveDailyState();
   g_dayStart = 0; g_baseEquity = 0; g_dailyLimitHit = false; g_baseMethod = 0;
   RefreshDailyState(true, now);
   Check(g_dailyLimitHit && BaselineReliable(), "H2: restart after recovery -> genuine latch restored");
   ResetDayState();
  }

//--- 9. H1: forced close during an abnormal reopen spread (rev3)
void TestReopenDeferral()
  {
   string why;
   datetime t0 = D'2026.11.10 01:00:13';
   Check(ForcedCloseDecisionOf(true, true, 0, t0, 300, 2.1, 2.5, why) == FC_DEFER, "H1: abnormal spread in reopen window -> defer");
   Check(ForcedCloseDecisionOf(false, true, t0, t0 + 20, 300, 2.1, 2.5, why) == FC_CLOSE && StringFind(why, "spread back") >= 0,
         "H1: spread normal again -> close at once");
   Check(ForcedCloseDecisionOf(true, true, t0, t0 + 300, 300, 2.1, 2.5, why) == FC_CLOSE && StringFind(why, "maximum deferral") >= 0,
         "H1: maximum delay reached -> close even if spread still abnormal");
   Check(ForcedCloseDecisionOf(true, true, t0, t0 + 10, 300, 2.5, 2.5, why) == FC_CLOSE && StringFind(why, "backstop") >= 0,
         "H1: emergency backstop -> close at once");
   Check(ForcedCloseDecisionOf(true, false, 0, t0, 300, 2.1, 2.5, why) == FC_CLOSE, "H1: abnormal spread OUTSIDE reopen window -> no deferral");
   Check(ForcedCloseDecisionOf(true, true, 0, t0, 0, 2.1, 2.5, why) == FC_CLOSE, "H1: deferral disabled (0 s) -> close at once");
   Check(InpMaxCloseDelaySec <= HARD_MAX_CLOSE_DELAY_SEC && InpBackstopLossPct > InpDailyLossLimitPct &&
         InpBackstopLossPct <= HARD_MAX_BACKSTOP_PCT, "H1: defaults inside hard bounds (delay <= 900 s, limit < backstop <= 3%)");
   //--- the latch itself is never delayed: decision happens only after DailyLimitActionOf latched
   Check(DailyLimitActionOf(true, false, 2.0, 2.0) == DL_LATCH, "H1: limit reached -> latched immediately (deferral only affects the close)");
  }

//--- 10. M1: session/gap-based data integrity (rev3)
void SetTimes(datetime &a[], const datetime d, const int fromMin, const int toMin, const int holeFrom, const int holeTo)
  {
   ArrayResize(a, 0);
   for(int m = fromMin; m < toMin; m++)
     {
      if(m >= holeFrom && m < holeTo)
         continue;
      int k = ArraySize(a);
      ArrayResize(a, k + 1);
      a[k] = d + m * 60;
     }
  }

void Append(datetime &a[], datetime &b[])
  {
   int n = ArraySize(a);
   ArrayResize(a, n + ArraySize(b));
   for(int i = 0; i < ArraySize(b); i++)
      a[n + i] = b[i];
  }

//--- Closure intervals of the MetaQuotes-Demo XAUUSD weekly template, as printed by the probe:
//--- Mon-Fri trade 00:00-23:00, Sat/Sun no session -> daily closure 23:00-24:00, weekend from
//--- Friday 23:00 to Monday 00:00. Widened by the EA's DST tolerance and merged.
int TemplateOff(const datetime from, const datetime to, datetime &offF[], datetime &offT[])
  {
   datetime rawF[], rawT[];
   int n = 0;
   for(datetime d = DayStartOf(from); d <= to; d += 86400)
     {
      MqlDateTime st;
      TimeToStruct(d, st);
      ArrayResize(rawF, n + 1); ArrayResize(rawT, n + 1);
      if(st.day_of_week == 0 || st.day_of_week == 6) { rawF[n] = d; rawT[n] = d + 86400; }
      else                                           { rawF[n] = d + 23 * 3600; rawT[n] = d + 86400; }
      n++;
     }
   return WidenAndMerge(rawF, rawT, n, DST_BREAK_TOLERANCE_SEC, offF, offT);
  }

void TestDataGapRule()
  {
   datetime tue = D'2025.03.11 00:00', wed = D'2025.03.12 00:00';
   datetime offF[], offT[];
   datetime a[], b[];
   int nOff = TemplateOff(tue - 86400, wed + 2 * 86400, offF, offT);
   int thr = VAL_MAX_DATA_GAP_MIN * 60;

   //--- legitimate daily break 00:00-01:00 (most weeks): explained by schedule + DST tolerance
   SetTimes(a, tue, 60, 1440, -1, -1); SetTimes(b, wed, 60, 1440, -1, -1); Append(a, b);
   Check(LongestUnexplainedGapSec(a, ArraySize(a), 60, tue + 20 * 3600, wed, offF, offT, nOff) < thr, "M1: legitimate daily break (00:00-01:00) is explained");
   Check(LongestUnexplainedGapSec(a, ArraySize(a), 60, wed, wed + 4 * 3600, offF, offT, nOff) < thr, "M1: first bar after the break is clean");
   //--- DST mismatch week: break 23:00-00:00 (market reopens exactly at midnight)
   SetTimes(a, tue, 0, 1380, -1, -1); SetTimes(b, wed, 0, 1380, -1, -1); Append(a, b);
   Check(LongestUnexplainedGapSec(a, ArraySize(a), 60, tue + 20 * 3600, wed, offF, offT, nOff) < thr, "M1: DST-shifted break (23:00-00:00) is explained");
   //--- GENUINE in-session gap crossing midnight: data stops 21:00, resumes 02:00 (session open around it)
   SetTimes(a, tue, 60, 1260, -1, -1); SetTimes(b, wed, 120, 1440, -1, -1); Append(a, b);
   int g = LongestUnexplainedGapSec(a, ArraySize(a), 60, tue + 20 * 3600, wed, offF, offT, nOff);
   Check(g >= 120 * 60 - 60, "M1: genuine in-session gap crossing midnight is UNEXPLAINED (in-session part 21:00-22:00 + 01:00-02:00)");
   Check(LongestUnexplainedGapSec(a, ArraySize(a), 60, wed, wed + 4 * 3600, offF, offT, nOff) >= thr, "M1: ... and it also flags the bar after midnight");
   //--- residual: a gap entirely inside the +/-60 min band of the scheduled break is indistinguishable
   //--- from a DST-shifted break (documented limitation)
   SetTimes(a, tue, 60, 1350, -1, -1); SetTimes(b, wed, 30, 1440, -1, -1); Append(a, b);
   Check(LongestUnexplainedGapSec(a, ArraySize(a), 60, tue + 20 * 3600, wed, offF, offT, nOff) < thr, "M1: documented residual - gap 22:30-00:30 inside the break band is not detectable");
   //--- weekend: Friday close -> Monday open
   datetime fri = D'2025.03.14 00:00', mon = D'2025.03.17 00:00';
   nOff = TemplateOff(fri - 86400, mon + 86400, offF, offT);
   SetTimes(a, fri, 60, 1440, -1, -1); SetTimes(b, mon, 60, 600, -1, -1); Append(a, b);
   Check(LongestUnexplainedGapSec(a, ArraySize(a), 60, fri + 20 * 3600, fri + 86400, offF, offT, nOff) < thr, "M1: weekend closure is explained");
   //--- holiday EARLY CLOSE at 20:45 (Christmas Eve pattern): template says open -> FAIL-SAFE reject
   SetTimes(a, fri, 60, 1245, -1, -1); SetTimes(b, mon, 60, 600, -1, -1); Append(a, b);
   Check(LongestUnexplainedGapSec(a, ArraySize(a), 60, fri + 20 * 3600, fri + 86400, offF, offT, nOff) >= thr, "M1: holiday early close is NOT explained by the weekly template -> bar rejected (fail-safe)");
   //--- full-day holiday closure (Good Friday pattern): no bar exists that day; Thursday's last bar stays clean
   datetime thu = D'2025.03.13 00:00';
   nOff = TemplateOff(thu - 86400, mon + 86400, offF, offT);
   SetTimes(a, thu, 60, 1440, -1, -1); SetTimes(b, mon, 60, 600, -1, -1); Append(a, b);
   Check(LongestUnexplainedGapSec(a, ArraySize(a), 60, thu + 20 * 3600, thu + 86400, offF, offT, nOff) < thr, "M1: full-day holiday closure does not taint the previous day's last bar");
   Check(LongestUnexplainedGapSec(a, ArraySize(a), 60, mon, mon + 4 * 3600, offF, offT, nOff) < thr, "M1: ... nor the next trading day's first bar");
   //--- intraday holiday pause (4 July pattern, 383 min): rejected
   SetTimes(a, tue, 60, 1440, 245, 628);
   nOff = TemplateOff(tue - 86400, wed + 86400, offF, offT);
   Check(LongestUnexplainedGapSec(a, ArraySize(a), 60, tue + 4 * 3600, tue + 8 * 3600, offF, offT, nOff) >= thr, "M1: intraday holiday pause is rejected (fail-safe)");
   //--- thin market 20-min holes: accepted; genuine 45-min mid-session gap: rejected
   SetTimes(a, tue, 60, 1440, 130, 150);
   Check(LongestUnexplainedGapSec(a, ArraySize(a), 60, tue, tue + 4 * 3600, offF, offT, nOff) < thr, "M1: thin-market 20-min hole accepted");
   SetTimes(a, tue, 60, 1440, 600, 645);
   Check(LongestUnexplainedGapSec(a, ArraySize(a), 60, tue + 8 * 3600, tue + 12 * 3600, offF, offT, nOff) == 45 * 60, "M1: genuine 45-min mid-session gap is UNEXPLAINED");
   Check(LongestUnexplainedGapSec(a, ArraySize(a), 60, tue + 12 * 3600, tue + 16 * 3600, offF, offT, nOff) == 0, "M1: the gap does not taint a neighbouring bar");
   //--- a 40-min gap split across two bars (20 + 20) flags BOTH bars
   SetTimes(a, tue, 60, 1440, 700, 740);
   Check(LongestUnexplainedGapSec(a, ArraySize(a), 60, tue + 8 * 3600, tue + 12 * 3600, offF, offT, nOff) >= thr &&
         LongestUnexplainedGapSec(a, ArraySize(a), 60, tue + 12 * 3600, tue + 16 * 3600, offF, offT, nOff) >= thr, "M1: a gap split across two bars flags both");
   //--- merge / widen helper
   datetime iF[2], iT[2], oF[], oT[];
   iF[0] = tue + 23 * 3600; iT[0] = wed; iF[1] = wed + 23 * 3600; iT[1] = wed + 86400;
   Check(WidenAndMerge(iF, iT, 2, 3600, oF, oT) == 2 && oF[0] == tue + 22 * 3600 && oT[0] == wed + 3600, "M1: closure widened by the 60-min DST tolerance");
   //--- live template on the tester's server: available, and its daily closure has been read
   datetime rF[], rT[];
   Check(BrokerOffSessions(tue, wed, rF, rT) > 0, "M1: broker session schedule available in the tester");
   //--- corrupted OHLC is never accepted
   Check(!ValidOHLC(2000, 1999, 1990, 1995), "M1: corrupted OHLC rejected");
  }

//--- 11. rev3 low-priority fixes
void TestRev3Misc()
  {
   Check(StringFind(GVName("X"), "ROFTEST.") == 0, "L11: test build uses its own global-variable namespace (cannot touch live state)");
   string c1 = StringFormat("%s %s B%.2f E%.2f G%d", COMMENT_TAG, "S", 1234567.89, 1200000.12, 2);
   string c2 = StringFormat("%s %s B%.0f E%.0f G%d", COMMENT_TAG, "S", 1234567.89, 1200000.12, 2);
   Check(StringLen(c1) > 31 && StringLen(c2) <= 31, "L10: compact comment form fits 31 characters for large budgets");
   double b, e;
   Check(ParseRiskComment(c2, b, e) && Near(b, 1234568.0) && Near(e, 1200000.0) && ParseRegimeComment(c2) == 2, "L10: compact comment still parses");
   Check(ParseRiskComment("ROF3 B B50.00 E49.80 G1", b, e) && Near(b, 50.0), "L10: new short comment parses");
   Check(NowServer() >= TimeCurrent(), "L5: history queries use the latest server clock");
  }

int OnInit()
  {
   if(!MQLInfoInteger(MQL_TESTER))
     {
      Print("ROF V3 TESTS refused: run this test EA only in the Strategy Tester");
      return INIT_FAILED;
     }
   TestCommission();
   TestMinimumLot();
   TestDailyLoss();
   TestRestart();
   TestPartialFill();
   TestNews();
   TestValidation();
   TestUnreliableBaseline();
   TestReopenDeferral();
   TestDataGapRule();
   TestRev3Misc();
   Print(StringFormat("ROF V3 TESTS: %d passed, %d failed", g_pass, g_fail));
   return INIT_SUCCEEDED;
  }

void OnTick() {}
//+------------------------------------------------------------------+
