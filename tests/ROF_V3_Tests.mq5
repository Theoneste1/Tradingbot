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
   Check(IsValidatedConfig(PERIOD_H4, 50, 200, 55, 14, 2.0, 4.0, 3.0, false, 3, diff), "researched H4 configuration is validated");
   Check(!IsValidatedConfig(PERIOD_H1, 50, 200, 55, 14, 2.0, 4.0, 3.0, false, 3, diff) && StringFind(diff, "PERIOD_H1") >= 0,
         "H1 is NOT validated");
   Check(!IsValidatedConfig(PERIOD_H4, 50, 200, 55, 14, 1.5, 4.0, 3.0, false, 3, diff), "changed stop is NOT validated");
   Check(!IsValidatedConfig(PERIOD_H4, 50, 200, 55, 14, 2.0, 4.0, 3.0, true, 3, diff), "break-even ON is NOT validated");
   Check(IsValidatedConfig(InpSignalTF, InpFastEMA, InpSlowEMA, InpDonchianBars, InpATRPeriod, InpStopATRMultiplier,
                           InpRewardRisk, InpTrailATRMultiplier, InpUseBreakEven, InpMaxIncompleteWindowBars, diff),
         "EA input DEFAULTS equal the validated configuration");
  }

int OnInit()
  {
   TestCommission();
   TestMinimumLot();
   TestDailyLoss();
   TestRestart();
   TestPartialFill();
   TestNews();
   TestValidation();
   Print(StringFormat("ROF V3 TESTS: %d passed, %d failed", g_pass, g_fail));
   return INIT_SUCCEEDED;
  }

void OnTick() {}
//+------------------------------------------------------------------+
