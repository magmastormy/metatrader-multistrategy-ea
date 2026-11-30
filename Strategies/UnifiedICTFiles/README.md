# Strategies/UnifiedICTFiles — ICT/SMC Strategy Components

5 files. ICT/Smart Money Concepts components used by the ICT strategies (FVG Scalper, Turtle Soup, Breaker Block, NY Open Gap, Asian Range Break).

---

## Files

| File | Class | Purpose |
|------|-------|---------|
| `AdvancedOrderBlocks.mqh` | `CAdvancedOrderBlockDetector` | Order block detection with freshness decay (`GetFreshness()` returns 0.0–1.0); propulsion, rejection, and vacuum blocks |
| `ImbalanceDetector.mqh` | `CImbalanceDetector` | Fair value gap (FVG) imbalance zone detection |
| `LiquidityDetector.mqh` | `CLiquidityDetector` | Liquidity pool detection; `SExternalLiquidityPool` struct; `DetectExternalSwingLiquidity()` for swing-based external liquidity |
| `MarketStructureAnalyzer.mqh` | `CMarketStructureAnalyzer` | Market structure analysis; 5 fast detection methods: `DetectFastCHOCH()`, `DetectWickBOS()`, `DetectCISDDisplacement()`, `GetSwingHighLevel()`, `GetSwingLowLevel()` |
| `SessionGapDetector.mqh` | `CSessionGapDetector` | Session gap detection (NDOG/NWOG); fill percentage tracking; D1 timeframe for NY Open Gap |

---

## ICT Strategies (Batch 103)

| Strategy | File | Tier | Cluster | Weight | Session-limited |
|----------|------|------|---------|--------|-----------------|
| FVG Scalper | `FVGScalperStrategy.mqh` | 2 | STRUCTURE | 1.8 | No |
| Turtle Soup | `TurtleSoupStrategy.mqh` | 2 | STRUCTURE | 1.6 | No |
| Breaker Block | `BreakerBlockStrategy.mqh` | 2 | STRUCTURE | 1.7 | No |
| NY Open Gap | `NYOpenGapStrategy.mqh` | 3 | STRUCTURE | 1.3 | Yes (13:30–14:00 UTC) |
| Asian Range Break | `AsianRangeBreakStrategy.mqh` | 3 | STRUCTURE | 1.3 | Yes (London open 07:00–07:30 UTC) |

**Synthetic filter:** NY Open Gap and Asian Range Break skip synthetic symbols (Volatility, Boom/Crash, Jump, Step).

**Component ownership:** Each strategy owns its detector/analyzer instances (not shared).
