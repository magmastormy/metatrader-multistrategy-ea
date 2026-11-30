# Core — EA Runtime Engine

This is the **heart of the Multi-Strategy Autonomous EA**. Everything in `Core/` is compiled into both `MultiStrategyAutonomousEA.mq5` (production) and `MultiStrategyTestingEA.mq5` (test harness). It contains the orchestration root, consensus engine, risk authority, execution manager, position lifecycle, AI runtime, mathematical engines, signal pipeline, registries, logging, and all supporting utilities.

---

## Design Principles

| Principle | Meaning |
|-----------|---------|
| **Single composition root** | `CEAOrchestrator` owns all subsystem initialization and cadence |
| **Fail-closed risk** | Missing prices, stops, or tick data = zero risk is never assumed; risk authority vetoes on missing data |
| **Active-only registration** | Disabled strategies/adapters do not enter runtime pools or denominator math |
| **Startup risk envelope** | Startup inputs define the hard ceiling; live overrides can only tighten, never raise |
| **Explicit ownership** | Every runtime object has exactly one owner; no shared mutable state without a named authority |

---

## Top-Level File Inventory

| File | Purpose |
|------|---------|

*(Core is organized entirely by subdomain — see sections below)*

---

## Subdomain Map

| Subdirectory | Domain | File Count | Key Classes |
|--------------|--------|------------|-------------|
| `AI/` | AI feature pipeline, ONNX, scaler, volatility regime | 8 | `CAIFeatureVectorBuilder`, `CPipelineScaler`, `CFeaturePipelineONNX` |
| `Cache/` | Indicator and consensus caching | 2 | `CATRCache`, `CConsensusCache` |
| `Config/` | Shared inputs, live config reloader | 2 | `CSharedEAInputs`, `CLiveConfigReloader` |
| `Engines/` | Mathematical engines (43 files) | 43 | `CHurstEngine`, `CRegimeEngine`, `CVPINFilter`, `CTrendEngine`, etc. |
| `Factory/` | Strategy instantiation | 1 | `CStrategyFactory` |
| `Management/` | Consensus, diagnostics, lifecycle, performance | 26 | `CEnterpriseStrategyManager`, `CConsensusEngine`, `CDiagnosticsManager`, `CPositionLifecycleManager` |
| `Monitoring/` | Performance analytics, equity curve, risk triggers | 7 | `CPerformanceAnalytics`, `CPerfAnalyticsEquity`, `CSymbolHealthMonitor` |
| `Orchestration/` | **Primary coordination root** | 15 | `CEAOrchestrator`, `CSignalGenerator`, `CCandidateBuilder`, `CTradeExecutor`, `CLiveAuthorityResolver` |
| `Pipeline/` | Signal pipeline filters | 6 | `CUnifiedSignalPipeline` |
| `Position/` | Position state management | 3 | `CPositionManager`, `CPositionMgrStateStore` |
| `Processing/` | Deriv/multi-asset profiling, spike monitor | 3 | `CDerivAssetProfiler`, `CMultiAssetProfiler`, `CSyntheticSpikeMonitor` |
| `Registry/` | Unified registry access | 5 | `CRegistryAggregator`, `CMathematicalEngineRegistry`, `CNeuralNetRegistry`, etc. |
| `Risk/` | Risk authority (24 files) | 24 | `CUnifiedRiskManager`, `CRiskValidationPipeline`, `CPositionSizer`, `CRiskCircuitBreaker` |
| `Scalp/` | Fast-scalp, spike hunter, grid recovery (35 files) | 35 | `CFastScalpEngine`, `CSpikeHunterEngine`, `CGridRecoveryEngine`, `CATRScalpingEngine` |
| `Signals/` | Signal diagnostics | 1 | `CSignalDiagnostics` |
| `Strategy/` | Strategy catalog, registry, AI adapters | 8 | `CStrategyCatalog`, `CStrategyRegistry`, AI adapters |
| `Trading/` | Trade execution, attribution, preflight (14 files) | 14 | `CTradeManager`, `CTradeAttributionManager`, `CTradeMgrPreflight` |
| `Utils/` | Utilities, logging, error handling, Python bridge (35 files) | 35 | `CStructuredLogger`, `CJsonLogger`, `CPythonBridge`, `CEAClock`, `CEnums` |
| `Validation/` | Walk-forward validator | 1 | `CWalkForwardValidator` |
| `Visualization/` | Chart drawing, risk dashboard | 2 | `CChartDrawingManager`, `CRiskDashboardPanel` |

