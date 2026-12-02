//+------------------------------------------------------------------+
//| ROF_BrokerProbe.mq5 - READ-ONLY broker check for ROF Gold V3     |
//| Script: runs once on the chart's symbol, sends NO orders.        |
//| Writes MQL5\Files\ROF_BrokerProbe_<server>_<symbol>.txt and      |
//| prints the same lines to the Experts log.                        |
//| Reports: account, contract specification, swaps, weekly session  |
//| template, M1 history depth, real M1 gaps (break / DST / holiday) |
//| and tick spreads around the daily reopen (for H1 calibration).   |
//+------------------------------------------------------------------+
#property script_show_inputs
#property strict

input int InpGapDays    = 400;  // days of M1 history scanned for gaps
input int InpMinGapMin  = 10;   // report M1 gaps of at least this many minutes
input int InpSpreadDays = 30;   // days of ticks used for spread statistics

int    g_fh = INVALID_HANDLE;
void Out(const string s) { Print(s); if(g_fh != INVALID_HANDLE) FileWrite(g_fh, s); }
string DayName(int d) { string n[] = {"SUN","MON","TUE","WED","THU","FRI","SAT"}; return n[d]; }
string HM(long s) { return StringFormat("%02d:%02d", (int)(s / 3600), (int)(s % 3600 / 60)); }

double Pct(double &a[], double p)
  {
   int n = ArraySize(a);
   if(n == 0) return 0;
   ArraySort(a);
   int k = (int)MathFloor(p * (n - 1));
   return a[k];
  }

void Spec()
  {
   string s = _Symbol;
   Out(StringFormat("ACCOUNT server=%s company=%s login=%I64d currency=%s leverage=1:%I64d balance=%.2f margin_mode=%s trade_allowed=%s",
       AccountInfoString(ACCOUNT_SERVER), AccountInfoString(ACCOUNT_COMPANY), AccountInfoInteger(ACCOUNT_LOGIN),
       AccountInfoString(ACCOUNT_CURRENCY), AccountInfoInteger(ACCOUNT_LEVERAGE), AccountInfoDouble(ACCOUNT_BALANCE),
       EnumToString((ENUM_ACCOUNT_MARGIN_MODE)AccountInfoInteger(ACCOUNT_MARGIN_MODE)),
       (bool)AccountInfoInteger(ACCOUNT_TRADE_ALLOWED) ? "yes" : "no"));
   string gold = "";
   for(int i = 0; i < SymbolsTotal(false); i++)
     {
      string n = SymbolName(i, false);
      string u = n; StringToUpper(u);
      if(StringFind(u, "XAU") >= 0 || StringFind(u, "GOLD") >= 0) gold += n + " ";
     }
   Out("GOLD SYMBOLS on server: " + gold);
   Out(StringFormat("SYMBOL %s desc=%s path=%s", s, SymbolInfoString(s, SYMBOL_DESCRIPTION), SymbolInfoString(s, SYMBOL_PATH)));
   Out(StringFormat("SPEC digits=%d point=%g contract=%g tick_size=%g tick_value=%g profit_ccy=%s margin_ccy=%s",
       (int)SymbolInfoInteger(s, SYMBOL_DIGITS), SymbolInfoDouble(s, SYMBOL_POINT), SymbolInfoDouble(s, SYMBOL_TRADE_CONTRACT_SIZE),
       SymbolInfoDouble(s, SYMBOL_TRADE_TICK_SIZE), SymbolInfoDouble(s, SYMBOL_TRADE_TICK_VALUE),
       SymbolInfoString(s, SYMBOL_CURRENCY_PROFIT), SymbolInfoString(s, SYMBOL_CURRENCY_MARGIN)));
   Out(StringFormat("VOLUME min=%g max=%g step=%g limit=%g", SymbolInfoDouble(s, SYMBOL_VOLUME_MIN),
       SymbolInfoDouble(s, SYMBOL_VOLUME_MAX), SymbolInfoDouble(s, SYMBOL_VOLUME_STEP), SymbolInfoDouble(s, SYMBOL_VOLUME_LIMIT)));
   Out(StringFormat("STOPS stops_level=%d freeze_level=%d spread_now=%d spread_float=%s",
       (int)SymbolInfoInteger(s, SYMBOL_TRADE_STOPS_LEVEL), (int)SymbolInfoInteger(s, SYMBOL_TRADE_FREEZE_LEVEL),
       (int)SymbolInfoInteger(s, SYMBOL_SPREAD), (bool)SymbolInfoInteger(s, SYMBOL_SPREAD_FLOAT) ? "yes" : "no"));
   Out(StringFormat("EXECUTION trade_mode=%s exec_mode=%s filling_flags=%d calc_mode=%s",
       EnumToString((ENUM_SYMBOL_TRADE_MODE)SymbolInfoInteger(s, SYMBOL_TRADE_MODE)),
       EnumToString((ENUM_SYMBOL_TRADE_EXECUTION)SymbolInfoInteger(s, SYMBOL_TRADE_EXEMODE)),
       (int)SymbolInfoInteger(s, SYMBOL_FILLING_MODE),
       EnumToString((ENUM_SYMBOL_CALC_MODE)SymbolInfoInteger(s, SYMBOL_TRADE_CALC_MODE))));
   double m = 0;
   double ask = SymbolInfoDouble(s, SYMBOL_ASK);
   bool okM = OrderCalcMargin(ORDER_TYPE_BUY, s, 0.01, ask, m);
   Out(StringFormat("MARGIN for 0.01 lot at ask %g = %s", ask, okM ? DoubleToString(m, 2) : "n/a"));
   Out(StringFormat("SWAP mode=%s long=%g short=%g triple_day=%s",
       EnumToString((ENUM_SYMBOL_SWAP_MODE)SymbolInfoInteger(s, SYMBOL_SWAP_MODE)),
       SymbolInfoDouble(s, SYMBOL_SWAP_LONG), SymbolInfoDouble(s, SYMBOL_SWAP_SHORT),
       EnumToString((ENUM_DAY_OF_WEEK)SymbolInfoInteger(s, SYMBOL_SWAP_ROLLOVER3DAYS))));
   Out("NOTE commission is not exposed by the MQL5 symbol API - read it from the broker's contract page or a closed deal.");
  }

