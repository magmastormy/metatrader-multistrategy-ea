# Strategies — Indicator-Based Trading Strategies

This directory contains all indicator-based trading strategies for the Multi-Strategy Autonomous EA. Each strategy casts a weighted vote per symbol into the consensus engine. Strategies are organized by family in subdirectories, with shared helper utilities alongside.

---

## Top-Level Strategy Files

| File | Cluster | Tier | Weight | Description |
|------|---------|------|--------|-------------|
| `SimpleMomentumStrategy.mqh` | — | 3 | 1.0 | Four-indicator momentum with optional scalp mode |
| `StrategyTrend.mqh` | — | 2 | 1.2 | EMA crossover, ADX, multi-timeframe alignment |
| `StrategySupportResistance.mqh` | — | 2 | 1.8 | S/R levels with Fibonacci confluence |
| `StrategyCandlestick.mqh` | — | 2 | 0.8 | Engulfing, pin bar, Doji patterns (v2.0 with 7 detectors) |
| `MeanReversionStrategy.mqh` | — | 2 | 1.8 | Bollinger band reversion with z-score filtering |
| `VolatilityBreakoutStrategy.mqh` | — | 1 | 2.0 | ATR compression breakouts (v2.0 with TTM Squeeze) |
| `StatisticalArbitrageStrategy.mqh` | MEAN_REVERSION | 2 | 1.5 | Pair spread reversion via Python Bridge (OU half-life, z-score) |
| `FVGScalperStrategy.mqh` | STRUCTURE | 2 | 1.8 | Fair value gap entries with structure alignment |
| `TurtleSoupStrategy.mqh` | STRUCTURE | 2 | 1.6 | Liquidity sweep detection with confirmation |
| `BreakerBlockStrategy.mqh` | STRUCTURE | 2 | 1.7 | Failed order block retests |
| `NYOpenGapStrategy.mqh` | STRUCTURE | 3 | 1.3 | New York open gap fades (session-limited, skips synthetics) |
| `AsianRangeBreakStrategy.mqh` | STRUCTURE | 3 | 1.3 | Asian session range breakouts at London open (session-limited) |
| `LiquiditySweepStrategy.mqh` | — | 2 | 1.9 | Sweep-and-reclaim entries |
| `RangeCompressionBreakout.mqh` | — | 2 | 1.7 | Compression breakouts with trend cluster |
| `DonchianBreakoutStrategy.mqh` | — | 2 | 1.6 | Donchian channel breakouts |
| `RSI2PullbackStrategy.mqh` | — | 2 | 1.5 | RSI(2) mean-reversion pullbacks |
| `DailyLevelBreakoutStrategy.mqh` | — | 2 | 1.7 | Daily level breakouts |
| `DailyLevelFadeStrategy.mqh` | — | 2 | 1.5 | Daily level fades |
| `EMARibbonStrategy.mqh` | — | 2 | 1.6 | EMA ribbon trend following |
| `GapContinuationStrategy.mqh` | — | 2 | 1.5 | Gap continuation trades |
| `OpeningRangeBreakoutStrategy.mqh` | — | 2 | 1.7 | Opening range breakouts |
| `ICTSessionGapStrategy.mqh` | — | 2 | 1.5 | ICT session gap detection |
| `ICTStructureShiftStrategy.mqh` | — | 2 | 1.6 | ICT structure shift detection |
| `VolatilityTrendPullbackStrategy.mqh` | TREND | 1 | 1.8 | EMA(21/55) trend pullback with momentum reclaim; 1.0-2.2 ATR stop, 2R target (not yet backtested) |

---

## Subdirectories

| Directory | Contents |
|-----------|----------|
| `CandlestickFiles/` | 7 candlestick pattern detectors + confluence scorer + candle analyzer |
| `SMCFiles/` | Kill zones (session-based trading windows) |
| `SupportResistanceFiles/` | S/R detector, trendline detector, signal scorer, trading strategy wrappers |
| `TrendFiles/` | ADX position sizing, multi-EMA system, trend entry types, signal enhancers, trailing stop |
| `UnifiedICTFiles/` | Advanced order blocks, imbalance detector, liquidity detector, market structure analyzer, session gap detector |

---

## Strategy Registration & Catalog

Strategies are registered through `StrategyCatalog.mqh` (in `Core/Strategy/`). The catalog is the **whole contract** for adding or removing a strategy. Each strategy row carries:

- Strategy name
- Kind (`CAT_KIND_INDICATOR`)
- Enable slot index (`siIndex`)
- Timeframe-config slot index (`-1` = inherit chart timeframe)
- Default weight
- `registryType` (must match class `GetType()` override)
- `curatedEnable` flag (whether included in curated roster)

### Curated Roster

Under `InpUseCuratedStrategySet=true`, the curated set includes every indicator row **except** Candlestick and Statistical Arbitrage. These two can be toggled off by the operator.

---

## Strategy v2.0 Enhancements (Batch 103)

Several strategies received v2.0 upgrades:

- **Candlestick v2.0**: 7 new pattern detectors (Doji, Hammer, Star, Harami, Three Soldiers, Piercing) + `CCandleConfluenceScorer` (0-100 scoring, threshold ≥70)
- **Momentum v2.0**: MACD histogram confirmation, ADX strong trend filter (ADX > 25), pullback entry mode, freshness/volume confidence modifiers
- **Volatility Breakout v2.0**: TTM Squeeze detection, ADX rising filter, breakout retest entry, breakout failure reversal
- **Mean Reversion v2.0**: Stochastic extreme confirmation, Hurst regime lockout (H < 0.45), BB width filter, no-divergence check, dynamic TP

---

## Removed Strategies

| Strategy | Reason |
|----------|--------|
| Elliott Wave | Deleted (~1,600 lines, unreliable) |
| Fibonacci | Merged into SupportResistance as `CFibConfluence` module |
| RSI, Swing, Volatility, MACD, Bollinger, Ichimoku, Harmonic, legacy SMC wrapper | Previously retired |

---

## Strategy Base Class (`CStrategyBase`)

All strategies derive from `CStrategyBase` (in `Core/Strategy/`). Shared helpers (Batch 140):

- `LogRejectEvent()` / `RejectSignal()` — throttled reject logging
- `RefreshForNewBar()` + `OnRefreshComponents()` — new-bar guard via `m_lastBarCount`
- `ValidateWithRiskManager()` — pre-trade risk-validation helper
- `LogConsensusDiag()` — `[CONSENSUS-DIAG]` logging helper

All strategies integrate `[CONSENSUS-DIAG]` logging (Batch 93).

---

## Signal Evaluation

- Entry generation uses `EVAL_MODE_NEW_BAR`
- No per-strategy intrabar-eligibility input or catalog policy gate remains
- `InpMomentumScalpTimeframe` and `InpCandlestickIntrabarTimeframe` select strategy input timeframes, **not** intrabar voter participation
- Position-lifecycle reversal checks request `EVAL_MODE_INTRABAR`
