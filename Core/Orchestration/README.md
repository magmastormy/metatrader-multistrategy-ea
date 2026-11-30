# Core/Orchestration — Primary Coordination Root

This is the **composition root** of the EA. Every runtime flow — from tick arrival to order execution — passes through `CEAOrchestrator`.

---

## Files

| File | Purpose |
|------|---------|
| `EAOrchestrator.mqh` | Primary coordination class — owns all subsystem init and cadence loops |
| `OrchestratorConfig.mqh` | `SOrchestratorConfig` struct + helper structs (pure data definitions) |
| `StrategyConfigBuilder.mqh` | Pure EA-input → config mapping (no runtime behavior) |
| `OrchestratorFwd.mqh` | Forward declarations for global definitions |
| `OrchestratorMathEngineHub.mqh` | Mathematical engine hub — single creation path via `CreateEnginesForSymbol()` |
| `OrchestratorModeResolver.mqh` | EA mode resolution (`INDICATOR_ONLY` / `AI_ONLY` / `HYBRID`) |
| `OrchestratorProfitGuard.mqh` | Portfolio profit target trailing (`InpDailyProfitTargetPercent`, `InpProfitTrailFactor`) |
| `OrchestratorStrategyFlagBuilder.mqh` | Builds `strategyFlags[]` from catalog rows — single producer, semantic `SI_*` slots |
| `OrchestratorSymbolClassifier.mqh` | Symbol-class-aware strategy roster building (FX vs synthetic lean profiles) |
| `SignalGenerator.mqh` | Extracts consensus evaluation logic from timer processor |
| `CandidateBuilder.mqh` | Builds trade candidates from validated signals (SL/TP resolution, sizing, magic generation) |
| `TradeExecutor.mqh` | Executes approved candidates through `CTradeManager` |
| `LiveAuthorityResolver.mqh` | Scores risk-approved candidates; returns live risk multiplier (shrink-only) |
| `GlobalDefs.mqh` | Global variable definitions (declared extern in `OrchestratorFwd`) |
| `HeartbeatTelemetry.mqh` | Heartbeat payload construction |

---

## CEAOrchestrator Responsibilities

1. Initialize all owned subsystems (risk, trade, position, signal, AI, registry aggregator) in deterministic order
2. Initialize `CRegistryAggregator` as unified registry access point
3. Initialize per-symbol `CEnterpriseStrategyManager` instances with injected strategy registry
4. Wire mathematical engines (Hurst, OU, OFI, VPIN, Kalman, CPD, Four-State, VolTarget, LiqSweep, RangeComp) via `CreateEnginesForSymbol()`
5. Initialize AI subsystems (NextGenStrategyBrain, AIEngine, NeuralNetwork adapters via StrategyFactory)
6. Maintain cadence loops: `OnTick()` → safety loop, `OnTimer()` → heavy evaluation
7. Delegate position lifecycle to `CPositionLifecycleManager`
8. Delegate heartbeat/diagnostics to `CDiagnosticsManager`
9. Delegate unprotected position tracking to `CUnprotectedPositionTracker` (3-attempt SL escalation)
10. Delegate synthetic spike monitoring to `CSyntheticSpikeMonitor`
11. Delegate trade attribution to `CTradeAttributionManager`
12. Hold per-symbol bar-rollover state in `CScanSchedulerRegistry`
13. Budget heavy signal evaluations across new-bar and intrabar paths
14. Rank approved candidates across symbols before execution
15. Reserve every staged candidate as virtual position inside unified risk
16. Execute up to `InpMaxTradeSendsPerCycle` through `CTradeManager`
17. Detect synthetic tick-velocity spikes → flatten-plus-pause protection
18. Emit runtime fingerprints with requested vs effective EA mode

---

## Signal Flow

```
OnTick (safety loop)
  → Validate tick and trading permissions
  → Refresh runtime metrics
  → Remediate unprotected positions (CUnprotectedPositionTracker)
  → Manage open positions (CPositionLifecycleManager)
  → Detect synthetic tick spikes (CSyntheticSpikeMonitor)
  → Evaluate spike hunter (if enabled)

OnTimer (heavy logic, per cycle budget)
  → g_lifecycleManager.ManagePositions()
  → Signal Reversal Exit (SRE) check
  → Breakeven/trailing management
  → Rotate symbol evaluation start index
  → Mark pending new-bar symbols; compute cycle evaluation budget
  → Select pending new-bar work first, then intrabar work
  → For each selected symbol:
      → Evaluate NEW_BAR or INTRABAR mode
      → Manager consensus + confluence
      → Pipeline filters (engine-backed gates opt-in)
      → Multi-tier validation + conflict resolution
      → ATR resolution + exogenous validation (spread/time/session/vol/cost)
      → UnifiedRisk pre-size validation
      → Position sizing (VPIN multiplier, margin cap, CVaR veto)
      → Reserve virtual risk; stage approved candidate
  → Rank approved candidates; resolve live authority
  → TradeManager preflight (spread/drift) → OpenPosition
  → OnTradeTransaction feedback → attribution + performance updates
```
