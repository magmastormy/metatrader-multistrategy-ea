# Strategies/SupportResistanceFiles — Support/Resistance and Trendline Detection

4 files. Support/resistance detection, trendline analysis, signal scoring, and trading strategy wrappers.

---

## Files

| File | Class | Purpose |
|------|-------|---------|
| `SupportResistanceDetector.mqh` | `CSupportResistanceDetector` | S/R level detection with ATR-driven clustering; exponential decay strength (`0.99^barsOld`, capped 500 bars); touch counts use closed bars only |
| `TrendlineDetector.mqh` | `CTrendlineDetector` | Trendline detection (pair-anchor fixed; slope ATR-relative) |
| `SRSignalScorer.mqh` | `CSRSignalScorer` | Weighted soft confluence scoring (0-100) replacing hard AND logic; weights: PriceAtLevel=30, CandleRejection=25, EMAAligned=20, TrendlineConfluence=15, MultipleTouches=10; threshold ≥60 |
| `SRTradingStrategies.mqh` | — | S/R trading strategy wrappers |

---

## StrategySupportResistance v2.1

- Hurst filter (H > 0.55 in bounce → reject "SR_HURST_TRENDING_NO_BOUNCE")
- VPIN filter (VPIN > 0.5 → reject "SR_VPIN_TOXIC")
- Drawing throttle (every 5 bars)
- Engine injection via `SetHurstEngine()`/`SetVPINFilter()` (not owned)

**Log signature:** `[SR-*]` reasons (e.g., `BB_TOUCH`, `RSI_EXTREME`, `DAILY_H/DAILY_L`)
