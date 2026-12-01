# ROF research scripts

These scripts reproduce every figure in [../docs/V3_REPORT.md](../docs/V3_REPORT.md).

**Requirements.** Python 3 with numpy.

**Data.** Download `XAU_5m_data.jsonl` from the Hugging Face dataset `ZombitX64/xauusd-gold-price-historical-data-2004-2025` into a folder of your choice. Set `ROF_DATA_DIR` to that folder. The data itself is not committed.

```
set ROF_DATA_DIR=C:\path\to\data
cd research
python run_stage1.py   # 5 strategy families, in-sample
python run_stage2.py   # engine control + trend grid, in-sample
python run_stage3.py   # component ablation, in-sample
python run_stage4.py   # frozen config out-of-sample, walk-forward, sensitivity, Monte Carlo
python run_stage5.py   # diagnostics (not clean OOS)
python run_stage6.py   # V3 default (H4-55) full report and tradability
```

**Modules.**

| Module | Contents |
|---|---|
| `rof_data.py` | Data loading, resampling, indicators (completed bars only) |
| `rof_engine.py` | Cost models, backtest engine, statistics, Monte Carlo |
| `rof_strategies.py` | Candidate signal generators |

**Results.** `results/` holds the saved outputs and the MT5 Strategy Tester CSV reports.