---

## 1. Orchestration (`Core/Orchestration/`)

**This is the primary coordination root.** All runtime flow passes through here.

### `CEAOrchestrator` (`EAOrchestrator.mqh`)
The composition root. Owns all subsystem initialization in deterministic order:

1. Initialize mandatory trade/risk/runtime systems
2. Initialize optional AI subsystems (conditional, degrade gracefully)
3. Validate symbols + log `[ACCOUNT-CAPACITY]`
4. Initialize Python Bridge (if enabled)
5. Build active-only strategy registry, resolve strategy timeframes
6. Initialize per-symbol `CEnterpriseStrategyManager` instances
7. Rebuild scheduler state; prime pending new-bar work
8. Run cadence loops (`OnTick` → safety loop, `OnTimer` → heavy logic)

**Key methods:** `Initialize()`, `OnTick()`, `OnTimer()`, `OnDeinit()`, `GenerateAndProcessSignals()`

### Supporting Modules

| File | Responsibility |
|------|---------------|
| `OrchestratorConfig.mqh` | `SOrchestratorConfig` struct + helper structs (pure data) |
| `StrategyConfigBuilder.mqh` | Pure EA-input → config mapping (no runtime behavior) |
| `OrchestratorFwd.mqh` | Forward declarations |
| `OrchestratorMathEngineHub.mqh` | Mathematical engine hub — single creation path via `CreateEnginesForSymbol()` |
| `OrchestratorModeResolver.mqh` | EA mode resolution (`INDICATOR_ONLY` / `AI_ONLY` / `HYBRID`) |
| `OrchestratorProfitGuard.mqh` | Portfolio profit target trailing |
| `OrchestratorStrategyFlagBuilder.mqh` | Builds `strategyFlags[]` from catalog rows (single producer) |
| `OrchestratorSymbolClassifier.mqh` | Symbol-class-aware strategy roster building |
| `SignalGenerator.mqh` | Extracts consensus evaluation logic |
| `CandidateBuilder.mqh` | Builds trade candidates from validated signals (SL/TP, sizing, magic) |
| `TradeExecutor.mqh` | Executes approved candidates through `CTradeManager` |
| `LiveAuthorityResolver.mqh` | Scores risk-approved candidates, returns live risk multiplier (shrink-only) |
| `GlobalDefs.mqh` | Global variable definitions (declared extern) |
| `HeartbeatTelemetry.mqh` | Heartbeat payload construction |

---

## 2. Risk Domain (`Core/Risk/`)

**24 files.** This is the centralized pre-trade veto authority.

### `CUnifiedRiskManager` (`UnifiedRiskManager.mqh`)
Single pre-trade veto authority with two-phase validation (`pre-size`, `post-size`):

- Daily/portfolio risk budgeting and drawdown controls
- Mark-to-market aware daily budget enforcement
- Hard veto on unprotected (no-SL) open positions
- Cluster-aware governance (same-symbol opposing-cluster mutex + per-cluster caps)
- Executed-risk registration after successful sends (scaled by actual fill ratio)
- Progressive risk throttling as daily/portfolio utilization rises
- Maintains `CVirtualPositionBook` for approved-candidate reservations

### `CRiskValidationPipeline` (`RiskValidationPipeline.mqh`)
Post-size validation pipeline. Runs after `CPositionSizer` computes lot size.

