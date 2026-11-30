# System Audit Trace

## Document Metadata

- Scope: End-to-end lifecycle and logic traces
- Current State: Both EA entry points compile with zero errors and zero warnings as of 2026-11-26. No live-broker restart test or paired profitability backtest has been completed for this source state.
- Related: [SYSTEM_STRUCTURE.md](SYSTEM_STRUCTURE.md) for component ownership; [RUNTIME_DECISION_GRAPH.md](RUNTIME_DECISION_GRAPH.md) for decision paths; [changelogs.md](changelogs.md) for dated change history

---

## Current Working-Tree Trace (2026-11-20)

- A signal passes consensus validation, candidate construction, live-authority resolution, authority-based lot scaling, and the unified pre-execution risk check before `CTradeManager` owns the send.
- Virtual risk reservations are counted once; the candidate's own provisional reservation is not added twice during its exposure check.
- Position contributor sets are unioned across fills before close scoring; only exact single-contributor outcomes update per-strategy counters and bounded health scores. Mixed and unattributed outcomes are excluded. Hard auto-parking and its periodic re-enable sweep have been removed; the remaining health-score weight modifier is not dollar-expectancy evidence.
- `InpSymbolsToTrade` is the exact universe; no chart-symbol injection occurs. Live reload applies supported risk keys only and explicitly logs unsupported strategy changes as ignored.
- The default math-engine registry is unbound, so its engine-backed pipeline stages pass through; per-strategy intrabar-eligibility metadata was removed; active Momentum/Candlestick timeframe overrides remain.
- The ensemble adapter reports inference-only operation; the dashboard reports scalp telemetry as unavailable instead of presenting fabricated zero counts.
- Dashboard attention weights, regime transition probabilities, and inferred gate states are unavailable until the EA publishes those values; synthetic demo state is disabled in production builds.
- Safe-mode partial-position tracking had no registration path and was removed rather than presented as an active position safeguard.
- All eight MetaTrader targets compiled with zero errors and zero warnings (historical). Current standalone compilation again reports zero errors and zero warnings for both `MultiStrategyAutonomousEA.mq5` and `MultiStrategyTestingEA.mq5`.
- Synchronous sends persist a PREPARED intent and idempotency key before submission. Submission-attempt state is set at the send boundary, so callers release a virtual reservation only after a definite pre-send failure with no durable owner.
- Async records own reservations across pending and quarantined states. Restart replay reconciles order/deal history before terminal state changes; missing or contradictory evidence remains blocked rather than being treated as a confirmed fill.
- Synchronous retries receive fresh request identities, while an actual repeated submission with the same key remains suppressed.
- AI adapters are opt-in and active-only. Traditional strategies do not require Python, ONNX, or external AI. An AI-only configuration fails closed unless at least one healthy live-voting adapter is enabled and ready.
- AI feature construction abstains on missing raw market inputs. Python Bridge uses 60 x 57 projected features; local MT5 ONNX uses 60 x 70 native features and requires a matching scaler. Raw OHLCV training cannot stand in for the native 70-feature export.
- Full candidate lineage is not yet persisted across restart. Restart-resolved fills without a restored candidate remain unattributed; live crash/reconciliation behavior is still unverified.

---

## Scope

- Primary orchestration: `Core/Orchestration/EAOrchestrator.mqh` (single composition root)
- EA entry point: `MultiStrategyAutonomousEA.mq5` (thin wrapper delegating to EAOrchestrator)
- **Testing EA entry point**: `MultiStrategyTestingEA.mq5` — Standalone testing EA with Complete Test Profile System (45 profiles)
- Symbol decision manager: `Core/Management/EnterpriseStrategyManager.mqh`
- Multi-tier validator: `Core/Signals/TieredSignalValidator.mqh` (Batch 60)
- Filter pipeline: `Core/Pipeline/UnifiedSignalPipeline.mqh`
- AI runtime control: `Core/Engines/AIEngine.mqh`
- AI adapters:
  - `Core/Strategy/AIStrategyAdapter.mqh`
  - `Core/Strategy/TransformerAIStrategyAdapter.mqh`
  - `Core/Strategy/EnsembleAIStrategyAdapter.mqh`
  - `Core/Strategy/OnnxAIStrategyAdapter.mqh`
