//+------------------------------------------------------------------+
//|                                          ROF_Gold_Trader_V3.mq5  |
//| XAUUSD H4 trend-breakout Expert Advisor for MT5 (research build) |
//|                                                                  |
//| Strategy (selected by research, see research/ folder):           |
//|   Trend filter : H4 EMA50 vs EMA200 (completed bars)             |
//|   Entry        : completed H4 close beyond the 55-bar Donchian   |
//|                  channel in the trend direction, market order    |
//|                  in the first minutes of the next H4 bar         |
//|   Exit         : SL 2 x ATR(H4), TP 4R, 3 x ATR(H4) chandelier   |
//|                  trail on completed M5 closes, Friday close      |
//| Risk : 0.5% per trade, 2% daily loss limit, max 3 entries/day,   |
//|        max 1.00 lot, one position at a time.                     |
//| No martingale, no grid, no averaging down, no risk escalation.   |
//| Execution / protection framework inherited from V2.05.           |
//| Evidence is WEAK (see README). Demo forward-testing only.        |
//+------------------------------------------------------------------+
#property version     "3.00"
#property description "ROF Gold Trader V3.00 - H4 EMA trend filter + 55-bar Donchian breakout, ATR stop/trail (XAUUSD only)."
#property description "0.5% risk per trade, 2% daily loss limit, 3 entries per day, 1.00 lot cap. CSV audit reports."
#property description "Research and demo testing only. No profitability is guaranteed."

#include <Trade/Trade.mqh>

//+------------------------------------------------------------------+
//| Hard safety caps - inputs above these values are rejected        |
//+------------------------------------------------------------------+
#define HARD_MAX_RISK_PCT        0.50
#define HARD_MAX_DAILY_LOSS_PCT  2.00
#define HARD_MAX_TRADES_PER_DAY  3
#define HARD_MAX_LOTS            1.00
#define HARD_MAX_BACKSTOP_PCT    3.00    // emergency backstop may never exceed this daily loss
#define HARD_MAX_CLOSE_DELAY_SEC 900     // a daily-limit forced close may never be deferred longer
#define REOPEN_GAP_SEC           900     // >= 15 min without ticks = market break; next tick = reopen

#define EMA_WARMUP_FACTOR        3       // bars required = indicator period x this
#define NEWS_REFRESH_SECONDS     900     // economic calendar cache refresh
#define TRAIL_LOG_SECONDS        300     // repeat a trailing-stop failure log at most this often
#define MAX_SEND_ATTEMPTS        3       // retries on requote / price change only
#define RISK_TOLERANCE           1.05    // a loss "exceeds" a risk figure when > 105% of it
#define CLOSE_RETRY_SECONDS      5       // protective close retry interval
#define CLOSE_FAIL_LOG_SECONDS   60      // repeat close-failure log at most this often
#define TIMER_SECONDS            10      // timer drives protections when no ticks arrive
#define CASHFLOW_CHECK_SECONDS   60
#define COMPLETE_FRACTION        0.80    // a signal-TF bar is complete with >= 80% of its usual M5 bar count
#define COMPLETE_LOOKBACK_WEEKS  8       // "usual" = median M5 count of the same weekday/time slot over 8 weeks
#define NEWS_SANITY_DAYS         7       // calendar counts as verified only if it holds events in the past 7 days

//--- The ONLY configuration with research evidence (docs/V3_REPORT.md, research/rof_strategies.py VALIDATED_V3)
#define VAL_SIGNAL_TF            PERIOD_H4
#define VAL_FAST_EMA             50
#define VAL_SLOW_EMA             200
#define VAL_DONCHIAN             55
#define VAL_ATR_PERIOD           14
#define VAL_STOP_ATR             2.0
#define VAL_REWARD_RISK          4.0
#define VAL_TRAIL_ATR            3.0
#define VAL_MAX_INCOMPLETE       3
#define VAL_MAX_DATA_GAP_MIN     30
#define COMMENT_TAG              "ROF3"   // V3 entries; V2 positions use another magic and are ignored
#define VERIFY_WAIT_MS           2000    // live: max wait for a fill / close to be reflected
#define VERIFY_POLL_MS           100
#define BASELINE_RETRY_SECONDS   60      // retry an incomplete baseline reconstruction
#define TIMER_RETRY_SECONDS      60      // retry EventSetTimer if it failed
#define CLOSE_MAX_IMMEDIATE      3       // immediate attempts in an emergency close
#define STALE_CLOSE_ORDER_SEC    30      // a close order pending longer than this is cancelled and re-sent
#define INVARIANT_CHECK_SECONDS  5       // how often open EA positions are re-checked for SL and risk
#define STALE_ENTRY_ORDER_SEC    30      // the EA only sends market orders: an entry order older than this is stale

//--- Close verification results
#define CLOSE_NONE               0       // nothing confirmed closed
#define CLOSE_PARTIAL            1       // volume reduced, position still open
#define CLOSE_FULL               2       // position confirmed gone

//--- Rejection reason codes (session statistics)
#define REJ_SAME_SETUP     0
#define REJ_POSITION_LIMIT 1
#define REJ_TRADE_DISABLED 2
#define REJ_SESSION        3
#define REJ_FRIDAY         4
#define REJ_DAILY_LOSS     5
#define REJ_DAILY_COUNT    6
#define REJ_SPREAD         7
#define REJ_SPREAD_STOP    8
#define REJ_VOLUME         9
#define REJ_MARGIN         10
#define REJ_ORDER_FAILED   11
#define REJ_BASELINE       12
#define REJ_TIMER          13
#define REJ_NEWS           14
#define REJ_NEWS_NODATA    15
#define REJ_COUNT          16

//--- Market regime labels (reporting / diagnostics; the entry rule itself is the H4 trend + breakout)
#define RG_UNCLEAR     0
#define RG_STRONG_BULL 1
#define RG_STRONG_BEAR 2
#define RG_RANGE       3
#define RG_HIGH_VOL    4
#define RG_COUNT       5

enum ENUM_POSITION_SCOPE
  {
   SCOPE_EA_SYMBOL = 0, // This EA only (same symbol + magic number)
   SCOPE_SYMBOL    = 1, // Any position on this symbol (EA, manual, other EAs)
   SCOPE_ACCOUNT   = 2  // Any position on the whole account
  };

enum ENUM_ROF_LOG
  {
   ROF_LOG_TRADES  = 0, // Trades, protections, errors, daily summaries
   ROF_LOG_SIGNALS = 1, // + setups, rejections, regime changes
   ROF_LOG_DEBUG   = 2  // + every M5 bar evaluation (very large logs)
  };

//+------------------------------------------------------------------+
//| Inputs                                                           |
//+------------------------------------------------------------------+
input group "Risk management"
input ulong  InpMagicNumber               = 30122026; // Magic number (V3; differs from V2 so V2 positions are never touched)
input double InpRiskPercent               = 0.50;     // Risk per trade, % of equity (max 0.50)
input double InpDailyLossLimitPct         = 2.00;     // Daily loss limit, % of day-start equity (max 2.00)
input bool   InpCloseOnDailyLimit         = true;     // Close EA positions when daily limit is breached
input int    InpReopenSpreadPoints        = 80;       // H1: spread above this (points) is ABNORMAL for the reopen close deferral - CALIBRATE on OneRoyal
input int    InpReopenWindowMin           = 30;       // H1: deferral only possible this many minutes after a market reopen
input int    InpMaxCloseDelaySec          = 300;      // H1: max deferral of the daily-limit forced close (0 = never defer, max 900)
input double InpBackstopLossPct           = 2.50;     // H1: emergency backstop - close at once at this daily loss (> limit, max 3.00)
input int    InpMaxTradesPerDay           = 3;        // Max EA entries per server day (max 3)
input double InpMaxLotLimit               = 1.00;     // Max lots per trade (max 1.00)
input double InpCommissionRoundTurnPerLot = 0.0;      // Broker commission OPEN + CLOSE per 1.00 lot, account ccy (0 = none; verify! see report)
input ENUM_POSITION_SCOPE InpPositionScope = SCOPE_SYMBOL; // One-position rule applies to
input bool   InpPersistDailyState         = true;     // Save daily baseline in terminal global variables

input group "Execution"
input int    InpMaxSpreadPoints           = 80;       // Max spread in points
input double InpMaxSpreadStopPct          = 20.0;     // Max spread as % of stop distance
input int    InpDeviationPoints           = 30;       // Max slippage / deviation in points
input bool   InpRealignStopsAfterSlippage = true;     // After adverse entry slippage, move SL/TP to keep planned loss

input group "Session and weekend protection (broker server time)"
input int    InpEntryStartHour            = 2;        // No new entries before this hour
input int    InpEntryEndHour              = 22;       // No new entries from this hour on
input bool   InpFridayProtection          = true;     // Enable Friday / weekend protection
input int    InpFridayLastEntryHour       = 19;       // Friday: no new entries from this hour
input int    InpFridayCloseHour           = 21;       // Friday: close EA positions at this hour
input int    InpFridayCloseMinute         = 30;       // Friday: ... and minute
input int    InpFridaySessionBufferMin    = 15;       // Close at least this many minutes before broker's Friday session end
input int    InpFridayStaleTickMin        = 10;       // Friday after entry cut-off: close early if no ticks for this many minutes

input group "Symbol"
input string InpExtraAllowedSymbol        = "";       // Exact extra symbol name to allow (must still pass currency/price checks)
input double InpMinGoldPrice              = 500.0;    // Plausible gold price range, USD per troy ounce: minimum
input double InpMaxGoldPrice              = 20000.0;  // ... maximum (outside -> EA refuses to run)

input group "Strategy (H4 trend breakout - defaults are the ONLY validated configuration)"
input bool   InpAllowUnvalidatedConfig    = false;    // false: EA refuses any strategy setting that differs from the validated one
input ENUM_TIMEFRAMES InpSignalTF         = PERIOD_H4; // Signal / trend timeframe
input int    InpFastEMA                   = 50;       // Trend filter fast EMA
input int    InpSlowEMA                   = 200;      // Trend filter slow EMA
input int    InpDonchianBars              = 55;       // Breakout channel length (completed bars)
input int    InpATRPeriod                 = 14;       // ATR period (signal timeframe)
input double InpStopATRMultiplier         = 2.00;     // Initial stop = ATR x this
input double InpRewardRisk                = 4.00;     // Take profit = stop distance x this (R)
input double InpTrailATRMultiplier        = 3.00;     // Chandelier trail = ATR x this (0 = off)
input bool   InpUseBreakEven              = false;    // Break-even (tested: no measurable benefit, off)
input double InpBreakEvenR                = 1.00;     // Break-even trigger in R
input int    InpEntryWindowMin            = 15;       // Entry allowed this many minutes after the signal bar closes
input int    InpMaxIncompleteWindowBars   = 3;        // Max channel-window bars with data gaps tolerated (signal bar must be clean)
input int    InpMaxDataGapMin             = 30;       // Unexplained in-session data gap (minutes) that marks a bar as missing data

input group "News filter (MT5 economic calendar - live terminal only)"
input bool   InpUseNewsFilter             = true;     // Block new entries around high-impact events
input string InpNewsCurrencies            = "USD";    // Currencies to watch (comma separated)
input int    InpNewsMinutesBefore         = 30;       // Block this many minutes before an event
input int    InpNewsMinutesAfter          = 30;       // ... and after it
input bool   InpBlockIfCalendarDown       = true;     // Block entries when the calendar cannot be read/verified (also in the Strategy Tester)

input group "Reporting"
input bool   InpWriteReports              = true;     // Write CSV reports (Common\Files\ROF_V3\...)
input ENUM_ROF_LOG InpLogLevel            = ROF_LOG_SIGNALS;          // Log detail level
input datetime     InpStatsFromDate       = D'1970.01.01 00:00';      // Statistics include EA positions opened from this date

//+------------------------------------------------------------------+
//| Position record built from deal history                          |
//+------------------------------------------------------------------+
struct PositionRecord
  {
   ulong    id;
   int      dir;             // 1 buy, -1 sell
   double   volIn;           // total filled entry volume
   double   volOut;          // total closed volume
   double   volRequested;    // initial volume of the entry order
   double   avgFill;         // volume-weighted entry price
   double   net;             // profit + commission + swap + fee over ALL deals
   double   profit;          // price P/L component
   double   commission;      // commission component
   double   swap;            // swap component
   double   fee;             // fee component
   double   initSL;          // SL of the entry order (0 = unknown)
   double   initTP;          // TP of the entry order (0 = unknown)
   double   reqPrice;        // requested entry price (0 = unknown)
   int      regime;          // regime label at entry (-1 = unknown)
   double   budget;          // risk budget at entry (0 = unknown)
   double   expected;        // planned loss at SL incl. commission estimate (0 = unknown)
   bool     riskFromComment; // true = exact figures from entry comment, false = estimated
   int      inDeals;
   int      outDeals;
   long     lastExitReason;
   double   lastExitPrice;
   datetime openTime;
   datetime closeTime;
   bool     closed;
   bool     reversed;        // position history contains a DEAL_ENTRY_INOUT (netting reversal)
  };

//+------------------------------------------------------------------+
//| Globals                                                          |
//+------------------------------------------------------------------+
CTrade   trade;

int hSigFast = INVALID_HANDLE;   // signal TF fast EMA
int hSigSlow = INVALID_HANDLE;   // signal TF slow EMA
int hSigATR  = INVALID_HANDLE;   // signal TF ATR (stop, trail)
int hH1ADX   = INVALID_HANDLE;   // regime label only
int hH1ATR   = INVALID_HANDLE;   // regime label only

//--- News filter state
datetime g_newsLastRefresh  = 0;
datetime g_newsTimes[];          // high-impact event times (server time) in the cache window
string   g_newsNames[];
bool     g_newsAvailable    = false;
bool     g_newsStateLogged  = false;

//--- Trailing / management state
datetime g_lastMgmtBar      = 0;
datetime g_lastTrailFailLog = 0;

//--- Reporting state
string   g_repDir           = "";
datetime g_lastReportDay    = 0;
double   g_dayMinEquity     = 0.0;
double   g_dayMaxEquity     = 0.0;

datetime g_lastM5Bar        = 0;
datetime g_lastH1Bar        = 0;
datetime g_lastTradedSetup  = 0;
datetime g_lastHistoryLog   = 0;
datetime g_lastCloseAttempt = 0;
datetime g_lastCloseFailLog = 0;

//--- Daily risk state
datetime g_dayStart          = 0;     // server midnight of the current day
datetime g_baseTime          = 0;     // moment the baseline refers to
double   g_baseEquity        = 0.0;   // day-start equity (baseline)
double   g_cashflow          = 0.0;   // deposits/withdrawals/credit since g_baseTime
datetime g_lastCashflowCheck = 0;
bool     g_dailyLimitHit     = false;
//--- Daily-limit state (V3 rev3)
datetime g_deferStart       = 0;     // forced close deferred since (0 = not deferred); persisted
double   g_deferTriggerLoss = 0.0;
double   g_deferTriggerSprd = 0.0;
datetime g_lastDeferLog     = 0;
datetime g_lastSuspendLog   = 0;
datetime g_lastTickSeen     = 0;     // for market-reopen detection
datetime g_reopenAt         = 0;     // first tick after a market break of >= REOPEN_GAP_SEC

int      g_baseMethod        = 0;     // 0 live capture, 1 reconstructed exact, 2 reconstructed INCOMPLETE, 3 current-equity fallback (unreliable)

//--- Weekend protection state
int      g_fridayCloseMin      = -1;  // effective Friday close, minutes after server midnight
int      g_fridaySessionEndMin = -1;
bool     g_weekendCloseActive  = false;
bool     g_weekendHeldLogged   = false;
int      g_lastSeenDow         = -1;

//--- Symbol validation state
bool     g_symbolPriceChecked = false;
bool     g_symbolBlocked      = false;

//--- Infrastructure / protection state
bool     g_timerOk           = false;
datetime g_lastTimerRetry    = 0;
datetime g_lastBaselineRetry = 0;
string   g_baseNote          = "";
bool     g_netting           = false;
ENUM_POSITION_SCOPE g_scope  = SCOPE_SYMBOL;   // effective scope (may be raised on netting accounts)
ulong    g_emergencyPosId    = 0;              // position awaiting an emergency close
string   g_emergencyReason   = "";
ulong    g_verifiedPosId     = 0;              // last EA position that passed the post-fill risk check
double   g_verifiedVolume    = 0.0;            // its volume at that check (re-checked if it grows)
bool     g_sameDaySeen       = false;          // EA observed the current server day after start-up
datetime g_lastInvariantCheck = 0;
datetime g_lastStaleOrderCheck = 0;
bool     g_riskCleanupDone    = false;

//--- Regime
int      g_regime      = 0;
bool     g_regimeKnown = false;

//--- Open position tracking (for stop slippage on exit)
ulong    g_trackPosId = 0;
double   g_trackSL    = 0.0;
string   g_pendingCloseReason = "";

//--- Session statistics (reset on restart; trade results come from history)
int      g_regBars[RG_COUNT];   // signal-TF bars observed per regime (this session)
int      g_setupBuy = 0, g_setupSell = 0;
int      g_openBuy = 0, g_openSell = 0;
int      g_rej[REJ_COUNT];

//+------------------------------------------------------------------+
//| Small helpers                                                    |
//+------------------------------------------------------------------+
string g_lastLogMsg = "";   // last message passed to Log (used as the reason of a failed entry)

void Log(const ENUM_ROF_LOG level, const string msg)
  {
   g_lastLogMsg = msg;
   if((int)level <= (int)InpLogLevel)
      Print("[ROF] ", msg);
  }

string Px(const double price) { return DoubleToString(price, _Digits); }
string YN(const bool value)   { return value ? "yes" : "no"; }
string DirName(const int dir) { return dir == 1 ? "BUY" : (dir == -1 ? "SELL" : "NONE"); }

string RegimeName(const int regime)
  {
   switch(regime)
     {
      case RG_STRONG_BULL: return "STRONG_BULL";
      case RG_STRONG_BEAR: return "STRONG_BEAR";
      case RG_RANGE:       return "RANGE";
      case RG_HIGH_VOL:    return "HIGH_VOL";
      case RG_UNCLEAR:     return "UNCLEAR";
     }
   return "UNKNOWN";
  }

//--- Server-time session label of a moment (reporting)
string SessionName(const datetime t)
  {
   MqlDateTime s;
   TimeToStruct(t, s);
   if(s.hour >= 2 && s.hour < 9)   return "ASIA";
   if(s.hour >= 9 && s.hour < 15)  return "LONDON";
   if(s.hour >= 15 && s.hour < 22) return "NEWYORK";
   return "OFFHOURS";
  }

string ScopeName()
  {
   if(g_scope == SCOPE_EA_SYMBOL) return "this EA on this symbol";
   if(g_scope == SCOPE_SYMBOL)    return "any position on this symbol";
   return "any position on the account";
  }

string BaseMethodName()
  {
   if(g_baseMethod == 0) return "live capture at first tick/timer of the day";
   if(g_baseMethod == 1) return "reconstructed from history (complete)";
   if(g_baseMethod == 3) return "current-equity fallback (UNRELIABLE - new entries blocked, daily-limit latch suspended)";
   return "reconstructed from history (INCOMPLETE - new entries blocked)";
  }

string RejectName(const int code)
  {
   switch(code)
     {
      case REJ_SAME_SETUP:     return "setup already traded";
      case REJ_POSITION_LIMIT: return "position limit";
      case REJ_TRADE_DISABLED: return "trading disabled";
      case REJ_SESSION:        return "outside entry hours";
      case REJ_FRIDAY:         return "Friday cut-off";
      case REJ_DAILY_LOSS:     return "daily loss limit";
      case REJ_DAILY_COUNT:    return "daily trade count";
      case REJ_SPREAD:         return "spread too high";
      case REJ_SPREAD_STOP:    return "spread too large vs stop";
      case REJ_VOLUME:         return "volume below minimum / risk";
      case REJ_MARGIN:         return "insufficient margin";
      case REJ_ORDER_FAILED:   return "order rejected / not confirmed";
      case REJ_BASELINE:       return "daily baseline not reliable";
      case REJ_TIMER:          return "protection timer unavailable";
      case REJ_NEWS:           return "high-impact news window";
      case REJ_NEWS_NODATA:    return "news calendar not verified";
     }
   return "unknown";
  }

string DealReasonText(const long reason)
  {
   switch((int)reason)
     {
      case DEAL_REASON_SL:     return "stop loss";
      case DEAL_REASON_TP:     return "take profit";
      case DEAL_REASON_SO:     return "STOP OUT";
      case DEAL_REASON_EXPERT: return "EA close";
      case DEAL_REASON_CLIENT: return "manual close (desktop)";
      case DEAL_REASON_MOBILE: return "manual close (mobile)";
      case DEAL_REASON_WEB:    return "manual close (web)";
     }
   return StringFormat("other (reason code %d)", (int)reason);
  }

//--- The server ACCEPTED the request. This is NOT proof of a fill or a close:
//--- TRADE_RETCODE_PLACED only means an order was placed, and DONE_PARTIAL means
//--- only part of the volume was executed. Every caller verifies the actual result.
bool RequestAccepted(const bool ok, const uint rc)
  {
   return ok && (rc == TRADE_RETCODE_DONE || rc == TRADE_RETCODE_DONE_PARTIAL ||
                 rc == TRADE_RETCODE_PLACED);
  }

//--- Read one value from a COMPLETED bar (shift >= 1 everywhere in this EA)
bool ReadBuf(const int handle, const int shift, double &value)
  {
   if(handle == INVALID_HANDLE)
      return false;
   double data[];
   if(CopyBuffer(handle, 0, shift, 1, data) != 1)
      return false;
   value = data[0];
   return (value != EMPTY_VALUE && MathIsValidNumber(value));
  }

int VolumeDigits(const double step)
  {
   for(int d = 0; d <= 8; d++)
      if(MathAbs(step - NormalizeDouble(step, d)) < 1e-8)
         return d;
   return 2;
  }

double NormalizePrice(double price)
  {
   double tickSize = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   if(tickSize > 0.0)
      price = MathRound(price / tickSize) * tickSize;
   return NormalizeDouble(price, _Digits);
  }

//--- Right after a terminal start the local position list can still be empty or stale.
//--- Decisions of the form "the position is gone" are only taken when it is reliable.
bool PositionListReliable()
  {
   return (MQLInfoInteger(MQL_TESTER) || TerminalInfoInteger(TERMINAL_CONNECTED));
  }

//--- Round a stop price to the tick grid TOWARD the entry price, so the potential
//--- loss can only become smaller (dir 1 = buy position, -1 = sell position)
double NormalizeStopTowardEntry(const double price, const int dir)
  {
   double tickSize = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   double p = price;
   if(tickSize > 0.0)
      p = (dir == 1) ? MathCeil(price / tickSize - 1e-9) * tickSize
                     : MathFloor(price / tickSize + 1e-9) * tickSize;
   return NormalizeDouble(p, _Digits);
  }

//--- Latest known server time (TimeCurrent can be stale right after a terminal start)
datetime NowServer() { return (datetime)MathMax((long)TimeCurrent(), (long)TimeTradeServer()); }

datetime DayStartOf(const datetime t)
  {
   return (datetime)((long)t - ((long)t % 86400));
  }

double StopDistance(const double atr)
  {
   double point      = SymbolInfoDouble(_Symbol, SYMBOL_POINT);
   long   stopsLevel = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL);
   return MathMax(atr * InpStopATRMultiplier, ((double)stopsLevel + 2.0) * point);
  }

void AddUnique(ulong &arr[], int &n, const ulong value)
  {
   if(value == 0)
      return;
   for(int i = 0; i < n; i++)
      if(arr[i] == value)
         return;
   ArrayResize(arr, n + 1);
   arr[n] = value;
   n++;
  }

//+------------------------------------------------------------------+
//| PURE DECISION HELPERS                                            |
//| No terminal state: used by the EA AND by the test EA             |
//| (tests/ROF_V3_Tests.mq5), so the tested code is the shipped code. |
//+------------------------------------------------------------------+
//--- Planned loss at the stop = price loss (OrderCalcProfit, which EXCLUDES
//--- commission) + round-turn commission x volume. Commission is added ONCE here.
double PlannedLossOf(const double priceLoss, const double commRoundTurnPerLot, const double volume)
  {
   return MathAbs(priceLoss) + commRoundTurnPerLot * volume;
  }

//--- Risk-based volume: budget / (price loss per lot + commission per lot), rounded
//--- DOWN to the step and capped. Returns 0 if below the minimum lot (never forced).
double RiskVolumeOf(const double budget, const double priceLossPerLot, const double commRoundTurnPerLot,
                    const double vMin, const double vStep, const double vCap, double &raw)
  {
   raw = 0.0;
   double lossPerLot = MathAbs(priceLossPerLot) + commRoundTurnPerLot;
   if(budget <= 0.0 || lossPerLot <= 0.0 || vStep <= 0.0 || vMin <= 0.0 || vCap <= 0.0)
      return 0.0;
   raw = budget / lossPerLot;
   double vol = MathFloor(MathMin(raw, vCap) / vStep + 1e-9) * vStep;
   vol = NormalizeDouble(vol, VolumeDigits(vStep));
   return (vol < vMin - 1e-12) ? 0.0 : vol;
  }

//--- Daily loss in % of the cash-flow-adjusted day-start baseline (equity incl. floating)
double DailyLossPctOf(const double baseEquity, const double cashflow, const double equity)
  {
   double adj = baseEquity + cashflow;
   if(adj <= 0.0)
      return 0.0;
   return (adj - equity) / adj * 100.0;
  }

//--- Planned loss of a partially filled entry, scaled to the filled volume
double ScaleForFill(const double plannedForRequested, const double filled, const double requested)
  {
   if(requested <= 0.0 || filled <= 0.0 || filled >= requested)
      return plannedForRequested;
   return plannedForRequested * filled / requested;
  }

//--- News decision. Returns 0 allow, 1 block (event window), 2 block (calendar not verified),
//--- 3 allow WITHOUT protection (calendar not verified, blocking disabled by the user).
#define NEWS_ALLOW        0
#define NEWS_BLOCK_EVENT  1
#define NEWS_BLOCK_NODATA 2
#define NEWS_ALLOW_NODATA 3
int NewsDecisionOf(const bool enabled, const bool calendarVerified, const bool inEventWindow, const bool blockIfDown)
  {
   if(!enabled)
      return NEWS_ALLOW;
   if(!calendarVerified)
      return blockIfDown ? NEWS_BLOCK_NODATA : NEWS_ALLOW_NODATA;
   return inEventWindow ? NEWS_BLOCK_EVENT : NEWS_ALLOW;
  }

bool PlausibleGoldPrice(const double price, const double minPx, const double maxPx)
  {
   return (price > 0.0 && price >= minPx && price <= maxPx);
  }

bool ValidOHLC(const double o, const double h, const double l, const double c)
  {
   return (o > 0.0 && h > 0.0 && l > 0.0 && c > 0.0 && h >= l && h >= MathMax(o, c) && l <= MathMin(o, c));
  }

//--- A bar is complete when it holds at least COMPLETE_FRACTION of the usual count for its slot
bool BarCompleteOf(const int count, const double usualCount)
  {
   return (usualCount > 0.0 && count >= COMPLETE_FRACTION * usualCount);
  }

double MedianOf(double &v[])
  {
   int n = ArraySize(v);
   if(n == 0)
      return 0.0;
   double s[];
   ArrayCopy(s, v);
   ArraySort(s);
   return (n % 2 == 1) ? s[n / 2] : 0.5 * (s[n / 2 - 1] + s[n / 2]);
  }

//--- Daily-limit action (H2): never latch on an unreliable baseline
#define DL_OK        0
#define DL_SUSPENDED 1
#define DL_LATCH     2
#define DL_LATCHED   3
int DailyLimitActionOf(const bool baselineReliable, const bool latched, const double lossPct, const double limitPct)
  {
   if(latched)
      return DL_LATCHED;              // a latch set on a reliable baseline is never released intraday
   if(lossPct < limitPct)
      return DL_OK;
   return baselineReliable ? DL_LATCH : DL_SUSPENDED;
  }

