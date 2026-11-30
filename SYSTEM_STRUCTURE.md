# SYSTEM_STRUCTURE.md

## Document Metadata

- Scope: Full structural description of the current runtime system
- Source of Truth: Current repository implementation
- Current State: Both EA entry points compile with 0 errors and 0 warnings as of 2026-11-26. No live-broker restart test or new profitability backtest is claimed.
- Related: [RUNTIME_DECISION_GRAPH.md](RUNTIME_DECISION_GRAPH.md) for signal-to-execution flow; [SYSTEM_AUDIT_TRACE.md](SYSTEM_AUDIT_TRACE.md) for lifecycle traces; [changelogs.md](changelogs.md) for dated change history

---

## 1. System Goal

Provide autonomous, multi-strategy trade decisions with clear ownership boundaries:

- signal generation and consensus
- robust session-aware execution
- adaptive AI thresholding
- pre-trade risk veto
- execution
- post-trade feedback and adaptation

The system prioritizes deterministic control flow, explicit diagnostics, live-capable AI/ONNX execution, and candidate-level shadow fallback when a signal family loses authority.

---

## 2. Top-Level Runtime Topology

### 2.1 Entrypoint and Orchestration

- **Primary coordination class:** `Core/Orchestration/EAOrchestrator.mqh`
- **Config/data modules extracted from EAOrchestrator (Batch 140):**
  - `Core/Orchestration/OrchestratorConfig.mqh` — `SOrchestratorConfig` struct + helper structs (pure data definitions)
  - `Core/Orchestration/StrategyConfigBuilder.mqh` — `CStrategyConfigBuilder::Initialize()` static method (pure EA-input → config mapping)
- **Thin EA entry point:** `MultiStrategyAutonomousEA.mq5` delegates to `CEAOrchestrator` via builder pattern
- **Testing EA entry point:** `MultiStrategyTestingEA.mq5` — standalone testing EA with Complete Test Profile System (45 predefined profiles). Applies test profile flags to `SOrchestratorConfig` via `ApplyCompleteTestProfile()` before initialization. Logs activation matrix (`[ACTIVATION-MATRIX]`) and per-symbol effective component report (`[PER-SYMBOL-REPORT]`) on init.

**EAOrchestrator responsibilities:**
- Initialize all owned subsystems (risk, trade, position, signal, AI, registry aggregator) in deterministic order
- Initialize `CRegistryAggregator` as unified registry access point for mathematical, neural net, drawing, scan, and strategy registries
- Initialize per-symbol `CEnterpriseStrategyManager` instances with injected strategy registry
- Wire mathematical engines (Hurst, OU, OFI, VPIN, Kalman, CPD, Four-State, VolTarget, LiqSweep, RangeComp) to registries through `CreateEnginesForSymbol`
- Initialize AI subsystems (NextGenStrategyBrain, AIEngine, NeuralNetwork adapters via StrategyFactory) with clear ownership
- Maintain cadence loops (new-bar/intrabar) via `OnTimer()`/`OnTick()` delegation
- Delegate position lifecycle management to `CPositionLifecycleManager` (SRE, structural invalidation, breakeven/trailing, safe mode)
- Delegate heartbeat and diagnostics to `CDiagnosticsManager`
- Delegate unprotected position tracking and SL remediation to `CUnprotectedPositionTracker` (3-attempt escalation)
- Delegate synthetic tick spike monitoring and trading pause to `CSyntheticSpikeMonitor`
- Delegate trade attribution and NN prediction mapping to `CTradeAttributionManager`
- Hold per-symbol bar-rollover state in `CScanSchedulerRegistry`
- Budget heavy signal evaluations across both new-bar and intrabar paths via config
- Rank approved candidates across symbols before execution
- Reserve every staged candidate as a virtual position inside unified risk before it can enter the ranked execution list
- Execute up to configured max trade sends per scan cycle through `CTradeManager`
- Detect synthetic-index tick-velocity spikes and trigger flatten-plus-pause protection
- Own the non-AI confidence policy inputs for pipeline and manager admission stages
- Resolve strategy registration timeframes per strategy so scalp/intrabar modules can use lower timeframes than the attached chart when explicitly configured
- Adapt per-symbol runtime profiles (strategy roster and context posture) by instrument class when symbol-class profiles are enabled
- Emit explicit mode-mask diagnostics when indicator profile entries remain configured but the effective runtime mode filters them out of the active registry
- Emit runtime fingerprints with both requested and effective EA mode
- Emit explicit AI topology diagnostics so MT5-native voters, Python-trained ONNX runtime voting, Python sidecar expectations, and external LLM reasoning are not conflated
- Coordinate validator/risk/execution path
- Handle runtime telemetry and deinitialization

**Thin EA (`MultiStrategyAutonomousEA.mq5`) responsibilities:**
- Parse input parameters into `SOrchestratorConfig`
- Construct `CEAOrchestrator` via `CEAOrchestratorBuilder`
- Call `orchestrator.Initialize(config)`
- Forward `OnTick()`, `OnTimer()`, `OnDeinit()` to orchestrator
- No business logic in the EA file

**Testing EA (`MultiStrategyTestingEA.mq5`) responsibilities:**
- Same orchestration flow as main EA but with Complete Test Profile System integration
- Applies test profile flags to `SOrchestratorConfig` via `ApplyCompleteTestProfile()` before initialization
- Provides 45 predefined test profiles (single components, suites, aggregate modes, full system)
- No business logic changes — only input flag override via test profiles

### 2.2 Per-Symbol Strategy Domain