### `CPositionSizer` (`PositionSizer.mqh`)
Stateless position sizing via `CalculateOptimalPositionSizeCore()`. Supports:
- Fixed risk sizing
- Kelly criterion (quarter Kelly via `CBayesianKellyModifier`)
- Equity compounding (sqrt upside / linear downside)
- Volatility targeting
- ADX lot tiering
- Correlation adjustment

### Other Risk Modules

| File | Purpose |
|------|---------|
| `BasketEquityStop.mqh` | Account-level equity stop (drawdown threshold → halt or close) |
| `CompoundingTierManager.mqh` | Auto-tier switching at equity milestones |
| `CorrelationEngine.mqh` | Position correlation computation |
| `EquityCurveManager.mqh` | Equity EMA tracking; 0.5× size when equity < EMA |
| `FullMarginMode.mqh` | Tier-conditional full margin mode (dormant by default) |
| `PortfolioRiskManager.mqh` | CVaR at 95% confidence; 10% max CVaR risk limit |
| `PositionSizerModifiers.mqh` | Sizing modifier chain (drawdown, momentum, correlation, Kelly) |
| `RiskAdaptiveTuner.mqh` | Adaptive risk level tuning |
| `RiskCircuitBreaker.mqh` | Emergency halt authority; margin ladder driver |
| `RiskClusterBudget.mqh` | Per-cluster position caps |
| `RiskClusterCodec.mqh` | Cluster code encoding/decoding from position comments |
| `RiskMarginHealth.mqh` | Margin level monitoring (30s poll) |
| `RiskOpposingConflictGuard.mqh` | Opposing-position conflict detection |
| `RiskSymbolStats.mqh` | Per-symbol win-rate/profit-factor (memoized, 60s TTL) |
| `RiskTieredCorrelation.mqh` | Tiered correlation response (reduce at 0.4, block at 0.7) |
| `RiskTierManager.mqh` | Risk tier policy application |
| `RiskValidationStats.mqh` | Risk validation statistics tracking |
| `SafeModeConfig.mqh` | Safe-mode configuration (dormant) |
| `UnprotectedPositionTracker.mqh` | 3-attempt SL escalation for unprotected positions |
| `VirtualPosition.mqh` | Virtual position book for candidate reservations |
| `VPINFilter.mqh` | Volume-synchronized probability of informed trading |

---

## 3. Management (`Core/Management/`)

**26 files.** Consensus, diagnostics, lifecycle, and strategy performance management.

### `CEnterpriseStrategyManager` (`EnterpriseStrategyManager.mqh`)
One instance per managed symbol. Owns:
- Registered strategies (core + AI adapters)
- Strategy voting and confidence aggregation
- Quorum rules by evaluation mode (new-bar vs intrabar)
- Role/cluster governance
- Health score modulation of live vote influence
- Conviction computation from pipeline evidence
- Veto codes (`zero_voter`, `single_voter_confidence`, `sparse_support`, etc.)

### `CConsensusEngine` (`ConsensusEngine.mqh`)
Consensus evaluation: weighted conviction pooling, quorum resolution, conflict veto.

### `CDiagnosticsManager` (`DiagnosticsManager.mqh`)
Core heartbeat emission: `[HEARTBEAT]`, `[HEARTBEAT-FUNNEL]`, `[CONVERSION-RATES]`, `[NO-SIGNAL-ALERT]`, `[RISK-BUDGET]`. Journal + JSON log since Batch 218.

### `CPositionLifecycleManager` (`PositionLifecycleManager.mqh`)
Position lifecycle after entry:
- Signal Reversal Exit (SRE) with breathing room, last-stand zone, profit guard
- Structural Invalidation exit
- Breakeven and trailing stop delegation to `CTradeManager`
- Safe mode partial profit taking (conservative tier)

### Other Management Modules

