# Strategies/TrendFiles — Trend Analysis Utilities

5 files. Trend analysis components used by the Trend strategy and other trend-following strategies.

---

## Files

| File | Class | Purpose |
|------|-------|---------|
| `ADXPositionSizing.mqh` | `CADXPositionSizing` | Per-asset-class ADX thresholds; position sizing based on ADX |
| `MultiEMASystem.mqh` | `CMultiEMASystem` | Multi-EMA system; EMA/ADX buffer management |
| `TrendEntryTypes.mqh` | `CTrendEntryTypes` | Trend entry type definitions; ADX rising filter (corrected to closed-bar shift 1) |
| `TrendSignalEnhancers.mqh` | `CTrendSignalEnhancer` | EMA slope momentum (3-bar slope > 0.1 ATR-normalized); trend freshness scoring |
| `TrendTrailingStop.mqh` | `CTrendTrailingStop` | Trend trailing stop (breakeven at 1R + hybrid trail); sell extremes tracked off ASK |

---

## StrategyTrend v2.1

- Simplified from 300 → 259 lines (-13.7%)
- Hurst regime filter (H < 0.50 → reject "TREND_HURST_MEAN_REVERTING")
- VPIN toxicity filter (VPIN > 0.5 → reject "TREND_VPIN_TOXIC")
- EMA momentum bonus (+10%)
- Freshness multiplier
- Trailing stop integration (breakeven at 1R + hybrid trail)
- Asset-class ADX thresholds via `CADXPositionSizing::InitForAssetClass()`
- Engine injection via `SetHurstEngine()`/`SetVPINFilter()` (not owned)
