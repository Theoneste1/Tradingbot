//+------------------------------------------------------------------+
//| ROF_V3_Levels.mq5 - DISPLAY-ONLY companion for ROF Gold Trader V3 |
//| Shows what V3 is waiting for on the chart. It never trades and    |
//| does not talk to the EA; it recomputes V3's published entry rule: |
//|  BUY : completed H4 close > highest high of the 55 H4 bars before |
//|        it, and EMA50 > EMA200 (H4, close)                         |
//|  SELL: completed H4 close < lowest low of those 55 bars, and      |
//|        EMA50 < EMA200                                             |
//|  Size: stop = 2 x ATR14(H4); skipped if 0.01 lot would risk more  |
//|        than 0.5% of equity (minimum lot is never forced).         |
//| Values for the forming bar are ESTIMATES (EMA/ATR can still move);|
//| V3 also applies session, news, spread, daily-limit, one-position  |
//| and data-integrity checks that are not repeated here.             |
//| Also writes MQL5\Files\ROF_V3_Levels.txt once a minute.           |
//+------------------------------------------------------------------+
#property indicator_chart_window
#property indicator_plots 0
#property strict

input double InpRiskPercent = 0.5;   // must match the EA (default 0.5)

#define TF       PERIOD_H4
#define N_CH     55
#define STOP_ATR 2.0
#define PFX      "ROFV3L_"

int hFast = INVALID_HANDLE, hSlow = INVALID_HANDLE, hATR = INVALID_HANDLE;
datetime g_lastFile = 0;

int OnInit()
  {
   hFast = iMA(_Symbol, TF, 50, 0, MODE_EMA, PRICE_CLOSE);
   hSlow = iMA(_Symbol, TF, 200, 0, MODE_EMA, PRICE_CLOSE);
   hATR  = iATR(_Symbol, TF, 14);
   if(hFast == INVALID_HANDLE || hSlow == INVALID_HANDLE || hATR == INVALID_HANDLE)
      return INIT_FAILED;
   EventSetTimer(5);
   return INIT_SUCCEEDED;
  }

void OnDeinit(const int reason)
  {
   EventKillTimer();
   ObjectsDeleteAll(0, PFX);
   ChartRedraw();
  }

double Buf(int h, int shift)
  {
   double v[];
   if(CopyBuffer(h, 0, shift, 1, v) != 1) return 0.0;
   return v[0];
  }

void HLine(const string name, double price, color clr, ENUM_LINE_STYLE st, const string text)
  {
   string n = PFX + name;
   if(ObjectFind(0, n) < 0) ObjectCreate(0, n, OBJ_HLINE, 0, 0, price);
   ObjectSetDouble(0, n, OBJPROP_PRICE, price);
   ObjectSetInteger(0, n, OBJPROP_COLOR, clr);
   ObjectSetInteger(0, n, OBJPROP_STYLE, st);
   ObjectSetInteger(0, n, OBJPROP_WIDTH, st == STYLE_SOLID ? 2 : 1);
   ObjectSetInteger(0, n, OBJPROP_SELECTABLE, false);
   ObjectSetInteger(0, n, OBJPROP_BACK, true);
   ObjectSetString(0, n, OBJPROP_TEXT, text);
   ObjectSetString(0, n, OBJPROP_TOOLTIP, text);
  }

void Label(int row, const string text, color clr)
  {
   string n = PFX + "L" + IntegerToString(row);
   if(ObjectFind(0, n) < 0)
     {
      ObjectCreate(0, n, OBJ_LABEL, 0, 0, 0);
      ObjectSetInteger(0, n, OBJPROP_CORNER, CORNER_LEFT_UPPER);
      ObjectSetInteger(0, n, OBJPROP_XDISTANCE, 10);
      ObjectSetInteger(0, n, OBJPROP_FONTSIZE, 9);
      ObjectSetString(0, n, OBJPROP_FONT, "Consolas");
      ObjectSetInteger(0, n, OBJPROP_SELECTABLE, false);
     }
   ObjectSetInteger(0, n, OBJPROP_YDISTANCE, 28 + row * 16);
   ObjectSetInteger(0, n, OBJPROP_COLOR, clr);
   ObjectSetString(0, n, OBJPROP_TEXT, text);
  }

