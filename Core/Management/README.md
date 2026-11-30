# Core/Management — Consensus, Diagnostics, Lifecycle, Performance

26 files. Strategy management, consensus evaluation, diagnostics, position lifecycle, and performance tracking.

---

## Core Managers

### `CEnterpriseStrategyManager` (`EnterpriseStrategyManager.mqh`)
One instance per managed symbol. The **sole structural admission authority** once a packet leaves pipeline screening.

**Responsibilities:**
- Hold registered strategies (core + AI adapters); consume only registry-enabled descriptors
- Execute strategy voting and confidence aggregation
- Own the single authoritative `GetSignal(...)` call per strategy evaluation
- Dispatch `OnNewBar` to each strategy using its registered timeframe
- Apply normalized weighted quorum rules by evaluation mode
- Classify intrabar participation as `OFF` / `PROBE` / `LIVE`
- Modulate live vote influence by role multiplier and rolling `healthScore`
- Compute conviction from pipeline evidence (`readiness`, `context`, `cost`)
- Require directional quality + support-ratio floors before quorum
- Apply trend-direction bias check (raise quality threshold to 0.70 when strong trend opposes)
- Apply AI calibration: degenerate models (>80% same direction in last 20) get 50% weight reduction

### `CConsensusEngine` (`ConsensusEngine.mqh`)
Consensus evaluation: weighted conviction pooling, quorum resolution, conflict veto.

### `CDiagnosticsManager` (`DiagnosticsManager.mqh`)
Core heartbeat emission: `[HEARTBEAT]`, `[HEARTBEAT-FUNNEL]`, `[CONVERSION-RATES]`, `[NO-SIGNAL-ALERT]`, `[RISK-BUDGET]`. Journal + JSON log since Batch 218.

### `CPositionLifecycleManager` (`PositionLifecycleManager.mqh`)
Position lifecycle after entry:
- Signal Reversal Exit (SRE) with breathing room, last-stand zone, profit guard
- Structural Invalidation exit (ICT/Structure trend flip)
- Breakeven and trailing stop delegation to `CTradeManager`
- Safe mode partial profit taking (conservative tier)

---

## Other Management Modules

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
| `PosLifecyclePyramid.mqh` | Pyramiding (dormant; defaults disabled) |
| `PosLifecycleVolatility.mqh` | Volatility-based SL/TP management (tighten-only per leg) |
| `PostConsensusValidator.mqh` | Multi-tier validation after consensus |
| `StrategyLifecycle.mqh` | Strategy enable/disable governance |
| `StrategyMgrInfrastructure.mqh` | Strategy manager infrastructure |
| `StrategyMgrRoster.mqh` | Strategy roster management |
| `StrategyMgrTradeFeedback.mqh` | Trade feedback to strategies (prints `[ENGINE-CLOSE]`) |
| `StrategyPerformanceHealth.mqh` | Strategy performance and health tracking |
| `StrategyRegistryState.mqh` | Strategy registry state |
| `StrategyScoreboard.mqh` | Strategy scoreboard |
| `StrategyStateReporter.mqh` | Strategy state reporting |
| `SymbolUniverseBuilder.mqh` | Symbol universe construction |

---

## Signal Reversal Exit (SRE)

Configured via `ConfigureSRE()`:
- `InpEnableSignalReversalExit` — close on trend flip
- `InpSignalReversalMinConfidence` — 0.58 noise filter
- `InpSignalReversalProfitGuard` — never close winners via SRE
- `InpEnableStructuralInvalidation` — bail if ICT/Structure trend flips
- `InpSignalReversalMinLossR` / `InpSignalReversalMaxLossR` — Professional Exit Zone (25%–82% of SL)
- `InpSignalReversalMinTimeSec` — 45s initial immunity window

---

## Loss Guard

Configured via `PosLifecycleLossGuard`:
- `InpLossGuardAdverseMomentumExit` — adverse-momentum exit (default false)
- `InpLossGuardAdverseMomentumATR` — 0.5× ATR(14) against entry
- `InpLossGuardPositionLossLimitPct` — 75% of position's own SL distance
- `InpLossGuardConsecutiveLossLimit` — 3 (0 = dormant)
- `InpLossGuardDailyLossCircuitBreakerPct` — 50% of `InpMaxDailyRisk` (guard closes only)