- **Class:** `CEnterpriseStrategyManager` — one manager per managed symbol
- **Responsibilities:**
  - Hold registered strategies (core + AI adapters)
  - Consume only registry-enabled descriptors so disabled strategies and disabled AI adapters do not enter live manager pools or denominator math
  - Execute strategy voting and confidence aggregation
  - Own the single authoritative `GetSignal(...)` call for each strategy evaluation
  - Dispatch `OnNewBar` to each strategy using its registered timeframe
  - Apply normalized weighted quorum rules by evaluation mode (new-bar vs intrabar eligible pool)
  - Classify intrabar strategy participation as `OFF`, `PROBE`, or `LIVE` before pipeline work is spent
  - Modulate live vote influence by role multiplier and rolling strategy `healthScore`
  - Compute conviction using pipeline evidence (`readiness`, `context`, `cost`) rather than raw confidence alone
  - Compute live denominator weight from the strategy's actual contribution class
  - Downgrade warmup/unavailable/infrastructure abstentions before ready-live-weight math
  - Require both directional quality and support-ratio floors before full quorum can pass
  - Keep one-voter sparse intrabar admission disabled by default; the tagged `SPARSE_INTRABAR` lane is an explicit opt-in proof surface only
  - Allow high-confidence AI-only HYBRID packets through the explicit live-authority path instead of the sparse one-voter path
  - Apply symbol-profile-specific sparse intrabar thresholds
  - Require minimum ready-live-weight participation and conflict deadband before directional selection
  - Admit votes using the active pipeline confidence floor for that evaluation (including regime-relaxed thresholds)
  - Expose unified `SetConfidenceThreshold(double)` interface for individual strategy sensitivity control
  - Remain the sole structural admission authority once a packet leaves pipeline screening
  - Expose veto codes (`zero_voter`, `single_voter_confidence`, `sparse_support`, `timeframe_conflict`, readiness-related gates)
  - Expose per-cycle funnel snapshots and interval consensus diagnostics snapshots
  - Emit consensus diagnostics
  - Retain last-contributor context for attribution
  - Apply trend-direction bias check: raise effective quality threshold to 0.70 when strong trend opposes consensus direction
  - Apply AI calibration: degenerate models (direction ratio > 0.80 in last 20 predictions) have effective weight reduced by 50% via `GetCalibratedWeight()`

#### 2.2.1 Strategy Slot-Scheme Ownership (Batch 147 — semantic-only)

`strategyFlags[]` has exactly one producer and one reader, and they agree by construction:

| Role | Owner | Slot space |
|------|-------|------------|
| Written | `COrchestratorStrategyFlagBuilder::BuildStrategyFlags`, looping the catalog's indicator rows | semantic `SI_*` (`ENUM_STRATEGY_INDEX`) |
| Read | `CEnterpriseStrategyManager::AutoRegisterStrategies` via `CatalogEnableSlot(i)` | semantic `SI_*` |
| Read (registry) | `CEAOrchestrator::BuildStrategyRegistry` via `CatalogEnableSlot(i)` | semantic `SI_*` |
| Read (roster report) | `COrchestratorSymbolClassifier::BuildEnabledStrategyList` / `CountEffectiveIndicatorStrategiesForSymbol`, both row loops | semantic `SI_*`, named by row |
| Strategy timeframe | `StrategyConfigBuilder` → `CEnterpriseStrategyManager::m_strategyTimeframes` | `siTimeframeConfigIndex`; `PERIOD_CURRENT` = inherit the chart |
| Voting weight | catalog row, overridden once at init by `InpWeight*` | `StrategyConfigWeight(siIndex, rowDefault)` |

**Ownership after Batch 147 (legacy scheme deleted):**
- `CEnterpriseStrategyManager` owns registration. `AutoRegisterStrategies` calls `CatalogLogIndexAudit()`, `CatalogEnableSlot(i)`, and `CatalogTimeframeConfigSlot(i)` using semantic catalog rows.
- `StrategyCatalog` resolves slots, never decides. `CatalogFlagEnabled` was removed; the audit remains diagnostic.
- No flag slot may be cast to a strategy type. `ENUM_STRATEGY_INDEX` and `ENUM_STRATEGY_TYPE` number the same strategies differently and the type enum has gaps. Roster text and roster counts now come from row loops.
- `SStrategyDefinition` is the whole registration contract. The row gained `registryType`, and `BuildStrategyRegistry` now loops the catalog's indicator rows instead of repeating hand-written enabled/register pairs.
- One weight per strategy. `ApplyCatalogWeightOverrides()` runs after the registry aggregator initializes and before `InitializeEnterpriseManagers()`, writing each row's resolved `InpWeight*` into `SStrategyDefinition.weight`.
- Per-strategy intrabar-eligibility inputs, enum, registry metadata, and helper classes were removed because they had no decision-path consumer.
- `MAX_STRATEGY_CONFIGS` = 23. `StrategyConfigBuilder` initializes every timeframe to `PERIOD_CURRENT` and overrides slots 0 (Momentum) and 4 (Candlestick).

#### 2.2.2 Adding or Removing a Strategy (Batch 193: the catalog is the whole contract)

A strategy needs five facts and no other call site:

1. `Strategies/<Name>.mqh` defining a class derived from `IStrategy`.
2. `#include "../../Strategies/<Name>.mqh"` in `StrategyCatalog.mqh`, tagged `// [CAT:<Name>]`.
3. `CATALOG_SIMPLE_CREATOR(CatCreate_<Name>, C<Name>)` on the next anchored line.
4. One `CatalogAdd("<Name>", CAT_KIND_INDICATOR, ..., siIndex, siTimeframeConfigIndex, ..., weight, ..., registryType)` row.
5. `InpEnable<Name>` / `InpWeight<Name>` in each root `.mq5`, written into `config.enable<Name>` / `config.weight<Name>`, the new slot appended to `ENUM_STRATEGY_INDEX`, and one `case` for it in `COrchestratorStrategyFlagBuilder::ConfigEnableForSlot`.

Curated membership is row data since Batch 209 (`SStrategyDefinition::curatedEnable`). Contributor classification is derived from the same row since Batch 208.

#### 2.2.3 Strategy Construction Has One Authority Per Kind (Batch 194, closed by Batch 210)

| Path | Builds | Applies operator inputs | Live? |
|------|--------|------------------------|-------|
| `CStrategyFactory::Create(name)` | the five AI adapters, keyed by `SStrategyDefinition.factoryName` | no — the adapter is configured by `PrepareCatalogAIAdapter` | yes, AI rows only |
| `g_strategyCatalogCreators[i]()` | every indicator strategy | bare `new ClassName()`, then `ConfigureBeforeInit(strategy, name)` | yes |

`ConfigureBeforeInit(strategy, name)` remains the live authority for the values a strategy's `Init` reads for itself. Engines are injected after registration, in `InitializeEnterpriseManagers`: Hurst (+VPIN) into Trend, Hurst (+VPIN) into Support/Resistance, Hurst into Mean Reversion, OU (+Python bridge) into Statistical Arbitrage, and VPIN/OFI onto the manager.

