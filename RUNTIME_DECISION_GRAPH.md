# Runtime Decision Graph

## Document Metadata

- Scope: Runtime signal-to-execution flow
- Source: `Core/Orchestration/EAOrchestrator.mqh`
- Current State: Both EA entry points compile with 0 errors and 0 warnings as of 2026-11-26. Live-broker restart reconciliation and paired profitability backtests remain outstanding.
- Related: [SYSTEM_STRUCTURE.md](SYSTEM_STRUCTURE.md) for component ownership; [SYSTEM_AUDIT_TRACE.md](SYSTEM_AUDIT_TRACE.md) for lifecycle traces; [changelogs.md](changelogs.md) for dated change history

---

## Purpose

Defines the authoritative runtime decision path and ownership boundaries between signal generation, validation, risk veto, execution, and post-trade feedback.

---

## Current Runtime Notes

- Candidate construction is followed by `CLiveAuthorityResolver::Resolve`; denied candidates stop, and approved candidates are scaled before execution. The former always-authorize builder stub is gone.
- Specialized fast-scalp, spike-hunter, and grid-recovery send paths require an initialized `CUnifiedRiskManager`; grid validation is inseparable from `ExecuteEntry`. ATR scalp entries send through `CTradeManager`, which owns execution confirmation and receipts.
- GridRecovery is currently dormant because the orchestrator does not call its `ProcessTick`; its shared-manager and state-retention contracts are source-only until wiring and terminal verification occur.
- The candidate reservation is excluded by owner identity before final candidate risk is added; other pending risk counts toward both portfolio and symbol budgets.
- Minimum-lot uplift is evaluated after drawdown and momentum scaling and is refused when disabled or above its configured multiplier.
- Python candidate selection and deployment gates use validation metrics plus development-only CPCV; CPCV uses raw training rows, and the selected model's holdout metric is report-only.
- `InpSymbolsToTrade` is authoritative; no chart symbol is injected. The live-overrides example contains only applied risk keys.
- Exact single-contributor closes update bounded strategy health scores; mixed and unattributed outcomes are excluded. Hard auto-parking and the periodic re-enable sweep have been removed; health-score weight adjustment is not causal dollar-expectancy governance.
- Unsupported validator confidence/confluence knobs were removed. Pipeline confidence applies only when that pipeline runs; engine-derived filters pass through by default because `InpPipelineEngineRegistry=false`.
- Live overrides apply risk fields only; unsupported weights, thresholds, symbols, AI, engine settings, and dynamic risk-tier changes are explicitly logged as ignored. Startup inputs define the hard risk envelope; supported live risk values can tighten it but cannot raise it.
- Safe-mode partial-position tracking had no registration callers and was removed; the regular lifecycle manager remains the sole position manager.
- Scalp dashboard telemetry is explicitly unavailable until a live data source is connected.
- Unreachable MQL headers were deleted; dated notes below that describe them as present are historical.
- Python regression tests cover the current data-split, holdout, feature, scaler, optional-AI, and execution-ownership contracts: 175 tests pass with one existing skip. Both EA entry points compile with 0 errors and 0 warnings. No paired profitability backtest or live-broker restart test is claimed.
- The Kaggle trainer does not perform fold-local CPCV yet, so its deployment gate remains closed; the final test-set forward-return chart is a zero-cost report-only diagnostic after export.

---

## Ownership Map