//--- Forced-close decision once the limit is latched (H1). Called only when the limit is
//--- latched, closing is enabled and EA positions exist. Returns FC_CLOSE or FC_DEFER.
#define FC_CLOSE 1
#define FC_DEFER 2
int ForcedCloseDecisionOf(const bool spreadAbnormal, const bool inReopenWindow, const datetime deferStart,
                          const datetime now, const int maxDelaySec, const double lossPct,
                          const double backstopPct, string &reason)
  {
   if(lossPct >= backstopPct)              { reason = StringFormat("emergency backstop (loss >= %.2f%%)", backstopPct); return FC_CLOSE; }
   if(!spreadAbnormal)                     { reason = (deferStart > 0 ? "spread back within the acceptable range" : "daily loss limit"); return FC_CLOSE; }
   if(maxDelaySec <= 0)                    { reason = "abnormal spread but deferral disabled (InpMaxCloseDelaySec = 0)"; return FC_CLOSE; }
   if(deferStart == 0 && !inReopenWindow)  { reason = "abnormal spread outside the market-reopen window (no deferral)"; return FC_CLOSE; }
   if(deferStart > 0 && now - deferStart >= maxDelaySec) { reason = StringFormat("maximum deferral of %d s reached with spread still abnormal", maxDelaySec); return FC_CLOSE; }
   reason = "abnormal reopen spread";
   return FC_DEFER;
  }

//--- True only for the configuration that has research evidence
bool IsValidatedConfig(const ENUM_TIMEFRAMES tf, const int fast, const int slow, const int donchian, const int atrPeriod,
                       const double stopAtr, const double rr, const double trailAtr, const bool breakEven,
                       const int maxIncomplete, const int maxGapMin, string &diff)
  {
   diff = "";
   if(tf != VAL_SIGNAL_TF)                       diff += StringFormat("signal TF %s (validated %s); ", EnumToString(tf), EnumToString(VAL_SIGNAL_TF));
   if(fast != VAL_FAST_EMA || slow != VAL_SLOW_EMA) diff += StringFormat("EMA %d/%d (validated %d/%d); ", fast, slow, VAL_FAST_EMA, VAL_SLOW_EMA);
   if(donchian != VAL_DONCHIAN)                  diff += StringFormat("Donchian %d (validated %d); ", donchian, VAL_DONCHIAN);
   if(atrPeriod != VAL_ATR_PERIOD)               diff += StringFormat("ATR %d (validated %d); ", atrPeriod, VAL_ATR_PERIOD);
   if(MathAbs(stopAtr - VAL_STOP_ATR) > 1e-9)    diff += StringFormat("stop %.2f ATR (validated %.2f); ", stopAtr, VAL_STOP_ATR);
   if(MathAbs(rr - VAL_REWARD_RISK) > 1e-9)      diff += StringFormat("TP %.2fR (validated %.2f); ", rr, VAL_REWARD_RISK);
   if(MathAbs(trailAtr - VAL_TRAIL_ATR) > 1e-9)  diff += StringFormat("trail %.2f ATR (validated %.2f); ", trailAtr, VAL_TRAIL_ATR);
   if(breakEven)                                 diff += "break-even ON (validated OFF); ";
   if(maxIncomplete != VAL_MAX_INCOMPLETE)       diff += StringFormat("incomplete-window tolerance %d (validated %d); ", maxIncomplete, VAL_MAX_INCOMPLETE);
   if(maxGapMin != VAL_MAX_DATA_GAP_MIN)         diff += StringFormat("data-gap threshold %d min (validated %d); ", maxGapMin, VAL_MAX_DATA_GAP_MIN);
   return (diff == "");
  }

//+------------------------------------------------------------------+
//| SYMBOL VALIDATION                                                |
//+------------------------------------------------------------------+
bool ValidateSymbolStatic(string &why)
  {
   string name = _Symbol;
   StringToUpper(name);

   string extra = InpExtraAllowedSymbol;
   StringToUpper(extra);

   bool nameOk = false;

   if(extra != "" && name == extra)
      nameOk = true;
   else if(StringFind(name, "XAUUSD") >= 0)
      nameOk = true;
   else if(StringFind(name, "GOLD") >= 0)
     {
      nameOk = true;
      string other[] = {"EUR", "GBP", "AUD", "JPY", "CHF", "CAD", "CNH", "XAG", "SILVER", "MINER"};
      for(int i = 0; i < ArraySize(other); i++)
         if(StringFind(name, other[i]) >= 0)
            nameOk = false;
     }

   if(!nameOk)
     {
      why = StringFormat("symbol name '%s' is not recognised as XAUUSD / GOLD (use InpExtraAllowedSymbol for an unusual broker name)", _Symbol);
      return false;
     }

   if(extra != "" && name == extra)
      Print(StringFormat("[ROF] WARNING: symbol '%s' accepted ONLY because it matches InpExtraAllowedSymbol. It must still pass the currency, calculation-mode, base-currency and price checks.", _Symbol));

   //--- base currency: gold CFDs report XAU (or USD / empty on some servers); anything else is not gold
   string baseCcy = SymbolInfoString(_Symbol, SYMBOL_CURRENCY_BASE);
   if(baseCcy != "" && baseCcy != "XAU" && baseCcy != "USD")
     {
      why = StringFormat("base currency is '%s'; gold must report XAU (or USD/empty)", baseCcy);
      return false;
     }

   string profitCcy = SymbolInfoString(_Symbol, SYMBOL_CURRENCY_PROFIT);
   if(profitCcy != "USD")
     {
      why = StringFormat("profit currency is '%s'; this EA requires gold priced in USD", profitCcy);
      return false;
     }

   long calc = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_CALC_MODE);
   if(calc != SYMBOL_CALC_MODE_FOREX && calc != SYMBOL_CALC_MODE_FOREX_NO_LEVERAGE &&
      calc != SYMBOL_CALC_MODE_CFD && calc != SYMBOL_CALC_MODE_CFDINDEX &&
      calc != SYMBOL_CALC_MODE_CFDLEVERAGE)
     {
      why = StringFormat("calculation mode %d is not a spot/CFD mode (exchange, futures or other instrument)", (int)calc);
      return false;
     }

   return true;
  }

//--- Price plausibility: run on the first valid tick (price may be 0 in OnInit)
void CheckSymbolPrice()
  {
   MqlTick tk;
   if(!SymbolInfoTick(_Symbol, tk) || tk.bid <= 0.0)
      return;

   g_symbolPriceChecked = true;

   if(!PlausibleGoldPrice(tk.bid, InpMinGoldPrice, InpMaxGoldPrice))
     {
      g_symbolBlocked = true;
      Print(StringFormat("[ROF] SYMBOL CHECK FAILED: %s price %s is outside the plausible gold range %.0f-%.0f USD/oz (InpMinGoldPrice/InpMaxGoldPrice). The EA will not trade and is being removed.",
                         _Symbol, Px(tk.bid), InpMinGoldPrice, InpMaxGoldPrice));
      ExpertRemove();
      return;
     }

   Log(ROF_LOG_TRADES, StringFormat("SYMBOL CHECK passed: %s bid=%s, profit currency=%s, contract size=%.2f",
                                    _Symbol, Px(tk.bid), SymbolInfoString(_Symbol, SYMBOL_CURRENCY_PROFIT),
                                    SymbolInfoDouble(_Symbol, SYMBOL_TRADE_CONTRACT_SIZE)));
  }

//+------------------------------------------------------------------+
//| POSITION HELPERS                                                 |
//+------------------------------------------------------------------+
int EAPositionCount()
  {
   int count = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0)
         continue;
      if(PositionGetString(POSITION_SYMBOL) == _Symbol &&
         (ulong)PositionGetInteger(POSITION_MAGIC) == InpMagicNumber)
         count++;
     }
   return count;
  }

//--- One-position rule, applied according to g_scope (InpPositionScope, raised on netting accounts)
bool PositionLimitReached(string &detail)
  {
   int ea = 0, sym = 0, all = 0;

   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0)
         continue;
      all++;
      if(PositionGetString(POSITION_SYMBOL) == _Symbol)
        {
         sym++;
         if((ulong)PositionGetInteger(POSITION_MAGIC) == InpMagicNumber)
            ea++;
        }
     }

   //--- An EA order still active on the server (e.g. a "placed" entry not yet filled,
   //--- or a remainder whose cancellation was not confirmed) also blocks new entries.
   int eaOrders = 0;
   for(int i = OrdersTotal() - 1; i >= 0; i--)
     {
      ulong o = OrderGetTicket(i);
      if(o == 0)
         continue;
      if(OrderGetString(ORDER_SYMBOL) == _Symbol &&
         (ulong)OrderGetInteger(ORDER_MAGIC) == InpMagicNumber)
         eaOrders++;
     }

   bool reached = (eaOrders > 0);
   if(g_scope == SCOPE_EA_SYMBOL) reached = reached || (ea > 0);
   else if(g_scope == SCOPE_SYMBOL) reached = reached || (sym > 0);
   else reached = reached || (all > 0);

   detail = StringFormat("one-position rule (%s): EA positions=%d, %s positions=%d, account positions=%d, active EA orders=%d",
                         ScopeName(), ea, _Symbol, sym, all, eaOrders);
   return reached;
  }

bool SelectPositionById(const ulong posId)
  {
   if(posId == 0)
      return false;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0)
         continue;
      if((ulong)PositionGetInteger(POSITION_IDENTIFIER) == posId)
         return true;
     }
   return false;
  }

//--- Current volume of a position by identifier (0 = not open)
double PositionVolumeById(const ulong posId)
  {
   if(!SelectPositionById(posId))
      return 0.0;
   return PositionGetDouble(POSITION_VOLUME);
  }

//--- First EA position on this symbol (selected on return)
bool FindEAPosition(ulong &posId, ulong &ticket)
  {
   posId = 0;
   ticket = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong t = PositionGetTicket(i);
      if(t == 0)
         continue;
      if(PositionGetString(POSITION_SYMBOL) == _Symbol &&
         (ulong)PositionGetInteger(POSITION_MAGIC) == InpMagicNumber)
        {
         posId  = (ulong)PositionGetInteger(POSITION_IDENTIFIER);
         ticket = t;
         return true;
        }
     }
   return false;
  }



//--- True if an order type adds exposure in the given direction (1 buy, -1 sell)
bool OrderIsDirection(const long orderType, const int dir)
  {
   if(dir == 1)
      return (orderType == ORDER_TYPE_BUY || orderType == ORDER_TYPE_BUY_LIMIT ||
              orderType == ORDER_TYPE_BUY_STOP || orderType == ORDER_TYPE_BUY_STOP_LIMIT);
   return (orderType == ORDER_TYPE_SELL || orderType == ORDER_TYPE_SELL_LIMIT ||
           orderType == ORDER_TYPE_SELL_STOP || orderType == ORDER_TYPE_SELL_STOP_LIMIT);
  }

//--- Cancel an order if it is still active (e.g. unfilled remainder of a partial fill)
void CancelOrderIfActive(const ulong order, const string why)
  {
   if(order == 0 || !OrderSelect(order))
      return;
   bool ok = trade.OrderDelete(order);
   uint rc = trade.ResultRetcode();

   int waited = 0;
   bool stillActive = OrderSelect(order);
   while(stillActive && waited < VERIFY_WAIT_MS && !MQLInfoInteger(MQL_TESTER))
     {
      Sleep(VERIFY_POLL_MS);
      waited += VERIFY_POLL_MS;
      stillActive = OrderSelect(order);
     }

   Log(ROF_LOG_TRADES, StringFormat("ORDER #%I64u was active (%s) - cancel %s | retcode=%u %s%s",
                                    order, why, (stillActive ? "NOT CONFIRMED" : "verified"),
                                    rc, trade.ResultRetcodeDescription(),
                                    (stillActive ? " | new entries stay blocked while the order exists; any later fill is risk-checked" : "")));
  }

//--- Cancel every EA order that could still ADD exposure on this symbol:
//--- unfilled entry orders (no position yet) and unfilled remainders of partial fills
//--- (same direction as their position). Close orders are left alone.
//--- Returns the number of such orders still active afterwards.
int CancelEAEntryOrders(const string why, const int minAgeSec = 0)
  {
   int      remaining = 0;
   datetime nowSrv    = TimeTradeServer();
   for(int i = OrdersTotal() - 1; i >= 0; i--)
     {
      ulong o = OrderGetTicket(i);
      if(o == 0)
         continue;
      if(OrderGetString(ORDER_SYMBOL) != _Symbol ||
         (ulong)OrderGetInteger(ORDER_MAGIC) != InpMagicNumber)
         continue;

      ulong orderPos  = (ulong)OrderGetInteger(ORDER_POSITION_ID);
      long  orderType = OrderGetInteger(ORDER_TYPE);
      bool  addsExposure = (orderPos == 0);
      if(!addsExposure && SelectPositionById(orderPos))
        {
         int posDir = (PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY) ? 1 : -1;
         addsExposure = OrderIsDirection(orderType, posDir);
        }
      if(!addsExposure)
         continue;
      if(minAgeSec > 0 && nowSrv - (datetime)OrderGetInteger(ORDER_TIME_SETUP) < minAgeSec)
         continue;

      CancelOrderIfActive(o, why);
      if(OrderSelect(o))
         remaining++;
     }
   return remaining;
  }

//--- Periodic housekeeping (tick and timer):
//---  * any EA order that could add exposure and is older than STALE_ENTRY_ORDER_SEC
//---    is cancelled (the EA only sends market orders, so such an order is stale);
//---  * saved risk records of closed positions are removed once the position list is
//---    reliable (never at a moment when open positions may not be loaded yet).
void ServiceHousekeeping()
  {
   datetime now = TimeTradeServer();
   if(g_lastStaleOrderCheck != 0 && now - g_lastStaleOrderCheck < STALE_ENTRY_ORDER_SEC)
      return;
   g_lastStaleOrderCheck = now;

   CancelEAEntryOrders("stale order that could add exposure", STALE_ENTRY_ORDER_SEC);

   //--- rev3: periodic (hourly) instead of once per session, so records of positions
   //--- whose close was missed by the event handler cannot accumulate
   static datetime lastCleanup = 0;
   if(PositionListReliable() && (!g_riskCleanupDone || now - lastCleanup >= 3600))
     {
      CleanupRiskRecords();
      g_riskCleanupDone = true;
      lastCleanup = now;
     }
  }

void TrackOpenPosition()
  {
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0)
         continue;
      if(PositionGetString(POSITION_SYMBOL) == _Symbol &&
         (ulong)PositionGetInteger(POSITION_MAGIC) == InpMagicNumber)
        {
         g_trackPosId = (ulong)PositionGetInteger(POSITION_IDENTIFIER);
         g_trackSL    = PositionGetDouble(POSITION_SL);
         return;
        }
     }
   // No position: keep last values so the exit event can still use them.
  }

void LogHeldPositions(const string headline)
  {
   Log(ROF_LOG_TRADES, headline);
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0)
         continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol ||
         (ulong)PositionGetInteger(POSITION_MAGIC) != InpMagicNumber)
         continue;
      Log(ROF_LOG_TRADES, StringFormat("   position #%I64u %s %.2f lots | open=%s SL=%s TP=%s | floating=%.2f",
                                       ticket,
                                       (PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY ? "BUY" : "SELL"),
                                       PositionGetDouble(POSITION_VOLUME),
                                       Px(PositionGetDouble(POSITION_PRICE_OPEN)),
                                       Px(PositionGetDouble(POSITION_SL)),
                                       Px(PositionGetDouble(POSITION_TP)),
                                       PositionGetDouble(POSITION_PROFIT)));
     }
  }

//--- Close one position and VERIFY the outcome. An accepted or "placed" request is
//--- not treated as a close: the position must be gone or its volume must have fallen.
//--- Returns CLOSE_FULL, CLOSE_PARTIAL or CLOSE_NONE.
int ClosePositionTicket(const ulong ticket, const string reason)
  {
   if(!PositionSelectByTicket(ticket))
      return CLOSE_FULL;   // already gone

   ulong  posId     = (ulong)PositionGetInteger(POSITION_IDENTIFIER);
   double volBefore = PositionGetDouble(POSITION_VOLUME);
   datetime now     = TimeTradeServer();

   //--- Orders already attached to this position:
   //---  * same direction (unfilled remainder of the entry): cancelled, it must never add exposure
   //---  * opposite direction (a close in progress): wait, unless older than STALE_CLOSE_ORDER_SEC,
   //---    then cancel it and send a fresh close. A close is never stacked on a live close order.
   int  posDir  = (PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY) ? 1 : -1;
   bool waiting = false;
   for(int i = OrdersTotal() - 1; i >= 0; i--)
     {
      ulong o = OrderGetTicket(i);
      if(o == 0 || (ulong)OrderGetInteger(ORDER_POSITION_ID) != posId)
         continue;
      long     otype = OrderGetInteger(ORDER_TYPE);
      datetime setup = (datetime)OrderGetInteger(ORDER_TIME_SETUP);
      if(OrderIsDirection(otype, posDir))
         CancelOrderIfActive(o, "entry remainder attached to a position being closed");
      else if(now - setup >= STALE_CLOSE_ORDER_SEC)
         CancelOrderIfActive(o, "stale close order - a fresh close will be sent");
      if(OrderSelect(o))
         waiting = true;
     }
   if(waiting)
     {
      if(g_lastCloseFailLog == 0 || now - g_lastCloseFailLog >= CLOSE_FAIL_LOG_SECONDS)
        {
         Log(ROF_LOG_TRADES, StringFormat("CLOSE #%I64u waiting: an order for this position is still active on the server | reason: %s",
                                          ticket, reason));
         g_lastCloseFailLog = now;
        }
      return CLOSE_NONE;
     }
   if(!PositionSelectByTicket(ticket))
      return CLOSE_FULL;   // closed while orders were being handled
   volBefore = PositionGetDouble(POSITION_VOLUME);

   trade.SetTypeFillingBySymbol(_Symbol);
   g_pendingCloseReason = reason;

   bool ok = trade.PositionClose(ticket, (ulong)InpDeviationPoints);
   uint rc = trade.ResultRetcode();

   //--- Filling type rejected: retry once with the OTHER mode the symbol supports (FOK <-> IOC)
   if(!RequestAccepted(ok, rc) && rc == TRADE_RETCODE_INVALID_FILL)
     {
      long fm = SymbolInfoInteger(_Symbol, SYMBOL_FILLING_MODE);
      ENUM_ORDER_TYPE_FILLING cur = trade.RequestTypeFilling();
      ENUM_ORDER_TYPE_FILLING alt = cur;
      if(cur != ORDER_FILLING_IOC && (fm & SYMBOL_FILLING_IOC) != 0)
         alt = ORDER_FILLING_IOC;
      else if(cur != ORDER_FILLING_FOK && (fm & SYMBOL_FILLING_FOK) != 0)
         alt = ORDER_FILLING_FOK;
      if(alt != cur)
        {
         Log(ROF_LOG_TRADES, StringFormat("CLOSE #%I64u: filling %s rejected - retrying with supported %s",
                                          ticket, EnumToString(cur), EnumToString(alt)));
         trade.SetTypeFilling(alt);
         ok = trade.PositionClose(ticket, (ulong)InpDeviationPoints);
         rc = trade.ResultRetcode();
        }
      trade.SetTypeFillingBySymbol(_Symbol);
     }

   if(!RequestAccepted(ok, rc))
     {
      if(g_lastCloseFailLog == 0 || now - g_lastCloseFailLog >= CLOSE_FAIL_LOG_SECONDS)
        {
         string hint = "";
         if(rc == TRADE_RETCODE_MARKET_CLOSED)  hint = " | market is closed: the position cannot be closed until trading resumes";
         if(rc == TRADE_RETCODE_CONNECTION)  hint = " | no connection to the trade server";
         if(rc == TRADE_RETCODE_TRADE_DISABLED) hint = " | trading disabled for this symbol";
         Log(ROF_LOG_TRADES, StringFormat("CLOSE FAILED #%I64u | reason: %s | retcode=%u %s | error=%d%s | will retry every %d s",
                                          ticket, reason, rc, trade.ResultRetcodeDescription(),
                                          GetLastError(), hint, CLOSE_RETRY_SECONDS));
         g_lastCloseFailLog = now;
        }
      return CLOSE_NONE;
     }

   //--- Verify against the live position list
   double volAfter = PositionVolumeById(posId);
   int    waited   = 0;
   while(volAfter >= volBefore - 1e-8 && waited < VERIFY_WAIT_MS && !MQLInfoInteger(MQL_TESTER))
     {
      Sleep(VERIFY_POLL_MS);
      waited  += VERIFY_POLL_MS;
      volAfter = PositionVolumeById(posId);
     }

   if(volAfter <= 1e-8)
     {
      Log(ROF_LOG_TRADES, StringFormat("CLOSE VERIFIED #%I64u: position closed (%.2f lots) | reason: %s | retcode=%u",
                                       ticket, volBefore, reason, rc));
      return CLOSE_FULL;
     }
   if(volAfter < volBefore - 1e-8)
     {
      Log(ROF_LOG_TRADES, StringFormat("CLOSE PARTIAL #%I64u: volume %.2f -> %.2f | reason: %s | remaining volume will be retried",
                                       ticket, volBefore, volAfter, reason));
      return CLOSE_PARTIAL;
     }

   Log(ROF_LOG_TRADES, StringFormat("CLOSE NOT CONFIRMED #%I64u: request accepted (retcode=%u %s) but volume is still %.2f | reason: %s | will retry",
                                    ticket, rc, trade.ResultRetcodeDescription(), volAfter, reason));
   return CLOSE_NONE;
  }

//--- Emergency close: immediate attempts, then controlled retries until confirmed
//+------------------------------------------------------------------+
//| PER-POSITION RISK RECORD                                         |
//| Saved at entry (terminal global variables) and also encoded in   |
//| the entry comment. Recovery order after a restart:               |
//|   1. saved record  2. position comment  3. entry deal comment    |
//|   4. entry order comment                                         |
//|   5. NOT recoverable -> conservative estimate: risk % of the     |
//|      LOWEST of balance at entry, current balance, current equity |
//|      (flagged, logged as CRITICAL, saved so it stays stable).    |
//+------------------------------------------------------------------+
string GVRiskName(const ulong posId, const string key)
  {
   return GVName(StringFormat("R.%I64u.%s", posId, key));
  }

void SaveRiskRecord(const ulong posId, const double budget, const double expected,
                    const double stopDist, const bool estimated)
  {
   if(posId == 0 || budget <= 0.0)
      return;
   if(StringLen(GVRiskName(posId, "B")) > 63)
     {
      Log(ROF_LOG_TRADES, StringFormat("RISK RECORD for position #%I64u not saved: global variable name too long (entry comment remains the backup)", posId));
      return;
     }
   GlobalVariableSet(GVRiskName(posId, "B"), budget);
   GlobalVariableSet(GVRiskName(posId, "E"), expected);
   GlobalVariableSet(GVRiskName(posId, "D"), stopDist);
   GlobalVariableSet(GVRiskName(posId, "U"), estimated ? 1.0 : 0.0);
   GlobalVariablesFlush();
  }

void DeleteRiskRecord(const ulong posId)
  {
   GlobalVariableDel(GVRiskName(posId, "B"));
   GlobalVariableDel(GVRiskName(posId, "E"));
   GlobalVariableDel(GVRiskName(posId, "D"));
   GlobalVariableDel(GVRiskName(posId, "U"));
  }

//--- Remove saved records of positions that are no longer open
void CleanupRiskRecords()
  {
   string prefix = GVName("R.");
   int    plen   = StringLen(prefix);
   for(int i = GlobalVariablesTotal() - 1; i >= 0; i--)
     {
      string name = GlobalVariableName(i);
      if(StringFind(name, prefix) != 0)
         continue;
      string rest = StringSubstr(name, plen);
      int    dot  = StringFind(rest, ".");
      if(dot <= 0)
         continue;
      ulong posId = (ulong)StringToInteger(StringSubstr(rest, 0, dot));
      if(!SelectPositionById(posId))
         GlobalVariableDel(name);
     }
  }

//--- Account balance at time t, rebuilt from deals since t (credit excluded)
double BalanceAtTime(const datetime t)
  {
   if(t <= 0 || !HistorySelect(t, NowServer() + 60))
      return 0.0;
   double change = 0.0;
   int n = HistoryDealsTotal();
   for(int i = 0; i < n; i++)
     {
      ulong d = HistoryDealGetTicket(i);
      if(d == 0 || HistoryDealGetInteger(d, DEAL_TYPE) == DEAL_TYPE_CREDIT)
         continue;
      change += HistoryDealGetDouble(d, DEAL_PROFIT) + HistoryDealGetDouble(d, DEAL_COMMISSION)
              + HistoryDealGetDouble(d, DEAL_SWAP)   + HistoryDealGetDouble(d, DEAL_FEE);
     }
   return AccountInfoDouble(ACCOUNT_BALANCE) - change;
  }

//--- Original risk budget of a position. Returns true if recovered exactly,
//--- false if the conservative estimate is in use. budget is always > 0 on return
//--- unless the position does not exist.
bool GetRiskRecord(const ulong posId, double &budget, double &expected, double &stopDist, string &source)
  {
   budget = 0.0; expected = 0.0; stopDist = 0.0; source = "";

   if(GlobalVariableCheck(GVRiskName(posId, "B")))
     {
      budget   = GlobalVariableGet(GVRiskName(posId, "B"));
      expected = GlobalVariableCheck(GVRiskName(posId, "E")) ? GlobalVariableGet(GVRiskName(posId, "E")) : budget;
      stopDist = GlobalVariableCheck(GVRiskName(posId, "D")) ? GlobalVariableGet(GVRiskName(posId, "D")) : 0.0;
      bool est = GlobalVariableCheck(GVRiskName(posId, "U")) && GlobalVariableGet(GVRiskName(posId, "U")) > 0.5;
      if(budget > 0.0)
        {
         source = est ? "saved CONSERVATIVE ESTIMATE (original budget was not recoverable)" : "saved risk record";
         return !est;
        }
     }

   if(!SelectPositionById(posId))
     {
      source = "position not open";
      return false;
     }
   string   posComment = PositionGetString(POSITION_COMMENT);
   datetime openTime   = (datetime)PositionGetInteger(POSITION_TIME);

   double b = 0.0, e = 0.0;
   if(ParseRiskComment(posComment, b, e))
      source = "position comment";
   else if(HistorySelectByPosition(posId))
     {
      int n = HistoryDealsTotal();
      for(int i = 0; i < n && source == ""; i++)
        {
         ulong d = HistoryDealGetTicket(i);
         if(d == 0)
            continue;
         long ent = HistoryDealGetInteger(d, DEAL_ENTRY);
         if(ent != DEAL_ENTRY_IN && ent != DEAL_ENTRY_INOUT)
            continue;
         if(ParseRiskComment(HistoryDealGetString(d, DEAL_COMMENT), b, e))
            source = "entry deal comment";
         else
           {
            ulong o = (ulong)HistoryDealGetInteger(d, DEAL_ORDER);
            if(o > 0 && HistoryOrderSelect(o) && ParseRiskComment(HistoryOrderGetString(o, ORDER_COMMENT), b, e))
               source = "entry order comment";
           }
         break;   // only the first entry deal carries the original plan
        }
     }

   if(source != "")
     {
      budget   = b;
      expected = e;
      SaveRiskRecord(posId, budget, expected, 0.0, false);
      return true;
     }

   //--- Not recoverable: conservative estimate
   //--- rev3 (L1): the original budget was 0.5% of equity AT ENTRY. Balance at entry is the best
   //--- available estimate. Current equity is not used when balance at entry is known: it already
   //--- contains this position's floating loss, which shrank the estimate below the real plan and
   //--- could trigger an unnecessary emergency close of a healthy position.
   double balEnt = BalanceAtTime(openTime);
   double base   = (balEnt > 0.0) ? balEnt
                                  : MathMin(AccountInfoDouble(ACCOUNT_BALANCE), AccountInfoDouble(ACCOUNT_EQUITY));
   budget   = base * InpRiskPercent / 100.0;
   expected = budget;
   source   = "CONSERVATIVE ESTIMATE (original budget not recoverable)";
   Log(ROF_LOG_TRADES, StringFormat("CRITICAL: original risk budget of position #%I64u could not be recovered - using conservative %.2f (%.2f%% of the lowest of balance at entry %.2f, balance and equity)",
                                    posId, budget, InpRiskPercent, balEnt));
   SaveRiskRecord(posId, budget, expected, 0.0, true);
   return false;
  }

