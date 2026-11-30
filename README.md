# MetaTrader Multi-Strategy Autonomous EA

A MetaTrader 5 Expert Advisor that forms weighted strategy votes per symbol, then applies configured admission checks and centralized pre-trade risk validation. The default `InpMinLiveVoters=1` permits a single live voter when other entry checks pass; multi-strategy agreement is not guaranteed.

> **Risk warning:** This software trades real money when attached to a live account. Backtest and forward-test on a demo account before running it live. Past results do not guarantee future performance, and you are responsible for the settings you choose.

## Which symbols to use — read this first

**Current default: the requested mixed synthetic and FX universe.** `InpSymbolsToTrade` now contains
`Crash 1000 Index`, `Boom 1000 Index`, two volatility indices, two jump indices, two step indices, and
`EURUSD`, `AUDUSD`, `GBPUSD`, `USDJPY`, `GBPJPY`. The expanded default has not been backtested. The historical
gain numbers in [RUNS_AND_GAINS.md](RUNS_AND_GAINS.md) measured narrower synthetic universes, not this book.

| Preference | Symbol | Evidence |
|---|---|---|
| 1 — primary payer | `Crash 1000 Index` | The only row that paid in every measured window; it decides the book. |
| 2 — second payer | `Boom 1000 Index` | Adds +0.8 to +20.7 pp paired out-of-slice; needs the per-symbol spread override that ships as the default (`Boom 1000 Index=25000`). |
| Avoid | `Jump 75`, `Step Index`, `Volatility *` | Measured negative as a second row, or trimmed out of the book on measured grounds. Do not mix them back in without a paired cold-window test. |

**Historical FX result: negative on the tested settings.** Seven majors
(`EURUSD, GBPUSD, USDJPY, USDCHF, AUDUSD, USDCAD, NZDUSD`) were run cold on the shipped defaults, same windows as
the synthetic book:

| Window | 7 FX majors | `Crash+Boom` |
|---|---|---|
| 08.01 to 08.08 | **-4.632%** (203 fills) | +21.100% |
| 09.22 to 09.29 | **-5.615%** (209 fills) | +39.266% |

Six of seven rows were negative in both windows, and the two sizing levers were also tested: doubling per-trade
risk moved the result by -1.20 pp and +0.13 pp (inside noise, still deeply negative), and disabling the lot floor
(`InpMinLotRiskMultiplier=1.0`) produced **identical** results to the cent. The loss is signal quality on majors
plus modelled spread, not position size, so there is no setting here that rescues it.

**Metals, indices, and energies are untested.** They are classified and supported in code, but no cold paired
window exists for them in this repository. Treat them as unknown, not as recommended.

**The one thing FX teaches about the edge:** it is a synthetic-spike mechanism. A minimum lot on `Crash 1000`
captures a large point move; the same minimum lot on `EURUSD` captures a couple of dollars against spread. Do not
carry the configuration across asset classes without re-measuring.

## What it does

The EA runs a multi-strategy consensus engine on MetaTrader 5. Each enabled strategy casts a weighted vote per symbol; votes are aggregated, quorum and confidence gates are applied, and a centralized risk authority validates exposure, drawdown, margin, and correlation before any order is sent. Approved orders flow through a shared execution path with position-lifecycle management (stops, trailing, breakeven, max hold time).

## How a signal becomes an order

```
Strategies --> Signal Pipeline --> Weighted Consensus --> Risk Gate --> Execution --> Position Lifecycle
(indicator / AI)   (configured checks; engine-backed filters are opt-in)
```

Strategies produce votes; configured pipeline checks run, while registry-backed trend, volatility, liquidity,
structure, and regime/cost filters pass through by default when `InpPipelineEngineRegistry=false`. Consensus applies
its configured quorum, the risk gate validates exposure and drawdown, execution places approved orders, and the
lifecycle manager handles stops and exits.

## Quick Start

1. **Install.** Copy the repository into a folder under your MT5 `MQL5/Experts/` directory, keeping the folder structure intact. The EA uses relative includes, so partial copies will fail to compile.
2. **Compile.** Open the EA in MetaEditor and compile it. Confirm there are no errors.
3. **Attach.** Drag the EA onto a chart of a Deriv synthetic index (for example `Crash 1000 Index` M15). The chart symbol is only a host; the universe comes from `InpSymbolsToTrade`.
4. **Set symbols.** `InpSymbolsToTrade` is the exact trading universe. The chart symbol is never injected; include it explicitly if it should trade.
5. **Set risk.** Review the risk inputs (per-trade, daily, and portfolio risk percentages, and the drawdown thresholds) before enabling trading.
6. **Choose a mode.** Set `InpEAMode` to `EA_MODE_INDICATOR_ONLY`, an AI-only mode, or `EA_MODE_HYBRID` (the default).