A strategy's type is a fourth identity, and it must be a `GetType()` override. `IStrategy::GetType()` is pure virtual, `CStrategyBase::GetType()` answers `STRATEGY_TYPE_CUSTOM`. The catalog row's `registryType` and the class's `GetType()` must carry the same `STRATEGY_*` value.

---

### 2.3 Extracted Lifecycle Managers

#### CPositionLifecycleManager

- **File:** `Core/Management/PositionLifecycleManager.mqh`
- **Responsibilities:**
  - Signal Reversal Exit (SRE) with breathing room, last-stand zone, profit guard
  - Structural Invalidation exit (ICT/Structure trend flip)
  - Breakeven and trailing stop delegation to `CTradeManager`
  - Safe mode partial profit taking for conservative tier
- **Configurable via:** `ConfigureSRE()` and `ConfigureLifecycle()` from EA inputs

#### CDiagnosticsManager

- **File:** `Core/Management/DiagnosticsManager.mqh`
- **Responsibilities:**
  - Core heartbeat emission (`[HEARTBEAT]`, `[HEARTBEAT-FUNNEL]`, `[CONVERSION-RATES]`, `[NO-SIGNAL-ALERT]`, `[RISK-BUDGET]`)
  - Windowed conversion-rate calculations
  - Indicator manager cleanup
  - NN health checks
  - Counter values passed via `UpdateCounters()` (MQL5-safe)

#### CUnprotectedPositionTracker

- **File:** `Core/Risk/UnprotectedPositionTracker.mqh`
- **Responsibilities:**
  - Track positions without stop-loss protection
  - 3-attempt SL escalation: Escalation-1 (3x ATR), Escalation-2 (broker min distance), Escalation-3 (unconditional close)
  - Fallback stop calculation for synthetic instruments

#### CSyntheticSpikeMonitor

- **File:** `Core/Processing/SyntheticSpikeMonitor.mqh`
- **Responsibilities:**
  - Per-symbol tick-rate spike detection over the registered Deriv synthetics, measured as the M1 tick-volume delta across 1-second windows
  - Trading pause activation and release (the only effect an alarm has; no position is closed here)
- **Owned by:** `CEAOrchestrator` (by value). Holds no pointers to trade, risk, or tick-safety objects — `CRiskCircuitBreaker` is the single halt-and-flatten authority.

#### CTradeAttributionManager

- **File:** `Core/Trading/TradeAttributionManager.mqh`
- **Responsibilities:**
  - Prediction position mapping (prediction ID ↔ position ID)
  - AI prediction position mapping with signal/time tracking
  - AI pending request mapping
  - Pending close profit accumulation
  - NN diagnostics logging and self-test
  - Cluster code utilities and trade comment building

#### CScanSchedulerRegistry

- **File:** `Core/Registry/ScanSchedulerRegistry.mqh`
- **Responsibilities:**
  - Per-symbol bar-rollover memory (`symbol` + `lastBarTime`), consumed by `EAOrchestrator::ProcessNewBars` through `CheckNewBar` — the single new-bar authority for the tick path

---

### 2.4 Pipeline Domain

- **Class:** `CUnifiedSignalPipeline`
- **Responsibilities:**
  - Engine access: `EAOrchestrator` binds its math-engine registry only when `InpPipelineEngineRegistry=true` (default `false`). Without binding, engine-backed filter getters pass through; confidence and time/session controls are configured separately.
  - Cache structural/indicator context once per symbol/timeframe/bar for reuse across strategy votes
  - Apply symbol-class-aware context posture so synthetic indices can bypass FX-style ADX trend assumptions while FX keeps full trend filtering
  - Apply configured pipeline confidence and time/session gates independently of math-registry binding
  - Apply engine-backed trend, volatility, liquidity, structure, and regime/cost gates only when the registry is bound; they pass through by default
  - Recover ATR/Bollinger inputs from raw `CopyRates(...)` data when volatility/regime indicator buffers fault or warm slowly despite mature price history
  - Produce reusable evidence snapshot data (`readinessScore`, `contextScore`, `costScore`, effective confidence floor, soft-threshold pass, readiness class, reuse/staleness flags)
  - Retain the last rejecting filter name and reason for manager-level no-signal summaries
  - Allow bounded soft-threshold promotion when near-threshold confidence is supported by strong readiness/context evidence
  - Attenuate surviving signal confidence by context/readiness/staleness after threshold admission
  - Tolerate transient regime data faults by reusing a recent same-context valid snapshot when safe
  - Allow trend partial-readiness to proceed when the underlying series is mature
  - Tolerate transient trend MA/ATR copy faults by reusing a bounded last-good trend snapshot
  - Trigger bounded `CRegimeEngine` handle self-heal after repeated data faults
  - Apply bounded weak-regime intrabar confidence threshold uplift
  - Emit threshold-source telemetry (`[PIPELINE-THRESHOLD]`) — unreachable while unbound
  - Emit regime/cost veto telemetry (`[REGIME-STATE]`, `[COST-GATE]`, `[ENTRY-VETO]`) — also unreachable while unbound; `[PIPELINE-ENGINES]` at init states which mode a symbol is in

---

### 2.5 Shared AI Feature Contract

- **Class:** `CAIFeatureVectorBuilder`
- The shared base contract is **57 features**, used by the Python Bridge sequence (`60 x 57`). Features `0..54` are OHLCV/indicator-derived; feature `55` is tick-level Order Flow Imbalance context; feature `56` is normalized time since the last synthetic spike, defaulting to `1.0` outside synthetic-style symbols.
- The MT5-native neural/transformer/ONNX contract is **70 features**. Features `57..64` add candlestick patterns, `65..67` add stochastic context, `68` adds the RSI regime zone, and `69` adds normalized MACD histogram slope. The local ONNX deployment contract is `[1,60,70] -> [1,3]`.
- `TrainingDataExporter.mq5` exports the full 70-feature contract. `Python/data_pipeline.py` requires contiguous `feature_00..feature_69` columns and an explicit deployment width of 70 for local ONNX training; raw OHLCV cannot reproduce native tick-derived inputs and is rejected for that target.
- `BuildPythonFeatureSequence()` projects the first 57 runtime features and substitutes explicit unavailable-context defaults for features 55 and 56. It does not claim native tick-feature parity for the bridge.
- Final scaling is per feature across training samples and timesteps. The ONNX scaler sidecar stores `int32 n_features`, followed by one mean and one scale per feature; wrong-width or missing scaler parameters disable inference.
- `BuildNNFeatureVector()` fails closed when required bar/indicator inputs are unavailable instead of filling the vector with synthetic neutral market data.