//--- Emergency state is saved in a terminal global variable so a restart cannot drop it
void SetEmergency(const ulong posId, const string reason)
  {
   g_emergencyPosId  = posId;
   g_emergencyReason = reason;
   GlobalVariableSet(GVName("EMERG"), (double)posId);
   GlobalVariablesFlush();
  }

void ClearEmergency(const string how)
  {
   Log(ROF_LOG_TRADES, StringFormat("EMERGENCY CLOSE position #%I64u confirmed (%s)", g_emergencyPosId, how));
   g_emergencyPosId  = 0;
   g_emergencyReason = "";
   GlobalVariableDel(GVName("EMERG"));
   GlobalVariablesFlush();
  }

void RestoreEmergencyState()
  {
   if(!GlobalVariableCheck(GVName("EMERG")))
      return;
   ulong posId = (ulong)GlobalVariableGet(GVName("EMERG"));
   if(posId == 0)
     {
      GlobalVariableDel(GVName("EMERG"));
      return;
     }

   bool open = SelectPositionById(posId);
   if(open || !PositionListReliable())
     {
      g_emergencyPosId  = posId;
      g_emergencyReason = "restored after restart";
      Log(ROF_LOG_TRADES, StringFormat("EMERGENCY CLOSE of position #%I64u restored after restart%s - retrying; new entries blocked",
                                       posId, (open ? "" : " (terminal not connected yet: kept until the position list can be verified)")));
     }
   else
     {
      Log(ROF_LOG_TRADES, StringFormat("EMERGENCY CLOSE record for position #%I64u cleared: position is no longer open", posId));
      GlobalVariableDel(GVName("EMERG"));
      GlobalVariablesFlush();
     }
  }

//--- Emergency close: cancel anything that could add exposure, immediate attempts,
//--- then controlled retries (tick + timer) until the position is confirmed gone.
bool EmergencyClose(const ulong posId, const string reason)
  {
   if(g_emergencyPosId != 0 && g_emergencyPosId != posId && SelectPositionById(g_emergencyPosId))
     {
      //--- One emergency is already being serviced; close this position directly as well
      Log(ROF_LOG_TRADES, StringFormat("CRITICAL: second position #%I64u needs an emergency close (%s) while #%I64u is outstanding",
                                       posId, reason, g_emergencyPosId));
      if(SelectPositionById(posId))
         ClosePositionTicket((ulong)PositionGetInteger(POSITION_TICKET), "EMERGENCY: " + reason);
      return !SelectPositionById(posId);
     }

   SetEmergency(posId, reason);
   Log(ROF_LOG_TRADES, StringFormat("EMERGENCY CLOSE position #%I64u started | reason: %s", posId, reason));
   CancelEAEntryOrders("emergency close in progress");

   for(int a = 1; a <= CLOSE_MAX_IMMEDIATE; a++)
     {
      if(!SelectPositionById(posId))
         break;
      ulong ticket = (ulong)PositionGetInteger(POSITION_TICKET);
      if(ClosePositionTicket(ticket, "EMERGENCY: " + reason) == CLOSE_FULL)
         break;
      if(!MQLInfoInteger(MQL_TESTER))
         Sleep(250);
     }

   if(!SelectPositionById(posId) && PositionListReliable())
     {
      ClearEmergency("position no longer open");
      return true;
     }

   Log(ROF_LOG_TRADES, StringFormat("CRITICAL: EMERGENCY CLOSE of position #%I64u NOT yet confirmed - retrying every %d s (tick and timer); new entries are blocked",
                                    posId, CLOSE_RETRY_SECONDS));
   return false;
  }

void ServiceEmergencyClose()
  {
   if(g_emergencyPosId == 0)
      return;

   if(!SelectPositionById(g_emergencyPosId))
     {
      if(!PositionListReliable())
         return;   // cannot confirm closure while disconnected - keep the emergency state
      CancelEAEntryOrders("emergency close completed");
      ClearEmergency("position no longer open");
      return;
     }

   datetime now = TimeTradeServer();
   if(g_lastCloseAttempt != 0 && now - g_lastCloseAttempt < CLOSE_RETRY_SECONDS)
      return;
   g_lastCloseAttempt = now;

   CancelEAEntryOrders("emergency close in progress");
   if(!SelectPositionById(g_emergencyPosId))
     {
      if(PositionListReliable())
         ClearEmergency("position no longer open");
      return;
     }
   ulong ticket = (ulong)PositionGetInteger(POSITION_TICKET);
   if(ClosePositionTicket(ticket, "EMERGENCY: " + g_emergencyReason) == CLOSE_FULL)
     {
      CancelEAEntryOrders("emergency close completed");
      ClearEmergency("close verified");
     }
  }

//--- Continuous invariant for EVERY open EA position (tick and timer):
//--- it must have a stop loss, and its potential loss at that stop must not exceed
//--- its risk budget. Any violation -> emergency close. Positions not yet checked
//--- after a fill are left to ProtectPosition / VerifyUnverifiedPosition first.
void EnforcePositionInvariants()
  {
   datetime now = TimeTradeServer();
   if(g_lastInvariantCheck != 0 && now - g_lastInvariantCheck < INVARIANT_CHECK_SECONDS)
      return;
   g_lastInvariantCheck = now;

   int eaCount = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0)
         continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol ||
         (ulong)PositionGetInteger(POSITION_MAGIC) != InpMagicNumber)
         continue;
      eaCount++;

      ulong posId = (ulong)PositionGetInteger(POSITION_IDENTIFIER);
      if(posId == g_emergencyPosId)
         continue;

      int    dir  = (PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY) ? 1 : -1;
      double sl   = PositionGetDouble(POSITION_SL);
      double vol  = PositionGetDouble(POSITION_VOLUME);
      double open = PositionGetDouble(POSITION_PRICE_OPEN);

      double budget = 0.0, expected = 0.0, stopDist = 0.0;
      string source;
      GetRiskRecord(posId, budget, expected, stopDist, source);   // may change the selected position
      //--- (an estimated budget is flagged in 'source' and was logged as CRITICAL when created)

      MqlTick tk;
      bool    haveTick = (SymbolInfoTick(_Symbol, tk) && tk.bid > 0.0 && tk.ask > 0.0);

      string violation = "";
      if(sl <= 0.0)
         violation = "stop loss missing";
      else if(haveTick && ((dir == 1 && sl >= tk.bid) || (dir == -1 && sl <= tk.ask)))
         violation = StringFormat("stop loss %s is on the wrong side of the market (bid %s, ask %s)",
                                  Px(sl), Px(tk.bid), Px(tk.ask));
      else
        {
         double risk = LossAtStop(dir == 1 ? ORDER_TYPE_BUY : ORDER_TYPE_SELL, vol, open, sl);
         if(risk < 0.0)
            violation = "potential loss cannot be calculated";
         else if(risk > budget + 0.01)
            violation = StringFormat("potential loss %.2f exceeds budget %.2f", risk, budget);
        }

      if(budget <= 0.0)
         violation = "no valid risk budget";

      if(violation != "")
        {
         Log(ROF_LOG_TRADES, StringFormat("CRITICAL: INVARIANT VIOLATED on position #%I64u (%s) | budget %.2f from %s - trying to restore protection",
                                          posId, violation, budget, source));
         string res;
         if(budget > 0.0 && TryFitStopToBudget(posId, budget, stopDist, res))
           {
            Log(ROF_LOG_TRADES, StringFormat("PROTECTION RESTORED on position #%I64u | %s", posId, res));
            continue;
           }
         Log(ROF_LOG_TRADES, StringFormat("CRITICAL: protection of position #%I64u could not be restored (%s) - EMERGENCY CLOSE", posId, res));
         EmergencyClose(posId, violation);
         return;   // position list changed; re-check on the next cycle
        }
     }

   if(eaCount > 1)
      Log(ROF_LOG_TRADES, StringFormat("CRITICAL: %d EA positions open on %s (one expected) - each is held to its own risk budget; new entries are blocked",
                                       eaCount, _Symbol));
  }

//--- Close all EA positions (never manual or other-EA positions). Returns positions remaining.
int CloseEAPositions(const string reason)
  {
   if(EAPositionCount() == 0)
      return 0;

   datetime now = TimeTradeServer();
   if(g_lastCloseAttempt != 0 && now - g_lastCloseAttempt < CLOSE_RETRY_SECONDS)
      return EAPositionCount();
   g_lastCloseAttempt = now;

   CancelEAEntryOrders("positions are being closed: " + reason);

   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0)
         continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol ||
         (ulong)PositionGetInteger(POSITION_MAGIC) != InpMagicNumber)
         continue;
      ClosePositionTicket(ticket, reason);   // result verified inside; retried on next call
     }
   return EAPositionCount();
  }

//--- Time of the most recent EA entry (deal or active entry order) on this symbol.
//--- Read from the terminal, so it survives EA and terminal restarts.
//--- Fails closed: if history cannot be read, the current time is returned.
datetime LastEAEntryTime()
  {
   datetime now = TimeCurrent();
   if(!HistorySelect(now - 2 * 86400, now + 60))
      return now;

   datetime last = 0;
   int total = HistoryDealsTotal();
   for(int i = 0; i < total; i++)
     {
      ulong deal = HistoryDealGetTicket(i);
      if(deal == 0)
         continue;
      if(HistoryDealGetString(deal, DEAL_SYMBOL) != _Symbol ||
         (ulong)HistoryDealGetInteger(deal, DEAL_MAGIC) != InpMagicNumber)
         continue;
      long entry = HistoryDealGetInteger(deal, DEAL_ENTRY);
      if(entry != DEAL_ENTRY_IN && entry != DEAL_ENTRY_INOUT)
         continue;
      datetime t = (datetime)HistoryDealGetInteger(deal, DEAL_TIME);
      if(t > last)
         last = t;
     }

   for(int i = OrdersTotal() - 1; i >= 0; i--)
     {
      ulong o = OrderGetTicket(i);
      if(o == 0)
         continue;
      if(OrderGetString(ORDER_SYMBOL) == _Symbol &&
         (ulong)OrderGetInteger(ORDER_MAGIC) == InpMagicNumber &&
         (ulong)OrderGetInteger(ORDER_POSITION_ID) == 0)
        {
         datetime t = (datetime)OrderGetInteger(ORDER_TIME_SETUP);
         if(t > last)
            last = t;
        }
     }
   return last;
  }

//--- Counts unique LOGICAL entries today, one per entry ORDER. All partial-fill deals
//--- of one order share the order ticket, so they use one slot. A reversal deal
//--- (DEAL_ENTRY_INOUT) opens new exposure and counts as an entry. Active EA orders
//--- placed today but not yet filled also count. Fails closed if history is unavailable.
int CountTodayEntries()
  {
   if(!HistorySelect(g_dayStart, NowServer() + 60))
     {
      Log(ROF_LOG_TRADES, "ENTRY COUNT: deal history unavailable - treating today's limit as reached");
      return InpMaxTradesPerDay;
     }

   ulong orders[];
   int   n = 0;
   int   total = HistoryDealsTotal();

   for(int i = 0; i < total; i++)
     {
      ulong deal = HistoryDealGetTicket(i);
      if(deal == 0)
         continue;
      if(HistoryDealGetString(deal, DEAL_SYMBOL) != _Symbol ||
         (ulong)HistoryDealGetInteger(deal, DEAL_MAGIC) != InpMagicNumber)
         continue;
      long entry = HistoryDealGetInteger(deal, DEAL_ENTRY);
      if(entry != DEAL_ENTRY_IN && entry != DEAL_ENTRY_INOUT)
         continue;
      ulong order = (ulong)HistoryDealGetInteger(deal, DEAL_ORDER);
      AddUnique(orders, n, (order > 0 ? order : deal));
     }

   for(int i = OrdersTotal() - 1; i >= 0; i--)
     {
      ulong o = OrderGetTicket(i);
      if(o == 0)
         continue;
      if(OrderGetString(ORDER_SYMBOL) == _Symbol &&
         (ulong)OrderGetInteger(ORDER_MAGIC) == InpMagicNumber &&
         (ulong)OrderGetInteger(ORDER_POSITION_ID) == 0 &&     // close orders refer to a position
         (datetime)OrderGetInteger(ORDER_TIME_SETUP) >= g_dayStart)
         AddUnique(orders, n, o);
     }
   return n;
  }

//+------------------------------------------------------------------+
//| DAILY BASELINE                                                   |
//|                                                                  |
//| Normal case : baseline = account equity at the first tick of the |
//|               server day (includes floating P/L of open trades). |
//| Restart     : baseline is reloaded from terminal global          |
//|               variables if saved earlier the same server day.    |
//| No saved    : baseline is reconstructed from deal history:       |
//| value         balance and credit at midnight + floating P/L at   |
//|               midnight of every position open at that moment.    |
//| Cash flows  : deposits / withdrawals / credit after the baseline |
//|               moment are excluded from the daily P/L.            |
//+------------------------------------------------------------------+
string GVName(const string key)
  {
#ifdef ROF_TEST_BUILD
   //--- rev3 (L11): the test EA can never read or overwrite the live EA's saved state
   return StringFormat("ROFTEST.%I64d.%I64u.%s.%s",
#else
   return StringFormat("ROF2.%I64d.%I64u.%s.%s",
#endif
                       AccountInfoInteger(ACCOUNT_LOGIN), InpMagicNumber, _Symbol, key);
  }

void SaveDailyState()
  {
   if(!InpPersistDailyState || g_dayStart == 0 || g_baseEquity <= 0.0)
      return;   // never overwrite a saved baseline with an empty one
   GlobalVariableSet(GVName("DAY"),    (double)g_dayStart);
   GlobalVariableSet(GVName("BASE"),   g_baseEquity);
   GlobalVariableSet(GVName("BTIME"),  (double)g_baseTime);
   GlobalVariableSet(GVName("LIMIT"),  g_dailyLimitHit ? 1.0 : 0.0);
   GlobalVariableSet(GVName("METHOD"), (double)g_baseMethod);
   GlobalVariablesFlush();
  }

bool LoadDailyState(const datetime today)
  {
   if(!InpPersistDailyState)
      return false;
   if(!GlobalVariableCheck(GVName("DAY")) || !GlobalVariableCheck(GVName("BASE")) ||
      !GlobalVariableCheck(GVName("BTIME")))
      return false;
   if((datetime)(long)GlobalVariableGet(GVName("DAY")) != today)
      return false;

   double base = GlobalVariableGet(GVName("BASE"));
   if(base <= 0.0)
      return false;

   g_baseEquity    = base;
   g_baseTime      = (datetime)(long)GlobalVariableGet(GVName("BTIME"));
   g_dailyLimitHit = (GlobalVariableCheck(GVName("LIMIT")) && GlobalVariableGet(GVName("LIMIT")) > 0.5);
   g_baseMethod    = GlobalVariableCheck(GVName("METHOD")) ? (int)GlobalVariableGet(GVName("METHOD")) : 0;
   return true;
  }

//--- Floating P/L of one position at time t (0 if it was not open at t)
bool FloatingAtTime(const ulong posId, const datetime t, double &floating, string &why)
  {
   floating = 0.0;
   if(!HistorySelectByPosition(posId))
     {
      why = "deal history unavailable";
      return false;
     }

   double volIn = 0.0, volOut = 0.0, pxVol = 0.0;
   int    dir = 0;
   string sym = "";
   int    n = HistoryDealsTotal();

   for(int i = 0; i < n; i++)
     {
      ulong d = HistoryDealGetTicket(i);
      if(d == 0)
         continue;
      if((datetime)HistoryDealGetInteger(d, DEAL_TIME) >= t)
         continue;

      long   entry = HistoryDealGetInteger(d, DEAL_ENTRY);
      double v     = HistoryDealGetDouble(d, DEAL_VOLUME);

      if(entry == DEAL_ENTRY_IN)
        {
         if(dir == 0)
           {
            dir = (HistoryDealGetInteger(d, DEAL_TYPE) == DEAL_TYPE_BUY) ? 1 : -1;
            sym = HistoryDealGetString(d, DEAL_SYMBOL);
           }
         volIn += v;
         pxVol += HistoryDealGetDouble(d, DEAL_PRICE) * v;
        }
      else if(entry == DEAL_ENTRY_OUT || entry == DEAL_ENTRY_OUT_BY)
         volOut += v;
      else if(entry == DEAL_ENTRY_INOUT)
        {
         why = "position reversal (netting) before day start - not reconstructed";
         return false;
        }
     }

   double openVol = volIn - volOut;
   if(dir == 0 || openVol <= 1e-8)
      return true;   // not open at t

   double avgPrice = pxVol / volIn;

   MqlRates rates[];
   if(CopyRates(sym, PERIOD_M1, t - 1, 1, rates) != 1)
     {
      why = StringFormat("no M1 price history for %s before day start", sym);
      return false;
     }
   if(t - rates[0].time > 3 * 86400)
     {
      why = StringFormat("last M1 bar for %s before day start is too old", sym);
      return false;
     }

   double symPoint = SymbolInfoDouble(sym, SYMBOL_POINT);
   double closePx  = (dir == 1) ? rates[0].close                                // buy closes at bid
                                : rates[0].close + rates[0].spread * symPoint; // sell closes at ask

   if(!OrderCalcProfit(dir == 1 ? ORDER_TYPE_BUY : ORDER_TYPE_SELL, sym, openVol, avgPrice, closePx, floating))
     {
      why = StringFormat("OrderCalcProfit failed for %s, error %d", sym, GetLastError());
      floating = 0.0;
      return false;
     }
   return true;
  }

//--- Deal types and how they are treated:
//---   BUY / SELL deals            : trading P/L (profit + commission + swap + fee)
//---   CREDIT                      : changes ACCOUNT_CREDIT, not balance
//---   BALANCE (deposit/withdrawal): changes balance; excluded from daily P/L as a cash flow
//---   BONUS, CORRECTION           : brokers book these differently (balance or credit,
//---                                 profit or cash flow). Any such deal today makes the
//---                                 reconstruction INCOMPLETE, so entries stay blocked.
//---   CHARGE, COMMISSION*, INTEREST, TAX, DIVIDEND : balance changes counted as P/L
double ReconstructDayStartEquity(const datetime dayStart, bool &complete, string &note)
  {
   complete = true;
   note     = "";

   //--- Right after a terminal start, local history can lag the server
   if(!MQLInfoInteger(MQL_TESTER) && !TerminalInfoInteger(TERMINAL_CONNECTED))
     {
      complete = false;
      note += "terminal not connected to the trade server (history may be incomplete); ";
     }

   double balance = AccountInfoDouble(ACCOUNT_BALANCE);
   double credit  = AccountInfoDouble(ACCOUNT_CREDIT);
   double balanceChange = 0.0, creditChange = 0.0;

   ulong ids[];
   int   nIds = 0;

   if(HistorySelect(dayStart, NowServer() + 60))
     {
      int n = HistoryDealsTotal();
      for(int i = 0; i < n; i++)
        {
         ulong d = HistoryDealGetTicket(i);
         if(d == 0)
            continue;

         long type = HistoryDealGetInteger(d, DEAL_TYPE);

         if(type == DEAL_TYPE_CREDIT)
            creditChange += HistoryDealGetDouble(d, DEAL_PROFIT);
         else
           {
            if(type == DEAL_TYPE_BONUS || type == DEAL_TYPE_CORRECTION)
              {
               complete = false;
               note += StringFormat("%s deal #%I64u today (booking is broker-specific); ",
                                    (type == DEAL_TYPE_BONUS ? "bonus" : "correction"), d);
              }
            balanceChange += HistoryDealGetDouble(d, DEAL_PROFIT)
                           + HistoryDealGetDouble(d, DEAL_COMMISSION)
                           + HistoryDealGetDouble(d, DEAL_SWAP)
                           + HistoryDealGetDouble(d, DEAL_FEE);
           }

         long entry = HistoryDealGetInteger(d, DEAL_ENTRY);
         if(entry == DEAL_ENTRY_OUT || entry == DEAL_ENTRY_OUT_BY || entry == DEAL_ENTRY_INOUT)
            AddUnique(ids, nIds, (ulong)HistoryDealGetInteger(d, DEAL_POSITION_ID));
        }
     }
   else
     {
      complete = false;
      note += "deal history unavailable; ";
     }

   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong ticket = PositionGetTicket(i);
      if(ticket != 0)
         AddUnique(ids, nIds, (ulong)PositionGetInteger(POSITION_IDENTIFIER));
     }

   double floating = 0.0;
   for(int i = 0; i < nIds; i++)
     {
      double f = 0.0;
      string why = "";
      if(FloatingAtTime(ids[i], dayStart, f, why))
         floating += f;
      else
        {
         complete = false;
         note += StringFormat("position %I64u: %s; ", ids[i], why);
        }
     }

   return (balance - balanceChange) + (credit - creditChange) + floating;
  }

//--- Cash flows since the baseline moment, excluded from daily P/L:
//--- deposits/withdrawals (BALANCE), CREDIT, BONUS and CORRECTION.
void UpdateCashflow(const bool force, const datetime now)
  {
   if(now <= 0)
      return;
   if(!force && now - g_lastCashflowCheck < CASHFLOW_CHECK_SECONDS)
      return;
   g_lastCashflowCheck = now;

   if(g_baseTime <= 0 || !HistorySelect(g_baseTime, now + 60))
      return;

   //--- V3 fix: a baseline RECONSTRUCTED to midnight (method 1) excludes every deal from
   //--- midnight on, so deals AT the baseline time are cash flows. A CAPTURED equity
   //--- baseline (live capture or fallback) already contains deals up to that moment,
   //--- so only LATER deals are cash flows (prevents double-counting a same-second deposit).
   bool inclusive = (g_baseMethod == 1 || g_baseMethod == 2);   // reconstructed to midnight (complete or not)
   double c = 0.0;
   int n = HistoryDealsTotal();
   for(int i = 0; i < n; i++)
     {
      ulong d = HistoryDealGetTicket(i);
      if(d == 0)
         continue;
      datetime dt = (datetime)HistoryDealGetInteger(d, DEAL_TIME);
      if(!inclusive && dt <= g_baseTime)
         continue;
      long type = HistoryDealGetInteger(d, DEAL_TYPE);
      if(type == DEAL_TYPE_BALANCE || type == DEAL_TYPE_CREDIT ||
         type == DEAL_TYPE_BONUS   || type == DEAL_TYPE_CORRECTION)
         c += HistoryDealGetDouble(d, DEAL_PROFIT);
     }

   if(MathAbs(c - g_cashflow) > 0.005)
      Log(ROF_LOG_TRADES, StringFormat("CASH FLOW since baseline: %.2f (deposits, withdrawals, credit, bonus and corrections are excluded from daily P/L)", c));
   g_cashflow = c;
  }

double DailyLossPct()
  {
   return DailyLossPctOf(g_baseEquity, g_cashflow, AccountInfoDouble(ACCOUNT_EQUITY));
  }

//--- Called from OnInit, OnTick (TimeCurrent) and OnTimer (TimeTradeServer).
//--- The day only moves FORWARD, so the two clocks cannot flip the day back.
void RefreshDailyState(const bool onInit, const datetime now)
  {
   if(now <= 0)
      return;

   datetime today = DayStartOf(now);
   if(g_dayStart != 0 && today <= g_dayStart)
     {
      if(today == g_dayStart && !onInit)
         g_sameDaySeen = true;   // the EA is live inside the established day
      return;
     }

   //--- A live baseline is only valid if the EA was running before the day changed.
   //--- At start-up, or when the first event after start-up is already on a new day
   //--- (e.g. TimeCurrent() was stale at OnInit), the baseline is loaded or rebuilt.
   bool startup = (onInit || g_dayStart == 0 || !g_sameDaySeen);

   double equity = AccountInfoDouble(ACCOUNT_EQUITY);

   if(!onInit && g_dayStart != 0 && g_baseEquity > 0.0)
     {
      Log(ROF_LOG_TRADES, StringFormat("DAY END %s | baseline=%.2f cash flow=%.2f end equity=%.2f | daily P/L=%.2f%% | limit hit=%s",
                                       TimeToString(g_dayStart, TIME_DATE), g_baseEquity, g_cashflow,
                                       equity, -DailyLossPct(), YN(g_dailyLimitHit)));
      ReportDayEnd(g_dayStart, g_baseEquity, g_cashflow, equity, g_dailyLimitHit, g_baseMethod);
      GenerateReports();
     }

   g_dayStart = today;
   g_cashflow = 0.0;
   g_baseNote = "";
   if(!onInit && g_deferStart != 0)
     {
      g_deferStart = 0;   // a new server day starts with no deferral
      SaveDeferState();
     }

   if(startup && LoadDailyState(today))
     {
      g_sameDaySeen = !onInit;
      UpdateCashflow(true, now);
      Log(ROF_LOG_TRADES, StringFormat("DAY BASELINE %s reloaded after restart: %.2f (method: %s, baseline time %s) | limit hit=%s",
                                       TimeToString(today, TIME_DATE), g_baseEquity, BaseMethodName(),
                                       TimeToString(g_baseTime, TIME_DATE | TIME_SECONDS), YN(g_dailyLimitHit)));
      if(!BaselineReliable())
        {
         g_baseNote = "saved baseline was unreliable";
         if(g_dailyLimitHit)
           {
            //--- V3 rev3 (H2): a latch saved on an unreliable baseline is not trusted.
            //--- It is re-evaluated as soon as a reliable baseline exists.
            g_dailyLimitHit = false;
            Log(ROF_LOG_TRADES, "DAILY LIMIT LATCH saved on an UNRELIABLE baseline discarded - it will be re-evaluated against a reliable baseline (entries stay blocked until then)");
            SaveDailyState();
           }
        }
      return;
     }

   g_dailyLimitHit = false;

   if(startup)
     {
      bool   complete = true;
      string note     = "";
      g_baseEquity = ReconstructDayStartEquity(today, complete, note);
      g_baseTime   = today;
      g_baseMethod = complete ? 1 : 2;
      if(g_baseEquity <= 0.0)
        {
         g_baseEquity = equity;
         g_baseTime   = now;   // V3 fix: equity NOW already contains today's deposits - only later cash flows may be added
         g_baseMethod = 3;     // captured fallback: unreliable, exclusive cash-flow rule
         note += "reconstruction gave a non-positive value; current equity used for protection only; ";
        }
      g_baseNote = note;
      Log(ROF_LOG_TRADES, StringFormat("DAY BASELINE %s reconstructed: %.2f (current equity %.2f) | %s%s",
                                       TimeToString(today, TIME_DATE), g_baseEquity, equity, BaseMethodName(),
                                       (note == "" ? "" : " | " + note)));
      if(!BaselineReliable())
         Log(ROF_LOG_TRADES, StringFormat("FAIL-CLOSED: no new entries until the baseline is reliable (reconstruction retried every %d s; a live baseline is captured at the next server day)",
                                          BASELINE_RETRY_SECONDS));
     }
   else
     {
      g_baseEquity = equity;
      g_baseTime   = now;
      g_baseMethod = 0;
      Log(ROF_LOG_TRADES, StringFormat("DAY START %s | baseline equity=%.2f (captured %s) | loss limit=%.2f (%.2f%%)",
                                       TimeToString(today, TIME_DATE), g_baseEquity,
                                       TimeToString(now, TIME_DATE | TIME_SECONDS),
                                       g_baseEquity * InpDailyLossLimitPct / 100.0, InpDailyLossLimitPct));
     }

   g_sameDaySeen = !onInit;
   UpdateCashflow(true, now);
   SaveDailyState();
  }

