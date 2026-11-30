# Strategies/CandlestickFiles — Candlestick Pattern Detection

10 files. Candlestick pattern detectors and confluence scoring for the Candlestick strategy (v2.0, Batch 103).

---

## Files

| File | Class | Purpose |
|------|-------|---------|
| `CandleAnalyzer.mqh` | `CCandleAnalyzer` | Candle analysis utilities (shift-1 ATR, symbol accessors) |
| `CandleConfluenceScorer.mqh` | `CCandleConfluenceScorer` | 0-100 confluence scoring across all pattern detectors; threshold ≥70 for signal |
| `DojiDetector.mqh` | `CDojiDetector` | Doji pattern detection |
| `EngulfingDetector.mqh` | `CEngulfingDetector` | Bullish/bearish engulfing detection |
| `HammerDetector.mqh` | `CHammerDetector` | Hammer pattern detection (with prior-trend context) |
| `HaramiDetector.mqh` | `CHaramiDetector` | Harami pattern detection |
| `PiercingDetector.mqh` | `CPiercingDetector` | Piercing pattern detection |
| `PinBarDetector.mqh` | `CPinBarDetector` | Pin bar detection |
| `StarDetector.mqh` | `CStarDetector` | Star pattern detection (with dominant-wick scoring) |
| `ThreeSoldiersDetector.mqh` | `CThreeSoldiersDetector` | Three soldiers pattern detection |

---

## StrategyCandlestick v2.0

- Integrated 7 new pattern detectors + `CCandleConfluenceScorer`
- Confluence score ≥70 required for signal generation
- Confidence scaled by score/100.0
- `InpCandlestickIntrabarTimeframe` selects pattern read timeframe (bound from Batch 249)
- Intrabar participation is report-only; entries never request intrabar mode

**Log signature:** `[CANDLE-PATTERN]`