Enable a feature only after you understand what it does. Defaults are set in the input dialog and in the source files.

## Key Features

- **Weighted voting.** Strategy tiers contribute configured weights. Quorum and confidence settings apply only where their runtime gates are wired; the default minimum is one live voter.
- **Centralized risk authority.** Per-trade, daily, portfolio, correlation, drawdown, and margin checks run before any order is sent.
- **Per-asset-class profiles.** Symbols are classified automatically (Forex, Metals, Indices, Energies, Deriv synthetics), and risk parameters and strategy weights are adjusted per class.
- **AI operating modes.** `INDICATOR_ONLY`, `AI_ONLY`, and `HYBRID` control how human-designed strategies and machine-learned predictions are blended.
- **Python ML bridge.** A ZMQ/HTTP bridge connects to Python-trained CatBoost, XGBoost, and LightGBM models. Trained models can also be exported to ONNX and run natively in MT5.
- **Deriv synthetic support.** Family-specific engines cover spike trading, grid recovery, and ATR-based scalping.
- **Observable decisions.** Structured logs with correlation IDs record why each signal was accepted, filtered, or vetoed.

## Configuration

Settings are exposed as EA inputs in these groups:

| Group | What it controls |
|-------|------------------|
| Risk | Per-trade and daily risk budgets, portfolio exposure, drawdown warning and stop thresholds, minimum lot risk |
| Strategies | Enable flags for each strategy module and strategy weights |
| AI | Operating mode, which AI adapters are active, and the Python bridge mode |
| Live overrides | `Config/live_overrides.json` applies supported risk keys only; unsupported strategy weights, thresholds, symbols, AI, and engine changes are logged but not applied |

Startup risk inputs define the hard operator envelope; risk tiers and compounding can only reduce it. The live override file is a second, risk-only control channel that can tighten this envelope, not raise it above startup inputs. Risk-tier policy is startup-only and requires reinitialization; a `risk.riskTier` override is logged and ignored. Compounding can be toggled live, and unrelated or unchanged file edits preserve the current adaptive/compounding state. Verify effective values in `[RISK-TIER]`, `[COMPOUNDING-TIER]`, `[RISK-OVERRIDE]`, and `[LIVE-CONFIG-RISK]` logs.

## Current state (2026-11-27)

**Current default, not performance-validated.** The requested 13-symbol synthetic/FX
universe is configured in the EA and exporter. No current-tree paired cold-window test
or live/demo forward test covers that full book. Native70 export/training/deployment
contracts and the notebook wrappers are implemented; no model has been trained or
deployed by this workflow. The production EA, testing EA, and standalone exporter compile with
0 errors and 0 warnings, and all 356 Python regression tests pass. These are
source/build checks, not new performance measurements.

The current broker export is a verified **partial** snapshot: 139 chunks, 272,871 rows,
280,898,634 bytes across all 13 configured symbols. Every symbol is represented, but none is
complete for the declared 2020-01-01 through 2027-02-22 schedule. The FX symbols currently have
only one 55-row chunk each. This is a valid training source with disclosed coverage limits,
not a complete historical dataset and not performance evidence.

**Historical tested configuration, not the current default.** The measurements below
used `Crash 1000 Index,Boom 1000 Index`; per-symbol entry-spread override
`InpSymbolHardSpreadOverridesCsv="Boom 1000 Index=25000"` with the global `InpMaxEntrySpreadPoints` at 15000;
`InpMaxRiskPerTrade=1.0`, `InpMaxDailyRisk=6.0`, `InpMaxPortfolioRisk=18.0`; `InpQuorumProfile=QUORUM_BALANCED`,
`InpQuorumThreshold=0.60`, `InpMinLiveVoters=1`, `InpEnableScalpEngine=false`, `InpMinLotRiskMultiplier=3.0`.

**Measured record on that configuration** (cold windows, four state files cleared per launch, 10,000 USD start):
08.01→08.08 **+21.100%** (12,110.05, 193 fills), 09.22→09.29 **+39.266%** (13,926.57, 194 fills),
07.01→08.01 (31 days) **+66.520%** (16,652.05, 834 fills). The daily/portfolio ceiling at 6/18 beat 4/12 on four
paired windows (+6.04 pp mean, t 2.99, 4/4). Rejected on measurement: FX majors (-4.632% / -5.615%, sizing levers
neutral), the scalp engine (identical to scalp-off, 0 closes, all signals refused on `spread_vs_atr`), `Jump 75` as
a second row (-6.28 / -4.17 / -4.88 pp), and the eight-symbol book before it.