| File | Purpose |
|------|---------|
| `AttributionDelegator.mqh` | Trade attribution delegation |
| `ConsensusWeightingConfig.mqh` | Consensus weight configuration |
| `DiagMgrAIVote.mqh` | AI vote diagnostics |
| `DiagMgrHeartbeat.mqh` | Heartbeat diagnostics |
| `EntStrategyQuorumConfig.mqh` | Quorum configuration per entity |
| `EntStrategySignalContext.mqh` | Signal context per entity |
| `EntStrategyTypes.mqh` | Entity strategy types |
| `PosLifecycleExit.mqh` | Position lifecycle exit logic |
| `PosLifecycleLossGuard.mqh` | Loss guard (adverse momentum exit) |
| `PosLifecycleMagicFilter.mqh` | Magic number filtering for lifecycle |
| `PosLifecyclePyramid.mqh` | Pyramiding (dormant) |
| `PosLifecycleVolatility.mqh` | Volatility-based SL/TP management |
| `PostConsensusValidator.mqh` | Multi-tier validation after consensus |
| `StrategyLifecycle.mqh` | Strategy enable/disable governance |
| `StrategyMgrInfrastructure.mqh` | Strategy manager infrastructure |
| `StrategyMgrRoster.mqh` | Strategy roster management |
| `StrategyMgrTradeFeedback.mqh` | Trade feedback to strategies |
| `StrategyPerformanceHealth.mqh` | Strategy performance and health tracking |
| `StrategyRegistryState.mqh` | Strategy registry state |
| `StrategyScoreboard.mqh` | Strategy scoreboard |
| `StrategyStateReporter.mqh` | Strategy state reporting |
| `SymbolUniverseBuilder.mqh` | Symbol universe construction |

---

## 4. Trading (`Core/Trading/`)

**14 files.** Trade execution, attribution, preflight checks, and order management.

### `CTradeManager` (`TradeManager.mqh`)
Converts approved intent into actual order send:
- Synchronous market execution by default; async via `OrderSendAsync()`
- Mandatory SL gate: rejects `stopLossPips <= 0.0`
- Hard pre-send spread and signal-price drift gates
- Configurable fill policy (IOC/FOK/RETURN)
- Bounded retries for transient broker retcodes
- Execution receipt status tracking

### `CTradeAttributionManager` (`TradeAttributionManager.mqh`)
Prediction position mapping (prediction ID ↔ position ID), AI pending request mapping, pending close profit accumulation, NN diagnostics logging.

### Other Trading Modules

| File | Purpose |
|------|---------|
| `ExecutionQualityTracker.mqh` | Execution quality metrics (slippage, latency, fill rates) |
| `PositionStateTracker.mqh` | Position state tracking |
| `TradeDescriptor.mqh` | Trade request descriptor |
| `TradeMgrAsyncExecutor.mqh` | Async order execution and reconciliation |
| `TradeMgrConfirmationQueue.mqh` | Order confirmation queue |
| `TradeMgrPreflight.mqh` | Pre-send validation (spread, drift, stops) |
| `TradeMgrPricing.mqh` | Trade pricing calculations |
| `TradeMgrSymbolTradeRegistry.mqh` | Per-symbol trade registry |
| `TradeRetcodeClassifier.mqh` | Broker retcode classification |
| `TradeSpreadCostModel.mqh` | Round-trip spread cost model |
| `TradeStatsTracker.mqh` | Trade statistics tracking |
| `TradeTypes.mqh` | Trade type enums and structs |

---

## 5. Engines (`Core/Engines/`)

**43 files.** Mathematical and market analysis engines.