- AI modules:
  - `AIModules/NeuralNetworkStrategy.mqh`
  - `AIModules/TransformerBrain.mqh`
  - `AIModules/EnsembleMetaLearner.mqh`
  - `AIModules/UniversalTransformerService.mqh`
  - `AIModules/CNeuralCore.mqh` (Modular core)
  - `AIModules/CNeuralTrainingDataManager.mqh` (Training management)
  - `AIModules/CNeuralCheckpointManager.mqh` (Checkpoint I/O)
- Risk authority: `Core/Risk/UnifiedRiskManager.mqh`
- Execution authority: `Core/Trading/TradeManager.mqh`
- Position authority: EA lifecycle loop via `CPositionLifecycleManager::ManagePositions()` → `CTradeManager::ManageAllPositions(...)`. `Core/Position/PositionManager.mqh` is the position-state and prediction-map registry.
- Python bridge: `Core/Utils/PythonBridge.mqh`, `Python/zmq_server.py`
- Position lifecycle: `Core/Management/PositionLifecycleManager.mqh`
- Diagnostics manager: `Core/Management/DiagnosticsManager.mqh`
- Unprotected position tracker: `Core/Risk/UnprotectedPositionTracker.mqh`
- Synthetic spike monitor: `Core/Processing/SyntheticSpikeMonitor.mqh`
- Trade attribution: `Core/Trading/TradeAttributionManager.mqh`
- Symbol scan scheduling: `Core/Registry/ScanSchedulerRegistry.mqh`
- Equity curve manager: `Core/Risk/EquityCurveManager.mqh`
- Spike hunter engine: `Core/Scalp/SpikeHunterEngine.mqh`
- Hurst engine: `Core/Engines/HurstEngine.mqh`
- OU process engine: `Core/Engines/OrnsteinUhlenbeckEngine.mqh`
- OFI proxy engine: `Core/Engines/OrderFlowImbalanceEngine.mqh`
- VPIN filter: `Core/Risk/VPINFilter.mqh`
- Deriv asset profiler: `Core/Processing/DerivAssetProfiler.mqh`
- Multi-asset class profiler: `Core/Processing/MultiAssetProfiler.mqh`
- Grid recovery engine: `Core/Scalp/GridRecoveryEngine.mqh`
- ATR scalping engine: `Core/Scalp/ATRScalpingEngine.mqh`
- Statistical Arbitrage strategy: `Strategies/StatisticalArbitrageStrategy.mqh`
- Candlestick confluence scorer: `Strategies/CandlestickFiles/CandleConfluenceScorer.mqh`
- CatBoost trainer: `Python/train_catboost.py`
- XGBoost trainer: `Python/train_xgboost.py`

### Batch 122+ Orchestration Modules

- `Core/Orchestration/EAOrchestrator.mqh` (primary coordination)
- `Core/Orchestration/SignalGenerator.mqh`
- `Core/Orchestration/CandidateBuilder.mqh`
- `Core/Orchestration/TradeExecutor.mqh`
- `Core/Orchestration/LiveAuthorityResolver.mqh`
- `Core/Orchestration/OrchestratorFwd.mqh` (forward declarations)

### Batch 123+ Registry & Factory

- `Core/Registry/RegistryAggregator.mqh` (unified registry access)
- `Core/Factory/StrategyFactory.mqh` (strategy creation)
- `Core/Registry/MathematicalEngineRegistry.mqh`
- `Core/Registry/NeuralNetRegistry.mqh`
- `Core/Registry/DrawingManagerRegistry.mqh`
- `Core/Registry/ScanSchedulerRegistry.mqh`
- `Core/Strategy/StrategyRegistry.mqh` (registered-strategy roster)
- `Core/Position/PositionManager.mqh`

---

## Runtime Lifecycle

### 1. OnInit