**Limitations that bound these numbers.** Every window here is `Model=1` (one-minute OHLC), not real ticks, so
spread is charged per quote rather than per tick; there is no MT5 report file, so profit factor, drawdown, and
Sharpe are reconstructed from heartbeat series rather than broker statistics; and negative week-level variance is
live, so Boom's out-of-slice paired delta has sd 12.36 pp and one July week ran -2.00 pp. The percentage record
above is backtest-only. A later user-run terminal session opened one trade that lost, but it is not a controlled
forward test and cannot validate this configuration or profitability.

## Strategy Roster

### Indicator-based strategies

| Strategy | Tier | Description |
|----------|:----:|-------------|
| Momentum | 3 | Four-indicator momentum with an optional scalp mode |
| Trend | 2 | EMA crossover, ADX, and multi-timeframe alignment |
| Support/Resistance | 2 | Support and resistance levels with Fibonacci confluence |
| Candlestick | 2 | Engulfing, pin bar, and Doji patterns |
| Mean Reversion | 2 | Bollinger band reversion with z-score filtering |
| Volatility Breakout | 1 | ATR compression breakouts |
| Statistical Arbitrage | 2 | Pair spread reversion (requires the Python bridge) |
| FVG Scalper | 2 | Fair value gap entries with structure alignment |
| Turtle Soup | 2 | Liquidity sweep detection with confirmation |
| Breaker Block | 2 | Failed order block retests |
| NY Open Gap | 3 | New York open gap fades |
| Asian Range Break | 3 | Asian session range breakouts at the London open |
| Liquidity Sweep | 2 | Sweep-and-reclaim entries |
| Range Compression | 2 | Compression breakouts with a trend cluster |

### AI adapters

| Adapter | Description |
|---------|-------------|
| Neural Network | Feedforward network with online learning |
| Transformer | Multi-scale attention model |
| Ensemble | Stacked CatBoost, XGBoost, and LightGBM models |
| ONNX | Python-trained models executed natively in MT5 |
| Python Bridge | External inference through the ZMQ/HTTP bridge |

All AI adapters are symbol-scoped and cache results per bar. Disabled adapters are not instantiated. When the Python Bridge server sets `ZMQ_AUTH_TOKEN`, set the EA input `InpPythonBridgeAuthToken` to the same value; HTTP requests then send a Bearer token without logging it. A blank token preserves unauthenticated local-development compatibility and must not be used with a protected server.

## Supported Instruments

| Asset class | Examples | Measured status | Notes |
|-------------|----------|-----------------|-------|
| Forex | EURUSD, GBPUSD, USDJPY | **Measured loss, do not use** (-4.6% / -5.6% on two cold windows; sizing levers neutral) | Standard ATR-based stops and targets |
| Metals | XAUUSD, XAGUSD | Untested | Separate volatility parameters |
| Indices | US30, NAS100, SPX500 | Untested | Separate volatility parameters |
| Energies | USOIL, NATGAS | Untested | Separate volatility parameters |
| Deriv synthetics | `Crash 1000 Index`, `Boom 1000 Index` | **Measured best, use these** (+21.1% / +39.3% two cold windows, +66.5% over a month) | Family-specific engines and profiles |

## Python Pipeline

The canonical native MT5 workflow is separate from the legacy Python Bridge models.
Native inference uses `float32 [1, 60, 70] -> [1, 3]`, with class order
`0=SELL, 1=NEUTRAL, 2=BUY`. Raw OHLC cannot reconstruct native tick-derived features,
so width-70 training must consume the MT5 export, not a substitute CSV.

### 1. Export and verify broker data

Run `TrainingDataExporter.mq5` as a script with live trading disabled. It writes
`AITraining_Native70` under the terminal's `MQL5/Files` sandbox, uses the exact
13 configured symbols, keeps completed chunks resumable, and rejects any chunk with
an unavailable native feature row. The hard aggregate cap is exactly
`40,000,000,000` bytes, including CSVs and metadata. Missing broker history is reported
as a partial export; it is never replaced with another symbol. When `InpToDate=0`,
chunk names use the nominal end of the current 90-day window so the resume schedule
stays stable across days; actual row coverage is recorded in chunk metadata. The exporter
opens a temporary H1 history chart for each available configured symbol, then processes
chunks newest-first and round-robins across the full universe so recent FX and synthetic
coverage is produced before slow older synthetic history is exhausted. This is
a resumable historical snapshot, not a live incremental updater.