//--- Retry an incomplete reconstruction (e.g. price history still downloading)
void RetryBaselineIfNeeded(const datetime now)
  {
   if(BaselineReliable() || g_dayStart == 0 || now <= 0)
      return;
   if(g_lastBaselineRetry != 0 && now - g_lastBaselineRetry < BASELINE_RETRY_SECONDS)
      return;
   g_lastBaselineRetry = now;

   bool   complete = true;
   string note     = "";
   double base     = ReconstructDayStartEquity(g_dayStart, complete, note);

   if(complete && base > 0.0)
     {
      g_baseEquity = base;
      g_baseTime   = g_dayStart;
      g_baseMethod = 1;
      g_baseNote   = "";
      g_cashflow   = 0.0;
      UpdateCashflow(true, now);
      SaveDailyState();
      Log(ROF_LOG_TRADES, StringFormat("DAY BASELINE now reliable: %.2f (reconstruction complete) | recalculated daily loss = %.2f%% (limit %.2f%%) | cash flow %.2f",
                                       base, DailyLossPct(), InpDailyLossLimitPct, g_cashflow));
      //--- V3 rev3 (H2): enforce immediately if the limit is genuinely breached
      CheckDailyLossProtection();
     }
   else
     {
      if(note == "" && base <= 0.0)
         note = "reconstruction gave a non-positive value (e.g. account funded today)";
      g_baseNote = note;
      Log(ROF_LOG_SIGNALS, "DAY BASELINE still incomplete: " + note);
     }
  }

bool BaselineReliable() { return (g_baseMethod == 0 || g_baseMethod == 1); }

double CurrentSpreadPoints()
  {
   MqlTick tk;
   double pt = SymbolInfoDouble(_Symbol, SYMBOL_POINT);
   if(!SymbolInfoTick(_Symbol, tk) || tk.ask <= 0.0 || tk.bid <= 0.0 || pt <= 0.0)
      return -1.0;
   return (tk.ask - tk.bid) / pt;
  }

//--- called on every tick: remembers when the market reopened after a break
void TrackMarketReopen(const datetime tickTime)
  {
   if(g_lastTickSeen != 0 && tickTime - g_lastTickSeen >= REOPEN_GAP_SEC)
     {
      g_reopenAt = tickTime;
      Log(ROF_LOG_SIGNALS, StringFormat("MARKET REOPEN detected at %s after %I64d min without ticks | spread %.0f pts",
                                        TimeToString(tickTime, TIME_DATE | TIME_SECONDS), (long)(tickTime - g_lastTickSeen) / 60,
                                        CurrentSpreadPoints()));
     }
   g_lastTickSeen = tickTime;
  }

void SaveDeferState()
  {
   if(g_deferStart > 0) GlobalVariableSet(GVName("DEFER"), (double)g_deferStart);
   else                 GlobalVariableDel(GVName("DEFER"));
   GlobalVariablesFlush();
  }

void LoadDeferState()
  {
   g_deferStart = 0;
   if(!GlobalVariableCheck(GVName("DEFER")))
      return;
   datetime t = (datetime)(long)GlobalVariableGet(GVName("DEFER"));
   //--- only valid for the current server day and only while the limit is latched
   if(t > 0 && DayStartOf(t) == g_dayStart && g_dailyLimitHit)
     {
      g_deferStart = t;
      Log(ROF_LOG_TRADES, StringFormat("DAILY LIMIT CLOSE DEFERRAL restored after restart (deferred since %s) - the maximum delay still counts from then",
                                       TimeToString(t, TIME_DATE | TIME_SECONDS)));
     }
   else
      GlobalVariableDel(GVName("DEFER"));
  }

//+------------------------------------------------------------------+
//| DAILY LOSS PROTECTION                                            |
//| H2 (rev3): while the day baseline is UNRELIABLE (method 2 or 3)   |
//|   the limit is neither latched nor enforced by closing - new      |
//|   entries are blocked by EntryGuards and open positions keep      |
//|   their stop loss. When a reliable baseline arrives the loss is   |
//|   recalculated and enforced at once (RetryBaselineIfNeeded).      |
//| H1 (rev3): once latched (never delayed), the FORCED CLOSE may be  |
//|   deferred only if the spread is abnormal within the reopen       |
//|   window after a market break, for at most InpMaxCloseDelaySec,   |
//|   and never beyond the emergency backstop loss. Actual account    |
//|   equity is always used; nothing is normalised.                  |
//+------------------------------------------------------------------+
void CheckDailyLossProtection()
  {
   if(g_baseEquity <= 0.0)
      return;

   datetime now     = (datetime)MathMax((long)TimeCurrent(), (long)TimeTradeServer());
   double   lossPct = DailyLossPct();

   //--- Cash flows are cached for 60 s. A withdrawal or credit removal lowers equity
   //--- at once, so refresh them before deciding that the limit has been hit.
   if(!g_dailyLimitHit && lossPct >= InpDailyLossLimitPct)
     {
      UpdateCashflow(true, now);
      lossPct = DailyLossPct();
     }

   int act = DailyLimitActionOf(BaselineReliable(), g_dailyLimitHit, lossPct, InpDailyLossLimitPct);
   if(act == DL_SUSPENDED)
     {
      if(g_lastSuspendLog == 0 || now - g_lastSuspendLog >= 300)
        {
         Log(ROF_LOG_TRADES, StringFormat("DAILY LIMIT CHECK SUSPENDED: loss vs UNRELIABLE baseline = %.2f%% (limit %.2f%%) - not latched; new entries are blocked until the baseline is reliable; open positions keep their stop loss | %s",
                                          lossPct, InpDailyLossLimitPct, g_baseNote));
         g_lastSuspendLog = now;
        }
      return;
     }
   if(act == DL_LATCH)
     {
      g_dailyLimitHit = true;   // latched until the next server day, persisted across restarts
      SaveDailyState();
      Log(ROF_LOG_TRADES, StringFormat("DAILY LOSS LIMIT HIT | loss=%.2f%% (limit %.2f%%) | baseline=%.2f (%s) cash flow=%.2f equity=%.2f | spread %.0f pts | no new entries until next server day",
                                       lossPct, InpDailyLossLimitPct, g_baseEquity, BaseMethodName(), g_cashflow,
                                       AccountInfoDouble(ACCOUNT_EQUITY), CurrentSpreadPoints()));
      ReportDecision("DAILY_LIMIT", 0, g_regime, "limit latched", StringFormat("loss %.3f%% limit %.2f%% spread %.0f pts", lossPct, InpDailyLossLimitPct, CurrentSpreadPoints()));
     }

   int eaPos = EAPositionCount();
   if(!g_dailyLimitHit || eaPos == 0)
     {
      if(g_deferStart != 0 && eaPos == 0)
        {
         Log(ROF_LOG_TRADES, StringFormat("DAILY LIMIT CLOSE COMPLETE: no EA position remains (deferred %I64d s; trigger loss %.2f%%, trigger spread %.0f pts; loss now %.2f%%)",
                                          (long)(now - g_deferStart), g_deferTriggerLoss, g_deferTriggerSprd, lossPct));
         g_deferStart = 0;
         SaveDeferState();
        }
      return;
     }
   if(!InpCloseOnDailyLimit)
      return;

   double spread     = CurrentSpreadPoints();
   bool   abnormal   = (spread < 0.0 || spread > InpReopenSpreadPoints);
   bool   inReopen   = (g_reopenAt > 0 && now - g_reopenAt <= InpReopenWindowMin * 60);
   string why        = "";
   int    fc         = ForcedCloseDecisionOf(abnormal, inReopen, g_deferStart, now, InpMaxCloseDelaySec,
                                             lossPct, InpBackstopLossPct, why);
   if(fc == FC_DEFER)
     {
      if(g_deferStart == 0)
        {
         g_deferStart       = now;
         g_deferTriggerLoss = lossPct;
         g_deferTriggerSprd = spread;
         SaveDeferState();
         Log(ROF_LOG_TRADES, StringFormat("DAILY LIMIT CLOSE DEFERRED: loss %.2f%% (limit %.2f%%) | spread %.0f pts > abnormal threshold %d within %d min of the market reopen | close when spread <= %d pts, after at most %d s, or at once if loss >= backstop %.2f%% | entries stay blocked",
                                          lossPct, InpDailyLossLimitPct, spread, InpReopenSpreadPoints, InpReopenWindowMin,
                                          InpReopenSpreadPoints, InpMaxCloseDelaySec, InpBackstopLossPct));
         ReportDecision("DAILY_LIMIT", 0, g_regime, "forced close deferred (abnormal reopen spread)",
                        StringFormat("loss %.3f%% spread %.0f pts max delay %d s backstop %.2f%%", lossPct, spread, InpMaxCloseDelaySec, InpBackstopLossPct));
        }
      else if(now - g_lastDeferLog >= 30)
        {
         Log(ROF_LOG_TRADES, StringFormat("DAILY LIMIT CLOSE still deferred %I64d/%d s | spread %.0f pts | loss %.2f%% (backstop %.2f%%)",
                                          (long)(now - g_deferStart), InpMaxCloseDelaySec, spread, lossPct, InpBackstopLossPct));
         g_lastDeferLog = now;
        }
      return;
     }

   //--- FC_CLOSE
   static datetime lastCloseLog = 0;
   if(now - lastCloseLog >= 30)
     {
      Log(ROF_LOG_TRADES, StringFormat("DAILY LIMIT FORCED CLOSE: %s | loss %.2f%% (limit %.2f%%) | spread %.0f pts | deferred %I64d s%s",
                                       why, lossPct, InpDailyLossLimitPct, spread, (long)(g_deferStart > 0 ? now - g_deferStart : 0),
                                       (g_deferStart > 0 ? StringFormat(" (trigger loss %.2f%%, trigger spread %.0f pts)", g_deferTriggerLoss, g_deferTriggerSprd) : "")));
      ReportDecision("DAILY_LIMIT", 0, g_regime, "forced close", StringFormat("%s; loss %.3f%% spread %.0f pts deferred %I64d s",
                     why, lossPct, spread, (long)(g_deferStart > 0 ? now - g_deferStart : 0)));
      lastCloseLog = now;
     }
   CloseEAPositions("daily loss limit breached: " + why);
  }

//+------------------------------------------------------------------+
//| WEEKEND PROTECTION                                               |
//+------------------------------------------------------------------+
void ComputeFridayCloseTime()
  {
   int configured = InpFridayCloseHour * 60 + InpFridayCloseMinute;

   g_fridaySessionEndMin = -1;
   datetime from, to;
   for(uint i = 0; i < 10; i++)
     {
      if(!SymbolInfoSessionTrade(_Symbol, FRIDAY, i, from, to))
         break;
      int endMin = (int)((long)to / 60);
      if(endMin > g_fridaySessionEndMin)
         g_fridaySessionEndMin = endMin;
     }

   g_fridayCloseMin = configured;
   if(g_fridaySessionEndMin > 0 && g_fridaySessionEndMin < 24 * 60)
      g_fridayCloseMin = (int)MathMin(configured, g_fridaySessionEndMin - InpFridaySessionBufferMin);

   if(g_fridayCloseMin < 0)
      g_fridayCloseMin = 0;
  }

int FridayEntryCutoffMin()
  {
   if(!InpFridayProtection)
      return 24 * 60;
   return (int)MathMax(0, MathMin(InpFridayLastEntryHour * 60, g_fridayCloseMin - 60));
  }

string MinToText(const int m)
  {
   if(m < 0) return "n/a";
   return StringFormat("%02d:%02d", m / 60, m % 60);
  }

void WeekendProtection(const datetime now)
  {
   if(!InpFridayProtection || now <= 0)
      return;

   MqlDateTime t;
   TimeToStruct(now, t);
   int mins  = t.hour * 60 + t.min;
   int eaPos = EAPositionCount();

   if(t.day_of_week == 5)
     {
      if(eaPos == 0)
        {
         if(mins >= g_fridayCloseMin)
            CancelEAEntryOrders("Friday weekend protection");
         if(g_weekendCloseActive)
           {
            Log(ROF_LOG_TRADES, "WEEKEND PROTECTION: all EA positions are closed before the weekend");
            g_weekendCloseActive = false;
           }
        }
      else
        {
         datetime lastTick = (datetime)SymbolInfoInteger(_Symbol, SYMBOL_TIME);
         long     tickAge  = (lastTick > 0) ? (long)(now - lastTick) : 0;
         bool     timeReached = (mins >= g_fridayCloseMin);
         bool     stale       = (mins >= FridayEntryCutoffMin() && tickAge >= (long)InpFridayStaleTickMin * 60);

         if(timeReached || stale)
           {
            if(!g_weekendCloseActive)
              {
               g_weekendCloseActive = true;
               Log(ROF_LOG_TRADES, StringFormat("WEEKEND PROTECTION started: %s | server time %s | last tick %s (%I64d s ago) | EA positions=%d",
                                                (timeReached ? "Friday close time reached" : "no recent ticks - market may be closing early"),
                                                TimeToString(now, TIME_DATE | TIME_SECONDS),
                                                TimeToString(lastTick, TIME_DATE | TIME_SECONDS),
                                                tickAge, eaPos));
              }
            CloseEAPositions(timeReached ? "Friday weekend protection" : "Friday weekend protection (stale ticks)");
           }
        }
     }
   else if(t.day_of_week == 6 || t.day_of_week == 0)
     {
      if(eaPos > 0 && !g_weekendHeldLogged)
        {
         g_weekendHeldLogged = true;
         LogHeldPositions("CRITICAL: EA position(s) remain OPEN over the weekend. The stop loss will execute at the first available price after the market reopens; the loss can exceed the planned risk.");
        }
     }
   else
     {
      // Monday-Thursday. Catch weekend holds even if no timer event ran on Saturday/Sunday.
      if(!g_weekendHeldLogged && eaPos > 0 &&
         (g_lastSeenDow == 5 || g_lastSeenDow == 6 || g_lastSeenDow == 0) && t.day_of_week == 1)
        {
         g_weekendHeldLogged = true;
         LogHeldPositions("CRITICAL: EA position(s) were held over the weekend.");
        }

      if(g_weekendHeldLogged)
        {
         LogHeldPositions(eaPos > 0 ? "WEEK START: position(s) held over the weekend are still open (state below)"
                                    : "WEEK START: position(s) held over the weekend are now closed (see CLOSED log lines)");
         g_weekendHeldLogged = false;
        }
      g_weekendCloseActive = false;
     }

   g_lastSeenDow = t.day_of_week;
  }

//+------------------------------------------------------------------+
//| HISTORY / WARM-UP                                                |
//+------------------------------------------------------------------+
bool HistoryReady(string &why)
  {
   int needSig = InpSlowEMA * EMA_WARMUP_FACTOR + InpDonchianBars + 5;
   int sig = Bars(_Symbol, InpSignalTF);
   int h1  = Bars(_Symbol, PERIOD_H1);
   int m5  = Bars(_Symbol, PERIOD_M5);

   if(sig < needSig) { why = StringFormat("%s bars %d < %d needed for EMA%d warm-up", EnumToString(InpSignalTF), sig, needSig, InpSlowEMA); return false; }
   if(h1 < 300)      { why = StringFormat("H1 bars %d < 300 needed (regime label)", h1); return false; }
   if(m5 < 50)       { why = StringFormat("M5 bars %d < 50 needed", m5); return false; }
   int m1 = Bars(_Symbol, PERIOD_M1);
   int needM1 = (InpDonchianBars + 2) * PeriodSeconds(InpSignalTF) / 60 + 600;   // data-integrity check uses M1
   if(m1 < needM1)   { why = StringFormat("M1 bars %d < %d needed (data-integrity check)", m1, needM1); return false; }

   if(BarsCalculated(hSigFast) <= 0 || BarsCalculated(hSigSlow) <= 0 || BarsCalculated(hSigATR) <= 0 ||
      BarsCalculated(hH1ADX) <= 0 || BarsCalculated(hH1ATR) <= 0)
     {
      why = "indicators not calculated yet";
      return false;
     }
   return true;
  }

//+------------------------------------------------------------------+
//| MARKET REGIME (completed bars) - used for reporting / diagnostics|
//|   STRONG_BULL : sig EMA fast > slow, sig close > fast, H1 ADX>=20 |
//|   STRONG_BEAR : mirror                                           |
//|   RANGE       : H1 ADX < 18                                      |
//|   HIGH_VOL    : H1 ATR > 2 x its 100-bar average (overrides)     |
//|   UNCLEAR     : anything else                                    |
//| Research: entries were profitable mainly in STRONG_BULL; the     |
//| regime is recorded for every decision so this can be monitored.  |
//+------------------------------------------------------------------+
int ClassifyRegime(string &detail)
  {
   double eF, eS, adx, atrNow;
   if(!ReadBuf(hSigFast, 1, eF) || !ReadBuf(hSigSlow, 1, eS) ||
      !ReadBuf(hH1ADX, 1, adx) || !ReadBuf(hH1ATR, 1, atrNow))
     {
      detail = "regime data unavailable";
      return RG_UNCLEAR;
     }
   double c1 = iClose(_Symbol, InpSignalTF, 1);

   double atrHist[];
   double atrAvg = 0.0;
   if(CopyBuffer(hH1ATR, 0, 1, 100, atrHist) == 100)
     {
      for(int i = 0; i < 100; i++)
         atrAvg += atrHist[i];
      atrAvg /= 100.0;
     }

   int rg = RG_UNCLEAR;
   if(eF > eS && c1 > eF && adx >= 20.0)      rg = RG_STRONG_BULL;
   else if(eF < eS && c1 < eF && adx >= 20.0) rg = RG_STRONG_BEAR;
   else if(adx < 18.0)                         rg = RG_RANGE;
   if(atrAvg > 0.0 && atrNow > 2.0 * atrAvg)   rg = RG_HIGH_VOL;

   detail = StringFormat("%s close=%s EMA%d=%s EMA%d=%s | H1 ADX=%.1f ATR=%s (100-bar avg %s)",
                         EnumToString(InpSignalTF), Px(c1), InpFastEMA, Px(eF), InpSlowEMA, Px(eS),
                         adx, Px(atrNow), Px(atrAvg));
   return rg;
  }

void TrackRegime(const int regime, const string detail)
  {
   datetime sigBar = iTime(_Symbol, InpSignalTF, 0);
   if(sigBar != 0 && sigBar != g_lastH1Bar)
     {
      g_lastH1Bar = sigBar;
      if(regime >= 0 && regime < RG_COUNT)
         g_regBars[regime]++;
     }
   if(!g_regimeKnown || regime != g_regime)
     {
      Log(ROF_LOG_SIGNALS, StringFormat("REGIME %s -> %s | %s",
                                        (g_regimeKnown ? RegimeName(g_regime) : "START"),
                                        RegimeName(regime), detail));
      g_regime      = regime;
      g_regimeKnown = true;
     }
  }

//+------------------------------------------------------------------+
//| ENTRY SIGNAL: completed signal-TF bar closes beyond the Donchian  |
//| channel of the previous N completed bars, in the direction of the |
//| EMA trend filter. Returns 1 buy, -1 sell, 0 none.                 |
//| Valid only during the first InpEntryWindowMin minutes of the      |
//| following bar (research entered at the first M5 bar).             |
//+------------------------------------------------------------------+
int CheckSignal(double &atr, datetime &setupTime, string &detail)
  {
   atr       = 0.0;
   setupTime = 0;

   datetime t0 = iTime(_Symbol, InpSignalTF, 0);
   datetime t1 = iTime(_Symbol, InpSignalTF, 1);
   if(t0 == 0 || t1 == 0)
     {
      detail = "signal bars unavailable";
      return 0;
     }
   if(TimeCurrent() - t0 > InpEntryWindowMin * 60)
     {
      detail = StringFormat("outside the %d-minute entry window after the %s close at %s",
                            InpEntryWindowMin, EnumToString(InpSignalTF), TimeToString(t0, TIME_DATE | TIME_MINUTES));
      return 0;
     }

   double eF, eS;
   if(!ReadBuf(hSigFast, 1, eF) || !ReadBuf(hSigSlow, 1, eS) || !ReadBuf(hSigATR, 1, atr) || atr <= 0.0)
     {
      detail = "signal indicator data unavailable";
      return 0;
     }

   double c1 = iClose(_Symbol, InpSignalTF, 1);
   int    hiIdx = iHighest(_Symbol, InpSignalTF, MODE_HIGH, InpDonchianBars, 2);
   int    loIdx = iLowest(_Symbol, InpSignalTF, MODE_LOW, InpDonchianBars, 2);
   if(c1 <= 0.0 || hiIdx < 0 || loIdx < 0)
     {
      detail = "signal price data unavailable";
      return 0;
     }
   double hh = iHigh(_Symbol, InpSignalTF, hiIdx);
   double ll = iLow(_Symbol, InpSignalTF, loIdx);
   setupTime = t1;

   int dir = 0;
   if(c1 > hh && eF > eS) dir = 1;
   else if(c1 < ll && eF < eS) dir = -1;

   detail = StringFormat("%s bar %s close=%s | channel(%d) high=%s low=%s | EMA%d=%s EMA%d=%s trend=%s | ATR=%s",
                         EnumToString(InpSignalTF), TimeToString(t1, TIME_DATE | TIME_MINUTES), Px(c1),
                         InpDonchianBars, Px(hh), Px(ll), InpFastEMA, Px(eF), InpSlowEMA, Px(eS),
                         (eF > eS ? "up" : (eF < eS ? "down" : "flat")), Px(atr));

   //--- data integrity is checked only for a would-be signal (cost), once per signal bar
   if(dir != 0)
     {
      string why;
      if(!SignalDataIntegrity(t1, why))
        {
         static datetime reportedBad = 0;
         if(reportedBad != t1)
           {
            reportedBad = t1;
            Log(ROF_LOG_SIGNALS, StringFormat("SIGNAL %s SUPPRESSED - data integrity: %s | %s", DirName(dir), why, detail));
            ReportDecision("REJECT", dir, g_regime, "data integrity", why);
           }
         detail = "data integrity: " + why;
         return 0;
        }
     }
   return dir;
  }

//+------------------------------------------------------------------+
//| SIGNAL DATA INTEGRITY (V3 rev3 - fix M1)                         |
//| rev2 compared the M5 bar COUNT with an 8-week median. That        |
//| rejected legitimate bars in US/EU DST-mismatch weeks (the daily   |
//| break moves by one hour) and in thin markets (MT5 builds no bar   |
//| for a minute without ticks). rev3 instead looks for GAPS in the   |
//| 1-minute history and classifies each one:                        |
//|  * EXPLAINED (normal market closure): only the time covered by   |
//|    the broker's non-session intervals (SymbolInfoSessionTrade,    |
//|    weekly template) widened by 60 min on each side for the DST    |
//|    shift of the daily break (rev3.1: crossing midnight no longer  |
//|    explains anything);                                            |
//|  * UNEXPLAINED (missing data): in-session time of a gap totalling |
//|    >= InpMaxDataGapMin minutes; every bar it overlaps is flagged. |
//|  The weekly template has NO date-specific holidays: holiday early |
//|  closes / pauses are therefore treated as missing data and the    |
//|  signal is rejected (fail-safe). No published schedule = reject.  |
//| In addition the signal-TF bar's OHLC must equal the aggregate of |
//| its M1 bars (detects partly synchronised / corrupted history),   |
//| and every OHLC must be valid. Missing M1 history = reject.       |
//+------------------------------------------------------------------+
//--- Rev3.1: a gap is explained ONLY by the broker's session schedule (non-session time),
//--- widened by DST_BREAK_TOLERANCE_SEC on each side because the weekly template is fixed in
//--- server time while the real daily break moves by one hour with US/EU daylight saving
//--- (verified on MetaQuotes-Demo: template break 23:00-24:00, real break 00:00-01:00 in most
//--- weeks and 23:00-00:00 in the DST-mismatch weeks). Crossing midnight explains nothing.
#define DST_BREAK_TOLERANCE_SEC 3600

//--- Merge intervals after widening each by tol seconds on both sides (pure; arrays sorted by start)
int WidenAndMerge(const datetime &inF[], const datetime &inT[], const int n, const int tol,
                  datetime &outF[], datetime &outT[])
  {
   ArrayResize(outF, 0);
   ArrayResize(outT, 0);
   int m = 0;
   for(int i = 0; i < n; i++)
     {
      datetime a = inF[i] - tol, b = inT[i] + tol;
      if(m > 0 && a <= outT[m - 1])
        {
         if(b > outT[m - 1]) outT[m - 1] = b;
         continue;
        }
      ArrayResize(outF, m + 1); ArrayResize(outT, m + 1);
      outF[m] = a; outT[m] = b; m++;
     }
   return m;
  }

//--- In-session (uncovered) seconds of [gs, ge) given merged closure intervals; also reports
//--- whether any uncovered part overlaps [barStart, barEnd). Pure function.
int UncoveredSec(const datetime gs, const datetime ge, const datetime &offF[], const datetime &offT[], const int nOff,
                 const datetime barStart, const datetime barEnd, bool &overlapsBar)
  {
   overlapsBar = false;
   int total = 0;
   datetime cur = gs;
   for(int k = 0; k <= nOff && cur < ge; k++)
     {
      datetime segEnd = (k < nOff) ? (datetime)MathMin((long)offF[k], (long)ge) : ge;
      if(segEnd > cur)
        {
         total += (int)(segEnd - cur);                         // uncovered = in-session time
         if(cur < barEnd && segEnd > barStart)
            overlapsBar = true;
        }
      if(k < nOff)
         cur = (datetime)MathMax((long)cur, (long)offT[k]);
     }
   return total;
  }

//--- Largest UNEXPLAINED gap (its in-session seconds) whose in-session part overlaps the bar.
//--- times[]: ascending open times of bars of length barSec (sentinels allowed).
//--- offF/offT: merged, widened broker closure intervals. Pure function.
int LongestUnexplainedGapSec(const datetime &times[], const int n, const int barSec,
                             const datetime barStart, const datetime barEnd,
                             const datetime &offF[], const datetime &offT[], const int nOff)
  {
   int longest = 0;
   for(int i = 1; i < n; i++)
     {
      datetime gs = times[i - 1] + barSec;
      datetime ge = times[i];
      if(ge <= gs)
         continue;
      bool overlaps = false;
      int  inSession = UncoveredSec(gs, ge, offF, offT, nOff, barStart, barEnd, overlaps);
      if(overlaps)
         longest = MathMax(longest, inSession);
     }
   return longest;
  }

//--- Raw broker non-session intervals (weekly template, server time) for the days in [from, to].
//--- Returns -1 if the broker publishes no trading session at all (cannot verify -> fail safe).
int BrokerOffSessions(const datetime from, const datetime to, datetime &offFrom[], datetime &offTo[])
  {
   ArrayResize(offFrom, 0);
   ArrayResize(offTo, 0);
   int  n = 0;
   bool anySession = false;
   for(datetime d = DayStartOf(from); d <= to; d += 86400)
     {
      MqlDateTime st;
      TimeToStruct(d, st);
      datetime cursor = d;
      datetime sFrom, sTo;
      for(uint i = 0; i < 10; i++)
        {
         if(!SymbolInfoSessionTrade(_Symbol, (ENUM_DAY_OF_WEEK)st.day_of_week, i, sFrom, sTo))
            break;
         if((long)sTo <= (long)sFrom)
            continue;                                         // zero-length session (e.g. SAT 00:00-00:00)
         anySession = true;
         datetime a = d + (datetime)((long)sFrom % 86400);
         datetime b = d + (datetime)MathMin((long)sTo, 86400);
         if(a > cursor)
           {
            ArrayResize(offFrom, n + 1); ArrayResize(offTo, n + 1);
            offFrom[n] = cursor; offTo[n] = a; n++;
           }
         cursor = MathMax(cursor, b);
        }
      if(cursor < d + 86400)
        {
         ArrayResize(offFrom, n + 1); ArrayResize(offTo, n + 1);
         offFrom[n] = cursor; offTo[n] = d + 86400; n++;
        }
     }
   return anySession ? n : -1;
  }

