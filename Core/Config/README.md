# Core/Config — Shared Inputs and Live Config Reloader

2 files.

---

## Files

| File | Purpose |
|------|---------|
| `CSharedEAInputs.mqh` | Shared input parameters and shared config builder for both EA entry points |
| `CLiveConfigReloader.mqh` | Live override file reloader (risk keys only) |

---

## Shared Inputs (`SharedEAInputs.mqh`)

Identical in both `MultiStrategyAutonomousEA.mq5` and `MultiStrategyTestingEA.mq5`. Mapped into `SOrchestratorConfig` by `PopulateSharedOrchestratorConfig()`.

**Input groups:**
- Identity & EA Mode (`InpMagicNumber`, `InpEAMode`, `InpStrictEAMode`)
- Risk & Money Management (lot size, drawdown, risk tiers, compounding, Kelly)
- Portfolio & Position Limits (max positions, sends per cycle, min seconds between trades)
- Symbol Universe & Liquidity (`InpSymbolsToTrade`, spread/volume checks)
- Strategies (enable flags for all 23 indicator strategies)
- Strategy Weights (consensus weights for all strategies)
- Regime, Skew & Family Weighting (session weights, skew step, family matrix)
- Consensus & Quorum (quorum profile, threshold, min live voters, support floors)
- Per-Symbol Loss Streak (streak limit, cooldown, risk scale)
- AI/ML (Python bridge, external LLM, confidence, authority gating)
- Pipeline, Spread & Crisis Filters (pipeline confidence, ATR crisis thresholds, spread cutoff)
- Execution & Orders (filling mode, slippage, spread/drift gates, protective cooldown)
- Signal-Reversal Exit (confidence, profit guard, loss R bounds, min time)
- Position Lifecycle & Trailing (breakeven, trailing distance/step, ATR trailing, max hold)
- Loss Guard (adverse momentum, consecutive loss, daily circuit breaker, position loss limit)
- Emergency & Unprotected Remediation (emergency flatten, remediation interval, spike velocity)
- Scalp Engine (enable, async mode, latency, symbols CSV)
- Dynamic Slippage (ATR percent, min points, max multiplier)
- Spike Hunter (velocity, consecutive ticks, ATR compression, SL/TP multipliers)
- Visualization (enable, max objects)
- Dashboard (enable, endpoint, push interval)
- Signal Filters (min trend strength, max volatility, structure/liquidity filters, dormancy)
- Cluster Risk Governance (enable, mutex, concurrent per cluster, max exposure)
- Profit Targets & Daily Halt (profit target, trail factor, cooldown)
- Logging (log level, verbosity, Deriv family detection)

---

## Live Config Reloader (`CLiveConfigReloader`)

Reads `Config/live_overrides.json`. Applies supported risk keys only. Unsupported strategy weights, thresholds, symbols, AI, and engine changes are logged but not applied. Can tighten the risk envelope, never raise it above startup inputs.

**Risk-tier policy is startup-only** — a `risk.riskTier` override is logged and ignored.