- Validate terminal and trading permissions.
- Initialize mandatory execution/risk/runtime systems.
- Startup posture is `[TRADE-MGR] Account margin mode: ...`; there is no `[EXECUTION-MODE]` line and this EA has no shadow mode to distinguish (live only).
- Start from live-capable authority-gated defaults with AI and ONNX disabled by default. Operators opt into individual AI voters; `InpEnableAIMode` without any enabled voter fails closed.
- Reject unsupported non-hedging account models before runtime ownership is established.
- Apply execution safety controls (fill mode, slippage, protective modify cooldown) before trade-manager bootstrap.
- Apply hard execution-cost controls (max pre-send spread and max signal-price drift) before trade-manager bootstrap.
- Initialize optional AI subsystems conditionally by flags and convert failures into readiness-state degradation instead of fatal startup aborts.
- AI topology has no `[AI-TOPOLOGY]` line: `[AI-MODE]` states ONNX availability and retries, `[ENGINE-STATUS]` names engines with no tick caller, and `[AI-VOTE]` is the participation evidence.
- Emit `[RUNTIME-FINGERPRINT]` with requested and effective EA mode so active logs can distinguish `AI_ONLY` mode filtering from real indicator/hybrid underperformance.
- Bootstrap the shared universal transformer service before AI brains/adapters start symbol registration, while keeping the service lazy-safe for indirect runtime callers.
- Load and validate the paired ONNX scaler at pipeline initialization; missing or wrong-width parameters prevent inference rather than passing unscaled features.
- Initialize performance analytics before unified-risk bootstrap.
- Validate active symbols at startup (`[SYMBOL-UNIVERSE]`, `[SYMBOL-VALIDATION]`). An `[ACCOUNT-CAPACITY]` affordability dump was never built; a symbol that cannot be sized inside the cap refuses as `[RISK-GATE-REJECT] ... reason=compliant_lot_below_min` when the trade is attempted.
- Reject symbols with extreme spreads (>1000 points) during symbol validation to prevent wasted evaluation cycles.
- Build the active-only strategy registry, then create per-symbol managers and register only enabled strategies and enabled AI adapters.
- Resolve strategy-specific registration timeframes during manager bootstrap so configured scalp/intrabar modules can evaluate a lower timeframe than the attached chart when appropriate.
- Build symbol-class-specific strategy flags before manager bootstrap so synthetic symbols can use a leaner live roster than FX without violating per-symbol consensus ownership.
- Rebuild scheduler state only after manager bootstrap so symbol-bar times, intrabar timers, pending new-bar work, and scan-state backoff remain a single aligned authority.
- Run startup health checks validating AI subsystem components, Python bridge connectivity, risk manager initialization, and position state manager status before final initialization completes.
- Emit `[HEALTH-CHECK]` telemetry for each validated component and return `INIT_FAILED` if critical components fail.
- Treat curated mode as a baseline/default profile only; explicit strategy enables remain authoritative instead of being rewritten away at runtime.
- Registered AI strategies (Neural Network, Transformer, Ensemble, ONNX) now receive non-zero weights from `InpAIWeightMultiplier` during registry bootstrap, ensuring they can participate in live voting when enabled instead of being suppressed by zero weight.
- Reconstruct cooldown timing from EA-owned history and open positions: `[RISK-MUTEX-COOLDOWN]` for the opposing-position mutex and `[GRID-RESTART]` for inherited grid levels. `[TRADE-STATE]` prints nowhere.
- Initialize `CTieredSignalValidator` and manager-side AI voting surfaces for multi-tier signal hierarchy.
- Prime one pending new-bar scan per validated symbol so startup cannot produce a fully idle manager fleet with zero first-pass evaluations.

### 2. Tick/Timer Cycle

- Run `ProcessTickSafetyLoop()` on every tick.
- Run `ProcessTradingLogic()` on timer cadence as the heavy evaluation owner.
- Run `ProcessScalpFastPath()` on every tick for tick-level cached-indicator signal evaluation (Batch 97).
- Maintain NN learning cycle with explicit mutation-gate evaluation so pseudo labels can update health metrics without automatically mutating weights.
- Enforce terminal connectivity gate before signal evaluation.
- Enforce deterministic separation between the tick-owned safety loop and the timer-owned heavy scan loop.
- Run deterministic unprotected-position remediation sweep before entry evaluation.
- Refresh runtime equity/drawdown metrics on both safety and timer paths.
- Manage open positions once per second through `tradeManager.ManageAllPositions(...)`.
- Gate the generic EA-level lifecycle manager behind `InpEnablePositionLifecycleManager` so hidden tiny-point breakeven/trailing logic cannot prematurely close wider-structure trades by default.
- Detect synthetic-index tick-rate spikes and, on alarm, flatten positions plus activate a temporary trading pause.
- Keep symbol evaluation active during cooldown/capacity veto windows so blocked-entry behavior remains observable.
- Rotate symbol evaluation start index each cycle to reduce fixed-order concentration.
- Self-reconcile cadence scheduler state if any scheduler array drifts away from the active symbol set before new-bar detection.
- Detect new-bar events per symbol.
- Carry pending new-bar work across cycles and spend the per-cycle heavy-evaluation budget on those symbols before any intrabar work.
- Reserve the cycle-best candidate as a virtual position inside `CUnifiedRiskManager` while scan-time ranking is still active, then release that reservation after the cycle winner is executed or discarded.
- Run intrabar scans when eligible.
- Budget intrabar scans by symbol yield and apply per-symbol backoff after repeated low-yield or readiness-faulted intrabar passes.
- Emit heartbeat funnel and conversion-rate telemetry at configured diagnostics interval.