### Regime & Trend
| File | Purpose |
|------|---------|
| `CHurstEngine.mqh` | Fractal persistence via variance-time Hurst exponent |
| `CRegimeEngine.mqh` | Market regime detection with confidence and stability |
| `CRegimeComposite.mqh` | Composite regime from multiple engines |
| `CRegimeFault.mqh` | Regime fault detection |
| `CRegimeHandles.mqh` | Regime indicator handle management |
| `CRegimeSpread.mqh` | Regime spread analysis |
| `CRegimeTelemetry.mqh` | Regime telemetry logging |
| `CRegimeTypes.mqh` | Regime type enums |
| `CRegimeVolatility.mqh` | Regime volatility classification |
| `CTrendEngine.mqh` | Trend strength and direction |
| `CTrendADX.mqh` | ADX-based trend analysis |
| `CTrendMath.mqh` | EMA fallback series calculation |
| `CTrendMTF.mqh` | Multi-timeframe trend |
| `CTrendReadiness.mqh` | Trend readiness checking |
| `CTrendRegime.mqh` | Trend regime classification |
| `CTrendStrength.mqh` | Trend strength scoring |
| `CTrendTypes.mqh` | Trend type enums |

### Volatility & Structure
| File | Purpose |
|------|---------|
| `CVolatilityEngine.mqh` | ATR calculation and validation |
| `CVolatilityTargeting.mqh` | Volatility-targeting position sizing |
| `CStructureEngine.mqh` | Market structure detection |
| `CStructureBOSCHoCH.mqh` | BOS/CHOCH detection |
| `CStructureLiquidity.mqh` | Structure liquidity analysis |
| `CStructureScore.mqh` | Structure scoring |
| `CStructureSwing.mqh` | Swing point detection |
| `CStructureTypes.mqh` | Structure type enums |

### Signal & Flow
| File | Purpose |
|------|---------|
| `COrderFlowImbalanceEngine.mqh` | Proxy OFI from tick classification at 3 time scales |
| `COrnsteinUhlenbeckEngine.mqh` | Mean-reversion speed via OLS regression |
| `CChangepointDetector.mqh` | Changepoint detection |
| `CFamilyStrategyWeightMatrix.mqh` | Per-family strategy weight matrix |
| `CFibConfluence.mqh` | Fibonacci confluence scoring |
| `CKalmanMeanReversion.mqh` | Kalman filter for mean reversion |
| `CLiquidityEngine.mqh` | Liquidity analysis |
| `CMarketAnalysis.mqh` | Market analysis aggregation |
| `CMarketAnalysisIndicators.mqh` | Market analysis indicators |
| `CMarketAnalysisMetricCache.mqh` | Metric caching |
| `CMarketAnalysisMetrics.mqh` | Metric computation |
| `CMarketAnalysisRegime.mqh` | Regime detection for market analysis |
| `CMarketAnalysisSymbolProfile.mqh` | Symbol profile for market analysis |
| `CMarketAnalysisTypes.mqh` | Market analysis type enums |
| `CSessionWeightManager.mqh` | Session-aware sizing and thresholds |
| `CSkewStepAnalyzer.mqh` | Skew step index phase detection |

---

## 6. Pipeline (`Core/Pipeline/`)

**6 files.** Signal pipeline filters and normalizers.

| File | Purpose |
|------|---------|
| `CUnifiedSignalPipeline.mqh` | Main pipeline — caches structural context, applies confidence/time/session gates, engine-backed gates when registry bound |
| `CSignalPipelineCollector.mqh` | Signal collection |
| `CSignalPipelineFilter.mqh` | Filter chain execution |
| `CSignalPipelineNormalizer.mqh` | Signal normalization |
| `CSignalPipelineTypes.mqh` | Pipeline type definitions |
| `CSignalPipelineWeighter.mqh` | Signal weighting |

### Pipeline Behavior

- `EAOrchestrator` binds math-engine registry only when `InpPipelineEngineRegistry=true` (default `false`)
- Without binding: engine-backed filters pass through; confidence and time/session controls apply independently
- Early-exit on first filter failure; disabled filters skipped entirely
- Produces evidence snapshot: `readinessScore`, `contextScore`, `costScore`, effective confidence floor

---

## 7. Registry (`Core/Registry/`)

**5 files.** Unified registry access points.