//--- Check one signal-TF bar. Returns "" if clean, otherwise the problem.
string BarDataProblem(const int shift)
  {
   int      sec = PeriodSeconds(InpSignalTF);
   datetime bt  = iTime(_Symbol, InpSignalTF, shift);
   double o = iOpen(_Symbol, InpSignalTF, shift), h = iHigh(_Symbol, InpSignalTF, shift);
   double l = iLow(_Symbol, InpSignalTF, shift),  c = iClose(_Symbol, InpSignalTF, shift);
   string tag = TimeToString(bt, TIME_DATE | TIME_MINUTES);
   if(bt == 0 || !ValidOHLC(o, h, l, c))
      return StringFormat("invalid OHLC on bar %s (O=%s H=%s L=%s C=%s)", tag, Px(o), Px(h), Px(l), Px(c));

   datetime wFrom = bt - 2 * 3600;
   datetime wTo   = (datetime)MathMin((long)(bt + sec + 2 * 3600), (long)TimeCurrent());
   MqlRates r[];
   int n = CopyRates(_Symbol, PERIOD_M1, wFrom, wTo, r);
   if(n <= 0)
      return StringFormat("bar %s: no M1 history to verify it (error %d)", tag, GetLastError());

   //--- times with sentinels at both window edges (detect leading / trailing gaps)
   datetime tt[];
   ArrayResize(tt, n + 2);
   tt[0] = wFrom - 60;
   for(int i = 0; i < n; i++)
      tt[i + 1] = r[i].time;
   tt[n + 1] = wTo;
   datetime rawF[], rawT[], offF[], offT[];
   int nRaw = BrokerOffSessions(wFrom - 86400, wTo + 86400, rawF, rawT);
   if(nRaw < 0)
      return StringFormat("bar %s: broker publishes no trading-session schedule - data completeness cannot be verified", tag);
   int nOff = WidenAndMerge(rawF, rawT, nRaw, DST_BREAK_TOLERANCE_SEC, offF, offT);
   int gap = LongestUnexplainedGapSec(tt, n + 2, 60, bt, bt + sec, offF, offT, nOff);
   if(gap >= InpMaxDataGapMin * 60)
      return StringFormat("bar %s: unexplained data gap of %d min inside a trading session", tag, gap / 60);

   //--- OHLC of the signal-TF bar must equal the aggregate of its M1 bars
   double ao = 0, ah = 0, al = 0, ac = 0;
   bool   any = false;
   for(int i = 0; i < n; i++)
     {
      if(r[i].time < bt || r[i].time >= bt + sec)
         continue;
      if(!any) { ao = r[i].open; ah = r[i].high; al = r[i].low; any = true; }
      ah = MathMax(ah, r[i].high);
      al = MathMin(al, r[i].low);
      ac = r[i].close;
     }
   double tol = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE) * 0.5 + 1e-9;
   if(!any)
      return StringFormat("bar %s: no M1 bars inside it", tag);
   if(MathAbs(ao - o) > tol || MathAbs(ah - h) > tol || MathAbs(al - l) > tol || MathAbs(ac - c) > tol)
      return StringFormat("bar %s: OHLC %s/%s/%s/%s does not match its M1 bars %s/%s/%s/%s (history not synchronised or corrupted)",
                          tag, Px(o), Px(h), Px(l), Px(c), Px(ao), Px(ah), Px(al), Px(ac));
   return "";
  }

//--- Signal bar must be clean; at most InpMaxIncompleteWindowBars channel bars may have a
//--- data problem. Result cached per signal bar.
bool SignalDataIntegrity(const datetime t1, string &why)
  {
   static datetime cacheT = 0;
   static bool     cacheOk = false;
   static string   cacheWhy = "";
   if(t1 == cacheT)
     {
      why = cacheWhy;
      return cacheOk;
     }
   why = BarDataProblem(1);
   bool ok = (why == "");
   if(ok)
     {
      int bad = 0;
      string first = "";
      for(int shift = 2; shift <= InpDonchianBars + 1; shift++)
        {
         string p = BarDataProblem(shift);
         if(p == "")
            continue;
         if(StringFind(p, "invalid OHLC") >= 0)      // corrupted data is never tolerated
           { ok = false; why = "channel " + p; break; }
         bad++;
         if(first == "") first = p;
        }
      if(ok && bad > InpMaxIncompleteWindowBars)
        {
         ok = false;
         why = StringFormat("%d channel bars with data problems (max %d), e.g. %s", bad, InpMaxIncompleteWindowBars, first);
        }
     }
   else
      why = "signal " + why;
   cacheT = t1;
   cacheOk = ok;
   cacheWhy = why;
   return ok;
  }

//+------------------------------------------------------------------+
//| NEWS FILTER (MT5 economic calendar)                               |
//| The calendar is VERIFIED only when:                               |
//|   * CalendarValueHistory succeeds for every listed currency, and  |
//|   * each currency has at least one event (any importance) in the  |
//|     past NEWS_SANITY_DAYS days (an empty / unsynchronised calendar|
//|     is not accepted as "no news"), and                            |
//|   * the last successful refresh is not older than 2 x refresh.    |
//| Not verified + InpBlockIfCalendarDown = true (DEFAULT): no new    |
//| entries. The Strategy Tester has no calendar, so with the news    |
//| filter enabled the tester blocks all entries; backtests must set  |
//| InpUseNewsFilter = false and are then reported as having NO news  |
//| protection. Event times are server time; HIGH importance only.    |
//+------------------------------------------------------------------+
datetime g_newsLastOk = 0;
string   g_newsWhy    = "not checked yet";

void RefreshNews()
  {
   if(!InpUseNewsFilter)
      return;
   if(MQLInfoInteger(MQL_TESTER))
     {
      g_newsAvailable = false;
      g_newsWhy = "economic calendar is not available in the Strategy Tester";
      if(!g_newsStateLogged)
        {
         Log(ROF_LOG_TRADES, StringFormat("NEWS FILTER NOT VERIFIED: %s - %s", g_newsWhy,
                                          (InpBlockIfCalendarDown ? "ALL ENTRIES BLOCKED (set InpUseNewsFilter=false for backtests; results then have NO news protection)"
                                                                  : "entries allowed WITHOUT news protection")));
         g_newsStateLogged = true;
        }
      return;
     }
   datetime now = TimeTradeServer();
   if(g_newsLastRefresh != 0 && now - g_newsLastRefresh < NEWS_REFRESH_SECONDS)
     {
      //--- stale cache check: a successful refresh must be recent
      if(g_newsAvailable && now - g_newsLastOk > 2 * NEWS_REFRESH_SECONDS)
        {
         g_newsAvailable = false;
         g_newsWhy = "calendar data is stale (no successful refresh recently)";
        }
      return;
     }
   g_newsLastRefresh = now;

   ArrayResize(g_newsTimes, 0);
   ArrayResize(g_newsNames, 0);
   string ccys[];
   int nc = StringSplit(InpNewsCurrencies, ',', ccys);
   bool   allOk  = (nc > 0);
   string why    = (nc > 0 ? "" : "no currencies configured");
   for(int c = 0; c < nc; c++)
     {
      string ccy = ccys[c];
      StringTrimLeft(ccy);
      StringTrimRight(ccy);
      if(ccy == "")
         continue;

      MqlCalendarValue past[];
      ResetLastError();
      if(!CalendarValueHistory(past, now - NEWS_SANITY_DAYS * 86400, now, NULL, ccy))
        {
         allOk = false;
         why += StringFormat("%s calendar read failed (error %d); ", ccy, GetLastError());
         continue;
        }
      if(ArraySize(past) == 0)
        {
         allOk = false;
         why += StringFormat("%s calendar has no events in the past %d days (not synchronised?); ", ccy, NEWS_SANITY_DAYS);
         continue;
        }

      MqlCalendarValue vals[];
      ResetLastError();
      if(!CalendarValueHistory(vals, now - 6 * 3600, now + 24 * 3600, NULL, ccy))
        {
         allOk = false;
         why += StringFormat("%s upcoming-events read failed (error %d); ", ccy, GetLastError());
         continue;
        }
      for(int i = 0; i < ArraySize(vals); i++)
        {
         MqlCalendarEvent ev;
         if(!CalendarEventById(vals[i].event_id, ev))
           {
            allOk = false;
            why += StringFormat("%s event %I64u details unavailable; ", ccy, vals[i].event_id);
            continue;
           }
         if(ev.importance != CALENDAR_IMPORTANCE_HIGH)
            continue;
         int k = ArraySize(g_newsTimes);
         ArrayResize(g_newsTimes, k + 1);
         ArrayResize(g_newsNames, k + 1);
         g_newsTimes[k] = vals[i].time;
         g_newsNames[k] = ccy + " " + ev.name;
        }
     }
   if(allOk)
      g_newsLastOk = now;
   bool changed = (allOk != g_newsAvailable) || !g_newsStateLogged;
   g_newsAvailable = allOk;
   g_newsWhy = allOk ? "" : why;
   if(changed)
     {
      Log(ROF_LOG_TRADES, allOk ? StringFormat("NEWS FILTER VERIFIED: %d high-impact event(s) in the next 24 h for %s", ArraySize(g_newsTimes), InpNewsCurrencies)
                                : StringFormat("NEWS FILTER NOT VERIFIED: %s- new entries %s", why,
                                               (InpBlockIfCalendarDown ? "BLOCKED" : "ALLOWED WITHOUT news protection")));
      g_newsStateLogged = true;
     }
  }

//--- true if a new entry must be blocked because of news (detail explains)
bool NewsBlocks(string &detail)
  {
   if(!InpUseNewsFilter)
      return false;
   RefreshNews();
   bool inWindow = false;
   datetime now = TimeTradeServer();
   if(g_newsAvailable)
      for(int i = 0; i < ArraySize(g_newsTimes) && !inWindow; i++)
         if(now >= g_newsTimes[i] - InpNewsMinutesBefore * 60 && now <= g_newsTimes[i] + InpNewsMinutesAfter * 60)
           {
            inWindow = true;
            detail = StringFormat("high-impact event '%s' at %s (window -%d/+%d min)", g_newsNames[i],
                                  TimeToString(g_newsTimes[i], TIME_DATE | TIME_MINUTES), InpNewsMinutesBefore, InpNewsMinutesAfter);
           }
   int d = NewsDecisionOf(InpUseNewsFilter, g_newsAvailable, inWindow, InpBlockIfCalendarDown);
   if(d == NEWS_BLOCK_NODATA)
      detail = "news protection enabled but calendar NOT VERIFIED: " + g_newsWhy;
   return (d == NEWS_BLOCK_EVENT || d == NEWS_BLOCK_NODATA);
  }

string NewsStatusText()
  {
   if(!InpUseNewsFilter)
      return "DISABLED by input - NO news protection";
   if(g_newsAvailable)
      return "verified (MT5 calendar)";
   return StringFormat("NOT VERIFIED (%s) - entries %s", g_newsWhy, (InpBlockIfCalendarDown ? "blocked" : "allowed WITHOUT protection"));
  }

//+------------------------------------------------------------------+
//| POSITION MANAGEMENT on each completed M5 bar:                     |
//|  * chandelier trail: SL = best completed M5 close since entry     |
//|    -/+ InpTrailATRMultiplier x ATR(signal TF); only tightens.     |
//|    The best close is recomputed from history, so it is restart-   |
//|    safe without stored state.                                    |
//|  * optional break-even at InpBreakEvenR (off by default).        |
//| A rejected modification is logged and retried next bar; the      |
//| existing (wider, but within-budget) SL stays in force.           |
//+------------------------------------------------------------------+
void ManageOpenPositions()
  {
   if(InpTrailATRMultiplier <= 0.0 && !InpUseBreakEven)
      return;
   datetime m5Bar = iTime(_Symbol, PERIOD_M5, 0);
   if(m5Bar == 0 || m5Bar == g_lastMgmtBar)
      return;
   g_lastMgmtBar = m5Bar;

   double atr = 0.0;
   if(!ReadBuf(hSigATR, 1, atr) || atr <= 0.0)
      return;
   double tickSz = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   MqlTick tk;
   if(!SymbolInfoTick(_Symbol, tk) || tk.bid <= 0.0 || tk.ask <= 0.0)
      return;
   double spread = tk.ask - tk.bid;

   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0)
         continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol ||
         (ulong)PositionGetInteger(POSITION_MAGIC) != InpMagicNumber)
         continue;
      ulong posId = (ulong)PositionGetInteger(POSITION_IDENTIFIER);
      if(posId == g_emergencyPosId)
         continue;

      int      dir   = (PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY) ? 1 : -1;
      double   open  = PositionGetDouble(POSITION_PRICE_OPEN);
      double   sl    = PositionGetDouble(POSITION_SL);
      double   tp    = PositionGetDouble(POSITION_TP);
      datetime opened = (datetime)PositionGetInteger(POSITION_TIME);
      if(sl <= 0.0)
         continue;   // missing SL is handled by the invariant check

      //--- best completed M5 close since the entry bar (bid closes)
      double closes[];
      datetime from = opened - (opened % 300);
      int got = CopyClose(_Symbol, PERIOD_M5, from, m5Bar - 1, closes);
      if(got <= 0)
         continue;
      double best = closes[0];
      for(int k = 1; k < got; k++)
         best = (dir == 1) ? MathMax(best, closes[k]) : MathMin(best, closes[k]);

      double target = sl;
      string why    = "";

      if(InpUseBreakEven)
        {
         double b = 0.0, e = 0.0, d = 0.0;
         string src;
         GetRiskRecord(posId, b, e, d, src);
         if(d > 0.0)
           {
            bool reached = (dir == 1) ? (best - open >= InpBreakEvenR * d) : (open - (best + spread) >= InpBreakEvenR * d);
            double be = (dir == 1) ? open + 0.1 * d : open - 0.1 * d;
            if(reached && ((dir == 1 && be > target) || (dir == -1 && be < target)))
              { target = be; why = StringFormat("break-even at %.1fR", InpBreakEvenR); }
           }
        }

      if(InpTrailATRMultiplier > 0.0)
        {
         double trail = (dir == 1) ? best - InpTrailATRMultiplier * atr
                                   : best + spread + InpTrailATRMultiplier * atr;
         if((dir == 1 && trail > target) || (dir == -1 && trail < target))
           { target = trail; why = StringFormat("trail %.1f x ATR %s from best close %s", InpTrailATRMultiplier, Px(atr), Px(best)); }
        }

      target = NormalizeStopTowardEntry(target, dir);    // rounded to the tighter side: never looser than computed
      if((dir == 1 && target <= sl + tickSz * 0.5) || (dir == -1 && target >= sl - tickSz * 0.5))
         continue;   // no improvement

      string err;
      if(ModifyStops(ticket, dir, target, tp, err))
         Log(ROF_LOG_TRADES, StringFormat("STOP MOVED #%I64u %s SL %s -> %s (%s) | server-confirmed", posId, DirName(dir), Px(sl), Px(target), why));
      else
        {
         datetime now = TimeCurrent();
         if(g_lastTrailFailLog == 0 || now - g_lastTrailFailLog >= TRAIL_LOG_SECONDS)
           {
            Log(ROF_LOG_TRADES, StringFormat("STOP MOVE REJECTED #%I64u SL %s -> %s (%s): %s | current SL stays, retry next bar",
                                             posId, Px(sl), Px(target), why, err));
            g_lastTrailFailLog = now;
           }
        }
     }
  }

//+------------------------------------------------------------------+
//| ENTRY GUARDS                                                     |
//+------------------------------------------------------------------+
bool TradingAllowed(string &why)
  {
   if(g_symbolBlocked) { why = "symbol failed validation"; return false; }
   if(!MQLInfoInteger(MQL_TESTER))
     {
      if(!TerminalInfoInteger(TERMINAL_TRADE_ALLOWED)) { why = "Algo Trading is disabled in the terminal"; return false; }
      if(!MQLInfoInteger(MQL_TRADE_ALLOWED))           { why = "Algo Trading is disabled for this EA";     return false; }
     }
   if(!AccountInfoInteger(ACCOUNT_TRADE_ALLOWED))      { why = "trading not allowed on this account";       return false; }
   if(!AccountInfoInteger(ACCOUNT_TRADE_EXPERT))       { why = "EA trading not allowed on this account";    return false; }
   if(SymbolInfoInteger(_Symbol, SYMBOL_TRADE_MODE) != SYMBOL_TRADE_MODE_FULL)
     {
      why = "symbol trade mode is not Full access";
      return false;
     }
   return true;
  }

int EntryGuards(const double atr, const datetime setupTime, string &detail)
  {
   if(setupTime == g_lastTradedSetup)
     {
      detail = "this M15 setup candle was already traded";
      return REJ_SAME_SETUP;
     }

   //--- Restart-safe version of the same rule: the signal bar closes at
   //--- setupTime + period and is only tradable shortly after, so any EA
   //--- entry since its close means this setup was already used.
   datetime lastEntry = LastEAEntryTime();
   if(lastEntry >= setupTime + PeriodSeconds(InpSignalTF))
     {
      detail = StringFormat("an EA entry at %s already used this signal (checked from history, survives restarts)",
                            TimeToString(lastEntry, TIME_DATE | TIME_SECONDS));
      return REJ_SAME_SETUP;
     }

   if(g_emergencyPosId != 0)
     {
      detail = StringFormat("emergency close of position #%I64u still pending", g_emergencyPosId);
      return REJ_POSITION_LIMIT;
     }

   if(PositionLimitReached(detail))
      return REJ_POSITION_LIMIT;

   if(!g_timerOk)
     {
      detail = "protection timer is not running (EventSetTimer failed) - entries blocked until it is established";
      return REJ_TIMER;
     }

   if(!BaselineReliable() || g_baseEquity <= 0.0)
     {
      detail = "daily equity baseline is not reliable (" + g_baseNote + ") - fail-closed until a reliable baseline exists";
      return REJ_BASELINE;
     }

   if(!TradingAllowed(detail))
      return REJ_TRADE_DISABLED;

   MqlDateTime t;
   TimeToStruct(TimeCurrent(), t);
   int mins = t.hour * 60 + t.min;

   if(t.hour < InpEntryStartHour || t.hour >= InpEntryEndHour)
     {
      detail = StringFormat("server hour %02d outside entry window %02d:00-%02d:00",
                            t.hour, InpEntryStartHour, InpEntryEndHour);
      return REJ_SESSION;
     }

   if(InpFridayProtection && t.day_of_week == 5 && mins >= FridayEntryCutoffMin())
     {
      detail = StringFormat("Friday after %s server time - no new weekend exposure", MinToText(FridayEntryCutoffMin()));
      return REJ_FRIDAY;
     }

   double lossPct = DailyLossPct();
   if(g_dailyLimitHit || lossPct >= InpDailyLossLimitPct)
     {
      detail = StringFormat("daily loss %.2f%% (limit %.2f%%, latched=%s)",
                            lossPct, InpDailyLossLimitPct, YN(g_dailyLimitHit));
      return REJ_DAILY_LOSS;
     }
   //--- rev3 (L12): the remaining daily budget must cover this trade's planned risk;
   //--- otherwise the 2% forced close would act as a much tighter, unplanned stop.
   if(lossPct + InpRiskPercent > InpDailyLossLimitPct + 1e-9)
     {
      detail = StringFormat("remaining daily budget %.2f%% < planned risk %.2f%% (daily loss %.2f%%, limit %.2f%%)",
                            InpDailyLossLimitPct - lossPct, InpRiskPercent, lossPct, InpDailyLossLimitPct);
      return REJ_DAILY_LOSS;
     }

   if(NewsBlocks(detail))
      return (StringFind(detail, "NOT VERIFIED") >= 0) ? REJ_NEWS_NODATA : REJ_NEWS;

   int entries = CountTodayEntries();
   if(entries >= InpMaxTradesPerDay)
     {
      detail = StringFormat("%d EA entries today (max %d)", entries, InpMaxTradesPerDay);
      return REJ_DAILY_COUNT;
     }

   MqlTick tick;
   if(!SymbolInfoTick(_Symbol, tick) || tick.ask <= 0.0 || tick.bid <= 0.0)
     {
      detail = "no valid tick";
      return REJ_SPREAD;
     }

   double point        = SymbolInfoDouble(_Symbol, SYMBOL_POINT);
   double spreadPrice  = tick.ask - tick.bid;
   double spreadPoints = spreadPrice / point;
   if(spreadPoints > InpMaxSpreadPoints)
     {
      detail = StringFormat("spread %.0f points > limit %d", spreadPoints, InpMaxSpreadPoints);
      return REJ_SPREAD;
     }

   double stopDist  = StopDistance(atr);
   double spreadPct = (stopDist > 0.0) ? spreadPrice / stopDist * 100.0 : 100.0;
   if(spreadPct > InpMaxSpreadStopPct)
     {
      detail = StringFormat("spread is %.1f%% of stop distance %s (limit %.1f%%)",
                            spreadPct, Px(stopDist), InpMaxSpreadStopPct);
      return REJ_SPREAD_STOP;
     }

   detail = "";
   return -1;
  }

//+------------------------------------------------------------------+
//| POSITION SIZING                                                  |
//|                                                                  |
//| loss per 1.00 lot = price loss from entry to SL (OrderCalcProfit,|
//|                     which EXCLUDES commission)                   |
//|                   + InpCommissionRoundTurnPerLot (open + close)  |
//| volume = risk budget / loss per lot, rounded DOWN to lot step,   |
//|          capped at 1.00 lot and the broker maximum.              |
//| Commission is counted exactly once. Swap is not included.        |
//+------------------------------------------------------------------+
double CalculateVolume(const ENUM_ORDER_TYPE type, const double entry, const double sl,
                       double &riskCash, double &expectedLoss, string &why)
  {
   double equity = AccountInfoDouble(ACCOUNT_EQUITY);
   riskCash      = equity * InpRiskPercent / 100.0;
   expectedLoss  = 0.0;

   if(riskCash <= 0.0)
     {
      why = "risk budget is zero";
      return 0.0;
     }

   double priceLossOneLot = 0.0;
   if(!OrderCalcProfit(type, _Symbol, 1.0, entry, sl, priceLossOneLot))
     {
      why = StringFormat("OrderCalcProfit failed, error %d", GetLastError());
      return 0.0;
     }

   double lossPerLot = MathAbs(priceLossOneLot) + InpCommissionRoundTurnPerLot;
   if(lossPerLot <= 0.0)
     {
      why = "loss per lot is zero";
      return 0.0;
     }

   double vMin  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   double vMax  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   double vStep = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   if(vStep <= 0.0 || vMin <= 0.0)
     {
      why = "invalid broker volume settings";
      return 0.0;
     }

   double cap = MathMin(MathMin(vMax, InpMaxLotLimit), HARD_MAX_LOTS);
   double raw = 0.0;
   double vol = RiskVolumeOf(riskCash, priceLossOneLot, InpCommissionRoundTurnPerLot, vMin, vStep, cap, raw);

   if(vol <= 0.0)
     {
      why = StringFormat("risk-based volume %.4f is below broker minimum %.2f (risk budget %.2f, loss per lot %.2f incl. commission %.2f) - minimum lot is NOT forced",
                         raw, vMin, riskCash, lossPerLot, InpCommissionRoundTurnPerLot);
      return 0.0;
     }

   double priceLossVol = 0.0;
   if(!OrderCalcProfit(type, _Symbol, vol, entry, sl, priceLossVol))
     {
      why = StringFormat("OrderCalcProfit failed, error %d", GetLastError());
      return 0.0;
     }

   expectedLoss = PlannedLossOf(priceLossVol, InpCommissionRoundTurnPerLot, vol);
   if(expectedLoss > riskCash + 0.01)
     {
      why = StringFormat("expected loss %.2f exceeds risk budget %.2f", expectedLoss, riskCash);
      return 0.0;
     }
   return vol;
  }

//--- Potential loss if the stop fills exactly at its price, plus the round-turn
//--- commission estimate. An SL on the profit side of the entry locks in profit,
//--- so its price loss is 0 (V2.05 fix: MathAbs previously counted it as a loss).
//--- Returns -1 if there is no SL or the calculation fails.
double LossAtStop(const ENUM_ORDER_TYPE type, const double volume, const double openPrice, const double sl)
  {
   double p = 0.0;
   if(sl <= 0.0 || !OrderCalcProfit(type, _Symbol, volume, openPrice, sl, p))
      return -1.0;
   double priceLoss = (p < 0.0) ? -p : 0.0;
   return PlannedLossOf(priceLoss, InpCommissionRoundTurnPerLot, volume);
  }

//+------------------------------------------------------------------+
//| STOP MODIFICATION                                                |
//+------------------------------------------------------------------+
//--- Modify SL/TP with broker restrictions checked first, then verified on the server.
//--- Stops level (new levels): BUY  bid - SL >= stops, TP - bid >= stops
//---                           SELL SL - ask >= stops, ask - TP >= stops
//--- Freeze level (existing levels): no modification while the market is within the
//---                           freeze distance of the CURRENT SL or TP.
bool ModifyStops(const ulong ticket, const int dir, const double sl, const double tp, string &why)
  {
   if(sl <= 0.0)
     {
      why = "a stop loss is required";
      return false;
     }
   if(!PositionSelectByTicket(ticket))
     {
      why = "position not found";
      return false;
     }
   double curSL = PositionGetDouble(POSITION_SL);
   double curTP = PositionGetDouble(POSITION_TP);

   MqlTick tick;
   if(!SymbolInfoTick(_Symbol, tick))
     {
      why = "no tick";
      return false;
     }

   double point      = SymbolInfoDouble(_Symbol, SYMBOL_POINT);
   double tickSz     = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   double stopsDist  = (double)SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) * point;
   double freezeDist = (double)SymbolInfoInteger(_Symbol, SYMBOL_TRADE_FREEZE_LEVEL) * point;
   double ref        = (dir == 1) ? tick.bid : tick.ask;   // price the SL/TP would execute at
   double minDist    = stopsDist + point;                   // one point of margin

   if(freezeDist > 0.0)
     {
      if(dir == 1)
        {
         if(curSL > 0.0 && ref - curSL <= freezeDist) { why = StringFormat("freeze level: bid %s within %s of current SL %s", Px(ref), Px(freezeDist), Px(curSL)); return false; }
         if(curTP > 0.0 && curTP - ref <= freezeDist) { why = StringFormat("freeze level: bid %s within %s of current TP %s", Px(ref), Px(freezeDist), Px(curTP)); return false; }
        }
      else
        {
         if(curSL > 0.0 && curSL - ref <= freezeDist) { why = StringFormat("freeze level: ask %s within %s of current SL %s", Px(ref), Px(freezeDist), Px(curSL)); return false; }
         if(curTP > 0.0 && ref - curTP <= freezeDist) { why = StringFormat("freeze level: ask %s within %s of current TP %s", Px(ref), Px(freezeDist), Px(curTP)); return false; }
        }
     }

   if(dir == 1)
     {
      if(ref - sl < minDist) { why = StringFormat("new SL %s too close to bid %s (stops level %s)", Px(sl), Px(ref), Px(stopsDist)); return false; }
      if(tp > 0.0 && tp - ref < minDist) { why = StringFormat("new TP %s too close to bid %s (stops level %s)", Px(tp), Px(ref), Px(stopsDist)); return false; }
     }
   else
     {
      if(sl - ref < minDist) { why = StringFormat("new SL %s too close to ask %s (stops level %s)", Px(sl), Px(ref), Px(stopsDist)); return false; }
      if(tp > 0.0 && ref - tp < minDist) { why = StringFormat("new TP %s too close to ask %s (stops level %s)", Px(tp), Px(ref), Px(stopsDist)); return false; }
     }

   if(MathAbs(sl - curSL) < tickSz * 0.5 && MathAbs(tp - curTP) < tickSz * 0.5)
     {
      why = "levels already in place";
      return true;
     }

   bool ok = trade.PositionModify(ticket, sl, tp);
   uint rc = trade.ResultRetcode();
   if(!(ok && rc == TRADE_RETCODE_DONE))
     {
      why = StringFormat("modify rejected: retcode=%u %s", rc, trade.ResultRetcodeDescription());
      return false;
     }

   if(!PositionSelectByTicket(ticket))
     {
      why = "position no longer open after modify";
      return false;
     }
   if(MathAbs(PositionGetDouble(POSITION_SL) - sl) > tickSz * 0.5)
     {
      why = StringFormat("server SL is %s, expected %s", Px(PositionGetDouble(POSITION_SL)), Px(sl));
      return false;
     }
   if(MathAbs(PositionGetDouble(POSITION_TP) - tp) > tickSz * 0.5)
      Log(ROF_LOG_TRADES, StringFormat("STOP MODIFY NOTE: SL confirmed, but server TP is %s instead of %s",
                                       Px(PositionGetDouble(POSITION_TP)), Px(tp)));
   return true;
  }