### 3. Signal Path

- Manager consensus + confluence.
- Strategy `OnNewBar(...)` prepares per-bar state only; consensus owns the single authoritative `GetSignal(...)` invocation so bar-scoped signal state is not consumed twice.
- Manager applies role/cluster governance and evaluates quorum via normalized weighted conviction pooling.
- Dynamic weight decay (Batch 82): strategies filtering ≥ 15 consecutive cycles have live weight decayed by 5% rate; weight recovers when strategy votes again.
- Manager reduces denominator weight by contribution class before support-ratio math: infrastructure/warmup abstentions, pipeline-filtered packets, and ordinary raw-none cycles no longer count as full neutral voters against the few strategies that actually produced direction.
- Manager classifies intrabar strategies as `OFF`, `PROBE`, or `LIVE` before pipeline work is spent.
- Explicit intrabar eligibility now maps enabled strategies into real `LIVE` intrabar voting, so operator-facing `intrabar=true` settings match the runtime voter pool.
- Governance startup logs now mark disabled strategies as `INACTIVE` in the intrabar summary instead of implying they are live because a different profile left the raw input toggles enabled.
- Symbol-class profiles now shape live participation:
  - Synthetic indices can suppress `Momentum` / `Trend` from the local manager roster when structure-capable strategies are enabled
  - The same synthetic lean profile keeps `Fibonacci` / `Elliott Wave` / `Support-Resistance` / `Unified ICT` intrabar `LIVE`, while `Candlestick` stays available for new-bar evaluation but is downgraded to intrabar `PROBE`
  - FX retains the broader balanced roster
  - Synthetic ICT/Elliott higher-timeframe dependencies are lowered from FX-style `H4/D1` expectations to lighter `M15/H1/H4` ladders where appropriate

### 4. Consensus & Quorum

- Consensus applies its configured quorum via `CConsensusEngine`.
- Quorum floor: `MIN_CONSENSUS_VOTERS = 1` (the `InpMinLiveVoters` input decides, not the preset).
- `quorumThreshold`: `InpQuorumThreshold` (default 0.60), clamped into [0.30, 0.80] after quality adjustment.
- `supportFloorNewBar` / `supportFloorIntrabar`: `InpConsensusSupportFloor*` (default 0.20 / 0.15), compared directly; a floor <= 0.50 refuses nothing because the winner's share of integer votes exceeds 0.50 by construction.
- `intrabarDynamicQuorum`: `InpIntrabarDynamicQuorumEnabled` (default true), gates the +0.10 sparse-voter quality penalty.
- Conflict deadband: default 0.35 in both EAs and `OrchestratorConfig`; validation range [0.05, 0.50].
- The conflict veto comparison is `conflictRatio > MathMax(asked, 1.0 / votes_cast)` instead of `conflictRatio > asked`. One dissenter can no longer veto a scan; two or more are still refused under the operator's deadband.

### 5. Risk Validation

- `CUnifiedRiskManager::ValidateTradeRequest()` runs pre-size validation.
- `CRiskValidationPipeline` runs post-size validation.
- Daily budget: `InpMaxDailyRisk` (default 4.0%), projected daily risk check uses `>=` comparison.
- Portfolio budget: `InpMaxPortfolioRisk` (default 12.0%).
- Per-trade risk: `InpMaxRiskPerTrade` (default 1.0%).
- Drawdown: `InpMaxDrawdown` (default 15.0%).
- Margin health: `CRiskMarginHealth` measures on a 30 s poll inside `CUnifiedRiskManager::RefreshRuntimeState()`.
- CVaR: `CPortfolioRiskManager::IsCVaRLimitExceeded()` blocks new entries when portfolio tail risk exceeds threshold (arms after 20 equity samples).
- Correlation: tiered response — reduce size at `correlationReduceThreshold` (0.4), block at `correlationBlockThreshold` (0.7).

### 6. Execution

