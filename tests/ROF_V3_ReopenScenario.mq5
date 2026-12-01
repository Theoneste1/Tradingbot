//+------------------------------------------------------------------+
//|                                       ROF_V3_ReopenScenario.mq5  |
//| H1 regression test against REAL reopen ticks (Strategy Tester).  |
//| Includes the real EA source (ROF_TEST_BUILD) and drives its      |
//| CheckDailyLossProtection on every tick after a market reopen.    |
//|                                                                  |
//| The loss condition is EMULATED: at the reopen the test sets a    |
//| reliable day baseline so that the actual equity loss is 2.06%    |
//| (scenario 1, below the 2.5% backstop) or 2.9% (scenario 2, above |
//| it). Everything else - position, spreads, closing - is real.     |
//|                                                                  |
//| Run: Expert ROF\tests\ROF_V3_ReopenScenario, XAUUSD, real ticks, |
//| 2026.11.09 - 2026.11.12, deposit 10000. Results in the journal:  |
//| "SCENARIO ..." lines and "ROF V3 REOPEN SCENARIO: n passed, m failed" |
//+------------------------------------------------------------------+
#define ROF_TEST_BUILD
#include "../ROF_Gold_Trader_V3.mq5"

int      g_pass = 0, g_fail = 0;
int      g_phase = 0;          // 0 wait, 1 position open (S1), 2 S1 armed, 3 S1 done, 4 position open (S2), 5 S2 armed, 6 done
datetime g_armedAt = 0;
double   g_armSpread = 0.0;
bool     g_sawDefer = false;
string   g_lastLogAtClose = "";

void Check(const bool cond, const string name)
  {
   if(cond) g_pass++;
   else { g_fail++; Print("SCENARIO FAILED: ", name); }
  }

bool OpenTestPosition()
  {
   MqlTick tk;
   if(!SymbolInfoTick(_Symbol, tk))
      return false;
   double sl = NormalizeDouble(tk.ask - 300.0, _Digits);      // far stop: the test is about the forced close
   return trade.Buy(0.01, _Symbol, tk.ask, sl, 0.0, "ROF3 B B50.00 E50.00 G1");
  }

void Arm(const double lossPct)
  {
   double eq = AccountInfoDouble(ACCOUNT_EQUITY);
   g_baseMethod    = 1;                                         // RELIABLE baseline
   g_baseEquity    = eq / (1.0 - lossPct / 100.0);              // actual equity is lossPct below it
   g_baseTime      = TimeCurrent() + 30 * 86400;                // no cash flows in the window
   g_cashflow      = 0.0;
   g_dailyLimitHit = false;
   g_deferStart    = 0;
   g_dayStart      = DayStartOf(TimeCurrent());
   g_armedAt       = TimeCurrent();
   g_armSpread     = CurrentSpreadPoints();
   g_sawDefer      = false;
   PrintFormat("SCENARIO armed at %s | spread %.0f pts | emulated daily loss %.2f%% | reopen at %s",
               TimeToString(g_armedAt, TIME_DATE | TIME_SECONDS), g_armSpread, DailyLossPct(),
               TimeToString(g_reopenAt, TIME_DATE | TIME_SECONDS));
  }

int OnInit()
  {
   if(!MQLInfoInteger(MQL_TESTER))
     {
      Print("ROF V3 REOPEN SCENARIO refused: Strategy Tester only");
      return INIT_FAILED;
     }
   trade.SetExpertMagicNumber(InpMagicNumber);
   trade.SetDeviationInPoints(1000);
   trade.SetTypeFillingBySymbol(_Symbol);
   GlobalVariablesDeleteAll("ROFTEST.");
   return INIT_SUCCEEDED;
  }

void OnTick()
  {
   datetime now = TimeCurrent();
   TrackMarketReopen(now);
   MqlDateTime t;
   TimeToStruct(now, t);

   //--- scenario 1: position before the 2026-11-10 reopen, emulated loss 2.06% (< backstop 2.5%)
   if(g_phase == 0 && t.day == 9 && t.hour >= 20 && OpenTestPosition())
      g_phase = 1;
   if(g_phase == 1 && g_reopenAt > 0 && now == g_reopenAt)
     {
      Arm(2.06);
      g_phase = 2;
     }
   if(g_phase == 2)
     {
      CheckDailyLossProtection();
      if(g_deferStart > 0)
         g_sawDefer = true;
      if(EAPositionCount() == 0)
        {
         double spreadNow = CurrentSpreadPoints();
         long   waited    = (long)(now - g_armedAt);
         PrintFormat("SCENARIO 1 RESULT: closed %I64d s after the reopen | spread at trigger %.0f, at close %.0f | deferral seen=%s | latched=%s",
                     waited, g_armSpread, spreadNow, (g_sawDefer ? "yes" : "no"), (g_dailyLimitHit ? "yes" : "no"));
         Check(g_dailyLimitHit, "S1: limit latched immediately at the reopen");
         Check(g_armSpread > InpReopenSpreadPoints ? g_sawDefer : true, "S1: abnormal reopen spread -> forced close DEFERRED");
         Check(waited <= InpMaxCloseDelaySec + 60, "S1: close within the maximum delay (+ one close-retry interval)");
         Check(spreadNow <= InpReopenSpreadPoints || waited >= InpMaxCloseDelaySec, "S1: closed because the spread normalised or the max delay was reached");
         string det;
         g_timerOk = true;
         int rej = EntryGuards(1.0, DayStartOf(now), det);
         PrintFormat("SCENARIO 1 entry check after the limit: rejected=%s (%s: %s)", (rej >= 0 ? "yes" : "no"),
                     (rej >= 0 ? RejectName(rej) : "-"), det);
         Check(rej >= 0 && g_dailyLimitHit, "S1: entries blocked after the limit (latch still set)");
         g_phase = 3;
        }
     }

   //--- scenario 2: position before the next reopen, emulated loss 2.9% (> backstop 2.5%)
   if(g_phase == 3 && t.day == 10 && t.hour >= 20 && OpenTestPosition())
      g_phase = 4;
   if(g_phase == 4 && g_reopenAt > 0 && now == g_reopenAt && t.day == 11)
     {
      Arm(2.90);
      g_phase = 5;
     }
   if(g_phase == 5)
     {
      CheckDailyLossProtection();
      if(EAPositionCount() == 0)
        {
         long waited = (long)(now - g_armedAt);
         PrintFormat("SCENARIO 2 RESULT: closed %I64d s after the reopen | spread at trigger %.0f | latched=%s",
                     waited, g_armSpread, (g_dailyLimitHit ? "yes" : "no"));
         Check(g_dailyLimitHit, "S2: limit latched");
         Check(waited <= 10, "S2: loss above the emergency backstop -> closed at once, no deferral");
         g_phase = 6;
        }
     }
  }

void OnDeinit(const int reason)
  {
   if(g_phase < 6)
      Check(false, StringFormat("scenario incomplete (phase %d)", g_phase));
   PrintFormat("ROF V3 REOPEN SCENARIO: %d passed, %d failed", g_pass, g_fail);
   GlobalVariablesDeleteAll("ROFTEST.");
  }
//+------------------------------------------------------------------+