//--- Restore / tighten the stop so the potential loss fits the risk budget.
//--- Distance = smaller of the planned stop distance (if known) and the largest
//--- distance the budget allows; rounded toward the entry. Never widens beyond
//--- the budget. Only succeeds when the broker confirms the new SL.
bool TryFitStopToBudget(const ulong posId, const double budget, const double stopDistHint, string &result)
  {
   if(!SelectPositionById(posId))
     {
      result = "position not open";
      return false;
     }
   ulong  ticket = (ulong)PositionGetInteger(POSITION_TICKET);
   int    dir    = (PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY) ? 1 : -1;
   double open   = PositionGetDouble(POSITION_PRICE_OPEN);
   double vol    = PositionGetDouble(POSITION_VOLUME);
   double sl     = PositionGetDouble(POSITION_SL);
   double tp     = PositionGetDouble(POSITION_TP);
   ENUM_ORDER_TYPE type = (dir == 1) ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;

   double priceBudget = budget - InpCommissionRoundTurnPerLot * vol;
   if(budget <= 0.0 || priceBudget <= 0.0)
     {
      result = "budget does not cover the commission estimate";
      return false;
     }

   double lossPerUnit = 0.0;
   if(!OrderCalcProfit(type, _Symbol, vol, open, (dir == 1 ? open - 1.0 : open + 1.0), lossPerUnit) ||
      MathAbs(lossPerUnit) <= 0.0)
     {
      result = StringFormat("OrderCalcProfit failed, error %d", GetLastError());
      return false;
     }

   double dist = priceBudget / MathAbs(lossPerUnit);
   if(stopDistHint > 0.0 && stopDistHint < dist)
      dist = stopDistHint;
   double target = NormalizeStopTowardEntry(dir == 1 ? open - dist : open + dist, dir);

   //--- An existing SL that is already tighter than the target is kept
   if(sl > 0.0 && ((dir == 1 && sl >= target) || (dir == -1 && sl <= target)))
     {
      double r = LossAtStop(type, vol, open, sl);
      if(r >= 0.0 && r <= budget + 0.01)
        {
         result = StringFormat("existing SL %s already within budget (potential loss %.2f)", Px(sl), r);
         return true;
        }
     }

   string why;
   if(!ModifyStops(ticket, dir, target, tp, why))
     {
      result = StringFormat("SL %s could not be set: %s", Px(target), why);
      return false;
     }

   if(!SelectPositionById(posId))
     {
      result = "position closed while the SL was being set";
      return false;
     }
   double newSL = PositionGetDouble(POSITION_SL);
   double risk  = LossAtStop(type, PositionGetDouble(POSITION_VOLUME), PositionGetDouble(POSITION_PRICE_OPEN), newSL);
   if(risk < 0.0 || risk > budget + 0.01)
     {
      result = StringFormat("server SL %s still gives potential loss %.2f > budget %.2f", Px(newSL), risk, budget);
      return false;
     }
   result = StringFormat("server-confirmed SL %s, potential loss %.2f <= budget %.2f", Px(newSL), risk, budget);
   return true;
  }

//--- Post-fill risk protection. Defined procedure:
//---  1. Read the ACTUAL position: fill price, filled volume, SL.
//---  2. If no SL is present: set one at the planned distance; if impossible -> EMERGENCY CLOSE.
//---  3. If the fill was worse than requested: realign SL/TP to the planned distance.
//---  4. Re-read the position and compute the actual potential loss
//---     = loss from fill price to actual SL for actual volume + commission estimate.
//---  5. If that exceeds the risk budget (+0.01) -> EMERGENCY CLOSE of the whole position.
//--- Returns true if the position is kept and within budget.
bool ProtectPosition(const ulong posId, const double budget, const double requested,
                     const double stopDist, const bool allowRealign)
  {
   g_verifiedPosId = posId;

   if(!SelectPositionById(posId))
     {
      Log(ROF_LOG_TRADES, StringFormat("RISK CHECK: position #%I64u is no longer open", posId));
      return false;
     }

   ulong  ticket = (ulong)PositionGetInteger(POSITION_TICKET);
   int    dir    = (PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY) ? 1 : -1;
   double fill   = PositionGetDouble(POSITION_PRICE_OPEN);
   double vol    = PositionGetDouble(POSITION_VOLUME);
   double sl     = PositionGetDouble(POSITION_SL);
   double tp     = PositionGetDouble(POSITION_TP);
   double point  = SymbolInfoDouble(_Symbol, SYMBOL_POINT);
   double tickSz = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   ENUM_ORDER_TYPE type = (dir == 1) ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;

   double adverse  = (requested > 0.0) ? ((dir == 1) ? fill - requested : requested - fill) : 0.0;
   double lossAtSL = LossAtStop(type, vol, fill, sl);

   Log(ROF_LOG_TRADES, StringFormat("FILL CHECK #%I64u %s %.2f lots | requested=%s filled=%s | entry slippage=%.0f pts (positive = worse) | SL=%s TP=%s | potential loss at SL=%.2f | budget=%.2f",
                                    ticket, DirName(dir), vol, (requested > 0.0 ? Px(requested) : "n/a"), Px(fill),
                                    adverse / point, Px(sl), Px(tp), lossAtSL, budget));

   string why;
   double nSL = NormalizeStopTowardEntry(dir == 1 ? fill - stopDist : fill + stopDist, dir);   // rev3 (L2): never looser than planned
   double nTP = NormalizePrice(dir == 1 ? fill + stopDist * InpRewardRisk : fill - stopDist * InpRewardRisk);

   if(sl <= 0.0)
     {
      bool fixed = (stopDist > 0.0 && ModifyStops(ticket, dir, nSL, nTP, why));
      if(fixed)
         Log(ROF_LOG_TRADES, StringFormat("FILL CHECK: missing SL set and confirmed by server: SL %s, TP %s", Px(nSL), Px(nTP)));
      else
        {
         string res;
         if(TryFitStopToBudget(posId, budget, stopDist, res))
            Log(ROF_LOG_TRADES, "FILL CHECK: missing SL restored - " + res);
         else
           {
            Log(ROF_LOG_TRADES, StringFormat("CRITICAL: position #%I64u has no stop loss and protection could not be established (%s; %s)",
                                             posId, (stopDist > 0.0 ? why : "planned stop distance unknown"), res));
            EmergencyClose(posId, "position has no stop loss");
            return false;
           }
        }
     }
   else if(allowRealign && InpRealignStopsAfterSlippage && stopDist > 0.0 && adverse > tickSz * 0.5)
     {
      if(ModifyStops(ticket, dir, nSL, nTP, why))
         Log(ROF_LOG_TRADES, StringFormat("FILL CHECK: stops realigned after adverse slippage | SL %s -> %s, TP %s -> %s",
                                          Px(sl), Px(nSL), Px(tp), Px(nTP)));
      else
        {
         //--- The SL is what limits risk; if the new TP was the obstacle, move the SL alone
         string why2;
         if(ModifyStops(ticket, dir, nSL, tp, why2))
            Log(ROF_LOG_TRADES, StringFormat("FILL CHECK: SL realigned %s -> %s (TP kept at %s; full realignment failed: %s)",
                                             Px(sl), Px(nSL), Px(tp), why));
         else
            Log(ROF_LOG_TRADES, "FILL CHECK WARNING: stop realignment failed (" + why + "; SL-only: " + why2 + ")");
        }
     }

   //--- Re-read what is actually on the server and verify the risk
   if(!SelectPositionById(posId))
     {
      Log(ROF_LOG_TRADES, StringFormat("RISK CHECK: position #%I64u closed during the check", posId));
      return false;
     }
   vol  = PositionGetDouble(POSITION_VOLUME);
   fill = PositionGetDouble(POSITION_PRICE_OPEN);
   sl   = PositionGetDouble(POSITION_SL);
   g_verifiedVolume = vol;

   double actualRisk = LossAtStop(type, vol, fill, sl);
   double equity     = AccountInfoDouble(ACCOUNT_EQUITY);

   if(budget <= 0.0)
     {
      Log(ROF_LOG_TRADES, StringFormat("CRITICAL: position #%I64u has no valid risk budget - emergency close", posId));
      EmergencyClose(posId, "no valid risk budget");
      return false;
     }

   if(actualRisk < 0.0 || actualRisk > budget + 0.01)
     {
      Log(ROF_LOG_TRADES, StringFormat("CRITICAL: RISK %s on position #%I64u | potential loss %.2f (%.2f lots, fill %s, SL %s, commission est. %.2f) vs budget %.2f | trying to tighten the stop",
                                       (actualRisk < 0.0 ? "UNKNOWN" : "EXCEEDED"), posId, actualRisk, vol, Px(fill), Px(sl),
                                       InpCommissionRoundTurnPerLot * vol, budget));
      string res;
      if(TryFitStopToBudget(posId, budget, stopDist, res))
        {
         Log(ROF_LOG_TRADES, StringFormat("RISK CHECK OK #%I64u after correction | %s", posId, res));
         if(SelectPositionById(posId))
            g_verifiedVolume = PositionGetDouble(POSITION_VOLUME);
         return true;
        }
      Log(ROF_LOG_TRADES, StringFormat("CRITICAL: risk of position #%I64u could not be brought within budget (%s) - EMERGENCY CLOSE", posId, res));
      EmergencyClose(posId, StringFormat("potential loss %.2f exceeds budget %.2f and the stop could not be corrected", actualRisk, budget));
      return false;
     }

   Log(ROF_LOG_TRADES, StringFormat("RISK CHECK OK #%I64u | potential loss at SL=%.2f (%.3f%% of equity) <= budget %.2f",
                                    posId, actualRisk, (equity > 0.0 ? actualRisk / equity * 100.0 : 0.0), budget));
   return true;
  }

//--- Any EA position not yet checked this session (late fill, or open before a restart)
void VerifyUnverifiedPosition()
  {
   ulong posId, ticket;
   if(!FindEAPosition(posId, ticket))
      return;
   if(posId == g_emergencyPosId)
      return;
   if(posId == g_verifiedPosId)
     {
      //--- Same position: re-check only if its volume grew (late fill of a remainder)
      if(MathAbs(PositionGetDouble(POSITION_VOLUME) - g_verifiedVolume) <= 1e-8)
         return;
      Log(ROF_LOG_TRADES, StringFormat("RISK CHECK: position #%I64u volume changed from %.2f to %.2f - re-checking",
                                       posId, g_verifiedVolume, PositionGetDouble(POSITION_VOLUME)));
     }

   double budget = 0.0, expected = 0.0, stopDist = 0.0;
   string source;
   GetRiskRecord(posId, budget, expected, stopDist, source);

   Log(ROF_LOG_TRADES, StringFormat("RISK CHECK of position #%I64u not verified in this session (late fill or restart) | budget %.2f from %s",
                                    posId, budget, source));
   ProtectPosition(posId, budget, 0.0, stopDist, false);
  }

//+------------------------------------------------------------------+
//| OPEN A TRADE                                                     |
//+------------------------------------------------------------------+
//--- After sending: verify that a position really exists and measure its filled volume.
//--- The EA had no position before sending (position rule), so the EA position found
//--- afterwards is the new one. Returns the filled volume (0 = no position).
double VerifyEntryFill(const ulong deal, ulong &posId)
  {
   posId = 0;
   if(deal > 0 && HistoryDealSelect(deal))
      posId = (ulong)HistoryDealGetInteger(deal, DEAL_POSITION_ID);

   int waited = 0;
   while(true)
     {
      if(posId == 0)
        {
         ulong t;
         FindEAPosition(posId, t);
        }
      if(posId != 0)
        {
         double v = PositionVolumeById(posId);
         if(v > 0.0)
            return v;
        }
      if(MQLInfoInteger(MQL_TESTER) || waited >= VERIFY_WAIT_MS)
         break;
      Sleep(VERIFY_POLL_MS);
      waited += VERIFY_POLL_MS;
     }
   return 0.0;
  }

bool OpenTrade(const int dir, const double atr, const datetime setupTime, const int regime)
  {
   ENUM_ORDER_TYPE type = (dir == 1) ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;
   double stopDist      = StopDistance(atr);
   double point         = SymbolInfoDouble(_Symbol, SYMBOL_POINT);
   bool   fillFallbackUsed = false;

   trade.SetTypeFillingBySymbol(_Symbol);   // FOK if the symbol allows it, otherwise IOC

   for(int attempt = 1; attempt <= MAX_SEND_ATTEMPTS; attempt++)
     {
      string detail;
      if(g_emergencyPosId != 0)
        {
         g_rej[REJ_POSITION_LIMIT]++;
         Log(ROF_LOG_SIGNALS, StringFormat("REJECTED at send: emergency close of position #%I64u outstanding", g_emergencyPosId));
         return false;
        }
      if(PositionLimitReached(detail))
        {
         g_rej[REJ_POSITION_LIMIT]++;
         Log(ROF_LOG_SIGNALS, "REJECTED at send: " + detail);
         return false;
        }

      MqlTick tick;
      if(!SymbolInfoTick(_Symbol, tick))
        {
         Log(ROF_LOG_TRADES, "ORDER aborted: no tick data");
         return false;
        }

      double spreadPoints = (tick.ask - tick.bid) / point;
      if(spreadPoints > InpMaxSpreadPoints)
        {
         g_rej[REJ_SPREAD]++;
         Log(ROF_LOG_SIGNALS, StringFormat("REJECTED %s at send: spread %.0f points > limit %d",
                                           DirName(dir), spreadPoints, InpMaxSpreadPoints));
         return false;
        }

      double entry = (dir == 1) ? tick.ask : tick.bid;
      double sl    = NormalizePrice(dir == 1 ? entry - stopDist : entry + stopDist);
      double tp    = NormalizePrice(dir == 1 ? entry + stopDist * InpRewardRisk
                                             : entry - stopDist * InpRewardRisk);

      double riskCash = 0.0, expectedLoss = 0.0;
      string why;
      double vol = CalculateVolume(type, entry, sl, riskCash, expectedLoss, why);
      if(vol <= 0.0)
        {
         g_rej[REJ_VOLUME]++;
         Log(ROF_LOG_SIGNALS, StringFormat("REJECTED %s: %s", DirName(dir), why));
         return false;
        }

      double margin = 0.0;
      if(!OrderCalcMargin(type, _Symbol, vol, entry, margin))
        {
         Log(ROF_LOG_TRADES, StringFormat("ORDER aborted: OrderCalcMargin failed, error %d", GetLastError()));
         return false;
        }
      double freeMargin = AccountInfoDouble(ACCOUNT_MARGIN_FREE);
      if(margin > freeMargin)
        {
         g_rej[REJ_MARGIN]++;
         Log(ROF_LOG_SIGNALS, StringFormat("REJECTED %s: margin %.2f > free margin %.2f",
                                           DirName(dir), margin, freeMargin));
         return false;
        }

      //--- Risk figures are stored in the comment so statistics survive restarts
      //--- rev3 (L10): MT5 comments hold at most 31 characters. Compact form "ROF3 B B50.00 E49.80 G1";
      //--- whole currency units are used if the 2-decimal form would not fit.
      string comment = StringFormat("%s %s B%.2f E%.2f G%d", COMMENT_TAG, (dir == 1 ? "B" : "S"), riskCash, expectedLoss, regime);
      if(StringLen(comment) > 31)
         comment = StringFormat("%s %s B%.0f E%.0f G%d", COMMENT_TAG, (dir == 1 ? "B" : "S"), riskCash, expectedLoss, regime);
      ResetLastError();

      bool  ok = (dir == 1) ? trade.Buy (vol, _Symbol, entry, sl, tp, comment)
                            : trade.Sell(vol, _Symbol, entry, sl, tp, comment);
      uint  rc       = trade.ResultRetcode();
      ulong resOrder = trade.ResultOrder();
      ulong resDeal  = trade.ResultDeal();

      if(RequestAccepted(ok, rc))
        {
         //--- Whatever happens next, this setup is never sent again
         g_lastTradedSetup = setupTime;

         ulong  posId  = 0;
         double filled = VerifyEntryFill(resDeal, posId);

         if(filled <= 0.0)
           {
            Log(ROF_LOG_TRADES, StringFormat("ORDER %s NOT CONFIRMED | retcode=%u %s | order #%I64u | no position found after verification - no trade recorded",
                                             DirName(dir), rc, trade.ResultRetcodeDescription(), resOrder));
            CancelOrderIfActive(resOrder, "unfilled entry order");
            g_rej[REJ_ORDER_FAILED]++;
            return false;
           }

         //--- Partial fill: the unfilled remainder must not fill later
         if(filled < vol - 1e-8)
           {
            Log(ROF_LOG_TRADES, StringFormat("PARTIAL FILL %s: %.2f of %.2f lots filled (retcode=%u)", DirName(dir), filled, vol, rc));
            CancelOrderIfActive(resOrder, "unfilled remainder of a partial fill");
           }

         if(dir == 1) g_openBuy++; else g_openSell++;

         double equity = AccountInfoDouble(ACCOUNT_EQUITY);
         Log(ROF_LOG_TRADES, StringFormat("OPENED %s position #%I64u %.2f lots (requested %.2f) | requested price=%s, requested SL=%s TP=%s (server SL verified next) | stop=%s (%.2f x ATR %s), TP=%.2fR | risk budget=%.2f, planned loss at SL=%.2f (%.3f%% of equity) | spread=%.0f pts | margin=%.2f | retcode=%u",
                                          DirName(dir), posId, filled, vol, Px(entry), Px(sl), Px(tp), Px(stopDist),
                                          InpStopATRMultiplier, Px(atr), InpRewardRisk, riskCash, expectedLoss,
                                          (equity > 0.0 ? expectedLoss / equity * 100.0 : 0.0),
                                          spreadPoints, margin, rc));

         ReportDecision("ENTRY", dir, regime, "",
                        StringFormat("position %I64u %.2f lots req %s SL %s TP %s risk %.2f planned %.2f spread %.0f pts",
                                     posId, filled, Px(entry), Px(sl), Px(tp), riskCash, expectedLoss, spreadPoints));
         SaveRiskRecord(posId, riskCash, ScaleForFill(expectedLoss, filled, vol), stopDist, false);
         ProtectPosition(posId, riskCash, entry, stopDist, true);
         TrackOpenPosition();
         return true;
        }

      //--- Broker rejected the filling type: try the other allowed mode once (FOK <-> IOC)
      if(rc == TRADE_RETCODE_INVALID_FILL && !fillFallbackUsed)
        {
         long fm = SymbolInfoInteger(_Symbol, SYMBOL_FILLING_MODE);
         ENUM_ORDER_TYPE_FILLING cur = trade.RequestTypeFilling();
         ENUM_ORDER_TYPE_FILLING alt = cur;
         if(cur != ORDER_FILLING_IOC && (fm & SYMBOL_FILLING_IOC) != 0)
            alt = ORDER_FILLING_IOC;
         else if(cur != ORDER_FILLING_FOK && (fm & SYMBOL_FILLING_FOK) != 0)
            alt = ORDER_FILLING_FOK;
         fillFallbackUsed = true;
         if(alt != cur)
           {
            Log(ROF_LOG_TRADES, StringFormat("ORDER %s: filling mode %s rejected - retrying with %s",
                                             DirName(dir), EnumToString(cur), EnumToString(alt)));
            trade.SetTypeFilling(alt);
            continue;
           }
        }

      bool retry = (rc == TRADE_RETCODE_REQUOTE ||
                    rc == TRADE_RETCODE_PRICE_CHANGED ||
                    rc == TRADE_RETCODE_PRICE_OFF);

      string extra = "";
      if(rc == TRADE_RETCODE_INVALID_STOPS)
         extra = StringFormat(" | stops level=%d points, SL distance=%s",
                              (int)SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL), Px(stopDist));

      Log(ROF_LOG_TRADES, StringFormat("ORDER %s attempt %d/%d FAILED | retcode=%u %s | error=%d%s%s",
                                       DirName(dir), attempt, MAX_SEND_ATTEMPTS, rc,
                                       trade.ResultRetcodeDescription(), GetLastError(), extra,
                                       (retry && attempt < MAX_SEND_ATTEMPTS ? " | retrying with fresh price" : "")));
      if(!retry)
         break;
      if(!MQLInfoInteger(MQL_TESTER))
         Sleep(250);
     }

   g_rej[REJ_ORDER_FAILED]++;
   return false;
  }

//+------------------------------------------------------------------+
//| TRADE STATISTICS FROM DEAL HISTORY (by position identifier)      |
//+------------------------------------------------------------------+
bool ParseRiskComment(const string comment, double &budget, double &expected)
  {
   budget = 0.0;
   expected = 0.0;
   string parts[];
   int n = StringSplit(comment, ' ', parts);
   if(n < 4 || parts[0] != COMMENT_TAG)
      return false;

   for(int i = 2; i < n; i++)
     {
      if(StringLen(parts[i]) < 2)
         continue;
      ushort ch = StringGetCharacter(parts[i], 0);
      double v  = StringToDouble(StringSubstr(parts[i], 1));
      if(ch == 'B') budget = v;
      else if(ch == 'E') expected = v;
     }
   return (budget > 0.0 && expected > 0.0);
  }

//--- Regime label stored in the entry comment as "G<n>" (-1 = not present)
int ParseRegimeComment(const string comment)
  {
   string parts[];
   int n = StringSplit(comment, ' ', parts);
   if(n < 2 || parts[0] != COMMENT_TAG)
      return -1;
   for(int i = 2; i < n; i++)
      if(StringLen(parts[i]) >= 2 && StringGetCharacter(parts[i], 0) == 'G')
         return (int)StringToInteger(StringSubstr(parts[i], 1));
   return -1;
  }

//--- Builds a record for one position. Returns false if it is not this EA's position on this symbol.
//--- Builds a record for one position from its deals. Only BUY/SELL deals are used.
//--- DEAL_ENTRY_INOUT (netting reversal) marks the record as reversed: its volumes
//--- cannot be split into "this trade" and "the next", so it is excluded from
//--- win-rate and R statistics and reported separately.
//--- Returns false if it is not this EA's position on this symbol.
bool BuildPositionRecord(const ulong posId, PositionRecord &r)
  {
   ZeroMemory(r);
   r.id = posId;

   if(posId == 0 || !HistorySelectByPosition(posId))
      return false;

   int    n = HistoryDealsTotal();
   double pxVol = 0.0;
   ulong  entryOrder = 0;
   string entryComment = "";
   bool   ours = false;
   bool   first = true;

   for(int i = 0; i < n; i++)
     {
      ulong d = HistoryDealGetTicket(i);
      if(d == 0)
         continue;

      long dtype = HistoryDealGetInteger(d, DEAL_TYPE);
      if(dtype != DEAL_TYPE_BUY && dtype != DEAL_TYPE_SELL)
         continue;
      if(HistoryDealGetString(d, DEAL_SYMBOL) != _Symbol)
         return false;

      long   entry = HistoryDealGetInteger(d, DEAL_ENTRY);
      double v     = HistoryDealGetDouble(d, DEAL_VOLUME);
      double px    = HistoryDealGetDouble(d, DEAL_PRICE);

      r.profit     += HistoryDealGetDouble(d, DEAL_PROFIT);
      r.commission += HistoryDealGetDouble(d, DEAL_COMMISSION);
      r.swap       += HistoryDealGetDouble(d, DEAL_SWAP);
      r.fee        += HistoryDealGetDouble(d, DEAL_FEE);
      r.net += HistoryDealGetDouble(d, DEAL_PROFIT)
             + HistoryDealGetDouble(d, DEAL_COMMISSION)
             + HistoryDealGetDouble(d, DEAL_SWAP)
             + HistoryDealGetDouble(d, DEAL_FEE);

      if(first && (entry == DEAL_ENTRY_IN || entry == DEAL_ENTRY_INOUT))
        {
         first        = false;
         ours         = ((ulong)HistoryDealGetInteger(d, DEAL_MAGIC) == InpMagicNumber);
         r.dir        = (dtype == DEAL_TYPE_BUY) ? 1 : -1;
         r.openTime   = (datetime)HistoryDealGetInteger(d, DEAL_TIME);
         entryOrder   = (ulong)HistoryDealGetInteger(d, DEAL_ORDER);
         entryComment = HistoryDealGetString(d, DEAL_COMMENT);
        }

      if(entry == DEAL_ENTRY_IN)
        {
         r.volIn += v;
         pxVol   += px * v;
         r.inDeals++;
        }
      else if(entry == DEAL_ENTRY_OUT || entry == DEAL_ENTRY_OUT_BY)
        {
         r.volOut        += v;
         r.outDeals++;
         r.lastExitReason = HistoryDealGetInteger(d, DEAL_REASON);
         r.lastExitPrice  = px;
         r.closeTime      = (datetime)HistoryDealGetInteger(d, DEAL_TIME);
        }
      else if(entry == DEAL_ENTRY_INOUT)
        {
         r.reversed       = true;
         r.outDeals++;
         r.lastExitReason = HistoryDealGetInteger(d, DEAL_REASON);
         r.lastExitPrice  = px;
         r.closeTime      = (datetime)HistoryDealGetInteger(d, DEAL_TIME);
        }
     }

   if(!ours || (r.volIn <= 0.0 && !r.reversed))
      return false;

   if(r.volIn > 0.0)
      r.avgFill = pxVol / r.volIn;

   bool stillOpen = SelectPositionById(posId);
   //--- rev3 (M4): closed if the DEAL HISTORY shows all volume out. The terminal position list can
   //--- still contain the position when DEAL_ADD arrives, so it is not required here.
   r.closed = (r.volIn > 0.0 && r.volOut >= r.volIn - 1e-8) || (r.reversed && !stillOpen);

   bool orderSelected = (entryOrder > 0 && HistoryOrderSelect(entryOrder));
   r.regime = ParseRegimeComment(entryComment);
   if(orderSelected)
     {
      r.volRequested = HistoryOrderGetDouble(entryOrder, ORDER_VOLUME_INITIAL);
      r.initSL       = HistoryOrderGetDouble(entryOrder, ORDER_SL);
      r.initTP       = HistoryOrderGetDouble(entryOrder, ORDER_TP);
      r.reqPrice     = HistoryOrderGetDouble(entryOrder, ORDER_PRICE_OPEN);
      if(r.regime < 0)
         r.regime = ParseRegimeComment(HistoryOrderGetString(entryOrder, ORDER_COMMENT));
     }

   //--- Saved risk record first (exact unless flagged as an estimate)
   if(GlobalVariableCheck(GVRiskName(posId, "B")) &&
      !(GlobalVariableCheck(GVRiskName(posId, "U")) && GlobalVariableGet(GVRiskName(posId, "U")) > 0.5))
     {
      r.budget   = GlobalVariableGet(GVRiskName(posId, "B"));
      r.expected = GlobalVariableCheck(GVRiskName(posId, "E")) ? GlobalVariableGet(GVRiskName(posId, "E")) : r.budget;
      r.riskFromComment = true;
      return true;
     }

   double b = 0.0, e = 0.0;
   if(ParseRiskComment(entryComment, b, e) ||
      (orderSelected && ParseRiskComment(HistoryOrderGetString(entryOrder, ORDER_COMMENT), b, e)))
     {
      r.budget   = b;
      r.expected = ScaleForFill(e, r.volIn, r.volRequested);
      r.riskFromComment = true;
     }
   else if(orderSelected && r.volIn > 0.0)
     {
      double sl  = HistoryOrderGetDouble(entryOrder, ORDER_SL);
      double est = LossAtStop(r.dir == 1 ? ORDER_TYPE_BUY : ORDER_TYPE_SELL, r.volIn, r.avgFill, sl);
      if(est > 0.0)
         r.expected = est;
     }
   return true;
  }