- `CTradeManager::OpenPosition()` converts approved intent into actual order send.
- Synchronous submission writes a durable PREPARED intent before sending, records the attempt at the send boundary, and derives acceptance from broker order/deal evidence rather than the send-result volume alone.
- After a pre-send rejection, the caller releases its reservation only if no send was attempted and no durable async owner exists.
- Async pending/quarantine ownership survives until broker reconciliation or a confirmed terminal failure. Incomplete evidence stays fail-closed.
- Synchronous retries use fresh request/idempotency identities; duplicate suppression still applies within one actual submission identity.
- Synchronous market execution by default; async via `OrderSendAsync()` when `InpScalpAsyncMode` is enabled.
- Mandatory SL gate: `ExecuteMarketOrder()` rejects trades with `stopLossPips <= 0.0`.
- Hard pre-send spread gate: `InpMaxEntrySpreadPoints` (default 15000) with per-symbol overrides via `InpSymbolHardSpreadOverridesCsv`.
- Signal-price drift gate: `InpMaxEntryDriftPoints` (default 80).
- Order filling mode: `InpOrderFillingMode` (default `ORDER_FILLING_IOC`).
- Trade slippage: `InpTradeSlippagePoints` (default 50).
- Protective modify cooldown: `InpProtectiveModifyCooldownSec` (default 5).

### 7. Position Lifecycle

- Breakeven: `InpLifecycleBreakevenBufferPoints` (default 50.0)
- Trailing distance: `InpLifecycleTrailingDistancePoints` (default 150.0)
- Trailing step: `InpLifecycleTrailingStepPoints` (default 30.0)
- ATR trailing: `InpLifecycleUseATRTrailing` (default false), `InpLifecycleATRMultiplier` (default 1.5)
- Signal Reversal Exit: `InpEnableSignalReversalExit` (default true), `InpSignalReversalMinConfidence` (0.58), `InpSignalReversalProfitGuard` (default true), `InpSignalReversalMinLossR` (0.25), `InpSignalReversalMaxLossR` (0.82), `InpSignalReversalMinTimeSec` (45)
- Structural invalidation: `InpEnableStructuralInvalidation` (default true)
- Max hold time: `InpEnableMaxHoldTime` (default true), `InpMaxHoldHoursIntraday` (24), `InpMaxHoldHoursSwing` (120), `InpMaxHoldOnlyIfLoss` (default true)

### 8. Loss Guard

- Adverse momentum exit: `InpLossGuardAdverseMomentumExit` (default false), `InpLossGuardAdverseMomentumATR` (0.5)
- Position loss limit: `InpLossGuardPositionLossLimitPct` (75.0% of the position's own SL distance)
- Consecutive loss limit: `InpLossGuardConsecutiveLossLimit` (3; 0 = dormant)
- Daily loss circuit breaker: `InpLossGuardDailyLossCircuitBreakerPct` (50.0% of `InpMaxDailyRisk`, counted from guard closes only)

### 9. Basket Equity Stop

- `InpBasketEquityStopEnabled` (default true)
- `InpBasketEquityStopDrawdownPct` (default 10.0%)
- `InpBasketEquityStopCloseOnBreach` (default false — halts new entries, does not close positions)

### 10. Spike Hunter Stops

- `InpSpikeHunterSLAtrMult` (default 1.5)
- `InpSpikeHunterTPAtrMult` (default 3.0)

### 11. Log Evidence Contract

The following tags are the authoritative log surface. If a tag does not appear in source, it will never appear in a journal:

- `[HEARTBEAT]` — core heartbeat emission
- `[HEARTBEAT-FUNNEL]` — conversion-rate funnel
- `[CONSENSUS-DIAG]` — consensus diagnostics
- `[SIGNAL-REJECTED]` — signal rejection with reason
- `[RISK-GATE-REJECT]` — risk gate rejection with reason
- `[RISK-DAILY-LIMIT]` — daily risk limit breach
- `[AUTHORITY-REJECT]` / `[AUTHORITY-REDUCED]` — live authority gate decisions
- `[AI-VOTE]` — AI participation evidence
- `[RISK-BUDGET]` — risk budget snapshot
- `[SCALP-SIGNAL-REJECT]` — scalp signal rejection with gate name
- `[ENGINE-CLOSE]` — engine-managed close with net P&L
- `[PIPELINE-THRESHOLD]` — pipeline threshold source telemetry
- `[REGIME-STATE]`, `[COST-GATE]`, `[ENTRY-VETO]` — pipeline veto telemetry (unreachable while pipeline engine registry is unbound)
- `[EXECUTION-RECEIPT]` — execution receipt status
- `[TRADE-ATTRIBUTION]` — per-close attribution with contributor names
