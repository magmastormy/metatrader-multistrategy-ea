# Core/Pipeline — Signal Pipeline Filters

6 files. The signal pipeline applies configured checks before consensus.

---

## Files

| File | Class | Purpose |
|------|-------|---------|
| `CUnifiedSignalPipeline.mqh` | `CUnifiedSignalPipeline` | Main pipeline — caches structural context, applies confidence/time/session gates, engine-backed gates when registry bound |
| `CSignalPipelineCollector.mqh` | — | Signal collection |
| `CSignalPipelineFilter.mqh` | — | Filter chain execution |
| `CSignalPipelineNormalizer.mqh` | — | Signal normalization |
| `CSignalPipelineTypes.mqh` | — | Pipeline type definitions |
| `CSignalPipelineWeighter.mqh` | — | Signal weighting |

---

## Pipeline Behavior

- `EAOrchestrator` binds math-engine registry only when `InpPipelineEngineRegistry=true` (default `false`)
- Without binding: engine-backed filters pass through; confidence and time/session controls apply independently
- Early-exit on first filter failure; disabled filters skipped entirely
- Produces evidence snapshot: `readinessScore`, `contextScore`, `costScore`, effective confidence floor, soft-threshold pass, readiness class, reuse/staleness flags
- Retains last rejecting filter name and reason for manager-level no-signal summaries

### Filter Chain Order (default)
`RegimeCostGate` → `Trend` → `Volatility` → `Liquidity` → `Structure` → `Time` → `Session`

### Filter Settings (grouped, Batch 129 L4-012)
- `TrendFilterSettings` (enabled, minStrength)
- `VolatilityFilterSettings` (enabled, maxVolatility)
- `LiquidityFilterSettings` (enabled)
- `StructureFilterSettings` (enabled)
- `SessionFilterSettings` (enableTimeFilter, enableSessionFilter, allowSyntheticOffHours, tradeLondon/NewYork/Tokyo)
- `RegimeCostGateSettings` (enabled, maxSpreadToAtrRatio, spreadShockCooldownSeconds, maxEntryRangeZScore)
- `ConfidenceSettings` (minConfidence, intrabarConfidenceCap)
- `FilterOrderSettings` (filterOrder[7], filterOrderCount)
