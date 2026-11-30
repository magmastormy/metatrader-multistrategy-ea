# Core/Cache — Indicator and Consensus Caching

2 files.

---

## Files

| File | Class | Purpose |
|------|-------|---------|
| `CATRCache.mqh` | `CATRCache` | ATR indicator handle cache |
| `CConsensusCache.mqh` | `CConsensusCache` | Consensus result cache |

---

## Consensus Cache

Cache entries carry `dominantCluster` (since Batch 6 fix). Previously, the structural-invalidation check read the manager's LIVE decision context after a cache hit, pairing a <=1s-old cached signal with whatever evaluation ran most recently — producing wrong `dominantCluster` and wrong structural exits.