| Domain | Owner / File |
|--------|-------------|
| Orchestration | `Core/Orchestration/EAOrchestrator.mqh` (primary) → thin EA entry point `MultiStrategyAutonomousEA.mq5` |
| Testing EA | `MultiStrategyTestingEA.mq5` — Standalone testing entry point with Complete Test Profile System (45 profiles) |
| Registry Access | `CRegistryAggregator` (unified access to mathematical, institutional, neural net, drawing, scan, symbol state, strategy registries) |
| Magic Number Allocation | `Core/Utils/MagicRange.mqh` (single authority) |
| Fast-Path Tick Processing | inline in `EAOrchestrator` (`ProcessTickSafetyLoop`) |
| Heavy Timer Processing | inline in `EAOrchestrator` (`OnTimer` → `ProcessTradingLogic`) |
| Signal Generation | `Core/Orchestration/SignalGenerator.mqh` |
| Multi-Tier Validation | `Core/Management/PostConsensusValidator.mqh` |
| Candidate Building | `Core/Orchestration/CandidateBuilder.mqh` |
| Trade Execution | `Core/Orchestration/TradeExecutor.mqh` |
| Live Authority Resolution | `Core/Orchestration/LiveAuthorityResolver.mqh` |
| Consensus | `CEnterpriseStrategyManager` (per-symbol) |
| Filtering | `CUnifiedSignalPipeline` |
| AI adaptation/weights | `CAIEngine` + symbol-scoped AI adapters (implementing `IAIStrategy`) |
| Risk veto | `CUnifiedRiskManager` |
| Margin-level ladder | `CRiskMarginHealth` (30 s poll inside `CUnifiedRiskManager::RefreshRuntimeState()`) |
| Execution | `CTradeManager` |
| Position lifecycle | `CPositionLifecycleManager` (via EAOrchestrator loop) + `CTradeManager::ManageAllPositions(...)` + `Core/Position/PositionManager.mqh` |
| Indicator cache lifecycle | `CIndicatorManager` |
| Python bridge integration | `CPythonBridge` in `Core/Utils/PythonBridge.mqh` |
| Shared engine & scalability | `CSharedEngineManager` |
| Error aggregation & verbosity | `CEnhancedErrorHandler` |
| Bar processing & multi-timeframe | inline per-symbol bar gating in `EAOrchestrator::ProcessNewBars` via `CScanSchedulerRegistry` |
| Scalping engine | `CFastScalpEngine` + `CScalpSignalCache` |
| Position lifecycle | `CPositionLifecycleManager` |
| Diagnostics/heartbeat | `CDiagnosticsManager` |
| Unprotected position tracking | `CUnprotectedPositionTracker` |
| Synthetic spike monitoring | `CSyntheticSpikeMonitor` |
| Trade attribution | `CTradeAttributionManager` |
| Symbol scan scheduling | `CScanSchedulerRegistry` |
| Position sizing (stateless) | `CPositionSizer::CalculateSize()` → `CalculateOptimalPositionSizeCore()` |
| AI calibration | `IAIStrategy::GetCalibratedWeight()` |
| Equity curve | `CEquityCurveManager` |
| CVaR risk | `CPortfolioRiskManager::IsCVaRLimitExceeded()` |
| Commission-aware scalp | `CFastScalpEngine::IsScalpCostViable()` |
| Async execution | `CTradeManager::SendTradeAsync()` + `ProcessTradeTransaction()` |
| Bayesian Kelly | `CBayesianKellyModifier` |
| Spike hunting | `CSpikeHunterEngine` |
| Hurst persistence engine | `CHurstEngine` |
| OU mean-reversion engine | `COrnsteinUhlenbeckEngine` |
| OFI proxy engine | `COrderFlowImbalanceEngine` |
| VPIN toxicity filter | `CVPINFilter` |
| Deriv asset profiler | `CDerivAssetProfiler` |
| Grid recovery engine | `CGridRecoveryEngine` |
| ATR scalping engine | `CATRScalpingEngine` |
| SpikeHunter family overrides | `SSpikeHunterFamilyOverrides` |
| Family risk overrides | `SSymbolRiskOverride` in `CUnifiedRiskManager` |
| Multi-asset class profiler | `CMultiAssetProfiler` |
| Asset-class engine weights | `CEnterpriseStrategyManager::ApplyAssetClassEngineWeights()` |
| Partial close management | `CPartialCloseManager` |
| Multi-timeframe confluence | `CTimeframeConfluence` |

---

## End-to-End Flow