---

### 2.6 AI Adaptation Domain

- **Runtime owner:** `CAIEngine`
- **Strategy-vote owners:** symbol-scoped adapters in `Core/Strategy/`
- **Responsibilities:**
  - Register only enabled AI adapters; dormant adapter definitions stay out of runtime identity and weighting surfaces
  - Keep the shared transformer encoder bootstrap idempotent
  - Maintain AI runtime configuration, telemetry, and adaptation state
  - Adapt weights and feed updates back to managers through the current runtime control path
  - Gate neural weight mutation behind real trade-linked labels
  - Capture throttled external-LLM reasoning during adaptation when enabled
  - Remain optional at runtime; orchestration/adaptation failure disables AI adaptation without violating trade/risk/execution ownership
  - Enforce a `0.70` minimum runtime confidence floor for the hardened AI defaults
  - Load the paired Python-exported ONNX scaler (`scaler.bin`) before inference; missing or wrong-width parameters disable ONNX feature generation
  - Make runtime topology explicit:
    - `CNextGenStrategyBrain` / Universal Transformer = local feature brain, not a direct live voter
    - `Neural Network AI`, `Transformer AI`, `Ensemble AI` = MT5-native live-voter families
    - `ONNX AI` = Python-trained model executed inside MT5 as a live voter
    - `Python Bridge AI` = optional live voter when its transport is initialized, connected, and dynamically healthy
    - external LLM = reasoning/adaptation sidecar only, not a direct live voter

---

### 2.7 Risk Domain

- **Class:** `CUnifiedRiskManager`
- **Responsibilities:**
  - Single pre-trade veto authority
  - Two-phase validation (`pre-size`, `post-size`)
  - Daily/portfolio risk budgeting and drawdown controls
  - Mark-to-market aware daily budget enforcement
  - Hard veto on unprotected (no-SL) open positions
  - Enforce cluster-aware governance (same-symbol opposing-cluster mutex + per-cluster caps) through `CRiskValidationPipeline`
  - Split budget telemetry (`entry`, `mtm`, `open_exposure`, `effective`) for operator clarity
  - Expose unprotected-position state for runtime remediation workflows
  - Executed-risk registration after successful synchronous sends, scaled by actual fill ratio
  - Portfolio correlation fallback uses bounded value (0.65, capped to `m_maxCorrelation`) when correlation data is unavailable
  - Progressively throttle recommended per-trade risk as daily and portfolio utilization rise
  - Enforce tiered correlation response: reduce position size at `correlationReduceThreshold` (0.4) and block at `correlationBlockThreshold` (0.7)
  - Enforce daily P&L loss limit circuit breaker via `dailyLossLimitPercent`, `CheckDailyLossLimit()`, and `m_dailyLossHaltActive` state
  - Reset daily risk counters at configurable `m_tradingDayStartHour` instead of relying on MT5 server day boundary
  - Apply rationalized safe defaults: 1% base risk, 5% max per trade, 5% daily, 15% portfolio
  - Maintain a scan-time `CVirtualPositionBook` so approved-candidate reservations count against projected daily and portfolio usage
  - Day-rollover uses pure `TradingDayKey()` comparisons
- **Batch 102 family-specific risk overrides:** `SSymbolRiskOverride` struct provides per-family risk and drawdown scaling. CrashBoom: 1.5% risk, 15% drawdown; Volatility: 1.0% risk, 10% drawdown; Step: 0.8% risk, 8% drawdown; Jump: 2.0% risk, 20% drawdown; DEX: 1.5% risk, 15% drawdown.

---

### 2.8 Execution Domain

- **Class:** `CTradeManager`
- **Responsibilities:**
  - Convert approved intent into actual order send
  - Run synchronous market execution by default
  - Enforce execution-level safety checks
  - Block stale or expensive market sends with hard pre-send spread and signal-price drift gates
  - Configurable broker fill policy (IOC/FOK/RETURN)
  - Bounded retries for transient broker retcodes
  - Single bounded retry behavior for `LOCKED` / `FROZEN` retcodes
  - Reprice market orders at submit time and rebuild protective SL/TP from the current market price
  - Validate protective stop modifications against executable quote side with extra stop/freeze cushion
  - Perform one widened retry on `TRADE_RETCODE_INVALID_STOPS` before surfacing a protective-modification failure
  - Emergency-aware protective modification flow
  - Expose execution receipt status (`requestId`, retcode, requested/fill volume, request/fill price, slippage points, round-trip latency, retry count, avg fill price)
  - Check market hours before position closure/modification (blocks only when `SYMBOL_TRADE_MODE_DISABLED`, allows `SYMBOL_TRADE_MODE_CLOSEONLY`)

---

### 2.9 Live Authority Domain

- **Owner:** `MultiStrategyAutonomousEA.mq5`
- **Implementation:** `Core/Orchestration/LiveAuthorityResolver.mqh`
- **Responsibilities:**
  - Score each risk-approved candidate (ONNX / AI / indicator / confluence / decision-path quality) and return a live risk multiplier
  - Shadow-only rejection on mode conflict (`INDICATOR_ONLY_MODE`, `AI_ONLY_MODE_NO_AI`) and on `LOW_CONFIDENCE`
  - Track forward-R outcomes for AI and ONNX contributors only
  - Promote a mature AI-only contributor from the bootstrap cap to the promoted floor once samples, expectancy, profit factor and loss-streak gates all pass
  - Size the trade with that multiplier (shrink-only by construction — the top rung is 1.0, the only raising branch is clamped to 0.75)
  - Emit `[AUTHORITY-LEARN]` per recorded close and `AuthorityDecision` / `AuthorityReject` JSON events
- **Not implemented (documented so the gap is visible):**
  - `result.allowed` is still set `true` unconditionally at the end of `Resolve()`, so the only vetoes remain the two mode checks and `LOW_CONFIDENCE`; the score ladder acts through size, not through permission
  - Per-family demotion back to shadow when forward evidence degrades
  - Trial-window tracking

---

### 2.10 Position Lifecycle Domain