void PrintTradeStatistics()
  {
   if(!HistorySelect(InpStatsFromDate, NowServer() + 60))
     {
      Print("[ROF] Trade statistics unavailable: history could not be selected");
      return;
     }

   ulong ids[];
   int   nIds = 0;
   int   n = HistoryDealsTotal();
   for(int i = 0; i < n; i++)
     {
      ulong d = HistoryDealGetTicket(i);
      if(d == 0)
         continue;
      long ent = HistoryDealGetInteger(d, DEAL_ENTRY);
      if(HistoryDealGetString(d, DEAL_SYMBOL) == _Symbol &&
         (ulong)HistoryDealGetInteger(d, DEAL_MAGIC) == InpMagicNumber &&
         (ent == DEAL_ENTRY_IN || ent == DEAL_ENTRY_INOUT))
         AddUnique(ids, nIds, (ulong)HistoryDealGetInteger(d, DEAL_POSITION_ID));
     }

   int    closed = 0, wins = 0, losses = 0, flat = 0, stillOpen = 0;
   int    buys = 0, sells = 0, partialFill = 0, partialClose = 0;
   int    riskKnown = 0, riskEstimated = 0, overPlan = 0, overBudget = 0, reversed = 0;
   double sumR = 0.0, worstR = 0.0, netTotal = 0.0, grossWin = 0.0, grossLoss = 0.0;

   for(int i = 0; i < nIds; i++)
     {
      PositionRecord r;
      if(!BuildPositionRecord(ids[i], r))
         continue;

      if(r.dir == 1) buys++; else sells++;
      if(r.reversed)
        {
         reversed++;
         continue;   // volumes and results cannot be attributed reliably
        }
      if(r.inDeals > 1 || (r.volRequested > 0.0 && r.volIn < r.volRequested - 1e-8)) partialFill++;
      if(r.outDeals > 1) partialClose++;

      if(!r.closed)
        {
         stillOpen++;
         continue;
        }

      closed++;
      netTotal += r.net;
      if(r.net > 0.0)      { wins++;   grossWin  += r.net; }
      else if(r.net < 0.0) { losses++; grossLoss += -r.net; }
      else                   flat++;

      if(r.expected > 0.0)
        {
         double R = r.net / r.expected;
         sumR += R;
         riskKnown++;
         if(!r.riskFromComment) riskEstimated++;
         if(R < worstR) worstR = R;
         if(r.net < -r.expected * RISK_TOLERANCE) overPlan++;
        }
      if(r.budget > 0.0 && r.net < -r.budget * RISK_TOLERANCE)
         overBudget++;
     }

   Print("[ROF] ---------- TRADE RESULTS (deal history, grouped by position ID) ----------");
   Print(StringFormat("[ROF] Positions found: %d (buy %d, sell %d) | closed %d | still open %d", nIds, buys, sells, closed, stillOpen));
   if(closed > 0)
     {
      Print(StringFormat("[ROF] Closed: wins %d, losses %d, breakeven %d | win rate %.1f%% | net %.2f | profit factor %s",
                         wins, losses, flat, 100.0 * wins / closed, netTotal,
                         (grossLoss > 0.0 ? DoubleToString(grossWin / grossLoss, 2) : "n/a")));
      if(riskKnown > 0)
         Print(StringFormat("[ROF] R statistics over %d positions (%d estimated from order SL): average R=%.2f | worst R=%.2f",
                            riskKnown, riskEstimated, sumR / riskKnown, worstR));
      Print(StringFormat("[ROF] Losses exceeding planned loss by >%.0f%%: %d | losses exceeding the %.2f%% risk budget by >%.0f%%: %d",
                         (RISK_TOLERANCE - 1.0) * 100.0, overPlan, InpRiskPercent,
                         (RISK_TOLERANCE - 1.0) * 100.0, overBudget));
     }
   Print(StringFormat("[ROF] Partially filled entries: %d | positions closed in several deals: %d | reversed positions (excluded from results): %d",
                      partialFill, partialClose, reversed));
  }

//+------------------------------------------------------------------+
//| REPORTING (CSV, terminal Common\Files\ROF_V3\<account>_...\)      |
//|                                                                  |
//| Source of truth for results = the broker's DEAL HISTORY, grouped |
//| by position identifier. trades.csv and all summaries are fully   |
//| REGENERATED from it (after every close, at day change and on     |
//| exit), so they stay correct after restarts and partial closes.   |
//| Append-only journals (cannot be rebuilt from history):           |
//|   decisions.csv    - signals, entries, rejections with reasons   |
//|   daily_equity.csv - daily baseline, end equity, intraday range  |
//| Limitation: decisions and intraday equity are only recorded      |
//| while the EA runs; periods when it was not running are missing.  |
//+------------------------------------------------------------------+
struct Agg
  {
   string key;
   int    n, wins, losses, nR;
   double gp, gl, net, sumR, worst;
  };

string RepPath(const string file)
  {
   if(g_repDir == "")
      g_repDir = StringFormat("ROF_V3\\%s%I64d_%s_%I64u", (MQLInfoInteger(MQL_TESTER) ? "TESTER_" : ""),
                              AccountInfoInteger(ACCOUNT_LOGIN), _Symbol, InpMagicNumber);
   return g_repDir + "\\" + file;
  }

string CsvText(string s)
  {
   StringReplace(s, "\"", "'");
   if(StringFind(s, ",") >= 0)
      s = "\"" + s + "\"";
   return s;
  }

string TS(const datetime t) { return (t > 0 ? TimeToString(t, TIME_DATE | TIME_SECONDS) : ""); }
string D2(const double v)   { return DoubleToString(v, 2); }

//--- append one line; header written when the file is new or empty
bool CsvAppend(const string file, const string header, const string line)
  {
   if(!InpWriteReports)
      return false;
   ResetLastError();
   int h = FileOpen(RepPath(file), FILE_READ | FILE_WRITE | FILE_TXT | FILE_ANSI | FILE_COMMON | FILE_SHARE_READ);
   if(h == INVALID_HANDLE)
     {
      Print(StringFormat("[ROF] REPORT WRITE FAILED %s, error %d", RepPath(file), GetLastError()));
      return false;
     }
   if(FileSize(h) == 0)
      FileWriteString(h, header + "\r\n");
   FileSeek(h, 0, SEEK_END);
   FileWriteString(h, line + "\r\n");
   FileClose(h);
   return true;
  }

//--- overwrite a file with header + body
bool CsvWriteAll(const string file, const string header, const string body)
  {
   if(!InpWriteReports)
      return false;
   ResetLastError();
   int h = FileOpen(RepPath(file), FILE_WRITE | FILE_TXT | FILE_ANSI | FILE_COMMON | FILE_SHARE_READ);
   if(h == INVALID_HANDLE)
     {
      Print(StringFormat("[ROF] REPORT WRITE FAILED %s, error %d", RepPath(file), GetLastError()));
      return false;
     }
   FileWriteString(h, header + "\r\n");
   FileWriteString(h, body);
   FileClose(h);
   return true;
  }

void ReportDecision(const string event, const int dir, const int regime, const string reason, const string detail)
  {
   MqlTick tk;
   double spr = (SymbolInfoTick(_Symbol, tk) ? (tk.ask - tk.bid) / SymbolInfoDouble(_Symbol, SYMBOL_POINT) : -1.0);
   datetime now = TimeCurrent();
   CsvAppend("decisions.csv",
             "server_time,event,symbol,direction,regime,session,reason,detail,equity,spread_points",
             StringFormat("%s,%s,%s,%s,%s,%s,%s,%s,%s,%.0f", TS(now), event, _Symbol, DirName(dir),
                          RegimeName(regime), SessionName(now), CsvText(reason), CsvText(detail),
                          D2(AccountInfoDouble(ACCOUNT_EQUITY)), spr));
  }

void TrackDayEquity()
  {
   double eq = AccountInfoDouble(ACCOUNT_EQUITY);
   if(eq <= 0.0)
      return;
   if(g_dayMinEquity <= 0.0 || eq < g_dayMinEquity) g_dayMinEquity = eq;
   if(eq > g_dayMaxEquity) g_dayMaxEquity = eq;
  }

void ReportDayEnd(const datetime day, const double base, const double cashflow, const double endEq,
                  const bool limitHit, const int method)
  {
   double adj = base + cashflow;
   MqlDateTime dts;
   TimeToStruct(day, dts);
   if((dts.day_of_week == 0 || dts.day_of_week == 6) && MathAbs(endEq - adj) < 0.005 && !limitHit)
     {
      g_dayMinEquity = 0.0;   // rev3: no row for a weekend day without any P/L
      g_dayMaxEquity = 0.0;
      return;
     }
   double ddPct = (adj > 0.0 && g_dayMinEquity > 0.0) ? (adj - g_dayMinEquity) / adj * 100.0 : 0.0;
   CsvAppend("daily_equity.csv",
             "date,baseline_equity,cashflow,end_equity,daily_pnl,daily_pnl_pct,min_equity_seen,max_equity_seen,max_intraday_drawdown_pct,limit_hit,baseline_method,note",
             StringFormat("%s,%s,%s,%s,%s,%.3f,%s,%s,%.3f,%s,%d,%s", TimeToString(day, TIME_DATE), D2(base), D2(cashflow),
                          D2(endEq), D2(endEq - adj), (adj > 0.0 ? (endEq - adj) / adj * 100.0 : 0.0),
                          D2(g_dayMinEquity), D2(g_dayMaxEquity), ddPct, YN(limitHit), method,
                          "min/max equity only observed while the EA was running"));
   g_dayMinEquity = 0.0;
   g_dayMaxEquity = 0.0;
  }

int AggFind(Agg &a[], const string key)
  {
   for(int i = 0; i < ArraySize(a); i++)
      if(a[i].key == key)
         return i;
   int k = ArraySize(a);
   ArrayResize(a, k + 1);
   ZeroMemory(a[k]);
   a[k].key = key;
   return k;
  }

void AggAdd(Agg &a[], const string key, const double net, const double R, const bool hasR)
  {
   int i = AggFind(a, key);
   a[i].n++;
   a[i].net += net;
   if(net > 0.0)      { a[i].wins++; a[i].gp += net; }
   else if(net < 0.0) { a[i].losses++; a[i].gl += -net; }   // rev3 (L8): exactly 0 = breakeven, neither
   if(net < a[i].worst) a[i].worst = net;
   if(hasR) { a[i].nR++; a[i].sumR += R; }
  }

double CashflowBetween(const datetime &t[], const double &v[], const datetime from, const datetime to)
  {
   double s = 0.0;
   for(int i = 0; i < ArraySize(t); i++)
      if(t[i] > from && t[i] <= to)
         s += v[i];
   return s;
  }

string AggHeader() { return "period,trades,wins,losses,win_rate_pct,gross_profit,gross_loss,net,profit_factor,avg_R,largest_loss"; }

string AggRows(Agg &a[])
  {
   string s = "";
   for(int i = 0; i < ArraySize(a); i++)
      s += StringFormat("%s,%d,%d,%d,%.1f,%s,%s,%s,%s,%s,%s\r\n", CsvText(a[i].key), a[i].n, a[i].wins, a[i].losses,
                        (a[i].n > 0 ? 100.0 * a[i].wins / a[i].n : 0.0), D2(a[i].gp), D2(a[i].gl), D2(a[i].net),
                        (a[i].gl > 0.0 ? DoubleToString(a[i].gp / a[i].gl, 2) : "n/a"),
                        (a[i].nR > 0 ? DoubleToString(a[i].sumR / a[i].nR, 3) : "n/a"), D2(a[i].worst));
   return s;
  }

string ExitReasonCode(const long reason)
  {
   switch((int)reason)
     {
      case DEAL_REASON_SL:     return "SL_OR_TRAIL";
      case DEAL_REASON_TP:     return "TP";
      case DEAL_REASON_SO:     return "STOP_OUT";
      case DEAL_REASON_EXPERT: return "EA_CLOSE";
      case DEAL_REASON_CLIENT:
      case DEAL_REASON_MOBILE:
      case DEAL_REASON_WEB:    return "MANUAL";
     }
   return StringFormat("OTHER_%d", (int)reason);
  }

//--- Count REJECT rows per reason in decisions.csv (persisted across restarts)
string RejectionSummary()
  {
   if(!InpWriteReports)
      return "";
   int h = FileOpen(RepPath("decisions.csv"), FILE_READ | FILE_TXT | FILE_ANSI | FILE_COMMON | FILE_SHARE_READ | FILE_SHARE_WRITE);
   if(h == INVALID_HANDLE)
      return "";
   Agg a[];
   int signals = 0;
   while(!FileIsEnding(h))
     {
      string line = FileReadString(h);
      string p[];
      if(StringSplit(line, ',', p) < 7)
         continue;
      if(p[1] == "SIGNAL") signals++;
      if(p[1] == "REJECT" || p[1] == "NOT_OPENED")
         AggAdd(a, p[1] + ": " + p[6], 0.0, 0.0, false);
     }
   FileClose(h);
   string s = StringFormat("decisions,signals_recorded,%d\r\n", signals);
   for(int i = 0; i < ArraySize(a); i++)
      s += StringFormat("rejections,%s,%d\r\n", CsvText(a[i].key), a[i].n);
   return s;
  }

string DiagBlock(const string name, Agg &a[])
  {
   string s = "";
   for(int i = 0; i < ArraySize(a); i++)
      s += StringFormat("%s,%s,trades=%d win_rate=%.1f%% net=%s PF=%s avgR=%s\r\n", name, a[i].key, a[i].n,
                        (a[i].n > 0 ? 100.0 * a[i].wins / a[i].n : 0.0), D2(a[i].net),
                        (a[i].gl > 0 ? DoubleToString(a[i].gp / a[i].gl, 2) : "n/a"),
                        (a[i].nR > 0 ? DoubleToString(a[i].sumR / a[i].nR, 3) : "n/a"));
   return s;
  }

//--- Rebuild trades.csv, summaries and diagnostics from deal history
void GenerateReports()
  {
   if(!InpWriteReports)
      return;
   if(!HistorySelect(InpStatsFromDate, NowServer() + 60))
     {
      Print("[ROF] REPORTS not generated: deal history could not be selected");
      return;
     }
   ulong ids[];
   int   nIds = 0;
   int   nd = HistoryDealsTotal();
   for(int i = 0; i < nd; i++)
     {
      ulong d = HistoryDealGetTicket(i);
      if(d == 0)
         continue;
      long ent = HistoryDealGetInteger(d, DEAL_ENTRY);
      if(HistoryDealGetString(d, DEAL_SYMBOL) == _Symbol &&
         (ulong)HistoryDealGetInteger(d, DEAL_MAGIC) == InpMagicNumber &&
         (ent == DEAL_ENTRY_IN || ent == DEAL_ENTRY_INOUT))
         AddUnique(ids, nIds, (ulong)HistoryDealGetInteger(d, DEAL_POSITION_ID));
     }

   //--- cash flows (deposits, withdrawals, credit, bonus, corrections) for the drawdown %
   datetime cfT[];
   double   cfV[];
   int      ncf = 0;
   for(int i = 0; i < nd; i++)
     {
      ulong d = HistoryDealGetTicket(i);
      if(d == 0)
         continue;
      long ty = HistoryDealGetInteger(d, DEAL_TYPE);
      if(ty == DEAL_TYPE_BALANCE || ty == DEAL_TYPE_CREDIT || ty == DEAL_TYPE_BONUS || ty == DEAL_TYPE_CORRECTION)
        {
         ArrayResize(cfT, ncf + 1); ArrayResize(cfV, ncf + 1);
         cfT[ncf] = (datetime)HistoryDealGetInteger(d, DEAL_TIME);
         cfV[ncf] = HistoryDealGetDouble(d, DEAL_PROFIT);
         ncf++;
        }
     }

   //--- build closed, non-reversed records, sorted by close time
   PositionRecord recs[];
   int nr = 0, openCount = 0, reversedCount = 0;
   for(int i = 0; i < nIds; i++)
     {
      PositionRecord r;
      if(!BuildPositionRecord(ids[i], r))
         continue;
      if(r.reversed) { reversedCount++; continue; }
      if(!r.closed)  { openCount++; continue; }
      ArrayResize(recs, nr + 1);
      int k = nr - 1;
      while(k >= 0 && recs[k].closeTime > r.closeTime) { recs[k + 1] = recs[k]; k--; }
      recs[k + 1] = r;
      nr++;
     }

   double point = SymbolInfoDouble(_Symbol, SYMBOL_POINT);
   string body = "";
   Agg dayA[], weekA[], monA[], regA[], sesA[], dirA[], exitA[];
   double gp = 0, gl = 0, net = 0, sumR = 0, worst = 0, peak = 0, cum = 0, maxDD = 0, sumWin = 0, sumLoss = 0;
   double sumComm = 0, sumVol = 0;   // observed commission (deal history) vs InpCommissionRoundTurnPerLot
   int    flat = 0;
   int    wins = 0, losses = 0, nR = 0, cw = 0, cl = 0, maxCW = 0, maxCL = 0, overPlan = 0, overBudget = 0;
   double startBal = (nr > 0) ? BalanceAtTime(recs[0].openTime) : 0.0;
   double peakEq = startBal, maxDDPct = 0.0;

   for(int i = 0; i < nr; i++)
     {
      PositionRecord r = recs[i];
      bool   hasR = (r.expected > 0.0);
      double R    = hasR ? r.net / r.expected : 0.0;
      string slipTxt = "";   // blank = requested price not recorded by the server (e.g. tester market orders)
      if(r.reqPrice > 0.0 && r.avgFill > 0.0)
         slipTxt = DoubleToString((r.dir == 1 ? r.avgFill - r.reqPrice : r.reqPrice - r.avgFill) / point, 0);
      string exitCode = ExitReasonCode(r.lastExitReason);
      string reg = RegimeName(r.regime);
      string ses = SessionName(r.openTime);

      body += StringFormat("%I64u,%s,%s,%s,%.0f,%.2f,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%d,%d,%s\r\n",
                           r.id, DirName(r.dir), TS(r.openTime), TS(r.closeTime), (double)(r.closeTime - r.openTime) / 60.0,
                           r.volIn, Px(r.avgFill), Px(r.lastExitPrice), (r.reqPrice > 0 ? Px(r.reqPrice) : ""), slipTxt,
                           (r.initSL > 0 ? Px(r.initSL) : ""), (r.initTP > 0 ? Px(r.initTP) : ""),
                           D2(r.expected), D2(r.budget), D2(r.profit), D2(r.commission), D2(r.swap), D2(r.fee), D2(r.net),
                           (hasR ? DoubleToString(R, 3) : ""), exitCode, reg, ses, r.inDeals, r.outDeals,
                           (r.riskFromComment ? "recorded" : (hasR ? "estimated_from_order_sl" : "unknown")));

      sumComm += r.commission;
      sumVol  += r.volIn;
      net += r.net;
      if(r.net > 0.0)      { wins++; gp += r.net; sumWin += r.net; cw++; cl = 0; }
      else if(r.net < 0.0) { losses++; gl += -r.net; sumLoss += r.net; cl++; cw = 0; }
      else                 { flat++; }   // rev3 (L8): breakeven counts as neither win nor loss
      maxCW = MathMax(maxCW, cw);
      maxCL = MathMax(maxCL, cl);
      if(r.net < worst) worst = r.net;
      if(hasR) { nR++; sumR += R; }
      if(hasR && r.net < -r.expected * RISK_TOLERANCE) overPlan++;
      if(r.budget > 0.0 && r.net < -r.budget * RISK_TOLERANCE) overBudget++;
      cum += r.net;
      peak = MathMax(peak, cum);
      maxDD = MathMax(maxDD, peak - cum);
      if(startBal > 0.0)
        {
         double eq = startBal + cum + CashflowBetween(cfT, cfV, recs[0].openTime, r.closeTime);   // rev3 (L9)
         peakEq = MathMax(peakEq, eq);
         if(peakEq > 0.0) maxDDPct = MathMax(maxDDPct, (peakEq - eq) / peakEq * 100.0);
        }

      datetime ds = DayStartOf(r.closeTime);
      MqlDateTime st;
      TimeToStruct(ds, st);
      datetime ws = ds - ((st.day_of_week + 6) % 7) * 86400;
      AggAdd(dayA,  TimeToString(ds, TIME_DATE), r.net, R, hasR);
      AggAdd(weekA, "week of " + TimeToString(ws, TIME_DATE), r.net, R, hasR);
      AggAdd(monA,  StringFormat("%04d-%02d", st.year, st.mon), r.net, R, hasR);
      AggAdd(regA,  reg, r.net, R, hasR);
      AggAdd(sesA,  ses, r.net, R, hasR);
      AggAdd(dirA,  DirName(r.dir), r.net, R, hasR);
      AggAdd(exitA, exitCode, r.net, R, hasR);
     }

   CsvWriteAll("trades.csv",
               "position_id,direction,open_time,close_time,holding_minutes,volume,avg_entry,last_exit,requested_entry,entry_slippage_points,initial_sl,initial_tp,planned_risk,risk_budget,profit,commission,swap,fee,net,R_multiple,exit_reason,regime_at_entry,session_at_entry,deals_in,deals_out,risk_source",
               body);
   CsvWriteAll("summary_daily.csv",   AggHeader(), AggRows(dayA));
   CsvWriteAll("summary_weekly.csv",  AggHeader(), AggRows(weekA));
   CsvWriteAll("summary_monthly.csv", AggHeader(), AggRows(monA));

   double weeks = (nr > 0) ? MathMax(1.0, (double)(recs[nr - 1].closeTime - recs[0].openTime) / (7.0 * 86400.0)) : 0.0;
   string d = "";
   d += StringFormat("info,generated_server_time,%s\r\n", TS(TimeCurrent()));
   d += "info,source,deal history grouped by position id (statistics per complete position)\r\n";
   d += StringFormat("info,positions_closed,%d\r\ninfo,positions_open_excluded,%d\r\ninfo,reversed_positions_excluded,%d\r\n", nr, openCount, reversedCount);
   d += StringFormat("info,news_filter,%s\r\n", CsvText(NewsStatusText()));
   string cfgDiff;
   bool cfgOk = IsValidatedConfig(InpSignalTF, InpFastEMA, InpSlowEMA, InpDonchianBars, InpATRPeriod, InpStopATRMultiplier,
                                  InpRewardRisk, InpTrailATRMultiplier, InpUseBreakEven, InpMaxIncompleteWindowBars, InpMaxDataGapMin, cfgDiff);
   d += StringFormat("info,strategy_configuration,%s\r\n", (cfgOk ? "VALIDATED (research default)" : CsvText("UNVALIDATED: " + cfgDiff)));
   d += StringFormat("info,commission_input_round_turn_per_lot,%s\r\n", D2(InpCommissionRoundTurnPerLot));
   d += StringFormat("info,commission_observed_round_turn_per_lot,%s\r\n", (sumVol > 0.0 ? D2(-sumComm / sumVol) : "n/a (no closed trades)"));
   if(nr > 0)
     {
      d += StringFormat("overall,win_rate_pct,%.2f\r\n", 100.0 * wins / nr);
      d += StringFormat("overall,breakeven_trades,%d\r\n", flat);
      d += StringFormat("overall,profit_factor,%s\r\n", (gl > 0 ? DoubleToString(gp / gl, 3) : "n/a"));
      d += StringFormat("overall,net_profit,%s\r\n", D2(net));
      d += StringFormat("overall,gross_profit,%s\r\noverall,gross_loss,%s\r\n", D2(gp), D2(gl));
      d += StringFormat("overall,average_win,%s\r\n", (wins > 0 ? D2(sumWin / wins) : "n/a"));
      d += StringFormat("overall,average_loss,%s\r\n", (losses > 0 ? D2(sumLoss / losses) : "n/a"));
      d += StringFormat("overall,expectancy_per_trade,%s\r\n", D2(net / nr));
      d += StringFormat("overall,average_R,%s\r\n", (nR > 0 ? DoubleToString(sumR / nR, 3) : "n/a"));
      d += StringFormat("overall,trades_with_known_R,%d\r\n", nR);
      d += StringFormat("overall,max_consecutive_wins,%d\r\noverall,max_consecutive_losses,%d\r\n", maxCW, maxCL);
      d += StringFormat("overall,largest_loss,%s\r\n", D2(worst));
      d += StringFormat("overall,max_drawdown_closed_trades_money,%s\r\n", D2(maxDD));
      d += StringFormat("overall,max_drawdown_closed_trades_pct,%s\r\n", (startBal > 0 ? DoubleToString(maxDDPct, 2) : "n/a (start balance unknown)"));
      d += StringFormat("overall,trades_per_week,%.2f\r\n", nr / weeks);
      d += StringFormat("overall,first_entry,%s\r\noverall,last_exit,%s\r\n", TS(recs[0].openTime), TS(recs[nr - 1].closeTime));
      d += StringFormat("risk_exceptions,losses_beyond_planned_loss_x%.2f,%d\r\n", RISK_TOLERANCE, overPlan);
      d += StringFormat("risk_exceptions,losses_beyond_risk_budget_x%.2f,%d\r\n", RISK_TOLERANCE, overBudget);
     }
   d += DiagBlock("by_regime", regA) + DiagBlock("by_session", sesA) + DiagBlock("by_direction", dirA) + DiagBlock("by_exit_reason", exitA);
   d += RejectionSummary();
   CsvWriteAll("diagnostics.csv", "section,metric,value", d);
  }

//--- Compare the commission the broker ACTUALLY charged (deal history, open + close)
//--- with InpCommissionRoundTurnPerLot. The EA never changes the input itself: a
//--- mismatch is reported so the user can enter the broker's real value.
void CheckObservedCommission(const PositionRecord &r)
  {
   if(r.volIn <= 0.0)
      return;
   double observed = -r.commission / r.volIn;        // round turn per 1.00 lot (deal commission is negative)
   double feePerLot = -r.fee / r.volIn;
   double tol = MathMax(0.10, 0.10 * MathMax(observed, InpCommissionRoundTurnPerLot));
   if(MathAbs(observed - InpCommissionRoundTurnPerLot) > tol)
      Log(ROF_LOG_TRADES, StringFormat("COMMISSION MISMATCH on position #%I64u: broker charged %.2f per 1.00 lot round turn, InpCommissionRoundTurnPerLot = %.2f. Planned risk %s the real cost - set the input to the broker's value.",
                                       r.id, observed, InpCommissionRoundTurnPerLot,
                                       (observed > InpCommissionRoundTurnPerLot ? "UNDERSTATES" : "overstates")));
   if(feePerLot > 0.005)
      Log(ROF_LOG_TRADES, StringFormat("NOTE: broker also charged fees of %.2f per lot on position #%I64u (DEAL_FEE). Fees are NOT part of InpCommissionRoundTurnPerLot.",
                                       feePerLot, r.id));
  }