| File | Purpose |
|------|---------|
| `CRegistryAggregator.mqh` | Unified access to all registries |
| `CMathematicalEngineRegistry.mqh` | Mathematical engine instances per symbol |
| `CNeuralNetRegistry.mqh` | Neural network instances |
| `CDrawingManagerRegistry.mqh` | Chart drawing manager instances |
| `CScanSchedulerRegistry.mqh` | Per-symbol bar-rollover memory (single new-bar authority) |

---

## 8. Strategy Layer (`Core/Strategy/`)

**8 files.** Strategy catalog, registry, and AI adapters.

| File | Purpose |
|------|---------|
| `CStrategyCatalog.mqh` | Strategy catalog — whole contract for adding/removing strategies |
| `CStrategyRegistry.mqh` | Registered-strategy roster |
| `CStrategyBase.mqh` | Base strategy class with shared helpers |
| `CAIStrategyAdapter.mqh` | Neural Network AI adapter |
| `CTransformerAIStrategyAdapter.mqh` | Transformer AI adapter |
| `CEnsembleAIStrategyAdapter.mqh` | Ensemble AI adapter |
| `COnnxAIStrategyAdapter.mqh` | ONNX AI adapter |
| `CPythonBridgeAIStrategyAdapter.mqh` | Python Bridge AI adapter |

---

## 9. AI (`Core/AI/`)

**8 files.** AI feature pipeline and model management.

| File | Purpose |
|------|---------|
| `CAIFeatureVectorBuilder.mqh` | Builds 57-feature vector (54 base + OFI + spike recovery) |
| `CAIPerformanceFeedback.mqh` | AI performance feedback and retraining request persistence |
| `CFeaturePipelineONNX.mqh` | ONNX feature pipeline |
| `IFeaturePipeline.mqh` | Feature pipeline interface |
| `CNNModelStorage.mqh` | Neural network checkpoint storage (atomic, checksummed) |
| `CONNXInitManager.mqh` | ONNX initialization manager |
| `CPipelineScaler.mqh` | Feature scaler (StandardScaler/RobustScaler format) |
| `CVolatilityRegimeModel.mqh` | Volatility regime model |

---

## 10. Processing (`Core/Processing/`)

**3 files.** Asset classification and synthetic monitoring.

| File | Purpose |
|------|---------|
| `CDerivAssetProfiler.mqh` | Auto-detects 18 Deriv synthetic index families |
| `CMultiAssetProfiler.mqh` | Wraps Deriv profiler; detects 10 asset classes (Forex, Metals, Indices, Energies, Deriv, Universal) |
| `CSyntheticSpikeMonitor.mqh` | Per-symbol tick-rate spike detection; trading pause activation |

---

## 11. Position (`Core/Position/`)

**3 files.** Position state management.

| File | Purpose |
|------|---------|
| `CPositionManager.mqh` | Position state registry and prediction-ID/position maps |
| `CPositionMgrStateStore.mqh` | Position state storage (SL/TP in pips, cluster code, strategy role) |
| `CPositionMgrMagicFilter.mqh` | Magic number filtering for positions |

---

## 12. Scalp (`Core/Scalp/`)

**35 files.** Fast-scalp engine, spike hunter, grid recovery, ATR scalping.

### Fast Scalp Engine (`CFastScalpEngine`)
Tick-level signal evaluation via cached indicator values. Bypasses full consensus pipeline for low-latency entries. Still passes through `CUnifiedRiskManager` pre-trade gating.

| File | Purpose |
|------|---------|
| `CFastScalpEngine.mqh` | Main fast-scalp engine |
| `CScalpSignalCache.mqh` | Per-symbol indicator cache (20 symbols) |
| `CFastScalpEntry.mqh` | Entry logic |
| `CFastScalpExit.mqh` | Exit logic |
| `CFastScalpSizing.mqh` | Position sizing |
| `CFastScalpRiskBudget.mqh` | Risk budget tracking |
| `CFastScalpFilters.mqh` | Signal filters |
| `CFastScalpIndicators.mqh` | Slow-path indicator cache (1 slot) |
| `CFastScalpPositionTracker.mqh` | Position tracking |
| `CFastScalpTypes.mqh` | Type definitions |
| `CFastScalpAsyncTracker.mqh` | Async order tracking |
| `CFastScalpSignal.mqh` | Signal evaluation (EMA 5/13 crossover + RSI(7) + spread gate) |