```mermaid
flowchart TD
  A[OnInit] --> B[Initialize mandatory trade and risk systems]
  B --> B0[Initialize optional AI subsystems and shared transformer service behind readiness flags]
  B0 --> B1[Validate symbols + log ACCOUNT-CAPACITY]
  B1 --> B1A{Spread > 1000 points?}
  B1A -->|Yes| B1B[Reject symbol - extreme spread]
  B1A -->|No| B2
  B1 --> B2[Recover TRADE-STATE from history and open positions]
  B2 --> B3[Initialize Python Bridge (if enabled) + check version compatibility]
  B3 --> C[Build active-only strategy registry, resolve strategy timeframes, and register enabled core or AI adapters]
  C --> C0[Initialize per-symbol managers]
  C0 --> C1[Rebuild scheduler state and prime pending new-bar work for every validated symbol]
  C1 --> D0[OnTick ProcessTickSafetyLoop]
  C1 --> D[OnTimer ProcessTradingLogic]

  D0 --> D0A[Validate tick and trading permissions]
  D0A --> D0B[Refresh runtime metrics, remediate unprotected positions, manage open positions]
  D0B --> D0B1[g_unprotectedTracker.AttemptRemediation]
  D0B1 --> D0C{Synthetic tick spike?}
  D0C -->|Yes| D0D[Flatten positions and activate temporary trading pause]
  D0C -->|No| D0E[Continue]
  D0E --> D0F{Emergency drawdown breach?}
  D0F -->|Yes| D0G[Flatten and halt trading]
  D0F -->|No| D0H[Return]

  D0H --> D0I{Spike hunter enabled?}
  D0I -->|Yes| D0J[CSpikeHunterEngine EvaluateTick]
  D0I -->|No| D0K[Continue]
  D0J --> D0L{2/3 spike confluence?}
  D0L -->|Yes| D0M[Open spike trade - log SPIKE-HUNT-TRADE]
  D0L -->|No| D0N[Log SPIKE-HUNT-SKIP]
  D0M --> D0O{Spike cooldown active?}
  D0O -->|Yes| D0P[Delay long-term entry - log SPIKE-COOLDOWN]
  D0O -->|No| D0K
  D0N --> D0K

  D --> D1{Terminal connected?}
  D1 -->|No| D2[Skip evaluation, wait reconnect]
  D1 -->|Yes| D_MGMT[g_lifecycleManager.ManagePositions]
  D_MGMT --> D_EXIT{SRE Configured?}
  D_EXIT -- Yes --> D_REV[Check Consensus Reversal]
  D_REV --> D_CONF{Reversal > 0.58 Conf?}
  D_CONF -- Yes --> D_PROFIT{Profit Guard Pass?}
  D_PROFIT -- Yes --> D_ZONE{Last Stand Zone?}
  D_ZONE -- No --> D_CLOSE[Close Position]
  D_EXIT -- No --> D_LIFECYCLE[g_lifecycleManager.ManageBreakevenAndTrailing]
  D_LIFECYCLE --> D_ATR[ATR-Based Trailing/BE]
  D_CLOSE --> D_LIFECYCLE
  D_ATR --> E{Signal eval second already used?}
  E -->|Yes| E2[Skip duplicate evaluation]
  E -->|No| E3[Continue]
  E3 --> E3A[Rotate symbol evaluation start index]
  E3A --> E3B[Mark pending new-bar symbols and compute cycle evaluation budget]
  E3B --> E3C[Select pending new-bar work first and spend remaining budget on intrabar work]
  E3C --> E4{Selected for evaluation this cycle?}
  E4 -->|No| I[Defer symbol to later cycle]
  E4 -->|Yes| E5{New-bar selection?}
  E5 -->|Yes| F[Evaluate NEW_BAR mode]
  E5 -->|No| G[Evaluate INTRABAR mode]

  F --> J[Manager consensus + confluence + timeframe consistency]
  G --> J
  J --> J0[Strategy role/cluster governance applied]
  J0 --> J1[Configured pipeline checks; engine-backed gates are opt-in]

  %% Pipeline Filter Chain (Layer 4)
  %% Default order: RegimeCostGate -> Trend -> Volatility -> Liquidity -> Structure -> Time -> Session
  %% Engine-backed gates require InpPipelineEngineRegistry=true; confidence and time/session controls are separate.
  %% Each filter can be enabled/disabled via grouped settings.
  %% Early-exit on first filter failure, disabled filters are skipped entirely

  J1 --> J1A{AI direction ratio > 0.80?}
  J1A -->|Yes| J1B[Reduce AI weight 50% - log AI-CALIBRATION-WARNING]
  J1A -->|No| J2
  J1B --> J2[Multi-Tier Signal Validation & Conflict Resolution]
  J2 --> J2A{OFI contradicts consensus?}
  J2A -->|Yes| J2B[Reject signal - log SIGNAL-REJECTED reason=ofi_contradiction]
  J2A -->|No| J3[Weighted Decision considering Setup Quality & Reliability]
  J3 --> J3A{TREND_BEARISH_STRONG + BUY?}
  J3A -->|Yes| J3B[Raise quorum to 0.70 - log CONSENSUS-TREND-BIAS]
  J3A -->|No| K
  J3B --> K{Signal NONE?}
  K -->|Yes| L[Increment no-signal telemetry]
  K -->|No| M[Resolve ATR then run exogenous validation: spread/time/session/volatility/cost]

  M --> M1{Breakeven WR > 70%?}
  M1 -->|Yes| M2[Reject scalp - log SCALP-COST-REJECTED]
  M1 -->|No| N
  M2 --> O[Log SIGNAL-REJECTED]
  N{Validator pass?}
  N -->|No| O[Log SIGNAL-REJECTED]
  N -->|Yes| P{Entry gate open?}
  P -->|No| P2[Log ENTERPRISE-BLOCKED]
  P -->|Yes| Q[Build ATR SL/TP + risk request with role/cluster/contributors]

  Q --> Q1{VPIN extreme toxicity?}
  Q1 -->|Yes| Q2[Block new position - log VPIN-BLOCK]
  Q1 -->|No| R[UnifiedRisk pre-size validation]
  Q2 --> T[Risk rejection]

  R --> R1{Profitable position?}
  R1 -->|Yes| R2[Reduce used risk - log RISK-BUDGET-PNL-ADJUSTED]
  R1 -->|No| S
  R2 --> S{Pass?}
  S -->|No| T[Risk rejection]
  S -->|Yes| U[Position sizing]

  U --> U0[Apply VPIN position size multiplier 1.0 to 0.0 based on toxicity]

  U0 --> U1{Lot > margin limit?}
  U1 -->|Yes| U2[Cap lot to margin limit - log SCALP-LOT-CAPPED]
  U1 -->|No| V
  U2 --> V[UnifiedRisk post-size validation]
  V --> VC[CVaR tail-risk veto gate]
  VC --> W{Pass?}
  W -->|No| T
  W -->|Yes| X[Reserve virtual risk and stage approved candidate]

  X --> X1{More symbols?}
  X1 -->|Yes| E4
  X1 -->|No| X2[Sort approved candidates by ranking]
  X2 --> X2A[Resolve LIVE-AUTHORITY and authority risk scale]
  X2A --> X2B[Register/maintain authority forward trials]
  X2B --> X2C[Walk ranked list up to InpMaxTradeSendsPerCycle]
  X2C --> X3{Global shadow or candidate lacks live authority?}

  X3 -->|Yes| Y[Log AUTHORITY-REJECT + AUTHORITY-TRIAL]
  X3 -->|No| Z0[TradeManager hard spread/drift preflight]
  Z0 -->|Fail| AB
  Z0 -->|Pass| Z[TradeManager OpenPosition]

  Z --> AA{Execution success?}
  AA -->|No| AB[Trade error path]
  AA -->|Yes| AC[Register executed risk by fill ratio + cooldown + AUTHORITY-TRIAL]

  AC --> AD[OnTradeTransaction feedback]
  AD --> AE[Manager and orchestrator performance updates]
  AD --> AF[NN attribution mapping and labeling]

  D --> AH[Periodic HEARTBEAT, RISK-BUDGET, CONSENSUS-DIAG, AI-FEEDBACK, AUTHORITY-RESULT, PYTHON-BRIDGE-DASHBOARD]
```