void Update()
  {
   //--- channel the FORMING H4 bar will be compared with when it closes: H4 bars 1..55
   int hiIdx = iHighest(_Symbol, TF, MODE_HIGH, N_CH, 1);
   int loIdx = iLowest(_Symbol, TF, MODE_LOW, N_CH, 1);
   datetime t0 = iTime(_Symbol, TF, 0);
   if(hiIdx < 0 || loIdx < 0 || t0 == 0) { Label(0, "ROF V3 levels: waiting for H4 history...", clrSilver); return; }
   double hh = iHigh(_Symbol, TF, hiIdx), ll = iLow(_Symbol, TF, loIdx);
   double eF = Buf(hFast, 0), eS = Buf(hSlow, 0), atr = Buf(hATR, 0);
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID), ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   if(eF <= 0 || eS <= 0 || atr <= 0 || bid <= 0) { Label(0, "ROF V3 levels: indicator data not ready...", clrSilver); return; }

   int trend = eF > eS ? 1 : (eF < eS ? -1 : 0);
   datetime closeAt = t0 + PeriodSeconds(TF);

   //--- risk check at 0.01 lot for the would-be trade (stop = 2 x ATR from entry)
   double stop = STOP_ATR * atr;
   double equity = AccountInfoDouble(ACCOUNT_EQUITY);
   double budget = equity * InpRiskPercent / 100.0;
   double vMin = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   double lossMin = 0.0;
   bool okCalc = OrderCalcProfit(trend >= 0 ? ORDER_TYPE_BUY : ORDER_TYPE_SELL, _Symbol, vMin,
                                 trend >= 0 ? ask : bid, trend >= 0 ? ask - stop : bid + stop, lossMin);
   lossMin = MathAbs(lossMin);
   bool sizeOk = okCalc && lossMin <= budget;
   double maxAtr = (okCalc && lossMin > 0) ? atr * budget / lossMin : 0.0;   // ATR at which 0.01 lot just fits

   string trendTxt = trend > 0 ? "UP (EMA50 > EMA200) -> only BUY signals allowed"
                   : trend < 0 ? "DOWN (EMA50 < EMA200) -> only SELL signals allowed" : "FLAT -> no signal";
   double trig = trend > 0 ? hh : ll;
   double dist = trend > 0 ? trig - bid : bid - trig;

   HLine("BUY",  hh, trend > 0 ? clrLime : clrDimGray, trend > 0 ? STYLE_SOLID : STYLE_DOT,
         StringFormat("V3 BUY trigger: H4 close above %.2f%s", hh, trend > 0 ? "" : " (blocked: trend down)"));
   HLine("SELL", ll, trend < 0 ? clrRed : clrDimGray, trend < 0 ? STYLE_SOLID : STYLE_DOT,
         StringFormat("V3 SELL trigger: H4 close below %.2f%s", ll, trend < 0 ? "" : " (blocked: trend up)"));

   string l[9];
   l[0] = "ROF V3 - what the EA is waiting for (display only, estimates)";
   l[1] = "Trend: " + trendTxt;
   l[2] = StringFormat("Trigger: H4 candle must CLOSE %s %.2f  (now %.2f, %.2f away)",
                       trend > 0 ? "ABOVE" : "BELOW", trig, bid, MathMax(dist, 0.0));
   if(dist <= 0 && trend != 0) l[2] += "  <- beyond trigger NOW; counts only if the candle closes there";
   l[3] = StringFormat("Next H4 close: %s server (checked within 15 min after)", TimeToString(closeAt, TIME_DATE | TIME_MINUTES));
   l[4] = StringFormat("Stop if it triggers: 2 x ATR = %.2f  ->  0.01 lot risks $%.2f  vs budget $%.2f (%.1f%%)",
                       stop, lossMin, budget, InpRiskPercent);
   l[5] = sizeOk ? "Size: TRADEABLE at current volatility"
                 : StringFormat("Size: TOO VOLATILE - would be SKIPPED (needs H4 ATR <= %.2f, now %.2f)", maxAtr, atr);
   l[6] = StringFormat("EMA50 %.2f | EMA200 %.2f | ATR14(H4) %.2f", eF, eS, atr);
   l[7] = "V3 also checks: entry hours 02-22, Friday cut-off, news, spread, daily limit, 1 position, data gaps";
   l[8] = "";
   color c[9] = {clrWhite, trend > 0 ? clrLime : (trend < 0 ? clrTomato : clrSilver), clrYellow, clrSilver,
                 clrSilver, sizeOk ? clrLime : clrOrange, clrSilver, clrDimGray, clrSilver};
   for(int i = 0; i < 8; i++) Label(i, l[i], c[i]);
   ChartRedraw();

   if(TimeCurrent() - g_lastFile >= 60)
     {
      g_lastFile = TimeCurrent();
      int fh = FileOpen("ROF_V3_Levels.txt", FILE_WRITE | FILE_TXT | FILE_ANSI);
      if(fh != INVALID_HANDLE)
        {
         FileWrite(fh, "updated " + TimeToString(TimeCurrent(), TIME_DATE | TIME_SECONDS) + " server, " + _Symbol);
         for(int i = 1; i < 8; i++) FileWrite(fh, l[i]);
         FileClose(fh);
        }
     }
  }

void OnTimer() { Update(); }

int OnCalculate(const int rates_total, const int prev_calculated, const datetime &time[], const double &open[],
                const double &high[], const double &low[], const double &close[], const long &tick_volume[],
                const long &volume[], const int &spread[])
  {
   Update();
   return rates_total;
  }