### Spike Hunter (`CSpikeHunterEngine`)
3-layer spike detection for synthetic CFD indices:
- Layer 1: tick velocity ≥ 2.5× rolling average
- Layer 2: direction accumulation ≥ 12 consecutive ticks
- Layer 3: ATR compression ≤ 60%
- Requires 2/3 confluence to trigger

| File | Purpose |
|------|---------|
| `CSpikeHunterEngine.mqh` | Main spike hunter engine |
| `CSpikeHunterDetector.mqh` | Spike detection logic |
| `CSpikeHunterDirection.mqh` | Symbol-aware direction mapping |
| `CSpikeHunterExecutor.mqh` | Execution through unified risk |
| `CSpikeHunterAlerts.mqh` | Push notification alerts (throttled 120s) |
| `CSpikeHunterOverrides.mqh` | Per-family parameter overrides |
| `CSpikeHunterTypes.mqh` | Type definitions |

### Grid Recovery (`CGridRecoveryEngine`)
Grid recovery for mean-reverting synthetic families. Activates when Hurst < 0.45. Supports Modified Martingale and Fibonacci progression.

| File | Purpose |
|------|---------|
| `CGridRecoveryEngine.mqh` | Main grid recovery engine |
| `CGridRecoveryExecution.mqh` | Entry/exit execution |
| `CGridRecoveryLevels.mqh` | Grid level calculation |
| `CGridRecoverySequence.mqh` | Progression sequence |
| `CGridRecoveryAtr.mqh` | ATR-based SL/TP |
| `CGridRecoveryDrawdown.mqh` | Drawdown cap (15%) |
| `CGridRecoveryMetrics.mqh` | Metrics tracking |
| `CGridRecoveryTypes.mqh` | Type definitions |

### ATR Scalping (`CATRScalpingEngine`)
ATR-based scalping for between-spike trading on Jump, DEX, Hybrid families. Spike window avoidance.

| File | Purpose |
|------|---------|
| `CATRScalpingEngine.mqh` | Main ATR scalping engine |
| `CATRScalpEntry.mqh` | Entry logic |
| `CATRScalpExit.mqh` | Exit logic (partial-close latch verified against broker volume) |
| `CATRScalpFilter.mqh` | Entry filters |
| `CATRScalpMetrics.mqh` | Metrics |
| `CATRScalpRegistry.mqh` | Symbol registry |
| `CATRScalpSignal.mqh` | Signal evaluation |
| `CATRScalpTypes.mqh` | Type definitions |

---

## 13. Utils (`Core/Utils/`)

**35 files.** Logging, error handling, Python bridge, instruments, and miscellaneous utilities.

### Logging
| File | Purpose |
|------|---------|
| `CStructuredLogger.mqh` | Structured logging with correlation IDs |
| `CJsonLogger.mqh` | JSON log output |
| `CDiagnosticsLogger.mqh` | Diagnostics logging |
| `CSubsystemLogger.mqh` | Per-subsystem logging |
| `CLogMacros.mqh` | Logging macros (`FMT_*`, `LOG_IF`) |

### Error Handling
| File | Purpose |
|------|---------|
| `CEnums.mqh` | Central enum definitions |
| `CErrorHandling.mqh` | Error handling with aggregation and verbosity |
| `CErrorHandlingCore.mqh` | Core error handling |
| `CErrorHandlingFormat.mqh` | Error formatting |
| `CErrorHandlingHealth.mqh` | Error health checks |
| `CErrorHandlingReport.mqh` | Error reporting |
| `CErrorHandlingRetry.mqh` | Retry logic |
| `CErrorHandlingTypes.mqh` | Error type definitions |