- **Owner:** `MultiStrategyAutonomousEA.mq5` safety/timer lifecycle loop using `CTradeManager::ManageAllPositions(...)`
- **Operator-controlled through:**
  - `InpEnablePositionLifecycleManager`
  - `InpLifecycleBreakevenBufferPoints`
  - `InpLifecycleTrailingDistancePoints`
  - `InpLifecycleTrailingStepPoints`
  - `InpLifecycleUseATRTrailing` (Dynamic ATR-based trailing)
  - `InpLifecycleATRMultiplier` (ATR breathing room)
- **Signal Reversal Exit (SRE):**
  - `InpEnableSignalReversalExit`: Close on trend flip
  - `InpSignalReversalMinConfidence`: Noise filter for exit signals (0.58)
  - `InpSignalReversalProfitGuard`: Never close winners via SRE
  - `InpEnableStructuralInvalidation`: Bail if ICT/Structure trend flips
  - `InpSignalReversalMinLossR` / `InpSignalReversalMaxLossR`: Define the "Professional Exit Zone" (25% to 82% of SL)
  - `InpSignalReversalMinTimeSec`: Initial immunity window (45s)
- **Responsibilities:** trailing/BE/partial-close lifecycle handling; scale breakeven, trailing, and partial-close triggers against original stop distance; treat configured pip values as broker-floor-aware minimums; run from the lightweight safety loop once per second; managed by EA magic scope

---

### 2.11 Shared Indicator Domain

- **Class:** `CIndicatorManager`
- **Responsibilities:**
  - Indicator handle cache and shared access
  - Periodic unused release
  - Explicit singleton teardown on deinit
  - Remain the first ATR source for validator/execution sizing, with raw-rate fallback in the EA entry path

---

### 2.12 Chart Visualization Domain