---

## De-Monolithized Manager Delegation Map

The main EA delegates to the following extracted managers instead of inline logic:

| Manager | File | Key Methods |
|---------|------|-------------|
| `CPositionLifecycleManager` | `Core/Management/PositionLifecycleManager.mqh` | `ManagePositions()`, `CheckSignalReversalExit()`, `ManageBreakevenAndTrailing()` |
| `CDiagnosticsManager` | `Core/Management/DiagnosticsManager.mqh` | `EmitHeartbeat()`, `UpdateCounters()` |
| `CUnprotectedPositionTracker` | `Core/Risk/UnprotectedPositionTracker.mqh` | `AttemptRemediation()` |
| `CSyntheticSpikeMonitor` | `Core/Processing/SyntheticSpikeMonitor.mqh` | `RegisterSymbol()`, `EvaluateSpikes()`, `IsPaused()`, `ReleasePauseIfExpired()` |
| `CTradeAttributionManager` | `Core/Trading/TradeAttributionManager.mqh` | `UpsertPredictionPositionMap()`, `ConsumeAIPendingRequestMap()`, `NNDiagPrintSummary()` |

---

## Scalping Fast Path

### Dual-Path Processing

- `OnTick()` runs two parallel paths:
  1. **Safety Loop** (existing): tick validation, runtime metrics refresh, unprotected position remediation, synthetic spike detection, emergency drawdown
  2. **Scalp Fast Path** (new): `ProcessScalpFastPath()` reads from `CScalpSignalCache` for zero-computation indicator access, evaluates scalp strategies at tick level
