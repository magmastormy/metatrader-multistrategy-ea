# Core/Risk — Centralized Risk Authority

24 files. This is the **single pre-trade veto authority**. No order is sent without passing through `CUnifiedRiskManager` and `CRiskValidationPipeline`.

---

## Core Authority

### `CUnifiedRiskManager` (`UnifiedRiskManager.mqh`)

Two-phase validation:

| Phase | Purpose |
|-------|---------|
| **Pre-size** | Validate candidate risk request before sizing (exposure, correlation, cluster, drawdown, daily/portfolio caps) |
| **Post-size** | Validate after `CPositionSizer` computes lot size (margin, CVaR, final budget) |

**Responsibilities:**
- Single pre-trade veto authority
- Daily/portfolio risk budgeting and drawdown controls
- Mark-to-market aware daily budget enforcement
- Hard veto on unprotected (no-SL) open positions
- Cluster-aware governance (opposing-cluster mutex + per-cluster caps)
- Executed-risk registration after successful sends (scaled by actual fill ratio)
- Broker-priced stop-loss measurement in both directions; missing quotes or failed `OrderCalcProfit` calls reject risk sizing instead of falling back to tick estimates
- Progressive risk throttling as daily/portfolio utilization rise
- `CVirtualPositionBook` for candidate reservations (excluded by owner identity)
- Day-rollover via pure `TradingDayKey()` comparisons

### `CRiskValidationPipeline` (`RiskValidationPipeline.mqh`)

Post-size validation pipeline. Runs after position sizing. Checks:
- Margin requirements (re-validated if lot floor raises lot)
- CVaR tail-risk veto
- Final daily/portfolio budget check

---

## Position Sizing

### `CPositionSizer` (`PositionSizer.mqh`)

Stateless sizing via `CalculateOptimalPositionSizeCore()`. Supports:

| Mode | Description |
|------|-------------|
| Fixed risk | Broker-measured stop loss on the stress-aware account denominator, capped again after all modifiers |
| Kelly | Quarter Kelly via `CBayesianKellyModifier` (currently inert — no caller for `UpdateTradeResult`) |
| Volatility targeting | ATR-anchored to `PERIOD_D1` |
| ADX lot tiering | `CADXLotModifier` |
| Correlation | Delegates to `CCorrelationEngine` |

**Modifier chain** (Batch 174):
`ApplyDrawdownScaling` → `ApplyMomentumScaling` → broker-minimum floor → requested-risk cap → post-size re-gate → `ScaleLotByLiveAuthority`

Missing quotes or an unmeasurable broker stop loss reject sizing. The post-modifier cap floors to the broker volume step and revalidates minimum/maximum volume, so modifier inflation and minimum-lot rounding cannot exceed the requested risk budget.

### Key Sizing Inputs

| Input | Default | Purpose |
|-------|---------|---------|
| `InpMaxRiskPerTrade` | 1.0% | Per-trade risk budget |
| `InpMaxDailyRisk` | 6.0% | Daily risk ceiling |
| `InpMaxPortfolioRisk` | 18.0% | Portfolio exposure ceiling |
| `InpMaxDrawdown` | 15.0% | Maximum drawdown threshold |
| `InpMinLotRiskMultiplier` | 3.0 | Min-lot round-up ceiling (`MAX_MIN_LOT_RISK_MULTIPLIER`) |
| `InpAllowMinLotRoundUp` | true | Allow rounding up to broker min lot |

---

## Other Risk Modules

| File | Purpose |
|------|---------|
| `BasketEquityStop.mqh` | Account-level equity stop (`InpBasketEquityStop*` inputs) |
| `CompoundingTierManager.mqh` | Auto-tier switching at equity milestones ($25/$50/$100/$500) |
| `CorrelationEngine.mqh` | Position correlation computation |
| `EquityCurveManager.mqh` | Equity EMA (period=20); 0.5× size when equity < EMA |
| `FullMarginMode.mqh` | Tier-conditional full margin mode (dormant; default MODERATE parks it) |
| `PortfolioRiskManager.mqh` | CVaR at 95% confidence; 10% max CVaR; 100-trade lookback |
| `PositionSizerModifiers.mqh` | Sizing modifier chain (drawdown, momentum, Kelly, volatility) |
| `RiskAdaptiveTuner.mqh` | Adaptive risk level tuning (scales risk down only) |
| `RiskCircuitBreaker.mqh` | Emergency halt authority; margin ladder driver |
| `RiskClusterBudget.mqh` | Per-cluster position caps |
| `RiskClusterCodec.mqh` | Cluster code encoding/decoding from position comments |
| `RiskMarginHealth.mqh` | Margin level monitoring (30s poll via `RefreshRuntimeState`) |
| `RiskOpposingConflictGuard.mqh` | Opposing-position conflict detection |
| `RiskSymbolStats.mqh` | Per-symbol win-rate/profit-factor (memoized, 60s TTL) |
| `RiskTieredCorrelation.mqh` | Tiered correlation: reduce at 0.4, block at 0.7 |
| `RiskTierManager.mqh` | Risk tier policy application |
| `RiskValidationStats.mqh` | Risk validation statistics |
| `SafeModeConfig.mqh` | Safe-mode configuration (dormant) |
| `UnprotectedPositionTracker.mqh` | 3-attempt SL escalation (3x ATR → broker min → unconditional close) |
| `VirtualPosition.mqh` | Virtual position book for candidate reservations |
| `VPINFilter.mqh` | Volume-synchronized PIN from tick data; toxicity-based sizing |

---

## Family Risk Overrides (Batch 102)

`SSymbolRiskOverride` in `CUnifiedRiskManager`:

| Family | Risk/Trade | Max Drawdown |
|--------|-----------|-------------|
| CrashBoom | 1.50% | 15% |
| Volatility | 1.00% | 10% |
| Step | 0.80% | 8% |
| Jump | 2.00% | 20% |
| DEX | 1.50% | 15% |
| Hybrid | 1.50% | 15% |
| RangeBreak | 1.20% | 12% |

---

## Risk Rejection Codes

| Code | Meaning |
|------|---------|
| `daily_risk_would_exceed` | Projected daily risk >= limit |
| `drawdown_lot_below_min` | Drawdown-scaled lot below broker minimum |
| `lot_floor_margin` | Lot floor raise fails margin re-check |
| `cvar_tail_risk` | CVaR tail-risk limit exceeded |
| `compliant_lot_below_min` | Compliant lot below broker minimum (symbol cannot be sized) |
| `correlation_reduce_below_min_lot` | Correlation shrink would go below min lot |
| `symbol_budget_lot_cap` | Per-symbol budget cap |
| `final_lot_validation` | Final lot validation failure |