### Python Bridge
| File | Purpose |
|------|---------|
| `CPythonBridge.mqh` | HTTP-based communication with Python server |
| `CPyBridgeTransport.mqh` | Transport layer |
| `CPyBridgeProtocol.mqh` | Protocol definition |
| `CPyBridgeTypes.mqh` | Type definitions |
| `CPyBridgeRequests.mqh` | Request building |
| `CPyBridgeHealth.mqh` | Health monitoring |

### Other Utils
| File | Purpose |
|------|---------|
| `CEAClock.mqh` | Deterministic clock (`TimeCurrent()*1000` under tester, `GetTickCount()` live) |
| `CInstruments.mqh` | Symbol detection utilities (Forex, Metals, Indices, Energies, Deriv families) |
| `CIntentTrace.mqh` | Trade intent tracing |
| `CMagicRange.mqh` | Magic number ownership (`IsMagicOwned`, single formula) |
| `CRankingMatrix.mqh` | Candidate ranking matrix |
| `CRiskMath.mqh` | Risk math helpers |
| `CSessionManager.mqh` | Session management |
| `CSignalGuards.mqh` | Signal guards (stop, RR, spread checks per strategy) |
| `CTradeJournal.mqh` | Trade journaling |

---

## 14. Cache (`Core/Cache/`)

**2 files.**

| File | Purpose |
|------|---------|
| `CATRCache.mqh` | ATR indicator handle cache |
| `CConsensusCache.mqh` | Consensus result cache (carries `dominantCluster` since Batch 6) |

---

## 15. Factory (`Core/Factory/`)

**1 file.**

| File | Purpose |
|------|---------|
| `CStrategyFactory.mqh` | Centralized strategy instantiation — eliminates duplicate registration code |

---

## 16. Signals (`Core/Signals/`)

**1 file.**

| File | Purpose |
|------|---------|
| `CSignalDiagnostics.mqh` | Signal diagnostics |

---

## 17. Validation (`Core/Validation/`)

**1 file.**

| File | Purpose |
|------|---------|
| `CWalkForwardValidator.mqh` | Walk-forward validation (ATR SL/TP, cost-aware) |

---

## 18. Monitoring (`Core/Monitoring/`)

**7 files.** Performance analytics and health monitoring.

| File | Purpose |
|------|---------|
| `CPerformanceAnalytics.mqh` | Core performance analytics (circular buffer, MAX_TRADES=1000) |
| `CPerfAnalyticsEquity.mqh` | Equity curve tracking |
| `CPerfAnalyticsReport.mqh` | Performance reporting |
| `CPerfAnalyticsRiskTriggers.mqh` | Risk trigger detection (2-of-5 conservative vote) |
| `CPerfAnalyticsTradeStats.mqh` | Trade statistics |
| `CPerfAnalyticsTypes.mqh` | Type definitions |
| `CSymbolHealthMonitor.mqh` | Per-symbol health monitoring |

---

## 19. Visualization (`Core/Visualization/`)

**2 files.**

| File | Purpose |
|------|---------|
| `CChartDrawingManager.mqh` | Centralized chart drawing coordination (900 object limit, LRU cleanup) |
| `CRiskDashboardPanel.mqh` | Risk dashboard panel |

---

## 20. Config (`Core/Config/`)

**2 files.**

| File | Purpose |
|------|---------|
| `CSharedEAInputs.mqh` | Shared input parameters and config builder (identical in both EAs) |
| `CLiveConfigReloader.mqh` | Live override file reloader (risk keys only) |

---

## Key Runtime Invariants (from AGENTS.md §3)

1. **Risk controls fail-closed** — never bypass shared validation or silently weaken limits
2. **Never treat missing prices, stops, or tick data as zero risk** — or permission to trade
3. **Route new orders through shared validation, execution, and confirmation paths**
4. **Keep the configured symbol universe authoritative** — never inject symbols silently
5. **Apply only supported configuration** — disclose ignored overrides, preserve input authority