From the repository root, verify the completed directory before training:

```bash
PYTHONPATH=Python python -c "from data_pipeline import verify_native_export; print(verify_native_export(r'C:/Users/<you>/AppData/Roaming/MetaQuotes/Terminal/<terminal>/MQL5/Files/AITraining_Native70'))"
```

The verifier checks the configured universe, manifest, every chunk checksum and byte
count, exact zero-padded `feature_00..feature_69` native schema, timestamps, finite values,
row counts, and aggregate size. It
requires `symbols_incomplete` and rejects a `complete` manifest when any requested
symbol is missing, has no rows, or has an incomplete chunk. A `partial` report is
usable only with its missing-symbol limitations disclosed.

If MT5 is force-stopped, remove only verified empty/header-only `.tmp` files after the
process exits, then publish a conservative partial manifest without claiming missing coverage:

```bash
PYTHONPATH=Python python Python/data_pipeline.py /path/to/AITraining_Native70 \
  --finalize --from-date "2020.01.01 00:00:00" \
  --to-date "2027.02.22 23:59:59" --chunk-days 90
```

The finalizer rejects active temporary writes, accounts for its own manifest bytes, verifies
every completed chunk, and restores the previous manifest if verification fails. Use a
dedicated clean or portable terminal for future exports: the session's configured terminal
also loaded an existing autonomous EA profile, so it was stopped to prevent further entry
attempts. Export isolation on that terminal remains unproven.

### 2. Train a candidate

Use one of these notebooks, all thin wrappers around `Python/train_model.py`:

- `Python/train_all_models_colab.ipynb` for Google Colab.
- `Python/EA_Model_Training_Kaggle.ipynb` for Kaggle.
- `Python/Multi_Mt5_Colab_Notebook.ipynb` for the multi-model Colab workflow.

Upload the complete export directory, including `manifest.json`, chunk CSVs, and
`.done.json` files. The canonical trainer owns chronological purged splits,
gap segmentation, per-feature scaling, candidate selection, CPCV, and deployment gates.
Do not add `--force-export` to a deployment training run.

Equivalent local command after installing `Python/requirements.txt`:

```bash
PYTHONPATH=Python python Python/train_model.py \
  --manifest /path/to/AITraining_Native70 \
  --deployment-target mt5-onnx --seq-len 60 \
  --model ensemble --epochs 60 --batch-size 64 --device cuda \
  --output /path/to/models/mt5_native70.onnx \
  --scaler-output /path/to/models/scaler.bin
```

Training creates the ONNX candidate, `.contract.npz`, `.trainmeta.json`, and scaler
only after the configured gates pass. A failed gate is not a deployable model.

Accelerators and diagnostics:

- `--multi-gpu pool` (with 2+ GPUs, e.g. Kaggle "GPU T4 x2") trains the ensemble
  candidates and the CPCV fold models concurrently, one worker process per GPU;
  each model's training is unchanged, only wall-clock time differs.
  `--multi-gpu ddp` instead trains each model with DistributedDataParallel across
  all GPUs, keeping the global batch size (per-GPU batch = `--batch-size / GPUs`).
  `--gpus N` limits the device count. The Kaggle notebook selects `pool`
  automatically when two GPUs are visible (`MULTI_GPU` overrides it).
- `--device tpu` runs on one XLA core through `torch_xla` (TPU VM images only).
- Every epoch is logged with loss, validation IC, best epoch, learning rate,
  patience, and timing; `--patience` sets early stopping (default 20).
- Alongside the candidate the trainer writes `<output>.run_summary.json`
  (per-epoch history, candidate table, CPCV Sharpe, gate outcome, failure reason)
  and `<output-stem>.selected.pt` (selected weights before export). Both are
  diagnostics, never deployment inputs. The Kaggle notebook also renders a
  validation-IC plot and zips `MODEL_DIR` with a `SHA256SUMS.txt` listing.

### 3. Validate and package explicitly

```bash
PYTHONPATH=Python python Python/package_native_model.py \
  --model /path/to/models/mt5_native70.onnx \
  --scaler /path/to/models/scaler.bin \
  --contract /path/to/models/mt5_native70.contract.npz \
  --metadata /path/to/models/mt5_native70.onnx.trainmeta.json \
  --resource-dir Resources --replace
```

The packager validates immutable source snapshots, exact tensors, finite smoke
inference, scaler equality, gate metadata, and the runtime contract before staged
replacement. It refuses forced exports. `--replace` is a manual deployment action,
not part of notebook execution or adaptation.

### 4. Recompile and verify runtime binding

