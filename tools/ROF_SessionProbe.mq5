// Throwaway probe (not part of the repository): prints the weekly session template and
// the real M1 gaps > 10 min on selected dates, to compare the schedule with actual data.
string DayName(int d){ string n[]={"SUN","MON","TUE","WED","THU","FRI","SAT"}; return n[d]; }

void Gaps(const datetime from, const datetime to, const string label)
  {
   MqlRates r[];
   int n = CopyRates(_Symbol, PERIOD_M1, from, to, r);
   string out = StringFormat("PROBE GAPS %s (%d M1 bars):", label, n);
   for(int i = 1; i < n; i++)
     {
      long g = (long)(r[i].time - r[i-1].time) - 60;
      if(g >= 600)
         out += StringFormat(" [%s -> %s %I64d min]", TimeToString(r[i-1].time + 60, TIME_DATE|TIME_MINUTES),
                             TimeToString(r[i].time, TIME_DATE|TIME_MINUTES), g / 60);
     }
   Print(out);
  }

int OnInit()
  {
   for(int d = 0; d < 7; d++)
     {
      string s = "PROBE SESSIONS " + DayName(d) + ":";
      datetime f, t;
      for(uint i = 0; i < 10; i++)
        {
         if(!SymbolInfoSessionTrade(_Symbol, (ENUM_DAY_OF_WEEK)d, i, f, t)) break;
         s += StringFormat(" trade[%02d:%02d-%02d:%02d]", (int)(f/3600), (int)(f%3600/60), (int)(t/3600), (int)(t%3600/60));
        }
      for(uint i = 0; i < 10; i++)
        {
         if(!SymbolInfoSessionQuote(_Symbol, (ENUM_DAY_OF_WEEK)d, i, f, t)) break;
         s += StringFormat(" quote[%02d:%02d-%02d:%02d]", (int)(f/3600), (int)(f%3600/60), (int)(t/3600), (int)(t%3600/60));
        }
      Print(s);
     }
   Gaps(D'2025.03.04 20:00', D'2025.03.06 02:00', "normal week Tue-Thu");
   Gaps(D'2025.03.11 20:00', D'2025.03.13 02:00', "US/EU DST mismatch week");
   Gaps(D'2025.04.02 20:00', D'2025.04.04 02:00', "after both DST changes");
   Gaps(D'2025.04.17 12:00', D'2025.04.22 03:00', "Easter (Good Friday 04-18, Easter Monday 04-21)");
   Gaps(D'2025.12.23 12:00', D'2025.12.27 03:00', "Christmas 2025");
   Gaps(D'2025.12.30 12:00', D'2026.01.03 03:00', "New Year 2026");
   Gaps(D'2025.07.03 12:00', D'2025.07.05 03:00', "US Independence Day 2025-07-04");
   Gaps(D'2025.11.26 12:00', D'2025.11.29 03:00', "US Thanksgiving 2025-11-27");
   return INIT_SUCCEEDED;
  }
void OnTick() {}
