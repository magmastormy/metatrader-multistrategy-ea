# Core/Registry — Unified Registry Access

5 files. Registry access points for mathematical engines, neural networks, drawing managers, and scan schedulers.

---

## Files

| File | Class | Purpose |
|------|-------|---------|
| `CRegistryAggregator.mqh` | `CRegistryAggregator` | Unified access to all registries |
| `CMathematicalEngineRegistry.mqh` | `CMathematicalEngineRegistry` | Mathematical engine instances per symbol (Hurst, OU, OFI, VPIN, etc.) |
| `CNeuralNetRegistry.mqh` | `CNeuralNetRegistry` | Neural network instances |
| `CDrawingManagerRegistry.mqh` | `CDrawingManagerRegistry` | Chart drawing manager instances |
| `CScanSchedulerRegistry.mqh` | `CScanSchedulerRegistry` | Per-symbol bar-rollover memory (`symbol` + `lastBarTime`); single new-bar authority via `CheckNewBar` |

---

## Deleted Registries

| Registry | Reason |
|----------|--------|
| `CInstitutionalEngineRegistry` | Deleted Batch 262 — VWAP/Volume Profile/CVD slots; nothing constructs those engines |
| `CSymbolStateTracker` | Deleted Batch 215 — allocated, initialised, printed in shutdown report; seven state methods had no caller |
