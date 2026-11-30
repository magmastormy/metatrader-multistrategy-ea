# Core/Position — Position State Management

3 files. Position state registry and prediction-ID/position maps.

---

## Files

| File | Class | Purpose |
|------|-------|---------|
| `CPositionManager.mqh` | `CPositionManager` | Position state registry; prediction-ID ↔ position-ID maps |
| `CPositionMgrStateStore.mqh` | `CPositionMgrStateStore` | Position state storage: `slPips`, `tpPips`, `clusterCode`, `strategyRole`, `positionId`, `intentId`, `predictionId`, `symbol`, `orderType`, `volume`, `price` |
| `CPositionMgrMagicFilter.mqh` | `CPositionMgrMagicFilter` | Magic number filtering for positions |

---

## Notes

- `CPositionManager` is the position-state and prediction-map registry
- Its own exit surface was deleted in Batch 245; status report and closed-trade tally deleted in Batch 246
- Live exit authority is `CPositionLifecycleManager`; account-level closed-trade statistics live in `CPerformanceAnalytics`