void Sessions()
  {
   for(int d = 0; d < 7; d++)
     {
      string s = "SESSIONS " + DayName(d) + ":";
      datetime f, t;
      for(uint i = 0; i < 10; i++)
        {
         if(!SymbolInfoSessionTrade(_Symbol, (ENUM_DAY_OF_WEEK)d, i, f, t)) break;
         s += " trade[" + HM((long)f) + "-" + HM((long)t) + "]";
        }
      for(uint i = 0; i < 10; i++)
        {
         if(!SymbolInfoSessionQuote(_Symbol, (ENUM_DAY_OF_WEEK)d, i, f, t)) break;
         s += " quote[" + HM((long)f) + "-" + HM((long)t) + "]";
        }
      Out(s);
     }
  }

int LoadM1(const datetime from, const datetime to, MqlRates &r[])
  {
   int n = -1;
   for(int k = 0; k < 30 && !IsStopped(); k++)       // history may still be downloading
     {
      n = CopyRates(_Symbol, PERIOD_M1, from, to, r);
      if(n > 0 && r[0].time <= from + 7 * 86400) break;
      Sleep(1000);
     }
   return n;
  }

void Gaps()
  {
   datetime first = (datetime)SeriesInfoInteger(_Symbol, PERIOD_M1, SERIES_FIRSTDATE);
   datetime sfirst = (datetime)SeriesInfoInteger(_Symbol, PERIOD_M1, SERIES_SERVER_FIRSTDATE);
   Out(StringFormat("HISTORY M1 first_local=%s first_server=%s", TimeToString(first), TimeToString(sfirst)));
   datetime to = TimeTradeServer(), from = to - (datetime)InpGapDays * 86400;
   MqlRates r[];
   int n = LoadM1(from, to, r);
   if(n <= 1) { Out(StringFormat("GAPS no M1 data (n=%d, err=%d)", n, GetLastError())); return; }
   Out(StringFormat("GAPS M1 bars=%d from %s to %s, listing gaps >= %d min (server time)", n,
       TimeToString(r[0].time), TimeToString(r[n - 1].time), InpMinGapMin));
   //--- histogram of daily-break shapes (start->end clock times) + every non-standard gap
   string shapes[]; int counts[];
   for(int i = 1; i < n; i++)
     {
      long g = (long)(r[i].time - r[i - 1].time) - 60;
      if(g < InpMinGapMin * 60) continue;
      datetime a = r[i - 1].time + 60, b = r[i].time;
      MqlDateTime sa; TimeToStruct(a, sa);
      bool daily = g <= 3 * 3600 && (sa.hour >= 21 || sa.hour <= 1);
      bool weekend = g >= 40 * 3600 && g <= 60 * 3600 && sa.day_of_week == 5;
      if(daily || weekend)
        {
         string key = (weekend ? "WEEKEND " : "DAILY ") + HM((long)a % 86400) + "->" + HM((long)b % 86400);
         int j = 0;
         for(; j < ArraySize(shapes); j++) if(shapes[j] == key) break;
         if(j == ArraySize(shapes)) { ArrayResize(shapes, j + 1); ArrayResize(counts, j + 1); shapes[j] = key; counts[j] = 0; }
         counts[j]++;
         continue;
        }
      Out(StringFormat("GAP %s %s -> %s %I64d min", DayName(sa.day_of_week), TimeToString(a), TimeToString(b), g / 60));
     }
   for(int j = 0; j < ArraySize(shapes); j++)
      Out(StringFormat("BREAK SHAPE %s x%d", shapes[j], counts[j]));
  }

