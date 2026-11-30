# Core/Monitoring — Performance Analytics and Health Monitoring

7 files. Performance analytics, equity curve tracking, risk triggers, and symbol health monitoring.

---

## Files

| File | Class | Purpose |
|------|-------|---------|
| `CPerformanceAnalytics.mqh` | `CPerformanceAnalytics` | Core performance analytics (circular buffer, MAX_TRADES=1000; risk-free rate; enhanced Sharpe ratio) |
| `CPerfAnalyticsEquity.mqh` | `CPerfAnalyticsEquity` | Equity curve tracking |
| `CPerfAnalyticsReport.mqh` | — | Performance reporting |
| `CPerfAnalyticsRiskTriggers.mqh` | — | Risk trigger detection (2-of-5 conservative trigger vote) |
| `CPerfAnalyticsTradeStats.mqh` | — | Trade statistics |
| `CPerfAnalyticsTypes.mqh` | — | Type definitions (`SPerformanceMetrics` includes `sharpeRatioWithRiskFree`) |
| `CSymbolHealthMonitor.mqh` | `CSymbolHealthMonitor` | Per-symbol health monitoring; rolling win-rate decay |

---

## Notes

- Circular buffer for `m_tradeTimes`, `m_dailyReturns`, `m_equityCurve` (Batch 91 memory leak fix)
- `CPerfAnalyticsRiskTriggers` implements the 2-of-5 conservative trigger vote for auto mode switching
- Account-level closed-trade statistics live here (not in `CPositionManager`, which lost its closed-trade tally in Batch 246)