- **Class:** `CChartDrawingManager`
- **Responsibilities:**
  - Centralized chart drawing coordination across all strategies
  - Color scheme management with consistent professional palette
  - Drawing configuration per feature type (structure, SR, OB, FVG, etc.)
  - Chart object limit enforcement (max 900 objects to prevent MT5's 1000 object limit violation)
  - LRU cleanup strategy for stale objects
  - Coordinate validation (time/price)
  - Explicit RGB colors (no bitwise OR)
  - Drawing diagnostics (`[DRAW-LEVELS]`, `[LEVEL-DETAILS]`, `[DRAW-RESULT]`)

---

### 2.13 Regime Detection Domain

- **Class:** `CRegimeEngine`
- **Responsibilities:**
  - Track regime confidence (0.0-1.0) and regime stability bars
  - Confirmed state requiring 3+ bars stability before confirming regime change
  - Enhanced `[REGIME-STATE]` logging

---

### 2.14 Volatility Engine Domain

- **Class:** `CVolatilityEngine`
- **Responsibilities:**
  - `ValidateAtrCalculation()` test function for runtime ATR verification
  - Emits `[ATR-VALIDATE]` telemetry with validation results

---

### 2.15 Python Bridge Integration

- **Class:** `CPythonBridge` in `Core/Utils/PythonBridge.mqh`
- **Files:** `Python/zmq_server.py`, `Core/Utils/Enums.mqh`
- **Responsibilities:**
  - HTTP-based communication with Python server (FastAPI on `http://127.0.0.1:8000`)
  - Connection management (state tracking: `DISCONNECTED`, `CONNECTING`, `CONNECTED`, `ERROR`)
  - Request timeout handling, heartbeat monitoring with configurable interval, reconnection logic with exponential backoff
  - Message serialization validation (JSON structure validation)
  - Version compatibility check (requires server version `1.0.0+`)
  - Health monitoring dashboard with real-time telemetry
  - Local AI fallback mode when bridge is unavailable
  - Family-aware prediction routing (Batch 102): `Predict()` accepts `family_id` and `symbol` params
- **HTTP Endpoints:** `POST /predict`, `GET /health`, `GET /heartbeat`, `GET /version`, `GET /families`, `GET /family/{family_id}`

---

### 2.16 Shared Engine & Scalability (Batch 91)

- **Class:** `CSharedEngineManager` in `Core/Management/SharedEngineManager.mqh`
- **Responsibilities:**
  - Shared read-only TrendEngine, VolatilityEngine, and RegimeEngine across symbols
  - Symbol prioritization based on spread, volume 24h, and custom priority score
  - Dynamic priority recalculation with configurable window
  - Active symbol management with enable/disable controls
- **Engine Sharing Modes:** `SHARING_DISABLED`, `SHARING_READONLY` (default), `SHARING_FULL`

---

### 2.17 Scalping Engine Domain

- **Class:** `CFastScalpEngine` in `Core/Scalp/FastScalpEngine.mqh`
- **Signal Cache:** `CScalpSignalCache` — the per-symbol store, and the only cache its entry path trusts
- **Slow-path cache:** `CFastScalpIndicators` holds one slot (symbol tag + bar time + ATR + RSI)
- **Responsibilities:**
  - Provide tick-level signal evaluation via cached indicator values, bypassing the full consensus pipeline for low-latency scalping entries
  - Manage `SScalpIndicatorCache` struct per symbol (fixed-size array for 20)
  - Separate `UpdateOnNewBar()` (CopyBuffer path) from `UpdateTickValues()` (SymbolInfoDouble-only path)
  - All indicator handles sourced from `CIndicatorManager::Instance()` singleton
  - Support async order execution via `OrderSendAsync()` with `SScalpPendingAsync` tracking
  - Integrate with `OnTradeTransaction()` for async order confirmation routing
- **Dual-Path Processing:**
  - `OnTick()` runs `ProcessScalpFastPath()` for tick-level cached-indicator signal evaluation alongside the existing safety loop
  - `OnTimer()` retains full consensus logic (pipeline → manager → validator → risk → execution)
  - Scalp entries still pass through `CUnifiedRiskManager` pre-trade gating

---

### 2.18 Risk Enhancement Domain (Batch 97)

- **Enhancements to `CUnifiedRiskManager`:**
  - Tiered correlation response: `correlationReduceThreshold` (0.4) reduces position size, `correlationBlockThreshold` (0.7) blocks trade entirely
  - Daily P&L loss limit circuit breaker
  - Broker trading day reset: `m_tradingDayStartHour` (configurable, default 0)
  - Rationalized defaults: baseRiskPerTradePercent=1%, maxRiskPerTradePercent=5%, maxDailyRiskPercent=5%, maxPortfolioRiskPercent=15%
- **Enhancements to `CPositionSizer`:**
  - `POSITION_SIZE_KELLY` mode consolidated to Bayesian Kelly modifier (inert — its only input has no caller)
  - Equity compounding: `CalculateCompoundingMultiplier()` with sqrt upside / linear downside scaling
  - Unified correlation: `SetCorrelationEngine()` delegates to `CCorrelationEngine`
  - Conditional logging: `m_logLevel` gates `LogSizingDecision()` output
  - Stateless refactor: `CalculateSize()` is now truly stateless via `CalculateOptimalPositionSizeCore()`

---

### 2.19 Strategy Intelligence Domain (Batch 97)

- **Enhancements to `CStrategyBase`:**
  - Regime-aware weighting: `GetRegimeConfidenceMultiplier()` scales confidence by regime alignment
  - Volatility direction: `GetVolatilityDirection()` classifies ATR as EXPANDING/CONTRACTING/STABLE
  - Multi-timeframe confluence: `IsAlignedWithHigherTF()` checks EMA50 on next higher timeframe
  - Shared helpers: `LogRejectEvent()`/`RejectSignal()`, `RefreshForNewBar()`/`OnRefreshComponents()`, `ValidateWithRiskManager()`, `LogConsensusDiag()`
- **Enhancements to `CEnterpriseStrategyManager`:**
  - Per-cluster conviction tracking
  - Cross-cluster conflict resolution
- **Enhancements to `CTradeManager`:**
  - Mandatory SL gate: `ExecuteMarketOrder()` rejects trades with `stopLossPips <= 0.0`
  - Conditional logging: `m_logLevel` gates execution quality reports
- **EA-level risk controls:**
  - Min R:R enforcement: 2.0 default, 1.5 for MEAN_REVERSION_CLUSTER
  - Portfolio profit target: `InpDailyProfitTargetPercent` with `InpProfitTrailFactor` trailing floor

---

### 2.20 Equity Curve Manager Domain (Batch 99)

- **Class:** `CEquityCurveManager` in `Core/Risk/EquityCurveManager.mqh`
- **Responsibilities:**
  - Track equity EMA (period=20) to establish adaptive equity baseline
  - Provide position size multiplier: 0.50 when equity < EMA (drawdown protection), 1.0 when equity >= EMA
  - Integrate with `CPositionSizer` as a pre-sizing modifier

---

### 2.21 Bayesian Kelly Modifier Domain (Batch 99)

- **Class:** `CBayesianKellyModifier` in `Core/Risk/PositionSizerModifiers.mqh`
- **Responsibilities:**
  - Beta-Binomial conjugate priors for win-rate estimation
  - Quarter Kelly fraction (25% of full Kelly) for conservative position sizing
  - Prior: Beta(α=2, β=2)
  - Posterior updates from realized trade outcomes

---

### 2.22 CVaR Portfolio Risk Domain (Batch 99)

- **Extension to:** `CPortfolioRiskManager`
- **Responsibilities:**
  - CVaR calculation at 95% confidence level
  - 10% max CVaR risk limit across portfolio
  - 100-trade lookback window for historical tail-risk estimation
  - `IsCVaRLimitExceeded()` gate blocks new entries when portfolio tail risk exceeds threshold

---

### 2.23 Async Trade Executor Domain (Batch 99)

- **Extension to:** `CTradeManager`
- **Responsibilities:**
  - `SendTradeAsync()`: non-blocking order execution via `OrderSendAsync()`
  - `ProcessTradeTransaction()`: `OnTradeTransaction()` callback handler
  - `CheckAsyncTimeouts()`: timeout monitoring for pending async orders
  - Async order state tracking with `SAsyncPendingOrder` struct

---

### 2.24 Commission-Aware Scalp Validation Domain (Batch 99)

- **Extension to:** `CFastScalpEngine`
- **Method:** `IsScalpCostViable()`
- **Responsibilities:**
  - Reject scalp entries when breakeven win-rate requirement > 70% (after commissions)
  - Reject scalp entries when commission cost > 25% of take-profit target
  - Calculate commission-adjusted breakeven win-rate
  - Emit `[SCALP-COST-REJECTED]` when cost viability fails

---

### 2.25 Spike Hunter Engine Domain (Batch 100)

- **Class:** `CSpikeHunterEngine` in `Core/Scalp/SpikeHunterEngine.mqh`
- **Responsibilities:**
  - 3-layer spike detection for synthetic CFD indices:
    - Layer 1: tick velocity ≥ 2.5× rolling average
    - Layer 2: direction accumulation ≥ 12 consecutive ticks in same direction
    - Layer 3: ATR compression ≤ 60% (price squeeze before spike)
  - Symbol-aware direction mapping: PainX→SELL, GainX→BUY, Volatility Index→directional, Jump Index→momentum continuation
  - Independent spike trades with separate magic numbers (magic offset 9000)
  - Push notification alerts throttled at 120s
  - Long-term entry cooldown of 60s to prevent re-entry into fading spikes

---

### 2.26 Hurst Engine Domain (Batch 101)

- **Class:** `CHurstEngine` in `Core/Engines/HurstEngine.mqh`
- **Responsibilities:**
  - Fractal persistence estimation via variance-time Hurst exponent
  - Classify market persistence: H > 0.5 (trending), H ≈ 0.5 (random walk), H < 0.5 (mean-reverting)
  - Provide `GetHurstExponent()` and `GetPersistenceMultiplier()` for strategy weight scaling

---

### 2.27 OU Process Engine Domain (Batch 101)

- **Class:** `COrnsteinUhlenbeckEngine` in `Core/Engines/OrnsteinUhlenbeckEngine.mqh`
- **Responsibilities:**
  - Mean-reversion speed estimation via OLS regression on price series
  - OU-adjusted z-scores integrated into `StatisticalArbitrageStrategy`
  - Estimate mean-reversion half-life from OU parameters

---

### 2.28 OFI Proxy Engine Domain (Batch 101)

- **Class:** `COrderFlowImbalanceEngine` in `Core/Engines/OrderFlowImbalanceEngine.mqh`
- **Responsibilities:**
  - Proxy order flow imbalance from tick classification at 3 time scales
  - Welford online z-score normalization for streaming OFI values
  - Directional confirmation filter integrated into consensus pipeline

---

### 2.29 VPIN Filter Domain (Batch 101)

- **Class:** `CVPINFilter` in `Core/Risk/VPINFilter.mqh`
- **Responsibilities:**
  - Volume-synchronized probability of informed trading (VPIN) from tick data
  - Toxicity-based position sizing: reduce size when VPIN exceeds threshold
  - Trade blocking when informed trading probability is critically high

---

### 2.30 Deriv Asset Profiler Domain (Batch 102)

- **Class:** `CDerivAssetProfiler` in `Core/Processing/DerivAssetProfiler.mqh`
- **Responsibilities:**
  - Auto-detect which of 18 Deriv synthetic index families a symbol belongs to
  - Provide per-family trading parameters via `SDerivProfile` (20 fields per family)
  - Map families to magic number offsets via `GetMagicOffset(symbol)` (offsets 9000-9900)
  - Integrate with `CEnterpriseStrategyManager` via `SetDerivProfiler()` and `ApplyFamilyEngineWeights()`

---

### 2.31 Grid Recovery Engine Domain (Batch 102)

- **Class:** `CGridRecoveryEngine` in `Core/Scalp/GridRecoveryEngine.mqh`
- **Responsibilities:**
  - Provide grid recovery for mean-reverting synthetic families
  - Activate only when Hurst exponent < `activationHurstThreshold` (0.45)
  - Support two progression modes: Modified Martingale and Fibonacci
  - Per-level SL = ATR × `slAtrMultiplier`, TP = `tpAtrMultiplier` × grid spacing
  - Magic offset 8000 from base EA magic
  - Max 8 grid levels with configurable `maxDrawdownPercent` (15%) cap

---

### 2.32 ATR Scalping Engine Domain (Batch 102)

- **Class:** `CATRScalpingEngine` in `Core/Scalp/ATRScalpingEngine.mqh`
- **Responsibilities:**
  - Provide ATR-based scalping for between-spike/between-jump trading on Jump, DEX, and Hybrid families
  - Implement spike window avoidance: learn spike intervals from `CSpikeHunterEngine`
  - Entry conditions: EMA fast/slow trend alignment + RSI filter (30-70) + spread < `spreadMaxATRRatio` × ATR
  - SL = ATR × `slAtrMultiplier` (1.5), TP = ATR × `tpAtrMultiplier` (2.0)
  - Magic offset 7000 from base EA magic

---

### 2.33 Deriv Python ML Stack (Batch 102)

- **Feature Pipeline** (`Python/data_pipeline.py`):
  - `build_deriv_family_features()` returns 26 feature columns (8 signal features + 18 family one-hot encoding)
  - `get_feature_count(family_id)`: returns 57 for universal (family_id=-1), 83 for Deriv families
- **Family-Specific Training Scripts:** `train_deriv_catboost.py`, `train_deriv_xgboost.py`, `train_deriv_lgbm.py`, `train_deriv_stacker.py`
- **Server Routing** (`Python/zmq_server.py` v1.1.0): `FAMILY_IDS` dict, `_load_family_models()`, `_detect_family_from_symbol()`, `_predict_family()`
- **MQL5 Bridge Protocol:** `DetectFamilyId(symbol)`, `CPythonBridge::Predict()` extended with `family_id` and `symbol`, `SPythonBridgeResponse` extended with family fields

---

### 2.34 Multi-Asset Class Profiler Domain (Batch 103)

- **Class:** `CMultiAssetProfiler` in `Core/Processing/MultiAssetProfiler.mqh`
- **Responsibilities:**
  - Auto-detect which of 10 asset classes a symbol belongs to
  - Provide per-asset-class trading parameters via `SAssetProfile` (14 fields per asset class)
  - Map asset classes to magic number offsets (Forex=+7000, Metals=+7100, Indices=+7200, Energies=+7300, Deriv=+9000-9400)
  - Wrap `CDerivAssetProfiler` internally for fine-grained Deriv family detection
  - Integrate with `CEnterpriseStrategyManager` via `SetMultiAssetProfiler()` and `ApplyAssetClassEngineWeights()`

---

### 2.35 Multi-Asset Python ML Stack (Batch 103)

- **Asset-Class Feature Pipeline** (`Python/data_pipeline.py`):
  - `build_forex_features()`, `build_metals_features()`, `build_indices_features()`, `build_energies_features()`
  - `get_asset_class_feature_count(asset_class)`: returns 60 (Forex), 61 (Metals/Indices), 60 (Energies)
- **Asset-Class Training Scripts:** `train_forex_lgbm.py`, `train_metals_catboost.py`, `train_indices_xgboost.py`, `train_energies_xgboost.py`
- **Server Routing:** `ASSET_CLASS_NAMES` dict, `_load_asset_class_models()`, `_predict_asset_class()`

---

### 2.36 Asset-Class Engine Weight Adjustment (Batch 103)

- **Method:** `CEnterpriseStrategyManager::ApplyAssetClassEngineWeights(symbol)`
- **Multipliers:**
  - **Forex:** Trend 1.3x, VolBreakout 1.2x, MeanRevert 0.7x
  - **Metals:** VolBreakout 1.5x, MeanRevert 0.5x
  - **Indices:** MeanRevert 1.5x, VolBreakout 0.5x, Trend 0.8x
  - **Energies:** VolBreakout 1.4x, Trend 1.2x
- Deriv symbols delegate to existing `ApplyFamilyEngineWeights()`

---

### 2.37 Trend & S/R Strategy Enhancement (Batch 103)

- **CTrendSignalEnhancer:** EMA slope momentum detection and trend freshness scoring
- **CSRSignalScorer:** Weighted soft confluence scoring (0-100) replacing hard AND logic for S/R bounce
- **CStrategyTrend v2.1:** Hurst regime filter, VPIN toxicity filter, EMA momentum bonus, freshness multiplier, trailing stop integration
- **CStrategySupportResistance:** Hurst filter, VPIN filter, drawing throttle

---

### 2.38 ICT/SMC Strategy Overhaul (Batch 103)

Five new ICT/Smart Money Concepts strategies:

- **CFVGScalperStrategy:** FVG gap detection with OB freshness filter + rejection candle confirmation. Tier 2, STRUCTURE_CLUSTER, weight 1.8.
- **CTurtleSoupStrategy:** Liquidity sweep detection via CHOCH/CISD confirmation + FVG confluence bonus. Tier 2, STRUCTURE_CLUSTER, weight 1.6.
- **CBreakerBlockStrategy:** Failed OB → breaker conversion + price retest + opposing FVG + CISD displacement. Tier 2, STRUCTURE_CLUSTER, weight 1.7.
- **CNYOpenGapStrategy:** NY session open gap (NDOG) fade during 13:30-14:00 UTC. Tier 3, STRUCTURE_CLUSTER, weight 1.3, session-limited.
- **CAsianRangeBreakStrategy:** Asian session range breakout during London open. Tier 3, STRUCTURE_CLUSTER, weight 1.3, session-limited.

**Component Upgrades:** `AdvancedOrderBlocks.mqh` (GetFreshness), `MarketStructureAnalyzer.mqh` (5 fast structure detection methods), `LiquidityDetector.mqh` (SExternalLiquidityPool struct)

---

### 3. Managed Strategies

#### 3.1 Core Retained Set

| Strategy | Cluster | Weight | Description |
|----------|---------|--------|-------------|
| Momentum | — | 1.0 | Four-indicator momentum with optional scalp mode |
| Trend | — | 1.2 | EMA crossover, ADX, multi-timeframe alignment |
| Support/Resistance | — | 1.8 | S/R levels with Fibonacci confluence |
| Candlestick | — | 0.8 | Engulfing, pin bar, Doji patterns |
| Mean Reversion | — | 1.8 | Bollinger band reversion with z-score filtering |
| Volatility Breakout | — | 2.0 | ATR compression breakouts |
| Statistical Arbitrage | MEAN_REVERSION_CLUSTER | 1.5 | Pair spread reversion (requires Python bridge) |
| FVG Scalper | STRUCTURE_CLUSTER | 1.8 | Fair value gap entries with structure alignment |
| Turtle Soup | STRUCTURE_CLUSTER | 1.6 | Liquidity sweep detection with confirmation |
| Breaker Block | STRUCTURE_CLUSTER | 1.7 | Failed order block retests |
| NY Open Gap | STRUCTURE_CLUSTER | 1.3 | New York open gap fades (session-limited) |
| Asian Range Break | STRUCTURE_CLUSTER | 1.3 | Asian session range breakouts (session-limited) |
| Liquidity Sweep | — | 1.9 | Sweep-and-reclaim entries |
| Range Compression | — | 1.7 | Compression breakouts with a trend cluster |
| Donchian Breakout | — | 1.6 | Donchian channel breakouts |
| RSI 2 Pullback | — | 1.5 | RSI(2) mean-reversion pullbacks |
| Daily Level Breakout | — | 1.7 | Daily level breakouts |
| Daily Level Fade | — | 1.5 | Daily level fades |
| EMA Ribbon | — | 1.6 | EMA ribbon trend following |
| Gap Continuation | — | 1.5 | Gap continuation trades |
| Opening Range Breakout | — | 1.7 | Opening range breakouts |
| ICT Session Gap | — | 1.5 | ICT session gap detection |
| ICT Structure Shift | — | 1.6 | ICT structure shift detection |

**Removed Strategies:**
- ~~Elliott Wave~~ — Deleted (~1,600 lines removed, unreliable)
- ~~Fibonacci~~ — Merged into Support/Resistance as CFibConfluence module
- ~~RSI, Mean Reversion, Swing, Volatility, MACD, Bollinger, Ichimoku, Harmonic, legacy SMC wrapper~~ — Previously retired

#### 3.2 AI Strategy Adapters

| Adapter | Type | Description |
|---------|------|-------------|
| Neural Network | MT5-native live voter | Feedforward network with online learning |
| Transformer | MT5-native live voter | Multi-scale attention model |
| Ensemble | MT5-native live voter | Stacked CatBoost, XGBoost, and LightGBM models |
| ONNX | MT5-native live voter | Python-trained model executed inside MT5 |
| Python Bridge | Optional live voter when enabled and healthy | External inference through ZMQ/HTTP bridge; observe mode provides telemetry without live voting |

Registration is registry-driven and active-only: disabled adapters are not instantiated into managers or orchestrator identity sets.

#### 3.3 Curated Runtime Profile

Curated mode is a baseline recommendation while live-authority defaults decide whether a candidate can actually send.

- **Default authority roster:** AI/ONNX and retained indicator strategies can contribute; ordinary live trades require quorum, while high-confidence AI/ONNX packets can use the explicit authority gate.
- Disabled strategies and disabled AI adapters are not registered into managers/orchestrator by default.
- Symbol-class governance: FX symbols keep the full enabled roster; synthetic symbols switch to a lean structure-first profile when structure-capable strategies are enabled.

---

### 4. Decision Pipeline (Signal to Execution)

#### 4.1 Cadence Selection

- Startup emits per-symbol symbol-selection evidence as `[SYMBOL-UNIVERSE]`
- New-bar path: conservative scan cadence
- Intrabar path: timer-driven scans when enabled
- Heavy evaluation work is cycle-budgeted: pending new-bar symbols are selected first, deferred cleanly when the cycle budget is exhausted
- Startup/runtime symbol-state priming seeds one pending new-bar evaluation per validated symbol
- Cadence: the consensus entry scan runs once per tick; `CSignalGenerator::EvaluateSymbol` gates each symbol to one evaluation per bar of the chart's timeframe. `InpMaxSignalEvaluationsPerCycle` (default 8) bounds scan work.

#### 4.2 Signal Path

1. Manager consensus + confluence
2. Strategy `OnNewBar(...)` prepares per-bar state only; consensus owns the single authoritative `GetSignal(...)` invocation
3. Manager applies role/cluster governance and evaluates quorum via normalized weighted conviction pooling
4. Dynamic weight decay: strategies filtering ≥ 15 consecutive cycles have live weight decayed by 5% rate; weight recovers when strategy votes again
5. Manager reduces denominator weight by contribution class before support-ratio math
6. Manager classifies intrabar strategies as `OFF`, `PROBE`, or `LIVE` before pipeline work is spent
7. Symbol-class profiles shape live participation

#### 4.3 Signal Evaluation Modes

- Entry generation uses `EVAL_MODE_NEW_BAR`; no per-strategy intrabar-eligibility input or catalog policy gate remains.
- `InpMaxSignalEvaluationsPerCycle` bounds scan work, while repeated no-signal cycles use a separate symbol dormancy cooldown.
- Position-lifecycle reversal checks request `EVAL_MODE_INTRABAR`; the consensus engine applies mode-specific quorum and support rules.
- `InpMomentumScalpTimeframe` and `InpCandlestickIntrabarTimeframe` select strategy input timeframes, not intrabar voter participation.
