# BASELINE.md — Round 1: Baseline & Inventory

Generated 2026-12-05. No source edits in this round except the resource-path fix (see OUT_OF_SCOPE.md Entry 1).

## 1. Entry Files

| File | Purpose | Lines |
|------|---------|-------|
| `MultiStrategyAutonomousEA.mq5` | Live EA — CEAOrchestrator composition root | 1055 |
| `MultiStrategyTestingEA.mq5` | Testing EA — same orchestrator, test profile inputs | 1064 |
| `MQHModelTrainer.mq5` | Model training entry (excluded from removal per user instruction) | 200 |

## 2. Include Chain (from compile_baseline.log)

`MultiStrategyAutonomousEA.mq5` → `IndicatorManager.mqh` → `Core/Orchestration/EAOrchestrator.mqh` →
`Core/Orchestration/OrchestratorFwd.mqh` → `Core/Utils/Enums.mqh` + `Core/Orchestration/GlobalDefs.mqh` →
`Core/Orchestration/SignalGenerator.mqh` → `Interfaces/IStrategy.mqh` +
`Core/Management/EnterpriseStrategyManager.mqh` → `Core/Pipeline/UnifiedSignalPipeline.mqh` →
`Core/Registry/MathematicalEngineRegistry.mqh` → engines/engines → `Core/Trading/TradeManager.mqh` →
`Core/Risk/*`, `Core/Monitoring/*`, `Core/Engines/MarketAnalysis.mqh` → etc.

Full include graph captured in `compile_baseline.log` (80+ lines of include traces).

## 3. Custom Libraries (hand-written, in-repo)

| Directory | Approx. Lines | Notes |
|-----------|-------------|-------|
| `Core/` | 78,636 | Orchestration, Risk, Trading, Engines, Registry, Management, Processing, Utils, Visualization |
| `Strategies/` | 9,440 | UnifiedICTFiles, SupportResistanceFiles, LiquiditySweepStrategy.mqh |
| `Interfaces/` | — | IStrategy.mqh, IIAIProvider.mqh |
| `Config/` | 12 | live_overrides.json |
| `Resources/` | — | model.onnx (3,667,021 bytes), scaler.bin (54,724 bytes) |
| `Root .mqh` | 1,015 | IndicatorManager.mqh (832), crash_recovery_helpers.mqh (183) |

## 4. LOC Total (hand-written .mq5/.mqh only)

**110,344 lines** — counted via `wc -l` on all `*.mq5` and `*.mqh` files (excludes .ex5 binaries, generated files, third-party includes under MQL5/Include).

Exclusions declared: `MQL5\Include\*` system headers (not hand-written, not counted), `.ex5` binaries, `Dashboard/client/node_modules`, `Python/__pycache__`, `*.log` compile logs.

## 5. Event Handlers

| Handler | MultiStrategyAutonomousEA.mq5 | MultiStrategyTestingEA.mq5 |
|---------|---------------------------|---------------------------|
| `OnInit` | Line 841 | Line 776 |
| `OnDeinit` | Line 951 | Line 891 |
| `OnTimer` | Line 983 | Line ~919 |
| `OnTick` | Line 1025 | Line ~956 |
| `OnTradeTransaction` | Line 999 | Line 935 |
| `OnChartEvent` | Not implemented | Not implemented |

Both EAs delegate to `CEAOrchestrator` for core logic. OnInit validates inputs, creates orchestrator, replays async trade requests, restores risk reservations, restores engine states, starts timer (1s). OnDeinit sets shutdown flag, shuts down orchestrator, destroys IndicatorManager, shuts down JsonLogger and StructuredLogger, kills timer.

## 6. Input Parameters

| File | Count | Notes |
|------|-------|-------|
| `MultiStrategyAutonomousEA.mq5` | 36 | Mode-specific: AI toggles, risk defaults, lot rounding, momentum scalping, strategy set, Batch 114 strategies |
| `Core/Config/SharedEAInputs.mqh` | 306 | Identical in both EAs: identity, automation safety, risk, portfolio limits, symbol universe, etc. |
| **Total** | **342** | |

No `.set` files found in the repository. Configuration is delivered via `.ini` files in `Tools/` (60+ backtest .ini files).

## 7. Resources

| Resource | Path | Size | Used by |
|----------|------|------|---------|
| `model.onnx` | `Resources/model.onnx` | 3,667,021 bytes | `#resource` directive at MultiStrategyAutonomousEA.mq5:18 |
| `scaler.bin` | `Resources/scaler.bin` | 54,724 bytes | Referenced by Python bridge / model loading |