void Spreads()
  {
   double pt = SymbolInfoDouble(_Symbol, SYMBOL_POINT);
   datetime to = TimeTradeServer(), from = to - (datetime)InpSpreadDays * 86400;
   MqlTick tk[];
   int n = -1;
   for(int k = 0; k < 30 && !IsStopped(); k++)
     {
      n = CopyTicksRange(_Symbol, tk, COPY_TICKS_INFO, (ulong)from * 1000, (ulong)to * 1000);
      if(n > 0) break;
      Sleep(1000);
     }
   if(n <= 0) { Out(StringFormat("SPREADS no ticks (n=%d, err=%d)", n, GetLastError())); return; }
   Out(StringFormat("SPREADS ticks=%d from %s to %s (points)", n, TimeToString(tk[0].time), TimeToString(tk[n - 1].time)));
   //--- all ticks by server hour, and the first 30 min after each reopen (gap >= 15 min)
   double all[], reopen[], reopenMax[];
   double curMax = -1; datetime reopenAt = 0;
   for(int i = 0; i < n; i++)
     {
      if(tk[i].bid <= 0 || tk[i].ask <= 0) continue;
      double sp = (tk[i].ask - tk[i].bid) / pt;
      int a = ArraySize(all); ArrayResize(all, a + 1, 100000); all[a] = sp;
      if(i > 0 && tk[i].time - tk[i - 1].time >= 900)
        {
         if(curMax >= 0) { int m = ArraySize(reopenMax); ArrayResize(reopenMax, m + 1); reopenMax[m] = curMax; }
         reopenAt = tk[i].time; curMax = 0;
         Out(StringFormat("REOPEN %s after %I64d min pause", TimeToString(reopenAt), (long)(tk[i].time - tk[i - 1].time) / 60));
        }
      if(reopenAt > 0 && tk[i].time - reopenAt < 1800)
        {
         int r = ArraySize(reopen); ArrayResize(reopen, r + 1, 10000); reopen[r] = sp;
         if(sp > curMax) curMax = sp;
        }
     }
   if(curMax >= 0) { int m = ArraySize(reopenMax); ArrayResize(reopenMax, m + 1); reopenMax[m] = curMax; }
   Out(StringFormat("SPREAD ALL median=%.0f p90=%.0f p99=%.0f max=%.0f", Pct(all, 0.5), Pct(all, 0.9), Pct(all, 0.99), Pct(all, 1.0)));
   Out(StringFormat("SPREAD FIRST 30 MIN AFTER REOPEN (%d reopens, %d ticks) median=%.0f p90=%.0f p99=%.0f max=%.0f",
       ArraySize(reopenMax), ArraySize(reopen), Pct(reopen, 0.5), Pct(reopen, 0.9), Pct(reopen, 0.99), Pct(reopen, 1.0)));
   Out(StringFormat("SPREAD PER-REOPEN MAX median=%.0f p90=%.0f max=%.0f", Pct(reopenMax, 0.5), Pct(reopenMax, 0.9), Pct(reopenMax, 1.0)));
   //--- median spread by server hour (second pass)
   for(int h = 0; h < 24; h++)
     {
      double v[]; int c = 0;
      for(int i = 0; i < n; i++)
        {
         if(tk[i].bid <= 0 || tk[i].ask <= 0) continue;
         if((int)((long)tk[i].time % 86400 / 3600) != h) continue;
         ArrayResize(v, c + 1, 100000); v[c++] = (tk[i].ask - tk[i].bid) / pt;
        }
      if(c > 0) Out(StringFormat("SPREAD HOUR %02d ticks=%d median=%.0f p90=%.0f max=%.0f", h, c, Pct(v, 0.5), Pct(v, 0.9), Pct(v, 1.0)));
     }
  }

void OnStart()
  {
   string fn = "ROF_BrokerProbe_" + AccountInfoString(ACCOUNT_SERVER) + "_" + _Symbol + ".txt";
   g_fh = FileOpen(fn, FILE_WRITE | FILE_TXT | FILE_ANSI);
   Out("ROF_BrokerProbe (read-only, no orders) run at server time " + TimeToString(TimeTradeServer(), TIME_DATE | TIME_SECONDS));
   Spec();
   Sessions();
   Gaps();
   Spreads();
   Out("DONE");
   if(g_fh != INVALID_HANDLE) { FileClose(g_fh); Print("Written to MQL5\\Files\\", fn); }
  }
