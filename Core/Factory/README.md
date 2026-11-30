# Core/Factory — Strategy Instantiation

1 file.

---

## Files

| File | Class | Purpose |
|------|-------|---------|
| `CStrategyFactory.mqh` | `CStrategyFactory` | Centralized strategy instantiation |

---

## Purpose

Eliminates duplicate registration code across 17 strategy types and 3 AI adapters with proper cleanup on registration failure.

**Construction authority (Batch 194, closed by Batch 210):**

| Path | Builds | Applies operator inputs | Live? |
|------|--------|------------------------|-------|
| `CStrategyFactory::Create(name)` | 5 AI adapters (keyed by `factoryName`) | No — configured by `PrepareCatalogAIAdapter` | Yes, AI rows only |
| `g_strategyCatalogCreators[i]()` | Every indicator strategy | Bare `new ClassName()`, then `ConfigureBeforeInit(strategy, name)` | Yes |

`ConfigureBeforeInit(strategy, name)` remains the live authority for values a strategy's `Init` reads.
