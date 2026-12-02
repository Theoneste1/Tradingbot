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
python run_stage6.py   # protected V3 configuration (VALIDATED_V3): full report, lot sizing, daily-limit events
python run_stage7.py   # data integrity: rev2 count-rule impact (historical)
python run_stage8.py   # rev3: session/gap data rule vs rev2 rule, swap scenarios, break-even swap

python -m unittest discover -s tests -v   # 23 unit tests (no data download needed)
```

All stages load data through `load_clean()`, which validates it (bad prices or OHLC, duplicates, off-grid timestamps, in-session gaps) and prints an integrity report. The stage 1–3 figures quoted in the report come from revision 1 of the engine and were not rerun. Stages 4, 6 and 7 were rerun with revision 2 (floating-equity daily limit, validated data); their outputs are in `results/`.

**Modules.**

| Module | Contents |
|---|---|
| `rof_data.py` | Data loading, resampling, indicators (completed bars only) |
| `rof_engine.py` | Cost models (spread, slippage, commission, **swap with Wednesday triple**), backtest engine (money equity, floating-equity 2% daily limit, daily-budget gate, optional lot sizing), statistics, Monte Carlo |
| `rof_strategies.py` | Candidate signal generators |

**Results.** `results/` holds the saved outputs and the MT5 Strategy Tester CSV reports.
