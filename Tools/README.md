# Tools — Testing, Analysis, and Utility Tools

This directory contains backtest configurations, analysis scripts, measurement harnesses, and walk-forward validation tools. These are **not part of the EA binary** — they are external tooling for measuring, validating, and understanding EA behavior.

---

## Per-strategy sweep

`run_strategy_sweep.ps1` backtests every strategy on its own and writes a ranked `SCOREBOARD.md` plus one folder
per strategy under `artifacts/sweeps/<name>/` (git-ignored). `analyze_strategy_sweep.py` builds the reports.
Close MetaTrader first; a run of two simulated weeks on six symbols takes about 11 minutes per strategy.

```powershell
.\Tools\run_strategy_sweep.ps1
.\Tools\run_strategy_sweep.ps1 -Strategies "Turtle Soup" -From 2026.11.02 -To 2026.11.16 -Name check
```

Rerunning with the same `-Name` skips finished strategies and retries invalid ones.

Each folder holds `summary.md` (by symbol, side, exit, hour, confidence, and why signals were blocked),
`trades.csv`, `activity.log`, the full `journal.log.gz` and the MT5 report.

Read the results with these limits: each strategy trades alone with `InpSingleVoterFloor=0.50` (shipped: 0.70),
Spike Hunter and the scalp engine are off, and one window is not proof. Statistical Arbitrage is not covered
because it needs the Python bridge.

---

## Backtest Configurations (`.ini` files)

The `.ini` files are MetaTrader Strategy Tester configurations. Each represents a measured batch run documented in [RUNS_AND_GAINS.md](../RUNS_AND_GAINS.md) and [changelogs.md](../changelogs.md).

### Key Test Suites

| File Prefix | Purpose |
|-------------|---------|
| `backtest_b282_*` | Determinism fix verification (EAClock.mqh) |
| `backtest_b283_*` | Threshold inertness testing (voter floor, quorum profile) |
| `backtest_b284_*` | Six-window distribution, one-voter vs committee |
| `backtest_b286_*` | Per-symbol loss-streak brake test |
| `backtest_b287_*` | Streak-based sizing test |
| `backtest_b288_*` | One measured lever shipped (InpMinLiveVoters=1) |
| `backtest_b289_*` | Indicator-handle defect repair (not compiled) |
| `backtest_b290_*` | Scalp engine ON vs OFF A/B test |
| `backtest_b291_*` | Scalper-off distribution (5 of 5 positive) |
| `backtest_b292_*` | Universe trim (Volatility indices removed) |
| `backtest_b293_*` | Trim verification (shipped as factory universe) |
| `backtest_b294_*` | Risk dial test (1× / 2× / 4× per trade) |
| `backtest_b295_*` | Daily risk ceiling test (4% → 8%) |
| `backtest_b296_*` | Out-of-regime August windows |
| `backtest_b297_*` | Three losing rows removed (EURUSD, USDJPY, XAUUSD) |
| `backtest_b298_*` | Six-symbol trim (Step + Jump 25 removed — rejected) |
| `backtest_b299_*` | Post-refactor cold baseline |
| `backtest_b299b_*` | Merged build (HEAD) sweep |
| `backtest_b300_*` | Crash-only and multi-symbol arms |
| `backtest_b300d_*` | Second-payer search (Crash + Boom 1000) |
| `backtest_b300e_*` | Per-symbol spread override, risk ceiling |
| `backtest_b300f_*` | Currencies measured and rejected |

### Example: Reading an `.ini`

Each `.ini` explicitly states every changed input. MT5 reuses the previous run's value for omitted inputs, so **all relevant inputs are always declared**. Example (`backtest_b297_trim8_w1.ini`):