//+------------------------------------------------------------------+
//| TRADE EVENTS                                                     |
//+------------------------------------------------------------------+
#ifndef ROF_TEST_BUILD   // event handlers are excluded from the test build (tests/ROF_V3_Tests.mq5)
void OnTradeTransaction(const MqlTradeTransaction &trans,
                        const MqlTradeRequest &request,
                        const MqlTradeResult &result)
  {
   if(trans.type != TRADE_TRANSACTION_DEAL_ADD)
      return;

   ulong deal = trans.deal;
   if(deal == 0 || !HistoryDealSelect(deal))
      return;
   if(HistoryDealGetString(deal, DEAL_SYMBOL) != _Symbol)
      return;

   long   entry   = HistoryDealGetInteger(deal, DEAL_ENTRY);
   long   dtype   = HistoryDealGetInteger(deal, DEAL_TYPE);
   long   reason  = HistoryDealGetInteger(deal, DEAL_REASON);
   ulong  magic   = (ulong)HistoryDealGetInteger(deal, DEAL_MAGIC);
   ulong  posId   = (ulong)HistoryDealGetInteger(deal, DEAL_POSITION_ID);
   ulong  order   = (ulong)HistoryDealGetInteger(deal, DEAL_ORDER);
   double price   = HistoryDealGetDouble(deal, DEAL_PRICE);
   double volume  = HistoryDealGetDouble(deal, DEAL_VOLUME);
   double dealNet = HistoryDealGetDouble(deal, DEAL_PROFIT) + HistoryDealGetDouble(deal, DEAL_COMMISSION)
                  + HistoryDealGetDouble(deal, DEAL_SWAP)   + HistoryDealGetDouble(deal, DEAL_FEE);
   double point   = SymbolInfoDouble(_Symbol, SYMBOL_POINT);

   if(entry == DEAL_ENTRY_IN)
     {
      if(magic != InpMagicNumber)
         return;
      double requested = 0.0, reqVol = 0.0;
      if(order > 0 && HistoryOrderSelect(order))
        {
         requested = HistoryOrderGetDouble(order, ORDER_PRICE_OPEN);
         reqVol    = HistoryOrderGetDouble(order, ORDER_VOLUME_INITIAL);
        }
      string slipText = "n/a";
      if(requested > 0.0)
        {
         double slip = (dtype == DEAL_TYPE_BUY) ? (price - requested) / point : (requested - price) / point;
         slipText = StringFormat("%.0f pts (positive = worse)", slip);
        }
      Log(ROF_LOG_TRADES, StringFormat("FILL IN deal #%I64u position #%I64u %s %.2f lots at %s | requested %s | slippage %s%s | commission %.2f",
                                       deal, posId, (dtype == DEAL_TYPE_BUY ? "BUY" : "SELL"), volume, Px(price),
                                       (requested > 0.0 ? Px(requested) : "market"), slipText,
                                       (reqVol > 0.0 && volume < reqVol - 1e-8 ? StringFormat(" | PARTIAL FILL %.2f of %.2f", volume, reqVol) : ""),
                                       HistoryDealGetDouble(deal, DEAL_COMMISSION)));
      return;
     }

   if(entry == DEAL_ENTRY_INOUT)
     {
      PositionRecord rv;
      if(magic == InpMagicNumber || BuildPositionRecord(posId, rv))
         Log(ROF_LOG_TRADES, StringFormat("REVERSAL deal #%I64u on position #%I64u: %s %.2f lots at %s | deal net=%.2f | counted as a new entry; the position is excluded from result statistics",
                                          deal, posId, (dtype == DEAL_TYPE_BUY ? "BUY" : "SELL"), volume, Px(price), dealNet));
      return;
     }

   if(entry != DEAL_ENTRY_OUT && entry != DEAL_ENTRY_OUT_BY)
      return;

   PositionRecord r;
   if(!BuildPositionRecord(posId, r))
      return;   // not this EA's position

   if(r.reversed)
     {
      Log(ROF_LOG_TRADES, StringFormat("CLOSE deal #%I64u on REVERSED position #%I64u: %.2f lots at %s | deal net=%.2f | excluded from result statistics",
                                       deal, posId, volume, Px(price), dealNet));
      if(r.closed)
         DeleteRiskRecord(posId);
      return;
     }

   string reasonText = DealReasonText(reason);
   if(reason == DEAL_REASON_EXPERT && g_pendingCloseReason != "")
      reasonText += " (" + g_pendingCloseReason + ")";

   string slipText = "";
   if(reason == DEAL_REASON_SL && posId == g_trackPosId && g_trackSL > 0.0)
     {
      // exit deal SELL closes a BUY (worse = lower); exit deal BUY closes a SELL (worse = higher)
      double slip = (dtype == DEAL_TYPE_SELL) ? (g_trackSL - price) / point : (price - g_trackSL) / point;
      slipText = StringFormat(" | SL=%s, stop slippage=%.0f pts", Px(g_trackSL), slip);
     }

   if(!r.closed)
     {
      Log(ROF_LOG_TRADES, StringFormat("PARTIAL CLOSE position #%I64u: %.2f lots at %s | reason=%s | deal net=%.2f | remaining %.2f of %.2f lots%s",
                                       posId, volume, Px(price), reasonText, dealNet,
                                       r.volIn - r.volOut, r.volIn, slipText));
      return;
     }

   string rText = (r.expected > 0.0) ? StringFormat("%.2f%s", r.net / r.expected, (r.riskFromComment ? "" : " (estimated)")) : "n/a";
   string warn  = "";
   if(r.expected > 0.0 && r.net < -r.expected * RISK_TOLERANCE)
      warn += StringFormat(" | WARNING: loss %.2f exceeded planned loss %.2f (gap or slippage beyond stop)", -r.net, r.expected);
   if(r.budget > 0.0 && r.net < -r.budget * RISK_TOLERANCE)
      warn += StringFormat(" | WARNING: loss exceeded the %.2f%% risk budget of %.2f", InpRiskPercent, r.budget);

   Log(ROF_LOG_TRADES, StringFormat("POSITION CLOSED #%I64u %s %.2f lots | avg entry %s, last exit %s | reason=%s | net over all deals=%.2f | planned loss=%.2f | R=%s | deals in/out=%d/%d%s%s | daily P/L=%.2f%%",
                                    posId, DirName(r.dir), r.volIn, Px(r.avgFill), Px(price), reasonText,
                                    r.net, r.expected, rText, r.inDeals, r.outDeals, slipText, warn,
                                    -DailyLossPct()));
   DeleteRiskRecord(posId);
   g_pendingCloseReason = "";
   CheckObservedCommission(r);
   GenerateReports();   // history-based: trades.csv and summaries rebuilt after every close
  }

#endif // ROF_TEST_BUILD

//+------------------------------------------------------------------+
//| SESSION SUMMARY                                                  |
//+------------------------------------------------------------------+
void PrintSessionSummary()
  {
   int total = 0;
   for(int i = 0; i < RG_COUNT; i++)
      total += g_regBars[i];

   Print("[ROF] ================= ROF V3.00 SUMMARY =================");
   Print("[ROF] Signal statistics below cover this EA session only; trade results come from deal history.");
   if(total > 0)
      for(int i = 0; i < RG_COUNT; i++)
         Print(StringFormat("[ROF] %s bars in regime %s: %d (%.1f%%)", EnumToString(InpSignalTF), RegimeName(i),
                            g_regBars[i], 100.0 * g_regBars[i] / total));
   Print(StringFormat("[ROF] Breakout signals: buy %d, sell %d | trades opened this session: buy %d, sell %d",
                      g_setupBuy, g_setupSell, g_openBuy, g_openSell));
   for(int i = 0; i < REJ_COUNT; i++)
      if(g_rej[i] > 0)
         Print(StringFormat("[ROF] Signals rejected - %s: %d", RejectName(i), g_rej[i]));

   PrintTradeStatistics();
   if(InpWriteReports)
      Print("[ROF] CSV reports: terminal Common\\Files\\", g_repDir);
   Print("[ROF] ========================================================");
  }

#ifndef ROF_TEST_BUILD   // event handlers are excluded from the test build (tests/ROF_V3_Tests.mq5)
//+------------------------------------------------------------------+
//| Expert initialisation                                            |
//+------------------------------------------------------------------+
int OnInit()
  {
   string err = "";

   if(InpRiskPercent <= 0.0 || InpRiskPercent > HARD_MAX_RISK_PCT)
      err = StringFormat("InpRiskPercent must be > 0 and <= %.2f", HARD_MAX_RISK_PCT);
   else if(InpDailyLossLimitPct <= 0.0 || InpDailyLossLimitPct > HARD_MAX_DAILY_LOSS_PCT)
      err = StringFormat("InpDailyLossLimitPct must be > 0 and <= %.2f", HARD_MAX_DAILY_LOSS_PCT);
   else if(InpMaxTradesPerDay < 1 || InpMaxTradesPerDay > HARD_MAX_TRADES_PER_DAY)
      err = StringFormat("InpMaxTradesPerDay must be 1..%d", HARD_MAX_TRADES_PER_DAY);
   else if(InpMaxLotLimit <= 0.0 || InpMaxLotLimit > HARD_MAX_LOTS)
      err = StringFormat("InpMaxLotLimit must be > 0 and <= %.2f", HARD_MAX_LOTS);
   else if(InpCommissionRoundTurnPerLot < 0.0)
      err = "InpCommissionRoundTurnPerLot cannot be negative";
   else if(InpMaxSpreadPoints <= 0 || InpMaxSpreadStopPct <= 0.0 || InpDeviationPoints < 0)
      err = "spread / deviation inputs are invalid";
   else if(InpEntryStartHour < 0 || InpEntryStartHour > 23 ||
           InpEntryEndHour <= InpEntryStartHour || InpEntryEndHour > 24)
      err = "entry hours must satisfy 0 <= start < end <= 24";
   else if(InpFridayLastEntryHour < 0 || InpFridayLastEntryHour > 23 ||
           InpFridayCloseHour < 0 || InpFridayCloseHour > 23 ||
           InpFridayCloseMinute < 0 || InpFridayCloseMinute > 59)
      err = "Friday protection times are invalid";
   else if(InpFridaySessionBufferMin < 0 || InpFridaySessionBufferMin > 180 ||
           InpFridayStaleTickMin < 1 || InpFridayStaleTickMin > 120)
      err = "Friday buffer must be 0..180 min and stale-tick limit 1..120 min";
   else if(InpFastEMA <= 0 || InpSlowEMA <= InpFastEMA || InpDonchianBars < 5 || InpATRPeriod <= 0)
      err = "indicator periods are invalid (fast EMA < slow EMA, Donchian >= 5)";
   else if(PeriodSeconds(InpSignalTF) < PeriodSeconds(PERIOD_M15) || PeriodSeconds(InpSignalTF) > PeriodSeconds(PERIOD_D1))
      err = "signal timeframe must be between M15 and D1";
   else if(InpStopATRMultiplier <= 0.0 || InpRewardRisk <= 0.0 || InpTrailATRMultiplier < 0.0 || InpBreakEvenR <= 0.0)
      err = "stop / reward / trail / break-even inputs are invalid";
   else if(InpEntryWindowMin < 5 || InpEntryWindowMin > PeriodSeconds(InpSignalTF) / 60)
      err = "entry window must be at least 5 minutes and at most one signal bar";
   else if(InpNewsMinutesBefore < 0 || InpNewsMinutesAfter < 0)
      err = "news window minutes cannot be negative";
   else if(InpMinGoldPrice <= 0.0 || InpMaxGoldPrice <= InpMinGoldPrice)
      err = "gold price range must satisfy 0 < InpMinGoldPrice < InpMaxGoldPrice";
   else if(InpMaxIncompleteWindowBars < 0 || InpMaxIncompleteWindowBars > InpDonchianBars)
      err = "InpMaxIncompleteWindowBars must be 0..InpDonchianBars";
   else if(InpMaxDataGapMin < 5 || InpMaxDataGapMin > 240)
      err = "InpMaxDataGapMin must be 5..240";
   else if(InpReopenSpreadPoints <= 0 || InpReopenWindowMin < 0 || InpReopenWindowMin > 240)
      err = "InpReopenSpreadPoints must be > 0 and InpReopenWindowMin 0..240";
   else if(InpMaxCloseDelaySec < 0 || InpMaxCloseDelaySec > HARD_MAX_CLOSE_DELAY_SEC)
      err = StringFormat("InpMaxCloseDelaySec must be 0..%d", HARD_MAX_CLOSE_DELAY_SEC);
   else if(InpBackstopLossPct <= InpDailyLossLimitPct || InpBackstopLossPct > HARD_MAX_BACKSTOP_PCT)
      err = StringFormat("InpBackstopLossPct must be > InpDailyLossLimitPct and <= %.2f", HARD_MAX_BACKSTOP_PCT);

   if(err != "")
     {
      Print("[ROF] INIT FAILED: ", err);
      return INIT_PARAMETERS_INCORRECT;
     }

   //--- Only the researched configuration may run unless the user explicitly opts in.
   string cfgDiff;
   bool cfgValidated = IsValidatedConfig(InpSignalTF, InpFastEMA, InpSlowEMA, InpDonchianBars, InpATRPeriod,
                                         InpStopATRMultiplier, InpRewardRisk, InpTrailATRMultiplier,
                                         InpUseBreakEven, InpMaxIncompleteWindowBars, InpMaxDataGapMin, cfgDiff);
   if(!cfgValidated && !InpAllowUnvalidatedConfig)
     {
      Print("[ROF] INIT FAILED: UNVALIDATED strategy configuration: ", cfgDiff,
            "Only the researched H4 configuration has evidence. To run anything else (research / testing only) set InpAllowUnvalidatedConfig = true.");
      return INIT_PARAMETERS_INCORRECT;
     }
   if(!cfgValidated)
      Print("[ROF] *** WARNING: UNVALIDATED CONFIGURATION (", cfgDiff, ") - NO research evidence supports these settings. Results must not be presented as validated. ***");

   string symWhy = "";
   if(!ValidateSymbolStatic(symWhy))
     {
      Print("[ROF] INIT FAILED - SYMBOL CHECK: ", symWhy);
      return INIT_FAILED;
     }

   hSigFast = iMA(_Symbol, InpSignalTF, InpFastEMA, 0, MODE_EMA, PRICE_CLOSE);
   hSigSlow = iMA(_Symbol, InpSignalTF, InpSlowEMA, 0, MODE_EMA, PRICE_CLOSE);
   hSigATR  = iATR(_Symbol, InpSignalTF, InpATRPeriod);
   hH1ADX   = iADX(_Symbol, PERIOD_H1, 14);
   hH1ATR   = iATR(_Symbol, PERIOD_H1, 14);

   if(hSigFast == INVALID_HANDLE || hSigSlow == INVALID_HANDLE || hSigATR == INVALID_HANDLE ||
      hH1ADX == INVALID_HANDLE || hH1ATR == INVALID_HANDLE)
     {
      Print("[ROF] INIT FAILED: could not create indicator handles, error ", GetLastError());
      return INIT_FAILED;
     }

   trade.SetExpertMagicNumber(InpMagicNumber);
   trade.SetDeviationInPoints((ulong)InpDeviationPoints);
   trade.SetTypeFillingBySymbol(_Symbol);
   trade.LogLevel(LOG_LEVEL_ERRORS);

   //--- Netting accounts: an EA order could reduce or reverse another position on the
   //--- same symbol, so the one-position rule is raised to at least the symbol level.
   g_scope   = InpPositionScope;
   g_netting = (AccountInfoInteger(ACCOUNT_MARGIN_MODE) != ACCOUNT_MARGIN_MODE_RETAIL_HEDGING);
   if(g_netting && g_scope == SCOPE_EA_SYMBOL)
     {
      g_scope = SCOPE_SYMBOL;
      Print("[ROF] WARNING: netting account - one-position rule raised from 'this EA' to 'any position on this symbol' to prevent reducing or reversing other positions");
     }

   ArrayInitialize(g_rej, 0);
   ArrayInitialize(g_regBars, 0);
   g_repDir      = "";
   RepPath("");   // fixes the report folder name
   g_dayStart    = 0;
   g_sameDaySeen = false;
   //--- TimeCurrent() can be stale right after a terminal start; use the later clock
   RefreshDailyState(true, (datetime)MathMax((long)TimeCurrent(), (long)TimeTradeServer()));
   ComputeFridayCloseTime();
   LoadDeferState();
   RestoreEmergencyState();
   g_riskCleanupDone = false;   // cleanup runs from ServiceHousekeeping once positions are reliably loaded
   CheckSymbolPrice();   // may defer to first tick if no price yet
   if(g_symbolBlocked)
      return INIT_FAILED;

   ResetLastError();
   g_timerOk = EventSetTimer(TIMER_SECONDS);
   if(!g_timerOk)
      Print(StringFormat("[ROF] ERROR: EventSetTimer(%d) failed, error %d. Daily-loss and weekend protections will run on ticks only; NEW ENTRIES ARE BLOCKED until the timer is established (retried every %d s).",
                         TIMER_SECONDS, GetLastError(), TIMER_RETRY_SECONDS));
   g_lastTimerRetry = TimeCurrent();

   long execMode = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_EXEMODE);
   string execText = (execMode == SYMBOL_TRADE_EXECUTION_INSTANT  ? "Instant"  :
                      execMode == SYMBOL_TRADE_EXECUTION_MARKET   ? "Market"   :
                      execMode == SYMBOL_TRADE_EXECUTION_EXCHANGE ? "Exchange" :
                      execMode == SYMBOL_TRADE_EXECUTION_REQUEST  ? "Request"  : "Unknown");
   long fm = SymbolInfoInteger(_Symbol, SYMBOL_FILLING_MODE);

   Print(StringFormat("[ROF] V3.00 initialised on %s | chart %s | execution=%s | filling: FOK=%s IOC=%s | digits=%d tick size=%s tick value=%.4f | stops level=%d pts freeze=%d pts | volume min/step/max=%.2f/%.2f/%.2f | contract size=%.2f | account currency=%s",
                      _Symbol, EnumToString((ENUM_TIMEFRAMES)_Period), execText,
                      YN((fm & SYMBOL_FILLING_FOK) != 0), YN((fm & SYMBOL_FILLING_IOC) != 0),
                      _Digits, DoubleToString(SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE), _Digits),
                      SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE),
                      (int)SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL),
                      (int)SymbolInfoInteger(_Symbol, SYMBOL_TRADE_FREEZE_LEVEL),
                      SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN),
                      SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP),
                      SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX),
                      SymbolInfoDouble(_Symbol, SYMBOL_TRADE_CONTRACT_SIZE),
                      AccountInfoString(ACCOUNT_CURRENCY)));
   Print(StringFormat("[ROF] Strategy: %s close beyond %d-bar channel with EMA%d/EMA%d trend | SL %.2f x ATR%d, TP %.2fR, trail %.2f x ATR (0=off), break-even %s | entry window %d min",
                      EnumToString(InpSignalTF), InpDonchianBars, InpFastEMA, InpSlowEMA, InpStopATRMultiplier, InpATRPeriod,
                      InpRewardRisk, InpTrailATRMultiplier, (InpUseBreakEven ? StringFormat("at %.1fR", InpBreakEvenR) : "off"),
                      InpEntryWindowMin));
   Print(StringFormat("[ROF] Risk %.2f%%/trade | daily limit %.2f%% (close on breach=%s, persist=%s) | max %d EA entries/day | max %.2f lots | one-position rule: %s | account: %s | timer: %s",
                      InpRiskPercent, InpDailyLossLimitPct, YN(InpCloseOnDailyLimit), YN(InpPersistDailyState),
                      InpMaxTradesPerDay, InpMaxLotLimit, ScopeName(), (g_netting ? "netting" : "hedging"),
                      (g_timerOk ? "running" : "FAILED")));
   Print(StringFormat("[ROF] Daily-limit forced close (H1): abnormal spread > %d pts, deferral only within %d min of a market reopen, max %d s, emergency backstop %.2f%% | PROVISIONAL values - calibrate on OneRoyal (see report)",
                      InpReopenSpreadPoints, InpReopenWindowMin, InpMaxCloseDelaySec, InpBackstopLossPct));
   Print(StringFormat("[ROF] Broker swap: long %.2f short %.2f (mode %d, triple-swap day %d) - swap is NOT included in planned risk; it is reported per trade",
                      SymbolInfoDouble(_Symbol, SYMBOL_SWAP_LONG), SymbolInfoDouble(_Symbol, SYMBOL_SWAP_SHORT),
                      (int)SymbolInfoInteger(_Symbol, SYMBOL_SWAP_MODE), (int)SymbolInfoInteger(_Symbol, SYMBOL_SWAP_ROLLOVER3DAYS)));
   Print(StringFormat("[ROF] Commission in sizing: %.2f per 1.00 lot ROUND TURN (open + close). OrderCalcProfit excludes commission, so it is counted once. Swap is NOT included in planned risk.",
                      InpCommissionRoundTurnPerLot));
   if(InpCommissionRoundTurnPerLot == 0.0)
      Print("[ROF] WARNING: InpCommissionRoundTurnPerLot = 0 - planned risk assumes NO commission. Confirm with the broker; every closed trade is checked against the commission actually charged (COMMISSION MISMATCH warning).");
   Print("[ROF] Strategy configuration: ", (cfgValidated ? "VALIDATED (research default)" : "UNVALIDATED - research/testing only"));
   Print(StringFormat("[ROF] Gold price plausibility range: %.0f - %.0f USD/oz | base currency %s, profit currency %s, contract size %.2f",
                      InpMinGoldPrice, InpMaxGoldPrice, SymbolInfoString(_Symbol, SYMBOL_CURRENCY_BASE),
                      SymbolInfoString(_Symbol, SYMBOL_CURRENCY_PROFIT), SymbolInfoDouble(_Symbol, SYMBOL_TRADE_CONTRACT_SIZE)));
   Print(StringFormat("[ROF] Entries %02d:00-%02d:00 server | Friday protection=%s: last entry %s, close %s (configured %02d:%02d, broker Friday session end %s, buffer %d min), stale-tick close after %d min",
                      InpEntryStartHour, InpEntryEndHour, YN(InpFridayProtection),
                      MinToText(FridayEntryCutoffMin()), MinToText(g_fridayCloseMin),
                      InpFridayCloseHour, InpFridayCloseMinute, MinToText(g_fridaySessionEndMin),
                      InpFridaySessionBufferMin, InpFridayStaleTickMin));
   if(!InpCloseOnDailyLimit)
      Print("[ROF] WARNING: InpCloseOnDailyLimit=false - after the daily limit is hit, new entries are blocked but an open EA position is NOT closed (it remains limited by its stop loss).");
   RefreshNews();
   Print("[ROF] News protection: ", NewsStatusText());
   Print("[ROF] Weekend protection reduces but cannot guarantee zero weekend exposure (no ticks, early close or rejected close requests).");
   Print("[ROF] The 0.5% risk is a PLANNED figure at the stop price; gaps and slippage can exceed it (reported as risk exceptions).");
   Print("[ROF] Research and demo testing only. Backtest evidence is weak; no profitability is guaranteed.");

   return INIT_SUCCEEDED;
  }

//+------------------------------------------------------------------+
//| Expert deinitialisation                                          |
//+------------------------------------------------------------------+
void OnDeinit(const int reason)
  {
   EventKillTimer();
   SaveDailyState();
   GenerateReports();
   PrintSessionSummary();

   if(hSigFast != INVALID_HANDLE) IndicatorRelease(hSigFast);
   if(hSigSlow != INVALID_HANDLE) IndicatorRelease(hSigSlow);
   if(hSigATR  != INVALID_HANDLE) IndicatorRelease(hSigATR);
   if(hH1ADX   != INVALID_HANDLE) IndicatorRelease(hH1ADX);
   if(hH1ATR   != INVALID_HANDLE) IndicatorRelease(hH1ATR);
  }

//+------------------------------------------------------------------+
//| Timer: protections keep running when no ticks arrive             |
//| Note: account equity itself only changes when prices arrive.     |
//+------------------------------------------------------------------+
void OnTimer()
  {
   if(g_symbolBlocked)
      return;

   datetime now = TimeTradeServer();
   RefreshDailyState(false, now);
   RetryBaselineIfNeeded(now);
   UpdateCashflow(false, now);
   TrackDayEquity();
   CheckDailyLossProtection();
   ServiceEmergencyClose();
   EnforcePositionInvariants();
   ServiceHousekeeping();
   WeekendProtection(now);
  }

void RetryTimerIfNeeded(const datetime now)
  {
   if(g_timerOk || now - g_lastTimerRetry < TIMER_RETRY_SECONDS)
      return;
   g_lastTimerRetry = now;
   ResetLastError();
   g_timerOk = EventSetTimer(TIMER_SECONDS);
   if(g_timerOk)
      Log(ROF_LOG_TRADES, "TIMER established - timer-driven protections running, entries no longer blocked by the timer check");
   else
      Log(ROF_LOG_TRADES, StringFormat("ERROR: EventSetTimer retry failed, error %d - entries remain blocked", GetLastError()));
  }

//+------------------------------------------------------------------+
//| Main tick handler                                                |
//+------------------------------------------------------------------+
void OnTick()
  {
   if(!g_symbolPriceChecked)
      CheckSymbolPrice();
   if(g_symbolBlocked)
      return;

   //--- Protections on EVERY tick (also run from OnTimer)
   datetime now = TimeCurrent();
   TrackMarketReopen(now);
   RetryTimerIfNeeded(now);
   RefreshDailyState(false, now);
   RetryBaselineIfNeeded(now);
   UpdateCashflow(false, now);
   TrackDayEquity();
   CheckDailyLossProtection();
   ServiceEmergencyClose();
   TrackOpenPosition();
   VerifyUnverifiedPosition();
   EnforcePositionInvariants();
   ServiceHousekeeping();
   WeekendProtection(now);

   //--- Everything below runs once per new M5 bar, on completed bars only
   datetime m5Bar = iTime(_Symbol, PERIOD_M5, 0);
   if(m5Bar == 0 || m5Bar == g_lastM5Bar)
      return;
   g_lastM5Bar = m5Bar;

   string why;
   if(!HistoryReady(why))
     {
      if(TimeCurrent() - g_lastHistoryLog >= 3600)
        {
         Log(ROF_LOG_TRADES, "WAITING FOR HISTORY: " + why);
         g_lastHistoryLog = TimeCurrent();
        }
      return;
     }

   ManageOpenPositions();   // trailing stop / optional break-even (completed M5 bar)

   string regimeDetail;
   int regime = ClassifyRegime(regimeDetail);
   TrackRegime(regime, regimeDetail);

   double   atr = 0.0;
   datetime setupTime = 0;
   string   setupDetail;
   int dir = CheckSignal(atr, setupTime, setupDetail);
   if(dir == 0)
     {
      Log(ROF_LOG_DEBUG, "No signal: " + setupDetail);
      return;
     }

   //--- a signal is reported once per signal bar (it stays valid for the entry window)
   static datetime lastReportedSetup = 0;
   bool firstSight = (setupTime != lastReportedSetup);
   if(firstSight)
     {
      lastReportedSetup = setupTime;
      if(dir == 1) g_setupBuy++; else g_setupSell++;
      Log(ROF_LOG_SIGNALS, StringFormat("SIGNAL %s | regime %s | %s", DirName(dir), RegimeName(regime), setupDetail));
      ReportDecision("SIGNAL", dir, regime, "", setupDetail);
     }

   string guardDetail;
   static int lastRej = -1;
   if(firstSight)
      lastRej = -1;
   int rej = EntryGuards(atr, setupTime, guardDetail);
   if(rej >= 0)
     {
      if(rej != lastRej && (rej != REJ_SAME_SETUP || firstSight))   // once per signal and reason
        {
         lastRej = rej;
         g_rej[rej]++;
         Log(ROF_LOG_SIGNALS, StringFormat("REJECTED %s [%s]: %s", DirName(dir), RejectName(rej), guardDetail));
         ReportDecision("REJECT", dir, regime, RejectName(rej), guardDetail);
        }
      return;
     }

   if(!OpenTrade(dir, atr, setupTime, regime))
     {
      string cls = "order failed or not confirmed";
      if(StringFind(g_lastLogMsg, "below broker minimum") >= 0) cls = "risk volume below minimum lot (not forced)";
      else if(StringFind(g_lastLogMsg, "margin") >= 0)          cls = "insufficient margin";
      else if(StringFind(g_lastLogMsg, "spread") >= 0)          cls = "spread too high at send";
      else if(StringFind(g_lastLogMsg, "position") >= 0)        cls = "position limit at send";
      static string lastCls = "";
      static datetime lastClsSetup = 0;
      if(cls != lastCls || setupTime != lastClsSetup)   // once per signal and reason
         ReportDecision("NOT_OPENED", dir, regime, cls, g_lastLogMsg);
      lastCls = cls;
      lastClsSetup = setupTime;
     }
  }
//+------------------------------------------------------------------+
#endif // ROF_TEST_BUILD
