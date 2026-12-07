# OUT_OF_SCOPE.md

Out-of-scope findings log per Extended Mandate rules. Each entry: severity, evidence, and disposition.

## Entry 1 — Build error: invalid resource path (CRITICAL)

- **Severity**: critical
- **Evidence**: `compile_baseline.log` and `compile_MultiStrategyAutonomousEA_new.log` both report:
  - `MultiStrategyAutonomousEA.mq5(18,1): error 313: invalid resource path 'Resources\model.onnx'`
  - Result: 1 error, 1 warning — EA does not compile
  - File exists at `Resources/model.onnx` (3,667,021 bytes)
  - `#resource "Resources\\model.onnx" as uchar model_resource[]` at line 18 of MultiStrategyAutonomousEA.mq5
  - `ArrayCopy(g_onnxModel, model_resource);` at line 846 depends on this resource
- **Disposition**: FIXED — changed `Resources\\model.onnx` to `Resources/model.onnx` (forward slash, cheap and local, no trading logic impact). Verified against Testing EA which compiles clean (0 errors, 0 warnings).

## Entry 2 — Warning: deprecated POSITION_COMMISSION (MEDIUM)

- **Severity**: medium
- **Evidence**: `compile_baseline.log` reports:
  - `EAOrchestrator.mqh(4447,74): warning 89: 'POSITION_COMMISSION' is deprecated`
- **Disposition**: LOGGED — not fixed in this round; requires checking replacement enum and verifying no behavior change.

## Entry 3 — Stale build artefacts (LOW)

- **Severity**: low
- **Evidence**: Root directory contains `.ex5` binaries (`MultiStrategyTestingEA.ex5`, `TrainingDataExporter.ex5`) and numerous `.log` compile logs — `.gitignore` already excludes `*.log` and `*.ex5` but they remain in the working tree. Also `Python/__pycache__/`, `Python/.pytest_cache/`, `Dashboard/client/node_modules/` present but gitignored.
- **Disposition**: LOGGED — .gitignore covers future; removal of existing files is a separate cleanup round.

## Entry 4 — NormalizeDouble with hardcoded digits (MEDIUM, trading logic)

- **Severity**: medium
- **Evidence**: Multiple files use `NormalizeDouble(value, 2)` or `NormalizeDouble(value, 8)` instead of `_Digits` / `SYMBOL_TRADE_TICK_SIZE`:
  - `PosLifecycleExit.mqh:127`, `PosLifecyclePyramid.mqh:116`, `ATRScalpExit.mqh:100,102`, `FastScalpExit.mqh:122,127`, `GridRecoveryLevels.mqh:202` — `NormalizeDouble(..., 2)` for lot/price
  - `CandidateBuilder.mqh:298,712,758`, `StrategyBase.mqh:483`, `PositionSizer.mqh:599,621`, `RiskValidationPipeline.mqh:787,790,958,984` — `NormalizeDouble(..., 8)` for lot sizing
- **Contrast**: `ChartDrawingManager.mqh:1459,1460,1475,1476,1504,1589,1590` correctly uses `_Digits`.
- **Disposition**: LOGGED — Round 4 finding. Changing these could alter trading behavior; requires backtest delta validation before any fix. Not fixed in this round.

## Entry 5 — No .set files found (INFO)

- **Severity**: info
- **Evidence**: `find . -name "*.set"` returned no results. Configuration delivered via 60+ `.ini` files in `Tools/`.
- **Disposition**: LOGGED — no action needed. Round 16 input surface reduction should note that .set cleanup is N/A.

## Entry 6 — Python model files excluded from removal (INFO)

- **Severity**: info
- **Evidence**: `MQHModelTrainer.mq5` + `MQHModelTrainer/` directory (8 files) preserved per user instruction. `mt5_native70_reexport.onnx` (3MB) in `Python/` is a training artifact.
- **Disposition**: LOGGED — these files must not be removed.