- `OnTimer()` retains full consensus logic (pipeline → manager → validator → risk → execution)
- Scalp fast path entries still pass through `CUnifiedRiskManager` pre-trade gating

### Scalp Signal Cache Architecture

- `SScalpIndicatorCache` struct: `emaFast/emaSlow` with previous-bar values, `atrValue`, `rsiValue`, plus `spreadPoints`, `lastBarTime`, `isValid` and four handle references
- `CScalpSignalCache` class: fixed-size array for 20 symbols
- `UpdateOnNewBar()`: CopyBuffer path (runs only on new bar formation)
- `UpdateTickValues()`: SymbolInfoDouble-only path (runs every tick, minimal computation)
- All handles sourced from `CIndicatorManager::Instance()` singleton

### Execution Ownership and Recovery

- Synchronous execution persists a PREPARED intent and idempotency key before `OrderSend()`. A fresh identity is generated for each retry.
- The manager marks `m_lastSubmissionAttempted` immediately before the send. A failed preflight or definite pre-send rejection does not transfer reservation ownership.
- The caller releases its virtual reservation only when no send was attempted and `HasAsyncReservationOwner()` reports no durable pending or quarantined record.
- Broker order/deal history is the authority for synchronous acceptance and aggregate partial fills. A send-result volume or return code alone does not establish a filled position.
- Async records keep explicit pending, quarantined, failed, and resolved ownership. Replay requires consistent broker evidence before terminal resolution; unknown, ambiguous, or incomplete fills remain blocked.
- Restart recovery reconciles the durable journal with broker history. A confirmed zero-fill outcome may expire a record; a positive-fill resolution must retain an unexpired ticket.
- Full candidate lineage is not persisted yet. Broker fills found after restart without a restored candidate remain unattributed.
- Live-broker crash/restart reconciliation has not been exercised. Source-contract tests do not simulate MT5 allocation, broker history, network failures, transaction timing, or terminal cleanup.

---

## Signal Evaluation Modes

- Entry generation uses `EVAL_MODE_NEW_BAR`; no per-strategy intrabar-eligibility input or catalog policy gate remains.
- `InpMaxSignalEvaluationsPerCycle` bounds scan work, while repeated no-signal cycles use a separate symbol dormancy cooldown.
- Position-lifecycle reversal checks request `EVAL_MODE_INTRABAR`; the consensus engine applies mode-specific quorum and support rules.
- `InpMomentumScalpTimeframe` and `InpCandlestickIntrabarTimeframe` select strategy input timeframes, not intrabar voter participation.