The EA embeds `Resources/model.onnx` at compile time. After packaging, sync and
recompile; there is no runtime hot-swap:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File sync_and_compile.ps1 -MaxCompileWaitSec 600
```

The runtime binds the model, scaler, feature axis, class map, and file hashes. Missing
or mismatched artifacts fail the native AI adapter closed without disabling
traditional-only operation. A clean build and a valid bundle still do not prove
live feature parity, broker execution quality, or profitability.

### Adaptation and RL boundary

The current repository has no genuine PPO, MAML, or RL replay trainer, and the native
ONNX runtime is inference-only. The safe adaptation path is isolated offline candidate
training, evaluation, manual packaging, recompilation, and review. Live weight mutation,
checkpoint promotion, and runtime model replacement are not enabled. The legacy neural
path is separate from native70; its online-training, pseudo-labeling, and weight-mutation
switches default off, and the weight-mutation setter is an effective boolean gate across the
currently audited training-buffer, normalization, backpropagation, checkpoint, conformal,
meta-labeling, regime, and directional-counter paths. Do not enable legacy online mutation
as a substitute for a validated offline model.

## Standalone Testing EA

`MultiStrategyTestingEA.mq5` isolates individual strategies, AI adapters, and engines for backtesting and optimization without changing the production EA. Select a predefined test profile with `InpCompleteTestProfile`. The EA logs the effective component configuration per symbol.

## Project Structure

```
MultiStrategyAutonomousEA.mq5   Main EA (production)
MultiStrategyTestingEA.mq5      Strategy and engine test harness
IndicatorManager.mqh            Shared indicator handle cache
Core/                           Engines, management, risk, trading, AI, scalp, utilities
Strategies/                     Indicator-based strategy modules
AIModules/                      AI models and adapters
Interfaces/                     Strategy and AI interfaces
Python/                         Training scripts, ONNX export, ZMQ bridge
MQHModelTrainer/                MQL5 model trainer and evaluator (see its README)
Tools/walkforward/              Walk-forward validation tools (see its README)
Dashboard/                      Web dashboard
Config/                         Runtime configuration overrides
Resources/                      Trained model artifacts
docs/                           Supplementary documentation
```

## Documentation Index

| Document | Purpose |
|----------|---------|
| [SYSTEM_STRUCTURE.md](SYSTEM_STRUCTURE.md) | Architecture and component ownership (current runtime structure) |
| [RUNTIME_DECISION_GRAPH.md](RUNTIME_DECISION_GRAPH.md) | How a signal becomes a trade decision (runtime signal-to-execution flow) |
| [SYSTEM_AUDIT_TRACE.md](SYSTEM_AUDIT_TRACE.md) | End-to-end lifecycle and logic traces (OnInit, tick/timer cycle, signal path) |
| [changelogs.md](changelogs.md) | Dated record of changes by batch (Batch 282–300f) |
| [docs/changelogs_batch170-299.md](docs/changelogs_batch170-299.md) | Dated record of changes by batch (Batches 170–299, archived) |
| [docs/changelogs_batch102-169.md](docs/changelogs_batch102-169.md) | Dated record of changes by batch (Batch 102–169, archived) |
| [docs/changelogs_old.md](docs/changelogs_old.md) | Dated record of changes by batch (Batch 101 and earlier, archived) |
| [AGENTS.md](AGENTS.md) | Development workflow rules and runtime invariants |
| [MAINTENANCE_PROTOCOL.md](MAINTENANCE_PROTOCOL.md) | Mandatory update checklist and release gate template |
| [REMAINING_WORK.md](REMAINING_WORK.md) | Open-item backlog and status updates |
| [RUNS_AND_GAINS.md](RUNS_AND_GAINS.md) | Measured backtest record — what was tested, what it moved, conclusions |
| [MQHModelTrainer/README.md](MQHModelTrainer/README.md) | MQL5 model training workflow |
| [Tools/walkforward/README.md](Tools/walkforward/README.md) | Walk-forward validation |
| [Tools/OFFLINE_NN_FINDINGS.md](Tools/OFFLINE_NN_FINDINGS.md) | Offline neural-network training findings |
| [Dashboard/client/README.md](Dashboard/client/README.md) | React/TypeScript dashboard client |

## Requirements

- MetaTrader 5 with MetaEditor (MQL5 compiler)
- Python 3 for the training pipeline and the optional ML bridge (only needed if you use those features)

## License

This project is licensed under the MIT License. See [LICENSE](LICENSE) for the full text.

Copyright (c) 2026 magmastormy / Axiom Engineering Studio.