## 8. Build Status — BROKEN

| Log | Errors | Warnings | Result |
|-----|--------|----------|--------|
| `compile_baseline.log` | 1 | 1 | BUILD FAILS |
| `compile_MultiStrategyAutonomousEA_new.log` | 1 | 0 | BUILD FAILS |
| `compile_MultiStrategyTestingEA_new.log` | 0 | 0 | BUILD OK |

**Error 313** (fixed in this round): `invalid resource path 'Resources\model.onnx'` at MultiStrategyAutonomousEA.mq5:18. Fixed by changing `Resources\\model.onnx` to `Resources/model.onnx` (forward slash). Not yet re-compiled — MetaEditor not available in this environment.

**Warning 89** (medium, logged in OUT_OF_SCOPE.md Entry 2): `'POSITION_COMMISSION' is deprecated` at EAOrchestrator.mqh(4447,74). Not fixed in this round.

## 9. Stale Build Artefacts (working tree, not yet cleaned)

| File | Type |
|------|------|
| `MultiStrategyTestingEA.ex5` | Compiled binary |
| `TrainingDataExporter.ex5` | Compiled binary |
| `compile_baseline.log` | Compile log |
| `compile_MultiStrategyAutonomousEA.log` | Compile log |
| `compile_MultiStrategyAutonomousEA_new.log` | Compile log |
| `compile_MultiStrategyTestingEA.log` | Compile log |
| `compile_MultiStrategyTestingEA_new.log` | Compile log |
| `compile_MQHHyperparameterTuner.log` | Compile log |
| `compile_MQHModelEvaluator.log` | Compile log |
| `compile_MQHModelTrainer.log` | Compile log |
| `compile_MQHModelVisualizer.log` | Compile log |
| `compile_TrainingDataExporter.log` | Compile log |
| `compile_WalkForwardTesterEA.log` | Compile log |
| `test_compile.log` | Compile log |
| `test_compile_adapter.log` | Compile log |
| `test_compile_null.log` | Compile log |

`.gitignore` already excludes `*.log` and `*.ex5` but they remain in the working tree (logged as LOW severity in OUT_OF_SCOPE.md Entry 3).

## 10. Dashboard

| Component | Path | Notes |
|-----------|------|-------|
| Client | `Dashboard/client/` | Vite + React + TypeScript, node_modules present |
| Server | `Dashboard/server/` | Python (config.py, dashboard_server.py, log_tailer.py, state_manager.py) |
| Start | `Dashboard/start.bat` | Windows batch launcher |

## 11. Python

| Component | Path | Notes |
|-----------|------|-------|
| Scripts | `Python/` | 40+ .py files including training, testing, bridges, contracts |
| Notebooks | `Python/*.ipynb` | Kaggle training notebooks |
| Requirements | `Python/requirements.txt` | Python dependencies |

## 12. Tools

| Component | Path | Notes |
|-----------|------|-------|
| PowerShell scripts | `Tools/*.ps1` | 15+ scripts for backtest runs, scoring, attribute PnL |
| Backtest configs | `Tools/*.ini` | 60+ tester .ini files |
| Artifacts | `Tools/artifacts/` | ex5_arms binaries |

## 13. Success Targets (from mission)

1. **LOC lower than start** (target -15%+): Current = 110,344 lines. Target ≈ 93,793 or lower.
2. **Strategy Tester speed better** on at least two named measurements: single-run backtest duration, optimization pass rate, or OnTick average processing time. Numbers must be recorded before and after.

## 14. Non-Negotiable Rules (from mission)

- Baseline numbers in Round 1 (done above).
- Every deletion needs proof: no call site, no `#include` consumer, no event handler hook, no `.set` file referencing that input.
- Never change trading logic silently.
- Commit after every round (blocked by AGENTS.md rule 24 — awaiting user approval).
- If a round finds nothing, show the search and its empty result.

## 15. Round 1 Ledger

| Round | Area | Found | Fixed | LOC delta | Tester delta | Logic changed? | Commit |
|-------|------|-------|-------|-----------|--------------|----------------|--------|
| 1 | Baseline & Inventory | Build error (resource path), 1 warning, stale artefacts | Fixed resource path `Resources\model.onnx` → `Resources/model.onnx` | 0 | N/A (build broken) | No | No (AGENTS.md rule 24) |
