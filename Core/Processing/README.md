# Core/Processing — Asset Classification and Synthetic Monitoring

3 files. Asset class detection, Deriv family profiling, and synthetic spike monitoring.

---

## Files

| File | Class | Purpose |
|------|-------|---------|
| `CDerivAssetProfiler.mqh` | `CDerivAssetProfiler` | Auto-detects 18 Deriv synthetic index families; provides `SDerivProfile` (20 fields per family) |
| `CMultiAssetProfiler.mqh` | `CMultiAssetProfiler` | Wraps Deriv profiler; detects 10 asset classes (Forex, Metals, Indices, Energies, Deriv, Universal); `SAssetProfile` (14 fields) |
| `CSyntheticSpikeMonitor.mqh` | `CSyntheticSpikeMonitor` | Per-symbol tick-rate spike detection (M1 tick-volume delta per 1-second window); trading pause activation/release |

---

## Deriv Families (18)

CrashBoom, Volatility, Step, Jump, DEX, Hybrid, RangeBreak, SkewStep, SpotVolatility, MultiStep, Exponential, DriftSwitch, Trek, Tactical, Derived, PainX, GainX, FlipX, StableSpread

---

## Asset Classes (10)

`ASSET_FOREX` through `ASSET_UNIVERSAL`. Detection priority: Deriv first, then Metals, Indices, Energies, Forex, Universal.

---

## Synthetic Spike Monitor

Measures M1 tick-volume delta across 1-second windows. On alarm: activates trading pause (no position closed here — `CRiskCircuitBreaker` owns flatten authority). Owned by `CEAOrchestrator` by value; holds no pointers to trade/risk/tick objects.