```
[Tester]
Expert=MultiStrategyAutonomousEA
Symbol=Volatility 75 Index
Period=M15
FromDate=2026.09.01
ToDate=2026.09.08
Model=1
Deposit=10000
InpSymbolsToTrade=Boom 1000 Index,Crash 1000 Index,Jump 25 Index,Jump 75 Index,Step Index,GBPUSD,AUDUSD,BTCUSD
InpMaxRiskPerTrade=1.0
InpMaxDailyRisk=4.0
InpMaxPortfolioRisk=12.0
InpQuorumProfile=1
InpMinLiveVoters=1
InpEnableScalpEngine=false
```

---

## Analysis Scripts (Python)

| File | Purpose |
|------|---------|
| `nn_signal_diagnostic.py` | Diagnoses neural network signal output |
| `nn_label_geometry_test.py` | Tests triple-barrier label geometry at different barriers |
| `nn_feature_set_compare.py` | Compares 70-feature vs all-exported-column vectors |
| `nn_vol_model_export.py` | Exports volatility models |
| `attribute_pnl.ps1` | PowerShell script for P&L attribution analysis |
| `close_sequence.ps1` | Prints ordered close P&L per symbol + streak statistics |
| `run_summary.ps1` | One-pass summary: heartbeat delta, fills/decisions/rejects, per-symbol net |
| `run_window.ps1` | Launches a single cold tester window, resolves log files by date |
| `run_windows.ps1` | Runs multiple adjacent cold windows in sequence |
| `scoreboard_diff.ps1` | Diffs archived scoreboards between runs |

---

## Walk-Forward Validation (`walkforward/`)

A standalone, cost-aware walk-forward research tool. See [`walkforward/README.md`](walkforward/README.md) for full details.

**Methodology**: Continuous simulation across IS→OOS boundaries, entry at next-bar open (no look-ahead), ATR-based stops, cost applied per round-turn trade.

**Screening thresholds** (not live EA controls):
- OOS net profit > 0 with profit factor ≥ 1.10
- Walk-Forward Efficiency (WFE) ≥ 0.50
- Robustness ≥ 0.60 (fraction of profitable OOS windows)
- OOS max drawdown ≤ 35%

---

## Artifacts (`artifacts/`)

Measurement artifacts from test runs:

| Subdirectory | Contents |
|--------------|----------|
| `ex5_arms/` | Compiled `.ex5` binaries for different batch arms |
| `runs/` | Run logs and journals |
| `scoreboards/` | Archived per-window scoreboard CSVs |

Text files: progress logs (`half_hal_w2*.txt`, `b289_w1_progress.txt`, etc.) and summaries.

---

## Volatility Models (`vol_models/`)

Pre-computed volatility model CSVs for Deriv synthetic indices:

| File | Symbol |
|------|--------|
| `Boom_1000_Index_15_vol.csv` | Boom 1000 Index |
| `Crash_1000_Index_15_vol.csv` | Crash 1000 Index |
| `Jump_25_Index_15_vol.csv` | Jump 25 Index |
| `Jump_75_Index_15_vol.csv` | Jump 75 Index |
| `Volatility_25_Index_15_vol.csv` | Volatility 25 Index |
| `Volatility_75_Index_15_vol.csv` | Volatility 75 Index |
| `vol_model_report.csv` | Aggregate model report |

---

## Offline NN Findings

See [`OFFLINE_NN_FINDINGS.md`](OFFLINE_NN_FINDINGS.md) — documents the offline neural network training attempt on `AITraining_Enterprise_H1.csv` (164,035 rows). **No checkpoint was written** because no edge was found: direction-picking from OHLC-derived features at 5-20 bars is a dead end on these instruments. The network can predict volatility state (expansion vs compression) but not direction.

---

## How to Use

1. **Backtesting**: Copy a `.ini` to your MT5 `Tester\Configs\` folder, open it in the Strategy Tester, ensure `.set` files are parked (to test compiled defaults, not inherited inputs), and run cold.
2. **Analysis**: Run Python scripts from `Tools/` with Python 3.8+ (no pip install required for walk-forward).
3. **P&L Attribution**: Use `attribute_pnl.ps1` to join `[EnterpriseManager] Trade Closed` records with `[TRADE-ATTRIBUTION] Contributors` for per-symbol dollar attribution.
